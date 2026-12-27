#!/bin/bash
# Everything for one release in build/release: the installer, the update and its signature.
# Usage: COVE_UPDATE_KEY=… scripts/make-release.sh 0.2.0 [build number]
# COVE_CERTIFICATE (a .p12 file in Base64) and COVE_CERTIFICATE_PASSWORD sign the app with the project's own certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$1
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "The version has to look like 1.2.3."; exit 1; }
work=$(mktemp -d); trap 'security delete-keychain "$work/sign.keychain-db" 2>/dev/null || true; rm -rf "$work"' EXIT
if [ -n "${COVE_CERTIFICATE:-}" ]; then
    # A keychain of its own, gone afterwards. The user's keychains stay as they are.
    export COVE_KEYCHAIN="$work/sign.keychain-db"
    pass=$(uuidgen)
    base64 -d <<< "$COVE_CERTIFICATE" > "$work/sign.p12"
    security create-keychain -p "$pass" "$COVE_KEYCHAIN"
    security unlock-keychain -p "$pass" "$COVE_KEYCHAIN"
    security import "$work/sign.p12" -k "$COVE_KEYCHAIN" -P "$COVE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign > /dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$COVE_KEYCHAIN" > /dev/null
    COVE_IDENTITY=$(security find-certificate -Z "$COVE_KEYCHAIN" | awk '/SHA-1/ { print $NF; exit }')
    export COVE_IDENTITY
fi
COVE_ARCHS="${COVE_ARCHS-arm64 x86_64}" COVE_VERSION="$version" COVE_BUILD="${2:-1}" scripts/build-app.sh
codesign --verify --strict build/Cove.app
# With another certificate, or none, every user would lose the permissions they gave.
[ -n "${COVE_TRIAL:-}" ] || codesign -d -r- build/Cove.app 2>&1 | grep -q 'certificate leaf = H"937cdf79247d1c0f4d87fe483b52d1be1f800a62"' || { echo "Signed with another certificate than before"; exit 1; }
scripts/make-dmg.sh
rm -rf build/release; mkdir -p build/release
cp build/Cove.dmg build/release/Cove.dmg
ditto -c -k --keepParent build/Cove.app build/release/Cove.zip
swift scripts/sign-update.swift "$version" build/release/Cove.zip build/release
ls -lh build/release
