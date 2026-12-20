//! UTF-16 position resolution against buffer text with logical lines (\n,
//! \r\n and \r) matching the editor and `requests::position`.

use super::error::RangeBoundsError;
use crate::csharp::requests::Position;

/// Byte offsets of every logical line start, built once per validation pass so
/// resolving many edit ranges costs O(edits) instead of O(edits × document).
pub(crate) struct LineIndex<'a> {
    text: &'a str,
    starts: Vec<usize>,
}

impl<'a> LineIndex<'a> {
    pub(crate) fn new(text: &'a str) -> Self {
        let bytes = text.as_bytes();
        let mut starts = Vec::with_capacity(bytes.len() / 32 + 1);
        starts.push(0);
        let mut index = 0usize;
        while index < bytes.len() {
            match bytes[index] {
                b'\n' => {
                    index += 1;
                    starts.push(index);
                }
                b'\r' => {
                    index += if bytes.get(index + 1) == Some(&b'\n') {
                        2
                    } else {
                        1
                    };
                    starts.push(index);
                }
                _ => index += 1,
            }
        }
        Self { text, starts }
    }

    /// Resolve an LSP UTF-16 position to a byte offset in the indexed text.
    pub(crate) fn resolve(&self, position: Position) -> Result<usize, RangeBoundsError> {
        let Some(&start) = self.starts.get(position.line as usize) else {
            return Err(RangeBoundsError::LineOutOfBounds {
                line: position.line,
                line_count: self.starts.len(),
            });
        };
        let next = self.starts.get(position.line as usize + 1).copied();
        let content_end = match next {
            Some(next) => next - self.line_terminator_width(next),
            None => self.text.len(),
        };
        resolve_in_line(&self.text[start..content_end], start, position)
    }

    /// Width of the line terminator that ends just before byte `next`.
    fn line_terminator_width(&self, next: usize) -> usize {
        let bytes = self.text.as_bytes();
        if bytes[next - 1] == b'\n' {
            if next >= 2 && bytes[next - 2] == b'\r' { 2 } else { 1 }
        } else {
            // A lone `\r` terminator.
            1
        }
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
