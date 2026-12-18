//! Language session state: open-document versions, bounded pending requests,
//! deadlines, cancellation, generations, text sync, and restart replay.
//!
//! The session is protocol state independent of process I/O: production feeds
//! it every frame from the Roslyn transport, while tests feed scripted fake
//! server frames with explicit `Instant` values.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use serde::Deserialize;
use serde_json::{Value, json};

use super::capabilities::{
    LSP_METHOD_CANCEL_REQUEST, LSP_METHOD_CODE_ACTION, LSP_METHOD_CODE_ACTION_RESOLVE,
    LSP_METHOD_COMPLETION, LSP_METHOD_COMPLETION_RESOLVE, LSP_METHOD_DEFINITION,
    LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_CHANGE, LSP_METHOD_DID_CLOSE, LSP_METHOD_DID_OPEN,
    LSP_METHOD_EXECUTE_COMMAND, LSP_METHOD_HOVER, LSP_METHOD_IMPLEMENTATION, LSP_METHOD_INITIALIZE,
    LSP_METHOD_PUBLISH_DIAGNOSTICS, LSP_METHOD_REFERENCES, LSP_METHOD_SIGNATURE_HELP,
    LSP_METHOD_TYPE_DEFINITION, LanguageCapabilities, MAX_PENDING_REQUESTS,
};
use super::protocol::Message;
use super::requests::{
    Diagnostic, compute_incremental_change, did_change_incremental_params, did_change_params,
    did_close_params, did_open_params, file_uri, uri_path,
};

fn is_csharp_path(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("cs"))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpenDocument {
    pub uri: String,
    pub version: i64,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq)]
pub enum SessionNotification {
    Diagnostics {
        path: PathBuf,
        version: Option<i64>,
        diagnostics: Vec<Diagnostic>,
    },
}

/// One publishable set from a pull-diagnostics report.
#[derive(Debug, Clone, PartialEq)]
pub struct PullPublish {
    pub path: PathBuf,
    pub version: Option<i64>,
    pub diagnostics: Vec<Diagnostic>,
}

/// The primary document a diagnostics-pull response belongs to.
#[derive(Debug, Clone, PartialEq)]
pub struct PullAnswer {
    pub primary: PathBuf,
    pub reports: Vec<PullPublish>,
}

#[derive(Debug, Clone)]
pub struct RequestSpec {
    pub path: PathBuf,
    pub text: String,
    pub version: i64,
    pub method: String,
    pub params: Value,
    pub timeout: Duration,
    /// Requests sharing this key belong to one interactive workflow. `None`
    /// uses `method + document`, which is the normal request default.
    pub cancel_key: Option<String>,
    /// True for the request that starts/replaces a workflow. Sibling resolves
    /// set false so they can run in parallel under the same key.
    pub supersede: bool,
    pub reply: mpsc::Sender<Result<Value, String>>,
}

#[derive(Debug)]
struct PendingRequest {
    generation: u64,
    method: String,
    cancel_key: String,
    path: Option<PathBuf>,
    version: Option<i64>,
    deadline: Instant,
    reply: mpsc::Sender<Result<Value, String>>,
}

/// Protocol state independent of process I/O: open-document versions, bounded
/// pending requests, deadlines, cancellation and session generations.
#[derive(Default)]
pub struct LanguageSession {
    next_id: i64,
    generation: u64,
    capabilities: Option<LanguageCapabilities>,
    documents: BTreeMap<PathBuf, OpenDocument>,
    pending: BTreeMap<i64, PendingRequest>,
    /// Last `resultId` per document from a pull-diagnostics full report,
    /// replayed as `previousResultId` so unchanged documents answer cheaply.
    diagnostic_results: BTreeMap<PathBuf, Option<String>>,
}

impl LanguageSession {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn generation(&self) -> u64 {
        self.generation
    }

    pub fn capabilities(&self) -> Option<&LanguageCapabilities> {
        self.capabilities.as_ref()
    }

    pub fn documents(&self) -> &BTreeMap<PathBuf, OpenDocument> {
        &self.documents
    }

    pub fn pending_count(&self) -> usize {
        self.pending.len()
    }

    /// Earliest deadline among pending requests, used by the worker to block
    /// until the next timeout instead of polling.
    pub fn next_deadline(&self) -> Option<Instant> {
        self.pending.values().map(|pending| pending.deadline).min()
    }

    pub fn begin_initialize(&mut self, params: Value) -> (i64, Message) {
        self.next_id += 1;
        let id = self.next_id;
        (
            id,
            Message::Request {
                id,
                method: LSP_METHOD_INITIALIZE.to_string(),
                params,
            },
        )
    }

    pub fn set_capabilities(&mut self, value: Value) -> Result<(), String> {
        self.capabilities = Some(LanguageCapabilities::from_initialize(
            value,
            self.generation,
        )?);
        Ok(())
    }

    /// Update the open-document record without emitting a stale-process frame.
    pub fn record_sync(&mut self, path: &Path, text: &str, version: i64) {
        let _ = self.sync_messages(path, text, version, false);
    }

    /// Record a close without emitting a stale-process frame.
    pub fn record_close(&mut self, path: &Path) {
        self.cancel_for_path(path, "Document closed");
        self.documents.remove(path);
    }

    /// Emit the authoritative open/change frame for a document update.
    pub fn sync(&mut self, path: &Path, text: &str, version: i64) -> Vec<Message> {
        self.sync_messages(path, text, version, false)
            .unwrap_or_default()
    }

    fn sync_messages(
        &mut self,
        path: &Path,
        text: &str,
        version: i64,
        reject_stale: bool,
    ) -> Result<Vec<Message>, String> {
        if !is_csharp_path(path) {
            return Err(format!(
                "C# language service ignores non-C# document {}",
                path.display()
            ));
        }
        let uri = file_uri(path);
        let Some(document) = self.documents.get_mut(path) else {
            let version = version.max(1);
            self.documents.insert(
                path.to_path_buf(),
                OpenDocument {
                    uri: uri.clone(),
                    version,
                    text: text.to_string(),
                },
            );
            return Ok(vec![Message::Notification {
                method: LSP_METHOD_DID_OPEN.to_string(),
                params: did_open_params(&uri, version, text),
            }]);
        };
        if version < document.version {
            if reject_stale {
                return Err(format!(
                    "Document changed before language request (request version {version}, current {})",
                    document.version
                ));
            }
            return Ok(vec![]);
        }
        if version == document.version && document.text != text {
            if reject_stale {
                return Err("Document text changed without advancing its version".into());
            }
            document.text = text.to_string();
            return Ok(vec![]);
        }
        if version == document.version {
            return Ok(vec![]);
        }
        // Roslyn negotiates incremental sync: send only the changed range so
        // large buffers never retransmit the full text on every keystroke.
        let incremental = self
            .capabilities
            .as_ref()
            .is_some_and(|capabilities| capabilities.incremental_sync);
        let change = if incremental {
            // `None` means the texts matched despite the newer version.
            compute_incremental_change(&document.text, text).map(|(range, inserted)| {
                did_change_incremental_params(&uri, version, range, inserted)
            })
        } else {
            Some(did_change_params(&uri, version, text))
        };
        document.version = version;
        document.text = text.to_string();
        Ok(change
            .into_iter()
            .map(|params| Message::Notification {
                method: LSP_METHOD_DID_CHANGE.to_string(),
                params,
            })
            .collect())
    }

