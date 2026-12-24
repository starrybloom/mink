use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "html",
    command: "vscode-html-language-server",
    args: &["--stdio"],
};
