{
  lib,
  fetchurl,
  appimageTools,
}:
let
  pname = "epic-games-launcher";
  version = "0.125.0+g9b596b0";

  src = fetchurl {
    name = "EpicGamesLauncher-0.125.0.AppImage";
    url = "https://content-download-egs.distro.on.epicgames.com/Builds/EGLv2/0.125.0%2Bg9b596b0/Linux/EpicGamesLauncher-x86_64.AppImage";
    hash = "sha256-cfPraPfDgITGYUvr0SQZfzKPlxby3+9tbVkAFdTF1FQ=";
  };

  appimageContents = appimageTools.extractType2 {
    inherit pname version src;
  };
in
appimageTools.wrapType2 {
  inherit pname version src;

  extraPkgs =
    pkgs: with pkgs; [
      alsa-lib
      cacert
      curl
      gamemode
      gmp
      gnutls
      gst_all_1.gst-libav
      gst_all_1.gst-plugins-bad
      gst_all_1.gst-plugins-base
      gst_all_1.gst-plugins-good
      gst_all_1.gst-plugins-ugly
      gst_all_1.gstreamer
      krb5
      libdrm
      libglvnd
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
      pipewire
      SDL2
      vulkan-loader
      wayland
    ];

  multiPkgs =
    pkgs:
    appimageTools.defaultFhsEnvArgs.multiPkgs pkgs
    ++ (with pkgs; [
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
    ]);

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
    description = "Official Epic Games Launcher (Linux Preview)";
    homepage = "https://launcher.epicgames.com/";
    platforms = [ "x86_64-linux" ];
    mainProgram = pname;
  };
}
