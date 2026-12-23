{
  config,
  lib,
  pkgs,
  nixos-unstable,
  ...
}:
let
  cfg = config.fortnite;
  cachyosEac = pkgs.callPackage ../pkgs/cachyos-eac { inherit nixos-unstable; };
  epicGamesLauncher = pkgs.callPackage ../pkgs/epic-games-launcher {
    umu-launcher-unwrapped = nixos-unstable.umu-launcher-unwrapped;
  };
  esp = config.boot.loader.efi.efiSysMountPoint;

  eacCheck = pkgs.writeShellApplication {
    name = "fortnite-eac-check";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
      gnused
      openssl
      sbctl
      sbsigntool
      tpm2-tools
    ];
    text = ''
      set -u
      EAC_CA="/etc/cachyos-eac/cachyos-eac-ca.crt"
      failed=0
      ok() { echo "[ OK ] $*"; }
      fail() { echo "[FAIL] $*"; failed=$((failed + 1)); }

      [ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo fortnite-eac-check"; exit 1; }

      if sbctl status | grep -q 'Secure Boot:.*Enabled'; then ok "Secure Boot enabled"; else fail "Secure Boot disabled"; fi
      if sbctl status | grep -q 'Setup Mode:.*Disabled'; then ok "Setup Mode disabled"; else fail "Firmware in Setup Mode"; fi
      if [ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null || true)" = "2" ]; then ok "TPM 2.0 present"; else fail "TPM 2.0 missing"; fi
      if [ -d /sys/class/tpm/tpm0/pcr-sha256 ]; then ok "TPM SHA-256 PCR bank active"; else fail "TPM SHA-256 PCR bank inactive"; fi

      if sbverify --cert "$EAC_CA" "${esp}/EFI/systemd/systemd-bootx64.efi" >/dev/null 2>&1; then
        ok "systemd-bootx64.efi is signed by CachyOS EAC CA"
      else
        fail "systemd-bootx64.efi is NOT signed by CachyOS EAC CA"
      fi

      if [[ "$(uname -r)" == *-cachyos-eac ]]; then
        ok "Running kernel: $(uname -r)"
      else
        fail "Not running CachyOS EAC kernel (current: $(uname -r))"
      fi

      if grep -q '\[integrity\]' /sys/kernel/security/lockdown 2>/dev/null; then ok "Lockdown in integrity mode"; else fail "Lockdown not in integrity mode"; fi
      if grep -q 'bpf' /sys/kernel/security/lsm 2>/dev/null; then ok "BPF LSM active"; else fail "BPF LSM not active"; fi
      if [ "$(cat /sys/module/module/parameters/sig_enforce 2>/dev/null || true)" = "Y" ]; then ok "Module signatures enforced"; else fail "Module signatures not enforced"; fi
      if [ "$(cat /proc/sys/kernel/kexec_load_disabled 2>/dev/null || true)" = "1" ]; then ok "kexec disabled"; else fail "kexec not disabled"; fi
      if [ -r /sys/kernel/btf/vmlinux ]; then ok "BTF available"; else fail "BTF missing"; fi
      if grep -qx -e DMA -e DMA-FQ /sys/kernel/iommu_groups/*/type 2>/dev/null; then ok "IOMMU enabled (non-passthrough)"; else fail "IOMMU disabled or in passthrough mode"; fi

      echo ""
      if [ "$failed" -eq 0 ]; then
        echo "All EAC Linux v2 checks passed!"
      else
        echo "$failed check(s) failed."
        exit 1
      fi
    '';
  };
in
{
  options.fortnite.useSignedCachyosKernel = lib.mkEnableOption ''
    daily-driving the pre-signed CachyOS EAC Linux v2 kernel and pre-signed systemd-boot
  '';

  config = lib.mkMerge [
    {
      # 32-bit & 64-bit Vulkan/OpenGL drivers (needed by Proton/launchers/overlays)
      hardware.graphics = {
        enable = true;
        enable32Bit = true;
      };

      # Gaming runtime & compositor helpers
      programs.gamemode.enable = true;
      programs.gamescope.enable = true;
      users.users.albi.extraGroups = [ "gamemode" ];

      # Provides org.freedesktop.Flatpak.Development (flatpak-session-helper) so
      # EAC Linux v2 setup inside umu-run's pressure-vessel container can run
      # `flatpak-spawn --host` without needing the Steam client open.
      services.flatpak.enable = true;

      # Allow running the native Epic Games Launcher Linux Preview AppImage directly
      programs.appimage = {
        enable = true;
        binfmt = true;
        package = pkgs.appimage-run.override {
          extraPkgs =
            pkgs: with pkgs; [
              alsa-lib
              libdrm
              libglvnd
              libpulseaudio
              libxkbcommon
              mesa
              nspr
              nss
              vulkan-loader
              wayland
            ];
        };
      };

      boot.kernelParams = [
        # Enforce IOMMU without passthrough (EAC Linux v2 checks for both
        # iommu.passthrough=0 and intel_iommu=on on /proc/cmdline even on AMD CPUs)
        "amd_iommu=on"
        "intel_iommu=on"
        "iommu.passthrough=0"
        "lockdown=integrity"
      ];

      # One-way runtime disable for kexec (required by EAC Linux v2)
      boot.kernel.sysctl."kernel.kexec_load_disabled" = 1;

      # EAC Linux v2 service installer (EasyAntiCheat_EOS_Setup) runs via pkexec
      # (which strips PATH to /usr/sbin:/usr/bin:/sbin:/bin) and installs systemd
      # units into /usr/lib/systemd/system/sockets.target.d.
      security.polkit.enablePkexecWrapper = true; # setuid pkexec wrapper (opt-in since 26.11)
      systemd.tmpfiles.rules = [
        "d /usr/lib 0755 root root -"
        "d /usr/lib/systemd 0755 root root -"
        "d /usr/lib/systemd/system 0755 root root -"
        "d /usr/lib/tmpfiles.d 0755 root root -"
        "d /usr/libexec 0755 root root -"
        "d /usr/local/bin 0755 root root -"
        "d /usr/local/sbin 0755 root root -"
        "d /usr/local/lib/systemd/system 0755 root root -"
        "d /usr/share/dbus-1/system.d 0755 root root -"
        "d /usr/share/polkit-1/actions 0755 root root -"
        "L+ /usr/bin/systemctl - - - - /run/current-system/sw/bin/systemctl"
      ];

      users.users.albi.packages = with pkgs; [
        epicGamesLauncher
        mangohud
        tpm2-tools
        vulkan-tools
      ];
    }

    (lib.mkIf cfg.useSignedCachyosKernel {
      boot.kernelPackages = cachyosEac.kernelPackages;

      # Use CachyOS's pre-signed ZFS and NVIDIA open kernel modules (with matching
      # 620.85.02 userspace) so module.sig_enforce=1 loads them cleanly.
      boot.zfs.modulePackage = lib.mkIf config.boot.zfs.enabled (lib.mkForce cachyosEac.zfsModule);
      hardware.nvidia = lib.mkIf (lib.elem "nvidia" config.services.xserver.videoDrivers) {
        open = lib.mkForce true;
        package = lib.mkForce cachyosEac.nvidiaOpenPackage;
      };

      # Exact LSM list required by EAC Linux v2 / CachyOS eac-status
      security.lsm = lib.mkForce [
        "landlock"
        "lockdown"
        "yama"
        "integrity"
        "bpf"
      ];

      boot.kernelParams = [
        "module.sig_enforce=1"
        "sysctl.kernel.kexec_load_disabled=1"
      ];

      # Keep CachyOS's pre-signed systemd-boot installed after every nixos-rebuild / comin deploy
      boot.loader.systemd-boot.extraInstallCommands = ''
        ${pkgs.coreutils}/bin/cp --no-preserve=mode,ownership -f \
          ${cachyosEac.systemdBootSigned}/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
          ${esp}/EFI/systemd/systemd-bootx64.efi
        ${pkgs.coreutils}/bin/cp --no-preserve=mode,ownership -f \
          ${cachyosEac.systemdBootSigned}/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
          ${esp}/EFI/BOOT/BOOTX64.EFI
      '';

      # Install CachyOS EAC CA certs for Secure Boot enrollment & verification
      environment.etc."cachyos-eac/cachyos-eac-ca.crt".source =
        "${cachyosEac.signingKey}/share/cachyos-eac/cachyos-eac-ca.crt";
      environment.etc."cachyos-eac/cachyos-eac-ca.der".source =
        "${cachyosEac.signingKey}/share/cachyos-eac/cachyos-eac-ca.der";

      environment.systemPackages = with pkgs; [
        eacCheck
        efibootmgr
        sbctl
        sbsigntool
      ];
    })
  ];
}
