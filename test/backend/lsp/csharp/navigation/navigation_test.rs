use std::collections::HashMap;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::task::{Context, Poll, Waker};
use std::time::Duration;

use mink_lsp::csharp::capabilities::LanguageCapabilities;
use mink_lsp::csharp::listener::{LanguageDiagnostic, LanguageListener};
use mink_lsp::csharp::navigation::{
    DeclarationSite, MAX_COUNT_DECLARATIONS, MAX_COUNT_LOCATIONS, MAX_NAVIGATION_TARGETS,
    MAX_PEEK_CONTEXT_LINES, MAX_PEEK_LINE_CHARS, NavigationOperation, NavigationStatus,
    NavigationTarget, ReferenceQuery, ReferenceSearchCache, ReferenceSearchStatus,
    RequestErrorKind, SourceCache, UsageCountState, build_page, classify_request_error,
    confirmed_value, containing_type, count_unique_locations, dedupe_locations, evaluate_staleness,
    identifier_at, inactive_page, method_for, not_found_message, origin_from, parse_locations,
    pending_value, prepare_reference_search, project_context, split_logical_lines,
    supports_operation, truncate_chars, unsupported_message, validation_from,
};
use mink_lsp::csharp::requests::{Position, Range, file_uri, position as utf16_position};
use mink_lsp::csharp::service::{CSharpSession, LspError};
use serde_json::{Value, json};

fn at(line: u32, character: u32) -> Position {
    Position::new(line, character)
}

fn range(sl: u32, sc: u32, el: u32, ec: u32) -> Range {
    Range::new(at(sl, sc), at(el, ec))
}

fn anchor_range(sl: u32, sc: u32, el: u32, ec: u32) -> Value {
    json!({
        "start": { "line": sl, "character": sc },
        "end": { "line": el, "character": ec }
    })
}

fn temp_dir(label: &str) -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "mink-navigation-{label}-{}-{unique}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = std::pin::pin!(future);
    let mut context = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
        std::thread::yield_now();
    }
}

#[test]
fn decodes_locations_and_location_links_with_normalized_file_uris() {
    let value = json!([
        {
            "uri": "file:///w/My%20App/A.cs",
            "range": anchor_range(1, 2, 1, 5)
        },
        {
            "targetUri": "file:///w/B.cs",
            "targetRange": anchor_range(0, 0, 0, 5),
            "targetSelectionRange": anchor_range(0, 2, 0, 5),
            "originSelectionRange": anchor_range(1, 1, 1, 3)
        },
        {
            "targetUri": "file:///w/C.cs",
            "targetSelectionRange": anchor_range(4, 4, 4, 8)
        },
        {
            "uri": "https://example.com/x.cs",
            "range": anchor_range(0, 0, 0, 1)
        },
        { "range": anchor_range(0, 0, 0, 1) },
        null
    ]);
    let raw = parse_locations(&value);
    assert_eq!(raw.len(), 4);
    assert_eq!(raw[0].path.as_deref(), Some(Path::new("/w/My App/A.cs")));
    assert_eq!(raw[0].uri, "file:///w/My%20App/A.cs");
    assert_eq!(raw[0].selection_range, range(1, 2, 1, 5));

    assert_eq!(raw[1].selection_range, range(0, 2, 0, 5));
    assert_eq!(raw[1].range, range(0, 0, 0, 5));
    assert_eq!(raw[1].origin_selection_range, Some(range(1, 1, 1, 3)));
    // Missing targetRange falls back to targetSelectionRange.
    assert_eq!(raw[2].range, range(4, 4, 4, 8));
    // Non-file URIs keep the URI and have no decoded path.
    assert_eq!(raw[3].path, None);
    assert_eq!(raw[3].uri, "https://example.com/x.cs");

    assert!(parse_locations(&json!(null)).is_empty());
    let single = parse_locations(&json!({
        "uri": "file:///w/A.cs",
        "range": anchor_range(0, 0, 0, 1)
    }));
    assert_eq!(single.len(), 1);
}

#[test]
fn deduplicates_exact_selection_ranges_sorts_and_caps_targets() {
    let location = |uri: &str, line: u32, character: u32| {
        json!({
            "uri": uri,
            "range": anchor_range(line, character, line, character + 3)
        })
    };
    let value = json!([
        location("file:///w/B.cs", 2, 0),
        location("file:///w/A.cs", 3, 0),
        location("file:///w/A.cs", 3, 0),
        location("file:///w/A.cs", 1, 0)
    ]);
    let (unique, truncated) = dedupe_locations(parse_locations(&value));
    assert!(!truncated);
    assert_eq!(unique.len(), 3);
    let order: Vec<(String, u32)> = unique
        .iter()
        .map(|location| (location.document_key(), location.selection_range.start.line))
        .collect();
    assert_eq!(
        order,
        vec![
            ("/w/A.cs".to_string(), 1),
            ("/w/A.cs".to_string(), 3),
            ("/w/B.cs".to_string(), 2),
        ]
    );

    let mut many = Vec::new();
    for index in 0..(MAX_NAVIGATION_TARGETS + 5) {
        many.push(json!({
            "uri": "file:///w/A.cs",
            "range": anchor_range(index as u32, 0, index as u32, 1)
        }));
    }
    let (capped, truncated) = dedupe_locations(parse_locations(&Value::Array(many)));
    assert_eq!(capped.len(), MAX_NAVIGATION_TARGETS);
    assert!(truncated);
}

#[test]
fn extracts_identifiers_with_utf16_positions() {
    let text = "class A { void M() { var x = new Foo(); var naïve = 1; } }\n";
    let foo_offset = text.find("Foo").unwrap();
    let foo_position = utf16_position(text, foo_offset);
    let (name, identifier_range) = identifier_at(
        text,
        Position::new(foo_position.line, foo_position.character),
    );
    assert_eq!(name, "Foo");
    assert_eq!(
        identifier_range,
        range(
            foo_position.line,
            foo_position.character,
            foo_position.line,
            foo_position.character + 3
        )
    );
    // Caret at the end of the token still resolves the same identifier.
    let (name_at_end, _) = identifier_at(
        text,
        Position::new(foo_position.line, foo_position.character + 3),
    );
    assert_eq!(name_at_end, "Foo");

    // Non-ASCII identifiers use UTF-16 columns.
    let unicode_offset = text.find("naïve").unwrap();
    let unicode_position = utf16_position(text, unicode_offset);
    let (unicode_name, unicode_range) = identifier_at(
        text,
        Position::new(unicode_position.line, unicode_position.character + 2),
    );
    assert_eq!(unicode_name, "naïve");
    assert_eq!(
        unicode_range,
        range(
            unicode_position.line,
            unicode_position.character,
            unicode_position.line,
            unicode_position.character + 5
        )
    );

    let no_identifier_text = "a + b";
    let space = Position::new(0, 2);
    assert_eq!(identifier_at(no_identifier_text, space).0, "");
    assert_eq!(
        identifier_at(no_identifier_text, space).1,
        Range::new(space, space)
    );
    assert_eq!(identifier_at(text, Position::new(99, 0)).0, "");
}

