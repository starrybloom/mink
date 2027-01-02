use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, mpsc};
use std::time::Duration;

use mink_runtime::debug::inspection::*;
use mink_runtime::debug::model::*;

// ---------------------------------------------------------------------------
// Test support
// ---------------------------------------------------------------------------

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let dir = std::env::temp_dir().join(format!(
        "mink-debug-inspection-{label}-{}-{}-{nanos}",
        std::process::id(),
        TEMP_COUNTER.fetch_add(1, Ordering::Relaxed)
    ));
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn write_file(dir: &Path, name: &str, content: &str) -> String {
    let path = dir.join(name);
    fs::write(&path, content).unwrap();
    path.to_string_lossy().into_owned()
}

#[derive(Clone)]
struct MockDapInspector {
    generation: Arc<AtomicU64>,
    paused: Arc<AtomicBool>,
    supports_set_variable: Arc<AtomicBool>,
    threads: Arc<Mutex<Vec<RawDapThread>>>,
    stack_traces: Arc<Mutex<HashMap<i64, Result<Vec<RawDapStackFrame>, String>>>>,
    scopes: Arc<Mutex<HashMap<i64, Result<Vec<RawDapScope>, String>>>>,
    variables: Arc<Mutex<HashMap<u64, Result<Vec<RawDapVariable>, String>>>>,
    evaluate_results: Arc<Mutex<HashMap<String, Result<RawDapEvaluateResult, String>>>>,
    exception_info: Arc<Mutex<Result<Option<RawDapExceptionInfo>, String>>>,
    set_variable_results: Arc<Mutex<HashMap<(u64, String), Result<RawDapSetVariableResult, String>>>>,
    evaluate_calls: Arc<Mutex<Vec<(String, Option<i64>, String)>>>,
    stack_trace_calls: Arc<Mutex<Vec<(i64, u32, u32)>>>,
    variables_calls: Arc<Mutex<Vec<(u64, Option<u32>, Option<u32>)>>>,
    evaluate_hooks: Arc<Mutex<Vec<Box<dyn Fn(&str) + Send + Sync>>>>,
    stack_trace_hooks: Arc<Mutex<Vec<Box<dyn Fn(i64) + Send + Sync>>>>,
    variables_hooks: Arc<Mutex<Vec<Box<dyn Fn(u64) + Send + Sync>>>>,
}

impl MockDapInspector {
    fn new(stop_generation: u64) -> Self {
        Self {
            generation: Arc::new(AtomicU64::new(stop_generation)),
            paused: Arc::new(AtomicBool::new(true)),
            supports_set_variable: Arc::new(AtomicBool::new(true)),
            threads: Arc::new(Mutex::new(Vec::new())),
            stack_traces: Arc::new(Mutex::new(HashMap::new())),
            scopes: Arc::new(Mutex::new(HashMap::new())),
            variables: Arc::new(Mutex::new(HashMap::new())),
            evaluate_results: Arc::new(Mutex::new(HashMap::new())),
            exception_info: Arc::new(Mutex::new(Ok(None))),
            set_variable_results: Arc::new(Mutex::new(HashMap::new())),
            evaluate_calls: Arc::new(Mutex::new(Vec::new())),
            stack_trace_calls: Arc::new(Mutex::new(Vec::new())),
            variables_calls: Arc::new(Mutex::new(Vec::new())),
            evaluate_hooks: Arc::new(Mutex::new(Vec::new())),
            stack_trace_hooks: Arc::new(Mutex::new(Vec::new())),
            variables_hooks: Arc::new(Mutex::new(Vec::new())),
        }
    }

    fn bump_generation(&self) -> u64 {
        self.generation.fetch_add(1, Ordering::SeqCst) + 1
    }

    fn set_generation(&self, generation: u64) {
        self.generation.store(generation, Ordering::SeqCst);
    }

    fn set_paused(&self, paused: bool) {
        self.paused.store(paused, Ordering::SeqCst);
    }

    fn set_supports_set_variable(&self, supported: bool) {
        self.supports_set_variable.store(supported, Ordering::SeqCst);
    }

    fn set_threads(&self, threads: Vec<RawDapThread>) {
        *self.threads.lock().unwrap() = threads;
    }

    fn set_stack_trace(&self, thread_id: i64, frames: Vec<RawDapStackFrame>) {
        self.stack_traces
            .lock()
            .unwrap()
            .insert(thread_id, Ok(frames));
    }

    fn set_stack_trace_error(&self, thread_id: i64, error: &str) {
        self.stack_traces
            .lock()
            .unwrap()
            .insert(thread_id, Err(error.to_string()));
    }

    fn set_scopes(&self, frame_id: i64, scopes: Vec<RawDapScope>) {
        self.scopes.lock().unwrap().insert(frame_id, Ok(scopes));
    }

    fn set_scopes_error(&self, frame_id: i64, error: &str) {
        self.scopes
            .lock()
            .unwrap()
            .insert(frame_id, Err(error.to_string()));
    }

    fn set_variables(&self, variables_reference: u64, variables: Vec<RawDapVariable>) {
        self.variables
            .lock()
            .unwrap()
            .insert(variables_reference, Ok(variables));
    }

    fn set_variables_error(&self, variables_reference: u64, error: &str) {
        self.variables
            .lock()
            .unwrap()
            .insert(variables_reference, Err(error.to_string()));
    }

    fn set_evaluate(&self, expression: &str, result: Result<RawDapEvaluateResult, String>) {
        self.evaluate_results
            .lock()
            .unwrap()
            .insert(expression.to_string(), result);
    }

    fn set_evaluate_ok(
        &self,
        expression: &str,
        value: &str,
        type_name: Option<&str>,
        variables_reference: u64,
    ) {
        self.set_evaluate(
            expression,
            Ok(RawDapEvaluateResult {
                result: value.to_string(),
                type_name: type_name.map(str::to_string),
                variables_reference,
                named_variables: None,
                indexed_variables: None,
            }),
        );
    }

    fn set_evaluate_error(&self, expression: &str, error: &str) {
        self.set_evaluate(expression, Err(error.to_string()));
    }

    fn set_exception_info(&self, result: Result<Option<RawDapExceptionInfo>, String>) {
        *self.exception_info.lock().unwrap() = result;
    }

    fn set_set_variable_result(
        &self,
        parent_reference: u64,
        name: &str,
        result: Result<RawDapSetVariableResult, String>,
    ) {
        self.set_variable_results
            .lock()
            .unwrap()
            .insert((parent_reference, name.to_string()), result);
    }

    fn on_evaluate(&self, hook: impl Fn(&str) + Send + Sync + 'static) {
        self.evaluate_hooks.lock().unwrap().push(Box::new(hook));
    }

    fn on_stack_trace(&self, hook: impl Fn(i64) + Send + Sync + 'static) {
        self.stack_trace_hooks.lock().unwrap().push(Box::new(hook));
    }

    fn on_variables(&self, hook: impl Fn(u64) + Send + Sync + 'static) {
        self.variables_hooks.lock().unwrap().push(Box::new(hook));
    }

    fn evaluate_calls(&self) -> Vec<(String, Option<i64>, String)> {
        self.evaluate_calls.lock().unwrap().clone()
    }

    fn variables_calls(&self) -> Vec<u64> {
        self.variables_calls.lock().unwrap().iter().map(|call| call.0).collect()
    }

    fn stack_trace_call_count(&self) -> usize {
        self.stack_trace_calls.lock().unwrap().len()
    }
}

impl DapInspector for MockDapInspector {
    fn current_stop_generation(&self) -> u64 {
        self.generation.load(Ordering::SeqCst)
    }

    fn is_paused(&self) -> bool {
        self.paused.load(Ordering::SeqCst)
    }

    fn threads(&self) -> Result<Vec<RawDapThread>, String> {
        Ok(self.threads.lock().unwrap().clone())
    }

    fn stack_trace(
        &self,
        thread_id: i64,
        start_frame: u32,
        levels: u32,
    ) -> Result<Vec<RawDapStackFrame>, String> {
        self.stack_trace_calls
            .lock()
            .unwrap()
            .push((thread_id, start_frame, levels));
        {
            let hooks = self.stack_trace_hooks.lock().unwrap();
            for hook in hooks.iter() {
                hook(thread_id);
            }
        }
        self.stack_traces
            .lock()
            .unwrap()
            .get(&thread_id)
            .cloned()
            .unwrap_or_else(|| Ok(Vec::new()))
    }

    fn scopes(&self, frame_id: i64) -> Result<Vec<RawDapScope>, String> {
        self.scopes
            .lock()
            .unwrap()
            .get(&frame_id)
            .cloned()
            .unwrap_or_else(|| Ok(Vec::new()))
    }

    fn variables(
        &self,
        variables_reference: u64,
        start: Option<u32>,
        count: Option<u32>,
    ) -> Result<Vec<RawDapVariable>, String> {
        self.variables_calls.lock().unwrap().push((variables_reference, start, count));
        {
            let hooks = self.variables_hooks.lock().unwrap();
            for hook in hooks.iter() {
                hook(variables_reference);
            }
        }
        self.variables
            .lock()
            .unwrap()
            .get(&variables_reference)
            .cloned()
            .unwrap_or_else(|| Ok(Vec::new()))
            .map(|rows| rows.into_iter()
                .skip(start.unwrap_or(0) as usize)
                .take(count.unwrap_or(u32::MAX) as usize)
                .collect())
    }

    fn set_variable(
        &self,
        variables_reference: u64,
        name: &str,
        _value: &str,
    ) -> Result<RawDapSetVariableResult, String> {
        self.set_variable_results
            .lock()
            .unwrap()
            .get(&(variables_reference, name.to_string()))
            .cloned()
            .unwrap_or_else(|| Err(format!("unexpected set_variable({name})")))
    }

    fn evaluate(
        &self,
        expression: &str,
        frame_id: Option<i64>,
        context: &str,
    ) -> Result<RawDapEvaluateResult, String> {
        self.evaluate_calls.lock().unwrap().push((
            expression.to_string(),
            frame_id,
            context.to_string(),
        ));
        {
            let hooks = self.evaluate_hooks.lock().unwrap();
            for hook in hooks.iter() {
                hook(expression);
            }
        }
        self.evaluate_results
            .lock()
            .unwrap()
            .get(expression)
            .cloned()
            .unwrap_or_else(|| Err(format!("unhandled evaluate expression: {expression}")))
    }

    fn exception_info(&self, _thread_id: i64) -> Result<Option<RawDapExceptionInfo>, String> {
        self.exception_info.lock().unwrap().clone()
    }

    fn supports_set_variable(&self) -> bool {
        self.supports_set_variable.load(Ordering::SeqCst)
    }
}

fn raw_thread(id: i64, name: &str) -> RawDapThread {
    RawDapThread {
        id,
        name: name.to_string(),
    }
}

fn raw_frame(
    id: i64,
    name: &str,
    source_path: Option<&str>,
    source_line: Option<u32>,
    module_name: Option<&str>,
    presentation_hint: Option<&str>,
) -> RawDapStackFrame {
    RawDapStackFrame {
        id,
        name: name.to_string(),
        source_path: source_path.map(str::to_string),
        source_line,
        source_column: source_line.map(|_| 5),
        module_name: module_name.map(str::to_string),
        presentation_hint: presentation_hint.map(str::to_string),
    }
}

fn raw_scope(name: &str, variables_reference: u64) -> RawDapScope {
    RawDapScope {
        name: name.to_string(),
        variables_reference,
        expensive: false,
    }
}

fn raw_var(
    name: &str,
    value: &str,
    type_name: Option<&str>,
    variables_reference: u64,
) -> RawDapVariable {
    RawDapVariable {
        name: name.to_string(),
        value: value.to_string(),
        type_name: type_name.map(str::to_string),
        evaluate_name: Some(name.to_string()),
        variables_reference,
        named_variables: None,
        indexed_variables: None,
    }
}

fn console_entry(
    session_id: u64,
    category: DebugConsoleCategory,
    message: &str,
) -> DebugConsoleEntry {
    DebugConsoleEntry {
        session_id,
        seq: 0,
        timestamp_ms: 0,
        category,
        message: message.to_string(),
        variables_reference: 0,
        has_children: false,
        type_name: None,
    }
}

// ---------------------------------------------------------------------------
// Threads & call stack (#123)
// ---------------------------------------------------------------------------

#[test]
fn fetch_threads_lists_threads_with_top_frame_and_active_flag() {
    let mock = MockDapInspector::new(3);
    mock.set_threads(vec![raw_thread(1, "Main Thread"), raw_thread(2, "Worker")]);
    mock.set_stack_trace(
        1,
        vec![raw_frame(
            11,
            "Program.Main(string[])",
            Some("/workspace/Program.cs"),
            Some(10),
            Some("Program"),
            None,
        )],
    );
    mock.set_stack_trace_error(2, "no stack available");

    let threads = fetch_threads(1, 3, Some(2), &mock).unwrap();
    assert_eq!(threads.len(), 2);
    assert_eq!(threads[0].id, 1);
    assert_eq!(threads[0].name, "Main Thread");
    assert!(!threads[0].is_active);
    let location = threads[0].top_frame_location.as_deref().unwrap();
    assert!(location.contains("Program.Main"));
    assert!(location.contains("Program.cs:10"));

    assert_eq!(threads[1].id, 2);
    assert!(threads[1].is_active);
    assert!(threads[1].top_frame_location.is_none());

    let stale = fetch_threads(1, 2, Some(2), &mock).unwrap_err();
    assert!(stale.to_lowercase().contains("stale"));
}

#[test]
fn fetch_threads_discards_response_when_generation_changes_mid_call() {
    let mock = MockDapInspector::new(4);
    mock.set_threads(vec![raw_thread(1, "Main")]);
    let hook_mock = mock.clone();
    mock.on_stack_trace(move |_| {
        hook_mock.bump_generation();
    });
    let error = fetch_threads(1, 4, Some(1), &mock).unwrap_err();
    assert!(error.to_lowercase().contains("stale"));
}

