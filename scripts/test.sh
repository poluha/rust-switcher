#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cargo fmt --check
cargo test --locked --offline
cargo clippy --locked --offline --all-targets -- -D warnings
mkdir -p target
clang -fobjc-arc -Wall -Wextra -Werror -framework AppKit native/Pasteboard.m tests/pasteboard.m -o target/test-pasteboard
clang -fobjc-arc -Wall -Wextra -Werror -framework AppKit -framework Carbon -framework ApplicationServices tests/web_editor.m native/Pasteboard.m -o target/test-web
clang -fobjc-arc -Wall -Wextra -Werror -framework AppKit -framework Carbon -framework ApplicationServices tests/terminal.m native/Pasteboard.m -o target/test-terminal
target/test-terminal
target/test-pasteboard
target/test-web
./build.sh
"dist/Rust Switcher.app/Contents/MacOS/rust-switcher" --self-test
