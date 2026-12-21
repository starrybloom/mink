//! Populate CodeLens counts for unopened solution files during Roslyn idle time.
use super::{CommandMessage, Incoming, RoslynOptions};
use crate::csharp::navigation::{
    UsageCountValue, confirmed_value, count_unique_locations, hash_file, hash_text,
};
use crate::csharp::requests::{Position, references_params};
use crate::csharp::session::RequestSpec;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{
    Arc, Mutex,
    mpsc::{self, SyncSender},
};
use std::time::Duration;

pub(super) const KEY: &str = "solution-usage";
pub(super) const BUSY: &str = "interactive work pending";
const MAX_DECLARATIONS: usize = 100_000;
pub type Counts = (UsageCountValue, UsageCountValue);

#[derive(Default, Debug)]
struct State {
    files: HashMap<PathBuf, (u64, Vec<(Position, Counts)>)>,
    revision: u64,
    wake: Option<SyncSender<()>>,
}

#[derive(Default, Debug, Clone)]
pub(super) struct UsageIndex(Arc<Mutex<State>>);

impl UsageIndex {
    pub(super) fn get(&self, path: &Path, text: &str, position: Position) -> Option<Counts> {
        let state = self.0.lock().ok()?;
        let (hash, rows) = state.files.get(path)?;
        if *hash != hash_text(text) {
            return None;
        }
        rows.iter()
            .find(|row| row.0 == position)
            .map(|row| row.1.clone())
    }

    pub(super) fn differs_from_disk(&self, path: &Path, text: &str) -> bool {
        let active = self.0.lock().unwrap().wake.is_some();
        active && hash_file(path) != Some(hash_text(text))
    }

    pub(super) fn invalidate(&self) {
        let mut state = self.0.lock().unwrap();
        state.files.clear();
        state.revision += 1;
        if let Some(wake) = &state.wake {
            let _ = wake.try_send(());
        }
    }

    pub(super) fn stop(&self) {
        self.0.lock().unwrap().wake = None;
        self.invalidate();
    }

    pub(super) fn start(&self, options: &RoslynOptions, tx: SyncSender<Incoming>) {
        let (wake, rx) = mpsc::sync_channel(1);
        self.0.lock().unwrap().wake = Some(wake);
        let index = self.clone();
        let root = options.workspace_root.clone();
        let _ = std::thread::Builder::new()
            .name("mink-usage".into())
            .spawn(move || {
                let mut quiet = Duration::from_secs(2);
                loop {
                    match rx.recv_timeout(quiet) {
                        Ok(()) => continue,
                        Err(mpsc::RecvTimeoutError::Disconnected) => return,
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                    }
                    let revision = index.0.lock().unwrap().revision;
                    Scan {
                        index: &index,
                        revision,
                        tx: &tx,
                        remaining: MAX_DECLARATIONS,
                    }
                    .visit(&root);
                    if rx.recv().is_err() {
                        return;
                    }
                    quiet = Duration::from_secs(10);
                }
            });
    }
}

struct Scan<'a> {
    index: &'a UsageIndex,
    revision: u64,
    tx: &'a SyncSender<Incoming>,
    remaining: usize,
}

impl Scan<'_> {
    fn current(&self) -> bool {
        self.remaining > 0 && self.index.0.lock().unwrap().revision == self.revision
    }

    fn visit(&mut self, root: &Path) {
        let Ok(entries) = std::fs::read_dir(root) else {
            return;
        };
        for entry in entries.flatten() {
            if !self.current() {
                return;
            }
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            let path = entry.path();
            if kind.is_dir() {
                let name = entry.file_name();
                let name = name.to_string_lossy();
                if !name.starts_with('.') && !matches!(&*name, "bin" | "obj" | "node_modules") {
                    self.visit(&path);
                }
            } else if kind.is_file()
                && path
                    .extension()
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("cs"))
            {
                self.file(&path);
            }
        }
    }

    fn file(&mut self, path: &Path) -> Option<()> {
        let lenses = self.request(path, "textDocument/codeLens", json!({}))?;
        let lenses = lenses.as_array()?;
        if lenses.is_empty() {
            return None;
        }
        let hash = hash_file(path)?;
        let mut rows = Vec::new();
        for lens in lenses {
            if !self.current() {
                break;
            }
            let Some(pos) = Position::from_json(&lens["range"]["start"]) else {
                continue;
            };
            let Some(references) = self.count(
                path,
                "textDocument/references",
                references_params(pos, false),
            ) else {
                continue;
            };
            let Some(implementations) =
                self.count(path, "textDocument/implementation", json!({"position":pos}))
            else {
                continue;
            };
            rows.push((pos, (references, implementations)));
            self.remaining -= 1;
            // Leave CPU time for the editor even when Roslyn answers immediately.
            if self.remaining.is_multiple_of(8) {
                std::thread::sleep(Duration::from_millis(10));
            }
        }
        let mut state = self.index.0.lock().unwrap();
        if state.revision == self.revision && !rows.is_empty() {
            state.files.insert(path.to_owned(), (hash, rows));
        }
        Some(())
    }

    fn count(&self, path: &Path, method: &str, params: Value) -> Option<UsageCountValue> {
        let value = self.request(path, method, params)?;
        let (count, truncated) = count_unique_locations(&value).ok()?;
        Some(confirmed_value(count, truncated))
    }

    fn request(&self, path: &Path, method: &str, params: Value) -> Option<Value> {
        while self.current() {
            let (reply, rx) = mpsc::channel();
            let spec = RequestSpec {
                path: path.to_owned(),
                text: String::new(),
                version: 0,
                method: method.into(),
                params: params.clone(),
                timeout: Duration::from_secs(10),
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
