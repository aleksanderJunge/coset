#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CFLAGS="${CFLAGS:--mmacosx-version-min=14.0}"
build=.build/Local
id=studio.coset.local
sparkle=$(scripts/sparkle.sh)
swiftflags=(-O -whole-module-optimization)
more=()
case "${1:-}" in
    --release)
        build=.build/Release
        id=studio.coset.editor
        ;;
    --nightly)
        build=.build/Nightly
        id=studio.coset.nightly
        swiftflags+=(-D COSET_NIGHTLY)
        ;;
    --tests|--qa)
        build=.build/QA
        id=studio.coset.qa
        if [[ "$1" == "--tests" ]]; then
            build=.build/Checks
            id=studio.coset.checks
        fi
        swiftflags=(-Onone -D COSET_QA -j 5)
        more+=(tests/QA.swift)
        ;;
    "") ;;
    *) echo "Use scripts/build.sh [--release|--nightly|--tests|--qa]" >&2; exit 2 ;;
esac
mkdir -p .build/modules "$build"
stage=$(mktemp -d "$PWD/.build/bundle-XXXXXX")
app="$stage/Coset.app/Contents"
mkdir -p "$app/"{Resources,MacOS,Helpers,Frameworks}
if [[ ! -f .build/Coset.icns || scripts/icon.swift -nt .build/Coset.icns || brand/Monogram.svg -nt .build/Coset.icns ]]; then
    swiftc -module-cache-path .build/modules scripts/icon.swift -o .build/MakeIcon
    .build/MakeIcon .build/Coset.iconset
