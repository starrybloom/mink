use mink_lsp::csharp::edits::{
    DocumentSnapshots, EditProposal, ProposalError, RangeBoundsError, RawDocumentEdit,
    SnapshotMap, TextEdit, WorkspaceEditError, build_proposal, parse_workspace_edit,
};
use mink_lsp::csharp::requests::{Position, Range};
use serde_json::json;

const A_URI: &str = "file:///w/A.cs";
const B_URI: &str = "file:///w/B.cs";

fn at(line: u32, character: u32) -> Position {
    Position::new(line, character)
}

fn range(sl: u32, sc: u32, el: u32, ec: u32) -> Range {
    Range::new(at(sl, sc), at(el, ec))
}

fn edit(sl: u32, sc: u32, el: u32, ec: u32, new_text: &str) -> TextEdit {
    TextEdit {
        range: range(sl, sc, el, ec),
        new_text: new_text.to_string(),
    }
}

fn range_json(sl: u32, sc: u32, el: u32, ec: u32) -> serde_json::Value {
    json!({
        "start": { "line": sl, "character": sc },
        "end": { "line": el, "character": ec }
    })
}

fn fixtures() -> SnapshotMap {
    let mut snapshots = SnapshotMap::new();
    snapshots.insert(
        A_URI,
        7,
        "using System;\n\nclass A {\n    int x;\n}\n",
    );
    snapshots.insert(B_URI, 3, "class B { void M() { A a; } }\n");
    snapshots
}

#[test]
fn builds_grouped_proposal_with_exact_before_and_after_per_document() {
    let snapshots = fixtures();
    let raw = vec![
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 8, 3, 9, "value")]),
        RawDocumentEdit::new(B_URI, Some(3), vec![edit(0, 21, 0, 22, "Alpha")]),
    ];

    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(proposal.documents.len(), 2);
    let a = proposal.document(A_URI).unwrap();
    assert_eq!(a.version, 7);
    assert_eq!(a.before, "using System;\n\nclass A {\n    int x;\n}\n");
    assert_eq!(a.after, "using System;\n\nclass A {\n    int value;\n}\n");
    assert_eq!(a.edits, vec![edit(3, 8, 3, 9, "value")]);

    let b = proposal.document(B_URI).unwrap();
    assert_eq!(b.version, 3);
    assert_eq!(b.before, "class B { void M() { A a; } }\n");
    assert_eq!(b.after, "class B { void M() { Alpha a; } }\n");
    assert_eq!(
        proposal.affected_uris().collect::<Vec<_>>(),
        vec![A_URI, B_URI]
    );
    assert!(!proposal.is_empty());
}

#[test]
fn workspace_edit_changes_bind_to_current_synced_version() {
    let snapshots = fixtures();
    let value = json!({
        "changes": {
            A_URI: [{
                "range": range_json(3, 8, 3, 9),
                "newText": "value"
            }]
        }
    });
    let raw = parse_workspace_edit(&value).unwrap();
    assert_eq!(
        raw,
        vec![RawDocumentEdit::new(
            A_URI,
            None,
            vec![edit(3, 8, 3, 9, "value")]
        )]
    );

    let proposal = build_proposal(&raw, &snapshots).unwrap();
    let a = proposal.document(A_URI).unwrap();
    assert_eq!(a.version, 7, "unversioned edits bind to the synced revision");
    assert_eq!(a.after, "using System;\n\nclass A {\n    int value;\n}\n");
}

#[test]
fn parses_document_changes_across_documents_and_ignores_annotations() {
    let value = json!({
        "documentChanges": [
            {
                "textDocument": { "uri": A_URI, "version": 7 },
                "edits": [{
                    "range": range_json(3, 8, 3, 9),
                    "newText": "value",
                    "annotationId": "rename-1"
                }]
            },
            {
                "textDocument": { "uri": B_URI, "version": null },
                "edits": [{
                    "range": range_json(0, 21, 0, 22),
                    "newText": "Alpha"
                }]
            }
        ],
        "changeAnnotations": {
            "rename-1": { "label": "Rename x to value", "needsConfirmation": true }
        }
    });
    let raw = parse_workspace_edit(&value).unwrap();
    assert_eq!(
        raw,
        vec![
            RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 8, 3, 9, "value")]),
            RawDocumentEdit::new(B_URI, None, vec![edit(0, 21, 0, 22, "Alpha")]),
        ]
    );

    let snapshots = fixtures();
    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(proposal.document(A_URI).unwrap().version, 7);
    assert_eq!(proposal.document(B_URI).unwrap().version, 3);
}

