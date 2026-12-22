# Shared hardening for all native `services.restic.backups.*` jobs:
# - Order after tailscaled and wait briefly for Tailscale readiness (avoids
#   boot-time DNS failures when NetworkManager-wait-online is disabled and a
#   Persistent=true timer fires immediately on boot).
# - Spread daily backup timers with a 30m randomized delay.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  backupNames = builtins.attrNames config.services.restic.backups;

  waitForTailscale = pkgs.writeShellScript "restic-wait-tailscale" ''
    set -euo pipefail
    for _ in $(${pkgs.coreutils}/bin/seq 1 60); do
      if ${config.services.tailscale.package}/bin/tailscale status --peers=false >/dev/null 2>&1; then
        exit 0
      fi
      ${pkgs.coreutils}/bin/sleep 1
    done
    echo "ERROR: Tailscale did not become ready within 60s" >&2
    exit 1
  '';
in
{
  systemd.services = lib.listToAttrs (
    map (
      name:
      lib.nameValuePair "restic-backups-${name}" (
        lib.mkIf config.services.tailscale.enable {
          after = [ "tailscaled.service" ];
          wants = [ "tailscaled.service" ];
          serviceConfig.ExecStartPre = lib.mkBefore [ "${waitForTailscale}" ];
        }
      )
    ) backupNames
  );

  systemd.timers = lib.listToAttrs (
    map (
      name:
      lib.nameValuePair "restic-backups-${name}" {
        timerConfig.RandomizedDelaySec = lib.mkDefault "30m";
      }
    ) (builtins.filter (name: config.services.restic.backups.${name}.timerConfig != null) backupNames)
  );
}
