{
  lib,
  stdenvNoCC,
  fetchurl,
  writeText,
  zstd,
  kmod,
  zfs,
  linuxPackagesFor,
  nixos-unstable,
}:
let
  kernelVersion = "7.3.9";
  kernelRelease = "1";
  modDirVersion = "${kernelVersion}-${kernelRelease}-cachyos-eac";
  nvidiaVersion = "620.85.02";
  systemdBootVersion = "263_1-1";

  kernelSrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/linux-cachyos-eac-${kernelVersion}-${kernelRelease}-x86_64.pkg.tar.zst";
    hash = "sha256-JaghjkGuXOTRzRzD6GvsHj2mEIbxEf8udTNBuUBxjHs=";
  };

  nvidiaOpenSrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/linux-cachyos-eac-nvidia-open-${kernelVersion}-${kernelRelease}-x86_64.pkg.tar.zst";
    hash = "sha256-dxkaQCSfpNBEEHbJ/JqpIvf8Daun8lU8y2XF8hmeSUw=";
  };

  zfsSrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/linux-cachyos-eac-zfs-${kernelVersion}-${kernelRelease}-x86_64.pkg.tar.zst";
    hash = "sha256-TVKHaftoeKvYewjNPtklqUuKFSMuiEjpuhGxPbRey8M=";
  };

  systemdBootSrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/systemd-boot-cachyos-signed-${systemdBootVersion}-x86_64.pkg.tar.zst";
    hash = "sha256-KBh93vyXQdOQ/HLkceLXDz0mv6l9pv5kT6Kzr1iNZLE=";
  };

  signingKeySrc = fetchurl {
    url = "https://mirror.cachyos.org/repo/x86_64/cachyos/cachyos-eac-signing-key-1-2-any.pkg.tar.zst";
    hash = "sha256-qnr47+0KwggYoPxCMiFQckI3arqzJJusQVJN3ztLxI0=";
  };

  mkSignedExtraModule =
    {
      pname,
      version,
      src,
      description,
    }:
    stdenvNoCC.mkDerivation {
      inherit pname version src;

      nativeBuildInputs = [ zstd ];

      dontUnpack = true;
      dontConfigure = true;
      dontBuild = true;
      # Keep PKCS#7 module signatures byte-for-byte intact.
      dontStrip = true;
      dontPatchELF = true;
      dontFixup = true;

      installPhase = ''
        mkdir -p work "$out/lib/modules/${modDirVersion}/extramodules"
        tar --zstd -xf "$src" -C work
        cp -a "work/usr/lib/modules/${modDirVersion}/extramodules/." \
          "$out/lib/modules/${modDirVersion}/extramodules/"

        # NixOS 26.11's aggregateModules (kmod/aggregator.nix) concatenates
        # <module>.ko.cer for every external module into modules.cer.
        find "$out/lib/modules/${modDirVersion}/extramodules" -type f -name '*.ko*' | while read -r ko; do
          touch "''${ko%%.ko*}.ko.cer"
        done
      '';

      meta = {
        inherit description;
        platforms = [ "x86_64-linux" ];
      };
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

        # NixOS 26.11's aggregateModules (kmod/aggregator.nix) expects modules.cer
        touch "$modules/lib/modules/${modDirVersion}/modules.cer"
      '';

      passthru = {
        version = kernelVersion;
        inherit modDirVersion;
        baseVersion = lib.versions.majorMinor kernelVersion;
        kernelAtLeast = lib.versionAtLeast kernelVersion;
        kernelOlder = lib.versionOlder kernelVersion;
        isZen = false;
        isLTS = false;
        target = "bzImage";
        buildDTBs = false;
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

  nvidiaOpenModule = mkSignedExtraModule {
    pname = "linux-cachyos-eac-nvidia-open";
    version = nvidiaVersion;
    src = nvidiaOpenSrc;
    description = "Pre-signed CachyOS EAC NVIDIA open kernel modules (${nvidiaVersion})";
  };

  zfsModule = mkSignedExtraModule {
    pname = "linux-cachyos-eac-zfs";
    # Match NixOS userspace zfs.version to satisfy boot.zfs.modulePackage assertion
    # (CachyOS ships OpenZFS 2.4.5-1 which is ioctl/ABI-compatible with 2.4.4 userspace).
    version = zfs.version;
    src = zfsSrc;
    description = "Pre-signed CachyOS EAC ZFS kernel modules";
  };

  nvidiaOpenUserspace = nixos-unstable.linuxPackages.nvidiaPackages.mkDriver {
    version = nvidiaVersion;
    sha256_64bit = "sha256-fk2KHmkMo9S5vVZQ0ZRQuGTvlw600Kizp038uEOV5TQ=";
    openSha256 = "sha256-pMAfJikevW482raBJdRBfqMwP9tJemA2znTVJRumPCo=";
    settingsSha256 = "sha256-FNI2CPrH4Bwde4lHH4jiR8veuZLkz9mzJqnYfRRkMws=";
    persistencedSha256 = "sha256-VpnStvOPKS7teaUY3enObBuDSaS4F1p71ZyXBV8T8as=";
  };

  nvidiaOpenPackage = nvidiaOpenUserspace.overrideAttrs (old: {
    passthru = old.passthru // {
      open = nvidiaOpenModule;
    };
  });

  systemdBootSigned = stdenvNoCC.mkDerivation {
    pname = "systemd-boot-cachyos-signed";
    version = systemdBootVersion;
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
  inherit
    kernel
    nvidiaOpenModule
    nvidiaOpenPackage
    zfsModule
    systemdBootSigned
    signingKey
    ;
  kernelPackages = linuxPackagesFor kernel;
}
