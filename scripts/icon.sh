#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p target/Switcher.iconset
clang -fobjc-arc -framework AppKit scripts/icon.m -o target/create-icon
target/create-icon target/Switcher.iconset
iconutil -c icns target/Switcher.iconset -o resources/Switcher.icns
cp target/Switcher.iconset/icon_128x128@2x.png resources/Switcher.png
