use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "css",
    command: "vscode-css-language-server",
    args: &["--stdio"],
};
