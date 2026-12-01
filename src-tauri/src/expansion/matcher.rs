#[derive(Clone)]
pub struct Rule {
    pub id: String,
    pub trigger: String,
}

pub struct Matcher<T> {
    rules: Vec<Rule>,
    // Every retained byte is the prefix of a configured, enabled trigger.
    prefix: Vec<u8>,
    target: Option<T>,
}

impl<T: PartialEq> Matcher<T> {
    pub fn new(rules: Vec<Rule>) -> Self {
        Self {
            rules,
            prefix: Vec::new(),
            target: None,
        }
    }

    pub fn tracking(&self) -> bool {
        !self.prefix.is_empty()
    }

    pub fn reset(&mut self) {
        self.prefix.clear();
        self.target = None;
    }

    pub fn advance(&mut self, target: T, key: super::Key) -> Option<Rule> {
        use super::Key;
        if self.target.as_ref() != Some(&target) {
            self.reset();
        }
        match key {
            Key::Backspace => {
                self.prefix.pop();
                if self.prefix.is_empty() {
                    self.target = None;
                }
            }
            Key::Ascii(b':') => {
                self.reset();
                if !self.rules.is_empty() {
                    self.target = Some(target);
                    self.prefix.push(b':');
                }
            }
            Key::Ascii(byte) if self.tracking() => {
                let depth = self.prefix.len();
                let mut partial = false;
                for rule in &self.rules {
                    let trigger = rule.trigger.as_bytes();
                    if trigger.starts_with(&self.prefix) && trigger.get(depth) == Some(&byte) {
                        if trigger.len() == depth + 1 {
                            let found = rule.clone();
                            self.reset();
                            return Some(found);
                        }
                        partial = true;
                    }
                }
                if partial {
                    self.prefix.push(byte);
                } else {
                    self.reset();
                }
            }
            _ => {}
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::expansion::Key::{Ascii, Backspace};

    #[test]
    fn retains_only_matching_prefixes_and_drops_focus_changes() {
        let mut m = Matcher::new(vec![Rule {
            id: "1".into(),
            trigger: ":abc".into(),
        }]);
        for b in b"unrelated" {
            assert!(m.advance(1, Ascii(*b)).is_none());
        }
        assert!(!m.tracking());
        for b in b":ab" {
            m.advance(1, Ascii(*b));
        }
        assert!(m.advance(2, Ascii(b'c')).is_none());
        for b in b":ax" {
            m.advance(2, Ascii(*b));
        }
        assert!(!m.tracking());
        for b in b"::ab" {
            m.advance(2, Ascii(*b));
        }
        m.advance(2, Backspace);
        m.advance(2, Ascii(b'b'));
        assert_eq!(m.advance(2, Ascii(b'c')).unwrap().id, "1");
        assert!(!m.tracking());
    }
}
