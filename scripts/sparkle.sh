#!/bin/bash
# Keep the signed upstream framework and all its symlinks intact.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.11.0
sha=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
root=.build/Sparkle-$version
archive="$root.tar.xz"
mkdir -p .build
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$sha  $archive" | shasum -a 256 -c - >&2
if [[ ! -f "$root/bin/generate_appcast" ]]; then
    mkdir -p "$root"
    tar -xJf "$archive" -C "$root"
fi
codesign --verify --strict --deep "$root/Sparkle.framework"
for tool in generate_keys generate_appcast sign_update; do
    codesign --verify --strict "$root/bin/$tool"
done
printf '%s\n' "$PWD/$root"
