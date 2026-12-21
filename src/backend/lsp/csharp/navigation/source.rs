//! Bounded, on-demand source context for navigation targets, peeks, and
//! reference previews.
//!
//! Documents synced in the session are read from their authoritative buffer;
//! other files are read from disk only when a Roslyn result points at them.
//! Files larger than [`MAX_SOURCE_BYTES`] are skipped for previews so a huge
//! generated file never stalls a response.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use crate::csharp::requests::logical_lines;

use super::types::{NavigationTarget, PeekPreview};

pub const MAX_SOURCE_BYTES: u64 = 8 * 1024 * 1024;
pub const MAX_PREVIEW_CHARS: usize = 200;
pub const MAX_PEEK_CONTEXT_LINES: u32 = 20;
pub const MAX_PEEK_PREVIEWS: usize = 10;
pub const MAX_PEEK_LINE_CHARS: usize = 400;
pub const MAX_PEEK_EXCERPT_BYTES: usize = 64 * 1024;
const MAX_CONTAINING_TYPE_SCAN_LINES: usize = 20_000;
const MAX_CONTAINING_TYPE_SCAN_BYTES: usize = 512 * 1024;
const MAX_PROJECT_SEARCH_LEVELS: usize = 10;
const TYPE_KEYWORDS: [&str; 5] = ["class", "struct", "interface", "record", "enum"];

/// One loaded document snapshot for previews.
#[derive(Debug, Clone)]
pub struct DocSource {
    pub lines: Vec<String>,
    pub version: i64,
    pub is_open: bool,
    pub content_hash: u64,
    pub disk_stamp: Option<(u64, Option<SystemTime>)>,
}

impl DocSource {
    pub fn line(&self, line: u32) -> Option<&str> {
        self.lines.get(line as usize).map(String::as_str)
    }
}

pub fn split_logical_lines(text: &str) -> Vec<String> {
    logical_lines(text).map(str::to_owned).collect()
}

