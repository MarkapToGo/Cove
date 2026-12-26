#!/bin/bash
# Builds build/Cove.app. Needs only Apple's command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."

# COVE_ARCHS="arm64 x86_64" builds for Apple silicon and Intel in one app. Without it, only for this Mac.
flags=(-c release)
for arch in ${COVE_ARCHS:-}; do flags+=(--arch "$arch"); done
swift build "${flags[@]}" --product Cove
app="build/Cove.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build "${flags[@]}" --show-bin-path)/Cove" "$app/Contents/MacOS/Cove"
cp Resources/Info.plist "$app/Contents/Info.plist"
# The release sets both. The build number has to grow with every release.
[ -z "${COVE_VERSION:-}" ] || plutil -replace CFBundleShortVersionString -string "$COVE_VERSION" "$app/Contents/Info.plist"
# Only released copies update themselves.
[ -z "${COVE_VERSION:-}" ] || plutil -insert CoveUpdates -bool true "$app/Contents/Info.plist"
[ -z "${COVE_BUILD:-}" ] || plutil -replace CFBundleVersion -string "$COVE_BUILD" "$app/Contents/Info.plist"
cp Resources/CompiledIcon/* "$app/Contents/Resources/"
cp -R Resources/en.lproj Resources/de.lproj Resources/Logos Resources/Templates Resources/AppIcons "$app/Contents/Resources/"
# Not Apple's Developer ID: a downloaded copy has to be allowed once in the system settings.
# Releases use a certificate of the project's own, so macOS sees every version as the same app and keeps
# the permissions the user gave. Without one (COVE_IDENTITY, COVE_KEYCHAIN) the copy is signed for this Mac only.
if [ -n "${COVE_IDENTITY:-}" ]; then
    codesign --force --sign "$COVE_IDENTITY" --keychain "$COVE_KEYCHAIN" --timestamp=none "$app"
else
    codesign --force --sign - "$app"
fi
echo "Built $app"
