use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "json",
    command: "vscode-json-language-server",
    args: &["--stdio"],
};
