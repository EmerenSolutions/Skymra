#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
cache="$HOME/Library/Caches/io.emeren.skymra"
mkdir -p "$cache"
work=$(mktemp -d "$cache/build.XXXXXX")
app="$work/Skymra.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/Skymra"
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization -target arm64-apple-macosx14.0 -module-name Skymra Sources/*.swift -o "$binary"
xcrun strip -S -x "$binary"
bash Tools/build-icon.sh "$work" "$app/Contents/Resources"
xcrun swift Tools/Landscapes.swift "$app/Contents/Resources/Scenes.lzma"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp Info.plist "$app/Contents/Info.plist"
# A fresh checkout has no build counter. Serialize numbering across checkouts
# and keep counting after a cache clean or an upgrade from an older checkout.
exec 9>>"$cache/build.lock"
lockf -t 60 9
last=0
take_build_number() {
    [[ "$1" =~ ^[0-9]{1,9}$ ]] || { echo "Invalid build number in $2" >&2; exit 1; }
    if (( 10#$1 > last )); then last=$((10#$1)); fi
}
installed="$HOME/Applications/Skymra.app/Contents/Info.plist"
if [[ -f "$installed" ]]; then
    take_build_number "$(plutil -extract CFBundleVersion raw "$installed")" "$installed"
fi
for counter in build-number.txt "$cache/build-number.txt"; do
    if [[ -f "$counter" ]]; then take_build_number "$(cat "$counter")" "$counter"; fi
done
num=$((last + 1))
plutil -replace CFBundleVersion -string "$num" "$app/Contents/Info.plist"
codesign --force --timestamp=none --options runtime --entitlements Skymra.entitlements \
    --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
bash Tools/check-location.sh "$app"
echo "$num" > "$cache/build-number.txt"
echo "$num" > build-number.txt
echo "$app"
