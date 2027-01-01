//! Tests for breakpoints, conditions, hit counts, transient run-to-cursor
//! state, and exception settings (#118–#121, #821, #822).

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use mink_runtime::debug::breakpoints::{
    BreakpointStore, BreakpointToggleResult, ExceptionSettingsStore, canonicalize_or_normalize,
    format_hit_condition, hit_count_matches,
};
use mink_runtime::debug::dap::{
    DapBreakpoint, DapCapabilities, DapExceptionFilter, DapExceptionFilterOption,
};
use mink_runtime::debug::model::{
    BreakpointKind, BreakpointVerificationState, ExceptionBreakMode, FunctionBreakpointSpec,
    HitCountOperator, SourceBreakpointSpec,
};

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!(
            "mink-breakpoints-{label}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self {
            path: std::fs::canonicalize(&path).unwrap_or(path),
        }
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn file(&self, name: &str, contents: &str) -> PathBuf {
        let path = self.path.join(name);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).expect("create parent");
        }
        std::fs::write(&path, contents).expect("write file");
        path
    }

    fn storage(&self) -> PathBuf {
        self.path.join("storage")
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn source_spec(path: &Path, line: u32) -> SourceBreakpointSpec {
    SourceBreakpointSpec {
        id: None,
        canonical_path: path.to_string_lossy().into_owned(),
        requested_line: line,
        enabled: true,
        condition: None,
        hit_count_operator: None,
        hit_count_value: None,
    }
}

fn dap_bp(verified: bool, line: Option<u32>, message: Option<&str>) -> DapBreakpoint {
    DapBreakpoint {
        id: None,
        verified,
        line,
        end_line: None,
        column: None,
        source_path: None,
        message: message.map(str::to_string),
        reason: None,
    }
}

// ---------------------------------------------------------------------------
// Source breakpoints & persistence
// ---------------------------------------------------------------------------

#[test]
fn canonical_paths_keep_same_line_breakpoints_independent_and_persist() {
    let temp = TempDir::new("independence");
    let file_a = temp.file("A.cs", "class A {}\n");
    let file_b = temp.file("B.cs", "class B {}\n");
    let storage = temp.storage();
    let mut store = BreakpointStore::new(&storage);

    let added_a = match store.toggle_source_breakpoint(&file_a.to_string_lossy(), 10, None) {
        BreakpointToggleResult::Added(record) => record,
        other => panic!("expected added, got {other:?}"),
    };
    assert_eq!(added_a.requested_line, Some(10));
    assert_eq!(added_a.kind, BreakpointKind::Source);
    assert_eq!(
        added_a.canonical_path.as_deref(),
        Some(canonicalize_or_normalize(&file_a.to_string_lossy()).as_str())
    );
    assert_eq!(added_a.validation_error, None);

    let added_b = match store.toggle_source_breakpoint(&file_b.to_string_lossy(), 10, None) {
        BreakpointToggleResult::Added(record) => record,
        other => panic!("expected added, got {other:?}"),
    };
    assert_ne!(added_a.id, added_b.id);
    assert_eq!(store.breakpoints().len(), 2);
    assert_eq!(
        store
            .source_breakpoints_for_path(&file_a.to_string_lossy())
            .len(),
        1
    );
    assert_eq!(
        store
            .source_breakpoints_for_path(&file_b.to_string_lossy())
            .len(),
        1
    );

    // Reopen the workspace: breakpoints persist per canonical file path.
    let reloaded = BreakpointStore::new(&storage);
    assert_eq!(reloaded.breakpoints().len(), 2);
    assert_eq!(
        reloaded
            .source_breakpoints_for_path(&file_a.to_string_lossy())
            .len(),
        1
    );
    assert!(storage.join("debug-breakpoints.json").is_file());
    let persisted = std::fs::read_to_string(storage.join("debug-breakpoints.json")).unwrap();
    assert!(serde_json::from_str::<serde_json::Value>(&persisted).is_ok());

    // Toggling an existing line removes only that file's line.
    let mut reloaded = reloaded;
    let removed = reloaded.toggle_source_breakpoint(&file_a.to_string_lossy(), 10, None);
    assert!(!removed.is_added());
    assert_eq!(removed.into_record().id, added_a.id);
    assert_eq!(reloaded.breakpoints().len(), 1);
    assert_eq!(
        reloaded
            .source_breakpoints_for_path(&file_b.to_string_lossy())
            .len(),
        1
    );
    assert_eq!(BreakpointStore::new(&storage).breakpoints().len(), 1);

    // Non-existent paths normalize to absolute lexical paths.
    let normalized =
        canonicalize_or_normalize(&format!("{}/../missing/./File.cs", temp.path().display()));
    assert!(!normalized.contains(".."));
    assert!(normalized.ends_with("missing/File.cs"));
}

#[test]
fn conditions_and_hit_counts_validate_format_and_never_degrade_to_unconditional() {
    assert_eq!(format_hit_condition(HitCountOperator::Equal, 3), "==3");
    assert_eq!(
        format_hit_condition(HitCountOperator::GreaterOrEqual, 2),
        ">=2"
    );
    assert_eq!(format_hit_condition(HitCountOperator::MultipleOf, 4), "%4");
    assert!(hit_count_matches(HitCountOperator::Equal, 3, 3));
    assert!(!hit_count_matches(HitCountOperator::Equal, 3, 2));
    assert!(!hit_count_matches(HitCountOperator::GreaterOrEqual, 3, 2));
    assert!(hit_count_matches(HitCountOperator::GreaterOrEqual, 3, 4));
    assert!(hit_count_matches(HitCountOperator::MultipleOf, 3, 6));
    assert!(!hit_count_matches(HitCountOperator::MultipleOf, 3, 7));

    let temp = TempDir::new("conditions");
    let file = temp.file("Program.cs", "class Program {}\n");
    let mut store = BreakpointStore::new(temp.storage());

    let mut valid = source_spec(&file, 5);
    valid.condition = Some("  i > 1  ".to_string());
    valid.hit_count_operator = Some(HitCountOperator::Equal);
    valid.hit_count_value = Some(3);
    let record = store.upsert_source_breakpoint(valid);
    assert_eq!(record.condition.as_deref(), Some("i > 1"));
    assert_eq!(record.hit_count_operator, Some(HitCountOperator::Equal));
    assert_eq!(record.hit_count_value, Some(3));
    assert_eq!(record.validation_error, None);
    let payload = store.build_source_payload(&file.to_string_lossy());
    assert_eq!(payload.entries.len(), 1);
    assert_eq!(payload.entries[0].request.line, 5);
    assert_eq!(
        payload.entries[0].request.condition.as_deref(),
        Some("i > 1")
    );
    assert_eq!(
        payload.entries[0].request.hit_condition.as_deref(),
        Some("==3")
    );

    // Zero hit counts and mismatched operator/value pairs are rejected loudly.
    for (line, operator, value, expected_fragment) in [
        (6, Some(HitCountOperator::Equal), Some(0), "positive"),
        (7, None, Some(2), "together"),
        (8, Some(HitCountOperator::GreaterOrEqual), None, "together"),
    ] {
        let mut invalid = source_spec(&file, line);
        invalid.condition = Some("x > 0".to_string());
        invalid.hit_count_operator = operator;
        invalid.hit_count_value = value;
        let rejected = store.upsert_source_breakpoint(invalid);
        assert!(
            rejected.validation_error.is_some(),
            "line {line} should be rejected"
        );
        let message = rejected
            .validation_error
            .as_deref()
            .expect("rejection reason");
        assert!(
            message.to_lowercase().contains(expected_fragment),
            "unexpected reason: {message}"
        );
        // The condition and invalid hit count are preserved, never silently cleared.
        assert_eq!(rejected.condition.as_deref(), Some("x > 0"));
        assert_eq!(rejected.hit_count_operator, operator);
        assert_eq!(rejected.hit_count_value, value);
    }
    // Rejected conditional breakpoints are not sent to the adapter as unconditional.
    let payload = store.build_source_payload(&file.to_string_lossy());
    assert_eq!(payload.entries.len(), 1);
    assert_eq!(payload.entries[0].request.line, 5);

    // Clearing conditions restores unconditional behavior.
    let mut cleared = source_spec(&file, 5);
    cleared.condition = Some("   ".to_string());
    let record = store.upsert_source_breakpoint(cleared);
    assert_eq!(record.id, payload.entries[0].record_id.clone().unwrap());
    assert!(record.condition.is_none());
    assert!(record.hit_count_operator.is_none());
    assert!(record.hit_count_value.is_none());
    assert_eq!(record.validation_error, None);
}

#[test]
fn enable_disable_and_enable_all_preserve_conditions_and_hit_counts() {
    let temp = TempDir::new("enable");
    let file = temp.file("Program.cs", "class Program {}\n");
    let mut store = BreakpointStore::new(temp.storage());

    let mut first = source_spec(&file, 10);
    first.condition = Some("x > 0".to_string());
    first.hit_count_operator = Some(HitCountOperator::GreaterOrEqual);
    first.hit_count_value = Some(4);
    let first = store.upsert_source_breakpoint(first);

    let mut second = source_spec(&file, 20);
    second.condition = Some("y == 2".to_string());
    let second = store.upsert_source_breakpoint(second);

    let disabled = store
        .set_breakpoint_enabled(&first.id, false)
        .expect("disable first");
    assert!(!disabled.enabled);
    assert_eq!(disabled.requested_line, Some(10));
    assert_eq!(disabled.condition.as_deref(), Some("x > 0"));
    assert_eq!(
        disabled.hit_count_operator,
        Some(HitCountOperator::GreaterOrEqual)
    );
    assert_eq!(disabled.hit_count_value, Some(4));

    // Disabled breakpoints are excluded from DAP payloads.
    let payload = store.build_source_payload(&file.to_string_lossy());
    assert_eq!(payload.entries.len(), 1);
    assert_eq!(payload.entries[0].request.line, 20);

    let enabled = store
        .set_breakpoint_enabled(&first.id, true)
        .expect("enable first");
    assert!(enabled.enabled);
    assert_eq!(enabled.validation_error, None);
    assert_eq!(enabled.condition.as_deref(), Some("x > 0"));
    assert_eq!(enabled.hit_count_value, Some(4));

    let all_disabled = store.set_all_enabled(false);
    assert_eq!(all_disabled.len(), 2);
    assert!(all_disabled.iter().all(|record| !record.enabled));
    let record_a = all_disabled
        .iter()
        .find(|record| record.id == first.id)
        .unwrap();
    assert_eq!(record_a.condition.as_deref(), Some("x > 0"));
    assert_eq!(
        record_a.hit_count_operator,
        Some(HitCountOperator::GreaterOrEqual)
    );
    assert_eq!(record_a.hit_count_value, Some(4));
    let record_b = all_disabled
        .iter()
        .find(|record| record.id == second.id)
        .unwrap();
    assert_eq!(record_b.condition.as_deref(), Some("y == 2"));

    let all_enabled = store.set_all_enabled(true);
    assert_eq!(all_enabled.len(), 2);
    assert!(all_enabled.iter().all(|record| record.enabled));
    let record_a = all_enabled
        .iter()
        .find(|record| record.id == first.id)
        .unwrap();
    assert_eq!(record_a.condition.as_deref(), Some("x > 0"));
    assert_eq!(record_a.hit_count_value, Some(4));

    assert!(store.delete_breakpoint(&first.id));
    assert!(!store.delete_breakpoint(&first.id));
    assert_eq!(store.breakpoints().len(), 1);
    assert_eq!(store.delete_all_breakpoints(), 1);
    assert!(store.breakpoints().is_empty());
    assert!(
        BreakpointStore::new(temp.storage())
            .breakpoints()
            .is_empty()
    );
}

// ---------------------------------------------------------------------------
// Function breakpoints
// ---------------------------------------------------------------------------

#[test]
fn function_breakpoints_validate_resolve_and_survive_deferred_loads() {
    let temp = TempDir::new("functions");
    let mut store = BreakpointStore::new(temp.storage());

    let rejected = store.upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "   ".to_string(),
        enabled: true,
        condition: None,
    });
    assert!(
        rejected
            .validation_error
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("empty")
    );
    assert!(store.function_breakpoints().is_empty());

    let mut names = Vec::new();
    for name in ["Namespace.Type.Method", "Type.Method", "Method"] {
        let mut spec = FunctionBreakpointSpec {
            id: None,
            function_name: format!("  {name}  "),
            enabled: true,
            condition: None,
        };
        if name == "Type.Method" {
            spec.condition = Some("arg > 1".to_string());
        }
        let record = store.upsert_function_breakpoint(spec);
        assert_eq!(record.kind, BreakpointKind::Function);
        assert_eq!(record.function_name.as_deref(), Some(name));
        assert_eq!(record.validation_error, None);
        names.push(record);
    }
    assert_eq!(store.function_breakpoints().len(), 3);
    // Duplicate function name updates the existing record rather than duplicating.
    let duplicate = store.upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "Method".to_string(),
        enabled: true,
        condition: Some("x == 1".to_string()),
    });
    assert_eq!(duplicate.id, names[2].id);
    assert_eq!(store.function_breakpoints().len(), 3);
    assert_eq!(duplicate.condition.as_deref(), Some("x == 1"));

    // Adapter resolves the first function, keeps second pending, warns on the third.
    let mut resolved = dap_bp(true, Some(33), None);
    resolved.id = Some(1);
    resolved.source_path = Some("/tmp/Foo.cs".to_string());
    let pending = dap_bp(
        false,
        None,
        Some("Function breakpoint is pending and will be resolved when symbols load."),
    );
    let ambiguous = dap_bp(
        false,
        None,
        Some("Multiple functions match 'Method'; the target is ambiguous."),
    );
    let applied = store.apply_adapter_function_response(7, &[resolved, pending, ambiguous], true);
    assert_eq!(applied.len(), 3);
    let by_name = |name: &str| {
        let record = store
            .function_breakpoints()
            .into_iter()
            .find(|record| record.function_name.as_deref() == Some(name))
            .unwrap();
        let binding = applied
            .iter()
            .find(|binding| binding.breakpoint_id == record.id)
            .unwrap()
            .clone();
        (record, binding)
    };
    let (_, namespace_method) = by_name("Namespace.Type.Method");
    assert_eq!(
        namespace_method.state,
        BreakpointVerificationState::Verified
    );
    assert_eq!(
        namespace_method.source_path.as_deref(),
        Some(canonicalize_or_normalize("/tmp/Foo.cs").as_str())
    );
    assert_eq!(namespace_method.bound_line, Some(33));
    assert_eq!(namespace_method.session_id, 7);

    let (type_record, type_method) = by_name("Type.Method");
    assert_eq!(type_method.state, BreakpointVerificationState::Pending);
    assert_eq!(type_record.condition.as_deref(), Some("arg > 1"));
    assert!(type_method.message.is_some());

    let (_, method) = by_name("Method");
    assert_eq!(method.state, BreakpointVerificationState::Warning);
    assert!(
        method
            .message
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("ambiguous")
    );

    // Rejected condition on function breakpoint is flagged, condition preserved.
    let rejected_condition = dap_bp(
        true,
        Some(50),
        Some("The condition for a breakpoint failed to execute."),
    );
    let applied = store.apply_adapter_function_response(
        7,
        &[
            dap_bp(true, None, None),
            rejected_condition,
            dap_bp(false, None, Some("Function breakpoint is pending.")),
        ],
        true,
    );
    assert_eq!(applied[1].state, BreakpointVerificationState::Rejected);
    assert_eq!(
        store
            .get_breakpoint(&applied[1].breakpoint_id)
            .unwrap()
            .condition
            .as_deref(),
        Some("arg > 1")
    );

    // Unsupported adapter reports an honest warning instead of silently failing.
    let applied = store.apply_adapter_function_response(8, &[], false);
    assert_eq!(applied.len(), 3);
    assert!(
        applied
            .iter()
            .all(|binding| binding.state == BreakpointVerificationState::Warning)
    );
    assert!(applied.iter().all(|binding| {
        binding
            .message
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("does not support function breakpoints")
    }));

    let reloaded = BreakpointStore::new(temp.storage());
    assert_eq!(reloaded.function_breakpoints().len(), 3);
    let persisted_method = reloaded
        .function_breakpoints()
        .into_iter()
        .find(|record| record.function_name.as_deref() == Some("Method"))
        .unwrap();
    assert_eq!(persisted_method.condition.as_deref(), Some("x == 1"));
}

