//! Validate raw document edits against synced snapshots and build complete
//! before/after proposals. Nothing is applied to any buffer here.

use std::cmp::Ordering;
use std::collections::HashMap;

use super::error::ProposalError;
use super::position::LineIndex;
use super::snapshot::DocumentSnapshots;
use super::types::{DocumentProposal, EditProposal, RawDocumentEdit, TextEdit};
use crate::csharp::requests::Position;

fn position_order(a: Position, b: Position) -> Ordering {
    (a.line, a.character).cmp(&(b.line, b.character))
}

struct GroupedEdit<'a> {
    uri: &'a str,
    version: Option<i64>,
    edits: Vec<&'a TextEdit>,
}

fn group(raw: &[RawDocumentEdit]) -> Result<Vec<GroupedEdit<'_>>, ProposalError> {
    let mut groups: Vec<GroupedEdit<'_>> = Vec::new();
    let mut index: HashMap<&str, usize> = HashMap::new();
    for document in raw {
        if document.edits.is_empty() {
            continue;
        }
        if let Some(&position) = index.get(document.uri.as_str()) {
            let group = &mut groups[position];
            if let (Some(first), Some(second)) = (group.version, document.version)
                && first != second
            {
                return Err(ProposalError::ConflictingVersion {
                    uri: group.uri.to_string(),
                    first,
                    second,
                });
            }
            if group.version.is_none() {
                group.version = document.version;
            }
            group.edits.extend(document.edits.iter());
        } else {
            index.insert(document.uri.as_str(), groups.len());
            groups.push(GroupedEdit {
                uri: document.uri.as_str(),
                version: document.version,
                edits: document.edits.iter().collect(),
            });
        }
    }
    Ok(groups)
}

struct ValidatedEdit<'a> {
    index: usize,
    start: usize,
    end: usize,
    new_text: &'a str,
}

fn validate_group<'a>(
    uri: &str,
    edits: &[&'a TextEdit],
    text: &str,
) -> Result<Vec<ValidatedEdit<'a>>, ProposalError> {
    // One line-start index for the whole group: each range resolves in O(1)
    // plus its own line's width instead of rescanning the document per edit.
    let lines = LineIndex::new(text);
    let mut validated = Vec::with_capacity(edits.len());
    for (index, edit) in edits.iter().enumerate() {
        if position_order(edit.range.start, edit.range.end) == Ordering::Greater {
            return Err(ProposalError::InvertedRange {
                uri: uri.to_string(),
                edit_index: index,
                range: edit.range,
            });
        }
        let start = lines.resolve(edit.range.start).map_err(|cause| {
            ProposalError::RangeOutOfBounds {
                uri: uri.to_string(),
                edit_index: index,
                range: edit.range,
                cause,
            }
        })?;
        let end = lines.resolve(edit.range.end).map_err(|cause| {
            ProposalError::RangeOutOfBounds {
                uri: uri.to_string(),
                edit_index: index,
                range: edit.range,
                cause,
            }
        })?;
        validated.push(ValidatedEdit {
            index,
            start,
            end,
            new_text: &edit.new_text,
        });
    }
    // Preserve server order for multiple insertions at the same caret.
    validated.sort_unstable_by_key(|edit| (edit.start, edit.end, edit.index));
    for pair in validated.windows(2) {
        if pair[1].start < pair[0].end {
            return Err(ProposalError::OverlappingEdits {
                uri: uri.to_string(),
                first_edit: pair[0].index,
                second_edit: pair[1].index,
            });
        }
    }
    Ok(validated)
}

/// Rebuild `text` with the validated edits applied in one left-to-right pass:
/// O(text + edits · log edits) instead of one tail shift per edit. Overlaps
/// are rejected during validation, so spans never interleave.
fn apply_edits(text: &str, validated: &[ValidatedEdit]) -> String {
    let size = validated.iter().fold(text.len(), |size, edit| {
        size - (edit.end - edit.start) + edit.new_text.len()
    });
    let mut after = String::with_capacity(size);
    let mut cursor = 0;
    for edit in validated {
        after.push_str(&text[cursor..edit.start]);
        after.push_str(edit.new_text);
        cursor = edit.end;
    }
    after.push_str(&text[cursor..]);
    after
}

/// Validate every destination and range, then build a complete proposal with
/// exact before/after text for each affected document. Any failure rejects the
/// whole proposal and returns a typed error naming the offending document/edit.
pub fn build_proposal<S: DocumentSnapshots + ?Sized>(
    raw: &[RawDocumentEdit],
    snapshots: &S,
) -> Result<EditProposal, ProposalError> {
    let groups = group(raw)?;
    let mut documents = Vec::with_capacity(groups.len());
    for group in groups {
        let synced = snapshots
            .synced_document(group.uri)
            .ok_or_else(|| ProposalError::DocumentNotSynced {
                uri: group.uri.to_string(),
            })?;
        let version = match group.version {
            Some(proposed) if proposed != synced.version => {
                return Err(ProposalError::VersionMismatch {
                    uri: group.uri.to_string(),
                    proposed,
                    current: synced.version,
                });
            }
            Some(proposed) => proposed,
            None => synced.version,
        };
        let validated = validate_group(group.uri, &group.edits, synced.text)?;
        let after = apply_edits(synced.text, &validated);
        documents.push(DocumentProposal {
            uri: group.uri.to_string(),
            version,
            edits: group.edits.iter().map(|edit| (*edit).clone()).collect(),
            before: synced.text.to_string(),
            after,
        });
    }
    Ok(EditProposal { documents })
}

impl EditProposal {
    pub fn is_empty(&self) -> bool {
        self.documents.is_empty()
    }

    pub fn document(&self, uri: &str) -> Option<&DocumentProposal> {
        self.documents.iter().find(|document| document.uri == uri)
    }

    pub fn affected_uris(&self) -> impl Iterator<Item = &str> {
        self.documents.iter().map(|document| document.uri.as_str())
    }

    /// Re-check every affected document against the current synced state.
    /// Any version change, content change, or closed document rejects the
    /// proposal so nothing stale can be applied.
    pub fn revalidate<S: DocumentSnapshots + ?Sized>(
        &self,
        snapshots: &S,
    ) -> Result<(), ProposalError> {
        for document in &self.documents {
            let synced = snapshots.synced_document(&document.uri).ok_or_else(|| {
                ProposalError::DocumentNotSynced {
                    uri: document.uri.clone(),
                }
            })?;
            if synced.version != document.version {
                return Err(ProposalError::VersionMismatch {
                    uri: document.uri.clone(),
                    proposed: document.version,
                    current: synced.version,
                });
            }
            if synced.text != document.before {
                return Err(ProposalError::ContentChanged {
                    uri: document.uri.clone(),
                    version: document.version,
                });
            }
        }
        Ok(())
    }
}
