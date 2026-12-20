//! Owned C# language service session exposed to Swift through UniFFI.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use super::error::LspError;
use super::types::HoverResult;
use crate::csharp::capabilities::DEFAULT_REQUEST_TIMEOUT;
use crate::csharp::capabilities::LSP_METHOD_SIGNATURE_HELP;
use crate::csharp::completion::{CompletionResult, request_completion};
use crate::csharp::hover::hover_params;
use crate::csharp::hover::request_hover;
use crate::csharp::listener::{LanguageEvents, LanguageListener};
use crate::csharp::process::{RoslynHandle, RoslynOptions};
use crate::csharp::requests::{Position, TypedRequest, file_uri};
use crate::csharp::session::is_csharp_path;
use crate::csharp::signature::{SignatureHelp, parse_signature_help};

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
    documents: Mutex<HashMap<PathBuf, DocumentSnapshot>>,
    timeout: Duration,
}

impl CSharpSession {
    fn lock_documents(&self) -> MutexGuard<'_, HashMap<PathBuf, DocumentSnapshot>> {
        self.documents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn snapshot(&self, path: &str) -> Result<(PathBuf, Arc<String>, i64), LspError> {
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
            documents: Mutex::new(HashMap::new()),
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
            documents: Mutex::new(HashMap::new()),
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
}
