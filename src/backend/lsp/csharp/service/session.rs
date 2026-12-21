//! Owned C# language service session exposed to Swift through UniFFI.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use super::error::LspError;
use super::types::{HoverResult, QuickAction, ReviewChange};
use crate::csharp::capabilities::DEFAULT_REQUEST_TIMEOUT;
use crate::csharp::capabilities::LSP_METHOD_SIGNATURE_HELP;
use crate::csharp::code_actions::{
    CodeActionCache, CodeActionError, CodeActionKey, CodeActionList, diagnostics_fingerprint,
    classify_resolved_action, request_code_actions, request_resolved_code_action,
};
use crate::csharp::completion::{CompletionResult, request_completion};
use crate::csharp::edits::{DocumentProposal, DocumentSnapshots, EditProposal, LineIndex, ProposalError, RawDocumentEdit, SyncedDocument, build_proposal, parse_workspace_edit};
use crate::csharp::formatting::{FormatError, FormatResult, format_shared_snapshot, DEFAULT_FORMAT_TIMEOUT};
use crate::csharp::hover::hover_params;
use crate::csharp::hover::request_hover;
use crate::csharp::listener::{LanguageDiagnostic, LanguageEvents, LanguageListener};
use crate::csharp::process::{RoslynHandle, RoslynOptions};
use crate::csharp::rename::{
    PrepareRename, RenameError, request_prepare_rename, request_rename, validate_new_name,
};
use crate::csharp::requests::{
    Diagnostic, Position, Range, TypedRequest, file_uri, uri_path,
};
use crate::csharp::session::is_csharp_path;
use crate::csharp::signature::{SignatureHelp, parse_signature_help};
use serde_json::Value;

/// Decide the version to send for an incoming buffer update. Returns `None`
/// when the update must be ignored: stale versions (older than the tracked
/// version), same-version repeats (including different text at the same
/// version), and non-positive first versions normalized to 1.
// exposed for integration tests
pub fn accepted_sync_version(current: Option<i64>, version: i64) -> Option<i64> {
    match current {
        Some(current) if version <= current => None,
        Some(_) => Some(version),
        None => Some(version.max(1)),
    }
}

/// Drive an immediately-ready language future from a synchronous UniFFI
/// wrapper. The milestone 14 operations perform their file/worker I/O inline,
/// so this only parks if a future genuinely pends.
fn block_on<F: std::future::Future>(future: F) -> F::Output {
    use std::task::{Context, Poll, Wake, Waker};
    struct ThreadWaker(std::thread::Thread);
    impl Wake for ThreadWaker {
        fn wake(self: Arc<Self>) {
            self.0.unpark();
        }
    }
    let mut future = std::pin::pin!(future);
    let waker = Waker::from(Arc::new(ThreadWaker(std::thread::current())));
    let mut context = Context::from_waker(&waker);
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
        std::thread::park();
    }
}

