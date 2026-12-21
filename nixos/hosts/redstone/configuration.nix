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
    ../../modules/media.nix
    ../../modules/scanning.nix
    ../../modules/dev.nix
    ../../modules/cloudflared.nix
    ../../modules/nix-sharing.nix
    ../../modules/t3code.nix
    ../../modules/fortnite.nix
    # ../../modules/flutter-dev.nix
    # ../../modules/android-dev.nix
  ];

  # services.k3s.enable = true;
  # services.k3s.role = "server";

  networking.hostName = "redstone";
  networking.hostId = "d7e8126d"; # needed by zfs

  fortnite.useSignedCachyosKernel = true;

  # redstone shares its home NAT with iron; both defaulted to
  # Tailscale UDP port 41641, colliding on the external mapping and forcing
  # netherite<->redstone onto DERP. Use a unique port.
  services.tailscale.port = 41642;

  #networking.firewall.allowedTCPPorts = [ 80 3210 ];

  # services.actual.enable = true;
  services.actual.settings.port = 6001;
  services.actual.settings.hostname = "127.0.0.1";
  # services.ocis.enable = false;
  programs.steam.enable = true;

  services.nginx = {
    enable = true;
    virtualHosts =
      let
        tailscaleToLocalhost = port: {
          locations."/".proxyPass = "http://127.0.0.1:${builtins.toString port}";
          locations."/".proxyWebsockets = true;
          listen = [
            {
              addr = "100.69.0.4";
              port = 80;
              ssl = false;
            }
          ];
        };
      in
      {
        "actual.alb1.hu" = tailscaleToLocalhost 6001;
      };
  };

  services.mysql = {
    enable = false;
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
    enable = true;
    enableTCPIP = true;
    ensureDatabases = [ "albi" ];
    ensureUsers = [
      {
        name = "albi";
        ensureDBOwnership = true;
      }
    ];
    package = pkgs.postgresql_17_jit;
  };

  virtualisation.oci-containers = {
    backend = "docker";
    containers = {
      # mssql = {
      #   image = "mcr.microsoft.com/mssql/server:2022-latest";
      #   volumes = [
      #     "/var/lib/dfvdb/data:/var/opt/mssql/data"
      #     "/var/lib/dfvdb/log:/var/opt/mssql/log"
      #     "/var/lib/dfvdb/secrets:/var/opt/mssql/secrets"
      #   ];
      #   user = "root";
      #   environment = {
      #     ACCEPT_EULA = "Y";
      #     MSSQL_SA_PASSWORD = "<YourStrong!Passw0rd>";
      #   };
      #   ports = [ "1433:1433" ];
      # };
    };
  };

  # virtualisation.virtualbox.host.enable = true;
  # virtualisation.virtualbox.host.enableKvm = true;
  # virtualisation.virtualbox.host.enableExtensionPack = true;
  # virtualisation.virtualbox.host.addNetworkInterface = false;

  users.users.albi.packages = with pkgs; [
    lens
    libreoffice-qt-fresh
    # argocd
    # nixos-unstable.renovate
    # nixos-unstable.updatecli
    # jetbrains.clion
    # jetbrains.datagrip
    # jetbrains.idea
    # jetbrains.phpstorm
    # (pkgs.callPackage ../../pkgs/modelsim { }) # HDL simulator
    # (pkgs.callPackage ../../pkgs/quartus-ii-13_1 { }) # FPGA simulator
    nixos-unstable.jetbrains.rider
    # pkgs.jetbrains.rider
    # nixos-unstable.jetbrains.goland
    # krita
    # jetbrains.ruby-mine # pek-next
    # jetbrains.rust-rover
    jetbrains.webstorm
    # ruby
    # php
    # https://github.com/NixOS/nixpkgs/issues/358171
    # vlc
    # staruml
    # prismlauncher
    # tokei
    # yamlfmt
    # minikube
    # telegram-desktop
    # fio
    # kubectl-cnpg
    # vscode
    nixos-unstable.google-chrome
    moodle-dl
    nixos-unstable.kotlin-language-server
    nixos-unstable.android-cli

    # managed by t3code
    # nixos-unstable.antigravity-ide
    # nixos-unstable.antigravity-hub
  ];

  environment.systemPackages = [
  ];

  services = {
    restic = {
      backups = {
        netherite = {
          backupPrepareCommand = ''
            #!${pkgs.bash}/bin/bash
            set -euo pipefail
            umask 077

            rm -rf /var/lib/backup
            install -d -m 700 -o root -g root /var/lib/backup
            if [ -f /home/albi/www/sus2/pings.db ]; then
              install -d -m 700 /var/lib/backup/sus2
              ${pkgs.sqlite}/bin/sqlite3 -cmd ".timeout 30000" /home/albi/www/sus2/pings.db ".backup '/var/lib/backup/sus2/pings.db'"
            fi
          '';
          backupCleanupCommand = ''
            #!${pkgs.bash}/bin/bash
            set -euo pipefail
            rm -rf /var/lib/backup
          '';
          paths = [
            "/home/albi/secrets/"
            "/var/lib/backup/"
          ];
          repository = "rest:http://netherite:31415/redstone";
          passwordFile = "/home/albi/secrets/restic.key";
          inhibitsSleep = true;
          initialize = true;
          runCheck = true;
          checkOpts = [
            "--no-lock"
            "--with-cache"
          ];
        };
      };
      server = {
        enable = true;
        appendOnly = true;
        extraFlags = [ "--no-auth" ];
        listenAddress = "100.69.0.4:31415";
      };
    };
  };

  systemd.services.nzxt = {
    description = "NZXT Kraken and Smart Device V1 setup";
    wantedBy = [ "default.target" ];
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = [
        "${pkgs.liquidctl}/bin/liquidctl initialize all"
        "${pkgs.liquidctl}/bin/liquidctl --match Kraken set sync color off"
        "${pkgs.liquidctl}/bin/liquidctl --match Smart set led color off"
      ];
    };
  };

  # fix trident z rgb for openrgb https://reddit.com/r/OpenRGB/comments/n8xwju
  boot.kernelParams = [
    "acpi_enforce_resources=lax"
  ];
  services.hardware.openrgb = {
    enable = true;
    motherboard = "amd";
    package = pkgs.openrgb-with-all-plugins;
  };

  # https://nixos.wiki/wiki/Nvidia
  hardware.graphics.enable = true;
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    powerManagement.finegrained = false;
    open = false;
  };

  home-manager.users.albi = { ... }: {
    home.file.".config/hypr/host.lua".text = ''
      hl.config{input={kb_options='grp:win_space_toggle,caps:swapescape'}}
    '';
  };
}
