#![cfg(target_os = "macos")]

use rust_switcher::layout::{self, Layout};
use std::process::Command;

#[test]
fn match_macos_physical_keys_in_both_directions() {
    // TIS calls require a process's main thread, not a Rust test worker.
    let binary = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join("read-keymaps");
    let status = Command::new("clang")
        .args([
            "-fobjc-arc",
            "-framework",
            "Carbon",
            "-framework",
            "Foundation",
            "tests/keymap.m",
            "-o",
        ])
        .arg(&binary)
        .status()
        .unwrap();
    assert!(status.success());
    let result = Command::new(binary).output().unwrap();
    assert!(result.status.success(), "{:?}", result);
    let output = String::from_utf8(result.stdout).unwrap();
    let mut keys = output.lines();
    let english = keys.next().unwrap();
    let russian = keys.next().unwrap();
    assert_eq!(english.chars().count(), 94);
    assert_eq!(russian.chars().count(), 94);
    for (en, ru) in english.chars().zip(russian.chars()) {
        for (from, to, keyboard) in [(en, ru, Layout::English), (ru, en, Layout::Russian)] {
            let from = from.to_string();
            let text = layout::convert(&from, keyboard).map_or(from, |result| result.text);
            assert_eq!(text, to.to_string(), "U.S. {en}, Russian {ru}");
        }
    }
}
