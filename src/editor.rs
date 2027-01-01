use crate::layout::{Layout, convert, correction_suffix, last_word};

// AX offsets and NSString lengths count UTF-16 code units, even on Apple silicon.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Range {
    pub start: usize,
    pub len: usize,
}

impl Range {
    fn before(self) -> Self {
        let start = self.start.saturating_sub(1024);
        Self {
            start,
            len: self.start - start,
        }
    }

    fn after(self) -> Self {
        Self {
            start: self.start + self.len,
            len: 0,
        }
    }
}

pub trait Editor {
    /// Return None if focus has moved or the field is protected.
    fn selection(&self) -> Option<Range>;
    fn read(&self, range: Range) -> Option<String>;
    fn select(&mut self, range: Range) -> bool;
    fn replace_selected(&mut self, text: &str) -> bool;
}

#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    Corrected(Layout),
    Unchanged,
    Unavailable,
}

// Retain only the changed span and a process-local fingerprint. Once the
// alphabets match, the text alone no longer tells us where the suffix began.
#[derive(Default)]
pub struct Repeat {
    hash: std::collections::hash_map::RandomState,
    last: Option<SuffixEdit>,
}

struct SuffixEdit {
    at: std::time::Instant,
    fingerprint: u64,
    bounds: std::ops::Range<usize>,
    layout: Layout,
}

impl Repeat {
    fn fingerprint(&self, caret: Range, text: &str) -> u64 {
        use std::hash::BuildHasher;
        self.hash.hash_one((caret.start, text))
    }

    pub fn clear(&mut self) {
        self.last = None;
    }
}

pub fn correct(field: &mut impl Editor, active: Layout) -> Outcome {
    correct_with_repeat(field, active, &mut Repeat::default())
}

