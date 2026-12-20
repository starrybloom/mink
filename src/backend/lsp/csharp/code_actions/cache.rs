//! Per-document cache of caret code action results. Results are keyed by
//! `(path, version, position)`; a caret move or version change discards the
//! stale entry instead of returning it.

use std::collections::HashMap;
use std::path::Path;

use super::types::{CodeActionKey, CodeActionList};
use crate::csharp::requests::Position;

#[derive(Debug, Clone, Default)]
pub struct CodeActionCache {
    entries: HashMap<std::path::PathBuf, CodeActionList>,
}

impl CodeActionCache {
    pub fn new() -> Self {
        Self::default()
    }

    /// Store the latest result for its document, replacing any older entry.
    pub fn store(&mut self, list: CodeActionList) {
        self.entries.insert(list.key.path.clone(), list);
    }

    /// Return the result only when the stored key matches exactly.
    pub fn get(&self, key: &CodeActionKey) -> Option<&CodeActionList> {
        self.entries
            .get(&key.path)
            .filter(|list| list.key == *key)
    }

    pub fn get_at(
        &self,
        path: &Path,
        version: i64,
        position: Position,
    ) -> Option<&CodeActionList> {
        let key = CodeActionKey::new(path, version, position);
        self.get(&key)
    }

    /// Take the result for `key`, discarding a stale entry for the same
    /// document. A moved caret or changed version yields `None`.
    pub fn take(&mut self, key: &CodeActionKey) -> Option<CodeActionList> {
        match self.entries.get(&key.path) {
            Some(list) if list.key == *key => self.entries.remove(&key.path),
            Some(_) => {
                self.entries.remove(&key.path);
                None
            }
            None => None,
        }
    }

    /// Drop a document's cached result (for example when its buffer closes).
    pub fn invalidate(&mut self, path: &Path) -> bool {
        self.entries.remove(path).is_some()
    }

    /// Drop a document's cached result when it belongs to a different version.
    pub fn invalidate_version(&mut self, path: &Path, version: i64) -> bool {
        match self.entries.get(path) {
            Some(list) if list.key.version != version => {
                self.entries.remove(path);
                true
            }
            _ => false,
        }
    }

    pub fn clear(&mut self) {
        self.entries.clear();
    }
}
