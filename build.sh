#!/bin/sh
set -eu
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="$PWD/target"
cargo build --offline --locked --release
app="dist/Rust Switcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp resources/Switcher.icns "$app/Contents/Resources/Switcher.icns"
cp resources/Info.plist "$app/Contents/Info.plist"
install -m 755 target/release/rust-switcher "$app/Contents/MacOS/rust-switcher"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
printf 'Built %s/%s\n' "$PWD" "$app"
