#!/bin/sh
# Build, compress and smoke-test the installer using only macOS tools.
set -eu
cd "$(dirname "$0")/.."
./build.sh
app="Rust Switcher.app"
version="$(plutil -extract CFBundleShortVersionString raw "dist/$app/Contents/Info.plist")"
test "$version" = "$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml)"
arch="$(lipo -archs "dist/$app/Contents/MacOS/rust-switcher")"
image="Rust-Switcher-$version-$arch.dmg"
stage="$(mktemp -d "$PWD/target/dmg.XXXXXXXX")"
mounted=0
cleanup() {
    if [ "$mounted" -eq 1 ]; then hdiutil detach "$stage/check" || return; fi
    case "$stage" in
        "$PWD"/target/dmg.????????) rm -rf -- "$stage" ;;
    esac
}
trap cleanup EXIT
mkdir "$stage/files" "$stage/check"
ditto --noextattr --noqtn --norsrc "dist/$app" "$stage/files/$app"
ln -s /Applications "$stage/files/Applications"
hdiutil create -quiet -volname "Rust Switcher" -srcfolder "$stage/files" \
    -fs HFS+ -format UDZO -imagekey zlib-level=9 "$stage/$image"
hdiutil verify "$stage/$image"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$stage/check" "$stage/$image"
mounted=1
test "$(readlink "$stage/check/Applications")" = /Applications
codesign --verify --strict --verbose=2 "$stage/check/$app"
diff -r "dist/$app" "$stage/check/$app"
"$stage/check/$app/Contents/MacOS/rust-switcher" --self-test
hdiutil detach -quiet "$stage/check"
mounted=0
mv "$stage/$image" dist/
(cd dist && shasum -a 256 "$image" > "$image.sha256" && shasum -a 256 -c "$image.sha256")
printf 'Built %s/dist/%s\n' "$PWD" "$image"
