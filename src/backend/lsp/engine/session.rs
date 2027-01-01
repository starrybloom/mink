//! UniFFI-facing generic language session (#815).
//!
//! [`LanguageServerSession`] owns the document snapshot map (accepted version
//! semantics shared with `CSharpSession`) and delegates every language request
//! to an [`Arc<dyn LanguageBackend>`]. It exports the same method surface as
//! `CSharpSession` so Swift can use either session interchangeably.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};

use crate::csharp::completion::{CompletionItem, CompletionReason, CompletionResult};
use crate::csharp::edits::{
    DocumentProposal, DocumentSnapshots, EditProposal, ProposalError, SyncedDocument,
};
use crate::csharp::listener::{LanguageDiagnostic, LanguageListener};
use crate::csharp::navigation::{
    NavigationResult, PeekResult, ReferenceListener, ReferenceSearchPage, ReferenceSearchValidation,
};
use crate::csharp::requests::{Position, Range, uri_path};
use crate::csharp::service::{
    HoverResult, LspError, QuickAction, ReviewChange, accepted_sync_version,
};
use crate::csharp::signature::SignatureHelp;

use super::backend::LanguageBackend;
use super::in_process::{InProcessCssBackend, InProcessHtmlBackend};
use super::stdio::StdioLspBackend;
use super::typescript_policy::{TypeScriptLaunchPolicy, TypeScriptToolSource};
use super::typescript_routing::{
    DocumentAuthorization, TypeScriptDocumentListener, TypeScriptDocumentPermit,
};

#[derive(Clone)]
struct DocumentSnapshot {
    binding_id: Option<String>,
    text: Arc<String>,
    version: i64,
}

struct SessionSnapshots {
    documents: HashMap<PathBuf, DocumentSnapshot>,
}

