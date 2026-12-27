//! Source/function breakpoints, conditions, hit counts, transient run-to-cursor
//! stops, and exception settings (#118–#121, #821, #822).

use std::collections::{BTreeMap, HashMap};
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
use crate::debug::model::{
    BreakpointKind, BreakpointRecord, BreakpointVerificationState, ExceptionBreakMode,
    ExceptionCapabilities, ExceptionRule, FunctionBreakpointSpec, HitCountOperator,
    SourceBreakpointSpec,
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
    transient: Option<TransientStopRequest>,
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
            transient: None,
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

    pub fn toggle_source_breakpoint(&mut self, path: &str, line: u32) -> BreakpointToggleResult {
        let canonical = canonicalize_or_normalize(path);
        let existing = self
            .records
            .values()
            .find(|record| {
                record.kind == BreakpointKind::Source
                    && record.canonical_path.as_deref() == Some(canonical.as_str())
                    && record.requested_line == Some(line)
            })
            .map(|record| record.id.clone());
        if let Some(id) = existing {
            let removed = self.records.remove(&id).expect("existing breakpoint");
            self.adapter_ids.retain(|_, record_id| record_id != &id);
            self.client_hit_counts
                .retain(|(_, record_id), _| record_id != &id);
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
        let preserved_bound_line = existing_id
            .as_ref()
            .and_then(|existing| self.records.get(existing))
            .filter(|existing| existing.requested_line == Some(spec.requested_line))
            .and_then(|existing| existing.bound_line);
        let mut record = BreakpointRecord {
            id: id.clone(),
            kind: BreakpointKind::Source,
            canonical_path: if canonical.is_empty() {
                None
            } else {
                Some(canonical)
            },
            requested_line: Some(spec.requested_line),
            bound_line: preserved_bound_line,
            function_name: None,
            enabled: spec.enabled,
            condition,
            hit_count_operator: spec.hit_count_operator,
            hit_count_value: spec.hit_count_value,
            verification_state: BreakpointVerificationState::Pending,
            verification_message: None,
            session_id: existing_id
                .as_ref()
                .and_then(|existing| self.records.get(existing))
                .and_then(|existing| existing.session_id),
        };
        validate_source_record(&mut record);
        if record.verification_state != BreakpointVerificationState::Rejected {
            record.verification_message = None;
            record.verification_state = if record.enabled {
                BreakpointVerificationState::Pending
            } else {
                BreakpointVerificationState::Disabled
            };
        }
        self.client_hit_counts
            .retain(|(_, record_id), _| record_id != &id);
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
                bound_line: None,
                function_name: Some(name),
                enabled: spec.enabled,
                condition,
                hit_count_operator: None,
                hit_count_value: None,
                verification_state: BreakpointVerificationState::Rejected,
                verification_message: Some("Function breakpoint name cannot be empty.".to_string()),
                session_id: None,
            };
        }
        let id = match spec.id.as_deref() {
            Some(id) if !id.trim().is_empty() => id.to_string(),
            _ => existing_id.clone().unwrap_or_else(|| self.allocate_id()),
        };
        let prior = existing_id
            .as_ref()
            .and_then(|existing| self.records.get(existing));
        let mut record = BreakpointRecord {
            id: id.clone(),
            kind: BreakpointKind::Function,
            canonical_path: prior.and_then(|record| record.canonical_path.clone()),
            requested_line: None,
            bound_line: prior.and_then(|record| record.bound_line),
            function_name: Some(name),
            enabled: spec.enabled,
            condition,
            hit_count_operator: None,
            hit_count_value: None,
            verification_state: BreakpointVerificationState::Pending,
            verification_message: None,
            session_id: prior.and_then(|record| record.session_id),
        };
        if record.enabled {
            record.verification_state = BreakpointVerificationState::Pending;
        } else {
            record.verification_state = BreakpointVerificationState::Disabled;
        }
        self.records.insert(id, record.clone());
        self.persist();
        record
    }

    pub fn set_breakpoint_enabled(&mut self, id: &str, enabled: bool) -> Option<BreakpointRecord> {
        let record = self.records.get_mut(id)?;
        self.client_hit_counts
            .retain(|(_, record_id), _| record_id != id);
        record.enabled = enabled;
        if record.kind == BreakpointKind::Source {
            if !enabled {
                record.verification_state = BreakpointVerificationState::Disabled;
                record.verification_message = None;
            } else {
                validate_source_record(record);
                if record.verification_state != BreakpointVerificationState::Rejected {
                    record.verification_state = BreakpointVerificationState::Pending;
                    record.verification_message = None;
                }
            }
        } else if enabled {
            record.verification_state = BreakpointVerificationState::Pending;
            record.verification_message = None;
        } else {
            record.verification_state = BreakpointVerificationState::Disabled;
            record.verification_message = None;
        }
        let updated = record.clone();
        self.persist();
        Some(updated)
    }

    pub fn set_all_enabled(&mut self, enabled: bool) -> Vec<BreakpointRecord> {
        self.client_hit_counts.clear();
        let ids: Vec<String> = self.records.keys().cloned().collect();
        for id in &ids {
            if let Some(record) = self.records.get_mut(id) {
                record.enabled = enabled;
                if record.kind == BreakpointKind::Source {
                    if !enabled {
                        record.verification_state = BreakpointVerificationState::Disabled;
                        record.verification_message = None;
                    } else {
                        validate_source_record(record);
                        if record.verification_state != BreakpointVerificationState::Rejected {
                            record.verification_state = BreakpointVerificationState::Pending;
                            record.verification_message = None;
                        }
                    }
                } else if enabled {
                    record.verification_state = BreakpointVerificationState::Pending;
                    record.verification_message = None;
                } else {
                    record.verification_state = BreakpointVerificationState::Disabled;
                    record.verification_message = None;
                }
            }
        }
        self.persist();
        self.sorted_records()
    }

    pub fn delete_breakpoint(&mut self, id: &str) -> bool {
        let removed = self.records.remove(id).is_some();
        if removed {
            self.adapter_ids.retain(|_, record_id| record_id != id);
            self.client_hit_counts
                .retain(|(_, record_id), _| record_id != id);
            self.persist();
        }
        removed
    }

    pub fn delete_all_breakpoints(&mut self) -> usize {
        let count = self.records.len();
        self.records.clear();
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
                if let Some(line) = record.bound_line {
                    haystacks.push(line.to_string());
                }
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
                    && record.verification_state != BreakpointVerificationState::Rejected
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
        if let Some(transient) = self.transient.as_ref()
            && transient.canonical_path == canonical
            && session_id.is_none_or(|session| session == transient.session_id)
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

    pub fn dap_function_payload(&self) -> Vec<(String, DapFunctionBreakpoint)> {
        self.function_breakpoints()
            .into_iter()
            .filter(|record| {
                record.enabled && record.verification_state != BreakpointVerificationState::Rejected
            })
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
        self.transient = Some(request.clone());
        request
    }

    pub fn clear_transient_stop(&mut self, session_id: u64) -> Option<TransientStopRequest> {
        if self
            .transient
            .as_ref()
            .is_some_and(|transient| transient.session_id == session_id)
        {
            self.transient.take()
        } else {
            None
        }
    }

    pub fn transient_stop(&self) -> Option<TransientStopRequest> {
        self.transient.clone()
    }

    pub fn transient_stop_for_session(&self, session_id: u64) -> Option<TransientStopRequest> {
        self.transient
            .as_ref()
            .filter(|transient| transient.session_id == session_id)
            .cloned()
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

    pub fn record_client_hit(&mut self, session_id: u64, record_id: &str) -> u32 {
        let count = self
            .client_hit_counts
            .entry((session_id, record_id.to_string()))
            .or_default();
        *count = count.saturating_add(1);
        *count
    }

    pub fn apply_adapter_source_response(
        &mut self,
        session_id: u64,
        canonical_path: &str,
        dap_breakpoints: &[DapBreakpoint],
    ) -> Vec<BreakpointRecord> {
        let canonical = canonicalize_or_normalize(canonical_path);
        let payload = self.build_source_payload_for_session(session_id, &canonical);
        self.adapter_ids.retain(|(session, _), id| {
            *session != session_id
                || self.records.get(id).is_none_or(|record| {
                    record.kind != BreakpointKind::Source
                        || record.canonical_path.as_deref() != Some(canonical.as_str())
                })
        });
        for (index, entry) in payload.entries.iter().enumerate() {
            let Some(record_id) = entry.record_id.as_deref() else {
                continue;
            };
            let Some(dap) = dap_breakpoints.get(index) else {
                continue;
            };
            if let Some(adapter_id) = dap.id {
                self.adapter_ids
                    .insert((session_id, adapter_id), record_id.to_string());
            }
            let Some(record) = self.records.get_mut(record_id) else {
                continue;
            };
            if !record.enabled {
                continue;
            }
            apply_dap_source_status(record, dap, session_id);
        }
        self.persist();
        self.source_breakpoints_for_path(&canonical)
    }

    pub fn apply_adapter_breakpoint_event(
        &mut self,
        session_id: u64,
        dap_breakpoint: &DapBreakpoint,
    ) -> Option<BreakpointRecord> {
        let mut record_id = dap_breakpoint
            .id
            .and_then(|adapter_id| self.adapter_ids.get(&(session_id, adapter_id)).cloned());
        if record_id.is_none()
            && let Some(source_path) = dap_breakpoint.source_path.as_deref()
        {
            let canonical = canonicalize_or_normalize(source_path);
            let line = dap_breakpoint.line;
            record_id = self
                .records
                .values()
                .find(|record| {
                    record.kind == BreakpointKind::Source
                        && record.canonical_path.as_deref() == Some(canonical.as_str())
                        && (line.is_some() && record.requested_line == line
                            || line.is_some() && record.bound_line == line)
                })
                .map(|record| record.id.clone());
        }
        if record_id.is_none() {
            record_id = dap_breakpoint.line.and_then(|line| {
                self.records
                    .values()
                    .find(|record| record.bound_line == Some(line))
                    .map(|record| record.id.clone())
            });
        }
        let record_id = record_id?;
        let record = self.records.get_mut(&record_id)?;
        if let Some(adapter_id) = dap_breakpoint.id {
            self.adapter_ids
                .insert((session_id, adapter_id), record_id.clone());
        }
        if record.kind == BreakpointKind::Source {
            if !record.enabled {
                return Some(record.clone());
            }
            apply_dap_source_status(record, dap_breakpoint, session_id);
        } else {
            if !record.enabled {
                return Some(record.clone());
            }
            apply_dap_function_status(record, dap_breakpoint, session_id);
        }
        let updated = record.clone();
        self.persist();
        Some(updated)
    }

    pub fn apply_adapter_function_response(
        &mut self,
        session_id: u64,
        dap_breakpoints: &[DapBreakpoint],
        supported: bool,
    ) -> Vec<BreakpointRecord> {
        let function_ids: Vec<String> = self
            .function_breakpoints()
            .into_iter()
            .map(|record| record.id)
            .collect();
        if !supported {
            for id in &function_ids {
                let Some(record) = self.records.get_mut(id) else {
                    continue;
                };
                record.session_id = Some(session_id);
                if record.enabled {
                    record.verification_state = BreakpointVerificationState::Warning;
                    record.verification_message = Some(
                        "The active debug adapter does not support function breakpoints."
                            .to_string(),
                    );
                } else {
                    record.verification_state = BreakpointVerificationState::Disabled;
                }
            }
            self.persist();
            return self.function_breakpoints();
        }
        let payload_records: Vec<BreakpointRecord> = self
            .function_breakpoints()
            .into_iter()
            .filter(|record| {
                record.enabled && record.verification_state != BreakpointVerificationState::Rejected
            })
            .collect();
        for (index, record) in payload_records.into_iter().enumerate() {
            let Some(dap) = dap_breakpoints.get(index) else {
                continue;
            };
            if let Some(adapter_id) = dap.id {
                self.adapter_ids
                    .insert((session_id, adapter_id), record.id.clone());
            }
            if let Some(stored) = self.records.get_mut(&record.id) {
                apply_dap_function_status(stored, dap, session_id);
            }
        }
        self.persist();
        self.function_breakpoints()
    }
}

fn apply_dap_source_status(record: &mut BreakpointRecord, dap: &DapBreakpoint, session_id: u64) {
    record.session_id = Some(session_id);
    let message = dap
        .message
        .as_deref()
        .map(str::trim)
        .filter(|message| !message.is_empty());
    let is_conditional = record.condition.is_some() || record.hit_count_value.is_some();
    if message.is_some_and(is_condition_failure_message) && is_conditional {
        record.verification_state = BreakpointVerificationState::Rejected;
        record.verification_message = Some(
            message
                .unwrap_or("The debugger rejected this breakpoint condition.")
                .to_string(),
        );
        record.bound_line = if dap.verified {
            dap.line.or(record.requested_line)
        } else {
            None
        };
        return;
    }
    if dap.verified {
        record.bound_line = dap.line.or(record.requested_line);
        record.verification_state = if message.is_some_and(is_warning_message) {
            BreakpointVerificationState::Warning
        } else {
            BreakpointVerificationState::Verified
        };
        record.verification_message = message.map(str::to_string);
    } else {
        record.bound_line = None;
        record.verification_message = message.map(str::to_string);
        record.verification_state = if message.is_some_and(is_warning_message) {
            BreakpointVerificationState::Warning
        } else if message.is_some_and(is_pending_message) {
            BreakpointVerificationState::Unbound
        } else if is_conditional && message.is_some_and(is_rejection_message) {
            BreakpointVerificationState::Rejected
        } else if message.is_some_and(is_rejection_message)
            && !is_conditional
            && message.is_some_and(is_warning_message)
        {
            BreakpointVerificationState::Warning
        } else {
            BreakpointVerificationState::Unbound
        };
    }
}

fn apply_dap_function_status(record: &mut BreakpointRecord, dap: &DapBreakpoint, session_id: u64) {
    record.session_id = Some(session_id);
    let message = dap
        .message
        .as_deref()
        .map(str::trim)
        .filter(|message| !message.is_empty());
    if message.is_some_and(is_condition_failure_message) && record.condition.is_some() {
        record.verification_state = BreakpointVerificationState::Rejected;
        record.verification_message = Some(
            message
                .unwrap_or("The debugger rejected this breakpoint condition.")
                .to_string(),
        );
        record.bound_line = if dap.verified { dap.line } else { None };
        return;
    }
    if dap.verified {
        if let Some(path) = dap
            .source_path
            .as_deref()
            .filter(|path| !path.trim().is_empty())
        {
            record.canonical_path = Some(canonicalize_or_normalize(path));
        }
        record.bound_line = dap.line;
        record.verification_state = BreakpointVerificationState::Verified;
        record.verification_message = message.map(str::to_string);
        return;
    }
    record.bound_line = None;
    record.verification_message = message.map(str::to_string);
    let lower = message.unwrap_or("").to_lowercase();
    record.verification_state = if lower.contains("ambiguous")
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
    if record.verification_message.is_none()
        && record.verification_state == BreakpointVerificationState::Pending
    {
        record.verification_message =
            Some("Function breakpoint is pending until matching symbols load.".to_string());
    }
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
    if record
        .canonical_path
        .as_deref()
        .map(str::trim)
        .is_none_or(str::is_empty)
    {
        record.verification_state = BreakpointVerificationState::Rejected;
        record.verification_message = Some("Source breakpoint path cannot be empty.".to_string());
        return;
    }
    if record.requested_line.is_none_or(|line| line == 0) {
        record.verification_state = BreakpointVerificationState::Rejected;
        record.verification_message =
            Some("Breakpoint line number must be 1 or greater.".to_string());
        return;
    }
    match (record.hit_count_operator, record.hit_count_value) {
        (Some(_), Some(0)) => {
            record.verification_state = BreakpointVerificationState::Rejected;
            record.verification_message =
                Some("Hit count must be a positive integer (1 or greater).".to_string());
        }
        (Some(_), None) => {
            record.verification_state = BreakpointVerificationState::Rejected;
            record.verification_message = Some(
                "A hit count operator and a positive hit count value must be provided together."
                    .to_string(),
            );
        }
        (None, Some(_)) => {
            record.verification_state = BreakpointVerificationState::Rejected;
            record.verification_message = Some(
                "A hit count operator and a positive hit count value must be provided together."
                    .to_string(),
            );
        }
        _ => {
            if record.verification_state == BreakpointVerificationState::Rejected {
                record.verification_state = BreakpointVerificationState::Pending;
                record.verification_message = None;
            }
        }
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

fn state_to_str(state: BreakpointVerificationState) -> &'static str {
    match state {
        BreakpointVerificationState::Pending => "Pending",
        BreakpointVerificationState::Verified => "Verified",
        BreakpointVerificationState::Unbound => "Unbound",
        BreakpointVerificationState::Warning => "Warning",
        BreakpointVerificationState::Rejected => "Rejected",
        BreakpointVerificationState::Disabled => "Disabled",
    }
}

fn parse_state(value: &str) -> BreakpointVerificationState {
    match value {
        "Verified" => BreakpointVerificationState::Verified,
        "Unbound" => BreakpointVerificationState::Unbound,
        "Warning" => BreakpointVerificationState::Warning,
        "Rejected" => BreakpointVerificationState::Rejected,
        "Disabled" => BreakpointVerificationState::Disabled,
        _ => BreakpointVerificationState::Pending,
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
        "bound_line": record.bound_line,
        "function_name": record.function_name,
        "enabled": record.enabled,
        "condition": record.condition,
        "hit_count_operator": record.hit_count_operator.map(operator_to_str),
        "hit_count_value": record.hit_count_value,
        "verification_state": state_to_str(record.verification_state),
        "verification_message": record.verification_message,
        "session_id": record.session_id,
    })
}

fn record_from_json(value: &Value) -> Option<BreakpointRecord> {
    let id = value.get("id")?.as_str()?.to_string();
    Some(BreakpointRecord {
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
        bound_line: value
            .get("bound_line")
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
        verification_state: parse_state(
            value
                .get("verification_state")
                .and_then(Value::as_str)
                .unwrap_or("Pending"),
        ),
        verification_message: value
            .get("verification_message")
            .and_then(Value::as_str)
            .map(str::to_string),
        session_id: value.get("session_id").and_then(Value::as_u64),
    })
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
            supports_thrown,
            supports_user_unhandled,
            supports_per_type_filters,
            explanation,
        }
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
