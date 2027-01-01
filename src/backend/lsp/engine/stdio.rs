//! Generic stdio LSP backend (#815).
//!
//! Spawns an external language server, performs the `initialize` handshake,
//! parses its capabilities dynamically, and translates the [`LanguageBackend`]
//! surface onto LSP requests. Protocol framing and response parsers are reused
//! from [`crate::csharp`]; only the transport coordinator is generic.
//!
//! Guarantees:
//! * the background reader thread forwards `publishDiagnostics` and lifecycle
//!   states (`loading`, `ready`, `failed`, `closed`) to the listener;
//! * requests are correlated by id, cancelled by cancel key and superseded by
//!   newer requests in the same workflow group;
//! * missing optional server capabilities degrade to unsupported/empty results
//!   without sending requests;
//! * malformed frames and early server exits fail only this session;
//! * `Drop` performs the LSP `shutdown` / `exit` handshake and reaps the child.

use std::collections::{HashMap, VecDeque};
use std::io::BufReader;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, RwLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::ServerSpec;
use crate::csharp::capabilities::{
    DEFAULT_REQUEST_TIMEOUT, LSP_METHOD_CANCEL_REQUEST, LSP_METHOD_CODE_ACTION,
    LSP_METHOD_CODE_ACTION_RESOLVE, LSP_METHOD_COMPLETION, LSP_METHOD_COMPLETION_RESOLVE,
    LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_CHANGE, LSP_METHOD_DID_CLOSE, LSP_METHOD_DID_OPEN,
    LSP_METHOD_HOVER, LSP_METHOD_PREPARE_RENAME, LSP_METHOD_REFERENCES, LSP_METHOD_RENAME,
    LSP_METHOD_SIGNATURE_HELP, LanguageCapabilities,
};
use crate::csharp::code_actions::{
    classify_resolved_action, code_action_resolve_params, parse_code_actions, position_in_range,
};
use crate::csharp::completion::{
    CompletionItem, CompletionReason, CompletionResult, completion_params, parse_completion,
};
use crate::csharp::edits::{
    DocumentProposal, DocumentSnapshots, EditProposal, LineIndex, ProposalError, RawDocumentEdit,
    SyncedDocument, TextEdit, build_proposal, parse_workspace_edit,
};
use crate::csharp::hover::{hover_params, parse_hover};
use crate::csharp::listener::{
    LanguageDiagnostic, LanguageEvents, LanguageListener, STATE_FAILED, STATE_LOADING, STATE_READY,
};
use crate::csharp::navigation::{
    MAX_PEEK_PREVIEWS, NavigationOperation, NavigationResult, NavigationStatus,
    NavigationTarget, PeekPreview, PeekResult, RawLocation, ReferenceQuery, ReferenceSearchCache,
    ReferenceSearchPage, ReferenceSearchStatus, ReferenceSearchValidation, SourceCache, build_page,
    dedupe_locations, evaluate_staleness, identifier_at, inactive_page, method_for,
    navigation_params, not_found_message, origin_from, parse_locations,
    prepare_reference_search, supports_operation, validation_from,
};
use crate::csharp::protocol::{Message, read_message, write_message};
use crate::csharp::rename::{parse_prepare_rename, prepare_rename_params, rename_params};
use crate::csharp::requests::{
    Diagnostic, Position, Range, compute_incremental_change, did_change_incremental_params,
    did_change_params, did_close_params, file_uri, initialize_params, references_params, uri_path,
};
use crate::csharp::service::{HoverResult, LspError, QuickAction, ReviewChange};
use crate::csharp::signature::{SignatureHelp, parse_signature_help};
use crate::sql::{self, SqlBackendChoice};

use super::backend::LanguageBackend;
use super::resolver::ToolResolver;
use super::typescript_routing::DocumentAuthorization;
use super::typescript_policy::{LaunchApproval, is_typescript};

/// Default deadline for a single language-server request.
pub const DEFAULT_STDIO_TIMEOUT: Duration = DEFAULT_REQUEST_TIMEOUT;
/// Lifecycle state emitted after the server is stopped.
pub const STATE_CLOSED: &str = "closed";
const SHUTDOWN_GRACE: Duration = Duration::from_millis(500);

/// Launch description for a stdio language server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StdioLaunch {
    pub program: PathBuf,
    pub args: Vec<String>,
}

/// Display source name for a language (for example `TypeScript`, `SQL`).
pub fn source_name(language: &str) -> String {
    let trimmed = language.trim().to_ascii_lowercase();
    if sql::is_sql_language(&trimmed) {
        return "SQL".to_string();
    }
    let normalized = {
        let normalized = crate::companion::normalize_companion_language(&trimmed);
        if normalized.is_empty() {
            trimmed
        } else {
            normalized
        }
    };
    if let Some(name) = crate::companion::companion_source_name(&normalized) {
        return name;
    }
    match normalized.as_str() {
        "csharp" => "C#".to_string(),
        "" => "Language".to_string(),
        other => {
            let mut chars = other.chars();
            match chars.next() {
                Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
                None => "Language".to_string(),
            }
        }
    }
}

fn normalize_language_ids(language: &str) -> (String, String) {
    let trimmed = language.trim().to_ascii_lowercase();
    if sql::is_sql_language(&trimmed) {
        return ("sql".to_string(), "sql".to_string());
    }
    let normalized = crate::companion::normalize_companion_language(&trimmed);
    let language_id = if normalized.is_empty() {
        trimmed
    } else {
        normalized
    };
    let lsp_id = if language_id.is_empty() {
        String::new()
    } else {
        crate::companion::lsp_language_id(&language_id)
    };
    (language_id, lsp_id)
}

fn resolve_launch(
    language: &str,
    workspace_root: &Path,
    file_path: Option<&Path>,
    tools_dir: Option<&Path>,
) -> Result<StdioLaunch, String> {
    if is_typescript(language) {
        return Err("TypeScript requires a current TypeScriptLaunchPolicy selection".to_owned());
    }
    let trimmed = language.trim().to_ascii_lowercase();
    let resolver = ToolResolver::new();
    let tools_hint = tools_dir.map_or_else(
        || "~/.mink/tools".to_string(),
        |dir| dir.display().to_string(),
    );
    if sql::is_sql_language(&trimmed) {
        let has_postgres =
            resolver.available(sql::POSTGRES_COMMAND, sql::POSTGRES_COMMAND, tools_dir);
        let has_sqls = resolver.available(sql::SQLS_COMMAND, sql::SQLS_COMMAND, tools_dir);
        let choice = sql::select_sql_backend_for_process(
            file_path,
            Some(workspace_root),
            has_postgres,
            has_sqls,
        )
            .ok_or_else(|| {
                format!(
                    "SQL language server is not installed; install `{}` or `{}`, or provision \
                     them in {tools_hint}",
                    sql::POSTGRES_COMMAND,
                    sql::SQLS_COMMAND
                )
            })?;
        let command = choice.command();
        let program = resolver
            .resolve(command, command, tools_dir)
            .ok_or_else(|| format!("`{command}` is not installed"))?;
        let args = match choice {
            SqlBackendChoice::Postgres => sql::POSTGRES_SPEC
                .args
                .iter()
                .map(|arg| (*arg).to_string())
                .collect(),
            SqlBackendChoice::Sqls => sql::sqls_args(Some(workspace_root)),
        };
        return Ok(StdioLaunch { program, args });
    }
    let normalized = {
        let normalized = crate::companion::normalize_companion_language(&trimmed);
        if normalized.is_empty() {
            trimmed
        } else {
            normalized
        }
    };
    if normalized == "csharp" {
        return Err("C# is served by CSharpSession, not the generic stdio engine".to_string());
    }
    let spec: ServerSpec = crate::server_spec(&normalized)
        .ok_or_else(|| format!("No language server is configured for language `{normalized}`"))?;
    let tool = spec.command;
    let program = resolver.resolve(tool, tool, tools_dir).ok_or_else(|| {
        format!("`{tool}` is not installed or not on PATH; provision it in {tools_hint}")
    })?;
    Ok(StdioLaunch {
        program,
        args: spec.args.iter().map(|arg| (*arg).to_string()).collect(),
    })
}

struct PendingRequest {
    authorization: Option<Arc<DocumentAuthorization>>,
    sender: mpsc::Sender<Result<Value, String>>,
    cancel_key: Option<String>,
}

struct Transport {
    writer: Option<ChildStdin>,
    pending: HashMap<i64, PendingRequest>,
    cancel_keys: HashMap<String, i64>,
    next_id: i64,
    closed: bool,
}

#[derive(Clone)]
struct OpenDocument {
    authorizations: Vec<Arc<DocumentAuthorization>>,
    wire_version: i64,
    text: Arc<String>,
    version: i64,
}

struct PullQueue {
    pending: HashMap<PathBuf, (i64, Vec<Arc<DocumentAuthorization>>)>,
    order: VecDeque<PathBuf>,
    shutdown: bool,
}

impl PullQueue {
    fn new() -> Self {
        Self {
            pending: HashMap::new(),
            order: VecDeque::new(),
            shutdown: false,
        }
    }
}

