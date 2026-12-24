//! In-process Rust language backends for HTML and CSS/SCSS/Less (#816).
//!
//! Both backends implement [`LanguageBackend`] with zero subprocesses and zero
//! Node.js dependency, reusing the shared snapshot validation, peek preview,
//! and paged reference-search machinery from [`crate::csharp`].

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::csharp::completion::{CompletionItem, CompletionReason, CompletionResult, TextEdit};
use crate::csharp::edits::{
    DocumentSnapshots, EditProposal, RawDocumentEdit, SyncedDocument, build_proposal,
};
use crate::csharp::listener::{LanguageDiagnostic, LanguageListener, STATE_READY};
use crate::csharp::navigation::{
    NavigationOperation, NavigationResult, NavigationStatus, NavigationTarget, PeekPreview,
    PeekResult, ReferenceQuery, ReferenceSearchCache, ReferenceSearchPage,
    ReferenceSearchValidation, SourceCache, build_page, evaluate_staleness,
    inactive_page, not_found_message, origin_from, prepare_reference_search, validation_from,
};
use crate::csharp::requests::{Position, Range, file_uri, uri_path};
use crate::csharp::service::{HoverResult, LspError, QuickAction, ReviewChange};
use crate::csharp::signature::SignatureHelp;
use crate::css::{CssDialect, CssLanguageService};
use crate::html::HtmlLanguageService;

use super::backend::LanguageBackend;
use super::stdio::STATE_CLOSED;

const DEFAULT_TAB_SIZE: u32 = 4;
const DEFAULT_INSERT_SPACES: bool = true;

#[derive(Clone)]
struct InProcessSnapshot {
    text: Arc<String>,
    version: i64,
}

struct InProcessSnapshotView {
    documents: HashMap<PathBuf, InProcessSnapshot>,
}

impl DocumentSnapshots for InProcessSnapshotView {
    fn synced_document(&self, uri: &str) -> Option<SyncedDocument<'_>> {
        self.documents
            .get(&uri_path(uri)?)
            .map(|document| SyncedDocument {
                version: document.version,
                text: document.text.as_str(),
            })
    }
}

fn lock_map<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn review_changes_from(proposal: EditProposal) -> Vec<ReviewChange> {
    proposal
        .documents
        .into_iter()
        .map(|document| ReviewChange {
            uri: document.uri,
            version: document.version,
            before: document.before,
            after: document.after,
        })
        .collect()
}

fn build_review_changes(
    snapshots: &InProcessSnapshotView,
    raw: &[RawDocumentEdit],
) -> Result<Vec<ReviewChange>, LspError> {
    if raw.iter().all(|entry| entry.edits.is_empty()) {
        return Ok(Vec::new());
    }
    let proposal = build_proposal(raw, snapshots).map_err(|error| LspError::RequestFailed {
        message: error.to_string(),
    })?;
    Ok(review_changes_from(proposal))
}

fn unsupported_navigation(
    operation: NavigationOperation,
    language_name: &str,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
) -> NavigationResult {
    NavigationResult {
        operation,
        status: NavigationStatus::Unsupported,
        message: format!("{language_name} does not support this navigation operation"),
        origin: origin_from(path, text, version, position),
        targets: Vec::new(),
        truncated: false,
    }
}

