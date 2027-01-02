//! Threads, call stacks, variables, watch expressions, data tips, and Debug
//! Console (#123–#125, #242, #819, #823, #824, Wave 1).

use super::format::ValueFormat;
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use super::model::*;

// ---------------------------------------------------------------------------
// DAP transport abstraction
// ---------------------------------------------------------------------------

/// Transport-facing DAP result types kept intentionally close to protocol JSON
/// so the real `DapClient` can convert payloads with minimal glue.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapThread {
    pub id: i64,
    pub name: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapStackFrame {
    pub id: i64,
    pub name: String,
    pub source_path: Option<String>,
    pub source_line: Option<u32>,
    pub source_column: Option<u32>,
    pub module_name: Option<String>,
    pub presentation_hint: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapScope {
    pub name: String,
    pub variables_reference: u64,
    pub expensive: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapVariable {
    pub name: String,
    pub value: String,
    pub type_name: Option<String>,
    pub evaluate_name: Option<String>,
    pub variables_reference: u64,
    pub named_variables: Option<u32>,
    pub indexed_variables: Option<u32>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapSetVariableResult {
    pub value: String,
    pub type_name: Option<String>,
    pub variables_reference: Option<u64>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapEvaluateResult {
    pub result: String,
    pub type_name: Option<String>,
    pub variables_reference: u64,
    pub named_variables: Option<u32>,
    pub indexed_variables: Option<u32>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RawDapExceptionInfo {
    pub break_mode: String,
    pub exception_id: String,
    pub description: Option<String>,
    pub type_name: Option<String>,
    pub message: Option<String>,
    pub stack_trace: Option<String>,
    pub inner_exceptions: Vec<RawDapExceptionInfo>,
}

/// Low-level debug-adapter operations used by inspection features.
pub trait DapInspector: Send + Sync {
    fn current_stop_generation(&self) -> u64;
    fn is_paused(&self) -> bool;
    fn threads(&self) -> Result<Vec<RawDapThread>, String>;
    fn stack_trace(
        &self,
        thread_id: i64,
        start_frame: u32,
        levels: u32,
    ) -> Result<Vec<RawDapStackFrame>, String>;
    fn scopes(&self, frame_id: i64) -> Result<Vec<RawDapScope>, String>;
    fn variables(
        &self,
        variables_reference: u64,
        start: Option<u32>,
        count: Option<u32>,
    ) -> Result<Vec<RawDapVariable>, String>;
    fn set_variable(
        &self,
        variables_reference: u64,
        name: &str,
        value: &str,
    ) -> Result<RawDapSetVariableResult, String>;
    fn evaluate(
        &self,
        expression: &str,
        frame_id: Option<i64>,
        context: &str,
    ) -> Result<RawDapEvaluateResult, String>;
    fn exception_info(&self, thread_id: i64) -> Result<Option<RawDapExceptionInfo>, String>;
    fn supports_set_variable(&self) -> bool;
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

static PERSIST_TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

fn stale_error(session_id: u64, stop_generation: u64) -> String {
    format!(
        "Stale debug response discarded: stop generation {stop_generation} no longer matches session {session_id}."
    )
}

/// Sentinel for an absent or synthetic (non-adapter) frame in internal APIs.
pub(crate) const NO_FRAME_ID: i64 = -1;

fn frame_argument(frame_id: i64) -> Option<i64> {
    // DAP frame IDs are non-negative; negative IDs are synthetic collapsed rows.
    (frame_id >= 0).then_some(frame_id)
}

fn persist_json_atomic(dir: &Path, file_name: &str, value: &Value) -> Result<(), String> {
    fs::create_dir_all(dir).map_err(|error| error.to_string())?;
    let content = serde_json::to_string_pretty(value).map_err(|error| error.to_string())?;
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let counter = PERSIST_TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = dir.join(format!(
        ".{file_name}.{}.{counter}.{nanos}.tmp",
        std::process::id()
    ));
    let write_result = (|| -> std::io::Result<()> {
        let mut handle = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        handle.write_all(content.as_bytes())?;
        handle.flush()?;
        Ok(())
    })();
    if let Err(error) = write_result {
        let _ = fs::remove_file(&tmp);
        return Err(error.to_string());
    }
    if let Err(error) = fs::rename(&tmp, dir.join(file_name)) {
        let _ = fs::remove_file(&tmp);
        return Err(error.to_string());
    }
    Ok(())
}

fn lexical_normalize(path: &Path) -> PathBuf {
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                normalized.pop();
            }
            other => normalized.push(other.as_os_str()),
        }
    }
    normalized
}

fn canonical_or_lexical(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| lexical_normalize(path))
}

fn resolve_source_path(raw: &str, workspace_root: &Path) -> PathBuf {
    let path = PathBuf::from(raw);
    let candidate = if path.is_absolute() {
        path
    } else {
        workspace_root.join(path)
    };
    canonical_or_lexical(&candidate)
}

fn canonicalize_path(raw: &str) -> String {
    let path = PathBuf::from(raw.trim());
    canonical_or_lexical(&path).to_string_lossy().into_owned()
}

// ---------------------------------------------------------------------------
// Threads & call stack (#123)
// ---------------------------------------------------------------------------

fn format_frame_location(frame: &RawDapStackFrame) -> String {
    match (&frame.source_path, frame.source_line) {
        (Some(path), Some(line)) => format!("{} ({}:{})", frame.name, path, line),
        (Some(path), None) => format!("{} ({})", frame.name, path),
        _ => frame.name.clone(),
    }
}

/// Lists all threads in the paused debuggee with their top-frame summary.
pub fn fetch_threads(
    session_id: u64,
    stop_generation: u64,
    active_thread_id: Option<i64>,
    inspector: &dyn DapInspector,
) -> Result<Vec<DebugThreadInfo>, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let raw_threads = inspector.threads()?;
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let mut threads = Vec::with_capacity(raw_threads.len());
    for thread in raw_threads {
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        let top_frame_location = inspector
            .stack_trace(thread.id, 0, 1)
            .ok()
            .and_then(|frames| frames.into_iter().next())
            .map(|frame| format_frame_location(&frame));
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        threads.push(DebugThreadInfo {
            id: thread.id,
            name: thread.name,
            top_frame_location,
            is_active: active_thread_id == Some(thread.id),
        });
    }
    Ok(threads)
}

fn is_system_module(frame: &RawDapStackFrame) -> bool {
    if let Some(module) = frame.module_name.as_deref() {
        let module = module.trim();
        if !module.is_empty()
            && (module == "System"
                || module.starts_with("System.")
                || module == "Microsoft"
                || module.starts_with("Microsoft.")
                || module == "mscorlib"
                || module.starts_with("mscorlib.")
                || module == "netstandard"
                || module.starts_with("netstandard."))
        {
            return true;
        }
    }
    let name = frame.name.trim_start();
    name.starts_with("System.")
        || name.starts_with("Microsoft.")
        || name.starts_with("mscorlib.")
        || name.starts_with("netstandard.")
}

struct ClassifiedFrame {
    raw: RawDapStackFrame,
    is_external: bool,
    source_file: Option<String>,
    has_source: bool,
}

fn classify_frame(frame: RawDapStackFrame, workspace_root: &Path) -> ClassifiedFrame {
    let hint_external = frame
        .presentation_hint
        .as_deref()
        .map(str::trim)
        .map(|hint| {
            hint.eq_ignore_ascii_case("subtle") || hint.eq_ignore_ascii_case("deemphasize")
        })
        .unwrap_or(false);
    let system = is_system_module(&frame);
    let raw_path = frame
        .source_path
        .as_deref()
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .map(str::to_string);
    let workspace_root_norm = canonical_or_lexical(workspace_root);
    let path_state = raw_path.as_deref().map(|path| {
        let resolved = resolve_source_path(path, workspace_root);
        (resolved.is_file(), resolved.starts_with(&workspace_root_norm))
    });
    let missing_or_outside = match path_state {
        Some((exists, inside)) => !exists || !inside,
        None => true,
    };
    // netcoredbg sends no source for a frame still running a method that Hot
    // Reload replaced. It is the user's own code, so Just My Code must list it.
    let outdated = frame.name.starts_with("[Outdated Code] ");
    let is_external = hint_external || system || (missing_or_outside && !outdated);
    let has_source = raw_path.is_some()
        && frame.source_line.is_some()
        && !system
        && matches!(path_state, Some((true, _)));
    ClassifiedFrame {
        raw: frame,
        is_external,
        source_file: raw_path,
        has_source,
    }
}

fn derive_module_name(raw: &RawDapStackFrame) -> String {
    if let Some(module) = raw.module_name.as_deref() {
        let module = module.trim();
        if !module.is_empty() {
            return module.to_string();
        }
    }
    let name = raw.name.split('(').next().unwrap_or(&raw.name).trim();
    match name.rfind('.') {
        Some(index) if index > 0 => name[..index].to_string(),
        _ => String::new(),
    }
}

fn into_stack_frame(
    classified: ClassifiedFrame,
    stop_generation: u64,
    thread_id: i64,
) -> DebugStackFrame {
    let module_name = derive_module_name(&classified.raw);
    DebugStackFrame {
        stop_generation,
        thread_id,
        frame_id: classified.raw.id,
        module_name,
        method_signature: classified.raw.name,
        source_file: classified.source_file,
        source_line: classified.raw.source_line,
        source_column: classified.raw.source_column,
        is_external_code: classified.is_external,
        has_source: classified.has_source,
        collapsed_frame_count: 0,
    }
}

/// Classifies raw DAP frames and folds consecutive external frames into
/// `[External Code]` rows when Just My Code hides them.
#[allow(clippy::too_many_arguments)]
fn fold_call_stack(
    raw_frames: Vec<RawDapStackFrame>,
    stop_generation: u64,
    thread_id: i64,
    workspace_root: &Path,
    just_my_code: bool,
    show_external_code: bool,
) -> Vec<DebugStackFrame> {
    let classified: Vec<ClassifiedFrame> = raw_frames
        .into_iter()
        .map(|frame| classify_frame(frame, workspace_root))
        .collect();

    if !just_my_code || show_external_code {
        return classified
            .into_iter()
            .map(|frame| into_stack_frame(frame, stop_generation, thread_id))
            .collect();
    }

    let mut used_ids: HashSet<i64> = classified.iter().map(|frame| frame.raw.id).collect();
    let mut next_synthetic_id: i64 = -1;
    let mut frames = Vec::new();
    let mut pending_external_count: u32 = 0;

    let mut push_external_row = |frames: &mut Vec<DebugStackFrame>,
                                 used_ids: &mut HashSet<i64>,
                                 collapsed_frame_count: u32| {
        while used_ids.contains(&next_synthetic_id) {
            next_synthetic_id -= 1;
        }
        let synthetic_id = next_synthetic_id;
        used_ids.insert(synthetic_id);
        next_synthetic_id -= 1;
        frames.push(DebugStackFrame {
            stop_generation,
            thread_id,
            frame_id: synthetic_id,
            module_name: String::new(),
            method_signature: "[External Code]".to_string(),
            source_file: None,
            source_line: None,
            source_column: None,
            is_external_code: true,
            has_source: false,
            collapsed_frame_count,
        });
    };

    for frame in classified {
        if frame.is_external {
            pending_external_count = pending_external_count.saturating_add(1);
        } else {
            if pending_external_count > 0 {
                push_external_row(&mut frames, &mut used_ids, pending_external_count);
                pending_external_count = 0;
            }
            frames.push(into_stack_frame(frame, stop_generation, thread_id));
        }
    }
    if pending_external_count > 0 {
        push_external_row(&mut frames, &mut used_ids, pending_external_count);
    }
    frames
}

/// Fetches the call stack for `thread_id`, classifying user frames versus
/// framework/external code and optionally collapsing consecutive external
/// frames into `[External Code]` rows.
#[allow(clippy::too_many_arguments)]
pub fn fetch_call_stack(
    session_id: u64,
    stop_generation: u64,
    thread_id: i64,
    workspace_root: &Path,
    just_my_code: bool,
    show_external_code: bool,
    inspector: &dyn DapInspector,
) -> Result<Vec<DebugStackFrame>, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let raw_frames = inspector.stack_trace(thread_id, 0, 0)?;
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    Ok(fold_call_stack(
        raw_frames,
        stop_generation,
        thread_id,
        workspace_root,
        just_my_code,
        show_external_code,
    ))
}

fn stable_frame_key(raw_frames: &[RawDapStackFrame], thread_id: i64, frame_id: i64) -> String {
    if let Some(index) = raw_frames.iter().position(|frame| frame.id == frame_id) {
        let frame = &raw_frames[index];
        let depth = raw_frames.len().saturating_sub(index + 1);
        let module = derive_module_name(frame);
        format!("frame:{thread_id}:{depth}:{module}:{}", frame.name.trim())
    } else {
        format!("frame:{thread_id}:missing:{frame_id}")
    }
}

fn current_stack_frame_keys(raw_frames: &[RawDapStackFrame], thread_id: i64) -> HashSet<String> {
    raw_frames
        .iter()
        .enumerate()
        .map(|(index, frame)| {
            let depth = raw_frames.len().saturating_sub(index + 1);
            let module = derive_module_name(frame);
            format!("frame:{thread_id}:{depth}:{module}:{}", frame.name.trim())
        })
        .collect()
}

#[derive(Debug, Clone)]
struct RawFrameVariables {
    supports_set: bool,
    scopes: Vec<(ScopeKind, Vec<RawDapVariable>)>,
}

fn load_raw_frame_variables(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    inspector: &dyn DapInspector,
) -> Result<RawFrameVariables, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let scopes = inspector.scopes(frame_id)?;
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let supports_set = inspector.supports_set_variable();
    let mut loaded = Vec::new();
    for scope in scopes {
        let kind = classify_scope(&scope.name);
        if kind == ScopeKind::Other || scope.variables_reference == 0 {
            continue;
        }
        let raw_variables = inspector.variables(scope.variables_reference, None, None)?;
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        loaded.push((kind, raw_variables));
    }
    Ok(RawFrameVariables {
        supports_set,
        scopes: loaded,
    })
}

// ---------------------------------------------------------------------------
// Autos & locals (#124)
// ---------------------------------------------------------------------------

fn is_csharp_keyword(ident: &str) -> bool {
    matches!(
        ident,
        "abstract"
            | "add"
            | "as"
            | "async"
            | "await"
            | "base"
            | "bool"
            | "break"
            | "byte"
            | "case"
            | "catch"
            | "char"
            | "checked"
            | "class"
            | "const"
            | "continue"
            | "decimal"
            | "default"
            | "delegate"
            | "do"
            | "double"
            | "dynamic"
            | "else"
            | "enum"
            | "event"
            | "explicit"
            | "extern"
            | "false"
            | "finally"
            | "fixed"
            | "float"
            | "for"
            | "foreach"
            | "get"
            | "goto"
            | "if"
            | "implicit"
            | "in"
            | "int"
            | "interface"
            | "internal"
            | "is"
            | "lock"
            | "long"
            | "namespace"
            | "new"
            | "null"
            | "object"
            | "operator"
            | "out"
            | "override"
            | "params"
            | "private"
            | "protected"
            | "public"
            | "readonly"
            | "record"
            | "ref"
            | "remove"
            | "return"
            | "sbyte"
            | "sealed"
            | "set"
            | "short"
            | "sizeof"
            | "stackalloc"
            | "static"
            | "string"
            | "struct"
            | "switch"
            | "throw"
            | "true"
            | "try"
            | "typeof"
            | "uint"
            | "ulong"
            | "unchecked"
            | "unsafe"
            | "ushort"
            | "using"
            | "var"
            | "virtual"
            | "void"
            | "volatile"
            | "while"
    )
}

#[derive(Clone, Copy)]
struct StringStart {
    content_start: usize,
    dollars: usize,
    verbatim: bool,
    raw_quotes: Option<usize>,
}

struct CSharpSanitizer {
    chars: Vec<char>,
    lines: Vec<String>,
}

impl CSharpSanitizer {
    fn new(source: &str) -> Self {
        Self {
            chars: source.chars().collect(),
            lines: vec![String::new()],
        }
    }

    fn push(&mut self, c: char) {
        if let Some(line) = self.lines.last_mut() {
            line.push(c);
        }
    }

