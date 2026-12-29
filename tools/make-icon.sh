#!/bin/bash
# Regenerates Resources/AppIcon.icns from tools/icon/make_icon.py. Needs rsvg-convert (brew install librsvg).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/icon
python3 tools/icon/make_icon.py build/icon
iconutil -c icns build/icon/AppIcon.iconset -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns"
