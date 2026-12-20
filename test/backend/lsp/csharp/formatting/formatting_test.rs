use mink_lsp::csharp::completion::TextEdit;
use mink_lsp::csharp::formatting::{
    CSHARPIER_EXECUTABLE, DEFAULT_FORMAT_TIMEOUT, DOTNET_EXECUTABLE, FormatCommand, FormatError,
    FormatResult, compute_format_result, format_args, format_snapshot, format_text,
    resolve_command_in, resolve_program, run_formatter, run_formatter_bounded,
};
use mink_lsp::csharp::requests::{Position, Range};
use mink_lsp::csharp::resolver::ResolveEnv;
use mink_lsp::csharp::service::LspError;
use std::cell::Cell;
use std::fs;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::task::{Context, Poll, Waker};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

struct TempTree {
    root: PathBuf,
}

impl TempTree {
    fn new(label: &str) -> Self {
        let nonce = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        let root = std::env::temp_dir().join(format!(
            "mink-lsp-formatting-{label}-{}-{nanos}-{nonce}",
            std::process::id()
        ));
        fs::create_dir_all(&root).unwrap();
        Self { root }
    }

    fn file(&self, relative: &str) -> PathBuf {
        let path = self.root.join(relative);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        fs::write(&path, b"#!/bin/sh\n").unwrap();
        path
    }
}

impl Drop for TempTree {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn env(path_dirs: Vec<PathBuf>, home: Option<PathBuf>) -> ResolveEnv {
    ResolveEnv {
        path_dirs,
        home: home.clone(),
        nuget_packages: home.map(|home| home.join(".nuget/packages")),
        rid: "osx-arm64".to_string(),
        platform_arch: "darwin-arm64".to_string(),
        exe_suffix: String::new(),
    }
}

fn env_with(
    path_dirs: Vec<PathBuf>,
    home: Option<PathBuf>,
    exe_suffix: &str,
    platform_arch: &str,
) -> ResolveEnv {
    ResolveEnv {
        path_dirs,
        home,
        nuget_packages: None,
        rid: platform_arch.to_string(),
        platform_arch: platform_arch.to_string(),
        exe_suffix: exe_suffix.to_string(),
    }
}

fn fixture_dir(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../test/backend/lsp/csharp/formatting/fixtures")
        .join(name)
}

fn fixture_script(name: &str) -> PathBuf {
    fixture_dir(name).join("csharpier")
}

fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = std::pin::pin!(future);
    let mut context = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
        std::thread::yield_now();
    }
}

fn byte_offset(text: &str, position: Position) -> usize {
    let bytes = text.as_bytes();
    let mut line = 0u32;
    let mut line_start = 0usize;
    let mut index = 0usize;
    while line < position.line {
        match bytes.get(index) {
            Some(b'\r') => {
                index += if bytes.get(index + 1) == Some(&b'\n') {
                    2
                } else {
                    1
                };
                line += 1;
                line_start = index;
            }
            Some(b'\n') => {
                index += 1;
                line += 1;
                line_start = index;
            }
            Some(_) => index += 1,
            None => panic!("position line {} is past end of text", position.line),
        }
    }
    let line_end = text[line_start..]
        .find(['\r', '\n'])
        .map_or(text.len(), |offset| line_start + offset);
    let line_text = &text[line_start..line_end];
    let mut units = 0usize;
    let mut byte = line_start;
    for ch in line_text.chars() {
        if units >= position.character as usize {
            break;
        }
        units += ch.len_utf16();
        byte += ch.len_utf8();
    }
    assert_eq!(
        units, position.character as usize,
        "position {position:?} is not on a UTF-16 boundary"
    );
    byte
}

fn apply_edits(text: &str, edits: &[TextEdit]) -> String {
    let mut spans: Vec<(usize, usize, &str)> = edits
        .iter()
        .map(|edit| {
            (
                byte_offset(text, edit.range.start),
                byte_offset(text, edit.range.end),
                edit.new_text.as_str(),
            )
        })
        .collect();
    spans.sort_by_key(|(start, _, _)| *start);
    let mut out = String::new();
    let mut cursor = 0usize;
    for (start, end, new_text) in spans {
        assert!(start >= cursor, "edits overlap at byte {start}");
        assert!(end >= start, "edit range runs backwards");
        out.push_str(&text[cursor..start]);
        out.push_str(new_text);
        cursor = end;
    }
    out.push_str(&text[cursor..]);
    out
}

