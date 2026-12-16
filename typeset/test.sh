#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# The standalone Command Line Tools install Swift Testing as a framework,
# while some versions of SwiftPM only supply its header and library paths.
dev="$(xcode-select -p)/Library/Developer"
flags=()
if [[ -d "$dev/Frameworks/Testing.framework" && -e "$dev/usr/lib/lib_TestingInterop.dylib" ]]; then
    flags+=(-Xswiftc -F -Xswiftc "$dev/Frameworks" -Xlinker -F -Xlinker "$dev/Frameworks"
            -Xlinker -rpath -Xlinker "$dev/Frameworks" -Xlinker -rpath -Xlinker "$dev/usr/lib")
fi
swift test -c release --disable-xctest ${flags[@]+"${flags[@]}"} "$@"
