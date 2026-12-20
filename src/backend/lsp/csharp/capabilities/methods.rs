//! LSP method name constants.

pub const LSP_METHOD_INITIALIZE: &str = "initialize";
pub const LSP_METHOD_INITIALIZED: &str = "initialized";
pub const LSP_METHOD_DID_OPEN: &str = "textDocument/didOpen";
pub const LSP_METHOD_DID_CHANGE: &str = "textDocument/didChange";
pub const LSP_METHOD_DID_CLOSE: &str = "textDocument/didClose";
pub const LSP_METHOD_DID_SAVE: &str = "textDocument/didSave";
pub const LSP_METHOD_SHUTDOWN: &str = "shutdown";
pub const LSP_METHOD_EXIT: &str = "exit";
pub const LSP_METHOD_CANCEL_REQUEST: &str = "$/cancelRequest";
pub const LSP_METHOD_DIAGNOSTIC: &str = "textDocument/diagnostic";
pub const LSP_METHOD_PUBLISH_DIAGNOSTICS: &str = "textDocument/publishDiagnostics";
pub const LSP_METHOD_COMPLETION: &str = "textDocument/completion";
pub const LSP_METHOD_SIGNATURE_HELP: &str = "textDocument/signatureHelp";
pub const LSP_METHOD_HOVER: &str = "textDocument/hover";
pub const LSP_METHOD_DEFINITION: &str = "textDocument/definition";
pub const LSP_METHOD_IMPLEMENTATION: &str = "textDocument/implementation";
pub const LSP_METHOD_TYPE_DEFINITION: &str = "textDocument/typeDefinition";
pub const LSP_METHOD_REFERENCES: &str = "textDocument/references";
pub const LSP_METHOD_DOCUMENT_SYMBOL: &str = "textDocument/documentSymbol";
pub const LSP_METHOD_CODE_ACTION: &str = "textDocument/codeAction";
pub const LSP_METHOD_CODE_ACTION_RESOLVE: &str = "codeAction/resolve";
pub const LSP_METHOD_EXECUTE_COMMAND: &str = "workspace/executeCommand";
pub const LSP_METHOD_PREPARE_RENAME: &str = "textDocument/prepareRename";
pub const LSP_METHOD_RENAME: &str = "textDocument/rename";
pub const LSP_METHOD_COMPLETION_RESOLVE: &str = "completionItem/resolve";
