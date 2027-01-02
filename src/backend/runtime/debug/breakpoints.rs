//! Source/function breakpoints, conditions, hit counts, transient run-to-cursor
//! stops, and exception settings (#118–#121, #821, #822).

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use crate::debug::dap::{
    DapBreakpoint, DapCapabilities, DapExceptionBreakpoints, DapExceptionFilterOption,
    DapFunctionBreakpoint, DapSourceBreakpoint,
};
use crate::debug::hot_reload::LineUpdateSource;
use crate::debug::model::{
    BreakpointBinding, BreakpointKind, BreakpointRecord, BreakpointUpdateEvent,
    BreakpointVerificationState, ExceptionBreakMode, ExceptionCapabilities, ExceptionRule,
    FunctionBreakpointSpec, HitCountOperator, SourceBreakpointSpec,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BreakpointToggleResult {
    Added(BreakpointRecord),
    Removed(BreakpointRecord),
}

impl BreakpointToggleResult {
    pub fn is_added(&self) -> bool {
        matches!(self, Self::Added(_))
    }

    pub fn into_record(self) -> BreakpointRecord {
        match self {
            Self::Added(record) | Self::Removed(record) => record,
        }
    }
}

pub const BREAKPOINTS_FILE_NAME: &str = "debug-breakpoints.json";
pub const EXCEPTION_SETTINGS_FILE_NAME: &str = "debug-exception-settings.json";
pub const CLR_EXCEPTION_CATEGORY: &str = "Common Language Runtime Exceptions";

static PERSIST_TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

pub const DEFAULT_EXCEPTION_TYPES: [&str; 16] = [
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

// ---------------------------------------------------------------------------
// Paths & hit-count helpers
// ---------------------------------------------------------------------------

/// Canonicalizes an existing path, or canonicalizes its nearest existing
/// ancestor and normalizes the remainder lexically.
pub fn canonicalize_or_normalize(path: &str) -> String {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let path = Path::new(trimmed);
    if let Ok(canonical) = path.canonicalize() {
        return canonical.to_string_lossy().into_owned();
    }
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    let cleaned = lexical_normalize(absolute);
    let mut ancestor = cleaned.as_path();
    let mut tail: Vec<std::ffi::OsString> = Vec::new();
    loop {
        if let Ok(canonical) = ancestor.canonicalize() {
            let mut resolved = canonical;
            for component in tail.iter().rev() {
                resolved.push(component);
            }
            return lexical_normalize(resolved).to_string_lossy().into_owned();
        }
        let Some(name) = ancestor.file_name() else {
            break;
        };
        tail.push(name.to_os_string());
        let Some(parent) = ancestor.parent() else {
            break;
        };
        ancestor = parent;
    }
    cleaned.to_string_lossy().into_owned()
}

fn lexical_normalize(path: PathBuf) -> PathBuf {
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::Prefix(prefix) => normalized.push(prefix.as_os_str()),
            Component::RootDir => normalized.push(component.as_os_str()),
            Component::CurDir => {}
            Component::ParentDir => {
                if !normalized.pop() {
                    normalized.push(component.as_os_str());
                }
            }
            Component::Normal(part) => normalized.push(part),
        }
    }
    normalized
}

pub fn format_hit_condition(operator: HitCountOperator, value: u32) -> String {
    match operator {
        HitCountOperator::Equal => format!("=={value}"),
        HitCountOperator::GreaterOrEqual => format!(">={value}"),
        HitCountOperator::MultipleOf => format!("%{value}"),
    }
}