fn review_changes(proposal: EditProposal) -> Vec<ReviewChange> {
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

#[derive(Clone)]
struct DocumentSnapshot {
    /// Shared with in-flight snapshots so requesting a completion does not copy
    /// the whole buffer again before the request itself takes ownership.
    text: Arc<String>,
    version: i64,
}

/// One Roslyn workspace session. Document buffers are tracked here so
/// completion and hover requests send the latest synced text and version.
#[derive(uniffi::Object)]
pub struct CSharpSession {
    handle: Arc<RoslynHandle>,
    workspace_root: PathBuf,
    documents: Mutex<HashMap<PathBuf, DocumentSnapshot>>,
    /// Latest caret code action result per document, keyed by
    /// (path, version, position, diagnostics fingerprint).
    code_action_cache: Mutex<CodeActionCache>,
    reference_searches: Mutex<crate::csharp::navigation::ReferenceSearchCache>,
    timeout: Duration,
}

impl CSharpSession {
    fn lock_documents(&self) -> MutexGuard<'_, HashMap<PathBuf, DocumentSnapshot>> {
        self.documents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn lock_code_action_cache(&self) -> MutexGuard<'_, CodeActionCache> {
        self.code_action_cache
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub(crate) fn lock_reference_searches(
        &self,
    ) -> MutexGuard<'_, crate::csharp::navigation::ReferenceSearchCache> {
        self.reference_searches
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub(crate) fn roslyn_handle(&self) -> &Arc<RoslynHandle> {
        &self.handle
    }

    pub(crate) fn request_timeout(&self) -> Duration {
        self.timeout
    }

    pub(crate) fn workspace_root_path(&self) -> &std::path::Path {
        &self.workspace_root
    }

    /// Current synced buffer text and version for previews without holding the
    /// document lock across any I/O.
    pub(crate) fn open_document_text(
        &self,
        path: &std::path::Path,
    ) -> Option<(Arc<String>, i64)> {
        let documents = self.lock_documents();
        documents
            .get(path)
            .map(|document| (Arc::clone(&document.text), document.version))
    }

    // exposed to sibling modules for the milestone 14 request entry points
    pub(crate) fn snapshot(&self, path: &str) -> Result<(PathBuf, Arc<String>, i64), LspError> {
        let path = PathBuf::from(path);
        let documents = self.lock_documents();
        let document = documents
            .get(&path)
            .ok_or_else(|| LspError::InvalidDocument {
                message: format!(
                    "Document is not open in the C# language service: {}",
                    path.display()
                ),
            })?;
        Ok((path, Arc::clone(&document.text), document.version))
    }

    fn request_failed(message: String) -> LspError {
        LspError::RequestFailed { message }
    }
}

#[uniffi::export]
impl CSharpSession {
    /// Start a Roslyn session rooted at `workspace_root`. `roslyn_dir` is the
    /// optional directory where Roslyn is bundled inside the app; when present
    /// it is searched before any user-local install. Commands queue while
    /// Roslyn initializes.
    #[uniffi::constructor]
    pub fn open(workspace_root: String, roslyn_dir: Option<String>) -> Result<Arc<Self>, LspError> {
        let options = roslyn_dir.filter(|dir| !dir.trim().is_empty()).map_or_else(
            || RoslynOptions::new(&workspace_root),
            |dir| RoslynOptions::new(&workspace_root).with_roslyn_dir(dir),
        );
        let handle = RoslynHandle::start(options).map_err(|error| LspError::Unavailable {
            message: format!("Could not start Roslyn language server: {error}"),
        })?;
        Ok(Arc::new(Self {
            handle: Arc::new(handle),
            workspace_root: workspace_root.into(),
            documents: Mutex::new(HashMap::new()),
            code_action_cache: Mutex::new(CodeActionCache::new()),
            reference_searches: Mutex::new(
                crate::csharp::navigation::ReferenceSearchCache::new(),
            ),
            timeout: DEFAULT_REQUEST_TIMEOUT,
        }))
    }

    /// Start a Roslyn session for the chosen project or solution and deliver
    /// live lifecycle and diagnostics events to `listener`.
    ///
    /// `project` is an optional `.csproj`, `.sln` or `.slnx` path (absolute,
    /// or relative to `workspace_root`). `None` lets Roslyn auto-load the
    /// workspace. A missing or unsupported selection, or a Roslyn project
    /// load error, is reported as a `loadFailed` status rather than thrown, so
    /// the caller can keep local edits and retry by opening a fresh session.
    #[uniffi::constructor]
    pub fn open_project(
        workspace_root: String,
        roslyn_dir: Option<String>,
        project: Option<String>,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        let mut options = RoslynOptions::new(&workspace_root);
        if let Some(dir) = roslyn_dir.filter(|dir| !dir.trim().is_empty()) {
            options = options.with_roslyn_dir(dir);
        }
        if let Some(project) = project.filter(|project| !project.trim().is_empty()) {
            options = options.select_project(&project);
        }
        let events = Arc::new(LanguageEvents::new(Some(listener)));
        let handle =
            RoslynHandle::start_with_events(options, Arc::clone(&events)).map_err(|error| {
                LspError::Unavailable {
                    message: format!("Could not start Roslyn language server: {error}"),
                }
            })?;
        Ok(Arc::new(Self {
            handle: Arc::new(handle),
            workspace_root: workspace_root.into(),
            documents: Mutex::new(HashMap::new()),
            code_action_cache: Mutex::new(CodeActionCache::new()),
            reference_searches: Mutex::new(
                crate::csharp::navigation::ReferenceSearchCache::new(),
            ),
            timeout: DEFAULT_REQUEST_TIMEOUT,
        }))
    }

    /// Synchronize a C# buffer at `version`. Stale versions, same-version
    /// repeats, and non-C# documents are ignored, matching the session state
    /// machine so another language's edits stay isolated.
    pub fn sync_document(&self, path: String, text: String, version: i64) -> Result<(), LspError> {
        let path = PathBuf::from(path);
        if !is_csharp_path(&path) {
            return Ok(());
        }
        let mut documents = self.lock_documents();
        let current = documents.get(&path).map(|document| document.version);
        let Some(normalized) = accepted_sync_version(current, version) else {
            return Ok(());
        };
        self.handle
            .sync_document(path.clone(), text.clone(), normalized)
            .map_err(Self::request_failed)?;
        documents.insert(
            path,
            DocumentSnapshot {
                text: Arc::new(text),
                version: normalized,
            },
        );
        Ok(())
    }

    /// Close a C# buffer and drop its snapshot so later requests cannot use it.
    pub fn close_document(&self, path: String) -> Result<(), LspError> {
        let path = PathBuf::from(path);
        let mut documents = self.lock_documents();
        if !is_csharp_path(&path) {
            documents.remove(&path);
            return Ok(());
        }
        self.handle
            .close_document(path.clone())
            .map_err(Self::request_failed)?;
        documents.remove(&path);
        // The caret menu for a closed document can never be valid again.
        self.lock_code_action_cache().invalidate(&path);
        Ok(())
    }

    /// Request completions at the UTF-16 position in a synced document.
    pub async fn completion(
        &self,
        path: String,
        line: u32,
        character: u32,
        reason: crate::csharp::completion::CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        request_completion(
            &self.handle,
            &path,
            &text,
            version,
            Position::new(line, character),
            self.timeout,
            reason,
        )
        .map_err(Self::request_failed)
    }

    pub async fn resolve_completion(
        &self,
        path: String,
        data: String,
    ) -> Result<crate::csharp::CompletionItem, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        let params = serde_json::from_str(&data)
            .map_err(|_| Self::request_failed("Invalid completion".into()))?;
        let request = TypedRequest::new(
            &path,
            text.as_str(),
            version,
            crate::csharp::capabilities::LSP_METHOD_COMPLETION_RESOLVE,
            params,
        )
        .with_timeout(self.timeout);
        let result = self.handle.request(request).map_err(Self::request_failed)?;
        let mut item = crate::csharp::completion::parse_completion(
            &serde_json::Value::Array(vec![result]),
            &text,
            Position::new(0, 0),
        )
        .items
        .pop()
        .ok_or_else(|| Self::request_failed("Invalid resolved completion".into()))?;
        item.resolve_data = None;
        Ok(item)
    }

    pub async fn signature_help(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<Option<SignatureHelp>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        let params = hover_params(&file_uri(&path), Position::new(line, character));
        let request = TypedRequest::new(
            &path,
            text.as_str(),
            version,
            LSP_METHOD_SIGNATURE_HELP,
            params,
        )
        .with_timeout(self.timeout)
        .with_cancel_key(format!("signature|{}", path.display()))
        .with_supersede(true);
        let result = self.handle.request(request).map_err(Self::request_failed)?;
        Ok(parse_signature_help(&result))
    }

    /// Request Quick Info at the UTF-16 position in a synced document.
    pub async fn hover(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<HoverResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        let hover = request_hover(
            &self.handle,
            &path,
            &text,
            version,
            Position::new(line, character),
            self.timeout,
        )
        .map_err(Self::request_failed)?;
        Ok(hover.into())
    }

    /// Synchronous FFI wrapper for Swift: enabled, reviewable quick actions at
    /// the caret. Disabled entries and command-only actions are omitted.
    pub fn quick_actions(
        &self,
        path: String,
        line: u32,
        character: u32,
        diagnostics: Vec<LanguageDiagnostic>,
    ) -> Result<Vec<QuickAction>, LspError> {
        let list = block_on(self.code_actions(path, line, character, &diagnostics))?;
        Ok(list
            .actions
            .into_iter()
            .filter(|action| !action.is_disabled() && !action.is_command)
            .filter_map(|action| {
                let payload = action.resolve_data?;
                Some(QuickAction {
                    title: action.title,
                    description: action.kind.unwrap_or_default(),
                    payload,
                })
            })
            .collect())
    }

    /// Synchronous FFI wrapper: resolve a quick action payload into typed
    /// per-document review changes.
    pub fn review_action(
        &self,
        path: String,
        payload: String,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let proposal = block_on(self.resolve_code_action(path, payload))?;
        Ok(review_changes(proposal))
    }

    /// Synchronous FFI wrapper: prepare, validate and propose a symbol rename
    /// as typed per-document review changes.
    pub fn review_rename(
        &self,
        path: String,
        line: u32,
        character: u32,
        new_name: String,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let proposal = block_on(self.rename(path, line, character, new_name))?;
        Ok(review_changes(proposal))
    }

    /// Roslyn can expand a formatting range to neighboring syntax. Keep only
    /// edits entirely inside the selection, including its UTF-16 boundaries.
    pub fn review_format_selection(
        &self,
        path: String,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        let point = |p: Position| (p.line, p.character);
        if point(range.start) >= point(range.end) {
            return Ok(Vec::new());
        }
        let uri = file_uri(&path);
        let params = serde_json::json!({
            "textDocument": { "uri": uri },
            "range": range,
            "options": { "tabSize": 4, "insertSpaces": true }
        });
        let request = TypedRequest::new(
            &path,
            text.as_ref(),
            version,
            "textDocument/rangeFormatting",
            params,
        )
        .with_timeout(self.timeout)
        .with_cancel_key(format!("format_selection|{}", path.display()))
        .with_supersede(true);
        let response = self.handle.request(request).map_err(Self::request_failed)?;
        if response.is_null() {
            return Ok(Vec::new());
        }
        let mut edits: Vec<crate::csharp::edits::TextEdit> = serde_json::from_value(response)
            .map_err(|_| Self::request_failed("Invalid selection formatting response".into()))?;
        // An insertion at the exclusive end can indent the next, unselected line.
        edits.retain(|edit| {
            point(range.start) <= point(edit.range.start)
                && point(edit.range.start) < point(range.end)
                && point(edit.range.end) <= point(range.end)
        });
        let raw = RawDocumentEdit::new(uri, Some(version), edits);
        let proposal = self.review_edits(self.review_snapshots(), &[raw])?;
        Ok(review_changes(proposal))
    }

    /// Synchronous FFI wrapper: format the synced buffer with CSharpier. A
    /// no-op format returns an empty change list.
    pub fn review_format(&self, path: String) -> Result<Vec<ReviewChange>, LspError> {
        let (path, version, result) = self.format_snapshot(path, None)?;
        if !result.changed || result.edits.is_empty() {
            return Ok(Vec::new());
        }
        let raw = vec![RawDocumentEdit::new(
            file_uri(&path),
            Some(version),
            result.edits,
        )];
        let proposal = self.review_edits(self.review_snapshots(), &raw)?;
        Ok(review_changes(proposal))
    }

    /// Synchronous FFI wrapper: the placeholder name for a rename at the
    /// caret.
    pub fn rename_placeholder(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<String, LspError> {
        let prepare = block_on(self.prepare_rename(path.clone(), line, character))?;
        if !prepare.placeholder.is_empty() {
            return Ok(prepare.placeholder);
        }
        // Roslyn replies with only the identifier range; derive the placeholder
        // from the synced buffer so the rename field starts with the symbol.
        let (_, text, _) = self.snapshot(&path)?;
        let lines = LineIndex::new(&text);
        let start = lines.resolve(prepare.range.start).map_err(|error| {
            Self::request_failed(format!("Invalid rename placeholder range: {error}"))
        })?;
        let end = lines.resolve(prepare.range.end).map_err(|error| {
            Self::request_failed(format!("Invalid rename placeholder range: {error}"))
        })?;
        Ok(text.get(start..end).unwrap_or_default().to_string())
    }

    /// Synchronous FFI wrapper: revalidate every reviewed change against the
    /// session's current synced revisions before applying.
    pub fn validate_review(&self, changes: Vec<ReviewChange>) -> Result<(), LspError> {
        let proposal = EditProposal {
            documents: changes
                .into_iter()
                .map(|change| DocumentProposal {
                    uri: change.uri,
                    version: change.version,
                    edits: Vec::new(),
                    before: change.before,
                    after: change.after,
                })
                .collect(),
        };
        self.revalidate_proposal(&proposal)?;
        Ok(())
    }
}

struct SessionSnapshots {
    documents: HashMap<PathBuf, DocumentSnapshot>,
}

impl DocumentSnapshots for SessionSnapshots {
    fn synced_document(&self, uri: &str) -> Option<SyncedDocument<'_>> {
        self.documents.get(&uri_path(uri)?).map(|document| SyncedDocument {
            version: document.version,
            text: document.text.as_str(),
        })
    }
}

