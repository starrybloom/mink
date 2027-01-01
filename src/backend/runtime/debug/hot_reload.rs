//! Hot Reload delta orchestration and startup-hook socket protocol (#259,
//! Wave 1C).
//!
//! Wire protocols are matched to `tools/hot-reload/MinkHotReloadHook` and
//! `tools/hot-reload/MinkHotReloadDelta`:
//! - The hook connects to `MINK_HOT_RELOAD_SOCKET` and speaks newline-delimited
//!   JSON (`capabilities`, `apply`).
//! - The delta helper reads a JSON request on stdin and prints a JSON response
//!   with base64 metadata/IL/PDB deltas or structured rude edits.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::debug::model::{
    DebugEnvVar, DebugSessionStage, HotReloadApplyOutcome, HotReloadApplyResult,
    HotReloadModuleResult, HotReloadModuleStatus, HotReloadRudeEdit,
};

const HOOK_DLL: &str = "MinkHotReloadHook.dll";
const DELTA_DLL: &str = "MinkHotReloadDelta.dll";
const HOOK_READY_TIMEOUT: Duration = Duration::from_secs(3);
const HOOK_IO_TIMEOUT: Duration = Duration::from_secs(5);
const DELTA_TIMEOUT: Duration = Duration::from_secs(30);
/// Validation of all modified modules together must finish within this.
const BATCH_TIMEOUT: Duration = Duration::from_secs(60);
const MAX_SOURCE_BYTES: usize = 32 * 1024 * 1024;

static NEXT_SOCKET_SEQUENCE: AtomicU64 = AtomicU64::new(0);

/// One source file passed to the Hot Reload delta helper.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HotReloadSourceFile {
    pub file_path: String,
    pub text: String,
}

impl HotReloadSourceFile {
    pub fn new(file_path: impl Into<String>, text: impl Into<String>) -> Self {
        Self {
            file_path: file_path.into(),
            text: text.into(),
        }
    }
}

struct HookConnection {
    reader: BufReader<UnixStream>,
    writer: UnixStream,
}

impl HookConnection {
    fn new(stream: UnixStream) -> Result<Self, String> {
        let _ = stream.set_read_timeout(Some(HOOK_IO_TIMEOUT));
        let _ = stream.set_write_timeout(Some(HOOK_IO_TIMEOUT));
        let writer = stream
            .try_clone()
            .map_err(|error| format!("failed to clone hook socket: {error}"))?;
        Ok(Self {
            reader: BufReader::new(stream),
            writer,
        })
    }

    fn request(&mut self, request: &Value) -> Result<Value, String> {
        let mut line = serde_json::to_string(request)
            .map_err(|error| format!("failed to serialize hook request: {error}"))?;
        line.push('\n');
        self.writer
            .write_all(line.as_bytes())
            .and_then(|_| self.writer.flush())
            .map_err(|error| format!("failed to write hook request: {error}"))?;
        let mut response = String::new();
        self.reader
            .read_line(&mut response)
            .map_err(|error| format!("failed to read hook response: {error}"))?;
        if response.trim().is_empty() {
            return Err("MinkHotReloadHook closed the connection".to_string());
        }
        serde_json::from_str(response.trim())
            .map_err(|error| format!("invalid hook response JSON: {error}"))
    }
}

/// One editable module: its built assembly and the sources it was built from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HotReloadModule {
    pub assembly_path: PathBuf,
    pub project_dir: PathBuf,
    pub sources: Vec<HotReloadSourceFile>,
}

struct ModuleState {
    module: HotReloadModule,
    /// Files changed by each applied generation, replayed by the delta helper.
    history: Vec<Vec<HotReloadSourceFile>>,
}

impl ModuleState {
    fn name(&self) -> String {
        self.module
            .assembly_path
            .file_stem()
            .map(|stem| stem.to_string_lossy().into_owned())
            .unwrap_or_default()
    }

    /// Text of a source as of the last applied generation.
    fn committed_text(&self, path: &str) -> Option<&str> {
        self.history
            .iter()
            .rev()
            .flatten()
            .chain(&self.module.sources)
            .find(|source| source.file_path == path)
            .map(|source| source.text.as_str())
    }

    /// Files in `updated` that differ from what the process currently runs.
    fn changes(
        &self,
        updated: &[HotReloadSourceFile],
        owners: &HashMap<&str, PathBuf>,
    ) -> Vec<HotReloadSourceFile> {
        updated
            .iter()
            .filter(|file| match self.committed_text(&file.file_path) {
                Some(text) => text != file.text,
                // A new file belongs to the closest project; the helper rejects it.
                None => owners
                    .get(file.file_path.as_str())
                    .is_some_and(|owner| *owner == self.module.project_dir),
            })
            .cloned()
            .collect()
    }