#[test]
fn fetch_call_stack_collapses_external_frames_and_preserves_recursive_identity() {
    let workspace = temp_dir("callstack");
    let program = write_file(&workspace, "Program.cs", "class Program {}");
    let order = write_file(&workspace, "Order.cs", "class Order {}");
    let mock = MockDapInspector::new(7);
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(100, "Program.Main(string[])", Some(&program), Some(10), Some("Program"), None),
            raw_frame(
                101,
                "System.Linq.Enumerable.Count<TSource>(IEnumerable<TSource>)",
                None,
                None,
                Some("System.Linq"),
                None,
            ),
            raw_frame(
                102,
                "System.Collections.Generic.List<T>.Add(T)",
                Some("/usr/share/dotnet/System.Private.CoreLib.dll"),
                Some(1),
                Some("System.Private.CoreLib"),
                None,
            ),
            raw_frame(
                103,
                "OrderService.Compute()",
                Some(&order),
                Some(22),
                Some("OrderService"),
                Some("subtle"),
            ),
            raw_frame(
                104,
                "Program.Main(string[])",
                Some(&program),
                Some(12),
                Some("Program"),
                None,
            ),
        ],
    );

    let collapsed = fetch_call_stack(1, 7, 1, &workspace, true, false, &mock).unwrap();
    assert_eq!(collapsed.len(), 3);
    assert_eq!(collapsed[0].frame_id, 100);
    assert_eq!(collapsed[0].method_signature, "Program.Main(string[])");
    assert!(collapsed[0].has_source);
    assert!(!collapsed[0].is_external_code);
    assert_eq!(collapsed[0].collapsed_frame_count, 0);

    assert_eq!(collapsed[1].method_signature, "[External Code]");
    assert!(collapsed[1].is_external_code);
    assert!(!collapsed[1].has_source);
    assert!(collapsed[1].source_file.is_none());
    assert!(collapsed[1].source_line.is_none());
    assert_eq!(collapsed[1].collapsed_frame_count, 3);

    // Recursive frames with identical method names keep distinct frame identities.
    assert_eq!(collapsed[2].frame_id, 104);
    assert_eq!(collapsed[2].method_signature, "Program.Main(string[])");
    assert_eq!(collapsed[2].collapsed_frame_count, 0);
    assert_ne!(collapsed[0].frame_id, collapsed[2].frame_id);
    assert!(collapsed.iter().all(|frame| frame.stop_generation == 7 && frame.thread_id == 1));

    let expanded = fetch_call_stack(1, 7, 1, &workspace, true, true, &mock).unwrap();
    assert_eq!(expanded.len(), 5);
    assert_eq!(expanded[1].frame_id, 101);
    assert!(expanded[1].is_external_code);
    assert!(!expanded[1].has_source);
    assert!(expanded.iter().all(|frame| frame.collapsed_frame_count == 0));
    assert_eq!(expanded[2].frame_id, 102);
    assert!(expanded[2].is_external_code);
    assert!(!expanded[2].has_source);
    assert_eq!(expanded[3].frame_id, 103);
    assert!(expanded[3].is_external_code);
    assert!(expanded[3].has_source);
    assert_eq!(expanded[4].frame_id, 104);
    assert!(!expanded[4].is_external_code);
    assert!(expanded[4].has_source);

    let full_stack = fetch_call_stack(1, 7, 1, &workspace, false, false, &mock).unwrap();
    assert_eq!(full_stack.len(), 5);
    assert!(full_stack.iter().all(|frame| frame.collapsed_frame_count == 0));
}

#[test]
fn fetch_call_stack_counts_each_external_run_and_all_external_stacks() {
    let workspace = temp_dir("callstack-counts");
    let program = write_file(&workspace, "Program.cs", "class Program {}");
    let mock = MockDapInspector::new(5);
    let stack = vec![
        raw_frame(1, "Program.Top()", Some(&program), Some(1), Some("Program"), None),
        raw_frame(2, "System.A()", None, None, Some("System"), None),
        raw_frame(3, "System.B()", None, None, Some("System"), None),
        raw_frame(4, "Program.Middle()", Some(&program), Some(5), Some("Program"), None),
        raw_frame(5, "System.C()", None, None, Some("System"), None),
        raw_frame(6, "System.D()", None, None, Some("System"), None),
        raw_frame(7, "System.E()", None, None, Some("System"), None),
        raw_frame(8, "Program.Bottom()", Some(&program), Some(9), Some("Program"), None),
        raw_frame(9, "System.F()", None, None, Some("System"), None),
    ];

    mock.set_stack_trace(1, stack.clone());
    let collapsed = fetch_call_stack(1, 5, 1, &workspace, true, false, &mock).unwrap();
    let counts: Vec<u32> = collapsed
        .iter()
        .map(|frame| frame.collapsed_frame_count)
        .collect();
    assert_eq!(counts, vec![0, 2, 0, 3, 0, 1]);
    assert_eq!(collapsed.len(), 6);
    assert_eq!(collapsed[1].frame_id, -1);
    assert_eq!(collapsed[3].frame_id, -2);
    assert_eq!(collapsed[5].frame_id, -3);
    assert_eq!(collapsed[1].method_signature, "[External Code]");
    assert!(collapsed.iter().all(|frame| frame.thread_id == 1 && frame.stop_generation == 5));

    // Showing external code keeps all frames expanded with no folded counts.
    let shown = fetch_call_stack(1, 5, 1, &workspace, true, true, &mock).unwrap();
    assert_eq!(shown.len(), 9);
    assert!(shown.iter().all(|frame| frame.collapsed_frame_count == 0));

    // Just My Code off also keeps all frames expanded.
    let all = fetch_call_stack(1, 5, 1, &workspace, false, false, &mock).unwrap();
    assert_eq!(all.len(), 9);
    assert!(all.iter().all(|frame| frame.collapsed_frame_count == 0));

    // An all-external stack folds into one row carrying the full run length.
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(10, "System.A()", None, None, Some("System"), None),
            raw_frame(11, "System.B()", None, None, Some("System"), None),
            raw_frame(12, "System.C()", None, None, Some("System"), None),
            raw_frame(13, "System.D()", None, None, Some("System"), None),
        ],
    );
    let all_external = fetch_call_stack(1, 5, 1, &workspace, true, false, &mock).unwrap();
    assert_eq!(all_external.len(), 1);
    assert_eq!(all_external[0].method_signature, "[External Code]");
    assert_eq!(all_external[0].collapsed_frame_count, 4);
    assert!(all_external[0].frame_id < 0);
}

#[test]
fn fetch_call_stack_lists_the_outdated_frame_under_just_my_code() {
    let workspace = temp_dir("callstack-outdated");
    let mock = MockDapInspector::new(3);
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(1, "[Outdated Code] App.dll!Greeter.Say()", None, None, None, None),
            raw_frame(2, "System.A()", None, None, Some("System"), None),
        ],
    );
    let frames = fetch_call_stack(1, 3, 1, &workspace, true, false, &mock).unwrap();
    assert_eq!(frames.len(), 2);
    assert_eq!(frames[0].frame_id, 1);
    assert!(!frames[0].is_external_code);
    assert!(!frames[0].has_source);
    assert!(frames[0].source_line.is_none());
    assert_eq!(frames[1].method_signature, "[External Code]");
}

#[test]
fn fetch_call_stack_discards_stale_response() {
    let workspace = temp_dir("callstack-stale");
    let program = write_file(&workspace, "Program.cs", "class Program {}");
    let mock = MockDapInspector::new(9);
    mock.set_stack_trace(
        1,
        vec![raw_frame(1, "Program.Main()", Some(&program), Some(1), Some("Program"), None)],
    );
    let hook_mock = mock.clone();
    mock.on_stack_trace(move |_| {
        hook_mock.bump_generation();
    });
    let error = fetch_call_stack(1, 9, 1, &workspace, true, false, &mock).unwrap_err();
    assert!(error.to_lowercase().contains("stale"));
}

// ---------------------------------------------------------------------------
// Autos & locals (#124)
// ---------------------------------------------------------------------------

#[test]
fn extract_autos_expressions_extracts_locals_chains_and_skips_side_effecting_calls() {
    let source = r#"
// comment with order.Hidden
var total = order.Customer.Name + items.Count;
ProcessPayment(order);
Console.WriteLine("order.Items.Count and secret");
char marker = 'x';
/* block order.Secret
   multi line items.Bogus */
if (total > 0)
{
    summary = order.GetTotal();
}
"#;

    let line3 = extract_autos_expressions(source, 3);
    assert!(line3.contains(&"total".to_string()));
    assert!(line3.contains(&"order".to_string()));
    assert!(line3.contains(&"order.Customer.Name".to_string()));
    assert!(line3.contains(&"items".to_string()));
    assert!(line3.contains(&"items.Count".to_string()));
    assert!(!line3.contains(&"var".to_string()));
    assert!(!line3.contains(&"comment".to_string()));
    assert!(!line3.contains(&"Hidden".to_string()));

    let line4 = extract_autos_expressions(source, 4);
    assert!(line4.contains(&"order".to_string()));
    assert!(!line4.contains(&"ProcessPayment".to_string()));

    let line5 = extract_autos_expressions(source, 5);
    assert!(!line5.iter().any(|expr| expr.contains("Items")));
    assert!(!line5.iter().any(|expr| expr.contains("secret")));
    assert!(!line5.iter().any(|expr| expr.contains("WriteLine")));

    let line6 = extract_autos_expressions(source, 6);
    assert!(line6.contains(&"marker".to_string()));
    assert!(!line6.contains(&"x".to_string()));

    // Paused on a brace: falls back to the nearest preceding executable line.
    let line10 = extract_autos_expressions(source, 10);
    assert!(line10.contains(&"total".to_string()));
    assert!(!line10.contains(&"summary".to_string()));

    // Current line plus preceding executable statement (skipping brace).
    let line11 = extract_autos_expressions(source, 11);
    assert!(line11.contains(&"summary".to_string()));
    assert!(line11.contains(&"order".to_string()));
    assert!(line11.contains(&"total".to_string()));
    assert!(!line11.contains(&"GetTotal".to_string()));
    assert!(!line11.iter().any(|expr| expr.contains("Bogus")));

    // `this` and chained member reads are preserved.
    let this_line = extract_autos_expressions("var x = this.Customer.Name;", 1);
    assert!(this_line.contains(&"this".to_string()));
    assert!(this_line.contains(&"this.Customer.Name".to_string()));
    assert!(this_line.contains(&"x".to_string()));
}

#[test]
fn extract_autos_expressions_reads_interpolation_holes_in_regular_and_verbatim_strings() {
    let source = r#"
var total = Sum(orders) + i;
Console.WriteLine($"{text} total={total:N2} {order.Customer.Name} {{literal}} {{{visible}}} {GetName()} {customer.GetName()} {Format(box.Value)} {amount,alignWidth:N2} {other:fmtText}");
var path = $@"{root}\{folder.Name}";
var path2 = @$"{root}\{{escaped}} {items.Count,10:N2}";
var quoted = $@"He said ""{speaker}"" to {{literal}} {target.Name}";
var quoted2 = @$"He said ""{speaker}"" and {{{visible2}}}";
"#;
    let paused = extract_autos_expressions(source, 3);
    for expected in [
        "text",
        "total",
        "order",
        "order.Customer.Name",
        "visible",
        "customer",
        "box",
        "box.Value",
        "amount",
        "other",
        "orders",
        "i",
    ] {
        assert!(
            paused.contains(&expected.to_string()),
            "missing {expected} in {paused:?}"
        );
    }
    for forbidden in [
        "literal",
        "N2",
        "GetName",
        "customer.GetName",
        "Format",
        "alignWidth",
        "fmtText",
        "WriteLine",
        "Sum",
    ] {
        assert!(
            paused.iter().all(|expr| expr != forbidden),
            "unexpected {forbidden} in {paused:?}"
        );
    }

    let verbatim = extract_autos_expressions(source, 4);
    for expected in ["root", "folder", "folder.Name"] {
        assert!(
            verbatim.contains(&expected.to_string()),
            "missing {expected} in {verbatim:?}"
        );
    }
    let verbatim_reordered = extract_autos_expressions(source, 5);
    for expected in ["root", "items", "items.Count"] {
        assert!(
            verbatim_reordered.contains(&expected.to_string()),
            "missing {expected} in {verbatim_reordered:?}"
        );
    }
    for forbidden in ["escaped", "10", "N2"] {
        assert!(
            verbatim_reordered.iter().all(|expr| expr != forbidden),
            "unexpected {forbidden} in {verbatim_reordered:?}"
        );
    }
    let quoted = extract_autos_expressions(source, 6);
    for expected in ["speaker", "target", "target.Name"] {
        assert!(
            quoted.contains(&expected.to_string()),
            "missing {expected} in {quoted:?}"
        );
    }
    assert!(quoted.iter().all(|expr| expr != "literal"), "{quoted:?}");
    let quoted2 = extract_autos_expressions(source, 7);
    for expected in ["speaker", "visible2"] {
        assert!(
            quoted2.contains(&expected.to_string()),
            "missing {expected} in {quoted2:?}"
        );
    }
}

#[test]
fn extract_autos_expressions_reads_interpolation_holes_in_raw_strings() {
    let source = r#"
var label = $"Hello {name} {order.Total:N2}";
var raw = $"""raw {name} {order.Total,10:N2} """;
var json = $$"""{"customer": "{{customer.Name}}", "total": {{order.Total,8:N2}}, "literal": {notVar}}""";
var triple = $$$"""literal {{notVar}} {{{{triple.Name}}}} {{{triple.Total,5:N2}}}""";
var multi = $"""
    first {alpha}
    second {beta.Value,12:N2}
    """;
"#;
    let json = extract_autos_expressions(source, 4);
    for expected in [
        "customer",
        "customer.Name",
        "order",
        "order.Total",
        "name",
    ] {
        assert!(
            json.contains(&expected.to_string()),
            "missing {expected} in {json:?}"
        );
    }
    for forbidden in ["notVar", "literal", "8", "N2", "10", "12"] {
        assert!(
            json.iter().all(|expr| expr != forbidden),
            "unexpected {forbidden} in {json:?}"
        );
    }

    let triple = extract_autos_expressions(source, 5);
    for expected in ["triple", "triple.Name", "triple.Total"] {
        assert!(
            triple.contains(&expected.to_string()),
            "missing {expected} in {triple:?}"
        );
    }
    for forbidden in ["notVar", "5", "N2"] {
        assert!(
            triple.iter().all(|expr| expr != forbidden),
            "unexpected {forbidden} in {triple:?}"
        );
    }

    // Holes in a multiline raw string stay on the statement's first sanitized line,
    // so they are visible whether paused on the start line or inside the string.
    for paused_line in [6, 7, 8] {
        let multi = extract_autos_expressions(source, paused_line);
        for expected in ["alpha", "beta", "beta.Value"] {
            assert!(
                multi.contains(&expected.to_string()),
                "line {paused_line}: missing {expected} in {multi:?}"
            );
        }
        for forbidden in ["first", "second", "12", "N2"] {
            assert!(
                multi.iter().all(|expr| expr != forbidden),
                "line {paused_line}: unexpected {forbidden} in {multi:?}"
            );
        }
    }
}

#[test]
fn fetch_variables_builds_autos_inside_interpolated_string_holes() {
    let workspace = temp_dir("vars-interpolation");
    let source_file = write_file(
        &workspace,
        "Program.cs",
        "var total = Sum(orders) + i;\nConsole.WriteLine($\"{text} total={total}\");\n",
    );
    let mock = MockDapInspector::new(2);
    mock.set_scopes(7, vec![raw_scope("Locals", 100)]);
    mock.set_variables(
        100,
        vec![
            raw_var("orders", "List (2)", Some("List<int>"), 0),
            raw_var("i", "3", Some("int"), 0),
            raw_var("total", "9", Some("int"), 0),
            raw_var("text", "sum", Some("string"), 0),
        ],
    );
    let tracker = VariableChangeTracker::new();
    let snapshot = fetch_variables(
        1,
        2,
        7,
        Some(&source_file),
        2,
        None,
        &tracker,
        &mock,
    )
    .unwrap();
    let autos: Vec<&str> = snapshot.autos.iter().map(|node| node.name.as_str()).collect();
    for expected in ["orders", "i", "total", "text"] {
        assert!(
            autos.contains(&expected),
            "missing {expected} in {autos:?}"
        );
    }
    assert!(autos.iter().all(|name| *name != "Sum" && *name != "WriteLine"));
}

