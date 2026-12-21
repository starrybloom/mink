//! Workspace-scoped counts and file ranges. Source buffers are never persisted.
use super::RoslynOptions;
use crate::csharp::navigation::hash_text;
use rusqlite::{Connection, params};
use std::collections::{BTreeMap, HashMap};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

#[derive(Debug, Default)]
pub(super) struct Inventory {
    pub files: Vec<PathBuf>,
    // Components are conservative: edits can affect callers and callees.
    pub projects: HashMap<PathBuf, usize>,
    stamp: u64,
}

impl Inventory {
    pub fn component(&self, path: &Path) -> Option<usize> {
        path.ancestors()
            .find_map(|dir| self.projects.get(dir).copied())
    }

    pub fn scan(root: &Path) -> std::io::Result<Self> {
        let mut files = BTreeMap::new();
        let mut dirs = vec![root.to_owned()];
        while let Some(dir) = dirs.pop() {
            for entry in std::fs::read_dir(dir)? {
                let entry = entry?;
                let kind = entry.file_type()?;
                let path = entry.path();
                if kind.is_dir() {
                    let name = entry.file_name();
                    let name = name.to_string_lossy();
                    if !name.starts_with('.') && !matches!(&*name, "bin" | "obj" | "node_modules") {
                        dirs.push(path);
                    }
                } else if kind.is_file() {
                    let ext = path
                        .extension()
                        .unwrap_or_default()
                        .to_string_lossy()
                        .to_ascii_lowercase();
                    if matches!(
                        ext.as_str(),
                        "cs" | "csproj"
                            | "sln"
                            | "slnx"
                            | "props"
                            | "targets"
                            | "json"
                            | "editorconfig"
                            | "resx"
                            | "razor"
                            | "cshtml"
                            | "config"
                    ) {
                        let meta = entry.metadata()?;
                        files.insert(path, (ext, meta.len(), meta.modified()?));
                    }
                }
            }
        }
        let mut stamp = DefaultHasher::new();
        files.hash(&mut stamp);
        let mut inv = Self {
            stamp: stamp.finish(),
            ..Default::default()
        };
        let mut edges = Vec::new();
        let mut uncertain = false;
        for (file, (ext, _, _)) in files {
            if ext == "cs" {
                inv.files.push(file);
                continue;
            }
            if !matches!(ext.as_str(), "csproj" | "props" | "targets") {
                continue;
            }
            let xml = std::fs::read_to_string(&file)?;
            if ext != "csproj" {
                uncertain |= xml.contains("ProjectReference") || xml.contains("<Compile Include");
                continue;
            }
            let dir = file.parent().unwrap().to_owned();
            let id = inv.projects.len();
            uncertain |= inv.projects.insert(dir.clone(), id).is_some();
            let Ok(doc) = roxmltree::Document::parse(&xml) else {
                uncertain = true;
                continue;
            };
            for node in doc.descendants().filter(|n| n.is_element()) {
                let Some(include) = node.attribute("Include") else {
                    continue;
                };
                if node.has_tag_name("Compile") && (include.contains("..") || include.contains('$'))
                {
                    uncertain = true;
                }
                if node.has_tag_name("ProjectReference") {
                    let target = dir.join(include.replace('\\', "/"));
                    if let Ok(target) = target.canonicalize()
                        && let Some(base) = target.parent()
                    {
                        edges.push((dir.clone(), base.to_owned()));
                    } else {
                        uncertain = true;
                    }
                }
            }
        }
        for (a, b) in edges {
            let (Some(&from), Some(&to)) = (inv.projects.get(&a), inv.projects.get(&b)) else {
                uncertain = true;
                break;
            };
            if from != to {
                for id in inv.projects.values_mut() {
                    if *id == from {
                        *id = to;
                    }
                }
            }
        }
        if uncertain {
            inv.projects.clear();
        }
        Ok(inv)
    }
}

#[derive(Debug)]
pub(super) struct Store {
    db: Mutex<Connection>,
    stamp: i64,
}

