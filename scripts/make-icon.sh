#!/bin/bash
# Compiles Resources/AppIcon.icon (open it in Icon Composer to change it) into Resources/CompiledIcon.
# Needs Xcode. The result is kept, so building the app itself does not.
set -euo pipefail
cd "$(dirname "$0")/.."
xcode="${XCODE:-/Volumes/NVMe/Applications/Xcode.app}"
export DEVELOPER_DIR="$xcode/Contents/Developer"
out=Resources/CompiledIcon
mkdir -p "$out"
"$DEVELOPER_DIR/usr/bin/actool" Resources/AppIcon.icon --compile "$out" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$out/partial.plist" > /dev/null
rm "$out/partial.plist"
if [ -n "${1:-}" ]; then
    "$xcode/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" Resources/AppIcon.icon --export-image \
        --output-file "$1" --platform macOS --rendition Default --width 512 --height 512 --scale 1 > /dev/null
fi
ls "$out"
