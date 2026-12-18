//! C# language server specification (Roslyn).
//!
//! The official Roslyn language server is
//! `Microsoft.CodeAnalysis.LanguageServer`, a .NET tool speaking LSP over
//! stdio. It takes no `initializationOptions`, supports incremental sync and
//! both push and pull diagnostics.

use crate::ServerSpec;

pub const ROSLYN_EXECUTABLE: &str = "Microsoft.CodeAnalysis.LanguageServer";
pub const ROSLYN_SHIM: &str = "roslyn-language-server";

pub const SPEC: ServerSpec = ServerSpec {
    language: "csharp",
    command: ROSLYN_EXECUTABLE,
    args: &["--stdio"],
};
