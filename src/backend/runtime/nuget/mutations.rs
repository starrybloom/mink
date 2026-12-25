//! Safe NuGet project mutations (#103 install, #105 update, #106 remove).

use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, LazyLock};
use std::thread;
use std::time::{Duration, Instant};

use roxmltree::{Document, Node};

use super::references::{self, NugetVersionProvenance};
use super::sources::{self, NugetSourceStatus};
use super::{
    MAX_XML_BYTES, canonicalize_best, contains_forbidden_xml_decl, decode_xml_text, path_to_string,
    read_bounded,
};
use crate::capability::{INSTALL, dotnet};
use crate::events::{
    NugetMutationEvent, NugetMutationKind, NugetMutationState, NugetMutationStep,
};

const MAX_RESTORE_CAPTURE_BYTES: usize = 64 * 1024;
const RESTORE_TIMEOUT: Duration = Duration::from_secs(180);

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetUpdatePreview {
    pub package_id: String,
    pub project_path: String,
    pub project_name: String,
    pub current_version: String,
    pub target_version: String,
    pub source_key: String,
    pub declaration_file_path: String,
    pub declaration_file_name: String,
    pub declaration_line: Option<u32>,
    pub is_shared_central: bool,
    pub affected_project_names: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetInstallRequest {
    pub project_path: String,
    pub package_id: String,
    pub version: String,
    pub source_key: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetUpdateRequest {
    pub project_path: String,
    pub package_id: String,
    pub current_version: String,
    pub target_version: String,
    pub source_key: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetBatchUpdateRequest {
    pub items: Vec<NugetUpdateRequest>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetRemoveRequest {
    pub project_path: String,
    pub package_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RestoreOutcome {
    Succeeded,
    Failed {
        summary: String,
        detail: Option<String>,
    },
    Cancelled,
}

pub type RestoreRunner = Arc<dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome + Send + Sync>;

pub fn production_restore_runner() -> RestoreRunner {
    Arc::new(|workspace: &Path, project: &Path, cancel: &AtomicBool| {
        run_restore_process(workspace, project, cancel)
    })
}

fn sanitize_text(text: &str) -> String {
    sources::sanitize_credentials_text(text)
}

fn truncate_chars(text: &str, max_chars: usize) -> String {
    if text.chars().count() <= max_chars {
        return text.to_string();
    }
    let truncated: String = text.chars().take(max_chars).collect();
    format!("{truncated}...")
}

fn sanitize_optional(text: Option<String>) -> Option<String> {
    text.map(|value| sanitize_text(&value))
}

// ---------------------------------------------------------------------------
// Restore verification
// ---------------------------------------------------------------------------

fn kill_process_group(pgid: i32) {
    #[cfg(unix)]
    if pgid > 0 {
        unsafe {
            libc::kill(-pgid, libc::SIGKILL);
        }
    }
    #[cfg(not(unix))]
    let _ = pgid;
}

fn drain_reader<R: Read + Send + 'static>(mut reader: R) -> thread::JoinHandle<String> {
    thread::spawn(move || {
        let mut captured = Vec::new();
        let mut buffer = [0u8; 4096];
        loop {
            match reader.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(count) => {
                    if captured.len() < MAX_RESTORE_CAPTURE_BYTES {
                        let remaining = MAX_RESTORE_CAPTURE_BYTES - captured.len();
                        captured.extend_from_slice(&buffer[..count.min(remaining)]);
                    }
                }
            }
        }
        String::from_utf8_lossy(&captured).into_owned()
    })
}

fn exit_description(status: std::process::ExitStatus) -> String {
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(code) = status.code() {
            return format!("exit code {code}");
        }
        if let Some(signal) = status.signal() {
            return format!("signal {signal}");
        }
    }
    format!("status {status}")
}

pub fn run_restore_process(
    workspace: &Path,
    project_path: &Path,
    cancel: &AtomicBool,
) -> RestoreOutcome {
    if cancel.load(Ordering::SeqCst) {
        return RestoreOutcome::Cancelled;
    }
    let mut command = dotnet(workspace);
    command
        .arg("restore")
        .arg(project_path)
        .arg("-nr:false")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
        unsafe {
            command.pre_exec(|| {
                let mut signals = std::mem::zeroed();
                libc::sigemptyset(&mut signals);
                libc::sigaddset(&mut signals, libc::SIGCHLD);
                if libc::sigprocmask(libc::SIG_UNBLOCK, &signals, std::ptr::null_mut()) != 0 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
    }
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(error) => {
            let summary = if error.kind() == std::io::ErrorKind::NotFound {
                format!("dotnet was not found on PATH. {INSTALL}")
            } else {
                sanitize_text(&format!("Restore could not be started ({error})."))
            };
            return RestoreOutcome::Failed {
                summary,
                detail: None,
            };
        }
    };
    let pgid = child.id() as i32;
    let stdout_handle = child.stdout.take().map(drain_reader);
    let stderr_handle = child.stderr.take().map(drain_reader);
    let start = Instant::now();
    let wait_result = loop {
        if cancel.load(Ordering::SeqCst) {
            kill_process_group(pgid);
            let _ = child.kill();
            let _ = child.wait();
            if let Some(handle) = stdout_handle {
                let _ = handle.join();
            }
            if let Some(handle) = stderr_handle {
                let _ = handle.join();
            }
            return RestoreOutcome::Cancelled;
        }
        match child.try_wait() {
            Ok(Some(status)) => break Ok(status),
            Ok(None) => {
                if start.elapsed() >= RESTORE_TIMEOUT {
                    kill_process_group(pgid);
                    let _ = child.kill();
                    let _ = child.wait();
                    break Err("Restore verification timed out.".to_string());
                }
                thread::sleep(Duration::from_millis(20));
            }
            Err(error) => {
                kill_process_group(pgid);
                let _ = child.kill();
                let _ = child.wait();
                break Err(format!("Restore could not be waited on ({error})."));
            }
        }
    };
    let stdout = stdout_handle
        .and_then(|handle| handle.join().ok())
        .unwrap_or_default();
    let stderr = stderr_handle
        .and_then(|handle| handle.join().ok())
        .unwrap_or_default();
    match wait_result {
        Ok(status) if status.success() => {
            if cancel.load(Ordering::SeqCst) {
                RestoreOutcome::Cancelled
            } else {
                RestoreOutcome::Succeeded
            }
        }
        Ok(status) => {
            let (summary, detail) =
                format_restore_failure_output(&exit_description(status), &stdout, &stderr);
            RestoreOutcome::Failed { summary, detail }
        }
        Err(summary) => {
            let (_, detail) = format_restore_failure_output("error", &stdout, &stderr);
            RestoreOutcome::Failed {
                summary: sanitize_text(&summary),
                detail,
            }
        }
    }
}

fn strip_trailing_msbuild_project_tag(line: &str) -> &str {
    let trimmed = line.trim_end();
    if let Some(open) = trimmed.rfind(" [")
        && trimmed.ends_with(']')
    {
        let inside = &trimmed[open + 2..trimmed.len() - 1];
        if inside.ends_with(".csproj")
            || inside.ends_with(".fsproj")
            || inside.ends_with(".vbproj")
            || inside.ends_with(".sln")
            || inside.ends_with(".slnx")
        {
            return trimmed[..open].trim_end();
        }
    }
    trimmed
}

fn extract_error_code(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    for i in 0..bytes.len().saturating_sub(4) {
        if (bytes[i..].starts_with(b"NU") || bytes[i..].starts_with(b"MSB"))
            && (i == 0 || !bytes[i - 1].is_ascii_alphanumeric())
        {
            let prefix_len = if bytes[i..].starts_with(b"MSB") { 3 } else { 2 };
            let rest = &text[i + prefix_len..];
            let digits: String = rest
                .chars()
                .take_while(|ch| ch.is_ascii_digit())
                .collect();
            if digits.len() == 4 {
                return Some(format!("{}{}", &text[i..i + prefix_len], digits));
            }
        }
    }
    None
}

/// Extracts concise, deduplicated MSBuild/NuGet error lines from `dotnet restore`
/// output so real failures (such as `NU1301` 403/401 auth errors at the end of
/// stdout) are never buried or truncated behind early `Restored ...` lines.
pub fn format_restore_failure_output(
    exit_desc: &str,
    stdout: &str,
    stderr: &str,
) -> (String, Option<String>) {
    let combined = match (stderr.trim(), stdout.trim()) {
        ("", "") => String::new(),
        ("", out) => out.to_string(),
        (err, "") => err.to_string(),
        (err, out) => format!("{err}\n{out}"),
    };
    let lower = combined.to_ascii_lowercase();
    let mut extracted: Vec<String> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut first_code: Option<String> = None;

    for raw_line in combined.lines() {
        let cleaned = strip_trailing_msbuild_project_tag(raw_line);
        if cleaned.trim().is_empty() {
            continue;
        }
        if let Some(pos) = cleaned.find(": error ") {
            let err_part = cleaned[pos + 2..].trim();
            if first_code.is_none() {
                first_code = extract_error_code(err_part);
            }
            let sanitized = sanitize_text(err_part);
            if seen.insert(sanitized.clone()) {
                extracted.push(sanitized);
            }
        } else if cleaned.to_ascii_lowercase().contains("could not be authenticated") {
            let trimmed = cleaned
                .find(": warning")
                .map(|pos| cleaned[pos + 2..].trim())
                .unwrap_or_else(|| cleaned.trim());
            let sanitized = sanitize_text(trimmed);
            if seen.insert(sanitized.clone()) {
                extracted.push(sanitized);
            }
        }
    }

    let is_auth_failure = lower.contains("401 (unauthorized)")
        || lower.contains("403 (forbidden)")
        || lower.contains("401 unauthorized")
        || lower.contains("403 forbidden")
        || lower.contains("could not be authenticated");

    let summary = if first_code.as_deref() == Some("NU1301") && is_auth_failure {
        "Restore failed: package source authentication rejected (NU1301).".to_string()
    } else if first_code.as_deref() == Some("NU1301") {
        "Restore failed: package source unreachable (NU1301).".to_string()
    } else if let Some(code) = &first_code {
        format!("Restore failed ({code}, {exit_desc}).")
    } else {
        format!("dotnet restore failed ({exit_desc}).")
    };

    let detail = if !extracted.is_empty() {
        Some(truncate_chars(&extracted.join("\n"), 1600))
    } else if !combined.is_empty() {
        let sanitized = sanitize_text(&combined);
        let chars: Vec<char> = sanitized.chars().collect();
        if chars.len() > 1400 {
            let tail: String = chars[chars.len() - 1400..].iter().collect();
            Some(format!("...{tail}"))
        } else {
            Some(sanitized)
        }
    } else {
        None
    };

    (sanitize_text(&summary), detail)
}

// ---------------------------------------------------------------------------
// XML encoding and atomic writes
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum XmlEncoding {
    Utf8,
    Utf8Bom,
    Utf16Le,
    Utf16Be,
}

fn detect_encoding(bytes: &[u8]) -> XmlEncoding {
    if bytes.starts_with(&[0xFF, 0xFE]) {
        XmlEncoding::Utf16Le
    } else if bytes.starts_with(&[0xFE, 0xFF]) {
        XmlEncoding::Utf16Be
    } else if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        XmlEncoding::Utf8Bom
    } else {
        XmlEncoding::Utf8
    }
}

fn encode_xml(text: &str, encoding: XmlEncoding) -> Vec<u8> {
    match encoding {
        XmlEncoding::Utf8 => text.as_bytes().to_vec(),
        XmlEncoding::Utf8Bom => {
            let mut bytes = Vec::with_capacity(text.len() + 3);
            bytes.extend_from_slice(&[0xEF, 0xBB, 0xBF]);
            bytes.extend_from_slice(text.as_bytes());
            bytes
        }
        XmlEncoding::Utf16Le => {
            let mut bytes = Vec::with_capacity(2 + text.len() * 2);
            bytes.extend_from_slice(&[0xFF, 0xFE]);
            for unit in text.encode_utf16() {
                bytes.extend_from_slice(&unit.to_le_bytes());
            }
            bytes
        }
        XmlEncoding::Utf16Be => {
            let mut bytes = Vec::with_capacity(2 + text.len() * 2);
            bytes.extend_from_slice(&[0xFE, 0xFF]);
            for unit in text.encode_utf16() {
                bytes.extend_from_slice(&unit.to_be_bytes());
            }
            bytes
        }
    }
}

fn read_xml_file(path: &Path) -> Result<(String, XmlEncoding), String> {
    let bytes = read_bounded(path, MAX_XML_BYTES)
        .map_err(|_| "The file could not be read safely.".to_string())?;
    let encoding = detect_encoding(&bytes);
    let text = decode_xml_text(&bytes)
        .map_err(|_| "The XML file could not be decoded.".to_string())?;
    Ok((text, encoding))
}

static TMP_COUNTER: LazyLock<AtomicU64> = LazyLock::new(|| AtomicU64::new(0));

fn atomic_write(path: &Path, contents: &[u8]) -> Result<(), String> {
    let parent = path
        .parent()
        .ok_or_else(|| "Destination directory was not found.".to_string())?;
    let file_name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| "file".to_string());
    let counter = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = parent.join(format!(
        ".{file_name}.mink-{}-{counter}.tmp",
        std::process::id()
    ));
    let write_result = (|| -> std::io::Result<()> {
        let mut handle = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&tmp)?;
        handle.write_all(contents)?;
        handle.flush()?;
        Ok(())
    })();
    if write_result.is_err() {
        let _ = fs::remove_file(&tmp);
        return Err("The project file could not be written.".to_string());
    }
    if let Ok(metadata) = fs::metadata(path) {
        let _ = fs::set_permissions(&tmp, metadata.permissions());
    }
    if fs::rename(&tmp, path).is_err() {
        let _ = fs::remove_file(&tmp);
        return Err("The project file could not be replaced atomically.".to_string());
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// XML editing helpers
// ---------------------------------------------------------------------------

struct TextEdit {
    start: usize,
    end: usize,
    replacement: String,
}

fn apply_edits(text: &str, mut edits: Vec<TextEdit>) -> Result<String, String> {
    edits.sort_by(|left, right| {
        right
            .start
            .cmp(&left.start)
            .then_with(|| right.end.cmp(&left.end))
    });
    let mut output = text.to_string();
    for edit in edits {
        if edit.start > edit.end
            || edit.end > output.len()
            || !output.is_char_boundary(edit.start)
            || !output.is_char_boundary(edit.end)
        {
            return Err("The project XML could not be updated safely.".to_string());
        }
        output.replace_range(edit.start..edit.end, &edit.replacement);
    }
    Ok(output)
}

fn parse_project_xml(text: &str) -> Result<Document<'_>, String> {
    if contains_forbidden_xml_decl(text) {
        return Err("Project XML could not be parsed safely: DTD and entity declarations are not supported.".to_string());
    }
    let doc = Document::parse(text)
        .map_err(|_| "Project XML could not be parsed.".to_string())?;
    if !doc
        .root_element()
        .tag_name()
        .name()
        .eq_ignore_ascii_case("Project")
    {
        return Err("Project XML root element is invalid.".to_string());
    }
    Ok(doc)
}

fn escape_attr(value: &str) -> String {
    let mut output = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '&' => output.push_str("&amp;"),
            '<' => output.push_str("&lt;"),
            '>' => output.push_str("&gt;"),
            '"' => output.push_str("&quot;"),
            '\'' => output.push_str("&apos;"),
            _ => output.push(ch),
        }
    }
    output
}

