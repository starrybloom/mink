//! Reference search preparation: exact-range deduplication, document grouping,
//! bounded retention, paging, cancellation, and staleness reconciliation.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use serde_json::Value;

use super::location::parse_locations;
use super::source::{SourceCache, disk_stamp, hash_file, hash_text};
use super::types::{
    ReferenceDocumentState, ReferenceGroup, ReferenceQuery, ReferenceRow, ReferenceSearchPage,
    ReferenceSearchStatus, ReferenceSearchValidation,
};
use crate::csharp::requests::{Range, file_uri};

pub const MAX_REFERENCE_ROWS: usize = 5000;
pub const MAX_REFERENCE_PAGE_SIZE: usize = 200;
pub const DEFAULT_REFERENCE_PAGE_SIZE: usize = 50;
pub const MAX_REFERENCE_SEARCHES: usize = 4;

#[derive(Debug, Clone)]
pub struct StoredDocument {
    pub document_id: String,
    pub uri: String,
    pub path: PathBuf,
    pub version: i64,
    pub is_open: bool,
    pub content_hash: Option<u64>,
    pub disk_stamp: Option<(u64, Option<SystemTime>)>,
}

#[derive(Debug, Clone)]
pub struct StoredRow {
    pub id: String,
    pub document_id: String,
    pub range: Range,
    pub preview: String,
}

#[derive(Debug, Clone)]
pub struct StoredSearch {
    pub query: ReferenceQuery,
    pub rows: Vec<StoredRow>,
    pub documents: Vec<StoredDocument>,
    pub total_rows: u32,
    pub total_groups: u32,
    pub truncated: bool,
    pub cancelled: bool,
}

fn canonical_document_id(path: &Path, cache: &mut HashMap<PathBuf, String>) -> String {
    if let Some(id) = cache.get(path) {
        return id.clone();
    }
    let id = std::fs::canonicalize(path)
        .unwrap_or_else(|_| path.to_path_buf())
        .to_string_lossy()
        .into_owned();
    cache.insert(path.to_path_buf(), id.clone());
    id
}

/// Decode and deduplicate a `textDocument/references` result into a bounded,
/// deterministic search snapshot with per-document revision metadata.
pub fn prepare_reference_search<F>(
    value: &Value,
    query: ReferenceQuery,
    cache: &mut SourceCache<'_, F>,
) -> StoredSearch
where
    F: Fn(&Path) -> Option<(Arc<String>, i64)>,
{
    let mut rows: Vec<StoredRow> = Vec::new();
    let mut documents: Vec<StoredDocument> = Vec::new();
    let mut document_index: HashMap<String, usize> = HashMap::new();
    let mut seen: HashSet<(String, u32, u32, u32, u32)> = HashSet::new();
    let mut identity_cache: HashMap<PathBuf, String> = HashMap::new();
    let mut truncated = false;

    for location in parse_locations(value) {
        let Some(path) = location.path else {
            continue;
        };
        let document_id = canonical_document_id(&path, &mut identity_cache);
        let range = location.range;
        let key = (
            document_id.clone(),
            range.start.line,
            range.start.character,
            range.end.line,
            range.end.character,
        );
        if !seen.insert(key) {
            continue;
        }
        if rows.len() >= MAX_REFERENCE_ROWS {
            truncated = true;
            break;
        }
        let preview = cache.preview_at(&path, range.start.line);
        if !document_index.contains_key(&document_id) {
            let metadata = cache.document(&path);
            let stored = StoredDocument {
                document_id: document_id.clone(),
                uri: file_uri(&path),
                path: path.clone(),
                version: metadata.map_or(0, |document| document.version),
                is_open: metadata.is_some_and(|document| document.is_open),
                content_hash: metadata.map(|document| document.content_hash),
                disk_stamp: metadata
                    .and_then(|document| document.disk_stamp)
                    .or_else(|| disk_stamp(&path)),
            };
            let index = documents.len();
            document_index.insert(document_id.clone(), index);
            documents.push(stored);
        }
        rows.push(StoredRow {
            id: format!(
                "{}#{}-{}:{}-{}",
                document_id,
                range.start.line,
                range.start.character,
                range.end.line,
                range.end.character
            ),
            document_id,
            range,
            preview,
        });
    }

    rows.sort_by(|left, right| {
        left.document_id
            .cmp(&right.document_id)
            .then_with(|| left.range.start.line.cmp(&right.range.start.line))
            .then_with(|| left.range.start.character.cmp(&right.range.start.character))
            .then_with(|| left.range.end.line.cmp(&right.range.end.line))
            .then_with(|| left.range.end.character.cmp(&right.range.end.character))
    });
    documents.sort_by(|left, right| left.document_id.cmp(&right.document_id));
    let total_rows = rows.len() as u32;
    let total_groups = documents.len() as u32;
    StoredSearch {
        query,
        rows,
        documents,
        total_rows,
        total_groups,
        truncated,
        cancelled: false,
    }
}