pub fn hash_text(text: &str) -> u64 {
    let mut hash = 0xcbf2_9ce4_8422_2325u64;
    for byte in text.as_bytes() {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash
}

pub fn truncate_chars(text: &str, max: usize) -> (String, bool) {
    if text.chars().count() <= max {
        return (text.to_string(), false);
    }
    (text.chars().take(max).collect(), true)
}

pub fn line_preview(line: &str) -> String {
    let trimmed = line.trim();
    truncate_chars(trimmed, MAX_PREVIEW_CHARS).0
}

pub fn disk_stamp(path: &Path) -> Option<(u64, Option<SystemTime>)> {
    let metadata = std::fs::metadata(path).ok()?;
    Some((metadata.len(), metadata.modified().ok()))
}

pub fn hash_file(path: &Path) -> Option<u64> {
    let metadata = std::fs::metadata(path).ok()?;
    if metadata.len() > MAX_SOURCE_BYTES {
        return None;
    }
    let bytes = std::fs::read(path).ok()?;
    let text = String::from_utf8(bytes).ok()?;
    Some(hash_text(&text))
}

fn load_disk_document(path: &Path) -> Option<DocSource> {
    let stamp = disk_stamp(path)?;
    if stamp.0 > MAX_SOURCE_BYTES {
        return None;
    }
    let text = std::fs::read_to_string(path).ok()?;
    let content_hash = hash_text(&text);
    Some(DocSource {
        lines: split_logical_lines(&text),
        version: 0,
        is_open: false,
        content_hash,
        disk_stamp: Some(stamp),
    })
}

/// Cache of open buffers and on-disk previews for one response. No lock is
/// held across file reads; the open-buffer callback briefly locks the
/// session's document map and returns a shared snapshot.
pub struct SourceCache<'a, F>
where
    F: Fn(&Path) -> Option<(Arc<String>, i64)>,
{
    open: &'a F,
    documents: HashMap<PathBuf, Option<DocSource>>,
    cached_bytes: usize,
    projects: HashMap<PathBuf, (String, String)>,
}

impl<'a, F> SourceCache<'a, F>
where
    F: Fn(&Path) -> Option<(Arc<String>, i64)>,
{
    pub fn new(open: &'a F) -> Self {
        Self {
            open,
            documents: HashMap::new(),
            cached_bytes: 0,
            projects: HashMap::new(),
        }
    }

    pub(super) fn open_document(&self, path: &Path) -> Option<(Arc<String>, i64)> {
        (self.open)(path)
    }

    fn ensure_loaded(&mut self, path: &Path) {
        if self.documents.contains_key(path) {
            return;
        }
        let source = match (self.open)(path) {
            Some((text, version)) => Some(DocSource {
                lines: split_logical_lines(&text),
                version,
                is_open: true,
                content_hash: hash_text(&text),
                disk_stamp: None,
            }),
            None => load_disk_document(path),
        };
        if let Some(doc) = &source {
            let bytes = doc.lines.capacity() * size_of::<String>()
                + doc.lines.iter().map(String::capacity).sum::<usize>();
            if self.cached_bytes + bytes > 16 * 1024 * 1024 {
                self.documents.clear();
                self.cached_bytes = 0;
            }
            self.cached_bytes += bytes;
        }
        self.documents.insert(path.to_path_buf(), source);
    }

    pub fn document(&mut self, path: &Path) -> Option<&DocSource> {
        self.ensure_loaded(path);
        self.documents.get(path).and_then(Option::as_ref)
    }

    pub fn preview_at(&mut self, path: &Path, line: u32) -> String {
        self.document(path)
            .and_then(|document| document.line(line))
            .map(line_preview)
            .unwrap_or_default()
    }

    pub fn containing_type_at(&mut self, path: &Path, line: u32, character_end: u32) -> String {
        match self.document(path) {
            Some(document) => containing_type(&document.lines, line, character_end),
            None => String::new(),
        }
    }

    pub fn project_for(&mut self, path: &Path, workspace_root: Option<&Path>) -> (String, String) {
        let Some(mut directory) = path.parent().map(Path::to_path_buf) else {
            return (String::new(), String::new());
        };
        for _ in 0..MAX_PROJECT_SEARCH_LEVELS {
            let found = self
                .projects
                .entry(directory.clone())
                .or_insert_with(|| scan_project_in(&directory));
            if !found.0.is_empty() {
                return found.clone();
            }
            if workspace_root.is_some_and(|root| root == directory)
                || directory.parent().is_none()
                || directory == Path::new("/")
            {
                break;
            }
            let Some(parent) = directory.parent() else {
                break;
            };
            directory = parent.to_path_buf();
        }
        (String::new(), String::new())
    }

    pub fn peek_preview(&mut self, target: &NavigationTarget, context_lines: u32) -> PeekPreview {
        let context = u64::from(context_lines.min(MAX_PEEK_CONTEXT_LINES)) as u32;
        let focus = target.selection_range;
        let Some(document) = self.document(Path::new(&target.path)) else {
            return PeekPreview {
                target: target.clone(),
                document_version: target.document_version,
                is_synced: target.is_open,
                start_line: focus.start.line,
                end_line: focus.start.line,
                lines: Vec::new(),
                focus_range: focus,
                truncated: true,
            };
        };
        let document_version = document.version;
        let is_synced = document.is_open;
        let lines = &document.lines;
        if lines.is_empty() || focus.start.line as usize >= lines.len() {
            return PeekPreview {
                target: target.clone(),
                document_version,
                is_synced,
                start_line: focus.start.line,
                end_line: focus.start.line,
                lines: Vec::new(),
                focus_range: focus,
                truncated: true,
            };
        }
        let start = focus.start.line.saturating_sub(context);
        let end = focus
            .end
            .line
            .saturating_add(context)
            .min((lines.len() - 1) as u32);
        let mut out_lines = Vec::new();
        let mut bytes = 0usize;
        let mut truncated = false;
        let mut last_line = start;
        for line_number in start..=end {
            let Some(raw) = lines.get(line_number as usize) else {
                break;
            };
            let (text, line_truncated) = truncate_chars(raw, MAX_PEEK_LINE_CHARS);
            truncated |= line_truncated;
            if !out_lines.is_empty() && bytes + text.len() > MAX_PEEK_EXCERPT_BYTES {
                truncated = true;
                break;
            }
            bytes += text.len();
            last_line = line_number;
            out_lines.push(text);
        }
        if out_lines.is_empty() {
            truncated = true;
        }
        let end_line = if out_lines.is_empty() {
            start
        } else {
            last_line
        };
        PeekPreview {
            target: target.clone(),
            document_version,
            is_synced,
            start_line: start,
            end_line,
            lines: out_lines,
            focus_range: focus,
            truncated,
        }
    }
}

/// Find the nearest `.csproj` beside a document without recursing through the
/// solution. Returns `(project stem, project path)`.
fn scan_project_in(directory: &Path) -> (String, String) {
    let Ok(entries) = std::fs::read_dir(directory) else {
        return (String::new(), String::new());
    };
    let mut projects: Vec<PathBuf> = entries
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            path.is_file()
                && path
                    .extension()
                    .and_then(|extension| extension.to_str())
                    .is_some_and(|extension| extension.eq_ignore_ascii_case("csproj"))
        })
        .collect();
    projects.sort();
    let Some(project) = projects.into_iter().next() else {
        return (String::new(), String::new());
    };
    let stem = project
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    (stem, project.to_string_lossy().into_owned())
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum LexState {
    Normal,
    BlockComment,
    String,
    VerbatimString,
    Char,
}

fn is_ident_start(ch: char) -> bool {
    ch == '_' || ch.is_alphabetic()
}

fn is_ident_part(ch: char) -> bool {
    ch == '_' || ch.is_alphanumeric()
}

