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

use crate::debug::cpu_source::{
    FileStamp, ManagedPdbInfo, ModulePdbIdentity, resolve_portable_source,
};
use crate::debug::diagnostics_ipc::{
    EventPipeProviderConfig, NettraceHeader, NettraceStreamParser,
    connect_and_start_eventpipe_for_pid, send_stop_tracing,
};
use crate::debug::model::{
    CpuFrameSourceIdentity, CpuFrameSourceLocation, CpuFrameSourceResolution,
    CpuFrameSourceUnavailableReason, CpuProfileNode, CpuProfileSnapshot,
};
use crate::debug::thread_cpu::ThreadCpuTracker;

pub const DEFAULT_MAX_CPU_SAMPLES: usize = 120_000;
pub const UNRESOLVED_FRAME_LABEL: &str = "[Unresolved / External Frame]";
/// Bounds for retained symbol identity metadata and resolved-source cache (#833).
pub const MAX_RETAINED_SYMBOL_SESSIONS: usize = 64;
pub const MAX_RETAINED_MODULES_PER_SESSION: usize = 4_096;
pub const MAX_RETAINED_METHODS_PER_SESSION: usize = 65_536;
pub const MAX_SOURCE_RESOLUTION_CACHE_ENTRIES: usize = 512;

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

/// Internal identity retained from `MethodLoadVerbose` for one method.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct MethodSourceIdentity {
    pub module_id: u64,
    pub method_token: u32,
    pub method_signature: String,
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
    /// EventPipe method identity shared by all samples of this method. No file
    /// or symbol IO happens on the sampling path.
    pub source_identity: Option<Arc<MethodSourceIdentity>>,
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
            source_identity: None,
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
            source_identity: None,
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
    source_identity: Option<Arc<MethodSourceIdentity>>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ParsedModuleLoad {
    module_id: u64,
    il_path: String,
    managed_pdb: Option<ManagedPdbInfo>,
}

#[derive(Clone)]
struct RetainedModule {
    il_path: String,
    managed_pdb: Option<ManagedPdbInfo>,
    generation: u64,
    superseded: bool,
}

#[derive(Default)]
struct SessionSymbols {
    modules: HashMap<u64, RetainedModule>,
    module_order: VecDeque<u64>,
    methods: HashMap<(u64, u32), String>,
    method_order: VecDeque<(u64, u32)>,
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct SourceCacheKey {
    session_id: u64,
    module_id: u64,
    module_load_generation: u64,
    method_token: u32,
    method_signature: String,
}

struct CachedSourceResolution {
    location: CpuFrameSourceLocation,
    pdb_path: PathBuf,
    dll_stamp: FileStamp,
    pdb_stamp: FileStamp,
}

struct SourceCache {
    entries: HashMap<SourceCacheKey, CachedSourceResolution>,
    order: VecDeque<SourceCacheKey>,
}

impl SourceCache {
    fn new() -> Self {
        Self {
            entries: HashMap::new(),
            order: VecDeque::new(),
        }
    }

    fn insert(&mut self, key: SourceCacheKey, value: CachedSourceResolution) {
        if let Some(existing) = self.entries.get_mut(&key) {
            *existing = value;
            return;
        }
        while self.entries.len() >= MAX_SOURCE_RESOLUTION_CACHE_ENTRIES {
            let Some(oldest) = self.order.pop_front() else {
                break;
            };
            self.entries.remove(&oldest);
        }
        self.entries.insert(key.clone(), value);
        self.order.push_back(key);
    }

    fn invalidate_session(&mut self, session_id: u64) {
        self.entries.retain(|key, _| key.session_id != session_id);
        self.order.retain(|key| key.session_id != session_id);
    }