#[test]
fn rejects_out_of_bounds_utf16_ranges_with_document_and_edit_index() {
    let snapshots = fixtures();

    // Second edit extends past the end of line 3 ("    int x;" is 10 UTF-16 units).
    let raw = vec![RawDocumentEdit::new(
        A_URI,
        Some(7),
        vec![edit(3, 8, 3, 9, "value"), edit(3, 8, 3, 12, "y")],
    )];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::RangeOutOfBounds {
            uri: A_URI.to_string(),
            edit_index: 1,
            range: range(3, 8, 3, 12),
            cause: RangeBoundsError::CharacterOutOfBounds {
                line: 3,
                character: 12,
                line_length: 10,
            },
        }
    );

    // Text has 6 logical lines including the trailing empty line after the final \n.
    let raw = vec![RawDocumentEdit::new(
        B_URI,
        Some(3),
        vec![edit(99, 0, 99, 1, "x")],
    )];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::RangeOutOfBounds {
            uri: B_URI.to_string(),
            edit_index: 0,
            range: range(99, 0, 99, 1),
            cause: RangeBoundsError::LineOutOfBounds {
                line: 99,
                line_count: 2,
            },
        }
    );

    // A position inside an astral surrogate pair cannot be addressed by LSP.
    let mut unicode = SnapshotMap::new();
    unicode.insert("file:///w/U.cs", 1, "var s = \"😀\";\n");
    let raw = vec![RawDocumentEdit::new(
        "file:///w/U.cs",
        Some(1),
        vec![edit(0, 10, 0, 11, "x")],
    )];
    assert_eq!(
        build_proposal(&raw, &unicode).unwrap_err(),
        ProposalError::RangeOutOfBounds {
            uri: "file:///w/U.cs".to_string(),
            edit_index: 0,
            range: range(0, 10, 0, 11),
            cause: RangeBoundsError::SplitsSurrogatePair {
                line: 0,
                character: 10,
            },
        }
    );

    // Character 14 is past the 13 UTF-16 units of the line.
    let raw = vec![RawDocumentEdit::new(
        "file:///w/U.cs",
        Some(1),
        vec![edit(0, 14, 0, 14, "x")],
    )];
    assert_eq!(
        build_proposal(&raw, &unicode).unwrap_err(),
        ProposalError::RangeOutOfBounds {
            uri: "file:///w/U.cs".to_string(),
            edit_index: 0,
            range: range(0, 14, 0, 14),
            cause: RangeBoundsError::CharacterOutOfBounds {
                line: 0,
                character: 14,
                line_length: 13,
            },
        }
    );

    // UTF-16 math treats the surrogate pair as two columns: replacing 9..11 works.
    let raw = vec![RawDocumentEdit::new(
        "file:///w/U.cs",
        Some(1),
        vec![edit(0, 9, 0, 11, "X")],
    )];
    let proposal = build_proposal(&raw, &unicode).unwrap();
    assert_eq!(
        proposal.document("file:///w/U.cs").unwrap().after,
        "var s = \"X\";\n"
    );
}

#[test]
fn rejects_inverted_range_naming_document_and_edit() {
    let snapshots = fixtures();
    let raw = vec![RawDocumentEdit::new(
        A_URI,
        Some(7),
        vec![edit(3, 9, 3, 8, "value")],
    )];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::InvertedRange {
            uri: A_URI.to_string(),
            edit_index: 0,
            range: range(3, 9, 3, 8),
        }
    );
}