    fn push_at(&mut self, anchor: usize, c: char) {
        if let Some(line) = self.lines.get_mut(anchor) {
            line.push(c);
        }
    }

    fn newline(&mut self) {
        self.lines.push(String::new());
    }

    fn run_len(&self, start: usize, expected: char) -> usize {
        let mut end = start;
        while end < self.chars.len() && self.chars[end] == expected {
            end += 1;
        }
        end - start
    }

    fn string_start(&self, i: usize) -> Option<StringStart> {
        let len = self.chars.len();
        if i >= len {
            return None;
        }
        let c = self.chars[i];
        if c == '$' {
            let mut j = i;
            while j < len && self.chars[j] == '$' {
                j += 1;
            }
            let dollars = j - i;
            if j < len && self.chars[j] == '"' {
                let quotes = self.run_len(j, '"');
                if quotes >= 3 {
                    return Some(StringStart {
                        content_start: j + quotes,
                        dollars,
                        verbatim: false,
                        raw_quotes: Some(quotes),
                    });
                }
                if dollars == 1 {
                    return Some(StringStart {
                        content_start: j + 1,
                        dollars: 1,
                        verbatim: false,
                        raw_quotes: None,
                    });
                }
                return None;
            }
            if dollars == 1 && j + 1 < len && self.chars[j] == '@' && self.chars[j + 1] == '"' {
                return Some(StringStart {
                    content_start: j + 2,
                    dollars: 1,
                    verbatim: true,
                    raw_quotes: None,
                });
            }
            return None;
        }
        if c == '@' {
            if i + 1 < len && self.chars[i + 1] == '"' {
                return Some(StringStart {
                    content_start: i + 2,
                    dollars: 0,
                    verbatim: true,
                    raw_quotes: None,
                });
            }
            if i + 2 < len && self.chars[i + 1] == '$' && self.chars[i + 2] == '"' {
                return Some(StringStart {
                    content_start: i + 3,
                    dollars: 1,
                    verbatim: true,
                    raw_quotes: None,
                });
            }
            return None;
        }
        if c == '"' {
            let quotes = self.run_len(i, '"');
            if quotes >= 3 {
                return Some(StringStart {
                    content_start: i + quotes,
                    dollars: 0,
                    verbatim: false,
                    raw_quotes: Some(quotes),
                });
            }
            return Some(StringStart {
                content_start: i + 1,
                dollars: 0,
                verbatim: false,
                raw_quotes: None,
            });
        }
        None
    }

    fn skip_line_comment(&self, mut i: usize) -> usize {
        while i < self.chars.len() && self.chars[i] != '\n' {
            i += 1;
        }
        i
    }

    fn skip_block_comment(&mut self, mut i: usize) -> usize {
        i += 2;
        while i < self.chars.len() {
            if self.chars[i] == '*' && self.chars.get(i + 1) == Some(&'/') {
                return i + 2;
            }
            if self.chars[i] == '\n' {
                self.newline();
            }
            i += 1;
        }
        self.chars.len()
    }

    fn skip_char_literal(&self, mut i: usize) -> usize {
        i += 1;
        while i < self.chars.len() {
            let c = self.chars[i];
            if c == '\\' {
                i += 2;
                continue;
            }
            if c == '\'' {
                return i + 1;
            }
            if c == '\n' {
                break;
            }
            i += 1;
        }
        i
    }

    fn scan_string(&mut self, start: StringStart, emit: bool, anchor: usize) -> usize {
        self.push_at(anchor, ' ');
        let end = match start.raw_quotes {
            Some(quotes) => {
                self.scan_raw_string(start.content_start, quotes, start.dollars, emit, anchor)
            }
            None => self.scan_quoted_string(
                start.content_start,
                start.verbatim,
                start.dollars > 0,
                emit,
                anchor,
            ),
        };
        self.push_at(anchor, ' ');
        end
    }

    fn scan_quoted_string(
        &mut self,
        mut i: usize,
        verbatim: bool,
        interpolated: bool,
        emit: bool,
        anchor: usize,
    ) -> usize {
        let len = self.chars.len();
        while i < len {
            let c = self.chars[i];
            if c == '\n' {
                self.newline();
                i += 1;
                continue;
            }
            if c == '\r' {
                i += 1;
                continue;
            }
            if !verbatim && c == '\\' {
                i += 1;
                if i < len {
                    if self.chars[i] == '\n' {
                        self.newline();
                    }
                    i += 1;
                }
                continue;
            }
            if c == '"' {
                if verbatim && self.chars.get(i + 1) == Some(&'"') {
                    i += 2;
                    continue;
                }
                return i + 1;
            }
            if interpolated && c == '{' {
                if self.chars.get(i + 1) == Some(&'{') {
                    i += 2;
                    continue;
                }
                i = self.scan_hole(i + 1, 1, emit, anchor);
                self.push_at(anchor, ' ');
                continue;
            }
            if interpolated && c == '}' {
                if self.chars.get(i + 1) == Some(&'}') {
                    i += 2;
                    continue;
                }
                i += 1;
                continue;
            }
            i += 1;
        }
        len
    }

    fn scan_raw_string(
        &mut self,
        mut i: usize,
        quotes: usize,
        dollars: usize,
        emit: bool,
        anchor: usize,
    ) -> usize {
        let len = self.chars.len();
        while i < len {
            let c = self.chars[i];
            if c == '\n' {
                self.newline();
                i += 1;
                continue;
            }
            if c == '\r' {
                i += 1;
                continue;
            }
            if c == '"' {
                let run = self.run_len(i, '"');
                if run >= quotes {
                    return i + quotes;
                }
                i += run;
                continue;
            }
            if dollars > 0 && c == '{' {
                let run = self.run_len(i, '{');
                i += run;
                if run >= dollars {
                    i = self.scan_hole(i, dollars, emit, anchor);
                    self.push_at(anchor, ' ');
                }
                continue;
            }
            i += 1;
        }
        len
    }

    fn scan_hole(&mut self, mut i: usize, close_braces: usize, emit: bool, anchor: usize) -> usize {
        let len = self.chars.len();
        let mut depth = 0usize;
        let mut in_alignment = false;
        let mut in_format = false;
        while i < len {
            let c = self.chars[i];
            if c == '\n' {
                self.newline();
                i += 1;
                continue;
            }
            if c == '\r' {
                i += 1;
                continue;
            }
            if in_format {
                if c == '}' {
                    if close_braces == 1 {
                        return i + 1;
                    }
                    let run = self.run_len(i, '}');
                    if run >= close_braces {
                        return i + close_braces;
                    }
                    i += run;
                    continue;
                }
                i += 1;
                continue;
            }
            if c == '/' && self.chars.get(i + 1) == Some(&'/') {
                i = self.skip_line_comment(i);
                if emit && !in_alignment {
                    self.push_at(anchor, ' ');
                }
                continue;
            }
            if c == '/' && self.chars.get(i + 1) == Some(&'*') {
                i = self.skip_block_comment(i);
                if emit && !in_alignment {
                    self.push_at(anchor, ' ');
                }
                continue;
            }
            if c == '\'' {
                i = self.skip_char_literal(i);
                if emit && !in_alignment {
                    self.push_at(anchor, ' ');
                }
                continue;
            }
            if let Some(start) = self.string_start(i) {
                i = self.scan_string(start, emit && !in_alignment, anchor);
                continue;
            }
            if c == '{' {
                depth += 1;
                if emit && !in_alignment {
                    self.push_at(anchor, c);
                }
                i += 1;
                continue;
            }
            if c == '}' {
                if depth == 0 {
                    if close_braces == 1 {
                        return i + 1;
                    }
                    let run = self.run_len(i, '}');
                    if run >= close_braces {
                        return i + close_braces;
                    }
                    i += run;
                    continue;
                }
                depth -= 1;
                if emit && !in_alignment {
                    self.push_at(anchor, c);
                }
                i += 1;
                continue;
            }
            if c == '(' || c == '[' {
                depth += 1;
                if emit && !in_alignment {
                    self.push_at(anchor, c);
                }
                i += 1;
                continue;
            }
            if c == ')' || c == ']' {
                depth = depth.saturating_sub(1);
                if emit && !in_alignment {
                    self.push_at(anchor, c);
                }
                i += 1;
                continue;
            }
            if depth == 0 && !in_alignment && c == ',' {
                in_alignment = true;
                if emit {
                    self.push_at(anchor, ' ');
                }
                i += 1;
                continue;
            }
            if depth == 0 && c == ':' {
                if !in_alignment && self.chars.get(i + 1) == Some(&':') {
                    if emit {
                        self.push_at(anchor, ':');
                        self.push_at(anchor, ':');
                    }
                    i += 2;
                    continue;
                }
                in_format = true;
                if emit {
                    self.push_at(anchor, ' ');
                }
                i += 1;
                continue;
            }
            if in_alignment {
                i += 1;
                continue;
            }
            if emit {
                self.push_at(anchor, c);
            }
            i += 1;
        }
        len
    }

    fn sanitize(mut self) -> Vec<String> {
        let mut i = 0;
        while i < self.chars.len() {
            let c = self.chars[i];
            if c == '\n' {
                self.newline();
                i += 1;
                continue;
            }
            if c == '\r' {
                i += 1;
                continue;
            }
            if c == '/' && self.chars.get(i + 1) == Some(&'/') {
                i = self.skip_line_comment(i);
                continue;
            }
            if c == '/' && self.chars.get(i + 1) == Some(&'*') {
                i = self.skip_block_comment(i);
                continue;
            }
            if c == '\'' {
                i = self.skip_char_literal(i);
                self.push(' ');
                continue;
            }
            if let Some(start) = self.string_start(i) {
                let anchor = self.lines.len().saturating_sub(1);
                i = self.scan_string(start, true, anchor);
                continue;
            }
            self.push(c);
            i += 1;
        }
        self.lines
    }
}

/// Strips C# comments and string/char literals while preserving line breaks.
/// Interpolation holes keep their identifiers (anchored on the statement's
/// starting line); literal text, brace escapes, alignment and format clauses
/// are omitted.
fn sanitize_csharp_lines(source: &str) -> Vec<String> {
    CSharpSanitizer::new(source).sanitize()
}

fn is_executable_csharp_line(line: &str) -> bool {
    let trimmed = line.trim();
    if trimmed.is_empty() || trimmed.starts_with('#') {
        return false;
    }
    trimmed
        .chars()
        .any(|c| !c.is_whitespace() && !matches!(c, '{' | '}' | ';'))
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum CSharpToken {
    Ident(String),
    Dot,
    LParen,
    RParen,
    LBracket,
    RBracket,
}

fn tokenize_csharp_line(line: &str) -> Vec<CSharpToken> {
    let chars: Vec<char> = line.chars().collect();
    let mut tokens = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c.is_alphabetic() || c == '_' {
            let start = i;
            i += 1;
            while i < chars.len() && (chars[i].is_alphanumeric() || chars[i] == '_') {
                i += 1;
            }
            tokens.push(CSharpToken::Ident(
                chars[start..i].iter().collect(),
            ));
            continue;
        }
        if c == '@'
            && i + 1 < chars.len()
            && (chars[i + 1].is_alphabetic() || chars[i + 1] == '_')
        {
            i += 1;
            let start = i;
            i += 1;
            while i < chars.len() && (chars[i].is_alphanumeric() || chars[i] == '_') {
                i += 1;
            }
            tokens.push(CSharpToken::Ident(
                chars[start..i].iter().collect(),
            ));
            continue;
        }
        if (c == '?' || c == '!') && chars.get(i + 1) == Some(&'.') {
            tokens.push(CSharpToken::Dot);
            i += 2;
            continue;
        }
        match c {
            '.' => {
                tokens.push(CSharpToken::Dot);
                i += 1;
            }
            '(' => {
                tokens.push(CSharpToken::LParen);
                i += 1;
            }
            ')' => {
                tokens.push(CSharpToken::RParen);
                i += 1;
            }
            '[' => {
                tokens.push(CSharpToken::LBracket);
                i += 1;
            }
            ']' => {
                tokens.push(CSharpToken::RBracket);
                i += 1;
            }
            _ => {
                i += 1;
            }
        }
    }
    tokens
}

fn emit_expression(
    segments: &[String],
    out: &mut Vec<String>,
    seen: &mut HashSet<String>,
) {
    if segments.is_empty() {
        return;
    }
    let root = &segments[0];
    if is_csharp_keyword(root) {
        return;
    }
    if seen.insert(root.clone()) {
        out.push(root.clone());
    }
    if segments.len() > 1 {
        let full = segments.join(".");
        if seen.insert(full.clone()) {
            out.push(full);
        }
    }
}

fn extract_expressions_from_line(
    line: &str,
    out: &mut Vec<String>,
    seen: &mut HashSet<String>,
) {
    let tokens = tokenize_csharp_line(line);
    let mut i = 0;
    while i < tokens.len() {
        if let CSharpToken::Ident(name) = &tokens[i] {
            let preceded_by_dot = i > 0 && matches!(tokens[i - 1], CSharpToken::Dot);
            if preceded_by_dot {
                i += 1;
                continue;
            }
            let mut segments = vec![name.clone()];
            let mut j = i + 1;
            while j + 1 < tokens.len() {
                if matches!(tokens[j], CSharpToken::Dot) {
                    if let CSharpToken::Ident(next) = &tokens[j + 1] {
                        segments.push(next.clone());
                        j += 2;
                        continue;
                    }
                }
                break;
            }
            let followed_by_call = matches!(tokens.get(j), Some(CSharpToken::LParen));
            if followed_by_call {
                // Drop pure method invocations; keep any safe receiver prefix.
                segments.pop();
            }
            emit_expression(&segments, out, seen);
            i = j.max(i + 1);
            continue;
        }
        i += 1;
    }
}

/// Extracts referenced local identifiers, `this`, and simple member chains from
/// the paused line and the preceding executable statement, ignoring comments,
/// string/char literals, C# keywords, and pure method invocations.
pub fn extract_autos_expressions(source_text: &str, paused_line: u32) -> Vec<String> {
    if paused_line == 0 {
        return Vec::new();
    }
    let lines = sanitize_csharp_lines(source_text);
    let paused_index = (paused_line - 1) as usize;
    if paused_index >= lines.len() {
        return Vec::new();
    }

    let mut selected = Vec::new();
    if is_executable_csharp_line(&lines[paused_index]) {
        selected.push(paused_index);
        if let Some(previous) = (0..paused_index)
            .rev()
            .find(|&index| is_executable_csharp_line(&lines[index]))
        {
            selected.push(previous);
        }
    } else if let Some(previous) = (0..paused_index)
        .rev()
        .find(|&index| is_executable_csharp_line(&lines[index]))
    {
        selected.push(previous);
    }

    let mut out = Vec::new();
    let mut seen = HashSet::new();
    for index in selected {
        extract_expressions_from_line(&lines[index], &mut out, &mut seen);
    }
    out
}

/// Tracks previous variable values across stops so changed values can be
/// highlighted. The last value from an earlier stop is stored separately from
/// the current stop's value so repeated reads of one stop are stable.
#[derive(Debug, Default)]
pub struct VariableChangeTracker {
    values: Mutex<HashMap<(u64, String, String), TrackedVariableValue>>,
    /// Locked only while `values` is held.
    ended: Mutex<HashSet<u64>>,
}

#[derive(Debug)]
struct TrackedVariableValue {
    last_stop_generation: u64,
    previous_stop_value: Option<String>,
    current_value: String,
}

impl VariableChangeTracker {
    pub fn new() -> Self {
        Self::default()
    }

    /// Records `value` for `(session_id, frame_scope_key, variable_path)` at
    /// `stop_generation` and returns `true` when it differs from the value seen
    /// at an earlier stop. Reading the same stop again returns the same result.
    pub fn record_value(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_scope_key: &str,
        variable_path: &str,
        value: &str,
    ) -> bool {
        let key = (
            session_id,
            frame_scope_key.to_string(),
            variable_path.to_string(),
        );
        let mut values = super::lock(&self.values);
        if super::lock(&self.ended).contains(&session_id) {
            return false;
        }
        let entry = values.entry(key).or_insert_with(|| TrackedVariableValue {
            last_stop_generation: stop_generation,
            previous_stop_value: None,
            current_value: value.to_string(),
        });
        if entry.last_stop_generation == stop_generation {
            entry.current_value = value.to_string();
        } else {
            entry.previous_stop_value =
                Some(std::mem::replace(&mut entry.current_value, value.to_string()));
            entry.last_stop_generation = stop_generation;
        }
        entry
            .previous_stop_value
            .as_deref()
            .is_some_and(|old| old != value)
    }