    /// A dynamic `textDocument/diagnostic` registration enables pull
    /// diagnostics after initialize.
    pub fn enable_pull_diagnostics(&mut self) {
        if let Some(capabilities) = self.capabilities.as_mut() {
            capabilities.mark_pull_diagnostics_registered();
        }
    }

    /// A dynamic `textDocument/didChange` registration can enable incremental
    /// synchronization after initialize.
    pub fn set_incremental_sync(&mut self, incremental: bool) {
        if let Some(capabilities) = self.capabilities.as_mut() {
            capabilities.mark_incremental_sync(incremental);
        }
    }

    /// Submit one request. Same-method requests for the same document supersede
    /// each other so an older hover/completion can never overwrite a newer one.
    pub fn submit(&mut self, spec: RequestSpec, now: Instant) -> Vec<Message> {
        let reply = spec.reply.clone();
        match self.try_submit(spec, now) {
            Ok(messages) => messages,
            Err(error) => {
                let _ = reply.send(Err(error));
                vec![]
            }
        }
    }

    fn try_submit(&mut self, spec: RequestSpec, now: Instant) -> Result<Vec<Message>, String> {
        let mut out = self.sync_messages(&spec.path, &spec.text, spec.version, true)?;
        let cancel_key = spec
            .cancel_key
            .clone()
            .unwrap_or_else(|| format!("{}|{}", spec.method, spec.path.to_string_lossy()));
        if spec.supersede {
            let superseded: Vec<i64> = self
                .pending
                .iter()
                .filter(|(_, pending)| pending.cancel_key == cancel_key)
                .map(|(id, _)| *id)
                .collect();
            for id in superseded {
                if let Some(pending) = self.pending.remove(&id) {
                    out.push(cancel_request_message(id));
                    let _ = pending.reply.send(Err(format!(
                        "{} superseded by a newer request",
                        spec.method
                    )));
                }
            }
        }
        if self.pending.len() >= MAX_PENDING_REQUESTS {
            return Err(format!(
                "C# language request queue is full ({MAX_PENDING_REQUESTS} pending)"
            ));
        }

        self.next_id += 1;
        let id = self.next_id;
        let mut params = spec.params;
        if !matches!(
            spec.method.as_str(),
            LSP_METHOD_COMPLETION_RESOLVE
                | LSP_METHOD_CODE_ACTION_RESOLVE
                | LSP_METHOD_EXECUTE_COMMAND
        ) {
            params["textDocument"] = json!({ "uri": file_uri(&spec.path) });
        }
        if spec.method == LSP_METHOD_DIAGNOSTIC
            && let Some(Some(result_id)) = self.diagnostic_results.get(&spec.path)
        {
            params["previousResultId"] = json!(result_id);
        }
        // A new document normalizes version 0/negative to 1; guard against the
        // normalized current version rather than the caller's input.
        let current_version = self
            .documents
            .get(&spec.path)
            .map(|document| document.version)
            .unwrap_or(spec.version);
        self.pending.insert(
            id,
            PendingRequest {
                generation: self.generation,
                method: spec.method.clone(),
                cancel_key,
                path: Some(spec.path),
                version: Some(current_version),
                deadline: now + spec.timeout,
                reply: spec.reply,
            },
        );
        out.push(Message::Request {
            id,
            method: spec.method,
            params,
        });
        Ok(out)
    }

    /// Cancel one in-flight request and send `$/cancelRequest` on the wire.
    pub fn cancel(&mut self, id: i64) -> Vec<Message> {
        let Some(pending) = self.pending.remove(&id) else {
            return vec![];
        };
        let _ = pending
            .reply
            .send(Err("C# language request cancelled".into()));
        vec![cancel_request_message(id)]
    }

    /// Cancel every pending request in one workflow group and emit a wire
    /// `$/cancelRequest` for each, so a late server reply is dropped rather
    /// than reaching a caller that already moved on.
    pub fn cancel_group(&mut self, key: &str) -> Vec<Message> {
        let ids: Vec<i64> = self
            .pending
            .iter()
            .filter(|(_, pending)| pending.cancel_key == key)
            .map(|(id, _)| *id)
            .collect();
        let mut out = Vec::new();
        for id in ids {
            if let Some(pending) = self.pending.remove(&id) {
                out.push(cancel_request_message(id));
                let _ = pending
                    .reply
                    .send(Err("C# language request cancelled".into()));
            }
        }
        out
    }

    /// Expire requests whose deadline passed. A later response finds no pending
    /// entry and is dropped rather than counted as success.
    pub fn expire(&mut self, now: Instant) -> Vec<Message> {
        let expired: Vec<i64> = self
            .pending
            .iter()
            .filter(|(_, pending)| pending.deadline <= now)
            .map(|(id, _)| *id)
            .collect();
        let mut out = Vec::new();
        for id in expired {
            if let Some(pending) = self.pending.remove(&id) {
                out.push(cancel_request_message(id));
                let _ = pending
                    .reply
                    .send(Err(format!("C# {} timed out", pending.method)));
            }
        }
        out
    }

    /// Resolve a correlated response. Returns whether the frame belonged to a
    /// live request; late, cancelled, closed-document and stale-version replies
    /// are dropped or converted to an error before reaching the caller.
    pub fn complete(&mut self, id: i64, result: Result<Value, String>) -> bool {
        let Some(pending) = self.pending.remove(&id) else {
            return false;
        };
        if pending.generation != self.generation {
            let _ = pending
                .reply
                .send(Err("Language server generation changed".into()));
            return false;
        }
        let result = match pending.path.as_ref() {
            None => result,
            Some(path) => match self.documents.get(path) {
                None => Err("Document closed before the language response".into()),
                Some(document)
                    if pending
                        .version
                        .is_some_and(|version| document.version > version) =>
                {
                    Err(format!(
                        "Stale language response (current document version {})",
                        document.version
                    ))
                }
                Some(_) => result,
            },
        };
        let _ = pending.reply.send(result);
        true
    }

    /// Method name for an in-flight server request before `complete` consumes it.
    pub fn pending_method(&self, id: i64) -> Option<&str> {
        let pending = self.pending.get(&id)?;
        (pending.generation == self.generation).then_some(pending.method.as_str())
    }

    /// A usable semantic response for a still-current document, before
    /// `complete` removes its context. Syntax-only symbols and item resolve
    /// aren't readiness.
    pub fn semantic_response(&self, id: i64, result: &Value) -> Option<(PathBuf, i64, String)> {
        let pending = self.pending.get(&id)?;
        let usable = match pending.method.as_str() {
            LSP_METHOD_COMPLETION => result
                .as_array()
                .or_else(|| result["items"].as_array())
                .is_some_and(|items| !items.is_empty()),
            LSP_METHOD_SIGNATURE_HELP => result["signatures"]
                .as_array()
                .is_some_and(|items| !items.is_empty()),
            LSP_METHOD_HOVER => result
                .get("contents")
                .is_some_and(|value| !value.is_null() && value != ""),
            LSP_METHOD_DEFINITION
            | LSP_METHOD_IMPLEMENTATION
            | LSP_METHOD_TYPE_DEFINITION
            | LSP_METHOD_REFERENCES
            | LSP_METHOD_CODE_ACTION => {
                result.as_array().is_some_and(|items| !items.is_empty())
                    || result.get("uri").is_some()
            }
            _ => false,
        };
        let path = pending.path.as_ref()?;
        let version = pending.version?;
        (usable
            && pending.generation == self.generation
            && self.documents.get(path)?.version == version)
            .then(|| (path.clone(), version, pending.method.clone()))
    }

