#!/bin/bash
# Prepare the three GitHub release assets. Publishing is a separate step.
set -euo pipefail
cd "$(dirname "$0")/.."
app=.build/Release/Coset.app
info="$app/Contents/Info.plist"
repo=https://github.com/petitnau/coset
sparkle=$(scripts/sparkle.sh)
account=studio.coset.editor
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")" == "$account" ]]
codesign --verify --deep --strict "$app"
for exe in "$app"/Contents/{MacOS/Coset,Helpers/coset,Helpers/CosetStatus}; do
    lipo "$exe" -verify_arch arm64 x86_64
done
stage=$(mktemp -d "$PWD/.build/packages-XXXXXX")
prefix="$repo/releases/download/v$version/"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/Coset-macOS.zip"
cp docs/Release.md "$stage/Coset-macOS.md"
"$sparkle/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
    --embed-release-notes --download-url-prefix "$prefix" --link "$repo" "$stage"
signature=$(python3 - "$info" "$stage" "$prefix" <<'PY'
import plistlib
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

info = plistlib.loads(Path(sys.argv[1]).read_bytes())
root = Path(sys.argv[2])
zipfile = root / "Coset-macOS.zip"
feed = ET.parse(root / "appcast.xml")
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
item, = feed.findall("./channel/item")
assert item.findtext(ns+"version") == info["CFBundleVersion"]
assert item.findtext(ns+"shortVersionString") == info["CFBundleShortVersionString"]
assert feed.findtext(".//"+ns+"bundleIdentifier") == info["CFBundleIdentifier"]
assert info["SUFeedURL"] == "https://github.com/petitnau/coset/releases/latest/download/appcast.xml"
enclosure = item.find("enclosure")
assert enclosure.get("url") == sys.argv[3] + zipfile.name
assert int(enclosure.get("length")) == zipfile.stat().st_size
print(enclosure.attrib[ns+"edSignature"])
PY
)
swiftc -module-cache-path .build/modules scripts/verify-update.swift -o "$stage/verify-update"
"$stage/verify-update" "$info" "$stage" "$signature"
ditto -x -k "$stage/Coset-macOS.zip" "$stage/check"
codesign --verify --deep --strict "$stage/check/Coset.app"
cmp "$info" "$stage/check/Coset.app/Contents/Info.plist"
(cd "$stage" && shasum -a 256 Coset-macOS.zip appcast.xml > SHA256SUMS)
mkdir -p dist
cp "$stage"/{Coset-macOS.zip,appcast.xml,SHA256SUMS} dist/
echo "Verified Coset $version in dist/"
