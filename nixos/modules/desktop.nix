# Full workstation desktop: builds on `./desktop-min.nix` and adds
# heavy GUI apps, browsers, agent skills sync, and the `deploy` CLI.
{
  lib,
  pkgs,
  inputs,
  nixos-unstable,
  config,
  ...
}:
{
  imports = [
    ./desktop-min.nix
    ./agents.nix
    ./deploy.nix
  ];

  programs.java.enable = true;
  programs.kdeconnect.enable = true; # phone link
  programs.seahorse.enable = true; # gnome encryption key and password manager
  programs.wireshark.enable = true; # network protocol analyzer
  services.printing.enable = true;
  services.udev.packages = [ pkgs.headsetcontrol ];

  environment.systemPackages = with pkgs; [
    dconf-editor
    freeze # code screenshots cli
    gparted # disk partitioner
    hyprls # hyprland language server
    imagemagick # 'convert' command for images
    kdePackages.qtdeclarative # qmlls
    quickshell
    vscode
  ];

  users.users.albi.packages = with pkgs; [
    appimage-run # `appimage-run Fortnite.AppImage`
    beeper # all your chats in one app
    gnome-disk-utility # disk manager
    headsetcontrol # arctis nova 7 battery check
    kdePackages.kolourpaint # ms paint but linux
    kdePackages.kruler # screen ruler
    obsidian # notes
    qalculate-qt # unit-aware calculator
    remmina # remote desktop client
    (
      if config.networking.hostName != "redstone" then
        sioyek # fancy pdf reader
      else
        # HACK: fix Qt OpenGL context creation on Wayland (redstone-only issue)
        pkgs.symlinkJoin {
          name = "sioyek-wrapped";
          paths = [ nixos-unstable.sioyek ];
          buildInputs = [ pkgs.makeWrapper ];
          postBuild = ''
            wrapProgram $out/bin/sioyek \
              --set QT_QPA_PLATFORM xcb \
              --prefix LD_LIBRARY_PATH : ${
                lib.makeLibraryPath [
                  pkgs.libGL
                  pkgs.libglvnd
                ]
              }
          '';
        }
    )
    thunderbird # email client
    totem # videos
    wezterm # terminal emulator
    inputs.zen-browser.packages."${stdenv.hostPlatform.system}".default # firefox fork
    inputs.helium-browser.packages."${stdenv.hostPlatform.system}".default # chromium fork
  ];
}
