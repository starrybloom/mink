//! Shared semantic counts. Roslyn owns symbol resolution and Mink caches only exact results.
use super::{
    CommandMessage, Incoming, RoslynOptions,
    usage_store::{Inventory, Store},
};
use crate::csharp::navigation::{
    UsageCountValue, confirmed_value, count_unique_locations, hash_file, hash_text, pending_value,
};
use crate::csharp::requests::{Position, references_params};
use crate::csharp::session::RequestSpec;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{
    Arc, Mutex,
    mpsc::{self, SyncSender},
};
use std::time::{Duration, Instant};
use sysinfo::{Pid, ProcessRefreshKind, ProcessesToUpdate, System};

pub(super) const KEY: &str = "solution-usage";
pub(super) const BUSY: &str = "interactive work pending";
const MAX_DECLARATIONS: usize = 100_000;
pub type Counts = (UsageCountValue, UsageCountValue);
type Rows = HashMap<(u32, u32), (Option<u32>, Option<u32>)>;

#[derive(Debug, Default)]
struct State {
    files: HashMap<PathBuf, (u64, Rows)>,
    size: usize,
    revision: u64,
    wake: Option<SyncSender<()>>,
    inventory: Arc<Inventory>,
    refresh: HashSet<PathBuf>,
    store: Option<Arc<Store>>,
    pid: u32,
}

#[derive(Default, Debug, Clone)]
pub(crate) struct UsageIndex(Arc<Mutex<State>>);

impl UsageIndex {
    pub(crate) fn revision(&self) -> u64 {
        self.0.lock().unwrap().revision
    }

    pub(super) fn get(&self, path: &Path, text: &str, position: Position) -> Option<Counts> {
        let state = self.0.lock().ok()?;
        let (hash, rows) = state.files.get(path)?;
        let (refs, impls) = rows.get(&(position.line, position.character))?;
        if *hash != hash_text(text) {
            return None;
        }
        let value = |n| confirmed_value(n, false);
        Some((
            refs.map_or_else(pending_value, value),
            impls.map_or_else(pending_value, value),
        ))
    }

    pub(crate) fn remember(
        &self,
        revision: u64,
        path: &Path,
        hash: u64,
        pos: Position,
        refs: Option<u32>,
        impls: Option<u32>,
    ) {
        let mut state = self.0.lock().unwrap();
        if state.revision != revision || state.size >= MAX_DECLARATIONS {
            return;
        }
        let (stamp, rows) = state
            .files
            .entry(path.to_owned())
            .or_insert_with(|| (hash, Rows::new()));
        if *stamp != hash {
            return;
        }
        let key = (pos.line, pos.character);
        let old = rows.get(&key).copied();
        let (r, i) = old.unwrap_or_default();
        let result = (refs.or(r), impls.or(i));
        if old == Some(result) {
            return;
        }
        rows.insert(key, result);
        if old.is_none() {
            state.size += 1;
        }
        let store = state.store.clone();
        drop(state);
        if let Some(store) = store {
            store.put(path, hash, pos.line, pos.character, result.0, result.1);
        }
    }

    pub(crate) fn locations(&self, revision: u64, path: &Path, pos: Position) -> Option<Value> {
        let db = self.0.lock().ok()?.store.clone()?;
        let rows = db.locations(path, pos)?;
        (self.revision() == revision).then_some(rows)
    }

    pub(crate) fn save_locations(
        &self,
        revision: u64,
        path: &Path,
        pos: Position,
        rows: &Value,
        foreground: bool,
    ) {
        let state = self.0.lock().unwrap();
        if state.revision != revision {
            return;
        }
        let store = state.store.clone();
        drop(state);
        if let Some(db) = store {
            // Persist only navigable coordinates, never opaque server payloads.
            let locations = crate::csharp::navigation::parse_locations(rows)
                .into_iter()
                .filter(|item| item.path.is_some())
                .map(|item| json!({"uri":item.uri,"range":item.range}))
                .collect();
            db.save_locations(path, pos, &Value::Array(locations), foreground);
        }
    }

    pub(super) fn differs_from_disk(&self, path: &Path, text: &str) -> bool {
        hash_file(path) != Some(hash_text(text))
    }