    /// The full source set after `changed`, without files deleted from disk.
    fn sources_with(&self, changed: &[HotReloadSourceFile]) -> Vec<HotReloadSourceFile> {
        let mut sources: Vec<HotReloadSourceFile> = self
            .module
            .sources
            .iter()
            .filter(|source| Path::new(&source.file_path).exists())
            .map(|source| {
                let text = changed
                    .iter()
                    .find(|file| file.file_path == source.file_path)
                    .map(|file| file.text.as_str())
                    .or_else(|| self.committed_text(&source.file_path))
                    .unwrap_or(&source.text);
                HotReloadSourceFile::new(source.file_path.clone(), text)
            })
            .collect();
        sources.extend(
            changed
                .iter()
                .filter(|file| self.committed_text(&file.file_path).is_none())
                .cloned(),
        );
        sources
    }
}

type ModuleLoader = JoinHandle<Result<Vec<HotReloadModule>, String>>;

enum Modules {
    Loading(Option<ModuleLoader>),
    Ready(Vec<ModuleState>),
    Unavailable(String),
}

impl Modules {
    /// Waits for the background load started at launch.
    fn ready(&mut self) -> Result<&mut Vec<ModuleState>, String> {
        if let Modules::Loading(loader) = self {
            let loaded = loader
                .take()
                .map(ModuleLoader::join)
                .and_then(Result::ok)
                .unwrap_or_else(|| Err("project evaluation failed".to_string()));
            *self = match loaded.and_then(check_source_budget) {
                Ok(modules) => Modules::Ready(
                    modules
                        .into_iter()
                        .map(|module| ModuleState {
                            module,
                            history: Vec::new(),
                        })
                        .collect(),
                ),
                Err(reason) => Modules::Unavailable(reason),
            };
        }
        match self {
            Modules::Ready(modules) => Ok(modules),
            Modules::Unavailable(reason) => Err(reason.clone()),
            Modules::Loading(_) => Err("project evaluation failed".to_string()),
        }
    }
}

fn check_source_budget(modules: Vec<HotReloadModule>) -> Result<Vec<HotReloadModule>, String> {
    let bytes: usize = modules
        .iter()
        .flat_map(|module| &module.sources)
        .map(|source| source.text.len())
        .sum();
    if bytes > MAX_SOURCE_BYTES {
        return Err(format!(
            "the sources of the editable projects exceed the {} MB limit",
            MAX_SOURCE_BYTES / (1024 * 1024)
        ));
    }
    Ok(modules)
}

struct HotReloadEntry {
    hot_reload_dir: PathBuf,
    modules: Modules,
    batch_id: u64,
    next_request_id: u64,
    socket_path: PathBuf,
    connection_slot: Arc<Mutex<Option<UnixStream>>>,
    connection: Option<HookConnection>,
    stop: Arc<AtomicBool>,
    accept_thread: Option<JoinHandle<()>>,
    disabled: bool,
}

impl Drop for HotReloadEntry {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        self.connection.take();
        if let Ok(mut slot) = self.connection_slot.lock() {
            slot.take();
        }
        if let Some(thread) = self.accept_thread.take() {
            let _ = thread.join();
        }
        let _ = std::fs::remove_file(&self.socket_path);
    }
}

/// Hot Reload session manager (#259).
pub struct HotReloadSession {
    /// Locked only to find a session; each apply holds just its own entry.
    sessions: Mutex<HashMap<u64, Arc<Mutex<HotReloadEntry>>>>,
}

impl Default for HotReloadSession {
    fn default() -> Self {
        Self::new()
    }
}

impl HotReloadSession {
    pub fn new() -> Self {
        Self {
            sessions: Mutex::new(HashMap::new()),
        }
    }

    /// Binds the per-session startup-hook socket before the debuggee launches
    /// and returns the environment variables to inject into the process.
    pub fn prepare_launch_environment(
        &self,
        session_id: u64,
        hot_reload_dir: &Path,
        baseline_assembly_path: &Path,
        baseline_sources: Vec<HotReloadSourceFile>,
    ) -> Result<Vec<DebugEnvVar>, String> {
        let assembly_path = std::fs::canonicalize(baseline_assembly_path)
            .unwrap_or_else(|_| baseline_assembly_path.to_path_buf());
        let project_dir = baseline_sources
            .first()
            .and_then(|source| Path::new(&source.file_path).parent())
            .map(Path::to_path_buf)
            .unwrap_or_default();
        let module = HotReloadModule {
            assembly_path,
            project_dir,
            sources: baseline_sources,
        };
        self.prepare_launch_modules(session_id, hot_reload_dir, move || Ok(vec![module]))
    }

