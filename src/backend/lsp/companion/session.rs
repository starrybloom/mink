//! Lightweight companion stdio LSP session.
//!
//! Reuses the shared Content-Length framing and message shapes from
//! [`crate::csharp::protocol`] without touching the Roslyn engine. Executables
//! are resolved on `PATH` before any process is created, so a missing server
//! reports [`CompanionError::Unavailable`] without ever spawning.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::fmt;
use std::io::BufReader;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::ServerSpec;
use crate::companion::{companion_source_name, lsp_language_id};
use crate::csharp::protocol::{Message, read_message, write_message};
use crate::csharp::requests::{file_uri, uri_path};

pub const DEFAULT_SESSION_TIMEOUT: Duration = Duration::from_secs(10);
const SHUTDOWN_GRACE: Duration = Duration::from_millis(500);

/// Failure starting or talking to a companion language server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CompanionError {
    /// The server executable is not installed on `PATH`; nothing was spawned.
    Unavailable { command: String, reason: String },
    /// The language has no companion server definition.
    MissingSpec { language: String },
    /// The executable exists but the process could not be started.
    SpawnFailed { command: String, reason: String },
    /// Writing to or reading from the server failed.
    Io { message: String },
    /// The server sent a malformed frame or closed unexpectedly.
    Protocol { message: String },
    /// The server did not answer a request in time.
    Timeout { method: String },
    /// The server answered a request with a JSON-RPC error.
    ServerError { code: i64, message: String },
}

impl CompanionError {
    pub fn is_unavailable(&self) -> bool {
        matches!(self, Self::Unavailable { .. })
    }
}

impl fmt::Display for CompanionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unavailable { command, reason } => {
                write!(f, "companion server `{command}` is unavailable: {reason}")
            }
            Self::MissingSpec { language } => {
                write!(f, "no companion server spec for language `{language}`")
            }
            Self::SpawnFailed { command, reason } => {
                write!(f, "failed to start companion server `{command}`: {reason}")
            }
            Self::Io { message } => write!(f, "companion server I/O error: {message}"),
            Self::Protocol { message } => write!(f, "companion server protocol error: {message}"),
            Self::Timeout { method } => {
                write!(f, "companion server timed out on `{method}`")
            }
            Self::ServerError { code, message } => {
                write!(f, "companion server error {code}: {message}")
            }
        }
    }
}

impl std::error::Error for CompanionError {}

impl From<CompanionError> for String {
    fn from(error: CompanionError) -> Self {
        error.to_string()
    }
}

fn executable_name(name: &str, exe_suffix: &str) -> String {
    if exe_suffix.is_empty() || name.ends_with(exe_suffix) {
        name.to_owned()
    } else {
        format!("{name}{exe_suffix}")
    }
}

/// True when `path` is a regular file that can be executed on this platform.
fn is_executable_file(path: &Path) -> bool {
    let Ok(metadata) = std::fs::metadata(path) else {
        return false;
    };
    if !metadata.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        metadata.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

/// Finds an executable command on explicit `PATH` directories without
/// executing or spawning it.
pub fn find_program_in_path_dirs(command: &str, path_dirs: &[PathBuf]) -> Option<PathBuf> {
    let file = executable_name(command, std::env::consts::EXE_SUFFIX);
    path_dirs
        .iter()
        .map(|dir| dir.join(&file))
        .find(|candidate| is_executable_file(candidate))
}

/// A diagnostics report pushed by the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PublishedDiagnostics {
    pub uri: String,
    pub path: Option<String>,
    pub version: Option<i64>,
    pub diagnostics: Vec<super::CompanionDiagnostic>,
}

/// Running stdio language-server process for one `(source, language)` key.
pub struct CompanionLspSession {
    language: String,
    source_name: String,
    program: PathBuf,
    child: Child,
    stdin: Option<ChildStdin>,
    receiver: mpsc::Receiver<Result<Message, String>>,
    reader_thread: Option<JoinHandle<()>>,
    pending: VecDeque<Message>,
    next_id: i64,
    timeout: Duration,
    open_documents: BTreeMap<String, String>,
    uri_to_path: HashMap<String, String>,
    shutdown_done: bool,
}

impl fmt::Debug for CompanionLspSession {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CompanionLspSession")
            .field("language", &self.language)
            .field("program", &self.program)
            .field("pid", &self.child.id())
            .finish_non_exhaustive()
    }
}

