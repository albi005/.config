{ pkgs, ... }:
{
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "dev" ''
      set -euo pipefail

      dev_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/.dev"
      lock_file="$dev_dir/bun.lock"
      stamp_file="$dev_dir/node_modules/.lock-hash"

      if [[ ! -f "$dev_dir/cli.ts" ]]; then
        echo "Error: $dev_dir/cli.ts not found." >&2
        exit 1
      fi

      lock_hash=$(${pkgs.coreutils}/bin/sha256sum "$lock_file" | ${pkgs.coreutils}/bin/cut -d' ' -f1)
      if [[ ! -d "$dev_dir/node_modules" ]] || [[ "$(${pkgs.coreutils}/bin/cat "$stamp_file" 2>/dev/null || true)" != "$lock_hash" ]]; then
        ${pkgs.bun}/bin/bun install --cwd "$dev_dir" --frozen-lockfile --silent
        printf '%s\n' "$lock_hash" > "$stamp_file"
      fi

      exec ${pkgs.bun}/bin/bun "$dev_dir/cli.ts" "$@"
    '')

    # Lazy-loaded by bash-completion on first `dev <Tab>` (zero shell startup cost,
    # automatically picks up new subcommands/flags without rebuilding NixOS).
    (pkgs.writeTextDir "share/bash-completion/completions/dev" ''
      if command -v dev >/dev/null 2>&1; then
        eval "$(dev --completions bash 2>/dev/null)"
      fi
    '')
  ];
}
