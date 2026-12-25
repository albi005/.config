{
  lib,
  pkgs,
  config,
  ...
}:
let
  nixosConfig = config;

  jbProjectsScript = pkgs.writeText "jb-projects.py" ''
    #!/usr/bin/env python3
    import json
    import os
    import shutil
    import subprocess
    import sys
    import xml.etree.ElementTree as ET
    from pathlib import Path

    IDE_PREFIXES = [
        ("Rider", "Rider", ["rider", "jetbrains-rider"]),
        ("WebStorm", "WebStorm", ["webstorm", "jetbrains-webstorm"]),
        ("IntelliJIdea", "IntelliJ IDEA", ["idea-ultimate", "idea", "intellij-idea-ultimate"]),
        ("IdeaIC", "IntelliJ IDEA CE", ["idea-community", "idea", "intellij-idea-community"]),
        ("PyCharm", "PyCharm", ["pycharm-professional", "pycharm-community", "pycharm"]),
        ("GoLand", "GoLand", ["goland"]),
        ("CLion", "CLion", ["clion"]),
        ("DataGrip", "DataGrip", ["datagrip"]),
        ("RustRover", "RustRover", ["rustrover"]),
        ("PhpStorm", "PhpStorm", ["phpstorm"]),
        ("AndroidStudio", "Android Studio", ["android-studio"]),
        ("RubyMine", "RubyMine", ["rubymine"]),
    ]


    def notify(summary: str, body: str) -> None:
        notify_bin = shutil.which("notify-send")
        if notify_bin:
            subprocess.run(
                [notify_bin, "-a", "jb-projects", "-t", "3000", summary, body],
                check=False,
            )


    def match_ide(dir_name: str):
        for prefix, label, cmds in IDE_PREFIXES:
            if dir_name.startswith(prefix):
                return label, cmds
        return dir_name, [dir_name.lower()]


    def expand_jb_path(raw: str) -> str:
        home = str(Path.home())
        return raw.replace("$USER_HOME$", home).replace("~", home, 1) if raw.startswith("~") else raw.replace("$USER_HOME$", home)


    def load_toolbox_tools() -> dict:
        """Read JetBrains Toolbox state.json (if present) for IDE launchers."""
        tools = {}
        tb_dir = Path.home() / ".local" / "share" / "JetBrains" / "Toolbox"
        state_file = tb_dir / "state.json"
        if state_file.is_file():
            try:
                data = json.loads(state_file.read_text(encoding="utf-8"))
                for item in data.get("tools", []):
                    name = item.get("displayName") or item.get("toolId") or ""
                    install = item.get("installLocation")
                    launch = item.get("launchCommand")
                    if name and install and launch:
                        exe = str(Path(install) / launch)
                        if os.access(exe, os.X_OK):
                            tools[name.lower()] = exe
            except (OSError, json.JSONDecodeError):
                pass
        scripts_dir = tb_dir / "scripts"
        if scripts_dir.is_dir():
            for script in scripts_dir.iterdir():
                if script.is_file() and os.access(script, os.X_OK):
                    tools.setdefault(script.name.lower(), str(script))
        return tools


    def collect_xml_projects() -> list[dict]:
        jb_cfg = Path.home() / ".config" / "JetBrains"
        if not jb_cfg.is_dir():
            return []

        projects = []
        for ide_dir in sorted(jb_cfg.iterdir()):
            if not ide_dir.is_dir():
                continue
            ide_label, cmds = match_ide(ide_dir.name)
            options_dir = ide_dir / "options"
            if not options_dir.is_dir():
                continue

            for xml_name in ("recentProjects.xml", "recentSolutions.xml"):
                xml_path = options_dir / xml_name
                if not xml_path.is_file():
                    continue
                try:
                    tree = ET.parse(xml_path)
                    root = tree.getroot()
                except (ET.ParseError, OSError):
                    continue

                seen_in_file = set()

                for entry in root.findall(".//option[@name='additionalInfo']/map/entry"):
                    key = entry.attrib.get("key")
                    if not key:
                        continue
                    proj_path = expand_jb_path(key)
                    seen_in_file.add(proj_path)
                    meta = entry.find(".//RecentProjectMetaInfo")
                    ts = 0
                    display_name = ""
                    if meta is not None:
                        display_name = meta.attrib.get("displayName", "").strip()
                        for opt in meta.findall("option"):
                            if opt.attrib.get("name") in ("activationTimestamp", "projectOpenTimestamp"):
                                try:
                                    ts = max(ts, int(opt.attrib.get("value", "0")))
                                except ValueError:
                                    pass
                    name = display_name or Path(proj_path).name or proj_path
                    projects.append(
                        {
                            "name": name,
                            "path": proj_path,
                            "ide": ide_label,
                            "cmds": cmds,
                            "timestamp": ts,
                        }
                    )

                for opt in root.findall(".//option[@name='recentPaths']/list/option"):
                    val = opt.attrib.get("value")
                    if not val:
                        continue
                    proj_path = expand_jb_path(val)
                    if proj_path in seen_in_file:
                        continue
                    projects.append(
                        {
                            "name": Path(proj_path).name or proj_path,
                            "path": proj_path,
                            "ide": ide_label,
                            "cmds": cmds,
                            "timestamp": 0,
                        }
                    )
        return projects


    def collect_toolbox_projects() -> list[dict]:
        """Read JetBrains Toolbox projects.json if present."""
        projects = []
        proj_file = Path.home() / ".local" / "share" / "JetBrains" / "Toolbox" / "projects.json"
        if not proj_file.is_file():
            return projects
        try:
            data = json.loads(proj_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return projects

        items = data if isinstance(data, list) else data.get("projects", [])
        for item in items:
            if not isinstance(item, dict):
                continue
            raw_path = item.get("path") or item.get("projectPath")
            if not raw_path:
                continue
            proj_path = expand_jb_path(raw_path)
            tool = item.get("toolId") or item.get("ide") or "IntelliJIdea"
            ide_label, cmds = match_ide(str(tool))
            name = item.get("name") or Path(proj_path).name or proj_path
            ts = int(item.get("lastOpened", 0) or 0)
            projects.append(
                {
                    "name": name,
                    "path": proj_path,
                    "ide": ide_label,
                    "cmds": cmds,
                    "timestamp": ts,
                }
            )
        return projects


    def load_projects() -> list[dict]:
        dedup = {}
        for proj in collect_xml_projects() + collect_toolbox_projects():
            key = (proj["ide"], proj["path"])
            prev = dedup.get(key)
            if prev is None or proj["timestamp"] > prev["timestamp"]:
                dedup[key] = proj
        return sorted(dedup.values(), key=lambda p: (-p["timestamp"], p["name"].lower()))


    def resolve_ide_binary(ide_label: str, cmds: list[str], toolbox_tools: dict) -> str | None:
        for cmd in cmds:
            found = shutil.which(cmd)
            if found:
                return found
            if cmd.lower() in toolbox_tools:
                return toolbox_tools[cmd.lower()]
        for key, exe in toolbox_tools.items():
            if ide_label.lower() in key:
                return exe
        return None


    def launch_project(proj: dict, toolbox_tools: dict) -> None:
        exe = resolve_ide_binary(proj["ide"], proj["cmds"], toolbox_tools)
        target = proj["path"]
        if exe:
            subprocess.Popen(
                [exe, target],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return

        terminal = shutil.which("alacritty")
        if terminal and Path(target).is_dir():
            notify(
                f"jb — {proj['name']}",
                f"{proj['ide']} is not installed here; opening {target} in Alacritty",
            )
            subprocess.Popen(
                [terminal, "--working-directory", target],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return

        notify(f"jb — {proj['name']}", f"Could not find {proj['ide']} binary for {target}")


    def format_row(proj: dict) -> str:
        home = str(Path.home())
        pretty_path = proj["path"].replace(home, "~", 1) if proj["path"].startswith(home) else proj["path"]
        return f"{proj['name']}  [{proj['ide']}]  —  {pretty_path}"


    def main() -> int:
        projects = load_projects()
        if len(sys.argv) > 1 and sys.argv[1] == "--list":
            for proj in projects:
                print(format_row(proj))
            return 0

        if not projects:
            notify("JetBrains Projects", "No recent JetBrains projects found.")
            return 0

        rows = [format_row(p) for p in projects]
        dmenu_cmd = [
            "vicinae",
            "dmenu",
            "--placeholder",
            "jb — Open JetBrains project...",
            "--navigation-title",
            "JetBrains Projects",
            "--section-title",
            "Recent Projects ({count})",
            "--format",
            "index",
        ]
        if len(sys.argv) > 1 and sys.argv[1]:
            dmenu_cmd.extend(["--query", " ".join(sys.argv[1:])])

        res = subprocess.run(
            dmenu_cmd,
            input="\n".join(rows) + "\n",
            text=True,
            capture_output=True,
            check=False,
        )
        if res.returncode != 0 or not res.stdout.strip():
            return 0

        try:
            idx = int(res.stdout.strip())
            selected = projects[idx]
        except (ValueError, IndexError):
            return 0

        toolbox_tools = load_toolbox_tools()
        launch_project(selected, toolbox_tools)
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';

  jbProjects = pkgs.writeShellScriptBin "jb-projects" ''
    export PATH="${
      lib.makeBinPath [
        pkgs.vicinae
        pkgs.libnotify
      ]
    }:$PATH"
    exec ${pkgs.python3}/bin/python3 ${jbProjectsScript} "$@"
  '';

  vicinaeJbScript =
    let
      rawScript = pkgs.writeShellScript "jb-projects.sh" ''
        # @vicinae.schemaVersion 1
        # @vicinae.title jb — JetBrains Projects
        # @vicinae.mode silent
        # @vicinae.icon 💻
        # @vicinae.description Open recent JetBrains IDE projects
        # @vicinae.keywords ["jb", "jetbrains", "rider", "webstorm", "idea", "projects"]
        # @vicinae.packageName JetBrains

        (sleep 0.05; exec ${jbProjects}/bin/jb-projects) >/dev/null 2>&1 &
        disown
      '';
    in
    pkgs.runCommand "vicinae-jb-projects.sh" { } ''
      ${lib.getExe pkgs.vicinae} script check ${rawScript}
      install -Dm755 ${rawScript} $out
    '';
in
{
  imports = [
    ./hypr-extras.nix
  ];

  programs.dconf.enable = true;
  programs.hyprland = {
    enable = true;
    withUWSM = true;
  };
  security.polkit = {
    enable = true;
    enablePkexecWrapper = true;
  };
  services.gnome.gnome-keyring.enable = true;
  services.upower.enable = true;

  # Prevent `nixos-rebuild switch` from restarting the active Wayland session.
  systemd.user.services."wayland-session-bindpid@" = {
    overrideStrategy = "asDropin";
    restartIfChanged = false;
  };

  # Audio via PipeWire (consumed by Noctalia volume widget, OSD, and media controls).
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  environment.sessionVariables.NIXOS_OZONE_WL = "1";

  environment.systemPackages = with pkgs; [
    # Native GTK/Qt dark theme & icon packages
    adw-gtk3
    papirus-icon-theme
    adwaita-icon-theme
    hicolor-icon-theme
    adwaita-qt
    adwaita-qt6

    # Wayland / Hyprland session utilities
    brightnessctl
    glib
    grim
    grimblast
    hyprpicker
    imagemagick
    jbProjects
    libcanberra-gtk3
    libnotify
    playerctl
    slurp
    wl-clipboard
  ];

  # Stylix for fonts, cursor, terminals/editors, and Vicinae (Catppuccin Mocha).
  # GTK and Qt use native declarative dark theming below for zero breakage.
  stylix = {
    enable = true;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/catppuccin-mocha.yaml";
    polarity = "dark";
    targets = {
      gtksourceview.enable = false;
      gtk.enable = false;
      qt.enable = false;
    };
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

  home-manager.users.albi =
    {
      lib,
      pkgs,
      ...
    }:
    {
      stylix.targets = {
        gtk.enable = false;
        qt.enable = false;
        noctalia.enable = false;
      };

      # Native declarative dark theming for GTK3/GTK4/libadwaita & Qt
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
        gtk4 = {
          theme = null;
          extraConfig.gtk-application-prefer-dark-theme = true;
        };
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

      # Hyprland PolicyKit authentication agent (replaces lxqt-policykit)
      services.hyprpolkitagent.enable = true;

      # Noctalia v5.6.0 — unified bar, notifications, control center, OSD, night light, wallpaper
      programs.noctalia = {
        enable = true;
        systemd.enable = true;
        checkConfig = true;
        settings = {
          theme = {
            mode = "dark";
            source = "builtin";
            builtin = "Catppuccin";
          };

          shell = {
            setup_wizard_enabled = false;
            # Vicinae owns clipboard history; hyprpolkitagent owns PolicyKit
            clipboard_enabled = false;
            polkit_agent = false;
            time_format = "{:%H:%M}";
            date_format = "%a, %b %d";
            corner_radius_scale = 0.9;
          };

          bar = {
            order = [ "default" ];
            default = {
              enabled = true;
              position = "top";
              layer = "top";
              thickness = 32;
              padding = 10;
              margin_edge = 0;
              margin_ends = 0;
              radius = 0;
              radius_top_left = 0;
              radius_top_right = 0;
              radius_bottom_left = 0;
              radius_bottom_right = 0;
              concave_edge_corners = false;
              compositor_blur = true;
              background_opacity = 0.92;
              shadow = false;
              reserve_space = true;
              widget_spacing = 6;
              start = [
                "workspaces"
                "media"
              ];
              center = [ "clock" ];
              end = [
                "dev_cli"
                "tray"
                "volume"
                "battery"
                "notifications"
                "control-center"
                "session"
              ];
            };
          };

          widget.dev_cli = {
            type = "custom_button";
            label = ".dev";
            glyph = "terminal-2";
            tooltip = "Run .dev CLI";
            actions.left = "exec alacritty -e dev";
          };

          notification = {
            enable_daemon = true;
            position = "top_right";
            width = 360;
            background_opacity = 0.96;
            show_progress_bar = true;
            show_actions = true;
            show_app_name = true;
            group_by_app = true;
            keep_dismissed_in_history = true;
          };

          osd = {
            enabled = true;
            position = "top_center";
            hide_delay_ms = 1400;
            background_opacity = 0.96;
          };

          control_center = {
            width = 680;
            show_shortcut_labels = true;
            show_session_button = true;
            shortcuts = [
              { type = "wifi"; }
              { type = "bluetooth"; }
              { type = "caffeine"; }
              { type = "nightlight"; }
              { type = "notification"; }
              { type = "power_profile"; }
            ];
          };

          nightlight = {
            enabled = true;
            force = false;
            temperature_day = 6500;
            temperature_night = 3800;
          };

          location = {
            custom_schedule = true;
            sunrise = "07:00";
            sunset = "20:30";
          };

          wallpaper = {
            enabled = true;
            fill_mode = "crop";
            transition_on_startup = false;
            directory = "${pkgs.noctalia}/share/noctalia/assets";
            default.path = "${pkgs.noctalia}/share/noctalia/assets/noctalia-wallpaper.png";
          };
        };
      };

      # Vicinae 0.30.0 — Raycast-style command palette, clipboard, emoji, calculator, `jb`
      # Note: Stylix 26.11 automatically provides the Catppuccin Mocha `stylix` Vicinae theme;
      # do not set `theme.dark.name` / `theme.light.name` here.
      programs.vicinae = {
        enable = true;
        systemd = {
          enable = true;
          autoStart = true;
        };
        settings = {
          close_on_focus_loss = true;
          telemetry.system_info = false;
          updates.show_notice = false;
          launcher_window.layer_shell = {
            enabled = true;
            keyboard_interactivity = "on_demand";
            layer = "top";
          };
        };
      };

      # Typing `jb` inside Vicinae triggers `jb-projects` seamlessly
      xdg.dataFile."vicinae/scripts/jb-projects.sh" = {
        source = vicinaeJbScript;
        executable = true;
      };

      # Bypass Vicinae first-run onboarding window cleanly without locking state read-only
      home.activation.vicinae-skip-onboarding = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/vicinae"
        if [ ! -f "$state_dir/onboarding.json" ]; then
          run mkdir -p "$state_dir"
          run cp --no-preserve=mode ${
            pkgs.writeText "vicinae-onboarding.json" (
              builtins.toJSON {
                version = 1;
                completedAt = "2026-01-01T00:00:00Z";
              }
            )
          } "$state_dir/onboarding.json"
        fi
      '';

      # Host-specific Hyprland overrides imported by hyprland.lua (empty by default)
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
}