/// Returns whether `count` (1-based visit count) matches the requested hit
/// count policy. Used for client-side emulation when an adapter does not
/// advertise `supportsHitConditionalBreakpoints`.
pub fn hit_count_matches(operator: HitCountOperator, value: u32, count: u32) -> bool {
    if value == 0 || count == 0 {
        return false;
    }
    match operator {
        HitCountOperator::Equal => count == value,
        HitCountOperator::GreaterOrEqual => count >= value,
        HitCountOperator::MultipleOf => count % value == 0,
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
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
    if write_result.is_err() {
        let _ = fs::remove_file(&tmp);
        return Err("Could not write debugger preferences.".to_string());
    }
    if let Err(error) = fs::rename(&tmp, dir.join(file_name)) {
        let _ = fs::remove_file(&tmp);
        return Err(error.to_string());
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// Breakpoint store
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourcePayloadEntry {
    pub request: DapSourceBreakpoint,
    pub record_id: Option<String>,
    pub is_transient: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SourceBreakpointPayload {
    pub canonical_path: String,
    pub entries: Vec<SourcePayloadEntry>,
    pub transient_coincides_with_user_breakpoint: bool,
    pub transient_line: Option<u32>,
}

impl SourceBreakpointPayload {
    pub fn requests(&self) -> Vec<DapSourceBreakpoint> {
        self.entries
            .iter()
            .map(|entry| entry.request.clone())
            .collect()
    }

    pub fn lines(&self) -> Vec<u32> {
        self.entries
            .iter()
            .map(|entry| entry.request.line)
            .collect()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransientStopRequest {
    pub session_id: u64,
    pub canonical_path: String,
    pub line: u32,
}

#[derive(Debug, Clone)]
pub struct BreakpointStore {
    storage_dir: PathBuf,
    records: BTreeMap<String, BreakpointRecord>,
    next_id: u64,
    bindings: BTreeMap<(u64, String), BreakpointBinding>,
    ended_sessions: HashSet<u64>,
    transient: HashMap<u64, TransientStopRequest>,
    adapter_ids: HashMap<(u64, i64), String>,
    client_hit_counts: HashMap<(u64, String), u32>,
}

impl BreakpointStore {
    pub fn new(storage_dir: impl AsRef<Path>) -> Self {
        let storage_dir = storage_dir.as_ref().to_path_buf();
        let mut store = Self {
            storage_dir: storage_dir.clone(),
            records: BTreeMap::new(),
            next_id: 1,
            bindings: BTreeMap::new(),
            ended_sessions: HashSet::new(),
            transient: HashMap::new(),
            adapter_ids: HashMap::new(),
            client_hit_counts: HashMap::new(),
        };
        if let Ok(text) = fs::read_to_string(breakpoint_file(&storage_dir))
            && let Ok(root) = serde_json::from_str::<Value>(&text)
        {
            let mut max_suffix = 0u64;
            if let Some(items) = root.get("breakpoints").and_then(Value::as_array) {
                for item in items {
                    if let Some(record) = record_from_json(item) {
                        if let Some(suffix) = record_id_suffix(&record.id) {
                            max_suffix = max_suffix.max(suffix);
                        }
                        store.records.insert(record.id.clone(), record);
                    }
                }
            }
            let stored_next = root.get("next_id").and_then(Value::as_u64).unwrap_or(1);
            store.next_id = stored_next.max(max_suffix + 1).max(1);
        }
        store
    }

    fn persist(&self) {
        let records: Vec<Value> = self.records.values().map(record_to_json).collect();
        let value = json!({
            "version": 1,
            "next_id": self.next_id,
            "breakpoints": records,
        });
        let _ = persist_json_atomic(&self.storage_dir, BREAKPOINTS_FILE_NAME, &value);
    }

    fn allocate_id(&mut self) -> String {
        let id = format!("bp-{}", self.next_id);
        self.next_id += 1;
        id
    }

    fn sorted_records(&self) -> Vec<BreakpointRecord> {
        let mut sources: Vec<BreakpointRecord> = self
            .records
            .values()
            .filter(|record| record.kind == BreakpointKind::Source)
            .cloned()
            .collect();
        sources.sort_by(|a, b| {
            a.canonical_path
                .cmp(&b.canonical_path)
                .then(a.requested_line.cmp(&b.requested_line))
                .then_with(|| compare_ids(&a.id, &b.id))
        });
        let mut functions: Vec<BreakpointRecord> = self
            .records
            .values()
            .filter(|record| record.kind == BreakpointKind::Function)
            .cloned()
            .collect();
        functions.sort_by(|a, b| compare_ids(&a.id, &b.id));
        sources.extend(functions);
        sources
    }

    pub fn breakpoints(&self) -> Vec<BreakpointRecord> {
        self.sorted_records()
    }

    pub fn list_breakpoints(&self) -> Vec<BreakpointRecord> {
        self.sorted_records()
    }

    pub fn get_breakpoint(&self, id: &str) -> Option<BreakpointRecord> {
        self.records.get(id).cloned()
    }

    /// Bindings of every live session, ordered by session then breakpoint id.
    pub fn bindings(&self) -> Vec<BreakpointBinding> {
        self.bindings.values().cloned().collect()
    }

    pub fn binding(&self, session_id: u64, id: &str) -> Option<&BreakpointBinding> {
        self.bindings.get(&(session_id, id.to_string()))
    }

    /// Whether the definition is invalid or this session's adapter rejected it.
    pub fn is_rejected(&self, session_id: u64, record: &BreakpointRecord) -> bool {
        record.validation_error.is_some()
            || self
                .binding(session_id, &record.id)
                .is_some_and(|binding| binding.state == BreakpointVerificationState::Rejected)
    }

    /// Why this session (or local validation) rejected the first such breakpoint.
    pub fn rejection_message<'a>(
        &self,
        session_id: u64,
        records: impl IntoIterator<Item = &'a BreakpointRecord>,
    ) -> Option<String> {
        records.into_iter().find_map(|record| {
            record.validation_error.clone().or_else(|| {
                self.binding(session_id, &record.id)
                    .filter(|binding| binding.state == BreakpointVerificationState::Rejected)
                    .and_then(|binding| binding.message.clone())
            })
        })
    }

    pub fn update_event(
        &self,
        workspace_path: &str,
        session_id: Option<u64>,
        warning_message: Option<String>,
    ) -> BreakpointUpdateEvent {
        BreakpointUpdateEvent {
            workspace_path: workspace_path.to_string(),
            session_id,
            breakpoints: self.breakpoints(),
            bindings: self.bindings(),
            warning_message,
        }
    }

    /// Drops everything a finished session bound and ignores later updates from
    /// it. Returns whether any binding was visible.
    pub fn end_session(&mut self, session_id: u64) -> bool {
        self.ended_sessions.insert(session_id);
        self.transient.remove(&session_id);
        self.adapter_ids
            .retain(|(session, _), _| *session != session_id);
        self.client_hit_counts
            .retain(|(session, _), _| *session != session_id);
        let before = self.bindings.len();
        self.bindings
            .retain(|(session, _), _| *session != session_id);
        before != self.bindings.len()
    }

    fn forget_runtime_state(&mut self, id: &str) {
        self.adapter_ids.retain(|_, record_id| record_id != id);
        self.client_hit_counts
            .retain(|(_, record_id), _| record_id != id);
        self.bindings.retain(|(_, record_id), _| record_id != id);
    }

    /// Returns every session's binding of `id` to unconfirmed after an edit.
    fn reset_bindings(&mut self, id: &str, enabled: bool) {
        for binding in self
            .bindings
            .values_mut()
            .filter(|binding| binding.breakpoint_id == id)
        {
            binding.state = if enabled {
                BreakpointVerificationState::Pending
            } else {
                BreakpointVerificationState::Disabled
            };
            binding.message = None;
        }
    }

    pub fn source_paths(&self) -> Vec<String> {
        let mut paths: Vec<String> = self
            .records
            .values()
            .filter(|record| record.kind == BreakpointKind::Source)
            .filter_map(|record| record.canonical_path.clone())
            .filter(|path| !path.is_empty())
            .collect();
        paths.sort();
        paths.dedup();
        paths
    }

    pub fn source_breakpoints_for_path(&self, path: &str) -> Vec<BreakpointRecord> {
        let canonical = canonicalize_or_normalize(path);
        let mut records: Vec<BreakpointRecord> = self
            .records
            .values()
            .filter(|record| {
                record.kind == BreakpointKind::Source
                    && record.canonical_path.as_deref() == Some(canonical.as_str())
            })
            .cloned()
            .collect();
        records.sort_by(|a, b| {
            a.requested_line
                .cmp(&b.requested_line)
                .then_with(|| compare_ids(&a.id, &b.id))
        });
        records
    }

    /// Shifts stored source breakpoint lines in the edited files after a Hot
    /// Reload apply and returns the canonical paths that changed.
    /// `keep` holds breakpoints already numbered for the new text.
    pub(crate) fn shift_source_breakpoints(
        &mut self,
        updates: &[LineUpdateSource],
        keep: &HashSet<String>,
    ) -> Vec<String> {
        if updates.is_empty() {
            return Vec::new();
        }
        let mut by_path: HashMap<String, Vec<&LineUpdateSource>> = HashMap::new();
        for update in updates {
            let path = canonicalize_or_normalize(&update.path);
            if !path.is_empty() {
                by_path.entry(path).or_default().push(update);
            }
        }
        if by_path.is_empty() {
            return Vec::new();
        }
        let mut changed_ids = Vec::new();
        let mut changed_paths = std::collections::BTreeSet::new();
        for record in self.records.values_mut() {
            if record.kind != BreakpointKind::Source || keep.contains(&record.id) {
                continue;
            }
            let Some(path) = record.canonical_path.as_deref() else {
                continue;
            };
            let Some(sources) = by_path.get(path) else {
                continue;
            };
            let Some(line) = record.requested_line else {
                continue;
            };
            let Some(new_line) = sources.iter().find_map(|source| source.shift_line(line)) else {
                continue;
            };
            if new_line != line {
                record.requested_line = Some(new_line);
                changed_ids.push(record.id.clone());
                changed_paths.insert(path.to_string());
            }
        }
        for id in changed_ids {
            self.forget_runtime_state(&id);
        }
        if !changed_paths.is_empty() {
            self.persist();
        }
        changed_paths.into_iter().collect()
    }

    pub fn function_breakpoints(&self) -> Vec<BreakpointRecord> {
        let mut records: Vec<BreakpointRecord> = self
            .records
            .values()
            .filter(|record| record.kind == BreakpointKind::Function)
            .cloned()
            .collect();
        records.sort_by(|a, b| compare_ids(&a.id, &b.id));
        records
    }

    /// Removes the breakpoint requested on `line`, else the one the active
    /// session relocated to `line`; adds one when neither exists.
    pub fn toggle_source_breakpoint(
        &mut self,
        path: &str,
        line: u32,
        active_session_id: Option<u64>,
    ) -> BreakpointToggleResult {
        let canonical = canonicalize_or_normalize(path);
        let in_file = || {
            self.records.values().filter(|record| {
                record.kind == BreakpointKind::Source
                    && record.canonical_path.as_deref() == Some(canonical.as_str())
            })
        };
        let existing = in_file()
            .find(|record| record.requested_line == Some(line))
            .or_else(|| {
                let session_id = active_session_id?;
                in_file().find(|record| {
                    self.binding(session_id, &record.id)
                        .is_some_and(|binding| binding.bound_line == Some(line))
                })
            })
            .map(|record| record.id.clone());
        if let Some(id) = existing {
            let removed = self.records.remove(&id).expect("existing breakpoint");
            self.forget_runtime_state(&id);
            self.persist();
            return BreakpointToggleResult::Removed(removed);
        }
        let record = self.upsert_source_breakpoint(SourceBreakpointSpec {
            id: None,
            canonical_path: canonical,
            requested_line: line,
            enabled: true,
            condition: None,
            hit_count_operator: None,
            hit_count_value: None,
        });
        BreakpointToggleResult::Added(record)
    }

    pub fn upsert_source_breakpoint(&mut self, spec: SourceBreakpointSpec) -> BreakpointRecord {
        let canonical = canonicalize_or_normalize(&spec.canonical_path);
        let condition = spec
            .condition
            .as_deref()
            .map(str::trim)
            .filter(|condition| !condition.is_empty())
            .map(str::to_string);
        let existing_id = spec
            .id
            .as_deref()
            .filter(|id| self.records.contains_key(*id))
            .map(str::to_string)
            .or_else(|| {
                self.records
                    .values()
                    .find(|record| {
                        record.kind == BreakpointKind::Source
                            && record.canonical_path.as_deref() == Some(canonical.as_str())
                            && record.requested_line == Some(spec.requested_line)
                    })
                    .map(|record| record.id.clone())
            });
        let id = match spec.id.as_deref() {
            Some(id) if !id.trim().is_empty() => id.to_string(),
            _ => existing_id.clone().unwrap_or_else(|| self.allocate_id()),
        };
        let moved = self.records.get(&id).is_some_and(|previous| {
            previous.requested_line != Some(spec.requested_line)
                || previous.canonical_path.as_deref() != Some(canonical.as_str())
        });
        let mut record = BreakpointRecord {
            id: id.clone(),
            kind: BreakpointKind::Source,
            canonical_path: (!canonical.is_empty()).then_some(canonical),
            requested_line: Some(spec.requested_line),
            function_name: None,
            enabled: spec.enabled,
            condition,
            hit_count_operator: spec.hit_count_operator,
            hit_count_value: spec.hit_count_value,
            validation_error: None,
        };
        validate_source_record(&mut record);
        self.client_hit_counts
            .retain(|(_, record_id), _| record_id != &id);
        if moved {
            self.forget_runtime_state(&id);
        } else {
            self.reset_bindings(&id, record.enabled);
        }
        self.records.insert(id, record.clone());
        self.persist();
        record
    }

    pub fn upsert_function_breakpoint(&mut self, spec: FunctionBreakpointSpec) -> BreakpointRecord {
        let name = spec.function_name.trim().to_string();
        let condition = spec
            .condition
            .as_deref()
            .map(str::trim)
            .filter(|condition| !condition.is_empty())
            .map(str::to_string);
        let existing_id = spec
            .id
            .as_deref()
            .filter(|id| self.records.contains_key(*id))
            .map(str::to_string)
            .or_else(|| {
                self.records
                    .values()
                    .find(|record| {
                        record.kind == BreakpointKind::Function
                            && record.function_name.as_deref() == Some(name.as_str())
                    })
                    .map(|record| record.id.clone())
            });
        if name.is_empty() {
            let id = spec
                .id
                .filter(|id| !id.trim().is_empty())
                .unwrap_or_else(|| self.allocate_id());
            return BreakpointRecord {
                id,
                kind: BreakpointKind::Function,
                canonical_path: None,
                requested_line: None,
                function_name: Some(name),
                enabled: spec.enabled,
                condition,
                hit_count_operator: None,
                hit_count_value: None,
                validation_error: Some("Function breakpoint name cannot be empty.".to_string()),
            };
        }
        let id = match spec.id.as_deref() {
            Some(id) if !id.trim().is_empty() => id.to_string(),
            _ => existing_id.unwrap_or_else(|| self.allocate_id()),
        };
        let duplicate = self.records.values().any(|record| {
            record.id != id
                && record.kind == BreakpointKind::Function
                && record.function_name.as_deref() == Some(name.as_str())
        });
        if duplicate {
            return BreakpointRecord {
                id,
                kind: BreakpointKind::Function,
                canonical_path: None,
                requested_line: None,
                validation_error: Some(format!(
                    "A function breakpoint for {name} already exists."
                )),
                function_name: Some(name),
                enabled: spec.enabled,
                condition,
                hit_count_operator: None,
                hit_count_value: None,
            };
        }
        let renamed = self
            .records
            .get(&id)
            .is_some_and(|previous| previous.function_name.as_deref() != Some(name.as_str()));
        let record = BreakpointRecord {
            id: id.clone(),
            kind: BreakpointKind::Function,
            canonical_path: None,
            requested_line: None,
            function_name: Some(name),
            enabled: spec.enabled,
            condition,
            hit_count_operator: None,
            hit_count_value: None,
            validation_error: None,
        };
        if renamed {
            self.forget_runtime_state(&id);
        } else {
            self.reset_bindings(&id, record.enabled);
        }
        self.records.insert(id, record.clone());
        self.persist();
        record
    }

    pub fn set_breakpoint_enabled(&mut self, id: &str, enabled: bool) -> Option<BreakpointRecord> {
        let record = self.records.get_mut(id)?;
        record.enabled = enabled;
        if record.kind == BreakpointKind::Source {
            validate_source_record(record);
        }
        let updated = record.clone();
        self.client_hit_counts
            .retain(|(_, record_id), _| record_id != id);
        self.reset_bindings(id, enabled);
        self.persist();
        Some(updated)
    }

    pub fn set_all_enabled(&mut self, enabled: bool) -> Vec<BreakpointRecord> {
        let ids: Vec<String> = self.records.keys().cloned().collect();
        for id in &ids {
            if let Some(record) = self.records.get_mut(id) {
                record.enabled = enabled;
                if record.kind == BreakpointKind::Source {
                    validate_source_record(record);
                }
            }
            self.reset_bindings(id, enabled);
        }
        self.client_hit_counts.clear();
        self.persist();
        self.sorted_records()
    }

    pub fn delete_breakpoint(&mut self, id: &str) -> bool {
        let removed = self.records.remove(id).is_some();
        if removed {
            self.forget_runtime_state(id);
            self.persist();
        }
        removed
    }

    pub fn delete_all_breakpoints(&mut self) -> usize {
        let count = self.records.len();
        self.records.clear();
        self.bindings.clear();
        self.adapter_ids.clear();
        self.client_hit_counts.clear();
        if count > 0 {
            self.persist();
        }
        count
    }

    pub fn search_breakpoints(&self, query: &str) -> Vec<BreakpointRecord> {
        let needle = query.trim().to_lowercase();
        self.sorted_records()
            .into_iter()
            .filter(|record| {
                if needle.is_empty() {
                    return true;
                }
                let mut haystacks = Vec::new();
                if let Some(path) = &record.canonical_path {
                    haystacks.push(path.to_lowercase());
                }
                if let Some(line) = record.requested_line {
                    haystacks.push(line.to_string());
                }
                haystacks.extend(
                    self.bindings
                        .values()
                        .filter(|binding| binding.breakpoint_id == record.id)
                        .filter_map(|binding| binding.bound_line)
                        .map(|line| line.to_string()),
                );
                if let Some(name) = &record.function_name {
                    haystacks.push(name.to_lowercase());
                }
                if let Some(condition) = &record.condition {
                    haystacks.push(condition.to_lowercase());
                }
                if let Some(hit_count) = record.hit_count_value {
                    haystacks.push(format!("hit:{hit_count}"));
                }
                haystacks.iter().any(|haystack| haystack.contains(&needle))
            })
            .collect()
    }

    pub fn build_source_payload(&self, path: &str) -> SourceBreakpointPayload {
        self.build_source_payload_inner(path, None)
    }

    pub fn build_source_payload_for_session(
        &self,
        session_id: u64,
        path: &str,
    ) -> SourceBreakpointPayload {
        self.build_source_payload_inner(path, Some(session_id))
    }

    fn build_source_payload_inner(
        &self,
        path: &str,
        session_id: Option<u64>,
    ) -> SourceBreakpointPayload {
        let canonical = canonicalize_or_normalize(path);
        let mut entries: Vec<SourcePayloadEntry> = self
            .source_breakpoints_for_path(&canonical)
            .into_iter()
            .filter(|record| {
                record.enabled
                    && record.validation_error.is_none()
                    && !session_id.is_some_and(|session| self.is_rejected(session, record))
                    && !session_id.is_some_and(|session_id| {
                        record.hit_count_operator == Some(HitCountOperator::Equal)
                            && record.hit_count_value.is_some_and(|target| {
                                self.client_hit_counts
                                    .get(&(session_id, record.id.clone()))
                                    .is_some_and(|count| *count >= target)
                            })
                    })
            })
            .filter_map(|record| {
                let line = record.requested_line?;
                let hit_condition = match (record.hit_count_operator, record.hit_count_value) {
                    (Some(operator), Some(value)) if value > 0 => {
                        Some(format_hit_condition(operator, value))
                    }
                    _ => None,
                };
                Some(SourcePayloadEntry {
                    request: DapSourceBreakpoint {
                        line,
                        column: None,
                        condition: record.condition.clone(),
                        hit_condition,
                        log_message: None,
                    },
                    record_id: Some(record.id),
                    is_transient: false,
                })
            })
            .collect();
        entries.sort_by(|a, b| a.request.line.cmp(&b.request.line));

        let mut payload = SourceBreakpointPayload {
            canonical_path: canonical.clone(),
            entries,
            transient_coincides_with_user_breakpoint: false,
            transient_line: None,
        };
        if let Some(transient) = session_id.and_then(|session| self.transient.get(&session))
            && transient.canonical_path == canonical
        {
            payload.transient_line = Some(transient.line);
            let coincides = payload
                .entries
                .iter()
                .any(|entry| entry.request.line == transient.line);
            payload.transient_coincides_with_user_breakpoint = coincides;
            if !coincides {
                let position = payload
                    .entries
                    .iter()
                    .position(|entry| entry.request.line > transient.line)
                    .unwrap_or(payload.entries.len());
                payload.entries.insert(
                    position,
                    SourcePayloadEntry {
                        request: DapSourceBreakpoint {
                            line: transient.line,
                            column: None,
                            condition: None,
                            hit_condition: None,
                            log_message: None,
                        },
                        record_id: None,
                        is_transient: true,
                    },
                );
            }
        }
        payload
    }

    fn sendable_functions(&self, session_id: u64) -> Vec<BreakpointRecord> {
        self.function_breakpoints()
            .into_iter()
            .filter(|record| record.enabled && !self.is_rejected(session_id, record))
            .collect()
    }

    pub fn dap_function_payload(&self, session_id: u64) -> Vec<(String, DapFunctionBreakpoint)> {
        self.sendable_functions(session_id)
            .into_iter()
            .filter_map(|record| {
                let name = record.function_name?;
                Some((
                    record.id,
                    DapFunctionBreakpoint {
                        name,
                        condition: record.condition,
                        hit_condition: None,
                    },
                ))
            })
            .collect()
    }

    pub fn set_transient_stop(
        &mut self,
        session_id: u64,
        path: &str,
        line: u32,
    ) -> TransientStopRequest {
        let request = TransientStopRequest {
            session_id,
            canonical_path: canonicalize_or_normalize(path),
            line,
        };
        self.transient.insert(session_id, request.clone());
        request
    }

    pub fn clear_transient_stop(&mut self, session_id: u64) -> Option<TransientStopRequest> {
        self.transient.remove(&session_id)
    }

    pub fn clear_all_transient_stops(&mut self) {
        self.transient.clear();
    }

    pub fn transient_stop_for_session(&self, session_id: u64) -> Option<TransientStopRequest> {
        self.transient.get(&session_id).cloned()
    }

    pub fn breakpoint_for_adapter_id(
        &self,
        session_id: u64,
        adapter_id: i64,
    ) -> Option<BreakpointRecord> {
        self.adapter_ids
            .get(&(session_id, adapter_id))
            .and_then(|id| self.records.get(id))
            .cloned()
    }

    /// Gives a hit function breakpoint the location of the frame it stopped
    /// in, because netcoredbg reports neither a line nor a source for it (#854).
    /// Returns whether a binding changed.
    pub fn record_function_stop_location(
        &mut self,
        session_id: u64,
        hit_adapter_ids: &[i64],
        frame_name: &str,
        path: &str,
        line: u32,
    ) -> bool {
        let mut hit: Vec<String> = hit_adapter_ids
            .iter()
            .filter_map(|id| self.adapter_ids.get(&(session_id, *id)))
            .filter(|id| {
                self.records
                    .get(*id)
                    .is_some_and(|record| record.kind == BreakpointKind::Function)
            })
            .cloned()
            .collect();
        // Without adapter ids, match by name unless a source breakpoint on this
        // line explains the stop.
        if hit.is_empty()
            && !self.source_breakpoints_for_path(path).iter().any(|record| {
                record.enabled
                    && (record.requested_line == Some(line)
                        || self
                            .binding(session_id, &record.id)
                            .is_some_and(|binding| binding.bound_line == Some(line)))
            })
        {
            hit = self
                .records
                .values()
                .filter(|record| record.kind == BreakpointKind::Function && record.enabled)
                .filter(|record| {
                    record
                        .function_name
                        .as_deref()
                        .is_some_and(|name| frame_is_function(frame_name, name))
                })
                .map(|record| record.id.clone())
                .collect();
        }
        let mut changed = false;
        for id in hit {
            if let Some(binding) = self.bindings.get_mut(&(session_id, id))
                && (binding.bound_line != Some(line)
                    || binding.source_path.as_deref() != Some(path))
            {
                binding.bound_line = Some(line);
                binding.source_path = Some(path.to_string());
                changed = true;
            }
        }
        changed
    }

    pub fn record_client_hit(&mut self, session_id: u64, record_id: &str) -> u32 {
        let count = self
            .client_hit_counts
            .entry((session_id, record_id.to_string()))
            .or_default();
        *count = count.saturating_add(1);
        *count
    }

    /// Returns this session's bindings for the file's breakpoints.
    pub fn apply_adapter_source_response(
        &mut self,
        session_id: u64,
        canonical_path: &str,
        dap_breakpoints: &[DapBreakpoint],
    ) -> Vec<BreakpointBinding> {
        if self.ended_sessions.contains(&session_id) {
            return Vec::new();
        }
        let canonical = canonicalize_or_normalize(canonical_path);
        let payload = self.build_source_payload_for_session(session_id, &canonical);
        self.adapter_ids.retain(|(session, _), id| {
            *session != session_id
                || self.records.get(id).is_none_or(|record| {
                    record.kind != BreakpointKind::Source
                        || record.canonical_path.as_deref() != Some(canonical.as_str())
                })
        });
        for (entry, dap) in payload.entries.iter().zip(dap_breakpoints) {
            let Some(record_id) = entry.record_id.as_deref() else {
                continue;
            };
            if let Some(adapter_id) = dap.id {
                self.adapter_ids
                    .insert((session_id, adapter_id), record_id.to_string());
            }
            self.bind(session_id, record_id, dap);
        }
        self.source_breakpoints_for_path(&canonical)
            .iter()
            .filter_map(|record| self.binding(session_id, &record.id).cloned())
            .collect()
    }

    /// Applies an unsolicited adapter update. Events that match neither a known
    /// adapter id nor a source location are ignored.
    pub fn apply_adapter_breakpoint_event(
        &mut self,
        session_id: u64,
        dap_breakpoint: &DapBreakpoint,
    ) -> Option<BreakpointBinding> {
        if self.ended_sessions.contains(&session_id) {
            return None;
        }
        let mut record_id = dap_breakpoint
            .id
            .and_then(|adapter_id| self.adapter_ids.get(&(session_id, adapter_id)).cloned());
        if record_id.is_none()
            && let Some(source_path) = dap_breakpoint.source_path.as_deref()
            && let Some(line) = dap_breakpoint.line
        {
            let canonical = canonicalize_or_normalize(source_path);
            record_id = self
                .records
                .values()
                .find(|record| {
                    record.kind == BreakpointKind::Source
                        && record.canonical_path.as_deref() == Some(canonical.as_str())
                        && (record.requested_line == Some(line)
                            || self
                                .binding(session_id, &record.id)
                                .is_some_and(|binding| binding.bound_line == Some(line)))
                })
                .map(|record| record.id.clone());
        }
        let record_id = record_id?;
        if !self.records.contains_key(&record_id) {
            return None;
        }
        if let Some(adapter_id) = dap_breakpoint.id {
            self.adapter_ids
                .insert((session_id, adapter_id), record_id.clone());
        }
        self.bind(session_id, &record_id, dap_breakpoint);
        self.binding(session_id, &record_id).cloned()
    }

    pub fn apply_adapter_function_response(
        &mut self,
        session_id: u64,
        dap_breakpoints: &[DapBreakpoint],
        supported: bool,
    ) -> Vec<BreakpointBinding> {
        if self.ended_sessions.contains(&session_id) {
            return Vec::new();
        }
        if supported {
            let sent = self.sendable_functions(session_id);
            for (record, dap) in sent.iter().zip(dap_breakpoints) {
                if let Some(adapter_id) = dap.id {
                    self.adapter_ids
                        .insert((session_id, adapter_id), record.id.clone());
                }
                self.bind(session_id, &record.id, dap);
            }
        } else {
            for record in self.function_breakpoints() {
                let binding = self.binding_mut(session_id, &record.id);
                if record.enabled {
                    binding.state = BreakpointVerificationState::Warning;
                    binding.message = Some(
                        "The active debug adapter does not support function breakpoints."
                            .to_string(),
                    );
                } else {
                    binding.state = BreakpointVerificationState::Disabled;
                }
            }
        }
        self.function_breakpoints()
            .iter()
            .filter_map(|record| self.binding(session_id, &record.id).cloned())
            .collect()
    }

    fn binding_mut(&mut self, session_id: u64, record_id: &str) -> &mut BreakpointBinding {
        self.bindings
            .entry((session_id, record_id.to_string()))
            .or_insert_with(|| BreakpointBinding {
                breakpoint_id: record_id.to_string(),
                session_id,
                state: BreakpointVerificationState::Pending,
                bound_line: None,
                message: None,
                source_path: None,
            })
    }

    fn bind(&mut self, session_id: u64, record_id: &str, dap: &DapBreakpoint) {
        let Some(record) = self.records.get(record_id).cloned() else {
            return;
        };
        let binding = self.binding_mut(session_id, record_id);
        if !record.enabled {
            binding.state = BreakpointVerificationState::Disabled;
        } else if record.kind == BreakpointKind::Source {
            apply_dap_source_status(binding, &record, dap);
        } else {
            apply_dap_function_status(binding, &record, dap);
        }
    }
}

fn apply_dap_source_status(
    binding: &mut BreakpointBinding,
    record: &BreakpointRecord,
    dap: &DapBreakpoint,
) {
    let message = dap
        .message
        .as_deref()
        .map(str::trim)
        .filter(|message| !message.is_empty());
    let is_conditional = record.condition.is_some() || record.hit_count_value.is_some();
    if message.is_some_and(is_condition_failure_message) && is_conditional {
        binding.state = BreakpointVerificationState::Rejected;
        binding.message = message.map(str::to_string);
        binding.bound_line = if dap.verified {
            dap.line.or(record.requested_line)
        } else {
            None
        };
        return;
    }
    binding.message = message.map(str::to_string);
    if dap.verified {
        binding.bound_line = dap.line.or(record.requested_line);
        binding.state = if message.is_some_and(is_warning_message) {
            BreakpointVerificationState::Warning
        } else {
            BreakpointVerificationState::Verified
        };
    } else {
        binding.bound_line = None;
        binding.state = if message.is_some_and(is_warning_message) {
            BreakpointVerificationState::Warning
        } else if message.is_some_and(is_pending_message) {
            BreakpointVerificationState::Unbound
        } else if is_conditional && message.is_some_and(is_rejection_message) {
            BreakpointVerificationState::Rejected
        } else {
            BreakpointVerificationState::Unbound
        };
    }
}

fn apply_dap_function_status(
    binding: &mut BreakpointBinding,
    record: &BreakpointRecord,
    dap: &DapBreakpoint,
) {
    let message = dap
        .message
        .as_deref()
        .map(str::trim)
        .filter(|message| !message.is_empty());
    if message.is_some_and(is_condition_failure_message) && record.condition.is_some() {
        binding.state = BreakpointVerificationState::Rejected;
        binding.message = message.map(str::to_string);
        binding.bound_line = function_bound_line(dap);
        return;
    }
    binding.message = message.map(str::to_string);
    if dap.verified {
        if let Some(path) = dap
            .source_path
            .as_deref()
            .filter(|path| !path.trim().is_empty())
        {
            binding.source_path = Some(canonicalize_or_normalize(path));
        }
        // A later reply without a line keeps the one a stop supplied (#854).
        binding.bound_line = function_bound_line(dap).or(binding.bound_line);
        binding.state = BreakpointVerificationState::Verified;
        return;
    }
    binding.bound_line = None;
    let lower = message.unwrap_or("").to_lowercase();
    binding.state = if lower.contains("ambiguous")
        || lower.contains("multiple")
        || lower.contains("warning")
        || lower.contains("does not support")
    {
        BreakpointVerificationState::Warning
    } else if lower.contains("rejected")
        || lower.contains("invalid")
        || lower.contains("failed")
        || lower.contains("error")
    {
        if record.condition.is_some() {
            BreakpointVerificationState::Rejected
        } else {
            BreakpointVerificationState::Warning
        }
    } else {
        BreakpointVerificationState::Pending
    };
    if binding.message.is_none() && binding.state == BreakpointVerificationState::Pending {
        binding.message =
            Some("Function breakpoint is pending until matching symbols load.".to_string());
    }
}

/// The resolved line of a function breakpoint. netcoredbg reports `line: 0`
/// when it has none (#854).
/// Whether a stack frame name such as `App.dll!Lib.Greeter.Greet(int x)` is
/// the function a breakpoint names, with or without its namespace.
fn frame_is_function(frame_name: &str, function_name: &str) -> bool {
    fn bare(name: &str) -> &str {
        let name = name.split_once('!').map_or(name, |(_, rest)| rest);
        name.split('(').next().unwrap_or(name).trim()
    }
    let function = bare(function_name);
    !function.is_empty()
        && bare(frame_name)
            .strip_suffix(function)
            .is_some_and(|prefix| prefix.is_empty() || prefix.ends_with('.'))
}

fn function_bound_line(dap: &DapBreakpoint) -> Option<u32> {
    dap.line.filter(|line| dap.verified && *line > 0)
}

fn is_condition_failure_message(message: &str) -> bool {
    let lower = message.to_lowercase();
    (lower.contains("condition")
        || lower.contains("hit count")
        || lower.contains("hitcount")
        || lower.contains("hitcondition")
        || lower.contains("hit condition"))
        && (lower.contains("failed")
            || lower.contains("invalid")
            || lower.contains("error")
            || lower.contains("rejected")
            || lower.contains("cannot")
            || lower.contains("could not")
            || lower.contains("not supported"))
}

fn is_pending_message(message: &str) -> bool {
    let lower = message.to_lowercase();
    lower.contains("pending")
        || lower.contains("will be resolved")
        || lower.contains("symbols not loaded")
        || lower.contains("not loaded")
        || lower.contains("deferred")
        || lower.contains("not yet resolved")
}

fn is_warning_message(message: &str) -> bool {
    let lower = message.to_lowercase();
    lower.contains("warning")
        || lower.contains("will not")
        || lower.contains("no executable")
        || lower.contains("no symbols")
        || lower.contains("not executable")
        || lower.contains("cannot bind")
}

fn is_rejection_message(message: &str) -> bool {
    let lower = message.to_lowercase();
    lower.contains("condition")
        || lower.contains("invalid")
        || lower.contains("failed")
        || lower.contains("rejected")
        || lower.contains("error")
        || lower.contains("cannot")
        || lower.contains("could not")
}

fn validate_source_record(record: &mut BreakpointRecord) {
    record.validation_error = source_validation_error(record).map(str::to_string);
}

fn source_validation_error(record: &BreakpointRecord) -> Option<&'static str> {
    if record
        .canonical_path
        .as_deref()
        .map(str::trim)
        .is_none_or(str::is_empty)
    {
        return Some("Source breakpoint path cannot be empty.");
    }
    if record.requested_line.is_none_or(|line| line == 0) {
        return Some("Breakpoint line number must be 1 or greater.");
    }
    match (record.hit_count_operator, record.hit_count_value) {
        (Some(_), Some(0)) => Some("Hit count must be a positive integer (1 or greater)."),
        (Some(_), None) | (None, Some(_)) => {
            Some("A hit count operator and a positive hit count value must be provided together.")
        }
        _ => None,
    }
}

fn breakpoint_file(storage_dir: &Path) -> PathBuf {
    storage_dir.join(BREAKPOINTS_FILE_NAME)
}

fn compare_ids(a: &str, b: &str) -> std::cmp::Ordering {
    match (record_id_suffix(a), record_id_suffix(b)) {
        (Some(left), Some(right)) => left.cmp(&right).then_with(|| a.cmp(b)),
        _ => a.cmp(b),
    }
}

fn record_id_suffix(id: &str) -> Option<u64> {
    id.rsplit('-')
        .next()
        .and_then(|suffix| suffix.parse::<u64>().ok())
}

fn kind_to_str(kind: BreakpointKind) -> &'static str {
    match kind {
        BreakpointKind::Source => "Source",
        BreakpointKind::Function => "Function",
    }
}

fn parse_kind(value: &str) -> BreakpointKind {
    match value {
        "Function" => BreakpointKind::Function,
        _ => BreakpointKind::Source,
    }
}

fn operator_to_str(operator: HitCountOperator) -> &'static str {
    match operator {
        HitCountOperator::Equal => "Equal",
        HitCountOperator::GreaterOrEqual => "GreaterOrEqual",
        HitCountOperator::MultipleOf => "MultipleOf",
    }
}

fn parse_operator(value: &str) -> Option<HitCountOperator> {
    match value {
        "Equal" => Some(HitCountOperator::Equal),
        "GreaterOrEqual" => Some(HitCountOperator::GreaterOrEqual),
        "MultipleOf" => Some(HitCountOperator::MultipleOf),
        _ => None,
    }
}

fn record_to_json(record: &BreakpointRecord) -> Value {
    json!({
        "id": record.id,
        "kind": kind_to_str(record.kind),
        "canonical_path": record.canonical_path,
        "requested_line": record.requested_line,
        "function_name": record.function_name,
        "enabled": record.enabled,
        "condition": record.condition,
        "hit_count_operator": record.hit_count_operator.map(operator_to_str),
        "hit_count_value": record.hit_count_value,
    })
}

fn record_from_json(value: &Value) -> Option<BreakpointRecord> {
    let id = value.get("id")?.as_str()?.to_string();
    let mut record = BreakpointRecord {
        id,
        kind: parse_kind(
            value
                .get("kind")
                .and_then(Value::as_str)
                .unwrap_or("Source"),
        ),
        canonical_path: value
            .get("canonical_path")
            .and_then(Value::as_str)
            .map(str::to_string),
        requested_line: value
            .get("requested_line")
            .and_then(Value::as_u64)
            .map(|line| line as u32),
        function_name: value
            .get("function_name")
            .and_then(Value::as_str)
            .map(str::to_string),
        enabled: value
            .get("enabled")
            .and_then(Value::as_bool)
            .unwrap_or(true),
        condition: value
            .get("condition")
            .and_then(Value::as_str)
            .map(str::to_string),
        hit_count_operator: value
            .get("hit_count_operator")
            .and_then(Value::as_str)
            .and_then(parse_operator),
        hit_count_value: value
            .get("hit_count_value")
            .and_then(Value::as_u64)
            .map(|count| count as u32),
        validation_error: None,
    };
    if record.kind == BreakpointKind::Source {
        validate_source_record(&mut record);
    }
    Some(record)
}

// ---------------------------------------------------------------------------
// Exception settings
// ---------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub struct ExceptionSettingsStore {
    storage_dir: PathBuf,
    rules: Vec<ExceptionRule>,
}

impl ExceptionSettingsStore {
    pub fn new(storage_dir: impl AsRef<Path>) -> Self {
        let storage_dir = storage_dir.as_ref().to_path_buf();
        let mut store = Self {
            storage_dir,
            rules: default_exception_rules(),
        };
        store.load_saved();
        store
    }

    pub fn default_rules() -> Vec<ExceptionRule> {
        default_exception_rules()
    }

    fn exception_file(&self) -> PathBuf {
        self.storage_dir.join(EXCEPTION_SETTINGS_FILE_NAME)
    }

    fn load_saved(&mut self) {
        let Ok(text) = fs::read_to_string(self.exception_file()) else {
            return;
        };
        let Ok(root) = serde_json::from_str::<Value>(&text) else {
            return;
        };
        let Some(items) = root.get("rules").and_then(Value::as_array) else {
            return;
        };
        for item in items {
            let Some(exception_type) = item
                .get("exception_type")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|name| !name.is_empty())
            else {
                continue;
            };
            let break_when_thrown = item
                .get("break_when_thrown")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let break_on_user_unhandled = item
                .get("break_on_user_unhandled")
                .and_then(Value::as_bool)
                .unwrap_or(true);
            let is_custom = item
                .get("is_custom")
                .and_then(Value::as_bool)
                .unwrap_or(false)
                || !DEFAULT_EXCEPTION_TYPES
                    .iter()
                    .any(|known| known.eq_ignore_ascii_case(exception_type));
            if let Some(existing) = self
                .rules
                .iter_mut()
                .find(|rule| rule.exception_type.eq_ignore_ascii_case(exception_type))
            {
                existing.break_when_thrown = break_when_thrown;
                existing.break_on_user_unhandled = break_on_user_unhandled;
                existing.is_custom = existing.is_custom || is_custom;
                if let Some(category) = item.get("category").and_then(Value::as_str) {
                    existing.category = category.to_string();
                }
            } else if is_custom {
                self.rules.push(ExceptionRule {
                    exception_type: exception_type.to_string(),
                    category: item
                        .get("category")
                        .and_then(Value::as_str)
                        .unwrap_or(CLR_EXCEPTION_CATEGORY)
                        .to_string(),
                    break_when_thrown,
                    break_on_user_unhandled,
                    is_custom: true,
                });
            }
        }
    }

    fn persist(&self) {
        let rules: Vec<Value> = self
            .rules
            .iter()
            .map(|rule| {
                json!({
                    "exception_type": rule.exception_type,
                    "category": rule.category,
                    "break_when_thrown": rule.break_when_thrown,
                    "break_on_user_unhandled": rule.break_on_user_unhandled,
                    "is_custom": rule.is_custom,
                })
            })
            .collect();
        let value = json!({
            "version": 1,
            "timestamp_ms": now_ms(),
            "rules": rules,
        });
        let _ = persist_json_atomic(&self.storage_dir, EXCEPTION_SETTINGS_FILE_NAME, &value);
    }

    pub fn list_rules(&self, search: &str) -> Vec<ExceptionRule> {
        let needle = search.trim().to_lowercase();
        self.rules
            .iter()
            .filter(|rule| {
                if needle.is_empty() {
                    return true;
                }
                rule.exception_type.to_lowercase().contains(&needle)
                    || rule.category.to_lowercase().contains(&needle)
            })
            .cloned()
            .collect()
    }

    pub fn all_rules(&self) -> Vec<ExceptionRule> {
        self.rules.clone()
    }

    pub fn get_rule(&self, exception_type: &str) -> Option<ExceptionRule> {
        let trimmed = exception_type.trim();
        self.rules
            .iter()
            .find(|rule| rule.exception_type.eq_ignore_ascii_case(trimmed))
            .cloned()
    }

    pub fn is_break_when_thrown_enabled(&self, exception_type: &str) -> bool {
        self.get_rule(exception_type)
            .map(|rule| rule.break_when_thrown)
            .unwrap_or(false)
    }

    pub fn break_mode_for_type(&self, exception_type: &str) -> Option<ExceptionBreakMode> {
        let rule = self.get_rule(exception_type)?;
        Some(if rule.break_when_thrown {
            ExceptionBreakMode::Thrown
        } else if rule.break_on_user_unhandled {
            ExceptionBreakMode::UserUnhandled
        } else {
            ExceptionBreakMode::Never
        })
    }

    pub fn set_rule(
        &mut self,
        exception_type: &str,
        break_when_thrown: bool,
        break_on_user_unhandled: bool,
    ) -> Result<ExceptionRule, String> {
        let name = validate_exception_type(exception_type)?;
        let index = self
            .rules
            .iter()
            .position(|rule| rule.exception_type.eq_ignore_ascii_case(&name));
        let updated = if let Some(index) = index {
            let rule = &mut self.rules[index];
            rule.break_when_thrown = break_when_thrown;
            rule.break_on_user_unhandled = break_on_user_unhandled;
            rule.clone()
        } else {
            let rule = ExceptionRule {
                exception_type: name,
                category: CLR_EXCEPTION_CATEGORY.to_string(),
                break_when_thrown,
                break_on_user_unhandled,
                is_custom: true,
            };
            self.rules.push(rule.clone());
            rule
        };
        self.persist();
        Ok(updated)
    }

    pub fn add_custom_rule(&mut self, exception_type: &str) -> Result<ExceptionRule, String> {
        let name = validate_exception_type(exception_type)?;
        if self
            .rules
            .iter()
            .any(|rule| rule.exception_type.eq_ignore_ascii_case(&name))
        {
            return Err(format!("Exception type '{name}' already exists."));
        }
        let rule = ExceptionRule {
            exception_type: name,
            category: CLR_EXCEPTION_CATEGORY.to_string(),
            break_when_thrown: false,
            break_on_user_unhandled: true,
            is_custom: true,
        };
        self.rules.push(rule.clone());
        self.persist();
        Ok(rule)
    }

    pub fn remove_custom_rule(&mut self, exception_type: &str) -> Result<bool, String> {
        let trimmed = exception_type.trim();
        if DEFAULT_EXCEPTION_TYPES
            .iter()
            .any(|known| known.eq_ignore_ascii_case(trimmed))
        {
            return Err(format!(
                "Built-in exception rule '{trimmed}' cannot be removed."
            ));
        }
        let Some(index) = self
            .rules
            .iter()
            .position(|rule| rule.exception_type.eq_ignore_ascii_case(trimmed) && rule.is_custom)
        else {
            return Ok(false);
        };
        self.rules.remove(index);
        self.persist();
        Ok(true)
    }

    pub fn restore_defaults(&mut self) {
        self.rules = default_exception_rules();
        self.persist();
    }

    pub fn set_break_when_thrown_for_type(
        &mut self,
        exception_type: &str,
        enabled: bool,
    ) -> Result<ExceptionRule, String> {
        let name = validate_exception_type(exception_type)?;
        let index = self
            .rules
            .iter()
            .position(|rule| rule.exception_type.eq_ignore_ascii_case(&name));
        let updated = if let Some(index) = index {
            let rule = &mut self.rules[index];
            rule.break_when_thrown = enabled;
            rule.clone()
        } else {
            let rule = ExceptionRule {
                exception_type: name,
                category: CLR_EXCEPTION_CATEGORY.to_string(),
                break_when_thrown: enabled,
                break_on_user_unhandled: true,
                is_custom: true,
            };
            self.rules.push(rule.clone());
            rule
        };
        self.persist();
        Ok(updated)
    }

    pub fn compute_capabilities(&self, caps: &DapCapabilities) -> ExceptionCapabilities {
        let thrown_filter = thrown_filter_id(caps);
        let user_filter = user_filter_id(caps);
        let supports_thrown = thrown_filter.is_some();
        let supports_user_unhandled = user_filter.is_some();
        let supports_per_type_filters = (caps.supports_exception_filter_options
            || caps.supports_exception_options)
            && (supports_thrown || supports_user_unhandled);
        let explanation = if !supports_thrown && !supports_user_unhandled {
            "The active debug adapter does not support exception break filters; exception rules cannot be applied to this session.".to_string()
        } else {
            let mut modes = Vec::new();
            if supports_thrown {
                modes.push("break when thrown");
            }
            if supports_user_unhandled {
                modes.push("break on user-unhandled");
            }
            let modes = modes.join(" and ");
            if supports_per_type_filters {
                format!(
                    "The active debug adapter supports {modes}, including per-exception-type filters."
                )
            } else {
                format!(
                    "The active debug adapter supports {modes}, but per-exception-type filters are not supported; toggles apply to the supported global exception filters only."
                )
            }
        };
        ExceptionCapabilities {
            is_known: true,
            supports_thrown,
            supports_user_unhandled,
            supports_per_type_filters,
            explanation,
        }
    }

    /// Sets both exception break flags on every rule in `category` (#846).
    /// Categories are matched case-insensitively; an empty category name and
    /// a missing rule category both map to the CLR category.
    pub fn set_category(
        &mut self,
        category: &str,
        break_when_thrown: bool,
        break_on_user_unhandled: bool,
    ) -> Vec<ExceptionRule> {
        let target = category.trim();
        let target = if target.is_empty() {
            CLR_EXCEPTION_CATEGORY
        } else {
            target
        };
        let mut changed = false;
        for rule in &mut self.rules {
            let rule_category = rule.category.trim();
            let rule_category = if rule_category.is_empty() {
                CLR_EXCEPTION_CATEGORY
            } else {
                rule_category
            };
            if rule_category.eq_ignore_ascii_case(target) {
                if rule.break_when_thrown != break_when_thrown
                    || rule.break_on_user_unhandled != break_on_user_unhandled
                {
                    changed = true;
                }
                rule.break_when_thrown = break_when_thrown;
                rule.break_on_user_unhandled = break_on_user_unhandled;
            }
        }
        if changed {
            self.persist();
        }
        self.all_rules()
    }

    pub fn build_dap_exception_filters(&self, caps: &DapCapabilities) -> DapExceptionBreakpoints {
        let capabilities = self.compute_capabilities(caps);
        if !capabilities.supports_thrown && !capabilities.supports_user_unhandled {
            return DapExceptionBreakpoints::default();
        }
        let thrown_types: Vec<&str> = self
            .rules
            .iter()
            .filter(|rule| rule.break_when_thrown)
            .map(|rule| rule.exception_type.as_str())
            .collect();
        let user_types: Vec<&str> = self
            .rules
            .iter()
            .filter(|rule| rule.break_on_user_unhandled)
            .map(|rule| rule.exception_type.as_str())
            .collect();
        let thrown_id = thrown_filter_id(caps);
        let user_id = user_filter_id(caps);
        let mut result = DapExceptionBreakpoints::default();
        if !capabilities.supports_per_type_filters {
            if capabilities.supports_thrown && !thrown_types.is_empty() {
                if let Some(id) = thrown_id {
                    push_unique(&mut result.filters, id);
                }
            }
            if capabilities.supports_user_unhandled && !user_types.is_empty() {
                if let Some(id) = user_id {
                    push_unique(&mut result.filters, id);
                }
            }
            return result;
        }
        if capabilities.supports_thrown
            && let Some(id) = thrown_id
        {
            for exception_type in &thrown_types {
                result.filter_options.push(DapExceptionFilterOption {
                    filter_id: id.clone(),
                    condition: Some((*exception_type).to_string()),
                });
            }
        }
        if capabilities.supports_user_unhandled
            && let Some(id) = user_id
        {
            if !self.rules.is_empty() && user_types.len() == self.rules.len() {
                push_unique(&mut result.filters, id);
            } else {
                for exception_type in &user_types {
                    result.filter_options.push(DapExceptionFilterOption {
                        filter_id: id.clone(),
                        condition: Some((*exception_type).to_string()),
                    });
                }
            }
        }
        result
    }
}

