use crate::ServerSpec;

pub mod mdn_data;
pub mod service;

pub use service::{CssDialect, CssLanguageService};

pub const SPEC: ServerSpec = ServerSpec {
    language: "css",
    command: "vscode-css-language-server",
    args: &["--stdio"],
};
