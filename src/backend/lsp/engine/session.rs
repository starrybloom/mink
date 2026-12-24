//! UniFFI-facing generic language session (#815).
//!
//! [`LanguageServerSession`] owns the document snapshot map (accepted version
//! semantics shared with `CSharpSession`) and delegates every language request
//! to an [`Arc<dyn LanguageBackend>`]. It exports the same method surface as
//! `CSharpSession` so Swift can use either session interchangeably.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};

use crate::csharp::completion::{CompletionItem, CompletionReason, CompletionResult};
use crate::csharp::edits::{
    DocumentProposal, DocumentSnapshots, EditProposal, ProposalError, SyncedDocument,
};
use crate::csharp::listener::{LanguageDiagnostic, LanguageListener};
use crate::csharp::navigation::{
    NavigationResult, PeekResult, ReferenceListener, ReferenceSearchPage,
    ReferenceSearchValidation,
};
use crate::csharp::requests::{Position, Range, uri_path};
use crate::csharp::service::{
    HoverResult, LspError, QuickAction, ReviewChange, accepted_sync_version,
};
use crate::csharp::signature::SignatureHelp;

use super::backend::LanguageBackend;
use super::in_process::{InProcessCssBackend, InProcessHtmlBackend};
use super::stdio::StdioLspBackend;

#[derive(Clone)]
struct DocumentSnapshot {
    text: Arc<String>,
    version: i64,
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

/// One language service session backed by any [`LanguageBackend`].
#[derive(uniffi::Object)]
pub struct LanguageServerSession {
    backend: Arc<dyn LanguageBackend>,
    workspace_root: PathBuf,
    documents: Mutex<HashMap<PathBuf, DocumentSnapshot>>,
}

impl LanguageServerSession {
    fn lock_documents(&self) -> MutexGuard<'_, HashMap<PathBuf, DocumentSnapshot>> {
        self.documents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Wrap an already-constructed backend (for example an in-process HTML or
    /// CSS service) in the shared UniFFI session surface.
    pub fn from_backend(backend: Arc<dyn LanguageBackend>, workspace_root: PathBuf) -> Arc<Self> {
        Arc::new(Self {
            backend,
            workspace_root,
            documents: Mutex::new(HashMap::new()),
        })
    }

    fn snapshot(&self, path: &str) -> Result<(PathBuf, Arc<String>, i64), LspError> {
        let path = PathBuf::from(path);
        let documents = self.lock_documents();
        let document = documents.get(&path).ok_or_else(|| LspError::InvalidDocument {
            message: format!(
                "Document is not open in the {} language service: {}",
                self.backend.language_id(),
                path.display()
            ),
        })?;
        Ok((path, Arc::clone(&document.text), document.version))
    }

    fn review_snapshots(&self) -> SessionSnapshots {
        SessionSnapshots {
            documents: self.lock_documents().clone(),
        }
    }

    fn load_destinations<'a>(
        &self,
        snapshots: &mut SessionSnapshots,
        uris: impl Iterator<Item = &'a str>,
    ) -> Result<(), ProposalError> {
        let mut destinations: HashMap<PathBuf, &str> = HashMap::new();
        let mut workspace: Option<Option<PathBuf>> = None;
        for uri in uris {
            let unavailable = || ProposalError::DocumentNotSynced { uri: uri.to_string() };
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
            let workspace_root = workspace.get_or_insert_with(|| self.workspace_root.canonicalize().ok());
            if !workspace_root
                .as_ref()
                .is_some_and(|dir| canonical.starts_with(dir))
                || !canonical.is_file()
            {
                return Err(unavailable());
            }
            let text = std::fs::read_to_string(&canonical).map_err(|_| unavailable())?;
            snapshots.documents.insert(
                path,
                DocumentSnapshot {
                    text: Arc::new(text),
                    version: 0,
                },
            );
        }
        Ok(())
    }

    fn start_reference_search_at(
        &self,
        path: &str,
        line: u32,
        character: u32,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        let (path, text, version) = self.snapshot(path)?;
        self.backend.start_reference_search(
            &path,
            &text,
            version,
            Position::new(line, character),
            include_declaration,
            page_size,
        )
    }
}

#[uniffi::export]
impl LanguageServerSession {
    /// Open a language session for `language`, selecting the built-in
    /// in-process backend for HTML/CSS/SCSS/Less and the stdio backend for
    /// external servers (`tsgo`, `postgres-language-server`, `sqls`).
    #[uniffi::constructor]
    pub fn open(
        language: String,
        workspace_root: String,
        file_path: Option<String>,
        tools_dir: Option<String>,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        let root = PathBuf::from(&workspace_root);
        let normalized = language.trim().to_ascii_lowercase();
        let backend: Arc<dyn LanguageBackend> = match normalized.as_str() {
            "html" | "htm" | "xhtml" => InProcessHtmlBackend::open(root.clone(), listener),
            "css" | "scss" | "sass" | "less" => {
                InProcessCssBackend::open(&normalized, root.clone(), listener)
            }
            _ => {
                let file = file_path
                    .filter(|path| !path.trim().is_empty())
                    .map(PathBuf::from);
                let tools = tools_dir
                    .filter(|dir| !dir.trim().is_empty())
                    .map(PathBuf::from);
                StdioLspBackend::open_for_file(
                    &language,
                    &root,
                    file.as_deref(),
                    tools.as_deref(),
                    listener,
                )?
            }
        };
        Ok(Self::from_backend(backend, root))
    }

