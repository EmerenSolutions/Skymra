#!/bin/bash
set -euo pipefail
# Check the actual signed app, including after Xcode re-signs a release.
app="${1:?Pass the path to Skymra.app}"
codesign -d --xml --entitlements - "$app" 2>/dev/null | \
    python3 -c 'import plistlib, sys
entitlements = plistlib.loads(sys.stdin.buffer.read())
if entitlements.get("com.apple.security.personal-information.location") is not True:
    sys.exit("Skymra lacks the signed location entitlement.")
if entitlements.get("com.apple.security.get-task-allow"):
    sys.exit("Skymra must not allow debugger attachment in distribution builds.")'
plist="$app/Contents/Info.plist"
for key in NSLocationUsageDescription NSLocationWhenInUseUsageDescription; do
    test -n "$(plutil -extract "$key" raw "$plist")" || { echo "Missing $key" >&2; exit 1; }
done
test "$(plutil -extract NSLocationDefaultAccuracyReduced raw "$plist")" = true
