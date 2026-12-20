//! `using` import handling for completion `additionalTextEdits`.
//!
//! Roslyn may attach an edit that inserts a `using` directive. Imports already
//! present in the document (and duplicates within the same item) are dropped
//! so accepting a completion never duplicates a directive.

use std::collections::BTreeSet;

use super::types::TextEdit;

/// Canonical form of one `using` directive: optional `global` and the `using`
/// keyword plus trailing `;` are removed, internal whitespace is collapsed,
/// and the remainder is lowercased for case-insensitive comparison.
pub fn normalize_using(text: &str) -> Option<String> {
    let trimmed = text.trim();
    if trimmed.is_empty() || trimmed.contains('\n') || trimmed.contains('\r') {
        return None;
    }
    let lowered = trimmed.trim_end_matches(';').trim().to_lowercase();
    let mut rest = lowered.as_str();
    if let Some(after) = rest.strip_prefix("global")
        && after.starts_with(char::is_whitespace)
    {
        rest = after.trim_start();
    }
    let after = rest.strip_prefix("using")?;
    if !after.starts_with(char::is_whitespace) {
        return None;
    }
    let name = after.trim().trim_end_matches(';').trim();
    if name.is_empty() {
        return None;
    }
    Some(name.split_whitespace().collect::<Vec<_>>().join(" "))
}

/// Normalized imports already declared in the source document.
pub fn existing_imports(source: &str) -> BTreeSet<String> {
    source.lines().filter_map(normalize_using).collect()
}

/// Drop `additionalTextEdits` that would duplicate an existing or earlier
/// import. Non-using edits are preserved untouched.
pub fn filter_import_edits(edits: Vec<TextEdit>, source: &str) -> Vec<TextEdit> {
    if edits.is_empty() {
        return edits;
    }
    let mut known = existing_imports(source);
    edits
        .into_iter()
        .filter_map(
            |mut edit| match dedup_using_text(&edit.new_text, &mut known) {
                Dedup::Drop => None,
                Dedup::Keep => Some(edit),
                Dedup::Rewrite(text) => {
                    edit.new_text = text;
                    Some(edit)
                }
            },
        )
        .collect()
}

enum Dedup {
    Drop,
    Keep,
    Rewrite(String),
}

fn dedup_using_text(text: &str, known: &mut BTreeSet<String>) -> Dedup {
    if let Some(import) = normalize_using(text) {
        return if known.insert(import) {
            Dedup::Keep
        } else {
            Dedup::Drop
        };
    }
    if !text.contains('\n') {
        return Dedup::Keep;
    }
    // Multi-line edits made solely of using directives keep only new imports.
    let newline = if text.contains("\r\n") { "\r\n" } else { "\n" };
    let trailing_newline = text.ends_with('\n');
    let mut changed = false;
    let mut kept = Vec::new();
    for line in text.lines() {
        if let Some(import) = normalize_using(line) {
            if known.insert(import) {
                kept.push(line);
            } else {
                changed = true;
            }
        } else if !line.trim().is_empty() {
            return Dedup::Keep;
        } else {
            kept.push(line);
        }
    }
    if !changed {
        return Dedup::Keep;
    }
    if kept.iter().all(|line| line.trim().is_empty()) {
        return Dedup::Drop;
    }
    let mut out = kept.join(newline);
    if trailing_newline {
        out.push_str(newline);
    }
    Dedup::Rewrite(out)
}