fn escape_text(value: &str) -> String {
    let mut output = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '&' => output.push_str("&amp;"),
            '<' => output.push_str("&lt;"),
            '>' => output.push_str("&gt;"),
            _ => output.push(ch),
        }
    }
    output
}

fn detect_eol(text: &str) -> &'static str {
    let bytes = text.as_bytes();
    for (index, byte) in bytes.iter().enumerate() {
        if *byte == b'\n' {
            return if index > 0 && bytes[index - 1] == b'\r' {
                "\r\n"
            } else {
                "\n"
            };
        }
    }
    "\n"
}

fn indent_unit(indent: &str) -> &'static str {
    if indent.contains('\t') { "\t" } else { "  " }
}

fn line_start_index(text: &str, pos: usize) -> usize {
    let clamped = pos.min(text.len());
    text[..clamped]
        .rfind('\n')
        .map(|index| index + 1)
        .unwrap_or(0)
}

fn indentation_of_line(text: &str, pos: usize) -> String {
    let start = line_start_index(text, pos);
    text[start..]
        .chars()
        .take_while(|ch| *ch == ' ' || *ch == '\t')
        .collect()
}

fn insert_attribute_into_start_tag(
    text: &str,
    node: Node<'_, '_>,
    name: &str,
    value: &str,
    edits: &mut Vec<TextEdit>,
) {
    let range = node.range();
    let bytes = text.as_bytes();
    let mut index = range.start;
    let mut quote: Option<u8> = None;
    let mut close_index = range.end.saturating_sub(1);
    while index < range.end {
        let byte = bytes[index];
        if let Some(active) = quote {
            if byte == active {
                quote = None;
            }
        } else {
            match byte {
                b'\'' | b'"' => quote = Some(byte),
                b'>' => {
                    close_index = index;
                    break;
                }
                _ => {}
            }
        }
        index += 1;
    }
    let escaped = escape_attr(value);
    let mut before = close_index;
    while before > range.start && bytes[before - 1].is_ascii_whitespace() {
        before -= 1;
    }
    if before > range.start && bytes[before - 1] == b'/' {
        let slash = before - 1;
        let preceded_by_whitespace = slash > range.start && bytes[slash - 1].is_ascii_whitespace();
        let replacement = if preceded_by_whitespace {
            format!("{name}=\"{escaped}\" ")
        } else {
            format!(" {name}=\"{escaped}\" ")
        };
        edits.push(TextEdit {
            start: slash,
            end: slash,
            replacement,
        });
    } else {
        let preceded_by_whitespace =
            close_index > range.start && bytes[close_index - 1].is_ascii_whitespace();
        let replacement = if preceded_by_whitespace {
            format!("{name}=\"{escaped}\"")
        } else {
            format!(" {name}=\"{escaped}\"")
        };
        edits.push(TextEdit {
            start: close_index,
            end: close_index,
            replacement,
        });
    }
}

