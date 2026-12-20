#!/bin/bash
set -euo pipefail
xcrun swift Tools/Icon.swift "$1/Skymra.iconset"
iconutil -c icns -o "$1/Original.icns" "$1/Skymra.iconset"
# iconutil re-encodes input images, so compress the embedded PNGs last.
xcrun swift Tools/OptimizeIcon.swift "$1/Original.icns" "$2/Skymra.icns" "$(xcrun --find pngcrush)"
