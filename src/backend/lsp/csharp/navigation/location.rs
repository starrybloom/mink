//! Decode LSP `Location` and `LocationLink` payloads into one lean shape.
//!
//! Navigation methods share this decoder (the client advertises
//! `linkSupport` for definition, implementation and type definition), and the
//! usage counters reuse the single-item decoder without allocating a vector
//! for large reference arrays.

use std::path::PathBuf;

use serde_json::Value;

use crate::csharp::requests::{Range, file_uri, uri_path};

/// Maximum destinations retained for a navigation result or peek.
pub const MAX_NAVIGATION_TARGETS: usize = 200;

/// One decoded destination before source enrichment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawLocation {
    pub uri: String,
    pub path: Option<PathBuf>,
    pub range: Range,
    pub selection_range: Range,
    pub origin_selection_range: Option<Range>,
}

impl RawLocation {
    /// Stable identity of the destination document for grouping and ids.
    pub fn document_key(&self) -> String {
        match &self.path {
            Some(path) => path.to_string_lossy().into_owned(),
            None => self.uri.clone(),
        }
    }
}

fn parse_location(value: &Value) -> Option<RawLocation> {
    let object = value.as_object()?;
    let raw_uri = object.get("uri")?.as_str()?;
    let range = object.get("range").and_then(Range::from_json)?;
    let path = uri_path(raw_uri);
    let uri = path
        .as_ref()
        .map_or_else(|| raw_uri.to_string(), |path| file_uri(path));
    Some(RawLocation {
        uri,
        path,
        range,
        selection_range: range,
        origin_selection_range: None,
    })
}

fn parse_location_link(value: &Value) -> Option<RawLocation> {
    let object = value.as_object()?;
    let raw_uri = object.get("targetUri")?.as_str()?;
    let target_range = object.get("targetRange").and_then(Range::from_json);
    let selection_range = object
        .get("targetSelectionRange")
        .and_then(Range::from_json);
    let (range, selection_range) = match (target_range, selection_range) {
        (Some(range), Some(selection)) => (range, selection),
        (Some(range), None) => (range, range),
        (None, Some(selection)) => (selection, selection),
        (None, None) => return None,
    };
    let path = uri_path(raw_uri);
    let uri = path
        .as_ref()
        .map_or_else(|| raw_uri.to_string(), |path| file_uri(path));
    let origin_selection_range = object
        .get("originSelectionRange")
        .and_then(Range::from_json);
    Some(RawLocation {
        uri,
        path,
        range,
        selection_range,
        origin_selection_range,
    })
}

/// Decode one `Location` or `LocationLink` object.
pub fn parse_one(value: &Value) -> Option<RawLocation> {
    let object = value.as_object()?;
    if object.contains_key("targetUri") {
        parse_location_link(value)
    } else {
        parse_location(value)
    }
}

/// Decode any LSP location result: a single object, an array of objects, or
/// null/absent. Malformed entries are skipped so one bad server item cannot
/// discard the rest.
pub fn parse_locations(value: &Value) -> Vec<RawLocation> {
    match value {
        Value::Array(items) => items.iter().filter_map(parse_one).collect(),
        Value::Object(_) => parse_one(value).into_iter().collect(),
        Value::Null => Vec::new(),
        _ => Vec::new(),
    }
}

/// Deduplicate exact target ranges and sort deterministically. Returns the
/// capped targets and whether any were dropped by the cap or malformed.
pub fn dedupe_locations(raw: Vec<RawLocation>) -> (Vec<RawLocation>, bool) {
    let mut unique: Vec<RawLocation> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    let mut truncated = false;
    for location in raw {
        let key = (
            location.document_key(),
            location.selection_range.start.line,
            location.selection_range.start.character,
            location.selection_range.end.line,
            location.selection_range.end.character,
        );
        if !seen.insert(key) {
            continue;
        }
        if unique.len() >= MAX_NAVIGATION_TARGETS {
            truncated = true;
            break;
        }
        unique.push(location);
    }
    unique.sort_by(|left, right| {
        left.document_key()
            .cmp(&right.document_key())
            .then_with(|| {
                left.selection_range
                    .start
                    .line
                    .cmp(&right.selection_range.start.line)
            })
            .then_with(|| {
                left.selection_range
                    .start
                    .character
                    .cmp(&right.selection_range.start.character)
            })
            .then_with(|| {
                left.selection_range
                    .end
                    .line
                    .cmp(&right.selection_range.end.line)
            })
            .then_with(|| {
                left.selection_range
                    .end
                    .character
                    .cmp(&right.selection_range.end.character)
            })
    });
    (unique, truncated)
}
