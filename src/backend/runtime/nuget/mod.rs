//! Offline NuGet package source, SemVer, and project reference inspection.
//!
//! These modules perform pure offline parsing: no restore, no network calls,
//! and no external process execution.

use std::collections::BTreeMap;
use std::env;
use std::fs::File;
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};

pub mod client;
pub mod metadata;
pub mod mutations;
pub mod references;
pub mod sources;
pub mod version;

pub use references::nuget_inspect_references;
pub use sources::nuget_list_sources;
pub use version::nuget_compare_versions;

pub(crate) const MAX_XML_BYTES: u64 = 2 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum NugetOperationTag {
    Search,
    CheckUpdates,
    Mutation,
    PackageDetails,
}

struct NugetActiveOperation {
    cancel: Arc<AtomicBool>,
    tag: NugetOperationTag,
    label: &'static str,
}

/// Tracks in-flight NuGet operations so closing or revoking trust can cancel
/// them without touching project files.
pub(crate) struct NugetState {
    active: Mutex<BTreeMap<u64, NugetActiveOperation>>,
}

impl NugetState {
    pub(crate) fn new() -> Self {
        Self {
            active: Mutex::new(BTreeMap::new()),
        }
    }

    pub(crate) fn register(
        &self,
        id: u64,
        tag: NugetOperationTag,
        label: &'static str,
    ) -> Arc<AtomicBool> {
        let cancel = Arc::new(AtomicBool::new(false));
        self.active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(
                id,
                NugetActiveOperation {
                    cancel: Arc::clone(&cancel),
                    tag,
                    label,
                },
            );
        cancel
    }

    pub(crate) fn cancel(&self, id: u64, tag: NugetOperationTag) {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(operation) = active.get(&id)
            && operation.tag == tag
        {
            operation.cancel.store(true, std::sync::atomic::Ordering::SeqCst);
        }
    }

    /// Marks every active operation cancelled and returns their display labels.
    pub(crate) fn cancel_all(&self) -> Vec<&'static str> {
        let active = self
            .active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut labels = Vec::with_capacity(active.len());
        for operation in active.values() {
            operation
                .cancel
                .store(true, std::sync::atomic::Ordering::SeqCst);
            labels.push(operation.label);
        }
        labels
    }

    pub(crate) fn finish(&self, id: u64) {
        self.active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&id);
    }
}

pub(crate) fn read_bounded(path: &Path, limit: u64) -> Result<Vec<u8>, ()> {
    let file = File::open(path).map_err(|_| ())?;
    let metadata = file.metadata().map_err(|_| ())?;
    if metadata.len() > limit {
        return Err(());
    }
    let mut bytes = Vec::new();
    file.take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| ())?;
    if bytes.len() as u64 > limit {
        return Err(());
    }
    Ok(bytes)
}

pub(crate) fn decode_xml_text(bytes: &[u8]) -> Result<String, ()> {
    if bytes.starts_with(&[0xFF, 0xFE]) {
        if (bytes.len() - 2) % 2 != 0 {
            return Err(());
        }
        let units: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|chunk| u16::from_le_bytes([chunk[0], chunk[1]]))
            .collect();
        return String::from_utf16(&units).map_err(|_| ());
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        if (bytes.len() - 2) % 2 != 0 {
            return Err(());
        }
        let units: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|chunk| u16::from_be_bytes([chunk[0], chunk[1]]))
            .collect();
        return String::from_utf16(&units).map_err(|_| ());
    }
    let slice = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF][..]).unwrap_or(bytes);
    String::from_utf8(slice.to_vec()).map_err(|_| ())
}

pub(crate) fn contains_forbidden_xml_decl(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    lower.contains("<!doctype") || lower.contains("<!entity")
}

pub(crate) fn canonicalize_best(path: &Path) -> PathBuf {
    if let Ok(canonical) = std::fs::canonicalize(path) {
        return canonical;
    }
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    lexical_normalize(&absolute)
}

pub(crate) fn lexical_normalize(path: &Path) -> PathBuf {
    let mut result = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                result.pop();
            }
            other => result.push(other.as_os_str()),
        }
    }
    result
}

pub(crate) fn path_to_string(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

pub(crate) fn line_number_at(text: &str, byte_offset: usize) -> Option<u32> {
    if text.is_empty() {
        return None;
    }
    let clamped = byte_offset.min(text.len());
    let line = text.as_bytes()[..clamped]
        .iter()
        .filter(|&&b| b == b'\n')
        .count() as u32
        + 1;
    Some(line)
}

pub(crate) fn node_line(node: roxmltree::Node<'_, '_>) -> Option<u32> {
    line_number_at(node.document().input_text(), node.range().start)
}
