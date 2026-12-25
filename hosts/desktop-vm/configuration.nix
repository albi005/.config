{
  lib,
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [
    "${modulesPath}/virtualisation/qemu-vm.nix"
    ../../modules/desktop-env.nix
    ../../modules/hypr-extras.nix
  ];

  networking.hostName = "desktop-vm";
  networking.firewall.enable = false;

  time.timeZone = "Europe/Budapest";
  i18n.defaultLocale = "en_US.UTF-8";

  nixpkgs.config.allowUnfree = true;

  virtualisation = {
    memorySize = 2560;
    cores = 4;
    graphics = false;
    diskSize = 4096;
    diskImage = "/tmp/infra-vm-quickshell-vicinae.qcow2";
    forwardPorts = [
      {
        from = "host";
        host.address = "127.0.0.1";
        host.port = 2233;
        guest.port = 22;
      }
    ];
    qemu.options = [
      "-device virtio-vga,xres=1440,yres=900"
      "-display none"
      "-vnc 127.0.0.1:13"
      "-qmp unix:/tmp/infra-vm-quickshell-vicinae-qmp.sock,server,nowait"
    ];
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PasswordAuthentication = true;
    };
  };

  services.getty.autologinUser = "albi";
  security.sudo.wheelNeedsPassword = false;

  users.users.albi = {
    isNormalUser = true;
    description = "Albert Ragány-Németh";
    password = "albi";
    extraGroups = [
      "wheel"
      "video"
      "audio"
      "input"
    ];
  };

  # Software rendering & QML stability inside headless QEMU + virtio-vga
  environment.sessionVariables = {
    LIBGL_ALWAYS_SOFTWARE = "1";
    WLR_RENDERER_ALLOW_SOFTWARE = "1";
    WLR_NO_HARDWARE_CURSORS = "1";
    AQ_NO_ATOMIC = "1";
    QML_DISABLE_DISK_CACHE = "1";
  };

  environment.systemPackages = with pkgs; [
    alacritty
    git
    grim
    grimblast
    helix
    imagemagick
    jq
    libnotify
    playerctl
    procps
    python3
    slurp
    wl-clipboard
  ];

  # Auto-start Hyprland via UWSM on tty1 login
  programs.bash.loginShellInit = ''
    if [ "$(tty)" = "/dev/tty1" ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      export LIBGL_ALWAYS_SOFTWARE=1
      export WLR_RENDERER_ALLOW_SOFTWARE=1
      export WLR_NO_HARDWARE_CURSORS=1
      export AQ_NO_ATOMIC=1
      export QML_DISABLE_DISK_CACHE=1
      if uwsm check may-start; then
        exec uwsm start hyprland-uwsm.desktop
      fi
    fi
  '';

  home-manager.useGlobalPkgs = true;
  home-manager.useUserPackages = true;

  home-manager.users.albi =
    {
      lib,
      ...
    }:
    {
      home.stateVersion = "23.05";

      # Symlink the flake's own xdg-config-home configs cleanly into ~/.config
      xdg.configFile = {
        "hypr/hyprland.lua".source = ../../xdg-config-home/hypr/hyprland.lua;
        "quickshell/shell.qml".source = ../../xdg-config-home/quickshell/shell.qml;
        "alacritty".source = ../../xdg-config-home/alacritty;
        "helix".source = ../../xdg-config-home/helix;
        "git".source = ../../xdg-config-home/git;

        # Seed realistic JetBrains recent project lists for `jb-projects` demo
        "JetBrains/Rider2026.2/options/recentSolutions.xml".text = ''
          <application>
            <component name="RiderRecentProjectsManager">
              <option name="additionalInfo">
                <map>
                  <entry key="$USER_HOME$/src/startsch">
                    <value>
                      <RecentProjectMetaInfo frameTitle="startsch">
                        <option name="activationTimestamp" value="1766680400000" />
                        <option name="projectOpenTimestamp" value="1766679000000" />
                      </RecentProjectMetaInfo>
                    </value>
                  </entry>
                  <entry key="$USER_HOME$/src/commute-runner">
                    <value>
                      <RecentProjectMetaInfo frameTitle="commute-runner">
                        <option name="activationTimestamp" value="1766670200000" />
                        <option name="projectOpenTimestamp" value="1766668000000" />
                      </RecentProjectMetaInfo>
                    </value>
                  </entry>
                </map>
              </option>
            </component>
          </application>
        '';

        "JetBrains/WebStorm2025.3/options/recentProjects.xml".text = ''
          <application>
            <component name="RecentProjectsManager">
              <option name="additionalInfo">
                <map>
                  <entry key="$USER_HOME$/src/infra">
                    <value>
                      <RecentProjectMetaInfo frameTitle="infra">
                        <option name="activationTimestamp" value="1766685000000" />
                        <option name="projectOpenTimestamp" value="1766684000000" />
                      </RecentProjectMetaInfo>
                    </value>
                  </entry>
                  <entry key="$USER_HOME$/src/alb1.hu">
                    <value>
                      <RecentProjectMetaInfo frameTitle="alb1.hu">
                        <option name="activationTimestamp" value="1766675000000" />
                        <option name="projectOpenTimestamp" value="1766674000000" />
                      </RecentProjectMetaInfo>
                    </value>
                  </entry>
                </map>
              </option>
            </component>
          </application>
        '';
      };

      # VM-specific Hyprland overrides: crisp software rendering at 1440x900
      home.file.".config/hypr/host.lua".text = ''
        hl.monitor{
            output = 'Virtual-1',
            mode = '1440x900@60',
            position = '0x0',
            scale = '1',
        }
        hl.config{
            decoration = {
                blur = {
                    enabled = false,
                },
                shadow = {
                    enabled = false,
                },
            },
            animations = {
                enabled = false,
            },
        }
      '';

      # Seed dummy project folders + git repo at ~/src/infra so the Quickshell .dev pill & jb-projects work live
      home.activation.seedDemoProjects = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        for proj in infra startsch alb1.hu commute-runner; do
          mkdir -p "$HOME/src/$proj"
        done
        if [ ! -d "$HOME/src/infra/.git" ]; then
          ${pkgs.git}/bin/git -C "$HOME/src/infra" init -q -b demo/quickshell-vicinae
          ${pkgs.git}/bin/git -C "$HOME/src/infra" config user.name "Albi"
          ${pkgs.git}/bin/git -C "$HOME/src/infra" config user.email "albi@example.com"
          printf '# infra demo workspace\n' > "$HOME/src/infra/README.md"
          ${pkgs.git}/bin/git -C "$HOME/src/infra" add README.md
          ${pkgs.git}/bin/git -C "$HOME/src/infra" commit -q -m "Initial demo commit"
        fi
      '';
    };

  system.stateVersion = "23.05";
}
