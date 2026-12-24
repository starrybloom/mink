use crate::ServerSpec;

pub mod service;

pub use service::HtmlLanguageService;

pub const SPEC: ServerSpec = ServerSpec {
    language: "html",
    command: "vscode-html-language-server",
    args: &["--stdio"],
};