/// Best-effort lexical scan for enclosing type names. It is only display
/// context for pickers and peeks, bounded in lines and bytes, and never
/// touches source text or line numbers.
pub fn containing_type(lines: &[String], target_line: u32, target_character_end: u32) -> String {
    let line_count = lines.len();
    let end = (target_line as usize + 1).min(line_count);
    if end == 0 || end > MAX_CONTAINING_TYPE_SCAN_LINES {
        return String::new();
    }
    let mut stack: Vec<Option<String>> = Vec::new();
    let mut pending_type: Option<String> = None;
    let mut expect_type_name = false;
    let mut state = LexState::Normal;
    let mut bytes_scanned = 0usize;
    for (line_index, line) in lines[..end].iter().enumerate() {
        bytes_scanned += line.len();
        if bytes_scanned > MAX_CONTAINING_TYPE_SCAN_BYTES {
            return String::new();
        }
        let chars: Vec<char> = line.chars().collect();
        let limit = if line_index + 1 == end && line_index == target_line as usize {
            utf16_prefix_chars(&chars, target_character_end)
        } else {
            chars.len()
        };
        let mut index = 0usize;
        while index < limit {
            let ch = chars[index];
            let next = chars.get(index + 1).copied();
            match state {
                LexState::BlockComment => {
                    if ch == '*' && next == Some('/') {
                        state = LexState::Normal;
                        index += 2;
                        continue;
                    }
                    index += 1;
                }
                LexState::String => {
                    if ch == '\\' {
                        index += 2;
                        continue;
                    }
                    if ch == '"' {
                        state = LexState::Normal;
                    }
                    index += 1;
                }
                LexState::VerbatimString => {
                    if ch == '"' {
                        if next == Some('"') {
                            index += 2;
                            continue;
                        }
                        state = LexState::Normal;
                    }
                    index += 1;
                }
                LexState::Char => {
                    if ch == '\\' {
                        index += 2;
                        continue;
                    }
                    if ch == '\'' {
                        state = LexState::Normal;
                    }
                    index += 1;
                }
                LexState::Normal => {
                    if ch == '/' && next == Some('/') {
                        break;
                    }
                    if ch == '/' && next == Some('*') {
                        state = LexState::BlockComment;
                        index += 2;
                        continue;
                    }
                    if ch == '@' && next == Some('"') {
                        state = LexState::VerbatimString;
                        index += 2;
                        continue;
                    }
                    if ch == '"' {
                        state = LexState::String;
                        index += 1;
                        continue;
                    }
                    if ch == '\'' {
                        state = LexState::Char;
                        index += 1;
                        continue;
                    }
                    if is_ident_start(ch) {
                        let start = index;
                        index += 1;
                        while index < limit && is_ident_part(chars[index]) {
                            index += 1;
                        }
                        let token: String = chars[start..index].iter().collect();
                        if expect_type_name {
                            if token == "class" || token == "struct" {
                                continue;
                            }
                            pending_type = Some(token);
                            expect_type_name = false;
                        } else if TYPE_KEYWORDS.contains(&token.as_str()) && pending_type.is_none()
                        {
                            expect_type_name = true;
                        }
                        continue;
                    }
                    match ch {
                        '{' => {
                            stack.push(pending_type.take());
                            expect_type_name = false;
                        }
                        '}' => {
                            stack.pop();
                        }
                        ';' => {
                            pending_type = None;
                            expect_type_name = false;
                        }
                        _ => {}
                    }
                    index += 1;
                }
            }
        }
        // A single-line comment ends at the newline; block/string states persist.
        if state == LexState::String || state == LexState::Char {
            state = LexState::Normal;
        }
    }
    let mut names: Vec<&str> = stack.iter().filter_map(|entry| entry.as_deref()).collect();
    if let Some(pending) = pending_type.as_deref() {
        names.push(pending);
    }
    names.join(".")
}

fn utf16_prefix_chars(chars: &[char], units: u32) -> usize {
    let mut consumed = 0u32;
    for (index, ch) in chars.iter().enumerate() {
        if consumed >= units {
            return index;
        }
        consumed = consumed.saturating_add(ch.len_utf16() as u32);
    }
    chars.len()
}

/// Best-effort project context for display: nearest project stem/path by
/// scanning parent directories only (never the solution tree).
pub fn project_context(path: &Path, workspace_root: Option<&Path>) -> (String, String) {
    let mut directory = path.parent().map(Path::to_path_buf);
    for _ in 0..MAX_PROJECT_SEARCH_LEVELS {
        let Some(current) = directory else {
            break;
        };
        let found = scan_project_in(&current);
        if !found.0.is_empty() {
            return found;
        }
        if workspace_root.is_some_and(|root| root == current) || current == Path::new("/") {
            break;
        }
        directory = current.parent().map(Path::to_path_buf);
    }
    (String::new(), String::new())
}