    pub(super) fn invalidate(&self, path: Option<&Path>) {
        let mut state = self.0.lock().unwrap();
        state.revision += 1;
        // An unsaved revision may never replace the on-disk snapshot.
        state.store = None;
        let inv = state.inventory.clone();
        let group = path.and_then(|p| inv.component(p));
        let State {
            files,
            refresh,
            size,
            ..
        } = &mut *state;
        files.retain(|p, (_, rows)| {
            if group.zip(inv.component(p)).is_some_and(|(a, b)| a != b) {
                return true;
            }
            refresh.insert(p.clone());
            *size -= rows.len();
            false
        });
        if let Some(path) = path {
            refresh.insert(path.to_owned());
        }
        if let Some(wake) = &state.wake {
            let _ = wake.try_send(());
        }
    }

    pub(super) fn stop(&self) {
        let mut state = self.0.lock().unwrap();
        *state = State {
            revision: state.revision + 1,
            ..State::default()
        };
    }

    pub(super) fn prepare(&self, options: &RoslynOptions, pid: u32) {
        let index = self.clone();
        let options = options.clone();
        let revision = self.revision();
        self.0.lock().unwrap().pid = pid;
        let _ = std::thread::Builder::new()
            .name("mink-usage-restore".into())
            .spawn(move || {
                let Ok(inv) = Inventory::scan(&options.workspace_root) else {
                    return;
                };
                let store = Store::open(&options, &inv);
                let mut files = HashMap::new();
                if let Some(db) = &store {
                    let _ = db.load(|path, hash, line, col, r, i| {
                        files
                            .entry(path)
                            .or_insert_with(|| (hash, Rows::new()))
                            .1
                            .insert((line, col), (r, i));
                    });
                }
                let mut state = index.0.lock().unwrap();
                if state.pid != pid {
                    return;
                }
                state.inventory = Arc::new(inv);
                if state.revision == revision {
                    for (path, entry) in files {
                        state.files.entry(path).or_insert(entry);
                    }
                    state.size = state.files.values().map(|(_, rows)| rows.len()).sum();
                    state.store = store.map(Arc::new);
                }
            });
    }

    pub(super) fn start(&self, tx: SyncSender<Incoming>) {
        let (wake, rx) = mpsc::sync_channel(1);
        self.0.lock().unwrap().wake = Some(wake);
        let index = self.clone();
        let _ = std::thread::Builder::new()
            .name("mink-usage".into())
            .spawn(move || {
                let mut initial = true;
                loop {
                    match rx.recv_timeout(Duration::from_secs(if initial { 2 } else { 10 })) {
                        Ok(()) => continue,
                        Err(mpsc::RecvTimeoutError::Disconnected) => return,
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                    }
                    let (revision, paths, pid) = {
                        let mut state = index.0.lock().unwrap();
                        let paths = if initial {
                            state.inventory.files.clone()
                        } else {
                            state.refresh.drain().collect()
                        };
                        (state.revision, paths, state.pid)
                    };
                    initial = false;
                    let mut scan = Scan {
                        index: &index,
                        revision,
                        tx: &tx,
                        budget: Budget::new(pid),
                    };
                    for path in paths {
                        if !scan.current() {
                            break;
                        }
                        scan.file(&path);
                    }
                    if rx.recv().is_err() {
                        return;
                    }
                }
            });
    }
}

// Limit speculative work only. Interactive requests always bypass the budget.
struct Budget {
    system: System,
    pid: Pid,
    next: Instant,
    paused: bool,
    delay: Duration,
}
impl Budget {
    fn new(pid: u32) -> Self {
        Self {
            system: System::new(),
            pid: Pid::from_u32(pid),
            next: Instant::now(),
            paused: false,
            delay: Duration::ZERO,
        }
    }
    fn allow(&mut self) -> bool {
        if Instant::now() >= self.next {
            self.next = Instant::now() + Duration::from_secs(2);
            self.system.refresh_memory();
            self.system.refresh_processes_specifics(
                ProcessesToUpdate::Some(&[self.pid]),
                ProcessRefreshKind::new().with_cpu().with_memory(),
            );
            if let Some(server) = self.system.process(self.pid) {
                let cap = (self.system.total_memory() / 8).clamp(512 << 20, 2048 << 20);
                self.paused = server.memory() > cap;
                self.delay = Duration::from_millis(if server.cpu_usage() > 100.0 { 50 } else { 2 });
            }
        }
        if self.paused {
            return false;
        }
        std::thread::sleep(self.delay);
        true
    }
}

