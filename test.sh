#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/skymra-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -typecheck Sources/*.swift
xcrun swiftc -swift-version 5 Sources/UpdatePolicy.swift Tests/UpdateTests.swift -o "$work/updates"
"$work/updates"
xcrun clang -O2 -Wall -Wextra -Werror Tests/PerformanceTests.c -o "$work/performance-tests"
"$work/performance-tests"
xcrun swiftc -swift-version 5 -O Sources/Solar.swift Tests/SolarTests.swift -o "$work/solar"
for zone in Europe/Stockholm America/New_York Asia/Ho_Chi_Minh Pacific/Auckland; do
    echo "$zone"
    TZ="$zone" "$work/solar"
done
xcrun swiftc -swift-version 5 -O Sources/{Brightness,Engine,UpdateHealth,DisplayPlatform,Recovery,Solar}.swift Tests/WarmthTests.swift -o "$work/warmth"
"$work/warmth"
./Tests/cycle-travel.sh
./Tests/Lifecycle/run.sh
python3 Tests/MCP/run.py
python3 Tests/Compatibility/run.py
xcrun swift Tools/Landscapes.swift "$work/Scenes.lzma"
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization -parse-as-library Sources/{Solar,ArchipelagoScene,Popover,StatusIcon,MCP,ClientIdentity,MCPAccess,MCPConsent}.swift Tests/PopoverTests.swift -o "$work/popover"
"$work/popover"
