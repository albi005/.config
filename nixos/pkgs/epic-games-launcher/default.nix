{
  lib,
  stdenvNoCC,
  fetchurl,
  fetchFromGitHub,
  appimageTools,
  steam,
  umu-launcher-unwrapped,
  writeShellScript,
  gnugrep,
}:
let
  pname = "epic-games-launcher";
  version = "0.127.0+gc5cf008";
  # Use GE-Proton (not UMU-Proton) so H.264/AAC Media Foundation decoders are
  # included for Fortnite's ElectraPlayer videos, while still running inside
  # umu-run's Steam Linux Runtime (sniper) container.
  defaultProtonPin = "GE-Proton11-16";

  src = fetchurl {
    name = "EpicGamesLauncher-0.127.0.AppImage";
    url = "https://content-download-egs.distro.on.epicgames.com/Builds/EGLv2/0.127.0%2Bgc5cf008/Linux/EpicGamesLauncher-x86_64.AppImage";
    hash = "sha256-tIZvBOy6kLjUYXP7avxd0fXuoMCkL+LOBzk3iURb3T8=";
  };

  eglUmuSrc = fetchFromGitHub {
    owner = "Open-Wine-Components";
    repo = "egl-umu";
    rev = "98a8fba298911915b7e98cb45018c41d1836603e";
    hash = "sha256-B/ychBf7JQfCv9pcCG1rg9kU17IOKPH7TpaREGF6gO0=";
  };

  appimageContents = appimageTools.extractType2 {
    inherit pname version src;
  };

  eglUmuHelpers = stdenvNoCC.mkDerivation {
    pname = "egl-umu-helpers";
    version = "0-unstable-2026-12-03";
    src = eglUmuSrc;

    nativeBuildInputs = [ gnugrep ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      install -d "$out/libexec/epic-games-launcher" "$out/share/epic-games-launcher"

      install -m 755 rpm/umu-proton-shim  "$out/libexec/epic-games-launcher/umu-proton-shim"
      install -m 755 rpm/umu-proton-hook  "$out/libexec/epic-games-launcher/umu-proton-hook"
      install -m 755 rpm/umu-proton-fetch "$out/libexec/epic-games-launcher/umu-proton-fetch"

      substituteInPlace \
        "$out/libexec/epic-games-launcher/umu-proton-shim" \
        "$out/libexec/epic-games-launcher/umu-proton-hook" \
        --replace-fail '@EGL_DEFAULT_PIN@' '${defaultProtonPin}'

      # Strip AppImage GTK/GStreamer/LD_LIBRARY_PATH env vars before exec'ing umu-run
      # so the AppImage's bundled WebKit GStreamer subset cannot pollute Proton media playback.
      substituteInPlace "$out/libexec/epic-games-launcher/umu-proton-shim" \
        --replace-fail 'unset STEAM_COMPAT_DATA_PATH STEAM_COMPAT_CLIENT_INSTALL_PATH' \
          'unset STEAM_COMPAT_DATA_PATH STEAM_COMPAT_CLIENT_INSTALL_PATH APPDIR APPIMAGE LD_LIBRARY_PATH GST_PLUGIN_SYSTEM_PATH_1_0 GST_PLUGIN_PATH_1_0 GST_PLUGIN_SCANNER_1_0 GST_PTP_HELPER_1_0 GST_REGISTRY_REUSE_PLUGIN_SCANNER GIO_EXTRA_MODULES GIO_MODULE_DIR FONTCONFIG_FILE GTK_DATA_PREFIX GTK_THEME GDK_BACKEND GSETTINGS_SCHEMA_DIR GI_TYPELIB_PATH GTK_EXE_PREFIX GTK_PATH GTK_IM_MODULE_FILE GDK_PIXBUF_MODULE_FILE'

      # Pre-extract the launcher's built-in GE-Proton pin so umu-proton-hook
      # does not have to grep the 240 MB binary at runtime.
      pin=$(grep -aoE -m1 'proton-ge-custom/releases/download/GE-Proton[0-9A-Za-z.-]+/' \
        "${appimageContents}/usr/bin/EpicGamesLauncher" 2>/dev/null | head -n1 | cut -d/ -f4 || true)
      if [ -n "$pin" ]; then
        printf '%s\n' "$pin" > "$out/share/epic-games-launcher/proton-runtime-pin"
      fi
    '';
  };
in
steam.buildRuntimeEnv {
  inherit pname version;
  executableName = pname;

  # EAC Linux v2 setup extracts EasyAntiCheat_EOS_Setup to /tmp and runs it via
  # host systemd-run --user, so /tmp must be shared with the host.
  privateTmp = false;
  dieWithParent = false;

  extraPkgs =
    pkgs:
    [
      umu-launcher-unwrapped
      eglUmuHelpers
    ]
    ++ (with pkgs; [
      alsa-lib
      at-spi2-atk
      cacert
      cairo
      curl
      dbus
      diffutils
      e2fsprogs
      findutils
      gamemode
      gawk
      gdk-pixbuf
      glib
      gmp
      gnugrep
      gnused
      gnutar
      gnutls
      gtk3
      gzip
      inotify-tools
      krb5
      libdrm
      libglvnd
      libnotify
      libpulseaudio
      libsecret
      libtasn1
      libunwind
      libva
      libxkbcommon
      mangohud
      mesa
      nettle
      nspr
      nss
      ocl-icd
      openldap
      openssl
      p11-kit
      pango
      pipewire
      SDL2
      util-linux
      vulkan-loader
      wayland
      libx11
      libxscrnsaver
      libxcursor
      libxi
      libxrandr
      libxtst
      libxcb
      zlib
    ]);

  extraLibraries =
    pkgs: with pkgs; [
      alsa-lib
      curl
      gnutls
      libdrm
      libglvnd
      libpulseaudio
      mesa
      openssl
      p11-kit
      vulkan-loader
    ];

  runScript = writeShellScript "epic-games-launcher-wrapped" ''
    export EGL_DISABLE_SELF_UPDATE=1
    export APPDIR="${appimageContents}"
    /usr/libexec/epic-games-launcher/umu-proton-hook --watch $$ </dev/null >/dev/null 2>&1 &
    exec "${appimageContents}/AppRun" "$@"
  '';

  extraInstallCommands = ''
    install -d "$out/share/applications" "$out/share/pixmaps"
    for f in ${appimageContents}/*.desktop; do
      [ -f "$f" ] || continue
      install -m 444 "$f" "$out/share/applications/${pname}.desktop"
      substituteInPlace "$out/share/applications/${pname}.desktop" \
        --replace-quiet 'Exec=AppRun' 'Exec=${pname}' \
        --replace-quiet 'Exec=EpicGamesLauncher' 'Exec=${pname}'
    done
    if [ -d "${appimageContents}/usr/share/icons" ]; then
      cp -r "${appimageContents}/usr/share/icons" "$out/share/"
    fi
    for icon in ${appimageContents}/*.png ${appimageContents}/*.svg; do
      [ -f "$icon" ] || continue
      cp -a "$icon" "$out/share/pixmaps/"
    done
  '';

  meta = {
    description = "Official Epic Games Launcher (Linux Preview) with egl-umu Steam Linux Runtime integration";
    homepage = "https://launcher.epicgames.com/";
    platforms = [ "x86_64-linux" ];
    mainProgram = pname;
  };
}
