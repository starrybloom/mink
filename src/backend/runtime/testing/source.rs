//! Project-scoped declaration resolution for Test Explorer (#114).

use std::fs;
use std::path::{Path, PathBuf};

use crate::tools::{WorkspaceTools, lock};

use super::model::*;

const MAX_SOURCE_BYTES: u64 = 2 * 1024 * 1024;
const MAX_SCAN_DEPTH: usize = 16;
const SKIPPED_DIRS: &[&str] = &[
    "bin",
    "obj",
    ".git",
    "node_modules",
    "target",
    ".vs",
    ".build",
];

#[derive(Clone)]
struct RawDeclaration {
    file_path: String,
    line: u32,
    column: u32,
    signature: String,
    preview_lines: Vec<String>,
    enclosing_classes: Vec<String>,
}

pub(crate) fn resolve_declaration(
    tools: &WorkspaceTools,
    test_id: String,
) -> TestDeclarationResolution {
    let identity = {
        let inner = lock(tools.inner_arc());
        inner
            .testing
            .snapshot
            .tests
            .iter()
            .find(|test| test.id == test_id)
            .cloned()
    };
    let Some(identity) = identity else {
        return missing(
            &test_id,
            format!(
                "Test {} is not present in the latest discovered test list.",
                test_id
            ),
        );
    };
    let project_path = Path::new(&identity.project_path);
    let project_dir = project_path
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| project_path.to_path_buf());
    let canonical_project_dir = crate::nuget::canonicalize_best(&project_dir);
    if !canonical_project_dir.is_dir() {
        return missing(
            &test_id,
            format!(
                "Project directory {} is not accessible.",
                canonical_project_dir.display()
            ),
        );
    }
    let project_name = if identity.project_name.trim().is_empty() {
        project_path
            .file_stem()
            .map(|stem| stem.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Project".to_string())
    } else {
        identity.project_name.clone()
    };

    if let (Some(source_file), Some(source_line)) =
        (identity.source_file.as_deref(), identity.source_line)
    {
        if let Some(candidate) = verified_runner_location(
            Path::new(source_file),
            source_line,
            &canonical_project_dir,
            &project_name,
        ) {
            return resolved(&test_id, candidate);
        }
    }

    let mut declarations = Vec::new();
    let mut files = Vec::new();
    collect_cs_files(&canonical_project_dir, 0, &mut files);
    files.sort();
    for file in files {
        declarations.extend(scan_file(&file, &identity.method_name));
    }

    let wanted_class = identity
        .class_name
        .rsplit('.')
        .next()
        .unwrap_or(&identity.class_name)
        .trim();
    if !wanted_class.is_empty() {
        let matching: Vec<RawDeclaration> = declarations
            .iter()
            .filter(|declaration| {
                declaration.enclosing_classes.iter().any(|class| {
                    class == wanted_class
                        || class.ends_with(&format!(".{wanted_class}"))
                        || wanted_class.ends_with(&format!(".{class}"))
                })
            })
            .cloned()
            .collect();
        if !matching.is_empty() {
            declarations = matching;
        }
    }
    declarations.sort_by(|a, b| {
        a.file_path
            .cmp(&b.file_path)
            .then(a.line.cmp(&b.line))
            .then(a.column.cmp(&b.column))
    });
    if declarations.is_empty() {
        let class_part = if identity.class_name.is_empty() {
            String::new()
        } else {
            format!(" in class {}", identity.class_name)
        };
        return missing(
            &test_id,
            format!(
                "No declaration for {}{} was found inside project {}.",
                identity.method_name,
                class_part,
                project_name
            ),
        );
    }
    let candidates: Vec<TestDeclarationCandidate> = declarations
        .into_iter()
        .map(|declaration| {
            let file_name = Path::new(&declaration.file_path)
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
                .unwrap_or_default();
            TestDeclarationCandidate {
                file_path: declaration.file_path,
                display_location: format!(
                    "{project_name} / {file_name} · {}",
                    declaration.line
                ),
                line: declaration.line,
                column: declaration.column,
                signature: declaration.signature,
                preview_lines: declaration.preview_lines,
            }
        })
        .collect();
    if candidates.len() == 1 {
        TestDeclarationResolution {
            test_id,
            state: TestDeclarationResolutionState::Resolved,
            candidates,
            reason: None,
        }
    } else {
        let reason = format!(
            "Found {} matching declarations for {} inside project {}.",
            candidates.len(),
            identity.method_name,
            project_name
        );
        TestDeclarationResolution {
            test_id,
            state: TestDeclarationResolutionState::Ambiguous,
            candidates,
            reason: Some(reason),
        }
    }
}

fn resolved(test_id: &str, candidate: TestDeclarationCandidate) -> TestDeclarationResolution {
    TestDeclarationResolution {
        test_id: test_id.to_string(),
        state: TestDeclarationResolutionState::Resolved,
        candidates: vec![candidate],
        reason: None,
    }
}

