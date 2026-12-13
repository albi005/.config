#!/usr/bin/env bash
set -euo pipefail

cd "$HOME"
curl -fsSL https://raw.githubusercontent.com/albi005/.config/main/init.sh -o ./init.sh
chmod +x ./init.sh
exec ./init.sh