#[test]
fn fetch_variables_builds_locals_autos_and_tracks_changed_values() {
    let workspace = temp_dir("vars");
    let source_file = write_file(
        &workspace,
        "Program.cs",
        "var summary = order.Customer.Name + items.Count;\nConsole.WriteLine(summary);\n",
    );
    let mock = MockDapInspector::new(2);
    mock.set_scopes(
        7,
        vec![
            raw_scope("Locals", 100),
            raw_scope("Arguments", 101),
            raw_scope("Return Value", 102),
            raw_scope("Registers", 103),
        ],
    );
    mock.set_variables(
        100,
        vec![
            raw_var("order", "Order#1", Some("Order"), 200),
            raw_var("unrelated", "noise", Some("string"), 0),
            raw_var("items", "List (3)", Some("List<Item>"), 201),
            raw_var("summary", "Hello", Some("string"), 0),
        ],
    );
    mock.set_variables(101, vec![raw_var("count", "5", Some("int"), 0)]);
    mock.set_variables(102, vec![raw_var("$ReturnValue", "42", Some("int"), 0)]);
    mock.set_variables(103, vec![raw_var("RAX", "0x1", None, 0)]);
    mock.set_evaluate_ok("order.Customer.Name", "Alice", Some("string"), 0);
    mock.set_evaluate_ok("items.Count", "3", Some("int"), 0);

    let tracker = VariableChangeTracker::new();
    let snapshot = fetch_variables(
        1,
        2,
        7,
        Some(&source_file),
        2,
        None,
        &tracker,
        &mock,
    )
    .unwrap();

    assert_eq!(snapshot.session_id, 1);
    assert_eq!(snapshot.stop_generation, 2);
    assert_eq!(snapshot.frame_id, 7);

    let local = |name: &str| snapshot.locals.iter().find(|node| node.name == name).unwrap();
    assert_eq!(local("order").value, "Order#1");
    assert_eq!(local("order").type_name, "Order");
    assert_eq!(local("order").variables_reference, 200);
    assert!(local("order").has_children);
    assert!(local("order").can_set_value);
    assert!(!local("order").changed);
    assert_eq!(local("unrelated").value, "noise");
    assert_eq!(local("count").value, "5");
    assert_eq!(local("$ReturnValue").value, "42");
    assert!(snapshot.locals.iter().all(|node| node.name != "RAX"));

    let auto = |name: &str| snapshot.autos.iter().find(|node| node.name == name).unwrap();
    assert_eq!(auto("order").value, "Order#1");
    assert_eq!(auto("items").value, "List (3)");
    assert_eq!(auto("summary").value, "Hello");
    assert_eq!(auto("order.Customer.Name").value, "Alice");
    assert_eq!(auto("order.Customer.Name").evaluate_name.as_deref(), Some("order.Customer.Name"));
    assert!(!auto("order.Customer.Name").can_set_value);
    assert_eq!(auto("items.Count").value, "3");
    assert_eq!(auto("$ReturnValue").value, "42");
    assert!(snapshot.autos.iter().all(|node| node.name != "unrelated"));
    assert!(snapshot.autos.iter().all(|node| node.name != "count"));

    // Next stop: order and items.Count change; other values stay the same.
    mock.set_variables(
        100,
        vec![
            raw_var("order", "Order#2", Some("Order"), 200),
            raw_var("unrelated", "noise", Some("string"), 0),
            raw_var("items", "List (3)", Some("List<Item>"), 201),
            raw_var("summary", "Hello", Some("string"), 0),
        ],
    );
    mock.set_evaluate_ok("items.Count", "4", Some("int"), 0);
    mock.set_evaluate_ok("order.Customer.Name", "Alice", Some("string"), 0);
    mock.set_generation(3);

    let snapshot2 = fetch_variables(
        1,
        3,
        7,
        Some(&source_file),
        2,
        None,
        &tracker,
        &mock,
    )
    .unwrap();
    let local2 = |name: &str| snapshot2.locals.iter().find(|node| node.name == name).unwrap();
    let auto2 = |name: &str| snapshot2.autos.iter().find(|node| node.name == name).unwrap();
    assert!(local2("order").changed);
    assert!(!local2("items").changed);
    assert!(!local2("unrelated").changed);
    assert!(auto2("order").changed);
    assert!(auto2("items.Count").changed);
    assert!(!auto2("order.Customer.Name").changed);
    assert!(!auto2("summary").changed);

    // Reading the same stop again stays repeatable (same changed result),
    // rather than comparing the current value with itself.
    let snapshot3 = fetch_variables(
        1,
        3,
        7,
        Some(&source_file),
        2,
        None,
        &tracker,
        &mock,
    )
    .unwrap();
    let local3 = |name: &str| snapshot3.locals.iter().find(|node| node.name == name).unwrap();
    let auto3 = |name: &str| snapshot3.autos.iter().find(|node| node.name == name).unwrap();
    assert!(local3("order").changed);
    assert!(!local3("items").changed);
    assert!(auto3("items.Count").changed);
    assert!(auto3("order").changed);
}

#[test]
fn fetch_variables_rejects_stale_generation_mid_call() {
    let mock = MockDapInspector::new(5);
    mock.set_scopes(7, vec![raw_scope("Locals", 100)]);
    mock.set_variables(100, vec![raw_var("x", "1", Some("int"), 0)]);
    let hook_mock = mock.clone();
    mock.on_variables(move |_| {
        hook_mock.bump_generation();
    });
    let tracker = VariableChangeTracker::new();
    let error = fetch_variables(1, 5, 7, None, 0, None, &tracker, &mock).unwrap_err();
    assert!(error.to_lowercase().contains("stale"));
}

#[test]
fn fetch_variables_reads_autos_from_live_buffer_after_unsaved_line_insertions() {
    let workspace = temp_dir("vars-live-insert");
    let source_file = write_file(
        &workspace,
        "Program.cs",
        "var before = alpha.One;\nvar paused = beta.Two;\nvar tail = gamma.Three;\n",
    );
    let live_text = "var before = alpha.One;\nvar inserted = insertedVar.Value;\nvar paused = beta.Two;\nvar tail = gamma.Three;\n";
    let mock = MockDapInspector::new(2);
    mock.set_scopes(7, vec![raw_scope("Locals", 100)]);
    mock.set_variables(
        100,
        vec![
            raw_var("alpha", "a", Some("Alpha"), 0),
            raw_var("beta", "b", Some("Beta"), 0),
            raw_var("gamma", "g", Some("Gamma"), 0),
            raw_var("insertedVar", "i", Some("Inserted"), 0),
        ],
    );
    mock.set_evaluate_ok("beta.Two", "2", Some("int"), 0);
    mock.set_evaluate_ok("insertedVar.Value", "1", Some("int"), 0);
    mock.set_evaluate_ok("gamma.Three", "3", Some("int"), 0);
    mock.set_evaluate_ok("alpha.One", "0", Some("int"), 0);

    let tracker = VariableChangeTracker::new();
    let snapshot = fetch_variables(
        1,
        2,
        7,
        Some(&source_file),
        3,
        Some(live_text),
        &tracker,
        &mock,
    )
    .unwrap();

    let auto = |name: &str| snapshot.autos.iter().find(|node| node.name == name);
    assert_eq!(auto("beta.Two").unwrap().value, "2");
    assert_eq!(auto("insertedVar.Value").unwrap().value, "1");
    assert!(auto("gamma").is_none());
    assert!(auto("gamma.Three").is_none());
    assert!(auto("alpha").is_none());
}

#[test]
fn fetch_variables_treats_empty_live_buffer_as_authoritative() {
    let workspace = temp_dir("vars-empty-live");
    let source_file = write_file(&workspace, "Program.cs", "var summary = order.Name;\n");
    let mock = MockDapInspector::new(2);
    mock.set_scopes(7, vec![raw_scope("Locals", 100)]);
    mock.set_variables(
        100,
        vec![
            raw_var("order", "Order#1", Some("Order"), 0),
            raw_var("summary", "Hello", Some("string"), 0),
        ],
    );
    mock.set_evaluate_ok("order.Name", "Alice", Some("string"), 0);

    let tracker = VariableChangeTracker::new();
    let snapshot = fetch_variables(
        1,
        2,
        7,
        Some(&source_file),
        1,
        Some(""),
        &tracker,
        &mock,
    )
    .unwrap();

    assert!(snapshot.autos.is_empty());
    assert!(mock.evaluate_calls().is_empty());
}

#[test]
fn fetch_variables_falls_back_to_disk_when_live_buffer_is_absent() {
    let workspace = temp_dir("vars-closed-disk");
    let source_file = write_file(&workspace, "Program.cs", "var summary = order.Name;\n");
    let mock = MockDapInspector::new(2);
    mock.set_scopes(7, vec![raw_scope("Locals", 100)]);
    mock.set_variables(
        100,
        vec![
            raw_var("order", "Order#1", Some("Order"), 0),
            raw_var("summary", "Hello", Some("string"), 0),
        ],
    );
    mock.set_evaluate_ok("order.Name", "Alice", Some("string"), 0);

    let tracker = VariableChangeTracker::new();
    let snapshot = fetch_variables(
        1,
        2,
        7,
        Some(&source_file),
        1,
        None,
        &tracker,
        &mock,
    )
    .unwrap();

    let auto = |name: &str| snapshot.autos.iter().find(|node| node.name == name).unwrap();
    assert_eq!(auto("order").value, "Order#1");
    assert_eq!(auto("order.Name").value, "Alice");
}

#[test]
fn fetch_variables_rejects_stale_generation_when_evaluate_responds_late() {
    let mock = MockDapInspector::new(3);
    mock.set_scopes(7, vec![raw_scope("Locals", 100)]);
    mock.set_variables(100, vec![raw_var("order", "Order#1", Some("Order"), 0)]);
    mock.set_evaluate_ok("order.Customer.Name", "Alice", Some("string"), 0);
    let hook_mock = mock.clone();
    mock.on_evaluate(move |_| {
        hook_mock.bump_generation();
    });
    let tracker = VariableChangeTracker::new();
    let live_text = "var name = order.Customer.Name;\n";
    let error = fetch_variables(
        1,
        3,
        7,
        None,
        1,
        Some(live_text),
        &tracker,
        &mock,
    )
    .unwrap_err();
    assert!(error.to_lowercase().contains("stale"));
}

#[test]
fn fetch_variables_rejects_stale_frame_scope_error() {
    let mock = MockDapInspector::new(4);
    mock.set_scopes_error(9, "stale frame 9");
    let tracker = VariableChangeTracker::new();
    let error = fetch_variables(1, 4, 9, None, 1, None, &tracker, &mock).unwrap_err();
    assert!(error.to_lowercase().contains("stale frame"));
}

#[test]
fn fetch_variables_rejects_unknown_stale_session() {
    let workspace = temp_dir("vars-stale-session");
    let tools = mink_runtime::tools::WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        workspace.join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.debug_get_variables(99, 1, 7, None, Some(1), None).is_none());
}

#[test]
fn expand_variable_children_is_lazy_cycle_safe_and_isolates_errors() {
    let mock = MockDapInspector::new(2);
    mock.set_variables(
        200,
        vec![
            raw_var("Name", "Alice", Some("string"), 0),
            raw_var("Orders", "List (2)", Some("List<Order>"), 300),
        ],
    );
    mock.set_variables_error(999, "adapter blew up on children");

    let tracker = VariableChangeTracker::new();
    let children = expand_variable_children(1, 2, 200, &[100], &tracker, &mock).unwrap();
    assert_eq!(children.len(), 2);
    assert_eq!(children[0].name, "Name");
    assert_eq!(children[0].value, "Alice");
    assert!(!children[0].has_children);
    assert!(children[0].can_set_value);
    assert!(!children[0].changed);
    assert_eq!(children[1].name, "Orders");
    assert_eq!(children[1].variables_reference, 300);
    assert!(children[1].has_children);

    mock.set_variables(
        200,
        vec![
            raw_var("Name", "Bob", Some("string"), 0),
            raw_var("Orders", "List (2)", Some("List<Order>"), 300),
        ],
    );
    mock.set_generation(3);
    let children2 = expand_variable_children(1, 3, 200, &[100], &tracker, &mock).unwrap();
    assert!(children2[0].changed);
    assert!(!children2[1].changed);

    let calls_before_cycle = mock.variables_calls().len();
    let cycle = expand_variable_children(1, 3, 200, &[100, 200], &tracker, &mock).unwrap();
    assert_eq!(cycle.len(), 1);
    assert_eq!(cycle[0].variables_reference, 0);
    assert!(!cycle[0].has_children);
    assert!(cycle[0].error_message.as_deref().unwrap().to_lowercase().contains("cycle"));
    assert_eq!(mock.variables_calls().len(), calls_before_cycle);

    let isolated = expand_variable_children(1, 3, 999, &[], &tracker, &mock).unwrap();
    assert_eq!(isolated.len(), 1);
    assert_eq!(isolated[0].variables_reference, 0);
    assert!(!isolated[0].has_children);
    assert!(isolated[0].error_message.as_deref().unwrap().contains("adapter blew up"));
    assert!(isolated[0].value.contains("adapter blew up"));

    let stale_before = expand_variable_children(1, 1, 200, &[], &tracker, &mock).unwrap_err();
    assert!(stale_before.to_lowercase().contains("stale"));

    let late_mock = MockDapInspector::new(3);
    late_mock.set_variables(500, vec![raw_var("late", "1", Some("int"), 0)]);
    let hook_mock = late_mock.clone();
    late_mock.on_variables(move |reference| {
        if reference == 500 {
            hook_mock.bump_generation();
        }
    });
    let stale_after =
        expand_variable_children(1, 3, 500, &[], &tracker, &late_mock).unwrap_err();
    assert!(stale_after.to_lowercase().contains("stale"));
}

#[test]
fn set_variable_value_validates_support_and_reports_clean_rollback_errors() {
    let mock = MockDapInspector::new(2);
    mock.set_supports_set_variable(false);
    let unsupported = set_variable_value(1, 2, 100, "order", "Order#9", &mock).unwrap_err();
    assert!(unsupported.to_lowercase().contains("not supported"));
    assert!(unsupported.to_lowercase().contains("previous value"));

    mock.set_supports_set_variable(true);
    mock.set_set_variable_result(
        100,
        "order",
        Ok(RawDapSetVariableResult {
            value: "Order#9".to_string(),
            type_name: Some("Order".to_string()),
            variables_reference: Some(300),
        }),
    );
    let node = set_variable_value(1, 2, 100, "order", "Order#9", &mock).unwrap();
    assert_eq!(node.name, "order");
    assert_eq!(node.value, "Order#9");
    assert_eq!(node.type_name, "Order");
    assert_eq!(node.variables_reference, 300);
    assert!(node.has_children);
    assert!(node.can_set_value);
    assert!(node.error_message.is_none());

    mock.set_set_variable_result(100, "readonly", Err("Read-only property".to_string()));
    let rejected = set_variable_value(1, 2, 100, "readonly", "1", &mock).unwrap_err();
    assert!(rejected.contains("Read-only property"));
    assert!(rejected.to_lowercase().contains("previous value"));

    assert!(set_variable_value(1, 2, 0, "order", "1", &mock).is_err());
    assert!(set_variable_value(1, 2, 100, "  ", "1", &mock).is_err());
    let stale = set_variable_value(1, 1, 100, "order", "1", &mock).unwrap_err();
    assert!(stale.to_lowercase().contains("stale"));
}

