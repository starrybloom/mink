//! Isolated per-provider companion diagnostics stores and lazy sessions.
//!
//! Each `(source, language)` pair owns its own diagnostics map, open document
//! registry and optional stdio session. Replacing, clearing, closing or
//! restarting one provider/document never touches another provider's state.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

use crate::ServerSpec;
use crate::server_spec;

use super::validate::{validate_json_or_jsonc, validate_yaml_basic};
use super::{
    CompanionDiagnostic, CompanionError, CompanionLspSession, companion_source_name,
    normalize_companion_language,
};

use super::session::DEFAULT_SESSION_TIMEOUT;

type StoreKey = (String, String);

#[derive(Debug, Clone)]
struct OpenDocumentState {
    text: String,
    version: i64,
}

#[derive(Default)]
struct SourceState {
    diagnostics: BTreeMap<String, Vec<CompanionDiagnostic>>,
    session: Option<CompanionLspSession>,
    open: BTreeMap<String, OpenDocumentState>,
}

/// Routes diagnostics from independent companion providers without letting one
/// provider clear or overwrite another's reports.
pub struct CompanionDiagnosticsRouter {
    path_dirs: Vec<PathBuf>,
    timeout: Duration,
    states: BTreeMap<StoreKey, SourceState>,
}

impl Default for CompanionDiagnosticsRouter {
    fn default() -> Self {
        Self::new()
    }
}

fn source_for(normalized: &str) -> String {
    companion_source_name(normalized).unwrap_or_else(|| "Local".to_owned())
}

impl CompanionDiagnosticsRouter {
    pub fn new() -> Self {
        let path_dirs = std::env::var_os("PATH")
            .map(|path| {
                std::env::split_paths(&path)
                    .filter(|dir| dir.is_absolute())
                    .collect()
            })
            .unwrap_or_default();
        Self::with_path_dirs(path_dirs, DEFAULT_SESSION_TIMEOUT)
    }

    /// Router with explicit `PATH` directories and session timeout, used by
    /// tests and callers with a deterministic tool environment.
    pub fn with_path_dirs(path_dirs: Vec<PathBuf>, timeout: Duration) -> Self {
        Self {
            path_dirs,
            timeout,
            states: BTreeMap::new(),
        }
    }

    /// Stores or replaces diagnostics for one document under an explicit
    /// `(source, language)` key. An empty list removes only that document.
    pub fn set_diagnostics(
        &mut self,
        source: &str,
        language: &str,
        path: &str,
        diagnostics: Vec<CompanionDiagnostic>,
    ) {
        let normalized = normalize_companion_language(language);
        let key = (source.to_owned(), normalized);
        if diagnostics.is_empty() {
            if let Some(state) = self.states.get_mut(&key) {
                state.diagnostics.remove(path);
            }
            return;
        }
        self.states
            .entry(key)
            .or_default()
            .diagnostics
            .insert(path.to_owned(), diagnostics);
    }

    /// Replaces diagnostics for one document using the language's derived
    /// source key.
    pub fn replace_diagnostics(
        &mut self,
        language: &str,
        path: &str,
        diagnostics: Vec<CompanionDiagnostic>,
    ) {
        let normalized = normalize_companion_language(language);
        let source = source_for(&normalized);
        self.set_diagnostics(&source, &normalized, path, diagnostics);
    }

    /// Removes diagnostics for one document only.
    pub fn clear_document(&mut self, source: &str, language: &str, path: &str) {
        let normalized = normalize_companion_language(language);
        let key = (source.to_owned(), normalized);
        if let Some(state) = self.states.get_mut(&key) {
            state.diagnostics.remove(path);
        }
    }

    pub fn diagnostics_for_document(
        &self,
        source: &str,
        language: &str,
        path: &str,
    ) -> Vec<CompanionDiagnostic> {
        let normalized = normalize_companion_language(language);
        let key = (source.to_owned(), normalized);
        self.states
            .get(&key)
            .and_then(|state| state.diagnostics.get(path))
            .cloned()
            .unwrap_or_default()
    }