#[test]
fn origin_messages_and_capability_checks_are_explicit() {
    let path = Path::new("/w/App/A.cs");
    let text = "class Foo { void M() { Foo(); } }";
    let version = 7;
    let origin = origin_from(path, text, version, Position::new(0, 24));
    assert_eq!(origin.name, "Foo");
    assert_eq!(origin.path, "/w/App/A.cs");
    assert_eq!(origin.uri, file_uri(path));
    assert_eq!(origin.document_version, 7);
    assert_eq!(origin.range, range(0, 23, 0, 26));

    let capabilities = LanguageCapabilities::from_initialize(
        json!({
            "capabilities": {
                "positionEncoding": "utf-16",
                "definitionProvider": true,
                "implementationProvider": false,
                "referencesProvider": true
            }
        }),
        1,
    )
    .unwrap();
    assert!(supports_operation(None, NavigationOperation::Definition));
    assert!(supports_operation(
        Some(&capabilities),
        NavigationOperation::Definition
    ));
    assert!(!supports_operation(
        Some(&capabilities),
        NavigationOperation::Implementation
    ));
    assert!(!supports_operation(
        Some(&capabilities),
        NavigationOperation::TypeDefinition
    ));

    assert_eq!(
        method_for(NavigationOperation::Definition),
        "textDocument/definition"
    );
    assert_eq!(
        method_for(NavigationOperation::Implementation),
        "textDocument/implementation"
    );
    assert_eq!(
        method_for(NavigationOperation::TypeDefinition),
        "textDocument/typeDefinition"
    );
    assert!(unsupported_message(NavigationOperation::Definition).contains("definition"));
    assert!(unsupported_message(NavigationOperation::Implementation).contains("implementations"));
    assert!(unsupported_message(NavigationOperation::TypeDefinition).contains("type definition"));
    let empty_impl = not_found_message(NavigationOperation::Implementation, "Run", at(1, 2));
    assert!(empty_impl.contains("implementations"), "{empty_impl}");
    assert!(empty_impl.contains("Run"), "{empty_impl}");
    let empty_type = not_found_message(NavigationOperation::TypeDefinition, "Foo", at(1, 2));
    assert!(
        empty_type.contains("No type destination is available"),
        "{empty_type}"
    );
    assert!(not_found_message(NavigationOperation::Definition, "", at(3, 4)).contains("line 3"));

    assert_eq!(
        classify_request_error("C# language request timed out"),
        RequestErrorKind::Pending
    );
    assert_eq!(
        classify_request_error("C# language request cancelled"),
        RequestErrorKind::Pending
    );
    assert_eq!(
        classify_request_error("textDocument/definition superseded by a newer request"),
        RequestErrorKind::Pending
    );
    assert_eq!(
        classify_request_error("Stale language response (current document version 4)"),
        RequestErrorKind::Stale
    );
    assert_eq!(
        classify_request_error("Document changed before language request"),
        RequestErrorKind::Stale
    );
    assert_eq!(
        classify_request_error("C# language service disconnected"),
        RequestErrorKind::Failed
    );
}

#[test]
fn source_context_previews_types_projects_and_bounded_peeks() {
    let root = temp_dir("source");
    let project_dir = root.join("Project");
    std::fs::create_dir_all(project_dir.join("Sub")).unwrap();
    std::fs::write(project_dir.join("App.csproj"), "<Project />").unwrap();

    let text = "namespace Demo;\npublic class Outer\n{\n    // class FakeInComment {\n    public record Inner(string Name)\n    {\n        void M()\n        {\n            var s = \"class NotType {\";\n            var x = 1;\n        }\n    }\n}\n";
    let open_path = root.join("Virtual.cs");
    let mut open = HashMap::new();
    open.insert(open_path.clone(), (Arc::new(text.to_string()), 3i64));
    let open_closure = |path: &Path| open.get(path).cloned();
    let mut cache = SourceCache::new(&open_closure);

    let lines = split_logical_lines(text);
    assert_eq!(containing_type(&lines, 9, 1000), "Outer.Inner");
    assert_eq!(containing_type(&lines, 1, 1000), "Outer");
    assert_eq!(containing_type(&lines, 7, 1000), "Outer.Inner");
    assert!(lines.iter().all(|line| !line.ends_with('\n')));

    assert_eq!(cache.preview_at(&open_path, 9), "var x = 1;");
    assert_eq!(cache.containing_type_at(&open_path, 9, 1000), "Outer.Inner");
    assert_eq!(
        cache.project_for(&root.join("Sub/File.cs"), Some(&root)),
        (String::new(), String::new())
    );

    let project_name = project_context(&project_dir.join("Sub/File.cs"), Some(&root));
    assert_eq!(project_name.0, "App");
    assert_eq!(
        project_name.1,
        project_dir.join("App.csproj").to_string_lossy()
    );
    assert_eq!(
        cache.project_for(&project_dir.join("Sub/File.cs"), Some(&root)),
        project_name
    );

    assert_eq!(
        cache.project_for(&project_dir.join("Sub/Other.cs"), Some(&root)),
        project_name
    );

    let target = NavigationTarget {
        id: "target".into(),
        uri: file_uri(&open_path),
        path: open_path.to_string_lossy().into_owned(),
        range: range(8, 0, 9, 20),
        selection_range: range(9, 16, 9, 19),
        origin_selection_range: None,
        preview: String::new(),
        containing_type: String::new(),
        project: String::new(),
        project_path: String::new(),
        document_version: 3,
        is_open: true,
    };
    let peek = cache.peek_preview(&target, 2);
    assert_eq!(peek.start_line, 7);
    assert_eq!(peek.end_line, 11);
    assert_eq!(peek.lines.len(), 5);
    assert_eq!(peek.lines[2], "            var x = 1;");
    assert_eq!(peek.focus_range, target.selection_range);
    assert_eq!(peek.document_version, 3);
    assert!(peek.is_synced);
    assert!(!peek.truncated);

    let clamped = cache.peek_preview(&target, 1000);
    assert_eq!(clamped.start_line, 0);
    assert_eq!(clamped.end_line, (lines.len() - 1) as u32);
    assert_eq!(clamped.lines.len(), lines.len());

    let long_line = format!("class X {{ {} }}", "a".repeat(MAX_PEEK_LINE_CHARS * 2));
    let long_path = root.join("Long.cs");
    let mut long_open = HashMap::new();
    long_open.insert(long_path.clone(), (Arc::new(long_line.clone()), 1i64));
    let long_closure = |path: &Path| long_open.get(path).cloned();
    let mut long_cache = SourceCache::new(&long_closure);
    let mut long_target = target.clone();
    long_target.path = long_path.to_string_lossy().into_owned();
    long_target.selection_range = range(0, 0, 0, 5);
    long_target.range = long_target.selection_range;
    let long_peek = long_cache.peek_preview(&long_target, 0);
    assert!(long_peek.truncated);
    assert_eq!(long_peek.lines[0].chars().count(), MAX_PEEK_LINE_CHARS);

    let missing = NavigationTarget {
        path: root.join("Missing.cs").to_string_lossy().into_owned(),
        ..target.clone()
    };
    let missing_peek = cache.peek_preview(&missing, 2);
    assert!(missing_peek.truncated);
    assert!(missing_peek.lines.is_empty());

    assert_eq!(truncate_chars("naïve", 3), ("naï".to_string(), true));
    assert_eq!(MAX_PEEK_CONTEXT_LINES, 20);
    drop(open);
    drop(long_open);
    std::fs::remove_dir_all(root).unwrap();
}

