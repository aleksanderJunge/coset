#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
export COSET_HOME="$(mktemp -d "$PWD/.build/qa-XXXXXX")"
build=QA
record=last-qa
if [[ "${1:-}" == "--integration" && -x .build/Checks/Coset.app/Contents/MacOS/Coset ]]; then
    build=Checks
    record=last-integration
fi
echo "$COSET_HOME" > .build/$record
echo "QA home: $COSET_HOME"
if [[ "${1:-}" == "--integration" ]]; then
    exec python3 -B tests/mac.py
fi
exec ".build/$build/Coset.app/Contents/MacOS/Coset" --example "$@"