    /// Parse a live `textDocument/diagnostic` response before `complete`
    /// consumes it. A full report yields one `PullPublish` for the primary
    /// document and one per related document; an unchanged report publishes
    /// nothing. Either way the report's `resultId` is retained for the next
    /// pull. Stale, closed or superseded pulls answer `None` so their report
    /// can never reach the editor.
    pub fn take_diagnostic_pull(&mut self, id: i64, result: &Value) -> Option<PullAnswer> {
        let pending = self.pending.get(&id)?;
        if pending.method != LSP_METHOD_DIAGNOSTIC || pending.generation != self.generation {
            return None;
        }
        let path = pending.path.clone()?;
        let pending_version = pending.version;
        let document = self.documents.get(&path)?;
        if pending_version.is_some_and(|version| document.version > version) {
            return None;
        }
        let version = Some(document.version);
        let mut answer = PullAnswer {
            primary: path.clone(),
            reports: Vec::new(),
        };
        self.collect_pull_report(path, version, result, &mut answer.reports);
        Some(answer)
    }

    /// Fold one document-diagnostic report into publishable sets, retaining its
    /// resultId and following related documents.
    fn collect_pull_report(
        &mut self,
        path: PathBuf,
        version: Option<i64>,
        report: &Value,
        out: &mut Vec<PullPublish>,
    ) {
        let result_id = report["resultId"].as_str().map(str::to_string);
        self.diagnostic_results.insert(path.clone(), result_id);
        match report["kind"].as_str() {
            Some("full") => {
                let items: Vec<Diagnostic> =
                    serde_json::from_value(report["items"].clone()).unwrap_or_default();
                out.push(PullPublish {
                    path,
                    version,
                    diagnostics: items,
                });
                let Some(related) = report["relatedDocuments"].as_object() else {
                    return;
                };
                for (uri, related_report) in related {
                    let Some(related_path) = uri_path(uri) else {
                        continue;
                    };
                    let related_version = self
                        .documents
                        .get(&related_path)
                        .map(|document| document.version);
                    let related_id = related_report["resultId"].as_str().map(str::to_string);
                    self.diagnostic_results
                        .insert(related_path.clone(), related_id);
                    if related_report["kind"].as_str() == Some("full") {
                        let items: Vec<Diagnostic> =
                            serde_json::from_value(related_report["items"].clone())
                                .unwrap_or_default();
                        out.push(PullPublish {
                            path: related_path,
                            version: related_version,
                            diagnostics: items,
                        });
                    }
                }
            }
            Some("unchanged") => {}
            _ => {
                self.diagnostic_results.insert(path, None);
            }
        }
    }

    /// The document a live diagnostics pull belongs to, when the id is still
    /// pending a `textDocument/diagnostic` response.
    pub fn pending_diagnostics_pull(&self, id: i64) -> Option<PathBuf> {
        let pending = self.pending.get(&id)?;
        (pending.method == LSP_METHOD_DIAGNOSTIC)
            .then(|| pending.path.clone())
            .flatten()
    }

    /// Whether a diagnostics pull is currently awaiting a response for `path`.
    pub fn diagnostics_pull_in_flight(&self, path: &Path) -> bool {
        self.pending.values().any(|pending| {
            pending.method == LSP_METHOD_DIAGNOSTIC && pending.path.as_deref() == Some(path)
        })
    }

    /// Whether any non-diagnostics request awaits a server response. Pulls
    /// yield to these: the sidecar transport is serialized, and a diagnostics
    /// computation must never queue an interactive request behind it.
    pub fn has_interactive_pending(&self) -> bool {
        self.pending
            .values()
            .any(|pending| pending.method != LSP_METHOD_DIAGNOSTIC)
    }

    /// Cancel every in-flight diagnostics pull so an interactive request can
    /// use the transport at once. Returns the wire cancels and the cancelled
    /// document paths, so the caller can requeue those pulls for the next
    /// quiet window.
    pub fn cancel_pending_pulls(&mut self) -> (Vec<Message>, Vec<PathBuf>) {
        let ids: Vec<i64> = self
            .pending
            .iter()
            .filter(|(_, pending)| pending.method == LSP_METHOD_DIAGNOSTIC)
            .map(|(id, _)| *id)
            .collect();
        let mut cancels = Vec::new();
        let mut paths = Vec::new();
        for id in ids {
            if let Some(pending) = self.pending.remove(&id) {
                cancels.push(cancel_request_message(id));
                if let Some(path) = pending.path.filter(|path| !paths.contains(path)) {
                    paths.push(path);
                }
                let _ = pending
                    .reply
                    .send(Err("C# language request cancelled".into()));
            }
        }
        (cancels, paths)
    }

    pub fn close(&mut self, path: &Path) -> Vec<Message> {
        let mut out = self.cancel_for_path(path, "Document closed");
        self.diagnostic_results.remove(path);
        if let Some(document) = self.documents.remove(path) {
            out.push(Message::Notification {
                method: LSP_METHOD_DID_CLOSE.to_string(),
                params: did_close_params(&document.uri),
            });
        }
        out
    }

    fn cancel_for_path(&mut self, path: &Path, reason: &str) -> Vec<Message> {
        let ids: Vec<i64> = self
            .pending
            .iter()
            .filter(|(_, pending)| pending.path.as_deref() == Some(path))
            .map(|(id, _)| *id)
            .collect();
        let mut out = Vec::new();
        for id in ids {
            if let Some(pending) = self.pending.remove(&id) {
                out.push(cancel_request_message(id));
                let _ = pending.reply.send(Err(reason.to_string()));
            }
        }
        out
    }

    /// A workspace switch invalidates every pending result and document record
    /// for the old workspace. The caller may keep using the process only after
    /// re-initializing and replaying documents from the new workspace.
    pub fn workspace_changed(&mut self) -> Vec<Message> {
        let mut out = self.disconnect_messages("Workspace changed");
        self.diagnostic_results.clear();
        for document in self.documents.values() {
            out.push(Message::Notification {
                method: LSP_METHOD_DID_CLOSE.to_string(),
                params: did_close_params(&document.uri),
            });
        }
        self.documents.clear();
        self.generation += 1;
        self.capabilities = None;
        out
    }

    /// Prepare an in-process restart. Pending work fails immediately; open
    /// documents stay in memory so the caller can replay their latest versions.
    /// Pull-diagnostic result ids belong to the old process and are dropped.
    pub fn begin_restart(&mut self) -> Vec<Message> {
        let out = self.disconnect_messages("Language server restarted");
        self.generation += 1;
        self.capabilities = None;
        self.diagnostic_results.clear();
        out
    }

    /// The only documents replayed after initialize are the currently open ones,
    /// each at the latest version seen by the session.
    pub fn replay_open_documents(&self) -> Vec<Message> {
        self.documents
            .values()
            .map(|document| Message::Notification {
                method: LSP_METHOD_DID_OPEN.to_string(),
                params: did_open_params(&document.uri, document.version, &document.text),
            })
            .collect()
    }