/// Line tokens that keep their terminators, mirroring the diff model.
fn line_tokens(text: &str) -> Vec<&str> {
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut start = 0usize;
    let mut index = 0usize;
    while index < bytes.len() {
        match bytes[index] {
            b'\n' => {
                tokens.push(&text[start..=index]);
                index += 1;
                start = index;
            }
            b'\r' => {
                index += if bytes.get(index + 1) == Some(&b'\n') {
                    2
                } else {
                    1
                };
                tokens.push(&text[start..index]);
                start = index;
            }
            _ => index += 1,
        }
    }
    if start < text.len() {
        tokens.push(&text[start..]);
    }
    tokens
}

fn lcs_length(old: &[&str], new: &[&str]) -> usize {
    let mut previous = vec![0usize; new.len() + 1];
    let mut current = vec![0usize; new.len() + 1];
    for old_line in old {
        current[0] = 0;
        for (index, new_line) in new.iter().enumerate() {
            current[index + 1] = if old_line == new_line {
                previous[index] + 1
            } else {
                previous[index + 1].max(current[index])
            };
        }
        std::mem::swap(&mut previous, &mut current);
    }
    previous[new.len()]
}

// ---------------------------------------------------------------------------
// Resolver
// ---------------------------------------------------------------------------

#[test]
fn format_args_match_csharpier_stdin_cli() {
    let document = Path::new("/w/Program.cs");
    assert_eq!(
        format_args(document, false),
        vec![
            "format".to_string(),
            "--write-stdout".to_string(),
            "--stdin-path".to_string(),
            "/w/Program.cs".to_string(),
        ]
    );
    assert_eq!(
        format_args(document, true),
        vec![
            "csharpier".to_string(),
            "format".to_string(),
            "--write-stdout".to_string(),
            "--stdin-path".to_string(),
            "/w/Program.cs".to_string(),
        ]
    );
    assert_eq!(CSHARPIER_EXECUTABLE, "csharpier");
    assert_eq!(DOTNET_EXECUTABLE, "dotnet");
}

#[test]
fn resolver_prefers_explicit_formatter_directory() {
    let tree = TempTree::new("explicit");
    let bundled_dir = tree.root.join("bundle/csharpier");
    let bundled = tree.file("bundle/csharpier/csharpier");
    let path_dir = tree.root.join("bin");
    tree.file("bin/csharpier");
    let home = tree.root.join("home");
    tree.file("home/.mink/tools/csharpier/csharpier");

    assert_eq!(
        resolve_program(&env(vec![path_dir], Some(home.clone())), Some(&bundled_dir)),
        Some(bundled.clone())
    );

    let command = resolve_command_in(
        &env(vec![tree.root.join("bin")], Some(home)),
        Some(&bundled_dir),
        Path::new("/w/Program.cs"),
    )
    .unwrap();
    assert_eq!(command.program, bundled);
    assert_eq!(command.args, format_args(Path::new("/w/Program.cs"), false));
}

#[test]
fn resolver_prefers_path_over_installed_locations() {
    let tree = TempTree::new("path-first");
    let path_dir = tree.root.join("bin");
    let path_exe = tree.file("bin/csharpier");
    let home = tree.root.join("home");
    tree.file("home/.mink/tools/csharpier/csharpier");
    tree.file("home/.dotnet/tools/csharpier");
    assert_eq!(
        resolve_program(&env(vec![path_dir], Some(home)), None),
        Some(path_exe)
    );
}

