#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC2016
nix-shell -p git bun neovim helix nixd nano --run '
  set -euo pipefail
  tmp=$(mktemp -d)
  trap "rm -rf \"$tmp\"" EXIT
  git clone --depth=1 https://github.com/albi005/.config.git "$tmp"
  bun install --cwd "$tmp/.dev" --frozen-lockfile --silent
  bun "$tmp/.dev/cli.ts" init
'
