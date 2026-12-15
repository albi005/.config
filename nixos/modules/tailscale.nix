# Shared Tailscale configuration (https://wiki.nixos.org/wiki/Tailscale).
#
# Per-host overrides:
#   - iron:      useRoutingFeatures = "server"; extraSetFlags = [ "--advertise-exit-node" "--advertise-routes=192.168.1.0/24" ];
#   - netherite: useRoutingFeatures = "both";
#   - redstone:  port = 41642; (avoids home NAT collision with iron)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.tailscale;
  isRoutingServer = cfg.useRoutingFeatures == "server" || cfg.useRoutingFeatures == "both";

  # Enable UDP GRO forwarding on the default-route physical interface to improve
  # subnet router / exit node throughput (https://tailscale.com/kb/1320/performance-best-practices).
  # All hosts use NetworkManager (not systemd-networkd), so we apply this both at
  # boot/switch via systemd and on interface-up events via a NM dispatcher script.
  udpGroScript = pkgs.writeShellScript "tailscale-udp-gro" ''
    set -euo pipefail
    dev="''${1:-}"
    if [ -z "$dev" ]; then
      dev="$(${pkgs.iproute2}/bin/ip -o route show default | ${pkgs.gawk}/bin/awk '{print $5; exit}')"
    fi
    if [ -n "$dev" ] && [ -d "/sys/class/net/$dev" ]; then
      ${pkgs.ethtool}/bin/ethtool -K "$dev" rx-udp-gro-forwarding on rx-gro-list off >/dev/null 2>&1 || true
    fi
  '';
in
{
  config = lib.mkMerge [
    {
      services.tailscale = {
        enable = lib.mkDefault true;
        # Opens UDP config.services.tailscale.port (41641 default, 41642 on redstone)
        # so peers can establish direct connections without relying on DERP relays.
        openFirewall = lib.mkDefault true;
        # Default to "client" so exit-node / subnet-router traffic works on all hosts
        # (sets networking.firewall.checkReversePath = "loose").
        useRoutingFeatures = lib.mkDefault "client";
        # Allow `albi` to run `tailscale` commands without sudo on every host.
        extraSetFlags = [ "--operator=albi" ];
      };

      networking.firewall.trustedInterfaces = [ cfg.interfaceName ];
    }

    # Ensure loose reverse-path filtering on routing servers too (nixpkgs sets it
    # automatically for "client" and "both", but not for "server").
    (lib.mkIf (cfg.enable && cfg.useRoutingFeatures == "server") {
      networking.firewall.checkReversePath = lib.mkDefault "loose";
    })

    # Make nginx wait for tailscaled so virtualHosts bound to 100.x Tailscale IPs start cleanly.
    (lib.mkIf (cfg.enable && config.services.nginx.enable) {
      systemd.services.nginx = {
        after = [ "tailscaled.service" ];
        wants = [ "tailscaled.service" ];
      };
    })

    # Apply UDP GRO forwarding optimization on routing hosts (iron, netherite).
    (lib.mkIf (cfg.enable && isRoutingServer) {
      environment.systemPackages = [ pkgs.ethtool ];

      systemd.services.tailscale-udp-gro = {
        description = "Enable UDP GRO forwarding for Tailscale routing";
        after = [
          "network.target"
          "NetworkManager.service"
        ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${udpGroScript}";
        };
      };

      networking.networkmanager.dispatcherScripts = lib.mkIf config.networking.networkmanager.enable [
        {
          type = "basic";
          source = pkgs.writeShellScript "50-tailscale-udp-gro" ''
            iface="''${1:-}"
            action="''${2:-}"
            if [ "$action" = "up" ]; then
              default_dev="$(${pkgs.iproute2}/bin/ip -o route show default | ${pkgs.gawk}/bin/awk '{print $5; exit}')"
              if [ -n "$iface" ] && [ "$iface" = "$default_dev" ]; then
                exec ${udpGroScript} "$iface"
              fi
            fi
          '';
        }
      ];
    })
  ];
}
