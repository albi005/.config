{
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  demoDev = pkgs.writeShellScriptBin "dev" ''
    echo "Albi's .dev CLI (demo VM)"
    echo "Available commands on real hosts: dev init, dev update"
    echo ""
    echo "Press Enter to close..."
    read -r _
  '';

  recentProjectsWebStorm = ''
    <application>
      <component name="RecentProjectsManager">
        <option name="additionalInfo">
          <map>
            <entry key="$USER_HOME$/src/startsch">
              <value>
                <RecentProjectMetaInfo displayName="startsch" opened="true">
                  <option name="activationTimestamp" value="1766680400000" />
                  <option name="projectOpenTimestamp" value="1766680400000" />
                </RecentProjectMetaInfo>
              </value>
            </entry>
            <entry key="$USER_HOME$/src/alb1.hu">
              <value>
                <RecentProjectMetaInfo displayName="alb1.hu">
                  <option name="activationTimestamp" value="1766670200000" />
                  <option name="projectOpenTimestamp" value="1766670200000" />
                </RecentProjectMetaInfo>
              </value>
            </entry>
          </map>
        </option>
      </component>
    </application>
  '';

  recentSolutionsRider = ''
    <application>
      <component name="RiderRecentProjectsManager">
        <option name="additionalInfo">
          <map>
            <entry key="$USER_HOME$/src/infra">
              <value>
                <RecentProjectMetaInfo displayName="infra" opened="true">
                  <option name="activationTimestamp" value="1766690500000" />
                  <option name="projectOpenTimestamp" value="1766690500000" />
                </RecentProjectMetaInfo>
              </value>
            </entry>
            <entry key="$USER_HOME$/src/commute-runner">
              <value>
                <RecentProjectMetaInfo displayName="commute-runner">
                  <option name="activationTimestamp" value="1766660100000" />
                  <option name="projectOpenTimestamp" value="1766660100000" />
                </RecentProjectMetaInfo>
              </value>
            </entry>
          </map>
        </option>
      </component>
    </application>
  '';
in
{
  imports = [
    "${modulesPath}/virtualisation/qemu-vm.nix"
    ../../modules/desktop-env.nix
    ../../modules/hypr-extras.nix
  ];

  networking.hostName = "desktop-vm";
  time.timeZone = "Europe/Budapest";

  # QEMU VM settings (headless VNC on 127.0.0.1:5912 + QMP + SSH on 127.0.0.1:2232)
  virtualisation = {
    memorySize = 2560;
    cores = 4;
    graphics = false;
    diskSize = 4096;
    diskImage = "/tmp/infra-vm-noctalia-vicinae.qcow2";
    forwardPorts = [
      {
        from = "host";
        host.address = "127.0.0.1";
        host.port = 2232;
        guest.port = 22;
      }
    ];
    qemu.options = [
      "-device"
      "virtio-vga,xres=1440,yres=900"
      "-display"
      "none"
      "-vnc"
      "127.0.0.1:12"
      "-qmp"
      "unix:/tmp/infra-vm-noctalia-vicinae-qmp.sock,server,nowait"
    ];
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = true;
      KbdInteractiveAuthentication = false;
    };
  };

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

  # Auto-login albi on tty1 and start Hyprland + UWSM under software rendering
  services.getty.autologinUser = "albi";

  environment.systemPackages = with pkgs; [
    alacritty
    demoDev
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

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;

    users.albi =
      { lib, ... }:
      {
        home.stateVersion = "23.05";

        programs.bash = {
          enable = true;
          profileExtra = ''
            if [ "$(tty)" = "/dev/tty1" ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
              export LIBGL_ALWAYS_SOFTWARE=1
              export WLR_RENDERER_ALLOW_SOFTWARE=1
              export WLR_NO_HARDWARE_CURSORS=1
              export AQ_NO_ATOMIC=1
              if uwsm check may-start; then
                exec uwsm start hyprland-uwsm.desktop
              fi
            fi
          '';
        };

        # Symlink the flake's own xdg-config-home files cleanly into ~/.config/
        home.file = {
          ".config/alacritty".source = ../../xdg-config-home/alacritty;
          ".config/git".source = ../../xdg-config-home/git;
          ".config/helix".source = ../../xdg-config-home/helix;
          ".config/hypr/hyprland.lua".source = ../../xdg-config-home/hypr/hyprland.lua;
          ".config/ideavim".source = ../../xdg-config-home/ideavim;
          ".config/kitty".source = ../../xdg-config-home/kitty;
          ".config/mimeapps.list".source = ../../xdg-config-home/mimeapps.list;
          ".config/wezterm".source = ../../xdg-config-home/wezterm;

          # VM-specific Hyprland overrides for crisp software-rendered QEMU display
          ".config/hypr/host.lua".text = ''
            hl.env('LIBGL_ALWAYS_SOFTWARE', '1')
            hl.env('WLR_RENDERER_ALLOW_SOFTWARE', '1')
            hl.env('WLR_NO_HARDWARE_CURSORS', '1')
            hl.env('AQ_NO_ATOMIC', '1')

            hl.monitor{
                output = 'Virtual-1',
                mode = '1440x900@60',
                position = '0x0',
                scale = '1',
            }

            hl.config{
                decoration = {
                    blur = { enabled = false },
                    shadow = { enabled = false },
                },
                animations = { enabled = false },
                misc = {
                    vfr = true,
                },
            }
          '';

          # Seed realistic JetBrains recent project metadata for `jb-projects` demo
          ".config/JetBrains/WebStorm2026.1/options/recentProjects.xml".text = recentProjectsWebStorm;
          ".config/JetBrains/Rider2026.1/options/recentSolutions.xml".text = recentSolutionsRider;
        };

        home.activation.seed-demo-projects = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run mkdir -p "$HOME/src/infra" "$HOME/src/startsch" "$HOME/src/alb1.hu" "$HOME/src/commute-runner"
        '';
      };
  };

  system.stateVersion = "23.05";
}
