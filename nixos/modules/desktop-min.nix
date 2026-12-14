# Minimal Wayland / Hyprland desktop environment:
# compositor, login manager, audio, Bluetooth, theming, fonts, and core GUI tools.
# Import this directly for a lean desktop, or import `./desktop.nix` for the full workstation suite.
{
  lib,
  pkgs,
  nixos-2505,
  inputs,
  config,
  ...
}:
let
  nixosConfig = config;
in
{
  imports = [
    inputs.stylix.nixosModules.stylix
  ];

  # Display manager & Wayland compositor
  services.displayManager.ly.enable = true;
  programs.hyprland = {
    enable = true;
    # UWSM provides the .desktop session started by the display manager and manages systemd session units.
    # https://wiki.hypr.land/Useful-Utilities/Systemd-start/#uwsm
    withUWSM = true;
  };

  # Prevent `nixos-rebuild switch` / `comin` from tearing down the active Wayland session.
  systemd.user.services."wayland-session-bindpid@" = {
    overrideStrategy = "asDropin";
    restartIfChanged = false;
  };

  # Make Electron apps use Wayland natively.
  # https://wiki.hypr.land/Nix/Hyprland-on-NixOS/
  environment.sessionVariables.NIXOS_OZONE_WL = "1";

  # Desktop plumbing & hardware
  hardware.bluetooth.enable = true; # manage with bluetuith
  hardware.i2c.enable = true;
  programs.dconf.enable = true;
  security.polkit.enable = true;
  services.comin.desktop.enable = true; # desktop notifications on comin deploys
  services.gnome.gnome-keyring.enable = true;
  services.gvfs.enable = true;
  services.upower.enable = true; # required by ags battery widget

  # Audio (PipeWire)
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    jack.enable = true;
  };

  environment.systemPackages = with pkgs; [
    # Pinned to nixos-2505: gjs >= 1.86 / GIRepository 3.0 in 25.11+ breaks ags_1
    # at runtime (`Repository.prepend_search_path is not a function`).
    # TODO: Remove nixos-2505 input once migrated off ags_1 (e.g. to quickshell).
    (nixos-2505.ags_1.overrideAttrs (old: {
      # https://github.com/NixOS/nixpkgs/issues/306446#issuecomment-2081540768
      buildInputs = old.buildInputs ++ [ libdbusmenu-gtk3 ];
    }))
    brightnessctl # brightnessctl s 50
    cliphist # wayland clipboard manager with multimedia support
    dunst # notification daemon
    glib # gsettings
    grimblast # hyprland screenshot tool
    hyprpaper # wallpaper daemon
    hyprpicker # color picker
    libcanberra-gtk3 # used by alacritty to play bell sound
    libdbusmenu-gtk3 # needed by ags
    libnotify # used by apps to send desktop notifications
    lxqt.lxqt-policykit # polkit authentication agent
    nwg-look # gtk theme config gui
    pavucontrol # audio volume / device control
    playerctl # media player controller
    rofi # clipboard picker / menu
    waybar # top bar
    wl-clipboard # wayland copy/paste CLI
  ];

  users.users.albi.packages = with pkgs; [
    alacritty # terminal emulator
    albert # spotlight-style app launcher
    bluetuith # bluetooth manager tui
    desktop-file-utils
    file-roller # archive manager
    loupe # image viewer
    nemo-with-extensions # file manager
    wofi-emoji # emoji selector
  ];

  home-manager.users.albi =
    { ... }:
    {
      programs.fuzzel.enable = true;

      # Host-specific Hyprland overrides imported by hyprland.lua (empty by default).
      home.file.".config/hypr/host.lua".text = lib.mkDefault "";

      # https://wiki.hypr.land/Configuring/Start/#autocompletions
      home.file.".config/.luarc.json".text = ''
        {
          "workspace": {
            "library": [
              "${nixosConfig.programs.hyprland.package}/share/hypr/stubs"
            ]
          }
        }
      '';
    };

  # Theming (Stylix + Catppuccin Mocha)
  # https://nix-community.github.io/stylix/configuration.html
  stylix = {
    enable = true;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/catppuccin-mocha.yaml";
    polarity = "dark";
    # Avoid the stylix gtksourceview overlay, which changes gtksourceview4's
    # output hash and cascades into cache misses (inkscape, catppuccin-cursors).
    targets.gtksourceview.enable = false;
    fonts = {
      serif = {
        package = pkgs.roboto-serif;
        name = "Roboto Serif";
      };
      sansSerif = {
        package = pkgs.cantarell-fonts;
        name = "Cantarell";
      };
      monospace = {
        package = pkgs.cascadia-code;
        name = "Cascadia Code";
      };
    };
    cursor = {
      package = pkgs.catppuccin-cursors.mochaLight;
      name = "catppuccin-mocha-light-cursors";
      size = 24;
    };
    image = config.lib.stylix.pixel "base00";
  };

  home-manager.sharedModules = [
    {
      stylix.targets.hyprpaper.enable = true;
      services.hyprpaper.enable = true;
    }
  ];

  fonts = {
    enableDefaultPackages = true;
    packages = with pkgs; [
      cantarell-fonts # GNOME font
      cascadia-code
      corefonts
      nerd-fonts.caskaydia-cove
      nerd-fonts.symbols-only
      roboto
      roboto-slab
      vista-fonts # calibri
    ];
  };
}
