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
    DebugEnvVar, DebugSessionStage, HotReloadApplyOutcome, HotReloadApplyResult, HotReloadRudeEdit,
};

const HOOK_DLL: &str = "MinkHotReloadHook.dll";
const DELTA_DLL: &str = "MinkHotReloadDelta.dll";
const HOOK_READY_TIMEOUT: Duration = Duration::from_secs(3);
const HOOK_IO_TIMEOUT: Duration = Duration::from_secs(5);
const DELTA_TIMEOUT: Duration = Duration::from_secs(30);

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

struct HotReloadEntry {
    hot_reload_dir: PathBuf,
    baseline_assembly_path: PathBuf,
    baseline_sources: Vec<HotReloadSourceFile>,
    generation: u32,
    next_request_id: u64,
    socket_path: PathBuf,
    connection_slot: Arc<Mutex<Option<UnixStream>>>,
    connection: Option<HookConnection>,
    stop: Arc<AtomicBool>,
    accept_thread: Option<JoinHandle<()>>,
    disabled_reason: Option<String>,
}

/// Hot Reload session manager (#259).
pub struct HotReloadSession {
    sessions: Mutex<HashMap<u64, HotReloadEntry>>,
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

        let canonical_assembly = std::fs::canonicalize(baseline_assembly_path)
            .unwrap_or_else(|_| baseline_assembly_path.to_path_buf());
        let entry = HotReloadEntry {
            hot_reload_dir: std::fs::canonicalize(hot_reload_dir)
                .unwrap_or_else(|_| hot_reload_dir.to_path_buf()),
            baseline_assembly_path: canonical_assembly,
            baseline_sources,
            generation: 0,
            next_request_id: 1,
            socket_path,
            connection_slot,
            connection: None,
            stop,
            accept_thread: Some(accept_thread),
            disabled_reason: None,
        };
        self.sessions.lock().unwrap().insert(session_id, entry);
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
        let mut sessions = self.sessions.lock().unwrap();
        let Some(entry) = sessions.get_mut(&session_id) else {
            return not_prepared_result(session_id);
        };
        if let Some(reason) = entry.disabled_reason.clone() {
            return disabled_result(session_id, &reason);
        }
        if !is_running() {
            return running_required_result(session_id, None, false);
        }

        // Wait for the startup hook to connect.
        if entry.connection.is_none() {
            let deadline = Instant::now() + HOOK_READY_TIMEOUT;
            loop {
                if !is_running() {
                    return running_required_result(session_id, None, false);
                }
                if let Some(stream) = entry.connection_slot.lock().unwrap().take() {
                    match HookConnection::new(stream) {
                        Ok(connection) => {
                            entry.connection = Some(connection);
                            break;
                        }
                        Err(error) => {
                            return failure_result(
                                session_id,
                                false,
                                &format!(
                                    "Could not initialize the Hot Reload startup-hook connection: {error}. Rebuild and restart the target."
                                ),
                                true,
                            );
                        }
                    }
                }
                if Instant::now() >= deadline {
                    return failure_result(
                        session_id,
                        false,
                        "MinkHotReloadHook did not connect. Ensure the target was launched with DOTNET_MODIFIABLE_ASSEMBLIES=debug, DOTNET_STARTUP_HOOKS, and MINK_HOT_RELOAD_SOCKET; rebuild and restart the target.",
                        true,
                    );
                }
                thread::sleep(Duration::from_millis(10));
            }
        }

