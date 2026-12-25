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
    ./agents.nix
    ./desktop-env.nix
  ];

  hardware.bluetooth.enable = true; # use with bluetuith
  services.displayManager.ly.enable = true;
  # services.desktopManager.plasma6.enable = true; # enable if you need x11. switch using login manager after exiting hyprland
  programs.java.enable = true;
  # programs.java.package = pkgs.jdk25;
  programs.kdeconnect.enable = true; # phone link
  programs.seahorse.enable = true; # gnome encryption key and password manager
  programs.wireshark.enable = true; # network protocol analyzer
  services.gnome.gnome-keyring.enable = true; # security credential store
  services.comin.desktop.enable = true; # desktop notifications on comin deploys
  services.gvfs.enable = true; # GNOME Virtual file system
  services.printing.enable = true;

  environment.systemPackages = with pkgs; [
    freeze # code screenshots cli
    # elixir # functional programming language
    # erlang
    gparted # disk partitioner
    hyprls
    imagemagick # 'convert' command for images

    # gnome-tweaks
    dconf-editor
    kdePackages.qtdeclarative # qmlls
    vscode
  ];

  users.users.albi.packages = with pkgs; [
    alacritty # terminal emulator
    appimage-run # `appimage-run Fortnite.AppImage`
    beeper # all your chats in one app
    bluetuith # bluetooth manager tui
    #dbeaver-bin # database client
    desktop-file-utils # needed by something
    # ffmpeg-full
    file-roller # archive manager
    #gimp # paint
    gnome-disk-utility # disk manager
    # google-chrome
    headsetcontrol # arctis nova 7 battery check
    #imhex # hex editor
    #kitty # terminal emulator
    #krita # paint but actually
    # libreoffice
    kdePackages.kruler # screen ruler
    kdePackages.kolourpaint # ms paint but linux
    loupe # image viewer
    nemo-with-extensions # file manager
    obsidian # notes
    remmina # remote desktop client
    (
      if config.networking.hostName != "redstone" then
        sioyek # fancy pdf reader
      else
        # HACK: fix Qt OpenGL context creation on Wayland
        # idk why it's only brokie on redstone
        (pkgs.symlinkJoin {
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
        })
    )
    # sqlitebrowser
    nixos-unstable.thunderbird # email client
    # tinymist # typst language server
    totem # videos
    # typst # LaTeX but rust
    # vscode
    wezterm # terminal emulator
    # wireshark
    # zed-editor
    inputs.zen-browser.packages."${stdenv.hostPlatform.system}".default # arc but based on firefox
    inputs.helium-browser.packages."${stdenv.hostPlatform.system}".default # chromium fork

    # Interactive GitOps deploy script: pick flake input(s) with gum, update
    # flake.lock in a clean temp clone, open a PR, optionally pre-build & copy
    # closures to target hosts (zero sudo on iron), merge, and trigger comin.
    (pkgs.writeShellScriptBin "deploy" ''
      set -euo pipefail

      git="${pkgs.git}/bin/git"
      gh="${pkgs.gh}/bin/gh"
      gum="${pkgs.gum}/bin/gum"
      jq="${pkgs.jq}/bin/jq"
      nix="${config.nix.package}/bin/nix"
      ssh="${config.programs.ssh.package}/bin/ssh"

      state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/deploy"
      mkdir -p "$state_dir"
      last_input_file="$state_dir/last-input"
      last_hosts_file="$state_dir/last-hosts"

      tmp="$(mktemp -d -t deploy-infra-XXXXXX)"
      trap 'rm -rf "$tmp"' EXIT

      echo "Cloning albi005/infra (main)..."
      "$git" clone --quiet --depth=1 --branch main https://github.com/albi005/infra.git "$tmp"
      cd "$tmp"

      if [[ $# -gt 0 ]]; then
        inputs=("$@")
      else
        last_input=""
        if [[ -f "$last_input_file" ]]; then
          last_input="$(cat "$last_input_file")"
        fi

        # Put the last-used input first so pressing Enter repeats it immediately,
        # while typing fuzzy-searches all flake inputs.
        mapfile -t available < <("$jq" -r --arg last "$last_input" '
          (.nodes.root.inputs | keys) as $keys |
          if ($last != "" and ($keys | index($last) != null)) then
            [$last] + ($keys | map(select(. != $last)))
          else
            $keys
          end | .[]
        ' flake.lock)

        selected="$("$gum" filter --height=20 \
          --header "Select flake input to update (type to search, Enter to pick)" \
          --placeholder "Search flake inputs..." \
          "''${available[@]}")"
        if [[ -z "$selected" ]]; then
          echo "No input selected."
          exit 0
        fi
        inputs=("$selected")
      fi

      printf '%s\n' "''${inputs[0]}" > "$last_input_file"

      old_lock="$(cat flake.lock)"
      echo "Updating flake input(s): ''${inputs[*]}..."
      "$nix" flake update --flake . "''${inputs[@]}"

      if "$git" diff --quiet flake.lock; then
        echo "Already up to date (flake.lock unchanged)."
        exit 0
      fi

      # Build a concise old -> new rev summary for the PR body.
      summary=""
      for inp in "''${inputs[@]}"; do
        old_rev="$(printf '%s' "$old_lock" | "$jq" -r --arg k "$inp" '.nodes[.nodes.root.inputs[$k]].locked | (.rev // .narHash // "?")' | cut -c1-7)"
        new_rev="$("$jq" -r --arg k "$inp" '.nodes[.nodes.root.inputs[$k]].locked | (.rev // .narHash // "?")' flake.lock | cut -c1-7)"
        if [[ "$old_rev" != "$new_rev" ]]; then
          summary+="- \`$inp\`: \`$old_rev\` -> \`$new_rev\`"$'\n'
        fi
      done
      echo ""
      printf '%s\n' "$summary"

      slug="$(IFS=-; echo "''${inputs[*]}")"
      branch="update/''${slug}-$(date +%Y%m%d-%H%M%S)"
      title="Update ''${inputs[*]}"

      "$git" checkout -q -b "$branch"
      "$git" add flake.lock
      "$git" commit -q -m "$title"
      "$git" push -q -u origin "$branch"

      pr_url="$("$gh" pr create --base main --head "$branch" --title "$title" --body "$(printf 'Updated flake input(s):\n\n%s' "$summary")")"
      pr_num="''${pr_url##*/}"
      echo "Opened PR #$pr_num: $pr_url"

      local_host="$(hostname)"
      host_choices=("iron")
      if [[ "$local_host" != "iron" ]]; then
        host_choices+=("$local_host")
      fi

      default_hosts="iron"
      if [[ -f "$last_hosts_file" ]]; then
        default_hosts="$(paste -sd, "$last_hosts_file")"
      fi

      choose_args=(--no-limit --header "Pre-build & push closure before merging? (Space to toggle, Enter to continue)")
      if [[ -n "$default_hosts" ]]; then
        choose_args+=(--selected="$default_hosts")
      fi

      mapfile -t prebuild_hosts < <("$gum" choose "''${choose_args[@]}" "''${host_choices[@]}" || true)
      if [[ ''${#prebuild_hosts[@]} -gt 0 ]]; then
        printf '%s\n' "''${prebuild_hosts[@]}" > "$last_hosts_file"
      else
        : > "$last_hosts_file"
      fi

      for host in "''${prebuild_hosts[@]}"; do
        echo "Building nixosConfigurations.$host..."
        out="$("$nix" build --no-link --print-out-paths ".#nixosConfigurations.$host.config.system.build.toplevel")"
        if [[ "$host" != "$local_host" ]]; then
          echo "Copying closure to $host..."
          "$nix" copy --to "ssh://albi@$host" --substitute-on-destination "$out"
        fi
      done

      if "$gum" confirm "Merge PR #$pr_num and trigger comin fetch?"; then
        "$gh" pr merge "$pr_num" --squash --delete-branch
        for host in "''${prebuild_hosts[@]}"; do
          if [[ "$host" == "$local_host" ]]; then
            comin fetch || true
          else
            "$ssh" "albi@$host" comin fetch || true
          fi
        done
        echo "Merged PR #$pr_num and triggered comin."
      else
        echo "Left PR #$pr_num open: $pr_url"
      fi
    '')
  ];

  fonts.packages = with pkgs; [
    corefonts
    vista-fonts # calibri
  ];

  services.udev.packages = [ pkgs.headsetcontrol ];

  hardware.i2c.enable = true;
}
