#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ "$(uname -m)" != arm64 || "$(sw_vers -productVersion)" != 27.* ]]; then
    echo "Skymra requires Apple silicon and macOS 27.x. Use a native Terminal session." >&2
    exit 1
fi
target="$HOME/Applications/Skymra.app"
cache="$HOME/Library/Caches/io.emeren.skymra"
mkdir -p "$HOME/Applications" "$cache"
exec 8>>"$cache/install.lock"
lockf -t 0 8 || { echo "Another Skymra installation is running." >&2; exit 1; }

check_target() {
    if [[ -L "$target" ]]; then
        echo "Refusing to replace a symlink at $target" >&2
        exit 1
    fi
    if [[ -e "$target" ]]; then
        codesign --verify --strict -R='identifier "io.emeren.skymra"' "$target" || {
            echo "The existing app could not be verified as Skymra. Leaving it in place." >&2
            exit 1
        }
        if /usr/sbin/lsof -t "$target/Contents/MacOS/Skymra" >/dev/null 2>&1; then
            echo "Quit Skymra from the gear menu, then run ./install.sh again." >&2
            exit 1
        fi
    fi
}

check_target
new=$(./build.sh)
previous="$(dirname "$new")/previous.bundle"
check_target
if [[ -e "$target" ]]; then
    # Keep an existing certificate-signed installation on its original team.
    team=$(codesign -dv "$target" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')
    if [[ "$team" =~ ^[A-Z0-9]{10}$ ]]; then
        codesign --verify -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$new" || {
            echo "Rebuild with SIGN_IDENTITY from the same Apple team. The current app is unchanged." >&2
            exit 1
        }
    fi
    mv "$target" "$previous"
fi
if ! mv "$new" "$target" || ! codesign --verify --strict "$target"; then
    if [[ -d "$target" && ! -e "$new" ]]; then mv "$target" "$new"; fi
    if [[ -d "$previous" && ! -e "$target" ]]; then mv "$previous" "$target"; fi
    exit 1
fi
echo "Installed $target (build $(cat build-number.txt)). Open it when ready."
