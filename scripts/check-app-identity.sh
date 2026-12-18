#!/bin/bash
# Compare the requirements macOS uses for two builds in one channel. Does not
# launch either app, read a Keychain item or change an access control list.
set -euo pipefail
if [[ $# != 3 || ( "$1" != studio.coset.nightly && "$1" != studio.coset.editor ) ]]; then
    echo "Usage: $0 bundle-id previous.app next.app" >&2
    exit 2
fi

channel=$1
shift
for bundle in "$@"; do
    /usr/bin/codesign --verify --deep --strict --all-architectures "$bundle"
    info="$bundle/Contents/Info.plist"
    if [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info") != "$channel" ]]; then
        echo "Expected two builds with bundle ID $channel." >&2
        exit 1
    fi
done

check_requirement() {
    local arch=$1 previous=$2 next=$3 requirement
    requirement=$(/usr/bin/codesign --display --arch "$arch" -r- "$previous" 2>&1 |
        sed -nE 's/^(# )?designated => //p')
    if [[ -z "$requirement" || "$requirement" == *cdhash* ]]; then
        echo "Coset needs a persistent signing identity for $arch." >&2
        exit 1
    fi
    /usr/bin/codesign --verify --strict --arch "$arch" -R="($requirement)" "$next"
}

for arch in arm64 x86_64; do
    check_requirement "$arch" "$1" "$2"
    check_requirement "$arch" "$2" "$1"
    echo "PASS  Both $arch builds satisfy each other's signing requirements"
done
