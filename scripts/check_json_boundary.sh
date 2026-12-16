#!/bin/sh
# Source gate only: full linking must also reject transitive old dependencies.
set -eu
cd "$(dirname "$0")/.."
failed=0
if rg -l 'GNATCOLL\.JSON' src spark tests --glob '*.ads' --glob '*.adb'; then
    echo 'FAIL: legacy JSON dependencies remain.' >&2
    failed=1
fi
if rg -l '\bNative_JSON(_Values)?\b' src \
    --glob '*.ads' --glob '*.adb' --glob '!**/native-boundaries/**' \
    --glob '!dasyure_json.ads' --glob '!dasyure_json.adb'; then
    echo 'FAIL: application code bypasses Dasyure_JSON.' >&2
    failed=1
fi
exit "$failed"