    /// All diagnostics belonging to `source` (for example `TypeScript`),
    /// ordered by language then document path.
    pub fn diagnostics_for_source(&self, source: &str) -> Vec<CompanionDiagnostic> {
        let mut output = Vec::new();
        for ((state_source, _), state) in &self.states {
            if state_source == source {
                for diagnostics in state.diagnostics.values() {
                    output.extend(diagnostics.iter().cloned());
                }
            }
        }
        output
    }

    /// All diagnostics belonging to a language, ordered by source then path.
    pub fn diagnostics_for_language(&self, language: &str) -> Vec<CompanionDiagnostic> {
        let normalized = normalize_companion_language(language);
        let mut output = Vec::new();
        for ((_, state_language), state) in &self.states {
            if *state_language == normalized {
                for diagnostics in state.diagnostics.values() {
                    output.extend(diagnostics.iter().cloned());
                }
            }
        }
        output
    }

    pub fn all_diagnostics(&self) -> Vec<CompanionDiagnostic> {
        let mut output = Vec::new();
        for state in self.states.values() {
            for diagnostics in state.diagnostics.values() {
                output.extend(diagnostics.iter().cloned());
            }
        }
        output
    }

    /// Runs the zero-spawn local validator for JSON/JSONC/YAML and stores its
    /// diagnostics for this document only.
    pub fn validate_document(
        &mut self,
        language: &str,
        path: &str,
        text: &str,
    ) -> Vec<CompanionDiagnostic> {
        let normalized = normalize_companion_language(language);
        let diagnostics = match normalized.as_str() {
            "json" => validate_json_or_jsonc(text, false, path),
            "jsonc" => validate_json_or_jsonc(text, true, path),
            "yaml" => validate_yaml_basic(text, path),
            _ => return Vec::new(),
        };
        let source = source_for(&normalized);
        self.set_diagnostics(&source, &normalized, path, diagnostics.clone());
        diagnostics
    }

    fn ensure_session(&mut self, key: &StoreKey) -> Result<(), CompanionError> {
        if self
            .states
            .get(key)
            .map(|state| state.session.is_some())
            .unwrap_or(false)
        {
            return Ok(());
        }
        let spec: ServerSpec = server_spec(&key.1).ok_or_else(|| CompanionError::MissingSpec {
            language: key.1.clone(),
        })?;
        let session =
            CompanionLspSession::spawn_in(spec, &key.1, None, &self.path_dirs, self.timeout)?;
        self.states.entry(key.clone()).or_default().session = Some(session);
        Ok(())
    }

    /// Opens a document lazily, spawning only its own language's session.
    pub fn open_document(
        &mut self,
        language: &str,
        path: &str,
        text: &str,
    ) -> Result<(), CompanionError> {
        let normalized = normalize_companion_language(language);
        let key = (source_for(&normalized), normalized);
        self.ensure_session(&key)?;
        let state = self.states.get_mut(&key).expect("session state exists");
        let next_version = state
            .open
            .get(path)
            .map(|document| document.version + 1)
            .unwrap_or(1);
        let was_open = state.open.contains_key(path);
        let session = state.session.as_mut().expect("session was started");
        if was_open {
            session.change_document(path, next_version, text)?;
        } else {
            session.open_document(path, next_version, text)?;
        }
        state.open.insert(
            path.to_owned(),
            OpenDocumentState {
                text: text.to_owned(),
                version: next_version,
            },
        );
        Ok(())
    }

