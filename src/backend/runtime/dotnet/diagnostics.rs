//! Build diagnostic parser and target-scoped problem registry (#97).

use std::collections::HashSet;
use std::path::{Component, Path, PathBuf};

/// Canonical build diagnostic parsed from MSBuild/compiler output.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ParsedBuildDiagnostic {
    pub id: String,
    pub severity: String,
    pub code: String,
    pub message: String,
    pub file_path: String,
    pub file_name: String,
    pub line: u32,
    pub column: u32,
    pub end_line: u32,
    pub end_column: u32,
    pub project_name: String,
    pub project_path: Option<String>,
    pub framework: Option<String>,
    pub target_display: String,
}

/// Replacement result for one target/framework diagnostics bucket.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BuildDiagnosticsUpdate {
    pub target_key: String,
    pub target_display: String,
    pub framework: Option<String>,
    pub cleared_previous_count: u32,
    pub diagnostics: Vec<ParsedBuildDiagnostic>,
}

struct TargetSuffix {
    project: Option<String>,
    framework: Option<String>,
}

/// Parses one line of `dotnet build` / `dotnet check` output into a structured
/// diagnostic, or `None` for ordinary build output.
pub fn parse_build_diagnostic_line(
    line: &str,
    workspace_root: &Path,
    default_project_path: Option<&Path>,
    default_framework: Option<&str>,
) -> Option<ParsedBuildDiagnostic> {
    let cleaned = strip_msbuild_prefixes(line.trim());
    if cleaned.is_empty() {
        return None;
    }
    let (without_suffix, suffix) = strip_target_suffix(cleaned);
    let (marker_start, severity, rest_start) = find_severity_marker(without_suffix)?;
    let origin_raw = without_suffix.get(..marker_start)?.trim();
    if origin_raw.is_empty() {
        return None;
    }
    let rest = without_suffix.get(rest_start..)?.trim_start();
    let bytes = rest.as_bytes();
    let mut code_end = 0;
    while code_end < bytes.len() && is_code_byte(bytes[code_end]) {
        code_end += 1;
    }
    if code_end == 0 {
        return None;
    }
    let code = rest.get(..code_end)?.to_string();
    let after_code = rest.get(code_end..)?.trim_start();
    let message = after_code.strip_prefix(':')?.trim().to_string();

    let (origin_path_raw, start_line, start_column, end_line, end_column) = parse_origin(origin_raw);

    let resolved_project = match suffix.project.as_deref() {
        Some(raw) => resolve_project_path(raw, workspace_root),
        None => default_project_path.and_then(|path| {
            let raw = path.to_string_lossy();
            resolve_project_path(&raw, workspace_root)
        }),
    };
    let project_path = resolved_project.clone();

    let framework = suffix
        .framework
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string)
        .or_else(|| {
            default_framework
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_string)
        });

    let project_name = project_path
        .as_deref()
        .map(project_stem)
        .unwrap_or_default();
    let target_display = format_target_display(&project_name, framework.as_deref());

    let is_file_origin = is_file_like_origin(origin_path_raw);
    let file_path = if is_file_origin {
        resolve_file_path(origin_path_raw, project_path.as_deref(), workspace_root)
    } else {
        origin_path_raw.to_string()
    };
    let file_name = if is_file_origin {
        let name = base_name(&file_path);
        if name.is_empty() {
            origin_path_raw.to_string()
        } else {
            name.to_string()
        }
    } else {
        origin_path_raw.to_string()
    };

    let id = build_diagnostic_id(
        project_path.as_deref(),
        &project_name,
        framework.as_deref(),
        &file_path,
        start_line,
        start_column,
        severity,
        &code,
        &message,
    );

    Some(ParsedBuildDiagnostic {
        id,
        severity: severity.to_string(),
        code,
        message,
        file_path,
        file_name,
        line: start_line,
        column: start_column,
        end_line,
        end_column,
        project_name,
        project_path,
        framework,
        target_display,
    })
}

/// Formats the canonical target label used in diagnostics and cleared-row copy.
pub fn target_display_for(project_path: Option<&Path>, framework: Option<&str>) -> String {
    let project_name = project_path
        .map(|path| project_stem(&path.to_string_lossy()))
        .unwrap_or_default();
    format_target_display(&project_name, framework)
}