pub(super) struct StdioInner {
    approval: Option<Arc<LaunchApproval>>,
    language_id: String,
    lsp_language_id: String,
    source_name: String,
    workspace_root: PathBuf,
    timeout: Duration,
    transport: Mutex<Transport>,
    capabilities: RwLock<Option<LanguageCapabilities>>,
    events: Arc<LanguageEvents>,
    documents: Mutex<HashMap<PathBuf, OpenDocument>>,
    diagnostics: Mutex<HashMap<PathBuf, (i64, Vec<Value>)>>,
    reference_searches: Mutex<ReferenceSearchCache>,
    pull_queue: Mutex<PullQueue>,
    pull_notify: Condvar,
    pull_worker: Mutex<Option<JoinHandle<()>>>,
    child: Mutex<Option<Child>>,
    reader: Mutex<Option<JoinHandle<()>>>,
    shutdown_started: AtomicBool,
    shutdown_requested: AtomicBool,
    failed_reported: AtomicBool,
    closed_reported: AtomicBool,
}

impl StdioInner {
    fn revoked(&self) -> bool {
        self.approval
            .as_ref()
            .is_some_and(|approval| approval.cancelled.load(Ordering::Acquire))
    }

    fn lock_pull_queue(&self) -> MutexGuard<'_, PullQueue> {
        self.pull_queue
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn document_lsp_language_id(&self, path: &Path) -> &str {
        match path
            .extension()
            .and_then(|ext| ext.to_str())
            .map(|ext| ext.to_ascii_lowercase())
            .as_deref()
        {
            Some("tsx") => "typescriptreact",
            Some("ts" | "mts" | "cts") => "typescript",
            Some("jsx") => "javascriptreact",
            Some("js" | "mjs" | "cjs") => "javascript",
            Some("sql" | "pgsql" | "psql") => "sql",
            _ => &self.lsp_language_id,
        }
    }

    fn stop_pull_queue(&self) {
        {
            let mut queue = self.lock_pull_queue();
            queue.shutdown = true;
            queue.pending.clear();
            queue.order.clear();
        }
        self.pull_notify.notify_all();
    }

    fn join_pull_worker(&self) {
        if let Some(handle) = self
            .pull_worker
            .lock()
            .ok()
            .and_then(|mut guard| guard.take())
        {
            let _ = handle.join();
        }
    }

    fn supports_pull_diagnostics(&self) -> bool {
        self.capabilities_snapshot()
            .is_some_and(|capabilities| capabilities.supports_pull_diagnostics())
    }

    fn schedule_pull_diagnostics(&self, path: &Path, version: i64) {
        if !self.supports_pull_diagnostics() {
            return;
        }
        let authorizations = self.lock_documents().get(path).map(|document| document.authorizations.clone()).unwrap_or_default();
        if self.approval.is_some() && authorizations.is_empty() { return; }
        {
            let mut queue = self.lock_pull_queue();
            if queue.shutdown {
                return;
            }
            if !queue.pending.contains_key(path) {
                queue.order.push_back(path.to_path_buf());
            }
            queue.pending.insert(path.to_path_buf(), (version, authorizations));
        }
        self.pull_notify.notify_one();
    }

    fn cancel_pull_diagnostics(&self, path: &Path) {
        {
            let mut queue = self.lock_pull_queue();
            queue.pending.remove(path);
            queue.order.retain(|item| item != path);
        }
        if self.supports_pull_diagnostics() && self.approval.is_none() {
            let path_str = path.to_string_lossy().into_owned();
            self.events.diagnostics(path_str, 0, Vec::new());
        }
    }

    fn lock_transport(&self) -> MutexGuard<'_, Transport> {
        self.transport
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn lock_documents(&self) -> MutexGuard<'_, HashMap<PathBuf, OpenDocument>> {
        self.documents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn lock_diagnostics(&self) -> MutexGuard<'_, HashMap<PathBuf, (i64, Vec<Value>)>> {
        self.diagnostics
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn cached_raw_diagnostics_at(
        &self,
        path: &Path,
        version: i64,
        caret: Position,
    ) -> Option<Vec<Value>> {
        let diagnostics = self.lock_diagnostics();
        let (stored_version, raw_items) = diagnostics.get(path)?;
        if *stored_version != version {
            return None;
        }
        let matching: Vec<Value> = raw_items
            .iter()
            .filter(|item| {
                item.get("range")
                    .and_then(Range::from_json)
                    .is_some_and(|range| position_in_range(caret, range))
            })
            .cloned()
            .collect();
        (!matching.is_empty()).then_some(matching)
    }

    fn lock_searches(&self) -> MutexGuard<'_, ReferenceSearchCache> {
        self.reference_searches
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn capabilities_snapshot(&self) -> Option<LanguageCapabilities> {
        self.capabilities
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    fn open_documents_snapshot(&self) -> HashMap<PathBuf, (Arc<String>, i64)> {
        self.lock_documents()
            .iter()
            .map(|(path, document)| (path.clone(), (Arc::clone(&document.text), document.version)))
            .collect()
    }

    fn document_state(&self, path: &Path) -> Result<(Arc<String>, i64), LspError> {
        let documents = self.lock_documents();
        let document = documents.get(path).ok_or_else(|| LspError::InvalidDocument {
            message: format!(
                "Document is not open in the {} language service: {}",
                self.source_name,
                path.display()
            ),
        })?;
        Ok((Arc::clone(&document.text), document.version))
    }

    fn check_current(&self, path: &Path, version: i64) -> Result<(), LspError> {
        let documents = self.lock_documents();
        if let Some(document) = documents.get(path)
            && document.version != version
        {
            return Err(LspError::RequestFailed {
                message: format!(
                    "Document changed before the response arrived (requested version {version}, \
                     current version {})",
                    document.version
                ),
            });
        }
        Ok(())
    }

    fn report_failure(&self, detail: &str) {
        if !self.failed_reported.swap(true, Ordering::AcqRel) {
            self.events.status(STATE_FAILED, detail, 0, 0);
        }
    }

    fn write_message(&self, message: &Message) -> Result<(), String> {
        self.write_authorized(message, None)
    }

    fn write_authorized(&self, message: &Message, authorization: Option<&Arc<DocumentAuthorization>>) -> Result<(), String> {
        if self.revoked() {
            return Err("language server approval was revoked".to_owned());
        }
        let mut transport = self.lock_transport();
        if transport.closed {
            return Err("language server is closed".to_string());
        }
        let Some(writer) = transport.writer.as_mut() else {
            return Err("language server is closed".to_string());
        };
        if authorization.is_some_and(|authorization| !authorization.admit()) {
            return Err("TypeScript document authorization was revoked".to_owned());
        }
        write_message(writer, message).map_err(|error| format!("language server write failed: {error}"))
    }

    fn send_notification(&self, method: &str, params: Value) -> Result<(), String> {
        self.write_message(&Message::Notification {
            method: method.to_string(),
            params,
        })
    }

    fn send_request(
        &self,
        method: &str,
        params: Value,
        cancel_key: Option<String>,
        timeout: Duration,
    ) -> Result<Value, String> {
        self.send_request_authorized(method, params, cancel_key, timeout, None)
    }

    fn send_request_authorized(&self, method: &str, params: Value, cancel_key: Option<String>,
        timeout: Duration, authorization: Option<&Arc<DocumentAuthorization>>) -> Result<Value, String>
    {
        if authorization.is_some_and(|authorization| !authorization.current()) {
            return Err("TypeScript document authorization was revoked".to_owned());
        }
        if self.revoked() {
            return Err("language server approval was revoked".to_owned());
        }
        let (sender, receiver) = mpsc::channel();
        let id;
        let mut superseded: Option<(i64, PendingRequest)> = None;
        {
            let mut transport = self.lock_transport();
            if transport.closed {
                return Err("language server is closed".to_string());
            }
            id = transport.next_id;
            transport.next_id += 1;
            if let Some(key) = &cancel_key
                && let Some(old_id) = transport.cancel_keys.insert(key.clone(), id)
                && let Some(old) = transport.pending.remove(&old_id)
            {
                superseded = Some((old_id, old));
            }
            transport.pending.insert(
                id,
                PendingRequest {
                    authorization: authorization.cloned(),
                    sender,
                    cancel_key: cancel_key.clone(),
                },
            );
            let request = Message::Request {
                id,
                method: method.to_string(),
                params,
            };
            let admitted = authorization.is_none_or(|authorization| authorization.admit());
            let write_result = match transport.writer.as_mut() {
                _ if !admitted => Err("TypeScript document authorization was revoked".to_owned()),
                None => Err("language server is closed".to_string()),
                Some(writer) => {
                    let cancel_result = match &superseded {
                        Some((old_id, _)) => write_message(
                            writer,
                            &Message::Notification {
                                method: LSP_METHOD_CANCEL_REQUEST.to_string(),
                                params: json!({ "id": old_id }),
                            },
                        )
                        .map_err(|error| format!("failed to cancel superseded {method}: {error}")),
                        None => Ok(()),
                    };
                    cancel_result.and_then(|()| {
                        write_message(writer, &request)
                            .map_err(|error| format!("failed to send {method}: {error}"))
                    })
                }
            };
            if let Err(error) = write_result {
                transport.pending.remove(&id);
                if let Some(key) = &cancel_key
                    && transport.cancel_keys.get(key) == Some(&id)
                {
                    transport.cancel_keys.remove(key);
                }
                drop(transport);
                if let Some((_, old)) = superseded {
                    let _ = old
                        .sender
                        .send(Err(format!("{method} request was cancelled")));
                }
                return Err(error);
            }
        }
        if let Some((_, old)) = superseded {
            let _ = old
                .sender
                .send(Err(format!("{method} request was superseded by a newer request")));
        }
        match receiver.recv_timeout(timeout) {
            Ok(_) if authorization.is_some_and(|authorization| !authorization.current()) => Err("Stale TypeScript response".to_owned()),
            Ok(_) if self.revoked() => Err("language server approval was revoked".to_owned()),
            Ok(result) => result,
            Err(RecvTimeoutError::Timeout) => {
                let message =
                    format!("{method} request timed out after {} ms", timeout.as_millis());
                self.cancel_pending(id, &message);
                Err(message)
            }
            Err(RecvTimeoutError::Disconnected) => Err(format!("{method} request was cancelled")),
        }
    }

    fn cancel_pending(&self, id: i64, error: &str) {
        let removed = {
            let mut transport = self.lock_transport();
            let removed = transport.pending.remove(&id);
            if let Some(pending) = &removed
                && let Some(key) = pending.cancel_key.clone()
                && transport.cancel_keys.get(&key) == Some(&id)
            {
                transport.cancel_keys.remove(&key);
            }
            if removed.as_ref().is_some_and(|pending| pending.authorization.as_ref().is_none_or(|authorization| authorization.admit()))
                && let Some(writer) = transport.writer.as_mut()
            {
                let _ = write_message(
                    writer,
                    &Message::Notification {
                        method: LSP_METHOD_CANCEL_REQUEST.to_string(),
                        params: json!({ "id": id }),
                    },
                );
            }
            removed
        };
        if let Some(pending) = removed {
            let _ = pending.sender.send(Err(error.to_string()));
        }
    }

    fn complete_pending(&self, id: i64, result: Result<Value, String>) {
        let pending = {
            let mut transport = self.lock_transport();
            let pending = transport.pending.remove(&id);
            if let Some(entry) = &pending
                && let Some(key) = entry.cancel_key.clone()
                && transport.cancel_keys.get(&key) == Some(&id)
            {
                transport.cancel_keys.remove(&key);
            }
            pending
        };
        if let Some(pending) = pending {
            let _ = pending.sender.send(result);
        }
    }

    fn mark_closed(&self, detail: &str) {
        let pending: Vec<PendingRequest> = {
            let mut transport = self.lock_transport();
            transport.closed = true;
            transport.writer.take();
            transport.cancel_keys.clear();
            let ids: Vec<i64> = transport.pending.keys().copied().collect();
            ids.into_iter()
                .filter_map(|id| transport.pending.remove(&id))
                .collect()
        };
        for entry in pending {
            let _ = entry.sender.send(Err(detail.to_string()));
        }
    }

    pub(super) fn abort(&self) {
        if self.shutdown_started.swap(true, Ordering::AcqRel) {
            return;
        }
        self.shutdown_requested.store(true, Ordering::Release);
        self.stop_pull_queue();
        self.mark_closed("language server stopped");
        if !self.reap_child(true) { return; }
        if let Some(handle) = self.reader.lock().ok().and_then(|mut guard| guard.take()) {
            let _ = handle.join();
        }
        self.join_pull_worker();
        self.events.deactivate();
        if let Some(approval) = &self.approval { approval.mark_reaped(); }
    }

    fn reap_child(&self, force: bool) -> bool {
        #[cfg(test)]
        if let Some(approval) = &self.approval {
            super::typescript_policy::SpawnHooks::run(&approval.spawn_hooks.before_reap);
            if approval.spawn_hooks.fail_reap.load(Ordering::Acquire) {
                approval.record_error("controlled reap failure".to_owned());
                self.shutdown_started.store(false, Ordering::Release);
                approval.cancelled.store(true, Ordering::Release);
                approval.schedule_cleanup();
                return false;
            }
        }
        let child = self.child.lock().unwrap_or_else(|error| error.into_inner()).take();
        if let Some(mut child) = child {
            let result = if force { reap_revoked_child(&mut child) } else {
                let deadline = Instant::now() + SHUTDOWN_GRACE;
                loop {
                    match child.try_wait() {
                        Ok(Some(_)) => break Ok(()),
                        Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(5)),
                        _ => break reap_revoked_child(&mut child),
                    }
                }
            };
            if let Err(error) = result {
                *self.child.lock().unwrap_or_else(|error| error.into_inner()) = Some(child);
                if let Some(approval) = &self.approval {
                    approval.record_error(error);
                    approval.cancelled.store(true, Ordering::Release);
                    approval.schedule_cleanup();
                }
                self.shutdown_started.store(false, Ordering::Release);
                return false;
            }
        }
        true
    }