impl CompanionLspSession {
    /// Spawns using the process `PATH`.
    pub fn spawn(
        spec: ServerSpec,
        language: &str,
        root_uri: Option<&str>,
    ) -> Result<Self, CompanionError> {
        let path_dirs: Vec<PathBuf> = std::env::var_os("PATH")
            .map(|path| {
                std::env::split_paths(&path)
                    .filter(|dir| dir.is_absolute())
                    .collect()
            })
            .unwrap_or_default();
        Self::spawn_in(
            spec,
            language,
            root_uri,
            &path_dirs,
            DEFAULT_SESSION_TIMEOUT,
        )
    }

    /// Spawns using explicit `PATH` directories and request timeout. The
    /// executable is checked on `PATH` before any process is created.
    pub fn spawn_in(
        spec: ServerSpec,
        language: &str,
        root_uri: Option<&str>,
        path_dirs: &[PathBuf],
        timeout: Duration,
    ) -> Result<Self, CompanionError> {
        let program = find_program_in_path_dirs(spec.command, path_dirs).ok_or_else(|| {
            CompanionError::Unavailable {
                command: spec.command.to_owned(),
                reason: format!("`{}` was not found on PATH", spec.command),
            }
        })?;

        let mut command = Command::new(&program);
        command
            .args(spec.args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        let mut child = command
            .spawn()
            .map_err(|error| CompanionError::SpawnFailed {
                command: spec.command.to_owned(),
                reason: error.to_string(),
            })?;
        let Some(stdin) = child.stdin.take() else {
            let _ = child.kill();
            let _ = child.wait();
            return Err(CompanionError::Io {
                message: "companion server stdin pipe unavailable".to_owned(),
            });
        };
        let Some(stdout) = child.stdout.take() else {
            let _ = child.kill();
            let _ = child.wait();
            return Err(CompanionError::Io {
                message: "companion server stdout pipe unavailable".to_owned(),
            });
        };

        let (sender, receiver) = mpsc::channel();
        let reader_thread = thread::spawn(move || {
            let mut reader = BufReader::new(stdout);
            loop {
                match read_message(&mut reader) {
                    Ok(message) => {
                        if sender.send(Ok(message)).is_err() {
                            break;
                        }
                    }
                    Err(error) => {
                        let _ = sender.send(Err(error.to_string()));
                        break;
                    }
                }
            }
        });

        let normalized = super::normalize_companion_language(language);
        let source_name =
            companion_source_name(&normalized).unwrap_or_else(|| "Companion".to_owned());
        let mut session = Self {
            language: normalized,
            source_name,
            program,
            child,
            stdin: Some(stdin),
            receiver,
            reader_thread: Some(reader_thread),
            pending: VecDeque::new(),
            next_id: 1,
            timeout,
            open_documents: BTreeMap::new(),
            uri_to_path: HashMap::new(),
            shutdown_done: false,
        };
        session.initialize(root_uri)?;
        Ok(session)
    }

    pub fn pid(&self) -> u32 {
        self.child.id()
    }

    pub fn program(&self) -> &Path {
        &self.program
    }

    pub fn language(&self) -> &str {
        &self.language
    }

    pub fn is_running(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(None))
    }

    fn send(&mut self, message: Message) -> Result<(), CompanionError> {
        let Some(stdin) = self.stdin.as_mut() else {
            return Err(CompanionError::Io {
                message: "companion server stdin is closed".to_owned(),
            });
        };
        write_message(stdin, &message).map_err(|error| CompanionError::Io {
            message: error.to_string(),
        })
    }

    fn initialize(&mut self, root_uri: Option<&str>) -> Result<(), CompanionError> {
        let id = self.next_id;
        self.next_id += 1;
        let workspace_folders = root_uri.map(|uri| {
            vec![json!({
                "uri": uri,
                "name": "workspace"
            })]
        });
        let params = json!({
            "processId": null,
            "rootUri": root_uri,
            "workspaceFolders": workspace_folders,
            "capabilities": {
                "textDocument": {
                    "synchronization": {
                        "dynamicRegistration": false,
                        "didSave": false
                    },
                    "publishDiagnostics": {
                        "versionSupport": true
                    }
                },
                "workspace": {
                    "workspaceFolders": true
                }
            }
        });
        self.send(Message::Request {
            id,
            method: "initialize".to_owned(),
            params,
        })?;
        let deadline = Instant::now() + self.timeout;
        let _result = self.wait_response(id, "initialize", deadline)?;
        self.send(Message::Notification {
            method: "initialized".to_owned(),
            params: json!({}),
        })?;
        Ok(())
    }