fn single_target_navigation(
    documents: &HashMap<PathBuf, InProcessSnapshot>,
    workspace_root: &Path,
    origin_path: &Path,
    origin_text: &str,
    origin_version: i64,
    position: Position,
    target_path: &Path,
    target_range: Range,
) -> NavigationResult {
    let origin = origin_from(origin_path, origin_text, origin_version, position);
    let open = |path: &Path| {
        documents
            .get(path)
            .map(|snapshot| (Arc::clone(&snapshot.text), snapshot.version))
    };
    let mut cache = SourceCache::new(&open);
    let preview = cache.preview_at(target_path, target_range.start.line);
    let containing_type = cache.containing_type_at(
        target_path,
        target_range.start.line,
        target_range.end.character,
    );
    let (project, project_path) = cache.project_for(target_path, Some(workspace_root));
    let document_version = documents.get(target_path).map_or(0, |doc| doc.version);
    let is_open = documents.contains_key(target_path);
    let uri = file_uri(target_path);
    let target = NavigationTarget {
        id: format!(
            "{uri}:{}:{}-{}:{}",
            target_range.start.line,
            target_range.start.character,
            target_range.end.line,
            target_range.end.character
        ),
        uri,
        path: target_path.to_string_lossy().into_owned(),
        range: target_range,
        selection_range: target_range,
        origin_selection_range: Some(origin.range),
        preview,
        containing_type,
        project,
        project_path,
        document_version,
        is_open,
    };
    NavigationResult {
        operation: NavigationOperation::Definition,
        status: NavigationStatus::Found,
        message: String::new(),
        origin,
        targets: vec![target],
        truncated: false,
    }
}

fn peek_from_navigation(
    documents: &HashMap<PathBuf, InProcessSnapshot>,
    navigation: NavigationResult,
    context_lines: u32,
) -> PeekResult {
    let open = |path: &Path| {
        documents
            .get(path)
            .map(|snapshot| (Arc::clone(&snapshot.text), snapshot.version))
    };
    let mut cache = SourceCache::new(&open);
    let previews: Vec<PeekPreview> = navigation
        .targets
        .iter()
        .map(|target| cache.peek_preview(target, context_lines))
        .collect();
    let truncated = navigation.truncated || previews.iter().any(|preview| preview.truncated);
    PeekResult {
        navigation,
        previews,
        truncated,
    }
}

fn start_cached_reference_search(
    documents: &HashMap<PathBuf, InProcessSnapshot>,
    searches: &mut ReferenceSearchCache,
    origin_path: &Path,
    origin_text: &str,
    origin_version: i64,
    position: Position,
    include_declaration: bool,
    page_size: u32,
    scope: &str,
    locations: Vec<(PathBuf, Range)>,
) -> ReferenceSearchPage {
    let origin = origin_from(origin_path, origin_text, origin_version, position);
    let query = ReferenceQuery {
        path: origin_path.to_string_lossy().into_owned(),
        document_version: origin_version,
        position,
        symbol: origin.name,
        range: origin.range,
        include_declaration,
        scope: scope.to_string(),
    };
    let payload = Value::Array(
        locations
            .into_iter()
            .map(|(path, range)| {
                json!({
                    "uri": file_uri(&path),
                    "range": range,
                })
            })
            .collect(),
    );
    let open = |path: &Path| {
        documents
            .get(path)
            .map(|snapshot| (Arc::clone(&snapshot.text), snapshot.version))
    };
    let mut cache = SourceCache::new(&open);
    let stored = prepare_reference_search(&payload, query, &mut cache);
    let snapshot = stored.page_snapshot(0, page_size);
    let states: HashMap<String, (i64, bool)> = snapshot
        .documents
        .iter()
        .map(|doc| {
            (
                doc.document_id.clone(),
                evaluate_staleness(doc, open(&doc.path)),
            )
        })
        .collect();
    let search_id = searches.insert(stored);
    build_page(&search_id, snapshot, &states)
}

fn next_cached_reference_page(
    documents: &HashMap<PathBuf, InProcessSnapshot>,
    searches: &ReferenceSearchCache,
    search_id: &str,
    offset: u32,
    page_size: u32,
) -> ReferenceSearchPage {
    let Some(stored) = searches.get(search_id) else {
        return inactive_page(search_id);
    };
    let snapshot = stored.page_snapshot(offset, page_size);
    let states: HashMap<String, (i64, bool)> = snapshot
        .documents
        .iter()
        .map(|doc| {
            (
                doc.document_id.clone(),
                evaluate_staleness(doc, documents.get(&doc.path).map(|d| (Arc::clone(&d.text), d.version))),
            )
        })
        .collect();
    build_page(search_id, snapshot, &states)
}

