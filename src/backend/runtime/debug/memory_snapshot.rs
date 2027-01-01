//! Managed memory snapshots, heap type tables, and diffs (#252, Wave 1C).
//!
//! Live captures use the EventPipe GC heap dump events over the pure-Rust
//! diagnostic IPC client. When capture fails or the target is inaccessible
//! the manager records an honest failed snapshot (never fabricated rows).

use std::path::Path;
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::io::Read;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::debug::diagnostics_ipc::{
    EventPipeProviderConfig, NettraceStreamParser, connect_and_start_eventpipe,
    find_diagnostic_socket, send_stop_tracing,
};
use crate::debug::model::{
    MemoryHeapTypeRow, MemorySnapshotComparison, MemorySnapshotSummary,
};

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
const MAX_PATHS_PER_TYPE: usize = 5;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeapSnapshotObject {
    pub address: u64,
    pub type_name: String,
    pub size_bytes: u64,
}

impl HeapSnapshotObject {
    pub fn new(address: u64, type_name: impl Into<String>, size_bytes: u64) -> Self {
        Self {
            address,
            type_name: type_name.into(),
            size_bytes,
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
}

/// Manages managed heap snapshots per debug session (#252).
pub struct MemorySnapshotManager {
    sessions: Mutex<HashMap<u64, SessionSnapshots>>,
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
        }
    }

