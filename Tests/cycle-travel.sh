#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/skymra-cycle-travel.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -O Sources/{LocationStatus,Solar,Travel}.swift Tests/CycleTravelTests.swift -o "$work/cycle-travel"
"$work/cycle-travel"