struct Scan<'a> {
    index: &'a UsageIndex,
    revision: u64,
    tx: &'a SyncSender<Incoming>,
    budget: Budget,
}
impl Scan<'_> {
    fn current(&self) -> bool {
        let state = self.index.0.lock().unwrap();
        !self.budget.paused && self.revision == state.revision && state.size < MAX_DECLARATIONS
    }
    fn file(&mut self, path: &Path) -> Option<()> {
        let lenses = self.request(path, "textDocument/codeLens", json!({}))?;
        let lenses = lenses.as_array()?;
        if lenses.is_empty() {
            return None;
        }
        let hash = hash_file(path)?;
        for lens in lenses {
            if !self.current() {
                break;
            }
            let Some(pos) = Position::from_json(&lens["range"]["start"]) else {
                continue;
            };
            if self
                .index
                .0
                .lock()
                .unwrap()
                .files
                .get(path)
                .is_some_and(|(h, rows)| {
                    *h == hash
                        && rows
                            .get(&(pos.line, pos.character))
                            .is_some_and(|(refs, _)| refs.is_some())
                })
            {
                continue;
            }
            let Some(value) = self.request(
                path,
                "textDocument/references",
                references_params(pos, false),
            ) else {
                continue;
            };
            if let Ok((count, false)) = count_unique_locations(&value) {
                self.index
                    .remember(self.revision, path, hash, pos, Some(count), None);
                if count > 0 && count <= 256 {
                    self.index
                        .save_locations(self.revision, path, pos, &value, false);
                }
            }
        }
        Some(())
    }
    fn request(&mut self, path: &Path, method: &str, params: Value) -> Option<Value> {
        while self.current() {
            if !self.budget.allow() {
                return None;
            }
            let (reply, rx) = mpsc::channel();
            let spec = RequestSpec {
                path: path.to_owned(),
                text: String::new(),
                version: 0,
                method: method.into(),
                params: params.clone(),
                timeout: Duration::from_secs(3),
                cancel_key: Some(KEY.into()),
                supersede: false,
                reply,
            };
            self.tx
                .send(Incoming::Command(CommandMessage::Index(spec)))
                .ok()?;
            match rx.recv().ok()? {
                Ok(value) => return Some(value),
                Err(error) if error == BUSY || error == "C# language request cancelled" => {
                    std::thread::sleep(Duration::from_millis(500))
                }
                Err(_) => return None,
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn snapshot_reopens_and_rejects_changed_callers() {
        let home = std::env::temp_dir().join(format!("mink-usage-{}", std::process::id()));
        let root = home.join("source");
        fs::create_dir_all(&root).unwrap();
        let root = root.canonicalize().unwrap();
        let project = root.join("App.csproj");
        let file = root.join("Declaration.cs");
        let caller = root.join("Caller.cs");
        fs::write(&project, "<Project/>").unwrap();
        fs::write(&file, "interface I {}").unwrap();
        fs::write(&caller, "class C {}").unwrap();
        let options = RoslynOptions::new(&root)
            .select_project("App.csproj")
            .with_log_dir(home.join("logs"));
        let open = || Store::open(&options, &Inventory::scan(&root).unwrap()).unwrap();
        let pos = Position::new(0, 10);
        let rows = json!([{"uri":"file:///Caller.cs","range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}}}]);
        let db = open();
        db.put(&file, 10, 0, 10, Some(1), None);
        db.save_locations(&file, pos, &rows, true);
        drop(db);
        let db = open();
        assert_eq!(db.locations(&file, pos), Some(rows));
        let mut count = None;
        db.load(|_, _, _, _, refs, _| count = refs).unwrap();
        assert_eq!(count, Some(1));
        drop(db);
        fs::write(caller, "class C : I {}").unwrap();
        let db = open();
        assert!(db.locations(&file, pos).is_none());
        db.load(|_, _, _, _, _, _| panic!("stale count restored"))
            .unwrap();
        drop(db);
        fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn edits_drop_connected_projects_and_reject_in_flight_writes() {
        let index = UsageIndex::default();
        let mut inv = Inventory::default();
        for (dir, id) in [("/app", 1), ("/lib", 1), ("/other", 2)] {
            inv.projects.insert(dir.into(), id);
        }
        index.0.lock().unwrap().inventory = Arc::new(inv);
        let pos = Position::new(0, 0);
        let old = index.revision();
        let save = |p: &str| index.remember(old, Path::new(p), hash_text("A"), pos, Some(1), None);
        save("/lib/A.cs");
        save("/other/A.cs");
        index.invalidate(Some(Path::new("/app/Caller.cs")));
        save("/lib/A.cs");
        assert!(index.get(Path::new("/lib/A.cs"), "A", pos).is_none());
        assert!(index.get(Path::new("/other/A.cs"), "A", pos).is_some());
        assert!(index.get(Path::new("/other/A.cs"), "B", pos).is_none());
    }
}