    /// Drops tracked frame values for `thread_id` whose stable frame key is no
    /// longer present on the current raw stack. Watch/expand scopes are kept.
    pub fn retain_frames(&self, session_id: u64, thread_id: i64, frame_keys: &HashSet<String>) {
        let thread_prefix = format!("frame:{thread_id}:");
        super::lock(&self.values).retain(|(id, scope_key, _), _| {
            if *id != session_id {
                return true;
            }
            let frame_key = scope_key
                .strip_prefix("locals:")
                .or_else(|| scope_key.strip_prefix("autos:"));
            match frame_key {
                Some(frame_key) if frame_key.starts_with(&thread_prefix) => {
                    frame_keys.contains(frame_key)
                }
                _ => true,
            }
        });
    }

    /// Releases the session's values and refuses late writes from it.
    pub fn end_session(&self, session_id: u64) {
        let mut values = super::lock(&self.values);
        super::lock(&self.ended).insert(session_id);
        values.retain(|(id, _, _), _| *id != session_id);
    }

    pub fn clear_session(&self, session_id: u64) {
        super::lock(&self.values).retain(|(id, _, _), _| *id != session_id);
    }

    pub fn clear(&self) {
        super::lock(&self.values).clear();
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ScopeKind {
    Locals,
    Arguments,
    ReturnValue,
    Other,
}

fn classify_scope(name: &str) -> ScopeKind {
    let lower = name.trim().to_ascii_lowercase();
    if lower.contains("local") {
        ScopeKind::Locals
    } else if lower.contains("argument") || lower == "args" {
        ScopeKind::Arguments
    } else if lower.contains("return") {
        ScopeKind::ReturnValue
    } else {
        ScopeKind::Other
    }
}

fn scope_slug(kind: ScopeKind) -> &'static str {
    match kind {
        ScopeKind::Locals => "locals",
        ScopeKind::Arguments => "args",
        ScopeKind::ReturnValue => "return",
        ScopeKind::Other => "other",
    }
}

fn autos_expressions_for(
    source_file: Option<&str>,
    paused_line: u32,
    source_text: Option<&str>,
) -> Vec<String> {
    let source = match source_text {
        // Any live buffer, including an empty one, supersedes the disk copy.
        Some(text) => Some(text.to_string()),
        None => source_file.and_then(|path| fs::read_to_string(path).ok()),
    };
    source
        .map(|text| extract_autos_expressions(&text, paused_line))
        .unwrap_or_default()
}

#[allow(clippy::too_many_arguments)]
fn build_variables_snapshot(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    frame_key: &str,
    raw: &RawFrameVariables,
    extracted: &[String],
    tracker: &VariableChangeTracker,
    inspector: &dyn DapInspector,
) -> Result<DebugVariablesSnapshot, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let supports_set = raw.supports_set;
    let frame_scope_key = format!("locals:{frame_key}");
    let mut locals_nodes = Vec::new();
    let mut candidates: Vec<(DebugVariableNode, bool)> = Vec::new();
    let mut variable_index = 0usize;

    for (kind, raw_variables) in &raw.scopes {
        let slug = scope_slug(*kind);
        for variable in raw_variables {
            let variable_path = format!("{slug}:{}", variable.name);
            let changed = tracker.record_value(
                session_id,
                stop_generation,
                &frame_scope_key,
                &variable_path,
                &variable.value,
            );
            let node = DebugVariableNode {
                id: format!(
                    "local:{frame_id}:{slug}:{variable_index}:{}",
                    variable.name
                ),
                name: variable.name.clone(),
                value: variable.value.clone(),
                type_name: variable.type_name.clone().unwrap_or_default(),
                evaluate_name: variable
                    .evaluate_name
                    .clone()
                    .or_else(|| Some(variable.name.clone())),
                variables_reference: variable.variables_reference,
                has_children: variable.variables_reference != 0,
                changed,
                error_message: None,
                can_set_value: supports_set && !variable.name.starts_with('$'),
            };
            variable_index += 1;
            locals_nodes.push(node.clone());
            candidates.push((node, *kind == ScopeKind::ReturnValue));
        }
    }

    let extracted_set: HashSet<&str> = extracted.iter().map(String::as_str).collect();
    let in_scope_roots: HashSet<String> = candidates
        .iter()
        .filter(|(_, is_return)| !*is_return)
        .map(|(node, _)| node.name.clone())
        .collect();
    let autos_scope_key = format!("autos:{frame_key}");
    let mut autos_nodes = Vec::new();
    let mut seen_autos: HashSet<String> = HashSet::new();

    for (candidate, is_return) in &candidates {
        let matches_identifier = extracted_set.contains(candidate.name.as_str())
            || extracted
                .iter()
                .any(|expr| expr.starts_with(&format!("{}.", candidate.name)));
        if !matches_identifier && !*is_return {
            continue;
        }
        if !seen_autos.insert(candidate.name.clone()) {
            continue;
        }
        let changed = tracker.record_value(
            session_id,
                stop_generation,
            &autos_scope_key,
            &candidate.name,
            &candidate.value,
        );
        let mut node = candidate.clone();
        node.id = format!("auto:{frame_id}:{}", candidate.name);
        node.changed = changed;
        autos_nodes.push(node);
    }

    for expression in extracted {
        let root = expression.split('.').next().unwrap_or("");
        if expression != "this"
            && (!expression.contains('.')
                || (root != "this" && !in_scope_roots.contains(root)))
        {
            continue;
        }
        if seen_autos.contains(expression) {
            continue;
        }
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        let evaluated = inspector.evaluate(expression, frame_argument(frame_id), "watch");
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        if let Ok(raw) = evaluated {
            let changed = tracker.record_value(
                session_id,
                stop_generation,
                &autos_scope_key,
                expression,
                &raw.result,
            );
            seen_autos.insert(expression.clone());
            autos_nodes.push(DebugVariableNode {
                id: format!("auto:{frame_id}:chain:{expression}"),
                name: expression.clone(),
                value: raw.result,
                type_name: raw.type_name.unwrap_or_default(),
                evaluate_name: Some(expression.clone()),
                variables_reference: raw.variables_reference,
                has_children: raw.variables_reference != 0,
                changed,
                error_message: None,
                can_set_value: false,
            });
        }
    }

    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    Ok(DebugVariablesSnapshot {
        session_id,
        stop_generation,
        frame_id,
        locals: locals_nodes,
        autos: autos_nodes,
    })
}

/// Fetches Locals/Arguments/Return Value variables and builds Autos from
/// source references while tracking value changes across stops. `source_text`
/// is the live editor buffer when the file is open; `None` falls back to disk.
#[allow(clippy::too_many_arguments)]
pub fn fetch_variables(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    source_file: Option<&str>,
    paused_line: u32,
    source_text: Option<&str>,
    tracker: &VariableChangeTracker,
    inspector: &dyn DapInspector,
) -> Result<DebugVariablesSnapshot, String> {
    let raw = load_raw_frame_variables(session_id, stop_generation, frame_id, inspector)?;
    let frame_key = format!("legacy:{frame_id}");
    let extracted = autos_expressions_for(source_file, paused_line, source_text);
    build_variables_snapshot(
        session_id,
        stop_generation,
        frame_id,
        &frame_key,
        &raw,
        &extracted,
        tracker,
        inspector,
    )
}

#[derive(Debug, Clone)]
struct CachedFrameVariables {
    raw: RawFrameVariables,
    frame_key: String,
    source_text: Option<String>,
    paused_line: u32,
    extracted: Vec<String>,
    snapshot: DebugVariablesSnapshot,
}

#[derive(Debug, Default)]
struct StopInspectionState {
    raw_stacks: HashMap<(u64, u64, i64), Vec<RawDapStackFrame>>,
    frame_variables: HashMap<(u64, u64, i64, i64), CachedFrameVariables>,
}

#[derive(Debug, Default)]
struct SessionInspectionCache {
    state: Mutex<StopInspectionState>,
}

/// Per-stop adapter read cache shared by live inspection and historical
/// snapshot capture. Holds the raw call stack per `(session, stop, thread)` and
/// the variable load per `(session, stop, thread, frame)` so both readers get
/// one adapter load and one result. Each session has its own wait lock so a
/// slow adapter in one session cannot block inspection in another session.
#[derive(Debug, Default)]
pub struct StopInspectionCache {
    sessions: Mutex<HashMap<u64, Arc<SessionInspectionCache>>>,
    /// Locked only while `sessions` is held.
    ended: Mutex<HashSet<u64>>,
}

impl StopInspectionCache {
    pub fn new() -> Self {
        Self::default()
    }

    fn session_cache(&self, session_id: u64) -> Arc<SessionInspectionCache> {
        let mut sessions = super::lock(&self.sessions);
        if super::lock(&self.ended).contains(&session_id) {
            // A late reader gets a cache that is dropped with it.
            return Arc::default();
        }
        Arc::clone(
            sessions
                .entry(session_id)
                .or_insert_with(|| Arc::new(SessionInspectionCache::default())),
        )
    }

    fn raw_stack_locked(
        state: &mut StopInspectionState,
        session_id: u64,
        stop_generation: u64,
        thread_id: i64,
        inspector: &dyn DapInspector,
    ) -> Result<Vec<RawDapStackFrame>, String> {
        let key = (session_id, stop_generation, thread_id);
        if let Some(cached) = state.raw_stacks.get(&key) {
            return Ok(cached.clone());
        }
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        let frames = match inspector.stack_trace(thread_id, 0, 0) {
            Ok(frames) => frames,
            Err(error) => {
                if inspector.current_stop_generation() != stop_generation {
                    return Err(stale_error(session_id, stop_generation));
                }
                return Err(error);
            }
        };
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        state.raw_stacks.insert(key, frames.clone());
        Ok(frames)
    }

    /// Fetches and classifies the call stack using the cached raw stack.
    #[allow(clippy::too_many_arguments)]
    pub fn fetch_call_stack(
        &self,
        session_id: u64,
        stop_generation: u64,
        thread_id: i64,
        workspace_root: &Path,
        just_my_code: bool,
        show_external_code: bool,
        inspector: &dyn DapInspector,
    ) -> Result<Vec<DebugStackFrame>, String> {
        let session = self.session_cache(session_id);
        let mut state = super::lock(&session.state);
        let raw = Self::raw_stack_locked(
            &mut state,
            session_id,
            stop_generation,
            thread_id,
            inspector,
        )?;
        drop(state);
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        Ok(fold_call_stack(
            raw,
            stop_generation,
            thread_id,
            workspace_root,
            just_my_code,
            show_external_code,
        ))
    }

    /// Loads or reuses the variables snapshot for one session/stop/thread/frame.
    /// A live buffer (`source_text: Some`) always wins over a disk-derived
    /// cached snapshot; history reads (`None`) reuse a cached live result so
    /// both views show identical Autos.
    #[allow(clippy::too_many_arguments)]
    pub fn load_variables(
        &self,
        session_id: u64,
        stop_generation: u64,
        thread_id: i64,
        frame_id: i64,
        source_file: Option<&str>,
        paused_line: u32,
        source_text: Option<&str>,
        tracker: &VariableChangeTracker,
        inspector: &dyn DapInspector,
    ) -> Result<DebugVariablesSnapshot, String> {
        let session = self.session_cache(session_id);
        let mut state = super::lock(&session.state);
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        state
            .raw_stacks
            .retain(|(id, generation, _), _| *id != session_id || *generation == stop_generation);
        state
            .frame_variables
            .retain(|(id, generation, _, _), _| {
                *id != session_id || *generation == stop_generation
            });

        let raw_stack = match Self::raw_stack_locked(
            &mut state,
            session_id,
            stop_generation,
            thread_id,
            inspector,
        ) {
            Ok(frames) => Some(frames),
            Err(error) => {
                if inspector.current_stop_generation() != stop_generation {
                    return Err(error);
                }
                None
            }
        };
        let frame_key = match raw_stack.as_deref() {
            Some(raw_frames) => {
                let current_keys = current_stack_frame_keys(raw_frames, thread_id);
                tracker.retain_frames(session_id, thread_id, &current_keys);
                stable_frame_key(raw_frames, thread_id, frame_id)
            }
            None => format!("frame:{thread_id}:missing:{frame_id}"),
        };
        let extracted = autos_expressions_for(source_file, paused_line, source_text);
        let key = (session_id, stop_generation, thread_id, frame_id);
        if let Some(cached) = state.frame_variables.get(&key).cloned() {
            let same_paused_line = cached.paused_line == paused_line;
            let same_frame_key = cached.frame_key == frame_key;
            if same_frame_key && same_paused_line {
                let request_live = source_text.is_some();
                // History reads reuse a cached live-buffer result; live reads
                // reuse only when the same text (or same expressions) applies.
                if !request_live
                    || cached.source_text == source_text.map(str::to_string)
                    || cached.extracted == extracted
                {
                    return Ok(cached.snapshot);
                }
            }
            let snapshot = build_variables_snapshot(
                session_id,
                stop_generation,
                frame_id,
                &frame_key,
                &cached.raw,
                &extracted,
                tracker,
                inspector,
            )?;
            state.frame_variables.insert(
                key,
                CachedFrameVariables {
                    raw: cached.raw,
                    frame_key,
                    source_text: source_text.map(str::to_string),
                    paused_line,
                    extracted,
                    snapshot: snapshot.clone(),
                },
            );
            return Ok(snapshot);
        }

        let raw = load_raw_frame_variables(session_id, stop_generation, frame_id, inspector)?;
        let snapshot = build_variables_snapshot(
            session_id,
            stop_generation,
            frame_id,
            &frame_key,
            &raw,
            &extracted,
            tracker,
            inspector,
        )?;
        state.frame_variables.insert(
            key,
            CachedFrameVariables {
                raw,
                frame_key,
                source_text: source_text.map(str::to_string),
                paused_line,
                extracted,
                snapshot: snapshot.clone(),
            },
        );
        Ok(snapshot)
    }

    /// Drops cached adapter data for one stop after a mutation (Set Value,
    /// side-effecting evaluate) so the next read reloads fresh values.
    pub fn invalidate_stop(&self, session_id: u64, stop_generation: u64) {
        let session = super::lock(&self.sessions).get(&session_id).cloned();
        let Some(session) = session else {
            return;
        };
        let mut state = super::lock(&session.state);
        state
            .raw_stacks
            .retain(|(id, generation, _), _| *id != session_id || *generation != stop_generation);
        state
            .frame_variables
            .retain(|(id, generation, _, _), _| {
                *id != session_id || *generation != stop_generation
            });
    }

    /// Drops all cached data for a session without waiting on an in-flight
    /// adapter request from that session.
    pub fn invalidate_session(&self, session_id: u64) {
        super::lock(&self.sessions).remove(&session_id);
    }

    pub fn clear_session(&self, session_id: u64) {
        self.invalidate_session(session_id);
    }

    /// Releases the session's reads and stops caching new ones.
    pub fn end_session(&self, session_id: u64) {
        let mut sessions = super::lock(&self.sessions);
        super::lock(&self.ended).insert(session_id);
        sessions.remove(&session_id);
    }
}

fn cycle_detected_node(variables_reference: u64) -> DebugVariableNode {
    DebugVariableNode {
        id: format!("cycle:{variables_reference}"),
        name: "<cycle>".to_string(),
        value: "Cycle detected; expansion stopped.".to_string(),
        type_name: String::new(),
        evaluate_name: None,
        variables_reference: 0,
        has_children: false,
        changed: false,
        error_message: Some(
            "Cycle detected: this variable references an ancestor object.".to_string(),
        ),
        can_set_value: false,
    }
}

pub(crate) fn expansion_error_node(parent_variables_ref: u64, error: String) -> DebugVariableNode {
    DebugVariableNode {
        id: format!("error:{parent_variables_ref}"),
        name: "<error>".to_string(),
        value: error.clone(),
        type_name: String::new(),
        evaluate_name: None,
        variables_reference: 0,
        has_children: false,
        changed: false,
        error_message: Some(error),
        can_set_value: false,
    }
}