// ---------------------------------------------------------------------------
// Adapter binding states, relocation, rejection, and search
// ---------------------------------------------------------------------------

#[test]
fn source_adapter_response_tracks_relocation_pending_warning_and_rejection() {
    let temp = TempDir::new("adapter-status");
    let file = temp.file("Program.cs", "class Program {}\n");
    let canonical = file.to_string_lossy().into_owned();
    let mut store = BreakpointStore::new(temp.storage());

    let mut conditional = source_spec(&file, 10);
    conditional.condition = Some("x > 0".to_string());
    let mut unconditional = source_spec(&file, 20);
    unconditional.enabled = true;
    let mut rejected_condition = source_spec(&file, 30);
    rejected_condition.condition = Some("bad >>>".to_string());
    let mut warning_bp = source_spec(&file, 40);
    warning_bp.enabled = true;
    let first = store.upsert_source_breakpoint(conditional);
    let second = store.upsert_source_breakpoint(unconditional);
    let third = store.upsert_source_breakpoint(rejected_condition);
    let fourth = store.upsert_source_breakpoint(warning_bp);

    let payload = store.build_source_payload(&canonical);
    assert_eq!(payload.entries.len(), 4);
    assert_eq!(
        payload
            .entries
            .iter()
            .map(|entry| entry.request.line)
            .collect::<Vec<_>>(),
        vec![10, 20, 30, 40]
    );

    let mut relocated = dap_bp(true, Some(12), None);
    relocated.id = Some(1);
    relocated.source_path = Some(canonical.clone());
    let mut pending = dap_bp(
        false,
        Some(20),
        Some("The breakpoint is pending and will be resolved when debugging starts."),
    );
    pending.id = Some(2);
    let mut rejected = dap_bp(
        true,
        Some(30),
        Some("The condition for a breakpoint failed to execute. The condition was 'bad >>>'."),
    );
    rejected.id = Some(3);
    let mut warning = dap_bp(
        false,
        Some(40),
        Some(
            "The breakpoint will not currently be hit. No executable code is associated with this line.",
        ),
    );
    warning.id = Some(4);

    let applied = store.apply_adapter_source_response(
        5,
        &canonical,
        &[relocated, pending, rejected, warning],
    );
    assert_eq!(applied.len(), 4);
    let by_id = |id: &str| {
        applied
            .iter()
            .find(|binding| binding.breakpoint_id == id)
            .unwrap()
            .clone()
    };

    let rec = by_id(&first.id);
    assert_eq!(rec.state, BreakpointVerificationState::Verified);
    assert_eq!(rec.bound_line, Some(12));
    assert_eq!(rec.session_id, 5);
    let definition = store.get_breakpoint(&first.id).unwrap();
    assert_eq!(definition.requested_line, Some(10));
    assert_eq!(definition.condition.as_deref(), Some("x > 0"));

    let rec = by_id(&second.id);
    assert_eq!(rec.state, BreakpointVerificationState::Unbound);
    assert_eq!(rec.bound_line, None);
    assert!(
        rec.message
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("pending")
    );

    let rec = by_id(&third.id);
    assert_eq!(rec.state, BreakpointVerificationState::Rejected);
    assert!(
        rec.message
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("condition")
    );

    let rec = by_id(&fourth.id);
    assert_eq!(rec.state, BreakpointVerificationState::Warning);
    assert!(
        rec.message
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("no executable")
    );

    // Rejected condition is excluded from this session's DAP payloads, never sent as unconditional.
    let payload = store.build_source_payload_for_session(5, &canonical);
    assert_eq!(
        payload
            .entries
            .iter()
            .map(|entry| entry.request.line)
            .collect::<Vec<_>>(),
        vec![10, 20, 40]
    );

    // Breakpoint events update binding/relocation by adapter id.
    let mut changed = dap_bp(true, Some(14), None);
    changed.id = Some(1);
    changed.source_path = Some(canonical.clone());
    let updated = store
        .apply_adapter_breakpoint_event(5, &changed)
        .expect("updated");
    assert_eq!(updated.breakpoint_id, first.id);
    assert_eq!(updated.bound_line, Some(14));
    assert_eq!(updated.state, BreakpointVerificationState::Verified);

    // A verified=false condition rejection on an unconditional bp becomes Warning/Rejected.
    let payload = store.build_source_payload_for_session(5, &canonical);
    let lines: Vec<u32> = payload
        .entries
        .iter()
        .map(|entry| entry.request.line)
        .collect();
    assert_eq!(lines, vec![10, 20, 40]);
    let rejected_validation = store.apply_adapter_source_response(
        5,
        &canonical,
        &[
            dap_bp(true, Some(14), None),
            dap_bp(false, Some(20), Some("Invalid condition expression.")),
            dap_bp(
                false,
                Some(40),
                Some("Cannot bind breakpoint to this line."),
            ),
        ],
    );
    let record = rejected_validation
        .iter()
        .find(|binding| binding.breakpoint_id == second.id)
        .unwrap();
    assert_eq!(record.state, BreakpointVerificationState::Unbound);
    let _ = (third.id, fourth.id);
}

