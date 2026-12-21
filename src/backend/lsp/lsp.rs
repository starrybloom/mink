//! LSP domain package: language server descriptors per supported language.

uniffi::setup_scaffolding!();

pub mod csharp;
pub mod markdown;
pub mod razor;
pub mod typescript;

pub use csharp::{
    CSharpSession, CompletionResult, DeclarationCounts, DeclarationSite, HoverResult,
    LanguageDiagnostic, LanguageListener, LspError, NavigationOperation, NavigationResult,
    NavigationStatus, NavigationTarget, OriginSymbol, PeekPreview, PeekResult, QuickAction,
    ReferenceDocumentState, ReferenceGroup, ReferenceQuery, ReferenceRow, ReferenceSearchPage,
    ReferenceSearchStatus, ReferenceSearchValidation, ReviewChange, UsageCountState,
    UsageCountValue,
};

/// Description of how to launch a language server for a language.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServerSpec {
    pub language: &'static str,
    pub command: &'static str,
    pub args: &'static [&'static str],
}

/// Resolves the language server specification for a language identifier.
pub fn server_spec(language: &str) -> Option<ServerSpec> {
    match language.trim().to_ascii_lowercase().as_str() {
        "typescript" | "ts" => Some(typescript::SPEC),
        "csharp" | "c#" | "cs" => Some(csharp::SPEC),
        "razor" => Some(razor::SPEC),
        "markdown" | "md" => Some(markdown::SPEC),
        _ => None,
    }
}

/// Returns the language server command for `language`, if supported.
#[uniffi::export]
pub fn lsp_server_command(language: String) -> Option<String> {
    server_spec(&language).map(|spec| spec.command.to_string())
}
