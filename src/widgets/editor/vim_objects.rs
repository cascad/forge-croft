//! Resolve Vim text objects to the editor's half-open selection ranges.

use std::ops::Range;

use crate::vim::{TextObject, TextObjectKind, TextObjectScope};

use super::*;

impl Editor {
    pub(crate) fn vim_character_span(&self, count: usize) -> EditorSelection {
        let row = self.cursor_row;
        let col = self.cursor_col;
        let line = &self.lines[row];
        let start = floor_grapheme_col(line, col);
        let mut end = start;
        for _ in 0..count {
            let next = next_grapheme_col(line, end);
            if next == end {
                break;
            }
            end = next;
        }
        EditorSelection {
            anchor: (row, start),
            head: (row, end),
        }
    }

    pub(crate) fn vim_text_object(
        &self,
        object: TextObject,
        count: usize,
        visual: Option<EditorSelection>,
    ) -> Option<EditorSelection> {
        use TextObjectKind::*;
        let around = object.scope == TextObjectScope::Around;
        let count = count.max(1);
        let caret = (self.cursor_row, self.cursor_col);
        let previous = visual.map(|sel| sel.normalised());
        match object.kind {
            Pair(open, close) => self.vim_pair_span((open, close), around, count, previous),
            Quote(quote) => {
                let line: Vec<char> = self.lines.get(caret.0)?.chars().collect();
                let mut range = quote_span(&line, caret.1, quote, around, count)?;
                if let Some((lo, hi)) = previous {
                    if around
                        && hi.0 == caret.0
                        && range.end <= hi.1
                        && let Some(next) = quote_span(&line, hi.1, quote, true, 1)
                    {
                        range.end = range.end.max(next.end);
                    }
                    return Some(EditorSelection {
                        anchor: lo.min((caret.0, range.start)),
                        head: hi.max((caret.0, range.end)),
                    });
                }
                Some(EditorSelection {
                    anchor: (caret.0, range.start),
                    head: (caret.0, range.end),
                })
            }
            Tag => {
                let text = self.lines.join("\n");
                let at = self.char_pos_to_byte(caret);
                let old =
                    previous.map(|(lo, hi)| self.char_pos_to_byte(lo)..self.char_pos_to_byte(hi));
                let mut elements: Vec<_> = crate::emmet::elements(&text)
                    .into_iter()
                    .filter(|el| el.close.is_some() && el.outer().contains(&at))
                    .collect();
                elements.sort_by_key(|el| el.outer().len());
                let range = elements
                    .into_iter()
                    .map(|el| if around { el.outer() } else { el.inner() })
                    .filter(|range| {
                        old.as_ref().is_none_or(|old| {
                            range.start <= old.start && range.end >= old.end && range != old
                        })
                    })
                    .nth(count - 1)?;
                let pos = |byte| {
                    let prefix: &str = &text[..byte];
                    let row = prefix.bytes().filter(|&b| b == b'\n').count();
                    let col = prefix.rsplit('\n').next().unwrap_or("").chars().count();
                    (row, col)
                };
                Some(EditorSelection {
                    anchor: pos(range.start),
                    head: pos(range.end),
                })
            }
            Paragraph => self.vim_paragraph_span(around, count, previous),
            Word | BigWord | Sentence => {
                let at = previous.map_or(caret, |(_, hi)| hi);
                let word = |chars: &[char], at| {
                    word_span(chars, at, around, count, object.kind == BigWord)
                };
                let (anchor, head) =
                    if object.kind != Sentence && count == 1 && at.1 < self.line_char_len(at.0) {
                        let chars: Vec<_> = self.lines[at.0].chars().collect();
                        let span = word(&chars, at.1)?;
                        ((at.0, span.start), (at.0, span.end))
                    } else {
                        let text = self.lines.join("\n");
                        let chars: Vec<_> = text.chars().collect();
                        let offset = text[..self.char_pos_to_byte(at)].chars().count();
                        let range = match object.kind {
                            Sentence => sentence_span(&chars, offset, around, count)?,
                            _ => word(&chars, offset)?,
                        };
                        (
                            self.vim_char_offset_to_pos(range.start),
                            self.vim_char_offset_to_pos(range.end),
                        )
                    };
                let (anchor, head) =
                    previous.map_or((anchor, head), |(lo, hi)| (lo.min(anchor), hi.max(head)));
                Some(EditorSelection { anchor, head })
            }
        }
    }

