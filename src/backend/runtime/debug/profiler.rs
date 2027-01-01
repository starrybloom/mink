//! CPU Usage sampled hot paths and call tree (#251, Wave 1C).
//!
//! Recording is opt-in per session (`start_recording`) so normal stepping has
//! zero profiling overhead. Samples are captured from `SampleProfiler` over
//! `EventPipe` and symbolised from `MethodLoadVerbose` / `MethodDCStartVerbose`
//! + `ModuleLoad` metadata.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::io::Read;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crate::debug::diagnostics_ipc::{
    EventPipeProviderConfig, NettraceHeader, NettraceStreamParser,
    connect_and_start_eventpipe_for_pid, send_stop_tracing,
};
use crate::debug::model::{CpuProfileNode, CpuProfileSnapshot};

pub const DEFAULT_MAX_CPU_SAMPLES: usize = 120_000;
pub const UNRESOLVED_FRAME_LABEL: &str = "[Unresolved / External Frame]";

const SAMPLE_PROFILER_PROVIDER: &str = "Microsoft-DotNETCore-SampleProfiler";
const DOTNET_RUNTIME_PROVIDER: &str = "Microsoft-Windows-DotNETRuntime";
/// Maximum skew accepted between the trace header wall-clock start and the
/// recording start before falling back to the local tracing start time.
const MAX_TRACE_START_SKEW_MS: u64 = 60_000;

fn recording_time_offset_ms(
    header: Option<&NettraceHeader>,
    session_origin_ms: u64,
    tracing_started_ms: u64,
) -> u64 {
    let fallback = tracing_started_ms.saturating_sub(session_origin_ms);
    let Some(start) = header.and_then(|header| header.start_time_unix_ms) else {
        return fallback;
    };
    if start < session_origin_ms || start.abs_diff(tracing_started_ms) > MAX_TRACE_START_SKEW_MS {
        return fallback;
    }
    start.saturating_sub(session_origin_ms)
}

/// One raw frame captured for a sample. Frames are ordered leaf-first (the
/// sampled instruction is `frames[0]`, callers follow outward).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawProfileFrame {
    pub function_name: String,
    pub module_name: String,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
    pub is_unresolved: bool,
    /// Instruction pointer when captured from EventPipe; lets late symbol
    /// updates (rundown) resolve earlier samples.
    pub address: Option<u64>,
}

impl RawProfileFrame {
    pub fn resolved(
        function_name: impl Into<String>,
        module_name: impl Into<String>,
    ) -> Self {
        Self {
            function_name: function_name.into(),
            module_name: module_name.into(),
            source_file: None,
            source_line: None,
            is_unresolved: false,
            address: None,
        }
    }

    pub fn unresolved(address: Option<u64>) -> Self {
        Self {
            function_name: UNRESOLVED_FRAME_LABEL.to_string(),
            module_name: address
                .map(|ip| format!("0x{ip:x}"))
                .unwrap_or_else(|| "0x0".to_string()),
            source_file: None,
            source_line: None,
            is_unresolved: true,
            address,
        }
    }
}

/// One raw CPU sample used by the call-tree aggregator.
#[derive(Debug, Clone, PartialEq)]
pub struct RawCpuSample {
    pub relative_ms: u64,
    pub duration_ms: f64,
    pub frames: Vec<RawProfileFrame>,
}

impl RawCpuSample {
    pub fn new(relative_ms: u64, duration_ms: f64, frames: Vec<RawProfileFrame>) -> Self {
        Self {
            relative_ms,
            duration_ms,
            frames,
        }
    }
}

#[derive(Clone)]
struct MethodSymbol {
    start: u64,
    end: u64,
    namespace: String,
    name: String,
    module_id: u64,
}

impl MethodSymbol {
    fn function_name(&self) -> String {
        if self.namespace.is_empty() {
            self.name.clone()
        } else {
            format!("{}.{}", self.namespace, self.name)
        }
    }
}

struct ActiveProfiler {
    stop: Arc<AtomicBool>,
    stop_tracing_sent: Arc<AtomicBool>,
    eventpipe_session_id: Arc<Mutex<Option<u64>>>,
    socket_path: Option<PathBuf>,
    thread: Option<JoinHandle<()>>,
}

struct ProfilerState {
    samples: HashMap<u64, VecDeque<RawCpuSample>>,
    active: HashMap<u64, ActiveProfiler>,
    starting: HashMap<u64, Arc<AtomicBool>>,
    evicted: HashSet<u64>,
}

struct ProfilerInner {
    max_samples: usize,
    state: Mutex<ProfilerState>,
}