#[test]
fn resolve_top_level_scope_reference_finds_locals_arguments_and_falls_back_to_locals() {
    let mock = MockDapInspector::new(2);
    mock.set_supports_set_variable(true);
    mock.set_scopes(
        7,
        vec![
            raw_scope("Return Value", 99),
            raw_scope("Locals", 100),
            raw_scope("Arguments", 101),
        ],
    );
    mock.set_variables(100, vec![raw_var("count", "1", Some("int"), 0)]);
    mock.set_variables(101, vec![raw_var("args", "string[0]", Some("string[]"), 0)]);

    assert_eq!(resolve_top_level_scope_reference(7, "count", &mock), Some(100));
    assert_eq!(resolve_top_level_scope_reference(7, "args", &mock), Some(101));
    assert_eq!(resolve_top_level_scope_reference(7, "unknownLocal", &mock), Some(100));

    // End-to-end with set_variable_value
    mock.set_set_variable_result(
        100,
        "count",
        Ok(RawDapSetVariableResult {
            value: "42".to_string(),
            type_name: Some("int".to_string()),
            variables_reference: Some(0),
        }),
    );
    let parent_ref = resolve_top_level_scope_reference(7, "count", &mock).unwrap();
    let updated = set_variable_value(1, 2, parent_ref, "count", "42", &mock).unwrap();
    assert_eq!(updated.value, "42");
    assert_eq!(updated.type_name, "int");

    // Frame with no Locals/Arguments scopes returns None
    mock.set_scopes(8, vec![raw_scope("Registers", 200)]);
    assert_eq!(resolve_top_level_scope_reference(8, "count", &mock), None);
}

// ---------------------------------------------------------------------------
// Watch, QuickWatch (#125)
// ---------------------------------------------------------------------------

#[test]
fn watch_store_persists_across_reload_and_supports_crud() {
    let dir = temp_dir("watches");
    let store = WatchStore::new(&dir);
    assert!(store.add_watch("   ").is_err());

    let first = store.add_watch("order.Total").unwrap();
    assert_eq!(first.expression, "order.Total");
    assert!(first.is_stale);
    let updated = store.update_watch(&first.id, "order.GrandTotal").unwrap();
    assert_eq!(updated.expression, "order.GrandTotal");
    let second = store.add_watch("items.Count").unwrap();
    assert_ne!(first.id, second.id);
    assert!(store.update_watch("missing-id", "x").is_err());

    assert!(dir.join("debug-watches.json").exists());
    let reloaded = WatchStore::new(&dir);
    let watches = reloaded.list_watches();
    assert_eq!(watches.len(), 2);
    assert_eq!(watches[0].id, first.id);
    assert_eq!(watches[0].expression, "order.GrandTotal");
    assert_eq!(watches[1].expression, "items.Count");

    assert!(reloaded.remove_watch(&first.id));
    assert!(!reloaded.remove_watch(&first.id));
    let reloaded_after_remove = WatchStore::new(&dir);
    assert_eq!(reloaded_after_remove.list_watches().len(), 1);
    assert_eq!(reloaded_after_remove.list_watches()[0].id, second.id);

    reloaded_after_remove.clear_watches();
    let reloaded_empty = WatchStore::new(&dir);
    assert!(reloaded_empty.list_watches().is_empty());
}

#[test]
fn evaluate_watches_isolates_errors_tracks_changes_and_marks_stale_when_running() {
    let dir = temp_dir("watch-eval");
    let store = WatchStore::new(&dir);
    let order = store.add_watch("order.Total").unwrap();
    let bad = store.add_watch("bad.Var").unwrap();
    let items = store.add_watch("items.Count").unwrap();

    let mock = MockDapInspector::new(2);
    mock.set_evaluate_ok("order.Total", "10", Some("decimal"), 0);
    mock.set_evaluate_error("bad.Var", "CS0103: bad does not exist");
    mock.set_evaluate_ok("items.Count", "3", Some("int"), 0);

    let tracker = VariableChangeTracker::new();
    let rows = evaluate_watches(1, 2, 7, &store, &tracker, &mock);
    assert_eq!(rows.len(), 3);
    let row = |id: &str| rows.iter().find(|entry| entry.id == id).unwrap();
    assert_eq!(row(&order.id).value, "10");
    assert_eq!(row(&order.id).type_name, "decimal");
    assert!(!row(&order.id).changed);
    assert!(!row(&order.id).is_stale);
    assert!(row(&order.id).error_message.is_none());
    assert!(row(&bad.id).error_message.as_deref().unwrap().contains("CS0103"));
    assert_eq!(row(&bad.id).value, "");
    assert!(!row(&bad.id).is_stale);
    assert_eq!(row(&items.id).value, "3");

    let calls = mock.evaluate_calls();
    assert_eq!(calls.len(), 3);
    assert!(calls.iter().all(|(_, frame, context)| *frame == Some(7) && context == "watch"));

    mock.set_generation(3);
    mock.set_evaluate_ok("order.Total", "12", Some("decimal"), 0);
    let rows2 = evaluate_watches(1, 3, 7, &store, &tracker, &mock);
    let row2 = |id: &str| rows2.iter().find(|entry| entry.id == id).unwrap();
    assert!(row2(&order.id).changed);
    assert_eq!(row2(&order.id).value, "12");
    assert!(!row2(&items.id).changed);
    assert!(row2(&bad.id).error_message.as_deref().unwrap().contains("CS0103"));

    let mut stale_rows = rows2.clone();
    mark_watches_stale(&mut stale_rows);
    assert!(stale_rows.iter().all(|entry| entry.is_stale));
    assert_eq!(stale_rows.iter().find(|e| e.id == order.id).unwrap().value, "12");
    assert!(stale_rows.iter().find(|e| e.id == bad.id).unwrap().error_message.is_some());

    let calls_before_running = mock.evaluate_calls().len();
    mock.set_paused(false);
    let running_rows = evaluate_watches(1, 3, 7, &store, &tracker, &mock);
    assert_eq!(running_rows.len(), 3);
    assert!(running_rows.iter().all(|entry| entry.is_stale));
    assert_eq!(mock.evaluate_calls().len(), calls_before_running);

    mock.set_paused(true);
    let wrong_generation = evaluate_watches(1, 2, 7, &store, &tracker, &mock);
    assert_eq!(wrong_generation.len(), 3);
    assert!(wrong_generation.iter().all(|entry| entry.is_stale));
}

#[test]
fn evaluate_watches_discards_in_flight_deleted_and_updated_watches() {
    let dir = temp_dir("watch-race");
    let store = WatchStore::new(&dir);
    let doomed = store.add_watch("delete_me").unwrap();
    let kept = store.add_watch("keep_me").unwrap();

    let mock = MockDapInspector::new(1);
    mock.set_evaluate_ok("delete_me", "1", Some("int"), 0);
    mock.set_evaluate_ok("keep_me", "2", Some("int"), 0);
    let hook_store = store.clone();
    let doomed_id = doomed.id.clone();
    mock.on_evaluate(move |expr| {
        if expr == "delete_me" {
            hook_store.remove_watch(&doomed_id);
        }
    });

    let tracker = VariableChangeTracker::new();
    let rows = evaluate_watches(1, 1, 5, &store, &tracker, &mock);
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, kept.id);
    assert_eq!(rows[0].value, "2");
    assert!(store.list_watches().iter().all(|entry| entry.id != doomed.id));

    // Updating an expression while its old evaluation is in flight discards the
    // late result and keeps the new expression row pending/stale.
    let dir2 = temp_dir("watch-update-race");
    let store2 = WatchStore::new(&dir2);
    let watch = store2.add_watch("old_expr").unwrap();
    let mock2 = MockDapInspector::new(1);
    mock2.set_evaluate_ok("old_expr", "stale value", Some("string"), 0);
    let hook_store2 = store2.clone();
    let watch_id = watch.id.clone();
    mock2.on_evaluate(move |expr| {
        if expr == "old_expr" {
            let _ = hook_store2.update_watch(&watch_id, "new_expr");
        }
    });
    let rows2 = evaluate_watches(1, 1, 5, &store2, &tracker, &mock2);
    assert_eq!(rows2.len(), 1);
    assert_eq!(rows2[0].expression, "new_expr");
    assert_eq!(rows2[0].value, "");
    assert!(rows2[0].is_stale);
    assert_eq!(store2.list_watches()[0].expression, "new_expr");
}

#[test]
fn evaluate_quick_watch_reuses_lazy_children_and_rejects_stale() {
    let mock = MockDapInspector::new(5);
    mock.set_evaluate_ok("order.Customer", "Alice", Some("string"), 42);
    mock.set_variables(42, vec![raw_var("Name", "Alice", Some("string"), 0)]);

    let result = evaluate_quick_watch(1, 5, 9, "  order.Customer  ", &mock).unwrap();
    assert_eq!(result.session_id, 1);
    assert_eq!(result.stop_generation, 5);
    assert_eq!(result.frame_id, 9);
    assert_eq!(result.expression, "order.Customer");
    assert_eq!(result.value, "Alice");
    assert_eq!(result.type_name, "string");
    assert_eq!(result.variables_reference, 42);
    assert!(result.has_children);
    assert!(result.error_message.is_none());

    let calls = mock.evaluate_calls();
    assert_eq!(calls.len(), 1);
    assert_eq!(calls[0].1, Some(9));
    assert_eq!(calls[0].2, "watch");

    let tracker = VariableChangeTracker::new();
    let children = expand_variable_children(1, 5, 42, &[], &tracker, &mock).unwrap();
    assert_eq!(children.len(), 1);
    assert_eq!(children[0].name, "Name");

    mock.set_evaluate_error("missing", "CS0103: missing does not exist");
    let failed = evaluate_quick_watch(1, 5, 9, "missing", &mock).unwrap();
    assert!(failed.error_message.as_deref().unwrap().contains("CS0103"));
    assert_eq!(failed.value, "");

    assert!(evaluate_quick_watch(1, 5, 9, "   ", &mock).is_err());
    let stale = evaluate_quick_watch(1, 4, 9, "order.Customer", &mock).unwrap_err();
    assert!(stale.to_lowercase().contains("stale"));
}

#[test]
fn evaluate_paths_preserve_zero_frame_and_omit_negative_or_missing_frames() {
    let mock = MockDapInspector::new(3);
    mock.set_evaluate_ok("x", "1", Some("int"), 0);

    let quick_zero = evaluate_quick_watch(1, 3, 0, "x", &mock).unwrap();
    let quick_positive = evaluate_quick_watch(1, 3, 12, "x", &mock).unwrap();
    let quick_synthetic = evaluate_quick_watch(1, 3, -1, "x", &mock).unwrap();
    assert_eq!(quick_zero.frame_id, 0);
    assert_eq!(quick_positive.frame_id, 12);
    assert_eq!(quick_synthetic.frame_id, -1);

    let hover_zero = evaluate_hover_datatip(1, 3, 0, "x", &mock)
        .unwrap()
        .unwrap();
    let hover_synthetic = evaluate_hover_datatip(1, 3, -1, "x", &mock)
        .unwrap()
        .unwrap();
    assert_eq!(hover_zero.frame_id, 0);
    assert_eq!(hover_synthetic.frame_id, -1);

    let dir = temp_dir("frame-zero-watch");
    let store = WatchStore::new(&dir);
    store.add_watch("x").unwrap();
    let tracker = VariableChangeTracker::new();
    let watch_zero = evaluate_watches(1, 3, 0, &store, &tracker, &mock);
    let watch_synthetic = evaluate_watches(1, 3, -1, &store, &tracker, &mock);
    assert_eq!(watch_zero[0].value, "1");
    assert_eq!(watch_synthetic[0].value, "1");

    let mut console = DebugConsoleStore::new();
    evaluate_immediate(1, 3, 0, "?x", &mut console, &mock).unwrap();
    evaluate_immediate(1, 3, -1, "?x", &mut console, &mock).unwrap();

    let frames: Vec<Option<i64>> = mock
        .evaluate_calls()
        .into_iter()
        .map(|(_, frame_id, _)| frame_id)
        .collect();
    assert_eq!(
        frames,
        vec![
            Some(0),
            Some(12),
            None,
            Some(0),
            None,
            Some(0),
            None,
            Some(0),
            None,
        ]
    );
}

// ---------------------------------------------------------------------------
// Editor DataTips & pinned DataTips (#823, #242)
// ---------------------------------------------------------------------------

#[test]
fn evaluate_hover_datatip_is_bound_to_generation_and_reports_errors() {
    let mock = MockDapInspector::new(4);
    mock.set_evaluate_ok("x", "42", Some("int"), 0);
    mock.set_evaluate_error("bad", "CS0103: bad does not exist");

    let result = evaluate_hover_datatip(1, 4, 3, "x", &mock).unwrap().unwrap();
    assert_eq!(result.session_id, 1);
    assert_eq!(result.stop_generation, 4);
    assert_eq!(result.frame_id, 3);
    assert_eq!(result.expression, "x");
    assert_eq!(result.value, "42");
    assert_eq!(result.type_name, "int");
    assert!(result.error_message.is_none());

    let calls = mock.evaluate_calls();
    assert_eq!(calls[0], ("x".to_string(), Some(3), "hover".to_string()));

    let failed = evaluate_hover_datatip(1, 4, 3, "bad", &mock).unwrap().unwrap();
    assert!(failed.error_message.as_deref().unwrap().contains("CS0103"));

    assert!(evaluate_hover_datatip(1, 4, 3, "   ", &mock).unwrap().is_none());
    assert!(evaluate_hover_datatip(1, 3, 3, "x", &mock).unwrap().is_none());

    let late_mock = MockDapInspector::new(8);
    late_mock.set_evaluate_ok("late", "1", Some("int"), 0);
    let hook_mock = late_mock.clone();
    late_mock.on_evaluate(move |expr| {
        if expr == "late" {
            hook_mock.bump_generation();
        }
    });
    assert!(evaluate_hover_datatip(1, 8, 3, "late", &late_mock).unwrap().is_none());
}