fn validate_cached_reference_search(
    documents: &HashMap<PathBuf, InProcessSnapshot>,
    searches: &ReferenceSearchCache,
    search_id: &str,
) -> Result<ReferenceSearchValidation, LspError> {
    let Some((_cancelled, stored_documents)) = searches.documents(search_id) else {
        return Err(LspError::RequestFailed {
            message: format!("Reference search '{search_id}' is no longer active"),
        });
    };
    Ok(validation_from(search_id, &stored_documents, |path| {
        documents
            .get(path)
            .map(|doc| (Arc::clone(&doc.text), doc.version))
    }))
}

fn single_document_review(
    path: &Path,
    text: &str,
    version: i64,
    edits: Vec<TextEdit>,
) -> Result<Vec<ReviewChange>, LspError> {
    if edits.is_empty() {
        return Ok(Vec::new());
    }
    let mut documents = HashMap::new();
    documents.insert(
        path.to_path_buf(),
        InProcessSnapshot {
            text: Arc::new(text.to_string()),
            version,
        },
    );
    let view = InProcessSnapshotView { documents };
    let raw = [RawDocumentEdit::new(file_uri(path), Some(version), edits)];
    build_review_changes(&view, &raw)
}

// MARK: - HTML in-process backend

/// Pure-Rust in-process backend backed by [`HtmlLanguageService`].
pub struct InProcessHtmlBackend {
    service: HtmlLanguageService,
    workspace_root: PathBuf,
    listener: Arc<dyn LanguageListener>,
    documents: Mutex<HashMap<PathBuf, InProcessSnapshot>>,
    searches: Mutex<ReferenceSearchCache>,
    closed: AtomicBool,
}

impl InProcessHtmlBackend {
    pub fn open(workspace_root: PathBuf, listener: Arc<dyn LanguageListener>) -> Arc<Self> {
        listener.status(STATE_READY.to_string(), String::new(), 0, 0);
        Arc::new(Self {
            service: HtmlLanguageService::new(),
            workspace_root,
            listener,
            documents: Mutex::new(HashMap::new()),
            searches: Mutex::new(ReferenceSearchCache::new()),
            closed: AtomicBool::new(false),
        })
    }
}

impl LanguageBackend for InProcessHtmlBackend {
    fn language_id(&self) -> &str {
        "html"
    }

    fn sync_document(&self, path: &Path, text: &str, version: i64) -> Result<(), LspError> {
        let path_str = path.to_string_lossy().into_owned();
        {
            let mut documents = lock_map(&self.documents);
            documents.insert(
                path.to_path_buf(),
                InProcessSnapshot {
                    text: Arc::new(text.to_string()),
                    version,
                },
            );
        }
        let diagnostics = self.service.diagnostics(&path_str, text);
        self.listener.diagnostics(path_str, version, diagnostics);
        Ok(())
    }

    fn close_document(&self, path: &Path) -> Result<(), LspError> {
        let path_str = path.to_string_lossy().into_owned();
        lock_map(&self.documents).remove(path);
        self.listener.diagnostics(path_str, 0, Vec::new());
        Ok(())
    }

    fn completion(
        &self,
        path: &Path,
        text: &str,
        _version: i64,
        position: Position,
        _reason: CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        Ok(self
            .service
            .completion(&path.to_string_lossy(), text, position))
    }

    fn resolve_completion(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _data: &str,
    ) -> Result<CompletionItem, LspError> {
        Err(LspError::RequestFailed {
            message: "HTML completions do not require resolve".to_string(),
        })
    }

    fn signature_help(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<Option<SignatureHelp>, LspError> {
        Ok(None)
    }

    fn hover(
        &self,
        path: &Path,
        text: &str,
        _version: i64,
        position: Position,
    ) -> Result<HoverResult, LspError> {
        Ok(self.service.hover(&path.to_string_lossy(), text, position))
    }

    fn find_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        let path_str = path.to_string_lossy();
        let Some(range) = self.service.find_definition(&path_str, text, position) else {
            let origin = origin_from(path, text, version, position);
            return Ok(NavigationResult {
                operation: NavigationOperation::Definition,
                status: NavigationStatus::NotFound,
                message: not_found_message(NavigationOperation::Definition, &origin.name, position),
                origin,
                targets: Vec::new(),
                truncated: false,
            });
        };
        let documents = lock_map(&self.documents);
        Ok(single_target_navigation(
            &documents,
            &self.workspace_root,
            path,
            text,
            version,
            position,
            path,
            range,
        ))
    }