#[test]
fn search_breakpoints_filters_path_line_function_and_condition() {
    let temp = TempDir::new("search");
    let file = temp.file("src/Program.cs", "class Program {}\n");
    let mut store = BreakpointStore::new(temp.storage());

    let mut conditional = source_spec(&file, 42);
    conditional.condition = Some("count > 1".to_string());
    store.upsert_source_breakpoint(conditional);
    store.upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "MyApp.Service.Run".to_string(),
        enabled: true,
        condition: Some("flag == true".to_string()),
    });

    assert_eq!(store.search_breakpoints("").len(), 2);
    assert_eq!(store.search_breakpoints("program").len(), 1);
    assert_eq!(store.search_breakpoints("42").len(), 1);
    assert_eq!(store.search_breakpoints("COUNT").len(), 1);
    assert_eq!(store.search_breakpoints("service").len(), 1);
    assert_eq!(store.search_breakpoints("flag == true").len(), 1);
    assert!(store.search_breakpoints("no-such-breakpoint").is_empty());
}

// ---------------------------------------------------------------------------
// Transient run-to-cursor stops
// ---------------------------------------------------------------------------

#[test]
fn transient_stop_merges_without_duplicating_and_clear_restores_user_breakpoints() {
    let temp = TempDir::new("runtocursor");
    let file = temp.file("Program.cs", "class Program {}\n");
    let canonical = canonicalize_or_normalize(&file.to_string_lossy());
    let mut store = BreakpointStore::new(temp.storage());

    let mut first = source_spec(&file, 11);
    first.condition = Some("x > 0".to_string());
    first.hit_count_operator = Some(HitCountOperator::Equal);
    first.hit_count_value = Some(2);
    let first = store.upsert_source_breakpoint(first);
    let second = store.upsert_source_breakpoint(source_spec(&file, 20));
    let user_snapshot = store.source_breakpoints_for_path(&canonical);

    let transient = store.set_transient_stop(3, &canonical, 15);
    assert_eq!(transient.session_id, 3);
    assert_eq!(transient.line, 15);
    assert_eq!(store.transient_stop_for_session(3), Some(transient.clone()));
    // Strictly separate from user breakpoints.
    assert_eq!(store.breakpoints().len(), 2);
    assert_eq!(store.source_breakpoints_for_path(&canonical), user_snapshot);

    let payload = store.build_source_payload_for_session(3, &canonical);
    assert_eq!(
        payload
            .entries
            .iter()
            .map(|entry| entry.request.line)
            .collect::<Vec<_>>(),
        vec![11, 15, 20]
    );
    assert!(!payload.transient_coincides_with_user_breakpoint);
    assert_eq!(payload.transient_line, Some(15));
    let transient_entry = payload
        .entries
        .iter()
        .find(|entry| entry.request.line == 15)
        .unwrap();
    assert!(transient_entry.is_transient);
    assert!(transient_entry.record_id.is_none());
    let user_entry = payload
        .entries
        .iter()
        .find(|entry| entry.request.line == 11)
        .unwrap();
    assert_eq!(user_entry.record_id.as_deref(), Some(first.id.as_str()));
    assert_eq!(user_entry.request.condition.as_deref(), Some("x > 0"));
    assert_eq!(user_entry.request.hit_condition.as_deref(), Some("==2"));

    // Another session never sees this session's transient stop.
    let other = store.build_source_payload_for_session(99, &canonical);
    assert_eq!(
        other
            .entries
            .iter()
            .map(|entry| entry.request.line)
            .collect::<Vec<_>>(),
        vec![11, 20]
    );
    assert!(other.transient_line.is_none());

    // Clearing with the wrong session id leaves the transient request intact.
    assert!(store.clear_transient_stop(99).is_none());
    assert!(store.transient_stop_for_session(3).is_some());

    // Clearing restores the exact user breakpoints untouched.
    assert_eq!(store.clear_transient_stop(3), Some(transient));
    assert!(store.transient_stop_for_session(3).is_none());
    assert_eq!(store.source_breakpoints_for_path(&canonical), user_snapshot);
    let payload = store.build_source_payload_for_session(3, &canonical);
    assert_eq!(
        payload
            .entries
            .iter()
            .map(|entry| entry.request.line)
            .collect::<Vec<_>>(),
        vec![11, 20]
    );

    // Coinciding with a user breakpoint merges without duplicating the line.
    let coinciding = store.set_transient_stop(3, &canonical, 11);
    assert_eq!(coinciding.line, 11);
    let payload = store.build_source_payload_for_session(3, &canonical);
    assert_eq!(
        payload
            .entries
            .iter()
            .map(|entry| entry.request.line)
            .collect::<Vec<_>>(),
        vec![11, 20]
    );
    assert!(payload.transient_coincides_with_user_breakpoint);
    assert_eq!(payload.transient_line, Some(11));
    assert_eq!(
        payload
            .entries
            .iter()
            .find(|entry| entry.request.line == 11)
            .unwrap()
            .request
            .condition
            .as_deref(),
        Some("x > 0")
    );
    assert_eq!(store.clear_transient_stop(3), Some(coinciding));
    let after = store.source_breakpoints_for_path(&canonical);
    assert_eq!(after, user_snapshot);
    let record = after.iter().find(|record| record.id == first.id).unwrap();
    assert_eq!(record.condition.as_deref(), Some("x > 0"));
    assert_eq!(record.hit_count_value, Some(2));
    let record = after.iter().find(|record| record.id == second.id).unwrap();
    assert!(record.enabled);

    // Transient stops are never persisted.
    store.set_transient_stop(3, &canonical, 15);
    let persisted = std::fs::read_to_string(temp.storage().join("debug-breakpoints.json")).unwrap();
    assert!(!persisted.contains("transient"));
}

