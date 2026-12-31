// HTTP chunks may split a UTF-8 codepoint or contain several NDJSON records.
#[derive(Default)]
pub(super) struct Frames {
  pending: Vec<u8>,
  scanned: usize,
}
impl Frames {
  pub(super) fn push(&mut self, bytes: &[u8], eof: bool) -> Vec<String> {
    self.pending.extend_from_slice(bytes);
    if eof && !self.pending.is_empty() { self.pending.push(b'\n'); }
    let mut lines = Vec::new();
    let mut start = 0;
    for i in self.scanned..self.pending.len() {
      if self.pending[i] == b'\n' {
        if let Ok(line) = std::str::from_utf8(&self.pending[start..i]) {
          lines.push(line.to_owned());
        }
        start = i + 1;
      }
    }
    if start > 0 { self.pending.drain(..start); }
    self.scanned = self.pending.len();
    lines
  }
}

// Do not infer the current turn from the position of a reply in shared history.
pub(super) fn matching_turn<'a, T>(
  turns: &'a [T], wanted: &str, id: impl Fn(&T) -> Option<&str>,
) -> Option<&'a T> {
  if wanted.trim().is_empty() { return None; }
  let mut matches = turns.iter().filter(|t| id(t) == Some(wanted));
  let first = matches.next()?;
  matches.next().is_none().then_some(first)
}

#[cfg(test)]
mod tests {
  use super::*;
  #[test]
  fn recovery_requires_one_exact_turn() {
    let turns = [String::from("previous"), String::from("target"), String::from("later")];
    assert_eq!(matching_turn(&turns, "target", |s| Some(s.as_str())), Some(&turns[1]));
    assert!(matching_turn(&turns, "other", |s| Some(s.as_str())).is_none());
    assert!(matching_turn(&turns, "target", |_| Some("target")).is_none());
    assert!(matching_turn(&turns, "", |_| None).is_none());
  }

  #[test]
  fn split_every_byte_and_flush_final_record_once() {
    let text = "中文🙂\n二\nlast";
    for i in 0..=text.len() {
      let mut parser = Frames::default();
      let mut out = parser.push(&text.as_bytes()[..i],false);
      out.extend(parser.push(&text.as_bytes()[i..],false));
      out.extend(parser.push(&[],true));
      assert_eq!(out, ["中文🙂","二","last"]);
      assert!(parser.push(&[],true).is_empty());
    }
  }
}
