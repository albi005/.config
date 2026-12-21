{
  pkgs,
  config,
  inputs,
  nixos-unstable,
  ...
}:
let
  t3code-nightly = inputs.nix-t3code.packages.${pkgs.stdenv.hostPlatform.system}.t3code-nightly;
  # Workaround: nix-t3code overrides pnpm_12 to 12.26.0 without clearing nixpkgs' patches
  # (CVE-2026-145650.patch targeting 12.9.0 fails to apply on 12.26.0).
  t3code = t3code-nightly.override {
    t3code-unwrapped = t3code-nightly.unwrapped.override {
      pnpm_12 = nixos-unstable.pnpm_12 // {
        override = args: (nixos-unstable.pnpm_12.override args).overrideAttrs { patches = [ ]; };
      };
    };
  };
  deepseek-harness = nixos-unstable.deepseek-harness;
in
{
  environment.systemPackages = [
    t3code # `t3 pair`
    deepseek-harness # `dsh web`
    nixos-unstable.codex # `codex login`
    nixos-unstable.antigravity-cli # `agy login`, `agy usage --json`
  ];

  # `--operator=albi` is set globally in modules/base.nix (enabling tailscaled-set.service).
  systemd.services.t3code = {
    description = "T3 Code server";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "network-online.target"
      "tailscaled.service"
      "tailscaled-set.service"
    ];
    after = [
      "network-online.target"
      "tailscaled.service"
      "tailscaled-set.service"
    ];
    path = [
      config.services.tailscale.package
      deepseek-harness
      nixos-unstable.codex
      pkgs.nodejs
      pkgs.procps
    ];
    preStart = ''
      for ((i = 0; i < 60; i++)); do
        if tailscale status --peers=false >/dev/null 2>&1 && tailscale serve status >/dev/null 2>&1; then
          exit 0
        fi
        sleep 1
      done
    '';
    environment = {
      HOME = "/home/albi";
    };
    serviceConfig = {
      User = "albi";
      Group = "users";
      WorkingDirectory = "/home/albi";
      ExecStart = "${t3code}/bin/t3 serve --tailscale-serve --tailscale-serve-port 3773";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # Keep t3code-desktop in remote-only mode so it doesn't collide with systemd.services.t3code
  # over ~/.t3/userdata/server-owner.sqlite, while keeping desktop-settings.json writable.
  home-manager.users.albi =
    { lib, ... }:
    {
      home.activation.t3codeDesktopSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${pkgs.writeShellScript "t3code-desktop-settings" ''
          set -euo pipefail
          settings="$HOME/.t3/userdata/desktop-settings.json"
          mkdir -p "$(dirname "$settings")"
          tmp="$(mktemp "$(dirname "$settings")/.desktop-settings.XXXXXX")"
          if [ -f "$settings" ] && ${pkgs.jq}/bin/jq -e . "$settings" >/dev/null 2>&1; then
            ${pkgs.jq}/bin/jq '.localEnvironmentEnabled = false' "$settings" > "$tmp"
          else
            printf '{"localEnvironmentEnabled":false}\n' > "$tmp"
          fi
          mv "$tmp" "$settings"
        ''}
      '';
    };
}
