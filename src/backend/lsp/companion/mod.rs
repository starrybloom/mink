//! Companion language diagnostics (#90): server specs, isolated per-source
//! routers, lightweight stdio sessions and zero-spawn local validators.

mod router;
mod session;
mod types;
mod validate;

pub use router::CompanionDiagnosticsRouter;
pub use session::{
    CompanionError, CompanionLspSession, PublishedDiagnostics, find_program_in_path_dirs,
};
pub use types::CompanionDiagnostic;
pub use validate::{validate_json_or_jsonc, validate_yaml_basic};

/// Normalizes a companion language identifier and common aliases. Mirrors the
/// plugins domain's [`crate::companion`]-style normalization for this crate.
pub fn normalize_companion_language(language: &str) -> String {
    match language.trim().to_ascii_lowercase().as_str() {
        "" => String::new(),
        "c#" | "cs" | "csharp" => "csharp".to_owned(),
        "ts" | "typescript" => "typescript".to_owned(),
        "tsx" | "typescriptreact" | "typescript-react" => "tsx".to_owned(),
        "js" | "javascript" | "mjs" | "cjs" => "javascript".to_owned(),
        "jsx" | "javascriptreact" | "javascript-react" => "jsx".to_owned(),
        "md" | "markdown" => "markdown".to_owned(),
        "mdx" => "mdx".to_owned(),
        "json" => "json".to_owned(),
        "jsonc" | "json5" => "jsonc".to_owned(),
        "yaml" | "yml" => "yaml".to_owned(),
        "html" | "htm" | "xhtml" => "html".to_owned(),
        "css" => "css".to_owned(),
        "scss" => "scss".to_owned(),
        "less" => "less".to_owned(),
        "xml" => "xml".to_owned(),
        "xaml" => "xaml".to_owned(),
        "msbuild" | "csproj" | "vbproj" | "fsproj" | "props" | "targets" => "msbuild".to_owned(),
        "razor" | "cshtml" => "razor".to_owned(),
        "toml" => "toml".to_owned(),
        "sql" => "sql".to_owned(),
        "graphql" | "gql" => "graphql".to_owned(),
        "protobuf" | "proto" => "protobuf".to_owned(),
        "shell" | "sh" | "bash" | "zsh" | "shellscript" | "console" => "shell".to_owned(),
        "dockerfile" | "docker" => "dockerfile".to_owned(),
        "patch" | "diff" => "patch".to_owned(),
        "plain" | "plain-text" | "plaintext" | "text" | "txt" => "plaintext".to_owned(),
        other => other.to_owned(),
    }
}

/// Display source name for a companion language, used to isolate diagnostic
/// stores. Passive and unknown languages return `None`.
pub fn companion_source_name(language: &str) -> Option<String> {
    let normalized = normalize_companion_language(language);
    let source = match normalized.as_str() {
        "typescript" | "tsx" => "TypeScript",
        "javascript" | "jsx" => "JavaScript",
        "yaml" => "YAML",
        "json" | "jsonc" => "JSON",
        "html" => "HTML",
        "css" | "scss" | "less" => "CSS",
        "markdown" | "mdx" => "Markdown",
        "razor" => "Razor",
        _ => return None,
    };
    Some(source.to_owned())
}

/// LSP `languageId` sent in `textDocument/didOpen`.
pub(crate) fn lsp_language_id(language: &str) -> String {
    let normalized = normalize_companion_language(language);
    match normalized.as_str() {
        "tsx" => "typescriptreact".to_owned(),
        "jsx" => "javascriptreact".to_owned(),
        "mdx" => "markdown".to_owned(),
        _ => normalized,
    }
}

/// Runs the zero-spawn local validator matching `language` (JSON, JSONC or
/// YAML); other languages return no diagnostics.
pub fn validate_document(text: &str, language: &str, path: &str) -> Vec<CompanionDiagnostic> {
    match normalize_companion_language(language).as_str() {
        "json" => validate_json_or_jsonc(text, false, path),
        "jsonc" => validate_json_or_jsonc(text, true, path),
        "yaml" => validate_yaml_basic(text, path),
        _ => Vec::new(),
    }
}