    fn remove(&mut self, key: &SourceCacheKey) {
        if self.entries.remove(key).is_some() {
            self.order.retain(|candidate| candidate != key);
        }
    }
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
    symbols: BTreeMap<u64, SessionSymbols>,
}

struct ProfilerInner {
    max_samples: usize,
    state: Mutex<ProfilerState>,
    source_cache: Mutex<SourceCache>,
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
                symbols: BTreeMap::new(),
            }),
            source_cache: Mutex::new(SourceCache::new()),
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

    fn record_module_load(&self, session_id: u64, parsed: ParsedModuleLoad) {
        let changed = {
            let mut state = self.state.lock().unwrap();
            // A released session must not come back through a late event (#860).
            if state.evicted.contains(&session_id) {
                return;
            }
            let symbols = session_symbols_mut(&mut state.symbols, session_id);
            let mut changed = true;
            if let Some(existing) = symbols.modules.get(&parsed.module_id).cloned() {
                if existing.il_path == parsed.il_path
                    && existing.managed_pdb == parsed.managed_pdb
                    && !existing.superseded
                {
                    changed = false;
                } else {
                    let generation = existing.generation.saturating_add(1).max(1);
                    symbols.modules.insert(
                        parsed.module_id,
                        RetainedModule {
                            il_path: parsed.il_path,
                            managed_pdb: parsed.managed_pdb,
                            generation,
                            superseded: false,
                        },
                    );
                }
            } else {
                let superseded_ids: Vec<u64> = symbols
                    .modules
                    .iter()
                    .filter(|(id, module)| {
                        **id != parsed.module_id
                            && module.il_path == parsed.il_path
                            && !module.superseded
                    })
                    .map(|(id, _)| *id)
                    .collect();
                for old_id in superseded_ids {
                    if let Some(module) = symbols.modules.get_mut(&old_id) {
                        module.generation = module.generation.saturating_add(1).max(1);
                        module.superseded = true;
                    }
                }
                symbols.modules.insert(
                    parsed.module_id,
                    RetainedModule {
                        il_path: parsed.il_path,
                        managed_pdb: parsed.managed_pdb,
                        generation: 1,
                        superseded: false,
                    },
                );
                symbols.module_order.push_back(parsed.module_id);
                while symbols.modules.len() > MAX_RETAINED_MODULES_PER_SESSION {
                    let Some(oldest) = symbols.module_order.pop_front() else {
                        break;
                    };
                    if oldest == parsed.module_id {
                        continue;
                    }
                    symbols.modules.remove(&oldest);
                }
            }
            changed
        };
        if changed {
            self.source_cache
                .lock()
                .unwrap()
                .invalidate_session(session_id);
        }
    }

    fn record_method_identity(&self, session_id: u64, identity: &MethodSourceIdentity) {
        if identity.module_id == 0
            || identity.method_token == 0
            || identity.method_signature.is_empty()
        {
            return;
        }
        let mut state = self.state.lock().unwrap();
        if state.evicted.contains(&session_id) {
            return;
        }
        let symbols = session_symbols_mut(&mut state.symbols, session_id);
        let key = (identity.module_id, identity.method_token);
        let was_new = symbols
            .methods
            .insert(key, identity.method_signature.clone())
            .is_none();
        if was_new {
            symbols.method_order.push_back(key);
        }
        while symbols.methods.len() > MAX_RETAINED_METHODS_PER_SESSION {
            let Some(oldest) = symbols.method_order.pop_front() else {
                break;
            };
            symbols.methods.remove(&oldest);
        }
    }

    fn clear_source_state(&self, session_id: u64) {
        {
            let mut state = self.state.lock().unwrap();
            state.symbols.remove(&session_id);
        }
        self.source_cache
            .lock()
            .unwrap()
            .invalidate_session(session_id);
    }
}

