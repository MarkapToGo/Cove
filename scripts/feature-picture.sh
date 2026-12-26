#!/bin/bash
# Draws the feature picture of the GitHub page, docs/features.png. Needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")/.."
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --user-data-dir="$profile" --allow-file-access-from-files --hide-scrollbars \
    --force-device-scale-factor=2 --default-background-color=00000000 --window-size=1300,4090 \
    --screenshot="$PWD/docs/features.png" "file://$PWD/scripts/feature-picture.html" 2>/dev/null
echo "Drew docs/features.png"