    /// Captures an on-demand managed GC heap snapshot from a live process.
    pub fn take_snapshot(
        &self,
        session_id: u64,
        pid: u32,
        relative_ms: u64,
    ) -> MemorySnapshotSummary {
        match capture_live_heap(pid) {
            Ok(captured) => self.record_complete_internal(
                session_id,
                pid as u64,
                relative_ms,
                captured.objects,
                captured.edges,
                captured.roots,
            ),
            Err(error) => self.record_failed_internal(
                session_id,
                pid as u64,
                relative_ms,
                error,
            ),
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
        let session = sessions.entry(session_id).or_insert_with(|| SessionSnapshots {
            next_snapshot_id: 1,
            snapshots: Vec::new(),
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
        let summary = MemorySnapshotSummary {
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
        };
        session.snapshots.push(SnapshotRecord {
            summary: summary.clone(),
            process_identity,
            rows,
        });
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
        let sessions = self.sessions.lock().unwrap();
        let Some(session) = sessions.get(&session_id) else {
            return error_result(format!(
                "No memory snapshots exist for session {session_id}."
            ));
        };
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
            for name in baseline.rows.keys() {
                if !type_names.contains(name) {
                    type_names.push(name.clone());
                }
            }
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
            let baseline_count = baseline_row.map(|row| row.count).unwrap_or(0);
            let baseline_shallow = baseline_row
                .map(|row| row.shallow_size_bytes)
                .unwrap_or(0);
            let is_new_type = current_count > 0 && baseline_row.is_none();
            rows.push(MemoryHeapTypeRow {
                type_name,
                count: current_count,
                shallow_size_bytes: current_shallow,
                inclusive_size_bytes: current_inclusive,
                count_diff: current_count as i64 - baseline_count as i64,
                size_diff: current_shallow as i64 - baseline_shallow as i64,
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

fn build_type_rows(
    objects: &[HeapSnapshotObject],
    edges: &[HeapSnapshotEdge],
    roots: &[HeapSnapshotRoot],
) -> (HashMap<String, StoredTypeRow>, u64, u64) {
    let mut object_map: HashMap<u64, (&HeapSnapshotObject, &str)> = HashMap::new();
    let mut buckets: BTreeMap<String, Vec<u64>> = BTreeMap::new();
    let mut shallow_by_type: HashMap<String, u64> = HashMap::new();
    let mut total_heap_bytes: u64 = 0;
    for object in objects {
        total_heap_bytes = total_heap_bytes.saturating_add(object.size_bytes);
        object_map.insert(object.address, (object, object.type_name.as_str()));
        buckets
            .entry(object.type_name.clone())
            .or_default()
            .push(object.address);
        let shallow = shallow_by_type.entry(object.type_name.clone()).or_insert(0);
        *shallow = shallow.saturating_add(object.size_bytes);
    }

    let mut outgoing: HashMap<u64, Vec<u64>> = HashMap::new();
    for edge in edges {
        if object_map.contains_key(&edge.from) && object_map.contains_key(&edge.to) {
            outgoing.entry(edge.from).or_default().push(edge.to);
        }
    }

    // Shortest paths from any root to each reachable object (BFS).
    let mut path_by_address: HashMap<u64, String> = HashMap::new();
    let mut queue: VecDeque<u64> = VecDeque::new();
    for root in roots {
        let Some((_, type_name)) = object_map.get(&root.address) else {
            continue;
        };
        if path_by_address.contains_key(&root.address) {
            continue;
        }
        let label = if root.label.trim().is_empty() {
            "GCRoot"
        } else {
            root.label.trim()
        };
        let path = format!("Root({label}) -> {type_name}");
        path_by_address.insert(root.address, path);
        queue.push_back(root.address);
    }
    while let Some(address) = queue.pop_front() {
        let Some(base_path) = path_by_address.get(&address).cloned() else {
            continue;
        };
        let Some(children) = outgoing.get(&address) else {
            continue;
        };
        for &child in children {
            if path_by_address.contains_key(&child) {
                continue;
            }
            let Some((_, child_type)) = object_map.get(&child) else {
                continue;
            };
            let path = format!("{base_path} -> {child_type}");
            path_by_address.insert(child, path);
            queue.push_back(child);
        }
    }

    let mut rows = HashMap::new();
    for (type_name, addresses) in buckets {
        // shortcut: inclusive size walks reachable objects per type with a
        // bounded traversal (100k nodes); upgrade to SCC-based retained sizes
        // if very large production heaps make this too expensive.
        let mut visited: HashSet<u64> = HashSet::new();
        let mut stack: Vec<u64> = addresses.clone();
        let mut inclusive_size_bytes: u64 = 0;
        while let Some(address) = stack.pop() {
            if visited.len() >= MAX_INCLUSIVE_TRAVERSAL_NODES {
                break;
            }
            if !visited.insert(address) {
                continue;
            }
            let Some((object, _)) = object_map.get(&address) else {
                continue;
            };
            inclusive_size_bytes = inclusive_size_bytes.saturating_add(object.size_bytes);
            if let Some(children) = outgoing.get(&address) {
                for &child in children {
                    if !visited.contains(&child) {
                        stack.push(child);
                    }
                }
            }
        }
        let mut paths: Vec<String> = addresses
            .iter()
            .filter_map(|address| path_by_address.get(address).cloned())
            .collect();
        paths.sort_by(|left, right| left.len().cmp(&right.len()).then_with(|| left.cmp(right)));
        paths.dedup();
        paths.truncate(MAX_PATHS_PER_TYPE);
        let count = addresses.len() as u64;
        let shallow_size_bytes = shallow_by_type.get(&type_name).copied().unwrap_or(0);
        rows.insert(
            type_name.clone(),
            StoredTypeRow {
                count,
                shallow_size_bytes,
                inclusive_size_bytes,
                is_system_type: is_system_type_name(&type_name),
                paths_to_root: paths,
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

fn parse_bulk_types(payload: &[u8], types: &mut HashMap<u64, String>) -> Result<(), String> {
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
        let _module_id = u64::from_le_bytes(payload[pos + 8..pos + 16].try_into().unwrap());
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
        types.insert(type_id, name);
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
    let socket_path = find_diagnostic_socket(pid).ok_or_else(|| {
        format!(
            "Diagnostic socket not found for process {pid}; the process may not be a .NET runtime or may have exited."
        )
    })?;
    let providers = vec![EventPipeProviderConfig::new(
        "Microsoft-Windows-DotNETRuntime",
        GC_HEAP_SNAPSHOT_KEYWORDS,
        5,
        "",
    )];
    reset_logged_types(&socket_path);
    let (mut stream, session_id) = connect_and_start_eventpipe(
        &socket_path,
        &providers,
        512,
        false,
        Duration::from_secs(2),
    )?;
    let _ = stream.set_read_timeout(Some(Duration::from_millis(200)));

    let mut parser = NettraceStreamParser::new();
    let mut types: HashMap<u64, String> = HashMap::new();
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
    // Drain any already-buffered tail blocks (best effort, bounded).
    let drain_started = Instant::now();
    let _ = stream.set_read_timeout(Some(Duration::from_millis(50)));
    while drain_started.elapsed() < Duration::from_millis(300) {
        match stream.read(&mut buffer) {
            Ok(0) => break,
            Ok(count) => {
                if let Ok(events) = parser.push(&buffer[..count]) {
                    for event in events {
                        let Some(metadata) = parser.metadata().get(&event.metadata_id) else {
                            continue;
                        };
                        if metadata.provider != "Microsoft-Windows-DotNETRuntime" {
                            continue;
                        }
                        let _ = match metadata.event_id {
                            15 => parse_bulk_types(&event.payload, &mut types),
                            16 => parse_bulk_root_edges(&event.payload, &mut roots),
                            18 => parse_bulk_nodes(&event.payload, &mut nodes),
                            19 => parse_bulk_edges(&event.payload, &mut raw_edges),
                            38 => parse_static_roots(&event.payload, &mut roots),
                            _ => Ok(()),
                        };
                    }
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                if complete {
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

    let objects: Vec<HeapSnapshotObject> = nodes
        .iter()
        .map(|node| {
            let type_name = types
                .get(&node.type_id)
                .cloned()
                .unwrap_or_else(|| format!("Type#0x{:x}", node.type_id));
            HeapSnapshotObject::new(node.address, type_name, node.size)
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