pub fn correct_with_repeat(
    field: &mut impl Editor,
    active: Layout,
    repeat: &mut Repeat,
) -> Outcome {
    let previous = repeat.last.take();
    let Some(initial) = field.selection() else {
        return Outcome::Unavailable;
    };
    let selected = initial.len > 0;
    let mut context = if selected { initial } else { initial.before() };
    if context.len == 0 {
        return Outcome::Unchanged;
    }
    if context.len > 1_048_576 || context.start.checked_add(context.len).is_none() {
        return Outcome::Unavailable;
    }
    let text = match field.read(context) {
        Some(text) => text,
        // A bounded prefix can start on the second half of a surrogate pair.
        // Retry one unit later without ever decoding a selection lossily.
        None if !selected && context.start > 0 => {
            context.start += 1;
            context.len -= 1;
            let Some(text) = field.read(context) else {
                return Outcome::Unavailable;
            };
            text
        }
        None => return Outcome::Unavailable,
    };
    if text.encode_utf16().count() != context.len {
        return Outcome::Unavailable;
    }
    let mut span = None;
    let mut source = active;
    let (word, range) = if selected {
        (text.as_str(), initial)
    } else {
        let bounds = if let Some(edit) = previous.filter(|edit| {
            edit.at.elapsed().as_secs() < 12
                && edit.fingerprint == repeat.fingerprint(initial, &text)
        }) {
            source = edit.layout;
            span = Some(edit.bounds.clone());
            edit.bounds
        } else {
            let Some(full) = last_word(&text) else {
                return Outcome::Unchanged;
            };
            let Some(offset) = text.rfind(full) else {
                return Outcome::Unavailable;
            };
            if context.start != 0 && offset == 0 {
                return Outcome::Unavailable;
            }
            let suffix = correction_suffix(full);
            let end = offset + full.len();
            let bounds = end - suffix.len()..end;
            if suffix.len() < full.len() {
                span = Some(bounds.clone());
            }
            bounds
        };
        let Some(word) = text.get(bounds.clone()) else {
            return Outcome::Unavailable;
        };
        let range = Range {
            start: context.start + text[..bounds.start].encode_utf16().count(),
            len: word.encode_utf16().count(),
        };
        (word, range)
    };
    let Some(change) = convert(word, source) else {
        return Outcome::Unchanged;
    };
    // Each key maps to exactly one BMP character. Offsets must stay valid.
    if change.text.encode_utf16().count() != range.len || field.selection() != Some(initial) {
        return Outcome::Unavailable;
    }
    if !selected && !field.select(range) {
        return Outcome::Unavailable;
    }
    // Never edit a different field or a selection the app didn't honor.
    if field.selection() != Some(range) {
        return Outcome::Unavailable;
    }
    let applied =
        field.read(range).as_deref() == Some(word) && field.replace_selected(&change.text);
    // Keep an explicit selection. Otherwise put the caret back after any
    // punctuation and spaces. Don't override an unrelated cursor movement.
    let now = field.selection();
    if now != Some(initial) && (now == Some(range) || (applied && now == Some(range.after()))) {
        field.select(initial);
    }
    if applied {
        if let Some(bounds) = span {
            let start = bounds.start;
            let mut expected = text;
            expected.replace_range(bounds, &change.text);
            repeat.last = Some(SuffixEdit {
                at: std::time::Instant::now(),
                fingerprint: repeat.fingerprint(initial, &expected),
                bounds: start..start + change.text.len(),
                layout: change.target,
            });
        }
        Outcome::Corrected(change.target)
    } else {
        Outcome::Unavailable
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Layout::*;
    use Outcome::*;

    struct Field {
        text: Vec<u16>,
        selection: Option<Range>,
        allow: bool,
        changed: bool,
    }

    impl Field {
        fn new(text: &str) -> Self {
            let text: Vec<_> = text.encode_utf16().collect();
            let selection = Some(Range {
                start: text.len(),
                len: 0,
            });
            Self {
                text,
                selection,
                allow: true,
                changed: false,
            }
        }

        fn value(&self) -> String {
            String::from_utf16(&self.text).unwrap()
        }
    }

    impl Editor for Field {
        fn selection(&self) -> Option<Range> {
            self.selection
        }
        fn read(&self, range: Range) -> Option<String> {
            let data = self.text.get(range.start..range.start + range.len)?;
            String::from_utf16(data).ok()
        }
        fn select(&mut self, range: Range) -> bool {
            self.selection = Some(range);
            if self.changed && range.len > 0 {
                self.text[range.start] = b'x' as u16;
            }
            true
        }
        fn replace_selected(&mut self, text: &str) -> bool {
            if !self.allow {
                return false;
            }
            let range = self.selection.unwrap();
            self.text
                .splice(range.start..range.start + range.len, text.encode_utf16());
            self.selection = Some(range.after());
            true
        }
    }

    #[test]
    fn word_in_middle_of_document_followed_by_spaces() {
        let mut field = Field::new("🚀 до Ghbdtn!  после");
        let initial = Range { start: 15, len: 0 };
        field.select(initial);
        assert_eq!(correct(&mut field, English), Corrected(Russian));
        assert_eq!(field.value(), "🚀 до Привет!  после");
        assert_eq!(field.selection(), Some(initial));
        assert_eq!(correct(&mut field, Russian), Corrected(English));
        assert_eq!(field.value(), "🚀 до Ghbdtn!  после");
    }

    #[test]
    fn only_the_last_alphabet_run_is_replaced_and_repeated() {
        for (before, after, target) in [
            ("folkioюкг", "folkio.ru", English),
            (
                "🙂 https://api2.folkioюсщь!  ",
                "🙂 https://api2.folkio.com!  ",
                English,
            ),
            ("site.кг", "site.ru", English),
            ("привtn", "привет", Russian),
            ("тест-файлюtxt", "тест-файлюече", Russian),
            ("abcю", "abc.", English),
            ("abcЯabcюкг", "abcЯabc.ru", English),
        ] {
            let mut field = Field::new(before);
            let mut repeat = Repeat::default();
            let caret = field.selection();
            for expected in [after, before, after] {
                let direction = if expected == after {
                    target
                } else if target == English {
                    Russian
                } else {
                    English
                };
                assert_eq!(
                    correct_with_repeat(&mut field, Russian, &mut repeat),
                    Corrected(direction)
                );
                assert_eq!(field.value(), expected);
                assert_eq!(field.selection(), caret);
            }
        }
    }

    #[test]
    fn suffix_repeat_requires_unchanged_context() {
        let mut repeat = Repeat::default();
        for expired in [true, false] {
            let mut field = Field::new("folkioюкг");
            assert_eq!(
                correct_with_repeat(&mut field, Russian, &mut repeat),
                Corrected(English)
            );
            if expired {
                repeat.last.as_mut().unwrap().at -= std::time::Duration::from_secs(13);
            } else {
                field = Field::new("domain.ru");
            }
            let expected = convert(&field.value(), English).unwrap();
            assert_eq!(
                correct_with_repeat(&mut field, English, &mut repeat),
                Corrected(Russian)
            );
            assert_eq!(field.value(), expected.text);
        }
    }

    #[test]
    fn explicit_mixed_selection_converts_the_whole_selection() {
        let mut field = Field::new("folkioюкг");
        field.select(Range { start: 0, len: 9 });
        assert_eq!(correct(&mut field, Russian), Corrected(English));
        assert_eq!(field.value(), "ащдлшщ.ru");
    }

    #[test]
    fn russian_draft_with_english_last_word() {
        let mut field = Field::new("тест щзутфш");
        let initial = field.selection();
        assert_eq!(correct(&mut field, Russian), Corrected(English));
        assert_eq!(field.value(), "тест openai");
        assert_eq!(field.selection(), initial);
        assert_eq!(correct(&mut field, English), Corrected(Russian));
        assert_eq!(field.value(), "тест щзутфш");
    }

    #[test]
    fn explicit_selection_has_priority() {
        let mut field = Field::new("до 👩‍💻 Руддщ\nцщкдв после");
        let initial = Range { start: 3, len: 17 };
        field.select(initial);
        assert_eq!(correct(&mut field, Russian), Corrected(English));
        assert_eq!(field.value(), "до 👩‍💻 Hello\nworld после");
        assert_eq!(field.selection(), Some(initial));
    }

    #[test]
    fn restore_caret_if_replacement_fails() {
        let mut field = Field::new("ghbdtn");
        let initial = field.selection();
        field.allow = false;
        assert_eq!(correct(&mut field, Russian), Unavailable);
        assert_eq!(field.value(), "ghbdtn");
        assert_eq!(field.selection(), initial);
    }

    #[test]
    fn do_not_replace_changed_text_or_missing_focus() {
        let mut field = Field::new("ghbdtn");
        field.changed = true;
        assert_eq!(correct(&mut field, English), Unavailable);
        assert_eq!(field.value(), "xhbdtn");
        field.selection = None;
        assert_eq!(correct(&mut field, English), Unavailable);
    }

    #[test]
    fn empty_and_clipped() {
        assert_eq!(correct(&mut Field::new(""), English), Unchanged);
        let mut long = Field::new(&"a".repeat(2000));
        assert_eq!(correct(&mut long, English), Unavailable);
        let mut tail = Field::new(&format!("{} руддщ", "🙂".repeat(3000)));
        assert_eq!(correct(&mut tail, Russian), Corrected(English));
        assert!(tail.value().ends_with(" hello"));
        let mut split = Field::new(&format!("{} Ghbdtn", "🙂".repeat(600)));
        assert_eq!(correct(&mut split, English), Corrected(Russian));
        assert!(split.value().ends_with(" Привет"));
    }

    #[test]
    fn invalid_selection_is_never_rewritten() {
        let mut field = Field::new("😀hello");
        for range in [
            Range { start: 1, len: 6 },
            Range {
                start: 1,
                len: 1_048_577,
            },
            Range {
                start: usize::MAX,
                len: 3,
            },
        ] {
            field.select(range);
            assert_eq!(correct(&mut field, English), Unavailable);
            assert_eq!(field.value(), "😀hello");
        }
    }
}
