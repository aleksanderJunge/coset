#!/bin/bash
# Real folder agents, isolated directory and disposable macOS test bundles.
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CFLAGS="${CFLAGS:--mmacosx-version-min=14.0}"
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked --release -- -D warnings
cargo test --workspace --locked --release
scripts/build.sh --tests
common=(-swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" -module-cache-path .build/modules
    -import-objc-header mac/Bridge.h -L .build/check-service/release -lcoset_core mac/Coset/Bridge.swift)
swiftc "${common[@]}" -D COSET_QA mac/Coset/Account.swift mac/Coset/Directory.swift tests/DirectorySmoke.swift -o .build/DirectorySmoke
python3 -B tests/replicas.py
swiftc "${common[@]}" mac/Coset/Git.swift tests/GitSmoke.swift -o .build/GitSmoke
.build/GitSmoke
swiftc "${common[@]}" mac/Coset/{Typesetter,FastPreview}.swift tests/NativeSmoke.swift -o .build/NativeSmoke
COSET_PROFILE="$PWD/mac/Resources/Typeset.sb" .build/NativeSmoke
swiftc "${common[@]}" mac/Coset/{VimConfiguration,VimText,TeXPairs,SourceEdit,VimSurround}.swift tests/VimSmoke.swift -o .build/VimSmoke
.build/VimSmoke
scripts/qa.sh --integration
python3 -B tests/updater.py