#[test]
fn pinned_datatip_store_persists_anchors_and_supports_operations() {
    let dir = temp_dir("pinned");
    let source = write_file(&dir, "Program.cs", "class Program {}");
    let canonical = fs::canonicalize(&source).unwrap().to_string_lossy().into_owned();
    let store = PinnedDataTipStore::new(&dir);
    assert!(store.pin(&source, 12, "   ", None).is_err());
    assert!(store.pin(&source, 0, "order.Total", None).is_err());

    let first = store.pin(&source, 12, "order.Total", Some("Program.Main()")).unwrap();
    assert_eq!(first.canonical_path, canonical);
    assert_eq!(first.line, 12);
    assert_eq!(first.expression, "order.Total");
    assert!(!first.is_available);
    assert_eq!(first.value, "");
    let second = store.pin(&source, 20, "items.Count", None).unwrap();
    assert_ne!(first.id, second.id);

    assert!(store.update_note(&first.id, "watch total"));
    assert!(store.update_position(&first.id, 12.5, -4.0));
    assert!(store.set_collapsed(&first.id, true));
    assert!(!store.update_note("missing", "x"));
    assert!(!store.update_position("missing", 1.0, 2.0));
    assert!(!store.set_collapsed("missing", true));

    assert!(dir.join("debug-pinned-datatips.json").exists());
    let reloaded = PinnedDataTipStore::new(&dir);
    let all = reloaded.list_all();
    assert_eq!(all.len(), 2);
    let stored = all.iter().find(|record| record.id == first.id).unwrap();
    assert_eq!(stored.note, "watch total");
    assert_eq!(stored.offset_x, 12.5);
    assert_eq!(stored.offset_y, -4.0);
    assert!(stored.collapsed);
    assert!(!stored.is_available);
    assert_eq!(stored.value, "");

    let for_file = reloaded.list_for_file(&source);
    assert_eq!(for_file.len(), 2);
    assert!(store.unpin(&first.id));
    assert!(!store.unpin(&first.id));
    assert_eq!(PinnedDataTipStore::new(&dir).list_all().len(), 1);
    reloaded.clear_all();
    assert!(PinnedDataTipStore::new(&dir).list_all().is_empty());
}

#[test]
fn refresh_pinned_datatips_refreshes_matching_file_and_dims_out_of_scope() {
    let dir = temp_dir("pinned-refresh");
    let file_a = write_file(&dir, "A.cs", "class A {}");
    let file_b = write_file(&dir, "B.cs", "class B {}");
    let store = PinnedDataTipStore::new(&dir);
    let pin_a = store.pin(&file_a, 10, "order.Total", Some("A.Run()")).unwrap();
    let pin_b = store.pin(&file_b, 5, "items.Count", Some("B.Run()")).unwrap();

    let mock = MockDapInspector::new(2);
    mock.set_evaluate_ok("order.Total", "10", Some("decimal"), 0);
    mock.set_evaluate_error("items.Count", "not in scope");

    let tracker = VariableChangeTracker::new();
    let rows = store.refresh_pinned_datatips(
        1,
        2,
        7,
        Some(&file_a),
        Some("A.Run()"),
        None,
        true,
        &tracker,
        &mock,
    );
    assert_eq!(rows.len(), 2);
    let row = |id: &str| rows.iter().find(|record| record.id == id).unwrap();
    assert!(row(&pin_a.id).is_available);
    assert_eq!(row(&pin_a.id).value, "10");
    assert_eq!(row(&pin_a.id).type_name, "decimal");
    assert!(!row(&pin_a.id).changed);
    assert!(row(&pin_a.id).error_message.is_none());
    assert!(!row(&pin_b.id).is_available);
    assert_eq!(row(&pin_b.id).value, "");
    assert!(row(&pin_b.id).error_message.is_none());

    mock.set_evaluate_ok("order.Total", "11", Some("decimal"), 0);
    mock.set_generation(3);
    let rows2 = store.refresh_pinned_datatips(
        1,
        3,
        7,
        Some(&file_a),
        Some("A.Run()"),
        None,
        true,
        &tracker,
        &mock,
    );
    let row2 = |id: &str| rows2.iter().find(|record| record.id == id).unwrap();
    assert!(row2(&pin_a.id).changed);
    assert_eq!(row2(&pin_a.id).value, "11");
    assert!(!row2(&pin_b.id).is_available);

    let calls_before_running = mock.evaluate_calls().len();
    let rows_running = store.refresh_pinned_datatips(
        1,
        3,
        7,
        Some(&file_a),
        Some("A.Run()"),
        None,
        false,
        &tracker,
        &mock,
    );
    assert_eq!(rows_running.len(), 2);
    assert!(rows_running.iter().all(|record| !record.is_available && record.value.is_empty()));
    assert_eq!(mock.evaluate_calls().len(), calls_before_running);
    for record in &rows_running {
        let stored = store.list_all().into_iter().find(|s| s.id == record.id).unwrap();
        assert_eq!(record.note, stored.note);
        assert_eq!(record.offset_x, stored.offset_x);
        assert_eq!(record.offset_y, stored.offset_y);
        assert_eq!(record.collapsed, stored.collapsed);
        assert_eq!(record.expression, stored.expression);
        assert_eq!(record.canonical_path, stored.canonical_path);
        assert_eq!(record.line, stored.line);
    }

    mock.set_paused(false);
    let rows_adapter_running = store.refresh_pinned_datatips(
        1,
        3,
        7,
        Some(&file_a),
        Some("A.Run()"),
        None,
        true,
        &tracker,
        &mock,
    );
    assert!(rows_adapter_running.iter().all(|record| !record.is_available));
    assert_eq!(store.list_all().len(), 2);

    // Stale response during refresh dims every anchor instead of showing stale values.
    let stale_mock = MockDapInspector::new(6);
    stale_mock.set_evaluate_ok("order.Total", "99", Some("decimal"), 0);
    let hook_mock = stale_mock.clone();
    stale_mock.on_evaluate(move |expr| {
        if expr == "order.Total" {
            hook_mock.bump_generation();
        }
    });
    let rows_stale = store.refresh_pinned_datatips(
        1,
        6,
        7,
        Some(&file_a),
        Some("A.Run()"),
        None,
        true,
        &tracker,
        &stale_mock,
    );
    assert!(rows_stale.iter().all(|record| !record.is_available && record.value.is_empty()));
}

#[test]
fn pinned_datatips_evaluate_only_in_their_file_and_method() {
    let dir = temp_dir("pinned-scope");
    let file_a = write_file(&dir, "A.cs", "class A {}");
    let file_b = write_file(&dir, "B.cs", "class B {}");
    let store = PinnedDataTipStore::new(&dir);
    // Pinned while not paused there: binds at the first stop on its line.
    let pin = store.pin(&file_a, 10, "total", None).unwrap();
    let mock = MockDapInspector::new(2);
    mock.set_evaluate_ok("total", "1", None, 0);
    let tracker = VariableChangeTracker::new();
    let available = |store: &PinnedDataTipStore,
                     file: Option<&str>,
                     method: &str,
                     line: Option<u32>| {
        let rows = store.refresh_pinned_datatips(
            1,
            2,
            7,
            file,
            Some(method),
            line,
            true,
            &tracker,
            &mock,
        );
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, pin.id);
        assert!(rows[0].error_message.is_none());
        rows[0].is_available
    };

    // Another line, a caller frame (no stop line) and another file do not bind.
    assert!(!available(&store, Some(&file_a), "A.First()", Some(3)));
    assert!(!available(&store, Some(&file_a), "A.First()", None));
    assert!(!available(&store, Some(&file_b), "A.First()", Some(10)));
    assert!(mock.evaluate_calls().is_empty());
    assert!(available(&store, Some(&file_a), "A.First()", Some(10)));

    let calls = mock.evaluate_calls().len();
    assert!(!available(&store, Some(&file_a), "A.Second()", Some(10)));
    assert!(!available(&store, Some(&file_b), "A.First()", Some(10)));
    assert!(!available(&store, None, "A.First()", Some(10)));
    assert_eq!(mock.evaluate_calls().len(), calls);

    // The binding is saved, and holds for any line of the method.
    let reloaded = PinnedDataTipStore::new(&dir);
    assert!(available(&reloaded, Some(&file_a), "A.First()", Some(12)));
    assert!(!available(&reloaded, Some(&file_a), "A.Second()", Some(10)));
}

#[test]
fn pinned_datatips_saved_without_a_method_still_load_and_bind() {
    let dir = temp_dir("pinned-legacy");
    let file = write_file(&dir, "A.cs", "class A {}");
    let canonical = PinnedDataTipStore::new(&dir)
        .pin(&file, 4, "x", None)
        .unwrap()
        .canonical_path;
    fs::write(
        dir.join("debug-pinned-datatips.json"),
        serde_json::json!({
            "version": 1,
            "anchors": [{"id": "pin-1", "canonical_path": canonical, "line": 4, "expression": "x"}],
        })
        .to_string(),
    )
    .unwrap();
    let store = PinnedDataTipStore::new(&dir);
    let mock = MockDapInspector::new(2);
    mock.set_evaluate_ok("x", "5", None, 0);
    let rows = store.refresh_pinned_datatips(
        1,
        2,
        7,
        Some(&file),
        Some("A.Run()"),
        Some(4),
        true,
        &VariableChangeTracker::new(),
        &mock,
    );
    assert!(rows[0].is_available);
    assert_eq!(rows[0].value, "5");
}

// ---------------------------------------------------------------------------
// Inline Exception Helper (#819)
// ---------------------------------------------------------------------------

fn raw_exception(
    exception_id: &str,
    type_name: Option<&str>,
    message: Option<&str>,
    description: Option<&str>,
    stack_trace: Option<&str>,
    inner: Option<RawDapExceptionInfo>,
) -> RawDapExceptionInfo {
    RawDapExceptionInfo {
        break_mode: "always".to_string(),
        exception_id: exception_id.to_string(),
        description: description.map(str::to_string),
        type_name: type_name.map(str::to_string),
        message: message.map(str::to_string),
        stack_trace: stack_trace.map(str::to_string),
        inner_exceptions: inner.into_iter().collect(),
    }
}

#[test]
fn build_exception_helper_combines_adapter_info_and_variable_inner_exception_chain() {
    let mock = MockDapInspector::new(2);
    mock.set_exception_info(Ok(Some(raw_exception(
        "System.InvalidOperationException",
        Some("System.InvalidOperationException"),
        Some("Outer failed"),
        Some("An exception occurred"),
        Some("at App.Run()"),
        Some(raw_exception(
            "System.ArgumentException",
            Some("System.ArgumentException"),
            Some("Raw inner"),
            None,
            Some("at Raw()"),
            None,
        )),
    ))));
    mock.set_evaluate_ok(
        "$exception",
        "Outer failed",
        Some("System.InvalidOperationException"),
        500,
    );
    mock.set_variables(
        500,
        vec![
            raw_var("Message", "\"Outer failed\"", Some("string"), 0),
            raw_var(
                "InnerException",
                "System.ArgumentException: Inner failed",
                Some("System.ArgumentException"),
                600,
            ),
        ],
    );
    mock.set_variables(
        600,
        vec![
            raw_var("Message", "\"Inner failed\"", Some("string"), 0),
            raw_var("StackTrace", "\"at Inner()\"", Some("string"), 0),
            raw_var("InnerException", "Root cause", Some("System.Exception"), 0),
        ],
    );

    let helper = build_exception_helper(
        1,
        2,
        9,
        7,
        Some("/workspace/Program.cs"),
        Some(42),
        &|_| true,
        &mock,
    )
    .unwrap();
    assert_eq!(helper.session_id, 1);
    assert_eq!(helper.stop_generation, 2);
    assert_eq!(helper.thread_id, 9);
    assert_eq!(helper.break_status, "always");
    assert_eq!(helper.exception_type, "System.InvalidOperationException");
    assert_eq!(helper.message, "Outer failed");
    assert_eq!(helper.failure_detail.as_deref(), Some("An exception occurred"));
    assert_eq!(helper.source_file.as_deref(), Some("/workspace/Program.cs"));
    assert_eq!(helper.source_line, Some(42));
    assert_eq!(helper.exception_variables_ref, 500);
    assert!(helper.break_when_thrown_enabled);

    assert_eq!(helper.inner_exceptions.len(), 2);
    assert_eq!(helper.inner_exceptions[0].exception_type, "System.ArgumentException");
    assert_eq!(helper.inner_exceptions[0].message, "Inner failed");
    assert_eq!(helper.inner_exceptions[0].stack_trace.as_deref(), Some("at Inner()"));
    assert_eq!(helper.inner_exceptions[0].variables_reference, 600);
    assert_eq!(helper.inner_exceptions[1].exception_type, "System.Exception");
    assert_eq!(helper.inner_exceptions[1].message, "Root cause");
    assert!(helper.inner_exceptions[1].stack_trace.is_none());
    assert_eq!(helper.inner_exceptions[1].variables_reference, 0);

    let calls = mock.evaluate_calls();
    assert_eq!(calls[0], ("$exception".to_string(), Some(7), "watch".to_string()));
}

#[test]
fn build_exception_helper_handles_partial_adapter_and_raw_fallback() {
    let mock = MockDapInspector::new(1);
    mock.set_exception_info(Ok(Some(raw_exception(
        "Custom.Boom",
        None,
        None,
        Some("Old text"),
        None,
        Some(raw_exception("Inner.Type", Some("Inner.Type"), Some("Inner text"), None, None, None)),
    ))));
    mock.set_evaluate_error("$exception", "not supported by adapter");

    let helper =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &mock).unwrap();
    assert_eq!(helper.break_status, "always");
    assert_eq!(helper.exception_type, "Custom.Boom");
    assert_eq!(helper.message, "Old text");
    assert_eq!(helper.failure_detail.as_deref(), Some("Old text"));
    assert_eq!(helper.exception_variables_ref, 0);
    assert_eq!(helper.inner_exceptions.len(), 1);
    assert_eq!(helper.inner_exceptions[0].exception_type, "Inner.Type");
    assert_eq!(helper.inner_exceptions[0].message, "Inner text");

    let fallback_mock = MockDapInspector::new(1);
    fallback_mock.set_exception_info(Err("exceptionInfo not supported".to_string()));
    fallback_mock.set_evaluate_ok(
        "$exception",
        "Boom occurred",
        Some("System.NullReferenceException"),
        0,
    );
    let fallback =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &fallback_mock).unwrap();
    assert_eq!(fallback.break_status, "userUnhandled");
    assert_eq!(fallback.exception_type, "System.NullReferenceException");
    assert_eq!(fallback.message, "Boom occurred");
    assert!(fallback.failure_detail.is_none());
    assert_eq!(fallback.exception_variables_ref, 0);
    assert!(fallback.inner_exceptions.is_empty());
}

#[test]
fn build_exception_helper_raw_fallback_keeps_all_sibling_inner_exceptions() {
    let mut raw = raw_exception(
        "System.AggregateException",
        Some("System.AggregateException"),
        Some("Aggregate"),
        None,
        None,
        None,
    );
    raw.inner_exceptions = (1..=12)
        .map(|index| {
            raw_exception(
                "System.Exception",
                Some("System.Exception"),
                Some(&format!("inner {index}")),
                None,
                None,
                None,
            )
        })
        .collect();
    let mock = MockDapInspector::new(1);
    mock.set_exception_info(Ok(Some(raw)));
    mock.set_evaluate_error("$exception", "not supported by adapter");
    let helper =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &mock).unwrap();
    assert_eq!(helper.inner_exceptions.len(), 12);
    assert_eq!(helper.inner_exceptions[0].message, "inner 1");
    assert_eq!(helper.inner_exceptions[11].message, "inner 12");
}