    fn shutdown_now(&self) {
        if self.shutdown_started.swap(true, Ordering::AcqRel) {
            return;
        }
        self.shutdown_requested.store(true, Ordering::Release);
        self.stop_pull_queue();
        let alive = {
            let transport = self.lock_transport();
            !transport.closed && transport.writer.is_some()
        };
        if alive {
            let _ = self.send_request("shutdown", Value::Null, None, SHUTDOWN_GRACE);
            let _ = self.send_notification("exit", Value::Null);
        }
        self.mark_closed("language server closed");
        if !self.reap_child(false) { return; }
        if let Some(handle) = self.reader.lock().ok().and_then(|mut guard| guard.take()) {
            let _ = handle.join();
        }
        self.join_pull_worker();
        if !self.closed_reported.swap(true, Ordering::AcqRel) {
            self.events.status(STATE_CLOSED, "language server closed", 0, 0);
        }
        self.events.deactivate();
        if let Some(approval) = &self.approval { approval.mark_reaped(); }
    }

    fn handle_message(&self, message: Message) {
        match message {
            Message::Response { id, result } => self.complete_pending(id, Ok(result)),
            Message::Error {
                id, code, message, ..
            } => self.complete_pending(id, Err(format!("language server error {code}: {message}"))),
            Message::Notification { method, params } => {
                if method == crate::csharp::capabilities::LSP_METHOD_PUBLISH_DIAGNOSTICS {
                    self.handle_publish_diagnostics(&params);
                }
            }
            Message::Request { id, method, params } => {
                let response = match self.server_request_result(&method, &params) {
                    Ok(result) => Message::Response { id, result },
                    Err((code, message)) => Message::Error {
                        id,
                        code,
                        message,
                        data: None,
                    },
                };
                let _ = self.write_message(&response);
            }
            Message::StringRequest { id, method, params } => {
                let response = match self.server_request_result(&method, &params) {
                    Ok(result) => Message::StringResponse { id, result },
                    Err((code, message)) => Message::StringError {
                        id,
                        code,
                        message,
                        data: None,
                    },
                };
                let _ = self.write_message(&response);
            }
            Message::StringResponse { .. } | Message::StringError { .. } => {}
        }
    }

    fn handle_publish_diagnostics(&self, params: &Value) {
        let Some(uri) = params.get("uri").and_then(Value::as_str) else {
            return;
        };
        let path_buf = uri_path(uri);
        let path = path_buf
            .as_ref()
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_else(|| uri.to_string());
        let version = params
            .get("version")
            .and_then(Value::as_i64)
            .or_else(|| {
                path_buf
                    .as_ref()
                    .and_then(|path| self.lock_documents().get(path).map(|doc| doc.version))
            })
            .unwrap_or(0);
        if self.approval.is_some() {
            let Some(path_buf) = path_buf.as_ref() else { return; };
            let document = self.lock_documents().get(path_buf).cloned();
            let Some(document) = document else { return; };
            if params.get("version").and_then(Value::as_i64) != Some(document.wire_version) { return; }
            let items: Vec<LanguageDiagnostic> = params.get("diagnostics").and_then(Value::as_array)
                .map(|items| items.iter().filter_map(parse_language_diagnostic).collect()).unwrap_or_default();
            for authorization in &document.authorizations {
                if authorization.current() {
                    authorization.listener.diagnostics(authorization.permit.binding_id(), path.clone(), document.version, items.clone());
                }
            }
            return;
        }
        let raw_items = params
            .get("diagnostics")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        if let Some(path) = path_buf.as_ref() {
            self.lock_diagnostics()
                .insert(path.clone(), (version, raw_items.clone()));
        }
        let items = raw_items.iter().filter_map(parse_language_diagnostic).collect();
        self.events.diagnostics(path, version, items);
    }

    fn server_request_result(&self, method: &str, params: &Value) -> Result<Value, (i64, String)> {
        let result = match method {
            "window/workDoneProgress/create"
            | "client/registerCapability"
            | "client/unregisterCapability"
            | "window/showMessageRequest" => Value::Null,
            "workspace/configuration" => {
                let count = params
                    .get("items")
                    .and_then(Value::as_array)
                    .map_or(0, Vec::len);
                Value::Array(vec![Value::Null; count])
            }
            "workspace/workspaceFolders" => {
                let name = self
                    .workspace_root
                    .file_name()
                    .map(|name| name.to_string_lossy().into_owned())
                    .unwrap_or_else(|| "workspace".to_string());
                json!([{ "uri": file_uri(&self.workspace_root), "name": name }])
            }
            "workspace/applyEdit" => json!({
                "applied": false,
                "failureReason": "Workspace edits require an explicit editor operation"
            }),
            _ => {
                return Err((-32601, format!("Unsupported server request: {method}")));
            }
        };
        Ok(result)
    }
}