    /// Like [`Self::prepare_launch_environment`] for several modules. `load`
    /// runs on its own thread so that it does not delay the launch.
    pub fn prepare_launch_modules(
        &self,
        session_id: u64,
        hot_reload_dir: &Path,
        load: impl FnOnce() -> Result<Vec<HotReloadModule>, String> + Send + 'static,
    ) -> Result<Vec<DebugEnvVar>, String> {
        let hook_dll = hot_reload_dir.join(HOOK_DLL);
        let delta_dll = hot_reload_dir.join(DELTA_DLL);
        if !hook_dll.is_file() {
            return Err(format!(
                "MinkHotReloadHook.dll was not found in {}",
                hot_reload_dir.display()
            ));
        }
        if !delta_dll.is_file() {
            return Err(format!(
                "MinkHotReloadDelta.dll was not found in {}",
                hot_reload_dir.display()
            ));
        }
        // Clean up any stale entry for the same session before binding again.
        self.cleanup_session(session_id);

        let pid = std::process::id();
        let sequence = NEXT_SOCKET_SEQUENCE.fetch_add(1, Ordering::Relaxed);
        let socket_path = std::env::temp_dir().join(format!(
            "mink-hr-{pid}-{session_id}-{sequence}.sock"
        ));
        let _ = std::fs::remove_file(&socket_path);
        let listener = UnixListener::bind(&socket_path).map_err(|error| {
            format!(
                "failed to bind Hot Reload socket {}: {error}",
                socket_path.display()
            )
        })?;
        listener
            .set_nonblocking(true)
            .map_err(|error| format!("failed to configure Hot Reload listener: {error}"))?;
        let connection_slot: Arc<Mutex<Option<UnixStream>>> = Arc::new(Mutex::new(None));
        let stop = Arc::new(AtomicBool::new(false));
        let slot_for_thread = Arc::clone(&connection_slot);
        let stop_for_thread = Arc::clone(&stop);
        let accept_thread = thread::Builder::new()
            .name(format!("mink-hot-reload-accept-{session_id}"))
            .spawn(move || {
                while !stop_for_thread.load(Ordering::Relaxed) {
                    if slot_for_thread.lock().unwrap().is_some() {
                        break;
                    }
                    match listener.accept() {
                        Ok((stream, _)) => {
                            let _ = stream.set_nonblocking(false);
                            let _ = stream.set_read_timeout(Some(HOOK_IO_TIMEOUT));
                            let _ = stream.set_write_timeout(Some(HOOK_IO_TIMEOUT));
                            *slot_for_thread.lock().unwrap() = Some(stream);
                            break;
                        }
                        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                            thread::sleep(Duration::from_millis(5));
                        }
                        Err(_) => break,
                    }
                }
            })
            .map_err(|error| format!("failed to spawn Hot Reload accept thread: {error}"))?;

        let hook_path = std::fs::canonicalize(&hook_dll).unwrap_or(hook_dll);
        let hook_string = hook_path.to_string_lossy().into_owned();
        let startup_hooks = match std::env::var("DOTNET_STARTUP_HOOKS") {
            Ok(existing) if !existing.trim().is_empty() => {
                if existing.split(':').any(|entry| entry == hook_string) {
                    existing
                } else {
                    format!("{existing}:{hook_string}")
                }
            }
            _ => hook_string,
        };
        let env_vars = vec![
            DebugEnvVar {
                key: "DOTNET_MODIFIABLE_ASSEMBLIES".to_string(),
                value: "debug".to_string(),
            },
            DebugEnvVar {
                key: "DOTNET_STARTUP_HOOKS".to_string(),
                value: startup_hooks,
            },
            DebugEnvVar {
                key: "MINK_HOT_RELOAD_SOCKET".to_string(),
                value: socket_path.to_string_lossy().into_owned(),
            },
        ];