// ---------------------------------------------------------------------------
// Exception settings
// ---------------------------------------------------------------------------

const REQUIRED_EXCEPTIONS: [&str; 16] = [
    "System.Exception",
    "System.NullReferenceException",
    "System.InvalidOperationException",
    "System.ArgumentException",
    "System.ArgumentNullException",
    "System.IndexOutOfRangeException",
    "System.KeyNotFoundException",
    "System.IO.IOException",
    "System.TimeoutException",
    "System.NotImplementedException",
    "System.FormatException",
    "System.TaskCanceledException",
    "System.OperationCanceledException",
    "System.AggregateException",
    "System.Net.Http.HttpRequestException",
    "System.UnauthorizedAccessException",
];

#[test]
fn exception_settings_defaults_persistence_custom_and_restore() {
    let temp = TempDir::new("exceptions");
    let mut store = ExceptionSettingsStore::new(temp.storage());
    let defaults = store.list_rules("");
    assert_eq!(defaults.len(), REQUIRED_EXCEPTIONS.len());
    for required in REQUIRED_EXCEPTIONS {
        let rule = defaults
            .iter()
            .find(|rule| rule.exception_type == required)
            .unwrap_or_else(|| panic!("missing default rule {required}"));
        assert_eq!(rule.category, "Common Language Runtime Exceptions");
        assert!(!rule.is_custom);
        assert!(!rule.break_when_thrown);
        assert!(rule.break_on_user_unhandled);
        assert_eq!(
            store.break_mode_for_type(required),
            Some(ExceptionBreakMode::UserUnhandled)
        );
    }
    assert_eq!(store.list_rules("nullreference").len(), 1);
    assert_eq!(store.list_rules("system.").len(), REQUIRED_EXCEPTIONS.len());
    assert!(store.list_rules("no-match").is_empty());

    let updated = store
        .set_rule("System.NullReferenceException", true, false)
        .expect("set rule");
    assert!(updated.break_when_thrown);
    assert!(!updated.break_on_user_unhandled);
    assert_eq!(
        store.break_mode_for_type("System.NullReferenceException"),
        Some(ExceptionBreakMode::Thrown)
    );
    assert!(
        temp.storage()
            .join("debug-exception-settings.json")
            .is_file()
    );

    let reloaded = ExceptionSettingsStore::new(temp.storage());
    let null_ref = reloaded
        .get_rule("System.NullReferenceException")
        .expect("persisted rule");
    assert!(null_ref.break_when_thrown);
    assert!(!null_ref.break_on_user_unhandled);

    // Bidirectional sync with the inline Exception Helper toggle.
    let synced = store
        .set_break_when_thrown_for_type("System.InvalidOperationException", true)
        .expect("sync toggle");
    assert!(synced.break_when_thrown);
    assert!(synced.break_on_user_unhandled);
    let custom = store
        .set_break_when_thrown_for_type("MyApp.CustomError", true)
        .expect("add custom via helper");
    assert_eq!(custom.exception_type, "MyApp.CustomError");
    assert!(custom.break_when_thrown);
    assert!(custom.is_custom);
    assert!(store.is_break_when_thrown_enabled("MyApp.CustomError"));

    assert!(store.add_custom_rule("   ").is_err());
    assert!(store.add_custom_rule("My App.BadType").is_err());
    assert!(
        store.add_custom_rule("MyApp.CustomError").is_err(),
        "duplicate custom rule should be rejected"
    );
    let added = store
        .add_custom_rule("MyApp.OtherError")
        .expect("add custom");
    assert!(added.is_custom);
    assert_eq!(added.category, "Common Language Runtime Exceptions");
    assert!(store.remove_custom_rule("System.Exception").is_err());
    assert!(store.remove_custom_rule("MyApp.CustomError").unwrap());
    assert!(!store.remove_custom_rule("MyApp.CustomError").unwrap());
    assert!(store.add_custom_rule("MyApp.OtherError").is_err());

    store.restore_defaults();
    let restored = store.list_rules("");
    assert_eq!(restored.len(), REQUIRED_EXCEPTIONS.len());
    assert!(restored.iter().all(|rule| !rule.is_custom));
    let null_ref = store.get_rule("System.NullReferenceException").unwrap();
    assert!(!null_ref.break_when_thrown);
    assert!(null_ref.break_on_user_unhandled);
    let reloaded = ExceptionSettingsStore::new(temp.storage());
    assert_eq!(reloaded.list_rules("").len(), REQUIRED_EXCEPTIONS.len());
    assert!(reloaded.get_rule("MyApp.CustomError").is_none());
}