#[test]
fn rejects_overlapping_edits_within_one_document() {
    let mut snapshots = SnapshotMap::new();
    snapshots.insert("file:///w/X.cs", 1, "abcdef\n");

    let raw = vec![RawDocumentEdit::new(
        "file:///w/X.cs",
        Some(1),
        vec![edit(0, 0, 0, 4, "X"), edit(0, 3, 0, 6, "Y")],
    )];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::OverlappingEdits {
            uri: "file:///w/X.cs".to_string(),
            first_edit: 0,
            second_edit: 1,
        }
    );

    // An insertion strictly inside a replaced range overlaps it.
    let raw = vec![RawDocumentEdit::new(
        "file:///w/X.cs",
        Some(1),
        vec![edit(0, 0, 0, 5, "X"), edit(0, 2, 0, 2, "I")],
    )];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::OverlappingEdits {
            uri: "file:///w/X.cs".to_string(),
            first_edit: 0,
            second_edit: 1,
        }
    );
}

#[test]
fn allows_adjacent_edits_and_insertions_at_a_shared_caret() {
    let mut snapshots = SnapshotMap::new();
    snapshots.insert("file:///w/X.cs", 1, "abcdef\n");

    let raw = vec![RawDocumentEdit::new(
        "file:///w/X.cs",
        Some(1),
        vec![
            edit(0, 0, 0, 2, "X"),
            edit(0, 2, 0, 4, "Y"),
            edit(0, 2, 0, 2, "A"),
            edit(0, 2, 0, 2, "B"),
        ],
    )];
    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(
        proposal.document("file:///w/X.cs").unwrap().after,
        "XABYef\n",
        "insertions at a shared caret stay in order; adjacent ranges are not overlaps"
    );
}

#[test]
fn rejects_stale_unsynced_and_conflicting_destinations_for_the_whole_proposal() {
    let snapshots = fixtures();

    // A valid edit for B does not mask a stale version on A.
    let raw = vec![
        RawDocumentEdit::new(B_URI, Some(3), vec![edit(0, 21, 0, 22, "Alpha")]),
        RawDocumentEdit::new(A_URI, Some(6), vec![edit(3, 8, 3, 9, "value")]),
    ];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::VersionMismatch {
            uri: A_URI.to_string(),
            proposed: 6,
            current: 7,
        }
    );

    let raw = vec![RawDocumentEdit::new(
        "file:///w/Missing.cs",
        Some(1),
        vec![edit(0, 0, 0, 0, "x")],
    )];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::DocumentNotSynced {
            uri: "file:///w/Missing.cs".to_string(),
        }
    );

    let raw = vec![
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 8, 3, 9, "value")]),
        RawDocumentEdit::new(A_URI, Some(8), vec![edit(3, 8, 3, 9, "other")]),
    ];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::ConflictingVersion {
            uri: A_URI.to_string(),
            first: 7,
            second: 8,
        }
    );
}

#[test]
fn merges_groups_for_the_same_document_into_one_ordered_proposal() {
    let snapshots = fixtures();
    let raw = vec![
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 8, 3, 9, "value")]),
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(2, 7, 2, 7, " : Base")]),
    ];
    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(proposal.documents.len(), 1);
    let a = proposal.document(A_URI).unwrap();
    assert_eq!(a.edits.len(), 2);
    assert_eq!(
        a.after,
        "using System;\n\nclass A : Base {\n    int value;\n}\n"
    );

    // Overlap discovered across merged groups still carries merged indices.
    let raw = vec![
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 4, 3, 9, "long")]),
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 8, 3, 9, "value")]),
    ];
    assert_eq!(
        build_proposal(&raw, &snapshots).unwrap_err(),
        ProposalError::OverlappingEdits {
            uri: A_URI.to_string(),
            first_edit: 0,
            second_edit: 1,
        }
    );
}

#[test]
fn skips_empty_edit_groups() {
    let snapshots = fixtures();
    let raw = vec![RawDocumentEdit::new(A_URI, Some(7), vec![])];
    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert!(proposal.is_empty());
    assert!(proposal.documents.is_empty());
}

