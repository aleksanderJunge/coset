#!/bin/bash
set -euo pipefail
exec "$(dirname "$0")/check-app-identity.sh" studio.coset.nightly "$@"
