{
  lib,
  pkgs,
  config,
  ...
}:
let
  isLaptop = config.networking.hostName == "water";

  hyprctl = "${config.programs.hyprland.package}/bin/hyprctl";
  dpmsOn = ''${hyprctl} dispatch "hl.dsp.dpms('enable')"'';
  dpmsOff = ''${hyprctl} dispatch "hl.dsp.dpms('disable')"'';
  hyprlockBin = "${pkgs.hyprlock}/bin/hyprlock";
  pidof = "${pkgs.procps}/bin/pidof";
  loginctl = "${pkgs.systemd}/bin/loginctl";
  systemctl = "${pkgs.systemd}/bin/systemctl";
  brightnessctl = "${pkgs.brightnessctl}/bin/brightnessctl";

  imgopt = pkgs.stdenvNoCC.mkDerivation {
    pname = "imgopt";
    version = "0.1.0";
    dontUnpack = true;

    nativeBuildInputs = [
      pkgs.wrapGAppsHook3
      pkgs.gobject-introspection
    ];

    buildInputs = [
      pkgs.gtk3
      pkgs.gdk-pixbuf
      pkgs.librsvg
      (pkgs.python3.withPackages (ps: [
        ps.pillow
        ps.pygobject3
        ps.pycairo
      ]))
    ];

    installPhase = ''
      install -Dm755 ${./imgopt.py} $out/bin/imgopt
    '';

    preFixup = ''
      gappsWrapperArgs+=(
        --prefix PATH : ${
          lib.makeBinPath [
            pkgs.wl-clipboard
            pkgs.libnotify
            pkgs.grim
            pkgs.slurp
          ]
        }
      )
    '';
  };
in
{
  # PAM service is required for hyprlock to authenticate user passwords on NixOS.
  security.pam.services.hyprlock = { };

  users.users.albi.packages = [
    imgopt
  ];

  home-manager.users.albi =
    { config, ... }:
    let
      c = config.lib.stylix.colors;
    in
    {
      # Use a blurred live screenshot instead of the 1x1 pixel stylix wallpaper,
      # while still inheriting Stylix Catppuccin Mocha colors for background & input-field.
      stylix.targets.hyprlock.image.enable = false;

      programs.hyprlock = {
        enable = true;
        settings = {
          general = {
            hide_cursor = true;
            ignore_empty_input = true;
          };

          animations = {
            enabled = true;
            bezier = "easeOut, 0.22, 1, 0.36, 1";
            animation = [
              "fadeIn, 1, 2, easeOut"
              "fadeOut, 1, 2, easeOut"
              "inputFieldDots, 1, 1.5, easeOut"
            ];
          };

          background = {
            monitor = "";
            path = "screenshot";
            blur_passes = 3;
            blur_size = 6;
            brightness = 0.72;
            vibrancy = 0.15;
          };

          input-field = {
            monitor = "";
            size = "260, 44";
            outline_thickness = 2;
            dots_size = 0.28;
            dots_spacing = 0.25;
            dots_center = true;
            rounding = 10;
            fade_on_empty = true;
            placeholder_text = "<i>Password...</i>";
            fail_text = "<i>$FAIL ($ATTEMPTS)</i>";
            position = "0, -110";
            halign = "center";
            valign = "center";
          };

          label = [
            {
              monitor = "";
              text = "$TIME";
              color = "rgb(${c.base05})";
              font_size = 72;
              font_family = "Cascadia Code Bold";
              position = "0, 110";
              halign = "center";
              valign = "center";
            }
            {
              monitor = "";
              text = "cmd[update:60000] date '+%A, %B %d'";
              color = "rgb(${c.base04})";
              font_size = 16;
              font_family = "Cantarell";
              position = "0, 35";
              halign = "center";
              valign = "center";
            }
            {
              monitor = "";
              text = "$LAYOUT";
              color = "rgb(${c.base03})";
              font_size = 12;
              font_family = "Cascadia Code";
              position = "0, -165";
              halign = "center";
              valign = "center";
            }
          ];
        };
      };

      services.hypridle = {
        enable = true;
        settings = {
          general = {
            lock_cmd = "${pidof} hyprlock || ${hyprlockBin}";
            before_sleep_cmd = "${loginctl} lock-session";
            after_sleep_cmd = dpmsOn;
            ignore_dbus_inhibit = false;
            ignore_systemd_inhibit = false;
          };

          listener =
            if isLaptop then
              [
                {
                  timeout = 180;
                  on-timeout = "${brightnessctl} -s set 20%";
                  on-resume = "${brightnessctl} -r";
                }
                {
                  timeout = 300;
                  on-timeout = "${loginctl} lock-session";
                }
                {
                  timeout = 360;
                  on-timeout = dpmsOff;
                  on-resume = "${dpmsOn} && ${brightnessctl} -r";
                }
                {
                  timeout = 900;
                  on-timeout = "${systemctl} suspend";
                }
              ]
            else
              [
                # Desktops (redstone / netherite) lock and power off displays only;
                # never auto-suspend so Jellyfin, restic, builders, and T3 Code stay up.
                {
                  timeout = 600;
                  on-timeout = "${loginctl} lock-session";
                }
                {
                  timeout = 900;
                  on-timeout = dpmsOff;
                  on-resume = dpmsOn;
                }
              ];
        };
      };
    };
}