    fn disconnect_messages(&mut self, reason: &str) -> Vec<Message> {
        let ids: Vec<i64> = self.pending.keys().copied().collect();
        let mut out = Vec::new();
        for id in ids {
            if let Some(pending) = self.pending.remove(&id) {
                out.push(cancel_request_message(id));
                let _ = pending.reply.send(Err(reason.to_string()));
            }
        }
        out
    }

    /// Resolve every pending request with the terminal reason. Used when the
    /// reader disconnects or the process exits so callers never hang.
    pub fn disconnect(&mut self, reason: &str) -> Vec<Message> {
        self.disconnect_messages(reason)
    }

    pub fn notification(&mut self, method: &str, params: &Value) -> Option<SessionNotification> {
        if method != LSP_METHOD_PUBLISH_DIAGNOSTICS {
            return None;
        }
        #[derive(Deserialize)]
        struct PublishDiagnosticsParams {
            uri: String,
            #[serde(default)]
            version: Option<i64>,
            #[serde(default)]
            diagnostics: Vec<Diagnostic>,
        }
        let published: PublishDiagnosticsParams = serde_json::from_value(params.clone()).ok()?;
        let path = uri_path(&published.uri)?;
        let version = published.version;
        let document = self.documents.get(&path)?;
        if version.is_some_and(|version| version < document.version) {
            return None;
        }
        Some(SessionNotification::Diagnostics {
            path,
            version,
            diagnostics: published.diagnostics,
        })
    }
}

pub fn cancel_request_message(id: i64) -> Message {
    Message::Notification {
        method: LSP_METHOD_CANCEL_REQUEST.to_string(),
        params: json!({ "id": id }),
    }
}

/// Text sync state for one open document. Edits coalesce into the latest text;
/// `flush` transmits exactly one `didChange` before dependent requests, using
/// an incremental range when the server negotiated incremental sync and a full
/// text replacement otherwise.
#[derive(Debug)]
pub struct TextSync {
    uri: String,
    version: i64,
    pending: Option<String>,
    opened: bool,
    text: String,
    incremental: bool,
}

impl TextSync {
    pub fn new(uri: impl Into<String>) -> Self {
        TextSync {
            uri: uri.into(),
            version: 0,
            pending: None,
            opened: false,
            text: String::new(),
            incremental: false,
        }
    }

    pub fn with_incremental(uri: impl Into<String>, incremental: bool) -> Self {
        let mut sync = Self::new(uri);
        sync.incremental = incremental;
        sync
    }

    pub fn uri(&self) -> &str {
        &self.uri
    }

    pub fn version(&self) -> i64 {
        self.version
    }

    pub fn is_incremental(&self) -> bool {
        self.incremental
    }

    pub fn set_incremental(&mut self, incremental: bool) {
        self.incremental = incremental;
    }

    /// The `didOpen` notification; versions start at 1.
    pub fn open(&mut self, text: &str) -> Message {
        self.opened = true;
        self.version += 1;
        self.pending = None;
        self.text = text.to_string();
        Message::Notification {
            method: LSP_METHOD_DID_OPEN.to_string(),
            params: did_open_params(&self.uri, self.version, text),
        }
    }

    /// Record a newer full text. Only the latest survives until `flush`.
    pub fn change(&mut self, text: &str) {
        self.version += 1;
        self.pending = Some(text.to_string());
    }

    /// Emit the coalesced `didChange` if an unflushed edit is pending. When
    /// incremental sync is negotiated only the changed range is sent.
    pub fn flush(&mut self) -> Option<Message> {
        let text = self.pending.take()?;
        if !self.incremental {
            self.text = text.clone();
            return Some(Message::Notification {
                method: LSP_METHOD_DID_CHANGE.to_string(),
                params: did_change_params(&self.uri, self.version, &text),
            });
        }
        let change = compute_incremental_change(&self.text, &text).map(|(range, inserted)| {
            did_change_incremental_params(&self.uri, self.version, range, inserted)
        });
        self.text = text;
        change.map(|params| Message::Notification {
            method: LSP_METHOD_DID_CHANGE.to_string(),
            params,
        })
    }

    pub fn close(&mut self) -> Message {
        self.opened = false;
        self.pending = None;
        Message::Notification {
            method: LSP_METHOD_DID_CLOSE.to_string(),
            params: did_close_params(&self.uri),
        }
    }

    pub fn is_open(&self) -> bool {
        self.opened
    }
}

/// Replay open buffers after a restart: one `didOpen` per buffer with its actual
/// current version, in the given order, never reloaded from disk.
pub fn replay_open_buffers(buffers: &[(String, i64, String)]) -> Vec<Message> {
    buffers
        .iter()
        .map(|(uri, version, text)| Message::Notification {
            method: LSP_METHOD_DID_OPEN.to_string(),
            params: did_open_params(uri, *version, text),
        })
        .collect()
}

