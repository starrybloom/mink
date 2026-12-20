//! Lean code action models and Roslyn `textDocument/codeAction` response
//! parsing. Discovery and title filtering are pure reads over the response.

use std::path::{Path, PathBuf};

use serde_json::Value;

use super::error::CodeActionError;
use crate::csharp::requests::Position;

/// Identity of a caret code action request: results are only valid for the
/// exact document revision, caret position, and diagnostic set they were
/// produced for. The fingerprint changes when background analysis updates the
/// caret's diagnostics at the same version, so stale menus are never reused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodeActionKey {
    pub path: PathBuf,
    pub version: i64,
    pub position: Position,
    pub diagnostics_fingerprint: u64,
}

impl CodeActionKey {
    pub fn new(path: impl Into<PathBuf>, version: i64, position: Position) -> Self {
        Self {
            path: path.into(),
            version,
            position,
            diagnostics_fingerprint: 0,
        }
    }

    /// Bind the key to a specific diagnostic set (see
    /// [`crate::csharp::code_actions::diagnostics_fingerprint`]).
    pub fn with_diagnostics_fingerprint(mut self, fingerprint: u64) -> Self {
        self.diagnostics_fingerprint = fingerprint;
        self
    }
}

/// One discoverable action with its title, kind, disabled state, and the full
/// payload needed to resolve and preview it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodeActionItem {
    pub title: String,
    pub kind: Option<String>,
    pub is_preferred: bool,
    pub disabled_reason: Option<String>,
    pub is_command: bool,
    pub resolve_data: Option<String>,
}

impl CodeActionItem {
    pub fn is_disabled(&self) -> bool {
        self.disabled_reason.is_some()
    }

    /// The full code action JSON to send to `codeAction/resolve`.
    pub fn resolve_payload(&self) -> Result<Value, CodeActionError> {
        let data = self.resolve_data.as_deref().ok_or_else(|| {
            CodeActionError::Malformed {
                message: format!(
                    "Code action '{}' has no payload to resolve",
                    self.title
                ),
            }
        })?;
        serde_json::from_str(data).map_err(|error| CodeActionError::Malformed {
            message: format!(
                "Code action '{}' has an invalid resolve payload: {error}",
                self.title
            ),
        })
    }
}

/// Parsed actions for one `(path, version, position)` key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodeActionList {
    pub key: CodeActionKey,
    pub actions: Vec<CodeActionItem>,
}

impl CodeActionList {
    /// Whether at least one enabled action is available for the caret cue.
    pub fn has_relevant_actions(&self) -> bool {
        self.actions.iter().any(|action| !action.is_disabled())
    }

    /// Case-insensitive title filtering that never mutates the list or source.
    pub fn filter(&self, query: &str) -> Vec<&CodeActionItem> {
        filter_actions(&self.actions, query)
    }
}

/// Filter actions by a case-insensitive title substring. An empty or
/// whitespace-only query returns every action in server order.
pub fn filter_actions<'a>(actions: &'a [CodeActionItem], query: &str) -> Vec<&'a CodeActionItem> {
    let needle = query.trim().to_lowercase();
    if needle.is_empty() {
        return actions.iter().collect();
    }
    actions
        .iter()
        .filter(|action| action.title.to_lowercase().contains(&needle))
        .collect()
}

fn disabled_reason(value: Option<&Value>) -> Option<String> {
    match value {
        None | Some(Value::Null) | Some(Value::Bool(false)) => None,
        Some(Value::Object(object)) => Some(
            object
                .get("reason")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
        ),
        Some(Value::Bool(true)) => Some(String::new()),
        Some(other) => Some(other.to_string()),
    }
}

/// Roslyn bundles nested quick actions into a parent command
/// (`roslyn.client.nestedCodeAction`) whose `data.NestedCodeActions` are the
/// independently resolvable child actions.
fn nested_children(object: &serde_json::Map<String, Value>) -> Option<&[Value]> {
    let command = object.get("command").filter(|command| !command.is_null())?;
    let name = command
        .as_str()
        .or_else(|| command.get("command").and_then(Value::as_str))?;
    if name != "roslyn.client.nestedCodeAction" {
        return None;
    }
    let children = object
        .get("data")?
        .get("NestedCodeActions")?
        .as_array()?;
    (!children.is_empty()).then_some(children.as_slice())
}

/// Roslyn's nested actions carry their full hierarchy in `CodeActionPath`;
/// joining it keeps flattened children unambiguous in a single menu.
fn nested_title(object: &serde_json::Map<String, Value>) -> Option<String> {
    let path = object
        .get("data")?
        .get("CodeActionPath")?
        .as_array()?;
    let segments: Vec<&str> = path.iter().filter_map(Value::as_str).collect();
    (!segments.is_empty()).then(|| segments.join(" → "))
}

fn parse_item(value: &Value, nested: bool) -> Option<CodeActionItem> {
    let object = value.as_object()?;
    let title = match nested.then(|| nested_title(object)).flatten() {
        Some(title) => title,
        None => object.get("title")?.as_str()?.to_string(),
    };
    let kind = object
        .get("kind")
        .and_then(Value::as_str)
        .map(str::to_string);
    let is_preferred = object
        .get("isPreferred")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    // Roslyn sends commands as strings or `{command, title, arguments}`
    // objects; any command is declined by the review.
    let is_command = object
        .get("command")
        .is_some_and(|command| !command.is_null());
    Some(CodeActionItem {
        title,
        kind,
        is_preferred,
        disabled_reason: disabled_reason(object.get("disabled")),
        is_command,
        resolve_data: Some(value.to_string()),
    })
}

/// Parse a `(Command | CodeAction)[]` result. Null, non-array, and entries
/// without a title yield an empty/skip result without failing the request.
/// Roslyn nested-action containers are flattened into their resolvable
/// children in server order.
pub fn parse_code_actions(
    value: &Value,
    path: &Path,
    version: i64,
    position: Position,
) -> CodeActionList {
    let mut actions = Vec::new();
    let mut stack: Vec<(&Value, bool)> = value
        .as_array()
        .map(|items| items.iter().rev().map(|item| (item, false)).collect())
        .unwrap_or_default();
    while let Some((value, nested)) = stack.pop() {
        let Some(object) = value.as_object() else {
            continue;
        };
        if let Some(children) = nested_children(object) {
            stack.extend(children.iter().rev().map(|child| (child, true)));
            continue;
        }
        if let Some(item) = parse_item(value, nested) {
            actions.push(item);
        }
    }
    CodeActionList {
        key: CodeActionKey::new(path, version, position),
        actions,
    }
}
