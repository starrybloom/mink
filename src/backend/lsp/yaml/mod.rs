use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "yaml",
    command: "yaml-language-server",
    args: &["--stdio"],
};
