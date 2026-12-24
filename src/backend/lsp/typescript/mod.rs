use crate::ServerSpec;

/// Native Go TypeScript/JavaScript language server (`tsgo`, #817).
///
/// Mink never spawns the Node.js `typescript-language-server` npm wrapper.
pub const SPEC: ServerSpec = ServerSpec {
    language: "typescript",
    command: "tsgo",
    args: &["--lsp", "--stdio"],
};