        if !is_running() {
            return running_required_result(session_id, None, false);
        }
        let capabilities_id = next_request_id(entry);
        let capabilities = match entry
            .connection
            .as_mut()
            .expect("hook connection present")
            .request(&json!({ "id": capabilities_id, "command": "capabilities" }))
        {
            Ok(value) => value,
            Err(error) => {
                return failure_result(
                    session_id,
                    false,
                    &format!(
                        "Failed to query Hot Reload capabilities from the startup hook: {error}. Rebuild and restart the target."
                    ),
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
        if capabilities
            .get("is_supported")
            .and_then(Value::as_bool)
            != Some(true)
        {
            return failure_result(
                session_id,
                false,
                "The target runtime does not support metadata updates (MetadataUpdater.IsSupported is false). Launch a Debug build with DOTNET_MODIFIABLE_ASSEMBLIES=debug, or rebuild and restart the process.",
                true,
            );
        }

        let (matched_module_id, matched_assembly_name) = find_assembly_identity(
            &capabilities,
            &entry.baseline_assembly_path,
        );

        let mut delta_request = json!({
            "baseline_assembly_path": entry.baseline_assembly_path.to_string_lossy(),
            "baseline_sources": source_files_to_json(&entry.baseline_sources),
            "updated_sources": source_files_to_json(&updated_sources),
            "generation": entry.generation + 1,
        });
        if let Some(references) = references
            && !references.is_empty()
        {
            delta_request["references"] = Value::Array(
                references
                    .iter()
                    .map(|path| Value::String(path.to_string_lossy().into_owned()))
                    .collect(),
            );
        }
        if let Some(module_id) = &matched_module_id {
            delta_request["module_id"] = Value::String(module_id.clone());
        }
        if let Some(assembly_name) = &matched_assembly_name {
            delta_request["assembly_name"] = Value::String(assembly_name.clone());
        }

        if !is_running() {
            return running_required_result(session_id, None, false);
        }
        let delta_output = match run_delta_helper(&entry.hot_reload_dir, &delta_request) {
            Ok(output) => output,
            Err(error) => {
                return failure_result(
                    session_id,
                    false,
                    &format!(
                        "Hot Reload delta helper failed: {error}. Rebuild and restart the target."
                    ),
                    true,
                );
            }
        };
        if !is_running() {
            return running_required_result(session_id, None, false);
        }
        if let Some(error) = delta_output
            .get("error")
            .and_then(Value::as_str)
            .filter(|message| !message.is_empty())
        {
            return failure_result(
                session_id,
                false,
                &format!("Hot Reload delta calculation failed: {error}"),
                true,
            );
        }
        let rude_edits: Vec<HotReloadRudeEdit> = delta_output
            .get("rude_edits")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .map(|item| HotReloadRudeEdit {
                        code: item
                            .get("code")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string(),
                        message: item
                            .get("message")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string(),
                        file_path: item
                            .get("file")
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        line: item
                            .get("line")
                            .and_then(Value::as_u64)
                            .map(|line| line as u32),
                    })
                    .collect()
            })
            .unwrap_or_default();
        if !rude_edits.is_empty() {
            let first = rude_edits
                .first()
                .map(|edit| edit.message.as_str())
                .unwrap_or("unsupported edit");
            return HotReloadApplyResult {
                session_id,
                applied: false,
                applied_file_count: 0,
                outcome: HotReloadApplyOutcome::Rejected,
                summary: format!(
                    "Hot Reload rejected {} unsupported edit(s) (for example: {first}). Rebuild and restart to apply them; source files were left unchanged.",
                    rude_edits.len()
                ),
                rude_edits,
                requires_rebuild_and_restart: true,
                error_message: None,
            };
        }
        let applied_deltas: Vec<&Value> = delta_output
            .get("applied_deltas")
            .and_then(Value::as_array)
            .map(|items| items.iter().collect())
            .unwrap_or_default();
        if applied_deltas.is_empty() {
            return HotReloadApplyResult {
                session_id,
                applied: false,
                applied_file_count: 0,
                outcome: HotReloadApplyOutcome::NoChanges,
                summary: "No supported code changes were detected.".to_string(),
                rude_edits: Vec::new(),
                requires_rebuild_and_restart: false,
                error_message: None,
            };
        }

        let mut applied_any_delta = false;
        for delta in &applied_deltas {
            if !is_running() {
                return if applied_any_delta {
                    uncertain_result(session_id, entry)
                } else {
                    running_required_result(session_id, None, false)
                };
            }
            let request_id = next_request_id(entry);
            let apply_request = json!({
                "id": request_id,
                "command": "apply",
                "module_id": delta.get("module_id").and_then(Value::as_str).unwrap_or(""),
                "assembly_name": delta.get("assembly_name").and_then(Value::as_str).unwrap_or(""),
                "metadata_delta_b64": delta.get("metadata_delta_b64").and_then(Value::as_str).unwrap_or(""),
                "il_delta_b64": delta.get("il_delta_b64").and_then(Value::as_str).unwrap_or(""),
                "pdb_delta_b64": delta.get("pdb_delta_b64").and_then(Value::as_str).unwrap_or(""),
            });
            let request_result = entry
                .connection
                .as_mut()
                .expect("hook connection present")
                .request(&apply_request);
            if !is_running() {
                return uncertain_result(session_id, entry);
            }
            let response = match request_result {
                Ok(value) => value,
                Err(error) => {
                    return failure_result(
                        session_id,
                        false,
                        &format!(
                            "Failed to send the Hot Reload delta to the running process: {error}. Rebuild and restart the target."
                        ),
                        true,
                    );
                }
            };
            if response.get("ok").and_then(Value::as_bool) != Some(true) {
                let detail = response
                    .get("error")
                    .and_then(Value::as_str)
                    .unwrap_or("the runtime rejected the delta");
                return failure_result(
                    session_id,
                    false,
                    &format!(
                        "The running process rejected the Hot Reload delta: {detail}. Rebuild and restart the target."
                    ),
                    true,
                );
            }
            applied_any_delta = true;
        }
        if !is_running() {
            return uncertain_result(session_id, entry);
        }

        entry.generation = entry.generation.saturating_add(1);
        entry.baseline_sources = updated_sources;
        let unique_files: std::collections::HashSet<&str> = entry
            .baseline_sources
            .iter()
            .map(|source| source.file_path.as_str())
            .collect();
        let applied_file_count = unique_files.len() as u32;
        HotReloadApplyResult {
            session_id,
            applied: true,
            applied_file_count,
            outcome: HotReloadApplyOutcome::Applied,
            summary: format!(
                "Applied Hot Reload to {applied_file_count} source file(s) (generation {}).",
                entry.generation
            ),
            rude_edits: Vec::new(),
            requires_rebuild_and_restart: false,
            error_message: None,
        }
    }

