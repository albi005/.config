{
  lib,
  pkgs,
  config,
  ...
}:
let
  nixosConfig = config;

  jbProjects = pkgs.writeScriptBin "jb-projects" ''
    #!${pkgs.python3}/bin/python3
    import glob
    import json
    import os
    import shutil
    import subprocess
    import sys
    import xml.etree.ElementTree as ET

    HOME = os.path.expanduser("~")
    CONFIG_DIR = os.environ.get("XDG_CONFIG_HOME", os.path.join(HOME, ".config"))
    DATA_DIR = os.environ.get("XDG_DATA_HOME", os.path.join(HOME, ".local", "share"))

    PRODUCT_MAP = [
        ("Rider", ("Rider", "rider")),
        ("WebStorm", ("WebStorm", "webstorm")),
        ("IntelliJIdea", ("IntelliJ IDEA", "idea")),
        ("IdeaIC", ("IntelliJ IDEA", "idea")),
        ("PyCharm", ("PyCharm", "pycharm")),
        ("CLion", ("CLion", "clion")),
        ("GoLand", ("GoLand", "goland")),
        ("RustRover", ("RustRover", "rustrover")),
        ("DataGrip", ("DataGrip", "datagrip")),
        ("PhpStorm", ("PhpStorm", "phpstorm")),
        ("AndroidStudio", ("Android Studio", "studio")),
        ("RubyMine", ("RubyMine", "rubymine")),
    ]


    def identify_product(dir_name: str) -> tuple[str, str]:
        for prefix, info in PRODUCT_MAP:
            if dir_name.startswith(prefix):
                return info
        return (dir_name, dir_name.lower())


    def expand_path(raw: str) -> str:
        return os.path.normpath(raw.replace("$USER_HOME$", HOME))


    def display_path(path: str) -> str:
        if path == HOME or path.startswith(HOME + os.sep):
            return "~" + path[len(HOME) :]
        return path


    def load_toolbox_launchers() -> dict[str, str]:
        launchers: dict[str, str] = {}
        scripts_dir = os.path.join(DATA_DIR, "JetBrains", "Toolbox", "scripts")
        if os.path.isdir(scripts_dir):
            for entry in os.listdir(scripts_dir):
                full = os.path.join(scripts_dir, entry)
                if os.path.isfile(full) and os.access(full, os.X_OK):
                    launchers[entry.lower()] = full

        state_candidates = [
            os.path.join(DATA_DIR, "JetBrains", "Toolbox", "state.json"),
            os.path.join(CONFIG_DIR, "JetBrains", "Toolbox", "state.json"),
        ]
        for state_file in state_candidates:
            if not os.path.isfile(state_file):
                continue
            try:
                with open(state_file, "r", encoding="utf-8") as fh:
                    data = json.load(fh)
            except (OSError, ValueError):
                continue
            for tool in data.get("tools", []):
                install_loc = tool.get("installLocation") or ""
                launch_cmd = tool.get("launchCommand") or ""
                tool_id = (tool.get("toolId") or tool.get("displayName") or "").lower()
                if install_loc and launch_cmd:
                    exe = os.path.join(install_loc, launch_cmd)
                    if os.path.isfile(exe):
                        for prefix, (_, cmd) in PRODUCT_MAP:
                            if prefix.lower() in tool_id or cmd in tool_id:
                                launchers.setdefault(cmd, exe)
        return launchers


    def collect_projects() -> list[dict]:
        projects: dict[tuple[str, str], dict] = {}
        jb_root = os.path.join(CONFIG_DIR, "JetBrains")
        patterns = [
            os.path.join(jb_root, "*", "options", "recentProjects.xml"),
            os.path.join(jb_root, "*", "options", "recentSolutions.xml"),
        ]
        for pattern in patterns:
            for xml_path in glob.glob(pattern):
                ide_dir = os.path.basename(os.path.dirname(os.path.dirname(xml_path)))
                ide_label, ide_cmd = identify_product(ide_dir)
                try:
                    tree = ET.parse(xml_path)
                    root = tree.getroot()
                except (OSError, ET.ParseError):
                    continue

                found_map = False
                for opt in root.findall(".//option[@name='additionalInfo']"):
                    for entry in opt.findall("./map/entry"):
                        key = entry.attrib.get("key")
                        if not key:
                            continue
                        found_map = True
                        path = expand_path(key)
                        ts = 0
                        for ts_name in ("activationTimestamp", "projectOpenTimestamp"):
                            ts_el = entry.find(f".//option[@name='{ts_name}']")
                            if ts_el is not None and ts_el.attrib.get("value", "").isdigit():
                                ts = max(ts, int(ts_el.attrib["value"]))
                        name = os.path.basename(path.rstrip(os.sep)) or path
                        dedup_key = (path, ide_cmd)
                        prev = projects.get(dedup_key)
                        if prev is None or ts >= prev["ts"]:
                            projects[dedup_key] = {
                                "name": name,
                                "path": path,
                                "ide_label": ide_label,
                                "ide_cmd": ide_cmd,
                                "ts": ts,
                            }

                if not found_map:
                    for opt in root.findall(".//option[@name='recentPaths']/list/option"):
                        val = opt.attrib.get("value")
                        if not val:
                            continue
                        path = expand_path(val)
                        name = os.path.basename(path.rstrip(os.sep)) or path
                        dedup_key = (path, ide_cmd)
                        projects.setdefault(
                            dedup_key,
                            {
                                "name": name,
                                "path": path,
                                "ide_label": ide_label,
                                "ide_cmd": ide_cmd,
                                "ts": 0,
                            },
                        )

        return sorted(
            projects.values(),
            key=lambda p: (-p["ts"], p["name"].lower(), p["ide_label"].lower()),
        )


    def notify(summary: str, body: str) -> None:
        notify_bin = "${pkgs.libnotify}/bin/notify-send"
        subprocess.run([notify_bin, "-a", "jb-projects", summary, body], check=False)


    def main() -> int:
        projects = collect_projects()
        if "--list" in sys.argv[1:]:
            for p in projects:
                print(f"{p['name']}\t{p['ide_label']}\t{display_path(p['path'])}")
            return 0

        if not projects:
            notify("JetBrains Projects", "No recent JetBrains projects found.")
            return 0

        lines = [
            f"{p['name']}  [{p['ide_label']}]  {display_path(p['path'])}"
            for p in projects
        ]
        line_map = dict(zip(lines, projects))

        vicinae = shutil.which("vicinae") or "${pkgs.vicinae}/bin/vicinae"
        proc = subprocess.run(
            [
                vicinae,
                "dmenu",
                "--placeholder",
                "jb — Open JetBrains project...",
                "--navigation-title",
                "JetBrains Projects",
            ],
            input="\n".join(lines),
            text=True,
            capture_output=True,
            check=False,
        )
        choice = proc.stdout.strip()
        if not choice or choice not in line_map:
            return 0

        picked = line_map[choice]
        toolbox_launchers = load_toolbox_launchers()
        exe = shutil.which(picked["ide_cmd"]) or toolbox_launchers.get(picked["ide_cmd"])

        if exe:
            subprocess.Popen(
                [exe, picked["path"]],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return 0

        terminal = os.environ.get("TERMINAL") or shutil.which("alacritty")
        if terminal and os.path.isdir(picked["path"]):
            notify(
                f"{picked['ide_label']} not installed",
                f"Opening {display_path(picked['path'])} in {os.path.basename(terminal)}",
            )
            subprocess.Popen(
                [terminal, "--working-directory", picked["path"]],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        else:
            notify(
                f"{picked['ide_label']} not installed",
                f"Selected {picked['name']} ({display_path(picked['path'])})",
            )
        return 0


    if __name__ == "__main__":
        sys.exit(main())
  '';
in
{
  imports = [
    ./hypr-extras.nix
  ];

  # Core Hyprland + UWSM + PipeWire + Polkit + UPower session plumbing
  programs.dconf.enable = true;
  programs.hyprland = {
    enable = true;
    withUWSM = true;
  };
  security.polkit.enable = true;
  security.polkit.enablePkexecWrapper = true;
  services.upower.enable = true;

  # Prevent `nixos-rebuild switch` from tearing down the active Wayland session
  systemd.user.services."wayland-session-bindpid@" = {
    overrideStrategy = "asDropin";
    restartIfChanged = false;
  };

  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  # Make Electron / Chromium apps use native Wayland
  environment.sessionVariables.NIXOS_OZONE_WL = "1";

  # Stylix for fonts, cursor, terminals/editors, hyprpaper, hyprlock, and Vicinae;
  # GTK and Qt dark theming are configured declaratively via Home Manager below.
  stylix = {
    enable = true;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/catppuccin-mocha.yaml";
    polarity = "dark";
    targets.gtksourceview.enable = false;
    targets.gtk.enable = false;
    targets.qt.enable = false;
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

  fonts = {
    enableDefaultPackages = true;
    packages = with pkgs; [
      cantarell-fonts
      cascadia-code
      nerd-fonts.caskaydia-cove
      nerd-fonts.symbols-only
      roboto
      roboto-serif
      roboto-slab
    ];
  };

  environment.systemPackages = with pkgs; [
    adw-gtk3
    papirus-icon-theme
    adwaita-icon-theme
    hicolor-icon-theme
    adwaita-qt
    adwaita-qt6
    brightnessctl
    glib
    grimblast
    hyprpaper
    hyprpicker
    jbProjects
    libcanberra-gtk3
    libnotify
    pavucontrol
    playerctl
    wl-clipboard
  ];

  home-manager.users.albi =
    {
      pkgs,
      ...
    }:
    {
      stylix.targets = {
        gtk.enable = false;
        qt.enable = false;
        swaync.enable = false;
        hyprpaper.enable = true;
      };

      services.hyprpaper.enable = true;
      services.hyprpolkitagent.enable = true;

      # Host-specific Hyprland overrides imported at the end of hyprland.lua
      home.file.".config/hypr/host.lua".text = lib.mkDefault "";

      # Hyprland Lua LSP completions
      home.file.".config/.luarc.json".text = ''
        {
          "workspace": {
            "library": [
              "${nixosConfig.programs.hyprland.package}/share/hypr/stubs"
            ]
          }
        }
      '';

      # Native declarative dark theming (GTK3/GTK4 + dconf + Qt5/Qt6)
      gtk = {
        enable = true;
        theme = {
          name = "adw-gtk3-dark";
          package = pkgs.adw-gtk3;
        };
        iconTheme = {
          name = "Papirus-Dark";
          package = pkgs.papirus-icon-theme;
        };
        gtk3.extraConfig.gtk-application-prefer-dark-theme = true;
        gtk4.theme = null;
        gtk4.extraConfig.gtk-application-prefer-dark-theme = true;
      };

      dconf.settings."org/gnome/desktop/interface" = {
        color-scheme = "prefer-dark";
        gtk-theme = "adw-gtk3-dark";
        icon-theme = "Papirus-Dark";
      };

      qt = {
        enable = true;
        platformTheme.name = "adwaita";
        style.name = "adwaita-dark";
      };

      # Minimal bespoke Quickshell bar (config lives in xdg-config-home/quickshell/shell.qml)
      programs.quickshell = {
        enable = true;
        systemd = {
          enable = true;
          target = "graphical-session.target";
        };
      };

      systemd.user.services.quickshell = {
        Unit = {
          PartOf = [ "graphical-session.target" ];
          ConditionEnvironment = "WAYLAND_DISPLAY";
        };
        Service.RestartSec = 1;
      };

      # SwayNC 0.12.6 — Catppuccin Mocha notifications & right-side control center
      services.swaync = {
        enable = true;
        settings = {
          positionX = "right";
          positionY = "top";
          layer = "overlay";
          control-center-layer = "top";
          layer-shell = true;
          cssPriority = "user";
          ignore-gtk-theme = true;
          control-center-margin-top = 8;
          control-center-margin-bottom = 8;
          control-center-margin-right = 8;
          control-center-margin-left = 0;
          control-center-width = 380;
          control-center-height = 640;
          fit-to-screen = false;
          notification-window-width = 360;
          notification-2fa-action = true;
          notification-inline-replies = false;
          notification-icon-size = 48;
          notification-body-image-height = 120;
          notification-body-image-width = 220;
          notification-grouping = true;
          relative-timestamps = true;
          timeout = 6;
          timeout-low = 4;
          timeout-critical = 0;
          transition-time = 150;
          hide-on-clear = false;
          hide-on-action = true;
          keyboard-shortcuts = true;
          image-visibility = "when-available";
          text-empty = "All caught up";
          widgets = [
            "inhibitors"
            "title"
            "dnd"
            "mpris"
            "volume"
            "notifications"
          ];
          widget-config = {
            inhibitors = {
              text = "Inhibitors";
              button-text = "Clear";
              clear-all-button = true;
            };
            title = {
              text = "Notifications";
              clear-all-button = true;
              button-text = "Clear";
            };
            dnd = {
              text = "Do Not Disturb";
            };
            mpris = {
              image-size = 64;
              image-radius = 8;
              autohide = true;
              show-album-art = "always";
              loop-carousel = false;
            };
            volume = {
              label = "󰕾";
              show-per-app = false;
            };
            notifications = {
              vexpand = true;
            };
          };
        };
        style = ''
          :root {
            --cc-bg: rgba(30, 30, 46, 0.94);
            --noti-border-color: #45475a;
            --noti-bg: 30, 30, 46;
            --noti-bg-alpha: 0.95;
            --noti-bg-darker: #181825;
            --noti-bg-hover: #313244;
            --noti-bg-focus: rgba(69, 71, 90, 0.65);
            --noti-close-bg: #313244;
            --noti-close-bg-hover: #45475a;
            --text-color: #cdd6f4;
            --text-color-disabled: #6c7086;
            --bg-selected: #89b4fa;
            --border: 1px solid #45475a;
            --border-radius: 10px;
            --notification-icon-size: 48px;
            --font-size-summary: 14px;
            --font-size-body: 13px;
          }

          * {
            font-family: "Cantarell", "Cascadia Code", sans-serif;
          }

          notificationwindow, blankwindow, .blank-window, .floating-notifications {
            background: transparent;
          }

          .control-center {
            background: var(--cc-bg);
            color: var(--text-color);
            border: 1px solid #45475a;
            border-radius: 12px;
            padding: 6px;
          }

          .control-center .control-center-list {
            background: transparent;
          }

          .control-center .control-center-list-placeholder {
            color: #6c7086;
            font-size: 13px;
          }

          .notification-row {
            background: none;
            outline: none;
          }

          .notification-row .notification-background {
            padding: 4px 8px;
          }

          .notification-row .notification-background .notification {
            background: rgba(30, 30, 46, 0.96);
            border: 1px solid #45475a;
            border-radius: var(--border-radius);
            padding: 0;
          }

          .notification-row .notification-background .notification.critical {
            border-color: #f38ba8;
          }

          .notification-row .notification-background .notification .notification-default-action {
            padding: 8px 10px;
            background: transparent;
            border: none;
            color: var(--text-color);
            border-radius: var(--border-radius);
          }

          .notification-row .notification-background .notification .notification-default-action:hover {
            background: #313244;
          }

          .notification-row .notification-background .notification .notification-default-action .notification-content .image {
            -gtk-icon-size: var(--notification-icon-size);
            border-radius: 8px;
            margin: 2px 10px 2px 2px;
          }

          .notification-row .notification-background .notification .notification-default-action .notification-content .text-box .summary {
            font-size: var(--font-size-summary);
            font-weight: 700;
            color: #cdd6f4;
          }

          .notification-row .notification-background .notification .notification-default-action .notification-content .text-box .time {
            font-size: 11px;
            font-weight: 500;
            color: #a6adc8;
            margin-right: 26px;
          }

          .notification-row .notification-background .notification .notification-default-action .notification-content .text-box .body {
            font-size: var(--font-size-body);
            color: #bac2de;
          }

          .notification-row .notification-background .notification .notification-action > button {
            background: #313244;
            color: #cdd6f4;
            border: 1px solid #45475a;
            border-radius: 8px;
            padding: 4px 10px;
          }

          .notification-row .notification-background .notification .notification-action > button:hover {
            background: #45475a;
          }

          .close-button {
            background: #313244;
            color: #cdd6f4;
            border: none;
            border-radius: 100%;
            margin-top: 6px;
            margin-right: 6px;
            min-width: 22px;
            min-height: 22px;
          }

          .close-button:hover {
            background: #f38ba8;
            color: #11111b;
          }

          .widget {
            margin: 6px;
            padding: 8px 10px;
            border-radius: 10px;
            background: #181825;
            border: 1px solid #313244;
          }

          .widget-title {
            background: transparent;
            border: none;
            padding: 4px 8px;
          }

          .widget-title > label {
            font-size: 15px;
            font-weight: 700;
            color: #cdd6f4;
          }

          .widget-title > button {
            background: #313244;
            color: #cdd6f4;
            border: 1px solid #45475a;
            border-radius: 8px;
            padding: 4px 10px;
            font-size: 12px;
          }

          .widget-title > button:hover {
            background: #45475a;
          }

          .widget-dnd label {
            font-size: 13px;
            font-weight: 600;
            color: #cdd6f4;
          }

          .widget-dnd switch {
            background: #313244;
            border: 1px solid #45475a;
            border-radius: 12px;
          }

          .widget-dnd switch:checked {
            background: #cba6f7;
            border-color: #cba6f7;
          }

          .widget-dnd switch slider {
            background: #cdd6f4;
            border-radius: 100%;
          }

          .widget-mpris {
            padding: 0;
            background: transparent;
            border: none;
          }

          .widget-mpris .widget-mpris-player {
            margin: 4px 0;
            background: #181825;
            border: 1px solid #313244;
            border-radius: 10px;
            box-shadow: none;
          }

          .widget-mpris .widget-mpris-player .mpris-overlay {
            padding: 10px;
            background-color: rgba(24, 24, 37, 0.78);
          }

          .widget-mpris .widget-mpris-player .mpris-overlay .widget-mpris-title {
            font-size: 13px;
            font-weight: 700;
            color: #cdd6f4;
          }

          .widget-mpris .widget-mpris-player .mpris-overlay .widget-mpris-subtitle {
            font-size: 12px;
            color: #a6adc8;
          }

          .widget-volume {
            font-family: "Cascadia Code", sans-serif;
            font-size: 14px;
            color: #89b4fa;
          }

          .widget-volume scale trough {
            background: #313244;
            border-radius: 6px;
            min-height: 6px;
          }

          .widget-volume scale highlight {
            background: #89b4fa;
            border-radius: 6px;
          }

          .widget-volume scale slider {
            background: #cdd6f4;
            border-radius: 100%;
            min-width: 14px;
            min-height: 14px;
          }
        '';
      };

      # Vicinae 0.30.0 — Stylix 26.11 automatically themes it in Catppuccin Mocha
      programs.vicinae = {
        enable = true;
        systemd = {
          enable = true;
          autoStart = true;
        };
        settings = {
          close_on_focus_loss = true;
          launcher_window.layer_shell.enabled = true;
        };
      };

      # Register jb-projects as a native Vicinae script command as well as SUPER + P
      xdg.dataFile."vicinae/scripts/jb-projects.sh" = {
        executable = true;
        text = ''
          #!/usr/bin/env bash
          # @vicinae.schemaVersion 1
          # @vicinae.title JetBrains Projects
          # @vicinae.mode silent
          # @vicinae.keywords ["jb", "rider", "webstorm", "idea", "project"]
          # @vicinae.description Open a recent JetBrains project via Vicinae dmenu

          exec ${jbProjects}/bin/jb-projects
        '';
      };
    };
}
