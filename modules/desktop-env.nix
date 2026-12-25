{
  lib,
  pkgs,
  config,
  ...
}:
let
  nixos-config = config;

  jb-projects = pkgs.writers.writePython3Bin "jb-projects" { flakeIgnore = [ "E501" ]; } ''
    import json
    import os
    import re
    import shutil
    import subprocess
    import sys
    import xml.etree.ElementTree as ET
    from pathlib import Path

    IDE_PATTERNS = [
        (re.compile(r"^Rider", re.IGNORECASE), "Rider", ["rider"]),
        (re.compile(r"^WebStorm", re.IGNORECASE), "WebStorm", ["webstorm"]),
        (
            re.compile(r"^(IntelliJIdea|IdeaIC|IDEA)", re.IGNORECASE),
            "IntelliJ IDEA",
            ["idea-ultimate", "idea-community", "idea"],
        ),
        (
            re.compile(r"^PyCharm", re.IGNORECASE),
            "PyCharm",
            ["pycharm-professional", "pycharm-community", "pycharm"],
        ),
        (re.compile(r"^GoLand", re.IGNORECASE), "GoLand", ["goland"]),
        (re.compile(r"^CLion", re.IGNORECASE), "CLion", ["clion"]),
        (
            re.compile(r"^RustRover", re.IGNORECASE),
            "RustRover",
            ["rust-rover", "rustrover"],
        ),
        (re.compile(r"^DataGrip", re.IGNORECASE), "DataGrip", ["datagrip"]),
        (re.compile(r"^PhpStorm", re.IGNORECASE), "PhpStorm", ["phpstorm"]),
        (re.compile(r"^RubyMine", re.IGNORECASE), "RubyMine", ["rubymine"]),
        (
            re.compile(r"^AndroidStudio", re.IGNORECASE),
            "Android Studio",
            ["android-studio"],
        ),
    ]

    TOOLBOX_ID_MAP = {
        "rider": ("Rider", ["rider"]),
        "webstorm": ("WebStorm", ["webstorm"]),
        "idea-u": ("IntelliJ IDEA", ["idea-ultimate", "idea-community", "idea"]),
        "idea-c": ("IntelliJ IDEA", ["idea-community", "idea-ultimate", "idea"]),
        "pycharm-p": ("PyCharm", ["pycharm-professional", "pycharm-community", "pycharm"]),
        "pycharm-c": ("PyCharm", ["pycharm-community", "pycharm-professional", "pycharm"]),
        "goland": ("GoLand", ["goland"]),
        "clion": ("CLion", ["clion"]),
        "rustrover": ("RustRover", ["rust-rover", "rustrover"]),
        "datagrip": ("DataGrip", ["datagrip"]),
        "phpstorm": ("PhpStorm", ["phpstorm"]),
        "rubymine": ("RubyMine", ["rubymine"]),
        "androidstudio": ("Android Studio", ["android-studio"]),
    }

    HOME = Path.home()
    NOCTALIA = "${pkgs.noctalia}/bin/noctalia"
    NOTIFY = "${pkgs.libnotify}/bin/notify-send"


    def match_ide(name):
        for pattern, label, cmds in IDE_PATTERNS:
            if pattern.match(name):
                return label, cmds
        return name, [name.lower()]


    def expand_project_path(raw):
        return raw.replace("$USER_HOME$", str(HOME)).replace("$HOME$", str(HOME))


    def shorten_home(path_str):
        home_str = str(HOME)
        if path_str == home_str:
            return "~"
        if path_str.startswith(home_str + os.sep):
            return "~" + path_str[len(home_str):]
        return path_str


    def parse_xml_file(xml_path, ide_label, cmds):
        entries = []
        try:
            tree = ET.parse(xml_path)
            root = tree.getroot()
        except Exception:
            return entries

        seen_in_file = set()
        for entry in root.findall(".//option[@name='additionalInfo']/map/entry"):
            key = entry.attrib.get("key")
            if not key:
                continue
            proj_path = expand_project_path(key)
            meta = entry.find("./value/RecentProjectMetaInfo")
            ts = 0
            display_name = None
            if meta is not None:
                display_name = meta.attrib.get("displayName")
                for opt in meta.findall("./option"):
                    opt_name = opt.attrib.get("name", "")
                    if opt_name in ("activationTimestamp", "projectOpenTimestamp"):
                        try:
                            ts = max(ts, int(opt.attrib.get("value", "0")))
                        except ValueError:
                            pass
            if not display_name:
                display_name = Path(proj_path).stem if proj_path.endswith(".sln") else Path(proj_path).name
            entries.append((ts, display_name or proj_path, ide_label, proj_path, cmds))
            seen_in_file.add(proj_path)

        for opt in root.findall(".//option[@name='recentPaths']/list/option"):
            val = opt.attrib.get("value")
            if not val:
                continue
            proj_path = expand_project_path(val)
            if proj_path in seen_in_file:
                continue
            display_name = Path(proj_path).stem if proj_path.endswith(".sln") else Path(proj_path).name
            entries.append((0, display_name or proj_path, ide_label, proj_path, cmds))

        return entries


    def collect_xml_projects():
        entries = []
        config_home = Path(os.environ.get("XDG_CONFIG_HOME") or (HOME / ".config"))
        roots = [config_home / "JetBrains", config_home / "Google"]
        for base in roots:
            if not base.is_dir():
                continue
            for ide_dir in sorted(base.iterdir()):
                if not ide_dir.is_dir():
                    continue
                options_dir = ide_dir / "options"
                if not options_dir.is_dir():
                    continue
                ide_label, cmds = match_ide(ide_dir.name)
                for xml_file in sorted(options_dir.glob("recent*.xml")):
                    entries.extend(parse_xml_file(xml_file, ide_label, cmds))
        return entries


    def collect_toolbox_projects():
        entries = []
        data_home = Path(os.environ.get("XDG_DATA_HOME") or (HOME / ".local" / "share"))
        toolbox_dir = data_home / "JetBrains" / "Toolbox"
        candidates = [
            toolbox_dir / "cache" / "recent_projects.json",
            toolbox_dir / "state.json",
        ]
        for json_path in candidates:
            if not json_path.is_file():
                continue
            try:
                data = json.loads(json_path.read_text(encoding="utf-8"))
            except Exception:
                continue

            items = []
            if isinstance(data, list):
                items = data
            elif isinstance(data, dict):
                for key in ("projects", "recentProjects", "items"):
                    if isinstance(data.get(key), list):
                        items = data[key]
                        break

            for item in items:
                if not isinstance(item, dict):
                    continue
                raw_path = item.get("path") or item.get("projectPath")
                if not raw_path:
                    continue
                proj_path = expand_project_path(str(raw_path))
                name = item.get("name") or Path(proj_path).name
                ts = 0
                for ts_key in ("lastOpened", "lastOpenedAt", "timestamp"):
                    val = item.get(ts_key)
                    if isinstance(val, (int, float)):
                        ts = max(ts, int(val))

                tool_id = str(item.get("toolId") or item.get("ide") or "").lower()
                if tool_id in TOOLBOX_ID_MAP:
                    ide_label, cmds = TOOLBOX_ID_MAP[tool_id]
                elif tool_id:
                    ide_label, cmds = match_ide(tool_id)
                else:
                    ide_label, cmds = ("JetBrains", ["jetbrains-toolbox"])

                entries.append((ts, str(name), ide_label, proj_path, cmds))
        return entries


    def dedupe_and_sort(entries):
        best = {}
        for ts, name, ide_label, proj_path, cmds in entries:
            key = (ide_label, proj_path)
            prev = best.get(key)
            if prev is None or ts > prev[0]:
                best[key] = (ts, name, ide_label, proj_path, cmds)
        return sorted(best.values(), key=lambda x: (-x[0], x[1].lower(), x[2].lower()))


    def notify(summary, body):
        try:
            subprocess.run([NOTIFY, "-a", "jb-projects", summary, body], check=False)
        except Exception:
            pass


    def launch_project(name, ide_label, proj_path, cmds):
        exe = None
        for cmd in cmds:
            found = shutil.which(cmd)
            if found:
                exe = found
                break

        if exe is None:
            msg = f"{name} ({ide_label}): command '{cmds[0]}' not found in PATH"
            print(msg, file=sys.stderr)
            notify("jb-projects", msg)
            return 1

        subprocess.Popen(
            [exe, proj_path],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return 0


    def main():
        projects = dedupe_and_sort(collect_xml_projects() + collect_toolbox_projects())

        if "--list" in sys.argv[1:]:
            for _, name, ide_label, proj_path, _ in projects:
                print(f"{name}\t{ide_label}\t{shorten_home(proj_path)}")
            return 0

        if not projects:
            notify("jb-projects", "No recent JetBrains projects found.")
            return 0

        lines = []
        lookup = {}
        for _, name, ide_label, proj_path, cmds in projects:
            label = f"{name}  ·  {ide_label}  ·  {shorten_home(proj_path)}"
            lines.append(label)
            lookup[label] = (name, ide_label, proj_path, cmds)

        proc = subprocess.run(
            [NOCTALIA, "dmenu", "-p", "jb — JetBrains projects"],
            input="\n".join(lines) + "\n",
            text=True,
            capture_output=True,
            check=False,
        )
        selection = proc.stdout.strip()
        if not selection or selection not in lookup:
            return 0

        return launch_project(*lookup[selection])


    if __name__ == "__main__":
        sys.exit(main())
  '';
in
{
  programs.dconf.enable = true;
  programs.hyprland = {
    enable = true;
    withUWSM = true;
  };
  xdg.portal.extraPortals = [ pkgs.xdg-desktop-portal-gtk ];

  security.polkit.enable = true;
  security.polkit.enablePkexecWrapper = true;
  security.rtkit.enable = true;

  services.upower.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  # Prevent `nixos-rebuild switch` from restarting the active Wayland session.
  systemd.user.services."wayland-session-bindpid@" = {
    overrideStrategy = "asDropin";
    restartIfChanged = false;
  };

  environment.sessionVariables.NIXOS_OZONE_WL = "1";

  environment.systemPackages = with pkgs; [
    noctalia
    adw-gtk3
    papirus-icon-theme
    adwaita-icon-theme
    hicolor-icon-theme
    adwaita-qt
    adwaita-qt6
    brightnessctl
    libcanberra-gtk3
    glib
    grimblast
    hyprpicker
    imagemagick
    libnotify
    playerctl
    wl-clipboard
  ];

  users.users.albi.packages = [
    jb-projects
  ];

  # Keep Stylix for fonts, cursor, and terminal/editor base16 palette, while
  # delegating GTK and Qt dark theming directly to Home Manager.
  stylix = {
    enable = true;
    base16Scheme = "${pkgs.base16-schemes}/share/themes/catppuccin-mocha.yaml";
    polarity = "dark";
    # Avoid the stylix gtksourceview overlay, which cascades into cache misses.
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

  home-manager.users.albi =
    {
      pkgs,
      lib,
      ...
    }:
    {
      stylix.targets.gtk.enable = false;
      stylix.targets.qt.enable = false;

      services.hyprpolkitagent.enable = true;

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

      # Suppress Noctalia's first-run onboarding wizard declaratively.
      home.activation.noctaliaSetupComplete = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        mkdir -p "$HOME/.local/state/noctalia"
        touch "$HOME/.local/state/noctalia/.setup-complete"
      '';

      systemd.user.services.noctalia = {
        Unit = {
          Description = "Noctalia Wayland shell";
          PartOf = [ "graphical-session.target" ];
          After = [ "graphical-session.target" ];
          ConditionEnvironment = "WAYLAND_DISPLAY";
        };
        Service = {
          Type = "notify";
          ExecStart = "${pkgs.noctalia}/bin/noctalia";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install = {
          WantedBy = [ "graphical-session.target" ];
        };
      };

      # Can be overridden per-host; imported by xdg-config-home/hypr/hyprland.lua.
      home.file.".config/hypr/host.lua".text = lib.mkDefault "";

      # https://wiki.hypr.land/Configuring/Start/#autocompletions
      home.file.".config/.luarc.json".text = ''
        {
          "workspace": {
            "library": [
              "${nixos-config.programs.hyprland.package}/share/hypr/stubs"
            ]
          }
        }
      '';
    };
}
