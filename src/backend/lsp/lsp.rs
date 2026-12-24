//! LSP domain package: language server descriptors per supported language.

uniffi::setup_scaffolding!();

pub mod companion;
pub mod csharp;
pub mod css;
pub mod html;
pub mod javascript;
pub mod json;
pub mod markdown;
pub mod razor;
pub mod spelling;
pub mod typescript;
pub mod yaml;

pub use companion::CompanionDiagnostic;
pub use csharp::{
    CSharpSession, CompletionResult, DeclarationCounts, DeclarationSite, HoverResult,
    LanguageDiagnostic, LanguageListener, LspError, NavigationOperation, NavigationResult,
    NavigationStatus, NavigationTarget, OriginSymbol, PeekPreview, PeekResult, QuickAction,
    ReferenceDocumentState, ReferenceGroup, ReferenceQuery, ReferenceRow, ReferenceSearchPage,
    ReferenceSearchStatus, ReferenceSearchValidation, ReviewChange, UsageCountState,
    UsageCountValue,
};
pub use spelling::SpellingDiagnostic;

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
        "typescript" | "ts" | "tsx" | "javascript" | "js" | "jsx" => Some(typescript::SPEC),
        "csharp" | "c#" | "cs" => Some(csharp::SPEC),
        "razor" | "cshtml" => Some(razor::SPEC),
        "markdown" | "md" | "mdx" => Some(markdown::SPEC),
        "yaml" | "yml" => Some(yaml::SPEC),
        "json" | "jsonc" | "json5" => Some(json::SPEC),
        "html" | "htm" | "xhtml" => Some(html::SPEC),
        "css" | "scss" | "less" => Some(css::SPEC),
        _ => None,
    }
}

/// Returns the language server command for `language`, if supported.
#[uniffi::export]
pub fn lsp_server_command(language: String) -> Option<String> {
    server_spec(&language).map(|spec| spec.command.to_string())
}

/// Runs the zero-spawn local companion validator for `language` (#90/#91).
#[uniffi::export]
pub fn validate_companion_document(
    text: String,
    language: String,
    path: String,
) -> Vec<CompanionDiagnostic> {
    companion::validate_document(&text, &language, &path)
}

/// Display source name for a companion language, or `None` when the language
/// is passive, C# or unknown.
#[uniffi::export]
pub fn companion_source_name(language: String) -> Option<String> {
    companion::companion_source_name(&language)
}

/// Offline spelling diagnostics for `text` in `language` (#91).
#[uniffi::export]
pub fn check_spelling(
    text: String,
    language: String,
    custom_words: Vec<String>,
) -> Vec<SpellingDiagnostic> {
    spelling::check_spelling(&text, &language, &custom_words)
}