        let loader = thread::Builder::new()
            .name(format!("mink-hot-reload-load-{session_id}"))
            .spawn(load)
            .map_err(|error| format!("failed to spawn Hot Reload load thread: {error}"))?;
        let entry = HotReloadEntry {
            hot_reload_dir: std::fs::canonicalize(hot_reload_dir)
                .unwrap_or_else(|_| hot_reload_dir.to_path_buf()),
            modules: Modules::Loading(Some(loader)),
            batch_id: 0,
            next_request_id: 1,
            socket_path,
            connection_slot,
            connection: None,
            stop,
            accept_thread: Some(accept_thread),
            disabled: false,
        };
        self.sessions.lock().unwrap().insert(session_id, Arc::new(Mutex::new(entry)));
        Ok(env_vars)
    }

    /// Applies code changes to a running process via the startup hook and
    /// bundled Roslyn delta helper.
    pub fn apply_code_changes(
        &self,
        session_id: u64,
        updated_sources: Vec<HotReloadSourceFile>,
        references: Option<&[PathBuf]>,
    ) -> HotReloadApplyResult {
        self.apply_code_changes_checked(session_id, updated_sources, references, &|| true)
    }

    /// Applies code changes while rechecking that the debug session is still
    /// running before IO and at dispatch boundaries (#836).
    ///
    /// All modified modules are validated and emitted before any is applied
    /// (#837).
    pub fn apply_code_changes_checked(
        &self,
        session_id: u64,
        updated_sources: Vec<HotReloadSourceFile>,
        references: Option<&[PathBuf]>,
        is_running: &dyn Fn() -> bool,
    ) -> HotReloadApplyResult {
        if !is_running() {
            return running_required_result(session_id, None, false);
        }
        let Some(entry) = self.sessions.lock().unwrap().get(&session_id).cloned() else {
            return not_prepared_result(session_id);
        };
        let Ok(mut entry) = entry.try_lock() else {
            return failure_result(
                session_id,
                false,
                "Hot Reload is already applying changes to this process.",
                false,
            );
        };
        if entry.disabled {
            return disabled_result(session_id);
        }
        entry.batch_id += 1;
        let mut result = entry.apply_batch(session_id, updated_sources, references, is_running);
        result.batch_id = entry.batch_id;
        result
    }

    /// Closes the listener/stream and removes the per-session Unix socket. An
    /// apply still in flight releases them when it returns.
    pub fn cleanup_session(&self, session_id: u64) {
        let entry = self.sessions.lock().unwrap().remove(&session_id);
        drop(entry);
    }
}

/// A module whose delta was validated and emitted but not yet applied.
struct PendingModule {
    index: usize,
    name: String,
    changed: Vec<HotReloadSourceFile>,
    delta: Value,
}

impl HotReloadEntry {
    fn connect(&mut self, session_id: u64, is_running: &dyn Fn() -> bool) -> Result<(), Box<HotReloadApplyResult>> {
        if self.connection.is_some() {
            return Ok(());
        }
        let deadline = Instant::now() + HOOK_READY_TIMEOUT;
        loop {
            if !is_running() {
                return Err(Box::new(running_required_result(session_id, None, false)));
            }
            if let Some(stream) = self.connection_slot.lock().unwrap().take() {
                let connection = HookConnection::new(stream).map_err(|error| {
                    Box::new(failure_result(
                        session_id,
                        false,
                        &format!("Failed to open the Hot Reload hook connection: {error}. Rebuild and restart the target."),
                        true,
                    ))
                })?;
                self.connection = Some(connection);
                return Ok(());
            }
            if Instant::now() >= deadline {
                return Err(Box::new(failure_result(
                    session_id,
                    false,
                    "MinkHotReloadHook has not connected. The process must be launched with DOTNET_STARTUP_HOOKS pointing at MinkHotReloadHook.dll; rebuild and restart the target.",
                    true,
                )));
            }
            thread::sleep(Duration::from_millis(10));
        }
    }

    fn request(&mut self, mut request: Value) -> Result<Value, String> {
        request["id"] = json!(self.next_request_id);
        self.next_request_id += 1;
        self.connection
            .as_mut()
            .ok_or_else(|| "hook connection is closed".to_string())?
            .request(&request)
    }