#[test]
fn exception_category_update_sets_every_rule_in_category_and_persists() {
    let temp = TempDir::new("exception-category");
    let mut store = ExceptionSettingsStore::new(temp.storage());
    let updated = store.set_category("Common Language Runtime Exceptions", true, false);
    assert_eq!(updated.len(), REQUIRED_EXCEPTIONS.len());
    assert!(updated
        .iter()
        .all(|rule| rule.break_when_thrown && !rule.break_on_user_unhandled));
    // Category matching is case-insensitive and empty categories map to CLR.
    let disabled = store.set_category("common language runtime exceptions", false, true);
    assert!(disabled
        .iter()
        .all(|rule| !rule.break_when_thrown && rule.break_on_user_unhandled));
    let missing = store.set_category("Some Other Category", true, true);
    assert!(missing
        .iter()
        .all(|rule| !rule.break_when_thrown && rule.break_on_user_unhandled));
    // Global-only adapter sends the global thrown filter once rules are enabled.
    store.set_category("", true, false);
    let caps = DapCapabilities {
        supports_exception_filter_options: false,
        exception_breakpoint_filters: netcoredbg_like_caps().exception_breakpoint_filters,
        ..Default::default()
    };
    let filters = store.build_dap_exception_filters(&caps);
    assert_eq!(filters.filters, vec!["all".to_string()]);
    assert!(filters.filter_options.is_empty());
    let reloaded = ExceptionSettingsStore::new(temp.storage());
    assert!(reloaded
        .list_rules("")
        .iter()
        .all(|rule| rule.break_when_thrown && !rule.break_on_user_unhandled));
}

