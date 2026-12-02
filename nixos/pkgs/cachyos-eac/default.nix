{
  lib,
  stdenvNoCC,
  fetchurl,
  writeText,
  zstd,
  kmod,
  linuxPackagesFor,
}:
let
  kernelVersion = "7.3.5";
  kernelRelease = "2";
  modDirVersion = "${kernelVersion}-${kernelRelease}-cachyos-eac";

  kernelSrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/linux-cachyos-eac-${kernelVersion}-${kernelRelease}-x86_64.pkg.tar.zst";
    hash = "sha256-i5PoJSXsbmdX1rHY+yLGG0cJ+7YjmuqZEX6d+ZIHi/k=";
  };

  systemdBootSrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/systemd-boot-cachyos-signed-262.2_1-1-x86_64.pkg.tar.zst";
    hash = "sha256-VVOov5qZydkkFEFOmRT7A1YIrr8AnDea8NNnJXqt/KY=";
  };

  signingKeySrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/cachyos-eac-signing-key-1-2-any.pkg.tar.zst";
    hash = "sha256-qnr47+0KwggYoPxCMiFQckI3arqzJJusQVJN3ztLxI0=";
  };

  kernel = lib.makeOverridable (
    { ... }:
    stdenvNoCC.mkDerivation {
      pname = "linux-cachyos-eac";
      version = "${kernelVersion}-${kernelRelease}";
      src = kernelSrc;

      outputs = [
        "out"
        "modules"
      ];

      nativeBuildInputs = [
        zstd
        kmod
      ];

      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      # Never strip or patch binaries: PE and module signatures must stay byte-for-byte intact.
      dontStrip = true;
      dontPatchELF = true;
      dontFixup = true;

      installPhase = ''
        mkdir -p work "$out" "$modules/lib/modules"
        tar --zstd -xf "$src" -C work

        cp -a "work/usr/lib/modules/${modDirVersion}/vmlinuz" "$out/bzImage"
        cp -a "work/usr/lib/modules/${modDirVersion}" "$modules/lib/modules/${modDirVersion}"
        rm -f "$modules/lib/modules/${modDirVersion}/vmlinuz"

        # Generate modules.dep / modules.alias without touching any .ko.zst signatures
        depmod -b "$modules" "${modDirVersion}"
      '';

      passthru = {
        version = kernelVersion;
        inherit modDirVersion;
        baseVersion = lib.versions.majorMinor kernelVersion;
        kernelAtLeast = lib.versionAtLeast kernelVersion;
        kernelOlder = lib.versionOlder kernelVersion;
        isZen = false;
        isLTS = false;
        kernelPatches = [ ];
        configfile = writeText "linux-cachyos-eac-config" ''
          CONFIG_ARCH_MMAP_RND_BITS_MAX=32
          CONFIG_ARCH_MMAP_RND_COMPAT_BITS_MAX=16
          CONFIG_MODULES=y
          CONFIG_FW_LOADER=y
          CONFIG_IA32_EMULATION=y
        '';
        config =
          let
            values = {
              CONFIG_MODULES = "y";
              CONFIG_FW_LOADER = "y";
              CONFIG_IA32_EMULATION = "y";
              CONFIG_RUST = "n";
            };
          in
          values
          // {
            getValue = attr: values."CONFIG_${attr}" or null;
            isSet = attr: builtins.hasAttr "CONFIG_${attr}" values;
            isYes = attr: (values."CONFIG_${attr}" or null) == "y";
            isNo = attr: (values."CONFIG_${attr}" or null) == "n";
            isModule = attr: (values."CONFIG_${attr}" or null) == "m";
            isEnabled = attr: builtins.elem (values."CONFIG_${attr}" or null) [ "y" "m" ];
            isDisabled = attr: !(builtins.elem (values."CONFIG_${attr}" or null) [ "y" "m" ]);
          };
        features = {
          efiBootStub = true;
          ia32Emulation = true;
          iwlwifi = true;
          needsCifsUtils = true;
          netfilterRPFilter = true;
        };
      };

      meta = {
        description = "Pre-signed CachyOS EAC Linux v2 kernel binary";
        platforms = [ "x86_64-linux" ];
      };
    }
  ) { };

  systemdBootSigned = stdenvNoCC.mkDerivation {
    pname = "systemd-boot-cachyos-signed";
    version = "262.2_1-1";
    src = systemdBootSrc;

    nativeBuildInputs = [ zstd ];

    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;
    dontPatchELF = true;
    dontFixup = true;

    installPhase = ''
      mkdir -p work "$out/lib/systemd/boot/efi"
      tar --zstd -xf "$src" -C work
      cp -a work/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
        "$out/lib/systemd/boot/efi/systemd-bootx64.efi.signed"
    '';
  };

  signingKey = stdenvNoCC.mkDerivation {
    pname = "cachyos-eac-signing-key";
    version = "1-2";
    src = signingKeySrc;

    nativeBuildInputs = [ zstd ];

    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;
    dontPatchELF = true;
    dontFixup = true;

    installPhase = ''
      mkdir -p work "$out/share/cachyos-eac"
      tar --zstd -xf "$src" -C work
      cp -a work/usr/share/cachyos-eac/cachyos-eac-ca.crt "$out/share/cachyos-eac/"
      cp -a work/usr/share/cachyos-eac/cachyos-eac-ca.der "$out/share/cachyos-eac/"
    '';
  };
in
{
  inherit kernel systemdBootSigned signingKey;
  kernelPackages = linuxPackagesFor kernel;
}
