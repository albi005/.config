# Tailnet safety guard for desktop/laptop hosts.
#
# Warns via desktop notifications + status-bar output when connected to a
# non-primary Tailscale tailnet, and optionally auto-switches back after a
# configurable duration (`autoSwitchAfterMinutes`).
#
# CLI usage:
#   tailnet-guard status              # current vs expected tailnet
#   tailnet-guard bar                 # Waybar JSON (empty text when OK)
#   tailnet-guard bar --format plain  # plain text for AGS / shell widgets
#   tailnet-guard switch-back         # switch back to primary tailnet now
#   tailnet-guard snooze 60           # silence reminders/auto-switch for 60m
#
# Waybar snippet:
#   "custom/tailnet": {
#     "exec": "tailnet-guard bar",
#     "return-type": "json",
#     "interval": 15,
#     "on-click": "tailnet-guard switch-back"
#   }
#
# AGS v1 snippet:
#   const tailnet = Variable("", { poll: [15000, "tailnet-guard bar --format plain"] })
#   Widget.Button({
#     visible: tailnet.bind().as(Boolean),
#     on_primary_click: () => Utils.execAsync("tailnet-guard switch-back"),
#     child: Widget.Label({ label: tailnet.bind(), class_name: "tailnet-warning" }),
#   })
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.tailnetGuard;

  runtimePath = lib.makeBinPath [
    config.services.tailscale.package
    pkgs.libnotify
  ];

  tailnetGuardPackage = pkgs.stdenvNoCC.mkDerivation {
    pname = "tailnet-guard";
    version = "1.0.0";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.makeWrapper ];

    installPhase = ''
      mkdir -p $out/libexec $out/bin
      install -m 0755 ${./tailnet-guard.py} $out/libexec/tailnet-guard.py
      substituteInPlace $out/libexec/tailnet-guard.py \
        --replace-fail '#!/usr/bin/env python3' '#!${pkgs.python3}/bin/python3'

      makeWrapper $out/libexec/tailnet-guard.py $out/bin/tailnet-guard \
        --prefix PATH : "${runtimePath}" \
        --set-default TAILNET_GUARD_EXPECTED "${
          lib.optionalString (cfg.expectedTailnet != null) cfg.expectedTailnet
        }" \
        --set-default TAILNET_GUARD_PROFILE "${
          lib.optionalString (cfg.expectedProfile != null) cfg.expectedProfile
        }" \
        --set-default TAILNET_GUARD_NOTIFY_AFTER_MIN "${toString cfg.notifyAfterMinutes}" \
        --set-default TAILNET_GUARD_NOTIFY_REPEAT_MIN "${toString cfg.notifyRepeatMinutes}" \
        --set-default TAILNET_GUARD_AUTO_SWITCH_MIN "${
          lib.optionalString (cfg.autoSwitchAfterMinutes != null) (toString cfg.autoSwitchAfterMinutes)
        }"
    '';
  };
in
{
  options.services.tailnetGuard = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable the Tailscale non-primary tailnet guard CLI and user timer.";
    };

    expectedTailnet = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "alb1.hu";
      description = ''
        Expected primary Tailscale tailnet name (`CurrentTailnet.Name`).
        When `null`, reads `~/.config/tailnet-guard/config.json` or remembers
        the first running tailnet as primary.
      '';
    };

    expectedProfile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Optional explicit Tailscale profile ID or account name passed to
        `tailscale switch`. When `null`, resolved dynamically from
        `tailscale switch --list` by matching `expectedTailnet`.
      '';
    };

    checkInterval = lib.mkOption {
      type = lib.types.str;
      default = "2m";
      description = "How often the systemd user timer checks the active tailnet.";
    };

    notifyAfterMinutes = lib.mkOption {
      type = lib.types.int;
      default = 15;
      description = "Send a desktop warning notification after being on a non-primary tailnet for this many minutes.";
    };

    notifyRepeatMinutes = lib.mkOption {
      type = lib.types.int;
      default = 15;
      description = "Minimum minutes between repeated warning notifications.";
    };

    autoSwitchAfterMinutes = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      description = ''
        If non-null, automatically switch back to `expectedTailnet` after this
        many minutes on a non-primary tailnet (requires `tailscale set --operator`).
        Disabled (`null`) by default; set e.g. `60` to enable.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = tailnetGuardPackage;
      description = "Built `tailnet-guard` CLI derivation.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    systemd.user.services.tailnet-guard = {
      description = "Check for non-primary Tailscale tailnet";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${cfg.package}/bin/tailnet-guard check";
      };
    };

    systemd.user.timers.tailnet-guard = {
      description = "Periodically check for non-primary Tailscale tailnet";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1m";
        OnUnitActiveSec = cfg.checkInterval;
        Unit = "tailnet-guard.service";
      };
    };
  };
}