fn parse_language_diagnostic(value: &Value) -> Option<LanguageDiagnostic> {
    let range = Range::from_json(value.get("range")?)?;
    let diagnostic = Diagnostic {
        range,
        severity: value
            .get("severity")
            .and_then(Value::as_u64)
            .and_then(|severity| u32::try_from(severity).ok()),
        code: value.get("code").cloned(),
        source: value
            .get("source")
            .and_then(Value::as_str)
            .map(str::to_string),
        message: value
            .get("message")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string(),
        related_information: None,
    };
    Some(LanguageDiagnostic::from(&diagnostic))
}

fn to_lsp_diagnostic(diagnostic: &LanguageDiagnostic, caret: Position) -> Option<Diagnostic> {
    let range = Range::new(
        Position::new(diagnostic.start_line, diagnostic.start_column),
        Position::new(diagnostic.end_line, diagnostic.end_column),
    );
    if !position_in_range(caret, range) {
        return None;
    }
    let severity = match diagnostic.severity.as_str() {
        "error" => 1,
        "warning" => 2,
        "info" => 3,
        _ => 4,
    };
    let code = if diagnostic.code.is_empty() {
        None
    } else if let Ok(number) = diagnostic.code.parse::<u64>()
        && number.to_string() == diagnostic.code
    {
        Some(Value::Number(number.into()))
    } else {
        Some(Value::String(diagnostic.code.clone()))
    };
    Some(Diagnostic {
        range,
        severity: Some(severity),
        code,
        source: None,
        message: diagnostic.message.clone(),
        related_information: None,
    })
}

fn run_reader(inner: Arc<StdioInner>, stdout: ChildStdout) {
    let mut reader = BufReader::with_capacity(64 * 1024, stdout);
    loop {
        match read_message(&mut reader) {
            Ok(message) => inner.handle_message(message),
            Err(error) => {
                let detail = format!("{} language server stopped: {error}", inner.source_name);
                inner.stop_pull_queue();
                inner.mark_closed(&detail);
                if !inner.shutdown_requested.load(Ordering::Acquire) {
                    inner.report_failure(&detail);
                }
                break;
            }
        }
    }
}

fn run_pull_diagnostics(inner: Arc<StdioInner>) {
    loop {
        let next = {
            let mut queue = inner.lock_pull_queue();
            while queue.order.is_empty() && !queue.shutdown {
                queue = inner
                    .pull_notify
                    .wait(queue)
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
            }
            if queue.shutdown {
                break;
            }
            let Some(path) = queue.order.pop_front() else {
                continue;
            };
            let Some(version) = queue.pending.remove(&path) else {
                continue;
            };
            (path, version)
        };
        let (path, (version, authorizations)) = next;
        let authorization = authorizations.iter().find(|authorization| authorization.current());
        if inner.approval.is_some() && authorization.is_none() { continue; }
        let uri = file_uri(&path);
        let params = json!({ "textDocument": { "uri": uri } });
        let cancel_key = default_cancel_key("diagnostic", &path);
        let Ok(result) = inner.send_request_authorized(
            LSP_METHOD_DIAGNOSTIC, params, Some(cancel_key), inner.timeout, authorization,
        ) else {
            continue;
        };
        if inner.check_current(&path, version).is_err() {
            continue;
        }
        if result.get("kind").and_then(Value::as_str) == Some("unchanged") {
            continue;
        }
        let Some(raw_items) = result.get("items").and_then(Value::as_array) else {
            continue;
        };
        inner
            .lock_diagnostics()
            .insert(path.clone(), (version, raw_items.clone()));
        let items: Vec<LanguageDiagnostic> = raw_items
            .iter()
            .filter_map(parse_language_diagnostic)
            .collect();
        let path_str = path.to_string_lossy().into_owned();
        if inner.approval.is_some() {
            for authorization in &authorizations {
                if authorization.current() { authorization.listener.diagnostics(authorization.permit.binding_id(), path_str.clone(), version, items.clone()); }
            }
        } else { inner.events.diagnostics(path_str, version, items); }
    }
}

pub(super) fn reap_revoked_child(child: &mut Child) -> Result<(), String> {
    let _ = child.kill();
    let deadline = Instant::now() + SHUTDOWN_GRACE;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => return Ok(()),
            Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(5)),
            Ok(None) => return Err("child remains alive after kill; cleanup incomplete".to_owned()),
            Err(error) => return Err(format!("child reap failed: {error}")),
        }
    }
}

fn start_inner(
    language: &str,
    workspace_root: PathBuf,
    launch: StdioLaunch,
    timeout: Duration,
    listener: Arc<dyn LanguageListener>,
    approval: Option<(Arc<LaunchApproval>, &dyn Fn() -> bool)>,
) -> Result<Arc<StdioInner>, LspError> {
    if approval.as_ref().is_some_and(|(approval, validate)| {
        approval.cancelled.load(Ordering::Acquire) || !validate()
    }) {
        return Err(LspError::Unavailable {
            message: "TypeScript approval is no longer current".to_owned(),
        });
    }
    let (language_id, lsp_language_id) = normalize_language_ids(language);
    let source = source_name(&language_id);
    let events = Arc::new(LanguageEvents::new(Some(listener)));
    events.status(
        STATE_LOADING,
        &format!("Starting {source} language server"),
        0,
        0,
    );
    let mut command = Command::new(&launch.program);
    command
        .args(&launch.args)
        .current_dir(&workspace_root)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    #[cfg(test)]
    if let Some((approval, _)) = &approval {
        super::typescript_policy::SpawnHooks::run(&approval.spawn_hooks.before_authorize);
    }
    if approval.as_ref().is_some_and(|(approval, validate)| {
        !validate() || !approval.authorize_spawn()
    }) {
        events.deactivate();
        return Err(LspError::Unavailable {
            message: "TypeScript approval was revoked before spawn".to_owned(),
        });
    }
    #[cfg(test)]
    if let Some((approval, _)) = &approval {
        super::typescript_policy::SpawnHooks::run(&approval.spawn_hooks.after_authorize);
    }
    // Filesystem verification stays outside the gate; check cancellation again after it.
    if approval.as_ref().is_some_and(|(approval, validate)| !validate() || !approval.current()) {
        events.deactivate();
        return Err(LspError::Unavailable { message: "TypeScript executable or approval changed before OS spawn".to_owned() });
    }
    #[cfg(test)]
    if let Some((approval, _)) = &approval {
        approval.spawn_hooks.attempts.fetch_add(1, Ordering::Relaxed);
    }
    #[cfg(test)]
    if let Some((approval, _)) = &approval {
        if let Some(cwd) = approval.spawn_hooks.spawn_cwd.lock().unwrap().take() { command.current_dir(cwd); }
    }
    // shortcut: path verification races OS spawn; use descriptor execution for atomic replacement protection.
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(error) => {
            let message = format!(
                "Could not start {source} language server ({}): {error}",
                launch.program.display()
            );
            events.status(STATE_FAILED, &message, 0, 0);
            events.deactivate();
            return Err(LspError::Unavailable { message });
        }
    };
    if let Some((approval, _)) = &approval {
        approval.child_created.store(true, Ordering::Release);
    }
    #[cfg(test)]
    if let Some((approval, _)) = &approval {
        approval.spawn_hooks.children.fetch_add(1, Ordering::Relaxed);
        super::typescript_policy::SpawnHooks::run(&approval.spawn_hooks.after_spawn);
    }
    let Some(stdin) = child.stdin.take() else {
        let message = format!("{source} language server stdin is unavailable");
        events.status(STATE_FAILED, &message, 0, 0);
        if let Some((approval, _)) = &approval {
            approval.retain_orphan(child);
        } else { let _ = child.kill(); let _ = child.wait(); }
        return Err(LspError::Unavailable { message });
    };
    let Some(stdout) = child.stdout.take() else {
        let message = format!("{source} language server stdout is unavailable");
        events.status(STATE_FAILED, &message, 0, 0);
        if let Some((approval, _)) = &approval {
            approval.retain_orphan(child);
        } else { let _ = child.kill(); let _ = child.wait(); }
        return Err(LspError::Unavailable { message });
    };
    let inner = Arc::new(StdioInner {
        approval: approval.as_ref().map(|(approval, _)| Arc::clone(approval)),
        language_id: language_id.clone(),
        lsp_language_id,
        source_name: source.clone(),
        workspace_root,
        timeout,
        transport: Mutex::new(Transport {
            writer: Some(stdin),
            pending: HashMap::new(),
            cancel_keys: HashMap::new(),
            next_id: 1,
            closed: false,
        }),
        capabilities: RwLock::new(None),
        events: Arc::clone(&events),
        documents: Mutex::new(HashMap::new()),
        diagnostics: Mutex::new(HashMap::new()),
        reference_searches: Mutex::new(ReferenceSearchCache::new()),
        pull_queue: Mutex::new(PullQueue::new()),
        pull_notify: Condvar::new(),
        pull_worker: Mutex::new(None),
        child: Mutex::new(Some(child)),
        reader: Mutex::new(None),
        shutdown_started: AtomicBool::new(false),
        shutdown_requested: AtomicBool::new(false),
        failed_reported: AtomicBool::new(false),
        closed_reported: AtomicBool::new(false),
    });
    if let Some((approval, _)) = approval
        && !approval.attach(&inner)
    {
        inner.abort();
        return Err(LspError::Unavailable {
            message: "TypeScript approval was revoked during spawn".to_owned(),
        });
    }
    let reader_inner = Arc::clone(&inner);
    match thread::Builder::new()
        .name(format!("mink-lsp-{language_id}-reader"))
        .spawn(move || run_reader(reader_inner, stdout))
    {
        Ok(handle) => {
            if let Ok(mut guard) = inner.reader.lock() {
                *guard = Some(handle);
            }
        }
        Err(error) => {
            let message = format!("Could not start {source} language server reader: {error}");
            inner.report_failure(&message);
            inner.abort();
            return Err(LspError::Unavailable { message });
        }
    }

    let root_uri = file_uri(&inner.workspace_root);
    let workspace_name = inner
        .workspace_root
        .file_name()
        .map(|name| name.to_string_lossy().into_owned());
    let params = initialize_params(Some(&root_uri), workspace_name.as_deref());
    // Server startup and indexing can take longer than a single caret request;
    // keep a sensible floor so short request timeouts do not abort startup.
    let initialize_timeout = timeout.max(Duration::from_secs(5));
    let result = match inner.send_request("initialize", params, None, initialize_timeout) {
        Ok(result) => result,
        Err(error) => {
            let message = format!("Could not initialize {source} language server: {error}");
            inner.report_failure(&message);
            inner.abort();
            return Err(LspError::Unavailable { message });
        }
    };
    let capabilities = match LanguageCapabilities::from_initialize(result, 1) {
        Ok(capabilities) => capabilities,
        Err(error) => {
            let message = format!("Invalid {source} initialize result: {error}");
            inner.report_failure(&message);
            inner.abort();
            return Err(LspError::Unavailable { message });
        }
    };
    let pull_enabled = capabilities.supports_pull_diagnostics();
    *inner
        .capabilities
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(capabilities);
    if let Err(error) = inner.send_notification("initialized", json!({})) {
        let message = format!("Could not notify {source} language server: {error}");
        inner.report_failure(&message);
        inner.abort();
        return Err(LspError::Unavailable { message });
    }
    if pull_enabled {
        let pull_inner = Arc::clone(&inner);
        if let Ok(handle) = thread::Builder::new()
            .name(format!("mink-lsp-{language_id}-diag-pull"))
            .spawn(move || run_pull_diagnostics(pull_inner))
            && let Ok(mut guard) = inner.pull_worker.lock()
        {
            *guard = Some(handle);
        }
    }
    if inner.approval.is_none() {
        inner.events.status(STATE_READY, &format!("{source} language server ready"), 0, 0);
    }
    Ok(inner)
}