    fn apply_batch(
        &mut self,
        session_id: u64,
        updated_sources: Vec<HotReloadSourceFile>,
        references: Option<&[PathBuf]>,
        is_running: &dyn Fn() -> bool,
    ) -> HotReloadApplyResult {
        let started = Instant::now();
        if updated_sources.iter().map(|source| source.text.len()).sum::<usize>() > MAX_SOURCE_BYTES {
            return failure_result(
                session_id,
                false,
                "Hot Reload rejected the batch: the updated sources exceed the size limit. No changes were applied.",
                true,
            );
        }
        if let Err(result) = self.connect(session_id, is_running) {
            return *result;
        }
        let capabilities = match self.request(json!({"command": "capabilities"})) {
            Ok(value) => value,
            Err(error) => {
                return failure_result(
                    session_id,
                    false,
                    &format!("Failed to query Hot Reload capabilities from the startup hook: {error}. Rebuild and restart the target."),
                    true,
                );
            }
        };
        if !is_running() {
            return running_required_result(session_id, None, false);
        }
        if capabilities.get("ok").and_then(Value::as_bool) != Some(true) {
            let detail = capabilities
                .get("error")
                .and_then(Value::as_str)
                .unwrap_or("capabilities request was rejected");
            return failure_result(
                session_id,
                false,
                &format!("Hot Reload capabilities query failed: {detail}"),
                true,
            );
        }
        if capabilities.get("is_supported").and_then(Value::as_bool) != Some(true) {
            return failure_result(
                session_id,
                false,
                "The target runtime does not support metadata updates (MetadataUpdater.IsSupported is false). Launch a Debug build with DOTNET_MODIFIABLE_ASSEMBLIES=debug, or rebuild and restart the process.",
                true,
            );
        }

        let hot_reload_dir = self.hot_reload_dir.clone();
        let modules = match self.modules.ready() {
            Ok(modules) => modules,
            Err(reason) => {
                return failure_result(
                    session_id,
                    false,
                    &format!("Hot Reload is unavailable: {reason}. Rebuild and restart the target."),
                    true,
                );
            }
        };
        let owners: HashMap<&str, PathBuf> = updated_sources
            .iter()
            .filter(|file| file.file_path.ends_with(".cs"))
            .filter_map(|file| {
                modules
                    .iter()
                    .filter(|state| Path::new(&file.file_path).starts_with(&state.module.project_dir))
                    .max_by_key(|state| state.module.project_dir.as_os_str().len())
                    .map(|state| (file.file_path.as_str(), state.module.project_dir.clone()))
            })
            .collect();

        let mut pending = Vec::new();
        let mut failed = Vec::new();
        let mut rude_edits = Vec::new();
        for (index, state) in modules.iter().enumerate() {
            let changed = state.changes(&updated_sources, &owners);
            if changed.is_empty() {
                continue;
            }
            let name = state.name();
            if !is_running() {
                return running_required_result(session_id, None, false);
            }
            if started.elapsed() > BATCH_TIMEOUT {
                failed.push((name, "validating the batch took too long".to_string()));
                break;
            }
            match emit_delta(&hot_reload_dir, &capabilities, state, &changed, references) {
                Ok(Some(delta)) => pending.push(PendingModule {
                    index,
                    name,
                    changed,
                    delta,
                }),
                Ok(None) => {}
                Err((reason, edits)) => {
                    failed.push((name, reason));
                    rude_edits.extend(edits);
                }
            }
        }
        if !is_running() {
            return running_required_result(session_id, None, false);
        }
        if !failed.is_empty() {
            let named = failed
                .iter()
                .map(|(name, reason)| format!("{name}: {reason}"))
                .collect::<Vec<_>>()
                .join("; ");
            let mut result = failure_result(
                session_id,
                false,
                &format!("Hot Reload applied no changes. {named}. Rebuild and restart to apply them; source files were left unchanged."),
                true,
            );
            result.rude_edits = rude_edits;
            if !result.rude_edits.is_empty() {
                result.error_message = None;
            }
            result.modules = failed
                .into_iter()
                .map(|(name, reason)| module_result(name, HotReloadModuleStatus::Failed, Some(reason)))
                .chain(pending.into_iter().map(|module| {
                    module_result(module.name, HotReloadModuleStatus::Unattempted, None)
                }))
                .collect();
            return result;
        }
        if pending.is_empty() {
            return HotReloadApplyResult {
                outcome: HotReloadApplyOutcome::NoChanges,
                error_message: None,
                ..failure_result(session_id, false, "No supported code changes were detected.", false)
            };
        }
        self.dispatch_batch(session_id, pending, is_running)
    }

    fn dispatch_batch(
        &mut self,
        session_id: u64,
        pending: Vec<PendingModule>,
        is_running: &dyn Fn() -> bool,
    ) -> HotReloadApplyResult {
        let mut statuses: Vec<HotReloadModuleResult> = pending
            .iter()
            .map(|module| {
                module_result(module.name.clone(), HotReloadModuleStatus::Unattempted, None)
            })
            .collect();
        for (position, module) in pending.iter().enumerate() {
            if !is_running() {
                if position == 0 {
                    return running_required_result(session_id, None, false);
                }
                self.disabled = true;
                return partial_result(session_id, statuses, "the debuggee stopped running");
            }
            let field = |name: &str| module.delta.get(name).and_then(Value::as_str).unwrap_or("");
            let response = self.request(json!({
                "command": "apply",
                "module_id": field("module_id"),
                "assembly_name": field("assembly_name"),
                "metadata_delta_b64": field("metadata_delta_b64"),
                "il_delta_b64": field("il_delta_b64"),
                "pdb_delta_b64": field("pdb_delta_b64"),
            }));
            // An acknowledged delta is applied even if the debuggee stops right
            // after; only a lost acknowledgement leaves the outcome unknown.
            match response {
                Ok(response) if response.get("ok").and_then(Value::as_bool) == Some(true) => {
                    statuses[position].status = HotReloadModuleStatus::Acknowledged;
                }
                Ok(response) => {
                    let detail = response
                        .get("error")
                        .and_then(Value::as_str)
                        .unwrap_or("the runtime rejected the delta")
                        .to_string();
                    statuses[position].status = HotReloadModuleStatus::Failed;
                    statuses[position].reason = Some(detail.clone());
                    if position > 0 {
                        self.disabled = true;
                        return partial_result(session_id, statuses, &detail);
                    }
                    let mut result = failure_result(
                        session_id,
                        false,
                        &format!("The running process rejected the Hot Reload delta: {detail}. Rebuild and restart the target."),
                        true,
                    );
                    result.modules = statuses;
                    return result;
                }
                Err(error) => {
                    statuses[position].status = HotReloadModuleStatus::Unknown;
                    statuses[position].reason = Some(error);
                    self.disabled = true;
                    let mut result = uncertain_result(session_id);
                    result.modules = statuses;
                    return result;
                }
            }
        }

        // Baselines advance only when every module was acknowledged.
        let mut files = std::collections::HashSet::new();
        let mut generation = 0;
        if let Modules::Ready(modules) = &mut self.modules {
            for module in pending {
                files.extend(module.changed.iter().map(|file| file.file_path.clone()));
                let history = &mut modules[module.index].history;
                history.push(module.changed);
                generation = generation.max(history.len());
            }
        }
        let applied_file_count = files.len() as u32;
        let mut result = failure_result(
            session_id,
            true,
            &format!("Applied Hot Reload to {applied_file_count} source file(s) (generation {generation})."),
            false,
        );
        result.outcome = HotReloadApplyOutcome::Applied;
        result.applied_file_count = applied_file_count;
        result.error_message = None;
        result.modules = statuses;
        result
    }
}