/// Lazily loads child variables for `parent_variables_ref`. `ancestor_refs`
/// contains the expansion path; re-entering one yields a safe non-expanding
/// cycle indicator. Adapter errors are isolated to an error row.
pub fn expand_variable_children(
    session_id: u64,
    stop_generation: u64,
    parent_variables_ref: u64,
    ancestor_refs: &[u64],
    tracker: &VariableChangeTracker,
    inspector: &dyn DapInspector,
) -> Result<Vec<DebugVariableNode>, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    if parent_variables_ref == 0 {
        return Ok(Vec::new());
    }
    if ancestor_refs.contains(&parent_variables_ref) {
        return Ok(vec![cycle_detected_node(parent_variables_ref)]);
    }
    let raw_variables = match inspector.variables(parent_variables_ref, None, None) {
        Ok(variables) => variables,
        Err(error) => {
            if inspector.current_stop_generation() != stop_generation {
                return Err(stale_error(session_id, stop_generation));
            }
            return Ok(vec![expansion_error_node(parent_variables_ref, error)]);
        }
    };
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }

    let supports_set = inspector.supports_set_variable();
    let scope_key = format!("expand:{parent_variables_ref}");
    let mut children = Vec::with_capacity(raw_variables.len());
    for (index, raw) in raw_variables.into_iter().enumerate() {
        let changed = tracker.record_value(
            session_id,
            stop_generation, &scope_key,
            &raw.name,
            &raw.value,
        );
        children.push(DebugVariableNode {
            id: format!("child:{parent_variables_ref}:{index}:{}", raw.name),
            name: raw.name.clone(),
            value: raw.value,
            type_name: raw.type_name.unwrap_or_default(),
            evaluate_name: raw.evaluate_name.or(Some(raw.name.clone())),
            variables_reference: raw.variables_reference,
            has_children: raw.variables_reference != 0,
            changed,
            error_message: None,
            can_set_value: supports_set && !raw.name.starts_with('$'),
        });
    }
    Ok(children)
}

/// Resolves the DAP scope `variables_reference` (`Locals` or `Arguments`) that
/// contains a top-level variable named `name` on `frame_id`. Falls back to the
/// first non-zero `Locals` scope reference when the variable is not listed.
pub fn resolve_top_level_scope_reference(
    frame_id: i64,
    name: &str,
    inspector: &dyn DapInspector,
) -> Option<u64> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return None;
    }
    let scopes = inspector.scopes(frame_id).ok()?;
    let mut fallback_locals: Option<u64> = None;
    for scope in scopes {
        let kind = classify_scope(&scope.name);
        if (kind != ScopeKind::Locals && kind != ScopeKind::Arguments)
            || scope.variables_reference == 0
        {
            continue;
        }
        if kind == ScopeKind::Locals && fallback_locals.is_none() {
            fallback_locals = Some(scope.variables_reference);
        }
        if let Ok(raw_variables) = inspector.variables(scope.variables_reference, None, None)
            && raw_variables.iter().any(|raw| raw.name == trimmed)
        {
            return Some(scope.variables_reference);
        }
    }
    fallback_locals
}

/// Sets a variable value through DAP `setVariable`, validating capability and
/// returning a rollback-safe error message on rejection.
pub fn set_variable_value(
    session_id: u64,
    stop_generation: u64,
    parent_variables_ref: u64,
    name: &str,
    new_value: &str,
    inspector: &dyn DapInspector,
) -> Result<DebugVariableNode, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    if name.trim().is_empty() {
        return Err(
            "Variable name cannot be empty; the previous value was kept.".to_string(),
        );
    }
    if parent_variables_ref == 0 {
        return Err(
            "Cannot set variable value: invalid variable scope reference; the previous value was kept."
                .to_string(),
        );
    }
    if !inspector.supports_set_variable() {
        return Err(
            "Setting variable values is not supported by the active debug adapter; the previous value was kept."
                .to_string(),
        );
    }
    let result = match inspector.set_variable(parent_variables_ref, name, new_value) {
        Ok(result) => result,
        Err(error) => {
            if inspector.current_stop_generation() != stop_generation {
                return Err(stale_error(session_id, stop_generation));
            }
            return Err(format!(
                "Could not set '{name}' to '{new_value}': {error}. The previous value was kept."
            ));
        }
    };
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let variables_reference = result.variables_reference.unwrap_or(0);
    Ok(DebugVariableNode {
        id: format!("set:{parent_variables_ref}:{name}"),
        name: name.to_string(),
        value: result.value,
        type_name: result.type_name.unwrap_or_default(),
        evaluate_name: Some(name.to_string()),
        variables_reference,
        has_children: variables_reference != 0,
        changed: false,
        error_message: None,
        can_set_value: true,
    })
}

// ---------------------------------------------------------------------------
// Watch & QuickWatch (#125)
// ---------------------------------------------------------------------------

const WATCHES_FILE_NAME: &str = "debug-watches.json";

#[derive(Debug, Clone)]
struct WatchItem {
    id: String,
    expression: String,
    revision: u64,
}

#[derive(Debug)]
struct WatchStoreInner {
    storage_dir: PathBuf,
    watches: Vec<WatchItem>,
    next_id: u64,
    next_revision: u64,
}

#[derive(Clone)]
pub struct WatchStore {
    inner: Arc<Mutex<WatchStoreInner>>,
}

fn empty_watch_entry(id: &str, expression: &str) -> DebugWatchEntry {
    DebugWatchEntry {
        id: id.to_string(),
        expression: expression.to_string(),
        value: String::new(),
        type_name: String::new(),
        variables_reference: 0,
        has_children: false,
        changed: false,
        is_stale: true,
        error_message: None,
    }
}

fn persist_watches(inner: &WatchStoreInner) {
    let watches: Vec<Value> = inner
        .watches
        .iter()
        .map(|item| {
            json!({
                "id": item.id,
                "expression": item.expression,
                "revision": item.revision,
            })
        })
        .collect();
    let value = json!({
        "version": 1,
        "watches": watches,
    });
    let _ = persist_json_atomic(&inner.storage_dir, WATCHES_FILE_NAME, &value);
}

impl WatchStore {
    /// Opens (or initializes) the workspace watch store in
    /// `<storage_dir>/debug-watches.json`.
    pub fn new(storage_dir: impl AsRef<Path>) -> Self {
        let storage_dir = storage_dir.as_ref().to_path_buf();
        let mut watches = Vec::new();
        let mut max_suffix = 0u64;
        let mut max_revision = 0u64;
        if let Ok(text) = fs::read_to_string(storage_dir.join(WATCHES_FILE_NAME)) {
            if let Ok(root) = serde_json::from_str::<Value>(&text) {
                let items = root
                    .get("watches")
                    .and_then(Value::as_array)
                    .cloned()
                    .or_else(|| root.as_array().cloned())
                    .unwrap_or_default();
                for (index, item) in items.iter().enumerate() {
                    let Some(expression) = item
                        .get("expression")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|expr| !expr.is_empty())
                    else {
                        continue;
                    };
                    let id = item
                        .get("id")
                        .and_then(Value::as_str)
                        .filter(|id| !id.is_empty())
                        .map(str::to_string)
                        .unwrap_or_else(|| format!("watch-{}", index + 1));
                    if let Some(suffix) = id.strip_prefix("watch-").and_then(|n| n.parse::<u64>().ok()) {
                        max_suffix = max_suffix.max(suffix);
                    }
                    let revision = item
                        .get("revision")
                        .and_then(Value::as_u64)
                        .unwrap_or(index as u64 + 1);
                    max_revision = max_revision.max(revision);
                    watches.push(WatchItem {
                        id,
                        expression: expression.to_string(),
                        revision,
                    });
                }
            }
        }
        Self {
            inner: Arc::new(Mutex::new(WatchStoreInner {
                storage_dir,
                watches,
                next_id: max_suffix + 1,
                next_revision: max_revision + 1,
            })),
        }
    }

    pub fn add_watch(&self, expression: &str) -> Result<DebugWatchEntry, String> {
        let expression = expression.trim();
        if expression.is_empty() {
            return Err("Watch expression cannot be empty.".to_string());
        }
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| "Watch store lock poisoned.".to_string())?;
        let id = format!("watch-{}", inner.next_id);
        inner.next_id += 1;
        let revision = inner.next_revision;
        inner.next_revision += 1;
        inner.watches.push(WatchItem {
            id: id.clone(),
            expression: expression.to_string(),
            revision,
        });
        persist_watches(&inner);
        Ok(empty_watch_entry(&id, expression))
    }

    pub fn update_watch(&self, id: &str, expression: &str) -> Result<DebugWatchEntry, String> {
        let expression = expression.trim();
        if expression.is_empty() {
            return Err("Watch expression cannot be empty.".to_string());
        }
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| "Watch store lock poisoned.".to_string())?;
        let Some(index) = inner.watches.iter().position(|item| item.id == id) else {
            return Err(format!("Watch '{id}' not found."));
        };
        if inner.watches[index].expression != expression {
            let revision = inner.next_revision;
            inner.next_revision += 1;
            inner.watches[index].expression = expression.to_string();
            inner.watches[index].revision = revision;
            persist_watches(&inner);
        }
        Ok(empty_watch_entry(
            &inner.watches[index].id,
            &inner.watches[index].expression,
        ))
    }

    pub fn remove_watch(&self, id: &str) -> bool {
        let Ok(mut inner) = self.inner.lock() else {
            return false;
        };
        let before = inner.watches.len();
        inner.watches.retain(|item| item.id != id);
        let removed = inner.watches.len() != before;
        if removed {
            persist_watches(&inner);
        }
        removed
    }

    pub fn clear_watches(&self) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        inner.watches.clear();
        persist_watches(&inner);
    }

    pub fn list_watches(&self) -> Vec<DebugWatchEntry> {
        let Ok(inner) = self.inner.lock() else {
            return Vec::new();
        };
        inner
            .watches
            .iter()
            .map(|item| empty_watch_entry(&item.id, &item.expression))
            .collect()
    }

    fn snapshot_items(&self) -> Vec<WatchItem> {
        self.inner
            .lock()
            .map(|inner| inner.watches.clone())
            .unwrap_or_default()
    }

    fn current_item(&self, id: &str) -> Option<WatchItem> {
        self.inner
            .lock()
            .ok()
            .and_then(|inner| inner.watches.iter().find(|item| item.id == id).cloned())
    }
}

/// Marks every watch row stale while preserving its expression and last value.
pub fn mark_watches_stale(watches: &mut [DebugWatchEntry]) {
    for watch in watches {
        watch.is_stale = true;
    }
}

/// Evaluates each watch independently against `(stop_generation, frame_id)`.
/// Failures are isolated per row, and late/deleted/updated responses are
/// discarded instead of resurrecting stale watches.
pub fn evaluate_watches(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    watch_store: &WatchStore,
    tracker: &VariableChangeTracker,
    inspector: &dyn DapInspector,
) -> Vec<DebugWatchEntry> {
    let is_current = || {
        inspector.is_paused() && inspector.current_stop_generation() == stop_generation
    };
    if !is_current() {
        return watch_store.list_watches();
    }
    let initial_items = watch_store.snapshot_items();
    let mut fresh: HashMap<String, (u64, DebugWatchEntry)> = HashMap::new();
    let mut stale_detected = false;

    for item in initial_items {
        if watch_store
            .current_item(&item.id)
            .map(|current| current.revision)
            != Some(item.revision)
        {
            continue;
        }
        if !is_current() {
            stale_detected = true;
            break;
        }
        let evaluation = evaluate_formatted(inspector, &item.expression, frame_id, "watch");
        if !is_current() {
            stale_detected = true;
            break;
        }
        if watch_store
            .current_item(&item.id)
            .map(|current| current.revision)
            != Some(item.revision)
        {
            // Deleted or edited while evaluation was in flight.
            continue;
        }
        let scope_key = format!("watch:{}", item.id);
        let entry = match evaluation {
            Ok(raw) => {
                let changed =
                    tracker.record_value(session_id, stop_generation, &scope_key, "value", &raw.result);
                DebugWatchEntry {
                    id: item.id.clone(),
                    expression: item.expression.clone(),
                    value: raw.result,
                    type_name: raw.type_name.unwrap_or_default(),
                    variables_reference: raw.variables_reference,
                    has_children: raw.variables_reference != 0,
                    changed,
                    is_stale: false,
                    error_message: None,
                }
            }
            Err(error) => DebugWatchEntry {
                id: item.id.clone(),
                expression: item.expression.clone(),
                value: String::new(),
                type_name: String::new(),
                variables_reference: 0,
                has_children: false,
                changed: false,
                is_stale: false,
                error_message: Some(error),
            },
        };
        fresh.insert(item.id.clone(), (item.revision, entry));
    }

    if stale_detected || !is_current() {
        return watch_store.list_watches();
    }

    let current_items = watch_store.snapshot_items();
    let mut rows = Vec::with_capacity(current_items.len());
    for item in current_items {
        if let Some((revision, entry)) = fresh.remove(&item.id) {
            if revision == item.revision {
                rows.push(entry);
                continue;
            }
        }
        rows.push(empty_watch_entry(&item.id, &item.expression));
    }
    rows
}

/// Evaluates an expression that may carry format specifiers (#826).
fn evaluate_formatted(
    inspector: &dyn DapInspector,
    expression: &str,
    frame_id: i64,
    context: &str,
) -> Result<RawDapEvaluateResult, String> {
    let (base, format) = ValueFormat::parse(expression)?;
    let mut raw = inspector.evaluate(base, frame_argument(frame_id), context)?;
    raw.result = format.apply(raw.result, raw.type_name.as_deref().unwrap_or_default());
    Ok(raw)
}

/// Evaluates a QuickWatch expression against the active frame. Errors from the
/// expression itself are returned as `error_message` on the result; stale
/// responses return `Err`.
pub fn evaluate_quick_watch(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    expression: &str,
    inspector: &dyn DapInspector,
) -> Result<DebugEvaluateResult, String> {
    let expression = expression.trim();
    if expression.is_empty() {
        return Err("QuickWatch expression cannot be empty.".to_string());
    }
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    if !inspector.is_paused() {
        return Err("QuickWatch evaluation requires a paused debug session.".to_string());
    }
    let evaluation = evaluate_formatted(inspector, expression, frame_id, "watch");
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let base = DebugEvaluateResult {
        session_id,
        stop_generation,
        frame_id,
        expression: expression.to_string(),
        value: String::new(),
        type_name: String::new(),
        variables_reference: 0,
        has_children: false,
        error_message: None,
    };
    Ok(match evaluation {
        Ok(raw) => DebugEvaluateResult {
            value: raw.result,
            type_name: raw.type_name.unwrap_or_default(),
            variables_reference: raw.variables_reference,
            has_children: raw.variables_reference != 0,
            ..base
        },
        Err(error) => DebugEvaluateResult {
            error_message: Some(error),
            ..base
        },
    })
}

// ---------------------------------------------------------------------------
// DataTips & pinned DataTips (#823, #242)
// ---------------------------------------------------------------------------

/// Evaluates an editor hover DataTip bound strictly to `(session_id,
/// stop_generation, frame_id)`. Returns `Ok(None)` when the stop generation
/// changed before the response arrived.
pub fn evaluate_hover_datatip(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    expression: &str,
    inspector: &dyn DapInspector,
) -> Result<Option<DebugEvaluateResult>, String> {
    let expression = expression.trim();
    if expression.is_empty() {
        return Ok(None);
    }
    if inspector.current_stop_generation() != stop_generation {
        return Ok(None);
    }
    if !inspector.is_paused() {
        return Ok(None);
    }
    let evaluation = evaluate_formatted(inspector, expression, frame_id, "hover");
    if inspector.current_stop_generation() != stop_generation {
        return Ok(None);
    }
    let base = DebugEvaluateResult {
        session_id,
        stop_generation,
        frame_id,
        expression: expression.to_string(),
        value: String::new(),
        type_name: String::new(),
        variables_reference: 0,
        has_children: false,
        error_message: None,
    };
    Ok(Some(match evaluation {
        Ok(raw) => DebugEvaluateResult {
            value: raw.result,
            type_name: raw.type_name.unwrap_or_default(),
            variables_reference: raw.variables_reference,
            has_children: raw.variables_reference != 0,
            ..base
        },
        Err(error) => DebugEvaluateResult {
            error_message: Some(error),
            ..base
        },
    }))
}

const PINNED_FILE_NAME: &str = "debug-pinned-datatips.json";

