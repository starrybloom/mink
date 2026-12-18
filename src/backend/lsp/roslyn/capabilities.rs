//! Server capability parsing and client capability negotiation.
//!
//! All capability payloads are plain `serde_json::Value`; the lean engine
//! parses only the fields it actually acts on (position encoding, text sync
//! mode, pull diagnostics, completion and signature-help triggers).

use std::path::PathBuf;
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};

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
pub const LSP_METHOD_COMPLETION_RESOLVE: &str = "completionItem/resolve";

/// Maximum automatic restarts of the sidecar before a manual retry is required.
pub const MAX_RESTARTS_PER_MINUTE: usize = 3;
/// Rolling window over which restart attempts are counted.
pub const MAX_RESTARTS_WINDOW: Duration = Duration::from_secs(60);
/// Parent ceiling on requests awaiting a server response.
pub const MAX_PENDING_REQUESTS: usize = 64;
/// Default per-request deadline. The UI has the same timeout plus a small grace.
pub const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

/// Whether a restart is allowed: fewer than [`MAX_RESTARTS_PER_MINUTE`]
/// attempts inside the rolling window. Used to bound automatic recovery before
/// surfacing a manual retry.
pub fn restart_allowed(attempt_times: &[Instant], now: Instant) -> bool {
    let recent = attempt_times
        .iter()
        .filter(|t| now.saturating_duration_since(**t) <= MAX_RESTARTS_WINDOW)
        .count();
    recent < MAX_RESTARTS_PER_MINUTE
}

/// Out-of-workspace directory for Roslyn's extension log output.
///
/// Roslyn writes extension diagnostics and MSBuild build-host logs relative to
/// `--extensionLogDirectory`. Pointing it inside Mink's private state directory
/// keeps user repositories free of untracked log folders.
pub fn roslyn_log_dir() -> PathBuf {
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .filter(|path| path.is_absolute());
    match home {
        Some(home) => home.join(".mink").join("roslyn-logs"),
        None => std::env::temp_dir().join("mink-roslyn-logs"),
    }
}

/// Client capabilities actually implemented by this engine. Snippets,
/// workspace edits, code lenses and code actions are deliberately not
/// advertised until those paths exist.
///
/// Dynamic registration is advertised because Roslyn registers pull
/// diagnostics, synchronization and completion providers after `initialized`.
/// Declaring `textDocument.diagnostic` negotiates pull diagnostics, and
/// `workspace.diagnostic.refreshSupport` opts into server-initiated
/// `workspace/diagnostic/refresh` requests when its inputs (restore, framework
/// switch, disk changes) invalidate published results.
pub fn client_capabilities() -> Value {
    let text_document = json!({
        "synchronization": {
            "dynamicRegistration": true,
            "didSave": true
        },
        "publishDiagnostics": {
            "relatedInformation": true,
            "codeDescriptionSupport": true
        },
        "diagnostic": {
            "dynamicRegistration": true,
            "relatedInformation": true
        },
        "completion": {
            "contextSupport": true,
            "dynamicRegistration": true,
            "completionItem": {
                "snippetSupport": false,
                "commitCharactersSupport": false,
                "documentationFormat": ["markdown", "plaintext"],
                "deprecatedSupport": true,
                "preselectSupport": true,
                "insertReplaceSupport": false,
                "labelDetailsSupport": true,
                "resolveSupport": {
                    "properties": ["documentation", "detail", "additionalTextEdits"]
                }
            },
            // Roslyn hoists shared fields into `itemDefaults` for huge lists;
            // advertising the supported defaults keeps frames small.
            "completionList": {
                "itemDefaults": [
                    "commitCharacters",
                    "editRange",
                    "insertTextFormat",
                    "insertTextMode",
                    "data"
                ]
            }
        },
        "definition": { "linkSupport": true },
        "implementation": { "linkSupport": true },
        "typeDefinition": { "linkSupport": true },
        "references": {},
        "documentSymbol": { "hierarchicalDocumentSymbolSupport": true },
        "hover": { "contentFormat": ["markdown", "plaintext"] },
        "signatureHelp": {
            "contextSupport": true,
            "signatureInformation": {
                "documentationFormat": ["plaintext"],
                "parameterInformation": { "labelOffsetSupport": true },
                "activeParameterSupport": true
            }
        }
    });

    json!({
        "general": { "positionEncodings": ["utf-16"] },
        "window": { "workDoneProgress": true },
        "textDocument": text_document,
        "workspace": {
            "configuration": true,
            "workspaceFolders": true,
            "didChangeConfiguration": { "dynamicRegistration": true },
            "diagnostic": { "refreshSupport": true }
        }
    })
}

