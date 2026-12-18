#!/bin/bash
# Compare executable contents on scratch copies. Never sign either input.
set -euo pipefail
if [[ $# != 3 || ! -f "$1" || -L "$1" || ! -f "$2" || -L "$2" ]]; then
    echo "Usage: $0 first-worker second-worker new-scratch-folder" >&2
    exit 2
fi
if cmp -s "$1" "$2"; then exit 0; fi
mkdir "$3"
first="$3/first"
second="$3/second"
cp "$1" "$first"
cp "$2" "$second"
/usr/bin/codesign --remove-signature "$first" "$second"
if cmp -s "$first" "$second"; then exit 0; fi

# Removing an Apple signature can leave a larger __LINKEDIT allocation.
# Let codesign normalize those sizes on both scratch copies with the same
# ad hoc signature. Require the complete results to match byte for byte.
/usr/bin/codesign --force --sign - --timestamp=none --options runtime \
    --identifier studio.coset.comparison "$first" "$second"
cmp "$first" "$second"