fn set_element_version(
    text: &str,
    node: Node<'_, '_>,
    attr_names: &[&str],
    child_names: &[&str],
    version: &str,
    edits: &mut Vec<TextEdit>,
) {
    for name in attr_names {
        if let Some(attribute) = node
            .attributes()
            .find(|attribute| attribute.name().eq_ignore_ascii_case(name))
        {
            let range = attribute.range_value();
            edits.push(TextEdit {
                start: range.start,
                end: range.end,
                replacement: escape_attr(version),
            });
            return;
        }
    }
    for child in node.children().filter(|child| child.is_element()) {
        let tag = child.tag_name().name();
        if !child_names
            .iter()
            .any(|name| tag.eq_ignore_ascii_case(name))
        {
            continue;
        }
        if let Some(text_node) = child.children().find(|node| node.is_text()) {
            let range = text_node.range();
            edits.push(TextEdit {
                start: range.start,
                end: range.end,
                replacement: escape_text(version),
            });
        } else {
            let range = child.range();
            edits.push(TextEdit {
                start: range.start,
                end: range.end,
                replacement: format!("<{tag}>{}</{tag}>", escape_text(version)),
            });
        }
        return;
    }
    insert_attribute_into_start_tag(text, node, attr_names[0], version, edits);
}

fn has_attr_or_child(node: Node<'_, '_>, names: &[&str]) -> bool {
    for name in names {
        if node
            .attributes()
            .any(|attribute| attribute.name().eq_ignore_ascii_case(name))
        {
            return true;
        }
    }
    node.children().filter(|child| child.is_element()).any(|child| {
        let tag = child.tag_name().name();
        names.iter().any(|name| tag.eq_ignore_ascii_case(name))
    })
}

fn find_item_group<'a, 'input>(
    root: Node<'a, 'input>,
    item_tag: &str,
) -> Option<Node<'a, 'input>> {
    for group in root.children().filter(|node| node.is_element()) {
        if !group.tag_name().name().eq_ignore_ascii_case("ItemGroup") {
            continue;
        }
        let has_item = group
            .children()
            .filter(|node| node.is_element())
            .any(|item| item.tag_name().name().eq_ignore_ascii_case(item_tag));
        if has_item {
            return Some(group);
        }
    }
    None
}

fn find_package_reference<'a, 'input>(
    root: Node<'a, 'input>,
    package_id: &str,
    include_only: bool,
) -> Option<Node<'a, 'input>> {
    let trimmed_id = package_id.trim();
    for group in root.children().filter(|node| node.is_element()) {
        if !group.tag_name().name().eq_ignore_ascii_case("ItemGroup") {
            continue;
        }
        for item in group.children().filter(|node| node.is_element()) {
            if !item
                .tag_name()
                .name()
                .eq_ignore_ascii_case("PackageReference")
            {
                continue;
            }
            let include = item
                .attributes()
                .find(|attribute| attribute.name().eq_ignore_ascii_case("Include"))
                .map(|attribute| attribute.value());
            let update = if include_only {
                None
            } else {
                item.attributes()
                    .find(|attribute| attribute.name().eq_ignore_ascii_case("Update"))
                    .map(|attribute| attribute.value())
            };
            let matches = include
                .into_iter()
                .chain(update)
                .any(|id| id.trim().eq_ignore_ascii_case(trimmed_id));
            if matches {
                return Some(item);
            }
        }
    }
    None
}

fn find_package_reference_by_line<'a, 'input>(
    root: Node<'a, 'input>,
    package_id: &str,
    declared_line: Option<u32>,
) -> Option<Node<'a, 'input>> {
    let trimmed_id = package_id.trim();
    let mut matches: Vec<Node<'a, 'input>> = Vec::new();
    for group in root.children().filter(|node| node.is_element()) {
        if !group.tag_name().name().eq_ignore_ascii_case("ItemGroup") {
            continue;
        }
        for item in group.children().filter(|node| node.is_element()) {
            if !item
                .tag_name()
                .name()
                .eq_ignore_ascii_case("PackageReference")
            {
                continue;
            }
            let matches_id = item
                .attributes()
                .filter(|attribute| {
                    attribute.name().eq_ignore_ascii_case("Include")
                        || attribute.name().eq_ignore_ascii_case("Update")
                })
                .any(|attribute| attribute.value().trim().eq_ignore_ascii_case(trimmed_id));
            if matches_id {
                matches.push(item);
            }
        }
    }
    if let Some(line) = declared_line
        && let Some(node) = matches
            .iter()
            .copied()
            .find(|node| super::node_line(*node) == Some(line))
    {
        return Some(node);
    }
    matches.first().copied()
}

fn find_central_package_version_by_line<'a, 'input>(
    root: Node<'a, 'input>,
    package_id: &str,
    declared_line: Option<u32>,
) -> Option<Node<'a, 'input>> {
    let trimmed_id = package_id.trim();
    let mut matches: Vec<Node<'a, 'input>> = Vec::new();
    for group in root.children().filter(|node| node.is_element()) {
        if !group.tag_name().name().eq_ignore_ascii_case("ItemGroup") {
            continue;
        }
        for item in group.children().filter(|node| node.is_element()) {
            if !item
                .tag_name()
                .name()
                .eq_ignore_ascii_case("PackageVersion")
            {
                continue;
            }
            let matches_id = item
                .attributes()
                .filter(|attribute| {
                    attribute.name().eq_ignore_ascii_case("Include")
                        || attribute.name().eq_ignore_ascii_case("Update")
                })
                .any(|attribute| attribute.value().trim().eq_ignore_ascii_case(trimmed_id));
            if matches_id {
                matches.push(item);
            }
        }
    }
    if let Some(line) = declared_line
        && let Some(node) = matches
            .iter()
            .copied()
            .find(|node| super::node_line(*node) == Some(line))
    {
        return Some(node);
    }
    matches.first().copied()
}

