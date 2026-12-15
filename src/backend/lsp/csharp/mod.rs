use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "csharp",
    command: "omnisharp",
    args: &["-lsp"],
};
