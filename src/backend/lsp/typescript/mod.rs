use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "typescript",
    command: "typescript-language-server",
    args: &["--stdio"],
};
