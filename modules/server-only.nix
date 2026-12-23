# Included by machines that are always-on servers (iron, slime).
# Don't import on machines also used as desktops.
{
  lib,
  ...
}:
{
  # Don't run missed GC jobs immediately at boot on servers.
  systemd.timers.nh-clean.timerConfig.Persistent = lib.mkForce false;

  # Allow root to inspect the local infra git checkout if needed.
  programs.git.config.safe.directory = "/home/albi/src/infra";

  # Provides fusermount3 + /etc/fuse.conf (opt-in since NixOS 26.11; needed for `restic mount`, etc.).
  programs.fuse.enable = true;
}
