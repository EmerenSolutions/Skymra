#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/skymra-lifecycle.XXXXXXXX")
trap 'rm -r "$work"' EXIT

# Use the actual controller and panel model with test-only platform doubles.
xcrun swiftc -swift-version 5 -D LIFECYCLE_TEST -parse-as-library Sources/{LocationStatus,MCP,Controller,DisplayEngineClient,ScheduleCoordinator,Popover,Solar}.swift \
    Tests/Lifecycle/{Doubles,Scenarios}.swift -o "$work/lifecycle"
cd "$work"
TZ=UTC ./lifecycle
