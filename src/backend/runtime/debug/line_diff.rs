//! Where each line of an applied source went, for breakpoints inside methods the
//! Hot Reload helper emitted in the delta and so sends no line updates for (#1058).

use crate::debug::hot_reload::LineShiftBlock;

/// Beyond this many differing lines the files are not worth aligning.
const MAX_EDITS: usize = 2000;

/// The one-based line of `new` holding the one-based `line` of `old`, or `line`
/// when the two cannot be aligned.
pub(crate) fn map_line(old: &str, new: &str, line: u32) -> u32 {
    if old == new {
        return line;
    }
    let old_line = i64::from(line) - 1;
    line_blocks(old, new)
        .iter()
        .find(|block| {
            (i64::from(block.old_start)..i64::from(block.old_end_exclusive)).contains(&old_line)
        })
        .map_or(line, |block| {
            (i64::from(block.new_start) + old_line - i64::from(block.old_start) + 1) as u32
        })
}

/// One block per old line, in runs of equal offset (zero-based, end exclusive).
/// An edited line goes to the most similar line that replaced it, a deleted one
/// to the line now in its place.
pub(crate) fn line_blocks(old: &str, new: &str) -> Vec<LineShiftBlock> {
    let old: Vec<&str> = old.lines().map(str::trim).collect();
    let new: Vec<&str> = new.lines().map(str::trim).collect();
    let Some(mut matches) = matching_lines(&old, &new) else {
        return Vec::new();
    };
    matches.push((old.len(), new.len()));

    let mut blocks: Vec<LineShiftBlock> = Vec::new();
    let mut push = |old_line: usize, new_line: usize| {
        let (old_line, new_line) = (old_line as i32, new_line as i32);
        match blocks.last_mut() {
            Some(block)
                if block.old_end_exclusive == old_line
                    && new_line - old_line == block.new_start - block.old_start =>
            {
                block.old_end_exclusive += 1;
            }
            _ => blocks.push(LineShiftBlock {
                old_start: old_line,
                old_end_exclusive: old_line + 1,
                new_start: new_line,
            }),
        }
    };
    let (mut old_from, mut new_from) = (0, 0);
    for (old_match, new_match) in matches {
        let replacements = &new[new_from..new_match];
        for (old_line, text) in old.iter().enumerate().take(old_match).skip(old_from) {
            let position = (old_line - old_from).min(replacements.len().saturating_sub(1));
            let best = replacements
                .iter()
                .enumerate()
                .max_by_key(|(index, line)| {
                    (
                        similarity(text, line),
                        std::cmp::Reverse(index.abs_diff(position)),
                    )
                })
                .map_or(0, |(index, _)| index);
            if !new.is_empty() {
                push(old_line, (new_from + best).min(new.len() - 1));
            }
        }
        if old_match < old.len() {
            push(old_match, new_match);
        }
        (old_from, new_from) = (old_match + 1, new_match + 1);
    }
    blocks
}

/// Length of the shared start and end of two lines.
fn similarity(a: &str, b: &str) -> usize {
    let prefix = a.bytes().zip(b.bytes()).take_while(|(a, b)| a == b).count();
    let suffix = a.as_bytes()[prefix..]
        .iter()
        .rev()
        .zip(b.as_bytes()[prefix..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    prefix + suffix
}

/// Myers' shortest edit script, returned as the pairs of lines both keep.
fn matching_lines(old: &[&str], new: &[&str]) -> Option<Vec<(usize, usize)>> {
    let (n, m) = (old.len() as isize, new.len() as isize);
    let max = (n + m).min(MAX_EDITS as isize);
    // `reach[k + max + 1]` is the furthest old index on diagonal `k = x - y`.
    let offset = max + 1;
    let mut reach = vec![0isize; (2 * max + 3) as usize];
    let mut trace: Vec<Vec<isize>> = Vec::new();
    for edits in 0..=max {
        // Only diagonals within `edits` can have been written so far.
        trace.push(reach[(offset - edits) as usize..=(offset + edits) as usize].to_vec());
        for k in (-edits..=edits).step_by(2) {
            let at = (k + offset) as usize;
            let mut x = if k == -edits || (k != edits && reach[at - 1] < reach[at + 1]) {
                reach[at + 1]
            } else {
                reach[at - 1] + 1
            };
            let mut y = x - k;
            while x < n && y < m && old[x as usize] == new[y as usize] {
                x += 1;
                y += 1;
            }
            reach[at] = x;
            if x >= n && y >= m {
                return Some(backtrack(&trace, n, m));
            }
        }
    }
    None
}

/// Walks the recorded searches back from the end. Each one is an edit followed
/// by a run of kept lines.
fn backtrack(trace: &[Vec<isize>], mut x: isize, mut y: isize) -> Vec<(usize, usize)> {
    let mut matches = Vec::new();
    for (edits, reach) in trace.iter().enumerate().rev() {
        let edits = edits as isize;
        let k = x - y;
        // Where the edit started, and where its run of kept lines began.
        let (previous_x, previous_y, run_start) = if edits == 0 {
            (0, 0, 0)
        } else {
            let get = |k: isize| reach[(k + edits) as usize];
            if k == -edits || (k != edits && get(k - 1) < get(k + 1)) {
                let previous = get(k + 1);
                (previous, previous - k - 1, previous)
            } else {
                let previous = get(k - 1);
                (previous, previous - k + 1, previous + 1)
            }
        };
        while x > run_start {
            x -= 1;
            matches.push((x as usize, (x - k) as usize));
        }
        (x, y) = (previous_x, previous_y);
    }
    matches.reverse();
    matches
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The new one-based line of each old line.
    fn mapped(old: &str, new: &str) -> Vec<i32> {
        line_blocks(old, new)
            .iter()
            .flat_map(|block| {
                (block.old_start..block.old_end_exclusive)
                    .map(|line| line - block.old_start + block.new_start + 1)
            })
            .collect()
    }

    #[test]
    fn an_edited_line_follows_its_statement() {
        let old = "{\n    var n = i;\n    return $\"yo-{n}\";\n}\n";
        let new = "{\n    // note\n    var n = i;\n    return $\"yo2\";\n}\n";
        assert_eq!(mapped(old, new), vec![1, 3, 4, 5]);
    }

    #[test]
    fn deleted_lines_and_rewrites_stay_in_place() {
        assert_eq!(mapped("a\nb\nc", "a\nc"), vec![1, 2, 2]);
        assert_eq!(mapped("a\nfoo(1);\nbar(2);\nz", "a\nbar(3);\nfoo(4);\nz"), vec![1, 3, 2, 4]);
        assert_eq!(mapped("a\nb", ""), Vec::<i32>::new());
        assert_eq!(mapped("", "a"), Vec::<i32>::new());
    }

    #[test]
    fn unchanged_lines_keep_their_order_across_several_edits() {
        let old: Vec<String> = (0..60).map(|i| format!("line {i}")).collect();
        let mut new = old.clone();
        new.insert(3, "added".into());
        new.remove(20);
        new.insert(40, "other".into());
        let blocks = mapped(&old.join("\n"), &new.join("\n"));
        for (index, line) in old.iter().enumerate() {
            if let Some(at) = new.iter().position(|text| text == line) {
                assert_eq!(blocks[index], at as i32 + 1, "{line}");
            }
        }
    }
}