fn missing(test_id: &str, reason: String) -> TestDeclarationResolution {
    TestDeclarationResolution {
        test_id: test_id.to_string(),
        state: TestDeclarationResolutionState::Missing,
        candidates: Vec::new(),
        reason: Some(reason),
    }
}

fn verified_runner_location(
    source_file: &Path,
    source_line: u32,
    project_dir: &Path,
    project_name: &str,
) -> Option<TestDeclarationCandidate> {
    let resolved = if source_file.is_absolute() {
        source_file.to_path_buf()
    } else {
        project_dir.join(source_file)
    };
    if source_line == 0 || !resolved.is_file() {
        return None;
    }
    let canonical_file = crate::nuget::canonicalize_best(&resolved);
    if !canonical_file.starts_with(project_dir) {
        return None;
    }
    let lines = read_lines(&canonical_file)?;
    let index = (source_line as usize).checked_sub(1)?;
    let line = lines.get(index)?;
    let trimmed = line.trim();
    if trimmed.is_empty() {
        return None;
    }
    let leading = line.len() - line.trim_start().len();
    Some(TestDeclarationCandidate {
        file_path: crate::nuget::path_to_string(&canonical_file),
        display_location: format!(
            "{project_name} / {} · {source_line}",
            canonical_file
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
                .unwrap_or_default()
        ),
        line: source_line,
        column: (leading + 1) as u32,
        signature: trimmed.to_string(),
        preview_lines: preview_lines(&lines, index),
    })
}