impl CSharpSession {
    // Capture open buffers before Roslyn can return unversioned edits.
    fn review_snapshots(&self) -> SessionSnapshots {
        SessionSnapshots { documents: self.lock_documents().clone() }
    }

    fn load_destinations<'a>(
        &self,
        snapshots: &mut SessionSnapshots,
        uris: impl Iterator<Item = &'a str>,
    ) -> Result<(), ProposalError> {
        let mut destinations = HashMap::new();
        let mut disk_context = None;
        for uri in uris {
            let unavailable = || ProposalError::DocumentNotSynced { uri: uri.into() };
            let path = uri_path(uri).ok_or_else(unavailable)?;
            let canonical = path.canonicalize().unwrap_or_else(|_| path.clone());
            if let Some(previous) = destinations.insert(canonical.clone(), uri)
                && previous != uri
            {
                return Err(unavailable());
            }
            if snapshots.documents.contains_key(&path) {
                continue;
            }
            let (workspace, open_paths) = disk_context.get_or_insert_with(|| {
                let paths = snapshots.documents.keys()
                    .filter_map(|path| path.canonicalize().ok())
                    .collect::<std::collections::HashSet<_>>();
                (self.workspace_root.canonicalize().ok(), paths)
            });
            if !workspace.as_ref().is_some_and(|dir| canonical.starts_with(dir))
                || !is_csharp_path(&canonical)
                || !canonical.is_file()
                || open_paths.contains(&canonical)
            {
                return Err(unavailable());
            }
            let text = std::fs::read_to_string(canonical).map_err(|_| unavailable())?;
            // Synced versions start at one. Zero binds a disk-only preview to its exact text.
            snapshots.documents.insert(path, DocumentSnapshot { text: Arc::new(text), version: 0 });
        }
        Ok(())
    }

    fn review_edits(
        &self,
        mut snapshots: SessionSnapshots,
        raw: &[RawDocumentEdit],
    ) -> Result<EditProposal, ProposalError> {
        self.load_destinations(&mut snapshots, raw.iter().filter(|d| !d.edits.is_empty()).map(|d| d.uri.as_str()))?;
        let proposal = build_proposal(raw, &snapshots)?;
        self.check_open_revisions(&proposal, &snapshots)?;
        Ok(proposal)
    }

    fn check_open_revisions(&self, proposal: &EditProposal, snapshots: &SessionSnapshots) -> Result<(), ProposalError> {
        let documents = self.lock_documents();
        for doc in &proposal.documents {
            let Some(path) = uri_path(&doc.uri) else {
                return Err(ProposalError::DocumentNotSynced { uri: doc.uri.clone() });
            };
            let open = documents.get(&path);
            let current = open.map_or(0, |d| d.version);
            if current != doc.version {
                return Err(ProposalError::VersionMismatch {
                    uri: doc.uri.clone(), proposed: doc.version, current,
                });
            }
            if let Some(open) = open
                && !Arc::ptr_eq(&open.text, &snapshots.documents[&path].text)
            {
                return Err(ProposalError::ContentChanged { uri: doc.uri.clone(), version: current });
            }
        }
        Ok(())
    }

    pub fn revalidate_proposal(&self, proposal: &EditProposal) -> Result<(), ProposalError> {
        let mut snapshots = self.review_snapshots();
        self.load_destinations(&mut snapshots, proposal.affected_uris())?;
        proposal.revalidate(&snapshots)?;
        self.check_open_revisions(proposal, &snapshots)
    }
}