    fn wait_response(
        &mut self,
        id: i64,
        method: &str,
        deadline: Instant,
    ) -> Result<Value, CompanionError> {
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(CompanionError::Timeout {
                    method: method.to_owned(),
                });
            }
            match self.receiver.recv_timeout(remaining) {
                Ok(Ok(Message::Response {
                    id: response_id,
                    result,
                })) if response_id == id => return Ok(result),
                Ok(Ok(Message::Error {
                    id: response_id,
                    code,
                    message,
                    ..
                })) if response_id == id => {
                    return Err(CompanionError::ServerError { code, message });
                }
                Ok(Ok(message)) => self.pending.push_back(message),
                Ok(Err(message)) => return Err(CompanionError::Protocol { message }),
                Err(RecvTimeoutError::Timeout) => {
                    return Err(CompanionError::Timeout {
                        method: method.to_owned(),
                    });
                }
                Err(RecvTimeoutError::Disconnected) => {
                    return Err(CompanionError::Protocol {
                        message: "companion server closed stdout".to_owned(),
                    });
                }
            }
        }
    }

    fn document_uri(&self, path: &str) -> String {
        self.open_documents
            .get(path)
            .cloned()
            .unwrap_or_else(|| file_uri(Path::new(path)))
    }

    pub fn open_document(
        &mut self,
        path: &str,
        version: i64,
        text: &str,
    ) -> Result<(), CompanionError> {
        let uri = file_uri(Path::new(path));
        let params = json!({
            "textDocument": {
                "uri": uri,
                "languageId": lsp_language_id(&self.language),
                "version": version,
                "text": text
            }
        });
        self.send(Message::Notification {
            method: "textDocument/didOpen".to_owned(),
            params,
        })?;
        self.uri_to_path.insert(uri.clone(), path.to_owned());
        self.open_documents.insert(path.to_owned(), uri);
        Ok(())
    }

    pub fn change_document(
        &mut self,
        path: &str,
        version: i64,
        text: &str,
    ) -> Result<(), CompanionError> {
        let uri = self.document_uri(path);
        let params = json!({
            "textDocument": {
                "uri": uri,
                "version": version
            },
            "contentChanges": [
                { "text": text }
            ]
        });
        self.send(Message::Notification {
            method: "textDocument/didChange".to_owned(),
            params,
        })?;
        self.uri_to_path.insert(uri.clone(), path.to_owned());
        self.open_documents.insert(path.to_owned(), uri);
        Ok(())
    }

    pub fn close_document(&mut self, path: &str) -> Result<(), CompanionError> {
        let uri = self.document_uri(path);
        let params = json!({ "textDocument": { "uri": uri } });
        self.send(Message::Notification {
            method: "textDocument/didClose".to_owned(),
            params,
        })?;
        self.open_documents.remove(path);
        Ok(())
    }

    fn is_publish_diagnostics(message: &Message) -> bool {
        matches!(
            message,
            Message::Notification { method, .. } if method == "textDocument/publishDiagnostics"
        )
    }

    fn published_from_message(&self, message: Message) -> Option<PublishedDiagnostics> {
        let Message::Notification { params, .. } = message else {
            return None;
        };
        let uri = params.get("uri").and_then(Value::as_str)?.to_owned();
        let version = params.get("version").and_then(Value::as_i64);
        let path = self
            .uri_to_path
            .get(&uri)
            .cloned()
            .or_else(|| uri_path(&uri).map(|path| path.to_string_lossy().into_owned()));
        let mut diagnostics = Vec::new();
        if let Some(items) = params.get("diagnostics").and_then(Value::as_array) {
            for item in items {
                let Some(range) = item.get("range") else {
                    continue;
                };
                let Some(start) = range.get("start") else {
                    continue;
                };
                let Some(end) = range.get("end") else {
                    continue;
                };
                let start_line = position_value(start.get("line"));
                let start_column = position_value(start.get("character"));
                let end_line = position_value(end.get("line"));
                let end_column = position_value(end.get("character"));
                let severity = severity_name(item.get("severity").and_then(Value::as_u64));
                let code = match item.get("code") {
                    Some(Value::String(code)) => code.clone(),
                    Some(Value::Null) | None => String::new(),
                    Some(other) => other.to_string(),
                };
                let source = item
                    .get("source")
                    .and_then(Value::as_str)
                    .map(str::to_owned)
                    .unwrap_or_else(|| self.source_name.clone());
                let message = item
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_owned();
                diagnostics.push(super::CompanionDiagnostic {
                    source,
                    code,
                    message,
                    severity: severity.to_owned(),
                    path: path.clone().unwrap_or_default(),
                    start_line,
                    start_column,
                    end_line,
                    end_column,
                });
            }
        }
        Some(PublishedDiagnostics {
            uri,
            path,
            version,
            diagnostics,
        })
    }

    /// Waits up to `timeout` for the next `publishDiagnostics` notification.
    pub fn next_diagnostics(&mut self, timeout: Duration) -> Option<PublishedDiagnostics> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(index) = self.pending.iter().position(Self::is_publish_diagnostics) {
                if let Some(message) = self.pending.remove(index) {
                    if let Some(published) = self.published_from_message(message) {
                        return Some(published);
                    }
                }
                continue;
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            match self.receiver.recv_timeout(remaining) {
                Ok(Ok(message)) => {
                    if Self::is_publish_diagnostics(&message) {
                        if let Some(published) = self.published_from_message(message) {
                            return Some(published);
                        }
                    } else {
                        self.pending.push_back(message);
                    }
                }
                Ok(Err(_)) | Err(_) => return None,
            }
        }
    }

    /// Collects any `publishDiagnostics` notifications already received.
    pub fn drain_diagnostics(&mut self) -> Vec<PublishedDiagnostics> {
        let mut published = Vec::new();
        let mut remaining = VecDeque::new();
        while let Some(message) = self.pending.pop_front() {
            if Self::is_publish_diagnostics(&message) {
                if let Some(item) = self.published_from_message(message) {
                    published.push(item);
                }
            } else {
                remaining.push_back(message);
            }
        }
        self.pending = remaining;
        while let Ok(Ok(message)) = self.receiver.try_recv() {
            if Self::is_publish_diagnostics(&message) {
                if let Some(item) = self.published_from_message(message) {
                    published.push(item);
                }
            } else {
                self.pending.push_back(message);
            }
        }
        published
    }

    /// Best-effort LSP shutdown (`shutdown` then `exit`) with forced kill and
    /// reap fallback. Idempotent; also invoked by `Drop`.
    pub fn shutdown(&mut self) {
        if self.shutdown_done {
            return;
        }
        self.shutdown_done = true;
        let already_exited = matches!(self.child.try_wait(), Ok(Some(_)));
        if !already_exited {
            if self.stdin.is_some() {
                let id = self.next_id;
                self.next_id += 1;
                let send_ok = self
                    .send(Message::Request {
                        id,
                        method: "shutdown".to_owned(),
                        params: Value::Null,
                    })
                    .is_ok();
                if send_ok {
                    let grace = Duration::from_millis(250).min(self.timeout);
                    let _ = self.wait_response(id, "shutdown", Instant::now() + grace);
                }
                let _ = self.send(Message::Notification {
                    method: "exit".to_owned(),
                    params: Value::Null,
                });
            }
            let deadline = Instant::now() + SHUTDOWN_GRACE;
            loop {
                match self.child.try_wait() {
                    Ok(Some(_)) => break,
                    Ok(None) => {
                        if Instant::now() >= deadline {
                            let _ = self.child.kill();
                            let _ = self.child.wait();
                            break;
                        }
                        thread::sleep(Duration::from_millis(5));
                    }
                    Err(_) => {
                        let _ = self.child.kill();
                        let _ = self.child.wait();
                        break;
                    }
                }
            }
        }
        self.stdin.take();
        if let Some(handle) = self.reader_thread.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for CompanionLspSession {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn position_value(value: Option<&Value>) -> u32 {
    value
        .and_then(Value::as_u64)
        .and_then(|value| u32::try_from(value).ok())
        .unwrap_or(0)
}

fn severity_name(severity: Option<u64>) -> &'static str {
    match severity {
        Some(2) => "warning",
        Some(3) | Some(4) => "info",
        Some(1) | None => "error",
        Some(_) => "info",
    }
}
