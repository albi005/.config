# AGENTS.md

Concise repo map for AI coding agents working in `albi005/infra`.

## Hard Rules

- **Public repository**: never commit secrets, tokens, API keys, or private personal data.
- **Never deploy to production** unless explicitly requested: do not merge to `main`, push `host/*` branches, or run `nixos-rebuild switch`, `nh os switch`, or `comin`.
- **Style**: minimal, maintainable, human-readable, fast. Format touched `.nix` files with `nixfmt`.

## Repo Layout

- `flake.nix` / `flake.lock` — Flake entry point defining `nixosConfigurations` and custom `packages`.
- `hosts/<host>/` — Per-machine entry points (`configuration.nix`, `hardware-configuration.nix`, and host-local service modules such as `hosts/iron/alb1.nix`), plus `hosts/template.nix`.
- `modules/` — Reusable NixOS & Home Manager modules shared across hosts.
- `pkgs/` — Custom Nix derivations (`modelsim`, `quartus-ii-13_1`, `kcl-language-server`, `cachyos-eac`, `epic-games-launcher`, `aquarea.nix`, `idokep.nix`, `sounds.nix`).
- `xdg-config-home/` — Live dotfiles symlinked to `~/.config` (local checkout lives at `~/src/infra`; hot-reloaded on `git pull`).
- `scripts/` — Reproducible `nix-shell` utility scripts.
- `.dev/` — Bun + Effect CLI (`dev init`, `dev update`), wired into `PATH` by `modules/dev-cli.nix`.

## Flake Inputs & Package Sets

- `nixos-2605` — Primary nixpkgs for all hosts (`pkgs`).
- `nixos-unstable` — Fast-moving CLI/dev/editor/browser packages (`specialArgs.nixos-unstable`).
- `nixos-2505` — Pinned solely for `ags_1` in `modules/desktop-min.nix` (gjs >= 1.86 / GIRepository 3.0 breaks `ags_1` at runtime). Remove once migrated off `ags_1`.
- `nixos-2511` — Used only by flake `packages.x86_64-linux` (`modelsim`, `quartus-ii-13_1`, `kcl-language-server`); not passed to hosts.

All shared package sets are instantiated once in `flake.nix` and passed to hosts via `specialArgs`. Feature-only NixOS modules (`stylix`, `nvf`) are imported by the modules that use them (`modules/desktop-min.nix`, `modules/neovim.nix`) rather than globally.

## Hosts

| Host | Role | Desktop / Server | Notable Config |
| :--- | :--- | :--- | :--- |
| `redstone` | Primary desktop | `desktop.nix` | NVIDIA, signed CachyOS EAC kernel (`fortnite.nix`), ZFS `media.nix`, `t3code.nix`, `nix-sharing.nix` builder/substituter, restic server + backup to `netherite` |
| `netherite` | Secondary desktop | `desktop.nix` | `t3code.nix`, `android-emulator.nix`, `fortnite.nix`, Postgres/MariaDB, restic server (`nix-sharing.nix` disabled) |
| `water` | MacBook laptop | `desktop.nix` | Tighter `nh.clean` & boot limit for small partition, `nix-sharing.nix`, manual `comin` updates |
| `iron` | Always-on home server | `server-only.nix` | Home Assistant, OTBR, Matter.js, Mosquitto, `alb1.nix`, `commute-runner.nix`, Docker services, `wakapi`, `cloudflared`, `postgresqlBackup`, restic -> `redstone`; no `nix-sharing` |
| `slime` | Always-on server | `server-only.nix` | MSSQL container, Samba shares, UPS, restic -> `iron`; isolated tailnet, no `nix-sharing` |

## Key Modules (`modules/`)

- `base.nix` — Shared CLI tools, `nh` + `nh.clean`, `bootvine`, `comin`, `dev-cli`, `restic`, `helix`, Tailscale, Home Manager bash/yazi/zoxide, shell aliases, and host-colored `$PS1`.
- `desktop-min.nix` — Minimal Wayland/Hyprland desktop (Ly, Hyprland+UWSM, PipeWire, Bluetooth, Stylix + Catppuccin Mocha, fonts, core GUI tools).
- `desktop.nix` — Full workstation layer importing `desktop-min.nix`, `agents.nix`, and `deploy.nix`, plus heavy GUI apps and browsers.
- `deploy.nix` — Interactive `deploy` CLI for bumping `flake.lock` inputs via PR + pre-build + `comin`.
- `comin.nix` — Pull-based GitOps deployment settings and `nh-clean` / `comin` conflict coordination.
- `dev-cli.nix` — `dev` CLI wrapper + lazy bash completions for `.dev/`.
- `restic.nix` — Shared restic backup hardening (Tailscale wait + randomized timer delay).
- `nix-sharing.nix` — Best-effort remote builds & substituter sharing over Tailscale SSH (personal desktops only; never on servers).
- `server-only.nix` — Server defaults (git `safe.directory` for `/home/albi/src/infra`).
- `helix.nix` / `neovim.nix` — Editor & LSP modules (`helix.nix` active; `neovim.nix` opt-in).
- `t3code.nix`, `agents.nix`, `android-emulator.nix`, `fortnite.nix`, `media.nix`, `dotnet.nix`, `dev.nix`, `cloudflared.nix`, `scanning.nix`, `icss.nix`.

## GitOps Workflow (`comin`)

- Merging to `main` deploys automatically to `iron`, `slime`, `redstone`, and `netherite` (300s poll, `switch`); `water` updates manually via `comin watch` (`cw`) then pressing `f`.
- Pushing `host/<hostname>` lets `comin` activate that branch with `test` (no boot entry) on a single host before merging.
- Local rebuilds use `nh os test` / `nh os switch` (with `programs.nh.flake = "/home/albi/src/infra"`). See `README.md` for full cheat sheets.

## Verification Commands

```sh
# Format Nix files
nixfmt flake.nix modules/*.nix hosts/*/*.nix

# Evaluate all 5 NixOS hosts
for h in iron netherite redstone slime water; do
  echo "=== $h ==="
  nix eval --raw ".#nixosConfigurations.$h.config.system.build.toplevel.drvPath"
  echo ""
done

# Build current host locally and inspect closure diff (never switches)
out="$(nix build --no-link --print-out-paths ".#nixosConfigurations.$(hostname).config.system.build.toplevel")"
nvd diff /run/current-system "$out"

# Run any ad-hoc tool not installed globally
nix shell nixpkgs#<pkg> -c <cmd>
```