#[test]
fn revalidation_rejects_any_version_or_content_change_during_review() {
    let snapshots = fixtures();
    let raw = vec![
        RawDocumentEdit::new(A_URI, Some(7), vec![edit(3, 8, 3, 9, "value")]),
        RawDocumentEdit::new(B_URI, Some(3), vec![edit(0, 21, 0, 22, "Alpha")]),
    ];
    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(proposal.revalidate(&snapshots), Ok(()));

    // Same version with different text is still a change during review.
    let mut same_version = fixtures();
    same_version.insert(B_URI, 3, "class B { void M() { B b; } }\n");
    assert_eq!(
        proposal.revalidate(&same_version),
        Err(ProposalError::ContentChanged {
            uri: B_URI.to_string(),
            version: 3,
        })
    );

    let mut edited = fixtures();
    edited.insert(B_URI, 4, "class B { void M() { A a; /* edit */ } }\n");
    assert_eq!(
        proposal.revalidate(&edited),
        Err(ProposalError::VersionMismatch {
            uri: B_URI.to_string(),
            proposed: 3,
            current: 4,
        })
    );

    let mut closed = fixtures();
    closed.remove(B_URI);
    assert_eq!(
        proposal.revalidate(&closed),
        Err(ProposalError::DocumentNotSynced {
            uri: B_URI.to_string(),
        })
    );
}

#[test]
fn snapshot_map_exposes_synced_documents() {
    let snapshots = fixtures();
    let a = snapshots.synced_document(A_URI).unwrap();
    assert_eq!(a.version, 7);
    assert_eq!(a.text, "using System;\n\nclass A {\n    int x;\n}\n");
    assert_eq!(snapshots.version(A_URI), Some(7));
    assert!(snapshots.synced_document("file:///w/Nope.cs").is_none());
}

#[test]
fn preserves_crlf_line_endings_and_byte_offsets() {
    let mut snapshots = SnapshotMap::new();
    snapshots.insert(
        "file:///w/Crlf.cs",
        2,
        "class A {\r\n    int x;\r\n}\r\n",
    );
    let raw = vec![RawDocumentEdit::new(
        "file:///w/Crlf.cs",
        Some(2),
        vec![edit(1, 8, 1, 9, "value")],
    )];
    let proposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(
        proposal.document("file:///w/Crlf.cs").unwrap().after,
        "class A {\r\n    int value;\r\n}\r\n"
    );
}

#[test]
fn workspace_edit_rejects_resource_operations_and_malformed_edits() {
    let create = json!({
        "documentChanges": [
            { "kind": "create", "uri": "file:///w/New.cs" }
        ]
    });
    assert_eq!(
        parse_workspace_edit(&create).unwrap_err(),
        WorkspaceEditError::UnsupportedOperation {
            kind: "create".to_string(),
            uri: Some("file:///w/New.cs".to_string()),
        }
    );

    let rename = json!({
        "documentChanges": [
            { "kind": "rename", "oldUri": "file:///w/Old.cs", "newUri": "file:///w/New.cs" }
        ]
    });
    assert_eq!(
        parse_workspace_edit(&rename).unwrap_err(),
        WorkspaceEditError::UnsupportedOperation {
            kind: "rename".to_string(),
            uri: Some("file:///w/Old.cs".to_string()),
        }
    );

    let malformed = json!({
        "documentChanges": [{
            "textDocument": { "uri": A_URI, "version": 7 },
            "edits": [{ "range": range_json(0, 0, 0, 0) }]
        }]
    });
    let error = parse_workspace_edit(&malformed).unwrap_err();
    assert!(
        matches!(error, WorkspaceEditError::Malformed { ref message } if message.contains(A_URI)),
        "{error:?}"
    );

    assert!(matches!(
        parse_workspace_edit(&json!(null)).unwrap_err(),
        WorkspaceEditError::Malformed { .. }
    ));
    assert!(
        parse_workspace_edit(&json!({}))
            .unwrap()
            .is_empty()
    );
}

#[test]
fn edit_proposal_is_reusable_across_workspace_edit_sources() {
    let snapshots = fixtures();
    let raw = parse_workspace_edit(&json!({
        "documentChanges": [{
            "textDocument": { "uri": A_URI, "version": 7 },
            "edits": [{ "range": range_json(3, 8, 3, 9), "newText": "value" }]
        }]
    }))
    .unwrap();
    let proposal: EditProposal = build_proposal(&raw, &snapshots).unwrap();
    assert_eq!(proposal.documents.len(), 1);
    assert_eq!(proposal.documents[0].uri, A_URI);
}