    /// Open a generic stdio language session for `language` rooted at
    /// `workspace_root`. `tools_dir` is the optional bundled companion tools
    /// directory searched before `~/.mink/tools` and `PATH`.
    #[uniffi::constructor]
    pub fn open_stdio(
        language: String,
        workspace_root: String,
        tools_dir: Option<String>,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<Self>, LspError> {
        let root = PathBuf::from(&workspace_root);
        let tools = tools_dir
            .filter(|dir| !dir.trim().is_empty())
            .map(PathBuf::from);
        let backend: Arc<dyn LanguageBackend> =
            StdioLspBackend::open(&language, &root, tools.as_deref(), listener)?;
        Ok(Self::from_backend(backend, root))
    }

    /// Synchronize a buffer at `version`. Stale versions, same-version repeats
    /// and non-positive first versions (normalized to 1) follow the same rules
    /// as `CSharpSession`.
    pub fn sync_document(&self, path: String, text: String, version: i64) -> Result<(), LspError> {
        let path = PathBuf::from(path);
        let mut documents = self.lock_documents();
        let current = documents.get(&path).map(|document| document.version);
        let Some(normalized) = accepted_sync_version(current, version) else {
            return Ok(());
        };
        self.backend.sync_document(&path, &text, normalized)?;
        documents.insert(
            path,
            DocumentSnapshot {
                text: Arc::new(text),
                version: normalized,
            },
        );
        Ok(())
    }

    /// Close a buffer and drop its snapshot.
    pub fn close_document(&self, path: String) -> Result<(), LspError> {
        let path = PathBuf::from(path);
        self.backend.close_document(&path)?;
        self.lock_documents().remove(&path);
        Ok(())
    }

    pub async fn completion(
        &self,
        path: String,
        line: u32,
        character: u32,
        reason: CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.completion(
            &path,
            &text,
            version,
            Position::new(line, character),
            reason,
        )
    }

    pub async fn resolve_completion(
        &self,
        path: String,
        data: String,
    ) -> Result<CompletionItem, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.resolve_completion(&path, &text, version, &data)
    }

    pub async fn signature_help(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<Option<SignatureHelp>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.signature_help(
            &path,
            &text,
            version,
            Position::new(line, character),
        )
    }

    pub async fn hover(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<HoverResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .hover(&path, &text, version, Position::new(line, character))
    }

    pub async fn find_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .find_definition(&path, &text, version, Position::new(line, character))
    }

    pub async fn find_implementations(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .find_implementations(&path, &text, version, Position::new(line, character))
    }

    pub async fn find_type_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .find_type_definition(&path, &text, version, Position::new(line, character))
    }

    pub async fn peek_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
        context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.peek_definition(
            &path,
            &text,
            version,
            Position::new(line, character),
            context_lines,
        )
    }

    pub async fn start_reference_search(
        &self,
        path: String,
        line: u32,
        character: u32,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        self.start_reference_search_at(&path, line, character, include_declaration, page_size)
    }

    pub async fn stream_reference_search(
        &self,
        path: String,
        line: u32,
        character: u32,
        include_declaration: bool,
        page_size: u32,
        listener: Option<Arc<dyn ReferenceListener>>,
    ) -> Result<ReferenceSearchPage, LspError> {
        let page =
            self.start_reference_search_at(&path, line, character, include_declaration, page_size)?;
        if let Some(listener) = listener {
            listener.first_page(page.clone());
        }
        Ok(page)
    }

    pub fn reference_search_page(
        &self,
        search_id: String,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        self.backend
            .next_reference_page(&search_id, offset, page_size)
    }

    pub fn cancel_reference_search(&self, search_id: String) -> bool {
        self.backend.cancel_reference_search(&search_id)
    }

    pub fn validate_reference_search(
        &self,
        search_id: String,
    ) -> Result<ReferenceSearchValidation, LspError> {
        self.backend.validate_reference_search(&search_id)
    }

    pub fn quick_actions(
        &self,
        path: String,
        line: u32,
        character: u32,
        diagnostics: Vec<LanguageDiagnostic>,
    ) -> Result<Vec<QuickAction>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.quick_actions(
            &path,
            &text,
            version,
            Position::new(line, character),
            &diagnostics,
        )
    }

    pub fn review_action(&self, path: String, payload: String) -> Result<Vec<ReviewChange>, LspError> {
        let (path, _text, _version) = self.snapshot(&path)?;
        self.backend.review_action(&path, &payload)
    }

    pub fn rename_placeholder(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<String, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .rename_placeholder(&path, &text, version, Position::new(line, character))
    }

    pub fn review_rename(
        &self,
        path: String,
        line: u32,
        character: u32,
        new_name: String,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.review_rename(
            &path,
            &text,
            version,
            Position::new(line, character),
            &new_name,
        )
    }

    pub fn review_format_selection(
        &self,
        path: String,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .review_format_selection(&path, &text, version, range)
    }

    pub fn review_format(&self, path: String) -> Result<Vec<ReviewChange>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend.review_format(&path, &text, version)
    }

    pub fn validate_review(&self, changes: Vec<ReviewChange>) -> Result<(), LspError> {
        let changes_for_backend = changes.clone();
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
        let mut snapshots = self.review_snapshots();
        self.load_destinations(&mut snapshots, proposal.affected_uris())?;
        proposal.revalidate(&snapshots)?;
        self.backend.validate_review(changes_for_backend)?;
        Ok(())
    }
}