fn session_symbols_mut(
    sessions: &mut BTreeMap<u64, SessionSymbols>,
    session_id: u64,
) -> &mut SessionSymbols {
    if !sessions.contains_key(&session_id) {
        while sessions.len() >= MAX_RETAINED_SYMBOL_SESSIONS {
            let Some(oldest) = sessions.keys().next().copied() else {
                break;
            };
            sessions.remove(&oldest);
        }
        sessions.insert(session_id, SessionSymbols::default());
    }
    sessions
        .get_mut(&session_id)
        .expect("symbol session was just inserted")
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
            state.symbols.remove(&session_id);
        }
        self.inner
            .source_cache
            .lock()
            .unwrap()
            .invalidate_session(session_id);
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
                            pid,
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
        {
            let mut state = self.inner.state.lock().unwrap();
            state.samples.remove(&session_id);
            state.symbols.remove(&session_id);
        }
        self.inner
            .source_cache
            .lock()
            .unwrap()
            .invalidate_session(session_id);
    }

    /// Drops retained symbol identities and cached resolutions for a finished
    /// session while keeping already-recorded profile samples queryable.
    pub(crate) fn clear_source_state(&self, session_id: u64) {
        self.inner.clear_source_state(session_id);
    }

    /// Resolves one CPU frame to a verified source definition using EventPipe
    /// identity, the exact module PE, and a matching Portable PDB. This method
    /// performs synchronous file I/O and must be called off the UI/Main thread.
    pub fn resolve_cpu_frame_source(
        &self,
        session_id: u64,
        identity: Option<CpuFrameSourceIdentity>,
        is_external_code: bool,
        is_unresolved: bool,
    ) -> CpuFrameSourceResolution {
        if is_unresolved {
            return unavailable_resolution(
                session_id,
                CpuFrameSourceUnavailableReason::UnresolvedFrame,
                "This frame is unresolved and has no source location.",
            );
        }
        if is_external_code {
            return unavailable_resolution(
                session_id,
                CpuFrameSourceUnavailableReason::ExternalCode,
                "This frame is external code and has no project source location.",
            );
        }
        let Some(identity) = identity else {
            return unavailable_resolution(
                session_id,
                CpuFrameSourceUnavailableReason::MissingIdentity,
                "This frame has no retained CPU symbol identity; it may be external, unresolved, or from a previous capture.",
            );
        };
        if identity.module_id == 0
            || identity.method_token & 0xff00_0000 != 0x0600_0000
            || identity.method_token & 0x00ff_ffff == 0
            || identity.method_signature.is_empty()
        {
            return unavailable_resolution(
                session_id,
                CpuFrameSourceUnavailableReason::MissingIdentity,
                "This frame does not have a valid module, method token, and signature identity.",
            );
        }
        let (module_path, module_generation, managed_pdb) = {
            let state = self.inner.state.lock().unwrap();
            let Some(symbols) = state.symbols.get(&session_id) else {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::ModuleUnavailable,
                    "No CPU symbol metadata is retained for this session.",
                );
            };
            let Some(module) = symbols.modules.get(&identity.module_id) else {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::ModuleUnavailable,
                    "The module that produced this CPU frame is no longer known for this session.",
                );
            };
            if module.superseded {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::ModuleReloaded,
                    "The module was reloaded after this CPU profile frame was captured. Capture a new CPU profile to navigate.",
                );
            }
            if (identity.module_load_generation != 0
                && identity.module_load_generation != module.generation)
                || (identity.module_load_generation == 0 && module.generation > 1)
            {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::ModuleReloaded,
                    "The module was reloaded after this CPU profile frame was captured. Capture a new CPU profile to navigate.",
                );
            }
            if is_external_module(&module.il_path) {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::ExternalCode,
                    "This frame is external code and has no project source location.",
                );
            }
            let Some(signature) = symbols
                .methods
                .get(&(identity.module_id, identity.method_token))
            else {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::MethodUnavailable,
                    "The method signature retained from EventPipe is no longer available for this CPU frame.",
                );
            };
            if signature != &identity.method_signature {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::MethodUnavailable,
                    "The CPU frame method signature does not match the retained EventPipe identity.",
                );
            }
            let Some(managed_pdb) = module.managed_pdb.clone() else {
                return unavailable_resolution(
                    session_id,
                    CpuFrameSourceUnavailableReason::ModuleUnavailable,
                    "ModuleLoad did not record a managed PDB identity for this module.",
                );
            };
            (module.il_path.clone(), module.generation, managed_pdb)
        };
        let cache_key = SourceCacheKey {
            session_id,
            module_id: identity.module_id,
            module_load_generation: module_generation,
            method_token: identity.method_token,
            method_signature: identity.method_signature.clone(),
        };
        {
            let mut cache = self.inner.source_cache.lock().unwrap();
            if let Some(entry) = cache.entries.get(&cache_key) {
                let files_current = FileStamp::read(Path::new(&module_path)) == Some(entry.dll_stamp)
                    && FileStamp::read(&entry.pdb_path) == Some(entry.pdb_stamp);
                if files_current {
                    let location = entry.location.clone();
                    drop(cache);
                    if !self.identity_still_current(&session_id, &identity, module_generation) {
                        return unavailable_resolution(
                            session_id,
                            CpuFrameSourceUnavailableReason::ModuleReloaded,
                            "The module was reloaded after this CPU profile frame was captured. Capture a new CPU profile to navigate.",
                        );
                    }
                    return resolved_resolution(session_id, location);
                }
                cache.remove(&cache_key);
            }
        }
        let module_identity = ModulePdbIdentity {
            il_path: module_path,
            managed_pdb_signature: managed_pdb.signature,
            managed_pdb_age: managed_pdb.age,
            managed_pdb_build_path: managed_pdb.build_path,
        };
        let resolved = match resolve_portable_source(&module_identity, identity.method_token) {
            Ok(resolved) => resolved,
            Err(failure) => {
                if !self.identity_still_current(&session_id, &identity, module_generation) {
                    return unavailable_resolution(
                        session_id,
                        CpuFrameSourceUnavailableReason::ModuleReloaded,
                        "The module was reloaded after this CPU profile frame was captured. Capture a new CPU profile to navigate.",
                    );
                }
                return unavailable_resolution(session_id, failure.reason, failure.message);
            }
        };
        if !self.identity_still_current(&session_id, &identity, module_generation) {
            return unavailable_resolution(
                session_id,
                CpuFrameSourceUnavailableReason::ModuleReloaded,
                "The module was reloaded after this CPU profile frame was captured. Capture a new CPU profile to navigate.",
            );
        }
        let location = resolved.location.clone();
        self.inner.source_cache.lock().unwrap().insert(
            cache_key,
            CachedSourceResolution {
                location: location.clone(),
                pdb_path: resolved.pdb_path,
                dll_stamp: resolved.dll_stamp,
                pdb_stamp: resolved.pdb_stamp,
            },
        );
        resolved_resolution(session_id, location)
    }

    fn identity_still_current(
        &self,
        session_id: &u64,
        identity: &CpuFrameSourceIdentity,
        expected_module_generation: u64,
    ) -> bool {
        let state = self.inner.state.lock().unwrap();
        let Some(symbols) = state.symbols.get(session_id) else {
            return false;
        };
        let Some(module) = symbols.modules.get(&identity.module_id) else {
            return false;
        };
        if module.superseded || module.generation != expected_module_generation {
            return false;
        }
        symbols
            .methods
            .get(&(identity.module_id, identity.method_token))
            .is_some_and(|signature| signature == &identity.method_signature)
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
        let (samples, session_sample_count, is_recording, module_generations) = {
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
            let module_generations = state
                .symbols
                .get(&session_id)
                .map(|symbols| {
                    symbols
                        .modules
                        .iter()
                        .map(|(module_id, module)| (*module_id, module.generation))
                        .collect::<HashMap<u64, u64>>()
                })
                .unwrap_or_default();
            let recorded = state.samples.get(&session_id).map_or(0, VecDeque::len);
            (
                samples,
                recorded as u64,
                state.active.contains_key(&session_id),
                module_generations,
            )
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
                let module_load_generation = frame
                    .source_identity
                    .as_ref()
                    .and_then(|source| module_generations.get(&source.module_id).copied())
                    .unwrap_or(0);
                let key = NodeKey {
                    function_name: frame.function_name.clone(),
                    module_name: frame.module_name.clone(),
                    is_external_code: external,
                    is_unresolved: frame.is_unresolved,
                    source_identity: frame.source_identity.clone(),
                    module_load_generation,
                };
                let node_index = match parent {
                    None => {
                        if let Some(&index) = root_lookup.get(&key) {
                            index
                        } else {
                            let index = nodes.len();
                            nodes.push(NodeAccum {
                                key: key.clone(),
                                source_identity: key.public_source_identity(),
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
                                source_identity: key.public_source_identity(),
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
                source_identity: node.source_identity.clone(),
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
                id: match &node.source_identity {
                    Some(identity) => format!(
                        "hot:{}:{}:{}:{}:{}",
                        node.key.module_name,
                        node.key.function_name,
                        identity.module_id,
                        identity.method_token,
                        identity.module_load_generation
                    ),
                    None => format!("hot:{}:{}", node.key.module_name, node.key.function_name),
                },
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
                source_identity: node.source_identity.clone(),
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
            session_sample_count,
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
        source_identity: node.source_identity.clone(),
        children,
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct NodeKey {
    function_name: String,
    module_name: String,
    is_external_code: bool,
    is_unresolved: bool,
    source_identity: Option<Arc<MethodSourceIdentity>>,
    module_load_generation: u64,
}

impl NodeKey {
    fn public_source_identity(&self) -> Option<CpuFrameSourceIdentity> {
        self.source_identity.as_ref().map(|source| CpuFrameSourceIdentity {
            module_id: source.module_id,
            method_token: source.method_token,
            method_signature: source.method_signature.clone(),
            module_load_generation: self.module_load_generation,
        })
    }
}

struct NodeAccum {
    key: NodeKey,
    source_identity: Option<CpuFrameSourceIdentity>,
    source_file: Option<String>,
    source_line: Option<u32>,
    total_ms: f64,
    self_ms: f64,
    children: Vec<usize>,
    child_lookup: HashMap<NodeKey, usize>,
}

fn resolved_resolution(
    session_id: u64,
    location: CpuFrameSourceLocation,
) -> CpuFrameSourceResolution {
    CpuFrameSourceResolution {
        session_id,
        resolved: true,
        message: format!("Resolved {}:{}", location.file_path, location.line),
        location: Some(location),
        unavailable_reason: None,
    }
}

fn unavailable_resolution(
    session_id: u64,
    reason: CpuFrameSourceUnavailableReason,
    message: impl Into<String>,
) -> CpuFrameSourceResolution {
    CpuFrameSourceResolution {
        session_id,
        resolved: false,
        location: None,
        unavailable_reason: Some(reason),
        message: message.into(),
    }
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
    pid: u32,
    stop: Arc<AtomicBool>,
    stop_tracing_sent: Arc<AtomicBool>,
    eventpipe_session_id: Arc<Mutex<Option<u64>>>,
    socket_path: PathBuf,
    mut stream: UnixStream,
    tracing_started_ms: u64,
    session_origin_ms: u64,
) {
    let _ = stream.set_read_timeout(Some(Duration::from_millis(50)));
    let mut methods: BTreeMap<u64, MethodSymbol> = BTreeMap::new();
    let mut modules: HashMap<u64, String> = HashMap::new();

    let mut parser = NettraceStreamParser::new();
    let mut time_offset_ms: Option<u64> = None;
    let mut stopping = false;
    let mut eof = false;
    let mut drain_deadline: Option<Instant> = None;
    let mut buffer = [0u8; 16_384];
    let mut cpu = ThreadCpuTracker::new(pid);
    let elapsed_ms = || crate::debug::history::now_ms().saturating_sub(session_origin_ms);

    while !eof {
        cpu.poll(elapsed_ms());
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
                    cpu.poll(elapsed_ms());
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
                        &mut cpu,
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
    // Resolve frames that were sampled before their method/module symbols
    // arrived (notably pre-existing methods delivered by the stop-time rundown).
    let mut state = inner.state.lock().unwrap();
    if let Some(samples) = state.samples.get_mut(&session_id) {
        for sample in samples.iter_mut() {
            for frame in sample.frames.iter_mut() {
                if let Some(ip) = frame.address {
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
    cpu: &mut ThreadCpuTracker,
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
            let at_ms = offset_ms.saturating_add(parser.relative_ms(event.timestamp_ticks));
            // A sample counts only for the CPU time its thread really used.
            let Some(cpu_ms) = cpu.sample_cpu_ms(event.thread_id, at_ms, duration_ms) else {
                continue;
            };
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
                RawCpuSample::new(at_ms, cpu_ms, frames),
            );
            continue;
        }
        let provider_runtime =
            metadata.provider == DOTNET_RUNTIME_PROVIDER
                || metadata.provider.ends_with("DotNETRuntime");
        let provider_rundown = metadata.provider.ends_with("DotNETRuntimeRundown");
        if provider_runtime || provider_rundown {
            match metadata.event_id {
                139 | 143 | 144 => {
                    if let Some(symbol) = parse_method_verbose_payload(&event.payload) {
                        if let Some(identity) = symbol.source_identity.as_ref() {
                            inner.record_method_identity(session_id, identity);
                        }
                        methods.insert(symbol.start, symbol);
                    }
                }
                149 | 150 | 152 | 153 | 154 => {
                    let is_module_event = if provider_rundown {
                        matches!(metadata.event_id, 153 | 154)
                    } else {
                        matches!(metadata.event_id, 149 | 150 | 152)
                    };
                    if is_module_event
                        && let Some(parsed) =
                            parse_module_load_payload(&event.payload, metadata.version)
                    {
                        modules.insert(parsed.module_id, parsed.il_path.clone());
                        inner.record_module_load(session_id, parsed);
                    }
                }
                _ => {}
            }
        }
    }
}

fn read_utf16z_at(bytes: &[u8], start: usize) -> Option<(String, usize)> {
    if start >= bytes.len() || !start.is_multiple_of(2) {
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
    let _method_id = u64::from_le_bytes(payload[0..8].try_into().ok()?);
    let module_id = u64::from_le_bytes(payload[8..16].try_into().ok()?);
    let start = u64::from_le_bytes(payload[16..24].try_into().ok()?);
    let size = u32::from_le_bytes(payload[24..28].try_into().ok()?);
    let method_token = u32::from_le_bytes(payload[28..32].try_into().ok()?);
    if start == 0 || size == 0 || size > 64 * 1024 * 1024 {
        return None;
    }
    let (namespace, after_namespace) = read_utf16z_at(payload, 36)?;
    let (name, after_name) = read_utf16z_at(payload, after_namespace)?;
    if name.is_empty() {
        return None;
    }
    let (signature, _) = read_utf16z_at(payload, after_name).unwrap_or_default();
    let source_identity = if module_id != 0 && method_token != 0 && !signature.is_empty() {
        Some(Arc::new(MethodSourceIdentity {
            module_id,
            method_token,
            method_signature: signature,
        }))
    } else {
        None
    };
    Some(MethodSymbol {
        start,
        end: start.saturating_add(size as u64),
        namespace,
        name,
        module_id,
        source_identity,
    })
}

fn parse_module_load_payload(payload: &[u8], version: i32) -> Option<ParsedModuleLoad> {
    if payload.len() < 24 {
        return None;
    }
    let module_id = u64::from_le_bytes(payload[0..8].try_into().ok()?);
    // ModuleLoad/ModuleDCStart/ModuleDCEnd V1+ place ModuleILPath at offset
    // 24 (ModuleID, AssemblyID, ModuleFlags, Reserved1 precede the strings).
    let (il_path, after_il) = read_utf16z_at(payload, 24)?;
    if !is_plausible_module_path(&il_path) {
        return None;
    }
    let (_native_path, after_native) = read_utf16z_at(payload, after_il)?;
    let after_clr = if version >= 1 {
        after_native.checked_add(2)?
    } else {
        after_native
    };
    if after_clr > payload.len() {
        return None;
    }
    let mut managed_pdb = None;
    if version >= 2 {
        let guid_end = after_clr.checked_add(16)?;
        let age_end = guid_end.checked_add(4)?;
        if age_end > payload.len() {
            return None;
        }
        let mut signature = [0u8; 16];
        signature.copy_from_slice(&payload[after_clr..guid_end]);
        let age = u32::from_le_bytes(payload[guid_end..age_end].try_into().ok()?);
        let (build_path, _) = read_utf16z_at(payload, age_end)?;
        if signature != [0u8; 16] {
            managed_pdb = Some(ManagedPdbInfo {
                signature,
                age,
                build_path: (!build_path.trim().is_empty()).then_some(build_path),
            });
        }
    }
    Some(ParsedModuleLoad {
        module_id,
        il_path,
        managed_pdb,
    })
}

fn is_plausible_module_path(value: &str) -> bool {
    let value = value.trim();
    if value.len() < 3 || value.chars().any(|character| character.is_control()) {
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
                source_identity: symbol.source_identity.clone(),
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

    fn write_utf16z(payload: &mut Vec<u8>, value: &str) {
        for unit in value.encode_utf16() {
            payload.extend_from_slice(&unit.to_le_bytes());
        }
        payload.extend_from_slice(&0u16.to_le_bytes());
    }

    #[test]
    fn method_payload_retains_exact_token_signature_and_module_id() {
        let mut payload = Vec::new();
        payload.extend_from_slice(&1u64.to_le_bytes());
        payload.extend_from_slice(&42u64.to_le_bytes());
        payload.extend_from_slice(&0x1000u64.to_le_bytes());
        payload.extend_from_slice(&64u32.to_le_bytes());
        payload.extend_from_slice(&0x0600_0003u32.to_le_bytes());
        payload.extend_from_slice(&0u32.to_le_bytes());
        write_utf16z(&mut payload, "Twin.Worker");
        write_utf16z(&mut payload, "Pick");
        write_utf16z(&mut payload, "instance int32  (int32)");
        let symbol = parse_method_verbose_payload(&payload).expect("method symbol");
        assert_eq!(symbol.function_name(), "Twin.Worker.Pick");
        assert_eq!(symbol.module_id, 42);
        let identity = symbol.source_identity.expect("source identity");
        assert_eq!(identity.module_id, 42);
        assert_eq!(identity.method_token, 0x0600_0003);
        assert_eq!(identity.method_signature, "instance int32  (int32)");
    }

    #[test]
    fn module_payload_reads_il_path_and_managed_pdb_identity() {
        let mut payload = Vec::new();
        payload.extend_from_slice(&7u64.to_le_bytes());
        payload.extend_from_slice(&99u64.to_le_bytes());
        payload.extend_from_slice(&0x28u32.to_le_bytes());
        payload.extend_from_slice(&0u32.to_le_bytes());
        write_utf16z(&mut payload, "/tmp/Twin.dll");
        write_utf16z(&mut payload, "");
        payload.extend_from_slice(&0u16.to_le_bytes());
        let mut signature = [0u8; 16];
        for (index, byte) in signature.iter_mut().enumerate() {
            *byte = index as u8 + 1;
        }
        payload.extend_from_slice(&signature);
        payload.extend_from_slice(&1u32.to_le_bytes());
        write_utf16z(&mut payload, "/tmp/Twin.pdb");
        let parsed = parse_module_load_payload(&payload, 2).expect("v2 module load");
        assert_eq!(parsed.module_id, 7);
        assert_eq!(parsed.il_path, "/tmp/Twin.dll");
        let pdb = parsed.managed_pdb.expect("managed pdb identity");
        assert_eq!(pdb.signature, signature);
        assert_eq!(pdb.age, 1);
        assert_eq!(pdb.build_path.as_deref(), Some("/tmp/Twin.pdb"));

        let mut v1 = Vec::new();
        v1.extend_from_slice(&8u64.to_le_bytes());
        v1.extend_from_slice(&100u64.to_le_bytes());
        v1.extend_from_slice(&0x08u32.to_le_bytes());
        v1.extend_from_slice(&0u32.to_le_bytes());
        write_utf16z(&mut v1, "/tmp/Older.dll");
        write_utf16z(&mut v1, "");
        v1.extend_from_slice(&0u16.to_le_bytes());
        let parsed_v1 = parse_module_load_payload(&v1, 1).expect("v1 module load");
        assert_eq!(parsed_v1.il_path, "/tmp/Older.dll");
        assert!(parsed_v1.managed_pdb.is_none());
    }

    #[test]
    fn cpu_snapshot_separates_overloads_and_same_named_modules_by_identity() {
        let profiler = CpuProfiler::with_capacity(16);
        let frame = |module_id: u64, token: u32, signature: &str| RawProfileFrame {
            function_name: "Twin.Worker.Pick".to_string(),
            module_name: "Twin.dll".to_string(),
            source_file: None,
            source_line: None,
            is_unresolved: false,
            address: None,
            source_identity: Some(Arc::new(MethodSourceIdentity {
                module_id,
                method_token: token,
                method_signature: signature.to_string(),
            })),
        };
        profiler.record_sample(
            1,
            RawCpuSample::new(
                10,
                10.0,
                vec![frame(1, 0x0600_0001, "instance int32  (int32)")],
            ),
        );
        profiler.record_sample(
            1,
            RawCpuSample::new(
                20,
                10.0,
                vec![frame(1, 0x0600_0002, "instance int32  (class System.String)")],
            ),
        );
        profiler.record_sample(
            1,
            RawCpuSample::new(
                30,
                10.0,
                vec![frame(2, 0x0600_0001, "instance int32  (int32)")],
            ),
        );
        let no_resolver = |_: &str, _: &str| None;
        let snapshot = profiler.build_snapshot(1, 0, 100, false, true, &no_resolver);
        assert_eq!(snapshot.call_tree.len(), 3);
        assert_eq!(snapshot.hot_paths.len(), 3);
        let mut identities: Vec<(u64, u32)> = snapshot
            .hot_paths
            .iter()
            .map(|node| {
                let identity = node.source_identity.as_ref().expect("source identity");
                (identity.module_id, identity.method_token)
            })
            .collect();
        identities.sort_unstable();
        assert_eq!(
            identities,
            vec![(1, 0x0600_0001), (1, 0x0600_0002), (2, 0x0600_0001)]
        );
    }

    #[test]
    fn module_reload_invalidates_source_cache_and_marks_old_generation_stale() {
        let profiler = CpuProfiler::with_capacity(16);
        let pdb_info = |value: u8| {
            let mut signature = [0u8; 16];
            signature[0] = value;
            ManagedPdbInfo {
                signature,
                age: 1,
                build_path: None,
            }
        };
        profiler.inner.record_module_load(
            1,
            ParsedModuleLoad {
                module_id: 10,
                il_path: "/tmp/reload/Twin.dll".to_string(),
                managed_pdb: Some(pdb_info(1)),
            },
        );
        profiler.inner.record_method_identity(
            1,
            &MethodSourceIdentity {
                module_id: 10,
                method_token: 0x0600_0001,
                method_signature: "instance int32  (int32)".to_string(),
            },
        );
        let key = SourceCacheKey {
            session_id: 1,
            module_id: 10,
            module_load_generation: 1,
            method_token: 0x0600_0001,
            method_signature: "instance int32  (int32)".to_string(),
        };
        profiler.inner.source_cache.lock().unwrap().insert(
            key.clone(),
            CachedSourceResolution {
                location: CpuFrameSourceLocation {
                    file_path: "/tmp/reload/Twin.cs".to_string(),
                    line: 4,
                    column: Some(1),
                    module_mvid: "00".to_string(),
                    is_async_state_machine: false,
                },
                pdb_path: PathBuf::from("/tmp/reload/Twin.pdb"),
                dll_stamp: FileStamp {
                    len: 1,
                    modified: None,
                },
                pdb_stamp: FileStamp {
                    len: 1,
                    modified: None,
                },
            },
        );
        assert_eq!(profiler.inner.source_cache.lock().unwrap().entries.len(), 1);
        let old_identity = CpuFrameSourceIdentity {
            module_id: 10,
            method_token: 0x0600_0001,
            method_signature: "instance int32  (int32)".to_string(),
            module_load_generation: 1,
        };
        // A duplicate event for the same load is not a reload or invalidation.
        profiler.inner.record_module_load(
            1,
            ParsedModuleLoad {
                module_id: 10,
                il_path: "/tmp/reload/Twin.dll".to_string(),
                managed_pdb: Some(pdb_info(1)),
            },
        );
        assert_eq!(profiler.inner.source_cache.lock().unwrap().entries.len(), 1);

        // Reloading the same module id with a new PDB identity invalidates the cache.
        profiler.inner.record_module_load(
            1,
            ParsedModuleLoad {
                module_id: 10,
                il_path: "/tmp/reload/Twin.dll".to_string(),
                managed_pdb: Some(pdb_info(2)),
            },
        );
        assert!(profiler.inner.source_cache.lock().unwrap().entries.is_empty());
        let stale = profiler.resolve_cpu_frame_source(1, Some(old_identity), false, false);
        assert_eq!(
            stale.unavailable_reason,
            Some(CpuFrameSourceUnavailableReason::ModuleReloaded)
        );

        // Loading a new module id at the same IL path supersedes the old module.
        let old_generation_two = CpuFrameSourceIdentity {
            module_id: 10,
            method_token: 0x0600_0001,
            method_signature: "instance int32  (int32)".to_string(),
            module_load_generation: 2,
        };
        profiler.inner.record_module_load(
            1,
            ParsedModuleLoad {
                module_id: 11,
                il_path: "/tmp/reload/Twin.dll".to_string(),
                managed_pdb: Some(pdb_info(3)),
            },
        );
        let superseded = profiler.resolve_cpu_frame_source(1, Some(old_generation_two), false, false);
        assert_eq!(
            superseded.unavailable_reason,
            Some(CpuFrameSourceUnavailableReason::ModuleReloaded)
        );

        let mismatched = profiler.resolve_cpu_frame_source(
            1,
            Some(CpuFrameSourceIdentity {
                module_id: 11,
                method_token: 0x0600_0001,
                method_signature: "wrong".to_string(),
                module_load_generation: 1,
            }),
            false,
            false,
        );
        assert_eq!(
            mismatched.unavailable_reason,
            Some(CpuFrameSourceUnavailableReason::MethodUnavailable)
        );
    }

    #[test]
    fn source_resolution_cache_is_bounded_and_external_code_is_explicit() {
        let profiler = CpuProfiler::with_capacity(16);
        for index in 0..(MAX_SOURCE_RESOLUTION_CACHE_ENTRIES + 12) {
            let key = SourceCacheKey {
                session_id: 1,
                module_id: index as u64,
                module_load_generation: 1,
                method_token: 0x0600_0001,
                method_signature: "sig".to_string(),
            };
            profiler.inner.source_cache.lock().unwrap().insert(
                key,
                CachedSourceResolution {
                    location: CpuFrameSourceLocation {
                        file_path: "/tmp/source.cs".to_string(),
                        line: 1,
                        column: None,
                        module_mvid: "00".to_string(),
                        is_async_state_machine: false,
                    },
                    pdb_path: PathBuf::from("/tmp/source.pdb"),
                    dll_stamp: FileStamp {
                        len: 1,
                        modified: None,
                    },
                    pdb_stamp: FileStamp {
                        len: 1,
                        modified: None,
                    },
                },
            );
        }
        let cache = profiler.inner.source_cache.lock().unwrap();
        assert_eq!(cache.entries.len(), MAX_SOURCE_RESOLUTION_CACHE_ENTRIES);
        assert!(!cache.order.iter().any(|key| {
            key.module_id == 0
        }));
        drop(cache);

        profiler.inner.record_module_load(
            2,
            ParsedModuleLoad {
                module_id: 99,
                il_path: "/usr/local/share/dotnet/shared/System.Private.CoreLib.dll".to_string(),
                managed_pdb: None,
            },
        );
        let external = profiler.resolve_cpu_frame_source(
            2,
            Some(CpuFrameSourceIdentity {
                module_id: 99,
                method_token: 0x0600_0001,
                method_signature: "void  ()".to_string(),
                module_load_generation: 1,
            }),
            false,
            false,
        );
        assert_eq!(
            external.unavailable_reason,
            Some(CpuFrameSourceUnavailableReason::ExternalCode)
        );
    }

}
