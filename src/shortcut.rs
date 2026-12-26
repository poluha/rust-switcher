//! Detect a single tap of either Option key. No typed characters are needed.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    OptionDown(u16),
    OptionUp(u16),
    Cancel,
}

#[derive(Default)]
pub struct Shortcut {
    armed: Option<(u16, f64)>,
}

impl Shortcut {
    pub fn handle(&mut self, event: Event, at: f64) -> bool {
        let previous = self.armed.take();
        match (event, previous) {
            (Event::OptionDown(key), None) => self.armed = Some((key, at)),
            (Event::OptionUp(key), Some((first, start))) => {
                return key == first && (0.0..=0.55).contains(&(at - start));
            }
            _ => {}
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::{Event::*, Shortcut};

    #[test]
    fn both_sides_once_per_tap() {
        let mut detector = Shortcut::default();
        for key in [58, 61] {
            assert!(!detector.handle(OptionDown(key), 12.0));
            assert!(detector.handle(OptionUp(key), 12.1));
            assert!(!detector.handle(OptionUp(key), 12.2));
        }
    }

    #[test]
    fn ignore_chords_holds_and_incomplete_taps() {
        for sequence in [
            vec![OptionDown(58), Cancel, OptionUp(58)],
            vec![OptionDown(58), OptionDown(61), OptionUp(61), OptionUp(58)],
            vec![OptionDown(58), OptionUp(61)],
            vec![Cancel, OptionUp(58)],
        ] {
            let mut detector = Shortcut::default();
            for event in sequence {
                assert!(!detector.handle(event, 1.0));
            }
        }
        let mut detector = Shortcut::default();
        assert!(!detector.handle(OptionDown(58), 1.0));
        assert!(!detector.handle(OptionUp(58), 1.6));
        assert!(!detector.handle(OptionDown(61), 2.0));
        assert!(detector.handle(OptionUp(61), 2.2));
    }
}