    fn find_implementations(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        Ok(unsupported_navigation(
            NavigationOperation::Implementation,
            "HTML",
            path,
            text,
            version,
            position,
        ))
    }

    fn find_type_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        Ok(unsupported_navigation(
            NavigationOperation::TypeDefinition,
            "HTML",
            path,
            text,
            version,
            position,
        ))
    }

    fn peek_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        let navigation = self.find_definition(path, text, version, position)?;
        let documents = lock_map(&self.documents);
        Ok(peek_from_navigation(&documents, navigation, context_lines))
    }

    fn start_reference_search(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        let locations: Vec<(PathBuf, Range)> = self
            .service
            .document_highlights(&path.to_string_lossy(), text, position)
            .into_iter()
            .map(|range| (path.to_path_buf(), range))
            .collect();
        let documents = lock_map(&self.documents);
        let mut searches = lock_map(&self.searches);
        Ok(start_cached_reference_search(
            &documents,
            &mut searches,
            path,
            text,
            version,
            position,
            include_declaration,
            page_size,
            "document",
            locations,
        ))
    }

    fn next_reference_page(
        &self,
        search_id: &str,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        let documents = lock_map(&self.documents);
        let searches = lock_map(&self.searches);
        Ok(next_cached_reference_page(
            &documents, &searches, search_id, offset, page_size,
        ))
    }

    fn cancel_reference_search(&self, search_id: &str) -> bool {
        lock_map(&self.searches).cancel(search_id)
    }

    fn validate_reference_search(
        &self,
        search_id: &str,
    ) -> Result<ReferenceSearchValidation, LspError> {
        let documents = lock_map(&self.documents);
        let searches = lock_map(&self.searches);
        validate_cached_reference_search(&documents, &searches, search_id)
    }

    fn quick_actions(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
        _diagnostics: &[LanguageDiagnostic],
    ) -> Result<Vec<QuickAction>, LspError> {
        Ok(Vec::new())
    }

    fn review_action(&self, _path: &Path, _payload: &str) -> Result<Vec<ReviewChange>, LspError> {
        Ok(Vec::new())
    }

    fn rename_placeholder(
        &self,
        path: &Path,
        text: &str,
        _version: i64,
        position: Position,
    ) -> Result<String, LspError> {
        self.service
            .prepare_rename(&path.to_string_lossy(), text, position)
            .map(|prepare| prepare.placeholder)
            .ok_or_else(|| LspError::RequestFailed {
                message: "No renameable HTML tag at the caret".to_string(),
            })
    }

    fn review_rename(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        new_name: &str,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let edits = self
            .service
            .rename(&path.to_string_lossy(), text, position, new_name);
        single_document_review(path, text, version, edits)
    }

    fn review_format(
        &self,
        path: &Path,
        text: &str,
        version: i64,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let edits = self.service.format_document(
            &path.to_string_lossy(),
            text,
            DEFAULT_TAB_SIZE,
            DEFAULT_INSERT_SPACES,
        );
        single_document_review(path, text, version, edits)
    }

    fn review_format_selection(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let edits = self.service.format_range(
            &path.to_string_lossy(),
            text,
            range,
            DEFAULT_TAB_SIZE,
            DEFAULT_INSERT_SPACES,
        );
        single_document_review(path, text, version, edits)
    }

    fn shutdown(&self) {
        if !self.closed.swap(true, Ordering::AcqRel) {
            self.listener.status(STATE_CLOSED.to_string(), String::new(), 0, 0);
        }
    }
}