fn empty_completion() -> CompletionResult {
    CompletionResult {
        items: Vec::new(),
        is_incomplete: false,
    }
}

fn request_failed(message: String) -> LspError {
    LspError::RequestFailed { message }
}

fn default_cancel_key(method: &str, path: &Path) -> String {
    format!("{method}|{}", path.display())
}

fn build_targets<F>(
    cache: &mut SourceCache<'_, F>,
    raw: Vec<RawLocation>,
    workspace_root: &Path,
) -> (Vec<NavigationTarget>, bool)
where
    F: Fn(&Path) -> Option<(Arc<String>, i64)>,
{
    let (raw, truncated) = dedupe_locations(raw);
    let mut targets = Vec::with_capacity(raw.len());
    for location in raw {
        let path_string = location
            .path
            .as_ref()
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_default();
        let (preview, containing, project, project_path, document_version, is_open) =
            if let Some(path) = &location.path {
                let line = location.selection_range.start.line;
                let preview = cache.preview_at(path, line);
                let containing =
                    cache.containing_type_at(path, line, location.selection_range.end.character);
                let (project, project_path) = cache.project_for(path, Some(workspace_root));
                let (version, open) = cache
                    .document(path)
                    .map_or((0, false), |document| (document.version, document.is_open));
                (preview, containing, project, project_path, version, open)
            } else {
                (
                    String::new(),
                    String::new(),
                    String::new(),
                    String::new(),
                    0,
                    false,
                )
            };
        let identity = if path_string.is_empty() {
            location.uri.clone()
        } else {
            path_string.clone()
        };
        let id = format!(
            "{}#{}-{}:{}-{}",
            identity,
            location.selection_range.start.line,
            location.selection_range.start.character,
            location.selection_range.end.line,
            location.selection_range.end.character
        );
        targets.push(NavigationTarget {
            id,
            uri: location.uri,
            path: path_string,
            range: location.range,
            selection_range: location.selection_range,
            origin_selection_range: location.origin_selection_range,
            preview,
            containing_type: containing,
            project,
            project_path,
            document_version,
            is_open,
        });
    }
    (targets, truncated)
}

fn unsupported_navigation_message(source: &str, operation: NavigationOperation) -> String {
    match operation {
        NavigationOperation::Definition => {
            format!("Go to definition is not supported by the {source} language server")
        }
        NavigationOperation::Implementation => {
            format!("Find implementations is not supported by the {source} language server")
        }
        NavigationOperation::TypeDefinition => {
            format!("Go to type definition is not supported by the {source} language server")
        }
    }
}

fn unsupported_reference_page(query: ReferenceQuery, source: &str) -> ReferenceSearchPage {
    ReferenceSearchPage {
        search_id: String::new(),
        query,
        status: ReferenceSearchStatus::Unsupported,
        message: format!("Find references is not supported by the {source} language server"),
        groups: Vec::new(),
        rows_on_page: 0,
        total_rows: 0,
        total_groups: 0,
        has_more: false,
        next_offset: None,
        truncated: false,
    }
}

fn parse_text_edits(value: &Value) -> Result<Vec<TextEdit>, LspError> {
    match value {
        Value::Null => Ok(Vec::new()),
        Value::Array(_) => serde_json::from_value::<Vec<TextEdit>>(value.clone())
            .map_err(|_| request_failed("Invalid formatting response".to_string())),
        _ => Err(request_failed("Invalid formatting response".to_string())),
    }
}

fn validate_rename_target(name: &str) -> Result<(), LspError> {
    if name.trim().is_empty() {
        return Err(request_failed(
            "Invalid rename target: name must not be empty".to_string(),
        ));
    }
    if name.chars().any(|ch| ch.is_whitespace() || ch.is_control()) {
        return Err(request_failed(
            "Invalid rename target: name contains whitespace or control characters".to_string(),
        ));
    }
    Ok(())
}

#[derive(Clone)]
struct ProposalSnapshot {
    text: Arc<String>,
    version: i64,
}

/// Snapshot store used to validate `WorkspaceEdit` results. Open documents
/// come from the session; unopened workspace files are read lazily at version 0.
struct ProposalStore {
    documents: HashMap<PathBuf, ProposalSnapshot>,
    workspace_root: PathBuf,
}

impl ProposalStore {
    fn from_open(open: HashMap<PathBuf, (Arc<String>, i64)>, workspace_root: PathBuf) -> Self {
        Self {
            documents: open
                .into_iter()
                .map(|(path, (text, version))| (path, ProposalSnapshot { text, version }))
                .collect(),
            workspace_root,
        }
    }

    fn insert(&mut self, path: PathBuf, text: Arc<String>, version: i64) {
        self.documents
            .insert(path, ProposalSnapshot { text, version });
    }

    fn load_destinations<'a>(
        &mut self,
        uris: impl Iterator<Item = &'a str>,
    ) -> Result<(), ProposalError> {
        let workspace = self.workspace_root.canonicalize().ok();
        let mut destinations: HashMap<PathBuf, String> = HashMap::new();
        for uri in uris {
            let unavailable = || ProposalError::DocumentNotSynced {
                uri: uri.to_string(),
            };
            let path = uri_path(uri).ok_or_else(unavailable)?;
            let canonical = path.canonicalize().unwrap_or_else(|_| path.clone());
            if let Some(previous) = destinations.insert(canonical.clone(), uri.to_string())
                && previous != uri
            {
                return Err(unavailable());
            }
            if self.documents.contains_key(&path)
                || self
                    .documents
                    .keys()
                    .any(|key| key.canonicalize().ok().as_ref() == Some(&canonical))
            {
                continue;
            }
            if !workspace
                .as_ref()
                .is_some_and(|root| canonical.starts_with(root))
                || !canonical.is_file()
            {
                return Err(unavailable());
            }
            let text = std::fs::read_to_string(&canonical).map_err(|_| unavailable())?;
            self.documents.insert(
                path,
                ProposalSnapshot {
                    text: Arc::new(text),
                    version: 0,
                },
            );
        }
        Ok(())
    }
}