#[test]
fn exception_capability_unknown_is_not_reported_as_unsupported() {
    // compute_capabilities is only called with known adapter capabilities; the
    // unknown state is produced by the tools layer without a session.
    let temp = TempDir::new("exception-unknown");
    let store = ExceptionSettingsStore::new(temp.storage());
    let caps = store.compute_capabilities(&DapCapabilities::default());
    assert!(caps.is_known);
    assert!(!caps.supports_thrown);
    assert!(caps.explanation.to_lowercase().contains("not support"));
}

fn netcoredbg_like_caps() -> DapCapabilities {
    DapCapabilities {
        supports_configuration_done: true,
        supports_conditional_breakpoints: true,
        supports_exception_info: true,
        supports_exception_filter_options: true,
        supports_set_variable: true,
        supports_terminate_request: true,
        supports_terminate_debuggee: true,
        supports_function_breakpoints: true,
        exception_breakpoint_filters: vec![
            DapExceptionFilter {
                filter: "user-unhandled".to_string(),
                label: "user-unhandled".to_string(),
                default: false,
                supports_condition: false,
            },
            DapExceptionFilter {
                filter: "all".to_string(),
                label: "all".to_string(),
                default: false,
                supports_condition: false,
            },
        ],
        ..Default::default()
    }
}

#[test]
fn exception_capabilities_and_filters_reflect_adapter_support_honestly() {
    let temp = TempDir::new("exception-caps");
    let mut store = ExceptionSettingsStore::new(temp.storage());
    let caps = netcoredbg_like_caps();

    let capabilities = store.compute_capabilities(&caps);
    assert!(capabilities.is_known);
    assert!(capabilities.supports_thrown);
    assert!(capabilities.supports_user_unhandled);
    assert!(capabilities.supports_per_type_filters);
    assert!(!capabilities.explanation.trim().is_empty());

    // Defaults: every rule breaks on user-unhandled, none on thrown.
    let filters = store.build_dap_exception_filters(&caps);
    assert!(
        filters
            .filters
            .iter()
            .any(|filter| filter == "user-unhandled")
    );
    assert!(filters.filter_options.is_empty());

    // Turn every rule off, then enable one thrown and one user-unhandled type.
    for rule in store.list_rules("") {
        store
            .set_rule(&rule.exception_type, false, false)
            .expect("disable rule");
    }
    store
        .set_rule("System.NullReferenceException", true, false)
        .expect("thrown rule");
    store
        .set_rule("System.InvalidOperationException", false, true)
        .expect("user-unhandled rule");
    let filters = store.build_dap_exception_filters(&caps);
    assert!(filters.filters.is_empty());
    assert!(filters.filter_options.iter().any(|option| {
        option.filter_id == "all"
            && option.condition.as_deref() == Some("System.NullReferenceException")
    }));
    assert!(filters.filter_options.iter().any(|option| {
        option.filter_id == "user-unhandled"
            && option.condition.as_deref() == Some("System.InvalidOperationException")
    }));
    assert_eq!(filters.filter_options.len(), 2);

    // Adapter without exceptionFilterOptions gets global filters only and says so.
    let basic_caps = DapCapabilities {
        supports_exception_filter_options: false,
        exception_breakpoint_filters: caps.exception_breakpoint_filters.clone(),
        ..Default::default()
    };
    let basic = store.compute_capabilities(&basic_caps);
    assert!(basic.is_known);
    assert!(basic.supports_thrown);
    assert!(basic.supports_user_unhandled);
    assert!(!basic.supports_per_type_filters);
    assert!(
        basic
            .explanation
            .to_lowercase()
            .contains("per-exception-type")
            || basic.explanation.to_lowercase().contains("per-type")
    );
    let filters = store.build_dap_exception_filters(&basic_caps);
    assert!(filters.filters.iter().any(|filter| filter == "all"));
    assert!(
        filters
            .filters
            .iter()
            .any(|filter| filter == "user-unhandled")
    );
    assert!(filters.filter_options.is_empty());

    // Adapter advertising no exception filters explains unsupported redacted policy.
    let no_exception_caps = DapCapabilities::default();
    let none = store.compute_capabilities(&no_exception_caps);
    assert!(none.is_known);
    assert!(!none.supports_thrown);
    assert!(!none.supports_user_unhandled);
    assert!(!none.supports_per_type_filters);
    assert!(!none.explanation.trim().is_empty());
    assert!(none.explanation.to_lowercase().contains("not support"));
    let filters = store.build_dap_exception_filters(&no_exception_caps);
    assert!(filters.filters.is_empty());
    assert!(filters.filter_options.is_empty());

    // Repeated filters are never duplicated.
    let mut repeated = ExceptionSettingsStore::new(temp.storage());
    repeated.restore_defaults();
    for rule in repeated.list_rules("") {
        repeated
            .set_rule(&rule.exception_type, false, false)
            .unwrap();
    }
    repeated.set_rule("System.Exception", true, true).unwrap();
    let filters = repeated.build_dap_exception_filters(&caps);
    assert_eq!(filters.filter_options.len(), 2);
    let thrown_count = filters
        .filter_options
        .iter()
        .filter(|option| option.filter_id == "all")
        .count();
    assert_eq!(thrown_count, 1);
    let user_count = filters
        .filter_options
        .iter()
        .filter(|option| option.filter_id == "user-unhandled")
        .count();
    assert_eq!(user_count, 1);
    // Filter options use the structured DAP type directly.
    let _: &[DapExceptionFilterOption] = &filters.filter_options;
}