    fn vim_char_offset_to_pos(&self, mut offset: usize) -> BPos {
        for (row, line) in self.lines.iter().enumerate() {
            let len = line.chars().count();
            if offset <= len {
                return (row, offset);
            }
            offset -= len + 1;
        }
        let row = self.lines.len().saturating_sub(1);
        (row, self.line_char_len(row))
    }

    fn vim_pair_span(
        &self,
        (open, close): (char, char),
        around: bool,
        count: usize,
        previous: Option<(BPos, BPos)>,
    ) -> Option<EditorSelection> {
        let caret = (self.cursor_row, self.cursor_col);
        let zones = self.bracket_zones();
        let mut stack = Vec::new();
        let mut next = None;
        let mut remaining = count;
        for (row, line) in self.lines.iter().enumerate() {
            let mut escaped = false;
            for (col, (byte, ch)) in line.char_indices().enumerate() {
                let unescaped = !escaped;
                escaped = ch == '\\' && unescaped;
                if !unescaped
                    || (ch != open && ch != close)
                    || zones
                        .as_ref()
                        .is_some_and(|z| z.zone_at(row, byte).is_some())
                {
                    continue;
                }
                let pos = (row, col);
                if ch == open {
                    stack.push(pos);
                } else if let Some(start) = stack.pop() {
                    let mut span = EditorSelection {
                        anchor: (start.0, start.1 + usize::from(!around)),
                        head: (row, col + usize::from(around)),
                    };
                    if !around && start.0 < row {
                        if span.anchor.1 == self.line_char_len(start.0) {
                            span.anchor = (start.0 + 1, 0);
                        }
                        if line[..byte].trim().is_empty() {
                            span.head.1 = 0;
                        }
                    }
                    if start <= caret && caret <= pos {
                        if previous.is_some_and(|(lo, hi)| {
                            // Include the previous selection and allow growth
                            // from inner to around and then to the parent.
                            span.anchor > lo
                                || span.head < hi
                                || (span.anchor, span.head) == (lo, hi)
                        }) {
                            continue;
                        }
                        remaining -= 1;
                        if remaining == 0 {
                            return Some(span);
                        }
                    } else if previous.is_none()
                        && start.0 == caret.0
                        && start > caret
                        && next.is_none_or(|old: EditorSelection| span.anchor < old.anchor)
                    {
                        next = Some(span);
                    }
                }
            }
            if row >= caret.0 && stack.is_empty() {
                break;
            }
        }
        next.filter(|_| count == remaining && count == 1)
    }

    fn vim_paragraph_span(
        &self,
        around: bool,
        count: usize,
        previous: Option<(BPos, BPos)>,
    ) -> Option<EditorSelection> {
        let blank = |row: usize| self.lines[row].trim().is_empty();
        let row = previous.map_or(self.cursor_row, |(_, hi)| hi.0 + 1);
        self.lines.get(row)?;
        let mut start = row;
        let first_blank = blank(row);
        if previous.is_none() {
            while start > 0 && blank(start - 1) == first_blank {
                start -= 1;
            }
        }
        let len = self.lines.len();
        let group_end = |from, is_blank| {
            (from..len)
                .find(|&row| blank(row) != is_blank)
                .unwrap_or(len)
        };
        let mut end = group_end(row, first_blank);
        if around && first_blank {
            end = group_end(end, false);
        }
        for _ in 1..count {
            if end == len {
                break;
            }
            if around {
                end = group_end(group_end(end, true), false);
            } else {
                end = group_end(end, blank(end));
            }
        }
        if around && !first_blank {
            if end < len {
                end = group_end(end, true);
            } else if count == 1 && previous.is_none() {
                while start > 0 && blank(start - 1) {
                    start -= 1;
                }
            }
        }
        let last = end - 1;
        let (start, last) =
            previous.map_or((start, last), |(lo, hi)| (start.min(lo.0), last.max(hi.0)));
        Some(EditorSelection {
            anchor: (start, 0),
            head: (last, self.line_char_len(last)),
        })
    }

    /// Move the caret to the inclusive Visual endpoint of a half-open range.
    pub(crate) fn vim_visual_end(&self, start: BPos, end: BPos) -> BPos {
        if end <= start {
            start
        } else if end.1 == 0 {
            (end.0 - 1, self.line_char_len(end.0 - 1))
        } else {
            (end.0, prev_grapheme_col(&self.lines[end.0], end.1))
        }
    }
}

