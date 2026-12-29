//! Shared language-backend contract (#815).
//!
//! Both the stdio LSP bridge and in-process providers (HTML/CSS) implement
//! this trait, and [`super::LanguageServerSession`] exposes one UniFFI surface
//! over any backend.

use std::path::Path;

use crate::csharp::completion::{CompletionItem, CompletionResult, CompletionReason};
use crate::csharp::listener::LanguageDiagnostic;
use crate::csharp::navigation::{
    NavigationResult, PeekResult, ReferenceSearchPage, ReferenceSearchValidation,
};
use crate::csharp::requests::{Position, Range};
use crate::csharp::service::{HoverResult, LspError, QuickAction, ReviewChange};
use crate::csharp::signature::SignatureHelp;

/// One language service backend for a single language.
///
/// Implementations are thread-safe and isolate their own failures; optional
/// capabilities that a server does not advertise degrade to unsupported or
/// empty results rather than panicking.
pub trait LanguageBackend: Send + Sync {
    fn bind_typescript(&self, _authorization: std::sync::Arc<super::typescript_routing::DocumentAuthorization>)
        -> Option<std::sync::Arc<dyn LanguageBackend>> { None }
    /// Normalized language identifier (for example `typescript`, `css`, `sql`).
    fn language_id(&self) -> &str;

    /// Synchronize a document revision with the backend.
    fn sync_document(&self, path: &Path, text: &str, version: i64) -> Result<(), LspError>;

    /// Close a document, dropping its server-side state.
    fn close_document(&self, path: &Path) -> Result<(), LspError>;

    fn completion(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        reason: CompletionReason,
    ) -> Result<CompletionResult, LspError>;

    fn resolve_completion(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        data: &str,
    ) -> Result<CompletionItem, LspError>;

    fn signature_help(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<Option<SignatureHelp>, LspError>;

    fn hover(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<HoverResult, LspError>;

    fn find_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError>;

    fn find_implementations(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError>;

    fn find_type_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<NavigationResult, LspError>;

    fn peek_definition(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        context_lines: u32,
    ) -> Result<PeekResult, LspError>;

    #[allow(clippy::too_many_arguments)]
    fn start_reference_search(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError>;

    fn next_reference_page(
        &self,
        search_id: &str,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError>;

    fn cancel_reference_search(&self, search_id: &str) -> bool;

    /// Revalidate staleness for an active reference search. Backends without a
    /// retained search cache report it as unavailable.
    fn validate_reference_search(
        &self,
        _search_id: &str,
    ) -> Result<ReferenceSearchValidation, LspError> {
        Err(LspError::RequestFailed {
            message: "Reference search validation is not supported by this language service"
                .to_string(),
        })
    }

    #[allow(clippy::too_many_arguments)]
    fn quick_actions(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        diagnostics: &[LanguageDiagnostic],
    ) -> Result<Vec<QuickAction>, LspError>;

    fn review_action(&self, path: &Path, payload: &str) -> Result<Vec<ReviewChange>, LspError>;

    fn rename_placeholder(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
    ) -> Result<String, LspError>;

    #[allow(clippy::too_many_arguments)]
    fn review_rename(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        new_name: &str,
    ) -> Result<Vec<ReviewChange>, LspError>;

    fn review_format(
        &self,
        path: &Path,
        text: &str,
        version: i64,
    ) -> Result<Vec<ReviewChange>, LspError>;

    fn review_format_selection(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        range: Range,
    ) -> Result<Vec<ReviewChange>, LspError>;

    /// Re-check reviewed changes against current server/session snapshots.
    /// The session performs snapshot validation itself; backends with extra
    /// state may override this hook.
    fn validate_review(&self, _changes: Vec<ReviewChange>) -> Result<(), LspError> {
        Ok(())
    }

    /// Stop the backend and release its resources. Idempotent.
    fn shutdown(&self);
}
