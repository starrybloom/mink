use mink_lsp::csharp::capabilities::{
    LanguageCapabilities, PositionEncoding, client_capabilities, restart_allowed,
};
use serde_json::{Value, json};
use std::time::{Duration, Instant};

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
    // Code actions, rename and workspace edits are advertised since
    // milestone 14; unimplemented features are never advertised.
    let code_action = &capabilities["textDocument"]["codeAction"];
    assert_eq!(code_action["dynamicRegistration"], json!(true));
    assert_eq!(code_action["dataSupport"], json!(true));
    assert_eq!(
        code_action["resolveSupport"],
        json!({ "properties": ["edit"] })
    );
    assert_eq!(
        capabilities["textDocument"]["rename"]["prepareSupport"],
        json!(true)
    );
    assert_eq!(
        capabilities["workspace"]["workspaceEdit"]["documentChanges"],
        json!(true)
    );
    assert_eq!(
        capabilities["textDocument"]["codeLens"]["dynamicRegistration"],
        false
    );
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
