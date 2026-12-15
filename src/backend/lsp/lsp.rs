//! LSP domain package: language server descriptors per supported language.

pub mod csharp;
pub mod lsp_ffi;
pub mod markdown;
pub mod razor;
pub mod typescript;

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
