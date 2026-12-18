//! Request and notification parameter builders.

use serde_json::{Value, json};

use super::types::{Position, Range};
use crate::csharp::capabilities::client_capabilities;

pub fn did_open_params(uri: &str, version: i64, text: &str) -> Value {
    json!({
        "textDocument": { "uri": uri, "languageId": "csharp", "version": version, "text": text }
    })
}

pub fn did_change_params(uri: &str, version: i64, text: &str) -> Value {
    json!({
        "textDocument": { "uri": uri, "version": version },
        "contentChanges": [ { "text": text } ]
    })
}

pub fn did_close_params(uri: &str) -> Value {
    json!({ "textDocument": { "uri": uri } })
}

/// One incremental `textDocument/didChange` content change.
pub fn did_change_incremental_params(
    uri: &str,
    version: i64,
    range: Range,
    new_text: &str,
) -> Value {
    json!({
        "textDocument": { "uri": uri, "version": version },
        "contentChanges": [{
            "range": {
                "start": { "line": range.start.line, "character": range.start.character },
                "end": { "line": range.end.line, "character": range.end.character }
            },
            "text": new_text
        }]
    })
}

/// `initialize` parameters: process id omitted (null), an explicit root URI
/// and optional workspace folder. Roslyn takes no `initializationOptions`.
pub fn initialize_params(root_uri: Option<&str>, workspace_name: Option<&str>) -> Value {
    let workspace_folders = root_uri.map(|uri| {
        json!([{
            "uri": uri,
            "name": workspace_name.unwrap_or("workspace")
        }])
    });
    json!({
        "processId": null,
        "rootUri": root_uri,
        "workspaceFolders": workspace_folders,
        "capabilities": client_capabilities()
    })
}

/// `solution/open` notification parameters: Roslyn opens a `.sln`/`.slnx`
/// solution natively.
pub fn solution_open_params(solution_uri: &str) -> Value {
    json!({ "solution": solution_uri })
}

/// `project/open` notification parameters for one or more `.csproj` files.
pub fn project_open_params(project_uris: &[String]) -> Value {
    json!({ "projects": project_uris })
}

pub fn references_params(position: Position, include_declaration: bool) -> Value {
    json!({
        "position": { "line": position.line, "character": position.character },
        "context": { "includeDeclaration": include_declaration }
    })
}
