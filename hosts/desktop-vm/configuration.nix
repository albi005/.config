{
  modulesPath,
  pkgs,
  ...
}:
{
  imports = [
    "${modulesPath}/virtualisation/qemu-vm.nix"
    ../../modules/desktop-env.nix
    ../../modules/hypr-extras.nix
  ];

  networking.hostName = "desktop-vm";
  time.timeZone = "Europe/Budapest";

  hardware.graphics.enable = true;

  # Software rendering env vars for QEMU virtio-vga (no host GPU passthrough).
  environment.sessionVariables = {
    LIBGL_ALWAYS_SOFTWARE = "1";
    WLR_RENDERER_ALLOW_SOFTWARE = "1";
    WLR_NO_HARDWARE_CURSORS = "1";
    AQ_NO_ATOMIC = "1";
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = true;
      PermitRootLogin = "no";
    };
  };

  services.getty.autologinUser = "albi";

  security.sudo.wheelNeedsPassword = false;

  users.users.albi = {
    isNormalUser = true;
    description = "Albert Ragány-Németh";
    initialPassword = "albi";
    extraGroups = [
      "wheel"
      "video"
      "audio"
      "input"
    ];
    packages = with pkgs; [
      alacritty
      grim
      slurp
      grimblast
      wl-clipboard
      libnotify
      imagemagick
      playerctl
      jq
      procps
      python3
      git
      helix
    ];
  };

  programs.bash.loginShellInit = ''
    if [ -z "''${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = "/dev/tty1" ]; then
      export LIBGL_ALWAYS_SOFTWARE=1
      export WLR_RENDERER_ALLOW_SOFTWARE=1
      export WLR_NO_HARDWARE_CURSORS=1
      export AQ_NO_ATOMIC=1
      exec uwsm start -- hyprland-uwsm.desktop
    fi
  '';

  virtualisation = {
    memorySize = 2560;
    cores = 4;
    graphics = false;
    diskSize = 4096;
    diskImage = "/tmp/infra-vm-noctalia.qcow2";
    forwardPorts = [
      {
        from = "host";
        host.address = "127.0.0.1";
        host.port = 2231;
        guest.port = 22;
      }
    ];
    qemu.options = [
      "-device virtio-vga,xres=1440,yres=900"
      "-display none"
      "-vnc 127.0.0.1:11"
      "-qmp unix:/tmp/infra-vm-noctalia-qmp.sock,server,nowait"
    ];
  };

  home-manager.useGlobalPkgs = true;
  home-manager.useUserPackages = true;

  home-manager.users.albi =
    { lib, ... }:
    {
      home.stateVersion = "23.05";

      # Symlink the repo's real dotfiles cleanly into ~/.config.
      home.file.".config/hypr/hyprland.lua".source = ../../xdg-config-home/hypr/hyprland.lua;
      home.file.".config/alacritty".source = ../../xdg-config-home/alacritty;
      home.file.".config/noctalia/config.toml".source = ../../xdg-config-home/noctalia/config.toml;
      home.file.".config/helix".source = ../../xdg-config-home/helix;

      # VM-specific Hyprland overrides: undo NVIDIA env vars and lock Virtual-1 to 1440x900@60.
      home.file.".config/hypr/host.lua".text = ''
        hl.env('LIBVA_DRIVER_NAME', "")
        hl.env('GBM_BACKEND', "")
        hl.env('__GLX_VENDOR_LIBRARY_NAME', "")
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
      '';

      # Seed realistic dummy JetBrains recent project metadata so `jb-projects` works immediately.
      home.file.".config/JetBrains/Rider2026.2/options/recentSolutions.xml".text = ''
        <application>
          <component name="RiderRecentProjectsManager">
            <option name="additionalInfo">
              <map>
                <entry key="$USER_HOME$/src/startsch/Startsch.sln">
                  <value>
                    <RecentProjectMetaInfo displayName="startsch">
                      <option name="activationTimestamp" value="1766680000000" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
                <entry key="$USER_HOME$/src/commute-runner/CommuteRunner.sln">
                  <value>
                    <RecentProjectMetaInfo displayName="commute-runner">
                      <option name="activationTimestamp" value="1766590000000" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
              </map>
            </option>
          </component>
        </application>
      '';

      home.file.".config/JetBrains/WebStorm2026.1/options/recentProjects.xml".text = ''
        <application>
          <component name="RecentProjectsManager">
            <option name="additionalInfo">
              <map>
                <entry key="$USER_HOME$/src/infra">
                  <value>
                    <RecentProjectMetaInfo displayName="infra">
                      <option name="activationTimestamp" value="1766690000000" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
                <entry key="$USER_HOME$/src/alb1.hu">
                  <value>
                    <RecentProjectMetaInfo displayName="alb1.hu">
                      <option name="activationTimestamp" value="1766640000000" />
                    </RecentProjectMetaInfo>
                  </value>
                </entry>
              </map>
            </option>
          </component>
        </application>
      '';

      home.activation.seedDemoProjects = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        mkdir -p "$HOME/src/infra" "$HOME/src/startsch" "$HOME/src/alb1.hu" "$HOME/src/commute-runner"
      '';
    };

  system.stateVersion = "23.05";
}