fn insert_child_in_group(
    text: &str,
    group: Node<'_, '_>,
    new_element: &str,
    eol: &str,
    edits: &mut Vec<TextEdit>,
) -> Result<(), String> {
    let range = group.range();
    let slice = &text[range.start..range.end];
    let Some(close_rel) = slice.rfind("</") else {
        let slash_rel = slice
            .rfind('/')
            .ok_or_else(|| "ItemGroup closing tag was not found.".to_string())?;
        let open_tag = format!(
            "{}>",
            text[range.start..range.start + slash_rel].trim_end()
        );
        let tag_name = group.tag_name().name();
        let base_indent = indentation_of_line(text, range.start);
        let unit = indent_unit(&base_indent);
        let child_indent = format!("{base_indent}{unit}");
        edits.push(TextEdit {
            start: range.start,
            end: range.end,
            replacement: format!(
                "{open_tag}{eol}{child_indent}{new_element}{eol}{base_indent}</{tag_name}>"
            ),
        });
        return Ok(());
    };
    let close_index = range.start + close_rel;
    let line_start = line_start_index(text, close_index);
    let closing_prefix = &text[line_start..close_index];
    let group_indent = indentation_of_line(text, range.start);
    let existing_child_indent = group
        .children()
        .filter(|node| node.is_element())
        .last()
        .and_then(|child| {
            let child_start = child.range().start;
            let child_line_start = line_start_index(text, child_start);
            let prefix = &text[child_line_start..child_start];
            if prefix.trim().is_empty() && !prefix.is_empty() {
                Some(prefix.to_string())
            } else {
                None
            }
        });
    let closing_indent = if closing_prefix.trim().is_empty() {
        closing_prefix.to_string()
    } else {
        group_indent
    };
    let unit = indent_unit(&closing_indent);
    let child_indent =
        existing_child_indent.unwrap_or_else(|| format!("{closing_indent}{unit}"));
    if closing_prefix.trim().is_empty() {
        edits.push(TextEdit {
            start: line_start,
            end: line_start,
            replacement: format!("{child_indent}{new_element}{eol}"),
        });
    } else {
        edits.push(TextEdit {
            start: close_index,
            end: close_index,
            replacement: format!("{eol}{child_indent}{new_element}{eol}{closing_indent}"),
        });
    }
    Ok(())
}

fn insert_new_item_group(
    text: &str,
    doc: &Document<'_>,
    eol: &str,
    child_element: &str,
    edits: &mut Vec<TextEdit>,
) -> Result<(), String> {
    let root = doc.root_element();
    let range = root.range();
    let slice = &text[range.start..range.end];
    let close_rel = slice
        .rfind("</")
        .ok_or_else(|| "Project closing tag was not found.".to_string())?;
    let close_index = range.start + close_rel;
    let line_start = line_start_index(text, close_index);
    let closing_prefix = &text[line_start..close_index];
    if closing_prefix.trim().is_empty() {
        let closing_indent = closing_prefix.to_string();
        let unit = indent_unit(&closing_indent);
        let group_indent = format!("{closing_indent}{unit}");
        let item_indent = format!("{group_indent}{unit}");
        let replacement = format!(
            "{group_indent}<ItemGroup>{eol}{item_indent}{child_element}{eol}{group_indent}</ItemGroup>{eol}"
        );
        edits.push(TextEdit {
            start: line_start,
            end: line_start,
            replacement,
        });
    } else {
        let leading = indentation_of_line(text, close_index);
        let unit = indent_unit(&leading);
        let group_indent = format!("{leading}{unit}");
        let item_indent = format!("{group_indent}{unit}");
        let replacement = format!(
            "{eol}{group_indent}<ItemGroup>{eol}{item_indent}{child_element}{eol}{group_indent}</ItemGroup>{eol}{leading}"
        );
        edits.push(TextEdit {
            start: close_index,
            end: close_index,
            replacement,
        });
    }
    Ok(())
}

