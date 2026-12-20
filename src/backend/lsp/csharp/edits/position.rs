//! UTF-16 position resolution against buffer text with logical lines (\n,
//! \r\n and \r) matching the editor and `requests::position`.

use super::error::RangeBoundsError;
use crate::csharp::requests::Position;

fn logical_line_count(text: &str) -> usize {
    let mut count = 1usize;
    let mut rest = text;
    while let Some(end) = rest.find(['\r', '\n']) {
        let width = if rest[end..].starts_with("\r\n") { 2 } else { 1 };
        rest = &rest[end + width..];
        count += 1;
    }
    count
}

/// Resolve an LSP UTF-16 position to a byte offset in `text`.
pub(crate) fn resolve_position(text: &str, position: Position) -> Result<usize, RangeBoundsError> {
    let line_count = logical_line_count(text);
    if position.line as usize >= line_count {
        return Err(RangeBoundsError::LineOutOfBounds {
            line: position.line,
            line_count,
        });
    }
    let mut offset = 0usize;
    let mut rest = text;
    let mut line_index = 0u32;
    loop {
        let (line_text, width) = match rest.find(['\r', '\n']) {
            Some(end) => {
                let width = if rest[end..].starts_with("\r\n") { 2 } else { 1 };
                (&rest[..end], width)
            }
            None => (rest, 0),
        };
        if line_index == position.line {
            return resolve_in_line(line_text, offset, position);
        }
        offset += line_text.len() + width;
        rest = &rest[line_text.len() + width..];
        line_index += 1;
    }
}

fn resolve_in_line(
    line_text: &str,
    line_offset: usize,
    position: Position,
) -> Result<usize, RangeBoundsError> {
    let target = position.character as usize;
    let mut units = 0usize;
    for (byte, ch) in line_text.char_indices() {
        if units == target {
            return Ok(line_offset + byte);
        }
        let width = ch.len_utf16();
        if units < target && target < units + width {
            return Err(RangeBoundsError::SplitsSurrogatePair {
                line: position.line,
                character: position.character,
            });
        }
        units += width;
    }
    if units == target {
        return Ok(line_offset + line_text.len());
    }
    Err(RangeBoundsError::CharacterOutOfBounds {
        line: position.line,
        character: position.character,
        line_length: units as u32,
    })
}
