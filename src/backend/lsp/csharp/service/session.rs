//! Owned C# language service session exposed to Swift through UniFFI.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use super::error::LspError;
use super::types::HoverResult;
use crate::csharp::capabilities::DEFAULT_REQUEST_TIMEOUT;
use crate::csharp::completion::{CompletionResult, request_completion};
use crate::csharp::hover::request_hover;
use crate::csharp::process::{RoslynHandle, RoslynOptions};
use crate::csharp::requests::Position;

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
        let options = roslyn_dir
            .filter(|dir| !dir.trim().is_empty())
            .map_or_else(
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

    /// Synchronize a C# buffer at `version`. Stale versions (older than the
    /// last synced one) are ignored, matching the session state machine.
    pub fn sync_document(&self, path: String, text: String, version: i64) -> Result<(), LspError> {
        let path = PathBuf::from(path);
        let mut documents = self.lock_documents();
        if documents
            .get(&path)
            .is_some_and(|document| version < document.version)
        {
            return Ok(());
        }
        self.handle
            .sync_document(path.clone(), text.clone(), version)
            .map_err(Self::request_failed)?;
        documents.insert(
            path,
            DocumentSnapshot {
                text: Arc::new(text),
                version,
            },
        );
        Ok(())
    }

    /// Close a C# buffer and drop its snapshot so later requests cannot use it.
    pub fn close_document(&self, path: String) -> Result<(), LspError> {
        let path = PathBuf::from(path);
        let mut documents = self.lock_documents();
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
    ) -> Result<CompletionResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        request_completion(
            &self.handle,
            &path,
            &text,
            version,
            Position::new(line, character),
            self.timeout,
        )
        .map_err(Self::request_failed)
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
