#!/bin/bash
# Run both builds in a temporary cache. Never start the app or request a location.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo 40 > "$work/build-number.txt"
export SIGN_IDENTITY=unused-in-ci
./build.sh --ci "$work" > "$work/first" &
first=$!
./build.sh --ci "$work" > "$work/second" &
second=$!
result=0
wait "$first" || result=1
wait "$second" || result=1
[[ "$result" == 0 ]]
for path in "$work/first" "$work/second"; do
    app=$(cat "$path")
    plutil -extract CFBundleVersion raw "$app/Contents/Info.plist" >> "$work/numbers"
done
[[ "$(sort -n "$work/numbers")" == $'41\n42' ]]
[[ "$(cat "$work/build-number.txt")" == 42 ]]

ditto -c -k --norsrc --keepParent "$app" "$work/test.zip"
ditto -x -k "$work/test.zip" "$work/unpacked"
app="$work/unpacked/Skymra.app"
codesign --verify --deep --strict "$app"
cmp LICENSE "$app/Contents/Resources/LICENSE"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = io.emeren.skymra
bash Tools/check-location.sh "$app"

# Reproduce the broken permission request from 0.4.1 on a disposable copy.
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
if bash Tools/check-location.sh "$app" 2>/dev/null; then
    echo "App without the location entitlement passed the permission check" >&2
    exit 1
fi
echo "Parallel builds, ZIP and signed location checks passed"
