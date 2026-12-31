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

if [[ -n "${SKYMRA_SPARKLE_ARCHIVE:-}" ]]; then
    # The SDK was verified before extraction by build.sh. Exercise the actual
    # nested layout and updater controls without launching a signed menu app.
    sdk="$(dirname "$(cat "$work/first")")/sdk"
    # AppKit can fail to issue a sandbox extension for a bundle launched via the /var symlink.
    fixture="$(realpath "$work")/PopoverTests.app/Contents"
    mkdir -p "$fixture/MacOS" "$fixture/Resources"
    PYTHONPATH=Tools python3 - "$app" "$fixture" <<'PY'
import hashlib
from pathlib import Path
import plistlib
import sys
import uuid
import release
import sparkle

app = Path(sys.argv[1])
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
for key, value in sparkle.settings().items():
    release.require(info.get(key) == value, f"Incorrect setting: {key}")
license_path = app / "Contents/Resources/Sparkle-LICENSE"
release.require(hashlib.sha256(license_path.read_bytes()).hexdigest() == sparkle.LICENSE, "License mismatch")
# The ad hoc fixture has no stapled ticket.
del release.BUNDLE_MODES["Skymra.app/Contents/CodeResources"]
release.bundle_contents(app, normalize=True)
for relative in sparkle.BINARIES:
    release.require(release.output("lipo", "-archs", app / relative) == "arm64", "Expected arm64")

# Give the switches their own preference domain and a distinct version to render.
fixture = dict(CFBundleIdentifier="test.skymra.popover." + uuid.uuid4().hex,
               CFBundleName="PopoverTests", CFBundleExecutable="PopoverTests", CFBundlePackageType="APPL",
               CFBundleShortVersionString="1.2.3", CFBundleVersion="1234", LSUIElement=True, SUEnableAutomaticChecks=True)
(Path(sys.argv[2]) / "Info.plist").write_bytes(plistlib.dumps(fixture))
PY
    # Compile the controller used by timing fixtures without the popover UI.
    # Never start Sparkle in the packaging test.
    xcrun swiftc -swift-version 5 -D SKYMRA_UPDATES -D LIFECYCLE_TEST -F "$sdk" \
        -typecheck Sources/{UpdatePolicy,UpdateDriver,LocationStatus,MCP,Controller,DisplayEngineClient,ScheduleCoordinator,Popover,Solar}.swift \
        Tests/Lifecycle/{Doubles,Scenarios}.swift
    cp "$app/Contents/Resources/Scenes.lzma" "$fixture/Resources/"
    xcrun swiftc -swift-version 5 -D SKYMRA_UPDATES -F "$sdk" -Xlinker -rpath -Xlinker "$sdk" \
        -Osize -whole-module-optimization -parse-as-library \
        Sources/{UpdatePolicy,UpdateDriver,Solar,ArchipelagoScene,Popover,StatusIcon,MCP,ClientIdentity,MCPAccess,MCPConsent}.swift \
        Tests/PopoverTests.swift -o "$fixture/MacOS/PopoverTests"
    HOME="$work" CFFIXED_USER_HOME="$work" "$fixture/MacOS/PopoverTests"
fi

# Reproduce the broken permission request from 0.4.1 on a disposable copy.
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
if bash Tools/check-location.sh "$app" 2>/dev/null; then
    echo "App without the location entitlement passed the permission check" >&2
    exit 1
fi
echo "Parallel builds, ZIP and signed location checks passed"