#[test]
fn resolver_finds_mink_provisioned_tool_layouts() {
    let tree = TempTree::new("mink-tools");
    let home = tree.root.join("home");
    let direct = tree.file("home/.mink/tools/csharpier/csharpier");
    assert_eq!(
        resolve_program(&env(Vec::new(), Some(home.clone())), None),
        Some(direct)
    );

    let arch_tree = TempTree::new("mink-tools-arch");
    let arch_home = arch_tree.root.join("home");
    let arch = arch_tree.file("home/.mink/tools/csharpier-darwin-arm64/csharpier");
    assert_eq!(
        resolve_program(&env(Vec::new(), Some(arch_home)), None),
        Some(arch)
    );
}

#[test]
fn resolver_falls_back_to_dotnet_global_tool_shim() {
    let tree = TempTree::new("dotnet-tool");
    let home = tree.root.join("home");
    let shim = tree.file("home/.dotnet/tools/csharpier");
    let path_dir = tree.root.join("bin");
    tree.file("bin/dotnet");
    let command = resolve_command_in(
        &env(vec![path_dir], Some(home)),
        None,
        Path::new("/w/Program.cs"),
    )
    .unwrap();
    assert_eq!(command.program, shim);
    assert_eq!(command.args, format_args(Path::new("/w/Program.cs"), false));
}

#[test]
fn resolver_uses_dotnet_csharpier_when_only_dotnet_is_installed() {
    let tree = TempTree::new("dotnet-fallback");
    let path_dir = tree.root.join("bin");
    let dotnet = tree.file("bin/dotnet");
    let command =
        resolve_command_in(&env(vec![path_dir], None), None, Path::new("/w/Program.cs")).unwrap();
    assert_eq!(command.program, dotnet);
    assert_eq!(command.args, format_args(Path::new("/w/Program.cs"), true));

    let home_tree = TempTree::new("dotnet-home");
    let home = home_tree.root.join("home");
    let local_dotnet = home_tree.file("home/.dotnet/dotnet");
    let command = resolve_command_in(
        &env(Vec::new(), Some(home)),
        None,
        Path::new("/w/Program.cs"),
    )
    .unwrap();
    assert_eq!(command.program, local_dotnet);
    assert_eq!(command.args, format_args(Path::new("/w/Program.cs"), true));
}

#[test]
fn resolver_uses_platform_exe_suffix() {
    let tree = TempTree::new("exe-suffix");
    let home = tree.root.join("home");
    let shim = tree.file("home/.dotnet/tools/csharpier.exe");
    let resolved = resolve_program(
        &env_with(Vec::new(), Some(home.clone()), ".exe", "win-x64"),
        None,
    );
    assert_eq!(resolved, Some(shim));

    let dotnet_tree = TempTree::new("exe-suffix-dotnet");
    let dotnet_home = dotnet_tree.root.join("home");
    let dotnet = dotnet_tree.file("home/.dotnet/dotnet.exe");
    let command = resolve_command_in(
        &env_with(Vec::new(), Some(dotnet_home), ".exe", "win-x64"),
        None,
        Path::new("C:/w/Program.cs"),
    )
    .unwrap();
    assert_eq!(command.program, dotnet);
    assert!(command.args.first().is_some_and(|arg| arg == "csharpier"));
}

#[test]
fn resolver_reports_missing_formatter_with_install_hint() {
    let tree = TempTree::new("missing");
    let empty_path = tree.root.join("empty-bin");
    fs::create_dir_all(&empty_path).unwrap();
    let empty_home = tree.root.join("empty-home");
    fs::create_dir_all(&empty_home).unwrap();
    let resolve_env = env(vec![empty_path], Some(empty_home));
    assert_eq!(resolve_program(&resolve_env, None), None);
    let error = resolve_command_in(&resolve_env, None, Path::new("/w/Program.cs")).unwrap_err();
    match error {
        FormatError::MissingFormatter { message } => {
            assert!(message.contains("CSharpier"), "{message}");
            assert!(
                message.contains("dotnet tool install -g csharpier"),
                "{message}"
            );
        }
        other => panic!("expected MissingFormatter, got {other:?}"),
    }
}

