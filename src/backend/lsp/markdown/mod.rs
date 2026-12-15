use crate::ServerSpec;

pub const SPEC: ServerSpec = ServerSpec {
    language: "markdown",
    command: "marksman",
    args: &["server"],
};