#[test]
fn build_exception_helper_bounds_inner_exception_depth_and_cycles() {
    let mock = MockDapInspector::new(1);
    mock.set_exception_info(Ok(Some(raw_exception(
        "System.Exception",
        Some("System.Exception"),
        Some("Outer"),
        None,
        None,
        None,
    ))));
    mock.set_evaluate_ok("$exception", "Outer", Some("System.Exception"), 1000);
    mock.set_variables(
        1000,
        vec![raw_var("InnerException", "T1", Some("T1"), 1001)],
    );
    for level in 1..=12u64 {
        let reference = 1000 + level;
        let next_reference = if level < 12 { reference + 1 } else { 1001 };
        mock.set_variables(
            reference,
            vec![
                raw_var("Message", &format!("\"m{level}\""), Some("string"), 0),
                raw_var(
                    "InnerException",
                    &format!("T{}", level + 1),
                    Some(&format!("T{}", level + 1)),
                    next_reference,
                ),
            ],
        );
    }

    let helper =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| true, &mock).unwrap();
    assert_eq!(helper.inner_exceptions.len(), 10);
    assert_eq!(helper.inner_exceptions[0].message, "m1");
    assert_eq!(helper.inner_exceptions[9].message, "m10");
    assert_eq!(helper.inner_exceptions[9].variables_reference, 1010);

    // Self-cycle terminates safely after a single summary.
    let cycle_mock = MockDapInspector::new(1);
    cycle_mock.set_exception_info(Ok(None));
    cycle_mock.set_evaluate_ok("$exception", "Outer", Some("System.Exception"), 2000);
    cycle_mock.set_variables(
        2000,
        vec![raw_var("InnerException", "loop", Some("LoopException"), 2001)],
    );
    cycle_mock.set_variables(
        2001,
        vec![
            raw_var("Message", "\"loop message\"", Some("string"), 0),
            raw_var("InnerException", "loop", Some("LoopException"), 2001),
        ],
    );
    let cycle =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| true, &cycle_mock).unwrap();
    assert_eq!(cycle.inner_exceptions.len(), 1);
    assert_eq!(cycle.inner_exceptions[0].message, "loop message");
    assert_eq!(cycle.inner_exceptions[0].variables_reference, 2001);
    assert_eq!(
        cycle_mock
            .variables_calls()
            .iter()
            .filter(|reference| **reference == 2001)
            .count(),
        1
    );
}

#[test]
fn build_exception_helper_discards_stale_generation() {
    let mock = MockDapInspector::new(3);
    mock.set_exception_info(Ok(Some(raw_exception(
        "System.Exception",
        Some("System.Exception"),
        Some("Outer"),
        None,
        None,
        None,
    ))));
    mock.set_evaluate_ok("$exception", "Outer", Some("System.Exception"), 0);
    let hook_mock = mock.clone();
    mock.on_evaluate(move |_| {
        hook_mock.bump_generation();
    });
    let error =
        build_exception_helper(1, 3, 2, 3, None, None, &|_| true, &mock).unwrap_err();
    assert!(error.to_lowercase().contains("stale"));
}

#[test]
fn build_exception_helper_rejects_empty_adapter_and_eval_without_fabricating() {
    let mock_none = MockDapInspector::new(1);
    mock_none.set_exception_info(Ok(None));
    mock_none.set_evaluate_error("$exception", "no exception");
    assert!(build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &mock_none).is_err());

    let mock_empty_eval = MockDapInspector::new(1);
    mock_empty_eval.set_exception_info(Err("not paused on exception".to_string()));
    mock_empty_eval.set_evaluate_ok("$exception", "   ", Some("  "), 0);
    assert!(build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &mock_empty_eval).is_err());
}

#[test]
fn build_exception_helper_fallback_break_status_uses_lookup_setting() {
    let fallback_mock = MockDapInspector::new(1);
    fallback_mock.set_exception_info(Ok(None));
    fallback_mock.set_evaluate_ok(
        "$exception",
        "Boom occurred",
        Some("System.NullReferenceException"),
        0,
    );
    let helper = build_exception_helper(
        1,
        1,
        2,
        3,
        None,
        None,
        &|exception_type| exception_type == "System.NullReferenceException",
        &fallback_mock,
    )
    .unwrap();
    assert!(helper.break_when_thrown_enabled);
    assert_eq!(helper.break_status, "always");

    let off = build_exception_helper(
        1,
        1,
        2,
        3,
        None,
        None,
        &|_| false,
        &fallback_mock,
    )
    .unwrap();
    assert!(!off.break_when_thrown_enabled);
    assert_eq!(off.break_status, "userUnhandled");
}

#[test]
fn build_exception_helper_reads_all_plural_inner_exceptions_and_skips_duplicate_singular() {
    let mock = MockDapInspector::new(1);
    mock.set_exception_info(Ok(None));
    mock.set_evaluate_ok(
        "$exception",
        "Aggregate failure",
        Some("System.AggregateException"),
        1000,
    );
    mock.set_variables(
        1000,
        vec![
            raw_var("Message", "\"Aggregate failure\"", Some("string"), 0),
            raw_var(
                "InnerException",
                "System.ArgumentException: first",
                Some("System.ArgumentException"),
                2500,
            ),
            raw_var(
                "InnerExceptions",
                "{System.Exception[3]}",
                Some("System.Collections.ObjectModel.ReadOnlyCollection<System.Exception>"),
                3000,
            ),
        ],
    );
    mock.set_variables(
        2500,
        vec![raw_var("Message", "\"first\"", Some("string"), 0)],
    );
    mock.set_variables(
        3000,
        vec![
            raw_var("Count", "3", Some("int"), 0),
            raw_var("[0]", "one", Some("System.ArgumentException"), 2000),
            raw_var("[1]", "two", Some("System.InvalidOperationException"), 2001),
            raw_var("[2]", "three", Some("System.Exception"), 2002),
        ],
    );
    mock.set_variables(
        2000,
        vec![
            raw_var("Message", "\"first message\"", Some("string"), 0),
            raw_var("StackTrace", "\"at One()\"", Some("string"), 0),
            raw_var(
                "InnerException",
                "nested",
                Some("System.Exception"),
                2003,
            ),
        ],
    );
    mock.set_variables(
        2001,
        vec![raw_var("Message", "\"second message\"", Some("string"), 0)],
    );
    mock.set_variables(
        2002,
        vec![raw_var("Message", "\"third message\"", Some("string"), 0)],
    );
    mock.set_variables(
        2003,
        vec![raw_var("Message", "\"nested message\"", Some("string"), 0)],
    );

    let helper =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &mock).unwrap();
    assert_eq!(helper.exception_type, "System.AggregateException");
    let summaries: Vec<(&str, &str, u64)> = helper
        .inner_exceptions
        .iter()
        .map(|inner| {
            (
                inner.exception_type.as_str(),
                inner.message.as_str(),
                inner.variables_reference,
            )
        })
        .collect();
    assert_eq!(
        summaries,
        vec![
            ("System.ArgumentException", "first message", 2000),
            ("System.Exception", "nested message", 2003),
            ("System.InvalidOperationException", "second message", 2001),
            ("System.Exception", "third message", 2002),
        ]
    );
    assert!(!mock
        .variables_calls()
        .iter()
        .any(|reference| *reference == 2500));
}

// The layout bundled netcoredbg reports for an `AggregateException` (#869).
#[test]
fn build_exception_helper_ignores_the_other_members_of_an_inner_collection() {
    let mock = MockDapInspector::new(1);
    mock.set_exception_info(Ok(None));
    mock.set_evaluate_ok(
        "$exception",
        "{System.AggregateException}",
        Some("System.AggregateException"),
        1,
    );
    let array = Some("System.Exception[]");
    let broken = Some("System.Reflection.TargetParameterCountException");
    let collection = "{System.Collections.ObjectModel.ReadOnlyCollection<System.Exception>}";
    let job = Some("System.InvalidOperationException");
    mock.set_variables(
        1,
        vec![
            raw_var("_rocView", "null", None, 9),
            raw_var("InnerExceptions", collection, None, 2),
        ],
    );
    mock.set_variables(
        2,
        vec![
            raw_var("list", "{System.Exception[2]}", array, 3),
            raw_var("Count", "2", Some("int"), 0),
            raw_var("Item", "{System.Reflection.TargetParameterCountException}", broken, 4),
            raw_var("Items", "{System.Exception[2]}", array, 5),
            raw_var("Static members", "", None, 6),
        ],
    );
    mock.set_variables(
        3,
        vec![
            raw_var("[0]", "{System.InvalidOperationException}", job, 7),
            raw_var("[1]", "{System.InvalidOperationException}", job, 8),
        ],
    );
    for (reference, message) in [(7, "\"First job\""), (8, "\"Second job\"")] {
        mock.set_variables(
            reference,
            vec![
                raw_var("Message", message, Some("string"), 0),
                raw_var("InnerException", "null", Some("System.Exception"), 9),
            ],
        );
    }

    let helper =
        build_exception_helper(1, 1, 2, 3, None, None, &|_| false, &mock).unwrap();
    let messages: Vec<&str> = helper
        .inner_exceptions
        .iter()
        .map(|inner| inner.message.as_str())
        .collect();
    assert_eq!(messages, ["First job", "Second job"]);
}

// ---------------------------------------------------------------------------
// Debug Console & Immediate Window (#824)
// ---------------------------------------------------------------------------

#[test]
fn debug_console_store_bounds_ring_buffer_filters_and_tracks_history() {
    let mut store = DebugConsoleStore::with_capacity(3);
    let mut seqs = Vec::new();
    for (index, message) in ["one", "two", "three", "four", "five"].iter().enumerate() {
        let category = match index {
            1 => DebugConsoleCategory::Stderr,
            2 => DebugConsoleCategory::DebugWrite,
            _ => DebugConsoleCategory::Stdout,
        };
        let appended = store.append(console_entry(1, category, message));
        seqs.push(appended.seq);
        assert!(appended.timestamp_ms > 0);
    }
    assert_eq!(seqs, vec![1, 2, 3, 4, 5]);

    let all = store.query(1, None, None);
    assert_eq!(all.len(), 3);
    assert_eq!(
        all.iter().map(|entry| entry.message.as_str()).collect::<Vec<_>>(),
        vec!["three", "four", "five"]
    );
    assert_eq!(all.iter().map(|entry| entry.seq).collect::<Vec<_>>(), vec![3, 4, 5]);

    let stderr = store.query(1, Some(DebugConsoleCategory::Stderr), None);
    assert!(stderr.is_empty());
    let debug_write = store.query(1, Some(DebugConsoleCategory::DebugWrite), None);
    assert_eq!(debug_write.len(), 1);
    assert_eq!(debug_write[0].message, "three");
    let searched = store.query(1, None, Some("FOUR"));
    assert_eq!(searched.len(), 1);
    assert_eq!(searched[0].message, "four");

    // Sessions have independent ring buffers and monotonic sequence numbers.
    let other = store.append(console_entry(2, DebugConsoleCategory::Stdout, "other"));
    assert_eq!(other.seq, 1);
    assert_eq!(store.evicted_count(1), 2);
    assert_eq!(store.clear(1), 5);
    assert_eq!(store.evicted_count(1), 0);
    assert!(store.query(1, None, None).is_empty());
    assert_eq!(store.query(2, None, None).len(), 1);
    let after_clear = store.append(console_entry(1, DebugConsoleCategory::Stdout, "six"));
    assert_eq!(after_clear.seq, 6);
    store.remove_session(1);
    assert!(store.query(1, None, None).is_empty());
    let after_remove = store.append(console_entry(1, DebugConsoleCategory::Stdout, "fresh"));
    assert_eq!(after_remove.seq, 1);

    // Up/Down recall history deduplicates consecutive commands.
    store.record_command(1, "x");
    store.record_command(1, "? y");
    store.record_command(1, "? y");
    store.record_command(1, "  ? y  ");
    store.record_command(1, "z");
    assert_eq!(store.history(1), vec!["x", "? y", "z"]);
    assert_eq!(store.recall_previous(1).as_deref(), Some("z"));
    assert_eq!(store.recall_previous(1).as_deref(), Some("? y"));
    assert_eq!(store.recall_previous(1).as_deref(), Some("x"));
    assert_eq!(store.recall_previous(1).as_deref(), Some("x"));
    assert_eq!(store.recall_next(1).as_deref(), Some("? y"));
    assert_eq!(store.recall_next(1).as_deref(), Some("z"));
    assert!(store.recall_next(1).is_none());
    assert!(store.recall_next(1).is_none());
}

#[test]
fn normalize_immediate_expression_handles_question_mark_shorthand() {
    assert_eq!(normalize_immediate_expression("? order.Items.Count"), "order.Items.Count");
    assert_eq!(normalize_immediate_expression("  ?  x = 42  "), "x = 42");
    assert_eq!(normalize_immediate_expression("order.Items.Count"), "order.Items.Count");
    assert_eq!(normalize_immediate_expression("?x"), "x");
    assert_eq!(normalize_immediate_expression("?"), "");
    assert_eq!(normalize_immediate_expression("   "), "");
}

#[test]
fn evaluate_immediate_appends_entries_history_and_handles_errors_and_running() {
    let mock = MockDapInspector::new(2);
    mock.set_evaluate_ok("order.Items.Count", "3", Some("int"), 0);
    mock.set_evaluate_error("bad", "CS0103: bad does not exist");
    let mut store = DebugConsoleStore::new();

    let output = evaluate_immediate(1, 2, 5, "? order.Items.Count", &mut store, &mock).unwrap();
    assert_eq!(output.category, DebugConsoleCategory::ReplOutput);
    assert_eq!(output.message, "3");
    assert_eq!(output.type_name.as_deref(), Some("int"));
    assert_eq!(output.variables_reference, 0);
    assert!(!output.has_children);

    let logged = store.query(1, None, None);
    assert_eq!(logged.len(), 2);
    assert_eq!(logged[0].category, DebugConsoleCategory::ReplInput);
    assert_eq!(logged[0].message, "? order.Items.Count");
    assert_eq!(logged[1].category, DebugConsoleCategory::ReplOutput);
    assert_eq!(logged[1].message, "3");
    assert!(logged[0].seq < output.seq);
    assert_eq!(logged[1].seq, output.seq);
    assert_eq!(store.history(1), vec!["? order.Items.Count"]);
    let calls = mock.evaluate_calls();
    assert_eq!(calls.len(), 1);
    assert_eq!(calls[0].0, "order.Items.Count");
    assert_eq!(calls[0].1, Some(5));
    assert_eq!(calls[0].2, "repl");

    let error = evaluate_immediate(1, 2, 5, "bad", &mut store, &mock).unwrap();
    assert_eq!(error.category, DebugConsoleCategory::ReplError);
    assert!(error.message.contains("CS0103"));
    let all = store.query(1, None, None);
    assert_eq!(all.len(), 4);
    assert_eq!(all[2].category, DebugConsoleCategory::ReplInput);
    assert_eq!(all[2].message, "bad");
    assert_eq!(all[3].seq, error.seq);
    assert!(all[2].seq < error.seq);
    assert_eq!(store.history(1), vec!["? order.Items.Count", "bad"]);
    assert_eq!(store.query(1, Some(DebugConsoleCategory::ReplError), None).len(), 1);
    assert_eq!(store.query(1, Some(DebugConsoleCategory::ReplOutput), None).len(), 1);

    let entries_before_empty = store.query(1, None, None).len();
    assert!(evaluate_immediate(1, 2, 5, "   ", &mut store, &mock).is_err());
    assert_eq!(store.query(1, None, None).len(), entries_before_empty);

    let calls_before_running = mock.evaluate_calls().len();
    mock.set_paused(false);
    let running = evaluate_immediate(1, 2, 5, "? x", &mut store, &mock).unwrap();
    assert_eq!(running.category, DebugConsoleCategory::ReplError);
    assert!(running.message.to_lowercase().contains("paused"));
    assert_eq!(mock.evaluate_calls().len(), calls_before_running);
}

