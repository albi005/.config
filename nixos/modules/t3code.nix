{
  pkgs,
  config,
  inputs,
  nixos-unstable,
  ...
}:
let
  t3code = inputs.nix-t3code.packages.${pkgs.stdenv.hostPlatform.system}.t3code-nightly;
  deepseek-harness = nixos-unstable.deepseek-harness;
  codex = inputs.codex.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  environment.systemPackages = [
    t3code # `t3 pair`
    deepseek-harness # `dsh web`
    codex # `codex login`
  ];

  services.tailscale.extraSetFlags = [ "--operator=albi" ];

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
      codex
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