impl DocumentSnapshots for ProposalStore {
    fn synced_document(&self, uri: &str) -> Option<SyncedDocument<'_>> {
        let path = uri_path(uri)?;
        if let Some(document) = self.documents.get(&path) {
            return Some(SyncedDocument {
                version: document.version,
                text: document.text.as_str(),
            });
        }
        let canonical = path.canonicalize().ok()?;
        let document = self.documents.iter().find_map(|(key, doc)| {
            (key.canonicalize().ok().as_ref() == Some(&canonical)).then_some(doc)
        })?;
        Some(SyncedDocument {
            version: document.version,
            text: document.text.as_str(),
        })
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

/// Generic stdio language-server backend.
pub struct StdioLspBackend {
    inner: Arc<StdioInner>,
    authorization: Option<Arc<DocumentAuthorization>>,
    owns_process: bool,
}

impl StdioLspBackend {
    pub(super) fn publish_ready(&self) {
        self.inner.events.status(STATE_READY, "TypeScript language server ready", 0, 0);
    }
    pub(super) fn open_approved(
        language: &str,
        workspace_root: &Path,
        program: PathBuf,
        approval: Arc<LaunchApproval>,
        validate: impl Fn() -> bool,
    ) -> Result<Arc<Self>, LspError> {
        let listener: Arc<dyn LanguageListener> = approval.clone();
        let inner = start_inner(
            language,
            workspace_root.to_path_buf(),
            StdioLaunch {
                program,
                args: vec!["--lsp".to_owned(), "--stdio".to_owned()],
            },
            DEFAULT_STDIO_TIMEOUT,
            listener,
            Some((approval, &validate)),
        )?;
        Ok(Arc::new(Self { inner, authorization: None, owns_process: true }))
    }
    /// Open a session using the process environment for tool lookup.
    pub fn open(
        language: &str,
        workspace_root: &Path,
        tools_dir: Option<&Path>,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        Self::open_for_file(language, workspace_root, None, tools_dir, listener)
    }

    /// Open a session with an optional initial file path (used by SQL dialect
    /// routing to detect `.pgsql` / `.psql`).
    pub fn open_for_file(
        language: &str,
        workspace_root: &Path,
        file_path: Option<&Path>,
        tools_dir: Option<&Path>,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        Self::open_with_timeout_for_file(
            language,
            workspace_root,
            file_path,
            tools_dir,
            DEFAULT_STDIO_TIMEOUT,
            listener,
        )
    }

    /// Open a session with an explicit request timeout (tests and callers with
    /// a bounded deadline).
    pub fn open_with_timeout(
        language: &str,
        workspace_root: &Path,
        tools_dir: Option<&Path>,
        timeout: Duration,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        Self::open_with_timeout_for_file(
            language,
            workspace_root,
            None,
            tools_dir,
            timeout,
            listener,
        )
    }

    /// Open a session with an optional initial file path and explicit request
    /// timeout.
    pub fn open_with_timeout_for_file(
        language: &str,
        workspace_root: &Path,
        file_path: Option<&Path>,
        tools_dir: Option<&Path>,
        timeout: Duration,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        let launch = match resolve_launch(language, workspace_root, file_path, tools_dir) {
            Ok(launch) => launch,
            Err(message) => {
                if is_typescript(language) {
                    return Err(LspError::Unavailable { message });
                }
                let source = source_name(language);
                listener.status(
                    STATE_LOADING.to_string(),
                    format!("Starting {source} language server"),
                    0,
                    0,
                );
                listener.status(STATE_FAILED.to_string(), message.clone(), 0, 0);
                return Err(LspError::Unavailable { message });
            }
        };
        let inner = start_inner(
            language,
            workspace_root.to_path_buf(),
            launch,
            timeout,
            listener,
            None,
        )?;
        Ok(Arc::new(Self { inner, authorization: None, owns_process: true }))
    }

    /// Open a session from an explicit launch description.
    pub fn open_with_launch(
        language: &str,
        workspace_root: &Path,
        launch: StdioLaunch,
        timeout: Duration,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        if is_typescript(language) {
            return Err(LspError::Unavailable { message: "TypeScript explicit launches require an approved document selection".to_owned() });
        }
        let inner = start_inner(
            language,
            workspace_root.to_path_buf(),
            launch,
            timeout,
            listener,
            None,
        )?;
        Ok(Arc::new(Self { inner, authorization: None, owns_process: true }))
    }

    fn request(
        &self,
        method: &str,
        params: Value,
        cancel_key: Option<String>,
        timeout: Duration,
    ) -> Result<Value, LspError> {
        let cancel_key = cancel_key.map(|key| self.authorization.as_ref().map_or_else(|| key.clone(),
            |authorization| format!("{}:{key}", authorization.permit.binding_id())));
        self.inner
            .send_request_authorized(method, params, cancel_key, timeout, self.authorization.as_ref())
            .map_err(request_failed)
    }

    fn formatting_capability(&self, name: &str) -> bool {
        let Some(capabilities) = self.inner.capabilities_snapshot() else {
            return false;
        };
        match capabilities
            .initialize
            .get("capabilities")
            .and_then(|caps| caps.get(name))
        {
            None | Some(Value::Null) => false,
            Some(Value::Bool(enabled)) => *enabled,
            Some(_) => true,
        }
    }

    fn resolve_navigation(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        operation: NavigationOperation,
        peek_context: Option<u32>,
    ) -> Result<(NavigationResult, Vec<PeekPreview>), LspError> {
        let origin = origin_from(path, text, version, position);
        let capabilities = self.inner.capabilities_snapshot();
        if !supports_operation(capabilities.as_ref(), operation) {
            return Ok((
                NavigationResult {
                    operation,
                    status: NavigationStatus::Unsupported,
                    message: unsupported_navigation_message(&self.inner.source_name, operation),
                    origin,
                    targets: Vec::new(),
                    truncated: false,
                },
                Vec::new(),
            ));
        }
        let method = method_for(operation);
        let params = navigation_params(&file_uri(path), position);
        let value = self.request(
            method,
            params,
            Some(default_cancel_key(method, path)),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        let raw = parse_locations(&value);
        let open = self.inner.open_documents_snapshot();
        let open_cb = |candidate: &Path| {
            open.get(candidate)
                .map(|(text, version)| (Arc::clone(text), *version))
        };
        let mut cache = SourceCache::new(&open_cb);
        let (targets, truncated) = build_targets(&mut cache, raw, &self.inner.workspace_root);
        if targets.is_empty() {
            return Ok((
                NavigationResult {
                    operation,
                    status: NavigationStatus::NotFound,
                    message: not_found_message(operation, &origin.name, position),
                    origin,
                    targets,
                    truncated: false,
                },
                Vec::new(),
            ));
        }
        let previews = match peek_context {
            Some(context) => targets
                .iter()
                .take(MAX_PEEK_PREVIEWS)
                .map(|target| cache.peek_preview(target, context))
                .collect(),
            None => Vec::new(),
        };
        Ok((
            NavigationResult {
                operation,
                status: NavigationStatus::Found,
                message: String::new(),
                origin,
                targets,
                truncated,
            },
            previews,
        ))
    }

    fn reference_page(&self, search_id: &str, offset: u32, page_size: u32) -> ReferenceSearchPage {
        let snapshot = {
            let cache = self.inner.lock_searches();
            cache
                .get(search_id)
                .map(|search| search.page_snapshot(offset, page_size))
        };
        let Some(snapshot) = snapshot else {
            return inactive_page(search_id);
        };
        let open = self.inner.open_documents_snapshot();
        let states: HashMap<String, (i64, bool)> = snapshot
            .documents
            .iter()
            .map(|document| {
                let open_now = open
                    .get(&document.path)
                    .map(|(text, version)| (Arc::clone(text), *version));
                (
                    document.document_id.clone(),
                    evaluate_staleness(document, open_now),
                )
            })
            .collect();
        build_page(search_id, snapshot, &states)
    }

    fn build_review(
        &self,
        mut store: ProposalStore,
        raw: &[RawDocumentEdit],
    ) -> Result<Vec<ReviewChange>, LspError> {
        store.load_destinations(
            raw.iter()
                .filter(|document| !document.edits.is_empty())
                .map(|document| document.uri.as_str()),
        )?;
        let proposal = build_proposal(raw, &store)?;
        let open = self.inner.open_documents_snapshot();
        for document in &proposal.documents {
            let Some(path) = uri_path(&document.uri) else {
                return Err(ProposalError::DocumentNotSynced {
                    uri: document.uri.clone(),
                }
                .into());
            };
            if let Some((text, current_version)) = open.get(&path) {
                if *current_version != document.version {
                    return Err(ProposalError::VersionMismatch {
                        uri: document.uri.clone(),
                        proposed: document.version,
                        current: *current_version,
                    }
                    .into());
                }
                if text.as_str() != document.before {
                    return Err(ProposalError::ContentChanged {
                        uri: document.uri.clone(),
                        version: document.version,
                    }
                    .into());
                }
            }
        }
        Ok(review_changes(proposal))
    }
}

impl Drop for StdioLspBackend {
    fn drop(&mut self) {
        if self.owns_process { self.inner.shutdown_now(); }
    }
}

impl LanguageBackend for StdioLspBackend {
    fn bind_typescript(&self, authorization: Arc<DocumentAuthorization>) -> Option<Arc<dyn LanguageBackend>> {
        if self.inner.shutdown_requested.load(Ordering::Acquire) || !authorization.current() { return None; }
        Some(Arc::new(Self { inner: Arc::clone(&self.inner), authorization: Some(authorization), owns_process: false }))
    }