impl DocumentSnapshots for SessionSnapshots {
    fn synced_document(&self, uri: &str) -> Option<SyncedDocument<'_>> {
        self.documents
            .get(&uri_path(uri)?)
            .map(|document| SyncedDocument {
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
    documents: Arc<Mutex<HashMap<PathBuf, DocumentSnapshot>>>,
    origin: Option<(Arc<TypeScriptLaunchPolicy>, String, TypeScriptToolSource)>,
    authorization: Option<Arc<DocumentAuthorization>>,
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
            origin: None,
            authorization: None,
            documents: Arc::new(Mutex::new(HashMap::new())),
        })
    }

    fn authorize(&self) -> Result<(), LspError> {
        if self.origin.is_some()
            && self
                .authorization
                .as_ref()
                .is_none_or(|authorization| !authorization.current())
        {
            return Err(LspError::Unavailable {
                message: "TypeScript requires a current immutable document session".to_owned(),
            });
        }
        Ok(())
    }

    pub(super) fn from_typescript_backend(
        backend: Arc<dyn LanguageBackend>,
        workspace_root: PathBuf,
        policy: Arc<TypeScriptLaunchPolicy>,
        owner: String,
        source: TypeScriptToolSource,
    ) -> Arc<Self> {
        Arc::new(Self {
            backend,
            workspace_root,
            documents: Arc::new(Mutex::new(HashMap::new())),
            origin: Some((policy, owner, source)),
            authorization: None,
        })
    }

    fn snapshot(&self, path: &str) -> Result<(PathBuf, Arc<String>, i64), LspError> {
        self.authorize()?;
        let path = PathBuf::from(path);
        let path = if self.authorization.is_some() {
            path.canonicalize().map_err(|error| LspError::Unavailable { message: format!("Document path is no longer verifiable: {error}") })?
        } else { path };
        if self
            .authorization
            .as_ref()
            .is_some_and(|authorization| !authorization.path_matches(&path))
        {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let documents = self.lock_documents();
        let document = documents
            .get(&path)
            .ok_or_else(|| LspError::InvalidDocument {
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
            let unavailable = || ProposalError::DocumentNotSynced {
                uri: uri.to_string(),
            };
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
            let workspace_root =
                workspace.get_or_insert_with(|| self.workspace_root.canonicalize().ok());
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
                    binding_id: None,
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
    pub fn bind_document(
        &self,
        document: Arc<TypeScriptDocumentPermit>,
        listener: Arc<dyn TypeScriptDocumentListener>,
    ) -> Result<Arc<TypeScriptDocumentSession>, LspError> {
        let Some((policy, owner, source)) = &self.origin else {
            return Err(LspError::Unavailable {
                message: "Not a TypeScript process session".to_owned(),
            });
        };
        if !document.current() || &document.owner != owner || document.root != self.workspace_root {
            return Err(LspError::Unavailable {
                message: "TypeScript document owner changed".to_owned(),
            });
        }
        let authorization = Arc::new(DocumentAuthorization {
            permit: document,
            policy: Arc::clone(policy),
            generation: policy.document_generation(),
            source: *source,
            listener,
        });
        if !authorization.current() {
            return Err(LspError::Unavailable {
                message: "TypeScript policy changed".to_owned(),
            });
        }
        let backend = self
            .backend
            .bind_typescript(Arc::clone(&authorization))
            .ok_or_else(|| LspError::Unavailable {
                message: "TypeScript process is no longer available".to_owned(),
            })?;
        let session = Arc::new(Self {
            backend,
            workspace_root: self.workspace_root.clone(),
            documents: Arc::clone(&self.documents),
            origin: self.origin.clone(),
            authorization: Some(Arc::clone(&authorization)),
        });
        Ok(Arc::new(TypeScriptDocumentSession {
            searches: Mutex::new(HashSet::new()),
            session,
            authorization,
        }))
    }

    /// Explicitly stop the backend even when other handles retain this session.
    /// This blocks while the process exits; call off the UI thread.
    pub fn shutdown(&self) {
        self.backend.shutdown();
    }

    /// Open a language session for `language`, selecting the built-in
    /// in-process backend for HTML/CSS/SCSS/Less and the stdio backend for
    /// external SQL servers. TypeScript requires `TypeScriptSelection::open`.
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
        self.authorize()?;
        if self.authorization.as_ref().is_some_and(|authorization| {
            !authorization.path_matches(std::path::Path::new(&path))
                || version != authorization.permit.content_revision
        }) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document revision".to_owned(),
            });
        }
        let path = PathBuf::from(path);
        let path = if self.authorization.is_some() {
            path.canonicalize().map_err(|error| LspError::Unavailable { message: format!("Document path is no longer verifiable: {error}") })?
        } else { path };
        let mut documents = self.lock_documents();
        let current = documents.get(&path).filter(|document| self.authorization.as_ref().is_none_or(|authorization|
            document.binding_id.as_deref() == Some(&authorization.permit.binding_id())))
            .map(|document| document.version);
        let Some(normalized) = accepted_sync_version(current, version) else {
            return Ok(());
        };
        self.backend.sync_document(&path, &text, normalized)?;
        documents.insert(
            path,
            DocumentSnapshot {
                binding_id: self.authorization.as_ref().map(|authorization| authorization.permit.binding_id()),
                text: Arc::new(text),
                version: normalized,
            },
        );
        Ok(())
    }

    /// Close a buffer and drop its snapshot.
    pub fn close_document(&self, path: String) -> Result<(), LspError> {
        self.authorize()?;
        let path = PathBuf::from(path);
        let path = if self.authorization.is_some() {
            path.canonicalize().map_err(|error| LspError::Unavailable { message: format!("Document path is no longer verifiable: {error}") })?
        } else { path };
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
        self.backend
            .resolve_completion(&path, &text, version, &data)
    }

    pub async fn signature_help(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<Option<SignatureHelp>, LspError> {
        let (path, text, version) = self.snapshot(&path)?;
        self.backend
            .signature_help(&path, &text, version, Position::new(line, character))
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
        self.authorize()?;
        self.backend
            .next_reference_page(&search_id, offset, page_size)
    }

    pub fn cancel_reference_search(&self, search_id: String) -> bool {
        if self.authorize().is_err() { return false; }
        self.backend.cancel_reference_search(&search_id)
    }

    pub fn validate_reference_search(
        &self,
        search_id: String,
    ) -> Result<ReferenceSearchValidation, LspError> {
        self.authorize()?;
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

    pub fn review_action(
        &self,
        path: String,
        payload: String,
    ) -> Result<Vec<ReviewChange>, LspError> {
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
        self.authorize()?;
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

/// An immutable route captured before enqueue; it can never acquire a later permit.
#[derive(uniffi::Object)]
pub struct TypeScriptDocumentSession {
    session: Arc<LanguageServerSession>,
    authorization: Arc<DocumentAuthorization>,
    searches: Mutex<HashSet<String>>,
}
#[uniffi::export]
impl TypeScriptDocumentSession {
    pub fn binding_id(&self) -> String {
        self.authorization.permit.binding_id()
    }
    pub fn sync_document(&self, path: String, text: String, version: i64) -> Result<(), LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.sync_document(path, text, version)?;
        self.session.authorize()?;
        Ok(result)
    }

    pub fn close_document(&self, path: String) -> Result<(), LspError> {
        if !self.authorization.permit.was_bound_path(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable { message: "Close does not match the captured binding".to_owned() });
        }
        self.session.backend.close_document(&self.authorization.permit.canonical)?;
        let mut documents = self.session.lock_documents();
        if documents.get(&self.authorization.permit.canonical).is_some_and(|snapshot|
            snapshot.binding_id.as_deref() == Some(&self.binding_id())) {
            documents.remove(&self.authorization.permit.canonical);
        }
        Ok(())
    }

    pub async fn completion(
        &self,
        path: String,
        line: u32,
        character: u32,
        reason: CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .completion(path, line, character, reason)
            .await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn resolve_completion(
        &self,
        path: String,
        data: String,
    ) -> Result<CompletionItem, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.resolve_completion(path, data).await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn signature_help(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<Option<SignatureHelp>, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.signature_help(path, line, character).await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn hover(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<HoverResult, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.hover(path, line, character).await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn find_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.find_definition(path, line, character).await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn find_implementations(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .find_implementations(path, line, character)
            .await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn find_type_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .find_type_definition(path, line, character)
            .await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn peek_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
        context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .peek_definition(path, line, character, context_lines)
            .await?;
        self.session.authorize()?;
        Ok(result)
    }

    pub async fn start_reference_search(
        &self,
        path: String,
        line: u32,
        character: u32,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .start_reference_search(path, line, character, include_declaration, page_size)
            .await?;
        self.session.authorize()?;
        self.searches.lock().unwrap_or_else(|error| error.into_inner()).insert(result.search_id.clone());
        Ok(result)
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
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .start_reference_search(path, line, character, include_declaration, page_size)
            .await?;
        self.session.authorize()?;
        if let Some(listener) = listener {
            listener.first_page(result.clone());
        }
        self.searches.lock().unwrap_or_else(|error| error.into_inner()).insert(result.search_id.clone());
        Ok(result)
    }

    pub fn reference_search_page(
        &self,
        search_id: String,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        if !self.searches.lock().unwrap_or_else(|error| error.into_inner()).contains(&search_id) {
            return Err(LspError::Unavailable { message: "Search does not belong to this immutable binding".to_owned() });
        }
        self.session.authorize()?;
        let result = self
            .session
            .reference_search_page(search_id, offset, page_size)?;
        self.session.authorize()?;
        Ok(result)
    }

    pub fn cancel_reference_search(&self, search_id: String) -> bool {
        if !self.searches.lock().unwrap_or_else(|error| error.into_inner()).contains(&search_id) { return false; }
        if !self.authorization.current() {
            return false;
        }
        self.session.cancel_reference_search(search_id)
    }

    pub fn validate_reference_search(
        &self,
        search_id: String,
    ) -> Result<ReferenceSearchValidation, LspError> {
        if !self.searches.lock().unwrap_or_else(|error| error.into_inner()).contains(&search_id) {
            return Err(LspError::Unavailable { message: "Search does not belong to this immutable binding".to_owned() });
        }
        self.session.authorize()?;
        let result = self.session.validate_reference_search(search_id)?;
        self.session.authorize()?;
        Ok(result)
    }

    pub fn quick_actions(
        &self,
        path: String,
        line: u32,
        character: u32,
        diagnostics: Vec<LanguageDiagnostic>,
    ) -> Result<Vec<QuickAction>, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .quick_actions(path, line, character, diagnostics)?;
        self.session.authorize()?;
        Ok(result)
    }

    pub fn review_action(
        &self,
        path: String,
        payload: String,
    ) -> Result<Vec<ReviewChange>, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.review_action(path, payload)?;
        self.session.authorize()?;
        self.validate_destinations(&result)?;
        Ok(result)
    }

    pub fn rename_placeholder(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<String, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.rename_placeholder(path, line, character)?;
        self.session.authorize()?;
        Ok(result)
    }

    pub fn review_rename(
        &self,
        path: String,
        line: u32,
        character: u32,
        new_name: String,
    ) -> Result<Vec<ReviewChange>, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self
            .session
            .review_rename(path, line, character, new_name)?;
        self.session.authorize()?;
        self.validate_destinations(&result)?;
        Ok(result)
    }

    pub fn review_format_selection(
        &self,
        path: String,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.review_format_selection(path, range)?;
        self.session.authorize()?;
        self.validate_destinations(&result)?;
        Ok(result)
    }

    pub fn review_format(&self, path: String) -> Result<Vec<ReviewChange>, LspError> {
        self.session.authorize()?;
        if !self.authorization.path_matches(std::path::Path::new(&path)) {
            return Err(LspError::Unavailable {
                message: "Stale TypeScript document binding".to_owned(),
            });
        }
        let result = self.session.review_format(path)?;
        self.session.authorize()?;
        self.validate_destinations(&result)?;
        Ok(result)
    }

    pub fn validate_review(&self, changes: Vec<ReviewChange>) -> Result<(), LspError> {
        self.validate_destinations(&changes)?;
        self.session.authorize()?;
        let result = self.session.validate_review(changes)?;
        self.session.authorize()?;
        Ok(result)
    }
}

impl TypeScriptDocumentSession {
    fn validate_destinations(&self, changes: &[ReviewChange]) -> Result<(), LspError> {
        for change in changes {
            if uri_path(&change.uri).is_none_or(|path| !self.authorization.destination_matches(&path, change.version)) {
                return Err(LspError::Unavailable { message: "Edit destination requires a current document authorization".to_owned() });
            }
        }
        Ok(())
    }
}