fn validate_exception_type(exception_type: &str) -> Result<String, String> {
    let trimmed = exception_type.trim();
    if trimmed.is_empty() {
        return Err("Exception type name cannot be empty.".to_string());
    }
    if trimmed.chars().any(char::is_whitespace) {
        return Err("Exception type name cannot contain whitespace.".to_string());
    }
    if trimmed.starts_with('.')
        || trimmed.ends_with('.')
        || trimmed.contains("..")
        || trimmed.contains('\0')
    {
        return Err(format!(
            "Exception type name '{trimmed}' is not a valid .NET type name."
        ));
    }
    Ok(trimmed.to_string())
}

fn default_exception_rules() -> Vec<ExceptionRule> {
    DEFAULT_EXCEPTION_TYPES
        .iter()
        .map(|exception_type| ExceptionRule {
            exception_type: (*exception_type).to_string(),
            category: CLR_EXCEPTION_CATEGORY.to_string(),
            break_when_thrown: false,
            break_on_user_unhandled: true,
            is_custom: false,
        })
        .collect()
}

fn push_unique(values: &mut Vec<String>, value: String) {
    if !values.iter().any(|existing| existing == &value) {
        values.push(value);
    }
}

fn thrown_filter_id(caps: &DapCapabilities) -> Option<String> {
    caps.exception_breakpoint_filters
        .iter()
        .find(|filter| filter.filter.eq_ignore_ascii_case("all"))
        .or_else(|| {
            caps.exception_breakpoint_filters.iter().find(|filter| {
                filter.filter.eq_ignore_ascii_case("thrown")
                    || filter.filter.to_lowercase().contains("throw")
            })
        })
        .map(|filter| filter.filter.clone())
}

