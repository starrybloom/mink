use mink_lsp::csharp::edits::{ProposalError, SnapshotMap};
use mink_lsp::csharp::rename::{
    PrepareRename, RenameError, parse_prepare_rename, prepare_rename_params, rename_params,
    revalidate_rename_proposal, validate_new_name, workspace_edit_proposal,
};
use mink_lsp::csharp::requests::{Position, Range};
use serde_json::{Value, json};

const ORDER_URI: &str = "file:///Repo/ProjA/Models/Order.cs";
const SERVICE_URI: &str = "file:///Repo/ProjB/Services/OrderService.cs";

fn at(line: u32, character: u32) -> Position {
    Position::new(line, character)
}

fn range(sl: u32, sc: u32, el: u32, ec: u32) -> Range {
    Range::new(at(sl, sc), at(el, ec))
}

fn range_json(sl: u32, sc: u32, el: u32, ec: u32) -> Value {
    json!({
        "start": { "line": sl, "character": sc },
        "end": { "line": el, "character": ec }
    })
}

fn fixtures() -> SnapshotMap {
    let mut snapshots = SnapshotMap::new();
    snapshots.insert(
        ORDER_URI,
        12,
        "namespace ProjA;\npublic class Order {\n    public int Id;\n}\n",
    );
    snapshots.insert(
        SERVICE_URI,
        5,
        "class B {\n    Order order;\n    Order M(Order order) { return order; }\n}\n",
    );
    snapshots
}

fn cross_project_workspace_edit() -> Value {
    json!({
        "documentChanges": [
            {
                "textDocument": { "uri": ORDER_URI, "version": 12 },
                "edits": [{
                    "range": range_json(2, 15, 2, 17),
                    "newText": "Identifier"
                }]
            },
            {
                "textDocument": { "uri": SERVICE_URI, "version": null },
                "edits": [
                    { "range": range_json(1, 4, 1, 9), "newText": "Purchase" },
                    { "range": range_json(2, 4, 2, 9), "newText": "Purchase" },
                    { "range": range_json(2, 12, 2, 17), "newText": "Purchase" }
                ]
            }
        ]
    })
}

fn assert_invalid(name: &str) {
    match validate_new_name(name) {
        Err(RenameError::InvalidIdentifier {
            name: reported,
            reason,
        }) => {
            assert_eq!(reported, name);
            assert!(!reason.is_empty(), "reason must explain the reject");
        }
        other => panic!("expected InvalidIdentifier for {name:?}, got {other:?}"),
    }
}

fn assert_reserved(name: &str) {
    assert_eq!(
        validate_new_name(name),
        Err(RenameError::ReservedKeyword {
            name: name.to_string()
        })
    );
}

#[test]
fn validates_csharp_identifiers_and_reserved_keywords() {
    for valid in [
        "value",
        "_private",
        "CamelCase123",
        "naïve",
        "日本語",
        "var",
        "async",
        "@class",
    ] {
        assert_eq!(validate_new_name(valid), Ok(()), "{valid:?} should be valid");
    }

    assert_invalid("");
    assert_invalid("1abc");
    assert_invalid("a-b");
    assert_invalid("a b");
    assert_invalid("foo.bar");
    assert_invalid("@");
    assert_invalid("@@class");

    for keyword in ["class", "int", "return", "void", "while", "namespace"] {
        assert_reserved(keyword);
    }

    let error = validate_new_name("class").unwrap_err();
    assert!(error.to_string().contains("class"), "{error}");
}

#[test]
fn prepare_rename_params_target_uri_and_position() {
    let params = prepare_rename_params("file:///w/Order.cs", at(4, 16));
    assert_eq!(params["textDocument"]["uri"], "file:///w/Order.cs");
    assert_eq!(params["position"], json!({ "line": 4, "character": 16 }));
    assert!(params.get("context").is_none());
}

