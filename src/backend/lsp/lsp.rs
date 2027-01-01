//! LSP domain package: language server descriptors per supported language.

uniffi::setup_scaffolding!();

pub mod companion;
pub mod csharp;
pub mod css;
pub mod engine;
pub mod html;
pub mod javascript;
pub mod json;
pub mod markdown;
pub mod razor;
pub mod spelling;
pub mod sql;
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
pub use engine::{
    LanguageBackend, LanguageServerSession, ResolveEnv, StdioLaunch, StdioLspBackend, ToolResolver,
    TypeScriptLaunchPolicy, TypeScriptRevocation, TypeScriptSelection, TypeScriptToolSource,
    TypeScriptWorkspaceIdentity, TypeScriptRoutingAuthority, TypeScriptDocumentPermit, TypeScriptDocumentListener, TypeScriptDocumentSession, type_script_routing_authority,
};
pub use spelling::SpellingDiagnostic;

use std::path::Path;

/// Description of how to launch a language server for a language.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServerSpec {
    pub language: &'static str,
    pub command: &'static str,
    pub args: &'static [&'static str],
}

/// Resolves the language server specification for a language identifier.
pub fn server_spec(language: &str) -> Option<ServerSpec> {
    let normalized = language.trim().to_ascii_lowercase();
    if sql::is_sql_language(&normalized) {
        return Some(sql::POSTGRES_SPEC);
    }
    match normalized.as_str() {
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

/// Pure, zero-spawn availability probe for a companion language server.
///
/// HTML/CSS languages are served by built-in in-process providers (#816) and
/// are always available. TypeScript/JavaScript require the native `tsgo`
/// binary; SQL requires either `postgres-language-server` or `sqls`.
#[uniffi::export]
pub fn companion_tool_available(
    language: String,
    workspace_root: Option<String>,
    tools_dir: Option<String>,
) -> bool {
    let trimmed = language.trim().to_ascii_lowercase();
    if engine::typescript_policy::is_typescript(&trimmed) {
        // A path-only probe cannot prove current document ownership.
        return false;
    }
    let tools = tools_dir
        .as_deref()
        .map(Path::new)
        .filter(|path| !path.as_os_str().is_empty());
    let resolver = ToolResolver::new();
    if sql::is_sql_language(&trimmed) {
        let workspace = workspace_root
            .as_deref()
            .map(Path::new)
            .filter(|path| !path.as_os_str().is_empty());
        let has_postgres = resolver.available(
            sql::POSTGRES_COMMAND,
            sql::POSTGRES_COMMAND,
            tools,
        );
        let has_sqls = resolver.available(sql::SQLS_COMMAND, sql::SQLS_COMMAND, tools);
        return sql::select_sql_backend_for_process(None, workspace, has_postgres, has_sqls)
            .is_some();
    }
    let normalized = companion::normalize_companion_language(&trimmed);
    match normalized.as_str() {
        // Built-in in-process providers need no external binary.
        "html" | "css" | "scss" | "less" => true,
        "csharp" | "" => false,
        _ => match server_spec(&normalized) {
            Some(spec) => resolver.available(spec.command, spec.command, tools),
            None => false,
        },
    }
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
    if sql::is_sql_language(&language) {
        return Some("SQL".to_string());
    }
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