fi
cp mac/Info.plist "$app/Info.plist"
if [[ "$id" != studio.coset.editor ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $id" "$app/Info.plist"
    for property in CFBundleDocumentTypes SUFeedURL; do
        /usr/libexec/PlistBuddy -c "Delete :$property" "$app/Info.plist"
    done
fi
if [[ "$id" == studio.coset.nightly ]]; then
    for property in CFBundleName CFBundleDisplayName; do
        /usr/libexec/PlistBuddy -c "Set :$property Coset Nightly" "$app/Info.plist"
    done
    # Label trial builds independently of the public appcast.
    if [[ -n "${COSET_NIGHTLY_VERSION:-}" ]]; then
        [[ "$COSET_NIGHTLY_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
        [[ "${COSET_NIGHTLY_BUILD:-}" =~ ^[0-9]+$ ]]
        /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $COSET_NIGHTLY_VERSION" "$app/Info.plist"
        /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $COSET_NIGHTLY_BUILD" "$app/Info.plist"
    fi
fi
ditto "$sparkle/Sparkle.framework" "$app/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$app/Resources/Sparkle-LICENSE.txt"
typeset=typeset/Sources/CosetTypeset
cp .build/Coset.icns .build/MenuTemplate.png docs/ThirdParty.txt "$typeset/Typeset.sb" "$app/Resources/"
# Opt in explicitly. A checkout without the separate native worker still
# builds the normal MacTeX-backed app and never downloads TeX during a build.
if [[ "${COSET_PAGE_ENGINE:-0}" == 1 ]]; then
    engine=typeset/.build/native
    lipo "$engine/coset-tex" -verify_arch arm64 x86_64
    cp "$engine/coset-tex" "$app/Helpers/"
    cp "$typeset/Pages.sb" "$app/Resources/"
    ditto "$engine/Notices" "$app/Resources/TeX-Notices"
    codesign --force --sign - "$app/Helpers/coset-tex"
fi
ditto demo "$app/Resources/Example"
archs=("$(uname -m)")
if [[ "$id" == studio.coset.editor || "$id" == studio.coset.nightly ]]; then
    archs=(arm64 x86_64)
    # Keep local paths out of distributed panic locations.
    localpaths="--remap-path-prefix=$HOME=~"
    # Cargo splits target flags on whitespace. Only add the more specific
    # remapping when it can be passed intact. The last matching prefix wins.
    if [[ "$PWD" != *[[:space:]]* ]]; then localpaths+=" --remap-path-prefix=$PWD=."; fi
    export CARGO_TARGET_AARCH64_APPLE_DARWIN_RUSTFLAGS="${CARGO_TARGET_AARCH64_APPLE_DARWIN_RUSTFLAGS:-} $localpaths"
    export CARGO_TARGET_X86_64_APPLE_DARWIN_RUSTFLAGS="${CARGO_TARGET_X86_64_APPLE_DARWIN_RUSTFLAGS:-} $localpaths"
fi
for arch in "${archs[@]}"; do
    rustarch=$arch
    if [[ "$arch" == arm64 ]]; then rustarch=aarch64; fi
    if [[ "$id" == studio.coset.editor || "$id" == studio.coset.nightly ]]; then
        cargo build --locked --release --target "$rustarch-apple-darwin"
        rust="$PWD/target/$rustarch-apple-darwin/release"
    elif [[ "$id" == studio.coset.checks ]]; then
        cargo build --locked --release --features loopback-tests --target-dir .build/check-service
        rust="$PWD/.build/check-service/release"
    else
        cargo build --locked --release
        rust="$PWD/target/release"
    fi
    dir="$stage/$arch"
    mkdir -p "$dir"
    common=(-parse-as-library -swift-version 5 -target "$arch-apple-macos14.0" -module-cache-path .build/modules -file-prefix-map "$HOME=~")
    # Compile the same standalone module for both architectures without
    # embedding a second runtime or shipping a separate resource bundle.
    module="$build/Typeset/$arch"
    mkdir -p "$module"
    testflags=()
    if [[ "$id" == studio.coset.checks ]]; then testflags+=(-enable-testing -D COSET_QA); fi
    swiftc "${common[@]}" -O -whole-module-optimization ${testflags[@]+"${testflags[@]}"} \
        -module-name CosetTypeset -emit-module -emit-module-path "$module/CosetTypeset.swiftmodule" \
        -emit-library -static "$typeset"/*.swift -o "$module/libCosetTypeset.a"
    swiftc "${common[@]}" "${swiftflags[@]}" -import-objc-header mac/Bridge.h -L "$rust" -lcoset_core \
        -I "$module" -L "$module" -lCosetTypeset \
        -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
        mac/Coset/*.swift ${more[@]+"${more[@]}"} -o "$dir/Coset"
    swiftc "${common[@]}" "${swiftflags[@]}" mac/Status.swift -o "$dir/CosetStatus"
    cp "$rust/coset" "$dir/Service"
done
for name in Coset CosetStatus Service; do
    case "$name" in
        Coset) output="$app/MacOS/Coset" ;;
        CosetStatus) output="$app/Helpers/CosetStatus" ;;
        Service) output="$app/Helpers/coset" ;;
    esac
    if [[ ${#archs[@]} == 1 ]]; then
        cp "$stage/${archs[0]}/$name" "$output"
    else
        lipo -create "$stage/arm64/$name" "$stage/x86_64/$name" -output "$output"
        lipo "$output" -verify_arch arm64 x86_64
    fi
done
if [[ "$id" == studio.coset.editor || "$id" == studio.coset.nightly ]]; then
    # Strip the linker's debug map, which can retain absolute archive paths.
    strip -S "$app/MacOS/Coset"
    if LC_ALL=C grep -aFq "$HOME/" "$app/MacOS/Coset" "$app/Helpers/"*; then
        echo "Private build paths found in the release" >&2
        exit 1
    fi
fi
codesign --force --sign - "$app/Helpers/CosetStatus"
codesign --force --sign - "$app/Helpers/coset"
codesign --force --sign - "$stage/Coset.app"
codesign --verify --deep --strict "$stage/Coset.app"
if [[ -e "$build/Coset.app" ]]; then mv "$build/Coset.app" "$stage/Previous.app"; fi
mv "$stage/Coset.app" "$build/Coset.app"
echo "$PWD/$build/Coset.app"