#[test]
fn resolved_command_targets_document_stdin_path() {
    let tree = TempTree::new("command");
    let path_dir = tree.root.join("bin");
    let launcher = tree.file("bin/csharpier");
    let document = Path::new("/w/src/Program.cs");
    let command = resolve_command_in(&env(vec![path_dir], None), None, document).unwrap();
    assert_eq!(command.program, launcher);
    assert_eq!(command.args, format_args(document, false));
    assert!(
        command
            .args
            .windows(2)
            .any(|pair| pair == ["--stdin-path", "/w/src/Program.cs"])
    );
}

// ---------------------------------------------------------------------------
// Runner
// ---------------------------------------------------------------------------

#[test]
fn runner_pipes_buffer_through_stdin_and_stdout() {
    let tree = TempTree::new("runner-pipe");
    let document = tree.root.join("Program.cs");
    let command = FormatCommand {
        program: fixture_script("default"),
        args: format_args(&document, false),
    };
    let input = "class A\n{\n\tint x;   \n}";
    let output = run_formatter(&command, &tree.root, input, Duration::from_secs(5)).unwrap();
    assert_eq!(output, "class A\n{\n    int x;\n}\n");
}

#[test]
fn runner_runs_in_document_directory() {
    let tree = TempTree::new("runner-cwd");
    let project = tree.root.join("project");
    fs::create_dir_all(&project).unwrap();
    let document = project.join("Program.cs");
    let command = FormatCommand {
        program: fixture_script("echo-cwd"),
        args: format_args(&document, false),
    };
    let output = run_formatter(&command, &project, "class A {}\n", Duration::from_secs(5)).unwrap();
    let expected = fs::canonicalize(&project).unwrap();
    assert_eq!(output.trim_end(), expected.to_string_lossy());
}

#[test]
fn runner_tolerates_child_closing_stdin_early() {
    let tree = TempTree::new("runner-early-close");
    let document = tree.root.join("Program.cs");
    let command = FormatCommand {
        program: fixture_script("echo-cwd"),
        args: format_args(&document, false),
    };
    let large_input = "x".repeat(1 << 20);
    let output = run_formatter(&command, &tree.root, &large_input, Duration::from_secs(5))
        .expect("a child that exits without reading stdin is still a normal exit");
    let expected = fs::canonicalize(&tree.root).unwrap();
    assert_eq!(output.trim_end(), expected.to_string_lossy());
}

#[test]
fn runner_reports_spawn_failure() {
    let tree = TempTree::new("runner-spawn");
    let missing = FormatCommand {
        program: PathBuf::from("/nonexistent/mink-csharpier"),
        args: Vec::new(),
    };
    let error =
        run_formatter(&missing, &tree.root, "class A {}", Duration::from_secs(1)).unwrap_err();
    match error {
        FormatError::SpawnFailed { message } => {
            assert!(message.contains("mink-csharpier"), "{message}");
            assert!(message.contains("Could not start"), "{message}");
        }
        other => panic!("expected SpawnFailed, got {other:?}"),
    }

    let missing_cwd = FormatCommand {
        program: fixture_script("default"),
        args: Vec::new(),
    };
    let error = run_formatter(
        &missing_cwd,
        &tree.root.join("no-such-directory"),
        "class A {}",
        Duration::from_secs(1),
    )
    .unwrap_err();
    assert!(
        matches!(error, FormatError::SpawnFailed { .. }),
        "{error:?}"
    );
}

#[test]
fn runner_reports_non_zero_exit_with_stderr() {
    let tree = TempTree::new("runner-fail");
    let command = FormatCommand {
        program: fixture_script("fail"),
        args: Vec::new(),
    };
    let error =
        run_formatter(&command, &tree.root, "class A {", Duration::from_secs(5)).unwrap_err();
    match error {
        FormatError::FormatterFailed {
            message,
            exit_code,
            stderr,
        } => {
            assert_eq!(exit_code, Some(2));
            assert!(stderr.contains("syntax errors"), "{stderr}");
            assert!(message.contains("syntax errors"), "{message}");
            assert!(message.contains("2"), "{message}");
        }
        other => panic!("expected FormatterFailed, got {other:?}"),
    }
}