    /// Sends a full-text `didChange` (or opens the document if needed).
    pub fn change_document(
        &mut self,
        language: &str,
        path: &str,
        text: &str,
    ) -> Result<(), CompanionError> {
        let normalized = normalize_companion_language(language);
        let key = (source_for(&normalized), normalized);
        if !self
            .states
            .get(&key)
            .map(|state| state.open.contains_key(path))
            .unwrap_or(false)
        {
            return self.open_document(language, path, text);
        }
        self.ensure_session(&key)?;
        let state = self.states.get_mut(&key).expect("session state exists");
        let next_version = state
            .open
            .get(path)
            .map(|document| document.version + 1)
            .unwrap_or(1);
        let session = state.session.as_mut().expect("session was started");
        session.change_document(path, next_version, text)?;
        state.open.insert(
            path.to_owned(),
            OpenDocumentState {
                text: text.to_owned(),
                version: next_version,
            },
        );
        Ok(())
    }

    /// Closes one document, clearing only its diagnostics.
    pub fn close_document(&mut self, language: &str, path: &str) -> Result<(), CompanionError> {
        let normalized = normalize_companion_language(language);
        let key = (source_for(&normalized), normalized);
        let Some(state) = self.states.get_mut(&key) else {
            return Ok(());
        };
        state.open.remove(path);
        let result = match state.session.as_mut() {
            Some(session) => session.close_document(path),
            None => Ok(()),
        };
        state.diagnostics.remove(path);
        result
    }

    /// Restarts the provider session for one `(source, language)` key after
    /// clearing only that provider's diagnostics and reopening its documents.
    pub fn restart_provider(&mut self, language: &str) -> Result<(), CompanionError> {
        let normalized = normalize_companion_language(language);
        let key = (source_for(&normalized), normalized.clone());
        let path_dirs = self.path_dirs.clone();
        let timeout = self.timeout;
        let Some(state) = self.states.get_mut(&key) else {
            return Ok(());
        };
        state.diagnostics.clear();
        let Some(old_session) = state.session.take() else {
            return Ok(());
        };
        drop(old_session);
        let spec = server_spec(&normalized).ok_or_else(|| CompanionError::MissingSpec {
            language: normalized.clone(),
        })?;
        let mut session =
            CompanionLspSession::spawn_in(spec, &normalized, None, &path_dirs, timeout)?;
        let reopen: Vec<(String, i64, String)> = state
            .open
            .iter()
            .map(|(path, document)| (path.clone(), document.version + 1, document.text.clone()))
            .collect();
        for (path, version, text) in reopen {
            session.open_document(&path, version, &text)?;
            if let Some(document) = state.open.get_mut(&path) {
                document.version = version;
            }
        }
        state.session = Some(session);
        Ok(())
    }

    /// Pumps published diagnostics from the language's session into the
    /// isolated store. Returns how many reports were applied.
    pub fn pump_diagnostics(
        &mut self,
        language: &str,
        timeout: Duration,
    ) -> Result<usize, CompanionError> {
        let normalized = normalize_companion_language(language);
        let key = (source_for(&normalized), normalized);
        let Some(state) = self.states.get_mut(&key) else {
            return Ok(0);
        };
        let Some(session) = state.session.as_mut() else {
            return Ok(0);
        };
        let mut published = Vec::new();
        if let Some(first) = session.next_diagnostics(timeout) {
            published.push(first);
        }
        published.extend(session.drain_diagnostics());
        if published.is_empty() {
            return Ok(0);
        }
        let count = published.len();
        for report in published {
            let path = report.path.clone().unwrap_or_else(|| report.uri.clone());
            if report.diagnostics.is_empty() {
                state.diagnostics.remove(&path);
            } else {
                state.diagnostics.insert(path, report.diagnostics);
            }
        }
        Ok(count)
    }

    pub fn has_session(&self, source: &str, language: &str) -> bool {
        let normalized = normalize_companion_language(language);
        let key = (source.to_owned(), normalized);
        self.states
            .get(&key)
            .map(|state| state.session.is_some())
            .unwrap_or(false)
    }

    pub fn session_pid(&self, source: &str, language: &str) -> Option<u32> {
        let normalized = normalize_companion_language(language);
        let key = (source.to_owned(), normalized);
        self.states
            .get(&key)
            .and_then(|state| state.session.as_ref())
            .map(CompanionLspSession::pid)
    }
}
