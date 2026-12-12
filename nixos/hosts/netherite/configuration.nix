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
    # ../../modules/nix-sharing.nix
    ../../modules/t3code.nix
    ../../modules/android-emulator.nix
    ../../modules/fortnite.nix
  ];

  services.xserver.enable = true;
  services.xserver.desktopManager.xfce.enable = true;
  services.xserver.displayManager.startx.enable = true;

  virtualisation.docker.enable = true;
  # virtualisation.virtualbox.host.enable = true; # disable docker before enabling this
  # virtualisation.vmware.host.enable = true;
  # virtualisation.virtualbox.host.enableKvm = true;
  # virtualisation.virtualbox.host.addNetworkInterface = false;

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
    # (callPackage ../../pkgs/modelsim { }) # HDL simulator
    # (pkgs.callPackage ../../pkgs/quartus-ii-13_1 { }) # FPGA simulator
    # lens # K8s "IDE"
    # jetbrains.idea-ultimate
    nixos-unstable.jetbrains.rider
    # nixos-unstable.android-studio
    # nixos-unstable.jetbrains.webstorm
    # jetbrains.rust-rover
    # jetbrains.clion
    # prismlauncher # minecraft launcher
    # devcontainer # docker based dev envs
    #cura # https://discourse.nixos.org/t/issue-building-nixos-due-to-sip-package/48702/2
    # php # authsch
    # prisma
    # prisma-engines
    libreoffice
    moodle-dl
  ];

  services.tailscale.useRoutingFeatures = "both";

  services.restic = {
    server = {
      enable = true;
      appendOnly = true;
      extraFlags = [ "--no-auth" ];
      listenAddress = "31415";
    };
    # backups = {
    #     local = {
    #         paths = [
    #             "/home/albi/secrets/"
    #             "/var/lib/backup/"
    #             "/var/lib/couchdb/.shards/"
    #             "/var/lib/couchdb/shards/"
    #             "/var/lib/couchdb/*.couch"
    #             "/var/lib/couchdb/local.ini"
    #         ];
    #         repository = "rest:http://netherite:31415/iron";
    #         passwordFile = "/home/albi/secrets/restic.key";
    #         initialize = true;
    #     };
    # };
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
