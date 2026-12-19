#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
# The sample project must not inherit the source repository's checkout.
# A later test intentionally initializes its own Git repository.
tmp_root="${TMPDIR:-/tmp}"
COSET_HOME="$(mktemp -d "${tmp_root%/}/coset-qa-XXXXXX")"
export COSET_HOME
build=QA
record=last-qa
if [[ "${1:-}" == "--integration" && -x .build/Checks/Coset.app/Contents/MacOS/Coset ]]; then
    build=Checks
    record=last-integration
elif [[ "${1:-}" == "--reading" && -x .build/Checks/Coset.app/Contents/MacOS/Coset ]]; then
    build=Checks
    record=last-reading
fi
echo "$COSET_HOME" > .build/$record
echo "QA home: $COSET_HOME"
if [[ "${1:-}" == "--integration" ]]; then
    exec python3 -B tests/mac.py
fi
exec ".build/$build/Coset.app/Contents/MacOS/Coset" --example "$@"
