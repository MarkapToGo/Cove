#!/bin/bash
# Draws the pictures of the GitHub page: scripts/pictures/*.html becomes docs/pictures/*.png. Needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/pictures
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
for picture in features:4090 small:1548 languages:436 install:420 files:764; do
    name=${picture%:*}
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --user-data-dir="$profile" --allow-file-access-from-files --hide-scrollbars \
        --force-device-scale-factor=2 --default-background-color=00000000 --window-size=1300,"${picture#*:}" \
        --screenshot="$PWD/docs/pictures/$name.png" "file://$PWD/scripts/pictures/$name.html" 2>/dev/null
done
echo "Drew docs/pictures"