#[cfg(unix)]
#[test]
fn runner_enforces_timeout_and_kills_child() {
    let tree = TempTree::new("runner-timeout");
    let document = tree.root.join("Program.cs");
    let command = FormatCommand {
        program: fixture_script("slow"),
        args: format_args(&document, false),
    };
    let started = Instant::now();
    let error = run_formatter(
        &command,
        &tree.root,
        "class A {}\n",
        Duration::from_millis(800),
    )
    .unwrap_err();
    let elapsed = started.elapsed();
    assert!(
        elapsed >= Duration::from_millis(700),
        "returned before the deadline: {elapsed:?}"
    );
    assert!(
        elapsed < Duration::from_secs(5),
        "timeout did not stop the formatter: {elapsed:?}"
    );
    match error {
        FormatError::Timeout {
            message,
            timeout_ms,
        } => {
            assert_eq!(timeout_ms, 800);
            assert!(message.contains("800"), "{message}");
        }
        other => panic!("expected Timeout, got {other:?}"),
    }

    let pid_path = tree.root.join("formatter.pid");
    let deadline = Instant::now() + Duration::from_secs(2);
    let pid = loop {
        if let Ok(pid) = fs::read_to_string(&pid_path) {
            break pid.trim().to_string();
        }
        assert!(
            Instant::now() < deadline,
            "slow fixture never wrote its pid"
        );
        std::thread::sleep(Duration::from_millis(10));
    };
    let status = std::process::Command::new("kill")
        .args(["-0", &pid])
        .output()
        .unwrap();
    assert!(
        !status.status.success(),
        "timed-out formatter process {pid} is still alive"
    );
}

#[test]
fn runner_rejects_invalid_utf8_output() {
    let tree = TempTree::new("runner-garbage");
    let command = FormatCommand {
        program: fixture_script("garbage"),
        args: Vec::new(),
    };
    let error =
        run_formatter(&command, &tree.root, "class A {}", Duration::from_secs(5)).unwrap_err();
    assert!(
        matches!(error, FormatError::InvalidOutput { .. }),
        "{error:?}"
    );
    assert!(error.to_string().contains("UTF-8"), "{error}");
}

#[test]
fn runner_bounds_runaway_output_instead_of_buffering_it() {
    let tree = TempTree::new("runner-big");
    let command = FormatCommand {
        program: fixture_script("big"),
        args: Vec::new(),
    };
    let error = run_formatter_bounded(
        &command,
        &tree.root,
        "class A {}",
        Duration::from_secs(5),
        64,
    )
    .unwrap_err();
    assert!(
        matches!(error, FormatError::OutputTooLarge { limit: 64, .. }),
        "{error:?}"
    );
    assert!(error.to_string().contains("64 bytes"), "{error}");
}

#[test]
fn runner_streams_large_input_without_blocking() {
    let tree = TempTree::new("runner-large");
    let document = tree.root.join("Program.cs");
    let command = FormatCommand {
        program: fixture_script("default"),
        args: format_args(&document, false),
    };
    let input = "\tint value;   \n".repeat(10_000);
    let output = run_formatter(&command, &tree.root, &input, Duration::from_secs(10)).unwrap();
    assert_eq!(output, "    int value;\n".repeat(10_000));
}

// ---------------------------------------------------------------------------
// Diff
// ---------------------------------------------------------------------------

#[test]
fn identical_text_is_a_noop() {
    let text = "class A\n{\n    int x;\n}\n";
    assert_eq!(
        compute_format_result(text, text),
        FormatResult {
            edits: Vec::new(),
            changed: false,
        }
    );
}

#[test]
fn diff_computes_minimal_line_hunks() {
    let old = "class A\n{\n    int x;\n    int y;\n    int z;\n}\n";
    let new = "class A\n{\n    int x;\n    int y = 1;\n    int z;\n}\n";
    let result = compute_format_result(old, new);
    assert!(result.changed);
    assert_eq!(
        result.edits,
        vec![TextEdit {
            range: Range::new(Position::new(3, 0), Position::new(4, 0)),
            new_text: "    int y = 1;\n".to_string(),
        }]
    );
    assert_eq!(apply_edits(old, &result.edits), new);

    let two_hunks = "a\nb\nc\nd\ne\n";
    let two_hunks_new = "a\nB\nc\nd\nE\n";
    let result = compute_format_result(two_hunks, two_hunks_new);
    assert!(result.changed);
    assert_eq!(result.edits.len(), 2);
    assert_eq!(
        result.edits[0],
        TextEdit {
            range: Range::new(Position::new(1, 0), Position::new(2, 0)),
            new_text: "B\n".to_string(),
        }
    );
    assert_eq!(
        result.edits[1],
        TextEdit {
            range: Range::new(Position::new(4, 0), Position::new(5, 0)),
            new_text: "E\n".to_string(),
        }
    );
    assert_eq!(apply_edits(two_hunks, &result.edits), two_hunks_new);
}

