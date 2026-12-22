{
  pkgs,
  lib,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/base.nix
    ../../modules/server-only.nix
  ];

  networking.hostName = "slime";
  networking.firewall.enable = lib.mkForce false;

  users.users.a = {
    isNormalUser = true;
    createHome = false;
  };

  virtualisation.oci-containers = {
    backend = "docker";
    containers = {
      dfv = {
        image = "mcr.microsoft.com/mssql/server:2022-CU28-GDR1-ubuntu-22.04@sha256:aa8b3d8c1fcfbc2613c30c9f47df4cdb83cca7d1af3793809be23d9268dc8aff";
        volumes = [
          "/var/lib/dfvdb/data:/var/opt/mssql/data"
          "/var/lib/dfvdb/log:/var/opt/mssql/log"
          "/var/lib/dfvdb/secrets:/var/opt/mssql/secrets"
        ];
        user = "root";
        environment = {
          ACCEPT_EULA = "Y";
          # MSSQL_SA_PASSWORD = "";
        };
        ports = [ "1433:1433" ];
      };
    };
  };
  systemd.services.docker-dfv = {
    wants = [ "tailscaled.service" ];
    after = [ "tailscaled.service" ];
  };

  services = {
    restic = {
      backups = {
        iron = {
          backupPrepareCommand = ''
            #!${pkgs.bash}/bin/bash
            set -euo pipefail

            sa_pw_file="/home/albi/secrets/mssql-sa-password"
            if [ -r "$sa_pw_file" ]; then
              sa_pw="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$sa_pw_file")"
              export SQLCMDPASSWORD="$sa_pw"
            else
              echo "WARNING: $sa_pw_file not found; falling back to default placeholder password (migrate SA password into $sa_pw_file)" >&2
              export SQLCMDPASSWORD='<YourStrong!Passw0rd>'
            fi
            ${pkgs.sqlcmd}/bin/sqlcmd -S 100.67.9.2 -U sa -b \
              -Q "BACKUP DATABASE DFV9_2016_08_30 TO DISK = '/var/opt/mssql/data/DFV9_2016_08_30.bak' WITH INIT, COPY_ONLY"
          '';
          paths = [
            "/home/albi/secrets/"
            "/var/lib/dfvdb/data/DFV9_2016_08_30.bak"
            "/shared/Megosztott"
            "/shared/Kozos"
          ];
          repository = "rest:http://iron.tail36baa.ts.net:31415/slime";
          passwordFile = "/home/albi/secrets/restic.key";
          initialize = true;
          runCheck = true;
          checkOpts = [
            "--no-lock"
            "--with-cache"
          ];
        };
      };
    };
  };
  systemd.services.restic-backups-iron = {
    wants = [ "docker-dfv.service" ];
    after = [ "docker-dfv.service" ];
  };

  fileSystems = {
    "/shared/Laptop" = {
      device = "/dev/disk/by-uuid/18086CF45A9D036C";
      fsType = "ntfs-3g";
    };
  };

  # https://wiki.samba.org/index.php/Setting_up_Samba_as_a_Standalone_Server
  services.samba = {
    enable = true;
    settings = {
      Megosztott = {
        path = "/shared/Megosztott";
        "writeable" = "yes";
        "create mask" = "0770";
        "directory mask" = "0770";
      };
      Kozos = {
        path = "/shared/Kozos";
        "writeable" = "yes";
        "create mask" = "0770";
        "directory mask" = "0770";
      };
      Laptop = {
        path = "/shared/Laptop";
        "writeable" = "no";
      };
    };
  };

  power.ups = {
    enable = true;
    ups.main = {
      port = "auto";
      driver = "usbhid-ups";
      description = "The singular PSU connected";
    };
    upsmon.monitor.main = {
      system = "main";
      user = "main";
      passwordFile = "why";
    };
  };

  services.statusApi.enable = true;
  services.statusApi.host = "100.67.9.2";
}