impl ProfilerInner {
    fn new(max_samples: usize) -> Self {
        Self {
            max_samples: max_samples.max(1),
            state: Mutex::new(ProfilerState {
                samples: HashMap::new(),
                active: HashMap::new(),
                starting: HashMap::new(),
                evicted: HashSet::new(),
            }),
        }
    }

    fn push_sample(&self, session_id: u64, sample: RawCpuSample) {
        let mut state = self.state.lock().unwrap();
        if state.evicted.contains(&session_id) {
            return;
        }
        let ring = state.samples.entry(session_id).or_default();
        ring.push_back(sample);
        while ring.len() > self.max_samples {
            ring.pop_front();
        }
    }
}

/// CPU profiler with opt-in per-session recording and call-tree aggregation.
pub struct CpuProfiler {
    inner: Arc<ProfilerInner>,
}

impl Default for CpuProfiler {
    fn default() -> Self {
        Self::new()
    }
}

impl CpuProfiler {
    pub fn new() -> Self {
        Self::with_capacity(DEFAULT_MAX_CPU_SAMPLES)
    }

    pub fn with_capacity(max_samples: usize) -> Self {
        Self {
            inner: Arc::new(ProfilerInner::new(max_samples)),
        }
    }

    pub fn max_samples(&self) -> usize {
        self.inner.max_samples
    }

    /// Starts opt-in recording for `session_id`. Caller must stop or detach the
    /// session through `stop_recording` (which joins the capture thread).
    pub fn start_recording(&self, session_id: u64, pid: u32) -> Result<(), String> {
        self.start_recording_with_origin(session_id, pid, crate::debug::history::now_ms())
    }

    /// Starts recording using the shared session timeline origin so samples are
    /// stored in session-relative milliseconds.
    pub fn start_recording_with_origin(
        &self,
        session_id: u64,
        pid: u32,
        session_origin_ms: u64,
    ) -> Result<(), String> {
        if pid == 0 {
            return Err("invalid process id".to_string());
        }
        let stop = Arc::new(AtomicBool::new(false));
        {
            let mut state = self.inner.state.lock().unwrap();
            if state.evicted.contains(&session_id) {
                return Err("The debug session is no longer available.".to_string());
            }
            if state.active.contains_key(&session_id) || state.starting.contains_key(&session_id) {
                return Ok(());
            }
            state.starting.insert(session_id, Arc::clone(&stop));
            state.samples.insert(session_id, VecDeque::new());
        }
        let tracing_started_ms = crate::debug::history::now_ms();
        let providers = vec![
            EventPipeProviderConfig::new(SAMPLE_PROFILER_PROVIDER, 0, 4, ""),
            EventPipeProviderConfig::new(
                DOTNET_RUNTIME_PROVIDER,
                0x10 | 0x08 | 0x20000 | 0x40000000,
                5,
                "",
            ),
        ];
        let (stream, ep_session, socket_path) = match connect_and_start_eventpipe_for_pid(
            pid,
            &providers,
            64,
            true,
            Duration::from_secs(2),
        ) {
            Ok(connected) => connected,
            Err(error) => {
                let mut state = self.inner.state.lock().unwrap();
                if state
                    .starting
                    .get(&session_id)
                    .is_some_and(|flag| Arc::ptr_eq(flag, &stop))
                {
                    state.starting.remove(&session_id);
                }
                return Err(error);
            }
        };
        let stop_tracing_sent = Arc::new(AtomicBool::new(false));
        let eventpipe_session_id = Arc::new(Mutex::new(Some(ep_session)));
        let cancelled = {
            let mut state = self.inner.state.lock().unwrap();
            let still_starting = !state.evicted.contains(&session_id)
                && !stop.load(Ordering::Relaxed)
                && state
                    .starting
                    .get(&session_id)
                    .is_some_and(|flag| Arc::ptr_eq(flag, &stop));
            if !still_starting {
                if state
                    .starting
                    .get(&session_id)
                    .is_some_and(|flag| Arc::ptr_eq(flag, &stop))
                {
                    state.starting.remove(&session_id);
                }
                true
            } else {
                let inner = Arc::clone(&self.inner);
                let thread_stop = Arc::clone(&stop);
                let thread_sent = Arc::clone(&stop_tracing_sent);
                let thread_ep = Arc::clone(&eventpipe_session_id);
                let thread_socket = socket_path.clone();
                let handle = match thread::Builder::new()
                    .name(format!("mink-cpu-profiler-{session_id}"))
                    .spawn(move || {
                        profiler_loop(
                            inner,
                            session_id,
                            thread_stop,
                            thread_sent,
                            thread_ep,
                            thread_socket,
                            stream,
                            tracing_started_ms,
                            session_origin_ms,
                        );
                    }) {
                    Ok(handle) => handle,
                    Err(error) => {
                        state.starting.remove(&session_id);
                        drop(state);
                        let _ = send_stop_tracing(&socket_path, ep_session);
                        return Err(format!("failed to spawn CPU profiler thread: {error}"));
                    }
                };
                state.starting.remove(&session_id);
                state.active.insert(
                    session_id,
                    ActiveProfiler {
                        stop,
                        stop_tracing_sent,
                        eventpipe_session_id,
                        socket_path: Some(socket_path.clone()),
                        thread: Some(handle),
                    },
                );
                false
            }
        };
        if cancelled {
            let _ = send_stop_tracing(&socket_path, ep_session);
            return Err("CPU profiling start was cancelled before recording began.".to_string());
        }
        Ok(())
    }

