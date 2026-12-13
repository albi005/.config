{
  lib,
  pkgs,
  config,
  inputs,
  nixos-unstable,
  ...
}:
let
  nixosConfig = config;

  # Distinct user@host prompt color per machine so SSH / terminal sessions are
  # recognizable at a glance (ANSI colors align with Alacritty's Catppuccin Mocha palette).
  hostPromptColor =
    {
      redstone = "01;31"; # red
      netherite = "01;35"; # magenta
      water = "01;36"; # cyan
      iron = "01;37"; # silver/white
      slime = "01;32"; # green
    }
    .${nixosConfig.networking.hostName} or "01;1";
in
{
  imports = [
    ./comin.nix
    ./status.nix
    # ./neovim.nix
    ./helix.nix
  ];

  programs.nh = {
    enable = true;
    flake = "/home/albi/.config/nixos";
  };

  # fancy UI showing what's happening at boot instead of boring logs
  services.bootvine.enable = true;

  nixpkgs.config.allowUnfree = true;
  nix = {
    settings = {
      auto-optimise-store = true;
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      # https://wiki.nixos.org/wiki/Binary_Cache#Using_a_binary_cache
      substituters = [
        "https://nix-community.cachix.org"
      ];
      trusted-public-keys = [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
    };
    gc = {
      automatic = true;
      dates = lib.mkDefault "04:11";
      options = lib.mkDefault "--delete-older-than 14d";
      persistent = lib.mkDefault true;
    };
  };

  # https://nixos.org/manual/nixos/unstable/#sec-installation-manual-installing (scroll down)
  boot.loader = {
    systemd-boot = {
      # Use systemd-boot by default
      enable = lib.mkDefault true;
      configurationLimit = lib.mkDefault 10;

      # Fix virtual console being blurry
      # https://reddit.com/r/archlinux/comments/oe8u2q/fix_tty_resolution_with_nvidia_driver/
      consoleMode = "max";
    };

    # Set to false when running on garbage
    # https://nixos.wiki/wiki/Bootloader#Installing_x86_64_NixOS_on_IA-32_UEFI
    efi.canTouchEfiVariables = lib.mkDefault true;

    # Update in host config as necessary
    grub.device = lib.mkDefault "/dev/sda";
  };

  # https://nixos.wiki/wiki/NTFS
  boot.supportedFilesystems = [ "ntfs" ];

  # https://nixos.wiki/wiki/Nixos-generate-config
  fileSystems."/".options = [
    "noatime"
    "nodiratime"
    "discard"
  ];

  environment = {
    # /etc/profile sources /nix/store/*-set-environment
    variables = {
      NIXPKGS_ALLOW_UNFREE = "1";
    };

    systemPackages = [
      pkgs.delve
      pkgs.gdlv

      inputs.git-leave.packages."${pkgs.stdenv.hostPlatform.system}".default # searches for uncommitted/unpushed git changes
      pkgs.bat # cat/less with highlighting
      pkgs.bottom # task manager, `btm`
      pkgs.bun # js but based and fast af
      pkgs.calc # short for calculator
      pkgs.cargo # rust package manager/build system
      pkgs.cloc # Count Lines Of Code
      pkgs.cmatrix # Matrix like effect in your terminal
      nixos-unstable.codex # OpenAI slop CLI
      pkgs.corepack # pnpm pnpx yarn yarnpkg
      pkgs.cmctl # Kubernetes cert-manager manager
      pkgs.difftastic # structural diffs
      pkgs.dig # dns tools
      pkgs.dua # 🐐 Disk Usage Analyzer tui, `dua i`
      pkgs.exiftool # image metadata reader
      pkgs.fastfetch # neoneofetch
      pkgs.fd # find file by name
      pkgs.file # file info
      pkgs.gcc
      pkgs.gh # github cli, `gh auth setup-git`
      pkgs.glow # .md reader tui
      pkgs.gnumake # `make`
      pkgs.inetutils # dnsdomainname ftp hostname ifconfig logger ping ping6 rcp rexec rlogin rsh talk telnet tftp traceroute whois
      pkgs.iperf # speed test between hosts
      pkgs.jq # command-line JSON processor
      pkgs.k3d # instant Kubernetes clusters
      nixos-unstable.k9s # Kubernetes TUI
      nixos-unstable.kcl # fancy language for kubernetes configuration
      nixos-unstable.kubecolor # kubectl but with colors
      nixos-unstable.kubectl # Kubernetes CLI
      nixos-unstable.kubectl-cnpg # cloud native postgres manager cli, `kubectl cnpg`
      nixos-unstable.kubectl-view-allocations # `kubectl view allocations`
      nixos-unstable.kubelogin-oidc # for auth to KSZK Kubernetes cluster, `kubectl oidc-login`
      nixos-unstable.kubernetes-helm # kubernetes package manager
      pkgs.lsd # ls but rust
      nixos-unstable.nil # nix ls: refactorings
      nixos-unstable.nixd # nix ls: code completion and documentation for packages and options
      pkgs.nixfmt # official nix formatter
      pkgs.nmap # hackerman, `sudo nmap 192.168.0.0/24`
      pkgs.nodejs # slop machine
      pkgs.nvd # NixOS closure diff tool
      pkgs.onefetch # neofetch for git
      nixos-unstable.opencode # open source vibe coding cli
      pkgs.pstree # process tree
      pkgs.python3 # even slower slop machine
      pkgs.restic # backups
      pkgs.ripgrep # rg, find text in files
      nixos-unstable.ruff # python formatter/linter for helix
      pkgs.rustic # restic but rust
      pkgs.rustc # rust compiler
      pkgs.sl # train
      pkgs.smartmontools # ssd health
      pkgs.sqlcmd # sql server
      pkgs.sqlite # CLI for database in a single file, most used software in the world
      pkgs.sshfs # mount ssh
      pkgs.systemctl-tui
      pkgs.tcpdump
      nixos-unstable.tinymist # language server for typst
      nixos-unstable.ty # python ls for helix
      nixos-unstable.typst # LaTeX but like markdown and rust btw
      pkgs.typescript # duct tape for slopscript
      pkgs.unzip
      nixos-unstable.uv # faster python package manager
      nixos-unstable.vcluster
      pkgs.wakatime-cli # coding time tracker, might be needed when offline
      pkgs.wget
      pkgs.xclip
      pkgs.xz
      pkgs.yarn # yet another slopscript package manager
      pkgs.yt-dlp
      pkgs.zip # `zip -r zip.zip *.zip`
      pkgs.zoxide # cd but rust
    ];
  };

  programs.direnv.enable = true;
  programs.git.enable = true;
  programs.nix-ld.enable = true; # enables running dynamic binaries that haven't been patched for nixos
  programs.nix-ld.package = pkgs.nix-ld;
  services.tailscale.enable = true; # p2p vpn

  systemd.services.tailscaled.before = [ "nginx.service" ]; # make nginx wait for tailscale

  networking = {
    networkmanager.enable = true;
    firewall = {
      enable = true;
      trustedInterfaces = [ "tailscale0" ];
    };

    # Cloudflare DNS
    nameservers = [
      "1.1.1.1"
      "1.0.0.1"
      "2606:4700:4700::1111"
      "2606:4700:4700::1001"
    ];
  };

  # https://discourse.nixos.org/t/19963/2
  # https://github.com/NixOS/nixpkgs/issues/180175
  systemd.services.NetworkManager-wait-online.enable = false;

  programs.tmux = {
    enable = true;
    keyMode = "vi";
    plugins = [
      pkgs.tmuxPlugins.sensible
      pkgs.tmuxPlugins.catppuccin
    ];
    extraConfig = ''
      set-option -ga terminal-overrides ',alacritty:Tc'

      #https://wezfurlong.org/wezterm/shell-integration.html#user-vars
      set -g allow-passthrough on
    '';
  };

  # don't give up because of missing disks at startup
  systemd.enableEmergencyMode = false;

  users.users.albi = {
    isNormalUser = true;
    description = "Albert Ragány-Németh";
    extraGroups = [
      "networkmanager"
      "wheel"
      "docker"
      "vboxusers"
      "wireshark"
      "adbusers"
    ];
    packages = [ ];
  };

  home-manager.users.albi =
    {
      config,
      pkgs,
      ...
    }:
    {
      home.sessionPath = [ "${config.home.homeDirectory}/.dotnet/tools" ];

      programs.bash = {
        enable = true;

        shellAliases =
          let
            sounds = pkgs.callPackage ../pkgs/sounds.nix { };
          in
          {
            b = "headsetcontrol -b";
            bell = "(printf '\\a' && sleep .15 && printf '\\a' && sleep .4 && printf '\\a' && sleep .15 && printf '\\a')";
            c = "clear";
            c-hx = "(cd ~/.config/helix && hx .)";
            c-hyprland = "(cd ~/.config/hypr && hx hyprland.lua)";
            c-nix = "(cd ~/.config/nixos && hx .)";
            c-scripts = "(cd ~/.config/scripts && hx .)";
            cfg = "cd ~/.config";
            cl = "c && l";
            colors = "curl -s https://gist.githubusercontent.com/grhbit/db6c5654fa976be33808b8b33a6eb861/raw/1875ff9b84a014214d0ce9d922654bb34001198e/24-bit-color.sh | bash";
            cw = "comin watch";
            dw = "dotnet watch --non-interactive";
            e = "python3 $HOME/.config/scripts/print-env.py";
            ed = "hx";
            f = "fastfetch";
            fn = "fortnite";
            fortnite = "systemctl reboot --boot-loader-entry auto-windows";
            gf = "comin fetch";
            gs = "comin status";
            h = "curl -v -o /dev/null";
            l = "lsd -al --group-directories-first --date '+%Y.%m.%d %H:%M'";
            n = "${pkgs.mpv}/bin/mpv ${sounds.vine} --no-terminal >/dev/null 2>&1 & disown";
            nano = "hx";
            p = "${pkgs.mpv}/bin/mpv ${sounds.pipe} --volume=40 --no-terminal >/dev/null 2>&1 & disown";
            ports = "sudo ${pkgs.unixtools.netstat}/bin/netstat -tulpn";
            rb = "nh os switch";
            rbs = "nh os test";
            rbt = "nh os test";
            rsync = "rsync --progress";
            st = "systemctl-tui";
            sus = "systemctl suspend";
            td = "tree --depth";
            tree = "l --tree --group-directories-first";
            try = "nix-shell -p";
            update = "nix flake update --flake /home/albi/.config/nixos";
            v = "hx .";
          };

        # Runs for all shells (including non-interactive SSH commands).
        bashrcExtra = ''
          export PATH="$PATH:$HOME/.dotnet/tools:$HOME/.cargo/bin:$HOME/.cache/.bun/bin:$HOME/.npm-packages/bin"
          export NODE_PATH="$HOME/.npm-packages/lib/node_modules"
        '';

        # Runs only for interactive shells (yazi `y` wrapper is added by programs.yazi).
        initExtra = ''
          PS1='\[\033[${hostPromptColor}m\]\u@\h \[\033[01;33m\]\w \[\033[01;35m\]\$ \[\033[00m\]'
          eval "$(${pkgs.zoxide}/bin/zoxide init bash)"
        '';
      };

      home.file.".npmrc".text = ''
        prefix=~/.npm-packages
      '';

      # behind tailscale, don't care
      home.file.".wakatime.cfg".text = ''
        [settings]
        api_url = http://waka.alb1.hu/api
        api_key = b9753890-9f75-498f-9155-d19f2190de78
      '';

      programs.yazi = {
        enable = true;
        enableBashIntegration = true;
        shellWrapperName = "y";

        settings = {
          mgr = {
            show_hidden = true;
            sort_dir_first = true;
          };
        };
      };

      # DON'T TOUCH
      home.stateVersion = "23.05";
    };
  home-manager.useGlobalPkgs = true;
  home-manager.useUserPackages = true;

  services.nginx = {
    recommendedGzipSettings = true;
    recommendedOptimisation = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;
  };

  time.timeZone = "Europe/Budapest";

  i18n = {
    defaultLocale = "en_US.UTF-8";
    extraLocaleSettings = {
      LC_ADDRESS = "hu_HU.UTF-8";
      LC_IDENTIFICATION = "hu_HU.UTF-8";
      LC_MEASUREMENT = "hu_HU.UTF-8";
      LC_MONETARY = "hu_HU.UTF-8";
      LC_NAME = "hu_HU.UTF-8";
      LC_NUMERIC = "hu_HU.UTF-8";
      LC_PAPER = "hu_HU.UTF-8";
      LC_TELEPHONE = "hu_HU.UTF-8";
      LC_TIME = "hu_HU.UTF-8";
    };
  };

  services.journald.extraConfig = ''
    SystemMaxUse=300M
  '';

  # blank tty after 60 seconds
  boot.kernelParams = [ "consoleblank=60" ];

  # DON'T TOUCH
  system.stateVersion = "23.05";
}