    fn language_id(&self) -> &str {
        &self.inner.language_id
    }

    fn sync_document(&self, path: &Path, text: &str, version: i64) -> Result<(), LspError> {
        let wire_version = self.authorization.as_ref().map_or(version, |authorization| authorization.permit.revision as i64);
        let uri = file_uri(path);
        let incremental = self
            .inner
            .capabilities_snapshot()
            .is_some_and(|capabilities| capabilities.incremental_sync);
        let mut documents = self.inner.lock_documents();
        if let (Some(authorization), Some(document)) = (&self.authorization, documents.get(path)) {
            if document.text.as_str() != text && document.authorizations.iter()
                .any(|existing| !Arc::ptr_eq(existing, authorization) && existing.current()) {
                return Err(LspError::Unavailable { message: "Conflicting live views require reconciled document revisions".to_owned() });
            }
        }
        let message = match documents.get(path) {
            Some(document) => {
                let params = if incremental {
                    match compute_incremental_change(document.text.as_str(), text) {
                        Some((range, replacement)) => {
                            did_change_incremental_params(&uri, wire_version, range, replacement)
                        }
                        None => did_change_params(&uri, wire_version, text),
                    }
                } else {
                    did_change_params(&uri, wire_version, text)
                };
                Message::Notification {
                    method: LSP_METHOD_DID_CHANGE.to_string(),
                    params,
                }
            }
            None => {
                let language_id = self.inner.document_lsp_language_id(path);
                Message::Notification {
                    method: LSP_METHOD_DID_OPEN.to_string(),
                    params: json!({
                        "textDocument": {
                            "uri": uri,
                            "languageId": language_id,
                            "version": wire_version,
                            "text": text
                        }
                    }),
                }
            }
        };
        self.inner
            .write_authorized(&message, self.authorization.as_ref())
            .map_err(request_failed)?;
        let mut authorizations = documents.get(path).map(|document| document.authorizations.clone()).unwrap_or_default();
        authorizations.retain(|authorization| authorization.current());
        if let Some(authorization) = &self.authorization {
            if !authorizations.iter().any(|existing| Arc::ptr_eq(existing, authorization)) { authorizations.push(Arc::clone(authorization)); }
        }
        documents.insert(
            path.to_path_buf(),
            OpenDocument {
                authorizations, wire_version,
                text: Arc::new(text.to_string()),
                version,
            },
        );
        drop(documents);
        self.inner.schedule_pull_diagnostics(path, version);
        Ok(())
    }

    fn close_document(&self, path: &Path) -> Result<(), LspError> {
        let mut documents = self.inner.lock_documents();
        let Some(_) = documents.get(path) else {
            return Ok(());
        };
        if let Some(authorization) = &self.authorization {
            if let Some(document) = documents.get_mut(path) {
                // A captured handle may only retire its own installed slot, never a later rebind.
                if !document.authorizations.iter().any(|candidate| Arc::ptr_eq(candidate, authorization)) { return Ok(()); }
                document.authorizations.retain(|candidate| !Arc::ptr_eq(candidate, authorization) && candidate.current());
                if !document.authorizations.is_empty() { return Ok(()); }
            }
        }
        let uri = file_uri(path);
        let message = Message::Notification {
            method: LSP_METHOD_DID_CLOSE.to_string(),
            params: did_close_params(&uri),
        };
        self.inner
            .write_message(&message)
            .map_err(request_failed)?;
        documents.remove(path);
        drop(documents);
        self.inner.lock_diagnostics().remove(path);
        self.inner.cancel_pull_diagnostics(path);
        Ok(())
    }