    /// Stops recording, sends `StopTracing`, drains rundown symbols and joins
    /// the capture thread. Never signals the target process.
    pub fn stop_recording(&self, session_id: u64) {
        let active = {
            let mut state = self.inner.state.lock().unwrap();
            if let Some(stop) = state.starting.remove(&session_id) {
                stop.store(true, Ordering::Relaxed);
            }
            state.active.remove(&session_id)
        };
        let Some(active) = active else {
            return;
        };
        active.stop.store(true, Ordering::Relaxed);
        if let Some(thread) = active.thread {
            let _ = thread.join();
        }
        if !active.stop_tracing_sent.swap(true, Ordering::SeqCst)
            && let (Some(socket_path), Some(ep_session)) = (
                active.socket_path.as_deref(),
                *active.eventpipe_session_id.lock().unwrap(),
            )
        {
            let _ = send_stop_tracing(socket_path, ep_session);
        }
    }

    pub fn is_recording(&self, session_id: u64) -> bool {
        self.inner
            .state
            .lock()
            .unwrap()
            .active
            .contains_key(&session_id)
    }

    pub fn record_sample(&self, session_id: u64, sample: RawCpuSample) {
        self.inner.push_sample(session_id, sample);
    }

    pub fn record_sample_frames(
        &self,
        session_id: u64,
        relative_ms: u64,
        duration_ms: f64,
        frames: Vec<RawProfileFrame>,
    ) {
        self.inner
            .push_sample(session_id, RawCpuSample::new(relative_ms, duration_ms, frames));
    }

    /// Releases the session and refuses late samples from it.
    pub fn evict_session(&self, session_id: u64) {
        self.inner.state.lock().unwrap().evicted.insert(session_id);
        self.clear_session(session_id);
    }

    pub fn clear_session(&self, session_id: u64) {
        self.stop_recording(session_id);
        let mut state = self.inner.state.lock().unwrap();
        state.samples.remove(&session_id);
    }