#[derive(Debug, Clone)]
struct PinnedAnchor {
    id: String,
    canonical_path: String,
    line: u32,
    expression: String,
    note: String,
    offset_x: f64,
    offset_y: f64,
    collapsed: bool,
    /// Frame name the pin belongs to; `None` until the pin is bound.
    method: Option<String>,
}

#[derive(Debug)]
struct PinnedStoreInner {
    storage_dir: PathBuf,
    anchors: Vec<PinnedAnchor>,
    next_id: u64,
}

#[derive(Clone)]
pub struct PinnedDataTipStore {
    inner: Arc<Mutex<PinnedStoreInner>>,
}

fn pinned_record_from_anchor(anchor: &PinnedAnchor) -> PinnedDataTipRecord {
    PinnedDataTipRecord {
        id: anchor.id.clone(),
        canonical_path: anchor.canonical_path.clone(),
        line: anchor.line,
        expression: anchor.expression.clone(),
        note: anchor.note.clone(),
        offset_x: anchor.offset_x,
        offset_y: anchor.offset_y,
        collapsed: anchor.collapsed,
        value: String::new(),
        type_name: String::new(),
        variables_reference: 0,
        has_children: false,
        changed: false,
        is_available: false,
        error_message: None,
    }
}

fn persist_pinned(inner: &PinnedStoreInner) {
    let anchors: Vec<Value> = inner
        .anchors
        .iter()
        .map(|anchor| {
            json!({
                "id": anchor.id,
                "canonical_path": anchor.canonical_path,
                "line": anchor.line,
                "expression": anchor.expression,
                "note": anchor.note,
                "offset_x": anchor.offset_x,
                "offset_y": anchor.offset_y,
                "collapsed": anchor.collapsed,
                "method": anchor.method,
            })
        })
        .collect();
    let value = json!({
        "version": 1,
        "anchors": anchors,
    });
    let _ = persist_json_atomic(&inner.storage_dir, PINNED_FILE_NAME, &value);
}

impl PinnedDataTipStore {
    /// Opens (or initializes) the workspace pinned DataTip store in
    /// `<storage_dir>/debug-pinned-datatips.json`.
    pub fn new(storage_dir: impl AsRef<Path>) -> Self {
        let storage_dir = storage_dir.as_ref().to_path_buf();
        let mut anchors = Vec::new();
        let mut max_suffix = 0u64;
        if let Ok(text) = fs::read_to_string(storage_dir.join(PINNED_FILE_NAME)) {
            if let Ok(root) = serde_json::from_str::<Value>(&text) {
                let items = root
                    .get("anchors")
                    .and_then(Value::as_array)
                    .cloned()
                    .or_else(|| root.as_array().cloned())
                    .unwrap_or_default();
                for (index, item) in items.iter().enumerate() {
                    let Some(expression) = item
                        .get("expression")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|expr| !expr.is_empty())
                    else {
                        continue;
                    };
                    let canonical_path = item
                        .get("canonical_path")
                        .and_then(Value::as_str)
                        .filter(|path| !path.trim().is_empty())
                        .map(str::to_string);
                    let Some(canonical_path) = canonical_path else {
                        continue;
                    };
                    let id = item
                        .get("id")
                        .and_then(Value::as_str)
                        .filter(|id| !id.is_empty())
                        .map(str::to_string)
                        .unwrap_or_else(|| format!("pin-{}", index + 1));
                    if let Some(suffix) = id.strip_prefix("pin-").and_then(|n| n.parse::<u64>().ok()) {
                        max_suffix = max_suffix.max(suffix);
                    }
                    anchors.push(PinnedAnchor {
                        id,
                        canonical_path,
                        line: item.get("line").and_then(Value::as_u64).unwrap_or(1) as u32,
                        expression: expression.to_string(),
                        note: item
                            .get("note")
                            .and_then(Value::as_str)
                            .unwrap_or_default()
                            .to_string(),
                        offset_x: item.get("offset_x").and_then(Value::as_f64).unwrap_or(0.0),
                        offset_y: item.get("offset_y").and_then(Value::as_f64).unwrap_or(0.0),
                        collapsed: item
                            .get("collapsed")
                            .and_then(Value::as_bool)
                            .unwrap_or(false),
                        method: item
                            .get("method")
                            .and_then(Value::as_str)
                            .filter(|method| !method.is_empty())
                            .map(str::to_string),
                    });
                }
            }
        }
        Self {
            inner: Arc::new(Mutex::new(PinnedStoreInner {
                storage_dir,
                anchors,
                next_id: max_suffix + 1,
            })),
        }
    }

    /// `method` is the frame name when pinning while paused in that file;
    /// without it the pin binds at the first stop on its line.
    pub fn pin(
        &self,
        path: &str,
        line: u32,
        expression: &str,
        method: Option<&str>,
    ) -> Result<PinnedDataTipRecord, String> {
        let path = path.trim();
        if path.is_empty() {
            return Err("Pinned DataTip path cannot be empty.".to_string());
        }
        if line == 0 {
            return Err("Pinned DataTip line must be greater than 0.".to_string());
        }
        let expression = expression.trim();
        if expression.is_empty() {
            return Err("Pinned DataTip expression cannot be empty.".to_string());
        }
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| "Pinned DataTip store lock poisoned.".to_string())?;
        let id = format!("pin-{}", inner.next_id);
        inner.next_id += 1;
        let anchor = PinnedAnchor {
            id,
            canonical_path: canonicalize_path(path),
            line,
            expression: expression.to_string(),
            note: String::new(),
            offset_x: 0.0,
            offset_y: 0.0,
            collapsed: false,
            method: method.filter(|method| !method.is_empty()).map(str::to_string),
        };
        let record = pinned_record_from_anchor(&anchor);
        inner.anchors.push(anchor);
        persist_pinned(&inner);
        Ok(record)
    }

    pub fn unpin(&self, id: &str) -> bool {
        let Ok(mut inner) = self.inner.lock() else {
            return false;
        };
        let before = inner.anchors.len();
        inner.anchors.retain(|anchor| anchor.id != id);
        let removed = inner.anchors.len() != before;
        if removed {
            persist_pinned(&inner);
        }
        removed
    }

    pub fn clear_all(&self) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        inner.anchors.clear();
        persist_pinned(&inner);
    }

    pub fn update_note(&self, id: &str, note: &str) -> bool {
        self.mutate_anchor(id, |anchor| {
            anchor.note = note.to_string();
        })
    }

    pub fn update_position(&self, id: &str, offset_x: f64, offset_y: f64) -> bool {
        self.mutate_anchor(id, |anchor| {
            anchor.offset_x = offset_x;
            anchor.offset_y = offset_y;
        })
    }

    pub fn set_collapsed(&self, id: &str, collapsed: bool) -> bool {
        self.mutate_anchor(id, |anchor| {
            anchor.collapsed = collapsed;
        })
    }

    fn mutate_anchor(&self, id: &str, update: impl FnOnce(&mut PinnedAnchor)) -> bool {
        let Ok(mut inner) = self.inner.lock() else {
            return false;
        };
        let Some(anchor) = inner.anchors.iter_mut().find(|anchor| anchor.id == id) else {
            return false;
        };
        update(anchor);
        persist_pinned(&inner);
        true
    }

    pub fn list_for_file(&self, path: &str) -> Vec<PinnedDataTipRecord> {
        let canonical = canonicalize_path(path);
        let Ok(inner) = self.inner.lock() else {
            return Vec::new();
        };
        inner
            .anchors
            .iter()
            .filter(|anchor| anchor.canonical_path == canonical)
            .map(pinned_record_from_anchor)
            .collect()
    }

    pub fn list_all(&self) -> Vec<PinnedDataTipRecord> {
        let Ok(inner) = self.inner.lock() else {
            return Vec::new();
        };
        inner.anchors.iter().map(pinned_record_from_anchor).collect()
    }

    fn snapshot_anchors(&self) -> Vec<PinnedAnchor> {
        self.inner
            .lock()
            .map(|inner| inner.anchors.clone())
            .unwrap_or_default()
    }

    fn contains_anchor(&self, id: &str) -> bool {
        self.inner
            .lock()
            .map(|inner| inner.anchors.iter().any(|anchor| anchor.id == id))
            .unwrap_or(false)
    }

    /// Refreshes pinned DataTip values when paused. A pin is in scope only when
    /// both its file and its method match the selected frame; an out-of-scope
    /// pin is not evaluated and is returned with `is_available = false`, as is
    /// every pin while running. `current_line` is the stop line, used to bind
    /// pins that have no method yet.
    #[allow(clippy::too_many_arguments)]
    pub fn refresh_pinned_datatips(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_id: i64,
        current_file: Option<&str>,
        current_method: Option<&str>,
        current_line: Option<u32>,
        is_paused: bool,
        tracker: &VariableChangeTracker,
        inspector: &dyn DapInspector,
    ) -> Vec<PinnedDataTipRecord> {
        let anchors = self.snapshot_anchors();
        let unavailable = |anchor: &PinnedAnchor| pinned_record_from_anchor(anchor);
        if anchors.is_empty() {
            return Vec::new();
        }
        let current_file_canonical = current_file.map(canonicalize_path);
        let current_method = current_method.filter(|method| !method.is_empty());
        if !is_paused
            || !inspector.is_paused()
            || inspector.current_stop_generation() != stop_generation
        {
            return anchors.iter().map(unavailable).collect();
        }

        let mut records = Vec::with_capacity(anchors.len());
        for anchor in anchors {
            if inspector.current_stop_generation() != stop_generation {
                return self
                    .snapshot_anchors()
                    .iter()
                    .map(unavailable)
                    .collect();
            }
            let file_matches = current_file_canonical
                .as_deref()
                .is_some_and(|file| file == anchor.canonical_path);
            let in_scope = file_matches
                && current_method.is_some_and(|method| match anchor.method.as_deref() {
                    Some(bound) => bound == method,
                    None => {
                        current_line == Some(anchor.line)
                            && self.mutate_anchor(&anchor.id, |stored| {
                                stored.method = Some(method.to_string());
                            })
                    }
                });
            if !in_scope {
                if self.contains_anchor(&anchor.id) {
                    records.push(unavailable(&anchor));
                }
                continue;
            }
            let evaluation =
                evaluate_formatted(inspector, &anchor.expression, frame_id, "watch");
            if inspector.current_stop_generation() != stop_generation {
                return self
                    .snapshot_anchors()
                    .iter()
                    .map(unavailable)
                    .collect();
            }
            if !self.contains_anchor(&anchor.id) {
                // Unpinned while evaluation was in flight.
                continue;
            }
            let mut record = pinned_record_from_anchor(&anchor);
            match evaluation {
                Ok(raw) => {
                    let changed = tracker.record_value(
                        session_id,
                        stop_generation, &format!("pinned:{}", anchor.id),
                        "value",
                        &raw.result,
                    );
                    record.value = raw.result;
                    record.type_name = raw.type_name.unwrap_or_default();
                    record.variables_reference = raw.variables_reference;
                    record.has_children = raw.variables_reference != 0;
                    record.changed = changed;
                    record.is_available = true;
                    record.error_message = None;
                }
                Err(error) => {
                    record.is_available = false;
                    record.error_message = Some(error);
                }
            }
            records.push(record);
        }
        records
    }
}

// ---------------------------------------------------------------------------
// Exception Helper (#819)
// ---------------------------------------------------------------------------

const MAX_INNER_EXCEPTION_DEPTH: usize = 10;
const MAX_INNER_EXCEPTION_SUMMARIES: usize = 32;

fn unquote_dap_value(value: &str) -> String {
    let trimmed = value.trim();
    if trimmed.len() >= 2 && trimmed.starts_with('"') && trimmed.ends_with('"') {
        let inner = &trimmed[1..trimmed.len() - 1];
        let mut out = String::with_capacity(inner.len());
        let mut chars = inner.chars();
        while let Some(c) = chars.next() {
            if c == '\\' {
                match chars.next() {
                    Some('n') => out.push('\n'),
                    Some('r') => out.push('\r'),
                    Some('t') => out.push('\t'),
                    Some('"') => out.push('"'),
                    Some('\\') => out.push('\\'),
                    Some(other) => {
                        out.push('\\');
                        out.push(other);
                    }
                    None => out.push('\\'),
                }
            } else {
                out.push(c);
            }
        }
        out
    } else {
        value.to_string()
    }
}

fn raw_exception_type(info: &RawDapExceptionInfo) -> String {
    if let Some(type_name) = info
        .type_name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
    {
        return type_name.to_string();
    }
    if !info.exception_id.trim().is_empty() {
        return info.exception_id.trim().to_string();
    }
    "Exception".to_string()
}

fn raw_exception_message(info: &RawDapExceptionInfo) -> String {
    if let Some(message) = info
        .message
        .as_deref()
        .filter(|message| !message.is_empty())
    {
        return message.to_string();
    }
    if let Some(description) = info
        .description
        .as_deref()
        .filter(|description| !description.is_empty())
    {
        return description.to_string();
    }
    String::new()
}

fn collect_raw_inner_exceptions(
    info: &RawDapExceptionInfo,
    out: &mut Vec<InnerExceptionSummary>,
    depth: usize,
) {
    if depth >= MAX_INNER_EXCEPTION_DEPTH || out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
        return;
    }
    for inner in &info.inner_exceptions {
        if out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
            break;
        }
        out.push(InnerExceptionSummary {
            exception_type: raw_exception_type(inner),
            message: raw_exception_message(inner),
            stack_trace: inner
                .stack_trace
                .clone()
                .filter(|stack| !stack.trim().is_empty()),
            variables_reference: 0,
        });
        // Siblings stay at the same depth; only nested children consume depth.
        collect_raw_inner_exceptions(inner, out, depth + 1);
    }
}

fn is_inner_exception_name(name: &str) -> bool {
    let trimmed = name.trim();
    trimmed.eq_ignore_ascii_case("InnerException")
        || trimmed.eq_ignore_ascii_case("$InnerException")
}

fn is_inner_exceptions_name(name: &str) -> bool {
    let trimmed = name.trim();
    trimmed.eq_ignore_ascii_case("InnerExceptions")
        || trimmed.eq_ignore_ascii_case("$InnerExceptions")
}

fn variable_has_value(variable: &RawDapVariable) -> bool {
    // netcoredbg gives a `null` member a reference too (#869).
    if variable.value.trim().eq_ignore_ascii_case("null") {
        return false;
    }
    !variable.value.trim().is_empty() || variable.variables_reference != 0
}

fn collect_inner_exception_variable(
    inspector: &dyn DapInspector,
    variable: &RawDapVariable,
    depth: usize,
    visited_containers: &mut HashSet<u64>,
    out: &mut Vec<InnerExceptionSummary>,
) {
    if depth >= MAX_INNER_EXCEPTION_DEPTH || out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
        return;
    }
    if !variable_has_value(variable) {
        return;
    }
    let inner_ref = variable.variables_reference;
    if inner_ref != 0 && !visited_containers.insert(inner_ref) {
        // Cycle detected: stop walking this branch.
        return;
    }
    let exception_type = variable
        .type_name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(str::to_string);
    let mut message = unquote_dap_value(&variable.value);
    let mut stack_trace = None;
    let mut nested_children: Option<Vec<RawDapVariable>> = None;
    if inner_ref != 0 {
        if let Ok(inner_children) = inspector.variables(inner_ref, None, None) {
            let mut inner_message: Option<String> = None;
            let mut inner_stack: Option<String> = None;
            let mut has_nested_inner = false;
            for child in &inner_children {
                let child_name = child.name.trim();
                if child_name.eq_ignore_ascii_case("Message") {
                    let value = unquote_dap_value(&child.value);
                    if !value.is_empty() {
                        inner_message = Some(value);
                    }
                } else if child_name.eq_ignore_ascii_case("StackTrace") {
                    let value = unquote_dap_value(&child.value);
                    if !value.is_empty() && !value.eq_ignore_ascii_case("null") {
                        inner_stack = Some(value);
                    }
                } else if (is_inner_exception_name(child_name)
                    || is_inner_exceptions_name(child_name))
                    && variable_has_value(child)
                {
                    has_nested_inner = true;
                }
            }
            if let Some(inner_message) = inner_message {
                message = inner_message;
            }
            stack_trace = inner_stack;
            if has_nested_inner {
                nested_children = Some(inner_children);
            }
        }
    }
    out.push(InnerExceptionSummary {
        exception_type: exception_type.unwrap_or_else(|| "Exception".to_string()),
        message,
        stack_trace,
        variables_reference: inner_ref,
    });
    if let Some(children) = nested_children {
        walk_inner_exception_children(
            inspector,
            &children,
            depth + 1,
            visited_containers,
            out,
        );
    }
}