#[test]
fn evaluate_immediate_discards_stale_response_without_output_entry() {
    let mock = MockDapInspector::new(7);
    mock.set_evaluate_ok("late", "1", Some("int"), 0);
    let hook_mock = mock.clone();
    mock.on_evaluate(move |expr| {
        if expr == "late" {
            hook_mock.bump_generation();
        }
    });
    let mut store = DebugConsoleStore::new();
    let error = evaluate_immediate(1, 7, 5, "? late", &mut store, &mock).unwrap_err();
    assert!(error.to_lowercase().contains("stale"));
    let entries = store.query(1, None, None);
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].category, DebugConsoleCategory::ReplInput);
    assert!(store.query(1, Some(DebugConsoleCategory::ReplOutput), None).is_empty());
    assert!(store.query(1, Some(DebugConsoleCategory::ReplError), None).is_empty());
}

// ---------------------------------------------------------------------------
// Visual Studio .NET Collection/Object Proxies & Summaries
// ---------------------------------------------------------------------------

#[test]
fn enriches_and_expands_list_with_count_object_previews_and_raw_view() {
    let mock = MockDapInspector::new(3);
    mock.set_variables(
        2,
        vec![
            raw_var("_items", "{Developer[4]}", Some("Developer[]"), 4),
            raw_var("_size", "2", Some("int"), 0),
            raw_var("_version", "2", Some("int"), 0),
            raw_var("Count", "2", Some("int"), 0),
            raw_var(
                "System.Collections.IList.IsFixedSize",
                "false",
                Some("bool"),
                0,
            ),
            raw_var(
                "Item",
                "{System.Reflection.TargetParameterCountException}",
                Some("System.Reflection.TargetParameterCountException"),
                6,
            ),
            raw_var("Static members", "", None, 8),
        ],
    );
    mock.set_variables(
        4,
        vec![
            raw_var("[0]", "{Developer}", Some("Developer"), 10),
            raw_var("[1]", "{Developer}", Some("Developer"), 11),
            raw_var("[2]", "null", Some("Developer"), 0),
            raw_var("[3]", "null", Some("Developer"), 0),
        ],
    );
    mock.set_variables(
        10,
        vec![
            raw_var("Name", "\"Alice\"", Some("string"), 0),
            raw_var("Language", "\"C#\"", Some("string"), 0),
        ],
    );
    mock.set_variables(
        11,
        vec![
            raw_var("Name", "\"Bob\"", Some("string"), 0),
            raw_var("Language", "\"Rust\"", Some("string"), 0),
        ],
    );

    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let mut node = DebugVariableNode {
        id: "dev".to_string(),
        name: "developers".to_string(),
        value: "{System.Collections.Generic.List<Developer>}".to_string(),
        type_name: "System.Collections.Generic.List<Developer>".to_string(),
        evaluate_name: Some("developers".to_string()),
        variables_reference: 2,
        has_children: true,
        changed: false,
        error_message: None,
        can_set_value: false,
    };

    enrich_node_summary(1, 3, &mut node, &store, &mock);
    assert_eq!(node.value, "Count = 2");

    // Repeated summary/expand hits cache without redundant DAP calls for ref 2.
    let calls_after_summary = mock.variables_calls().len();
    assert_eq!(calls_after_summary, 1);

    let children =
        expand_variable_children_enriched(1, 3, 2, &[], &tracker, &store, &mock).unwrap();
    assert_eq!(children.len(), 3);
    assert_eq!(children[0].name, "[0]");
    assert_eq!(children[0].value, "{ Name = \"Alice\", Language = \"C#\" }");
    assert_eq!(children[1].name, "[1]");
    assert_eq!(children[1].value, "{ Name = \"Bob\", Language = \"Rust\" }");
    assert_eq!(children[2].name, "Raw View");
    assert_ne!(children[2].variables_reference & VIRTUAL_VAR_REF_BIT, 0);
    assert!(children[2].has_children);

    // Expanding Raw View returns raw DAP fields without re-wrapping.
    let raw = expand_variable_children_enriched(
        1,
        3,
        children[2].variables_reference,
        &[2],
        &tracker,
        &store,
        &mock,
    )
    .unwrap();
    assert!(raw.iter().any(|item| item.name == "_items"));
    assert!(raw.iter().any(|item| item.name == "_size"));
}

#[test]
fn list_elements_and_their_members_are_named_through_the_indexer() {
    let named = |name: &str, value: &str, reference: u64, evaluate: &str| RawDapVariable {
        evaluate_name: Some(evaluate.to_string()),
        ..raw_var(name, value, None, reference)
    };
    let mock = MockDapInspector::new(3);
    mock.set_variables(
        2,
        vec![
            named("_items", "{Order[4]}", 4, "orders._items"),
            named("_size", "1", 0, "orders._size"),
        ],
    );
    mock.set_variables(4, vec![named("[0]", "{Order}", 10, "orders._items[0]")]);
    mock.set_variables(
        10,
        vec![named("Lines", "{List}", 11, "orders._items[0].Lines")],
    );
    mock.set_variables(
        11,
        vec![
            named("_items", "{int[4]}", 12, "orders._items[0].Lines._items"),
            named("_size", "1", 0, "orders._items[0].Lines._size"),
        ],
    );
    mock.set_variables(
        12,
        vec![named("[0]", "7", 0, "orders._items[0].Lines._items[0]")],
    );

    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let first = |reference: u64| {
        expand_variable_children_enriched(1, 3, reference, &[], &tracker, &store, &mock)
            .unwrap()
            .remove(0)
            .evaluate_name
            .unwrap()
    };

    assert_eq!(first(2), "orders[0]");
    assert_eq!(first(10), "orders[0].Lines");
    assert_eq!(first(11), "orders[0].Lines[0]");
}

#[test]
fn enriches_and_expands_dictionary_entries_with_key_value_and_raw_view() {
    let mock = MockDapInspector::new(4);
    mock.set_variables(
        3,
        vec![
            raw_var("_entries", "{Entry[3]}", Some("Entry[]"), 10),
            raw_var("_count", "3", Some("int"), 0),
            raw_var("_freeCount", "1", Some("int"), 0),
        ],
    );
    mock.set_variables(
        10,
        vec![
            raw_var("[0]", "{Entry}", Some("Entry"), 20),
            raw_var("[1]", "{Entry}", Some("Entry"), 21),
            raw_var("[2]", "{Entry}", Some("Entry"), 22),
        ],
    );
    mock.set_variables(
        20,
        vec![
            raw_var("next", "-1", Some("int"), 0),
            raw_var("key", "\"a\"", Some("string"), 0),
            raw_var("value", "1", Some("int"), 0),
        ],
    );
    mock.set_variables(
        21,
        vec![
            raw_var("next", "-3", Some("int"), 0),
            raw_var("key", "\"deleted\"", Some("string"), 0),
            raw_var("value", "99", Some("int"), 0),
        ],
    );
    mock.set_variables(
        22,
        vec![
            raw_var("next", "-1", Some("int"), 0),
            raw_var("key", "\"b\"", Some("string"), 0),
            raw_var("value", "2", Some("int"), 0),
        ],
    );

    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let mut eval = DebugEvaluateResult {
        session_id: 1,
        stop_generation: 4,
        frame_id: 1,
        expression: "dict".to_string(),
        value: "{System.Collections.Generic.Dictionary<string, int>}".to_string(),
        type_name: "System.Collections.Generic.Dictionary<string, int>".to_string(),
        variables_reference: 3,
        has_children: true,
        error_message: None,
    };

    enrich_evaluate_result(1, 4, &mut eval, &store, &mock);
    assert_eq!(eval.value, "Count = 2");

    let children =
        expand_variable_children_enriched(1, 4, 3, &[], &tracker, &store, &mock).unwrap();
    assert_eq!(children.len(), 3);
    assert_eq!(children[0].name, "[0]");
    assert_eq!(children[0].value, "[\"a\", 1]");
    assert_eq!(children[1].name, "[1]");
    assert_eq!(children[1].value, "[\"b\", 2]");
    assert_eq!(children[2].name, "Raw View");

    let pair = expand_variable_children_enriched(
        1,
        4,
        children[0].variables_reference,
        &[3],
        &tracker,
        &store,
        &mock,
    )
    .unwrap();
    assert_eq!(pair.len(), 2);
    assert_eq!(pair[0].name, "Key");
    assert_eq!(pair[0].value, "\"a\"");
    assert_eq!(pair[1].name, "Value");
    assert_eq!(pair[1].value, "1");
}

#[test]
fn filters_target_parameter_count_errors_and_groups_non_public_members() {
    let mock = MockDapInspector::new(5);
    mock.set_variables(
        50,
        vec![
            raw_var("Name", "\"Alice\"", Some("string"), 0),
            raw_var("Age", "30", Some("int"), 0),
            raw_var("_secret", "42", Some("int"), 0),
            raw_var("<Id>k__BackingField", "7", Some("int"), 0),
            raw_var(
                "System.IEquatable<User>.Equals",
                "false",
                Some("bool"),
                0,
            ),
            raw_var(
                "Item",
                "{System.Reflection.TargetParameterCountException}",
                Some("System.Reflection.TargetParameterCountException"),
                60,
            ),
            raw_var("Static members", "", None, 70),
        ],
    );

    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let children =
        expand_variable_children_enriched(1, 5, 50, &[], &tracker, &store, &mock).unwrap();
    let names: Vec<&str> = children.iter().map(|n| n.name.as_str()).collect();
    assert_eq!(
        names,
        vec!["Age", "Name", "Non-Public members", "Static members"]
    );
    let non_public = children
        .iter()
        .find(|n| n.name == "Non-Public members")
        .unwrap();
    let inner = expand_variable_children_enriched(
        1,
        5,
        non_public.variables_reference,
        &[50],
        &tracker,
        &store,
        &mock,
    )
    .unwrap();
    assert_eq!(inner.len(), 3);
    assert!(inner.iter().any(|n| n.name == "_secret"));
    assert!(inner.iter().any(|n| n.name == "<Id>k__BackingField"));
}

#[test]
fn strips_array_braces_and_preserves_cycle_protection() {
    let mock = MockDapInspector::new(2);
    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let mut arr = DebugVariableNode {
        id: "arr".to_string(),
        name: "args".to_string(),
        value: "{string[0]}".to_string(),
        type_name: "string[]".to_string(),
        evaluate_name: Some("args".to_string()),
        variables_reference: 0,
        has_children: false,
        changed: false,
        error_message: None,
        can_set_value: false,
    };
    enrich_node_summary(1, 2, &mut arr, &store, &mock);
    assert_eq!(arr.value, "string[0]");

    let cycle =
        expand_variable_children_enriched(1, 2, 10, &[10], &tracker, &store, &mock).unwrap();
    assert_eq!(cycle.len(), 1);
    assert!(cycle[0].error_message.as_deref().unwrap().to_lowercase().contains("cycle"));
}

#[test]
fn stack_pages_are_top_first_and_skip_unused_capacity() {
    let mock = MockDapInspector::new(1);
    mock.set_variables(
        1,
        vec![
            raw_var("_array", "{int[128]}", Some("int[]"), 2),
            raw_var("_size", "101", Some("int"), 0),
        ],
    );
    mock.set_variables(
        2,
        (0..128)
            .map(|i| raw_var(&format!("[{i}]"), &i.to_string(), Some("int"), 0))
            .collect(),
    );
    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let rows = expand_variable_children_enriched(1, 1, 1, &[], &tracker, &store, &mock).unwrap();
    assert_eq!(rows[0].value, "100");
    assert_eq!(rows[99].value, "1");
    assert!(rows[100].has_children);
    let tail = expand_variable_children_enriched(
        1,
        1,
        rows[100].variables_reference,
        &[1],
        &tracker,
        &store,
        &mock,
    )
    .unwrap();
    assert_eq!(
        mock.variables_calls.lock().unwrap().as_slice(),
        &[(1, None, None), (2, Some(1), Some(100)), (2, Some(0), Some(1))]
    );
    assert_eq!(tail[0].name, "[100]");
    assert_eq!(tail[0].value, "0");
}

#[test]
fn hash_set_pages_skip_freed_slots_and_never_read_unused_capacity() {
    let mock = MockDapInspector::new(1);
    mock.set_variables(
        1,
        vec![
            raw_var("_entries", "{Entry[128]}", Some("Entry[]"), 2),
            raw_var("_count", "67", Some("int"), 0),
            raw_var("_freeCount", "2", Some("int"), 0),
        ],
    );
    mock.set_variables(
        2,
        (0..128)
            .map(|i| raw_var(&format!("[{i}]"), "{Entry}", Some("Entry"), 10 + i))
            .collect(),
    );
    for i in 0..67 {
        let next = if i == 0 || i == 64 { "-3" } else { "-1" };
        mock.set_variables(
            10 + i,
            vec![
                raw_var("Next", next, Some("int"), 0),
                raw_var("Value", &i.to_string(), Some("int"), 0),
            ],
        );
    }
    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let rows = expand_variable_children_enriched(1, 1, 1, &[], &tracker, &store, &mock).unwrap();
    assert_eq!(rows[0].value, "1");
    assert_eq!(rows[63].value, "65");
    let tail = expand_variable_children_enriched(
        1,
        1,
        rows[64].variables_reference,
        &[1],
        &tracker,
        &store,
        &mock,
    )
    .unwrap();
    assert_eq!(tail.len(), 1);
    assert_eq!(tail[0].value, "66");
    assert!(!mock.variables_calls().contains(&77));
}