/// The editor only offers and implements UTF-16 positions.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PositionEncoding {
    Utf16,
}

/// A retained capability snapshot, keyed by service generation so a response
/// from a previous server process cannot be mistaken for current capabilities.
#[derive(Debug, Clone)]
pub struct LanguageCapabilities {
    pub initialize: Value,
    pub position_encoding: PositionEncoding,
    pub completion_triggers: Vec<String>,
    pub completion_resolve_provider: bool,
    pub all_commit_characters: Vec<String>,
    pub signature_help_triggers: Vec<String>,
    pub signature_help_retriggers: Vec<String>,
    /// The server negotiated pull diagnostics (`textDocument/diagnostic`).
    pub pull_diagnostics: bool,
    /// The server accepts incremental `textDocument/didChange` (`syncKind: 2`),
    /// either from the initialize result or a dynamic registration.
    pub incremental_sync: bool,
    pub generation: u64,
}

fn string_array(value: Option<&Value>) -> Vec<String> {
    value
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

/// True when a server capability field is present and enabled; it may be a
/// boolean (`true`/`false`) or an options object.
fn provider_enabled(value: Option<&Value>) -> bool {
    match value {
        None | Some(Value::Null) => false,
        Some(Value::Bool(enabled)) => *enabled,
        Some(_) => true,
    }
}

fn resolve_provider(value: Option<&Value>) -> bool {
    value
        .and_then(|value| value.get("resolveProvider"))
        .and_then(Value::as_bool)
        .unwrap_or(false)
}

impl LanguageCapabilities {
    pub fn from_initialize(value: Value, generation: u64) -> Result<Self, String> {
        let capabilities = value
            .get("capabilities")
            .and_then(Value::as_object)
            .ok_or_else(|| "invalid initialize result: missing capabilities object".to_string())?;
        let position_encoding = match capabilities.get("positionEncoding").and_then(Value::as_str) {
            None | Some("utf-16") => PositionEncoding::Utf16,
            Some(other) => {
                return Err(format!(
                    "server negotiated unsupported position encoding {other}; the editor offered utf-16"
                ));
            }
        };
        let completion = capabilities.get("completionProvider");
        let signature = capabilities.get("signatureHelpProvider");
        let incremental_sync = match capabilities.get("textDocumentSync") {
            Some(Value::Number(kind)) => kind.as_i64() == Some(2),
            Some(Value::Object(options)) => {
                options.get("change").and_then(Value::as_i64) == Some(2)
            }
            _ => false,
        };
        let pull_diagnostics = capabilities
            .get("diagnosticProvider")
            .is_some_and(|value| !value.is_null());
        Ok(Self {
            completion_triggers: string_array(completion.and_then(|c| c.get("triggerCharacters"))),
            completion_resolve_provider: resolve_provider(completion),
            all_commit_characters: string_array(
                completion.and_then(|c| c.get("allCommitCharacters")),
            ),
            signature_help_triggers: string_array(
                signature.and_then(|s| s.get("triggerCharacters")),
            ),
            signature_help_retriggers: string_array(
                signature.and_then(|s| s.get("retriggerCharacters")),
            ),
            position_encoding,
            pull_diagnostics,
            incremental_sync,
            initialize: value,
            generation,
        })
    }

    /// Dynamically registered pull diagnostics make the client drive
    /// `textDocument/diagnostic` instead of relying on server pushes.
    pub fn mark_pull_diagnostics_registered(&mut self) {
        self.pull_diagnostics = true;
    }

    /// A dynamic `textDocument/didChange` registration can turn on incremental
    /// synchronization after initialize.
    pub fn mark_incremental_sync(&mut self, incremental: bool) {
        self.incremental_sync = incremental;
    }

    fn server_capabilities(&self) -> Option<&Map<String, Value>> {
        self.initialize
            .get("capabilities")
            .and_then(Value::as_object)
    }

    fn server_capability(&self, name: &str) -> Option<&Value> {
        self.server_capabilities().and_then(|caps| caps.get(name))
    }

    pub fn supports_completion(&self) -> bool {
        provider_enabled(self.server_capability("completionProvider"))
    }

    pub fn supports_hover(&self) -> bool {
        provider_enabled(self.server_capability("hoverProvider"))
    }

    pub fn supports_definition(&self) -> bool {
        provider_enabled(self.server_capability("definitionProvider"))
    }

    pub fn supports_implementation(&self) -> bool {
        provider_enabled(self.server_capability("implementationProvider"))
    }

    pub fn supports_type_definition(&self) -> bool {
        provider_enabled(self.server_capability("typeDefinitionProvider"))
    }

    pub fn supports_references(&self) -> bool {
        provider_enabled(self.server_capability("referencesProvider"))
    }

    pub fn supports_signature_help(&self) -> bool {
        provider_enabled(self.server_capability("signatureHelpProvider"))
    }

    pub fn supports_code_lens(&self) -> bool {
        provider_enabled(self.server_capability("codeLensProvider"))
    }

    pub fn supports_code_lens_resolve(&self) -> bool {
        resolve_provider(self.server_capability("codeLensProvider"))
    }

    pub fn supports_code_actions(&self) -> bool {
        provider_enabled(self.server_capability("codeActionProvider"))
    }

    pub fn supports_code_action_resolve(&self) -> bool {
        resolve_provider(self.server_capability("codeActionProvider"))
    }

    pub fn supports_execute_command(&self) -> bool {
        provider_enabled(self.server_capability("executeCommandProvider"))
    }

    /// Pull diagnostics were negotiated: the client drives diagnostic requests
    /// instead of relying on server pushes.
    pub fn supports_pull_diagnostics(&self) -> bool {
        self.pull_diagnostics
    }

    /// A trigger character advertised for starting signature help. Multi-byte
    /// characters are matched as the full inserted suffix, or — when the
    /// editor auto-closed a pair (`(` typed but `()` inserted) — as the single
    /// character the cursor now follows.
    pub fn signature_trigger_character(&self, inserted: &str) -> Option<String> {
        self.signature_trigger_at(inserted, None)
    }

    /// Trigger matching with the cursor's preceding character, so an
    /// auto-closed pair still triggers signature help on its opening bracket.
    pub fn signature_trigger_at(&self, inserted: &str, preceding: Option<char>) -> Option<String> {
        self.signature_help_triggers
            .iter()
            .filter(|trigger| !trigger.is_empty())
            .filter(|trigger| {
                inserted.ends_with(trigger.as_str())
                    || (trigger.len() == 1
                        && preceding.is_some_and(|c| c.to_string() == trigger.as_str()))
            })
            .max_by_key(|trigger| trigger.len())
            .cloned()
    }

    /// Retrigger characters are active only while help is already visible; LSP
    /// says every trigger character also counts as a retrigger character. The
    /// same auto-closed-pair handling applies as for first triggers.
    pub fn signature_retrigger_character(&self, inserted: &str) -> Option<String> {
        self.signature_retrigger_at(inserted, None)
    }

    /// Retrigger matching with the cursor's preceding character.
    pub fn signature_retrigger_at(
        &self,
        inserted: &str,
        preceding: Option<char>,
    ) -> Option<String> {
        self.signature_help_triggers
            .iter()
            .chain(self.signature_help_retriggers.iter())
            .filter(|trigger| !trigger.is_empty())
            .filter(|trigger| {
                inserted.ends_with(trigger.as_str())
                    || (trigger.len() == 1
                        && preceding.is_some_and(|c| c.to_string() == trigger.as_str()))
            })
            .max_by_key(|trigger| trigger.len())
            .cloned()
    }

    /// Identifier characters trigger completion implicitly; other characters
    /// only trigger when the server actually advertised them.
    pub fn is_completion_trigger(&self, inserted: &str) -> bool {
        inserted
            .chars()
            .last()
            .is_some_and(|c| c == '.' || c == '_' || c.is_alphanumeric())
            || self
                .completion_triggers
                .iter()
                .any(|trigger| !trigger.is_empty() && inserted.ends_with(trigger.as_str()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn capabilities_json() -> Value {
        json!({
            "capabilities": {
                "positionEncoding": "utf-16",
                "completionProvider": {
                    "triggerCharacters": [".", "<"],
                    "resolveProvider": true,
                    "allCommitCharacters": [";"]
                },
                "hoverProvider": true,
                "definitionProvider": true,
                "implementationProvider": true,
                "typeDefinitionProvider": true,
                "referencesProvider": true,
                "codeLensProvider": { "resolveProvider": false },
                "signatureHelpProvider": {
                    "triggerCharacters": ["(", ","],
                    "retriggerCharacters": [","]
                }
            }
        })
    }

    #[test]
    fn retained_capabilities_include_triggers_provider_options_and_encoding() {
        let capabilities = LanguageCapabilities::from_initialize(capabilities_json(), 9).unwrap();
        assert_eq!(capabilities.generation, 9);
        assert_eq!(capabilities.position_encoding, PositionEncoding::Utf16);
        assert_eq!(capabilities.completion_triggers, vec![".", "<"]);
        assert!(capabilities.completion_resolve_provider);
        assert_eq!(capabilities.all_commit_characters, vec![";"]);
        assert!(capabilities.supports_completion());
        assert!(capabilities.supports_hover());
        assert!(capabilities.supports_definition());
        assert!(capabilities.supports_implementation());
        assert!(capabilities.supports_type_definition());
        assert!(capabilities.supports_references());
        assert!(capabilities.supports_signature_help());
        assert!(capabilities.supports_code_lens());
        assert!(!capabilities.supports_code_lens_resolve());
        assert_eq!(capabilities.signature_help_triggers, vec!["(", ","]);
        assert_eq!(capabilities.signature_help_retriggers, vec![","]);
        assert_eq!(
            capabilities.signature_trigger_character("M("),
            Some("(".into())
        );
        assert_eq!(
            capabilities.signature_trigger_character("M,"),
            Some(",".into())
        );
        assert_eq!(
            capabilities.signature_retrigger_character("M,"),
            Some(",".into())
        );
        assert_eq!(capabilities.signature_retrigger_character("Mx"), None);
        assert!(capabilities.is_completion_trigger("."));
        assert!(capabilities.is_completion_trigger("member."));
        assert!(capabilities.is_completion_trigger("na"));
        assert!(!capabilities.is_completion_trigger(";"));
    }

    #[test]
    fn signature_triggers_match_auto_closed_pairs_via_the_cursor() {
        let capabilities = LanguageCapabilities::from_initialize(capabilities_json(), 1).unwrap();
        assert_eq!(
            capabilities.signature_trigger_at("()", Some('(')),
            Some("(".into())
        );
        assert_eq!(
            capabilities.signature_trigger_character("M("),
            Some("(".into())
        );
        assert_eq!(
            capabilities.signature_retrigger_at("x", Some(',')),
            Some(",".into())
        );
        assert_eq!(capabilities.signature_trigger_at("()", Some('a')), None);
        assert_eq!(capabilities.signature_trigger_at("ab", None), None);
    }

    #[test]
    fn text_document_sync_kind_negotiates_incremental_and_pull_diagnostics() {
        let incremental = LanguageCapabilities::from_initialize(
            json!({
                "capabilities": {
                    "textDocumentSync": 2,
                    "diagnosticProvider": { "interFileDependencies": true, "workspaceDiagnostics": false }
                }
            }),
            1,
        )
        .unwrap();
        assert!(incremental.incremental_sync);
        assert!(incremental.pull_diagnostics);
        assert!(incremental.supports_pull_diagnostics());

        let options = LanguageCapabilities::from_initialize(
            json!({ "capabilities": { "textDocumentSync": { "openClose": true, "change": 2 } } }),
            1,
        )
        .unwrap();
        assert!(options.incremental_sync);
        assert!(!options.pull_diagnostics);

        let full = LanguageCapabilities::from_initialize(
            json!({ "capabilities": { "textDocumentSync": 1 } }),
            1,
        )
        .unwrap();
        assert!(!full.incremental_sync);
        assert!(!full.pull_diagnostics);
    }

    #[test]
    fn unsupported_position_encoding_is_rejected_instead_of_fabricated() {
        let value = json!({ "capabilities": { "positionEncoding": "utf-8" } });
        let error = LanguageCapabilities::from_initialize(value, 1).unwrap_err();
        assert!(error.contains("utf-8"), "{error}");
    }

    #[test]
    fn client_capabilities_do_not_advertise_unimplemented_features() {
        let capabilities = client_capabilities();
        let item = &capabilities["textDocument"]["completion"]["completionItem"];
        assert_eq!(
            capabilities["general"]["positionEncodings"],
            json!(["utf-16"])
        );
        assert_eq!(item["snippetSupport"], json!(false));
        assert_eq!(item["commitCharactersSupport"], json!(false));
        assert_eq!(item["insertReplaceSupport"], json!(false));
        assert_eq!(
            item["resolveSupport"]["properties"],
            json!(["documentation", "detail", "additionalTextEdits"])
        );
        assert_eq!(
            item["documentationFormat"],
            json!(["markdown", "plaintext"])
        );
        assert_eq!(
            capabilities["textDocument"]["implementation"],
            json!({ "linkSupport": true })
        );
        assert_eq!(
            capabilities["textDocument"]["typeDefinition"],
            json!({ "linkSupport": true })
        );
        let signature = &capabilities["textDocument"]["signatureHelp"];
        assert_eq!(signature["contextSupport"], json!(true));
        assert_eq!(
            signature["signatureInformation"]["documentationFormat"],
            json!(["plaintext"])
        );
        assert_eq!(
            signature["signatureInformation"]["parameterInformation"]["labelOffsetSupport"],
            json!(true)
        );
        assert_eq!(
            signature["signatureInformation"]["activeParameterSupport"],
            json!(true)
        );
        assert_eq!(item["labelDetailsSupport"], json!(true));
        assert_eq!(
            capabilities["textDocument"]["completion"]["dynamicRegistration"],
            json!(true)
        );
        assert_eq!(
            capabilities["textDocument"]["completion"]["completionList"]["itemDefaults"],
            json!([
                "commitCharacters",
                "editRange",
                "insertTextFormat",
                "insertTextMode",
                "data"
            ])
        );
        assert_eq!(
            capabilities["textDocument"]["synchronization"]["dynamicRegistration"],
            json!(true)
        );
        assert_eq!(capabilities["workspace"]["configuration"], json!(true));
        assert_eq!(capabilities["workspace"]["workspaceFolders"], json!(true));
        // Unimplemented features are never advertised.
        assert!(capabilities["textDocument"].get("codeLens").is_none());
        assert!(capabilities["textDocument"].get("codeAction").is_none());
        assert!(item.get("snippetSupport").is_some());
    }

    #[test]
    fn client_capabilities_negotiate_pull_diagnostics_and_refresh() {
        let capabilities = client_capabilities();
        assert!(capabilities["textDocument"]["publishDiagnostics"].is_object());
        assert_eq!(
            capabilities["textDocument"]["diagnostic"],
            json!({ "dynamicRegistration": true, "relatedInformation": true })
        );
        assert_eq!(
            capabilities["workspace"]["diagnostic"]["refreshSupport"],
            json!(true)
        );
    }

    #[test]
    fn restart_is_bounded_to_three_per_minute() {
        let now = Instant::now();
        assert!(restart_allowed(&[], now));

        let attempts = vec![now, now, now];
        assert!(
            !restart_allowed(&attempts, now),
            "three attempts in the window exhausts the budget"
        );

        let old = vec![now.checked_sub(Duration::from_secs(61)).unwrap()];
        assert!(
            restart_allowed(&old, now),
            "attempts older than the window do not count"
        );
    }
}