/// Collects the `[N]` items of an exception collection. netcoredbg also lists
/// statics, indexers and several views of the same array beside them, so only
/// one backing member is followed to reach the items (#869).
fn collect_collection_elements(
    inspector: &dyn DapInspector,
    elements: &[RawDapVariable],
    depth: usize,
    visited_containers: &mut HashSet<u64>,
    out: &mut Vec<InnerExceptionSummary>,
) {
    let mut found_items = false;
    for element in elements
        .iter()
        .filter(|element| element.name.trim().starts_with('['))
    {
        found_items = true;
        collect_inner_exception_variable(inspector, element, depth, visited_containers, out);
    }
    if found_items {
        return;
    }
    let Some(backing) = elements.iter().find(|element| {
        matches!(
            element.name.trim(),
            "list" | "_list" | "items" | "_items" | "Items"
        ) && element.variables_reference != 0
    }) else {
        return;
    };
    if !visited_containers.insert(backing.variables_reference) {
        return;
    }
    if let Ok(children) = inspector.variables(backing.variables_reference, None, None) {
        collect_collection_elements(inspector, &children, depth, visited_containers, out);
    }
}

fn collect_inner_exceptions_collection(
    inspector: &dyn DapInspector,
    collection: &RawDapVariable,
    depth: usize,
    visited_containers: &mut HashSet<u64>,
    out: &mut Vec<InnerExceptionSummary>,
) {
    if depth >= MAX_INNER_EXCEPTION_DEPTH || out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
        return;
    }
    let collection_ref = collection.variables_reference;
    if collection_ref == 0 || !visited_containers.insert(collection_ref) {
        return;
    }
    let Ok(elements) = inspector.variables(collection_ref, None, None) else {
        return;
    };
    collect_collection_elements(
        inspector,
        &elements,
        depth,
        visited_containers,
        out,
    );
}

fn walk_inner_exception_children(
    inspector: &dyn DapInspector,
    children: &[RawDapVariable],
    depth: usize,
    visited_containers: &mut HashSet<u64>,
    out: &mut Vec<InnerExceptionSummary>,
) {
    if depth >= MAX_INNER_EXCEPTION_DEPTH || out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
        return;
    }
    let before = out.len();
    let plural: Vec<&RawDapVariable> = children
        .iter()
        .filter(|variable| {
            is_inner_exceptions_name(&variable.name) && variable_has_value(variable)
        })
        .collect();
    if !plural.is_empty() {
        for collection in plural {
            if depth >= MAX_INNER_EXCEPTION_DEPTH || out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
                break;
            }
            collect_inner_exceptions_collection(
                inspector,
                collection,
                depth,
                visited_containers,
                out,
            );
        }
        if out.len() > before {
            // InnerExceptions already contains InnerException (item 0).
            return;
        }
    }
    for variable in children {
        if !is_inner_exception_name(&variable.name) {
            continue;
        }
        if depth >= MAX_INNER_EXCEPTION_DEPTH || out.len() >= MAX_INNER_EXCEPTION_SUMMARIES {
            break;
        }
        collect_inner_exception_variable(inspector, variable, depth, visited_containers, out);
    }
}

/// Builds the inline exception helper payload from DAP `exceptionInfo` and
/// `$exception` evaluation, walking inner exceptions safely.
#[allow(clippy::too_many_arguments)]
pub fn build_exception_helper(
    session_id: u64,
    stop_generation: u64,
    thread_id: i64,
    frame_id: i64,
    source_file: Option<&str>,
    source_line: Option<u32>,
    is_break_when_thrown: &dyn Fn(&str) -> bool,
    inspector: &dyn DapInspector,
) -> Result<ExceptionHelperInfo, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let raw_info = match inspector.exception_info(thread_id) {
        Ok(info) => info,
        Err(_) => {
            if inspector.current_stop_generation() != stop_generation {
                return Err(stale_error(session_id, stop_generation));
            }
            None
        }
    };
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let evaluation = inspector
        .evaluate("$exception", frame_argument(frame_id), "watch")
        .ok();
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }

    let mut exception_variables_ref = 0u64;
    let mut eval_value = String::new();
    let mut eval_type = String::new();
    if let Some(result) = &evaluation {
        exception_variables_ref = result.variables_reference;
        eval_value = result.result.clone();
        eval_type = result.type_name.clone().unwrap_or_default();
    }

    if raw_info.is_none()
        && (evaluation.is_none()
            || (eval_value.trim().is_empty()
                && eval_type.trim().is_empty()
                && exception_variables_ref == 0))
    {
        return Err("No active exception is available for this stop.".to_string());
    }

    // Rules match full type names, and netcoredbg's `typeName` is the short
    // one: take the first namespaced name, else the first name at all (#1004).
    let adapter_id = raw_info
        .as_ref()
        .map(|info| info.exception_id.trim())
        .map(|id| id.strip_prefix("CLR/").unwrap_or(id));
    let names = [
        raw_info.as_ref().and_then(|info| info.type_name.as_deref()),
        Some(eval_type.as_str()),
        adapter_id,
    ];
    let mut named = names
        .iter()
        .flatten()
        .map(|name| name.trim())
        .filter(|name| !name.is_empty());
    let exception_type = named
        .clone()
        .find(|name| name.contains('.'))
        .or_else(|| named.next())
        .unwrap_or("Exception")
        .to_string();
    let break_when_thrown_enabled = is_break_when_thrown(&exception_type);
    let break_status = raw_info
        .as_ref()
        .map(|info| info.break_mode.trim())
        .filter(|mode| !mode.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| {
            if break_when_thrown_enabled {
                "always".to_string()
            } else {
                "userUnhandled".to_string()
            }
        });
    let adapter_message = raw_info
        .as_ref()
        .and_then(|info| info.message.as_deref())
        .map(str::trim)
        .filter(|message| !message.is_empty());
    let adapter_description = raw_info
        .as_ref()
        .and_then(|info| info.description.as_deref())
        .map(str::trim)
        .filter(|detail| !detail.is_empty());
    let message = adapter_message
        .or_else(|| (!eval_value.trim().is_empty()).then_some(eval_value.trim()))
        .or(adapter_description)
        .unwrap_or("")
        .to_string();
    let failure_detail = adapter_description.map(str::to_string);

    let mut inner_exceptions = Vec::new();
    if exception_variables_ref != 0 {
        if let Ok(root_children) =
            inspector.variables(exception_variables_ref, None, None)
        {
            let mut visited = HashSet::new();
            visited.insert(exception_variables_ref);
            walk_inner_exception_children(
                inspector,
                &root_children,
                0,
                &mut visited,
                &mut inner_exceptions,
            );
        }
    }
    if inner_exceptions.is_empty() {
        if let Some(info) = &raw_info {
            collect_raw_inner_exceptions(info, &mut inner_exceptions, 0);
        }
    }
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }

    Ok(ExceptionHelperInfo {
        session_id,
        stop_generation,
        thread_id,
        break_status,
        exception_type,
        message,
        failure_detail,
        source_file: source_file.map(str::to_string),
        source_line,
        inner_exceptions,
        exception_variables_ref,
        break_when_thrown_enabled,
    })
}

// ---------------------------------------------------------------------------
// Debug Console & Immediate Window (#824)
// ---------------------------------------------------------------------------

const DEFAULT_CONSOLE_CAPACITY: usize = 5_000;
const COMMAND_HISTORY_LIMIT: usize = 500;

#[derive(Debug)]
struct SessionConsole {
    entries: VecDeque<DebugConsoleEntry>,
    next_seq: u64,
    evicted_count: u64,
    history: Vec<String>,
    history_cursor: Option<usize>,
}

impl SessionConsole {
    fn new() -> Self {
        Self {
            entries: VecDeque::new(),
            next_seq: 1,
            evicted_count: 0,
            history: Vec::new(),
            history_cursor: None,
        }
    }
}

/// Bounded per-session Debug Console store with monotonic sequence numbers and
/// command history recall.
#[derive(Debug)]
pub struct DebugConsoleStore {
    max_entries: usize,
    sessions: HashMap<u64, SessionConsole>,
    evicted_sessions: HashSet<u64>,
}

impl Default for DebugConsoleStore {
    fn default() -> Self {
        Self::new()
    }
}

impl DebugConsoleStore {
    pub fn new() -> Self {
        Self::with_capacity(DEFAULT_CONSOLE_CAPACITY)
    }

    pub fn with_capacity(max_entries: usize) -> Self {
        Self {
            max_entries: max_entries.max(1),
            evicted_sessions: HashSet::new(),
            sessions: HashMap::new(),
        }
    }

    /// Appends an entry to the session's ring buffer, assigning the next
    /// monotonic `seq` and filling `timestamp_ms` when it is zero.
    pub fn append(&mut self, mut entry: DebugConsoleEntry) -> DebugConsoleEntry {
        if self.evicted_sessions.contains(&entry.session_id) {
            // Sequence 0 means nothing was stored.
            entry.seq = 0;
            return entry;
        }
        let max_entries = self.max_entries;
        let session = self
            .sessions
            .entry(entry.session_id)
            .or_insert_with(SessionConsole::new);
        entry.seq = session.next_seq;
        session.next_seq += 1;
        if entry.timestamp_ms == 0 {
            entry.timestamp_ms = now_ms();
        }
        if session.entries.len() >= max_entries {
            session.entries.pop_front();
            session.evicted_count = session.evicted_count.saturating_add(1);
        }
        session.entries.push_back(entry.clone());
        entry
    }

    /// Number of console entries evicted by the per-session ring buffer.
    pub fn evicted_count(&self, session_id: u64) -> u64 {
        self.sessions
            .get(&session_id)
            .map(|session| session.evicted_count)
            .unwrap_or(0)
    }

    /// Oldest console sequence number still retained for a session.
    pub fn oldest_seq(&self, session_id: u64) -> Option<u64> {
        self.sessions
            .get(&session_id)
            .and_then(|session| session.entries.front().map(|entry| entry.seq))
    }

    pub fn query(
        &self,
        session_id: u64,
        category_filter: Option<DebugConsoleCategory>,
        search_text: Option<&str>,
    ) -> Vec<DebugConsoleEntry> {
        let Some(session) = self.sessions.get(&session_id) else {
            return Vec::new();
        };
        let search = search_text
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(str::to_lowercase);
        session
            .entries
            .iter()
            .filter(|entry| {
                category_filter.map_or(true, |category| entry.category == category)
            })
            .filter(|entry| {
                search
                    .as_ref()
                    .map_or(true, |needle| entry.message.to_lowercase().contains(needle))
            })
            .cloned()
            .collect()
    }

    /// Clears retained entries and returns the last cleared sequence number
    /// (0 for an unknown/empty session). Sequence numbers keep increasing so a
    /// late batch at or below the returned value can be ignored (#858).
    pub fn clear(&mut self, session_id: u64) -> u64 {
        let Some(session) = self.sessions.get_mut(&session_id) else {
            return 0;
        };
        let cleared_seq = session.next_seq.saturating_sub(1);
        session.entries.clear();
        session.evicted_count = 0;
        session.history_cursor = None;
        cleared_seq
    }

    pub fn remove_session(&mut self, session_id: u64) {
        self.sessions.remove(&session_id);
    }

    /// Releases the session and refuses late writes from it.
    pub fn evict_session(&mut self, session_id: u64) {
        self.evicted_sessions.insert(session_id);
        self.remove_session(session_id);
    }

    /// Records a submitted command, collapsing consecutive duplicates.
    pub fn record_command(&mut self, session_id: u64, command: &str) {
        if self.evicted_sessions.contains(&session_id) {
            return;
        }
        let command = command.trim();
        if command.is_empty() {
            return;
        }
        let session = self
            .sessions
            .entry(session_id)
            .or_insert_with(SessionConsole::new);
        if session.history.last().map(String::as_str) != Some(command) {
            session.history.push(command.to_string());
            if session.history.len() > COMMAND_HISTORY_LIMIT {
                let _ = session.history.remove(0);
            }
        }
        session.history_cursor = None;
    }

    pub fn history(&self, session_id: u64) -> Vec<String> {
        self.sessions
            .get(&session_id)
            .map(|session| session.history.clone())
            .unwrap_or_default()
    }

    /// Up-arrow recall: returns the previous command and moves the cursor older.
    pub fn recall_previous(&mut self, session_id: u64) -> Option<String> {
        let session = self.sessions.get_mut(&session_id)?;
        if session.history.is_empty() {
            return None;
        }
        let target = match session.history_cursor {
            None => session.history.len() - 1,
            Some(0) => 0,
            Some(index) => index - 1,
        };
        session.history_cursor = Some(target);
        session.history.get(target).cloned()
    }

    /// Down-arrow recall: returns the next command or `None` when returning to
    /// the empty draft past the newest command.
    pub fn recall_next(&mut self, session_id: u64) -> Option<String> {
        let session = self.sessions.get_mut(&session_id)?;
        let index = session.history_cursor?;
        let next = index + 1;
        if next >= session.history.len() {
            session.history_cursor = None;
            return None;
        }
        session.history_cursor = Some(next);
        session.history.get(next).cloned()
    }
}

/// Strips Visual Studio's leading `?` shorthand and surrounding whitespace.
pub fn normalize_immediate_expression(raw: &str) -> String {
    let trimmed = raw.trim();
    let without_question = trimmed
        .strip_prefix('?')
        .map(str::trim_start)
        .unwrap_or(trimmed);
    without_question.trim().to_string()
}

/// Evaluates one Immediate Window command, appending input/output/error rows to
/// the Debug Console and discarding stale responses.
pub fn evaluate_immediate(
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    raw_input: &str,
    console_store: &mut DebugConsoleStore,
    inspector: &dyn DapInspector,
) -> Result<DebugConsoleEntry, String> {
    let raw_trimmed = raw_input.trim();
    if raw_trimmed.is_empty() {
        return Err("Immediate command cannot be empty.".to_string());
    }
    let expression = normalize_immediate_expression(raw_input);
    console_store.record_command(session_id, raw_trimmed);
    console_store.append(DebugConsoleEntry {
        session_id,
        seq: 0,
        timestamp_ms: 0,
        category: DebugConsoleCategory::ReplInput,
        message: raw_trimmed.to_string(),
        variables_reference: 0,
        has_children: false,
        type_name: None,
    });

    if !inspector.is_paused() {
        let error_entry = console_store.append(DebugConsoleEntry {
            session_id,
            seq: 0,
            timestamp_ms: 0,
            category: DebugConsoleCategory::ReplError,
            message: "Immediate evaluation requires a paused debug session.".to_string(),
            variables_reference: 0,
            has_children: false,
            type_name: None,
        });
        return Ok(error_entry);
    }
    if expression.is_empty() {
        let error_entry = console_store.append(DebugConsoleEntry {
            session_id,
            seq: 0,
            timestamp_ms: 0,
            category: DebugConsoleCategory::ReplError,
            message: "Immediate expression cannot be empty.".to_string(),
            variables_reference: 0,
            has_children: false,
            type_name: None,
        });
        return Ok(error_entry);
    }
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    let evaluation = evaluate_formatted(inspector, &expression, frame_id, "repl");
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    match evaluation {
        Ok(raw) => {
            let has_children = raw.variables_reference != 0;
            let output = console_store.append(DebugConsoleEntry {
                session_id,
                seq: 0,
                timestamp_ms: 0,
                category: DebugConsoleCategory::ReplOutput,
                message: raw.result,
                variables_reference: raw.variables_reference,
                has_children,
                type_name: raw
                    .type_name
                    .filter(|name| !name.trim().is_empty()),
            });
            Ok(output)
        }
        Err(error) => {
            let error_entry = console_store.append(DebugConsoleEntry {
                session_id,
                seq: 0,
                timestamp_ms: 0,
                category: DebugConsoleCategory::ReplError,
                message: error,
                variables_reference: 0,
                has_children: false,
                type_name: None,
            });
            Ok(error_entry)
        }
    }
}

