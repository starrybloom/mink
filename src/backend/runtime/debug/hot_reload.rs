//! Hot Reload delta orchestration over the debugger DAP path (#259, #837).
//!
//! The bundled `tools/hot-reload/MinkHotReloadDelta` helper reads a JSON
//! request on stdin and prints a JSON response with base64 metadata/IL/PDB
//! deltas, line updates, or structured rude edits. Deltas are applied through
//! the patched netcoredbg `minkApplyDeltas` DAP request.

use std::borrow::Cow;
use std::collections::hash_map::DefaultHasher;
use std::collections::{HashMap, HashSet};
use std::fs::OpenOptions;
use std::hash::{Hash, Hasher};
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use crate::debug::breakpoints::canonicalize_or_normalize;
use crate::debug::dap::DapModuleEvent;
use crate::debug::line_diff::line_blocks;
use crate::debug::model::{
    DebugSessionStage, HotReloadApplyOutcome, HotReloadApplyResult,
    HotReloadModuleResult, HotReloadModuleStatus, HotReloadRudeEdit,
};

const DELTA_DLL: &str = "MinkHotReloadDelta.dll";
const DELTA_TIMEOUT: Duration = Duration::from_secs(30);
/// Validation and application of all modified modules together must finish within this.
const BATCH_TIMEOUT: Duration = Duration::from_secs(60);
const MAX_SOURCE_BYTES: usize = 32 * 1024 * 1024;
const EMPTY_LINE_UPDATES: [u8; 4] = 0u32.to_le_bytes();

pub const HANDLERS_SKIPPED_NOTE: &str = "the application's metadata update handlers could not run";
const SYMBOLS_NOT_UPDATED_NOTE: &str =
    "the code delta was applied but debug symbols were not updated; source lines may be wrong";

static NEXT_SESSION_DIR: AtomicU64 = AtomicU64::new(0);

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

/// One module reported loaded by the debug adapter.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HotReloadLoadedModule {
    pub module_version_id: String,
    pub name: String,
    pub path: Option<String>,
}

/// Delta files written for one `minkApplyDeltas` request.
pub struct HotReloadApplyFiles {
    pub module_path: PathBuf,
    pub metadata_path: PathBuf,
    pub il_path: PathBuf,
    pub pdb_path: PathBuf,
    pub line_updates_path: PathBuf,
}

/// Result fields returned by `minkApplyDeltas` after code application.
/// `codeApplied = false` is mapped to `HotReloadTransportError::Rejected`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HotReloadApplyResponse {
    pub symbols_applied: bool,
    pub handlers_run: bool,
    /// False when the adapter paused the app for the apply and could not
    /// resume it. Missing in older adapters means true.
    pub resumed: bool,
    pub message: Option<String>,
}

/// Transport outcome for one `minkApplyDeltas` request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HotReloadTransportError {
    /// The adapter explicitly rejected the request before applying code.
    Rejected(String),
    /// The response was lost, timed out, or could not be interpreted.
    Unknown(String),
}

/// One shifted old-line range from the line updates file (zero-based, end exclusive).
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct LineShiftBlock {
    pub old_start: i32,
    pub old_end_exclusive: i32,
    pub new_start: i32,
}

/// Parsed line updates for one source path.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct LineUpdateSource {
    pub path: String,
    pub blocks: Vec<LineShiftBlock>,
}

impl LineUpdateSource {
    pub(crate) fn shift_line(&self, line: u32) -> Option<u32> {
        if line == 0 {
            return None;
        }
        let old_exclusive = i64::from(line) - 1;
        let block = self.blocks.iter().find(|block| {
            old_exclusive >= i64::from(block.old_start)
                && old_exclusive < i64::from(block.old_end_exclusive)
        })?;
        let new_line = old_exclusive
            + (i64::from(block.new_start) - i64::from(block.old_start))
            + 1;
        (new_line > 0 && new_line <= i64::from(u32::MAX)).then_some(new_line as u32)
    }
}

pub(crate) fn parse_line_updates(encoded: &str) -> Result<Vec<LineUpdateSource>, String> {
    let bytes = base64_decode(encoded)?;
    let mut pos = 0usize;
    let read_u32 = |pos: &mut usize| -> Result<u32, String> {
        let slice = bytes
            .get(*pos..*pos + 4)
            .ok_or_else(|| "truncated line updates".to_string())?;
        *pos += 4;
        Ok(u32::from_le_bytes(slice.try_into().unwrap()))
    };
    let read_i32 = |pos: &mut usize| -> Result<i32, String> {
        let slice = bytes
            .get(*pos..*pos + 4)
            .ok_or_else(|| "truncated line updates".to_string())?;
        *pos += 4;
        Ok(i32::from_le_bytes(slice.try_into().unwrap()))
    };
    let source_count = read_u32(&mut pos)? as usize;
    if source_count >= 0xfeefee {
        return Err("implausible line updates source count".to_string());
    }
    let mut sources = Vec::with_capacity(source_count.min(64));
    for _ in 0..source_count {
        let path_len = read_u32(&mut pos)? as usize;
        let path_bytes = bytes
            .get(pos..pos + path_len)
            .ok_or_else(|| "truncated line updates path".to_string())?;
        pos += path_len;
        let path = String::from_utf8(path_bytes.to_vec())
            .map_err(|_| "invalid UTF-8 line updates path".to_string())?;
        let pair_count = read_u32(&mut pos)? as usize;
        let mut pairs = Vec::with_capacity(pair_count.min(4096));
        for _ in 0..pair_count {
            let new_line = read_i32(&mut pos)?;
            let old_line = read_i32(&mut pos)?;
            pairs.push((new_line, old_line));
        }
        let mut blocks = Vec::new();
        let mut open: Option<(i32, i32)> = None;
        for (new_line, old_line) in pairs {
            if new_line != old_line {
                if let Some((start_new, start_old)) = open.take() {
                    blocks.push(LineShiftBlock {
                        old_start: start_old,
                        old_end_exclusive: old_line,
                        new_start: start_new,
                    });
                }
                open = Some((new_line, old_line));
            } else if let Some((start_new, start_old)) = open.take() {
                blocks.push(LineShiftBlock {
                    old_start: start_old,
                    old_end_exclusive: old_line,
                    new_start: start_new,
                });
            }
        }
        if let Some((start_new, start_old)) = open {
            blocks.push(LineShiftBlock {
                old_start: start_old,
                old_end_exclusive: i32::MAX,
                new_start: start_new,
            });
        }
        if !blocks.is_empty() {
            sources.push(LineUpdateSource { path, blocks });
        }
    }
    if pos != bytes.len() {
        return Err("trailing line updates bytes".to_string());
    }
    Ok(sources)
}