/// Convert the editor-facing diagnostic shape into the LSP payload shape for
/// the code action request context.
fn to_lsp_diagnostic(diagnostic: &LanguageDiagnostic, caret: Position) -> Option<Diagnostic> {
    let range = Range::new(
        Position::new(diagnostic.start_line, diagnostic.start_column),
        Position::new(diagnostic.end_line, diagnostic.end_column),
    );
    if !crate::csharp::code_actions::position_in_range(caret, range) {
        return None;
    }
    let severity = match diagnostic.severity.as_str() {
        "error" => 1,
        "warning" => 2,
        "info" => 3,
        _ => 4,
    };
    Some(Diagnostic {
        range,
        severity: Some(severity),
        code: (!diagnostic.code.is_empty()).then(|| Value::String(diagnostic.code.clone())),
        source: None,
        message: diagnostic.message.clone(),
        related_information: None,
    })
}

/// Milestone 14 entry points: code actions, rename and formatting.
///
/// Deliberately OUTSIDE the `#[uniffi::export]` block: these methods stay
/// backend-only until the UI screens exist and the FFI surface is designed.
/// They return the domain types so the UI phase can distinguish a declined
/// action (`Unsupported`) from a stale document (`StaleDocument`) and the
/// like.
impl CSharpSession {
    /// Discover code actions at the caret. Only the stored diagnostics that
    /// intersect the caret are sent as request context. Results are cached
    /// per `(path, version, position, diagnostics fingerprint)` and go stale
    /// on caret moves, edits, or when background analysis changes the
    /// caret's diagnostics at the same version.
    pub async fn code_actions(
        &self,
        path: String,
        line: u32,
        character: u32,
        diagnostics: &[LanguageDiagnostic],
    ) -> Result<CodeActionList, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        let position = Position::new(line, character);
        let diagnostics: Vec<Diagnostic> = diagnostics.iter()
            .filter_map(|item| to_lsp_diagnostic(item, position))
            .collect();
        let key = CodeActionKey::new(path.clone(), version, position)
            .with_diagnostics_fingerprint(diagnostics_fingerprint(&diagnostics));
        if let Some(list) = self.lock_code_action_cache().get(&key) {
            return Ok(list.clone());
        }
        let mut list = request_code_actions(
            &self.handle,
            &path,
            &text,
            version,
            position,
            &diagnostics,
            self.timeout,
        )
        .map_err(Self::request_failed)?;
        list.key = key;
        let documents = self.lock_documents();
        if !documents.get(&path).is_some_and(|doc| Arc::ptr_eq(&doc.text, &text)) {
            return Err(Self::request_failed("Document changed while loading code actions".into()));
        }
        self.lock_code_action_cache().store(list.clone());
        Ok(list)
    }

    /// Fully resolve a selected code action and convert its workspace edit
    /// into a validated proposal. Commands and unrepresentable operations are
    /// declined with [`CodeActionError::Unsupported`].
    pub async fn resolve_code_action(
        &self,
        path: String,
        action: String,
    ) -> Result<EditProposal, CodeActionError> {
        let snapshots = self.review_snapshots();
        let path = PathBuf::from(path);
        let source = snapshots.documents.get(&path).ok_or_else(|| {
            ProposalError::DocumentNotSynced { uri: file_uri(&path) }
        })?;
        let action: Value = serde_json::from_str(&action).map_err(|error| {
            CodeActionError::Malformed {
                message: format!("Invalid code action payload: {error}"),
            }
        })?;
        let resolved = request_resolved_code_action(
            &self.handle,
            &path,
            &source.text,
            source.version,
            &action,
            self.timeout,
        )
        .map_err(|message| CodeActionError::RequestFailed { message })?;
        let action = classify_resolved_action(&resolved)?;
        Ok(self.review_edits(snapshots, &action.edits)?)
    }

    /// Prepare a rename at the caret. An unresolved symbol is a typed error
    /// so application is prevented before any edit is requested.
    pub async fn prepare_rename(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<PrepareRename, RenameError> {
        let (path, text, version) = self.snapshot(&path).map_err(|_| {
            RenameError::Validation(ProposalError::DocumentNotSynced { uri: path.clone() })
        })?;
        request_prepare_rename(
            &self.handle,
            &path,
            &text,
            version,
            Position::new(line, character),
            self.timeout,
        )
    }

    /// Rename a symbol across the solution. The new name is validated as a C#
    /// identifier before any request; the returned proposal binds every
    /// affected document to its synced revision and can be revalidated later.
    pub async fn rename(
        &self,
        path: String,
        line: u32,
        character: u32,
        new_name: String,
    ) -> Result<EditProposal, RenameError> {
        validate_new_name(&new_name)?;
        let snapshots = self.review_snapshots();
        let path = PathBuf::from(path);
        let source = snapshots.documents.get(&path).ok_or_else(|| {
            ProposalError::DocumentNotSynced { uri: file_uri(&path) }
        })?;
        let value = request_rename(
            &self.handle,
            &path,
            &source.text,
            source.version,
            Position::new(line, character),
            &new_name,
            self.timeout,
        )?;
        Ok(self.review_edits(snapshots, &parse_workspace_edit(&value)?)?)
    }

    /// Format one synced buffer with CSharpier. `formatter_dir` is the
    /// optional bundled/explicit CSharpier directory searched before PATH and
    /// installed tools. The buffer is piped to the formatter — the file on
    /// disk is never read or written — and the version is re-checked after
    /// CSharpier returns so text edited while formatting is never clobbered.
    pub async fn format_document(
        &self,
        path: String,
        formatter_dir: Option<String>,
    ) -> Result<FormatResult, FormatError> {
        self.format_snapshot(path, formatter_dir)
            .map(|(_, _, result)| result)
    }

    fn format_snapshot(
        &self,
        path: String,
        formatter_dir: Option<String>,
    ) -> Result<(PathBuf, i64, FormatResult), FormatError> {
        let (path, text, version) = self.snapshot(&path).map_err(|_| FormatError::StaleDocument {
            message: format!(
                "{path} is not open in the C# language service; the buffer was kept"
            ),
        })?;
        let result = format_shared_snapshot(
            &path,
            Arc::clone(&text),
            version,
            || self.lock_documents().get(&path).map(|doc| doc.version),
            formatter_dir.as_deref().map(std::path::Path::new),
            DEFAULT_FORMAT_TIMEOUT,
        )?;
        if !self.lock_documents().get(&path).is_some_and(|doc| Arc::ptr_eq(&doc.text, &text)) {
            return Err(FormatError::StaleDocument {
                message: "The document changed while formatting. The latest text was kept".into(),
            });
        }
        Ok((path, version, result))
    }
}