fn quote_span(
    chars: &[char],
    at: usize,
    quote: char,
    around: bool,
    count: usize,
) -> Option<Range<usize>> {
    let mut escaped = false;
    let quotes: Vec<_> = chars
        .iter()
        .enumerate()
        .filter_map(|(i, &ch)| {
            let unescaped = !escaped;
            escaped = ch == '\\' && unescaped;
            (ch == quote && unescaped).then_some(i)
        })
        .collect();
    let pair = quotes.chunks_exact(2).find(|pair| at <= pair[1])?;
    let (open, close) = (pair[0], pair[1]);
    Some(if around {
        with_whitespace(chars, open..close + 1, |ch| ch.is_whitespace())
    } else if count == 2 {
        open..close + 1
    } else {
        open + 1..close
    })
}

fn word_span(
    chars: &[char],
    at: usize,
    around: bool,
    count: usize,
    big: bool,
) -> Option<Range<usize>> {
    let kind = |c: char| {
        if c.is_whitespace() {
            0
        } else if big || c.is_alphanumeric() || c == '_' {
            1
        } else {
            2
        }
    };
    let first = kind(*chars.get(at)?);
    let mut start = at;
    let mut end = at + 1;
    while start > 0 && kind(chars[start - 1]) == first {
        start -= 1;
    }
    while end < chars.len() && kind(chars[end]) == first {
        end += 1;
    }
    // Inner counts alternating nonempty runs, including whitespace.
    // Around counts words, with the gap before or after them.
    for _ in 0..count - usize::from(!around || first != 0) {
        if end == chars.len() {
            break;
        }
        if around {
            while end < chars.len() && kind(chars[end]) == 0 {
                end += 1;
            }
        }
        if let Some(&ch) = chars.get(end) {
            let next = kind(ch);
            while end < chars.len() && kind(chars[end]) == next {
                end += 1;
            }
        }
    }
    Some(if around && first != 0 {
        with_whitespace(chars, start..end, |ch| ch == ' ' || ch == '\t')
    } else {
        start..end
    })
}

fn sentence_span(chars: &[char], at: usize, around: bool, count: usize) -> Option<Range<usize>> {
    let mut runs = Vec::new();
    let mut start = 0;
    while start < chars.len() {
        let blank = chars[start].is_whitespace();
        let mut end = start + 1;
        if blank {
            while chars.get(end).is_some_and(|ch| ch.is_whitespace()) {
                end += 1;
            }
        } else {
            end = sentence_end(chars, start);
        }
        runs.push((start..end, blank));
        start = end;
    }
    let index = runs.iter().position(|(range, _)| range.contains(&at))?;
    let (first, blank) = &runs[index];
    let mut last = first.clone();
    let extra = count - usize::from(!around || !blank);
    if extra != 0 {
        last = runs
            .iter()
            .skip(index + 1)
            .filter(|(_, whitespace)| !around || !whitespace)
            .take(extra)
            .last()
            .map_or(last, |(range, _)| range.clone());
    }
    let range = first.start..last.end;
    Some(if around && !blank {
        with_whitespace(chars, range, char::is_whitespace)
    } else {
        range
    })
}

fn sentence_end(chars: &[char], start: usize) -> usize {
    for (at, &ch) in chars.iter().enumerate().skip(start) {
        if ch == '\n' && chars[at + 1..].iter().find(|&&c| c != ' ' && c != '\t') == Some(&'\n') {
            return at;
        }
        if matches!(ch, '.' | '!' | '?') {
            let mut end = at + 1;
            while matches!(chars.get(end), Some(')' | ']' | '"' | '\'')) {
                end += 1;
            }
            if chars.get(end).is_none_or(|ch| ch.is_whitespace()) {
                return end;
            }
        }
    }
    chars
        .iter()
        .rposition(|ch| !ch.is_whitespace())
        .map_or(chars.len(), |at| at + 1)
}

fn with_whitespace(
    chars: &[char],
    mut range: Range<usize>,
    space: impl Fn(char) -> bool,
) -> Range<usize> {
    if chars.get(range.end).is_some_and(|&ch| space(ch)) {
        while chars.get(range.end).is_some_and(|&ch| space(ch)) {
            range.end += 1;
        }
    } else {
        while range.start > 0 && space(chars[range.start - 1]) {
            range.start -= 1;
        }
    }
    range
}
