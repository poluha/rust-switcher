//! Synchronous AppKit callbacks. The native side owns the focused element and
//! guarantees its lifetime until rust_correct returns. Regular fields are read only on demand.
use rust_switcher::{
    editor::{self, Editor, Outcome, Range},
    layout::Layout,
    shortcut::{Event, Shortcut},
};
use std::cell::RefCell;
use std::ffi::c_void;

unsafe extern "C" {
    fn rs_run();
    fn rs_test() -> bool;
    fn rs_selection(field: *mut c_void, range: *mut Range) -> bool;
    fn rs_read(field: *mut c_void, range: Range, output: *mut u16) -> bool;
    fn rs_select(field: *mut c_void, range: Range) -> bool;
    fn rs_replace(field: *mut c_void, text: *const u16, len: usize) -> bool;
    fn rs_is_russian() -> bool;
    fn rs_switch_layout(russian: bool) -> bool;
}

pub fn run() {
    // All AppKit and TIS functions run on the main thread.
    unsafe {
        match std::env::args().nth(1).as_deref() {
            Some("--self-test") => {
                if !rs_test() {
                    std::process::exit(1);
                }
                println!("AppKit self-test passed");
            }
            _ => rs_run(),
        }
    }
}

struct Field(*mut c_void);

impl Editor for Field {
    fn selection(&self) -> Option<Range> {
        let mut range = Range { start: 0, len: 0 };
        unsafe { rs_selection(self.0, &mut range) }.then_some(range)
    }

    fn read(&self, range: Range) -> Option<String> {
        let mut data = vec![0u16; range.len];
        // Native code copies exactly range.len UTF-16 units on success.
        if !unsafe { rs_read(self.0, range, data.as_mut_ptr()) } {
            return None;
        }
        String::from_utf16(&data).ok()
    }

    fn select(&mut self, range: Range) -> bool {
        unsafe { rs_select(self.0, range) }
    }

    fn replace_selected(&mut self, text: &str) -> bool {
        let data: Vec<_> = text.encode_utf16().collect();
        unsafe { rs_replace(self.0, data.as_ptr(), data.len()) }
    }
}

thread_local! {
    static REPEAT: RefCell<editor::Repeat> = RefCell::default();
    static SHORTCUT: RefCell<Shortcut> = RefCell::default();
}

#[unsafe(no_mangle)]
extern "C" fn rust_event(kind: u8, code: u16, at: f64) -> bool {
    let event = match kind {
        1 => Event::OptionDown(code),
        2 => Event::OptionUp(code),
        _ => {
            REPEAT.with_borrow_mut(editor::Repeat::clear);
            Event::Cancel
        }
    };
    SHORTCUT.with_borrow_mut(|shortcut| shortcut.handle(event, at))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn rust_correct(field: *mut c_void, switch_layout: bool) -> i32 {
    let active = if unsafe { rs_is_russian() } {
        Layout::Russian
    } else {
        Layout::English
    };
    // Do not hold a RefCell borrow across callbacks into AppKit.
    let mut repeat = REPEAT.take();
    let result = editor::correct_with_repeat(&mut Field(field), active, &mut repeat);
    REPEAT.set(repeat);
    match result {
        Outcome::Corrected(target) => {
            if switch_layout
                && active != target
                && !unsafe { rs_switch_layout(target == Layout::Russian) }
            {
                return 2;
            }
            1
        }
        Outcome::Unchanged => 0,
        Outcome::Unavailable => -1,
    }
}

#[unsafe(no_mangle)]
extern "C" fn rust_terminal_key(input: u16) -> u16 {
    char::from_u32(u32::from(input))
        .and_then(rust_switcher::layout::terminal_key)
        .map_or(0, |key| key as u16)
}

// Both alphabets fit in the BMP. Surrogates act as neutral units. Do not
// allocate a copy of the temporary terminal buffer.
#[unsafe(no_mangle)]
unsafe extern "C" fn rust_suffix_start(data: *const u16, len: usize) -> usize {
    if data.is_null() || !(1..=4096).contains(&len) {
        return 0;
    }
    let units = unsafe { std::slice::from_raw_parts(data, len) };
    rust_switcher::layout::suffix_offset(
        units
            .iter()
            .enumerate()
            .filter_map(|(i, &unit)| char::from_u32(u32::from(unit)).map(|c| (i, c))),
    )
}

/// Convert one line of UTF-16 copied from a custom editor in place.
/// Reject line separators and control characters before posting any paste.
#[unsafe(no_mangle)]
unsafe extern "C" fn rust_convert_line(data: *mut u16, len: usize, russian: bool) -> i32 {
    if data.is_null() || !(1..=4096).contains(&len) {
        return -1;
    }
    let units = unsafe { std::slice::from_raw_parts_mut(data, len) };
    let Ok(input) = String::from_utf16(units) else {
        return -1;
    };
    if input
        .chars()
        .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
    {
        return -1;
    }
    let active = if russian {
        Layout::Russian
    } else {
        Layout::English
    };
    let Some(change) = rust_switcher::layout::convert(&input, active) else {
        return 0;
    };
    if change.text.encode_utf16().count() != len {
        return -1;
    }
    for (out, c) in units.iter_mut().zip(change.text.encode_utf16()) {
        *out = c;
    }
    if change.target == Layout::Russian {
        2
    } else {
        1
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn suffix_offsets_use_utf16_units() {
        for (word, start) in [
            ("folkioюкг", 6),
            ("привtn", 4),
            ("🚀api.кг", 6),
            ("k.,k.", 0),
        ] {
            let units: Vec<_> = word.encode_utf16().collect();
            assert_eq!(
                unsafe { rust_suffix_start(units.as_ptr(), units.len()) },
                start
            );
        }
    }

    #[test]
    fn copied_selection_only_converts_single_lines() {
        for (text, expected, target) in [
            ("Ghbdtn vbh", "Привет мир", 2),
            ("руддщ цщкдв", "hello world", 1),
            ("123", "123", 0),
            ("ghbdtn\r", "ghbdtn\r", -1),
            ("a\nb", "a\nb", -1),
            ("a\u{2028}b", "a\u{2028}b", -1),
            ("\x1b[A", "\x1b[A", -1),
        ] {
            let mut units: Vec<_> = text.encode_utf16().collect();
            assert_eq!(
                unsafe { rust_convert_line(units.as_mut_ptr(), units.len(), false) },
                target
            );
            assert_eq!(String::from_utf16(&units).unwrap(), expected);
        }
    }
}