fn expand_removal_line(text: &str, start: usize, end: usize) -> (usize, usize) {
    let line_start = line_start_index(text, start);
    let line_end = text[end..]
        .find('\n')
        .map(|index| end + index + 1)
        .unwrap_or(text.len());
    let before_ok = text[line_start..start].trim().is_empty();
    let after_ok = text[end..line_end]
        .trim_matches(|ch| ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n')
        .is_empty();
    if before_ok && after_ok {
        (line_start, line_end)
    } else {
        (start, end)
    }
}

fn edit_install_project(
    text: &str,
    package_id: &str,
    version: &str,
    centrally_managed: bool,
) -> Result<String, String> {
    let doc = parse_project_xml(text)?;
    let root = doc.root_element();
    let eol = detect_eol(text);
    let mut edits = Vec::new();
    if let Some(node) = find_package_reference(root, package_id, false) {
        if !centrally_managed {
            if has_attr_or_child(node, &["Version"]) {
                set_element_version(text, node, &["Version"], &["Version"], version, &mut edits);
            } else if has_attr_or_child(node, &["VersionOverride"]) {
                set_element_version(
                    text,
                    node,
                    &["VersionOverride"],
                    &["VersionOverride"],
                    version,
                    &mut edits,
                );
            } else {
                insert_attribute_into_start_tag(text, node, "Version", version, &mut edits);
            }
        }
    } else {
        let element = if centrally_managed {
            format!("<PackageReference Include=\"{}\" />", escape_attr(package_id))
        } else {
            format!(
                "<PackageReference Include=\"{}\" Version=\"{}\" />",
                escape_attr(package_id),
                escape_attr(version)
            )
        };
        if let Some(group) = find_item_group(root, "PackageReference") {
            insert_child_in_group(text, group, &element, eol, &mut edits)?;
        } else {
            insert_new_item_group(text, &doc, eol, &element, &mut edits)?;
        }
    }
    apply_edits(text, edits)
}

fn edit_central_package_version(
    text: &str,
    package_id: &str,
    version: &str,
    declared_line: Option<u32>,
) -> Result<String, String> {
    let doc = parse_project_xml(text)?;
    let root = doc.root_element();
    let eol = detect_eol(text);
    let mut edits = Vec::new();
    if let Some(node) = find_central_package_version_by_line(root, package_id, declared_line) {
        set_element_version(text, node, &["Version"], &["Version"], version, &mut edits);
    } else {
        let element = format!(
            "<PackageVersion Include=\"{}\" Version=\"{}\" />",
            escape_attr(package_id),
            escape_attr(version)
        );
        if let Some(group) = find_item_group(root, "PackageVersion") {
            insert_child_in_group(text, group, &element, eol, &mut edits)?;
        } else {
            insert_new_item_group(text, &doc, eol, &element, &mut edits)?;
        }
    }
    apply_edits(text, edits)
}

fn edit_update_declaration(
    text: &str,
    package_id: &str,
    version: &str,
    central_file: bool,
    declared_line: Option<u32>,
    version_override_only: bool,
) -> Result<String, String> {
    let doc = parse_project_xml(text)?;
    let root = doc.root_element();
    let mut edits = Vec::new();
    if central_file {
        let node = find_central_package_version_by_line(root, package_id, declared_line)
            .ok_or_else(|| "Central package version declaration was not found.".to_string())?;
        set_element_version(text, node, &["Version"], &["Version"], version, &mut edits);
    } else {
        let node = find_package_reference_by_line(root, package_id, declared_line)
            .ok_or_else(|| "Package reference declaration was not found.".to_string())?;
        if version_override_only || has_attr_or_child(node, &["VersionOverride"]) {
            if has_attr_or_child(node, &["VersionOverride"]) {
                set_element_version(
                    text,
                    node,
                    &["VersionOverride"],
                    &["VersionOverride"],
                    version,
                    &mut edits,
                );
            } else {
                insert_attribute_into_start_tag(
                    text,
                    node,
                    "VersionOverride",
                    version,
                    &mut edits,
                );
            }
        } else if has_attr_or_child(node, &["Version"]) {
            set_element_version(text, node, &["Version"], &["Version"], version, &mut edits);
        } else {
            insert_attribute_into_start_tag(text, node, "Version", version, &mut edits);
        }
    }
    apply_edits(text, edits)
}

fn remove_package_reference(
    text: &str,
    package_id: &str,
    declared_line: Option<u32>,
) -> Result<Option<String>, String> {
    let doc = parse_project_xml(text)?;
    let root = doc.root_element();
    let Some(node) = find_package_reference_by_line(root, package_id, declared_line) else {
        return Ok(None);
    };
    // Only Include declarations are direct removable PackageReference entries.
    let has_include = node.attributes().any(|attribute| {
        attribute.name().eq_ignore_ascii_case("Include")
            && attribute.value().trim().eq_ignore_ascii_case(package_id.trim())
    });
    if !has_include {
        return Ok(None);
    }
    let mut prune_group = false;
    if let Some(parent) = node.parent()
        && parent.is_element()
        && parent.tag_name().name().eq_ignore_ascii_case("ItemGroup")
        && parent.attributes().next().is_none()
    {
        let mut safe = true;
        for child in parent.children() {
            if child.id() == node.id() {
                continue;
            }
            if child.is_text() {
                if !child.text().unwrap_or("").trim().is_empty() {
                    safe = false;
                    break;
                }
            } else if child.is_element() || child.is_comment() || child.is_pi() {
                safe = false;
                break;
            }
        }
        prune_group = safe;
    }
    let target_range = if prune_group {
        node.parent().map(|parent| parent.range()).unwrap_or(node.range())
    } else {
        node.range()
    };
    let (start, end) = expand_removal_line(text, target_range.start, target_range.end);
    let new_text = apply_edits(
        text,
        vec![TextEdit {
            start,
            end,
            replacement: String::new(),
        }],
    )?;
    Ok(Some(new_text))
}

// ---------------------------------------------------------------------------
// Preview
// ---------------------------------------------------------------------------

pub fn preview_update(
    project_path: &Path,
    workspace_root: Option<&Path>,
    package_id: &str,
    target_version: &str,
    source_key: &str,
) -> Option<NugetUpdatePreview> {
    let report = references::inspect_references(project_path, workspace_root);
    if report.error.is_some() {
        return None;
    }
    let reference = report
        .direct_references
        .iter()
        .find(|reference| reference.package_id.eq_ignore_ascii_case(package_id.trim()))?;
    let current_version = reference
        .resolved_version
        .clone()
        .or_else(|| reference.declared_version.clone())?;
    let declaration_path = canonicalize_best(Path::new(&reference.declared_file_path));
    let project_canonical = canonicalize_best(project_path);
    let central_inherited = reference.is_centrally_managed && declaration_path != project_canonical;
    let mut affected_project_names = vec![report.project_name.clone()];
    if central_inherited {
        for name in &reference.shared_project_names {
            if !name.eq_ignore_ascii_case(&report.project_name)
                && !affected_project_names
                    .iter()
                    .any(|existing| existing.eq_ignore_ascii_case(name))
            {
                affected_project_names.push(name.clone());
            }
        }
    }
    Some(NugetUpdatePreview {
        package_id: reference.package_id.clone(),
        project_path: report.project_path.clone(),
        project_name: report.project_name.clone(),
        current_version: sanitize_text(&current_version),
        target_version: sanitize_text(target_version.trim()),
        source_key: sanitize_text(source_key.trim()),
        declaration_file_path: path_to_string(&declaration_path),
        declaration_file_name: reference.declared_file_name.clone(),
        declaration_line: reference.declared_line,
        is_shared_central: central_inherited && !reference.shared_project_names.is_empty(),
        affected_project_names,
    })
}

#[uniffi::export]
pub fn nuget_preview_update(
    project_path: String,
    workspace_root: Option<String>,
    package_id: String,
    target_version: String,
    source_key: String,
) -> Option<NugetUpdatePreview> {
    preview_update(
        Path::new(&project_path),
        workspace_root.as_deref().map(Path::new),
        &package_id,
        &target_version,
        &source_key,
    )
}

// ---------------------------------------------------------------------------
// Mutation execution
// ---------------------------------------------------------------------------

struct MutationBase {
    workspace_path: String,
    operation_id: u64,
    kind: NugetMutationKind,
    package_id: String,
    project_path: String,
    project_name: String,
    source_key: Option<String>,
    prior_version: Option<String>,
    target_version: Option<String>,
    declaration_file_name: Option<String>,
}

impl MutationBase {
    fn event(
        &self,
        state: NugetMutationState,
        step: NugetMutationStep,
        file_modified: bool,
        verified: bool,
        summary: String,
        detail: Option<String>,
    ) -> NugetMutationEvent {
        NugetMutationEvent {
            workspace_path: self.workspace_path.clone(),
            operation_id: self.operation_id,
            kind: self.kind.clone(),
            state,
            step,
            package_id: sanitize_text(&self.package_id),
            project_path: self.project_path.clone(),
            project_name: self.project_name.clone(),
            source_key: sanitize_optional(self.source_key.clone()),
            prior_version: sanitize_optional(self.prior_version.clone()),
            target_version: sanitize_optional(self.target_version.clone()),
            declaration_file_name: sanitize_optional(self.declaration_file_name.clone()),
            file_modified,
            verified,
            remained_transitive: false,
            remaining_transitive_required_by: None,
            remaining_transitive_chain: Vec::new(),
            summary: sanitize_text(&summary),
            detail: sanitize_optional(detail),
        }
    }

    fn emit_terminal(
        &self,
        emit: &mut dyn FnMut(NugetMutationEvent),
        event: NugetMutationEvent,
    ) -> NugetMutationEvent {
        emit(event.clone());
        event
    }

    fn running(
        &self,
        emit: &mut dyn FnMut(NugetMutationEvent),
        step: NugetMutationStep,
    ) {
        emit(self.event(
            NugetMutationState::Running,
            step,
            false,
            false,
            "Operation in progress.".to_string(),
            None,
        ));
    }

    fn cancelled(
        &self,
        emit: &mut dyn FnMut(NugetMutationEvent),
        step: NugetMutationStep,
        file_modified: bool,
    ) -> NugetMutationEvent {
        self.emit_terminal(
            emit,
            self.event(
                NugetMutationState::Cancelled,
                step,
                file_modified,
                false,
                "Operation cancelled.".to_string(),
                None,
            ),
        )
    }

    fn failed(
        &self,
        emit: &mut dyn FnMut(NugetMutationEvent),
        step: NugetMutationStep,
        file_modified: bool,
        summary: &str,
        detail: Option<String>,
    ) -> NugetMutationEvent {
        self.emit_terminal(
            emit,
            self.event(
                NugetMutationState::Failed,
                step,
                file_modified,
                false,
                summary.to_string(),
                detail,
            ),
        )
    }
}

fn canonical_workspace(workspace_root: &Path) -> PathBuf {
    let canonical = canonicalize_best(workspace_root);
    if canonical.is_file() {
        canonical
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or(canonical)
    } else {
        canonical
    }
}

fn validate_project_path(
    workspace_root: &Path,
    project_path: &str,
) -> Result<(PathBuf, PathBuf, String, String), String> {
    let workspace = canonical_workspace(workspace_root);
    let project = canonicalize_best(Path::new(project_path.trim()));
    if !project.is_file() {
        return Err("Project file was not found.".to_string());
    }
    let extension = project
        .extension()
        .and_then(|extension| extension.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if !matches!(extension.as_str(), "csproj" | "fsproj" | "vbproj") {
        return Err("Only .csproj, .fsproj, and .vbproj project files can be modified.".to_string());
    }
    if !project.starts_with(&workspace) {
        return Err("Project file is outside the workspace.".to_string());
    }
    let project_name = project
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let file_name = project
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| project_name.clone());
    Ok((workspace, project, project_name, file_name))
}

fn validate_enabled_source(workspace: &Path, source_key: &str) -> Result<String, String> {
    let trimmed = source_key.trim();
    if trimmed.is_empty() {
        return Err("No package source is selected.".to_string());
    }
    let report = sources::list_sources(workspace);
    let found = report
        .sources
        .iter()
        .find(|source| source.key.eq_ignore_ascii_case(trimmed));
    match found {
        Some(source) if source.status != NugetSourceStatus::Enabled => {
            let reason = match source.status {
                NugetSourceStatus::Disabled => {
                    format!("Package source '{}' is disabled.", source.key)
                }
                NugetSourceStatus::Cleared => {
                    format!("Package source '{}' was cleared by configuration.", source.key)
                }
                NugetSourceStatus::Overridden => format!(
                    "Package source '{}' was overridden by another configuration.",
                    source.key
                ),
                NugetSourceStatus::Enabled => unreachable!(),
            };
            Err(sanitize_text(&reason))
        }
        Some(source) => sources::resolve_source_endpoint(workspace, &source.key)
            .map(|endpoint| sanitize_text(&endpoint.key))
            .ok_or_else(|| {
                sanitize_text(&format!(
                    "Package source '{}' is unavailable.",
                    source.key
                ))
            }),
        None => Err(sanitize_text(&format!(
            "Package source '{trimmed}' is unknown."
        ))),
    }
}

fn restore_failure_parts(outcome: RestoreOutcome) -> Option<(String, Option<String>)> {
    match outcome {
        RestoreOutcome::Failed { summary, detail } => Some((
            if summary.trim().is_empty() {
                "Restore verification failed.".to_string()
            } else {
                sanitize_text(summary.trim())
            },
            sanitize_optional(detail),
        )),
        RestoreOutcome::Succeeded | RestoreOutcome::Cancelled => None,
    }
}

pub fn perform_install(
    workspace_root: &Path,
    request: &NugetInstallRequest,
    operation_id: u64,
    cancel: &AtomicBool,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
    emit: &mut dyn FnMut(NugetMutationEvent),
) -> NugetMutationEvent {
    let workspace = canonical_workspace(workspace_root);
    let project_hint = canonicalize_best(Path::new(request.project_path.trim()));
    let project_name_hint = project_hint
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let mut base = MutationBase {
        workspace_path: path_to_string(&workspace),
        operation_id,
        kind: NugetMutationKind::Install,
        package_id: request.package_id.clone(),
        project_path: path_to_string(&project_hint),
        project_name: project_name_hint,
        source_key: Some(sanitize_text(request.source_key.trim())),
        prior_version: None,
        target_version: Some(sanitize_text(request.version.trim())),
        declaration_file_name: None,
    };
    base.running(emit, NugetMutationStep::ReadConfig);
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let (workspace, project, project_name, project_file_name) =
        match validate_project_path(&workspace, &request.project_path) {
            Ok(parts) => parts,
            Err(reason) => {
                return base.failed(
                    emit,
                    NugetMutationStep::ReadConfig,
                    false,
                    "Package install unavailable",
                    Some(reason),
                );
            }
        };
    base.project_path = path_to_string(&project);
    base.project_name = project_name.clone();
    let package_id = request.package_id.trim();
    if package_id.is_empty() {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Package install unavailable",
            Some("A package id is required.".to_string()),
        );
    }
    let version = request.version.trim();
    if version.is_empty() {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Package install unavailable",
            Some("A package version is required.".to_string()),
        );
    }
    let canonical_source_key = match validate_enabled_source(&workspace, &request.source_key) {
        Ok(key) => key,
        Err(reason) => {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Package source unavailable",
                Some(reason),
            );
        }
    };
    base.source_key = Some(canonical_source_key);
    let report = references::inspect_references(&project, Some(&workspace));
    if let Some(error) = report.error {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Project configuration could not be read",
            Some(error),
        );
    }
    if let Some(existing) = report
        .direct_references
        .iter()
        .find(|reference| reference.package_id.eq_ignore_ascii_case(package_id))
    {
        base.prior_version = existing
            .resolved_version
            .clone()
            .or_else(|| existing.declared_version.clone());
    }
    let centrally_managed = report.manages_versions_centrally;
    let central_path = if centrally_managed {
        let Some(path) = report.central_packages_file.as_deref() else {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Central package file was not found",
                Some(
                    "Central package management is enabled but Directory.Packages.props was not found."
                        .to_string(),
                ),
            );
        };
        let path = canonicalize_best(Path::new(path));
        if !path.starts_with(&workspace) {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Central package file is outside the workspace",
                None,
            );
        }
        Some(path)
    } else {
        None
    };
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let (project_text, project_encoding) = match read_xml_file(&project) {
        Ok(parts) => parts,
        Err(reason) => {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Project file could not be read",
                Some(reason),
            );
        }
    };
    let new_project_text =
        match edit_install_project(&project_text, package_id, version, centrally_managed) {
            Ok(text) => text,
            Err(reason) => {
                return base.failed(
                    emit,
                    NugetMutationStep::WriteFile,
                    false,
                    "Project file could not be updated",
                    Some(reason),
                );
            }
        };
    let mut central_edit: Option<(PathBuf, XmlEncoding, String, String)> = None;
    if let Some(central_path) = central_path {
        let (central_text, central_encoding) = match read_xml_file(&central_path) {
            Ok(parts) => parts,
            Err(reason) => {
                return base.failed(
                    emit,
                    NugetMutationStep::ReadConfig,
                    false,
                    "Central package file could not be read",
                    Some(reason),
                );
            }
        };
        let new_central_text =
            match edit_central_package_version(&central_text, package_id, version, None) {
                Ok(text) => text,
                Err(reason) => {
                    return base.failed(
                        emit,
                        NugetMutationStep::WriteFile,
                        false,
                        "Central package file could not be updated",
                        Some(reason),
                    );
                }
            };
        central_edit = Some((
            central_path,
            central_encoding,
            central_text,
            new_central_text,
        ));
        base.declaration_file_name = central_edit
            .as_ref()
            .and_then(|(path, _, _, _)| path.file_name())
            .map(|name| name.to_string_lossy().into_owned());
    } else {
        base.declaration_file_name = Some(project_file_name.clone());
    }
    let project_changed = new_project_text != project_text;
    let central_changed = central_edit
        .as_ref()
        .is_some_and(|(_, _, original, edited)| original != edited);
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, false);
    }
    base.running(emit, NugetMutationStep::WriteFile);
    let mut central_written = false;
    if let Some((path, encoding, original_text, new_text)) = &central_edit
        && original_text != new_text
    {
        if let Err(reason) = atomic_write(path, &encode_xml(new_text, *encoding)) {
            return base.failed(
                emit,
                NugetMutationStep::WriteFile,
                false,
                "Central package file could not be written",
                Some(reason),
            );
        }
        central_written = true;
    }
    if project_changed
        && let Err(reason) = atomic_write(&project, &encode_xml(&new_project_text, project_encoding))
    {
        if central_written
            && let Some((path, encoding, original_text, _)) = &central_edit
        {
            let _ = atomic_write(path, &encode_xml(original_text, *encoding));
        }
        return base.failed(
            emit,
            NugetMutationStep::WriteFile,
            false,
            "Project file could not be written",
            Some(reason),
        );
    }
    let file_modified = project_changed || central_changed;
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, file_modified);
    }
    base.running(emit, NugetMutationStep::RestoreVerify);
    let restore_project = PathBuf::from(request.project_path.trim());
    let outcome = restore(&workspace, &restore_project, cancel);
    if cancel.load(Ordering::SeqCst) || outcome == RestoreOutcome::Cancelled {
        return base.cancelled(emit, NugetMutationStep::RestoreVerify, file_modified);
    }
    match outcome {
        RestoreOutcome::Succeeded => {
            let summary = format!("Installed {package_id} {version}.");
            base.emit_terminal(
                emit,
                base.event(
                    NugetMutationState::Succeeded,
                    NugetMutationStep::Done,
                    file_modified,
                    true,
                    summary,
                    None,
                ),
            )
        }
        RestoreOutcome::Failed { .. } => {
            let (summary, detail) = restore_failure_parts(outcome)
                .unwrap_or_else(|| ("Restore verification failed.".to_string(), None));
            base.failed(
                emit,
                NugetMutationStep::RestoreVerify,
                file_modified,
                &summary,
                detail,
            )
        }
        RestoreOutcome::Cancelled => {
            base.cancelled(emit, NugetMutationStep::RestoreVerify, file_modified)
        }
    }
}

