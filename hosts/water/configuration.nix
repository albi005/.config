{
  pkgs,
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
    hostName = "water";
    networkmanager.wifi.macAddress = "permanent";
  };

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

  boot.supportedFilesystems = [ "apfs" ];

  # use function keys instead of media keys by default
  # https://wiki.archlinux.org/title/Apple_Keyboard
  boot.extraModprobeConfig = ''
    options hid_apple fnmode=2
  '';

  home-manager.users.albi = { ... }: {
    home.file.".config/hypr/host.lua".text = ''
      hl.config{input={kb_options='caps:swapescape'}}
      -- `kb_options = 'grp:win_space_toggle'` is supposed to do this but doesn't work on mac
      hl.bind('SUPER + SPACE', hl.dsp.exec_cmd'hyprctl switchxkblayout apple-inc.-apple-internal-keyboard-/-trackpad next')
    '';
  };
}