fn reference_query(include_declaration: bool, version: i64) -> ReferenceQuery {
    ReferenceQuery {
        path: "/w/A.cs".into(),
        document_version: version,
        position: Position::new(0, 19),
        symbol: "Run".into(),
        range: range(0, 19, 0, 22),
        include_declaration,
        scope: "solution".into(),
    }
}

fn references_fixture(include_declaration: bool) -> Value {
    let mut locations = vec![
        json!({ "uri": "file:///w/A.cs", "range": anchor_range(1, 34, 1, 37) }),
        json!({ "uri": "file:///w/A.cs", "range": anchor_range(1, 41, 1, 44) }),
        json!({ "uri": "file:///w/A.cs", "range": anchor_range(1, 34, 1, 37) }),
        json!({ "uri": "file:///w/B.cs", "range": anchor_range(1, 26, 1, 29) }),
    ];
    if include_declaration {
        locations.push(json!({
            "uri": "file:///w/A.cs",
            "range": anchor_range(0, 19, 0, 22)
        }));
        locations.push(json!({
            "uri": "file:///w/A.cs",
            "range": anchor_range(0, 19, 0, 22)
        }));
    }
    Value::Array(locations)
}

#[test]
fn reference_search_groups_dedupes_pages_cancels_and_validates_staleness() {
    let a_path = PathBuf::from("/w/A.cs");
    let b_path = PathBuf::from("/w/B.cs");
    let a_text =
        "interface I { void Run(); }\nclass A : I { public void Run() { Run(); Run(); } }\n";
    let b_text = "interface I { void Run(); }\nclass B : I { public void Run() { } }\n";
    let mut open = HashMap::new();
    open.insert(a_path.clone(), (Arc::new(a_text.to_string()), 4i64));
    open.insert(b_path.clone(), (Arc::new(b_text.to_string()), 7i64));
    let open_closure = |path: &Path| open.get(path).cloned();
    let mut cache = SourceCache::new(&open_closure);

    let stored = prepare_reference_search(
        &references_fixture(false),
        reference_query(false, 4),
        &mut cache,
    );
    assert_eq!(stored.total_rows, 3, "exact duplicates are removed");
    assert_eq!(stored.total_groups, 2);
    assert!(!stored.truncated);
    // Two distinct ranges share the same trimmed line preview.
    let a_rows: Vec<_> = stored
        .rows
        .iter()
        .filter(|row| row.document_id.ends_with("/w/A.cs"))
        .collect();
    assert_eq!(a_rows.len(), 2);
    assert_eq!(a_rows[0].preview, a_rows[1].preview);

    let full_snapshot = stored.page_snapshot(0, 50);
    let full_states: HashMap<String, (i64, bool)> = full_snapshot
        .documents
        .iter()
        .map(|document| (document.document_id.clone(), (document.version, false)))
        .collect();
    let full = build_page("refs-1", full_snapshot, &full_states);
    assert_eq!(full.status, ReferenceSearchStatus::Found);
    assert_eq!(full.groups.len(), 2);
    assert_eq!(full.rows_on_page, 3);
    assert_eq!(full.total_groups, 2);
    assert!(!full.has_more);
    let a_group = full
        .groups
        .iter()
        .find(|group| group.document_id.ends_with("/w/A.cs"))
        .unwrap();
    assert_eq!(a_group.rows.len(), 2);
    assert_eq!(a_group.document_version, 4);
    assert_ne!(a_group.rows[0].id, a_group.rows[1].id);
    assert_eq!(
        a_group.rows[0].preview,
        "class A : I { public void Run() { Run(); Run(); } }"
    );

    let first_snapshot = stored.page_snapshot(0, 2);
    assert_eq!(first_snapshot.documents.len(), 1);
    let first_states: HashMap<String, (i64, bool)> = first_snapshot
        .documents
        .iter()
        .map(|document| (document.document_id.clone(), (document.version, false)))
        .collect();
    let page = build_page("refs-1", first_snapshot, &first_states);
    assert_eq!(page.status, ReferenceSearchStatus::Found);
    assert_eq!(page.rows_on_page, 2);
    assert_eq!(page.total_rows, 3);
    assert_eq!(page.total_groups, 2);
    assert!(page.has_more);
    assert_eq!(page.next_offset, Some(2));
    let second_snapshot = stored.page_snapshot(2, 2);
    let second_states: HashMap<String, (i64, bool)> = second_snapshot
        .documents
        .iter()
        .map(|document| (document.document_id.clone(), (document.version, false)))
        .collect();
    let second = build_page("refs-1", second_snapshot, &second_states);
    assert!(!second.has_more);
    assert_eq!(second.next_offset, None);
    let first_ids: Vec<_> = page
        .groups
        .iter()
        .flat_map(|group| group.rows.iter().map(|row| row.id.clone()))
        .collect();
    let second_ids: Vec<_> = second
        .groups
        .iter()
        .flat_map(|group| group.rows.iter().map(|row| row.id.clone()))
        .collect();
    assert_eq!(first_ids.len() + second_ids.len(), 3);
    assert!(first_ids.iter().all(|id| !second_ids.contains(id)));

    // Including the declaration deduplicates its duplicate location too.
    let with_declaration = prepare_reference_search(
        &references_fixture(true),
        reference_query(true, 4),
        &mut cache,
    );
    assert_eq!(with_declaration.total_rows, 4);
    assert_eq!(with_declaration.total_groups, 2);

    // Empty search is a successful empty status, distinct from unsupported.
    let empty = prepare_reference_search(&json!([]), reference_query(false, 4), &mut cache);
    let empty_page = build_page("refs-empty", empty.page_snapshot(0, 50), &HashMap::new());
    assert_eq!(empty_page.status, ReferenceSearchStatus::Empty);
    assert_eq!(empty_page.total_rows, 0);
    assert!(empty_page.message.contains("No references found"));
    assert_eq!(
        inactive_page("gone").status,
        ReferenceSearchStatus::Cancelled
    );

    let mut search_cache = ReferenceSearchCache::new();
    let id = search_cache.insert(stored.clone());
    assert!(search_cache.get(&id).is_some());
    assert!(search_cache.cancel(&id));
    assert!(!search_cache.cancel(&id));
    let cancelled = search_cache.get(&id).unwrap();
    assert!(cancelled.cancelled);
    assert_eq!(cancelled.rows.capacity(), 0);
    assert_eq!(cancelled.documents.capacity(), 0);
    let cancelled_page = build_page(&id, cancelled.page_snapshot(0, 50), &HashMap::new());
    assert_eq!(cancelled_page.status, ReferenceSearchStatus::Cancelled);
    assert!(cancelled_page.groups.is_empty());
    assert!(!cancelled_page.has_more);
    assert_eq!(cancelled_page.total_rows, 3);

    // Version change marks only the edited document stale.
    let stale_states: HashMap<String, (i64, bool)> = stored
        .documents
        .iter()
        .map(|document| {
            let stale = !document.document_id.ends_with("/w/B.cs");
            (document.document_id.clone(), (document.version + 1, stale))
        })
        .collect();
    let stale_page = build_page("refs-1", stored.page_snapshot(0, 50), &stale_states);
    let stale_a = stale_page
        .groups
        .iter()
        .find(|group| group.document_id.ends_with("/w/A.cs"))
        .unwrap();
    let fresh_b = stale_page
        .groups
        .iter()
        .find(|group| group.document_id.ends_with("/w/B.cs"))
        .unwrap();
    assert!(stale_a.stale && stale_a.rows.iter().all(|row| row.stale));
    assert!(!fresh_b.stale && fresh_b.rows.iter().all(|row| !row.stale));
    let validation = validation_from("refs-1", &stored.documents, |path| {
        open.get(path).cloned().map(|(text, version)| {
            if path == a_path {
                (Arc::new(format!("{text}\n// edited")), version + 1)
            } else {
                (text, version)
            }
        })
    });
    assert!(validation.stale);
    assert!(
        validation
            .documents
            .iter()
            .any(|document| document.document_id.ends_with("/w/A.cs") && document.stale)
    );
    assert!(
        validation
            .documents
            .iter()
            .any(|document| document.document_id.ends_with("/w/B.cs") && !document.stale)
    );

    let changed_text = validation_from("refs-1", &stored.documents, |path| {
        if path == a_path {
            Some((Arc::new(format!("{a_text}\n// edited")), 4))
        } else {
            open.get(path).cloned()
        }
    });
    // Same recorded revision means the authoritative buffer is unchanged; edit
    // detection comes from the synced version on open documents.
    assert!(!changed_text.stale);

    drop(open);
}