#[test]
fn large_list_reads_only_requested_pages_and_rejects_stale_page_handles() {
    let mock = MockDapInspector::new(1);
    mock.set_variables(1, vec![
        raw_var("_items", "{int[1048576]}", Some("int[]"), 2),
        raw_var("_size", "1000000", Some("int"), 0),
    ]);
    mock.set_variables(2, (0..200)
        .map(|i| raw_var(&format!("[{i}]"), &i.to_string(), Some("int"), 0))
        .collect());
    let store = VirtualVariableStore::new();
    let tracker = VariableChangeTracker::new();
    let rows = expand_variable_children_enriched(1, 1, 1, &[], &tracker, &store, &mock).unwrap();
    let page = rows[100].variables_reference;
    assert_eq!(rows[100].name, "… (999900 more items)");
    assert_eq!(mock.variables_calls.lock().unwrap()[1], (2, Some(0), Some(100)));
    assert!(store.get(2, 1, page).is_none());
    assert!(store.get(1, 2, page).is_none());
    let next = expand_variable_children_enriched(1, 1, page, &[1], &tracker, &store, &mock).unwrap();
    assert_eq!(next[99].value, "199");
    assert_eq!(mock.variables_calls.lock().unwrap()[2], (2, Some(100), Some(100)));
    assert_eq!(store.edit_parent(1, 1, page, "[100]"), Some(2));
    store.invalidate_values(1);
    assert!(store.edit_parent(1, 1, page, "[100]").is_none());
}
#[test]
fn stop_cache_keeps_recursive_frame_change_tracking_by_raw_depth() {
    let cache = StopInspectionCache::new();
    let tracker = VariableChangeTracker::new();
    let mock = MockDapInspector::new(1);
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(202, "App.Recurse(int)", None, None, Some("App"), None),
            raw_frame(201, "App.Recurse(int)", None, None, Some("App"), None),
            raw_frame(200, "App.Main()", None, None, Some("App"), None),
        ],
    );
    mock.set_scopes(202, vec![raw_scope("Locals", 500)]);
    mock.set_scopes(201, vec![raw_scope("Locals", 501)]);
    mock.set_variables(500, vec![raw_var("depth", "2", Some("int"), 0)]);
    mock.set_variables(501, vec![raw_var("depth", "1", Some("int"), 0)]);

    let top = cache
        .load_variables(1, 1, 1, 202, None, 0, None, &tracker, &mock)
        .unwrap();
    let bottom = cache
        .load_variables(1, 1, 1, 201, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(!top.locals[0].changed);
    assert!(!bottom.locals[0].changed);
    assert_eq!(top.locals[0].value, "2");
    assert_eq!(bottom.locals[0].value, "1");

    // Next stop uses new temporary DAP frame IDs, but the same recursive
    // frames keep their stable depth-from-bottom identities.
    mock.set_generation(2);
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(302, "App.Recurse(int)", None, None, Some("App"), None),
            raw_frame(301, "App.Recurse(int)", None, None, Some("App"), None),
            raw_frame(300, "App.Main()", None, None, Some("App"), None),
        ],
    );
    mock.set_scopes(302, vec![raw_scope("Locals", 510)]);
    mock.set_scopes(301, vec![raw_scope("Locals", 511)]);
    mock.set_variables(510, vec![raw_var("depth", "3", Some("int"), 0)]);
    mock.set_variables(511, vec![raw_var("depth", "1", Some("int"), 0)]);

    let top2 = cache
        .load_variables(1, 2, 1, 302, None, 0, None, &tracker, &mock)
        .unwrap();
    let bottom2 = cache
        .load_variables(1, 2, 1, 301, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(top2.locals[0].changed, "top recursive frame changed");
    assert!(!bottom2.locals[0].changed, "bottom recursive frame unchanged");
    assert_eq!(top2.locals[0].value, "3");
    assert_eq!(bottom2.locals[0].value, "1");

    let bottom3 = cache
        .load_variables(1, 2, 1, 301, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(!bottom3.locals[0].changed, "repeat read stays stable");
    let top3 = cache
        .load_variables(1, 2, 1, 302, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(top3.locals[0].changed, "repeat read keeps changed=true");
}

#[test]
fn stop_cache_drops_change_entries_for_frames_no_longer_on_the_stack() {
    let cache = StopInspectionCache::new();
    let tracker = VariableChangeTracker::new();
    let mock = MockDapInspector::new(1);
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(11, "App.Helper()", None, None, Some("App"), None),
            raw_frame(10, "App.Main()", None, None, Some("App"), None),
        ],
    );
    mock.set_scopes(11, vec![raw_scope("Locals", 600)]);
    mock.set_variables(600, vec![raw_var("x", "1", Some("int"), 0)]);
    let first = cache
        .load_variables(1, 1, 1, 11, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(!first.locals[0].changed);

    // Helper disappears at stop 2; loading the remaining frame prunes it.
    mock.set_generation(2);
    mock.set_stack_trace(
        1,
        vec![raw_frame(20, "App.Main()", None, None, Some("App"), None)],
    );
    mock.set_scopes(20, vec![raw_scope("Locals", 601)]);
    mock.set_variables(601, vec![raw_var("y", "1", Some("int"), 0)]);
    cache
        .load_variables(1, 2, 1, 20, None, 0, None, &tracker, &mock)
        .unwrap();

    // Helper reappears at stop 3: its old baseline must be gone, so it is new.
    mock.set_generation(3);
    mock.set_stack_trace(
        1,
        vec![
            raw_frame(31, "App.Helper()", None, None, Some("App"), None),
            raw_frame(30, "App.Main()", None, None, Some("App"), None),
        ],
    );
    mock.set_scopes(31, vec![raw_scope("Locals", 610)]);
    mock.set_variables(610, vec![raw_var("x", "2", Some("int"), 0)]);
    let third = cache
        .load_variables(1, 3, 1, 31, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(!third.locals[0].changed, "pruned frame starts a fresh baseline");
}

#[test]
fn stop_cache_shares_one_adapter_load_between_history_and_live_reads() {
    let cache = StopInspectionCache::new();
    let tracker = VariableChangeTracker::new();
    let mock = MockDapInspector::new(1);
    mock.set_stack_trace(
        1,
        vec![raw_frame(100, "Program.Main()", None, None, Some("Program"), None)],
    );
    mock.set_scopes(100, vec![raw_scope("Locals", 700)]);
    mock.set_variables(700, vec![raw_var("x", "100", Some("int"), 0)]);
    let workspace = temp_dir("stop-cache-sharing");

    // History capture first (source_text None), live read second (Some("")).
    let history_frames = cache
        .fetch_call_stack(1, 1, 1, &workspace, false, false, &mock)
        .unwrap();
    assert_eq!(history_frames.len(), 1);
    let history_vars = cache
        .load_variables(1, 1, 1, 100, None, 0, None, &tracker, &mock)
        .unwrap();
    let live_frames = cache
        .fetch_call_stack(1, 1, 1, &workspace, true, false, &mock)
        .unwrap();
    assert_eq!(live_frames.len(), 1);
    let live_vars = cache
        .load_variables(1, 1, 1, 100, None, 0, Some(""), &tracker, &mock)
        .unwrap();
    assert_eq!(history_vars, live_vars);
    assert_eq!(mock.stack_trace_call_count(), 1);
    assert_eq!(mock.variables_calls(), vec![700]);

    // Reverse order on a fresh stop: live read first, history capture second.
    mock.set_generation(2);
    mock.set_stack_trace(
        1,
        vec![raw_frame(200, "Program.Main()", None, None, Some("Program"), None)],
    );
    mock.set_scopes(200, vec![raw_scope("Locals", 710)]);
    mock.set_variables(710, vec![raw_var("x", "130", Some("int"), 0)]);
    let live_first = cache
        .load_variables(1, 2, 1, 200, None, 0, Some(""), &tracker, &mock)
        .unwrap();
    let history_second = cache
        .load_variables(1, 2, 1, 200, None, 0, None, &tracker, &mock)
        .unwrap();
    assert!(live_first.locals[0].changed);
    assert_eq!(live_first, history_second);
    assert_eq!(mock.stack_trace_call_count(), 2);
    assert_eq!(mock.variables_calls(), vec![700, 710]);
}
#[test]
fn stop_cache_live_buffer_rebuild_reuses_raw_load_and_updates_history() {
    let cache = StopInspectionCache::new();
    let tracker = VariableChangeTracker::new();
    let workspace = temp_dir("stop-cache-live-text");
    let source = write_file(&workspace, "Program.cs", "var y = x.Value;\n");
    let mock = MockDapInspector::new(1);
    mock.set_stack_trace(
        1,
        vec![raw_frame(100, "Program.Main()", Some(&source), Some(1), Some("Program"), None)],
    );
    mock.set_scopes(100, vec![raw_scope("Locals", 700)]);
    mock.set_variables(700, vec![raw_var("x", "1", Some("int"), 0)]);
    mock.set_evaluate_ok("x.Value", "1", Some("int"), 0);
    mock.set_evaluate_ok("x.Other", "2", Some("int"), 0);

    let history = cache
        .load_variables(1, 1, 1, 100, Some(&source), 1, None, &tracker, &mock)
        .unwrap();
    let history_auto = |name: &str| history.autos.iter().find(|node| node.name == name);
    assert_eq!(history_auto("x.Value").unwrap().value, "1");
    assert!(history_auto("x.Other").is_none());
    assert_eq!(mock.variables_calls(), vec![700]);

    let live = cache
        .load_variables(
            1,
            1,
            1,
            100,
            Some(&source),
            1,
            Some("var y = x.Other;\n"),
            &tracker,
            &mock,
        )
        .unwrap();
    let live_auto = |name: &str| live.autos.iter().find(|node| node.name == name);
    assert!(live_auto("x.Value").is_none());
    assert_eq!(live_auto("x.Other").unwrap().value, "2");
    // Rebuilding Autos for the live buffer reuses the single stack/scopes/
    // variables load; only the new expression evaluation hits the adapter.
    assert_eq!(mock.stack_trace_call_count(), 1);
    assert_eq!(mock.variables_calls(), vec![700]);

    // History capture must keep the same result as the live read.
    let mut history_store = mink_runtime::debug::history::HistoricalSnapshotStore::new();
    history_store.record_stop_snapshot(DebugHistoricalSnapshot {
        snapshot_id: 0,
        session_id: 1,
        stop_generation: 1,
        timestamp_ms: 1,
        reason: DebugStopReason::Breakpoint,
        source_file: Some(source.clone()),
        source_line: Some(1),
        elapsed_ms: None,
        active_thread_id: Some(1),
        frames: Vec::new(),
        locals: history.locals.clone(),
        autos: history.autos.clone(),
    });
    assert!(history_store.update_snapshot_variables(1, 1, &live.locals, &live.autos));
    let saved = history_store.select_snapshot_by_id(1, 1).unwrap();
    assert_eq!(saved.autos, live.autos);

    // A later history read reuses the live-buffer result rather than disk.
    let history_again = cache
        .load_variables(1, 1, 1, 100, Some(&source), 1, None, &tracker, &mock)
        .unwrap();
    assert_eq!(history_again, live);
}
#[test]
fn stop_cache_isolates_sessions_and_clear_from_a_slow_adapter() {
    let cache = Arc::new(StopInspectionCache::new());
    let slow_mock = MockDapInspector::new(1);
    slow_mock.set_stack_trace(
        1,
        vec![raw_frame(100, "Slow.Main()", None, None, Some("Slow"), None)],
    );
    slow_mock.set_scopes(100, vec![raw_scope("Locals", 700)]);
    slow_mock.set_variables(700, vec![raw_var("x", "1", Some("int"), 0)]);
    let gate = Arc::new((Mutex::new(false), Condvar::new()));
    let started = Arc::new(Mutex::new(Some(mpsc::channel::<()>().0)));
    let (started_tx, started_rx) = mpsc::channel();
    *started.lock().unwrap() = Some(started_tx);
    let started_hook = Arc::clone(&started);
    let gate_hook = Arc::clone(&gate);
    slow_mock.on_variables(move |reference| {
        if reference != 700 {
            return;
        }
        if let Some(tx) = started_hook.lock().unwrap().take() {
            let _ = tx.send(());
        }
        let (lock, cv) = &*gate_hook;
        let mut released = lock.lock().unwrap();
        while !*released {
            released = cv.wait(released).unwrap();
        }
    });
    let cache_slow = Arc::clone(&cache);
    let slow_thread = std::thread::spawn(move || {
        let tracker = VariableChangeTracker::new();
        cache_slow.load_variables(1, 1, 1, 100, None, 0, None, &tracker, &slow_mock)
    });
    started_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("slow session did not reach variables request");

    // A second session must load despite the blocked first session.
    let fast_mock = MockDapInspector::new(1);
    fast_mock.set_stack_trace(
        1,
        vec![raw_frame(200, "Fast.Main()", None, None, Some("Fast"), None)],
    );
    fast_mock.set_scopes(200, vec![raw_scope("Locals", 800)]);
    fast_mock.set_variables(800, vec![raw_var("y", "2", Some("int"), 0)]);
    let cache_fast = Arc::clone(&cache);
    let (fast_tx, fast_rx) = mpsc::channel();
    std::thread::spawn(move || {
        let tracker = VariableChangeTracker::new();
        let result = cache_fast
            .load_variables(2, 1, 1, 200, None, 0, None, &tracker, &fast_mock)
            .map(|snapshot| snapshot.locals[0].value.clone());
        let _ = fast_tx.send(result);
    });
    let fast_result = fast_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("session 2 was blocked by session 1");
    assert_eq!(fast_result.unwrap(), "2");

    // Clearing the blocked session must not wait for its adapter request.
    let cache_clear = Arc::clone(&cache);
    let (clear_tx, clear_rx) = mpsc::channel();
    std::thread::spawn(move || {
        cache_clear.clear_session(1);
        let _ = clear_tx.send(());
    });
    clear_rx
        .recv_timeout(Duration::from_secs(2))
        .expect("clear_session was blocked by the slow session");

    let (lock, cv) = &*gate;
    *lock.lock().unwrap() = true;
    cv.notify_all();
    let slow_result = slow_thread.join().unwrap();
    assert_eq!(slow_result.unwrap().locals[0].value, "1");
}

#[test]
fn stop_cache_recovers_after_a_panicking_adapter() {
    let cache = StopInspectionCache::new();
    let tracker = VariableChangeTracker::new();
    let panicking = MockDapInspector::new(1);
    panicking.set_stack_trace(
        1,
        vec![raw_frame(100, "Program.Main()", None, None, Some("Program"), None)],
    );
    panicking.set_scopes(100, vec![raw_scope("Locals", 700)]);
    panicking.set_variables(700, vec![raw_var("x", "1", Some("int"), 0)]);
    let panicked = Arc::new(AtomicBool::new(false));
    let panicked_hook = Arc::clone(&panicked);
    panicking.on_variables(move |reference| {
        if reference == 700 && !panicked_hook.swap(true, Ordering::SeqCst) {
            panic!("simulated adapter panic");
        }
    });
    let first = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        cache.load_variables(1, 1, 1, 100, None, 0, None, &tracker, &panicking)
    }));
    assert!(first.is_err());

    // The session mutex was poisoned by the panic; the module lock helper must
    // recover and allow a fresh load.
    let recovered = MockDapInspector::new(1);
    recovered.set_stack_trace(
        1,
        vec![raw_frame(100, "Program.Main()", None, None, Some("Program"), None)],
    );
    recovered.set_scopes(100, vec![raw_scope("Locals", 700)]);
    recovered.set_variables(700, vec![raw_var("x", "1", Some("int"), 0)]);
    let snapshot = cache
        .load_variables(1, 1, 1, 100, None, 0, None, &tracker, &recovered)
        .expect("cache should recover from a poisoned session lock");
    assert_eq!(snapshot.locals[0].value, "1");
}