/// One editable module: its built assembly and the sources it was built from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HotReloadModule {
    pub assembly_path: PathBuf,
    pub project_dir: PathBuf,
    pub sources: Vec<HotReloadSourceFile>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct DiskState {
    text: String,
    modified: Option<SystemTime>,
}

fn disk_state(path: &str) -> Option<DiskState> {
    let text = std::fs::read_to_string(path).ok()?;
    let modified = std::fs::metadata(path)
        .ok()
        .and_then(|metadata| metadata.modified().ok());
    Some(DiskState { text, modified })
}

struct ModuleState {
    module: HotReloadModule,
    /// Files changed by each applied generation, replayed by the delta helper.
    history: Vec<Vec<HotReloadSourceFile>>,
    /// What was on disk (text and modified time) when a source was last applied, if not at launch.
    disk_at_apply: HashMap<String, DiskState>,
    module_version_id: Result<String, String>,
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

    /// Sources saved to disk that the editor did not send and the process does
    /// not run yet, such as a file saved before a batch that failed (#1053). A
    /// file unchanged on disk since it was applied from a buffer is left alone.
    fn saved_changes(&self, sent: &HashSet<&str>) -> Vec<HotReloadSourceFile> {
        self.module
            .sources
            .iter()
            .filter(|source| !sent.contains(source.file_path.as_str()))
            // Build output changes with every build.
            .filter(|source| {
                !Path::new(&source.file_path)
                    .components()
                    .any(|part| part.as_os_str() == "obj")
            })
            .filter_map(|source| {
                let path = source.file_path.as_str();
                let disk = disk_state(path)?;
                let unchanged_since_apply = match self.disk_at_apply.get(path) {
                    Some(seen) => disk.text == seen.text && disk.modified == seen.modified,
                    None => disk.text == source.text,
                };
                (!unchanged_since_apply && self.committed_text(path) != Some(disk.text.as_str()))
                    .then(|| HotReloadSourceFile::new(path, disk.text))
            })
            .collect()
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

type ModuleLoader = JoinHandle<Result<Vec<ModuleState>, String>>;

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
            *self = match loaded {
                Ok(modules) => Modules::Ready(modules),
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

fn resolve_module_states(modules: Vec<HotReloadModule>) -> Result<Vec<ModuleState>, String> {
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
    Ok(modules
        .into_iter()
        .map(|module| {
            let module_version_id = read_module_version_id(&module.assembly_path);
            ModuleState {
                module,
                history: Vec::new(),
                disk_at_apply: HashMap::new(),
                module_version_id,
            }
        })
        .collect())
}

/// Reads the managed module version id as the lowercase hyphenated GUID used by
/// netcoredbg's DAP module events.
pub fn read_module_version_id(path: &Path) -> Result<String, String> {
    crate::debug::cpu_source::read_module_mvid(path)
        .map(format_guid)
        .map_err(|error| {
            format!(
                "could not read the module version id of {}: {error}",
                path.display()
            )
        })
}

fn format_guid(bytes: [u8; 16]) -> String {
    let data1 = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    let data2 = u16::from_le_bytes([bytes[4], bytes[5]]);
    let data3 = u16::from_le_bytes([bytes[6], bytes[7]]);
    format!(
        "{data1:08x}-{data2:04x}-{data3:04x}-{:02x}{:02x}-{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
    )
}

fn normalize_module_version_id(value: &str) -> String {
    value
        .trim()
        .trim_matches(|character| character == '{' || character == '}')
        .to_ascii_lowercase()
}

#[derive(Debug, Clone)]
struct LoadedModuleRecord {
    path: Option<String>,
    load_count: u32,
    active: bool,
}

struct HotReloadEntry {
    hot_reload_dir: PathBuf,
    delta_dir: PathBuf,
    modules: Modules,
    loaded_modules: HashMap<String, LoadedModuleRecord>,
    batch_id: u64,
    disabled: bool,
    /// Sources the running apply committed.
    committed: Vec<CommittedSource>,
}

impl Drop for HotReloadEntry {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.delta_dir);
    }
}

fn create_private_session_dir(session_id: u64) -> Result<PathBuf, String> {
    let sequence = NEXT_SESSION_DIR.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "mink-hr-{}-{session_id}-{sequence}",
        std::process::id()
    ));
    let mut builder = std::fs::DirBuilder::new();
    builder.mode(0o700);
    builder.create(&dir).map_err(|error| {
        format!(
            "failed to create the Hot Reload temporary directory {}: {error}",
            dir.display()
        )
    })?;
    Ok(dir)
}

/// Hot Reload session manager (#259).
pub struct HotReloadSession {
    /// Locked only to find a session; each apply holds just its own entry.
    sessions: Mutex<HashMap<u64, Arc<Mutex<HotReloadEntry>>>>,
    /// Never held across an apply, so a breakpoint change does not wait on one.
    applied: Arc<Mutex<AppliedSources>>,
}

/// What a breakpoint change needs to know about the code each process runs.
#[derive(Default)]
struct AppliedSources {
    /// Hash of each source a process runs; `None` while its baseline loads.
    sessions: HashMap<u64, Option<HashMap<String, u64>>>,
    /// Sources a finished apply committed, waiting for the line shift.
    committed: HashMap<u64, Vec<CommittedSource>>,
    /// Breakpoints numbered for unapplied edits, which the next shift skips.
    edited_breakpoints: HashSet<String>,
    /// Text a session runs for the sources it has stopped in or applied, by
    /// canonical path (#1090).
    running: HashMap<(u64, String), Arc<str>>,
}

/// A source an apply committed, with the text the process ran before it.
struct CommittedSource {
    file: HotReloadSourceFile,
    previous: String,
}

fn text_hash(text: &str) -> u64 {
    let mut hasher = DefaultHasher::new();
    text.hash(&mut hasher);
    hasher.finish()
}