/// Evaluate whether one result document changed since the search ran.
/// `open_now` is the session's current synced buffer, if any.
pub fn evaluate_staleness(
    document: &StoredDocument,
    open_now: Option<(Arc<String>, i64)>,
) -> (i64, bool) {
    match open_now {
        Some((text, version)) => {
            let stale = if document.is_open && document.version > 0 {
                version != document.version
            } else {
                // Disk-only when searched; opening it is fine only if text matches.
                match document.content_hash {
                    Some(recorded) => hash_text(&text) != recorded,
                    None => true,
                }
            };
            (version, stale)
        }
        None => {
            let stale = if document.is_open {
                // Was open, now closed: compare the file on disk with the buffer
                // text captured at search time.
                match (document.content_hash, hash_file(&document.path)) {
                    (Some(recorded), Some(current)) => recorded != current,
                    _ => true,
                }
            } else {
                !matches!(
                    (document.disk_stamp, disk_stamp(&document.path)),
                    (Some(recorded), Some(current)) if recorded == current
                )
            };
            (0, stale)
        }
    }
}

pub fn document_states(
    documents: &[StoredDocument],
    open_now: impl Fn(&Path) -> Option<(Arc<String>, i64)>,
) -> Vec<ReferenceDocumentState> {
    documents
        .iter()
        .map(|document| {
            let (current_version, stale) = evaluate_staleness(document, open_now(&document.path));
            ReferenceDocumentState {
                document_id: document.document_id.clone(),
                uri: document.uri.clone(),
                path: document.path.to_string_lossy().into_owned(),
                document_version: document.version,
                current_version,
                stale,
            }
        })
        .collect()
}

pub fn validation_from(
    search_id: &str,
    documents: &[StoredDocument],
    open_now: impl Fn(&Path) -> Option<(Arc<String>, i64)>,
) -> ReferenceSearchValidation {
    let documents = document_states(documents, open_now);
    ReferenceSearchValidation {
        search_id: search_id.to_string(),
        stale: documents.iter().any(|document| document.stale),
        documents,
    }
}

/// A cloned page slice so the cache lock is never held across open-document
/// locking or file reads.
#[derive(Debug, Clone)]
pub struct PageSnapshot {
    pub query: ReferenceQuery,
    pub rows: Vec<StoredRow>,
    pub documents: Vec<StoredDocument>,
    pub total_rows: u32,
    pub total_groups: u32,
    pub truncated: bool,
    pub cancelled: bool,
    pub has_more: bool,
    pub next_offset: Option<u32>,
}

pub fn clamp_page_size(page_size: u32) -> usize {
    if page_size == 0 {
        DEFAULT_REFERENCE_PAGE_SIZE
    } else {
        (page_size as usize).min(MAX_REFERENCE_PAGE_SIZE)
    }
}

impl StoredSearch {
    pub fn page_snapshot(&self, offset: u32, page_size: u32) -> PageSnapshot {
        let page_size = clamp_page_size(page_size);
        let offset_usize = offset as usize;
        let (rows, has_more, next_offset) = if self.cancelled || offset_usize >= self.rows.len() {
            (Vec::new(), false, None)
        } else {
            let end = offset_usize.saturating_add(page_size).min(self.rows.len());
            let has_more = end < self.rows.len();
            (
                self.rows[offset_usize..end].to_vec(),
                has_more,
                has_more.then_some(end as u32),
            )
        };
        PageSnapshot {
            query: self.query.clone(),
            rows,
            documents: self.documents.clone(),
            total_rows: self.total_rows,
            total_groups: self.total_groups,
            truncated: self.truncated,
            cancelled: self.cancelled,
            has_more,
            next_offset,
        }
    }

    pub fn cancel(&mut self) -> bool {
        if self.cancelled {
            return false;
        }
        self.cancelled = true;
        self.rows.clear();
        true
    }
}

