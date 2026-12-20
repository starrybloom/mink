//! Bounded line-based edit script computation for formatting results.
//!
//! Lines are compared as tokens that keep their terminators, so line-ending
//! changes are real edits and concatenating tokens reproduces the text
//! exactly. The longest common subsequence runs in O(n·m) time at worst on
//! line counts (never on byte counts) using linear-space Hirschberg splits,
//! after trimming the common prefix and suffix.

use std::collections::HashMap;

use crate::csharp::completion::TextEdit;
use crate::csharp::requests::{Position, Range};

use super::types::FormatResult;

/// Split `text` into line tokens that keep their `\n`, `\r\n`, or `\r`
/// terminator. Empty text has no tokens; the concatenation is `text`.
fn line_tokens(text: &str) -> Vec<&str> {
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut start = 0usize;
    let mut index = 0usize;
    while index < bytes.len() {
        match bytes[index] {
            b'\n' => {
                tokens.push(&text[start..=index]);
                index += 1;
                start = index;
            }
            b'\r' => {
                index += if bytes.get(index + 1) == Some(&b'\n') {
                    2
                } else {
                    1
                };
                tokens.push(&text[start..index]);
                start = index;
            }
            _ => index += 1,
        }
    }
    if start < bytes.len() {
        tokens.push(&text[start..]);
    }
    tokens
}

/// LCS lengths between `a` and every prefix `b[..k]` (interned line ids).
fn lcs_prefix_row(a: &[usize], b: &[usize]) -> Vec<usize> {
    let mut previous = vec![0usize; b.len() + 1];
    let mut current = vec![0usize; b.len() + 1];
    for a_line in a {
        current[0] = 0;
        for (index, b_line) in b.iter().enumerate() {
            current[index + 1] = if a_line == b_line {
                previous[index] + 1
            } else {
                previous[index + 1].max(current[index])
            };
        }
        std::mem::swap(&mut previous, &mut current);
    }
    previous
}

/// LCS lengths between `a` and every suffix `b[k..]` (interned line ids).
fn lcs_suffix_row(a: &[usize], b: &[usize]) -> Vec<usize> {
    let mut previous = vec![0usize; b.len() + 1];
    let mut current = vec![0usize; b.len() + 1];
    for a_line in a.iter().rev() {
        current[b.len()] = 0;
        for index in (0..b.len()).rev() {
            current[index] = if a_line == &b[index] {
                previous[index + 1] + 1
            } else {
                previous[index].max(current[index + 1])
            };
        }
        std::mem::swap(&mut previous, &mut current);
    }
    previous
}

/// Append matched token index pairs in increasing order (Hirschberg).
fn collect_matches(
    a: &[usize],
    b: &[usize],
    a_offset: usize,
    b_offset: usize,
    matches: &mut Vec<(usize, usize)>,
) {
    if a.is_empty() || b.is_empty() {
        return;
    }
    if a.len() == 1 {
        if let Some(index) = b.iter().position(|line| *line == a[0]) {
            matches.push((a_offset, b_offset + index));
        }
        return;
    }
    let mid = a.len() / 2;
    let (left, right) = a.split_at(mid);
    let prefix = lcs_prefix_row(left, b);
    let suffix = lcs_suffix_row(right, b);
    let mut split = 0usize;
    let mut best = 0usize;
    for k in 0..=b.len() {
        let score = prefix[k] + suffix[k];
        if score > best {
            best = score;
            split = k;
        }
    }
    // Release the scratch rows before recursing so peak memory stays linear.
    drop(prefix);
    drop(suffix);
    collect_matches(left, &b[..split], a_offset, b_offset, matches);
    collect_matches(
        right,
        &b[split..],
        a_offset + mid,
        b_offset + split,
        matches,
    );
}

