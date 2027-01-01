//! Physical key positions on Apple's U.S. and Russian keyboards, including Shift.
//! The Russian layout on the Mac puts ё on backslash, not on the grave key.
const EN: &str = concat!(
    "`1234567890-=",
    "qwertyuiop[]\\",
    "asdfghjkl;'",
    "zxcvbnm,./",
    "~!@#$%^&*()_+",
    "QWERTYUIOP{}|",
    "ASDFGHJKL:\"",
    "ZXCVBNM<>?"
);
const RU: &str = concat!(
    "]1234567890-=",
    "йцукенгшщзхъё",
    "фывапролджэ",
    "ячсмитьбю/",
    "[!\"№%:,.;()_+",
    "ЙЦУКЕНГШЩЗХЪЁ",
    "ФЫВАПРОЛДЖЭ",
    "ЯЧСМИТЬБЮ?"
);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Layout {
    English,
    Russian,
}

impl Layout {
    fn opposite(self) -> Self {
        match self {
            Self::English => Self::Russian,
            Self::Russian => Self::English,
        }
    }

    fn from_letter(c: char) -> Option<Self> {
        match c {
            'a'..='z' | 'A'..='Z' => Some(Self::English),
            'А'..='я' | 'ё' | 'Ё' => Some(Self::Russian),
            _ => None,
        }
    }

    fn translate(self, c: char) -> char {
        let (from, to) = match self {
            Self::English => (EN, RU),
            Self::Russian => (RU, EN),
        };
        from.chars()
            .zip(to.chars())
            .find_map(|(key, value)| (key == c).then_some(value))
            .unwrap_or(c)
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct Conversion {
    pub text: String,
    pub target: Layout,
}

/// A selection may contain mistakes in both directions. Each letter determines
/// its own direction. For ambiguous punctuation, use the surrounding word.
pub fn convert(input: &str, active: Layout) -> Option<Conversion> {
    let mut output = String::with_capacity(input.len());
    let mut source = input
        .chars()
        .find_map(Layout::from_letter)
        .unwrap_or(active);
    let mut changed = false;
    for part in input.split_inclusive(char::is_whitespace) {
        source = part.chars().find_map(Layout::from_letter).unwrap_or(source);
        for c in part.chars() {
            if let Some(layout) = Layout::from_letter(c) {
                source = layout;
            }
            let converted = source.translate(c);
            output.push(converted);
            changed |= converted != c;
        }
    }
    changed.then_some(Conversion {
        text: output,
        target: source.opposite(),
    })
}

/// Return the last key sequence before the caret, excluding trailing blanks.
/// Keep punctuation keys that can stand for Russian letters, e.g. k.,k. = люблю.
pub fn last_word(prefix: &str) -> Option<&str> {
    let trimmed = prefix.trim_end_matches(char::is_whitespace);
    let end = trimmed.trim_end_matches(['!', '?', ')', '»', '…', '”', '’']);
    // On the Mac the keys for comma and period in Russian are ^ and & in
    // U.S. Include those when they end a word, but do not cross an operator.
    let stem = end.trim_end_matches(['^', '&']);
    let word = stem
        .rsplit(|c: char| !(c.is_alphanumeric() || "[]\\;',.{}|:\"<>-_".contains(c)))
        .next()?;
    (!word.is_empty()).then_some(&end[stem.len() - word.len()..])
}

/// Keep everything before the final run of letters in a different alphabet.
/// A separator between runs belongs to the prefix (e.g. "site.кг").
pub fn correction_suffix(word: &str) -> &str {
    &word[suffix_offset(word.char_indices())..]
}

// Use the same rule with UTF-8 byte positions and native UTF-16 indices.
pub fn suffix_offset(chars: impl DoubleEndedIterator<Item = (usize, char)>) -> usize {
    let mut letters = chars
        .rev()
        .filter_map(|(i, c)| Layout::from_letter(c).map(|layout| (i, layout)));
    let Some((mut start, last)) = letters.next() else {
        return 0;
    };
    for (i, layout) in letters {
        if layout != last {
            return start;
        }
        start = i;
    }
    0
}

/// Terminal input is limited to reversible letter keys. In particular, never
/// replay a control character, whitespace, or an arbitrary keyboard shortcut.
pub fn terminal_key(c: char) -> Option<char> {
    let source = Layout::from_letter(c).unwrap_or(Layout::English);
    let target = source.translate(c);
    (Layout::from_letter(c).is_some() || Layout::from_letter(target).is_some()).then_some(target)
}

#[cfg(test)]
mod tests {
    use super::{EN, Layout::*, RU, convert, last_word};
    use std::collections::HashSet;

    #[test]
    fn terminal_only_replays_letter_keys() {
        use super::terminal_key;
        for key in EN.chars().chain(RU.chars()) {
            if let Some(mapped) = terminal_key(key) {
                assert_eq!(terminal_key(mapped), Some(key));
            }
        }
        for key in "\r\n\t\x1b\x7f 123!/?$🙂".chars() {
            assert_eq!(terminal_key(key), None);
        }
        assert_eq!(
            "Ghbdtn"
                .chars()
                .filter_map(terminal_key)
                .collect::<String>(),
            "Привет"
        );
        assert_eq!(
            "руддщ".chars().filter_map(terminal_key).collect::<String>(),
            "hello"
        );
    }

    #[test]
    fn all_keys_round_trip() {
        assert_eq!(EN.chars().count(), 94);
        for keys in [EN, RU] {
            assert_eq!(keys.chars().collect::<HashSet<_>>().len(), 94);
        }
        for (en, ru) in EN.chars().zip(RU.chars()) {
            assert_eq!(English.translate(en), ru);
            assert_eq!(Russian.translate(ru), en);
        }
    }

    #[test]
    fn apple_russian_and_us() {
        for (latin, cyrillic) in [
            ("Ghbdtn", "Привет"),
            ("Hello, world!", "Руддщб цщкдв!"),
            ("Ghbdtn^ vbh!", "Привет, мир!"),
            ("rfr ltkf?", "как дела?"),
            ("k.,k.", "люблю"),
            ("Z gjvy. xelyjt vuyjdtymt", "Я помню чудное мгновенье"),
            ("\\;[]'.,", "ёжхъэюб"),
            ("|:{}\"<>", "ЁЖХЪЭБЮ"),
        ] {
            let forward = convert(latin, English).unwrap();
            assert_eq!(forward.text, cyrillic);
            assert_eq!(forward.target, Russian);
            let back = convert(cyrillic, Russian).unwrap();
            assert_eq!(back.text, latin);
            assert_eq!(back.target, English);
        }
    }

    #[test]
    fn mixed_selection_preserves_layout_independent_characters() {
        let result = convert("Ghbdtn  👋\r\n\tРуддщ! 123", Russian).unwrap();
        assert_eq!(result.text, "Привет  👋\r\n\tHello! 123");
        assert_eq!(result.target, English);
        assert!(convert("123\n🙂", English).is_none());
        assert!(convert("", Russian).is_none());
    }

    #[test]
    fn last_word_boundaries() {
        for (prefix, word) in [
            ("one two  ", Some("two")),
            ("🙂ghbdtn?! ", Some("ghbdtn")),
            ("Тест\nруддщ\u{a0}", Some("руддщ")),
            ("a = (k.,k.)", Some("k.,k.")),
            ("тест Ghbdtn& ", Some("Ghbdtn&")),
            ("a&ghbdtn", Some("ghbdtn")),
            ("word\\;", Some("word\\;")),
            ("   ", None),
            ("word 🙂", None),
            ("", None),
        ] {
            assert_eq!(last_word(prefix), word);
        }
    }
}