/// Validates and emits one module's delta; `None` when nothing changed in it.
fn emit_delta(
    hot_reload_dir: &Path,
    capabilities: &Value,
    state: &ModuleState,
    changed: &[HotReloadSourceFile],
    references: Option<&[PathBuf]>,
) -> Result<Option<Value>, (String, Vec<HotReloadRudeEdit>)> {
    let path = &state.module.assembly_path;
    let (module_id, assembly_name) = find_assembly_identity(capabilities, path);
    let any_loaded = capabilities
        .get("assemblies")
        .and_then(Value::as_array)
        .is_some_and(|assemblies| !assemblies.is_empty());
    if module_id.is_none() && any_loaded {
        return Err(("the module is not loaded by the process yet".to_string(), Vec::new()));
    }
    let mut request = json!({
        "baseline_assembly_path": path.to_string_lossy(),
        "baseline_sources": source_files_to_json(&state.module.sources),
        "history": Value::Array(state.history.iter().map(|step| source_files_to_json(step)).collect()),
        "updated_sources": source_files_to_json(&state.sources_with(changed)),
        "generation": state.history.len() + 1,
    });
    if let Some(references) = references.filter(|references| !references.is_empty()) {
        request["references"] = json!(references);
    }
    if let Some(module_id) = module_id {
        request["module_id"] = json!(module_id);
    }
    if let Some(assembly_name) = assembly_name {
        request["assembly_name"] = json!(assembly_name);
    }
    let output = run_delta_helper(hot_reload_dir, &request)
        .map_err(|error| (format!("delta helper failed: {error}"), Vec::new()))?;
    if let Some(error) = output
        .get("error")
        .and_then(Value::as_str)
        .filter(|message| !message.is_empty())
    {
        return Err((format!("delta calculation failed: {error}"), Vec::new()));
    }
    let rude_edits: Vec<HotReloadRudeEdit> = output
        .get("rude_edits")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .map(|item| {
                    let text = |name: &str| item.get(name).and_then(Value::as_str);
                    HotReloadRudeEdit {
                        code: text("code").unwrap_or("").to_string(),
                        message: text("message").unwrap_or("").to_string(),
                        file_path: text("file").map(str::to_string),
                        line: item.get("line").and_then(Value::as_u64).map(|line| line as u32),
                    }
                })
                .collect()
        })
        .unwrap_or_default();
    if let Some(first) = rude_edits.first() {
        let reason = format!(
            "{} unsupported edit(s), for example: {}",
            rude_edits.len(),
            first.message
        );
        return Err((reason, rude_edits));
    }
    Ok(output
        .get("applied_deltas")
        .and_then(Value::as_array)
        .and_then(|deltas| deltas.first())
        .cloned())
}

fn module_result(
    assembly_name: String,
    status: HotReloadModuleStatus,
    reason: Option<String>,
) -> HotReloadModuleResult {
    HotReloadModuleResult {
        assembly_name,
        status,
        reason,
    }
}

fn partial_result(
    session_id: u64,
    modules: Vec<HotReloadModuleResult>,
    detail: &str,
) -> HotReloadApplyResult {
    let summary = format!(
        "Hot Reload applied only some modules because {detail}. Updates cannot be rolled back; Hot Reload is off for this process. Rebuild and restart the target."
    );
    let mut result = failure_result(session_id, false, &summary, true);
    result.outcome = HotReloadApplyOutcome::PartiallyApplied;
    result.modules = modules;
    result
}

