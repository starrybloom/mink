//! UTF-8/UTF-16 position helpers and incremental change computation.

use super::types::{Position, Range};

#[inline]
fn floor_boundary(text: &str, offset: usize) -> usize {
    let mut offset = offset.min(text.len());
    while offset > 0 && !text.is_char_boundary(offset) {
        offset -= 1;
    }
    offset
}

#[inline]
fn ceil_boundary(text: &str, offset: usize) -> usize {
    let mut offset = offset.min(text.len());
    while offset < text.len() && !text.is_char_boundary(offset) {
        offset += 1;
    }
    offset
}

/// Number of UTF-16 code units preceding `byte` in `text`. Offsets inside a
/// multi-byte character are floored to the preceding character boundary.
pub fn byte_to_utf16(text: &str, byte: usize) -> usize {
    let byte = floor_boundary(text, byte);
    text[..byte].encode_utf16().count()
}

/// Byte offset of the character boundary at or before `utf16` code units.
pub fn utf16_to_byte(text: &str, utf16: usize) -> usize {
    let mut units = 0;
    let mut byte = 0;
    for ch in text.chars() {
        let width = ch.len_utf16();
        if units + width > utf16 {
            break;
        }
        units += width;
        byte += ch.len_utf8();
    }
    byte
}

/// Match the editor's LF, CRLF and CR lines, including a final empty line.
pub(crate) fn logical_lines(text: &str) -> impl Iterator<Item = &str> {
    let mut rest = Some(text);
    std::iter::from_fn(move || {
        let line = rest.take()?;
        let Some(end) = line.find(['\r', '\n']) else {
            return Some(line);
        };
        let width = if line[end..].starts_with("\r\n") {
            2
        } else {
            1
        };
        rest = Some(&line[end + width..]);
        Some(&line[..end])
    })
}

/// Convert a byte offset in the authoritative buffer to an LSP UTF-16
/// position (`line`, `character`). Offsets inside a character are floored.
pub fn position(text: &str, offset: usize) -> Position {
    let offset = floor_boundary(text, offset);
    let before = &text[..offset];
    let (line, content) = logical_lines(before).enumerate().last().unwrap_or_default();
    Position::new(line as u32, content.encode_utf16().count() as u32)
}

/// Compute a minimal single-range incremental edit turning `old_text` into
/// `new_text`, returning the UTF-16 range in `old_text` and the replacement
/// slice borrowed from `new_text`.
///
/// The common prefix and non-overlapping common suffix are matched on UTF-8
/// character boundaries, so multi-byte characters, astral surrogate pairs
/// and combining marks are never split. Returns `None` when the texts are
/// identical.
pub fn compute_incremental_change<'a>(
    old_text: &str,
    new_text: &'a str,
) -> Option<(Range, &'a str)> {
    if old_text == new_text {
        return None;
    }
    let old = old_text.as_bytes();
    let new = new_text.as_bytes();
    let mut prefix = 0usize;
    while prefix < old.len() && prefix < new.len() && old[prefix] == new[prefix] {
        prefix += 1;
    }
    let mut prefix = floor_boundary(old_text, prefix);
    // LSP cannot address the middle of a CRLF pair.
    if prefix > 0 && old[prefix - 1..].starts_with(b"\r\n") {
        prefix -= 1;
    }

    let mut old_end = old.len();
    let mut new_end = new.len();
    while old_end > prefix && new_end > prefix && old[old_end - 1] == new[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    if old_end > 0 && old[old_end - 1..].starts_with(b"\r\n") {
        old_end += 1;
        new_end += 1;
    }
    let old_end = ceil_boundary(old_text, old_end).max(prefix);
    let new_end = ceil_boundary(new_text, new_end).max(prefix);

    let range = Range::new(position(old_text, prefix), position(old_text, old_end));
    Some((range, &new_text[prefix..new_end]))
}