    /// Closes the listener/stream and removes the per-session Unix socket.
    pub fn cleanup_session(&self, session_id: u64) {
        let entry = self.sessions.lock().unwrap().remove(&session_id);
        if let Some(mut entry) = entry {
            cleanup_entry(&mut entry);
        }
    }
}

impl Drop for HotReloadSession {
    fn drop(&mut self) {
        let entries: Vec<(u64, HotReloadEntry)> = {
            let mut sessions = self.sessions.lock().unwrap();
            sessions.drain().collect()
        };
        for (_session_id, mut entry) in entries {
            cleanup_entry(&mut entry);
        }
    }
}

fn cleanup_entry(entry: &mut HotReloadEntry) {
    entry.stop.store(true, Ordering::Relaxed);
    entry.connection.take();
    if let Some(stream) = entry.connection_slot.lock().unwrap().take() {
        drop(stream);
    }
    if let Some(thread) = entry.accept_thread.take() {
        let _ = thread.join();
    }
    let _ = std::fs::remove_file(&entry.socket_path);
}

fn next_request_id(entry: &mut HotReloadEntry) -> u64 {
    let id = entry.next_request_id;
    entry.next_request_id += 1;
    id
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

const UNCERTAIN_HOT_RELOAD_SUMMARY: &str = "The debug session state changed after the Hot Reload update was dispatched, so application is uncertain. No further Hot Reload will be attempted for this process; rebuild and restart the target.";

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
    }
}

fn uncertain_result(session_id: u64, entry: &mut HotReloadEntry) -> HotReloadApplyResult {
    entry.disabled_reason = Some(UNCERTAIN_HOT_RELOAD_SUMMARY.to_string());
    HotReloadApplyResult {
        session_id,
        applied: false,
        applied_file_count: 0,
        outcome: HotReloadApplyOutcome::Uncertain,
        summary: UNCERTAIN_HOT_RELOAD_SUMMARY.to_string(),
        rude_edits: Vec::new(),
        requires_rebuild_and_restart: true,
        error_message: Some(UNCERTAIN_HOT_RELOAD_SUMMARY.to_string()),
    }
}

fn disabled_result(session_id: u64, _reason: &str) -> HotReloadApplyResult {
    let summary =
        "Hot Reload is disabled for this process after an uncertain update; rebuild and restart the target.";
    HotReloadApplyResult {
        session_id,
        applied: false,
        applied_file_count: 0,
        outcome: HotReloadApplyOutcome::Uncertain,
        summary: summary.to_string(),
        rude_edits: Vec::new(),
        requires_rebuild_and_restart: true,
        error_message: Some(summary.to_string()),
    }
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
        error_message: Some(message.to_string()),
    }
}
