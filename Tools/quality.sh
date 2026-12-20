#!/bin/bash
# Keep the release toolchain independent of development-only tools.
set -euo pipefail
cd "$(dirname "$0")/.."
version=0.65.1
digest=c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0
cache="$HOME/Library/Caches/SwiftLint/$version"
case "${1:-check}" in
    setup)
        mkdir -p "$cache"
        work=$(mktemp -d "$cache/download.XXXXXXXX")
        trap 'rm -rf "$work"' EXIT
        cd "$work"
        curl -fsSL --retry 3 --proto '=https' -o lint.zip \
            "https://github.com/realm/SwiftLint/releases/download/$version/portable_swiftlint.zip"
        echo "$digest  lint.zip" | shasum -a 256 -c -
        unzip -q lint.zip swiftlint LICENSE
        mv swiftlint LICENSE "$cache/"
        "$cache/swiftlint" version
        exit ;;
    check|format) ;;
    *) echo "Use $0 [setup|check|format]" >&2; exit 2 ;;
esac

paths=()
for dir in Sources Tests Resources Tools; do
    if [[ -d "$dir" ]]; then paths+=("$dir"); fi
done
if [[ ${1:-check} == format ]]; then
    exec xcrun swift format format --recursive --in-place "${paths[@]}"
fi
if [[ ! -x "$cache/swiftlint" ]]; then
    echo "Run ./Tools/quality.sh setup to download SwiftLint $version." >&2
    exit 1
fi
"$cache/swiftlint" lint --quiet --strict --config .swiftlint.yml "${paths[@]}"
xcrun swift format lint --strict --recursive "${paths[@]}"
