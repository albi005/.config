#!/usr/bin/env bash
set -euo pipefail

cd "$HOME"
curl -fsSL https://raw.githubusercontent.com/albi005/.config/main/init.ts -o ./init.ts
chmod +x ./init.ts
exec ./init.ts