#[test]
fn disk_backed_references_go_stale_when_the_file_changes() {
    let root = temp_dir("stale-disk");
    let file = root.join("A.cs");
    std::fs::write(&file, "class A { void Run() {} }\n").unwrap();
    let uri = file_uri(&file);
    let raw = json!([{ "uri": uri, "range": anchor_range(0, 10, 0, 13) }]);
    let mut query = reference_query(false, 1);
    query.path = file.to_string_lossy().into_owned();
    let none = |_: &Path| None;
    let mut cache = SourceCache::new(&none);
    let stored = prepare_reference_search(&raw, query, &mut cache);
    assert_eq!(stored.total_rows, 1);
    assert_eq!(stored.documents.len(), 1);
    let document = &stored.documents[0];
    assert!(!document.is_open);
    assert!(
        stored.rows[0].preview.is_empty(),
        "disk preview is deferred"
    );
    let page = build_page(
        "disk",
        stored.page_snapshot(0, 1),
        &HashMap::from([(document.document_id.clone(), (0, false))]),
    );
    assert_eq!(page.groups[0].rows[0].preview, "class A { void Run() {} }");
    assert_eq!(document.version, 0);
    let (version, stale) = evaluate_staleness(document, None);
    assert_eq!((version, stale), (0, false));

    // Opening the same unchanged content does not mark it stale.
    let text = std::fs::read_to_string(&file).unwrap();
    let (version, stale) = evaluate_staleness(document, Some((Arc::new(text.clone()), 1)));
    assert_eq!((version, stale), (1, false));

    // Editing the on-disk file marks a disk-backed result stale.
    std::fs::write(&file, "class A { void Run() {} } // edited long line\n").unwrap();
    let (_, stale) = evaluate_staleness(document, None);
    assert!(stale);

    // Replacing open content with different text marks it stale too.
    let (_, stale) = evaluate_staleness(
        document,
        Some((
            Arc::new("class A { void Run() {} } // changed".to_string()),
            1,
        )),
    );
    assert!(stale);

    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn counts_dedupe_locations_bound_the_scan_and_distinguish_pending_from_zero() {
    assert_eq!(count_unique_locations(&json!(null)), Ok((0, false)));
    let value = json!([
        { "uri": "file:///w/A.cs", "range": anchor_range(0, 1, 0, 4) },
        { "uri": "file:///w/A.cs", "range": anchor_range(0, 1, 0, 4) },
        { "uri": "file:///w/A.cs", "range": anchor_range(1, 1, 1, 4) },
        {
            "targetUri": "file:///w/B.cs",
            "targetRange": anchor_range(0, 0, 0, 10),
            "targetSelectionRange": anchor_range(0, 2, 0, 5)
        }
    ]);
    assert_eq!(count_unique_locations(&value), Ok((3, false)));
    let generated =
        json!({"uri":"roslyn-source-generated:///gen.cs","range":anchor_range(0,0,0,1)});
    assert_eq!(count_unique_locations(&generated), Ok((0, false)));
    assert_eq!(count_unique_locations(&json!([generated])), Ok((0, false)));
    assert_eq!(
        count_unique_locations(&json!({
            "uri": "file:///w/A.cs",
            "range": anchor_range(0, 0, 0, 1)
        })),
        Ok((1, false))
    );
    assert!(count_unique_locations(&json!({ "not": "location" })).is_err());
    assert!(count_unique_locations(&json!("nope")).is_err());

    let mut many = Vec::with_capacity(MAX_COUNT_LOCATIONS + 2);
    for index in 0..(MAX_COUNT_LOCATIONS + 2) {
        many.push(json!({
            "uri": "file:///w/A.cs",
            "range": anchor_range(index as u32, 0, index as u32, 1)
        }));
    }
    assert_eq!(
        count_unique_locations(&Value::Array(many)),
        Ok((MAX_COUNT_LOCATIONS as u32, true))
    );

    let pending = pending_value();
    assert_eq!(pending.state, UsageCountState::Pending);
    assert_eq!(pending.count, None);
    let zero = confirmed_value(0, false);
    assert_eq!(zero.state, UsageCountState::Confirmed);
    assert_eq!(zero.count, Some(0));
    assert_ne!(pending.state, zero.state);
    assert_eq!(MAX_COUNT_DECLARATIONS, 64);
}

// ----- Fake Roslyn integration tests -----

#[derive(Default)]
struct ReadyRecorder {
    statuses: Mutex<Vec<String>>,
    changed: Condvar,
}

impl ReadyRecorder {
    fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    fn wait_for(&self, wanted: &str) {
        let guard = self.statuses.lock().unwrap();
        let (guard, _) = self
            .changed
            .wait_timeout_while(guard, Duration::from_secs(15), |statuses| {
                !statuses.iter().any(|state| state == wanted)
            })
            .unwrap();
        assert!(
            guard.iter().any(|state| state == wanted),
            "timed out waiting for {wanted}; saw {guard:?}"
        );
    }
}

impl LanguageListener for ReadyRecorder {
    fn status(&self, state: String, _detail: String, _attempt: u32, _delay: u32) {
        self.statuses.lock().unwrap().push(state);
        self.changed.notify_all();
    }

    fn diagnostics(&self, _path: String, _version: i64, _items: Vec<LanguageDiagnostic>) {}
}

fn fake_roslyn_script(support_references: bool, support_implementations: bool) -> String {
    let refs_cap = if support_references { "True" } else { "False" };
    let impls_cap = if support_implementations {
        "True"
    } else {
        "False"
    };
    format!(
        r#"#!/usr/bin/env python3
import json, os, sys
from pathlib import Path

ROOT = Path(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
for key in ["gcServer", "TieredPGO", "GCConserveMemory"]:
    (ROOT / key).write_text(os.getenv("DOTNET_" + key, os.getenv("COMPlus_" + key, "unset")))
A = (ROOT / "Project" / "A.cs").as_uri()
B = (ROOT / "Other" / "B.cs").as_uri()
SUPPORT_REFERENCES = {refs_cap}
SUPPORT_IMPLEMENTATIONS = {impls_cap}

def send(obj):
    body = json.dumps(obj).encode("utf-8")
    sys.stdout.buffer.write(("Content-Length: %d\r\n\r\n" % len(body)).encode() + body)
    sys.stdout.buffer.flush()

def read_message():
    headers = {{}}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return None
        line = line.decode("utf-8").strip()
        if line == "":
            break
        key, value = line.split(":", 1)
        headers[key.lower()] = value.strip()
    length = int(headers.get("content-length", "0"))
    if length <= 0:
        return None
    return json.loads(sys.stdin.buffer.read(length))

def rng(sl, sc, el, ec):
    return {{"start": {{"line": sl, "character": sc}}, "end": {{"line": el, "character": ec}}}}

def loc(uri, sl, sc, el, ec):
    return {{"uri": uri, "range": rng(sl, sc, el, ec)}}

def link(uri, tr, tsr, osr=None):
    out = {{"targetUri": uri, "targetRange": tr, "targetSelectionRange": tsr}}
    if osr is not None:
        out["originSelectionRange"] = osr
    return out

capabilities = {{
    "positionEncoding": "utf-16",
    "textDocumentSync": 1,
    "definitionProvider": True,
    "typeDefinitionProvider": True,
    "implementationProvider": True if SUPPORT_IMPLEMENTATIONS else False,
    "referencesProvider": True if SUPPORT_REFERENCES else False,
    "hoverProvider": True,
    "codeLensProvider": {{"resolveProvider": True}} if (ROOT / "native").exists() else (ROOT / "Project" / "Cold.cs").exists(),
}}

while True:
    message = read_message()
    if message is None:
        break
    method = message.get("method")
    mid = message.get("id")
    params = message.get("params") or {{}}
    if method == "initialize":
        send({{"jsonrpc": "2.0", "id": mid, "result": {{"capabilities": capabilities}}}})
    elif method == "initialized":
        send({{"jsonrpc": "2.0", "method": "workspace/projectInitializationComplete", "params": {{}}}})
    elif method == "shutdown":
        send({{"jsonrpc": "2.0", "id": mid, "result": None}})
    elif method == "exit":
        break
    elif method == "textDocument/didOpen" and params["textDocument"]["uri"].endswith("Cold.cs"):
        (ROOT / "opened").touch()
    elif method == "textDocument/codeLens":
        (ROOT / "surveyed").touch()
        lenses = [{{"range": rng(1, 26, 1, 29)}}] if params["textDocument"]["uri"].endswith("Cold.cs") else []
        if (ROOT / "native").exists():
            lenses = [{{"range": rng(1, 26, 1, 29), "data": {{"opaque": 73}}}}]
        send({{"jsonrpc": "2.0", "id": mid, "result": lenses}})
    elif method == "codeLens/resolve":
        assert "textDocument" not in params and params["data"]["opaque"] == 73
        params["command"] = {{"command": "roslyn.client.peekReferences", "title": "99+ references"}}
        send({{"jsonrpc": "2.0", "id": mid, "result": params}})
    elif method == "textDocument/definition":
        line = params.get("position", {{}}).get("line", 0)
        if line == 3:
            result = [link(
                A,
                rng(2, 0, 2, 16),
                rng(2, 6, 2, 9),
                rng(3, 33, 3, 36),
            )]
        else:
            result = None
        send({{"jsonrpc": "2.0", "id": mid, "result": result}})
    elif method == "textDocument/typeDefinition":
        line = params.get("position", {{}}).get("line", 0)
        result = loc(A, 2, 6, 2, 9) if line == 3 else None
        send({{"jsonrpc": "2.0", "id": mid, "result": result}})
    elif method == "textDocument/implementation":
        if params["textDocument"]["uri"].endswith("Cold.cs"):
            with (ROOT / "counted").open("a") as out:
                out.write("I")
        line = params.get("position", {{}}).get("line", 0)
        if not SUPPORT_IMPLEMENTATIONS:
            result = None
        elif line == 0:
            result = [loc(A, 1, 26, 1, 29), loc(B, 1, 26, 1, 29)]
        elif line == 1:
            result = [loc(A, 1, 26, 1, 29)]
        else:
            result = []
        send({{"jsonrpc": "2.0", "id": mid, "result": result}})
    elif method == "textDocument/references":
        if params["textDocument"]["uri"].endswith("Cold.cs"):
            with (ROOT / "counted").open("a") as out:
                out.write("R")
        line = params.get("position", {{}}).get("line", 0)
        include_declaration = (params.get("context") or {{}}).get("includeDeclaration", False)
        if not SUPPORT_REFERENCES:
            result = None
        elif line == 0:
            result = [
                loc(A, 1, 34, 1, 37),
                loc(A, 1, 41, 1, 44),
                loc(A, 1, 34, 1, 37),
                loc(B, 1, 26, 1, 29),
            ]
            if include_declaration:
                result.append(loc(A, 0, 19, 0, 22))
                result.append(loc(A, 0, 19, 0, 22))
        elif line == 1:
            result = [
                loc(A, 1, 34, 1, 37),
                loc(A, 1, 41, 1, 44),
                loc(A, 1, 34, 1, 37),
            ]
        else:
            result = []
        token = params.get("partialResultToken")
        if token and result:
            send({{"jsonrpc":"2.0","method":"$/progress","params":["unknown",result]}})
            send({{"jsonrpc":"2.0","method":"$/progress","params":[token,[result[-1], result[0]]]}})
            send({{"jsonrpc":"2.0","method":"$/progress","params":{{"token":token,"value":result}}}})
            result = None
        send({{"jsonrpc": "2.0", "id": mid, "result": result}})
    elif method == "$/cancelRequest":
        pass
    elif mid is not None:
        send({{"jsonrpc": "2.0", "id": mid, "result": None}})
"#
    )
}

fn dotnet_python_available() -> bool {
    std::process::Command::new("python3")
        .arg("--version")
        .output()
        .is_ok_and(|output| output.status.success())
}

struct TempRoot(PathBuf);

impl std::ops::Deref for TempRoot {
    type Target = PathBuf;
    fn deref(&self) -> &PathBuf {
        &self.0
    }
}

impl Drop for TempRoot {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct FakeWorkspace {
    session: Arc<CSharpSession>,
    _recorder: Arc<ReadyRecorder>,
    root: TempRoot,
}

fn open_fake_workspace(
    label: &str,
    support_references: bool,
    support_implementations: bool,
) -> Option<FakeWorkspace> {
    if !dotnet_python_available() {
        eprintln!("skipping fake Roslyn test: python3 is unavailable");
        return None;
    }
    let root = temp_dir(label);
    let project = root.join("Project");
    let other = root.join("Other");
    let roslyn_dir = root.join("fake-roslyn");
    std::fs::create_dir_all(&project).unwrap();
    std::fs::create_dir_all(&other).unwrap();
    std::fs::create_dir_all(&roslyn_dir).unwrap();
    std::fs::write(
        project.join("App.csproj"),
        "<Project Sdk=\"Microsoft.NET.Sdk\"></Project>",
    )
    .unwrap();
    std::fs::write(
        other.join("Lib.csproj"),
        "<Project Sdk=\"Microsoft.NET.Sdk\"></Project>",
    )
    .unwrap();
    let a_text = "interface I { void Run(); }\nclass A : I { public void Run() { Run(); Run(); } }\nclass Foo { }\nclass B { void M() { var x = new Foo(); } }\nclass Zero { }\n";
    let b_text = "interface I { void Run(); }\nclass B : I { public void Run() { } }\n";
    if label == "native" {
        std::fs::write(root.join("native"), "").unwrap();
    }
    if label == "index" {
        std::fs::write(project.join("Cold.cs"), a_text).unwrap();
    }
    std::fs::write(project.join("A.cs"), a_text).unwrap();
    std::fs::write(other.join("B.cs"), b_text).unwrap();
    let script = roslyn_dir.join("roslyn-language-server");
    std::fs::write(
        &script,
        fake_roslyn_script(support_references, support_implementations),
    )
    .unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut permissions = std::fs::metadata(&script).unwrap().permissions();
        permissions.set_mode(0o755);
        std::fs::set_permissions(&script, permissions).unwrap();
    }
    let recorder = ReadyRecorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        Some(roslyn_dir.to_string_lossy().into_owned()),
        Some("Project/App.csproj".into()),
        listener,
    )
    .expect("fake session starts");
    recorder.wait_for("ready");
    for (key, default) in [
        ("gcServer", "0"),
        ("TieredPGO", "0"),
        ("GCConserveMemory", "5"),
    ] {
        let expected = std::env::var(format!("DOTNET_{key}"))
            .or_else(|_| std::env::var(format!("COMPlus_{key}")))
            .unwrap_or_else(|_| default.into());
        assert_eq!(
            std::fs::read_to_string(root.join(key)).unwrap(),
            expected,
            "{key}"
        );
    }
    let a_path = project.join("A.cs").to_string_lossy().into_owned();
    let b_path = other.join("B.cs").to_string_lossy().into_owned();
    session
        .sync_document(a_path, a_text.to_string(), 1)
        .unwrap();
    session
        .sync_document(b_path, b_text.to_string(), 1)
        .unwrap();
    Some(FakeWorkspace {
        session,
        _recorder: recorder,
        root: TempRoot(root),
    })
}

fn all_rows(page: &mink_lsp::csharp::navigation::ReferenceSearchPage) -> Vec<(String, u32)> {
    page.groups
        .iter()
        .flat_map(|group| {
            group
                .rows
                .iter()
                .map(|row| (row.path.clone(), row.range.start.line))
        })
        .collect()
}

#[test]
fn session_navigation_implementations_type_peek_and_project_context() {
    let Some(workspace) = open_fake_workspace("nav", true, true) else {
        return;
    };
    let session = &workspace.session;
    let a_path = workspace
        .root
        .join("Project/A.cs")
        .to_string_lossy()
        .into_owned();
    let b_path = workspace
        .root
        .join("Other/B.cs")
        .to_string_lossy()
        .into_owned();

    // #72 unique definition opens the exact declaration, with picker/source context.
    let definition = block_on(session.find_definition(a_path.clone(), 3, 34)).unwrap();
    assert_eq!(definition.operation, NavigationOperation::Definition);
    assert_eq!(definition.status, NavigationStatus::Found);
    assert!(definition.message.is_empty());
    assert_eq!(definition.origin.name, "Foo");
    assert_eq!(definition.targets.len(), 1);
    let target = &definition.targets[0];
    assert_eq!(target.selection_range, range(2, 6, 2, 9));
    assert_eq!(target.range, range(2, 0, 2, 16));
    assert_eq!(target.origin_selection_range, Some(range(3, 33, 3, 36)));
    assert_eq!(target.path, a_path);
    assert_eq!(target.preview, "class Foo { }");
    assert_eq!(target.containing_type, "Foo");
    assert_eq!(target.project, "App");
    assert!(target.project_path.ends_with("Project/App.csproj"));
    assert_eq!(target.document_version, 1);
    assert!(target.is_open);

    // #72 no result leaves status/message explicit.
    let missing_definition = block_on(session.find_definition(a_path.clone(), 5, 0)).unwrap();
    assert_eq!(missing_definition.status, NavigationStatus::NotFound);
    assert!(missing_definition.targets.is_empty());
    assert!(missing_definition.message.contains("definition"));

    // #74 two implementations in different projects carry distinguishable context.
    let implementations = block_on(session.find_implementations(a_path.clone(), 0, 19)).unwrap();
    assert_eq!(implementations.status, NavigationStatus::Found);
    assert_eq!(implementations.targets.len(), 2);
    let by_project: HashMap<&str, &NavigationTarget> = implementations
        .targets
        .iter()
        .map(|target| (target.project.as_str(), target))
        .collect();
    assert!(by_project.contains_key("App"));
    assert!(by_project.contains_key("Lib"));
    assert_eq!(by_project["App"].path, a_path);
    assert_eq!(by_project["Lib"].path, b_path);
    assert_eq!(by_project["App"].containing_type, "A");
    assert_eq!(by_project["Lib"].containing_type, "B");

    // #74 empty implementations names the requested operation.
    let no_implementations = block_on(session.find_implementations(a_path.clone(), 2, 6)).unwrap();
    assert_eq!(no_implementations.status, NavigationStatus::NotFound);
    assert!(no_implementations.message.contains("implementations"));
    assert!(no_implementations.message.contains("Foo"));

    // #75 type definition opens the type declaration.
    let type_definition = block_on(session.find_type_definition(a_path.clone(), 3, 34)).unwrap();
    assert_eq!(type_definition.status, NavigationStatus::Found);
    assert_eq!(type_definition.targets.len(), 1);
    assert_eq!(
        type_definition.targets[0].selection_range,
        range(2, 6, 2, 9)
    );
    assert_eq!(type_definition.targets[0].preview, "class Foo { }");

    // #75 unresolved type reports no type destination and changes nothing.
    let no_type = block_on(session.find_type_definition(a_path.clone(), 5, 0)).unwrap();
    assert_eq!(no_type.status, NavigationStatus::NotFound);
    assert!(no_type.targets.is_empty());
    assert!(
        no_type.message.contains("No type destination is available"),
        "{}",
        no_type.message
    );

    // #77 peek uses definition resolution and a bounded excerpt anchored to the caller.
    let peek = block_on(session.peek_definition(a_path.clone(), 3, 34, 1)).unwrap();
    assert_eq!(peek.navigation.status, NavigationStatus::Found);
    assert_eq!(peek.navigation.origin.position, at(3, 34));
    assert_eq!(peek.previews.len(), 1);
    let preview = &peek.previews[0];
    assert_eq!(preview.target.selection_range, range(2, 6, 2, 9));
    assert_eq!(preview.focus_range, range(2, 6, 2, 9));
    assert_eq!(preview.start_line, 1);
    assert_eq!(preview.end_line, 3);
    assert_eq!(preview.lines.len(), 3);
    assert_eq!(preview.lines[1], "class Foo { }");
    assert!(preview.is_synced);
    assert!(!preview.truncated);
    assert!(!peek.truncated);

    let no_peek = block_on(session.peek_definition(a_path.clone(), 5, 0, 3)).unwrap();
    assert_eq!(no_peek.navigation.status, NavigationStatus::NotFound);
    assert!(no_peek.previews.is_empty());

    // Backend peek/find never advances document versions.
    let after = block_on(session.find_definition(a_path, 3, 34)).unwrap();
    assert_eq!(after.origin.document_version, 1);
}

#[test]
fn session_references_page_group_cancel_validate_and_stale() {
    let Some(workspace) = open_fake_workspace("refs", true, true) else {
        return;
    };
    let session = &workspace.session;
    let a_path = workspace
        .root
        .join("Project/A.cs")
        .to_string_lossy()
        .into_owned();
    let b_path = workspace
        .root
        .join("Other/B.cs")
        .to_string_lossy()
        .into_owned();

    #[derive(Default)]
    struct Preview(Mutex<Vec<mink_lsp::ReferenceSearchPage>>);
    impl mink_lsp::csharp::navigation::ReferenceListener for Preview {
        fn first_page(&self, page: mink_lsp::ReferenceSearchPage) {
            self.0.lock().unwrap().push(page);
        }
    }
    let preview = Arc::new(Preview::default());
    let streamed = block_on(session.stream_reference_search(
        a_path.clone(),
        0,
        19,
        false,
        2,
        Some(preview.clone()),
    ))
    .unwrap();
    let pages = preview.0.lock().unwrap();
    assert_eq!(pages.len(), 1);
    assert_eq!(all_rows(&pages[0]), all_rows(&streamed));
    assert_eq!(streamed.groups.len(), 2);
    assert_eq!(streamed.total_rows, 3);
    drop(pages);

    let first = block_on(session.start_reference_search(a_path.clone(), 0, 19, false, 50)).unwrap();
    assert_eq!(first.status, ReferenceSearchStatus::Found);
    assert_eq!(first.query.symbol, "Run");
    assert!(!first.query.include_declaration);
    assert_eq!(first.query.scope, "solution");
    assert_eq!(first.query.document_version, 1);
    assert_eq!(first.total_rows, 3);
    assert_eq!(first.total_groups, 2);
    assert_eq!(first.rows_on_page, 3);
    assert!(!first.has_more);
    assert_eq!(first.groups.len(), 2);
    let a_group = first
        .groups
        .iter()
        .find(|group| group.path == a_path)
        .unwrap();
    let b_group = first
        .groups
        .iter()
        .find(|group| group.path == b_path)
        .unwrap();
    assert_eq!(a_group.rows.len(), 2);
    assert_eq!(b_group.rows.len(), 1);
    assert_eq!(a_group.rows[0].preview, a_group.rows[1].preview);
    assert_ne!(a_group.rows[0].range, a_group.rows[1].range);
    assert!(!first.search_id.is_empty());

    // Paging splits the same deduplicated result without repeating rows.
    let paged = block_on(session.start_reference_search(a_path.clone(), 0, 19, false, 2)).unwrap();
    assert_eq!(paged.rows_on_page, 2);
    assert!(paged.has_more);
    assert_eq!(paged.next_offset, Some(2));
    let second = session
        .reference_search_page(paged.search_id.clone(), paged.next_offset.unwrap(), 2)
        .unwrap();
    assert_eq!(second.status, ReferenceSearchStatus::Found);
    assert_eq!(second.total_rows, 3);
    assert!(!second.has_more);
    assert_eq!(second.next_offset, None);
    let mut paged_rows = all_rows(&paged);
    paged_rows.extend(all_rows(&second));
    paged_rows.sort();
    assert_eq!(paged_rows.len(), 3);
    assert_eq!(all_rows(&first).len(), 3);

    // Including the declaration adds it exactly once.
    let declared =
        block_on(session.start_reference_search(a_path.clone(), 0, 19, true, 50)).unwrap();
    assert_eq!(declared.total_rows, 4);
    assert_eq!(declared.total_groups, 2);
    let mut declaration_rows = 0;
    for group in &declared.groups {
        for row in &group.rows {
            if row.range == range(0, 19, 0, 22) {
                declaration_rows += 1;
            }
        }
    }
    assert_eq!(declaration_rows, 1);

    // Editing a searched document marks affected results stale.
    session
        .sync_document(
            a_path.clone(),
            "interface I { void Run(); }\nclass A : I { public void Run() { Run(); } }\nclass Foo { }\nclass B { void M() { var x = new Foo(); } }\nclass Zero { }\n".to_string(),
            2,
        )
        .unwrap();
    let stale_page = session
        .reference_search_page(first.search_id.clone(), 0, 50)
        .unwrap();
    let stale_a = stale_page
        .groups
        .iter()
        .find(|group| group.path == a_path)
        .expect("A group");
    assert!(stale_a.stale);
    assert_eq!(stale_a.current_version, 2);
    let fresh_b = stale_page
        .groups
        .iter()
        .find(|group| group.path == b_path)
        .expect("B group");
    assert!(!fresh_b.stale);
    let validation = session
        .validate_reference_search(first.search_id.clone())
        .unwrap();
    assert!(validation.stale);
    assert!(
        validation
            .documents
            .iter()
            .any(|document| document.path == a_path && document.stale)
    );
    assert!(
        validation
            .documents
            .iter()
            .any(|document| document.path == b_path && !document.stale)
    );

    // Cancelling stops further additions.
    assert!(session.cancel_reference_search(first.search_id.clone()));
    assert!(!session.cancel_reference_search(first.search_id.clone()));
    let cancelled = session
        .reference_search_page(first.search_id.clone(), 0, 50)
        .unwrap();
    assert_eq!(cancelled.status, ReferenceSearchStatus::Cancelled);
    assert!(cancelled.groups.is_empty());
    assert!(!cancelled.has_more);
    assert!(session.validate_reference_search(first.search_id).is_err());
    assert!(matches!(
        session
            .reference_search_page("unknown".into(), 0, 50)
            .unwrap()
            .status,
        ReferenceSearchStatus::Cancelled
    ));
}

#[test]
fn native_lens_round_trips_data_and_preserves_capped_count() {
    let Some(workspace) = open_fake_workspace("native", true, true) else {
        return;
    };
    let path = workspace.root.join("Project/A.cs");
    let site = DeclarationSite {
        id: "method".into(),
        path: path.to_string_lossy().into_owned(),
        range: range(1, 26, 1, 29),
        document_version: 1,
    };
    workspace
        .session
        .sync_document(site.path.clone(), std::fs::read_to_string(path).unwrap(), 1)
        .unwrap();
    let result = block_on(workspace.session.usage_counts(vec![site])).unwrap();
    assert_eq!(result[0].references.count, Some(99));
    assert!(result[0].references.truncated);
}

#[test]
fn session_stays_idle_until_demand_and_invalidates_on_caller_edit() {
    let Some(workspace) = open_fake_workspace("index", true, true) else {
        return;
    };
    let log = workspace.root.join("counted");
    // Span the old two-second idle trigger without sending any editor requests.
    std::thread::sleep(Duration::from_millis(2500));
    assert!(!workspace.root.join("opened").exists());
    assert!(!workspace.root.join("surveyed").exists());
    assert!(!log.exists());
    let path = workspace.root.join("Project/Cold.cs");
    let text = std::fs::read_to_string(&path).unwrap();
    let path = path.to_string_lossy().into_owned();
    let session = &workspace.session;
    session
        .sync_document(path.clone(), text.clone(), 1)
        .unwrap();
    let site = DeclarationSite {
        id: "cold".into(),
        path,
        range: range(1, 26, 1, 29),
        document_version: 1,
    };
    let counts = block_on(session.usage_counts(vec![site.clone()])).unwrap();
    assert_eq!(counts[0].references.count, Some(2));
    assert_eq!(counts[0].implementations.state, UsageCountState::Pending);
    session.close_document(site.path.clone()).unwrap();
    session.sync_document(site.path.clone(), text, 1).unwrap();
    let reopened = block_on(session.usage_counts(vec![site.clone()])).unwrap();
    assert_eq!(reopened, counts);
    let indexed =
        block_on(session.start_reference_search(site.path.clone(), 1, 26, false, 50)).unwrap();
    assert_eq!(indexed.total_rows, 2);
    assert_eq!(std::fs::read_to_string(&log).unwrap(), "R");
    session
        .sync_document(
            workspace
                .root
                .join("Other/B.cs")
                .to_string_lossy()
                .into_owned(),
            "class B {}".into(),
            2,
        )
        .unwrap();
    let search =
        block_on(session.start_reference_search(site.path.clone(), 1, 26, false, 50)).unwrap();
    let reused = block_on(session.usage_counts(vec![site.clone()])).unwrap();
    assert_eq!(reused[0].references.count, Some(search.total_rows));
    assert_eq!(std::fs::read_to_string(&log).unwrap(), "RR");
}

#[test]
fn session_usage_counts_separate_zero_pending_stale_and_are_bounded() {
    let Some(workspace) = open_fake_workspace("counts", true, true) else {
        return;
    };
    let session = &workspace.session;
    let a_path = workspace
        .root
        .join("Project/A.cs")
        .to_string_lossy()
        .into_owned();
    let declaration = |id: &str, line: u32, char: u32, version: i64| DeclarationSite {
        id: id.into(),
        path: a_path.clone(),
        range: range(line, char, line, char + 3),
        document_version: version,
    };
    let mut requests = vec![
        declaration("two-and-one", 1, 26, 1),
        declaration("zero", 4, 6, 1),
        declaration("stale", 1, 26, 0),
    ];
    for index in 0..(MAX_COUNT_DECLARATIONS + 2) {
        requests.push(declaration(&format!("extra-{index}"), 1, 26, 1));
    }
    let counts = block_on(session.usage_counts(requests)).unwrap();
    assert_eq!(counts.len(), MAX_COUNT_DECLARATIONS + 5);

    let two_and_one = &counts[0];
    assert_eq!(two_and_one.id, "two-and-one");
    assert_eq!(two_and_one.references.state, UsageCountState::Confirmed);
    assert_eq!(two_and_one.references.count, Some(2));
    assert_eq!(two_and_one.implementations.state, UsageCountState::Pending);
    assert!(two_and_one.message.is_empty());

    let zero = &counts[1];
    assert_eq!(zero.references.state, UsageCountState::Confirmed);
    assert_eq!(zero.references.count, Some(0));
    assert_eq!(zero.implementations.state, UsageCountState::Pending);
    block_on(session.find_implementations(a_path.clone(), 1, 26)).unwrap();
    let on_demand = block_on(session.usage_counts(vec![declaration("revisit", 1, 26, 1)])).unwrap();
    assert_eq!(on_demand[0].implementations.count, Some(1));

    let stale = &counts[2];
    assert_eq!(stale.document_version, 0);
    assert_eq!(stale.current_version, 1);
    assert_eq!(stale.references.state, UsageCountState::Stale);
    assert_eq!(stale.references.count, None);
    assert_eq!(stale.implementations.state, UsageCountState::Stale);
    assert_eq!(stale.implementations.count, None);
    assert!(stale.message.contains("changed"));

    // Entries past the per-call bound are Pending, distinct from a confirmed zero.
    let extra = &counts[MAX_COUNT_DECLARATIONS + 3];
    assert_eq!(extra.id, "extra-64");
    assert_eq!(extra.references.state, UsageCountState::Pending);
    assert_eq!(extra.references.count, None);
    assert_eq!(extra.implementations.state, UsageCountState::Pending);
    assert_eq!(extra.implementations.count, None);
    assert!(extra.message.contains("Not calculated"));

    let missing = block_on(session.usage_counts(vec![DeclarationSite {
        id: "missing".into(),
        path: "/w/unknown.cs".into(),
        range: range(0, 0, 0, 1),
        document_version: 1,
    }]))
    .unwrap_err();
    assert!(matches!(missing, LspError::InvalidDocument { .. }));
}

#[test]
fn session_reports_unsupported_capability_distinct_from_empty() {
    let Some(workspace) = open_fake_workspace("unsupported", false, false) else {
        return;
    };
    let session = &workspace.session;
    let a_path = workspace
        .root
        .join("Project/A.cs")
        .to_string_lossy()
        .into_owned();

    let implementations = block_on(session.find_implementations(a_path.clone(), 0, 19)).unwrap();
    assert_eq!(implementations.status, NavigationStatus::Unsupported);
    assert!(implementations.targets.is_empty());
    assert!(implementations.message.contains("not supported"));

    let references =
        block_on(session.start_reference_search(a_path.clone(), 0, 19, false, 50)).unwrap();
    assert_eq!(references.status, ReferenceSearchStatus::Unsupported);
    assert!(references.search_id.is_empty());
    assert!(references.groups.is_empty());
    assert!(references.message.contains("not supported"));

    let counts = block_on(session.usage_counts(vec![DeclarationSite {
        id: "decl".into(),
        path: a_path,
        range: range(0, 19, 0, 22),
        document_version: 1,
    }]))
    .unwrap();
    assert_eq!(counts[0].references.state, UsageCountState::Unsupported);
    assert_eq!(counts[0].references.count, None);
    assert_eq!(
        counts[0].implementations.state,
        UsageCountState::Unsupported
    );
    assert_eq!(counts[0].implementations.count, None);

    // Definition is still supported by the same server.
    let definition = block_on(
        session.find_definition(
            workspace
                .root
                .join("Project/A.cs")
                .to_string_lossy()
                .into_owned(),
            3,
            34,
        ),
    )
    .unwrap();
    assert_eq!(definition.status, NavigationStatus::Found);
}