/// A server result is stale when the document has advanced past the version it
/// was produced for, or the server generation no longer matches the active one.
pub fn result_is_stale(
    result_version: Option<i64>,
    current_version: i64,
    result_generation: u64,
    active_generation: u64,
) -> bool {
    result_generation != active_generation || result_version.is_some_and(|v| v < current_version)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::roslyn::requests::Position;
    use std::path::PathBuf;

    fn notify_method(msg: &Message) -> &str {
        match msg {
            Message::Notification { method, .. } => method,
            other => panic!("expected notification, got {other:?}"),
        }
    }

    fn params_of(msg: &Message) -> &Value {
        match msg {
            Message::Notification { params, .. } => params,
            other => panic!("expected notification, got {other:?}"),
        }
    }

    fn capabilities_json() -> Value {
        json!({
            "capabilities": {
                "positionEncoding": "utf-16",
                "textDocumentSync": 2,
                "completionProvider": {
                    "triggerCharacters": [".", "<"],
                    "resolveProvider": true,
                    "allCommitCharacters": [";"]
                },
                "hoverProvider": true,
                "definitionProvider": true,
                "implementationProvider": true,
                "typeDefinitionProvider": true,
                "referencesProvider": true,
                "signatureHelpProvider": {
                    "triggerCharacters": ["(", ","],
                    "retriggerCharacters": [","]
                }
            }
        })
    }

    fn request_spec(
        path: &str,
        text: &str,
        version: i64,
        method: &str,
        timeout: Duration,
    ) -> (RequestSpec, mpsc::Receiver<Result<Value, String>>) {
        let (reply, response) = mpsc::channel();
        (
            RequestSpec {
                path: PathBuf::from(path),
                text: text.into(),
                version,
                method: method.into(),
                params: json!({ "position": { "line": 0, "character": 0 } }),
                timeout,
                cancel_key: None,
                supersede: true,
                reply,
            },
            response,
        )
    }

    fn request_id(message: &Message) -> Option<i64> {
        match message {
            Message::Request { id, .. } => Some(*id),
            _ => None,
        }
    }

    fn last_request_id(messages: &[Message]) -> i64 {
        messages.iter().find_map(request_id).expect("request id")
    }

    fn diagnostic_pull_spec(
        path: &str,
        text: &str,
        version: i64,
    ) -> (RequestSpec, mpsc::Receiver<Result<Value, String>>) {
        let (reply, response) = mpsc::channel();
        (
            RequestSpec {
                path: PathBuf::from(path),
                text: text.into(),
                version,
                method: LSP_METHOD_DIAGNOSTIC.to_string(),
                params: json!({}),
                timeout: Duration::from_secs(10),
                cancel_key: Some(format!("diagnostics:{path}")),
                supersede: true,
                reply,
            },
            response,
        )
    }

    #[test]
    fn full_text_sync_opens_changes_and_coalesces() {
        let mut sync = TextSync::new("file:///a.cs");
        let open = sync.open("class A {}\n");
        assert_eq!(notify_method(&open), LSP_METHOD_DID_OPEN);
        assert_eq!(params_of(&open)["textDocument"]["version"], 1);
        assert_eq!(params_of(&open)["textDocument"]["text"], "class A {}\n");

        // Two edits coalesce into one flush with the latest text and version.
        sync.change("class A {\n");
        sync.change("class A { int x; }\n");
        assert_eq!(sync.version(), 3);
        let flush = sync.flush().expect("pending change must flush");
        assert_eq!(notify_method(&flush), LSP_METHOD_DID_CHANGE);
        assert_eq!(params_of(&flush)["textDocument"]["version"], 3);
        assert_eq!(
            params_of(&flush)["contentChanges"][0]["text"],
            "class A { int x; }\n"
        );
        assert!(sync.flush().is_none(), "flush clears the pending edit");
    }

    #[test]
    fn incremental_text_sync_coalesces_into_one_range() {
        let mut sync = TextSync::with_incremental("file:///a.cs", true);
        sync.open("class A {}\n");
        sync.change("class A { \n");
        sync.change("class A { int x; }\n");
        let flush = sync.flush().expect("pending change must flush");
        assert_eq!(notify_method(&flush), LSP_METHOD_DID_CHANGE);
        assert_eq!(params_of(&flush)["textDocument"]["version"], 3);
        let change = &params_of(&flush)["contentChanges"][0];
        assert_eq!(
            change["range"]["start"],
            json!({ "line": 0, "character": 9 })
        );
        assert_eq!(change["range"]["end"], json!({ "line": 0, "character": 9 }));
        assert_eq!(change["text"], " int x; ");

        // A no-op text change after a version bump emits nothing.
        sync.change("class A { int x; }\n");
        assert!(sync.flush().is_none());
        assert_eq!(sync.version(), 4);
    }

    #[test]
    fn close_notifies_without_orphaned_changes() {
        let mut sync = TextSync::new("file:///a.cs");
        sync.open("x");
        sync.change("y");
        let close = sync.close();
        assert_eq!(notify_method(&close), LSP_METHOD_DID_CLOSE);
        assert!(!sync.is_open());
        assert!(sync.flush().is_none(), "close drops unflushed edits");
    }

    #[test]
    fn language_session_emits_incremental_did_change_frames() {
        let mut session = LanguageSession::new();
        session
            .set_capabilities(json!({
                "capabilities": {
                    "positionEncoding": "utf-16",
                    "textDocumentSync": 2
                }
            }))
            .unwrap();
        assert!(
            session
                .capabilities()
                .is_some_and(|capabilities| capabilities.incremental_sync)
        );
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let messages = session.sync(Path::new("/w/a.cs"), "class AB {}", 2);
        assert_eq!(messages.len(), 1);
        match &messages[0] {
            Message::Notification { method, params } => {
                assert_eq!(method, LSP_METHOD_DID_CHANGE);
                assert_eq!(params["textDocument"]["version"], 2);
                assert_eq!(params["contentChanges"].as_array().unwrap().len(), 1);
                assert_eq!(
                    params["contentChanges"][0]["range"]["start"],
                    json!({ "line": 0, "character": 7 })
                );
                assert_eq!(
                    params["contentChanges"][0]["range"]["end"],
                    json!({ "line": 0, "character": 7 })
                );
                assert_eq!(params["contentChanges"][0]["text"], "B");
            }
            other => panic!("expected didChange, got {other:?}"),
        }
        assert!(
            session
                .sync(Path::new("/w/a.cs"), "class AB {}", 3)
                .is_empty()
        );
    }

    #[test]
    fn language_session_falls_back_to_full_text_sync() {
        let mut session = LanguageSession::new();
        session
            .set_capabilities(json!({ "capabilities": { "positionEncoding": "utf-16" } }))
            .unwrap();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let messages = session.sync(Path::new("/w/a.cs"), "class B {}", 2);
        match &messages[0] {
            Message::Notification { method, params } => {
                assert_eq!(method, LSP_METHOD_DID_CHANGE);
                assert!(params["contentChanges"][0].get("range").is_none());
                assert_eq!(params["contentChanges"][0]["text"], "class B {}");
            }
            other => panic!("expected didChange, got {other:?}"),
        }
    }

    #[test]
    fn dynamic_registration_markers_flip_session_capabilities() {
        let mut session = LanguageSession::new();
        session
            .set_capabilities(json!({ "capabilities": { "positionEncoding": "utf-16" } }))
            .unwrap();
        assert!(!session.capabilities().unwrap().pull_diagnostics);
        assert!(!session.capabilities().unwrap().incremental_sync);
        session.enable_pull_diagnostics();
        session.set_incremental_sync(true);
        assert!(session.capabilities().unwrap().pull_diagnostics);
        assert!(session.capabilities().unwrap().incremental_sync);
    }

    #[test]
    fn fake_server_responses_correlate_out_of_order() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let now = Instant::now();
        let (hover, hover_reply) = request_spec(
            "/w/a.cs",
            "class A { A? x; }",
            1,
            LSP_METHOD_HOVER,
            Duration::from_secs(1),
        );
        let hover_out = session.submit(hover, now);
        let hover_id = last_request_id(&hover_out);
        let (definition, definition_reply) = request_spec(
            "/w/a.cs",
            "class A { A? x; }",
            1,
            LSP_METHOD_DEFINITION,
            Duration::from_secs(1),
        );
        let definition_out = session.submit(definition, now);
        let definition_id = last_request_id(&definition_out);
        assert_ne!(hover_id, definition_id);

        assert!(session.complete(definition_id, Ok(json!("definition"))));
        assert_eq!(
            definition_reply.recv().unwrap().unwrap(),
            json!("definition")
        );
        assert!(session.complete(hover_id, Ok(json!("hover"))));
        assert_eq!(hover_reply.recv().unwrap().unwrap(), json!("hover"));
    }

    #[test]
    fn readiness_requires_usable_current_semantics_and_never_accepts_retired_requests() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let (spec, _reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION,
            Duration::from_secs(5),
        );
        let out = session.submit(spec, Instant::now());
        let id = last_request_id(&out);
        let result = json!({"items": [{"label": "A"}]});
        assert!(session.semantic_response(id, &Value::Null).is_none());
        assert!(
            session
                .semantic_response(id, &json!({"items": []}))
                .is_none()
        );
        assert_eq!(
            session.semantic_response(id, &result),
            Some((PathBuf::from("/w/a.cs"), 1, LSP_METHOD_COMPLETION.into()))
        );
        session.record_sync(Path::new("/w/a.cs"), "class A { int x; }", 2);
        assert!(session.semantic_response(id, &result).is_none());
        session.close(Path::new("/w/a.cs"));
        assert!(session.semantic_response(id, &result).is_none());
        let (spec, _reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            3,
            LSP_METHOD_COMPLETION,
            Duration::from_secs(5),
        );
        let out = session.submit(spec, Instant::now());
        let id = last_request_id(&out);
        session.expire(Instant::now() + Duration::from_secs(6));
        assert!(session.semantic_response(id, &result).is_none());
        session.begin_restart();
        assert!(session.semantic_response(id, &result).is_none());
    }

    #[test]
    fn completion_resolve_keeps_the_item_as_the_request_params() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let (mut resolve, reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION_RESOLVE,
            Duration::from_secs(1),
        );
        resolve.params = json!({ "label": "CreateGreeting", "data": 7 });
        resolve.supersede = false;
        let out = session.submit(resolve, Instant::now());
        let params = out
            .iter()
            .find_map(|message| match message {
                Message::Request { params, .. } => Some(params),
                _ => None,
            })
            .unwrap();
        assert_eq!(params["label"], "CreateGreeting");
        assert_eq!(params["data"], 7);
        assert!(params.get("textDocument").is_none());
        session.disconnect("done");
        assert!(reply.recv().unwrap().is_err());
    }

    #[test]
    fn notifications_are_processed_while_a_request_is_pending() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let text = "class A { int x; }";
        let (request, reply) =
            request_spec("/w/a.cs", text, 1, LSP_METHOD_HOVER, Duration::from_secs(1));
        let out = session.submit(request, Instant::now());
        let id = last_request_id(&out);

        let notification = session
            .notification(
                LSP_METHOD_PUBLISH_DIAGNOSTICS,
                &json!({
                    "uri": file_uri(Path::new("/w/a.cs")),
                    "version": 1,
                    "diagnostics": [{
                        "range": {"start": {"line": 0, "character": 10}, "end": {"line": 0, "character": 11}},
                        "severity": 2,
                        "message": "unused"
                    }]
                }),
            )
            .expect("diagnostics process while the hover is pending");
        match notification {
            SessionNotification::Diagnostics {
                path,
                version,
                diagnostics,
            } => {
                assert_eq!(path, PathBuf::from("/w/a.cs"));
                assert_eq!(version, Some(1));
                assert_eq!(diagnostics.len(), 1);
                assert_eq!(diagnostics[0].severity, Some(2));
            }
        }

        session.complete(id, Ok(json!("hover")));
        assert_eq!(reply.recv().unwrap().unwrap(), json!("hover"));
    }

    #[test]
    fn stale_publish_diagnostics_are_rejected() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        session.sync(Path::new("/w/a.cs"), "class A { int x; }", 2);
        assert!(
            session
                .notification(
                    LSP_METHOD_PUBLISH_DIAGNOSTICS,
                    &json!({
                        "uri": file_uri(Path::new("/w/a.cs")),
                        "version": 1,
                        "diagnostics": []
                    })
                )
                .is_none(),
            "older version must be dropped"
        );
        assert!(
            session
                .notification(
                    LSP_METHOD_PUBLISH_DIAGNOSTICS,
                    &json!({
                        "uri": file_uri(Path::new("/w/closed.cs")),
                        "version": 1,
                        "diagnostics": []
                    })
                )
                .is_none(),
            "unopened document must be dropped"
        );
    }

    #[test]
    fn slow_requests_expire_with_cancel_and_late_replies_are_dropped() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let now = Instant::now();
        let (request, reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_HOVER,
            Duration::from_millis(5),
        );
        let out = session.submit(request, now);
        let id = last_request_id(&out);

        let cancelled = session.expire(now + Duration::from_millis(10));
        assert_eq!(cancelled.len(), 1);
        assert_eq!(cancelled[0], cancel_request_message(id));
        let error = reply.recv().unwrap().unwrap_err();
        assert!(error.contains("timed out"), "{error}");

        assert!(!session.complete(id, Ok(json!("late success"))));
        assert!(!session.complete(id, Err("late error".into())));
        assert!(reply.try_recv().is_err(), "no second reply");
    }

    #[test]
    fn superseded_requests_are_cancelled_before_the_new_request() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let now = Instant::now();
        let (first, first_reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION,
            Duration::from_secs(1),
        );
        let first_out = session.submit(first, now);
        let first_id = last_request_id(&first_out);

        let (second, second_reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION,
            Duration::from_secs(1),
        );
        let second_out = session.submit(second, now);
        let second_id = last_request_id(&second_out);
        assert!(second_out.contains(&cancel_request_message(first_id)));
        let error = first_reply.recv().unwrap().unwrap_err();
        assert!(error.contains("superseded"), "{error}");

        assert!(session.complete(second_id, Ok(json!(["new"]))));
        assert_eq!(second_reply.recv().unwrap().unwrap(), json!(["new"]));
        assert!(!session.complete(first_id, Ok(json!(["late"]))));
    }

    #[test]
    fn stale_success_is_rejected_after_document_version_advances() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let text = "class A {}";
        let (request, reply) =
            request_spec("/w/a.cs", text, 1, LSP_METHOD_HOVER, Duration::from_secs(1));
        let id = last_request_id(&session.submit(request, Instant::now()));
        session.sync(Path::new("/w/a.cs"), "class A { int x; }", 2);

        assert!(session.complete(id, Ok(json!("stale"))));
        let error = reply.recv().unwrap().unwrap_err();
        assert!(error.contains("Stale"), "{error}");
    }

    #[test]
    fn document_close_cancels_requests_and_reopens_with_current_version() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let (request, reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            2,
            LSP_METHOD_DEFINITION,
            Duration::from_secs(1),
        );
        let id = last_request_id(&session.submit(request, Instant::now()));

        let closed = session.close(Path::new("/w/a.cs"));
        assert!(
            closed.iter().any(|message| {
                message
                    == &Message::Notification {
                        method: LSP_METHOD_DID_CLOSE.into(),
                        params: json!({ "textDocument": { "uri": file_uri(Path::new("/w/a.cs")) } }),
                    }
            }),
            "{closed:?}"
        );
        assert!(closed.contains(&cancel_request_message(id)));
        assert!(reply.recv().unwrap().is_err());
        assert!(!session.complete(id, Ok(json!("late"))));

        let (reopen, _reopen_reply) = request_spec(
            "/w/a.cs",
            "class A { int y; }",
            5,
            LSP_METHOD_HOVER,
            Duration::from_secs(1),
        );
        let out = session.submit(reopen, Instant::now());
        match &out[0] {
            Message::Notification { method, params } => {
                assert_eq!(method, LSP_METHOD_DID_OPEN);
                assert_eq!(params["textDocument"]["version"], 5);
            }
            other => panic!("expected didOpen, got {other:?}"),
        }
    }

    #[test]
    fn restart_replays_only_open_documents_at_latest_versions() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        session.sync(Path::new("/w/a.cs"), "class A {}", 2);
        session.sync(Path::new("/w/b.cs"), "class B {}", 5);
        let (request, reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            2,
            LSP_METHOD_HOVER,
            Duration::from_secs(1),
        );
        let id = last_request_id(&session.submit(request, Instant::now()));

        let stale_generation = session.generation();
        let cancelled = session.begin_restart();
        assert!(cancelled.contains(&cancel_request_message(id)));
        assert!(reply.recv().unwrap().is_err());
        assert_ne!(session.generation(), stale_generation);
        assert!(!session.complete(id, Ok(json!("old process"))));

        // An edit during restart is retained by the record and replayed later.
        session.record_sync(Path::new("/w/a.cs"), "class A { int x; }", 3);
        session.record_close(Path::new("/w/b.cs"));

        let replay = session.replay_open_documents();
        assert_eq!(replay.len(), 1, "{replay:?}");
        match &replay[0] {
            Message::Notification { method, params } => {
                assert_eq!(method, LSP_METHOD_DID_OPEN);
                assert_eq!(
                    params["textDocument"]["uri"],
                    file_uri(Path::new("/w/a.cs"))
                );
                assert_eq!(params["textDocument"]["version"], 3);
                assert_eq!(params["textDocument"]["text"], "class A { int x; }");
            }
            other => panic!("expected didOpen, got {other:?}"),
        }
    }

    #[test]
    fn restart_replays_open_buffers_from_memory_at_latest_versions() {
        let buffers = vec![
            ("file:///a.cs".to_string(), 4, "class A {}\n".to_string()),
            ("file:///b.cs".to_string(), 9, "class B {}\n".to_string()),
        ];
        let replay = replay_open_buffers(&buffers);
        assert_eq!(replay.len(), 2);
        assert_eq!(params_of(&replay[0])["textDocument"]["uri"], "file:///a.cs");
        assert_eq!(params_of(&replay[0])["textDocument"]["version"], 4);
        assert_eq!(params_of(&replay[1])["textDocument"]["version"], 9);
    }

    #[test]
    fn stale_results_are_rejected_by_version_and_generation() {
        assert!(result_is_stale(Some(2), 3, 1, 1));
        assert!(!result_is_stale(Some(3), 3, 1, 1));
        assert!(result_is_stale(None, 1, 1, 2));
        assert!(!result_is_stale(None, 1, 1, 1));
    }

    #[test]
    fn workspace_change_resolves_pending_work_and_drops_document_records() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let (request, reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_HOVER,
            Duration::from_secs(1),
        );
        let id = last_request_id(&session.submit(request, Instant::now()));
        let old_generation = session.generation();

        let out = session.workspace_changed();
        assert!(out.contains(&cancel_request_message(id)));
        assert!(out.iter().any(|message| matches!(
            message,
            Message::Notification { method, .. } if method == LSP_METHOD_DID_CLOSE
        )));
        assert!(reply.recv().unwrap().is_err());
        assert!(session.documents().is_empty());
        assert_ne!(session.generation(), old_generation);
        assert!(!session.complete(id, Ok(json!("old workspace"))));
        assert!(session.replay_open_documents().is_empty());
    }

    #[test]
    fn pending_registry_is_bounded() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let now = Instant::now();
        for index in 0..MAX_PENDING_REQUESTS {
            let (request, _reply) = request_spec(
                "/w/a.cs",
                "class A {}",
                1,
                &format!("test/{index}"),
                Duration::from_secs(1),
            );
            session.submit(request, now);
        }
        let (over_limit, reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            "test/over-limit",
            Duration::from_secs(1),
        );
        let out = session.submit(over_limit, now);
        assert!(out.is_empty());
        let error = reply.recv().unwrap().unwrap_err();
        assert!(error.contains("full"), "{error}");
    }

    #[test]
    fn completion_group_supersedes_older_resolve_requests() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let now = Instant::now();
        let group = Some("completion:/w/a.cs".to_string());
        let (mut resolve, resolve_reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION_RESOLVE,
            Duration::from_secs(1),
        );
        resolve.cancel_key = group.clone();
        resolve.supersede = false;
        let resolve_id = last_request_id(&session.submit(resolve, now));

        // Sibling resolves run in parallel; they do not cancel each other.
        let (mut sibling, sibling_reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION_RESOLVE,
            Duration::from_secs(1),
        );
        sibling.cancel_key = group.clone();
        sibling.supersede = false;
        let sibling_id = last_request_id(&session.submit(sibling, now));
        assert!(session.complete(resolve_id, Ok(json!({"label":"A"}))));
        assert_eq!(resolve_reply.recv().unwrap().unwrap(), json!({"label":"A"}));
        assert!(session.complete(sibling_id, Ok(json!({"label":"B"}))));
        assert_eq!(sibling_reply.recv().unwrap().unwrap(), json!({"label":"B"}));

        // A newer completion replaces the whole completion workflow, including
        // a still-pending resolve from the old list.
        let (mut pending_resolve, pending_reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION_RESOLVE,
            Duration::from_secs(1),
        );
        pending_resolve.cancel_key = group.clone();
        pending_resolve.supersede = false;
        let pending_id = last_request_id(&session.submit(pending_resolve, now));

        let (mut completion, completion_reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_COMPLETION,
            Duration::from_secs(1),
        );
        completion.cancel_key = group;
        let completion_out = session.submit(completion, now);
        let completion_id = last_request_id(&completion_out);
        assert!(completion_out.contains(&cancel_request_message(pending_id)));
        assert!(
            pending_reply
                .recv()
                .unwrap()
                .unwrap_err()
                .contains("superseded")
        );
        assert!(session.complete(completion_id, Ok(json!({"items":[]}))));
        assert_eq!(
            completion_reply.recv().unwrap().unwrap(),
            json!({"items":[]})
        );
    }

    #[test]
    fn pull_diagnostics_full_reports_publish_primary_and_related_documents() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        session.sync(Path::new("/w/b.cs"), "class B {}", 1);
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let out = session.submit(pull, Instant::now());
        let id = last_request_id(&out);
        let wire = out
            .iter()
            .find_map(|message| match message {
                Message::Request { params, .. } => Some(params),
                _ => None,
            })
            .unwrap();
        assert!(wire.get("previousResultId").is_none());
        assert_eq!(wire["textDocument"]["uri"], file_uri(Path::new("/w/a.cs")));

        let report = json!({
            "kind": "full",
            "resultId": "r1",
            "items": [{
                "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 1}},
                "severity": 1,
                "message": "boom"
            }],
            "relatedDocuments": {
                "file:///w/b.cs": {
                    "kind": "full",
                    "resultId": "r2",
                    "items": [{
                        "range": {"start": {"line": 0, "character": 2}, "end": {"line": 0, "character": 3}},
                        "severity": 2,
                        "message": "warn"
                    }]
                }
            }
        });
        let answer = session
            .take_diagnostic_pull(id, &report)
            .expect("live pull");
        assert_eq!(answer.primary, PathBuf::from("/w/a.cs"));
        assert_eq!(answer.reports.len(), 2);
        assert_eq!(answer.reports[0].path, PathBuf::from("/w/a.cs"));
        assert_eq!(answer.reports[0].version, Some(1));
        assert_eq!(answer.reports[0].diagnostics.len(), 1);
        assert_eq!(answer.reports[1].path, PathBuf::from("/w/b.cs"));
        assert_eq!(answer.reports[1].version, Some(1));
        assert_eq!(answer.reports[1].diagnostics.len(), 1);
        assert!(session.complete(id, Ok(report)));

        // The next pull replays the stored resultId.
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let out = session.submit(pull, Instant::now());
        let wire = out
            .iter()
            .find_map(|message| match message {
                Message::Request { params, .. } => Some(params),
                _ => None,
            })
            .unwrap();
        assert_eq!(wire["previousResultId"], json!("r1"));

        // An unchanged report publishes nothing but retains its id.
        let id = last_request_id(&out);
        let unchanged = json!({"kind": "unchanged", "resultId": "r1"});
        let answer = session
            .take_diagnostic_pull(id, &unchanged)
            .expect("live pull");
        assert_eq!(answer.primary, PathBuf::from("/w/a.cs"));
        assert!(answer.reports.is_empty());
        assert!(session.complete(id, Ok(unchanged)));
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let out = session.submit(pull, Instant::now());
        let wire = out
            .iter()
            .find_map(|message| match message {
                Message::Request { params, .. } => Some(params),
                _ => None,
            })
            .unwrap();
        assert_eq!(wire["previousResultId"], json!("r1"));
    }

    #[test]
    fn pull_diagnostics_reject_stale_and_closed_documents() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let id = last_request_id(&session.submit(pull, Instant::now()));
        session.sync(Path::new("/w/a.cs"), "class A { int x; }", 2);
        let report = json!({"kind": "full", "resultId": "r1", "items": []});
        assert!(
            session.take_diagnostic_pull(id, &report).is_none(),
            "a stale pull must not publish"
        );
        assert!(session.complete(id, Ok(report.clone())));

        // A closed document's pull answers nothing.
        let (pull, reply) = diagnostic_pull_spec("/w/a.cs", "class A { int x; }", 2);
        let id = last_request_id(&session.submit(pull, Instant::now()));
        session.close(Path::new("/w/a.cs"));
        assert!(session.take_diagnostic_pull(id, &report).is_none());
        assert!(!session.complete(id, Ok(report)));
        assert!(reply.recv().unwrap().is_err(), "close cancels the pull");
    }

    #[test]
    fn pending_diagnostics_pull_identifies_retry_targets() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let pull_id = last_request_id(&session.submit(pull, Instant::now()));
        let (hover, _reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            LSP_METHOD_HOVER,
            Duration::from_secs(1),
        );
        let hover_id = last_request_id(&session.submit(hover, Instant::now()));
        assert_eq!(
            session.pending_diagnostics_pull(pull_id),
            Some(PathBuf::from("/w/a.cs"))
        );
        assert!(session.pending_diagnostics_pull(hover_id).is_none());
        assert!(session.diagnostics_pull_in_flight(Path::new("/w/a.cs")));
        assert!(!session.diagnostics_pull_in_flight(Path::new("/w/other.cs")));
        assert!(session.has_interactive_pending());

        let (cancels, paths) = session.cancel_pending_pulls();
        assert_eq!(cancels, vec![cancel_request_message(pull_id)]);
        assert_eq!(paths, vec![PathBuf::from("/w/a.cs")]);
        assert!(!session.diagnostics_pull_in_flight(Path::new("/w/a.cs")));
        assert!(session.pending_method(hover_id).is_some());
    }

    #[test]
    fn restart_and_workspace_change_forget_pull_result_ids() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let id = last_request_id(&session.submit(pull, Instant::now()));
        let report = json!({"kind": "full", "resultId": "r1", "items": []});
        assert!(session.take_diagnostic_pull(id, &report).is_some());
        assert!(session.complete(id, Ok(report)));

        session.begin_restart();
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let out = session.submit(pull, Instant::now());
        let wire = out
            .iter()
            .find_map(|message| match message {
                Message::Request { params, .. } => Some(params),
                _ => None,
            })
            .unwrap();
        assert!(
            wire.get("previousResultId").is_none(),
            "result ids from the old process must not replay"
        );

        // A completed pull stores an id again, and workspace change clears it.
        let id = last_request_id(&out);
        let report = json!({"kind": "full", "resultId": "r2", "items": []});
        assert!(session.take_diagnostic_pull(id, &report).is_some());
        assert!(session.complete(id, Ok(report)));
        session.workspace_changed();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
        let out = session.submit(pull, Instant::now());
        let wire = out
            .iter()
            .find_map(|message| match message {
                Message::Request { params, .. } => Some(params),
                _ => None,
            })
            .unwrap();
        assert!(wire.get("previousResultId").is_none());
    }

    #[test]
    fn non_csharp_documents_and_requests_are_ignored() {
        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        for path in [
            Path::new("/w/WorkbenchDemo.csproj"),
            Path::new("/w/settings.xml"),
            Path::new("/w/Directory.Build.props"),
            Path::new("/w/WorkbenchDemo.slnx"),
        ] {
            assert!(session.sync(path, "<Project />", 1).is_empty());
            assert!(session.close(path).is_empty());
        }
        let (reply, response) = mpsc::channel();
        let out = session.submit(
            RequestSpec {
                path: PathBuf::from("/w/Program.xaml"),
                text: "<x />".into(),
                version: 1,
                method: LSP_METHOD_HOVER.into(),
                params: json!({}),
                timeout: Duration::from_secs(1),
                cancel_key: None,
                supersede: true,
                reply,
            },
            Instant::now(),
        );
        assert!(out.is_empty());
        assert!(response.recv().unwrap().unwrap_err().contains("non-C#"));

        let frames = session.sync(Path::new("/w/Program.cs"), "class Program {}", 1);
        assert_eq!(frames.len(), 1);
        assert_eq!(session.documents().len(), 1);
    }

    #[test]
    fn unicode_positions_use_utf16_surrogate_columns() {
        let text = "class A { string s = \"😀\"; }\n";
        let offset = text.find('😀').unwrap() + '😀'.len_utf8();
        let utf16 = super::super::requests::position(text, offset);
        assert_eq!(utf16, Position::new(0, 24));

        let mut session = LanguageSession::new();
        session.set_capabilities(capabilities_json()).unwrap();
        let (mut request, _reply) =
            request_spec("/w/a.cs", text, 1, LSP_METHOD_HOVER, Duration::from_secs(1));
        request.params["position"] = json!(utf16);
        let out = session.submit(request, Instant::now());
        let wire = out.iter().find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        });
        assert_eq!(
            wire.unwrap()["position"],
            json!({ "line": 0, "character": 24 })
        );
    }

    #[test]
    fn incremental_change_range_is_utf16_after_astral_characters() {
        let mut session = LanguageSession::new();
        session
            .set_capabilities(json!({
                "capabilities": { "positionEncoding": "utf-16", "textDocumentSync": 2 }
            }))
            .unwrap();
        session.sync(Path::new("/w/a.cs"), "var s = \"😀\";", 1);
        let messages = session.sync(Path::new("/w/a.cs"), "var s = \"😀!\";", 2);
        let message = &messages[0];
        match message {
            Message::Notification { params, .. } => {
                let change = &params["contentChanges"][0];
                assert_eq!(
                    change["range"]["start"],
                    json!({ "line": 0, "character": 11 })
                );
                assert_eq!(
                    change["range"]["end"],
                    json!({ "line": 0, "character": 11 })
                );
                assert_eq!(change["text"], "!");
                assert_eq!(
                    change["range"]["start"],
                    json!(Position::new(0, 11)),
                    "range serializes as LSP position"
                );
            }
            other => panic!("expected didChange, got {other:?}"),
        }
    }
}
