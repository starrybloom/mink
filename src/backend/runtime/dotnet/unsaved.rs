//! Pre-launch unsaved workspace document resolution (#94).

use std::collections::HashSet;
use std::env;
use std::ffi::OsString;
use std::fs;
use std::path::{Component, Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DirtyDocumentInput {
    pub id: String,
    pub path: Option<String>,
    pub display_name: String,
    pub relative_detail: String,
    pub is_untitled: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UnsavedAffectedFile {
    pub id: String,
    pub path: String,
    pub display_name: String,
    pub relative_detail: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UnsavedResolution {
    pub requires_confirmation: bool,
    pub affected_files: Vec<UnsavedAffectedFile>,
    pub ignored_external_count: u32,
    pub ignored_untitled_count: u32,
    pub summary_message: String,
}

pub fn resolve_unsaved_inputs(
    workspace_root: &str,
    dirty_documents: &[DirtyDocumentInput],
) -> UnsavedResolution {
    let canonical_workspace = resolve_path(Path::new(workspace_root));
    let mut affected_files = Vec::new();
    let mut included_ids = HashSet::new();
    let mut ignored_external_count: u32 = 0;
    let mut ignored_untitled_count: u32 = 0;

    for document in dirty_documents {
        let path_value = document
            .path
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty());

        if document.is_untitled || path_value.is_none() {
            ignored_untitled_count += 1;
            continue;
        }
        let Some(raw_path) = path_value else {
            continue;
        };

        let resolved = resolve_path(Path::new(raw_path));
        if !resolved.starts_with(&canonical_workspace) {
            ignored_external_count += 1;
            continue;
        }

        if !included_ids.insert(document.id.clone()) {
            continue;
        }

        let relative_detail = if document.relative_detail.trim().is_empty() {
            derive_relative_detail(&resolved, &canonical_workspace)
        } else {
            document.relative_detail.clone()
        };

        affected_files.push(UnsavedAffectedFile {
            id: document.id.clone(),
            path: path_to_display(&resolved),
            display_name: document.display_name.clone(),
            relative_detail,
        });
    }

    let count = affected_files.len();
    let requires_confirmation = count > 0;
    let summary_message = match count {
        0 => String::new(),
        1 => "The tool will read the saved version of this workspace file from disk.".to_string(),
        n => format!(
            "The tool will read the saved versions of these {n} workspace files from disk."
        ),
    };

    UnsavedResolution {
        requires_confirmation,
        affected_files,
        ignored_external_count,
        ignored_untitled_count,
        summary_message,
    }
}

fn derive_relative_detail(file_path: &Path, canonical_workspace: &Path) -> String {
    let parent = file_path.parent().unwrap_or(canonical_workspace);
    let relative = parent
        .strip_prefix(canonical_workspace)
        .map(path_to_display)
        .unwrap_or_default();
    if relative.is_empty() || relative == "." {
        "unsaved changes".to_string()
    } else {
        format!("{relative} · unsaved changes")
    }
}

fn resolve_path(path: &Path) -> PathBuf {
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    let normalized = lexical_normalize(&absolute);
    if let Ok(canonical) = fs::canonicalize(&normalized) {
        return canonical;
    }

    let mut cursor = normalized.clone();
    let mut suffix: Vec<OsString> = Vec::new();
    loop {
        if let Ok(canonical) = fs::canonicalize(&cursor) {
            let mut result = canonical;
            for part in suffix.iter().rev() {
                result.push(part);
            }
            return result;
        }
        let Some(name) = cursor.file_name().map(|name| name.to_os_string()) else {
            return normalized;
        };
        suffix.push(name);
        if !cursor.pop() {
            return normalized;
        }
    }
}

fn lexical_normalize(path: &Path) -> PathBuf {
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

fn path_to_display(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}
