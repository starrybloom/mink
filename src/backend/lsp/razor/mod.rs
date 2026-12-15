use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "razor",
    command: "rzls",
    args: &["--stdio"],
};