    /// Aggregates samples strictly inside `[range_start_ms, range_end_ms]`,
    /// recalculating inclusive and self CPU milliseconds and percentages for
    /// that range.
    pub fn build_snapshot(
        &self,
        session_id: u64,
        range_start_ms: u64,
        range_end_ms: u64,
        just_my_code: bool,
        show_external_code: bool,
        source_resolver: &dyn Fn(&str, &str) -> Option<(Option<String>, Option<u32>)>,
    ) -> CpuProfileSnapshot {
        let (samples, is_recording) = {
            let state = self.inner.state.lock().unwrap();
            let samples: Vec<RawCpuSample> = if range_start_ms <= range_end_ms {
                state
                    .samples
                    .get(&session_id)
                    .map(|ring| {
                        ring.iter()
                            .filter(|sample| {
                                sample.relative_ms >= range_start_ms
                                    && sample.relative_ms <= range_end_ms
                            })
                            .cloned()
                            .collect()
                    })
                    .unwrap_or_default()
            } else {
                Vec::new()
            };
            (samples, state.active.contains_key(&session_id))
        };

        let total_samples = samples.len() as u64;
        let total_duration_ms: f64 = samples
            .iter()
            .map(|sample| {
                if sample.duration_ms.is_finite() && sample.duration_ms > 0.0 {
                    sample.duration_ms
                } else {
                    0.0
                }
            })
            .sum();

        let mut nodes: Vec<NodeAccum> = Vec::new();
        let mut root_indices: Vec<usize> = Vec::new();
        let mut root_lookup: HashMap<NodeKey, usize> = HashMap::new();
        let mut resolver_cache: HashMap<(String, String), Option<(Option<String>, Option<u32>)>> =
            HashMap::new();

        for sample in &samples {
            let duration = if sample.duration_ms.is_finite() && sample.duration_ms > 0.0 {
                sample.duration_ms
            } else {
                0.0
            };
            let root_to_leaf: Vec<&RawProfileFrame> = sample.frames.iter().rev().collect();
            let kept: Vec<&RawProfileFrame> = root_to_leaf
                .into_iter()
                .filter(|frame| {
                    let external = is_external_module(&frame.module_name)
                        || is_external_function(&frame.function_name);
                    if just_my_code {
                        !(external || frame.is_unresolved)
                    } else if !show_external_code {
                        !external
                    } else {
                        true
                    }
                })
                .collect();
            if kept.is_empty() {
                continue;
            }
            let mut parent: Option<usize> = None;
            let kept_len = kept.len();
            for (frame_index, frame) in kept.into_iter().enumerate() {
                let external = is_external_module(&frame.module_name)
                    || is_external_function(&frame.function_name);
                let mut source_file = frame.source_file.clone();
                let mut source_line = frame.source_line;
                if source_file.is_none() || source_line.is_none() {
                    let cache_key = (frame.module_name.clone(), frame.function_name.clone());
                    let resolved = resolver_cache
                        .entry(cache_key)
                        .or_insert_with(|| {
                            source_resolver(&frame.module_name, &frame.function_name)
                        });
                    if let Some((resolved_file, resolved_line)) = resolved {
                        if source_file.is_none() {
                            source_file = resolved_file.clone();
                        }
                        if source_line.is_none() {
                            source_line = *resolved_line;
                        }
                    }
                }
                let key = NodeKey {
                    function_name: frame.function_name.clone(),
                    module_name: frame.module_name.clone(),
                    is_external_code: external,
                    is_unresolved: frame.is_unresolved,
                };
                let node_index = match parent {
                    None => {
                        if let Some(&index) = root_lookup.get(&key) {
                            index
                        } else {
                            let index = nodes.len();
                            nodes.push(NodeAccum {
                                key: key.clone(),
                                source_file: source_file.clone(),
                                source_line,
                                total_ms: 0.0,
                                self_ms: 0.0,
                                children: Vec::new(),
                                child_lookup: HashMap::new(),
                            });
                            root_indices.push(index);
                            root_lookup.insert(key, index);
                            index
                        }
                    }
                    Some(parent_index) => {
                        if let Some(&index) = nodes[parent_index].child_lookup.get(&key) {
                            index
                        } else {
                            let index = nodes.len();
                            nodes.push(NodeAccum {
                                key: key.clone(),
                                source_file: source_file.clone(),
                                source_line,
                                total_ms: 0.0,
                                self_ms: 0.0,
                                children: Vec::new(),
                                child_lookup: HashMap::new(),
                            });
                            nodes[parent_index].children.push(index);
                            nodes[parent_index].child_lookup.insert(key, index);
                            index
                        }
                    }
                };
                if nodes[node_index].source_file.is_none() {
                    nodes[node_index].source_file = source_file;
                }
                if nodes[node_index].source_line.is_none() {
                    nodes[node_index].source_line = source_line;
                }
                nodes[node_index].total_ms += duration;
                if frame_index + 1 == kept_len {
                    nodes[node_index].self_ms += duration;
                }
                parent = Some(node_index);
            }
        }

        let mut call_tree: Vec<CpuProfileNode> = root_indices
            .iter()
            .enumerate()
            .map(|(position, &index)| {
                convert_node(index, &format!("n{position}"), &nodes, total_duration_ms)
            })
            .collect();
        call_tree.sort_by(|left, right| {
            right
                .total_cpu_ms
                .partial_cmp(&left.total_cpu_ms)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| left.function_name.cmp(&right.function_name))
        });

        // Hot paths aggregate equal functions from all call tree paths.
        let mut hot_map: HashMap<NodeKey, NodeAccum> = HashMap::new();
        for node in &nodes {
            let entry = hot_map.entry(node.key.clone()).or_insert_with(|| NodeAccum {
                key: node.key.clone(),
                source_file: node.source_file.clone(),
                source_line: node.source_line,
                total_ms: 0.0,
                self_ms: 0.0,
                children: Vec::new(),
                child_lookup: HashMap::new(),
            });
            entry.total_ms += node.total_ms;
            entry.self_ms += node.self_ms;
            if entry.source_file.is_none() {
                entry.source_file = node.source_file.clone();
            }
            if entry.source_line.is_none() {
                entry.source_line = node.source_line;
            }
        }
        let mut hot_paths: Vec<CpuProfileNode> = hot_map
            .values()
            .map(|node| CpuProfileNode {
                id: format!("hot:{}:{}", node.key.module_name, node.key.function_name),
                function_name: node.key.function_name.clone(),
                module_name: node.key.module_name.clone(),
                total_cpu_ms: node.total_ms,
                total_cpu_percent: percentage(node.total_ms, total_duration_ms),
                self_cpu_ms: node.self_ms,
                self_cpu_percent: percentage(node.self_ms, total_duration_ms),
                is_external_code: node.key.is_external_code,
                is_unresolved: node.key.is_unresolved,
                source_file: node.source_file.clone(),
                source_line: node.source_line,
                children: Vec::new(),
            })
            .collect();
        hot_paths.sort_by(|left, right| {
            right
                .self_cpu_ms
                .partial_cmp(&left.self_cpu_ms)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| {
                    right
                        .total_cpu_ms
                        .partial_cmp(&left.total_cpu_ms)
                        .unwrap_or(std::cmp::Ordering::Equal)
                })
                .then_with(|| left.function_name.cmp(&right.function_name))
        });

        CpuProfileSnapshot {
            session_id,
            is_recording,
            range_start_ms,
            range_end_ms,
            total_samples,
            hot_paths,
            call_tree,
        }
    }
}

