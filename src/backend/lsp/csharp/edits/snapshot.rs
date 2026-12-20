//! Borrowed access to current synced document buffers for edit validation.

use std::collections::BTreeMap;

/// A synced document revision: the authoritative buffer text and its version.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SyncedDocument<'a> {
    pub version: i64,
    pub text: &'a str,
}

/// Source of current document revisions. Implemented by the session's buffer
/// store (or an in-memory [`SnapshotMap`] in tests) so validation always
/// checks against synced buffers, never disk.
pub trait DocumentSnapshots {
    fn synced_document(&self, uri: &str) -> Option<SyncedDocument<'_>>;
}

/// Simple owned snapshot store keyed by document URI.
#[derive(Debug, Clone, Default)]
pub struct SnapshotMap {
    documents: BTreeMap<String, StoredSnapshot>,
}

#[derive(Debug, Clone)]
struct StoredSnapshot {
    version: i64,
    text: String,
}

impl SnapshotMap {
    pub fn new() -> Self {
        Self::default()
    }

    /// Insert or replace a synced document revision.
    pub fn insert(&mut self, uri: impl Into<String>, version: i64, text: impl Into<String>) {
        self.documents.insert(
            uri.into(),
            StoredSnapshot {
                version,
                text: text.into(),
            },
        );
    }

    /// Drop a closed document's snapshot.
    pub fn remove(&mut self, uri: &str) -> bool {
        self.documents.remove(uri).is_some()
    }

    pub fn version(&self, uri: &str) -> Option<i64> {
        self.documents.get(uri).map(|document| document.version)
    }

    pub fn text(&self, uri: &str) -> Option<&str> {
        self.documents.get(uri).map(|document| document.text.as_str())
    }
}

impl DocumentSnapshots for SnapshotMap {
    fn synced_document(&self, uri: &str) -> Option<SyncedDocument<'_>> {
        self.documents.get(uri).map(|document| SyncedDocument {
            version: document.version,
            text: &document.text,
        })
    }
}
