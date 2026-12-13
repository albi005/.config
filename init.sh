#! /usr/bin/env nix-shell
#! nix-shell -i bash
#! nix-shell -p bash git gum neovim helix nixd nano
# shellcheck shell=bash
# https://nix.dev/tutorials/first-steps/reproducible-scripts

set -euo pipefail

CONFIG_DIR="${CONFIG_DIR:-$HOME/.config}"
REPO_URL="${REPO_URL:-https://github.com/albi005/.config.git}"
HARDWARE_CONFIG="${HARDWARE_CONFIG:-/etc/nixos/hardware-configuration.nix}"
NIXOS_REBUILD="${NIXOS_REBUILD:-sudo nixos-rebuild}"

if [[ ! -f "$HARDWARE_CONFIG" ]]; then
  echo "Error: $HARDWARE_CONFIG not found." >&2
  exit 1
fi

EDITOR=$(gum choose --header "EDITOR=" "hx" "nvim --clean" "nano")
[[ -n "$EDITOR" ]] || exit 1
export EDITOR

HOSTNAME=""
while true; do
  HOSTNAME=$(gum input --prompt "HOSTNAME=" --placeholder "e.g. diamond" --value "$HOSTNAME")
  if [[ -z "$HOSTNAME" ]]; then
    echo "Hostname cannot be empty." >&2
    continue
  fi
  if [[ ! "$HOSTNAME" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
    echo "Invalid hostname '$HOSTNAME': use lowercase letters, digits, and hyphens (start with a letter, no trailing hyphen)." >&2
    continue
  fi
  break
done
export HOSTNAME

mkdir -p "$(dirname "$CONFIG_DIR")"
tmp_config=$(mktemp -d "$(dirname "$CONFIG_DIR")/.config.init.XXXXXX")
cleanup() {
  rm -rf "$tmp_config"
}
trap cleanup EXIT

git clone --recurse-submodules "$REPO_URL" "$tmp_config"

if [[ -e "$CONFIG_DIR" ]]; then
  backup="${CONFIG_DIR}.bak.$(date +%Y%m%d-%H%M%S)"
  echo "Backing up existing $CONFIG_DIR to $backup"
  mv "$CONFIG_DIR" "$backup"
fi
mv "$tmp_config" "$CONFIG_DIR"

cd "$CONFIG_DIR/nixos"
mkdir -p "hosts/$HOSTNAME"
cp "$HARDWARE_CONFIG" "hosts/$HOSTNAME/hardware-configuration.nix"

if [[ ! -f "hosts/$HOSTNAME/configuration.nix" ]]; then
  cp template.nix "hosts/$HOSTNAME/configuration.nix"
  sed -i "s/HOSTNAME/$HOSTNAME/g" "hosts/$HOSTNAME/configuration.nix"
fi

echo "Add \`$HOSTNAME = mkHost \"$HOSTNAME\";\` to nixosConfigurations in flake.nix, then review hosts/$HOSTNAME/configuration.nix."
read -ra editor_cmd <<< "$EDITOR"
"${editor_cmd[@]}" flake.nix "hosts/$HOSTNAME/configuration.nix"

git add flake.nix "hosts/$HOSTNAME"

read -ra rebuild_cmd <<< "$NIXOS_REBUILD"
"${rebuild_cmd[@]}" switch --flake "$CONFIG_DIR/nixos#$HOSTNAME"

cat <<EOF

Switch complete!

Next steps (comin GitOps):
  comin polls 'origin/main' every 60s and will fail until '$HOSTNAME' is pushed to main.
  1. Commit and push hosts/$HOSTNAME/ and flake.nix to main, OR
  2. Pause comin in the meantime with: comin suspend (resume later with: comin resume)
EOF