/// Target/framework-scoped diagnostic registry that replaces obsolete rows on
/// clean rebuilds without touching other targets.
#[derive(Debug, Clone, Default)]
pub struct BuildDiagnosticRegistry {
    buckets: Vec<DiagnosticBucket>,
}

#[derive(Debug, Clone)]
struct DiagnosticBucket {
    target_key: String,
    framework_key: Option<String>,
    diagnostics: Vec<ParsedBuildDiagnostic>,
}

impl BuildDiagnosticRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn replace_target_diagnostics(
        &mut self,
        target_key: &str,
        target_display: &str,
        framework: Option<&str>,
        new_diagnostics: Vec<ParsedBuildDiagnostic>,
    ) -> BuildDiagnosticsUpdate {
        let normalized_key = normalize_target_key(target_key);
        let (framework_display, framework_key) = normalize_framework(framework);

        let mut seen = HashSet::new();
        let mut deduped = Vec::new();
        for diagnostic in new_diagnostics {
            if seen.insert(diagnostic.id.clone()) {
                deduped.push(diagnostic);
            }
        }

        let mut cleared_previous_count = 0usize;
        let mut found_index = None;
        for (index, bucket) in self.buckets.iter().enumerate() {
            if bucket.target_key == normalized_key && bucket.framework_key == framework_key {
                found_index = Some(index);
                cleared_previous_count = bucket.diagnostics.len();
                break;
            }
        }

        if let Some(index) = found_index {
            if deduped.is_empty() {
                self.buckets.remove(index);
            } else {
                self.buckets[index].diagnostics = deduped.clone();
            }
        } else if !deduped.is_empty() {
            self.buckets.push(DiagnosticBucket {
                target_key: normalized_key.clone(),
                framework_key: framework_key.clone(),
                diagnostics: deduped.clone(),
            });
        }

        BuildDiagnosticsUpdate {
            target_key: normalized_key,
            target_display: target_display.to_string(),
            framework: framework_display,
            cleared_previous_count: cleared_previous_count.min(u32::MAX as usize) as u32,
            diagnostics: deduped,
        }
    }

    pub fn diagnostics_for_target(
        &self,
        target_key: &str,
        framework: Option<&str>,
    ) -> Vec<ParsedBuildDiagnostic> {
        let normalized_key = normalize_target_key(target_key);
        let (_, framework_key) = normalize_framework(framework);
        self.buckets
            .iter()
            .find(|bucket| {
                bucket.target_key == normalized_key && bucket.framework_key == framework_key
            })
            .map(|bucket| bucket.diagnostics.clone())
            .unwrap_or_default()
    }

    pub fn all_diagnostics(&self) -> Vec<ParsedBuildDiagnostic> {
        let mut all = Vec::new();
        for bucket in &self.buckets {
            all.extend(bucket.diagnostics.iter().cloned());
        }
        all
    }

    pub fn clear(&mut self) {
        self.buckets.clear();
    }
}

fn strip_msbuild_prefixes(mut line: &str) -> &str {
    loop {
        let trimmed = line.trim_start();
        let rest = if let Some(rest) = trimmed.strip_prefix("[Build]") {
            Some(rest)
        } else if let Some(rest) = trimmed.strip_prefix("[Check]") {
            Some(rest)
        } else {
            strip_node_prefix(trimmed)
        };
        match rest {
            Some(rest) if rest.len() < trimmed.len() => line = rest,
            _ => return trimmed,
        }
    }
}

fn strip_node_prefix(line: &str) -> Option<&str> {
    let bytes = line.as_bytes();
    let mut index = 0;
    while index < bytes.len() && bytes[index].is_ascii_digit() {
        index += 1;
    }
    if index == 0 {
        return None;
    }
    if bytes.get(index) == Some(&b'>') {
        return line.get(index + 1..);
    }
    if bytes.get(index) == Some(&b':') {
        let mut end = index + 1;
        let digits_start = end;
        while end < bytes.len() && bytes[end].is_ascii_digit() {
            end += 1;
        }
        if end > digits_start && bytes.get(end) == Some(&b'>') {
            return line.get(end + 1..);
        }
    }
    None
}

