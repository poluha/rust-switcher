//! Synchronous AppKit callbacks. The native side owns the focused element and
//! guarantees its lifetime until rust_correct returns. No text is retained.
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
    static SHORTCUT: RefCell<Shortcut> = RefCell::default();
}

#[unsafe(no_mangle)]
extern "C" fn rust_event(kind: u8, code: u16, at: f64) -> bool {
    let event = match kind {
        1 => Event::OptionDown(code),
        2 => Event::OptionUp(code),
        _ => Event::Cancel,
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
    match editor::correct(&mut Field(field), active) {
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
