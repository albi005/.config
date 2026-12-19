# NixOS fleet management & GitOps deploy CLI (`deploy` and `fleet`).
#
# Provides:
#   - `deploy [input...]`       Interactive / direct flake.lock update -> PR -> prebuild -> nvd diff -> merge
#   - `deploy --dry-run [...]`  Preview rev diff + optional local build without pushing/PR/merging
#   - `deploy test <host>`      Push current branch to `host/<host>` with safety checks + `comin fetch`
#   - `deploy untest <host>`    Delete `host/<host>` and return host to `main`
#   - `fleet` / `deploy status` Fast parallel status table across all fleet hosts
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet;

  runtimePath = lib.makeBinPath [
    pkgs.coreutils
    pkgs.git
    pkgs.gh
    pkgs.gum
    pkgs.nvd
    config.nix.package
    config.programs.ssh.package
    config.services.tailscale.package
  ];

  fleetPackage = pkgs.stdenvNoCC.mkDerivation {
    pname = "nixos-fleet-cli";
    version = "1.0.0";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.makeWrapper ];

    installPhase = ''
      mkdir -p $out/libexec $out/bin
      install -m 0755 ${./fleet.py} $out/libexec/fleet.py
      substituteInPlace $out/libexec/fleet.py \
        --replace-fail '#!/usr/bin/env python3' '#!${pkgs.python3}/bin/python3'

      for bin in deploy fleet; do
        makeWrapper $out/libexec/fleet.py $out/bin/$bin \
          --set FLEET_PROG "$bin" \
          --prefix PATH : "${runtimePath}" \
          --set-default FLEET_HOSTS "${lib.concatStringsSep "," cfg.hosts}" \
          --set-default FLEET_REPO_URL "${cfg.repoUrl}" \
          --set-default FLEET_FLAKE_SUBDIR "${cfg.flakeSubdir}" \
          --set-default FLEET_SSH_USER "${cfg.sshUser}" \
          --set-default FLEET_DEFAULT_PREBUILD_HOSTS "${lib.concatStringsSep "," cfg.defaultPrebuildHosts}" \
          --set-default FLEET_EXPECTED_TAILNET "${cfg.expectedTailnet}" \
          --set-default FLEET_SSH_TIMEOUT "${toString cfg.sshTimeout}"
      done
    '';
  };
in
{
  options.fleet = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable the NixOS fleet management and GitOps deploy CLI (`deploy` / `fleet`).";
    };

    hosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "redstone"
        "netherite"
        "water"
        "iron"
        "slime"
      ];
      description = "NixOS hosts managed in the fleet.";
    };

    repoUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://github.com/albi005/.config.git";
      description = "GitOps repository URL tracked by comin.";
    };

    flakeSubdir = lib.mkOption {
      type = lib.types.str;
      default = "nixos";
      description = "Subdirectory containing flake.nix inside the config repository.";
    };

    sshUser = lib.mkOption {
      type = lib.types.str;
      default = "albi";
      description = "SSH user for reaching fleet hosts.";
    };

    defaultPrebuildHosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "iron" ];
      description = "Hosts pre-selected by default when pre-building closures in `deploy`.";
    };

    expectedTailnet = lib.mkOption {
      type = lib.types.str;
      default = "alb1.hu";
      description = "Primary Tailscale tailnet name used to highlight non-primary tailnets in `fleet status`.";
    };

    sshTimeout = lib.mkOption {
      type = lib.types.int;
      default = 3;
      description = "Default SSH ConnectTimeout (seconds) for parallel fleet probes.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = fleetPackage;
      description = "Built fleet CLI derivation providing `deploy` and `fleet`.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];
  };
}
