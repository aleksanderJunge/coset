#!/bin/bash
# This is the only step that sends the app to Apple. Never invoked by
# build.sh, package.sh or the test suite. No passwords in arguments.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
if [[ $# != 1 || "$1" != --submit || -z "${COSET_NOTARY_PROFILE:-}" ]]; then
    echo "Set COSET_NOTARY_PROFILE to a saved notarytool Keychain profile, then run scripts/notarize.sh --submit." >&2
    exit 2
fi
source scripts/distribution.sh
app=.build/Release/Coset.app
distribution_identity=$(coset_release_identity .build/Release)
if [[ "$distribution_identity" == - ]]; then
    echo "Build a Developer ID Application release first." >&2
    exit 1
fi
coset_verify_distribution "$app"
stage=$(mktemp -d "$PWD/.build/notarize-XXXXXX")
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/Coset.zip"
# Validate the actual submission, then ensure an intervening rebuild
# cannot be mistaken for the app that was accepted.
ditto -x -k "$stage/Coset.zip" "$stage/submission"
submitted="$stage/submission/Coset.app"
coset_verify_distribution "$submitted"
echo "The submission receipt will be saved in $stage/result.json"
xcrun notarytool submit "$stage/Coset.zip" --keychain-profile "$COSET_NOTARY_PROFILE" \
    --wait --output-format json > "$stage/result.json"
if [[ "$(plutil -extract status raw -o - "$stage/result.json")" != Accepted ]]; then
    echo "Apple did not accept this build. Check the submission receipt before trying again." >&2
    exit 1
fi
coset_verify_distribution "$app"
cmp "$submitted/Contents/MacOS/Coset" "$app/Contents/MacOS/Coset"
xcrun stapler staple "$app"
coset_verify_distribution "$app" stapled
echo "Verified the notarization ticket. Run scripts/package.sh to prepare the Sparkle update."