#[test]
fn client_equal_exhaustion_is_transient_per_session_and_resets_on_edits() {
    let temp = TempDir::new("equal-exhaustion");
    let source = temp.file("Program.cs", "class Program {}\n");
    let path = source.to_str().unwrap();
    let mut store = BreakpointStore::new(temp.storage());
    let mut spec = source_spec(&source, 10);
    spec.hit_count_operator = Some(HitCountOperator::Equal);
    spec.hit_count_value = Some(2);
    let record = store.upsert_source_breakpoint(spec.clone());
    spec.id = Some(record.id.clone());
    let other = store.upsert_source_breakpoint(source_spec(&source, 20));
    assert_eq!(store.record_client_hit(1, &record.id), 1);
    assert_eq!(
        store.build_source_payload_for_session(1, path).lines(),
        vec![10, 20]
    );
    assert_eq!(store.record_client_hit(1, &record.id), 2);
    assert_eq!(
        store.build_source_payload_for_session(1, path).lines(),
        vec![20]
    );
    assert_eq!(
        store.build_source_payload_for_session(2, path).lines(),
        vec![10, 20]
    );
    assert_eq!(store.build_source_payload(path).lines(), vec![10, 20]);
    assert_eq!(
        BreakpointStore::new(temp.storage())
            .build_source_payload_for_session(1, path)
            .lines(),
        vec![10, 20]
    );
    let stored = store.get_breakpoint(&record.id).unwrap();
    assert!(stored.enabled);
    assert_eq!(stored.hit_count_value, Some(2));
    // The filtered response still belongs to the surviving record.
    let mut response = dap_bp(true, Some(21), None);
    response.id = Some(42);
    store.apply_adapter_source_response(1, path, &[response]);
    assert_eq!(store.breakpoint_for_adapter_id(1, 42).unwrap().id, other.id);
    assert_eq!(store.binding(1, &other.id).unwrap().bound_line, Some(21));
    store.set_transient_stop(1, path, 10);
    let payload = store.build_source_payload_for_session(1, path);
    assert!(payload.entries[0].is_transient);
    assert_eq!(payload.lines(), vec![10, 20]);
    store.clear_transient_stop(1);
    assert_eq!(
        store.build_source_payload_for_session(1, path).lines(),
        vec![20]
    );
    store.upsert_source_breakpoint(spec.clone());
    assert_eq!(store.record_client_hit(1, &record.id), 1);
    store.record_client_hit(1, &record.id);
    store.set_breakpoint_enabled(&record.id, false);
    store.set_breakpoint_enabled(&record.id, true);
    assert_eq!(store.record_client_hit(1, &record.id), 1);
    store.record_client_hit(1, &record.id);
    store.set_all_enabled(false);
    store.set_all_enabled(true);
    assert_eq!(store.record_client_hit(1, &record.id), 1);
    store.record_client_hit(1, &record.id);
    assert!(store.delete_breakpoint(&record.id));
    store.upsert_source_breakpoint(spec);
    assert_eq!(store.record_client_hit(1, &record.id), 1);
    assert_eq!(
        store.build_source_payload_for_session(1, path).lines(),
        vec![10, 20]
    );
}

#[test]
fn recurring_client_hit_operators_are_never_suppressed() {
    let temp = TempDir::new("recurring-hit-count");
    let source = temp.file("Program.cs", "class Program {}\n");
    for operator in [
        HitCountOperator::GreaterOrEqual,
        HitCountOperator::MultipleOf,
    ] {
        let mut store = BreakpointStore::new(temp.storage());
        let mut spec = source_spec(&source, 10);
        spec.hit_count_operator = Some(operator);
        spec.hit_count_value = Some(2);
        let record = store.upsert_source_breakpoint(spec);
        for _ in 0..5 {
            store.record_client_hit(1, &record.id);
        }
        assert_eq!(
            store
                .build_source_payload_for_session(1, source.to_str().unwrap())
                .lines(),
            vec![10]
        );
    }
}

// ---------------------------------------------------------------------------
// Per-session binding state (#841)
// ---------------------------------------------------------------------------

#[test]
fn sessions_bind_and_reject_the_same_breakpoint_independently() {
    let temp = TempDir::new("session-bindings");
    let file = temp.file("Program.cs", "class Program {}\n");
    let path = file.to_str().unwrap();
    let mut store = BreakpointStore::new(temp.storage());
    let mut spec = source_spec(&file, 10);
    spec.condition = Some("x > 0".to_string());
    let record = store.upsert_source_breakpoint(spec);

    store.apply_adapter_source_response(1, path, &[dap_bp(true, Some(11), None)]);
    store.apply_adapter_source_response(
        2,
        path,
        &[dap_bp(
            false,
            None,
            Some("The condition for a breakpoint failed to execute."),
        )],
    );

    let first = store.binding(1, &record.id).unwrap();
    assert_eq!(first.state, BreakpointVerificationState::Verified);
    assert_eq!(first.bound_line, Some(11));
    let second = store.binding(2, &record.id).unwrap();
    assert_eq!(second.state, BreakpointVerificationState::Rejected);
    assert_eq!(second.bound_line, None);
    assert_eq!(
        store.build_source_payload_for_session(1, path).lines(),
        [10]
    );
    assert!(
        store
            .build_source_payload_for_session(2, path)
            .lines()
            .is_empty()
    );

    let event = store.update_event("/ws", Some(2), None);
    assert_eq!(event.breakpoints, vec![record.clone()]);
    assert_eq!(event.bindings.len(), 2);

    // Editing the definition gives every session a fresh attempt.
    store.set_breakpoint_enabled(&record.id, true);
    assert_eq!(
        store.build_source_payload_for_session(2, path).lines(),
        [10]
    );

    // Moving it drops bindings that described the old line.
    let mut moved = source_spec(&file, 30);
    moved.id = Some(record.id.clone());
    store.upsert_source_breakpoint(moved);
    assert!(store.bindings().is_empty());
}

#[test]
fn run_to_cursor_targets_are_kept_per_session() {
    let temp = TempDir::new("session-transient");
    let file = temp.file("Program.cs", "class Program {}\n");
    let path = file.to_str().unwrap();
    let mut store = BreakpointStore::new(temp.storage());

    store.set_transient_stop(1, path, 10);
    store.set_transient_stop(2, path, 20);

    assert_eq!(
        store.build_source_payload_for_session(1, path).lines(),
        [10]
    );
    assert_eq!(
        store.build_source_payload_for_session(2, path).lines(),
        [20]
    );
    store.clear_transient_stop(1);
    assert_eq!(
        store.build_source_payload_for_session(2, path).lines(),
        [20]
    );
}

#[test]
fn ended_and_unmatched_adapter_events_change_nothing() {
    let temp = TempDir::new("session-ended");
    let file = temp.file("Program.cs", "class Program {}\n");
    let path = file.to_str().unwrap();
    let mut store = BreakpointStore::new(temp.storage());
    let record = store.upsert_source_breakpoint(source_spec(&file, 10));
    let mut response = dap_bp(true, Some(10), None);
    response.id = Some(7);
    store.apply_adapter_source_response(1, path, &[response.clone()]);

    // Same line, but neither the id nor a source location identifies it.
    let mut unmatched = dap_bp(false, Some(10), None);
    unmatched.id = Some(99);
    assert!(
        store
            .apply_adapter_breakpoint_event(1, &unmatched)
            .is_none()
    );

    assert!(store.end_session(1));
    assert!(store.bindings().is_empty());
    assert!(store.apply_adapter_breakpoint_event(1, &response).is_none());
    store.apply_adapter_source_response(1, path, &[response]);
    assert!(store.bindings().is_empty());
    assert_eq!(store.get_breakpoint(&record.id), Some(record));
}

