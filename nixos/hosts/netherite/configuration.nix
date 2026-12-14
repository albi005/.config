{
  pkgs,
  nixos-unstable,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/base.nix
    ../../modules/desktop.nix
    ../../modules/dotnet.nix
    ../../modules/dev.nix
    ../../modules/cloudflared.nix
    # ../../modules/nix-sharing.nix # disabled: 32 GB/week dorm network limit
    ../../modules/t3code.nix
    ../../modules/android-emulator.nix
    ../../modules/fortnite.nix
  ];

  services.xserver.enable = true;
  services.xserver.desktopManager.xfce.enable = true;
  services.xserver.displayManager.startx.enable = true;

  virtualisation.docker.enable = true;

  services.mysql = {
    enable = true;
    package = pkgs.mariadb;
    ensureDatabases = [ "albi" ];
    ensureUsers = [
      {
        name = "albi";
        ensurePermissions = {
          "albi.*" = "ALL PRIVILEGES";
        };
      }
    ];
  };

  services.postgresql = {
    authentication = "";
    enable = true;
    enableTCPIP = true;
    ensureDatabases = [
      "startsch"
      "albi"
    ];
    ensureUsers = [
      {
        name = "startsch";
        ensureDBOwnership = true;
      }
      {
        name = "albi";
        ensureDBOwnership = true;
      }
    ];
    package = pkgs.postgresql_17_jit;
  };
  users = {
    users.startsch = {
      group = "startsch";
      uid = 2001;
      isSystemUser = true;
    };
    groups.startsch.gid = 2001;
  };

  services.statusApi.enable = true;
  services.statusApi.host = "netherite";

  fortnite.useSignedCachyosKernel = true;

  networking.hostName = "netherite";

  users.users.albi.packages = with pkgs; [
    nixos-unstable.rider
    libreoffice
    moodle-dl
  ];

  services.tailscale.useRoutingFeatures = "both";

  services.restic.server = {
    enable = true;
    appendOnly = true;
    extraFlags = [ "--no-auth" ];
    listenAddress = "31415";
  };

  services.nginx = {
    enable = true;
    virtualHosts =
      let
        tailscaleToLocalhost = port: {
          locations."/".proxyPass = "http://localhost:${builtins.toString port}";
          locations."/".proxyWebsockets = true;
          listen = [
            {
              addr = "100.69.0.1";
              port = 80;
              ssl = false;
            }
          ];
        };
      in
      {
        "netherite" = tailscaleToLocalhost 3006;
      };
  };
}