pub fn perform_update(
    workspace_root: &Path,
    request: &NugetUpdateRequest,
    operation_id: u64,
    cancel: &AtomicBool,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
    emit: &mut dyn FnMut(NugetMutationEvent),
) -> NugetMutationEvent {
    let workspace = canonical_workspace(workspace_root);
    let project_hint = canonicalize_best(Path::new(request.project_path.trim()));
    let project_name_hint = project_hint
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let mut base = MutationBase {
        workspace_path: path_to_string(&workspace),
        operation_id,
        kind: NugetMutationKind::Update,
        package_id: request.package_id.clone(),
        project_path: path_to_string(&project_hint),
        project_name: project_name_hint,
        source_key: Some(sanitize_text(request.source_key.trim())),
        prior_version: Some(sanitize_text(request.current_version.trim())),
        target_version: Some(sanitize_text(request.target_version.trim())),
        declaration_file_name: None,
    };
    base.running(emit, NugetMutationStep::ReadConfig);
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let (workspace, project, project_name, _project_file_name) =
        match validate_project_path(&workspace, &request.project_path) {
            Ok(parts) => parts,
            Err(reason) => {
                return base.failed(
                    emit,
                    NugetMutationStep::ReadConfig,
                    false,
                    "Package update unavailable",
                    Some(reason),
                );
            }
        };
    base.project_path = path_to_string(&project);
    base.project_name = project_name.clone();
    let package_id = request.package_id.trim();
    if package_id.is_empty() {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Package update unavailable",
            Some("A package id is required.".to_string()),
        );
    }
    let target_version = request.target_version.trim();
    if target_version.is_empty() {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Package update unavailable",
            Some("A target version is required.".to_string()),
        );
    }
    let report = references::inspect_references(&project, Some(&workspace));
    if let Some(error) = report.error {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Project configuration could not be read",
            Some(error),
        );
    }
    let Some(reference) = report
        .direct_references
        .iter()
        .find(|reference| reference.package_id.eq_ignore_ascii_case(package_id))
    else {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Package reference not found",
            Some(format!(
                "{package_id} is not a direct package reference in {project_name}."
            )),
        );
    };
    let observed_prior = reference
        .resolved_version
        .clone()
        .or_else(|| reference.declared_version.clone());
    if let Some(prior) = observed_prior {
        base.prior_version = Some(sanitize_text(&prior));
    }
    let declaration_path = canonicalize_best(Path::new(&reference.declared_file_path));
    if !declaration_path.starts_with(&workspace) {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Package declaration is outside the workspace",
            None,
        );
    }
    let declaration_file_name = declaration_path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    base.declaration_file_name = Some(sanitize_text(&declaration_file_name));
    let central_file = reference.provenance == NugetVersionProvenance::CentralInherited
        || reference.declared_file_name.eq_ignore_ascii_case("Directory.Packages.props")
        || (reference.is_centrally_managed && declaration_path != project);
    let version_override_only = reference.provenance == NugetVersionProvenance::CentralOverride;
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let (declaration_text, declaration_encoding) = match read_xml_file(&declaration_path) {
        Ok(parts) => parts,
        Err(reason) => {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Package declaration could not be read",
                Some(reason),
            );
        }
    };
    let new_declaration_text = match edit_update_declaration(
        &declaration_text,
        package_id,
        target_version,
        central_file,
        reference.declared_line,
        version_override_only,
    ) {
        Ok(text) => text,
        Err(reason) => {
            return base.failed(
                emit,
                NugetMutationStep::WriteFile,
                false,
                "Package declaration could not be updated",
                Some(reason),
            );
        }
    };
    let file_changed = new_declaration_text != declaration_text;
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, false);
    }
    base.running(emit, NugetMutationStep::WriteFile);
    if file_changed
        && let Err(reason) = atomic_write(
            &declaration_path,
            &encode_xml(&new_declaration_text, declaration_encoding),
        )
    {
        return base.failed(
            emit,
            NugetMutationStep::WriteFile,
            false,
            "Package declaration could not be written",
            Some(reason),
        );
    }
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, file_changed);
    }
    base.running(emit, NugetMutationStep::RestoreVerify);
    let restore_project = PathBuf::from(request.project_path.trim());
    let outcome = restore(&workspace, &restore_project, cancel);
    if cancel.load(Ordering::SeqCst) || outcome == RestoreOutcome::Cancelled {
        return base.cancelled(emit, NugetMutationStep::RestoreVerify, file_changed);
    }
    match outcome {
        RestoreOutcome::Succeeded => {
            let summary = format!("Updated {package_id} to {target_version}.");
            base.emit_terminal(
                emit,
                base.event(
                    NugetMutationState::Succeeded,
                    NugetMutationStep::Done,
                    file_changed,
                    true,
                    summary,
                    None,
                ),
            )
        }
        RestoreOutcome::Failed { .. } => {
            let (summary, detail) = restore_failure_parts(outcome)
                .unwrap_or_else(|| ("Restore verification failed.".to_string(), None));
            base.failed(
                emit,
                NugetMutationStep::RestoreVerify,
                file_changed,
                &summary,
                detail,
            )
        }
        RestoreOutcome::Cancelled => {
            base.cancelled(emit, NugetMutationStep::RestoreVerify, file_changed)
        }
    }
}