fn lcs_matches(old: &[usize], new: &[usize]) -> Vec<(usize, usize)> {
    let mut prefix = 0usize;
    while prefix < old.len() && prefix < new.len() && old[prefix] == new[prefix] {
        prefix += 1;
    }
    let mut suffix = 0usize;
    while suffix < old.len() - prefix
        && suffix < new.len() - prefix
        && old[old.len() - 1 - suffix] == new[new.len() - 1 - suffix]
    {
        suffix += 1;
    }
    let old_middle = &old[prefix..old.len() - suffix];
    let new_middle = &new[prefix..new.len() - suffix];

    let mut matches: Vec<(usize, usize)> = (0..prefix).map(|index| (index, index)).collect();
    collect_matches(old_middle, new_middle, prefix, prefix, &mut matches);
    let old_suffix = old.len() - suffix;
    let new_suffix = new.len() - suffix;
    matches.extend((0..suffix).map(|index| (old_suffix + index, new_suffix + index)));
    matches
}

/// Compute a bounded line-based edit script turning `old_text` into
/// `new_text`. Identical texts report `changed = false` with no edits.
pub fn compute_format_result(old_text: &str, new_text: &str) -> FormatResult {
    if old_text == new_text {
        return FormatResult {
            edits: Vec::new(),
            changed: false,
        };
    }

    // Bound both the token tables and quadratic LCS work on large or noisy output.
    const MAX_BREAKS: usize = 4096;
    if [old_text, new_text].iter().any(|text| text.matches(['\r', '\n']).nth(MAX_BREAKS).is_some())
        && let Some((range, replacement)) =
            crate::csharp::requests::compute_incremental_change(old_text, new_text)
    {
        return FormatResult {
            changed: true,
            edits: vec![TextEdit { range, new_text: replacement.to_owned() }],
        };
    }

    let old_tokens = line_tokens(old_text);
    let new_tokens = line_tokens(new_text);
    // Intern line tokens so the LCS works on integer ids: its O(n·m) cost
    // counts lines, never the byte length of the lines.
    let mut ids: HashMap<&str, usize> = HashMap::new();
    let old_ids: Vec<usize> = old_tokens
        .iter()
        .map(|token| {
            let next = ids.len();
            *ids.entry(*token).or_insert(next)
        })
        .collect();
    let new_ids: Vec<usize> = new_tokens
        .iter()
        .map(|token| {
            let next = ids.len();
            *ids.entry(*token).or_insert(next)
        })
        .collect();
    let matches = lcs_matches(&old_ids, &new_ids);

    // UTF-16 position of every token boundary in one pass, so
    // each hunk looks its range up instead of rescanning the document from
    // the top. Tokens keep their terminators, so a boundary after a token
    // that ends in `\n`, `\r\n` or `\r` starts the next logical line.
    let mut positions = Vec::with_capacity(old_tokens.len() + 1);
    positions.push(Position::new(0, 0));
    for (line, token) in old_tokens.iter().enumerate() {
        positions.push(if token.ends_with(['\n', '\r']) {
            Position::new(line as u32 + 1, 0)
        } else {
            Position::new(line as u32, token.encode_utf16().count() as u32)
        });
    }

    let mut edits = Vec::new();
    let mut old_index = 0usize;
    let mut new_index = 0usize;
    let sentinel = (old_tokens.len(), new_tokens.len());
    for (match_old, match_new) in matches.into_iter().chain(std::iter::once(sentinel)) {
        if old_index < match_old || new_index < match_new {
            let start = positions[old_index];
            let end = positions[match_old];
            let mut replacement = String::new();
            for token in &new_tokens[new_index..match_new] {
                replacement.push_str(token);
            }
            edits.push(TextEdit {
                range: Range::new(start, end),
                new_text: replacement,
            });
        }
        old_index = match_old + 1;
        new_index = match_new + 1;
    }

    let changed = !edits.is_empty();
    debug_assert!(changed, "different texts must produce at least one edit");
    FormatResult { edits, changed }
}