fn strip_target_suffix(line: &str) -> (&str, TargetSuffix) {
    let empty = || TargetSuffix {
        project: None,
        framework: None,
    };
    if !line.ends_with(']') {
        return (line, empty());
    }
    let Some(open) = line.rfind('[') else {
        return (line, empty());
    };
    if open == 0 {
        return (line, empty());
    }
    let preceded_by_space = line
        .as_bytes()
        .get(open - 1)
        .is_some_and(|byte| byte.is_ascii_whitespace());
    if !preceded_by_space {
        return (line, empty());
    }
    let Some(candidate) = line.get(open + 1..line.len() - 1) else {
        return (line, empty());
    };
    let candidate = candidate.trim();
    if candidate.is_empty() {
        return (line, empty());
    }

    let suffix = if let Some((project_part, framework_part)) =
        candidate.split_once("::TargetFramework=")
    {
        let project = project_part.trim();
        let framework = framework_part
            .split("::")
            .next()
            .unwrap_or("")
            .trim();
        TargetSuffix {
            project: (!project.is_empty()).then(|| project.to_string()),
            framework: (!framework.is_empty()).then(|| framework.to_string()),
        }
    } else if looks_like_project_suffix(candidate) {
        TargetSuffix {
            project: Some(candidate.to_string()),
            framework: None,
        }
    } else {
        return (line, empty());
    };

    let remaining = line.get(..open).unwrap_or(line).trim_end();
    (remaining, suffix)
}

fn looks_like_project_suffix(candidate: &str) -> bool {
    if candidate.contains('/') || candidate.contains('\\') {
        return true;
    }
    let lower = candidate.to_ascii_lowercase();
    lower.ends_with(".csproj") || lower.ends_with(".fsproj") || lower.ends_with(".vbproj")
}

fn find_severity_marker(line: &str) -> Option<(usize, &'static str, usize)> {
    let bytes = line.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] != b':' {
            index += 1;
            continue;
        }
        let mut cursor = index + 1;
        while cursor < bytes.len()
            && (bytes[cursor] == b' ' || bytes[cursor] == b'\t')
        {
            cursor += 1;
        }
        let word_start = cursor;
        while cursor < bytes.len() && bytes[cursor].is_ascii_alphabetic() {
            cursor += 1;
        }
        if cursor == word_start {
            index += 1;
            continue;
        }
        let severity = match line.get(word_start..cursor) {
            Some(word) if word.eq_ignore_ascii_case("error") => "error",
            Some(word) if word.eq_ignore_ascii_case("warning") => "warning",
            Some(word)
                if word.eq_ignore_ascii_case("message") || word.eq_ignore_ascii_case("info") =>
            {
                "info"
            }
            _ => {
                index += 1;
                continue;
            }
        };
        if cursor >= bytes.len() || !bytes[cursor].is_ascii_whitespace() {
            index += 1;
            continue;
        }
        return Some((index, severity, cursor + 1));
    }
    None
}

fn is_code_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.')
}

fn parse_origin(origin: &str) -> (&str, u32, u32, u32, u32) {
    if let Some(without_close) = origin.strip_suffix(')') {
        if let Some(open) = without_close.rfind('(') {
            if let Some((line, column, end_line, end_column)) =
                parse_coordinates(&without_close[open + 1..])
            {
                let path_part = without_close.get(..open).unwrap_or("").trim_end();
                if !path_part.is_empty() {
                    return (path_part, line, column, end_line, end_column);
                }
            }
        }
    }
    (origin, 0, 0, 0, 0)
}

fn parse_coordinates(inside: &str) -> Option<(u32, u32, u32, u32)> {
    let mut values = [0u32; 4];
    let mut count = 0usize;
    for part in inside.split(',') {
        if count >= values.len() {
            return None;
        }
        let trimmed = part.trim();
        if trimmed.is_empty() || !trimmed.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        values[count] = trimmed.parse::<u32>().ok()?;
        count += 1;
    }
    match count {
        1 => Some((values[0], 1, values[0], 1)),
        2 => Some((values[0], values[1], values[0], values[1])),
        3 => Some((values[0], values[1], values[2], values[1])),
        4 => Some((values[0], values[1], values[2], values[3])),
        _ => None,
    }
}

fn resolve_project_path(raw: &str, workspace_root: &Path) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if is_windows_absolute(trimmed) {
        return Some(trimmed.to_string());
    }
    let converted = normalize_relative_separators(trimmed);
    let path = Path::new(&converted);
    let resolved = if path.is_absolute() {
        normalize_path(path)
    } else {
        normalize_path(&workspace_root.join(path))
    };
    Some(resolved.to_string_lossy().into_owned())
}