struct BatchUpdateTarget {
    declaration_path: PathBuf,
    package_id: String,
    target_version: String,
    declaration_file_name: String,
    central_file: bool,
    declared_line: Option<u32>,
    version_override_only: bool,
}

struct BatchPreparedFile {
    path: PathBuf,
    encoding: XmlEncoding,
    original_text: String,
    new_text: String,
}

pub fn perform_batch_update<F>(
    workspace_path: &Path,
    request: &NugetBatchUpdateRequest,
    operation_id: u64,
    cancel: &AtomicBool,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
    emit: &mut F,
) -> NugetMutationEvent
where
    F: FnMut(NugetMutationEvent),
{
    let workspace = canonical_workspace(workspace_path);
    if request.items.is_empty() {
        let base = MutationBase {
            workspace_path: path_to_string(&workspace),
            operation_id,
            kind: NugetMutationKind::Update,
            package_id: String::new(),
            project_path: path_to_string(&workspace),
            project_name: workspace
                .file_stem()
                .map(|stem| stem.to_string_lossy().into_owned())
                .unwrap_or_default(),
            source_key: None,
            prior_version: None,
            target_version: None,
            declaration_file_name: None,
        };
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "No packages selected to update.",
            None,
        );
    }
    if request.items.len() == 1 {
        return perform_update(
            workspace_path,
            &request.items[0],
            operation_id,
            cancel,
            restore,
            emit,
        );
    }
    let batch_label = format!("{} packages", request.items.len());
    let first = &request.items[0];
    let first_project = canonicalize_best(Path::new(first.project_path.trim()));
    let first_project_name = first_project
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let unique_project_hints: std::collections::HashSet<PathBuf> = request
        .items
        .iter()
        .map(|item| canonicalize_best(Path::new(item.project_path.trim())))
        .collect();
    let (primary_project_path, primary_project_name) = if unique_project_hints.len() > 1 {
        (
            path_to_string(&workspace),
            workspace
                .file_stem()
                .map(|stem| stem.to_string_lossy().into_owned())
                .unwrap_or_default(),
        )
    } else {
        (path_to_string(&first_project), first_project_name)
    };
    let mut base = MutationBase {
        workspace_path: path_to_string(&workspace),
        operation_id,
        kind: NugetMutationKind::Update,
        package_id: batch_label,
        project_path: primary_project_path,
        project_name: primary_project_name,
        source_key: Some(sanitize_text(first.source_key.trim())),
        prior_version: Some(sanitize_text(first.current_version.trim())),
        target_version: Some(sanitize_text(first.target_version.trim())),
        declaration_file_name: None,
    };
    base.running(emit, NugetMutationStep::ReadConfig);
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let mut targets: Vec<BatchUpdateTarget> = Vec::new();
    let mut seen_targets: std::collections::HashSet<(PathBuf, String)> =
        std::collections::HashSet::new();
    let mut affected_projects: Vec<(PathBuf, PathBuf)> = Vec::new();
    let mut declaration_names: Vec<String> = Vec::new();
    for item in &request.items {
        let (_, project, project_name, _) =
            match validate_project_path(&workspace, &item.project_path) {
                Ok(parts) => parts,
                Err(reason) => {
                    return base.failed(
                        emit,
                        NugetMutationStep::ReadConfig,
                        false,
                        "Package update unavailable",
                        Some(reason),
                    );
                }
            };
        let package_id = item.package_id.trim();
        if package_id.is_empty() {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Package update unavailable",
                Some("A package id is required.".to_string()),
            );
        }
        let target_version = item.target_version.trim();
        if target_version.is_empty() {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Package update unavailable",
                Some("A target version is required.".to_string()),
            );
        }
        if !affected_projects.iter().any(|(key, _)| *key == project) {
            affected_projects.push((project.clone(), PathBuf::from(item.project_path.trim())));
        }
        let report = references::inspect_references(&project, Some(&workspace));
        if let Some(error) = report.error {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Project configuration could not be read",
                Some(error),
            );
        }
        let Some(reference) = report
            .direct_references
            .iter()
            .find(|reference| reference.package_id.eq_ignore_ascii_case(package_id))
        else {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Package reference not found",
                Some(format!(
                    "{package_id} is not a direct package reference in {project_name}."
                )),
            );
        };
        let declaration_path = canonicalize_best(Path::new(&reference.declared_file_path));
        if !declaration_path.starts_with(&workspace) {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Package declaration is outside the workspace",
                None,
            );
        }
        let declaration_file_name = declaration_path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_default();
        if !declaration_names
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(&declaration_file_name))
        {
            declaration_names.push(declaration_file_name.clone());
        }
        let central_file = reference.provenance == NugetVersionProvenance::CentralInherited
            || reference
                .declared_file_name
                .eq_ignore_ascii_case("Directory.Packages.props")
            || (reference.is_centrally_managed && declaration_path != project);
        let version_override_only = reference.provenance == NugetVersionProvenance::CentralOverride;
        let key = (
            declaration_path.clone(),
            reference.package_id.to_ascii_lowercase(),
        );
        if seen_targets.insert(key) {
            targets.push(BatchUpdateTarget {
                declaration_path,
                package_id: reference.package_id.clone(),
                target_version: target_version.to_string(),
                declaration_file_name,
                central_file,
                declared_line: reference.declared_line,
                version_override_only,
            });
        }
    }
    if declaration_names.len() == 1 {
        base.declaration_file_name = Some(sanitize_text(&declaration_names[0]));
    }
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    base.running(emit, NugetMutationStep::WriteFile);
    let mut prepared_files: Vec<BatchPreparedFile> = Vec::new();
    for target in &targets {
        let file_index = match prepared_files
            .iter()
            .position(|file| file.path == target.declaration_path)
        {
            Some(index) => index,
            None => {
                let (text, encoding) = match read_xml_file(&target.declaration_path) {
                    Ok(parts) => parts,
                    Err(reason) => {
                        return base.failed(
                            emit,
                            NugetMutationStep::WriteFile,
                            false,
                            "Package declaration could not be read",
                            Some(reason),
                        );
                    }
                };
                prepared_files.push(BatchPreparedFile {
                    path: target.declaration_path.clone(),
                    encoding,
                    original_text: text.clone(),
                    new_text: text,
                });
                prepared_files.len() - 1
            }
        };
        let edited = match edit_update_declaration(
            &prepared_files[file_index].new_text,
            &target.package_id,
            &target.target_version,
            target.central_file,
            target.declared_line,
            target.version_override_only,
        ) {
            Ok(text) => text,
            Err(reason) => {
                return base.failed(
                    emit,
                    NugetMutationStep::WriteFile,
                    false,
                    "Package declaration could not be updated",
                    Some(format!("{}: {reason}", target.declaration_file_name)),
                );
            }
        };
        prepared_files[file_index].new_text = edited;
    }
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, false);
    }
    let mut modified_files: Vec<PathBuf> = Vec::new();
    let mut file_modified = false;
    for file in &prepared_files {
        if file.original_text == file.new_text {
            continue;
        }
        if cancel.load(Ordering::SeqCst) {
            return base.cancelled(emit, NugetMutationStep::WriteFile, file_modified);
        }
        if let Err(reason) = atomic_write(&file.path, &encode_xml(&file.new_text, file.encoding)) {
            let file_name = file
                .path
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
                .unwrap_or_default();
            return base.failed(
                emit,
                NugetMutationStep::WriteFile,
                file_modified,
                "Package declaration could not be written",
                Some(format!("{file_name}: {reason}")),
            );
        }
        file_modified = true;
        modified_files.push(file.path.clone());
    }
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, file_modified);
    }
    base.running(emit, NugetMutationStep::RestoreVerify);
    for (_, restore_project) in &affected_projects {
        if cancel.load(Ordering::SeqCst) {
            return base.cancelled(emit, NugetMutationStep::RestoreVerify, file_modified);
        }
        let outcome = restore(&workspace, restore_project, cancel);
        if cancel.load(Ordering::SeqCst) || outcome == RestoreOutcome::Cancelled {
            return base.cancelled(emit, NugetMutationStep::RestoreVerify, file_modified);
        }
        if let Some((summary, detail)) = restore_failure_parts(outcome) {
            return base.failed(
                emit,
                NugetMutationStep::RestoreVerify,
                file_modified,
                &summary,
                detail,
            );
        }
    }
    let summary = format!("Updated {} packages.", request.items.len());
    base.emit_terminal(
        emit,
        base.event(
            NugetMutationState::Succeeded,
            NugetMutationStep::Done,
            true,
            true,
            summary,
            None,
        ),
    )
}