#[test]
fn diff_handles_insertions_deletions_and_trailing_newlines() {
    let insertion = compute_format_result("a\nc\n", "a\nb\nc\n");
    assert!(insertion.changed);
    assert_eq!(
        insertion.edits,
        vec![TextEdit {
            range: Range::new(Position::new(1, 0), Position::new(1, 0)),
            new_text: "b\n".to_string(),
        }]
    );

    let deletion = compute_format_result("a\nb\nc\n", "a\nc\n");
    assert!(deletion.changed);
    assert_eq!(
        deletion.edits,
        vec![TextEdit {
            range: Range::new(Position::new(1, 0), Position::new(2, 0)),
            new_text: String::new(),
        }]
    );

    let no_final_newline = compute_format_result("a\n", "a");
    assert!(no_final_newline.changed);
    assert_eq!(
        no_final_newline.edits,
        vec![TextEdit {
            range: Range::new(Position::new(0, 0), Position::new(1, 0)),
            new_text: "a".to_string(),
        }]
    );

    let from_empty = compute_format_result("", "a\n");
    assert_eq!(
        from_empty.edits,
        vec![TextEdit {
            range: Range::new(Position::new(0, 0), Position::new(0, 0)),
            new_text: "a\n".to_string(),
        }]
    );

    let to_empty = compute_format_result("a\n", "");
    assert_eq!(
        to_empty.edits,
        vec![TextEdit {
            range: Range::new(Position::new(0, 0), Position::new(1, 0)),
            new_text: String::new(),
        }]
    );

    assert_eq!(apply_edits("a\n", &no_final_newline.edits), "a");
    assert_eq!(apply_edits("", &from_empty.edits), "a\n");
    assert_eq!(apply_edits("a\n", &to_empty.edits), "");
}

#[test]
fn diff_uses_utf16_positions_for_end_of_buffer_edits() {
    let old = "// 😀";
    let new = "// 😀!\n";
    let result = compute_format_result(old, new);
    let expected_end = old.encode_utf16().count() as u32;
    assert_eq!(expected_end, 5);
    assert_eq!(
        result.edits,
        vec![TextEdit {
            range: Range::new(Position::new(0, 0), Position::new(0, expected_end)),
            new_text: new.to_string(),
        }]
    );
    assert_eq!(apply_edits(old, &result.edits), new);
}

#[test]
fn diff_handles_crlf_and_line_ending_changes() {
    let same = compute_format_result("a\r\nb\r\n", "a\r\nb\r\n");
    assert!(!same.changed);
    assert!(same.edits.is_empty());

    let changed = compute_format_result("a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n");
    assert_eq!(
        changed.edits,
        vec![TextEdit {
            range: Range::new(Position::new(1, 0), Position::new(2, 0)),
            new_text: "B\r\n".to_string(),
        }]
    );

    let last_line = compute_format_result("a\r\nb", "a\r\nB");
    assert_eq!(
        last_line.edits,
        vec![TextEdit {
            range: Range::new(Position::new(1, 0), Position::new(1, 1)),
            new_text: "B".to_string(),
        }]
    );

    let endings = compute_format_result("a\nb\n", "a\r\nb\r\n");
    assert_eq!(endings.edits.len(), 1);
    assert_eq!(apply_edits("a\nb\n", &endings.edits), "a\r\nb\r\n");
}

