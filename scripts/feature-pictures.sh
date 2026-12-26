#!/bin/bash
# Draws the feature pictures of the GitHub page into docs/features. Needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")/.."
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
for name in panes path cut tree views sizes rename trash history text cloud jump; do
    "$chrome" --headless --user-data-dir="$profile" --allow-file-access-from-files --hide-scrollbars --force-device-scale-factor=2 \
        --default-background-color=00000000 --window-size=640,520 --screenshot="$PWD/docs/features/$name.png" "file://$PWD/scripts/feature-pictures.html#$name" 2>/dev/null
done
echo "Drew docs/features"