pub fn perform_remove(
    workspace_root: &Path,
    request: &NugetRemoveRequest,
    operation_id: u64,
    cancel: &AtomicBool,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
    emit: &mut dyn FnMut(NugetMutationEvent),
) -> NugetMutationEvent {
    let workspace = canonical_workspace(workspace_root);
    let project_hint = canonicalize_best(Path::new(request.project_path.trim()));
    let project_name_hint = project_hint
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let mut base = MutationBase {
        workspace_path: path_to_string(&workspace),
        operation_id,
        kind: NugetMutationKind::Remove,
        package_id: request.package_id.clone(),
        project_path: path_to_string(&project_hint),
        project_name: project_name_hint,
        source_key: None,
        prior_version: None,
        target_version: None,
        declaration_file_name: None,
    };
    base.running(emit, NugetMutationStep::ReadConfig);
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let (workspace, project, project_name, project_file_name) =
        match validate_project_path(&workspace, &request.project_path) {
            Ok(parts) => parts,
            Err(reason) => {
                return base.failed(
                    emit,
                    NugetMutationStep::ReadConfig,
                    false,
                    "Direct removal unavailable",
                    Some(reason),
                );
            }
        };
    base.project_path = path_to_string(&project);
    base.project_name = project_name.clone();
    base.declaration_file_name = Some(project_file_name.clone());
    let package_id = request.package_id.trim();
    if package_id.is_empty() {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Direct removal unavailable",
            Some("A package id is required.".to_string()),
        );
    }
    let report = references::inspect_references(&project, Some(&workspace));
    if let Some(error) = report.error {
        return base.failed(
            emit,
            NugetMutationStep::ReadConfig,
            false,
            "Project configuration could not be read",
            Some(error),
        );
    }
    if let Some(reference) = report
        .direct_references
        .iter()
        .find(|reference| reference.package_id.eq_ignore_ascii_case(package_id))
    {
        base.prior_version = reference
            .resolved_version
            .clone()
            .or_else(|| reference.declared_version.clone());
    }
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::ReadConfig, false);
    }
    let (project_text, project_encoding) = match read_xml_file(&project) {
        Ok(parts) => parts,
        Err(reason) => {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Project file could not be read",
                Some(reason),
            );
        }
    };
    let new_project_text = match remove_package_reference(&project_text, package_id, None) {
        Ok(Some(text)) => text,
        Ok(None) => {
            let detail = if report
                .transitive_dependencies
                .iter()
                .any(|dependency| dependency.package_id.eq_ignore_ascii_case(package_id))
            {
                format!(
                    "{package_id} is not an editable direct <PackageReference> in {project_file_name}; it is only present as a transitive dependency."
                )
            } else {
                format!(
                    "{package_id} is not an editable direct <PackageReference> in {project_file_name}."
                )
            };
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Direct removal unavailable",
                Some(detail),
            );
        }
        Err(reason) => {
            return base.failed(
                emit,
                NugetMutationStep::ReadConfig,
                false,
                "Project file could not be parsed",
                Some(reason),
            );
        }
    };
    let file_changed = new_project_text != project_text;
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, false);
    }
    base.running(emit, NugetMutationStep::WriteFile);
    if file_changed
        && let Err(reason) =
            atomic_write(&project, &encode_xml(&new_project_text, project_encoding))
    {
        return base.failed(
            emit,
            NugetMutationStep::WriteFile,
            false,
            "Project file could not be written",
            Some(reason),
        );
    }
    if cancel.load(Ordering::SeqCst) {
        return base.cancelled(emit, NugetMutationStep::WriteFile, file_changed);
    }
    base.running(emit, NugetMutationStep::RestoreVerify);
    let restore_project = PathBuf::from(request.project_path.trim());
    let outcome = restore(&workspace, &restore_project, cancel);
    if cancel.load(Ordering::SeqCst) || outcome == RestoreOutcome::Cancelled {
        return base.cancelled(emit, NugetMutationStep::RestoreVerify, file_changed);
    }
    match outcome {
        RestoreOutcome::Succeeded => {
            let report_after = references::inspect_references(&project, Some(&workspace));
            let transitive = report_after
                .transitive_dependencies
                .iter()
                .find(|dependency| dependency.package_id.eq_ignore_ascii_case(package_id));
            let mut event = base.event(
                NugetMutationState::Succeeded,
                NugetMutationStep::Done,
                file_changed,
                true,
                if transitive.is_some() {
                    format!(
                        "Removed {package_id} from {project_name}; it remains a transitive dependency."
                    )
                } else {
                    format!("Removed {package_id} from {project_name}.")
                },
                None,
            );
            if let Some(dependency) = transitive {
                event.remained_transitive = true;
                event.remaining_transitive_required_by =
                    Some(sanitize_text(&dependency.required_by));
                event.remaining_transitive_chain = dependency
                    .resolution_chain
                    .iter()
                    .map(|step| sanitize_text(step))
                    .collect();
            }
            base.emit_terminal(emit, event)
        }
        RestoreOutcome::Failed { .. } => {
            let (summary, detail) = restore_failure_parts(outcome)
                .unwrap_or_else(|| ("Restore verification failed.".to_string(), None));
            base.failed(
                emit,
                NugetMutationStep::RestoreVerify,
                file_changed,
                &summary,
                detail,
            )
        }
        RestoreOutcome::Cancelled => {
            base.cancelled(emit, NugetMutationStep::RestoreVerify, file_changed)
        }
    }
}