fn percentage(value: f64, total: f64) -> f64 {
    if total > 0.0 {
        value / total * 100.0
    } else {
        0.0
    }
}

fn convert_node(
    index: usize,
    path: &str,
    nodes: &[NodeAccum],
    total_ms: f64,
) -> CpuProfileNode {
    let node = &nodes[index];
    let mut children: Vec<CpuProfileNode> = node
        .children
        .iter()
        .enumerate()
        .map(|(child_position, &child_index)| {
            convert_node(
                child_index,
                &format!("{path}.{child_position}"),
                nodes,
                total_ms,
            )
        })
        .collect();
    children.sort_by(|left, right| {
        right
            .total_cpu_ms
            .partial_cmp(&left.total_cpu_ms)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| left.function_name.cmp(&right.function_name))
    });
    CpuProfileNode {
        id: path.to_string(),
        function_name: node.key.function_name.clone(),
        module_name: node.key.module_name.clone(),
        total_cpu_ms: node.total_ms,
        total_cpu_percent: percentage(node.total_ms, total_ms),
        self_cpu_ms: node.self_ms,
        self_cpu_percent: percentage(node.self_ms, total_ms),
        is_external_code: node.key.is_external_code,
        is_unresolved: node.key.is_unresolved,
        source_file: node.source_file.clone(),
        source_line: node.source_line,
        children,
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct NodeKey {
    function_name: String,
    module_name: String,
    is_external_code: bool,
    is_unresolved: bool,
}

struct NodeAccum {
    key: NodeKey,
    source_file: Option<String>,
    source_line: Option<u32>,
    total_ms: f64,
    self_ms: f64,
    children: Vec<usize>,
    child_lookup: HashMap<NodeKey, usize>,
}

/// Framework/system module detection used for `is_external_code` and Just My
/// Code collapsing.
pub fn is_external_module(module_name: &str) -> bool {
    let normalized = module_name.trim().to_ascii_lowercase();
    let base = normalized
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(&normalized);
    let stem = base
        .strip_suffix(".dll")
        .or_else(|| base.strip_suffix(".exe"))
        .or_else(|| base.strip_suffix(".dylib"))
        .or_else(|| base.strip_suffix(".so"))
        .unwrap_or(base);
    stem.starts_with("system.")
        || stem == "system"
        || stem.starts_with("microsoft.")
        || stem == "microsoft"
        || stem == "mscorlib"
        || stem == "netstandard"
        || stem.starts_with("libcoreclr")
        || stem == "coreclr"
        || stem.starts_with("libsystem")
        || stem.starts_with("libdyld")
}

fn is_external_function(function_name: &str) -> bool {
    let trimmed = function_name.trim();
    trimmed.starts_with("System.")
        || trimmed.starts_with("Microsoft.")
}

impl Drop for CpuProfiler {
    fn drop(&mut self) {
        let active: Vec<(u64, ActiveProfiler)> = {
            let mut state = self.inner.state.lock().unwrap();
            state.active.drain().collect()
        };
        for (_session_id, active) in active {
            active.stop.store(true, Ordering::Relaxed);
            if let Some(thread) = active.thread {
                let _ = thread.join();
            }
            if !active.stop_tracing_sent.swap(true, Ordering::SeqCst)
                && let (Some(socket_path), Some(ep_session)) = (
                    active.socket_path.as_deref(),
                    *active.eventpipe_session_id.lock().unwrap(),
                )
            {
                let _ = send_stop_tracing(socket_path, ep_session);
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn profiler_loop(
    inner: Arc<ProfilerInner>,
    session_id: u64,
    stop: Arc<AtomicBool>,
    stop_tracing_sent: Arc<AtomicBool>,
    eventpipe_session_id: Arc<Mutex<Option<u64>>>,
    socket_path: PathBuf,
    mut stream: UnixStream,
    tracing_started_ms: u64,
    session_origin_ms: u64,
) {
    let _ = stream.set_read_timeout(Some(Duration::from_millis(100)));
    let mut methods: BTreeMap<u64, MethodSymbol> = BTreeMap::new();
    let mut modules: HashMap<u64, String> = HashMap::new();

    let mut parser = NettraceStreamParser::new();
    let mut time_offset_ms: Option<u64> = None;
    let mut stopping = false;
    let mut eof = false;
    let mut drain_deadline: Option<Instant> = None;
    let mut buffer = [0u8; 16_384];

    while !eof {
        if stopping && drain_deadline.is_some_and(|deadline| Instant::now() >= deadline) {
            break;
        }
        if !stopping && stop.load(Ordering::Relaxed) {
            stopping = true;
            drain_deadline = Some(Instant::now() + Duration::from_secs(2));
            if !stop_tracing_sent.swap(true, Ordering::SeqCst)
                && let Some(ep_session) = *eventpipe_session_id.lock().unwrap()
            {
                let _ = send_stop_tracing(&socket_path, ep_session);
            }
        }
        match stream.read(&mut buffer) {
            Ok(0) => eof = true,
            Ok(count) => {
                if let Ok(events) = parser.push(&buffer[..count]) {
                    process_profiler_events(
                        &inner,
                        session_id,
                        &parser,
                        events,
                        &mut methods,
                        &mut modules,
                        session_origin_ms,
                        tracing_started_ms,
                        &mut time_offset_ms,
                    );
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) => {}
            Err(_) => eof = true,
        }
    }
    if !stop_tracing_sent.swap(true, Ordering::SeqCst)
        && let Some(ep_session) = *eventpipe_session_id.lock().unwrap()
    {
        let _ = send_stop_tracing(&socket_path, ep_session);
    }
    // Resolve frames that were sampled before their method symbols arrived
    // (notably pre-existing methods delivered by the stop-time rundown).
    let mut state = inner.state.lock().unwrap();
    if let Some(samples) = state.samples.get_mut(&session_id) {
        for sample in samples.iter_mut() {
            for frame in sample.frames.iter_mut() {
                if frame.is_unresolved
                    && let Some(ip) = frame.address
                {
                    let resolved = resolve_ip(ip, &methods, &modules);
                    if !resolved.is_unresolved {
                        *frame = resolved;
                    }
                }
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn process_profiler_events(
    inner: &Arc<ProfilerInner>,
    session_id: u64,
    parser: &NettraceStreamParser,
    events: Vec<crate::debug::diagnostics_ipc::NettraceEvent>,
    methods: &mut BTreeMap<u64, MethodSymbol>,
    modules: &mut HashMap<u64, String>,
    session_origin_ms: u64,
    tracing_started_ms: u64,
    time_offset_ms: &mut Option<u64>,
) {
    let duration_ms = parser
        .header()
        .map(|header| header.sample_duration_ms())
        .unwrap_or(1.0);
    let offset_ms = match *time_offset_ms {
        Some(offset) => offset,
        None => {
            let offset =
                recording_time_offset_ms(parser.header(), session_origin_ms, tracing_started_ms);
            if parser.header().is_some() {
                *time_offset_ms = Some(offset);
            }
            offset
        }
    };
    for event in events {
        let Some(metadata) = parser.metadata().get(&event.metadata_id).cloned() else {
            continue;
        };
        if metadata.provider == SAMPLE_PROFILER_PROVIDER {
            let stack = parser
                .stacks()
                .get(&event.stack_id)
                .cloned()
                .unwrap_or_default();
            let frames: Vec<RawProfileFrame> = if stack.is_empty() {
                vec![RawProfileFrame::unresolved(None)]
            } else {
                stack
                    .into_iter()
                    .map(|ip| resolve_ip(ip, methods, modules))
                    .collect()
            };
            inner.push_sample(
                session_id,
                RawCpuSample::new(
                    offset_ms.saturating_add(parser.relative_ms(event.timestamp_ticks)),
                    duration_ms,
                    frames,
                ),
            );
            continue;
        }
        if metadata.provider.ends_with("DotNETRuntime")
            || metadata.provider.ends_with("DotNETRuntimeRundown")
        {
            match metadata.event_id {
                139 | 143 | 144 => {
                    if let Some(symbol) = parse_method_verbose_payload(&event.payload) {
                        methods.insert(symbol.start, symbol);
                    }
                }
                149 | 152 => {
                    if let Some((module_id, path)) = parse_module_load_payload(&event.payload) {
                        modules.insert(module_id, path);
                    }
                }
                _ => {}
            }
        }
    }
}

fn read_utf16z_at(bytes: &[u8], start: usize) -> Option<(String, usize)> {
    if start >= bytes.len() || start % 2 != 0 && start + 1 >= bytes.len() {
        return None;
    }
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

fn parse_method_verbose_payload(payload: &[u8]) -> Option<MethodSymbol> {
    if payload.len() < 38 {
        return None;
    }
    let method_id = u64::from_le_bytes(payload[0..8].try_into().ok()?);
    let _ = method_id;
    let module_id = u64::from_le_bytes(payload[8..16].try_into().ok()?);
    let start = u64::from_le_bytes(payload[16..24].try_into().ok()?);
    let size = u32::from_le_bytes(payload[24..28].try_into().ok()?);
    if start == 0 || size == 0 || size > 64 * 1024 * 1024 {
        return None;
    }
    let (namespace, after_namespace) = read_utf16z_at(payload, 36)?;
    let (name, _after_name) = read_utf16z_at(payload, after_namespace)?;
    if name.is_empty() {
        return None;
    }
    Some(MethodSymbol {
        start,
        end: start.saturating_add(size as u64),
        namespace,
        name,
        module_id,
    })
}

fn parse_module_load_payload(payload: &[u8]) -> Option<(u64, String)> {
    if payload.len() < 24 {
        return None;
    }
    let module_id = u64::from_le_bytes(payload[0..8].try_into().ok()?);
    // Runtime EventPipe ModuleLoad payloads place the IL path at offset 32
    // (an extra 8-byte field precedes the flags in current runtimes); older
    // layouts use offset 24. Probe both and pick a plausible path.
    let mut best: Option<String> = None;
    for offset in [32usize, 24usize] {
        if payload.len() <= offset {
            continue;
        }
        if let Some((candidate, _)) = read_utf16z_at(payload, offset) {
            if is_plausible_module_path(&candidate) {
                if best.as_ref().is_none_or(|current| candidate.len() > current.len()) {
                    best = Some(candidate);
                }
            }
        }
    }
    best.map(|path| (module_id, path))
}

fn is_plausible_module_path(value: &str) -> bool {
    let value = value.trim();
    if value.len() < 3
        || value.chars().any(|character| character.is_control())
        || !value.is_ascii()
    {
        return false;
    }
    value.contains('/')
        || value.contains('\\')
        || value.contains(':')
        || value.ends_with(".dll")
        || value.ends_with(".exe")
        || value.ends_with(".so")
        || value.ends_with(".dylib")
}

fn resolve_ip(
    ip: u64,
    methods: &BTreeMap<u64, MethodSymbol>,
    modules: &HashMap<u64, String>,
) -> RawProfileFrame {
    if let Some((_, symbol)) = methods.range(..=ip).next_back() {
        if ip >= symbol.start && ip < symbol.end {
            let module_path = modules
                .get(&symbol.module_id)
                .cloned()
                .unwrap_or_else(|| format!("module-0x{:x}", symbol.module_id));
            let module_name = Path::new(&module_path)
                .file_name()
                .and_then(|name| name.to_str())
                .map(str::to_string)
                .unwrap_or(module_path);
            return RawProfileFrame {
                function_name: symbol.function_name(),
                module_name,
                source_file: None,
                source_line: None,
                is_unresolved: false,
                address: Some(ip),
            };
        }
    }
    RawProfileFrame::unresolved(Some(ip))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::debug::diagnostics_ipc::TelemetryCollector;
    use crate::debug::events_timeline::EventsTimelineStore;
    use crate::debug::memory_snapshot::MemorySnapshotManager;
    use crate::debug::model::{DiagnosticEventCategory, DiagnosticTelemetrySample};

    fn header_with_start(start: Option<u64>) -> NettraceHeader {
        NettraceHeader {
            start_time_unix_ms: start,
            ..NettraceHeader::default()
        }
    }

    #[test]
    fn recording_offset_uses_trace_wall_clock_for_late_recording() {
        let origin = 1_000_000;
        let tracing_started = origin + 10_000;
        let header = header_with_start(Some(tracing_started));
        let offset = recording_time_offset_ms(Some(&header), origin, tracing_started);
        assert_eq!(offset, 10_000);
        assert_eq!(offset.saturating_add(250), 10_250);
    }

    #[test]
    fn recording_offset_is_recomputed_for_stop_and_restart() {
        let origin = 1_000_000;
        let first_header = header_with_start(Some(origin + 10_000));
        let second_header = header_with_start(Some(origin + 25_000));
        assert_eq!(
            recording_time_offset_ms(Some(&first_header), origin, origin + 10_500),
            10_000
        );
        assert_eq!(
            recording_time_offset_ms(Some(&second_header), origin, origin + 25_500),
            25_000
        );
    }

    #[test]
    fn recording_offset_falls_back_when_header_time_missing_or_implausible() {
        let origin = 1_000_000;
        let tracing_started = origin + 7_000;
        assert_eq!(recording_time_offset_ms(None, origin, tracing_started), 7_000);
        assert_eq!(
            recording_time_offset_ms(Some(&header_with_start(None)), origin, tracing_started),
            7_000
        );
        assert_eq!(
            recording_time_offset_ms(Some(&header_with_start(Some(1))), origin, tracing_started),
            7_000
        );
        assert_eq!(
            recording_time_offset_ms(
                Some(&header_with_start(Some(tracing_started + 3_600_000))),
                origin,
                tracing_started,
            ),
            7_000
        );
        // A trace header earlier than the session origin is rejected too.
        assert_eq!(
            recording_time_offset_ms(
                Some(&header_with_start(Some(origin - 1_000))),
                origin,
                origin + 1_000,
            ),
            1_000
        );
    }

    #[test]
    fn converted_cpu_samples_exactly_on_interval_edges_are_inclusive() {
        let origin = 1_000_000;
        let header = header_with_start(Some(origin + 4_000));
        let offset = recording_time_offset_ms(Some(&header), origin, origin + 4_000);
        let profiler = CpuProfiler::with_capacity(16);
        let frame = || RawProfileFrame::resolved("MyApp.Main", "MyApp");
        profiler.record_sample(
            1,
            RawCpuSample::new(offset + 100, 1.0, vec![frame()]),
        );
        profiler.record_sample(
            1,
            RawCpuSample::new(offset + 200, 1.0, vec![frame()]),
        );
        let no_resolver = |_: &str, _: &str| None;
        let exact = profiler.build_snapshot(1, offset + 100, offset + 200, false, true, &no_resolver);
        assert_eq!(exact.total_samples, 2);
        let inside = profiler.build_snapshot(1, offset + 101, offset + 199, false, true, &no_resolver);
        assert_eq!(inside.total_samples, 0);
        let first_edge =
            profiler.build_snapshot(1, offset + 100, offset + 100, false, true, &no_resolver);
        assert_eq!(first_edge.total_samples, 1);
        let second_edge =
            profiler.build_snapshot(1, offset + 200, offset + 200, false, true, &no_resolver);
        assert_eq!(second_edge.total_samples, 1);
    }

    #[test]
    fn event_telemetry_cpu_and_memory_share_session_relative_time() {
        let origin = 1_700_000_000_000u64;
        let moment = origin + 5_000;

        let mut timeline = EventsTimelineStore::new(10);
        timeline.start_session(1, origin);
        let event = timeline.record_event(
            1,
            moment,
            DiagnosticEventCategory::Lifecycle,
            "Stopped",
            "at breakpoint",
        );
        assert_eq!(event.relative_ms, 5_000);

        let telemetry = TelemetryCollector::with_interval(Duration::from_millis(50), 10);
        telemetry.set_session_origin(1, origin);
        telemetry.push_sample(
            1,
            DiagnosticTelemetrySample {
                session_id: 1,
                timestamp_ms: moment,
                relative_ms: 999,
                process_memory_bytes: 1,
                gc_heap_bytes: 1,
                cpu_percent_hundredths: 0,
                is_gap: false,
                gc_generation: None,
            },
        );
        assert_eq!(telemetry.latest_sample(1).unwrap().relative_ms, 5_000);

        let mut header = header_with_start(Some(origin + 3_000));
        header.sync_time_qpc = 0;
        header.qpc_frequency = 1_000_000_000;
        let offset = recording_time_offset_ms(Some(&header), origin, origin + 3_000);
        let cpu_relative = offset.saturating_add(header.relative_ms(2_000_000_000));
        assert_eq!(cpu_relative, 5_000);

        let memory = MemorySnapshotManager::new();
        let snapshot = memory.record_parsed_heap_snapshot(
            1,
            4242,
            moment.saturating_sub(origin),
            Vec::new(),
            Vec::new(),
            Vec::new(),
        );
        assert_eq!(snapshot.relative_ms, 5_000);

        // Paused time still counts toward the shared wall-clock origin.
        let after_pause = origin + 65_000;
        let paused_event = timeline.record_event(
            1,
            after_pause,
            DiagnosticEventCategory::Lifecycle,
            "Resumed",
            "after pause",
        );
        assert_eq!(paused_event.relative_ms, 65_000);
        telemetry.push_sample(
            1,
            DiagnosticTelemetrySample {
                session_id: 1,
                timestamp_ms: after_pause,
                relative_ms: 0,
                process_memory_bytes: 1,
                gc_heap_bytes: 1,
                cpu_percent_hundredths: 0,
                is_gap: false,
                gc_generation: None,
            },
        );
        assert_eq!(telemetry.latest_sample(1).unwrap().relative_ms, 65_000);
    }
}