fn collect_cs_files(dir: &Path, depth: usize, files: &mut Vec<PathBuf>) {
    if depth > MAX_SCAN_DEPTH {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let mut entries: Vec<_> = entries.flatten().collect();
    entries.sort_by_key(|entry| entry.path());
    for entry in entries {
        let path = entry.path();
        let Ok(file_type) = entry.file_type() else {
            continue;
        };
        if file_type.is_dir() {
            let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
            if SKIPPED_DIRS.contains(&name.as_str()) {
                continue;
            }
            collect_cs_files(&path, depth + 1, files);
        } else if file_type.is_file()
            && path
                .extension()
                .and_then(|ext| ext.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("cs"))
        {
            files.push(path);
        }
    }
}

fn scan_file(path: &Path, method_name: &str) -> Vec<RawDeclaration> {
    if method_name.trim().is_empty() {
        return Vec::new();
    }
    let Ok(bytes) = crate::nuget::read_bounded(path, MAX_SOURCE_BYTES) else {
        return Vec::new();
    };
    let text = String::from_utf8_lossy(&bytes);
    let lines: Vec<String> = text.lines().map(str::to_string).collect();
    let file_path = crate::nuget::path_to_string(&crate::nuget::canonicalize_best(path));
    let mut declarations = Vec::new();
    let mut class_stack: Vec<(String, i32)> = Vec::new();
    let mut depth: i32 = 0;
    for (index, raw_line) in lines.iter().enumerate() {
        let trimmed = raw_line.trim();
        let class_declaration = find_class_declaration(trimmed);
        if let Some(class_name) = class_declaration.as_deref() {
            class_stack.push((class_name.to_string(), depth));
        }
        if let Some(column) = match_method_declaration(trimmed, method_name) {
            let line_number = (index + 1) as u32;
            let leading = raw_line.len() - raw_line.trim_start().len();
            declarations.push(RawDeclaration {
                file_path: file_path.clone(),
                line: line_number,
                column: (leading + column) as u32,
                signature: trimmed.to_string(),
                preview_lines: preview_lines(&lines, index),
                enclosing_classes: class_stack
                    .iter()
                    .map(|(name, _)| name.clone())
                    .collect(),
            });
        }
        let (open, close) = count_braces(raw_line);
        depth += open - close;
        while let Some((_, parent_depth)) = class_stack.last() {
            if close > 0 && depth <= *parent_depth {
                class_stack.pop();
            } else {
                break;
            }
        }
    }
    declarations
}

fn find_class_declaration(trimmed: &str) -> Option<String> {
    if trimmed.is_empty()
        || trimmed.starts_with("//")
        || trimmed.starts_with('*')
        || trimmed.starts_with('[')
    {
        return None;
    }
    let tokens: Vec<(usize, &str)> = trimmed
        .split_whitespace()
        .filter_map(|token| {
            let start = trimmed.find(token)?;
            Some((start, token))
        })
        .collect();
    for (index, (_, token)) in tokens.iter().enumerate() {
        if matches!(
            *token,
            "class" | "struct" | "record" | "interface"
        ) {
            let next = tokens.get(index + 1)?.1;
            let name: String = next
                .chars()
                .take_while(|ch| ch.is_ascii_alphanumeric() || *ch == '_' || *ch == '.')
                .collect();
            if !name.is_empty() {
                return Some(name.rsplit('.').next().unwrap_or(&name).to_string());
            }
        }
    }
    None
}

fn match_method_declaration(trimmed: &str, method_name: &str) -> Option<usize> {
    if trimmed.is_empty()
        || trimmed.starts_with("//")
        || trimmed.starts_with("/*")
        || trimmed.starts_with('*')
        || trimmed.starts_with('#')
    {
        return None;
    }
    if trimmed.starts_with('[') {
        let close = trimmed.rfind(']')?;
        let after = &trimmed[close + 1..];
        let offset = trimmed.len() - after.trim_start().len();
        return match_method_declaration(trimmed[offset..].trim_end(), method_name)
            .map(|column| column + offset);
    }
    let lower = trimmed.to_ascii_lowercase();
    for prefix in [
        "using ",
        "namespace ",
        "return ",
        "await ",
        "throw ",
        "yield ",
        "new ",
        "if ",
        "if(",
        "else ",
        "else{",
        "for ",
        "for(",
        "foreach ",
        "foreach(",
        "while ",
        "while(",
        "switch ",
        "switch(",
        "catch ",
        "catch(",
        "lock ",
        "lock(",
        "fixed ",
        "checked ",
        "unchecked ",
        "assert.",
        "var ",
        "this.",
        "base.",
    ] {
        if lower.starts_with(prefix) {
            return None;
        }
    }
    let bytes = trimmed.as_bytes();
    for (index, _) in trimmed.match_indices(method_name) {
        if index > 0 {
            let previous = bytes[index - 1] as char;
            if previous.is_ascii_alphanumeric() || previous == '_' || previous == '.' {
                continue;
            }
        }
        let after_name = index + method_name.len();
        if after_name < bytes.len() {
            let next = bytes[after_name] as char;
            if next.is_ascii_alphanumeric() || next == '_' {
                continue;
            }
        }
        let mut cursor = after_name;
        let rest = &trimmed[cursor..];
        let trimmed_rest = rest.trim_start();
        cursor = trimmed.len() - trimmed_rest.len();
        if trimmed[cursor..].starts_with('<') {
            if let Some(close) = trimmed[cursor..].find('>') {
                cursor += close + 1;
                let rest = trimmed[cursor..].trim_start();
                cursor = trimmed.len() - rest.len();
            } else {
                continue;
            }
        }
        if !trimmed[cursor..].starts_with('(') {
            continue;
        }
        let before = trimmed[..index].trim_end();
        if before.is_empty() {
            continue;
        }
        if before.ends_with('.')
            || before.contains('=')
            || before.contains(';')
            || before.contains('{')
            || before.contains('}')
            || before.contains('(')
            || before.contains(',')
            || before.contains('!')
        {
            continue;
        }
        let last_char = before.chars().last()?;
        if !(last_char.is_ascii_alphanumeric()
            || matches!(last_char, '_' | '>' | ']' | '?' | '*'))
        {
            continue;
        }
        // Must look like `modifiers/type name(` rather than a bare call.
        let token_count = before.split_whitespace().count();
        if token_count == 0 {
            continue;
        }
        return Some(index + 1);
    }
    None
}

fn count_braces(line: &str) -> (i32, i32) {
    let mut open = 0;
    let mut close = 0;
    let mut chars = line.chars().peekable();
    let mut in_string: Option<char> = None;
    let mut escaped = false;
    while let Some(ch) = chars.next() {
        if let Some(quote) = in_string {
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == quote {
                in_string = None;
            }
            continue;
        }
        if ch == '/' && chars.peek() == Some(&'/') {
            break;
        }
        if ch == '"' || ch == '\'' {
            in_string = Some(ch);
            continue;
        }
        match ch {
            '{' => open += 1,
            '}' => close += 1,
            _ => {}
        }
    }
    (open, close)
}

fn read_lines(path: &Path) -> Option<Vec<String>> {
    let bytes = crate::nuget::read_bounded(path, MAX_SOURCE_BYTES).ok()?;
    let text = String::from_utf8_lossy(&bytes);
    Some(text.lines().map(str::to_string).collect())
}

fn preview_lines(lines: &[String], index: usize) -> Vec<String> {
    if lines.is_empty() {
        return Vec::new();
    }
    let first = index.min(lines.len() - 1);
    if first + 1 < lines.len() {
        vec![
            lines[first].trim_end().to_string(),
            lines[first + 1].trim_end().to_string(),
        ]
    } else if first > 0 {
        vec![
            lines[first - 1].trim_end().to_string(),
            lines[first].trim_end().to_string(),
        ]
    } else {
        vec![lines[first].trim_end().to_string()]
    }
}