fn resolve_file_path(origin: &str, project_path: Option<&str>, workspace_root: &Path) -> String {
    let trimmed = origin.trim();
    if is_windows_absolute(trimmed) {
        return trimmed.to_string();
    }
    let converted = normalize_relative_separators(trimmed);
    let path = Path::new(&converted);
    if path.is_absolute() {
        return normalize_path(path).to_string_lossy().into_owned();
    }
    let base = project_path
        .and_then(|project| Path::new(project).parent())
        .filter(|parent| !parent.as_os_str().is_empty())
        .map(Path::to_path_buf)
        .unwrap_or_else(|| workspace_root.to_path_buf());
    normalize_path(&base.join(path))
        .to_string_lossy()
        .into_owned()
}

fn normalize_relative_separators(value: &str) -> String {
    if !cfg!(windows) && value.contains('\\') {
        value.replace('\\', "/")
    } else {
        value.to_string()
    }
}

fn is_windows_absolute(value: &str) -> bool {
    let bytes = value.as_bytes();
    let drive_absolute = bytes.len() >= 3
        && bytes[0].is_ascii_alphabetic()
        && bytes[1] == b':'
        && (bytes[2] == b'\\' || bytes[2] == b'/');
    drive_absolute || value.starts_with("\\\\")
}

fn normalize_path(path: &Path) -> PathBuf {
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                let can_pop = matches!(
                    normalized.components().next_back(),
                    Some(Component::Normal(_))
                );
                if can_pop {
                    normalized.pop();
                } else if !normalized.has_root() {
                    normalized.push("..");
                }
            }
            other => normalized.push(other.as_os_str()),
        }
    }
    if normalized.as_os_str().is_empty() {
        path.to_path_buf()
    } else {
        normalized
    }
}

fn base_name(path: &str) -> &str {
    path.rsplit(|character| character == '/' || character == '\\')
        .next()
        .unwrap_or(path)
}

fn project_stem(path: &str) -> String {
    let name = base_name(path).trim();
    match name.rsplit_once('.') {
        Some((stem, _)) if !stem.is_empty() => stem.to_string(),
        _ => name.to_string(),
    }
}

fn is_file_like_origin(origin: &str) -> bool {
    if origin.contains('/') || origin.contains('\\') {
        return true;
    }
    let name = base_name(origin);
    match name.rsplit_once('.') {
        Some((stem, extension)) => {
            !stem.is_empty()
                && !extension.is_empty()
                && extension.bytes().all(|byte| byte.is_ascii_alphanumeric())
        }
        None => false,
    }
}

fn format_target_display(project_name: &str, framework: Option<&str>) -> String {
    let project_name = project_name.trim();
    let framework = framework
        .map(str::trim)
        .filter(|value| !value.is_empty());
    match (project_name.is_empty(), framework) {
        (false, Some(framework)) => format!("{project_name} · {framework}"),
        (false, None) => project_name.to_string(),
        (true, Some(framework)) => framework.to_string(),
        (true, None) => String::new(),
    }
}

#[allow(clippy::too_many_arguments)]
fn build_diagnostic_id(
    project_path: Option<&str>,
    project_name: &str,
    framework: Option<&str>,
    file_path: &str,
    line: u32,
    column: u32,
    severity: &str,
    code: &str,
    message: &str,
) -> String {
    let target = project_path
        .filter(|path| !path.is_empty())
        .unwrap_or(project_name);
    let framework = framework.unwrap_or("");
    format!(
        "build-{target}-{framework}-{file_path}-{line}-{column}-{severity}-{code}-{message}"
    )
}

fn normalize_target_key(key: &str) -> String {
    let trimmed = key.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let converted = normalize_relative_separators(trimmed);
    if converted.contains('/') {
        normalize_path(Path::new(&converted))
            .to_string_lossy()
            .into_owned()
    } else {
        converted
    }
}

fn normalize_framework(framework: Option<&str>) -> (Option<String>, Option<String>) {
    match framework
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        Some(value) => (
            Some(value.to_string()),
            Some(value.to_ascii_lowercase()),
        ),
        None => (None, None),
    }
}