fn user_filter_id(caps: &DapCapabilities) -> Option<String> {
    caps.exception_breakpoint_filters
        .iter()
        .find(|filter| {
            let filter_id = filter.filter.to_lowercase();
            filter_id == "user-unhandled"
                || filter_id == "userunhandled"
                || filter_id.contains("unhandled")
        })
        .map(|filter| filter.filter.clone())
}


#[cfg(test)]
mod tests {
    use super::*;
    use crate::debug::hot_reload::{LineShiftBlock, LineUpdateSource};

    #[test]
    fn hot_reload_line_updates_shift_source_breakpoints_and_drop_bindings() {
        let dir = std::env::temp_dir().join(format!(
            "mink-breakpoint-shift-{}-{}",
            std::process::id(),
            now_ms()
        ));
        let mut store = BreakpointStore::new(&dir);
        let path = canonicalize_or_normalize("/tmp/App/Program.cs");
        for line in [7, 9, 20] {
            store.upsert_source_breakpoint(SourceBreakpointSpec {
                id: None,
                canonical_path: path.clone(),
                requested_line: line,
                enabled: true,
                condition: None,
                hit_count_operator: None,
                hit_count_value: None,
            });
        }
        let records = store.source_breakpoints_for_path(&path);
        let moved = records
            .iter()
            .find(|record| record.requested_line == Some(7))
            .unwrap()
            .id
            .clone();
        store.bind(
            1,
            &moved,
            &DapBreakpoint {
                id: Some(1),
                verified: true,
                line: Some(7),
                column: None,
                end_line: None,
                source_path: Some(path.clone()),
                message: None,
                reason: None,
            },
        );
        assert!(store.binding(1, &moved).is_some());

        let updates = vec![LineUpdateSource {
            path,
            blocks: vec![LineShiftBlock {
                old_start: 6,
                old_end_exclusive: 10,
                new_start: 8,
            }],
        }];
        let changed = store.shift_source_breakpoints(&updates, &HashSet::new());
        assert_eq!(changed.len(), 1);
        assert!(store.binding(1, &moved).is_none());
        let lines: Vec<u32> = store
            .source_breakpoints_for_path(&changed[0])
            .into_iter()
            .filter_map(|record| record.requested_line)
            .collect();
        assert_eq!(lines, vec![9, 11, 20]);
        let _ = fs::remove_dir_all(&dir);
    }
}