impl Drop for InProcessHtmlBackend {
    fn drop(&mut self) {
        self.shutdown();
    }
}

// MARK: - CSS/SCSS/Less in-process backend

#[derive(Debug, Serialize, Deserialize)]
struct CssActionEnvelope {
    version: i64,
    range: Range,
    payload: String,
}

/// Pure-Rust in-process backend backed by Biome CSS crates and MDN metadata.
pub struct InProcessCssBackend {
    language: String,
    service: CssLanguageService,
    workspace_root: PathBuf,
    listener: Arc<dyn LanguageListener>,
    documents: Mutex<HashMap<PathBuf, InProcessSnapshot>>,
    searches: Mutex<ReferenceSearchCache>,
    closed: AtomicBool,
}

impl InProcessCssBackend {
    pub fn open(
        language: &str,
        workspace_root: PathBuf,
        listener: Arc<dyn LanguageListener>,
    ) -> Arc<Self> {
        let normalized = match language.trim().to_ascii_lowercase().as_str() {
            "scss" | "sass" => "scss",
            "less" => "less",
            _ => "css",
        }
        .to_string();
        listener.status(STATE_READY.to_string(), String::new(), 0, 0);
        Arc::new(Self {
            language: normalized,
            service: CssLanguageService::new(),
            workspace_root,
            listener,
            documents: Mutex::new(HashMap::new()),
            searches: Mutex::new(ReferenceSearchCache::new()),
            closed: AtomicBool::new(false),
        })
    }

    fn dialect_for(&self, path: &Path) -> CssDialect {
        let ext = path
            .extension()
            .and_then(|value| value.to_str())
            .map(|value| value.to_ascii_lowercase());
        match ext.as_deref() {
            Some("scss") | Some("sass") => CssDialect::Scss,
            Some("less") => CssDialect::Less,
            Some("css") => CssDialect::Css,
            _ => CssDialect::from_language_or_path(&self.language, &path.to_string_lossy()),
        }
    }

    fn synced_pairs(&self) -> (HashMap<PathBuf, InProcessSnapshot>, Vec<(String, String)>) {
        let snapshot = lock_map(&self.documents).clone();
        let pairs = snapshot
            .iter()
            .map(|(path, doc)| (path.to_string_lossy().into_owned(), doc.text.as_ref().clone()))
            .collect();
        (snapshot, pairs)
    }

    fn custom_property_at(text: &str, position: Position) -> Option<String> {
        let lines = crate::csharp::edits::LineIndex::new(text);
        let offset = lines.resolve(position).ok()?;
        let is_ident = |byte: u8| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_';
        let bytes = text.as_bytes();
        let mut start = offset.min(bytes.len());
        let mut end = start;
        while start > 0 && is_ident(bytes[start - 1]) {
            start -= 1;
        }
        while end < bytes.len() && is_ident(bytes[end]) {
            end += 1;
        }
        let token = text.get(start..end)?;
        if token.len() > 2 && token.starts_with("--") {
            Some(token.to_string())
        } else {
            None
        }
    }
}

impl LanguageBackend for InProcessCssBackend {
    fn language_id(&self) -> &str {
        &self.language
    }

    fn sync_document(&self, path: &Path, text: &str, version: i64) -> Result<(), LspError> {
        let path_str = path.to_string_lossy().into_owned();
        let dialect = self.dialect_for(path);
        {
            let mut documents = lock_map(&self.documents);
            documents.insert(
                path.to_path_buf(),
                InProcessSnapshot {
                    text: Arc::new(text.to_string()),
                    version,
                },
            );
        }
        let diagnostics = self.service.diagnostics(&path_str, text, dialect);
        self.listener.diagnostics(path_str, version, diagnostics);
        Ok(())
    }

    fn close_document(&self, path: &Path) -> Result<(), LspError> {
        let path_str = path.to_string_lossy().into_owned();
        lock_map(&self.documents).remove(path);
        self.listener.diagnostics(path_str, 0, Vec::new());
        Ok(())
    }