#[test]
fn prepare_rename_parses_range_and_placeholder_and_rejects_unresolved() {
    let value = json!({
        "range": range_json(4, 16, 4, 21),
        "placeholder": "order",
        "unknown": true
    });
    assert_eq!(
        parse_prepare_rename(&value).unwrap(),
        PrepareRename {
            range: range(4, 16, 4, 21),
            placeholder: "order".to_string(),
        }
    );

    // A bare range response is accepted with an empty placeholder.
    assert_eq!(
        parse_prepare_rename(&range_json(4, 16, 4, 21)).unwrap(),
        PrepareRename {
            range: range(4, 16, 4, 21),
            placeholder: String::new(),
        }
    );

    let unresolved = parse_prepare_rename(&Value::Null).unwrap_err();
    assert!(
        matches!(unresolved, RenameError::UnresolvedSymbol { ref message } if !message.is_empty()),
        "{unresolved:?}"
    );
    let default_behavior = parse_prepare_rename(&json!({ "defaultBehavior": true })).unwrap_err();
    assert!(
        matches!(default_behavior, RenameError::UnresolvedSymbol { .. }),
        "{default_behavior:?}"
    );
    let malformed = parse_prepare_rename(&json!({
        "range": { "start": { "line": "bad", "character": 0 } }
    }))
    .unwrap_err();
    assert!(
        matches!(malformed, RenameError::MalformedPrepareRename { .. }),
        "{malformed:?}"
    );
    assert!(matches!(
        parse_prepare_rename(&json!({ "placeholder": "order" })).unwrap_err(),
        RenameError::MalformedPrepareRename { .. }
    ));
}

#[test]
fn rename_params_include_uri_position_and_new_name() {
    let params = rename_params("file:///w/Order.cs", at(2, 15), "Identifier");
    assert_eq!(params["textDocument"]["uri"], "file:///w/Order.cs");
    assert_eq!(params["position"], json!({ "line": 2, "character": 15 }));
    assert_eq!(params["newName"], "Identifier");
}

#[test]
fn rename_converts_document_changes_across_projects_and_unsaved_documents() {
    let snapshots = fixtures();
    let edit = cross_project_workspace_edit();

    let proposal = workspace_edit_proposal(&edit, &snapshots).unwrap();
    assert_eq!(proposal.documents.len(), 2);

    let order = proposal.document(ORDER_URI).unwrap();
    assert_eq!(order.version, 12);
    assert_eq!(
        order.before,
        "namespace ProjA;\npublic class Order {\n    public int Id;\n}\n"
    );
    assert_eq!(
        order.after,
        "namespace ProjA;\npublic class Order {\n    public int Identifier;\n}\n"
    );
    assert_eq!(order.edits.len(), 1);

    let service = proposal.document(SERVICE_URI).unwrap();
    assert_eq!(
        service.version, 5,
        "null server version binds the current synced revision"
    );
    assert_eq!(
        service.before,
        "class B {\n    Order order;\n    Order M(Order order) { return order; }\n}\n"
    );
    assert_eq!(
        service.after,
        "class B {\n    Purchase order;\n    Purchase M(Purchase order) { return order; }\n}\n"
    );
    assert_eq!(service.edits.len(), 3);

    // The synced buffers are untouched until the UI phase applies the proposal.
    assert_eq!(
        snapshots.text(SERVICE_URI),
        Some("class B {\n    Order order;\n    Order M(Order order) { return order; }\n}\n")
    );
    assert_eq!(revalidate_rename_proposal(&proposal, &snapshots), Ok(()));
}

#[test]
fn rename_proposal_revalidates_after_any_affected_document_changes() {
    let snapshots = fixtures();
    let proposal = workspace_edit_proposal(&cross_project_workspace_edit(), &snapshots).unwrap();

    let mut edited_order = fixtures();
    edited_order.insert(
        ORDER_URI,
        13,
        "namespace ProjA;\npublic class Order {\n    public int Id; // edit\n}\n",
    );
    assert_eq!(
        revalidate_rename_proposal(&proposal, &edited_order),
        Err(RenameError::Validation(ProposalError::VersionMismatch {
            uri: ORDER_URI.to_string(),
            proposed: 12,
            current: 13,
        }))
    );

    let mut edited_service_same_version = fixtures();
    edited_service_same_version.insert(SERVICE_URI, 5, "class B {}\n");
    assert_eq!(
        revalidate_rename_proposal(&proposal, &edited_service_same_version),
        Err(RenameError::Validation(ProposalError::ContentChanged {
            uri: SERVICE_URI.to_string(),
            version: 5,
        }))
    );

    let mut closed_service = fixtures();
    closed_service.remove(SERVICE_URI);
    assert_eq!(
        revalidate_rename_proposal(&proposal, &closed_service),
        Err(RenameError::Validation(ProposalError::DocumentNotSynced {
            uri: SERVICE_URI.to_string(),
        }))
    );
}