fn source_hashes<'a>(
    sources: impl IntoIterator<Item = &'a HotReloadSourceFile>,
) -> impl Iterator<Item = (String, u64)> {
    sources.into_iter().map(|source| {
        (
            canonicalize_or_normalize(&source.file_path),
            text_hash(&source.text),
        )
    })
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
            applied: Arc::default(),
        }
    }

    fn applied(&self) -> MutexGuard<'_, AppliedSources> {
        self.applied
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// The source session `session_id` runs for `path`: the last applied text,
    /// else the text Hot Reload read at launch (#1113), else the file on disk if
    /// it was not written since `launched_ms`. The first answer is kept, so
    /// later edits do not change it.
    pub(crate) fn running_source(
        &self,
        session_id: u64,
        path: &str,
        launched_ms: u64,
    ) -> Option<Arc<str>> {
        let key = (session_id, canonicalize_or_normalize(path));
        if let Some(text) = self.applied().running.get(&key) {
            return Some(Arc::clone(text));
        }
        let text: Arc<str> = match self.loaded_source(session_id, &key.1) {
            Some(text) => text,
            None => {
                let modified = std::fs::metadata(&key.1).ok()?.modified().ok()?;
                if modified > UNIX_EPOCH + Duration::from_millis(launched_ms) {
                    return None;
                }
                std::fs::read_to_string(&key.1).ok()?.into()
            }
        };
        Some(Arc::clone(
            self.applied().running.entry(key).or_insert(text),
        ))
    }

    /// The text of `path` in the modules Hot Reload prepared for the session.
    /// Never waits: this runs while the editor draws, so a load or an apply in
    /// progress answers `None`.
    fn loaded_source(&self, session_id: u64, path: &str) -> Option<Arc<str>> {
        let entry = self.sessions.lock().unwrap().get(&session_id).cloned()?;
        let mut entry = entry.try_lock().ok()?;
        if let Modules::Loading(Some(loader)) = &entry.modules {
            if !loader.is_finished() {
                return None;
            }
        }
        entry.modules.ready().ok()?.iter().find_map(|module| {
            module
                .history
                .iter()
                .rev()
                .flatten()
                .chain(&module.module.sources)
                .find(|source| canonicalize_or_normalize(&source.file_path) == path)
                .map(|source| Arc::from(source.text.as_str()))
        })
    }

    /// Records whether breakpoint `id` was placed on a line of edits that are
    /// not applied yet: `buffer` (else the file on disk) differs from the code
    /// a process runs.
    pub(crate) fn note_breakpoint(&self, id: &str, path: &str, buffer: Option<&str>) {
        let mut applied = self.applied();
        if applied.sessions.is_empty() {
            return;
        }
        let path = canonicalize_or_normalize(path);
        let disk = || std::fs::read_to_string(&path).ok();
        let Some(text) = buffer.map(Cow::Borrowed).or_else(|| disk().map(Cow::Owned)) else {
            return;
        };
        let edited = applied.sessions.values().any(|sources| match sources {
            Some(sources) => sources
                .get(&path)
                .is_some_and(|hash| *hash != text_hash(&text)),
            // Still loading: the baseline is what is on disk.
            None => disk().is_some_and(|disk| disk != *text),
        });
        if edited {
            applied.edited_breakpoints.insert(id.to_string());
        } else {
            applied.edited_breakpoints.remove(id);
        }
    }

    /// Breakpoints the next line shift must leave where they are.
    pub(crate) fn edited_breakpoints(&self) -> HashSet<String> {
        self.applied().edited_breakpoints.clone()
    }

    /// The sources the last apply of `session_id` committed, by canonical path.
    pub(crate) fn committed_paths(&self, session_id: u64) -> Vec<String> {
        self.applied()
            .committed
            .get(&session_id)
            .map(|sources| {
                source_hashes(sources.iter().map(|source| &source.file))
                    .map(|(path, _)| path)
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Where the lines of the committed sources went.
    pub(crate) fn committed_line_updates(&self, session_id: u64) -> Vec<LineUpdateSource> {
        self.applied()
            .committed
            .get(&session_id)
            .into_iter()
            .flatten()
            .map(|source| LineUpdateSource {
                path: source.file.file_path.clone(),
                blocks: line_blocks(&source.previous, &source.file.text),
            })
            .collect()
    }

    /// Makes the committed sources the applied ones and clears the marks of
    /// their breakpoints. Called after the line shift.
    pub(crate) fn finish_commit(&self, session_id: u64, breakpoint_ids: &[String]) {
        let mut applied = self.applied();
        let files = applied.committed.remove(&session_id).unwrap_or_default();
        if let Some(Some(sources)) = applied.sessions.get_mut(&session_id) {
            sources.extend(source_hashes(files.iter().map(|source| &source.file)));
        }
        for source in files {
            let path = canonicalize_or_normalize(&source.file.file_path);
            applied
                .running
                .insert((session_id, path), source.file.text.into());
        }
        for id in breakpoint_ids {
            applied.edited_breakpoints.remove(id);
        }
    }

    /// Prepares the baseline modules and per-session delta directory before the
    /// debuggee launches. The adapter receives `minkHotReload` once it reports
    /// the capability.
    pub fn prepare_launch_environment(
        &self,
        session_id: u64,
        hot_reload_dir: &Path,
        baseline_assembly_path: &Path,
        baseline_sources: Vec<HotReloadSourceFile>,
    ) -> Result<(), String> {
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
    ) -> Result<(), String> {
        let delta_dll = hot_reload_dir.join(DELTA_DLL);
        if !delta_dll.is_file() {
            return Err(format!(
                "MinkHotReloadDelta.dll was not found in {}",
                hot_reload_dir.display()
            ));
        }
        // Clean up any stale entry for the same session before preparing again.
        self.cleanup_session(session_id);

        let delta_dir = create_private_session_dir(session_id)?;
        let loader_dir = delta_dir.clone();
        self.applied().sessions.insert(session_id, None);
        let applied = Arc::clone(&self.applied);
        let loader = match thread::Builder::new()
            .name(format!("mink-hot-reload-load-{session_id}"))
            .spawn(move || {
                let states = load().and_then(resolve_module_states);
                let mut applied = applied
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                match &states {
                    Ok(states) => {
                        if let Some(sources) = applied.sessions.get_mut(&session_id) {
                            *sources = Some(
                                source_hashes(states.iter().flat_map(|s| &s.module.sources))
                                    .collect(),
                            );
                        }
                    }
                    // Nothing can be applied, so nothing will be shifted.
                    Err(_) => {
                        applied.sessions.remove(&session_id);
                    }
                }
                states
            }) {
            Ok(loader) => loader,
            Err(error) => {
                let _ = std::fs::remove_dir_all(&loader_dir);
                self.applied().sessions.remove(&session_id);
                return Err(format!("failed to spawn Hot Reload load thread: {error}"));
            }
        };
        let entry = HotReloadEntry {
            hot_reload_dir: std::fs::canonicalize(hot_reload_dir)
                .unwrap_or_else(|_| hot_reload_dir.to_path_buf()),
            delta_dir,
            modules: Modules::Loading(Some(loader)),
            loaded_modules: HashMap::new(),
            batch_id: 0,
            disabled: false,
            committed: Vec::new(),
        };
        self.sessions
            .lock()
            .unwrap()
            .insert(session_id, Arc::new(Mutex::new(entry)));
        Ok(())
    }

    /// Tracks DAP `module` events so validation can match baseline modules by
    /// MVID and reject modules that are not loaded once.
    pub fn record_module_event(&self, session_id: u64, event: &DapModuleEvent) {
        let Some(entry) = self.sessions.lock().unwrap().get(&session_id).cloned() else {
            return;
        };
        let mut entry = entry
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        entry.record_module_event(event);
    }

    /// Applies code changes through the debug adapter's `minkApplyDeltas`
    /// request while rechecking that the session remains active before IO and
    /// at dispatch boundaries (#836, #837). All modified modules are validated
    /// and emitted before any is applied.
    pub fn apply_code_changes_checked(
        &self,
        session_id: u64,
        updated_sources: Vec<HotReloadSourceFile>,
        references: Option<&[PathBuf]>,
        is_active: &dyn Fn() -> bool,
        apply_deltas: &dyn Fn(
            &HotReloadApplyFiles,
            Duration,
        ) -> Result<HotReloadApplyResponse, HotReloadTransportError>,
    ) -> HotReloadApplyResult {
        self.apply_code_changes_checked_with_line_updates(
            session_id,
            updated_sources,
            references,
            is_active,
            apply_deltas,
        )
        .0
    }

    /// Like [`Self::apply_code_changes_checked`], also returning the line
    /// updates for every module that applied code with symbols, whatever the
    /// overall batch outcome. Returning them avoids a race with another apply.
    pub(crate) fn apply_code_changes_checked_with_line_updates(
        &self,
        session_id: u64,
        updated_sources: Vec<HotReloadSourceFile>,
        references: Option<&[PathBuf]>,
        is_active: &dyn Fn() -> bool,
        apply_deltas: &dyn Fn(
            &HotReloadApplyFiles,
            Duration,
        ) -> Result<HotReloadApplyResponse, HotReloadTransportError>,
    ) -> (HotReloadApplyResult, Vec<LineUpdateSource>) {
        if !is_active() {
            return (running_required_result(session_id, None, false), Vec::new());
        }
        let Some(entry) = self.sessions.lock().unwrap().get(&session_id).cloned() else {
            return (not_prepared_result(session_id), Vec::new());
        };
        let Ok(mut entry) = entry.try_lock() else {
            return (
                failure_result(
                    session_id,
                    false,
                    "Hot Reload is already applying changes to this process.",
                    false,
                ),
                Vec::new(),
            );
        };
        if entry.disabled {
            return (disabled_result(session_id), Vec::new());
        }
        entry.batch_id += 1;
        let (mut result, updates) = entry.apply_batch(
            session_id,
            updated_sources,
            references,
            is_active,
            apply_deltas,
        );
        result.batch_id = entry.batch_id;
        let committed = std::mem::take(&mut entry.committed);
        if !committed.is_empty() {
            self.applied()
                .committed
                .entry(session_id)
                .or_default()
                .extend(committed);
        }
        (result, updates)
    }

    /// Drops the session entry (including any delta files) so a late apply
    /// cannot deliver changes. An in-flight apply releases them on return.
    pub fn cleanup_session(&self, session_id: u64) {
        let entry = self.sessions.lock().unwrap().remove(&session_id);
        drop(entry);
        let mut applied = self.applied();
        applied.sessions.remove(&session_id);
        applied.committed.remove(&session_id);
        applied.running.retain(|(id, _), _| *id != session_id);
        if applied.sessions.is_empty() {
            applied.edited_breakpoints.clear();
        }
    }
}

/// A module whose delta was validated and emitted but not yet applied.
struct PendingModule {
    index: usize,
    name: String,
    module_path: PathBuf,
    changed: Vec<HotReloadSourceFile>,
    /// Disk content of `changed` when it was read for this batch.
    on_disk: Vec<(String, DiskState)>,
    delta: Value,
}

struct DeltaFileSet {
    dir: PathBuf,
    files: HotReloadApplyFiles,
}

impl Drop for DeltaFileSet {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

struct DeltaPayloads {
    metadata: Vec<u8>,
    il: Vec<u8>,
    pdb: Vec<u8>,
    line_updates: Vec<u8>,
}

impl HotReloadEntry {
    fn record_module_event(&mut self, event: &DapModuleEvent) {
        let Some(module) = &event.module else {
            return;
        };
        let module_version_id = normalize_module_version_id(&module.id);
        if module_version_id.is_empty() {
            return;
        }
        let path = module
            .path
            .as_deref()
            .map(str::trim)
            .filter(|path| !path.is_empty())
            .map(str::to_string);
        match event.reason.to_ascii_lowercase().as_str() {
            "removed" => {
                if let Some(record) = self.loaded_modules.get_mut(&module_version_id) {
                    record.active = false;
                }
            }
            "new" => {
                let record = self
                    .loaded_modules
                    .entry(module_version_id.clone())
                    .or_insert_with(|| LoadedModuleRecord {
                        path: None,
                        load_count: 0,
                        active: false,
                    });
                record.path = path;
                record.load_count = record.load_count.saturating_add(1);
                record.active = true;
            }
            "changed" => {
                let record = self
                    .loaded_modules
                    .entry(module_version_id.clone())
                    .or_insert_with(|| LoadedModuleRecord {
                        path: None,
                        load_count: 1,
                        active: true,
                    });
                record.path = path;
                record.active = true;
            }
            _ => {}
        }
    }

    fn apply_batch(
        &mut self,
        session_id: u64,
        updated_sources: Vec<HotReloadSourceFile>,
        references: Option<&[PathBuf]>,
        is_active: &dyn Fn() -> bool,
        apply_deltas: &dyn Fn(
            &HotReloadApplyFiles,
            Duration,
        ) -> Result<HotReloadApplyResponse, HotReloadTransportError>,
    ) -> (HotReloadApplyResult, Vec<LineUpdateSource>) {
        let started = Instant::now();
        let empty_updates = Vec::new();
        if updated_sources
            .iter()
            .map(|source| source.text.len())
            .sum::<usize>()
            > MAX_SOURCE_BYTES
        {
            return (
                failure_result(
                    session_id,
                    false,
                    "Hot Reload rejected the batch: the updated sources exceed the size limit. No changes were applied.",
                    true,
                ),
                empty_updates,
            );
        }
        if !is_active() {
            return (running_required_result(session_id, None, false), empty_updates);
        }
        let hot_reload_dir = self.hot_reload_dir.clone();
        let modules = match self.modules.ready() {
            Ok(modules) => modules,
            Err(reason) => {
                return (
                    failure_result(
                        session_id,
                        false,
                        &format!("Hot Reload is unavailable: {reason}. Rebuild and restart the target."),
                        true,
                    ),
                    empty_updates,
                );
            }
        };
        let loaded_modules = self.loaded_modules.clone();
        let mut updated_sources = updated_sources;
        let sent: HashSet<&str> = updated_sources
            .iter()
            .map(|source| source.file_path.as_str())
            .collect();
        // Linked files belong to several modules; each is listed once.
        let saved: HashMap<String, HotReloadSourceFile> = modules
            .iter()
            .flat_map(|state| state.saved_changes(&sent))
            .map(|source| (source.file_path.clone(), source))
            .collect();
        updated_sources.extend(saved.into_values());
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
            if !is_active() {
                return (running_required_result(session_id, None, false), empty_updates);
            }
            if started.elapsed() > BATCH_TIMEOUT {
                failed.push((name, "validating the batch took too long".to_string()));
                break;
            }
            let module_version_id = match &state.module_version_id {
                Ok(module_version_id) => module_version_id.clone(),
                Err(error) => {
                    failed.push((name, error.clone()));
                    continue;
                }
            };
            let loaded = match loaded_modules.get(&module_version_id) {
                Some(record) if record.active && record.load_count == 1 => record.clone(),
                Some(record) if record.active => {
                    failed.push((name, "the module is loaded more than once by the process".to_string()));
                    continue;
                }
                _ => {
                    failed.push((name, "the module is not loaded by the process yet".to_string()));
                    continue;
                }
            };
            let module_path = loaded
                .path
                .filter(|path| !path.trim().is_empty())
                .map(PathBuf::from)
                .unwrap_or_else(|| state.module.assembly_path.clone());
            let assembly_name = state.name();
            match emit_delta(
                &hot_reload_dir,
                state,
                &module_version_id,
                &assembly_name,
                &changed,
                references,
            ) {
                Ok(Some(delta)) => pending.push(PendingModule {
                    index,
                    name,
                    module_path,
                    on_disk: changed
                        .iter()
                        .filter_map(|file| {
                            Some((file.file_path.clone(), disk_state(&file.file_path)?))
                        })
                        .collect(),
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
        if !is_active() {
            return (running_required_result(session_id, None, false), empty_updates);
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
            return (result, empty_updates);
        }
        if pending.is_empty() {
            return (
                HotReloadApplyResult {
                    outcome: HotReloadApplyOutcome::NoChanges,
                    error_message: None,
                    ..failure_result(session_id, false, "No supported code changes were detected.", false)
                },
                empty_updates,
            );
        }
        self.dispatch_batch(session_id, pending, is_active, apply_deltas, started)
    }

    fn write_delta_files(&self, module: &PendingModule) -> Result<DeltaFileSet, String> {
        let payloads = decode_delta_payloads(&module.delta)?;
        let dir = self.delta_dir.join(format!("batch-{}-{}", self.batch_id, module.index));
        let mut builder = std::fs::DirBuilder::new();
        builder.mode(0o700);
        builder
            .create(&dir)
            .map_err(|error| format!("failed to create Hot Reload batch directory: {error}"))?;
        let write = |name: &str, bytes: &[u8]| -> Result<PathBuf, String> {
            let path = dir.join(name);
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&path)
                .map_err(|error| format!("failed to create {}: {error}", path.display()))?;
            file.write_all(bytes)
                .map_err(|error| format!("failed to write {}: {error}", path.display()))?;
            Ok(path)
        };
        let result = (|| {
            Ok(HotReloadApplyFiles {
                module_path: module.module_path.clone(),
                metadata_path: write("metadata.delta", &payloads.metadata)?,
                il_path: write("il.delta", &payloads.il)?,
                pdb_path: write("pdb.delta", &payloads.pdb)?,
                line_updates_path: write("lineupdates.bin", &payloads.line_updates)?,
            })
        })();
        match result {
            Ok(files) => Ok(DeltaFileSet { dir, files }),
            Err(error) => {
                let _ = std::fs::remove_dir_all(&dir);
                Err(error)
            }
        }
    }

    fn dispatch_batch(
        &mut self,
        session_id: u64,
        pending: Vec<PendingModule>,
        is_active: &dyn Fn() -> bool,
        apply_deltas: &dyn Fn(
            &HotReloadApplyFiles,
            Duration,
        ) -> Result<HotReloadApplyResponse, HotReloadTransportError>,
        started: Instant,
    ) -> (HotReloadApplyResult, Vec<LineUpdateSource>) {
        let mut statuses: Vec<HotReloadModuleResult> = pending
            .iter()
            .map(|module| {
                module_result(module.name.clone(), HotReloadModuleStatus::Unattempted, None)
            })
            .collect();
        let mut applied_line_updates = Vec::new();
        let mut handlers_note: Option<String> = None;
        for (position, module) in pending.iter().enumerate() {
            if !is_active() {
                if position == 0 {
                    return (
                        running_required_result(session_id, None, false),
                        applied_line_updates,
                    );
                }
                self.disabled = true;
                return (
                    partial_result(session_id, statuses, "the debuggee stopped being active"),
                    applied_line_updates,
                );
            }
            let remaining = BATCH_TIMEOUT.saturating_sub(started.elapsed());
            if remaining.is_zero() {
                let detail = "the Hot Reload batch time limit was exceeded";
                statuses[position].status = HotReloadModuleStatus::Unattempted;
                statuses[position].reason = Some(detail.to_string());
                if position == 0 {
                    let mut result = failure_result(
                        session_id,
                        false,
                        &format!("Hot Reload applied no changes because {detail}. Rebuild and restart the target."),
                        true,
                    );
                    result.modules = statuses;
                    return (result, applied_line_updates);
                }
                self.disabled = true;
                return (partial_result(session_id, statuses, detail), applied_line_updates);
            }
            let files = match self.write_delta_files(module) {
                Ok(files) => files,
                Err(error) => {
                    statuses[position].status = HotReloadModuleStatus::Failed;
                    statuses[position].reason = Some(error.clone());
                    if position > 0 {
                        self.disabled = true;
                        return (
                            partial_result(session_id, statuses, &error),
                            applied_line_updates,
                        );
                    }
                    let mut result = failure_result(
                        session_id,
                        false,
                        &format!("Hot Reload could not prepare the delta files: {error}. Rebuild and restart the target."),
                        true,
                    );
                    result.modules = statuses;
                    return (result, applied_line_updates);
                }
            };
            let response = apply_deltas(&files.files, remaining);
            drop(files);
            match response {
                Ok(response) => {
                    if response.symbols_applied {
                        statuses[position].status = HotReloadModuleStatus::Acknowledged;
                        if !response.handlers_run {
                            let note = response
                                .message
                                .clone()
                                .filter(|message| !message.trim().is_empty())
                                .unwrap_or_else(|| HANDLERS_SKIPPED_NOTE.to_string());
                            statuses[position].reason = Some(note.clone());
                            if handlers_note.is_none() {
                                handlers_note = Some(note);
                            }
                        }
                        let encoded = module
                            .delta
                            .get("line_updates_b64")
                            .and_then(Value::as_str)
                            .unwrap_or("");
                        if !encoded.is_empty() {
                            match parse_line_updates(encoded) {
                                Ok(sources) => applied_line_updates.extend(sources),
                                Err(error) => {
                                    // Applied code cannot be rolled back; record the
                                    // uncertainty and disable further updates.
                                    statuses[position].status = HotReloadModuleStatus::Acknowledged;
                                    statuses[position].reason = Some(format!(
                                        "line updates could not be parsed: {error}; source lines may be wrong"
                                    ));
                                    self.disabled = true;
                                    return (
                                        partial_result(
                                            session_id,
                                            statuses,
                                            "the line updates could not be parsed",
                                        ),
                                        applied_line_updates,
                                    );
                                }
                            }
                        }
                    } else {
                        statuses[position].status = HotReloadModuleStatus::Acknowledged;
                        statuses[position].reason = Some(SYMBOLS_NOT_UPDATED_NOTE.to_string());
                    }

                    // The apply either paused the app and failed to resume it, or
                    // left it stopped; code/symbols may still have been applied.
                    if !response.resumed {
                        let resume_detail = response
                            .message
                            .clone()
                            .filter(|message| !message.trim().is_empty())
                            .unwrap_or_else(|| {
                                "the application could not be resumed after applying Hot Reload"
                                    .to_string()
                            });
                        let detail = if response.symbols_applied {
                            resume_detail
                        } else {
                            format!("{resume_detail}; {SYMBOLS_NOT_UPDATED_NOTE}")
                        };
                        statuses[position].reason = Some(detail.clone());
                        self.disabled = true;
                        return (
                            partial_result(session_id, statuses, &detail),
                            applied_line_updates,
                        );
                    }

                    if !response.symbols_applied {
                        self.disabled = true;
                        return (
                            partial_result(session_id, statuses, SYMBOLS_NOT_UPDATED_NOTE),
                            applied_line_updates,
                        );
                    }
                }
                Err(HotReloadTransportError::Rejected(detail)) => {
                    statuses[position].status = HotReloadModuleStatus::Failed;
                    statuses[position].reason = Some(detail.clone());
                    if position > 0 {
                        self.disabled = true;
                        return (
                            partial_result(session_id, statuses, &detail),
                            applied_line_updates,
                        );
                    }
                    let mut result = failure_result(
                        session_id,
                        false,
                        &format!("The running process rejected the Hot Reload delta: {detail}. Rebuild and restart the target."),
                        true,
                    );
                    result.modules = statuses;
                    return (result, applied_line_updates);
                }
                Err(HotReloadTransportError::Unknown(detail)) => {
                    statuses[position].status = HotReloadModuleStatus::Unknown;
                    statuses[position].reason = Some(detail);
                    self.disabled = true;
                    let mut result = uncertain_result(session_id);
                    result.modules = statuses;
                    return (result, applied_line_updates);
                }
            }
        }

        // Baselines advance only when every module was acknowledged.
        let mut files = std::collections::HashSet::new();
        let mut generation = 0;
        if let Modules::Ready(modules) = &mut self.modules {
            for module in pending {
                files.extend(module.changed.iter().map(|file| file.file_path.clone()));
                let state = &modules[module.index];
                self.committed.extend(module.changed.iter().map(|file| {
                    CommittedSource {
                        previous: state
                            .committed_text(&file.file_path)
                            .unwrap_or_default()
                            .to_string(),
                        file: file.clone(),
                    }
                }));
                modules[module.index].disk_at_apply.extend(module.on_disk);
                let history = &mut modules[module.index].history;
                history.push(module.changed);
                generation = generation.max(history.len());
            }
        }
        let applied_file_count = files.len() as u32;
        let suffix = handlers_note
            .map(|note| format!(" {note}."))
            .unwrap_or_default();
        let mut result = failure_result(
            session_id,
            true,
            &format!(
                "Applied Hot Reload to {applied_file_count} source file(s) (generation {generation}).{suffix}"
            ),
            false,
        );
        result.outcome = HotReloadApplyOutcome::Applied;
        result.applied_file_count = applied_file_count;
        result.error_message = None;
        result.modules = statuses;
        (result, applied_line_updates)
    }
}

fn decode_delta_payloads(delta: &Value) -> Result<DeltaPayloads, String> {
    let decode = |name: &str| -> Result<Vec<u8>, String> {
        let encoded = delta
            .get(name)
            .and_then(Value::as_str)
            .ok_or_else(|| format!("the delta helper response is missing {name}"))?;
        base64_decode(encoded).map_err(|error| format!("invalid {name} base64: {error}"))
    };
    let metadata = decode("metadata_delta_b64")?;
    let il = decode("il_delta_b64")?;
    let pdb = decode("pdb_delta_b64")?;
    let line_updates = match delta.get("line_updates_b64").and_then(Value::as_str) {
        Some(encoded) if !encoded.is_empty() => base64_decode(encoded)
            .map_err(|error| format!("invalid line_updates_b64 base64: {error}"))?,
        _ => EMPTY_LINE_UPDATES.to_vec(),
    };
    let line_updates = if line_updates.is_empty() {
        EMPTY_LINE_UPDATES.to_vec()
    } else {
        line_updates
    };
    Ok(DeltaPayloads {
        metadata,
        il,
        pdb,
        line_updates,
    })
}

fn base64_decode(encoded: &str) -> Result<Vec<u8>, String> {
    let bytes: Vec<u8> = encoded
        .bytes()
        .filter(|byte| !byte.is_ascii_whitespace())
        .collect();
    if !bytes.len().is_multiple_of(4) {
        return Err("length is not a multiple of four".to_string());
    }
    let mut out = Vec::with_capacity(bytes.len() / 4 * 3);
    for start in (0..bytes.len()).step_by(4) {
        let chunk = &bytes[start..start + 4];
        let mut values = [0u16; 4];
        let mut padding = 0usize;
        for (index, &byte) in chunk.iter().enumerate() {
            let value = match byte {
                b'A'..=b'Z' => byte - b'A',
                b'a'..=b'z' => byte - b'a' + 26,
                b'0'..=b'9' => byte - b'0' + 52,
                b'+' => 62,
                b'/' => 63,
                b'=' if index >= 2 => {
                    padding += 1;
                    0
                }
                _ => return Err(format!("invalid base64 byte 0x{byte:02x}")),
            };
            values[index] = u16::from(value);
        }
        if padding > 0 && chunk[4 - padding..].iter().any(|&byte| byte != b'=') {
            return Err("invalid base64 padding".to_string());
        }
        let triple = (u32::from(values[0]) << 18)
            | (u32::from(values[1]) << 12)
            | (u32::from(values[2]) << 6)
            | u32::from(values[3]);
        out.push((triple >> 16) as u8);
        if padding < 2 {
            out.push((triple >> 8) as u8);
        }
        if padding == 0 {
            out.push(triple as u8);
        }
    }
    Ok(out)
}

/// Validates and emits one module's delta; `None` when nothing changed in it.
fn emit_delta(
    hot_reload_dir: &Path,
    state: &ModuleState,
    module_version_id: &str,
    assembly_name: &str,
    changed: &[HotReloadSourceFile],
    references: Option<&[PathBuf]>,
) -> Result<Option<Value>, (String, Vec<HotReloadRudeEdit>)> {
    let path = &state.module.assembly_path;
    let mut request = json!({
        "baseline_assembly_path": path.to_string_lossy(),
        "baseline_sources": source_files_to_json(&state.module.sources),
        "history": Value::Array(state.history.iter().map(|step| source_files_to_json(step)).collect()),
        "updated_sources": source_files_to_json(&state.sources_with(changed)),
        "generation": state.history.len() + 1,
        "module_id": module_version_id,
        "assembly_name": assembly_name,
    });
    if let Some(references) = references.filter(|references| !references.is_empty()) {
        request["references"] = json!(references);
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
        "Hot Reload was not prepared for this session. Attached processes and debug adapters without Mink Hot Reload support cannot use Hot Reload; rebuild and restart the target with the bundled patched netcoredbg.",
        true,
    )
}

pub(crate) fn unsupported_result(session_id: u64) -> HotReloadApplyResult {
    failure_result(
        session_id,
        false,
        "Hot Reload is unavailable because the active debug adapter does not report supportsMinkHotReload. Use the bundled patched netcoredbg and restart the debug session.",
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
                "Hot Reload requires an active debug session. No update was applied or queued; resume the debug session, then choose Apply Code Changes again.".to_string(),
                false,
            ),
            Some(DebugSessionStage::Ready | DebugSessionStage::Starting) => (
                "Hot Reload requires an active debug session. No update was applied or queued; wait for the debug session to start, then choose Apply Code Changes again.".to_string(),
                false,
            ),
            Some(DebugSessionStage::Stopping | DebugSessionStage::Exited | DebugSessionStage::Failed) => (
                "Hot Reload requires an active debug session. No update was applied or queued; restart the debug session and choose Apply Code Changes again.".to_string(),
                true,
            ),
            Some(DebugSessionStage::Running) | None => (
                "Hot Reload requires an active debug session. No update was applied or queued; resume the debug session, then choose Apply Code Changes again.".to_string(),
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

#[cfg(test)]
mod tests {
    use super::*;

    fn base64_encode(input: &[u8]) -> String {
        const TABLE: &[u8; 64] =
            b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut out = String::new();
        for chunk in input.chunks(3) {
            let b0 = chunk[0] as u32;
            let b1 = chunk.get(1).copied().unwrap_or(0) as u32;
            let b2 = chunk.get(2).copied().unwrap_or(0) as u32;
            let triple = (b0 << 16) | (b1 << 8) | b2;
            out.push(TABLE[((triple >> 18) & 0x3f) as usize] as char);
            out.push(TABLE[((triple >> 12) & 0x3f) as usize] as char);
            out.push(if chunk.len() > 1 {
                TABLE[((triple >> 6) & 0x3f) as usize] as char
            } else {
                '='
            });
            out.push(if chunk.len() > 2 {
                TABLE[(triple & 0x3f) as usize] as char
            } else {
                '='
            });
        }
        out
    }

    #[test]
    fn line_updates_parser_reads_pairs_and_shifts_lines() {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(&1u32.to_le_bytes());
        let path = b"/tmp/App/Program.cs";
        bytes.extend_from_slice(&(path.len() as u32).to_le_bytes());
        bytes.extend_from_slice(path);
        bytes.extend_from_slice(&4u32.to_le_bytes());
        for (new_line, old_line) in [(7i32, 4i32), (10, 10), (14, 12), (18, 18)] {
            bytes.extend_from_slice(&new_line.to_le_bytes());
            bytes.extend_from_slice(&old_line.to_le_bytes());
        }
        let parsed = parse_line_updates(&base64_encode(&bytes)).unwrap();
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].path, "/tmp/App/Program.cs");
        assert_eq!(parsed[0].shift_line(1), None);
        assert_eq!(parsed[0].shift_line(5), Some(8));
        assert_eq!(parsed[0].shift_line(8), Some(11));
        assert_eq!(parsed[0].shift_line(10), Some(13));
        assert_eq!(parsed[0].shift_line(11), None);
        assert_eq!(parsed[0].shift_line(13), Some(15));
        assert_eq!(parsed[0].shift_line(18), Some(20));
    }

    fn line_updates_b64(path: &str, pairs: &[(i32, i32)]) -> String {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(&1u32.to_le_bytes());
        bytes.extend_from_slice(&(path.len() as u32).to_le_bytes());
        bytes.extend_from_slice(path.as_bytes());
        bytes.extend_from_slice(&(pairs.len() as u32).to_le_bytes());
        for (new_line, old_line) in pairs {
            bytes.extend_from_slice(&new_line.to_le_bytes());
            bytes.extend_from_slice(&old_line.to_le_bytes());
        }
        base64_encode(&bytes)
    }

    fn dispatch_module(
        index: usize,
        name: &str,
        path: &str,
        line_updates: Option<String>,
    ) -> PendingModule {
        let mut delta = json!({
            "metadata_delta_b64": base64_encode(b"metadata"),
            "il_delta_b64": base64_encode(b"il"),
            "pdb_delta_b64": base64_encode(b"pdb"),
        });
        if let Some(encoded) = line_updates {
            delta["line_updates_b64"] = json!(encoded);
        }
        PendingModule {
            index,
            name: name.to_string(),
            module_path: PathBuf::from(format!("/tmp/{name}.dll")),
            changed: vec![HotReloadSourceFile::new(path, "updated")],
            on_disk: Vec::new(),
            delta,
        }
    }

    fn dispatch_entry(root: &Path, modules: usize) -> HotReloadEntry {
        let _ = std::fs::remove_dir_all(root);
        std::fs::create_dir_all(root).unwrap();
        let modules = (0..modules)
            .map(|index| ModuleState {
                module: HotReloadModule {
                    assembly_path: PathBuf::from(format!("/tmp/Module{index}.dll")),
                    project_dir: PathBuf::from("/tmp"),
                    sources: Vec::new(),
                },
                history: Vec::new(),
                disk_at_apply: HashMap::new(),
                module_version_id: Ok(format!("mvid-{index}")),
            })
            .collect();
        HotReloadEntry {
            hot_reload_dir: root.to_path_buf(),
            delta_dir: root.to_path_buf(),
            modules: Modules::Ready(modules),
            loaded_modules: HashMap::new(),
            batch_id: 7,
            disabled: false,
            committed: Vec::new(),
        }
    }

    #[test]
    fn dispatch_returns_line_updates_for_modules_applied_with_symbols_on_partial_outcomes() {
        let root = std::env::temp_dir().join(format!(
            "mink-hr-dispatch-test-{}-{}",
            std::process::id(),
            NEXT_SESSION_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        let first_path = "/tmp/First/Program.cs";
        let updates = line_updates_b64(first_path, &[(7, 4), (10, 10)]);

        // A later module is rejected: the first module's line updates still count.
        let mut entry = dispatch_entry(&root.join("rejected"), 2);
        let pending = vec![
            dispatch_module(0, "First", first_path, Some(updates.clone())),
            dispatch_module(1, "Second", "/tmp/Second/Program.cs", None),
        ];
        let calls = std::cell::Cell::new(0usize);
        let apply = |_: &HotReloadApplyFiles, _: Duration| {
            let call = calls.get() + 1;
            calls.set(call);
            if call == 2 {
                Err(HotReloadTransportError::Rejected("refused".to_string()))
            } else {
                Ok(HotReloadApplyResponse {
                    symbols_applied: true,
                    handlers_run: true,
                    resumed: true,
                    message: None,
                })
            }
        };
        let (result, updates) = entry.dispatch_batch(42, pending, &|| true, &apply, Instant::now());
        assert_eq!(result.outcome, HotReloadApplyOutcome::PartiallyApplied);
        assert!(entry.disabled);
        assert_eq!(updates.len(), 1, "{updates:?}");
        assert_eq!(updates[0].path, first_path);
        assert_eq!(updates[0].shift_line(5), Some(8));
        assert_eq!(updates[0].shift_line(8), Some(11));

        // A later module applies code without symbols: the first module's updates remain.
        let mut entry = dispatch_entry(&root.join("symbols"), 2);
        let pending = vec![
            dispatch_module(0, "First", first_path, Some(line_updates_b64(first_path, &[(7, 4), (10, 10)]))),
            dispatch_module(1, "Second", "/tmp/Second/Program.cs", None),
        ];
        let calls = std::cell::Cell::new(0usize);
        let apply = |_: &HotReloadApplyFiles, _: Duration| {
            let call = calls.get() + 1;
            calls.set(call);
            Ok(HotReloadApplyResponse {
                symbols_applied: call == 1,
                handlers_run: true,
                resumed: true,
                message: None,
            })
        };
        let (result, updates) = entry.dispatch_batch(43, pending, &|| true, &apply, Instant::now());
        assert_eq!(result.outcome, HotReloadApplyOutcome::PartiallyApplied);
        assert_eq!(result.modules[1].status, HotReloadModuleStatus::Acknowledged);
        assert_eq!(updates.len(), 1, "{updates:?}");
        assert_eq!(updates[0].path, first_path);
        assert!(result.modules[1].reason.as_deref().is_some_and(|reason| reason.contains("symbols")));

        // An uncertain later module still returns earlier modules' line updates.
        let mut entry = dispatch_entry(&root.join("unknown"), 2);
        let pending = vec![
            dispatch_module(0, "First", first_path, Some(line_updates_b64(first_path, &[(7, 4), (10, 10)]))),
            dispatch_module(1, "Second", "/tmp/Second/Program.cs", None),
        ];
        let calls = std::cell::Cell::new(0usize);
        let apply = |_: &HotReloadApplyFiles, _: Duration| {
            let call = calls.get() + 1;
            calls.set(call);
            if call == 2 {
                Err(HotReloadTransportError::Unknown("timed out".to_string()))
            } else {
                Ok(HotReloadApplyResponse {
                    symbols_applied: true,
                    handlers_run: true,
                    resumed: true,
                    message: None,
                })
            }
        };
        let (result, updates) = entry.dispatch_batch(44, pending, &|| true, &apply, Instant::now());
        assert_eq!(result.outcome, HotReloadApplyOutcome::Uncertain);
        assert_eq!(updates.len(), 1, "{updates:?}");
        assert_eq!(updates[0].path, first_path);
    }

    #[test]
    fn dispatch_treats_unresumed_apply_as_failure_and_reports_handler_message() {
        let root = std::env::temp_dir().join(format!(
            "mink-hr-dispatch-review-{}-{}",
            std::process::id(),
            NEXT_SESSION_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        let first_path = "/tmp/First/Program.cs";

        // resumed=false is a failure even though code and symbols applied; the
        // line updates still shift breakpoints for what applied.
        let mut entry = dispatch_entry(&root.join("resumed"), 1);
        let pending = vec![dispatch_module(
            0,
            "First",
            first_path,
            Some(line_updates_b64(first_path, &[(7, 4), (10, 10)])),
        )];
        let resume_message = "the application could not be resumed (0x80004005)";
        let apply = |_: &HotReloadApplyFiles, _: Duration| {
            Ok(HotReloadApplyResponse {
                symbols_applied: true,
                handlers_run: true,
                resumed: false,
                message: Some(resume_message.to_string()),
            })
        };
        let (result, updates) = entry.dispatch_batch(50, pending, &|| true, &apply, Instant::now());
        assert_eq!(result.outcome, HotReloadApplyOutcome::PartiallyApplied);
        assert!(!result.applied);
        assert!(result.requires_rebuild_and_restart);
        assert!(result.summary.contains(resume_message), "{}", result.summary);
        assert_eq!(result.modules[0].status, HotReloadModuleStatus::Acknowledged);
        assert_eq!(result.modules[0].reason.as_deref(), Some(resume_message));
        assert!(entry.disabled);
        assert_eq!(updates.len(), 1, "{updates:?}");
        assert_eq!(updates[0].path, first_path);
        assert_eq!(updates[0].shift_line(5), Some(8));

        // handlersRun=false reports the adapter message and stays a successful apply.
        let mut entry = dispatch_entry(&root.join("handler"), 1);
        let pending = vec![dispatch_module(0, "First", first_path, None)];
        let handler_message = "a metadata update handler did not complete (0x80004005)";
        let apply = |_: &HotReloadApplyFiles, _: Duration| {
            Ok(HotReloadApplyResponse {
                symbols_applied: true,
                handlers_run: false,
                resumed: true,
                message: Some(handler_message.to_string()),
            })
        };
        let (result, updates) = entry.dispatch_batch(51, pending, &|| true, &apply, Instant::now());
        assert_eq!(result.outcome, HotReloadApplyOutcome::Applied);
        assert!(result.applied);
        assert_eq!(result.modules[0].reason.as_deref(), Some(handler_message));
        assert!(result.summary.contains(handler_message), "{}", result.summary);
        assert!(updates.is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

}