    fn completion(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        reason: CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_completion())
        {
            return Ok(empty_completion());
        }
        let params = completion_params(&file_uri(path), position, reason);
        let value = self.request(
            LSP_METHOD_COMPLETION,
            params,
            Some(format!("completion|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        Ok(parse_completion(&value, text, position))
    }

    fn resolve_completion(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        data: &str,
    ) -> Result<CompletionItem, LspError> {
        let params: Value =
            serde_json::from_str(data).map_err(|_| request_failed("Invalid completion".into()))?;
        let result = self.request(
            LSP_METHOD_COMPLETION_RESOLVE,
            params,
            Some(default_cancel_key(LSP_METHOD_COMPLETION_RESOLVE, path)),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        let mut item = parse_completion(&Value::Array(vec![result]), text, Position::new(0, 0))
            .items
            .pop()
            .ok_or_else(|| request_failed("Invalid resolved completion".into()))?;
        item.resolve_data = None;
        Ok(item)
    }

    fn signature_help(
        &self,
        path: &Path,
        _text: &str,
        version: i64,
        position: Position,
    ) -> Result<Option<SignatureHelp>, LspError> {
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_signature_help())
        {
            return Ok(None);
        }
        let params = hover_params(&file_uri(path), position);
        let value = self.request(
            LSP_METHOD_SIGNATURE_HELP,
            params,
            Some(format!("signature|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        Ok(parse_signature_help(&value))
    }

    fn hover(
        &self,
        path: &Path,
        _text: &str,
        version: i64,
        position: Position,
    ) -> Result<HoverResult, LspError> {
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_hover())
        {
            return Ok(HoverResult {
                contents: String::new(),
                range: None,
            });
        }
        let params = hover_params(&file_uri(path), position);
        let value = self.request(
            LSP_METHOD_HOVER,
            params,
            Some(format!("hover|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        Ok(parse_hover(&value).into())
    }

    fn find_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        self.resolve_navigation(
            path,
            text,
            version,
            position,
            NavigationOperation::Definition,
            None,
        )
        .map(|(result, _)| result)
    }

    fn find_implementations(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        self.resolve_navigation(
            path,
            text,
            version,
            position,
            NavigationOperation::Implementation,
            None,
        )
        .map(|(result, _)| result)
    }

    fn find_type_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError> {
        self.resolve_navigation(
            path,
            text,
            version,
            position,
            NavigationOperation::TypeDefinition,
            None,
        )
        .map(|(result, _)| result)
    }

    fn peek_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        let (navigation, previews) = self.resolve_navigation(
            path,
            text,
            version,
            position,
            NavigationOperation::Definition,
            Some(context_lines),
        )?;
        let truncated = navigation.truncated
            || navigation.targets.len() > previews.len()
            || previews.iter().any(|preview| preview.truncated);
        Ok(PeekResult {
            navigation,
            previews,
            truncated,
        })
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
        let (symbol, range) = identifier_at(text, position);
        let query = ReferenceQuery {
            path: path.to_string_lossy().into_owned(),
            document_version: version,
            position,
            symbol,
            range,
            include_declaration,
            scope: "workspace".to_string(),
        };
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_references())
        {
            return Ok(unsupported_reference_page(query, &self.inner.source_name));
        }
        let mut params = references_params(position, include_declaration);
        params["textDocument"] = json!({ "uri": file_uri(path) });
        let value = self.request(
            LSP_METHOD_REFERENCES,
            params,
            Some(format!("references|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        let open = self.inner.open_documents_snapshot();
        let open_cb = |candidate: &Path| {
            open.get(candidate)
                .map(|(text, version)| (Arc::clone(text), *version))
        };
        let mut cache = SourceCache::new(&open_cb);
        let stored = prepare_reference_search(&value, query, &mut cache);
        let search_id = self.inner.lock_searches().insert(stored);
        Ok(self.reference_page(&search_id, 0, page_size))
    }

    fn next_reference_page(
        &self,
        search_id: &str,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        Ok(self.reference_page(search_id, offset, page_size))
    }

    fn cancel_reference_search(&self, search_id: &str) -> bool {
        self.inner.lock_searches().cancel(search_id)
    }

    fn validate_reference_search(
        &self,
        search_id: &str,
    ) -> Result<ReferenceSearchValidation, LspError> {
        let documents = {
            let cache = self.inner.lock_searches();
            match cache.documents(search_id) {
                Some((true, _)) => {
                    return Err(request_failed("Reference search is cancelled".to_string()));
                }
                Some((false, documents)) => documents,
                None => {
                    return Err(request_failed(
                        "Reference search is no longer active".to_string(),
                    ));
                }
            }
        };
        let open = self.inner.open_documents_snapshot();
        Ok(validation_from(search_id, &documents, |path| {
            open.get(path)
                .map(|(text, version)| (Arc::clone(text), *version))
        }))
    }

    fn quick_actions(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        diagnostics: &[LanguageDiagnostic],
    ) -> Result<Vec<QuickAction>, LspError> {
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_code_actions())
        {
            return Ok(Vec::new());
        }
        let context_diagnostics = if diagnostics.is_empty() {
            Value::Array(Vec::new())
        } else if let Some(raw) = self
            .inner
            .cached_raw_diagnostics_at(path, version, position)
        {
            Value::Array(raw)
        } else {
            let converted: Vec<Diagnostic> = diagnostics
                .iter()
                .filter_map(|diagnostic| to_lsp_diagnostic(diagnostic, position))
                .collect();
            serde_json::to_value(converted).unwrap_or_else(|_| Value::Array(Vec::new()))
        };
        let mut context = serde_json::Map::new();
        context.insert("diagnostics".to_string(), context_diagnostics);
        if capabilities
            .as_ref()
            .is_some_and(LanguageCapabilities::supports_source_code_actions)
        {
            context.insert(
                "only".to_string(),
                json!(["quickfix", "refactor", "source"]),
            );
        }
        let params = json!({
            "textDocument": { "uri": file_uri(path) },
            "range": {
                "start": { "line": position.line, "character": position.character },
                "end": { "line": position.line, "character": position.character }
            },
            "context": Value::Object(context),
        });
        let value = self.request(
            LSP_METHOD_CODE_ACTION,
            params,
            Some(format!("code_actions|{}", path.display())),
            self.inner.timeout,
        )?;
        let list = parse_code_actions(&value, path, version, position);
        self.inner.check_current(path, version)?;
        let can_resolve = capabilities
            .as_ref()
            .is_some_and(LanguageCapabilities::supports_code_action_resolve);
        let mut open_snapshot: Option<HashMap<PathBuf, (Arc<String>, i64)>> = None;
        let mut ranked: Vec<(u8, QuickAction)> = Vec::new();
        for action in list.actions {
            if action.is_disabled() || action.is_command {
                continue;
            }
            let Some(payload) = action.resolve_data else {
                continue;
            };
            let kind_str = action.kind.as_deref().unwrap_or("");
            let is_source = kind_str == "source" || kind_str.starts_with("source.");
            if is_source {
                let Ok(action_json) = serde_json::from_str::<Value>(&payload) else {
                    continue;
                };
                if action_json["edit"].is_null() {
                    if !can_resolve {
                        continue;
                    }
                } else {
                    let Ok(resolved) = classify_resolved_action(&action_json) else {
                        continue;
                    };
                    let snapshot = open_snapshot.get_or_insert_with(|| {
                        let mut map = self.inner.open_documents_snapshot();
                        map.insert(path.to_path_buf(), (Arc::new(text.to_owned()), version));
                        map
                    });
                    let store = ProposalStore::from_open(
                        snapshot.clone(),
                        self.inner.workspace_root.clone(),
                    );
                    let Ok(changes) = self.build_review(store, &resolved.edits) else {
                        continue;
                    };
                    if changes.is_empty() || changes.iter().all(|c| c.before == c.after) {
                        continue;
                    }
                }
            }
            let is_quickfix = kind_str == "quickfix" || kind_str.starts_with("quickfix.");
            let is_refactor = kind_str == "refactor" || kind_str.starts_with("refactor.");
            let priority = if action.is_preferred && is_quickfix {
                0
            } else if is_quickfix || kind_str.is_empty() {
                1
            } else if is_refactor {
                2
            } else if is_source {
                3
            } else {
                4
            };
            ranked.push((
                priority,
                QuickAction {
                    title: action.title,
                    description: action.kind.unwrap_or_default(),
                    payload,
                },
            ));
        }
        ranked.sort_by_key(|(priority, _)| *priority);
        Ok(ranked.into_iter().map(|(_, action)| action).collect())
    }

    fn review_action(&self, path: &Path, payload: &str) -> Result<Vec<ReviewChange>, LspError> {
        let (text, version) = self.inner.document_state(path)?;
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_code_actions())
        {
            return Err(request_failed(format!(
                "Code actions are not supported by the {} language server",
                self.inner.source_name
            )));
        }
        let action: Value = serde_json::from_str(payload)
            .map_err(|error| request_failed(format!("Invalid code action payload: {error}")))?;
        if !action.is_object() {
            return Err(request_failed(
                "Invalid code action payload: expected an object".to_string(),
            ));
        }
        let resolved = if !action["edit"].is_null()
            || !action["command"].is_null()
            || !action["disabled"].is_null()
        {
            action.clone()
        } else {
            let params = code_action_resolve_params(&action);
            self.request(
                LSP_METHOD_CODE_ACTION_RESOLVE,
                params,
                Some(format!("code_action_resolve|{}", path.display())),
                self.inner.timeout,
            )?
        };
        self.inner.check_current(path, version)?;
        let resolved = classify_resolved_action(&resolved)
            .map_err(|error| request_failed(error.to_string()))?;
        let mut store = ProposalStore::from_open(
            self.inner.open_documents_snapshot(),
            self.inner.workspace_root.clone(),
        );
        store.insert(path.to_path_buf(), text, version);
        self.build_review(store, &resolved.edits)
    }

    fn rename_placeholder(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<String, LspError> {
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_rename())
        {
            return Err(request_failed(format!(
                "Rename is not supported by the {} language server",
                self.inner.source_name
            )));
        }
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| capabilities.supports_prepare_rename())
        {
            let params = prepare_rename_params(&file_uri(path), position);
            let value = self.request(
                LSP_METHOD_PREPARE_RENAME,
                params,
                Some(format!("prepare_rename|{}", path.display())),
                self.inner.timeout,
            )?;
            self.inner.check_current(path, version)?;
            let prepared = parse_prepare_rename(&value)
                .map_err(|error| request_failed(error.to_string()))?;
            if !prepared.placeholder.is_empty() {
                return Ok(prepared.placeholder);
            }
            let lines = LineIndex::new(text);
            let start = lines.resolve(prepared.range.start).map_err(|error| {
                request_failed(format!("Invalid rename placeholder range: {error}"))
            })?;
            let end = lines.resolve(prepared.range.end).map_err(|error| {
                request_failed(format!("Invalid rename placeholder range: {error}"))
            })?;
            return Ok(text.get(start..end).unwrap_or_default().to_string());
        }
        let (name, _) = identifier_at(text, position);
        if name.is_empty() {
            return Err(request_failed(
                "No renameable symbol at the requested position".to_string(),
            ));
        }
        Ok(name)
    }

    fn review_rename(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        new_name: &str,
    ) -> Result<Vec<ReviewChange>, LspError> {
        validate_rename_target(new_name)?;
        let capabilities = self.inner.capabilities_snapshot();
        if capabilities
            .as_ref()
            .is_some_and(|capabilities| !capabilities.supports_rename())
        {
            return Err(request_failed(format!(
                "Rename is not supported by the {} language server",
                self.inner.source_name
            )));
        }
        let params = rename_params(&file_uri(path), position, new_name);
        let value = self.request(
            LSP_METHOD_RENAME,
            params,
            Some(format!("rename|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        let raw = parse_workspace_edit(&value)
            .map_err(|error| request_failed(error.to_string()))?;
        let mut store = ProposalStore::from_open(
            self.inner.open_documents_snapshot(),
            self.inner.workspace_root.clone(),
        );
        store.insert(path.to_path_buf(), Arc::new(text.to_owned()), version);
        self.build_review(store, &raw)
    }

    fn review_format(
        &self,
        path: &Path,
        text: &str,
        version: i64,
    ) -> Result<Vec<ReviewChange>, LspError> {
        if !self.formatting_capability("documentFormattingProvider") {
            return Ok(Vec::new());
        }
        let params = json!({
            "textDocument": { "uri": file_uri(path) },
            "options": { "tabSize": 4, "insertSpaces": true }
        });
        let value = self.request(
            "textDocument/formatting",
            params,
            Some(format!("format|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        let edits = parse_text_edits(&value)?;
        if edits.is_empty() {
            return Ok(Vec::new());
        }
        let mut store = ProposalStore::from_open(
            self.inner.open_documents_snapshot(),
            self.inner.workspace_root.clone(),
        );
        store.insert(path.to_path_buf(), Arc::new(text.to_owned()), version);
        let raw = vec![RawDocumentEdit::new(file_uri(path), Some(version), edits)];
        self.build_review(store, &raw)
    }

    fn review_format_selection(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let point = |position: Position| (position.line, position.character);
        if point(range.start) >= point(range.end) {
            return Ok(Vec::new());
        }
        if !self.formatting_capability("documentRangeFormattingProvider") {
            return Ok(Vec::new());
        }
        let params = json!({
            "textDocument": { "uri": file_uri(path) },
            "range": range,
            "options": { "tabSize": 4, "insertSpaces": true }
        });
        let value = self.request(
            "textDocument/rangeFormatting",
            params,
            Some(format!("format_selection|{}", path.display())),
            self.inner.timeout,
        )?;
        self.inner.check_current(path, version)?;
        let mut edits = parse_text_edits(&value)?;
        edits.retain(|edit| {
            point(range.start) <= point(edit.range.start)
                && point(edit.range.start) < point(range.end)
                && point(edit.range.end) <= point(range.end)
        });
        if edits.is_empty() {
            return Ok(Vec::new());
        }
        let mut store = ProposalStore::from_open(
            self.inner.open_documents_snapshot(),
            self.inner.workspace_root.clone(),
        );
        store.insert(path.to_path_buf(), Arc::new(text.to_owned()), version);
        let raw = vec![RawDocumentEdit::new(file_uri(path), Some(version), edits)];
        self.build_review(store, &raw)
    }

    fn validate_review(&self, changes: Vec<ReviewChange>) -> Result<(), LspError> {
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
        let mut store = ProposalStore::from_open(
            self.inner.open_documents_snapshot(),
            self.inner.workspace_root.clone(),
        );
        store.load_destinations(proposal.affected_uris())?;
        proposal.revalidate(&store)?;
        Ok(())
    }

    fn shutdown(&self) {
        self.inner.shutdown_now();
    }
}
