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
    ../../modules/cloudflared.nix
    ../../modules/nix-sharing.nix
  ];

  # Tighter GC for water's 128 GB NixOS partition.
  programs.nh.clean.extraArgs = "--keep 3 --keep-since 7d";
  nix.settings.min-free = 5 * 1024 * 1024 * 1024;
  nix.settings.max-free = 12 * 1024 * 1024 * 1024;
  boot.loader.systemd-boot.configurationLimit = 5;

  networking = {
    hostName = "water"; # Define your hostname.
    networkmanager.wifi.macAddress = "permanent";
    # networkmanager.enable = lib.mkForce false; # wifi driver no longer supported omegalul
    # wireless.iwd.enable = false; # no deps wifi daemon
  };

  # virtualisation.docker.enable = true;

  services.postgresql = {
    # enable = true;
    enableTCPIP = true;
    ensureDatabases = [ "albi" ];
    ensureUsers = [
      {
        name = "albi";
        ensureDBOwnership = true;
      }
    ];
    package = pkgs.postgresql_18_jit;
  };

  # virtualisation.oci-containers = {
  #   backend = "docker";
  #   containers = {
  #     dfv = {
  #       image = "mcr.microsoft.com/mssql/server:2022-latest";
  #       volumes = [
  #         "/var/lib/dfvdb/data:/var/opt/mssql/data"
  #         "/var/lib/dfvdb/log:/var/opt/mssql/log"
  #         "/var/lib/dfvdb/secrets:/var/opt/mssql/secrets"
  #       ];
  #       user = "root";
  #       environment = {
  #         ACCEPT_EULA = "Y";
  #         MSSQL_SA_PASSWORD = "<YourStrong!Passw0rd>";
  #       };
  #       ports = [ "1433:1433" ];
  #     };
  #   };
  # };

  boot.supportedFilesystems = [ "apfs" ];

  environment.systemPackages = with pkgs; [
    # jetbrains.idea-ultimate
    # jetbrains.rider
    # nixos-unstable.jetbrains.rider
    # jetbrains.webstorm
    # prisma
  ];

  # use function keys instead of media keys by default
  # https://wiki.archlinux.org/title/Apple_Keyboard
  boot.extraModprobeConfig = ''
    options hid_apple fnmode=2
  '';

  # Ensure Bluetooth isn't left soft-blocked by rfkill (e.g. restored from
  # /var/lib/systemd/rfkill); bluez/bluetuith cannot clear rfkill soft-blocks
  # on their own and fail with 0x03.
  systemd.services.unblock-bluetooth = {
    description = "Unblock Bluetooth rfkill soft-block";
    after = [
      "bluetooth.service"
      "systemd-rfkill.service"
    ];
    wantedBy = [
      "bluetooth.target"
      "multi-user.target"
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.util-linux}/bin/rfkill unblock bluetooth";
    };
  };

  home-manager.users.albi = { ... }: {
    home.file.".config/hypr/host.lua".text = ''
      hl.config{input={kb_options='caps:swapescape'}}
      -- `kb_options = 'grp:win_space_toggle'` is supposed to do this but doesn't work on mac
      hl.bind('SUPER + SPACE', hl.dsp.exec_cmd'hyprctl switchxkblayout apple-inc.-apple-internal-keyboard-/-trackpad next')
    '';
  };
}