impl Store {
    pub fn open(options: &RoslynOptions, inv: &Inventory) -> Option<Self> {
        let selection = options
            .solution
            .as_ref()
            .or_else(|| options.projects.first())?;
        let root = options.log_dir.parent()?.join("usage-v1");
        std::fs::create_dir_all(&root).ok()?;
        let id = hash_text(&selection.to_string_lossy());
        let db = Connection::open(root.join(format!("{id:x}.sqlite3"))).ok()?;
        db.busy_timeout(std::time::Duration::from_millis(50)).ok()?;
        db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS locations(file TEXT,line INTEGER,col INTEGER,stamp INTEGER,payload BLOB, foreground INTEGER, UNIQUE(file,line,col));
            CREATE TABLE IF NOT EXISTS counts(file TEXT, line INTEGER, col INTEGER, hash INTEGER, refs INTEGER, impls INTEGER, stamp INTEGER, PRIMARY KEY(file,line,col)) WITHOUT ROWID;").ok()?;
        let stamp = inv.stamp as i64;
        db.execute("DELETE FROM counts WHERE stamp != ?1", [stamp])
            .ok()?;
        db.execute("DELETE FROM locations WHERE stamp != ?1", [stamp])
            .ok()?;
        Some(Self {
            db: Mutex::new(db),
            stamp,
        })
    }

    pub fn load(
        &self,
        mut visit: impl FnMut(PathBuf, u64, u32, u32, Option<u32>, Option<u32>),
    ) -> rusqlite::Result<()> {
        let conn = self.db.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT file,hash,line,col,refs,impls FROM counts WHERE stamp=?1 LIMIT 100000",
        )?;
        let mut rows = stmt.query([self.stamp])?;
        while let Some(row) = rows.next()? {
            visit(
                PathBuf::from(row.get::<_, String>(0)?),
                row.get::<_, i64>(1)? as u64,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
                row.get(5)?,
            );
        }
        Ok(())
    }

    pub fn locations(
        &self,
        path: &Path,
        pos: crate::csharp::requests::Position,
    ) -> Option<serde_json::Value> {
        let bytes: Vec<u8> = self
            .db
            .lock()
            .ok()?
            .query_row(
                "SELECT payload FROM locations
             WHERE file=?1 AND line=?2 AND col=?3 AND stamp=?4 AND length(payload)<=1048576",
                params![path.to_string_lossy(), pos.line, pos.character, self.stamp],
                |row| row.get(0),
            )
            .ok()?;
        serde_json::from_slice(&bytes).ok()
    }

    pub fn save_locations(
        &self,
        path: &Path,
        pos: crate::csharp::requests::Position,
        rows: &serde_json::Value,
        foreground: bool,
    ) {
        let Ok(payload) = serde_json::to_vec(rows) else {
            return;
        };
        if payload.len() > 1048576 {
            return;
        }
        let Ok(conn) = self.db.lock() else { return };
        let _ = conn.execute(
            "INSERT OR REPLACE INTO locations VALUES(?1,?2,?3,?4,?5,?6)",
            params![
                path.to_string_lossy(),
                pos.line,
                pos.character,
                self.stamp,
                payload,
                foreground
            ],
        );
        // Speculative lookups must not evict results explicitly requested by the user.
        let _ = conn.execute(
            "DELETE FROM locations WHERE foreground=?1 AND rowid <=
             (SELECT rowid FROM locations WHERE foreground=?1 ORDER BY rowid DESC LIMIT 1 OFFSET 16)",
            [foreground],
        );
    }

    pub fn put(
        &self,
        path: &Path,
        hash: u64,
        line: u32,
        col: u32,
        refs: Option<u32>,
        impls: Option<u32>,
    ) {
        let Ok(conn) = self.db.lock() else { return };
        let _ = conn.execute(
            "INSERT OR REPLACE INTO counts VALUES(?1,?2,?3,?4,?5,?6,?7)",
            params![
                path.to_string_lossy(),
                line,
                col,
                hash as i64,
                refs,
                impls,
                self.stamp
            ],
        );
    }
}