/// Build a page record from a snapshot and current per-document staleness.
pub fn build_page(
    search_id: &str,
    snapshot: PageSnapshot,
    states: &HashMap<String, (i64, bool)>,
) -> ReferenceSearchPage {
    if snapshot.cancelled {
        return ReferenceSearchPage {
            search_id: search_id.to_string(),
            query: snapshot.query,
            status: ReferenceSearchStatus::Cancelled,
            message: "Reference search cancelled".to_string(),
            groups: Vec::new(),
            rows_on_page: 0,
            total_rows: snapshot.total_rows,
            total_groups: snapshot.total_groups,
            has_more: false,
            next_offset: None,
            truncated: snapshot.truncated,
        };
    }
    let status = if snapshot.total_rows == 0 {
        ReferenceSearchStatus::Empty
    } else {
        ReferenceSearchStatus::Found
    };
    let symbol = snapshot.query.symbol.as_str();
    let message = if status == ReferenceSearchStatus::Empty {
        if symbol.is_empty() {
            "No references found".to_string()
        } else {
            format!("No references found for '{symbol}'")
        }
    } else {
        String::new()
    };
    let documents: HashMap<&str, &StoredDocument> = snapshot
        .documents
        .iter()
        .map(|document| (document.document_id.as_str(), document))
        .collect();
    let mut groups: Vec<ReferenceGroup> = Vec::new();
    for row in &snapshot.rows {
        let document = documents.get(row.document_id.as_str());
        let (recorded_version, current_version, stale) = match document {
            Some(document) => {
                let (current_version, stale) = states
                    .get(&row.document_id)
                    .copied()
                    .unwrap_or((document.version, true));
                (document.version, current_version, stale)
            }
            None => (0, 0, true),
        };
        let uri = document.map_or_else(String::new, |document| document.uri.clone());
        let path = document.map_or_else(String::new, |document| {
            document.path.to_string_lossy().into_owned()
        });
        let reference_row = ReferenceRow {
            id: row.id.clone(),
            document_id: row.document_id.clone(),
            uri: uri.clone(),
            path: path.clone(),
            range: row.range,
            preview: row.preview.clone(),
            document_version: recorded_version,
            stale,
        };
        match groups.last_mut() {
            Some(group) if group.document_id == row.document_id => group.rows.push(reference_row),
            _ => groups.push(ReferenceGroup {
                document_id: row.document_id.clone(),
                uri,
                path,
                document_version: recorded_version,
                current_version,
                stale,
                rows: vec![reference_row],
            }),
        }
    }
    let rows_on_page = snapshot.rows.len() as u32;
    ReferenceSearchPage {
        search_id: search_id.to_string(),
        query: snapshot.query,
        status,
        message,
        groups,
        rows_on_page,
        total_rows: snapshot.total_rows,
        total_groups: snapshot.total_groups,
        has_more: snapshot.has_more,
        next_offset: snapshot.next_offset,
        truncated: snapshot.truncated,
    }
}

pub fn inactive_page(search_id: &str) -> ReferenceSearchPage {
    ReferenceSearchPage {
        search_id: search_id.to_string(),
        query: super::types::default_reference_query(),
        status: ReferenceSearchStatus::Cancelled,
        message: "Reference search is no longer active".to_string(),
        groups: Vec::new(),
        rows_on_page: 0,
        total_rows: 0,
        total_groups: 0,
        has_more: false,
        next_offset: None,
        truncated: false,
    }
}

/// Bounded in-session store of active/retained reference searches.
#[derive(Debug, Default)]
pub struct ReferenceSearchCache {
    next_id: u64,
    entries: Vec<(String, StoredSearch)>,
}

impl ReferenceSearchCache {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn insert(&mut self, search: StoredSearch) -> String {
        self.next_id = self.next_id.wrapping_add(1);
        let id = format!("refs-{}", self.next_id);
        if self.entries.len() >= MAX_REFERENCE_SEARCHES {
            self.entries.remove(0);
        }
        self.entries.push((id.clone(), search));
        id
    }

    pub fn get(&self, id: &str) -> Option<&StoredSearch> {
        self.entries
            .iter()
            .find(|(entry_id, _)| entry_id == id)
            .map(|(_, search)| search)
    }

    pub fn documents(&self, id: &str) -> Option<(bool, Vec<StoredDocument>)> {
        self.get(id)
            .map(|search| (search.cancelled, search.documents.clone()))
    }

    pub fn cancel(&mut self, id: &str) -> bool {
        self.entries
            .iter_mut()
            .find(|(entry_id, _)| entry_id == id)
            .is_some_and(|(_, search)| search.cancel())
    }
}