fn source_files_to_json(files: &[HotReloadSourceFile]) -> Value {
    Value::Array(
        files
            .iter()
            .map(|file| {
                json!({
                    "file_path": file.file_path,
                    "text": file.text,
                })
            })
            .collect(),
    )
}

fn find_assembly_identity(
    capabilities: &Value,
    baseline_assembly_path: &Path,
) -> (Option<String>, Option<String>) {
    let baseline_canonical = std::fs::canonicalize(baseline_assembly_path)
        .unwrap_or_else(|_| baseline_assembly_path.to_path_buf());
    let baseline_stem = baseline_assembly_path
        .file_stem()
        .and_then(|stem| stem.to_str())
        .map(str::to_string);
    let mut name_match: Option<(String, String)> = None;
    if let Some(assemblies) = capabilities.get("assemblies").and_then(Value::as_array) {
        for assembly in assemblies {
            let name = assembly.get("name").and_then(Value::as_str);
            let module_version_id = assembly.get("module_version_id").and_then(Value::as_str);
            let path = assembly.get("path").and_then(Value::as_str);
            let (Some(name), Some(module_version_id)) = (name, module_version_id) else {
                continue;
            };
            if let Some(path) = path {
                let candidate = Path::new(path);
                let candidate_canonical =
                    std::fs::canonicalize(candidate).unwrap_or_else(|_| candidate.to_path_buf());
                if candidate_canonical == baseline_canonical {
                    return (
                        Some(module_version_id.to_string()),
                        Some(name.to_string()),
                    );
                }
            }
            if name_match.is_none()
                && baseline_stem.as_deref().is_some_and(|stem| stem == name)
            {
                name_match = Some((module_version_id.to_string(), name.to_string()));
            }
        }
    }
    match name_match {
        Some((module_id, name)) => (Some(module_id), Some(name)),
        None => (None, baseline_stem),
    }
}

fn resolve_roslyn_dir(hot_reload_dir: &Path) -> Option<PathBuf> {
    if let Ok(configured) = std::env::var("MINK_ROSLYN_DIR") {
        let path = PathBuf::from(configured);
        if path.is_dir() {
            return Some(path);
        }
    }
    if let Some(parent) = hot_reload_dir.parent() {
        let sibling = parent.join("roslyn-language-server");
        if sibling.is_dir() {
            return Some(sibling);
        }
    }
    let nested = hot_reload_dir.join("roslyn-language-server");
    if nested.is_dir() {
        return Some(nested);
    }
    None
}

fn run_delta_helper(hot_reload_dir: &Path, request: &Value) -> Result<Value, String> {
    let delta_dll = hot_reload_dir.join(DELTA_DLL);
    let dotnet = std::env::var_os("DOTNET_HOST_PATH").unwrap_or_else(|| "dotnet".into());
    let mut command = Command::new(dotnet);
    command
        .arg(&delta_dll)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(roslyn_dir) = resolve_roslyn_dir(hot_reload_dir) {
        command.env("MINK_ROSLYN_DIR", roslyn_dir);
    }
    let mut child = command.spawn().map_err(|error| {
        format!(
            "failed to launch {}: {error}",
            delta_dll.display()
        )
    })?;
    let mut stdin = child.stdin.take().ok_or("delta helper stdin unavailable")?;
    let request_bytes = serde_json::to_vec(request)
        .map_err(|error| format!("failed to encode delta request: {error}"))?;
    stdin
        .write_all(&request_bytes)
        .map_err(|error| format!("failed to write delta request: {error}"))?;
    drop(stdin);

    let stdout = child.stdout.take().ok_or("delta helper stdout unavailable")?;
    let stderr = child.stderr.take().ok_or("delta helper stderr unavailable")?;
    let stdout_thread = thread::spawn(move || {
        let mut buffer = Vec::new();
        let _ = stdout.take(32 * 1024 * 1024).read_to_end(&mut buffer);
        buffer
    });
    let stderr_thread = thread::spawn(move || {
        let mut buffer = Vec::new();
        let _ = stderr.take(1024 * 1024).read_to_end(&mut buffer);
        buffer
    });

    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() < DELTA_TIMEOUT => {
                thread::sleep(Duration::from_millis(20));
            }
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                let _ = stdout_thread.join();
                let _ = stderr_thread.join();
                return Err(format!(
                    "hot reload delta calculation timed out after {}s",
                    DELTA_TIMEOUT.as_secs()
                ));
            }
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                let _ = stdout_thread.join();
                let _ = stderr_thread.join();
                return Err(format!("failed waiting for delta helper: {error}"));
            }
        }
    };
    let stdout_bytes = stdout_thread.join().unwrap_or_default();
    let stderr_bytes = stderr_thread.join().unwrap_or_default();
    let stdout_text = String::from_utf8_lossy(&stdout_bytes);
    let stderr_text = String::from_utf8_lossy(&stderr_bytes);
    if !status.success() {
        return Err(format!(
            "delta helper exited with {}: {}",
            status,
            stderr_text.trim()
        ));
    }
    parse_delta_response(&stdout_text, &stderr_text)
}