    fn completion(
        &self,
        path: &Path,
        text: &str,
        _version: i64,
        position: Position,
        _reason: CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        let dialect = self.dialect_for(path);
        let others: Vec<Arc<String>> = lock_map(&self.documents)
            .iter()
            .filter(|(doc_path, _)| doc_path.as_path() != path)
            .map(|(_, doc)| Arc::clone(&doc.text))
            .collect();
        let refs: Vec<&str> = others.iter().map(|value| value.as_str()).collect();
        Ok(self
            .service
            .completion(&path.to_string_lossy(), text, position, dialect, &refs))
    }

    fn resolve_completion(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _data: &str,
    ) -> Result<CompletionItem, LspError> {
        Err(LspError::RequestFailed {
            message: "CSS completions do not require resolve".to_string(),
        })
    }

    fn signature_help(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<Option<SignatureHelp>, LspError> {
        Ok(None)
    }

    fn hover(
        &self,
        path: &Path,
        text: &str,
        _version: i64,
        position: Position,
    ) -> Result<HoverResult, LspError> {
        let dialect = self.dialect_for(path);
        Ok(self
            .service
            .hover(&path.to_string_lossy(), text, position, dialect))
    }

    fn find_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        let path_str = path.to_string_lossy();
        let (documents, pairs) = self.synced_pairs();
        let Some((target_path, target_range)) =
            self.service
                .find_custom_property_definition(&pairs, &path_str, text, position)
        else {
            let origin = origin_from(path, text, version, position);
            return Ok(NavigationResult {
                operation: NavigationOperation::Definition,
                status: NavigationStatus::NotFound,
                message: not_found_message(NavigationOperation::Definition, &origin.name, position),
                origin,
                targets: Vec::new(),
                truncated: false,
            });
        };
        Ok(single_target_navigation(
            &documents,
            &self.workspace_root,
            path,
            text,
            version,
            position,
            Path::new(&target_path),
            target_range,
        ))
    }

    fn find_implementations(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        Ok(unsupported_navigation(
            NavigationOperation::Implementation,
            "CSS",
            path,
            text,
            version,
            position,
        ))
    }