#[test]
fn diff_is_minimal_against_reference_lcs() {
    let alphabet = ["a\n", "b\n", "c\n", "{\n", "}\n", "\tif\n", "    if\n"];
    let mut state = 0x5eed_u64;
    let mut next = move || {
        state = state
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        (state >> 33) as usize
    };
    for case in 0..48 {
        let old_len = next() % 10;
        let new_len = next() % 10;
        let mut old = String::new();
        for _ in 0..old_len {
            old.push_str(alphabet[next() % alphabet.len()]);
        }
        let mut new = String::new();
        for _ in 0..new_len {
            new.push_str(alphabet[next() % alphabet.len()]);
        }
        let result = compute_format_result(&old, &new);
        assert_eq!(result.changed, old != new, "case {case}");
        assert_eq!(apply_edits(&old, &result.edits), new, "case {case}");

        let old_tokens = line_tokens(&old);
        let new_tokens = line_tokens(&new);
        let minimal =
            old_tokens.len() + new_tokens.len() - 2 * lcs_length(&old_tokens, &new_tokens);
        let mut actual = 0usize;
        for edit in &result.edits {
            let start = byte_offset(&old, edit.range.start);
            let end = byte_offset(&old, edit.range.end);
            actual += line_tokens(&old[start..end]).len() + line_tokens(&edit.new_text).len();
        }
        assert_eq!(actual, minimal, "case {case}: old={old:?} new={new:?}");
    }
}

// ---------------------------------------------------------------------------
// Formatting the active buffer (no disk writes, document context, staleness)
// ---------------------------------------------------------------------------

#[test]
fn format_text_formats_unsaved_buffer_without_disk_write() {
    let tree = TempTree::new("unsaved");
    let document = tree.root.join("Program.cs");
    fs::write(&document, "class Disk { }\n").unwrap();
    let unsaved = "class A\n{\n\tint x;   \n}";
    let result = block_on(format_text(
        &document,
        unsaved,
        Some(&fixture_dir("default")),
        Duration::from_secs(5),
    ))
    .unwrap();
    assert!(result.changed);
    assert_eq!(
        apply_edits(unsaved, &result.edits),
        "class A\n{\n    int x;\n}\n"
    );
    assert_eq!(result.edits.len(), 1);
    assert_eq!(fs::read_to_string(&document).unwrap(), "class Disk { }\n");
}

#[test]
fn format_text_is_noop_for_already_formatted_buffer() {
    let tree = TempTree::new("noop");
    let document = tree.root.join("Program.cs");
    let canonical = "class A\n{\n    int x;\n}\n";
    let result = block_on(format_text(
        &document,
        canonical,
        Some(&fixture_dir("default")),
        Duration::from_secs(5),
    ))
    .unwrap();
    assert_eq!(
        result,
        FormatResult {
            edits: Vec::new(),
            changed: false,
        }
    );
}

#[test]
fn format_text_applies_document_directory_context() {
    let tree = TempTree::new("context");
    let nested = tree.root.join("project/Views");
    fs::create_dir_all(&nested).unwrap();
    let document = nested.join("Program.cs");
    let result = block_on(format_text(
        &document,
        "placeholder",
        Some(&fixture_dir("echo-cwd")),
        Duration::from_secs(5),
    ))
    .unwrap();
    let formatted = apply_edits("placeholder", &result.edits);
    let expected = fs::canonicalize(&nested).unwrap();
    assert_eq!(formatted.trim_end(), expected.to_string_lossy());
}

#[test]
fn format_snapshot_returns_edits_when_version_is_current() {
    let tree = TempTree::new("snapshot-current");
    let document = tree.root.join("Program.cs");
    let calls = Cell::new(0);
    let result = block_on(format_snapshot(
        &document,
        "class A{}",
        5,
        || {
            calls.set(calls.get() + 1);
            Some(5)
        },
        Some(&fixture_dir("default")),
        Duration::from_secs(5),
    ))
    .unwrap();
    assert_eq!(calls.get(), 1);
    assert!(result.changed);
    assert_eq!(apply_edits("class A{}", &result.edits), "class A{}\n");
}

