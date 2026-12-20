#!/bin/bash
set -euo pipefail
xcrun swift Tools/Landscapes.swift "$1"
for phase in {Dawn,Daylight,Evening,Night}{,-Off}; do
    /usr/bin/sips -s format png "$1/$phase.svg" --out "$2/Archipelago-$phase.png" >/dev/null
done