    fn find_type_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        Ok(unsupported_navigation(
            NavigationOperation::TypeDefinition,
            "CSS",
            path,
            text,
            version,
            position,
        ))
    }

    fn peek_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        let navigation = self.find_definition(path, text, version, position)?;
        let documents = lock_map(&self.documents);
        Ok(peek_from_navigation(&documents, navigation, context_lines))
    }

    fn start_reference_search(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        let (documents, pairs) = self.synced_pairs();
        let path_str = path.to_string_lossy();
        let mut locations: Vec<(PathBuf, Range)> = Vec::new();
        if include_declaration
            && let Some((def_path, def_range)) =
                self.service
                    .find_custom_property_definition(&pairs, &path_str, text, position)
        {
            locations.push((PathBuf::from(def_path), def_range));
        }
        locations.extend(
            self.service
                .find_custom_property_references(&pairs, &path_str, text, position)
                .into_iter()
                .map(|(target_path, range)| (PathBuf::from(target_path), range)),
        );
        let mut searches = lock_map(&self.searches);
        Ok(start_cached_reference_search(
            &documents,
            &mut searches,
            path,
            text,
            version,
            position,
            include_declaration,
            page_size,
            "workspace",
            locations,
        ))
    }

    fn next_reference_page(
        &self,
        search_id: &str,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        let documents = lock_map(&self.documents);
        let searches = lock_map(&self.searches);
        Ok(next_cached_reference_page(
            &documents, &searches, search_id, offset, page_size,
        ))
    }

    fn cancel_reference_search(&self, search_id: &str) -> bool {
        lock_map(&self.searches).cancel(search_id)
    }

    fn validate_reference_search(
        &self,
        search_id: &str,
    ) -> Result<ReferenceSearchValidation, LspError> {
        let documents = lock_map(&self.documents);
        let searches = lock_map(&self.searches);
        validate_cached_reference_search(&documents, &searches, search_id)
    }

    fn quick_actions(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        _diagnostics: &[LanguageDiagnostic],
    ) -> Result<Vec<QuickAction>, LspError> {
        let dialect = self.dialect_for(path);
        let range = Range::new(position, position);
        let actions = self
            .service
            .code_actions(&path.to_string_lossy(), text, range, dialect);
        let mut wrapped = Vec::with_capacity(actions.len());
        for action in actions {
            let envelope = CssActionEnvelope {
                version,
                range,
                payload: action.payload,
            };
            let payload = serde_json::to_string(&envelope).map_err(|error| {
                LspError::RequestFailed {
                    message: format!("Failed to encode CSS action payload: {error}"),
                }
            })?;
            wrapped.push(QuickAction {
                title: action.title,
                description: action.description,
                payload,
            });
        }
        Ok(wrapped)
    }

    fn review_action(&self, path: &Path, payload: &str) -> Result<Vec<ReviewChange>, LspError> {
        let envelope: CssActionEnvelope =
            serde_json::from_str(payload).map_err(|error| LspError::RequestFailed {
                message: format!("Invalid CSS code action payload: {error}"),
            })?;
        let snapshot = lock_map(&self.documents)
            .get(path)
            .cloned()
            .ok_or_else(|| LspError::InvalidDocument {
                message: format!("Document is not open in CSS service: {}", path.display()),
            })?;
        if snapshot.version != envelope.version {
            return Err(LspError::RequestFailed {
                message: "The document changed since quick actions were loaded".to_string(),
            });
        }
        let dialect = self.dialect_for(path);
        let edits = self.service.resolve_code_action_edits(
            &path.to_string_lossy(),
            &snapshot.text,
            envelope.range,
            dialect,
            &envelope.payload,
        );
        single_document_review(path, &snapshot.text, snapshot.version, edits)
    }

    fn rename_placeholder(
        &self,
        _path: &Path,
        text: &str,
        _version: i64,
        position: Position,
    ) -> Result<String, LspError> {
        Self::custom_property_at(text, position).ok_or_else(|| LspError::RequestFailed {
            message: "No renameable CSS custom property at the caret".to_string(),
        })
    }

    fn review_rename(
        &self,
        path: &Path,
        text: &str,
        _version: i64,
        position: Position,
        new_name: &str,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let (documents, pairs) = self.synced_pairs();
        let updates = self.service.rename_custom_property(
            &pairs,
            &path.to_string_lossy(),
            text,
            position,
            new_name,
        );
        if updates.is_empty() {
            return Ok(Vec::new());
        }
        let raw: Vec<RawDocumentEdit> = updates
            .into_iter()
            .filter_map(|(doc_path, edits)| {
                let path_buf = PathBuf::from(&doc_path);
                let version = documents.get(&path_buf)?.version;
                Some(RawDocumentEdit::new(file_uri(&path_buf), Some(version), edits))
            })
            .collect();
        let view = InProcessSnapshotView { documents };
        build_review_changes(&view, &raw)
    }

    fn review_format(
        &self,
        path: &Path,
        text: &str,
        version: i64,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let dialect = self.dialect_for(path);
        let edits = self.service.format_document(
            &path.to_string_lossy(),
            text,
            dialect,
            DEFAULT_TAB_SIZE,
            DEFAULT_INSERT_SPACES,
        );
        single_document_review(path, text, version, edits)
    }

    fn review_format_selection(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let dialect = self.dialect_for(path);
        let edits = self.service.format_range(
            &path.to_string_lossy(),
            text,
            range,
            dialect,
            DEFAULT_TAB_SIZE,
            DEFAULT_INSERT_SPACES,
        );
        single_document_review(path, text, version, edits)
    }

    fn shutdown(&self) {
        if !self.closed.swap(true, Ordering::AcqRel) {
            self.listener.status(STATE_CLOSED.to_string(), String::new(), 0, 0);
        }
    }
}

impl Drop for InProcessCssBackend {
    fn drop(&mut self) {
        self.shutdown();
    }
}