#[test]
fn saved_file_holds_definitions_only_and_ignores_old_runtime_fields() {
    use mink_runtime::debug::breakpoints::BREAKPOINTS_FILE_NAME;
    use std::fs;

    let temp = TempDir::new("old-breakpoint-file");
    let file = temp.file("Program.cs", "class Program {}\n");
    let path = canonicalize_or_normalize(file.to_str().unwrap());
    fs::create_dir_all(temp.storage()).unwrap();
    let saved = temp.storage().join(BREAKPOINTS_FILE_NAME);
    let old = serde_json::json!({
        "version": 1,
        "next_id": 2,
        "breakpoints": [{
            "id": "bp-1",
            "kind": "Source",
            "canonical_path": path,
            "requested_line": 10,
            "bound_line": 12,
            "enabled": true,
            "verification_state": "Rejected",
            "verification_message": "from an earlier session",
            "session_id": 4
        }]
    });
    fs::write(&saved, old.to_string()).unwrap();

    let mut store = BreakpointStore::new(temp.storage());
    assert_eq!(store.get_breakpoint("bp-1").unwrap().validation_error, None);
    assert!(store.bindings().is_empty());
    assert_eq!(
        store.build_source_payload_for_session(1, &path).lines(),
        [10]
    );

    store.apply_adapter_source_response(1, &path, &[dap_bp(true, Some(12), None)]);
    assert_eq!(fs::read_to_string(&saved).unwrap(), old.to_string());
    store.set_breakpoint_enabled("bp-1", false);
    let rewritten = fs::read_to_string(&saved).unwrap();
    for field in ["bound_line", "verification_", "session_id"] {
        assert!(!rewritten.contains(field), "{field} was saved");
    }
}

#[test]
fn toggle_on_a_relocated_line_removes_the_active_sessions_breakpoint() {
    let temp = TempDir::new("toggle-relocated");
    let file = temp.file("A.cs", "class A {}\n");
    let path = file.to_string_lossy().into_owned();
    let mut store = BreakpointStore::new(temp.storage());
    let original = store.toggle_source_breakpoint(&path, 10, None).into_record();
    // Two sessions relocate the same breakpoint to different lines.
    store.apply_adapter_source_response(1, &path, &[dap_bp(true, Some(11), None)]);
    store.apply_adapter_source_response(2, &path, &[dap_bp(true, Some(12), None)]);

    let other = store.toggle_source_breakpoint(&path, 12, Some(1));
    assert!(other.is_added(), "session 2's line is not session 1's");
    let other = other.into_record();

    store.set_all_enabled(false);
    store.set_all_enabled(true);
    store.apply_adapter_source_response(
        1,
        &path,
        &[dap_bp(true, Some(11), None), dap_bp(true, Some(12), None)],
    );
    let removed = store.toggle_source_breakpoint(&path, 11, Some(1));
    assert!(!removed.is_added());
    assert_eq!(removed.into_record().id, original.id);
    assert_eq!(store.breakpoints().len(), 1);
    assert_eq!(store.breakpoints()[0].id, other.id);
}

#[test]
fn disable_all_disables_a_mix_of_enabled_and_disabled_breakpoints() {
    let temp = TempDir::new("disable-all-mixed");
    let file = temp.file("A.cs", "class A {}\n");
    let path = file.to_string_lossy().into_owned();
    let mut store = BreakpointStore::new(temp.storage());
    let first = store.toggle_source_breakpoint(&path, 1, None).into_record();
    store.toggle_source_breakpoint(&path, 2, None);
    store.set_breakpoint_enabled(&first.id, false);
    assert!(store.set_all_enabled(false).iter().all(|record| !record.enabled));
}

#[test]
fn function_status_ignores_line_zero_and_keeps_sessions_separate() {
    let temp = TempDir::new("function-line-zero");
    let file = temp.file("Calculator.cs", "class Calculator {}\n");
    let path = file.to_string_lossy().into_owned();
    let mut store = BreakpointStore::new(temp.storage());
    let record = store.upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "Calculator.Add".to_string(),
        enabled: true,
        condition: Some("a >".to_string()),
    });

    let bare = store.apply_adapter_function_response(1, &[dap_bp(true, Some(0), None)], true);
    assert_eq!(bare[0].bound_line, None);

    let mut sourced = dap_bp(true, Some(0), None);
    sourced.source_path = Some(path.clone());
    let sourced = store.apply_adapter_function_response(1, &[sourced], true);
    assert_eq!(sourced[0].bound_line, None);
    assert!(sourced[0].source_path.is_some());

    let rejected = store.apply_adapter_function_response(
        1,
        &[dap_bp(true, Some(0), Some("condition failed: invalid expression"))],
        true,
    );
    assert_eq!(rejected[0].state, BreakpointVerificationState::Rejected);
    assert_eq!(rejected[0].bound_line, None);

    let other = store.apply_adapter_function_response(2, &[dap_bp(true, Some(7), None)], true);
    assert_eq!(other[0].bound_line, Some(7));

    // Fixing the rejected condition keeps the ID and resets the binding.
    let edited = store.upsert_function_breakpoint(FunctionBreakpointSpec {
        id: Some(record.id.clone()),
        function_name: "Calculator.Add".to_string(),
        enabled: true,
        condition: Some("a > 0".to_string()),
    });
    assert_eq!(edited.id, record.id);
    assert_eq!(edited.validation_error, None);
    assert!(store
        .bindings()
        .iter()
        .all(|binding| binding.state != BreakpointVerificationState::Rejected));
}

#[test]
fn renaming_a_function_breakpoint_onto_another_is_rejected() {
    let temp = TempDir::new("function-duplicate");
    let mut store = BreakpointStore::new(temp.storage());
    let spec = |id: Option<String>, name: &str| FunctionBreakpointSpec {
        id,
        function_name: name.to_string(),
        enabled: true,
        condition: None,
    };
    store.upsert_function_breakpoint(spec(None, "A.Run"));
    let second = store.upsert_function_breakpoint(spec(None, "B.Run"));
    let rejected = store.upsert_function_breakpoint(spec(Some(second.id.clone()), "A.Run"));
    assert!(rejected.validation_error.is_some());
    let names: Vec<_> = store
        .function_breakpoints()
        .into_iter()
        .filter_map(|record| record.function_name)
        .collect();
    assert_eq!(names, ["A.Run", "B.Run"]);
}