#[test]
fn rename_rejects_stale_ranges_unsupported_operations_and_unsynced_documents() {
    let snapshots = fixtures();

    let stale = json!({
        "documentChanges": [{
            "textDocument": { "uri": ORDER_URI, "version": 11 },
            "edits": [{ "range": range_json(2, 15, 2, 17), "newText": "Identifier" }]
        }]
    });
    assert_eq!(
        workspace_edit_proposal(&stale, &snapshots).unwrap_err(),
        RenameError::Validation(ProposalError::VersionMismatch {
            uri: ORDER_URI.to_string(),
            proposed: 11,
            current: 12,
        })
    );

    let unsynced = json!({
        "changes": {
            "file:///Repo/ProjA/Other.cs": [{
                "range": range_json(0, 0, 0, 1),
                "newText": "x"
            }]
        }
    });
    assert_eq!(
        workspace_edit_proposal(&unsynced, &snapshots).unwrap_err(),
        RenameError::Validation(ProposalError::DocumentNotSynced {
            uri: "file:///Repo/ProjA/Other.cs".to_string(),
        })
    );

    let resource = json!({
        "documentChanges": [
            { "kind": "rename", "oldUri": ORDER_URI, "newUri": "file:///Repo/ProjA/Renamed.cs" }
        ]
    });
    let error = workspace_edit_proposal(&resource, &snapshots).unwrap_err();
    assert!(
        matches!(error, RenameError::UnsupportedWorkspaceEdit { ref message }
            if message.contains("rename")),
        "{error:?}"
    );

    let malformed = json!({
        "documentChanges": [{
            "textDocument": { "uri": ORDER_URI, "version": 12 },
            "edits": [{ "range": range_json(2, 15, 2, 17) }]
        }]
    });
    assert!(matches!(
        workspace_edit_proposal(&malformed, &snapshots).unwrap_err(),
        RenameError::MalformedWorkspaceEdit { .. }
    ));

    let out_of_bounds = json!({
        "documentChanges": [{
            "textDocument": { "uri": ORDER_URI, "version": 12 },
            "edits": [{ "range": range_json(2, 15, 2, 99), "newText": "Identifier" }]
        }]
    });
    let error = workspace_edit_proposal(&out_of_bounds, &snapshots).unwrap_err();
    assert!(
        matches!(
            error,
            RenameError::Validation(ProposalError::RangeOutOfBounds {
                ref uri,
                edit_index: 0,
                ..
            }) if uri == ORDER_URI
        ),
        "{error:?}"
    );
}

#[test]
fn rename_proposal_uses_utf16_ranges_on_unicode_lines() {
    let mut snapshots = SnapshotMap::new();
    let uri = "file:///w/Unicode.cs";
    snapshots.insert(uri, 2, "var s = \"😀\"; // x\n");
    let edit = json!({
        "documentChanges": [{
            "textDocument": { "uri": uri, "version": 2 },
            "edits": [{ "range": range_json(0, 17, 0, 18), "newText": "y" }]
        }]
    });
    let proposal = workspace_edit_proposal(&edit, &snapshots).unwrap();
    let document = proposal.document(uri).unwrap();
    assert_eq!(document.after, "var s = \"😀\"; // y\n");
    assert_eq!(document.version, 2);
}

#[test]
fn rename_honors_legacy_changes_and_synced_unsaved_buffer_text() {
    let mut snapshots = SnapshotMap::new();
    let unsaved_uri = "file:///Repo/ProjA/Order.cs";
    // Unsaved buffer has content that differs from any on-disk copy.
    snapshots.insert(unsaved_uri, 8, "class Order {\n    int x;\n}\n");
    let edit = json!({
        "changes": {
            unsaved_uri: [{
                "range": range_json(1, 8, 1, 9),
                "newText": "total"
            }]
        }
    });
    let proposal = workspace_edit_proposal(&edit, &snapshots).unwrap();
    let document = proposal.document(unsaved_uri).unwrap();
    assert_eq!(document.version, 8);
    assert_eq!(document.before, "class Order {\n    int x;\n}\n");
    assert_eq!(document.after, "class Order {\n    int total;\n}\n");
}
