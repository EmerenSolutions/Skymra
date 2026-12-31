#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# == 0 ]]; then
    cache="$HOME/Library/Caches/io.emeren.skymra"
    identity="${SIGN_IDENTITY:--}"
elif [[ $# == 2 && "$1" == --ci && -d "$2" ]]; then
    # Disposable packaging fixtures never consult real installs or identities.
    cache="$2"
    identity=-
else
    echo "Usage: ./build.sh [--ci temporary-directory]" >&2
    exit 2
fi
mkdir -p "$cache"
work=$(mktemp -d "$cache/build.XXXXXX")
app="$work/Skymra.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/Skymra"
cp Info.plist "$app/Contents/Info.plist"
flags=(-module-name Skymra)
if [[ -n "${SKYMRA_SPARKLE_ARCHIVE:-}" ]]; then
    if [[ $# == 0 && "$identity" == - ]]; then
        echo "Sparkle requires same-team signing. Use --ci only for disposable packaging tests." >&2
        exit 1
    fi
    python3 Tools/sparkle.py "$work/sdk" "$app" "$identity"
    flags+=(-D SKYMRA_UPDATES -F "$work/sdk" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization -target arm64-apple-macosx14.0 "${flags[@]}" Sources/*.swift -o "$binary"
xcrun strip -S -x "$binary"
bash Tools/build-icon.sh "$work" "$app/Contents/Resources"
xcrun swift Tools/Landscapes.swift "$app/Contents/Resources/Scenes.lzma"
cp LICENSE "$app/Contents/Resources/LICENSE"
# A fresh checkout has no build counter. Serialize numbering across checkouts
# and keep counting after a cache clean or an upgrade from an older checkout.
exec 9>>"$cache/build.lock"
lockf -t 60 9
last=0
take_build_number() {
    [[ "$1" =~ ^[0-9]{1,9}$ ]] || { echo "Invalid build number in $2" >&2; exit 1; }
    if (( 10#$1 > last )); then last=$((10#$1)); fi
}
counters=("$cache/build-number.txt")
if [[ $# == 0 ]]; then
    counters+=(build-number.txt)
    for installed in "$HOME/Applications/Skymra.app" /Applications/Skymra.app; do
        if [[ -f "$installed/Contents/Info.plist" ]]; then
            take_build_number "$(plutil -extract CFBundleVersion raw "$installed/Contents/Info.plist")" "$installed"
        fi
    done
fi
for counter in "${counters[@]}"; do
    if [[ -f "$counter" ]]; then take_build_number "$(cat "$counter")" "$counter"; fi
done
(( last < 999999999 )) || { echo "Build counter exhausted" >&2; exit 1; }
num=$((last + 1))
plutil -replace CFBundleVersion -string "$num" "$app/Contents/Info.plist"
codesign --force --timestamp=none --options runtime --entitlements Skymra.entitlements \
    --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
bash Tools/check-location.sh "$app"
for counter in "${counters[@]}"; do
    temporary=$(mktemp "$counter.XXXXXX")
    echo "$num" > "$temporary"
    mv "$temporary" "$counter"
done
echo "$app"
