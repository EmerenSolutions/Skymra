#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/skymra-lifecycle.XXXXXXXX")
trap 'rm -r "$work"' EXIT

# Test the production event handlers, Combine bindings and subprocess transport.
# Import only Foundation + Combine. No AppKit, Core Location or display access.
{
    echo 'import Foundation'
    sed -E '/^import (AppKit|SwiftUI|CoreLocation|ServiceManagement)$/d
        s/Date\(\)/TestClock.now/g
        s/next\.timeIntervalSinceNow/next.timeIntervalSince(TestClock.now)/g' Sources/Controller.swift
    echo
    sed -n '/^final class PanelModel:/,/^}/p' Sources/Popover.swift
} > "$work/Controller.swift"

grep -q 'let now *= *TestClock.now' "$work/Controller.swift"
xcrun swiftc -swift-version 5 -parse-as-library "$work/Controller.swift" Sources/Solar.swift \
    Tests/Lifecycle/{Doubles,Scenarios}.swift -o "$work/lifecycle"
cd "$work"
TZ=UTC ./lifecycle