fn parse_delta_response(stdout_text: &str, stderr_text: &str) -> Result<Value, String> {
    let trimmed = stdout_text.trim();
    if trimmed.is_empty() {
        return Err(format!(
            "delta helper produced no output{}",
            if stderr_text.trim().is_empty() {
                String::new()
            } else {
                format!(" ({})", stderr_text.trim())
            }
        ));
    }
    if let Ok(value) = serde_json::from_str::<Value>(trimmed) {
        return Ok(value);
    }
    for line in trimmed.lines().rev() {
        let line = line.trim();
        if line.starts_with('{')
            && let Ok(value) = serde_json::from_str::<Value>(line)
        {
            return Ok(value);
        }
    }
    Err(format!(
        "invalid delta helper JSON output (stderr: {})",
        stderr_text.trim()
    ))
}

const UNCERTAIN_HOT_RELOAD_SUMMARY: &str = "The Hot Reload update was dispatched but could not be confirmed, so application is uncertain. No further Hot Reload will be attempted for this process; rebuild and restart the target.";

pub(crate) fn not_prepared_result(session_id: u64) -> HotReloadApplyResult {
    failure_result(
        session_id,
        false,
        "Hot Reload was not prepared for this session. Attached processes cannot be hot reloaded unless launched with DOTNET_MODIFIABLE_ASSEMBLIES=debug and MinkHotReloadHook; rebuild and restart the target.",
        true,
    )
}

pub(crate) fn running_required_result(
    session_id: u64,
    stage: Option<DebugSessionStage>,
    process_closed: bool,
) -> HotReloadApplyResult {
    let (summary, requires_rebuild_and_restart) = if process_closed {
        (
            "Hot Reload requires a running debug session process. No update was applied or queued; restart the debug session and choose Apply Code Changes again.".to_string(),
            true,
        )
    } else {
        match stage {
            Some(DebugSessionStage::Paused) => (
                "Hot Reload is unavailable while the debug session is paused. No update was applied or queued; resume the debuggee, then choose Apply Code Changes again.".to_string(),
                false,
            ),
            Some(DebugSessionStage::Ready | DebugSessionStage::Starting) => (
                "Hot Reload requires a running debug session. No update was applied or queued; wait for the debug session to start, then choose Apply Code Changes again.".to_string(),
                false,
            ),
            Some(DebugSessionStage::Stopping | DebugSessionStage::Exited | DebugSessionStage::Failed) => (
                "Hot Reload requires a running debug session. No update was applied or queued; restart the debug session and choose Apply Code Changes again.".to_string(),
                true,
            ),
            Some(DebugSessionStage::Running) | None => (
                "Hot Reload requires a running debug session. No update was applied or queued; resume the debug session, then choose Apply Code Changes again.".to_string(),
                false,
            ),
        }
    };
    HotReloadApplyResult {
        session_id,
        applied: false,
        applied_file_count: 0,
        outcome: HotReloadApplyOutcome::RunningRequired,
        summary,
        rude_edits: Vec::new(),
        requires_rebuild_and_restart,
        error_message: None,
        batch_id: 0,
        modules: Vec::new(),
    }
}

fn uncertain_result(session_id: u64) -> HotReloadApplyResult {
    let mut result = failure_result(session_id, false, UNCERTAIN_HOT_RELOAD_SUMMARY, true);
    result.outcome = HotReloadApplyOutcome::Uncertain;
    result
}

fn disabled_result(session_id: u64) -> HotReloadApplyResult {
    let mut result = failure_result(
        session_id,
        false,
        "Hot Reload is disabled for this process after an uncertain or partial update; rebuild and restart the target.",
        true,
    );
    result.outcome = HotReloadApplyOutcome::Uncertain;
    result
}

fn failure_result(
    session_id: u64,
    applied: bool,
    message: &str,
    requires_rebuild_and_restart: bool,
) -> HotReloadApplyResult {
    HotReloadApplyResult {
        session_id,
        applied,
        applied_file_count: 0,
        outcome: HotReloadApplyOutcome::Rejected,
        summary: message.to_string(),
        rude_edits: Vec::new(),
        requires_rebuild_and_restart,
        batch_id: 0,
        modules: Vec::new(),
        error_message: Some(message.to_string()),
    }
}