// ---------------------------------------------------------------------------
// Visual Studio .NET Collection/Object Proxies & Summaries
// ---------------------------------------------------------------------------

pub const VIRTUAL_VAR_REF_BIT: u64 = 1u64 << 62;

const MAX_LIST_PREVIEW_ITEMS: usize = 100;
const MAX_DICT_PREVIEW_ITEMS: usize = 64;
const MAX_SUMMARY_LOCAL_ENRICH: usize = 24;
const MAX_SUMMARY_AUTO_ENRICH: usize = 12;
const MAX_ELEMENT_SUMMARY_ENRICH: usize = 32;
const MAX_OBJECT_CHILD_ENRICH: usize = 16;
const MAX_OBJECT_PREVIEW_CHARS: usize = 96;

#[derive(Debug, Clone)]
pub enum VirtualVariableEntry {
    Page {
        root: u64,
        offset: usize,
        slot: usize,
    },
    RawView {
        underlying_ref: u64,
    },
    StaticGroup {
        children: Vec<DebugVariableNode>,
    },
}

#[derive(Debug, Default)]
pub struct VirtualVariableStore {
    inner: Mutex<VariableCache>,
}

#[derive(Debug, Default)]
struct VariableCache {
    next_id: u64,
    entries: HashMap<u64, (u64, u64, VirtualVariableEntry)>,
    raw_cache: HashMap<(u64, u64, u64), Vec<RawDapVariable>>,
    array_lengths: HashMap<(u64, u64, u64), usize>,
    formats: HashMap<(u64, u64, u64), ValueFormat>,
    /// Per stop: a list's private array expression and the indexer a user would write.
    element_aliases: HashMap<(u64, u64), Vec<(String, String)>>,
    revision: u64,
}

impl VirtualVariableStore {
    pub fn new() -> Self {
        Self::default()
    }

    fn alias_list_elements(&self, session_id: u64, stop_generation: u64, array: &str) {
        let Some(owner) = array.strip_suffix("._items") else {
            return;
        };
        let alias = (format!("{array}["), format!("{owner}["));
        let mut cache = super::lock(&self.inner);
        // Element refs outlive a value edit, so these go only with the stop or the session.
        cache
            .element_aliases
            .retain(|(sid, stop), _| *sid != session_id || *stop == stop_generation);
        let aliases = cache
            .element_aliases
            .entry((session_id, stop_generation))
            .or_default();
        if !aliases.contains(&alias) {
            aliases.push(alias);
            // Longest first, so a list nested in a list element is rewritten inside out.
            aliases.sort_by_key(|(from, _)| std::cmp::Reverse(from.len()));
        }
    }

    /// Rewrites names the adapter derived from a list's array, including those of element members.
    fn apply_element_aliases(
        &self,
        session_id: u64,
        stop_generation: u64,
        nodes: &mut [DebugVariableNode],
    ) {
        let cache = super::lock(&self.inner);
        let Some(aliases) = cache.element_aliases.get(&(session_id, stop_generation)) else {
            return;
        };
        for name in nodes.iter_mut().filter_map(|node| node.evaluate_name.as_mut()) {
            for (from, to) in aliases {
                if let Some(rest) = name.strip_prefix(from.as_str()) {
                    *name = format!("{to}{rest}");
                }
            }
        }
    }

    pub fn insert(
        &self,
        session_id: u64,
        stop_generation: u64,
        entry: VirtualVariableEntry,
    ) -> u64 {
        let mut cache = super::lock(&self.inner);
        cache.next_id = cache.next_id.wrapping_add(1).max(1);
        let reference = VIRTUAL_VAR_REF_BIT | cache.next_id;
        cache
            .entries
            .insert(reference, (session_id, stop_generation, entry));
        reference
    }

    pub fn get(
        &self,
        session_id: u64,
        stop_generation: u64,
        reference: u64,
    ) -> Option<VirtualVariableEntry> {
        let cache = super::lock(&self.inner);
        let (sid, generation, entry) = cache.entries.get(&reference)?;
        (*sid == session_id && *generation == stop_generation).then(|| entry.clone())
    }

    pub fn clear_session(&self, session_id: u64) {
        let mut cache = super::lock(&self.inner);
        cache
            .array_lengths
            .retain(|(sid, _, _), _| *sid != session_id);
        cache.formats.retain(|(sid, _, _), _| *sid != session_id);
        cache.element_aliases.retain(|(sid, _), _| *sid != session_id);
        Self::invalidate(&mut cache, session_id);
    }

    /// Keeps a row's format for its expansion. Returns true for `,raw` rows,
    /// which get no Mink summary.
    pub(crate) fn remember_format(
        &self,
        session_id: u64,
        stop_generation: u64,
        expression: &str,
        reference: u64,
    ) -> bool {
        let Ok((_, format)) = ValueFormat::parse(expression) else {
            return false;
        };
        if reference != 0 && format != ValueFormat::default() {
            let mut cache = super::lock(&self.inner);
            cache
                .formats
                .retain(|(sid, stop, _), _| *sid != session_id || *stop == stop_generation);
            cache
                .formats
                .insert((session_id, stop_generation, reference), format);
        }
        format.raw
    }

    fn format_of(
        &self,
        session_id: u64,
        stop_generation: u64,
        reference: u64,
    ) -> Option<ValueFormat> {
        super::lock(&self.inner)
            .formats
            .get(&(session_id, stop_generation, reference))
            .copied()
    }

    pub fn edit_parent(&self, session: u64, stop: u64, reference: u64, name: &str) -> Option<u64> {
        let root = if reference & VIRTUAL_VAR_REF_BIT == 0 {
            reference
        } else {
            match self.get(session, stop, reference)? {
                VirtualVariableEntry::Page { root, .. } => root,
                VirtualVariableEntry::RawView { underlying_ref } => return Some(underlying_ref),
                VirtualVariableEntry::StaticGroup { .. } => return None,
            }
        };
        if let Some(index) = name
            .strip_prefix('[')
            .and_then(|v| v.strip_suffix(']'))
            .and_then(|v| v.parse::<usize>().ok())
            && let Some(fields) = super::lock(&self.inner)
                .raw_cache
                .get(&(session, stop, root))
            && let Some(items) = fields.iter().find(|field| field.name == "_items")
        {
            return (index < parse_usize_field(fields, &["_size"])?)
                .then_some(items.variables_reference);
        }
        Some(root)
    }

    pub fn invalidate_values(&self, session_id: u64) {
        Self::invalidate(&mut super::lock(&self.inner), session_id);
    }

    fn invalidate(cache: &mut VariableCache, session_id: u64) {
        cache.revision = cache.revision.wrapping_add(1);
        cache.entries.retain(|_, (sid, _, _)| *sid != session_id);
        cache.raw_cache.retain(|(sid, _, _), _| *sid != session_id);
    }

