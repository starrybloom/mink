//! Managed memory snapshots, heap type tables, and diffs (#252, Wave 1C).
//!
//! Live captures use the EventPipe GC heap dump events over the pure-Rust
//! diagnostic IPC client. When capture fails or the target is inaccessible
//! the manager records an honest failed snapshot (never fabricated rows).

use std::collections::hash_map::Entry;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::Read;
use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::debug::diagnostics_ipc::{
    EventPipeProviderConfig, NettraceStreamParser, connect_and_start_eventpipe,
    connect_and_start_eventpipe_for_pid, find_live_diagnostic_socket, send_stop_tracing,
};
use crate::debug::model::{
    MemoryHeapTypeRow, MemorySnapshotComparison, MemorySnapshotSummary,
};
use crate::debug::resolver::{HOT_RELOAD_DELTA_DLL, HOT_RELOAD_HOOK_DLL};

pub const GC_KEYWORD: u64 = 0x1;
pub const TYPE_KEYWORD: u64 = 0x80_000;
pub const GC_HEAP_DUMP_KEYWORD: u64 = 0x10_0000;
pub const GC_HEAP_COLLECT_KEYWORD: u64 = 0x80_0000;
pub const GC_HEAP_AND_TYPE_NAMES_KEYWORD: u64 = 0x100_0000;
/// Full GC heap snapshot keyword mask needed by the runtime to trigger the
/// induced gen2 GC and emit `BulkType` + `GCBulkNode`/`GCBulkEdge`/root events.
pub const GC_HEAP_SNAPSHOT_KEYWORDS: u64 = GC_KEYWORD
    | TYPE_KEYWORD
    | GC_HEAP_DUMP_KEYWORD
    | GC_HEAP_COLLECT_KEYWORD
    | GC_HEAP_AND_TYPE_NAMES_KEYWORD;

const SNAPSHOT_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_INCLUSIVE_TRAVERSAL_NODES: usize = 100_000;
/// Traversal limit shared by all types, so the cost does not grow with their
/// number (#873).
const MAX_TOTAL_TRAVERSAL_NODES: usize = 1_000_000;
const MAX_PATHS_PER_TYPE: usize = 5;
pub const MAX_SNAPSHOTS_PER_SESSION: usize = 10;
/// Many objects share one path, so only the nearest ones are turned into text.
const MAX_PATH_CANDIDATES_PER_TYPE: usize = 64;
const NO_NODE: u32 = u32::MAX;
const CAPTURE_IN_PROGRESS: &str = "A memory snapshot capture is already in progress for this session.";
const RUNDOWN_DRAIN_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeapSnapshotObject {
    pub address: u64,
    pub type_name: String,
    pub size_bytes: u64,
    pub is_system_type: bool,
}

impl HeapSnapshotObject {
    pub fn new(address: u64, type_name: impl Into<String>, size_bytes: u64) -> Self {
        let type_name = type_name.into();
        Self {
            address,
            is_system_type: is_system_type_name(&type_name),
            type_name,
            size_bytes,
        }
    }

