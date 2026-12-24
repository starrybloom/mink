//! Server capability parsing and client capability negotiation.
//!
//! All capability payloads are plain `serde_json::Value`; the lean engine
//! parses only the fields it actually acts on (position encoding, text sync
//! mode, pull diagnostics, completion, signature help, code actions and
//! rename triggers).

use serde_json::{Map, Value, json};

/// Client capabilities actually implemented by this engine.
/// Code actions and rename are advertised since milestone 14 (the review
/// proposals they return are backend-only until the UI screens exist).
///
/// Dynamic registration is advertised because Roslyn registers pull
/// diagnostics, synchronization, completion, code action and rename providers
/// after `initialized`. Declaring `textDocument.diagnostic` negotiates pull
/// diagnostics, and `workspace.diagnostic.refreshSupport` opts into
/// server-initiated `workspace/diagnostic/refresh` requests when its inputs
/// (restore, framework switch, disk changes) invalidate published results.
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
        "codeLens": { "dynamicRegistration": false },
        "documentSymbol": { "hierarchicalDocumentSymbolSupport": true },
        "hover": { "contentFormat": ["markdown", "plaintext"] },
        "signatureHelp": {
            "contextSupport": true,
            "signatureInformation": {
                "documentationFormat": ["plaintext"],
                "parameterInformation": { "labelOffsetSupport": true },
                "activeParameterSupport": true
            }
        },
        "codeAction": {
            "dynamicRegistration": true,
            "codeActionLiteralSupport": {
                "codeActionKind": {
                    "valueSet": [
                        "quickfix",
                        "refactor",
                        "refactor.extract",
                        "refactor.inline",
                        "refactor.rewrite",
                        "source",
                        "source.organizeImports",
                        "source.fixAll"
                    ]
                }
            },
            "isPreferredSupport": true,
            "disabledSupport": true,
            "dataSupport": true,
            "resolveSupport": { "properties": ["edit"] }
        },
        "rename": {
            "dynamicRegistration": true,
            "prepareSupport": true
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
            "diagnostic": { "refreshSupport": true },
            "workspaceEdit": {
                "documentChanges": true
            }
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

    /// `textDocument/rename` was advertised, either in the initialize result
    /// or through a dynamic registration the server acks separately.
    pub fn supports_rename(&self) -> bool {
        provider_enabled(self.server_capability("renameProvider"))
    }

    /// `textDocument/prepareRename` is available: a `renameProvider` options
    /// object with `prepareProvider: true`.
    pub fn supports_prepare_rename(&self) -> bool {
        self.server_capability("renameProvider")
            .and_then(|provider| provider.get("prepareProvider"))
            .and_then(Value::as_bool)
            .unwrap_or(false)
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

    /// Server advertises file-level `source` or `source.*` code actions.
    pub fn supports_source_code_actions(&self) -> bool {
        self.server_capability("codeActionProvider")
            .and_then(|provider| provider.get("codeActionKinds"))
            .and_then(Value::as_array)
            .is_some_and(|kinds| {
                kinds.iter().filter_map(Value::as_str).any(|kind| {
                    kind == "source" || kind.starts_with("source.")
                })
            })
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