    fn fetch_raw_cached(
        &self,
        session_id: u64,
        stop_generation: u64,
        raw_ref: u64,
        inspector: &dyn DapInspector,
    ) -> Result<Vec<RawDapVariable>, String> {
        if raw_ref == 0 {
            return Ok(Vec::new());
        }
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        let key = (session_id, stop_generation, raw_ref);
        let revision = {
            let cache = super::lock(&self.inner);
            if let Some(cached) = cache.raw_cache.get(&key) {
                return Ok(cached.clone());
            }
            cache.revision
        };
        let fetched = inspector.variables(raw_ref, None, None)?;
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        let mut cache = super::lock(&self.inner);
        if cache.revision == revision {
            cache.raw_cache.insert(key, fetched.clone());
        }
        Ok(fetched)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CollectionProxyKind {
    List,
    Dictionary,
    HashSet,
    Queue,
    Stack,
    OtherCounted,
}

fn classify_collection_kind(type_name: &str) -> Option<CollectionProxyKind> {
    let base = type_name.split('<').next().unwrap_or(type_name).trim();
    if base.ends_with(".List")
        || base.ends_with(".ReadOnlyCollection")
        || base.ends_with(".ObservableCollection")
        || base.ends_with(".ImmutableList")
        || base.ends_with(".ImmutableArray")
        || base == "List"
    {
        Some(CollectionProxyKind::List)
    } else if base.ends_with(".Dictionary")
        || base.ends_with(".ConcurrentDictionary")
        || base.ends_with(".SortedDictionary")
        || base == "Dictionary"
    {
        Some(CollectionProxyKind::Dictionary)
    } else if base.ends_with(".HashSet") || base.ends_with(".SortedSet") || base == "HashSet" {
        Some(CollectionProxyKind::HashSet)
    } else if base.ends_with(".Queue") || base == "Queue" {
        Some(CollectionProxyKind::Queue)
    } else if base.ends_with(".Stack") || base == "Stack" {
        Some(CollectionProxyKind::Stack)
    } else if base.ends_with(".LinkedList") || base.ends_with(".ConcurrentBag") {
        Some(CollectionProxyKind::OtherCounted)
    } else {
        None
    }
}

fn is_bare_type_placeholder(value: &str) -> bool {
    let trimmed = value.trim();
    if trimmed.len() < 3 || !trimmed.starts_with('{') || !trimmed.ends_with('}') {
        return false;
    }
    if trimmed.contains('=') || trimmed.contains('"') || trimmed.contains('\'') {
        return false;
    }
    let mut generic_depth = 0usize;
    for ch in trimmed[1..trimmed.len() - 1].chars() {
        match ch {
            '<' => generic_depth += 1,
            '>' => generic_depth = generic_depth.saturating_sub(1),
            c if c.is_whitespace() && generic_depth == 0 => return false,
            _ => {}
        }
    }
    true
}

fn is_array_placeholder(value: &str, type_name: &str) -> bool {
    let trimmed = value.trim();
    trimmed.starts_with('{')
        && trimmed.ends_with('}')
        && (trimmed.contains('[') && trimmed.contains(']') || type_name.trim().ends_with("[]"))
        && !trimmed.contains('=')
}

fn is_target_parameter_count_error(raw: &RawDapVariable) -> bool {
    raw.type_name
        .as_deref()
        .is_some_and(|t| t.contains("TargetParameterCountException"))
        || raw.value.contains("TargetParameterCountException")
}

fn is_non_public_or_explicit_interface(raw: &RawDapVariable) -> bool {
    if raw.name == "Static members" {
        return false;
    }
    raw.name.starts_with('_') || raw.name.contains("k__BackingField") || raw.name.contains('.')
}

fn should_skip_object_preview(type_name: &str) -> bool {
    type_name.contains("Exception") || type_name.starts_with("System.Reflection.")
}

fn truncate_preview(text: &str, max_chars: usize) -> String {
    let count = text.chars().count();
    if count <= max_chars {
        return text.to_string();
    }
    let prefix: String = text.chars().take(max_chars.saturating_sub(1)).collect();
    format!("{prefix}…")
}

fn parse_usize_field(raws: &[RawDapVariable], names: &[&str]) -> Option<usize> {
    for target in names {
        if let Some(found) = raws.iter().find(|raw| raw.name == *target)
            && let Ok(parsed) = found.value.trim().parse::<usize>()
        {
            return Some(parsed);
        }
    }
    None
}

fn format_object_preview(raws: &[RawDapVariable]) -> Option<String> {
    let mut parts = Vec::new();
    for raw in raws {
        if is_target_parameter_count_error(raw) || is_non_public_or_explicit_interface(raw) {
            continue;
        }
        if raw.name == "Static members" {
            continue;
        }
        let val = raw.value.trim();
        if val.is_empty() || is_bare_type_placeholder(val) {
            continue;
        }
        let short_val = truncate_preview(val, 28);
        parts.push(format!("{} = {short_val}", raw.name));
        if parts.len() >= 3 {
            break;
        }
    }
    if parts.is_empty() {
        return None;
    }
    let joined = parts.join(", ");
    let content = truncate_preview(&joined, MAX_OBJECT_PREVIEW_CHARS.saturating_sub(4));
    Some(format!("{{ {content} }}"))
}

fn array_length(value: &str) -> Option<usize> {
    value.split_once('[')?.1.split_once(']')?.0.parse().ok()
}

pub(crate) fn compute_summary(
    session_id: u64,
    stop_generation: u64,
    value: &str,
    type_name: &str,
    variables_reference: u64,
    virtual_store: &VirtualVariableStore,
    inspector: &dyn DapInspector,
) -> Option<String> {
    let trimmed = value.trim();
    if is_array_placeholder(trimmed, type_name) {
        let stripped = trimmed
            .strip_prefix('{')
            .and_then(|s| s.strip_suffix('}'))
            .map(str::trim)?;
        if variables_reference != 0
            && type_name.ends_with("[]")
            && let Some(size) = array_length(stripped)
            && size > MAX_LIST_PREVIEW_ITEMS
        {
            super::lock(&virtual_store.inner)
                .array_lengths
                .insert((session_id, stop_generation, variables_reference), size);
        }
        if !stripped.is_empty() {
            return Some(stripped.to_string());
        }
    }
    if variables_reference == 0
        || (variables_reference & VIRTUAL_VAR_REF_BIT) != 0
        || !is_bare_type_placeholder(trimmed)
    {
        return None;
    }
    let raws = virtual_store
        .fetch_raw_cached(session_id, stop_generation, variables_reference, inspector)
        .ok()?;
    if classify_collection_kind(type_name).is_some()
        && let Some(count) = parse_usize_field(&raws, &["_size", "_count", "Count"])
    {
        let free = parse_usize_field(&raws, &["_freeCount"]).unwrap_or(0);
        return Some(format!("Count = {}", count.saturating_sub(free)));
    }
    if !should_skip_object_preview(type_name) {
        return format_object_preview(&raws);
    }
    None
}

/// Replaces `netcoredbg` bare type placeholders with Visual Studio–style
/// summaries (`Count = N`, `{ Name = "Alice", Language = "C#" }`, `string[0]`).
pub fn enrich_node_summary(
    session_id: u64,
    stop_generation: u64,
    node: &mut DebugVariableNode,
    virtual_store: &VirtualVariableStore,
    inspector: &dyn DapInspector,
) {
    if let Some(summary) = compute_summary(
        session_id,
        stop_generation,
        &node.value,
        &node.type_name,
        node.variables_reference,
        virtual_store,
        inspector,
    ) {
        node.value = summary;
    }
}

/// Enriches a DataTip or QuickWatch evaluation result using the same Visual
/// Studio summary rules as Locals/Autos/Watch.
pub fn enrich_evaluate_result(
    session_id: u64,
    stop_generation: u64,
    result: &mut DebugEvaluateResult,
    virtual_store: &VirtualVariableStore,
    inspector: &dyn DapInspector,
) {
    if result.error_message.is_some()
        || virtual_store.remember_format(
            session_id,
            stop_generation,
            &result.expression,
            result.variables_reference,
        )
    {
        return;
    }
    if let Some(summary) = compute_summary(
        session_id,
        stop_generation,
        &result.value,
        &result.type_name,
        result.variables_reference,
        virtual_store,
        inspector,
    ) {
        result.value = summary;
    }
}

/// Bounded summary enrichment across Locals and Autos for low-latency pauses.
pub fn enrich_variables_snapshot(
    session_id: u64,
    stop_generation: u64,
    snapshot: &mut DebugVariablesSnapshot,
    virtual_store: &VirtualVariableStore,
    inspector: &dyn DapInspector,
) {
    for (nodes, limit) in [
        (&mut snapshot.locals, MAX_SUMMARY_LOCAL_ENRICH),
        (&mut snapshot.autos, MAX_SUMMARY_AUTO_ENRICH),
    ] {
        for (index, node) in nodes.iter_mut().enumerate() {
            if index < limit || node.type_name.ends_with("[]") {
                enrich_node_summary(session_id, stop_generation, node, virtual_store, inspector);
            }
        }
    }
}

fn make_raw_view_node(
    session_id: u64,
    stop_generation: u64,
    underlying_ref: u64,
    virtual_store: &VirtualVariableStore,
) -> DebugVariableNode {
    let raw_ref = virtual_store.insert(
        session_id,
        stop_generation,
        VirtualVariableEntry::RawView { underlying_ref },
    );
    DebugVariableNode {
        id: format!("raw:{underlying_ref}"),
        name: "Raw View".to_string(),
        value: String::new(),
        type_name: String::new(),
        evaluate_name: None,
        variables_reference: raw_ref,
        has_children: true,
        changed: false,
        error_message: None,
        can_set_value: false,
    }
}

fn debug_node_from_raw(
    parent_ref: u64,
    index: usize,
    raw: RawDapVariable,
    supports_set: bool,
    changed: bool,
    name_override: Option<String>,
) -> DebugVariableNode {
    let name = name_override.unwrap_or_else(|| raw.name.clone());
    let can_set_value = supports_set && !name.starts_with('$') && !name.starts_with('<');
    DebugVariableNode {
        id: format!("child:{parent_ref}:{index}:{name}"),
        name: name.clone(),
        value: raw.value,
        type_name: raw.type_name.unwrap_or_default(),
        evaluate_name: raw.evaluate_name.or(Some(name)),
        variables_reference: raw.variables_reference,
        has_children: raw.variables_reference != 0,
        changed,
        error_message: None,
        can_set_value,
    }
}

fn is_array_element_list(raws: &[RawDapVariable]) -> bool {
    !raws.is_empty()
        && raws
            .iter()
            .take(4)
            .all(|raw| raw.name.starts_with('[') && raw.name.ends_with(']'))
}

fn indexed_page(
    inspector: &dyn DapInspector,
    reference: u64,
    start: usize,
    count: usize,
) -> Result<Vec<RawDapVariable>, String> {
    if count == 0 {
        return Ok(Vec::new());
    }
    let first = u32::try_from(start).map_err(|_| "Collection index out of range")?;
    let rows = inspector.variables(reference, Some(first), Some(count as u32))?;
    // Some adapters ignore paging and return the entire array.
    let skip = if start > 0 && rows.first().is_some_and(|r| r.name == "[0]") {
        start
    } else {
        0
    };
    Ok(rows.into_iter().skip(skip).take(count).collect())
}

/// Expands a variable reference using Visual Studio–style proxies for
/// `List<T>`, `Dictionary<K,V>`, `HashSet<T>`, `Queue<T>`, `Stack<T>`, clean
/// `Non-Public members` grouping, `TargetParameterCountException` filtering,
/// and `Raw View` fallback.
#[allow(clippy::too_many_arguments)]
pub fn expand_variable_children_enriched(
    session_id: u64,
    stop_generation: u64,
    parent_variables_ref: u64,
    ancestor_refs: &[u64],
    tracker: &VariableChangeTracker,
    virtual_store: &VirtualVariableStore,
    inspector: &dyn DapInspector,
) -> Result<Vec<DebugVariableNode>, String> {
    let format = virtual_store.format_of(session_id, stop_generation, parent_variables_ref);
    let expand = match format {
        Some(format) if format.raw => expand_variable_children,
        _ => {
            let mut children = expand_children_proxied(
                session_id,
                stop_generation,
                parent_variables_ref,
                ancestor_refs,
                tracker,
                virtual_store,
                inspector,
            )?;
            if let Some(format) = format {
                inherit_format(session_id, stop_generation, format, &mut children, virtual_store);
            }
            virtual_store.apply_element_aliases(session_id, stop_generation, &mut children);
            return Ok(children);
        }
    };
    let mut children = expand(
        session_id,
        stop_generation,
        parent_variables_ref,
        ancestor_refs,
        tracker,
        inspector,
    )?;
    if let Some(format) = format {
        inherit_format(session_id, stop_generation, format, &mut children, virtual_store);
    }
    Ok(children)
}

fn inherit_format(
    session_id: u64,
    stop_generation: u64,
    format: ValueFormat,
    children: &mut [DebugVariableNode],
    virtual_store: &VirtualVariableStore,
) {
    let mut cache = super::lock(&virtual_store.inner);
    for child in children {
        child.value = format.apply(std::mem::take(&mut child.value), &child.type_name);
        if child.variables_reference != 0 {
            cache.formats.insert(
                (session_id, stop_generation, child.variables_reference),
                format,
            );
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn expand_children_proxied(
    session_id: u64,
    stop_generation: u64,
    parent_variables_ref: u64,
    ancestor_refs: &[u64],
    tracker: &VariableChangeTracker,
    virtual_store: &VirtualVariableStore,
    inspector: &dyn DapInspector,
) -> Result<Vec<DebugVariableNode>, String> {
    if inspector.current_stop_generation() != stop_generation {
        return Err(stale_error(session_id, stop_generation));
    }
    if parent_variables_ref == 0 {
        return Ok(Vec::new());
    }
    if ancestor_refs.contains(&parent_variables_ref) {
        return Ok(vec![cycle_detected_node(parent_variables_ref)]);
    }

    let (parent_variables_ref, offset, mut slot) =
        if parent_variables_ref & VIRTUAL_VAR_REF_BIT != 0 {
            match virtual_store.get(session_id, stop_generation, parent_variables_ref) {
                Some(VirtualVariableEntry::StaticGroup { children }) => return Ok(children),
                Some(VirtualVariableEntry::RawView { underlying_ref }) => {
                    return expand_variable_children(
                        session_id,
                        stop_generation,
                        underlying_ref,
                        &[],
                        tracker,
                        inspector,
                    );
                }
                Some(VirtualVariableEntry::Page { root, offset, slot }) => (root, offset, slot),
                None => return Ok(Vec::new()),
            }
        } else {
            (parent_variables_ref, 0, 0)
        };

    let array_size = super::lock(&virtual_store.inner)
        .array_lengths
        .get(&(session_id, stop_generation, parent_variables_ref))
        .copied();
    let raw_variables = if let Some(size) = array_size {
        indexed_page(
            inspector,
            parent_variables_ref,
            offset,
            size.saturating_sub(offset).min(MAX_LIST_PREVIEW_ITEMS),
        )?
    } else {
        virtual_store.fetch_raw_cached(
            session_id,
            stop_generation,
            parent_variables_ref,
            inspector,
        )?
    };

    let supports_set = inspector.supports_set_variable();
    let scope_key = format!("expand:{parent_variables_ref}");

    let finish_page = |mut nodes: Vec<DebugVariableNode>, total: usize, slot: usize| {
        if inspector.current_stop_generation() != stop_generation {
            return Err(stale_error(session_id, stop_generation));
        }
        let next = offset + nodes.len();
        if next < total {
            if nodes.is_empty() {
                return Ok(vec![expansion_error_node(
                    parent_variables_ref,
                    "Unable to load collection page".into(),
                )]);
            }
            nodes.push(DebugVariableNode {
                id: format!("more:{parent_variables_ref}:{next}:{total}"),
                name: format!("… ({} more items)", total - next),
                value: String::new(),
                type_name: String::new(),
                evaluate_name: None,
                variables_reference: virtual_store.insert(
                    session_id,
                    stop_generation,
                    VirtualVariableEntry::Page {
                        root: parent_variables_ref,
                        offset: next,
                        slot,
                    },
                ),
                has_children: true,
                changed: false,
                error_message: None,
                can_set_value: false,
            });
        }
        if offset == 0 && array_size.is_none() {
            nodes.push(make_raw_view_node(
                session_id,
                stop_generation,
                parent_variables_ref,
                virtual_store,
            ));
        }
        Ok(nodes)
    };

    // Lists use insertion order, stacks reverse their used slots and queues wrap at capacity.
    if let (Some(array), Some(size)) = (
        raw_variables
            .iter()
            .find(|r| matches!(r.name.as_str(), "_items" | "_array") && r.variables_reference != 0),
        parse_usize_field(&raw_variables, &["_size"]),
    ) {
        let count = size.saturating_sub(offset).min(MAX_LIST_PREVIEW_ITEMS);
        let reference = array.variables_reference;
        if let Some(expression) = array.evaluate_name.as_deref() {
            virtual_store.alias_list_elements(session_id, stop_generation, expression);
        }
        let elements = if array.name == "_items" {
            indexed_page(inspector, reference, offset, count)?
        } else if let Some(head) = parse_usize_field(&raw_variables, &["_head"]) {
            let capacity = array
                .indexed_variables
                .map(|n| n as usize)
                .filter(|n| *n > 0)
                .or_else(|| array_length(&array.value));
            let start = head.saturating_add(offset);
            let start = capacity.filter(|n| *n > 0).map_or(start, |n| start % n);
            let mut rows = indexed_page(inspector, reference, start, count)?;
            if rows.len() < count {
                rows.extend(indexed_page(inspector, reference, 0, count - rows.len())?);
            }
            rows
        } else {
            let mut rows = indexed_page(
                inspector,
                reference,
                size.saturating_sub(offset + count),
                count,
            )?;
            rows.reverse();
            rows
        };
        let mut nodes = Vec::with_capacity(elements.len() + 2);
        for (index, raw) in elements.into_iter().enumerate() {
            let index = offset + index;
            let label = format!("[{index}]");
            let changed = tracker.record_value(session_id, stop_generation, &scope_key, &label, &raw.value);
            let mut node = debug_node_from_raw(
                parent_variables_ref,
                index,
                raw,
                supports_set && array.name == "_items",
                changed,
                Some(label),
            );
            if index < MAX_ELEMENT_SUMMARY_ENRICH {
                enrich_node_summary(
                    session_id,
                    stop_generation,
                    &mut node,
                    virtual_store,
                    inspector,
                );
            }
            nodes.push(node);
        }
        return finish_page(nodes, size, 0);
    }

    if let (Some(entries), Some(count)) = (
        raw_variables
            .iter()
            .find(|r| r.name == "_entries" && r.variables_reference != 0),
        parse_usize_field(&raw_variables, &["_count"]),
    ) {
        let free_count = parse_usize_field(&raw_variables, &["_freeCount"]).unwrap_or(0);
        let live = count.saturating_sub(free_count);
        let mut nodes = Vec::new();
        let mut emitted = offset;
        let end = live.min(offset + MAX_DICT_PREVIEW_ITEMS);
        while emitted < end && slot < count {
            let batch = indexed_page(
                inspector,
                entries.variables_reference,
                slot,
                (count - slot).min(MAX_DICT_PREVIEW_ITEMS),
            )?;
            if batch.is_empty() {
                break;
            }
            for entry_raw in batch {
                if emitted == end {
                    break;
                }
                slot += 1;
                if entry_raw.variables_reference == 0 {
                    continue;
                }
                let fields = virtual_store.fetch_raw_cached(
                    session_id,
                    stop_generation,
                    entry_raw.variables_reference,
                    inspector,
                )?;
                if free_count > 0
                    && fields.iter().any(|f| {
                        f.name.eq_ignore_ascii_case("next")
                            && f.value.trim().parse::<i64>().is_ok_and(|v| v < -1)
                    })
                {
                    continue;
                }
                let key_field = fields
                    .iter()
                    .find(|f| f.name.eq_ignore_ascii_case("key"))
                    .cloned();
                let value_field = fields
                    .iter()
                    .find(|f| f.name.eq_ignore_ascii_case("value"))
                    .cloned();

                if let (Some(key_raw), Some(val_raw)) = (key_field, value_field.clone()) {
                    let mut key_node = debug_node_from_raw(
                        parent_variables_ref,
                        emitted * 2,
                        key_raw,
                        false,
                        false,
                        Some("Key".to_string()),
                    );
                    let mut val_node = debug_node_from_raw(
                        parent_variables_ref,
                        emitted * 2 + 1,
                        val_raw,
                        false,
                        false,
                        Some("Value".to_string()),
                    );
                    if emitted < MAX_ELEMENT_SUMMARY_ENRICH {
                        enrich_node_summary(
                            session_id,
                            stop_generation,
                            &mut key_node,
                            virtual_store,
                            inspector,
                        );
                        enrich_node_summary(
                            session_id,
                            stop_generation,
                            &mut val_node,
                            virtual_store,
                            inspector,
                        );
                    }
                    let summary = format!(
                        "[{}, {}]",
                        truncate_preview(&key_node.value, 28),
                        truncate_preview(&val_node.value, 40)
                    );
                    let group_ref = virtual_store.insert(
                        session_id,
                        stop_generation,
                        VirtualVariableEntry::StaticGroup {
                            children: vec![key_node, val_node],
                        },
                    );
                    let label = format!("[{emitted}]");
                    let changed = tracker.record_value(session_id, stop_generation, &scope_key, &label, &summary);
                    nodes.push(DebugVariableNode {
                        id: format!("dict:{parent_variables_ref}:{emitted}"),
                        name: label,
                        value: summary,
                        type_name: entry_raw.type_name.unwrap_or_default(),
                        evaluate_name: None,
                        variables_reference: group_ref,
                        has_children: true,
                        changed,
                        error_message: None,
                        can_set_value: false,
                    });
                    emitted += 1;
                } else if let Some(val_raw) = value_field {
                    let label = format!("[{emitted}]");
                    let changed =
                        tracker.record_value(session_id, stop_generation, &scope_key, &label, &val_raw.value);
                    let mut node = debug_node_from_raw(
                        parent_variables_ref,
                        emitted,
                        val_raw,
                        false,
                        changed,
                        Some(label),
                    );
                    if emitted < MAX_ELEMENT_SUMMARY_ENRICH {
                        enrich_node_summary(
                            session_id,
                            stop_generation,
                            &mut node,
                            virtual_store,
                            inspector,
                        );
                    }
                    nodes.push(node);
                    emitted += 1;
                }
            }
        }
        return finish_page(nodes, live, slot);
    }

    // Case F: Arrays (preserve numeric index order)
    if array_size.is_some() || is_array_element_list(&raw_variables) {
        let mut nodes = Vec::with_capacity(raw_variables.len());
        for (index, raw) in raw_variables.into_iter().enumerate() {
            let index = offset + index;
            let changed = tracker.record_value(session_id, stop_generation, &scope_key, &raw.name, &raw.value);
            let mut node = debug_node_from_raw(
                parent_variables_ref,
                index,
                raw,
                supports_set,
                changed,
                None,
            );
            if index < MAX_ELEMENT_SUMMARY_ENRICH {
                enrich_node_summary(
                    session_id,
                    stop_generation,
                    &mut node,
                    virtual_store,
                    inspector,
                );
            }
            nodes.push(node);
        }
        return match array_size {
            Some(size) => finish_page(nodes, size, 0),
            None => Ok(nodes),
        };
    }

    // Case E: Regular C# object / record / struct
    let mut public_members = Vec::new();
    let mut non_public_members = Vec::new();
    let mut static_members = Vec::new();
    for (index, raw) in raw_variables.into_iter().enumerate() {
        if is_target_parameter_count_error(&raw) {
            continue;
        }
        if raw.name == "Static members" {
            let changed = tracker.record_value(session_id, stop_generation, &scope_key, &raw.name, &raw.value);
            static_members.push(debug_node_from_raw(
                parent_variables_ref,
                index,
                raw,
                false,
                changed,
                None,
            ));
        } else if is_non_public_or_explicit_interface(&raw) {
            let changed = tracker.record_value(session_id, stop_generation, &scope_key, &raw.name, &raw.value);
            non_public_members.push(debug_node_from_raw(
                parent_variables_ref,
                index,
                raw,
                false,
                changed,
                None,
            ));
        } else {
            let changed = tracker.record_value(session_id, stop_generation, &scope_key, &raw.name, &raw.value);
            public_members.push(debug_node_from_raw(
                parent_variables_ref,
                index,
                raw,
                supports_set,
                changed,
                None,
            ));
        }
    }
    public_members.sort_by(|a, b| {
        a.name
            .to_ascii_lowercase()
            .cmp(&b.name.to_ascii_lowercase())
    });
    non_public_members.sort_by(|a, b| {
        a.name
            .to_ascii_lowercase()
            .cmp(&b.name.to_ascii_lowercase())
    });

    for node in public_members.iter_mut().take(MAX_OBJECT_CHILD_ENRICH) {
        enrich_node_summary(session_id, stop_generation, node, virtual_store, inspector);
    }

    let mut result = public_members;
    if !non_public_members.is_empty() {
        let group_ref = virtual_store.insert(
            session_id,
            stop_generation,
            VirtualVariableEntry::StaticGroup {
                children: non_public_members,
            },
        );
        result.push(DebugVariableNode {
            id: format!("nonpublic:{parent_variables_ref}"),
            name: "Non-Public members".to_string(),
            value: String::new(),
            type_name: String::new(),
            evaluate_name: None,
            variables_reference: group_ref,
            has_children: true,
            changed: false,
            error_message: None,
            can_set_value: false,
        });
    }
    result.extend(static_members);
    Ok(result)
}