    pub fn new_with_system_type(
        address: u64,
        type_name: impl Into<String>,
        size_bytes: u64,
        is_system_type: bool,
    ) -> Self {
        Self {
            address,
            type_name: type_name.into(),
            size_bytes,
            is_system_type,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeapSnapshotEdge {
    pub from: u64,
    pub to: u64,
}

impl HeapSnapshotEdge {
    pub fn new(from: u64, to: u64) -> Self {
        Self { from, to }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeapSnapshotRoot {
    pub address: u64,
    pub label: String,
}

impl HeapSnapshotRoot {
    pub fn new(address: u64, label: impl Into<String>) -> Self {
        Self {
            address,
            label: label.into(),
        }
    }
}

#[derive(Debug, Clone)]
struct StoredTypeRow {
    count: u64,
    shallow_size_bytes: u64,
    inclusive_size_bytes: u64,
    inclusive_is_partial: bool,
    is_system_type: bool,
    paths_to_root: Vec<String>,
}

#[derive(Debug, Clone)]
struct SnapshotRecord {
    summary: MemorySnapshotSummary,
    process_identity: u64,
    rows: HashMap<String, StoredTypeRow>,
}

struct SessionSnapshots {
    next_snapshot_id: u64,
    snapshots: Vec<SnapshotRecord>,
    /// Snapshot and baseline of the last comparison; the cap never removes them.
    compared: (Option<u64>, Option<u64>),
}

/// Manages managed heap snapshots per debug session (#252).
pub struct MemorySnapshotManager {
    /// Held only to save, list or compare, never across a capture.
    sessions: Mutex<HashMap<u64, SessionSnapshots>>,
    capturing: Mutex<HashSet<u64>>,
    /// Locked only while `sessions` is held.
    evicted_sessions: Mutex<HashSet<u64>>,
}

/// Object graph produced by one heap capture.
pub type CapturedGraph = (
    Vec<HeapSnapshotObject>,
    Vec<HeapSnapshotEdge>,
    Vec<HeapSnapshotRoot>,
);

/// Releases a session's capture slot, also when the capture panics.
struct CaptureSlot<'a> {
    capturing: &'a Mutex<HashSet<u64>>,
    session_id: u64,
}

impl Drop for CaptureSlot<'_> {
    fn drop(&mut self) {
        self.capturing
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&self.session_id);
    }
}

impl Default for MemorySnapshotManager {
    fn default() -> Self {
        Self::new()
    }
}

impl MemorySnapshotManager {
    pub fn new() -> Self {
        Self {
            sessions: Mutex::new(HashMap::new()),
            capturing: Mutex::new(HashSet::new()),
            evicted_sessions: Mutex::new(HashSet::new()),
        }
    }

    /// Captures an on-demand managed GC heap snapshot from a live process.
    pub fn take_snapshot(
        &self,
        session_id: u64,
        pid: u32,
        relative_ms: u64,
    ) -> MemorySnapshotSummary {
        self.take_snapshot_with(session_id, u64::from(pid), relative_ms, || {
            capture_live_heap(pid).map(|heap| (heap.objects, heap.edges, heap.roots))
        })
    }

    /// Runs `capture` without holding the snapshot list. A second capture for
    /// the same session is refused, not queued: it returns snapshot id 0 and
    /// stores nothing.
    pub fn take_snapshot_with(
        &self,
        session_id: u64,
        process_identity: u64,
        relative_ms: u64,
        capture: impl FnOnce() -> Result<CapturedGraph, String>,
    ) -> MemorySnapshotSummary {
        if !self.capturing.lock().unwrap().insert(session_id) {
            return MemorySnapshotSummary {
                snapshot_id: 0,
                session_id,
                timestamp_ms: now_unix_ms(),
                relative_ms,
                total_objects: 0,
                total_heap_bytes: 0,
                objects_diff: 0,
                heap_bytes_diff: 0,
                status: "failed".to_string(),
                error_message: Some(CAPTURE_IN_PROGRESS.to_string()),
                removed_snapshot_id: None,
            };
        }
        let _slot = CaptureSlot {
            capturing: &self.capturing,
            session_id,
        };
        match capture() {
            Ok((objects, edges, roots)) => self.record_complete_internal(
                session_id,
                process_identity,
                relative_ms,
                objects,
                edges,
                roots,
            ),
            Err(error) => {
                self.record_failed_internal(session_id, process_identity, relative_ms, error)
            }
        }
    }

    /// Records a pre-parsed heap object graph (used by TDD tests and by
    /// alternate capture backends). Computes exact shallow and cycle-safe
    /// inclusive sizes, system-type markers and shortest paths to roots.
    pub fn record_parsed_heap_snapshot(
        &self,
        session_id: u64,
        process_identity: u64,
        relative_ms: u64,
        objects: Vec<HeapSnapshotObject>,
        edges: Vec<HeapSnapshotEdge>,
        roots: Vec<HeapSnapshotRoot>,
    ) -> MemorySnapshotSummary {
        self.record_complete_internal(
            session_id,
            process_identity,
            relative_ms,
            objects,
            edges,
            roots,
        )
    }

    fn record_complete_internal(
        &self,
        session_id: u64,
        process_identity: u64,
        relative_ms: u64,
        objects: Vec<HeapSnapshotObject>,
        edges: Vec<HeapSnapshotEdge>,
        roots: Vec<HeapSnapshotRoot>,
    ) -> MemorySnapshotSummary {
        let (rows, total_objects, total_heap_bytes) =
            build_type_rows(&objects, &edges, &roots);
        self.store_snapshot(
            session_id,
            process_identity,
            relative_ms,
            rows,
            total_objects,
            total_heap_bytes,
            "complete",
            None,
        )
    }

    fn record_failed_internal(
        &self,
        session_id: u64,
        process_identity: u64,
        relative_ms: u64,
        error_message: String,
    ) -> MemorySnapshotSummary {
        self.store_snapshot(
            session_id,
            process_identity,
            relative_ms,
            HashMap::new(),
            0,
            0,
            "failed",
            Some(error_message),
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn store_snapshot(
        &self,
        session_id: u64,
        process_identity: u64,
        relative_ms: u64,
        rows: HashMap<String, StoredTypeRow>,
        total_objects: u64,
        total_heap_bytes: u64,
        status: &str,
        error_message: Option<String>,
    ) -> MemorySnapshotSummary {
        let timestamp_ms = now_unix_ms();
        let mut sessions = self.sessions.lock().unwrap();
        if self.evicted_sessions.lock().unwrap().contains(&session_id) {
            return MemorySnapshotSummary {
                snapshot_id: 0,
                session_id,
                timestamp_ms,
                relative_ms,
                total_objects: 0,
                total_heap_bytes: 0,
                objects_diff: 0,
                heap_bytes_diff: 0,
                status: "failed".to_string(),
                error_message: Some("The debug session is no longer available.".to_string()),
                removed_snapshot_id: None,
            };
        }
        let session = sessions.entry(session_id).or_insert_with(|| SessionSnapshots {
            next_snapshot_id: 1,
            snapshots: Vec::new(),
            compared: (None, None),
        });
        let snapshot_id = session.next_snapshot_id;
        session.next_snapshot_id += 1;
        let (objects_diff, heap_bytes_diff) = if status == "complete" {
            match session
                .snapshots
                .iter()
                .rev()
                .find(|previous| previous.summary.status == "complete")
            {
                Some(previous) => (
                    total_objects as i64 - previous.summary.total_objects as i64,
                    total_heap_bytes as i64 - previous.summary.total_heap_bytes as i64,
                ),
                None => (0, 0),
            }
        } else {
            (0, 0)
        };
        let mut summary = MemorySnapshotSummary {
            snapshot_id,
            session_id,
            timestamp_ms,
            relative_ms,
            total_objects,
            total_heap_bytes,
            objects_diff,
            heap_bytes_diff,
            status: status.to_string(),
            error_message,
            removed_snapshot_id: None,
        };
        session.snapshots.push(SnapshotRecord {
            summary: summary.clone(),
            process_identity,
            rows,
        });
        if session.snapshots.len() > MAX_SNAPSHOTS_PER_SESSION {
            let (current, baseline) = session.compared;
            let oldest = session.snapshots.iter().position(|record| {
                let id = Some(record.summary.snapshot_id);
                id != current && id != baseline
            });
            summary.removed_snapshot_id =
                oldest.map(|index| session.snapshots.remove(index).summary.snapshot_id);
        }
        summary
    }

    pub fn list_snapshots(&self, session_id: u64) -> Vec<MemorySnapshotSummary> {
        let sessions = self.sessions.lock().unwrap();
        sessions
            .get(&session_id)
            .map(|session| {
                session
                    .snapshots
                    .iter()
                    .map(|record| record.summary.clone())
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Compares `snapshot_id` with an optional baseline snapshot and filters
    /// rows by search text and system-type visibility.
    pub fn compare_snapshots(
        &self,
        session_id: u64,
        snapshot_id: u64,
        baseline_snapshot_id: Option<u64>,
        search: Option<&str>,
        hide_system_types: bool,
    ) -> MemorySnapshotComparison {
        let error_result = |message: String| MemorySnapshotComparison {
            session_id,
            snapshot_id,
            baseline_snapshot_id,
            rows: Vec::new(),
            error_message: Some(message),
        };
        let mut sessions = self.sessions.lock().unwrap();
        let Some(session) = sessions.get_mut(&session_id) else {
            return error_result(format!(
                "No memory snapshots exist for session {session_id}."
            ));
        };
        session.compared = (Some(snapshot_id), baseline_snapshot_id);
        let Some(current) = session
            .snapshots
            .iter()
            .find(|record| record.summary.snapshot_id == snapshot_id)
        else {
            return error_result(format!(
                "Snapshot {snapshot_id} was not found in session {session_id}."
            ));
        };
        if current.summary.status != "complete" {
            let detail = current
                .summary
                .error_message
                .clone()
                .unwrap_or_else(|| "capture incomplete".to_string());
            return error_result(format!(
                "Snapshot {snapshot_id} is not complete: {detail}"
            ));
        }
        let baseline = match baseline_snapshot_id {
            Some(baseline_id) => {
                let Some(record) = session
                    .snapshots
                    .iter()
                    .find(|record| record.summary.snapshot_id == baseline_id)
                else {
                    return error_result(format!(
                        "Baseline snapshot {baseline_id} was not found in session {session_id}."
                    ));
                };
                if record.summary.status != "complete" {
                    let detail = record
                        .summary
                        .error_message
                        .clone()
                        .unwrap_or_else(|| "capture incomplete".to_string());
                    return error_result(format!(
                        "Baseline snapshot {baseline_id} is not complete: {detail}"
                    ));
                }
                if record.process_identity != current.process_identity {
                    return error_result(format!(
                        "Snapshots {snapshot_id} and {baseline_id} belong to different processes and cannot be compared."
                    ));
                }
                Some(record)
            }
            None => None,
        };
        let needle = search
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_lowercase);
        let mut type_names: Vec<String> = current.rows.keys().cloned().collect();
        if let Some(baseline) = baseline {
            type_names.extend(
                baseline
                    .rows
                    .keys()
                    .filter(|name| !current.rows.contains_key(*name))
                    .cloned(),
            );
        }
        let mut rows = Vec::new();
        for type_name in type_names {
            let current_row = current.rows.get(&type_name);
            let baseline_row = baseline.and_then(|record| record.rows.get(&type_name));
            let is_system_type = current_row
                .map(|row| row.is_system_type)
                .or_else(|| baseline_row.map(|row| row.is_system_type))
                .unwrap_or(false);
            if hide_system_types && is_system_type {
                continue;
            }
            if let Some(needle) = &needle
                && !type_name.to_lowercase().contains(needle)
            {
                continue;
            }
            let current_count = current_row.map(|row| row.count).unwrap_or(0);
            let current_shallow = current_row
                .map(|row| row.shallow_size_bytes)
                .unwrap_or(0);
            let current_inclusive = current_row
                .map(|row| row.inclusive_size_bytes)
                .unwrap_or(0);
            let inclusive_is_partial = current_row.is_some_and(|row| row.inclusive_is_partial);
            let (count_diff, size_diff, is_new_type) = if baseline.is_some() {
                let baseline_count = baseline_row.map(|row| row.count).unwrap_or(0);
                let baseline_shallow = baseline_row
                    .map(|row| row.shallow_size_bytes)
                    .unwrap_or(0);
                (
                    current_count as i64 - baseline_count as i64,
                    current_shallow as i64 - baseline_shallow as i64,
                    current_count > 0 && baseline_row.is_none(),
                )
            } else {
                // With no baseline the cards and rows agree on no change.
                (0, 0, false)
            };
            rows.push(MemoryHeapTypeRow {
                type_name,
                count: current_count,
                shallow_size_bytes: current_shallow,
                inclusive_size_bytes: current_inclusive,
                inclusive_is_partial,
                count_diff,
                size_diff,
                is_new_type,
                is_system_type,
                paths_to_root: current_row
                    .map(|row| row.paths_to_root.clone())
                    .unwrap_or_default(),
            });
        }
        rows.sort_by(|left, right| {
            right
                .shallow_size_bytes
                .cmp(&left.shallow_size_bytes)
                .then_with(|| left.type_name.cmp(&right.type_name))
        });
        MemorySnapshotComparison {
            session_id,
            snapshot_id,
            baseline_snapshot_id,
            rows,
            error_message: None,
        }
    }

    /// Releases the session and refuses captures that finish late.
    pub fn evict_session(&self, session_id: u64) {
        let mut sessions = self.sessions.lock().unwrap();
        self.evicted_sessions.lock().unwrap().insert(session_id);
        sessions.remove(&session_id);
    }

    pub fn clear_session(&self, session_id: u64) {
        self.sessions.lock().unwrap().remove(&session_id);
    }
}

fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

fn is_system_type_name(type_name: &str) -> bool {
    let name = type_name.trim_start_matches(['[', ' ']);
    name.starts_with("System.")
        || name == "System"
        || name.starts_with("Microsoft.")
        || name == "Microsoft"
        || name.starts_with("Internal.Runtime.")
        || name.starts_with("Internal.")
        || name.starts_with("<PrivateImplementationDetails>")
        || name.starts_with("System.Private.CoreLib")
}

fn normalize_module_path(path: &str) -> String {
    path.replace('\\', "/").to_ascii_lowercase()
}

fn shared_framework_root_from_path(path: &str) -> Option<String> {
    let normalized = normalize_module_path(path);
    let index = normalized.find("/shared/")?;
    let after = &normalized[index + "/shared/".len()..];
    let framework = after.split('/').next().unwrap_or("");
    framework
        .starts_with("microsoft.")
        .then(|| normalized[..index + "/shared/".len()].to_string())
}

/// Derives the shared framework root (for example `/usr/local/share/dotnet/shared/`)
/// from the managed modules reported by EventPipe rundown.
fn framework_shared_root(modules: &HashMap<u64, String>) -> Option<String> {
    if let Some(root) = modules
        .values()
        .filter(|path| {
            normalize_module_path(path)
                .rsplit('/')
                .next()
                .is_some_and(|name| name == "system.private.corelib.dll")
        })
        .find_map(|path| shared_framework_root_from_path(path))
    {
        return Some(root);
    }
    modules
        .values()
        .find_map(|path| shared_framework_root_from_path(path))
}

fn module_is_system(path: &str, shared_root: Option<&str>) -> bool {
    let normalized = normalize_module_path(path);
    let file_name = normalized.rsplit('/').next().unwrap_or("");
    // Mink injects these helper assemblies into the debuggee; their
    // compiler-generated closure types are not app code (#1030).
    if file_name == "system.private.corelib.dll"
        || file_name.eq_ignore_ascii_case(HOT_RELOAD_HOOK_DLL)
        || file_name.eq_ignore_ascii_case(HOT_RELOAD_DELTA_DLL)
    {
        return true;
    }
    shared_root.is_some_and(|root| normalized.starts_with(root))
}

fn is_system_type_with_module(
    type_name: &str,
    module_path: Option<&str>,
    shared_root: Option<&str>,
) -> bool {
    // The defining shared-framework module catches unnamespaced framework
    // types; the name rule keeps hiding System.*/Microsoft.* types from app-folder
    // packages (for example Microsoft.Extensions.*).
    if let Some(path) = module_path.map(str::trim).filter(|path| !path.is_empty())
        && module_is_system(path, shared_root)
    {
        return true;
    }
    is_system_type_name(type_name)
}

#[derive(Default)]
struct TypeNodes<'a> {
    nodes: Vec<u32>,
    shallow_size_bytes: u64,
    paths: Vec<String>,
    path_candidates: usize,
    name: &'a str,
    is_system_type: bool,
}

/// Object graph addressed by dense `u32` indexes, with edges stored flat.
struct HeapGraph<'a> {
    objects: Vec<&'a HeapSnapshotObject>,
    offsets: Vec<usize>,
    targets: Vec<u32>,
}

impl<'a> HeapGraph<'a> {
    fn new(
        objects: &'a [HeapSnapshotObject],
        edges: &[HeapSnapshotEdge],
    ) -> (Self, HashMap<u64, u32>) {
        let mut index: HashMap<u64, u32> = HashMap::with_capacity(objects.len());
        let mut unique: Vec<&HeapSnapshotObject> = Vec::with_capacity(objects.len());
        for object in objects {
            match index.entry(object.address) {
                Entry::Vacant(entry) => {
                    entry.insert(unique.len() as u32);
                    unique.push(object);
                }
                Entry::Occupied(entry) => unique[*entry.get() as usize] = object,
            }
        }
        let resolved = || {
            edges
                .iter()
                .filter_map(|edge| Some((*index.get(&edge.from)?, *index.get(&edge.to)?)))
        };
        let mut offsets = vec![0usize; unique.len() + 1];
        for (from, _) in resolved() {
            offsets[from as usize + 1] += 1;
        }
        for position in 1..offsets.len() {
            offsets[position] += offsets[position - 1];
        }
        let mut next = offsets.clone();
        let mut targets = vec![0u32; offsets[unique.len()]];
        for (from, to) in resolved() {
            targets[next[from as usize]] = to;
            next[from as usize] += 1;
        }
        let graph = Self {
            objects: unique,
            offsets,
            targets,
        };
        (graph, index)
    }

    fn children(&self, node: u32) -> &[u32] {
        &self.targets[self.offsets[node as usize]..self.offsets[node as usize + 1]]
    }

    fn path_text(&self, node: u32, parents: &[u32], root_labels: &HashMap<u32, &str>) -> String {
        let mut chain = vec![node];
        let mut current = node;
        while parents[current as usize] != NO_NODE {
            current = parents[current as usize];
            chain.push(current);
        }
        let label = root_labels.get(&current).copied().unwrap_or("GCRoot");
        let mut path = format!("Root({label})");
        for &step in chain.iter().rev() {
            path.push_str(" -> ");
            path.push_str(&self.objects[step as usize].type_name);
        }
        path
    }
}

fn build_type_rows(
    objects: &[HeapSnapshotObject],
    edges: &[HeapSnapshotEdge],
    roots: &[HeapSnapshotRoot],
) -> (HashMap<String, StoredTypeRow>, u64, u64) {
    let (graph, index) = HeapGraph::new(objects, edges);
    let node_count = graph.objects.len();

    let mut types: BTreeMap<&str, TypeNodes> = BTreeMap::new();
    let mut total_heap_bytes: u64 = 0;
    for object in objects {
        total_heap_bytes = total_heap_bytes.saturating_add(object.size_bytes);
        let entry = types.entry(object.type_name.as_str()).or_default();
        entry.name = &object.type_name;
        entry.nodes.push(index[&object.address]);
        entry.shallow_size_bytes = entry.shallow_size_bytes.saturating_add(object.size_bytes);
        entry.is_system_type |= object.is_system_type;
    }

    // Breadth first from all roots: `order` doubles as the queue and lists
    // reachable objects from nearest to farthest.
    let mut parents = vec![NO_NODE; node_count];
    let mut reached = vec![false; node_count];
    let mut order: Vec<u32> = Vec::new();
    let mut root_labels: HashMap<u32, &str> = HashMap::new();
    for root in roots {
        let Some(&node) = index.get(&root.address) else {
            continue;
        };
        if std::mem::replace(&mut reached[node as usize], true) {
            continue;
        }
        let label = root.label.trim();
        root_labels.insert(node, if label.is_empty() { "GCRoot" } else { label });
        order.push(node);
    }
    let mut head = 0;
    while head < order.len() {
        let node = order[head];
        head += 1;
        for &child in graph.children(node) {
            if !std::mem::replace(&mut reached[child as usize], true) {
                parents[child as usize] = node;
                order.push(child);
            }
        }
    }

    for &node in &order {
        let name = graph.objects[node as usize].type_name.as_str();
        let Some(entry) = types.get_mut(name) else {
            continue;
        };
        if entry.paths.len() >= MAX_PATHS_PER_TYPE
            || entry.path_candidates >= MAX_PATH_CANDIDATES_PER_TYPE
        {
            continue;
        }
        entry.path_candidates += 1;
        let path = graph.path_text(node, &parents, &root_labels);
        if !entry.paths.contains(&path) {
            entry.paths.push(path);
        }
    }

    // Inclusive sizes, largest types first so the shared budget goes to them.
    let mut ordered: Vec<TypeNodes> = types.into_values().collect();
    ordered.sort_by(|left, right| {
        right
            .shallow_size_bytes
            .cmp(&left.shallow_size_bytes)
            .then_with(|| left.name.cmp(right.name))
    });
    let mut rows = HashMap::with_capacity(ordered.len());
    let mut visited_by = vec![0u32; node_count];
    let mut budget = MAX_TOTAL_TRAVERSAL_NODES;
    let mut stack: Vec<u32> = Vec::new();
    for (position, entry) in ordered.into_iter().enumerate() {
        // shortcut: a bounded walk per type; upgrade to SCC-based retained
        // sizes if partial results are common on large heaps.
        let mark = position as u32 + 1;
        let mut visited = 0usize;
        let mut inclusive_size_bytes: u64 = 0;
        let mut inclusive_is_partial = false;
        stack.clear();
        stack.extend_from_slice(&entry.nodes);
        while let Some(node) = stack.pop() {
            if visited_by[node as usize] == mark {
                continue;
            }
            if budget == 0 || visited >= MAX_INCLUSIVE_TRAVERSAL_NODES {
                inclusive_is_partial = true;
                break;
            }
            visited_by[node as usize] = mark;
            visited += 1;
            budget -= 1;
            inclusive_size_bytes =
                inclusive_size_bytes.saturating_add(graph.objects[node as usize].size_bytes);
            stack.extend(
                graph
                    .children(node)
                    .iter()
                    .filter(|&&child| visited_by[child as usize] != mark),
            );
        }
        rows.insert(
            entry.name.to_string(),
            StoredTypeRow {
                count: entry.nodes.len() as u64,
                shallow_size_bytes: entry.shallow_size_bytes,
                // Never report less than the type's own objects.
                inclusive_size_bytes: inclusive_size_bytes.max(entry.shallow_size_bytes),
                inclusive_is_partial,
                is_system_type: entry.is_system_type,
                paths_to_root: entry.paths,
            },
        );
    }
    (rows, objects.len() as u64, total_heap_bytes)
}

// ---------------------------------------------------------------------------
// Live GC heap snapshot capture
// ---------------------------------------------------------------------------

struct CapturedHeap {
    objects: Vec<HeapSnapshotObject>,
    edges: Vec<HeapSnapshotEdge>,
    roots: Vec<HeapSnapshotRoot>,
}

struct RawNode {
    address: u64,
    size: u64,
    type_id: u64,
    edge_count: usize,
}

fn read_utf16z_at(bytes: &[u8], start: usize) -> Option<(String, usize)> {
    let mut end = start;
    while end + 1 < bytes.len() {
        if bytes[end] == 0 && bytes[end + 1] == 0 {
            let units: Vec<u16> = bytes[start..end]
                .chunks_exact(2)
                .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
                .collect();
            return Some((String::from_utf16_lossy(&units), end + 2));
        }
        end += 2;
    }
    None
}

#[derive(Debug, Clone)]
struct BulkTypeEntry {
    name: String,
    module_id: u64,
}

fn parse_bulk_types(payload: &[u8], types: &mut HashMap<u64, BulkTypeEntry>) -> Result<(), String> {
    if payload.len() < 6 {
        return Err("truncated BulkType event".to_string());
    }
    let count = u32::from_le_bytes(payload[0..4].try_into().unwrap()) as usize;
    if count > 200_000 {
        return Err("unreasonable BulkType count".to_string());
    }
    let mut pos = 6usize; // skip Count + ClrInstanceID
    for _ in 0..count {
        if pos + 25 > payload.len() {
            return Err("truncated BulkType value".to_string());
        }
        let type_id = u64::from_le_bytes(payload[pos..pos + 8].try_into().unwrap());
        let module_id = u64::from_le_bytes(payload[pos + 8..pos + 16].try_into().unwrap());
        let _type_name_id = u32::from_le_bytes(payload[pos + 16..pos + 20].try_into().unwrap());
        let flags = i32::from_le_bytes(payload[pos + 20..pos + 24].try_into().unwrap());
        pos += 25; // includes CorElementType byte at +24
        let (mut name, after_name) = read_utf16z_at(payload, pos)
            .ok_or_else(|| "truncated BulkType type name".to_string())?;
        pos = after_name;
        if pos + 4 > payload.len() {
            return Err("truncated BulkType parameter count".to_string());
        }
        let type_parameter_count =
            i32::from_le_bytes(payload[pos..pos + 4].try_into().unwrap());
        pos += 4;
        if type_parameter_count < 0 || type_parameter_count > 256 {
            return Err("invalid BulkType parameter count".to_string());
        }
        let parameter_bytes = type_parameter_count as usize * 8;
        if pos + parameter_bytes > payload.len() {
            return Err("truncated BulkType type parameters".to_string());
        }
        pos += parameter_bytes;
        if flags & 0x8 != 0 && !name.ends_with("[]") {
            name.push_str("[]");
        }
        types.insert(type_id, BulkTypeEntry { name, module_id });
    }
    Ok(())
}

fn parse_module_event(payload: &[u8], modules: &mut HashMap<u64, String>) -> Result<(), String> {
    if payload.len() < 24 {
        return Err("truncated module event".to_string());
    }
    let module_id = u64::from_le_bytes(payload[0..8].try_into().unwrap());
    let (path, _) = read_utf16z_at(payload, 24)
        .ok_or_else(|| "truncated module event path".to_string())?;
    if !path.is_empty() {
        modules.insert(module_id, path);
    }
    Ok(())
}

fn parse_bulk_nodes(payload: &[u8], nodes: &mut Vec<RawNode>) -> Result<(), String> {
    if payload.len() < 10 {
        return Err("truncated GCBulkNode event".to_string());
    }
    let count = u32::from_le_bytes(payload[4..8].try_into().unwrap()) as usize;
    if count > 2_000_000 {
        return Err("unreasonable GCBulkNode count".to_string());
    }
    let needed = 10usize
        .checked_add(count.checked_mul(32).ok_or("GCBulkNode count overflow")?)
        .ok_or("GCBulkNode size overflow")?;
    if payload.len() < needed {
        return Err("truncated GCBulkNode entries".to_string());
    }
    let mut pos = 10usize;
    for _ in 0..count {
        let address = u64::from_le_bytes(payload[pos..pos + 8].try_into().unwrap());
        let size = u64::from_le_bytes(payload[pos + 8..pos + 16].try_into().unwrap());
        let type_id = u64::from_le_bytes(payload[pos + 16..pos + 24].try_into().unwrap());
        let edge_count = i64::from_le_bytes(payload[pos + 24..pos + 32].try_into().unwrap());
        if edge_count < 0 || edge_count > 100_000 {
            return Err("invalid GCBulkNode edge count".to_string());
        }
        nodes.push(RawNode {
            address,
            size,
            type_id,
            edge_count: edge_count as usize,
        });
        pos += 32;
    }
    Ok(())
}

fn parse_bulk_edges(payload: &[u8], edges: &mut Vec<u64>) -> Result<(), String> {
    if payload.len() < 10 {
        return Err("truncated GCBulkEdge event".to_string());
    }
    let count = u32::from_le_bytes(payload[4..8].try_into().unwrap()) as usize;
    if count > 4_000_000 {
        return Err("unreasonable GCBulkEdge count".to_string());
    }
    let needed = 10usize
        .checked_add(count.checked_mul(12).ok_or("GCBulkEdge count overflow")?)
        .ok_or("GCBulkEdge size overflow")?;
    if payload.len() < needed {
        return Err("truncated GCBulkEdge entries".to_string());
    }
    let mut pos = 10usize;
    for _ in 0..count {
        let target = u64::from_le_bytes(payload[pos..pos + 8].try_into().unwrap());
        edges.push(target);
        pos += 12; // 8-byte address + 4-byte referencing field
    }
    Ok(())
}

fn parse_bulk_root_edges(
    payload: &[u8],
    roots: &mut Vec<HeapSnapshotRoot>,
) -> Result<(), String> {
    if payload.len() < 10 {
        return Err("truncated GCBulkRootEdge event".to_string());
    }
    let count = u32::from_le_bytes(payload[4..8].try_into().unwrap()) as usize;
    if count > 2_000_000 {
        return Err("unreasonable GCBulkRootEdge count".to_string());
    }
    let needed = 10usize
        .checked_add(count.checked_mul(21).ok_or("GCBulkRootEdge count overflow")?)
        .ok_or("GCBulkRootEdge size overflow")?;
    if payload.len() < needed {
        return Err("truncated GCBulkRootEdge entries".to_string());
    }
    let mut pos = 10usize;
    for _ in 0..count {
        let address = u64::from_le_bytes(payload[pos..pos + 8].try_into().unwrap());
        let kind = payload[pos + 8];
        let label = match kind {
            0 => "Stack",
            1 => "Finalizer",
            2 => "Handle",
            _ => "GCRoot",
        };
        roots.push(HeapSnapshotRoot::new(address, label));
        pos += 21; // address + kind + flags(4) + root id(8)
    }
    Ok(())
}

fn parse_static_roots(
    payload: &[u8],
    roots: &mut Vec<HeapSnapshotRoot>,
) -> Result<(), String> {
    if payload.len() < 14 {
        return Ok(());
    }
    let count = u32::from_le_bytes(payload[0..4].try_into().unwrap()) as usize;
    if count > 1_000_000 {
        return Err("unreasonable GCBulkRootStaticVar count".to_string());
    }
    let mut pos = 14usize;
    for _ in 0..count {
        if pos + 28 > payload.len() {
            break;
        }
        let object_id = u64::from_le_bytes(payload[pos + 8..pos + 16].try_into().unwrap());
        pos += 28;
        let (_, after_name) = read_utf16z_at(payload, pos)
            .ok_or_else(|| "truncated static root field name".to_string())?;
        pos = after_name;
        roots.push(HeapSnapshotRoot::new(object_id, "Static"));
    }
    Ok(())
}

/// Makes the runtime forget which types it has already named, so the next heap
/// dump sends every `BulkType` name again. While another session keeps this
/// provider on (live telemetry), ending a dump does not reset that list and
/// later snapshots arrive without names (#995). Enabling a session without the
/// type keyword does. Best effort: a failure only costs the names.
fn reset_logged_types(socket_path: &Path) {
    let providers = [EventPipeProviderConfig::new(
        "Microsoft-Windows-DotNETRuntime",
        GC_KEYWORD,
        5,
        "",
    )];
    if let Ok((_stream, session_id)) =
        connect_and_start_eventpipe(socket_path, &providers, 1, false, Duration::from_secs(2))
    {
        let _ = send_stop_tracing(socket_path, session_id);
    }
}

fn capture_live_heap(pid: u32) -> Result<CapturedHeap, String> {
    let providers = vec![EventPipeProviderConfig::new(
        "Microsoft-Windows-DotNETRuntime",
        GC_HEAP_SNAPSHOT_KEYWORDS,
        5,
        "",
    )];
    if let Some(socket_path) = find_live_diagnostic_socket(pid) {
        reset_logged_types(&socket_path);
    }
    let (mut stream, session_id, socket_path) = connect_and_start_eventpipe_for_pid(
        pid,
        &providers,
        512,
        true,
        Duration::from_secs(2),
    )?;
    let _ = stream.set_read_timeout(Some(Duration::from_millis(200)));

    let mut parser = NettraceStreamParser::new();
    let mut types: HashMap<u64, BulkTypeEntry> = HashMap::new();
    let mut modules: HashMap<u64, String> = HashMap::new();
    let mut nodes: Vec<RawNode> = Vec::new();
    let mut raw_edges: Vec<u64> = Vec::new();
    let mut roots: Vec<HeapSnapshotRoot> = Vec::new();
    let mut saw_nodes = false;
    let mut complete = false;
    let started = Instant::now();
    let mut buffer = [0u8; 32_768];
    let mut read_error: Option<String> = None;

    while !complete && started.elapsed() < SNAPSHOT_TIMEOUT {
        match stream.read(&mut buffer) {
            Ok(0) => break,
            Ok(count) => match parser.push(&buffer[..count]) {
                Ok(events) => {
                    for event in events {
                        let Some(metadata) = parser.metadata().get(&event.metadata_id) else {
                            continue;
                        };
                        if metadata.provider != "Microsoft-Windows-DotNETRuntime" {
                            continue;
                        }
                        let result = match metadata.event_id {
                            15 => parse_bulk_types(&event.payload, &mut types),
                            16 => parse_bulk_root_edges(&event.payload, &mut roots),
                            18 => {
                                saw_nodes = true;
                                parse_bulk_nodes(&event.payload, &mut nodes)
                            }
                            19 => parse_bulk_edges(&event.payload, &mut raw_edges),
                            38 => parse_static_roots(&event.payload, &mut roots),
                            _ => Ok(()),
                        };
                        if let Err(error) = result {
                            read_error = Some(error);
                            break;
                        }
                        if metadata.event_id == 2 && saw_nodes {
                            complete = true;
                            break;
                        }
                    }
                }
                Err(error) => {
                    read_error = Some(error);
                    break;
                }
            },
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) => {}
            Err(error) => {
                read_error = Some(format!("failed reading heap trace stream: {error}"));
                break;
            }
        }
        if read_error.is_some() {
            break;
        }
    }

    let _ = send_stop_tracing(&socket_path, session_id);
    // Drain tail blocks and EventPipe rundown. Requesting rundown makes the
    // runtime report the path of every loaded module, keyed by the same
    // ModuleID that BulkType carries, so type classification uses the defining
    // module instead of guessing from unnamespaced type names.
    let drain_started = Instant::now();
    let _ = stream.set_read_timeout(Some(Duration::from_millis(50)));
    let mut rundown_complete = false;
    while !rundown_complete && drain_started.elapsed() < RUNDOWN_DRAIN_TIMEOUT {
        match stream.read(&mut buffer) {
            Ok(0) => break,
            Ok(count) => {
                if let Ok(events) = parser.push(&buffer[..count]) {
                    for event in events {
                        let Some(metadata) = parser.metadata().get(&event.metadata_id) else {
                            continue;
                        };
                        match metadata.provider.as_str() {
                            "Microsoft-Windows-DotNETRuntime" => {
                                let _ = match metadata.event_id {
                                    15 => parse_bulk_types(&event.payload, &mut types),
                                    16 => parse_bulk_root_edges(&event.payload, &mut roots),
                                    18 => parse_bulk_nodes(&event.payload, &mut nodes),
                                    19 => parse_bulk_edges(&event.payload, &mut raw_edges),
                                    38 => parse_static_roots(&event.payload, &mut roots),
                                    149 | 150 | 152 | 153 => {
                                        parse_module_event(&event.payload, &mut modules)
                                    }
                                    _ => Ok(()),
                                };
                            }
                            "Microsoft-Windows-DotNETRuntimeRundown" => {
                                match metadata.event_id {
                                    146 => rundown_complete = true,
                                    // ModuleDCStart/ModuleDCEnd (153/154) share the
                                    // ModuleID + path prefix. Event 152 is the
                                    // domain-module template with a different layout.
                                    153 | 154 => {
                                        let _ = parse_module_event(&event.payload, &mut modules);
                                    }
                                    _ => {}
                                }
                            }
                            _ => {}
                        }
                    }
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                if rundown_complete {
                    break;
                }
            }
            Err(_) => break,
        }
    }
    drop(stream);

    if let Some(error) = read_error {
        return Err(format!("Failed to parse managed heap dump: {error}"));
    }
    if nodes.is_empty() {
        return Err(if complete {
            "The runtime finished a GC but no managed heap node events were received.".to_string()
        } else {
            format!(
                "Timed out after {}s waiting for managed heap snapshot events.",
                SNAPSHOT_TIMEOUT.as_secs()
            )
        });
    }

    let shared_root = framework_shared_root(&modules);
    let objects: Vec<HeapSnapshotObject> = nodes
        .iter()
        .map(|node| match types.get(&node.type_id) {
            Some(entry) => {
                let module_path = modules.get(&entry.module_id).map(String::as_str);
                let is_system_type =
                    is_system_type_with_module(&entry.name, module_path, shared_root.as_deref());
                HeapSnapshotObject::new_with_system_type(
                    node.address,
                    entry.name.clone(),
                    node.size,
                    is_system_type,
                )
            }
            None => HeapSnapshotObject::new(
                node.address,
                format!("Type#0x{:x}", node.type_id),
                node.size,
            ),
        })
        .collect();

    let mut edges = Vec::new();
    let mut edge_cursor = 0usize;
    for node in &nodes {
        for _ in 0..node.edge_count {
            let Some(&target) = raw_edges.get(edge_cursor) else {
                break;
            };
            edge_cursor += 1;
            edges.push(HeapSnapshotEdge::new(node.address, target));
        }
        if edge_cursor >= raw_edges.len() {
            // Remaining nodes have zero edges or missing edge payload; keep
            // parsed objects rather than fabricating edges.
            continue;
        }
    }

    Ok(CapturedHeap {
        objects,
        edges,
        roots,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shared_framework_module_paths_classify_unnamespaced_types() {
        let mut modules = HashMap::new();
        modules.insert(
            1,
            "/usr/local/share/dotnet/shared/Microsoft.NETCore.App/10.0.13/System.Private.CoreLib.dll"
                .to_string(),
        );
        modules.insert(2, "/private/tmp/app/bin/Release/net10.0/App.dll".to_string());
        let root = framework_shared_root(&modules).expect("shared framework root");
        assert_eq!(root, "/usr/local/share/dotnet/shared/");
        let framework = modules.get(&1).map(String::as_str);
        let app = modules.get(&2).map(String::as_str);
        for name in [
            "RuntimeTypeCache",
            "OverrideEventProvider",
            "Slot[System.Object][]",
            "Entry[System.Int32,System.Diagnostics.Tracing.EventSource+EventMetadata][]",
            "System.String",
        ] {
            assert!(
                is_system_type_with_module(name, framework, Some(&root)),
                "{name} should be classified as framework"
            );
        }
        for name in [
            "GlobalThing",
            "GlobalThing[]",
            "Box`1[System.Int32]",
        ] {
            assert!(
                !is_system_type_with_module(name, app, Some(&root)),
                "{name} should stay visible from an app module"
            );
        }
        for name in [
            "System.AppOwnedType",
            "Microsoft.Extensions.DependencyInjection.ServiceProvider",
        ] {
            assert!(
                is_system_type_with_module(name, app, Some(&root)),
                "{name} should stay hidden by the name rule from an app module"
            );
        }
        assert!(
            !is_system_type_with_module("<>c__DisplayClass3_0", app, Some(&root)),
            "an app closure type must stay visible"
        );

        let hook = Some("/private/tmp/mink/hot-reload/MinkHotReloadHook.dll");
        for name in ["StartupHook", "<>c__DisplayClass2_0"] {
            assert!(
                is_system_type_with_module(name, hook, Some(&root)),
                "{name} from MinkHotReloadHook.dll must be hidden"
            );
        }
        let app_folder_hook = Some("/private/tmp/app/MinkHotReloadHook.dll");
        assert!(is_system_type_with_module(
            "<>c__DisplayClass2_0",
            app_folder_hook,
            Some(&root)
        ));
        assert!(!is_system_type_with_module(
            "<>c__DisplayClass2_0",
            app,
            Some(&root)
        ));

        let mut windows = HashMap::new();
        windows.insert(
            7,
            r"C:\Program Files\dotnet\shared\Microsoft.NETCore.App\10.0.0\System.Private.CoreLib.dll"
                .to_string(),
        );
        let windows_root = framework_shared_root(&windows).expect("windows shared root");
        assert_eq!(windows_root, "c:/program files/dotnet/shared/");
        assert!(is_system_type_with_module(
            "RuntimeTypeCache",
            windows.get(&7).map(String::as_str),
            Some(&windows_root)
        ));
    }

    #[test]
    fn parsed_heap_hide_system_types_uses_object_classification() {
        let manager = MemorySnapshotManager::new();
        let objects = vec![
            HeapSnapshotObject::new_with_system_type(0x1000, "RuntimeTypeCache", 8, true),
            HeapSnapshotObject::new_with_system_type(
                0x1001,
                "Entry[System.Int32,System.Object][]",
                8,
                true,
            ),
            HeapSnapshotObject::new_with_system_type(0x1002, "Box`1[System.Int32]", 8, false),
            HeapSnapshotObject::new_with_system_type(0x1003, "GlobalThing[]", 8, false),
        ];
        let snapshot =
            manager.record_parsed_heap_snapshot(1, 42, 0, objects, Vec::new(), Vec::new());
        let hidden = manager.compare_snapshots(1, snapshot.snapshot_id, None, None, true);
        let names: Vec<&str> = hidden.rows.iter().map(|row| row.type_name.as_str()).collect();
        assert_eq!(names, vec!["Box`1[System.Int32]", "GlobalThing[]"]);
        assert!(hidden.rows.iter().all(|row| !row.is_system_type));
    }
}
