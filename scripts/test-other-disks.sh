#!/bin/bash
# Tests copying and moving between disks, using small throwaway disk images.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
mounted=()
finish() { for m in ${mounted[@]+"${mounted[@]}"}; do hdiutil detach -quiet "$m" || true; done
    # Ejecting only unmounts an image and leaves its device behind.
    hdiutil info | awk -v work="$work" '/^image-path/ { mine = index($0, work) > 0 } mine && $1 ~ /^\/dev\/disk[0-9]+$/ { print $1; mine = 0 }' | while read -r disk; do hdiutil detach -quiet "$disk" 2>/dev/null || true; done
    rm -rf "$work"; }
trap finish EXIT
for format in APFS ExFAT; do
    hdiutil create -quiet -size 40m -fs "$format" -volname COVETEST "$work/$format.dmg"
    mkdir "$work/$format"
    hdiutil attach -quiet -nobrowse -mountpoint "$work/$format" "$work/$format.dmg"
    mounted+=("$work/$format")
    echo "$format:"
    COVE_OTHER_DISK="$work/$format" swift test --filter betweenDisks 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'error:|recorded an issue|Test run with' | cut -c1-300
done
hdiutil create -quiet -size 20m -fs "Case-sensitive APFS" -volname COVECASE "$work/case.dmg"
mkdir "$work/case"
hdiutil attach -quiet -nobrowse -mountpoint "$work/case" "$work/case.dmg"
mounted+=("$work/case")
echo "Upper and lower case:"
COVE_CASE_DISK="$work/case" swift test --filter renamingEndsWhenANameIsTaken 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'error:|recorded an issue|Test run with' | cut -c1-300
hdiutil create -quiet -size 20m -fs APFS -volname COVEEJECT "$work/eject.dmg"
mkdir "$work/eject"
hdiutil attach -quiet -nobrowse -mountpoint "$work/eject" "$work/eject.dmg"
mounted+=("$work/eject")
echo "Eject:"
COVE_EJECT_DISK="$work/eject" swift test --filter ejectsDisk 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'error:|recorded an issue|Test run with' | cut -c1-300