#[test]
fn format_snapshot_rejects_edits_when_version_changed_or_document_closed() {
    let tree = TempTree::new("snapshot-stale");
    let document = tree.root.join("Program.cs");
    let calls = Cell::new(0);
    let error = block_on(format_snapshot(
        &document,
        "class A{}",
        5,
        || {
            calls.set(calls.get() + 1);
            Some(6)
        },
        Some(&fixture_dir("default")),
        Duration::from_secs(5),
    ))
    .unwrap_err();
    assert_eq!(calls.get(), 1);
    match error {
        FormatError::StaleDocument { message } => {
            assert!(message.contains("changed while formatting"), "{message}");
            assert!(message.contains("version 5"), "{message}");
            assert!(message.contains("version 6"), "{message}");
        }
        other => panic!("expected StaleDocument, got {other:?}"),
    }

    let error = block_on(format_snapshot(
        &document,
        "class A{}",
        5,
        || None,
        Some(&fixture_dir("default")),
        Duration::from_secs(5),
    ))
    .unwrap_err();
    match error {
        FormatError::StaleDocument { message } => {
            assert!(message.contains("closed while formatting"), "{message}");
        }
        other => panic!("expected StaleDocument, got {other:?}"),
    }
}

#[test]
fn format_snapshot_propagates_formatter_failure_without_stale_check() {
    let tree = TempTree::new("snapshot-fail");
    let document = tree.root.join("Program.cs");
    let calls = Cell::new(0);
    let error = block_on(format_snapshot(
        &document,
        "class A {",
        1,
        || {
            calls.set(calls.get() + 1);
            Some(1)
        },
        Some(&fixture_dir("fail")),
        Duration::from_secs(5),
    ))
    .unwrap_err();
    assert!(
        matches!(error, FormatError::FormatterFailed { .. }),
        "{error:?}"
    );
    assert_eq!(calls.get(), 0);
}

#[test]
fn format_errors_display_and_convert_to_lsp_errors() {
    assert!(DEFAULT_FORMAT_TIMEOUT >= Duration::from_secs(5));

    let cases = [
        (
            FormatError::MissingFormatter {
                message: "missing formatter".to_string(),
            },
            "missing formatter",
            true,
        ),
        (
            FormatError::SpawnFailed {
                message: "spawn failed".to_string(),
            },
            "spawn failed",
            true,
        ),
        (
            FormatError::Timeout {
                message: "timed out".to_string(),
                timeout_ms: 150,
            },
            "timed out",
            false,
        ),
        (
            FormatError::FormatterFailed {
                message: "exited 2: syntax errors".to_string(),
                exit_code: Some(2),
                stderr: "syntax errors".to_string(),
            },
            "exited 2: syntax errors",
            false,
        ),
        (
            FormatError::InvalidOutput {
                message: "invalid UTF-8".to_string(),
            },
            "invalid UTF-8",
            false,
        ),
        (
            FormatError::StaleDocument {
                message: "changed while formatting".to_string(),
            },
            "changed while formatting",
            false,
        ),
    ];
    for (error, expected, unavailable) in cases {
        assert_eq!(error.to_string(), expected);
        let lsp: LspError = error.into();
        assert_eq!(lsp.to_string(), expected);
        if unavailable {
            assert!(matches!(lsp, LspError::Unavailable { .. }), "{lsp:?}");
        } else {
            assert!(matches!(lsp, LspError::RequestFailed { .. }), "{lsp:?}");
        }
    }
}

#[test]
fn large_reformat_uses_one_exact_edit() {
    let old = "😀\r\n".to_owned() + &"a\nkeep\n".repeat(2200) + "tail";
    let new = "😀\r\n".to_owned() + &"b\nkeep\n".repeat(2200) + "tail";
    let result = compute_format_result(&old, &new);
    assert_eq!(result.edits.len(), 1);
    assert_eq!(apply_edits(&old, &result.edits), new);
}

#[cfg(unix)]
#[test]
fn successful_process_cannot_silently_erase_source() {
    let command = FormatCommand { program: "/usr/bin/true".into(), args: vec![] };
    let result = run_formatter(&command, Path::new("/"), "class A {}", Duration::from_secs(5));
    assert!(matches!(result, Err(FormatError::InvalidOutput { .. })));
}
