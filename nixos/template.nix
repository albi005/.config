{ config, pkgs, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/base.nix
    ../../modules/desktop.nix
    # ../../modules/server-only.nix # replace desktop.nix for headless servers
    # ../../modules/nix-sharing.nix
  ];

  networking.hostName = "HOSTNAME";
}
