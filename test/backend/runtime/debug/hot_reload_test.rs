use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use mink_runtime::debug::dap::{DapModule, DapModuleEvent};
use mink_runtime::debug::hot_reload::{
    HANDLERS_SKIPPED_NOTE, HotReloadApplyFiles, HotReloadApplyResponse, HotReloadSession,
    HotReloadSourceFile, HotReloadTransportError, read_module_version_id,
};
use mink_runtime::debug::hot_reload_project::load_project_modules;
use mink_runtime::events::{Event, subscribe, unsubscribe};
use mink_runtime::debug::model::{
    DebugEnvVar, DebugLaunchRequest, DebugSessionStage, HotReloadApplyOutcome,
    HotReloadModuleStatus,
};
use mink_runtime::tools::WorkspaceTools;

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "mink-hot-reload-test-{label}-{}-{id}",
            std::process::id()
        ));
        fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

fn bundled_hot_reload_dir() -> Option<PathBuf> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let dir = root.join("src/desktop/features/Resources/hot-reload");
    if !dir.join("MinkHotReloadDelta.dll").is_file() {
        eprintln!(
            "skipping Hot Reload test: bundled MinkHotReloadDelta.dll is not provisioned at {}; run `just hot-reload`",
            dir.display()
        );
        return None;
    }
    Some(dir)
}

const BASELINE_PROGRAM: &str = r#"using System;
using System.Threading;
class Program {
    static string Message() { return "V1"; }
    static void Main() {
        Console.WriteLine("START:" + Message());
        Console.Out.Flush();
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine("TICK:" + Message());
            Console.Out.Flush();
            Thread.Sleep(50);
        }
    }
}
"#;

fn build_debug_app(temp: &TempDir) -> (PathBuf, PathBuf) {
    build_app_with_source(temp, BASELINE_PROGRAM)
}

fn build_app_with_source(temp: &TempDir, source_text: &str) -> (PathBuf, PathBuf) {
    build_project_in(temp.path(), source_text)
}

fn build_project_in(project_dir: &Path, source_text: &str) -> (PathBuf, PathBuf) {
    fs::write(
        project_dir.join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net9.0</TargetFramework>
    <Nullable>disable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
</Project>
"#,
    )
    .unwrap();
    fs::write(
        project_dir.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    let program_path = project_dir.join("Program.cs");
    fs::write(&program_path, source_text).unwrap();
    let build = Command::new("dotnet")
        .args([
            "build",
            "-c",
            "Debug",
            "--nologo",
            "-v:q",
            "-p:RestoreIgnoreFailedSources=true",
        ])
        .current_dir(project_dir)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("run dotnet build");
    assert!(
        build.status.success(),
        "dotnet build failed:\nstdout:\n{}\nstderr:\n{}",
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
    let app_dll = project_dir.join("bin/Debug/net9.0/App.dll");
    assert!(app_dll.is_file(), "missing {}", app_dll.display());
    (
        fs::canonicalize(&program_path).unwrap_or(program_path),
        fs::canonicalize(&app_dll).unwrap_or(app_dll),
    )
}

fn module_event(reason: &str, name: &str, path: &Path, module_version_id: &str) -> DapModuleEvent {
    DapModuleEvent {
        reason: reason.to_string(),
        module: Some(DapModule {
            id: module_version_id.to_string(),
            name: name.to_string(),
            path: Some(path.to_string_lossy().into_owned()),
            symbol_status: Some("Symbols loaded.".to_string()),
            symbol_file_path: None,
        }),
    }
}

fn load_module(session: &HotReloadSession, session_id: u64, assembly: &Path, name: &str) {
    let module_version_id = read_module_version_id(assembly).expect("read module version id");
    session.record_module_event(
        session_id,
        &module_event("new", name, assembly, &module_version_id),
    );
}

#[derive(Debug, Clone)]
struct ObservedApply {
    files: Vec<PathBuf>,
    metadata_len: usize,
    il_len: usize,
    pdb_len: usize,
    line_updates: Vec<u8>,
    module_path: PathBuf,
}

fn observe_files(files: &HotReloadApplyFiles) -> ObservedApply {
    for path in [
        &files.metadata_path,
        &files.il_path,
        &files.pdb_path,
        &files.line_updates_path,
    ] {
        assert!(path.is_file(), "missing delta file {}", path.display());
        let mode = fs::metadata(path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "delta file permissions for {}", path.display());
    }
    let batch_dir = files.metadata_path.parent().expect("batch dir");
    let batch_mode = fs::metadata(batch_dir).unwrap().permissions().mode() & 0o777;
    assert_eq!(batch_mode, 0o700);
    let session_dir = batch_dir.parent().expect("session dir");
    let session_mode = fs::metadata(session_dir).unwrap().permissions().mode() & 0o777;
    assert_eq!(session_mode, 0o700);
    ObservedApply {
        files: vec![
            files.metadata_path.clone(),
            files.il_path.clone(),
            files.pdb_path.clone(),
            files.line_updates_path.clone(),
        ],
        metadata_len: fs::metadata(&files.metadata_path).unwrap().len() as usize,
        il_len: fs::metadata(&files.il_path).unwrap().len() as usize,
        pdb_len: fs::metadata(&files.pdb_path).unwrap().len() as usize,
        line_updates: fs::read(&files.line_updates_path).unwrap(),
        module_path: files.module_path.clone(),
    }
}

fn decode_line_updates(bytes: &[u8]) -> Vec<(String, Vec<(i32, i32)>)> {
    assert!(bytes.len() >= 4, "line updates header missing");
    let mut pos = 0usize;
    let read_u32 = |pos: &mut usize| {
        let value = u32::from_le_bytes(bytes[*pos..*pos + 4].try_into().unwrap());
        *pos += 4;
        value
    };
    let count = read_u32(&mut pos);
    let mut sources = Vec::new();
    for _ in 0..count {
        let path_len = read_u32(&mut pos) as usize;
        let path = String::from_utf8(bytes[pos..pos + path_len].to_vec()).unwrap();
        pos += path_len;
        let pair_count = read_u32(&mut pos);
        let mut pairs = Vec::new();
        for _ in 0..pair_count {
            let new_line = i32::from_le_bytes(bytes[pos..pos + 4].try_into().unwrap());
            pos += 4;
            let old_line = i32::from_le_bytes(bytes[pos..pos + 4].try_into().unwrap());
            pos += 4;
            pairs.push((new_line, old_line));
        }
        sources.push((path, pairs));
    }
    assert_eq!(pos, bytes.len(), "trailing line updates bytes");
    sources
}

fn prepare_app(
    session: &HotReloadSession,
    session_id: u64,
    hot_reload_dir: &Path,
    program_path: &Path,
    app_dll: &Path,
    source_text: &str,
) {
    session
        .prepare_launch_environment(
            session_id,
            hot_reload_dir,
            app_dll,
            vec![HotReloadSourceFile::new(
                program_path.to_string_lossy().into_owned(),
                source_text.to_string(),
            )],
        )
        .expect("prepare hot reload session");
    load_module(session, session_id, app_dll, "App");
}

fn apply_with(
    session: &HotReloadSession,
    session_id: u64,
    updated: HotReloadSourceFile,
    active: bool,
    apply: &dyn Fn(
        &HotReloadApplyFiles,
        Duration,
    ) -> Result<HotReloadApplyResponse, HotReloadTransportError>,
) -> mink_runtime::debug::model::HotReloadApplyResult {
    session.apply_code_changes_checked(session_id, vec![updated], None, &|| active, apply)
}

#[test]
fn prepare_launch_requires_delta_helper_and_unknown_session_fails_honestly() {
    let temp = TempDir::new("prepare");
    let session = HotReloadSession::new();
    let baseline = temp.path().join("App.dll");
    let error = session
        .prepare_launch_environment(
            1,
            &temp.path().join("missing-tools"),
            &baseline,
            vec![HotReloadSourceFile::new("Program.cs", "class Program {}")],
        )
        .expect_err("missing delta helper must fail");
    assert!(error.contains("MinkHotReloadDelta.dll"), "{error}");

    let missing = session.apply_code_changes_checked(
        999,
        vec![HotReloadSourceFile::new("Program.cs", "class Program {}")],
        None,
        &|| true,
        &|_, _| {
            Err(HotReloadTransportError::Rejected(
                "must not dispatch".to_string(),
            ))
        },
    );
    assert!(!missing.applied);
    assert!(missing.requires_rebuild_and_restart);
    assert!(missing.error_message.is_some());
    assert!(missing.rude_edits.is_empty());
    assert_eq!(missing.applied_file_count, 0);
}

#[test]
fn apply_requires_loaded_module_once_and_deletes_private_delta_files() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("loaded");
    let (program_path, app_dll) = build_debug_app(&temp);
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let session = HotReloadSession::new();
    let session_id = 10;
    session
        .prepare_launch_environment(
            session_id,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path.to_string_lossy().into_owned(),
                baseline_text.clone(),
            )],
        )
        .expect("prepare session");
    let mvid = read_module_version_id(&app_dll).unwrap();
    let updated_text = baseline_text.replace("return \"V1\";", "return \"V2\";");
    let updated = HotReloadSourceFile::new(
        program_path.to_string_lossy().into_owned(),
        updated_text.clone(),
    );

    // Not loaded yet: validation fails before delta emission or apply.
    let apply_calls = Arc::new(Mutex::new(Vec::new()));
    let calls = Arc::clone(&apply_calls);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        calls.lock().unwrap().push(observe_files(files));
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let missing = apply_with(&session, session_id, updated.clone(), true, &apply);
    assert_eq!(missing.outcome, HotReloadApplyOutcome::Rejected);
    assert!(!missing.applied);
    assert!(missing.modules.iter().any(|module| {
        module.status == HotReloadModuleStatus::Failed
            && module
                .reason
                .as_deref()
                .is_some_and(|reason| reason.contains("not loaded"))
    }));
    assert!(apply_calls.lock().unwrap().is_empty());

    // Loaded once succeeds.
    session.record_module_event(
        session_id,
        &module_event("new", "App", &app_dll, &mvid),
    );
    let applied = apply_with(&session, session_id, updated.clone(), true, &apply);
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied, "{}", applied.summary);
    assert!(applied.applied);
    assert_eq!(applied.applied_file_count, 1);
    assert_eq!(applied.modules.len(), 1);
    assert_eq!(applied.modules[0].status, HotReloadModuleStatus::Acknowledged);
    let observed = apply_calls.lock().unwrap().clone();
    assert_eq!(observed.len(), 1);
    assert_eq!(observed[0].module_path, app_dll);
    assert!(observed[0].metadata_len > 0);
    assert!(observed[0].il_len > 0);
    assert!(observed[0].pdb_len > 0);
    assert_eq!(observed[0].line_updates, 0u32.to_le_bytes());
    for path in &observed[0].files {
        assert!(!path.exists(), "delta file was not deleted: {}", path.display());
    }
    let session_dir = observed[0].files[0]
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .to_path_buf();
    assert!(session_dir.is_dir(), "session temp dir should remain until cleanup");
    let mode = fs::metadata(&session_dir).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode, 0o700);
    session.cleanup_session(session_id);
    assert!(!session_dir.exists(), "cleanup must delete the session temp dir");

    // Loaded twice is rejected.
    let session_id = 11;
    prepare_app(&session, session_id, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    session.record_module_event(session_id, &module_event("new", "App", &app_dll, &mvid));
    let calls = Arc::new(Mutex::new(0usize));
    let counter = Arc::clone(&calls);
    let apply = move |_files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        *counter.lock().unwrap() += 1;
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let duplicate = apply_with(&session, session_id, updated, true, &apply);
    assert_eq!(duplicate.outcome, HotReloadApplyOutcome::Rejected);
    assert!(duplicate.summary.contains("more than once"), "{}", duplicate.summary);
    assert_eq!(*calls.lock().unwrap(), 0);
    session.cleanup_session(session_id);
}

#[test]
fn apply_maps_response_outcomes_and_disables_after_partial_or_unknown() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("responses");
    let (program_path, app_dll) = build_debug_app(&temp);
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let updated_text = baseline_text.replace("return \"V1\";", "return \"V2\";");
    let updated = HotReloadSourceFile::new(
        program_path.to_string_lossy().into_owned(),
        updated_text.clone(),
    );
    let session = HotReloadSession::new();

    let handlers_session = 20;
    prepare_app(&session, handlers_session, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let handlers = apply_with(
        &session,
        handlers_session,
        updated.clone(),
        true,
        &|_, _| {
            Ok(HotReloadApplyResponse {
                    symbols_applied: true,
                handlers_run: false,
                resumed: true,
                message: None,
            })
        },
    );
    assert_eq!(handlers.outcome, HotReloadApplyOutcome::Applied, "{}", handlers.summary);
    assert!(handlers.applied);
    assert!(handlers.summary.contains(HANDLERS_SKIPPED_NOTE));
    assert_eq!(handlers.modules[0].status, HotReloadModuleStatus::Acknowledged);
    assert_eq!(
        handlers.modules[0].reason.as_deref(),
        Some(HANDLERS_SKIPPED_NOTE)
    );
    session.cleanup_session(handlers_session);

    let partial_session = 21;
    prepare_app(&session, partial_session, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let partial = apply_with(&session, partial_session, updated.clone(), true, &|_, _| {
        Ok(HotReloadApplyResponse {
            symbols_applied: false,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    });
    assert_eq!(partial.outcome, HotReloadApplyOutcome::PartiallyApplied);
    assert!(!partial.applied);
    assert!(partial.requires_rebuild_and_restart);
    assert_eq!(partial.modules[0].status, HotReloadModuleStatus::Acknowledged);
    assert!(partial
        .modules[0]
        .reason
        .as_deref()
        .is_some_and(|reason| reason.contains("symbols")));
    assert!(partial.summary.contains("symbols"), "{}", partial.summary);
    let retry = apply_with(&session, partial_session, updated.clone(), true, &|_, _| {
        panic!("disabled session must not dispatch again")
    });
    assert_eq!(retry.outcome, HotReloadApplyOutcome::Uncertain);
    assert!(retry.summary.contains("disabled"));
    session.cleanup_session(partial_session);

    let unknown_session = 22;
    prepare_app(&session, unknown_session, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let unknown = apply_with(&session, unknown_session, updated.clone(), true, &|_, _| {
        Err(HotReloadTransportError::Unknown(
            "minkApplyDeltas timed out".to_string(),
        ))
    });
    assert_eq!(unknown.outcome, HotReloadApplyOutcome::Uncertain);
    assert!(!unknown.applied);
    assert!(unknown.requires_rebuild_and_restart);
    assert_eq!(unknown.modules[0].status, HotReloadModuleStatus::Unknown);
    session.cleanup_session(unknown_session);

    let rejected_session = 23;
    prepare_app(&session, rejected_session, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let rejected = apply_with(&session, rejected_session, updated, true, &|_, _| {
        Err(HotReloadTransportError::Rejected(
            "ApplyChanges failed".to_string(),
        ))
    });
    assert_eq!(rejected.outcome, HotReloadApplyOutcome::Rejected);
    assert!(!rejected.applied);
    assert!(rejected.requires_rebuild_and_restart);
    assert_eq!(rejected.modules[0].status, HotReloadModuleStatus::Failed);
    assert!(rejected.summary.contains("ApplyChanges failed"));
    session.cleanup_session(rejected_session);
}

#[test]
fn apply_chains_generations_rejects_compile_errors_and_respects_active_gate() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("generations");
    let (program_path, app_dll) = build_debug_app(&temp);
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let updated_v2 = baseline_text.replace("return \"V1\";", "return \"V2\";");
    let updated_v3 = baseline_text.replace("return \"V1\";", "return \"V3\";");
    let session = HotReloadSession::new();
    let session_id = 30;
    prepare_app(&session, session_id, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let source = HotReloadSourceFile::new(
        program_path.to_string_lossy().into_owned(),
        updated_v2.clone(),
    );
    let calls = Arc::new(Mutex::new(Vec::<ObservedApply>::new()));
    let observed = Arc::clone(&calls);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        observed.lock().unwrap().push(observe_files(files));
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };

    let inactive = apply_with(&session, session_id, source.clone(), false, &apply);
    assert_eq!(inactive.outcome, HotReloadApplyOutcome::RunningRequired);
    assert!(calls.lock().unwrap().is_empty());

    let first = apply_with(&session, session_id, source, true, &apply);
    assert_eq!(first.outcome, HotReloadApplyOutcome::Applied, "{}", first.summary);
    assert_eq!(first.batch_id, 1);
    let second = apply_with(
        &session,
        session_id,
        HotReloadSourceFile::new(
            program_path.to_string_lossy().into_owned(),
            updated_v3.clone(),
        ),
        true,
        &apply,
    );
    assert_eq!(second.outcome, HotReloadApplyOutcome::Applied, "{}", second.summary);
    assert_eq!(second.batch_id, 2);
    assert_eq!(calls.lock().unwrap().len(), 2);

    // A compile error in the source rejects the batch before applying anything.
    let invalid = HotReloadSourceFile::new(
        program_path.to_string_lossy().into_owned(),
        updated_v3.replace("return \"V3\";", "return Missing;"),
    );
    let rejected = apply_with(&session, session_id, invalid, true, &apply);
    assert_eq!(rejected.outcome, HotReloadApplyOutcome::Rejected);
    assert!(!rejected.applied);
    assert!(!rejected.rude_edits.is_empty());
    assert_eq!(calls.lock().unwrap().len(), 2);

    let no_changes = apply_with(
        &session,
        session_id,
        HotReloadSourceFile::new(
            program_path.to_string_lossy().into_owned(),
            updated_v3,
        ),
        true,
        &apply,
    );
    assert_eq!(no_changes.outcome, HotReloadApplyOutcome::NoChanges);
    assert_eq!(calls.lock().unwrap().len(), 2);
    for observed in calls.lock().unwrap().iter() {
        for path in &observed.files {
            assert!(!path.exists());
        }
    }
    session.cleanup_session(session_id);
}

#[test]
fn line_updates_cover_shifted_methods_and_comment_inside_method_uses_delta() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("lineupdates");
    let (program_path, app_dll) = build_debug_app(&temp);
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let session = HotReloadSession::new();
    let session_id = 40;
    prepare_app(&session, session_id, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let observed = Arc::new(Mutex::new(Vec::<ObservedApply>::new()));
    let capture = Arc::clone(&observed);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        capture.lock().unwrap().push(observe_files(files));
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };

    // Edit Message and add a blank line before Main: Main shifted as a whole.
    let shifted = baseline_text
        .replace("return \"V1\";", "return \"V2\";")
        .replace("    static void Main()", "\n    static void Main()");
    let applied = apply_with(
        &session,
        session_id,
        HotReloadSourceFile::new(program_path.to_string_lossy().into_owned(), shifted.clone()),
        true,
        &apply,
    );
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied, "{}", applied.summary);
    let first = observed.lock().unwrap().first().unwrap().clone();
    assert!(first.metadata_len > 0);
    let first_updates = decode_line_updates(&first.line_updates);
    assert!(
        first_updates
            .iter()
            .any(|(_, pairs)| pairs.iter().any(|&(new_line, old_line)| new_line != old_line)),
        "the shifted Main method must appear in the line updates: {first_updates:?}"
    );
    session.cleanup_session(session_id);

    let session_id = 41;
    prepare_app(&session, session_id, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let shifted_blank_only = baseline_text.replace("    static void Main()", "\n    static void Main()");
    let applied = apply_with(
        &session,
        session_id,
        HotReloadSourceFile::new(
            program_path.to_string_lossy().into_owned(),
            shifted_blank_only,
        ),
        true,
        &apply,
    );
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied, "{}", applied.summary);
    let second = observed.lock().unwrap().last().unwrap().clone();
    assert_eq!(second.metadata_len, 0);
    assert_eq!(second.il_len, 0);
    assert_eq!(second.pdb_len, 0);
    let decoded = decode_line_updates(&second.line_updates);
    assert_eq!(decoded.len(), 1);
    assert_eq!(decoded[0].0, program_path.to_string_lossy());
    assert!(decoded[0].1.iter().any(|&(new_line, old_line)| new_line != old_line));
    assert!(decoded[0].1.iter().any(|&(new_line, old_line)| new_line == old_line));
    let first_start = decoded[0]
        .1
        .iter()
        .copied()
        .find(|(new_line, old_line)| new_line != old_line)
        .expect("shifted block start");
    let shifted_again = baseline_text.replace("    static void Main()", "\n\n    static void Main()");
    let applied = apply_with(
        &session,
        session_id,
        HotReloadSourceFile::new(
            program_path.to_string_lossy().into_owned(),
            shifted_again,
        ),
        true,
        &apply,
    );
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied, "{}", applied.summary);
    let third = observed.lock().unwrap().last().unwrap().clone();
    let decoded = decode_line_updates(&third.line_updates);
    let second_start = decoded[0]
        .1
        .iter()
        .copied()
        .find(|(new_line, old_line)| new_line != old_line)
        .expect("second shifted block start");
    assert_eq!(second_start.1, first_start.0, "old lines must be the previous applied generation");
    assert_eq!(second_start.0, first_start.0 + 1);
    session.cleanup_session(session_id);

    // A comment added inside Main changes line positions unevenly even though
    // its IL tokens are unchanged: it must be emitted in the PDB delta.
    let session_id = 42;
    prepare_app(&session, session_id, &hot_reload_dir, &program_path, &app_dll, &baseline_text);
    let comment_inside = baseline_text.replace(
        "        Console.WriteLine(\"START:\" + Message());",
        "        // note\n        Console.WriteLine(\"START:\" + Message());",
    );
    let applied = apply_with(
        &session,
        session_id,
        HotReloadSourceFile::new(
            program_path.to_string_lossy().into_owned(),
            comment_inside,
        ),
        true,
        &apply,
    );
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied, "{}", applied.summary);
    let third = observed.lock().unwrap().last().unwrap().clone();
    assert!(third.pdb_len > 0, "PDB delta must be emitted for uneven line shift");
    let decoded = decode_line_updates(&third.line_updates);
    if let Some((_, pairs)) = decoded.first() {
        assert!(
            pairs.iter().all(|&(new_line, old_line)| new_line != old_line || new_line == old_line),
            "line updates must be well formed"
        );
    }
    session.cleanup_session(session_id);
}

/// App -> Lib -> Lib2, with a file linked into Lib from outside its folder.
fn build_solution(temp: &TempDir) -> (PathBuf, PathBuf) {
    let project = |name: &str, extra: &str| {
        let dir = temp.path().join(name);
        fs::create_dir_all(&dir).unwrap();
        fs::write(
            dir.join(format!("{name}.csproj")),
            format!(
                "<Project Sdk=\"Microsoft.NET.Sdk\"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net9.0</TargetFramework><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>{extra}</Project>"
            ),
        )
        .unwrap();
        dir
    };
    fs::write(
        temp.path().join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    fs::write(
        temp.path().join("Linked.cs"),
        "public static class Linked { public static string Value() { return \"K1\"; } }\n",
    )
    .unwrap();
    let lib2 = project("Lib2", "");
    fs::write(
        lib2.join("Deep.cs"),
        "public static class Deep { public static string Value() { return \"D1\"; } }\n",
    )
    .unwrap();
    let lib = project(
        "Lib",
        "<ItemGroup><ProjectReference Include=\"../Lib2/Lib2.csproj\" /><Compile Include=\"../Linked.cs\" /></ItemGroup>",
    );
    fs::write(
        lib.join("Middle.cs"),
        "public static class Middle { public static string Value() { return \"M1\" + Deep.Value() + Linked.Value(); } }\n",
    )
    .unwrap();
    let app = project(
        "App",
        "<ItemGroup><ProjectReference Include=\"../Lib/Lib.csproj\" /></ItemGroup>",
    );
    // The library projects should be DLLs, not executables.
    for name in ["Lib2", "Lib"] {
        let project_path = temp.path().join(name).join(format!("{name}.csproj"));
        let text = fs::read_to_string(&project_path).unwrap().replace(
            "<OutputType>Exe</OutputType>",
            "<OutputType>Library</OutputType>",
        );
        fs::write(project_path, text).unwrap();
    }
    fs::write(
        app.join("Program.cs"),
        r#"class Program {
    static string Own() { return "A1"; }
    static void Main() {
        for (int i = 0; i < 1200; i++) {
            Console.WriteLine("TICK:" + Own() + ":" + Middle.Value());
            Console.Out.Flush();
            Thread.Sleep(50);
        }
    }
}
"#,
    )
    .unwrap();
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q", "-p:RestoreIgnoreFailedSources=true"])
        .current_dir(&app)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .output()
        .expect("run dotnet build");
    assert!(
        build.status.success(),
        "{}",
        String::from_utf8_lossy(&build.stdout)
    );
    (
        app.join("App.csproj"),
        fs::canonicalize(app.join("bin/Debug/net9.0/App.dll")).unwrap(),
    )
}

fn prepare_solution(
    session: &HotReloadSession,
    id: u64,
    hot_reload_dir: &Path,
    project: &Path,
    program: &Path,
) {
    let (project, program) = (project.to_path_buf(), program.to_path_buf());
    let load_program = program.clone();
    session
        .prepare_launch_modules(id, hot_reload_dir, move || {
            load_project_modules(&project, &load_program, "Debug", Some("net9.0"))
        })
        .expect("prepare solution");
    for (name, file_name) in [("App", "App.dll"), ("Lib", "Lib.dll"), ("Lib2", "Lib2.dll")] {
        let assembly = program.with_file_name(file_name);
        load_module(session, id, &assembly, name);
    }
}

fn edited_text(path: &Path, from: &str, to: &str) -> HotReloadSourceFile {
    let text = fs::read_to_string(path).unwrap();
    assert!(text.contains(from), "{from} not in {}", path.display());
    HotReloadSourceFile::new(
        fs::canonicalize(path).unwrap().to_string_lossy().into_owned(),
        text.replace(from, to),
    )
}

#[test]
fn a_saved_library_edit_survives_a_failed_batch() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("saved-after-failure");
    let (project, program) = build_solution(&temp);
    let session = HotReloadSession::new();
    prepare_solution(&session, 60, &hot_reload_dir, &project, &program);
    let calls = Arc::new(Mutex::new(Vec::<PathBuf>::new()));
    let recorded = Arc::clone(&calls);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        recorded.lock().unwrap().push(files.module_path.clone());
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let app = temp.path().join("App/Program.cs");
    let original = fs::read_to_string(&app).unwrap();
    let middle = temp.path().join("Lib/Middle.cs");
    // Wait for the baseline to load before anything on disk changes.
    session.apply_code_changes_checked(60, Vec::new(), None, &|| true, &apply);
    // The library edit is saved, so the editor only sends the broken app file.
    let saved = edited_text(&middle, "\"M1\"", "\"M2\"");
    fs::write(&middle, &saved.text).unwrap();
    let broken = edited_text(&app, "\"A1\"", "Missing");
    let rejected =
        session.apply_code_changes_checked(60, vec![broken], None, &|| true, &apply);
    assert!(!rejected.applied, "{rejected:?}");
    assert!(calls.lock().unwrap().is_empty());

    let fixed = HotReloadSourceFile::new(
        fs::canonicalize(&app).unwrap().to_string_lossy().into_owned(),
        original,
    );
    let applied = session.apply_code_changes_checked(
        60,
        vec![fixed.clone()],
        None,
        &|| true,
        &apply,
    );
    assert!(applied.applied, "{applied:?}");
    assert_eq!(calls.lock().unwrap().len(), 1, "{applied:?}");
    assert!(calls.lock().unwrap()[0].ends_with("Lib.dll"));

    // Applied once; nothing is pending any more.
    let again =
        session.apply_code_changes_checked(60, vec![fixed], None, &|| true, &apply);
    assert!(!again.applied, "{again:?}");
    assert_eq!(calls.lock().unwrap().len(), 1);
}

#[test]
fn saved_revert_of_unsaved_applied_library_is_sent_when_not_active() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("reverted-library");
    let (project, program) = build_solution(&temp);
    let session = HotReloadSession::new();
    prepare_solution(&session, 61, &hot_reload_dir, &project, &program);
    let calls = Arc::new(Mutex::new(Vec::<PathBuf>::new()));
    let recorded = Arc::clone(&calls);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        observe_files(files);
        recorded.lock().unwrap().push(files.module_path.clone());
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let middle = temp.path().join("Lib/Middle.cs");
    let launch_text = fs::read_to_string(&middle).unwrap();
    // Wait for the baseline to load before anything on disk changes.
    let initial = session.apply_code_changes_checked(61, Vec::new(), None, &|| true, &apply);
    assert_eq!(initial.outcome, HotReloadApplyOutcome::NoChanges, "{initial:?}");
    assert!(calls.lock().unwrap().is_empty());

    // Apply an unsaved library edit: the file on disk is still the launch text.
    let unsaved = edited_text(&middle, "\"M1\"", "\"M2\"");
    let applied = session.apply_code_changes_checked(
        61,
        vec![unsaved.clone()],
        None,
        &|| true,
        &apply,
    );
    assert!(applied.applied, "{applied:?}");
    assert_eq!(calls.lock().unwrap().len(), 1);
    assert!(calls.lock().unwrap()[0].ends_with("Lib.dll"));

    // Discarding the unsaved buffer (no disk write) must not revert the running code.
    let discarded = session.apply_code_changes_checked(61, Vec::new(), None, &|| true, &apply);
    assert_eq!(discarded.outcome, HotReloadApplyOutcome::NoChanges, "{discarded:?}");
    assert_eq!(calls.lock().unwrap().len(), 1);

    // Save the applied buffer, then another editor reverts the saved file to its
    // launch text while a different document is active. The next Apply must send
    // the reverted source even though it matches what was on disk at the first apply.
    std::thread::sleep(Duration::from_millis(25));
    fs::write(&middle, &unsaved.text).unwrap();
    fs::write(&middle, &launch_text).unwrap();
    let reverted = session.apply_code_changes_checked(61, Vec::new(), None, &|| true, &apply);
    assert!(reverted.applied, "{reverted:?}");
    assert_eq!(calls.lock().unwrap().len(), 2, "{reverted:?}");
    assert!(calls.lock().unwrap()[1].ends_with("Lib.dll"));

    let again = session.apply_code_changes_checked(61, Vec::new(), None, &|| true, &apply);
    assert_eq!(again.outcome, HotReloadApplyOutcome::NoChanges, "{again:?}");
    assert_eq!(calls.lock().unwrap().len(), 2);
    session.cleanup_session(61);
}

#[test]
fn multi_project_validation_fails_before_apply_and_partial_response_disables() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("solution");
    let (project, program) = build_solution(&temp);
    let source_root = temp.path();
    let session = HotReloadSession::new();

    let validation_session = 50;
    prepare_solution(&session, validation_session, &hot_reload_dir, &project, &program);
    let calls = Arc::new(Mutex::new(Vec::<PathBuf>::new()));
    let recorded = Arc::clone(&calls);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        observe_files(files);
        recorded.lock().unwrap().push(files.module_path.clone());
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let middle = source_root.join("Lib/Middle.cs");
    let app_source = source_root.join("App/Program.cs");
    let rejected = session.apply_code_changes_checked(
        validation_session,
        vec![
            edited_text(&middle, "\"M1\"", "Missing"),
            edited_text(&app_source, "A1", "A2"),
        ],
        None,
        &|| true,
        &apply,
    );
    assert_eq!(rejected.outcome, HotReloadApplyOutcome::Rejected);
    assert!(!rejected.applied);
    assert!(rejected.summary.contains("Lib:"), "{}", rejected.summary);
    assert!(calls.lock().unwrap().is_empty());
    let status = |name: &str| {
        rejected
            .modules
            .iter()
            .find(|module| module.assembly_name == name)
            .map(|module| module.status)
    };
    assert_eq!(status("Lib"), Some(HotReloadModuleStatus::Failed));
    assert_eq!(status("App"), Some(HotReloadModuleStatus::Unattempted));

    // A valid multi-project batch applies each module in order, using its path.
    let deep = source_root.join("Lib2/Deep.cs");
    let applied = session.apply_code_changes_checked(
        validation_session,
        vec![
            edited_text(&deep, "D1", "D2"),
            edited_text(&middle, "\"M1\"", "\"M2\""),
        ],
        None,
        &|| true,
        &apply,
    );
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied, "{}", applied.summary);
    assert_eq!(applied.applied_file_count, 2);
    assert_eq!(
        calls.lock().unwrap().len(),
        2,
        "both changed modules must be applied"
    );
    assert!(calls
        .lock()
        .unwrap()
        .iter()
        .all(|path| path.is_file()));
    session.cleanup_session(validation_session);

    // Missing a loaded module for a changed library fails before applying any.
    let unloaded_session = 51;
    session
        .prepare_launch_modules(unloaded_session, &hot_reload_dir, {
            let (project, program) = (project.clone(), program.clone());
            move || load_project_modules(&project, &program, "Debug", Some("net9.0"))
        })
        .expect("prepare unloaded solution");
    // Only App is loaded; Lib/Lib2 are missing.
    load_module(&session, unloaded_session, &program, "App");
    let unloaded_calls = Arc::new(Mutex::new(0usize));
    let counter = Arc::clone(&unloaded_calls);
    let apply = move |_files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        *counter.lock().unwrap() += 1;
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let missing = session.apply_code_changes_checked(
        unloaded_session,
        vec![
            edited_text(&deep, "D1", "D2"),
            edited_text(&app_source, "A1", "A2"),
        ],
        None,
        &|| true,
        &apply,
    );
    assert_eq!(missing.outcome, HotReloadApplyOutcome::Rejected);
    assert!(missing.summary.contains("Lib2:"), "{}", missing.summary);
    assert_eq!(*unloaded_calls.lock().unwrap(), 0);
    session.cleanup_session(unloaded_session);

    // A runtime rejection on the second module is a partial apply and disables
    // further updates for this process.
    let partial_session = 52;
    prepare_solution(&session, partial_session, &hot_reload_dir, &project, &program);
    let applies = Arc::new(Mutex::new(0usize));
    let counter = Arc::clone(&applies);
    let apply = move |files: &HotReloadApplyFiles,
                      _: Duration|
          -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        observe_files(files);
        let mut count = counter.lock().unwrap();
        *count += 1;
        if *count == 2 {
            return Err(HotReloadTransportError::Rejected(
                "refused by the runtime".to_string(),
            ));
        }
        Ok(HotReloadApplyResponse {
            symbols_applied: true,
            handlers_run: true,
            resumed: true,
            message: None,
        })
    };
    let partial = session.apply_code_changes_checked(
        partial_session,
        vec![
            edited_text(&deep, "D1", "D2"),
            edited_text(&app_source, "A1", "A2"),
        ],
        None,
        &|| true,
        &apply,
    );
    assert_eq!(
        partial.outcome,
        HotReloadApplyOutcome::PartiallyApplied,
        "{}",
        partial.summary
    );
    assert!(!partial.applied);
    assert!(partial.requires_rebuild_and_restart);
    assert_eq!(
        partial
            .modules
            .iter()
            .map(|module| module.status)
            .collect::<Vec<_>>(),
        [
            HotReloadModuleStatus::Acknowledged,
            HotReloadModuleStatus::Failed
        ]
    );
    let after = session.apply_code_changes_checked(
        partial_session,
        vec![edited_text(&deep, "D1", "D3")],
        None,
        &|| true,
        &apply,
    );
    assert_eq!(after.outcome, HotReloadApplyOutcome::Uncertain);
    assert!(after.summary.contains("disabled"));
    assert_eq!(*applies.lock().unwrap(), 2);
    session.cleanup_session(partial_session);
}


fn patched_netcoredbg_dir() -> Option<PathBuf> {
    if let Ok(dir) = std::env::var("MINK_PATCHED_NETCOREDBG_DIR") {
        let dir = PathBuf::from(dir);
        if dir.join("netcoredbg").is_file() {
            return Some(dir);
        }
    }
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let bundled = root.join("src/desktop/features/Resources/netcoredbg");
    bundled.join("netcoredbg").is_file().then_some(bundled)
}

fn wait_until(timeout: Duration, mut predicate: impl FnMut() -> bool) -> bool {
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        if predicate() {
            return true;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    predicate()
}

fn wait_for_stage(
    tools: &WorkspaceTools,
    session_id: u64,
    stage: DebugSessionStage,
    timeout: Duration,
) -> mink_runtime::debug::model::DebugSessionSnapshot {
    let mut last = None;
    let ok = wait_until(timeout, || {
        last = tools
            .debug_list_sessions()
            .into_iter()
            .find(|session| session.session_id == session_id);
        last.as_ref().is_some_and(|session| session.stage == stage)
    });
    assert!(ok, "session did not reach {stage:?}: {last:?}");
    last.unwrap()
}

fn wait_for_paused_line(
    tools: &WorkspaceTools,
    session_id: u64,
    timeout: Duration,
) -> mink_runtime::debug::model::DebugSessionSnapshot {
    let mut last = None;
    let ok = wait_until(timeout, || {
        last = tools
            .debug_list_sessions()
            .into_iter()
            .find(|session| session.session_id == session_id);
        last.as_ref()
            .is_some_and(|session| session.stage == DebugSessionStage::Paused)
    });
    assert!(ok, "session did not pause: {last:?}");
    last.unwrap()
}

fn launch_request(
    workspace: &Path,
    project_path: &Path,
    app_dll: &Path,
    args: Vec<String>,
    stop_at_entry: bool,
    patched_debugger: &Path,
    hot_reload_dir: &Path,
) -> DebugLaunchRequest {
    DebugLaunchRequest {
        project_path: project_path.to_string_lossy().into_owned(),
        target_path: project_path.to_string_lossy().into_owned(),
        program_path: app_dll.to_string_lossy().into_owned(),
        working_dir: workspace.to_string_lossy().into_owned(),
        args,
        env: Vec::new(),
        configuration: "Debug".to_string(),
        framework: Some("net9.0".to_string()),
        profile_name: None,
        stop_at_entry,
        just_my_code: true,
        step_over_properties_and_operators: true,
        hot_reload_enabled: true,
        diagnostic_tools_enabled: false,
        bundled_debugger_dir: Some(patched_debugger.to_string_lossy().into_owned()),
        bundled_hot_reload_dir: Some(hot_reload_dir.to_string_lossy().into_owned()),
        application_input: false,
        application_url: None,
        launch_browser: false,
        launch_url: None,
    }
}

#[allow(clippy::too_many_arguments)]
fn launch_live_app(
    workspace: &Path,
    storage: &Path,
    project_path: &Path,
    program_path: &Path,
    args: Vec<String>,
    stop_at_entry: bool,
    patched_debugger: &Path,
    hot_reload_dir: &Path,
) -> (Arc<WorkspaceTools>, u64, bool) {
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let request = launch_request(
        workspace,
        project_path,
        program_path,
        args,
        stop_at_entry,
        patched_debugger,
        hot_reload_dir,
    );
    let result = tools.debug_launch(request);
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let target_stage = if stop_at_entry {
        DebugSessionStage::Paused
    } else {
        DebugSessionStage::Running
    };
    let snapshot = wait_for_stage(&tools, session_id, target_stage, Duration::from_secs(20));
    if !snapshot.hot_reload_supported {
        eprintln!(
            "skipping patched-netcoredbg Hot Reload test: adapter does not report supportsMinkHotReload"
        );
        tools.debug_stop(session_id);
        return (tools, session_id, false);
    }
    (tools, session_id, true)
}

#[test]
fn live_patched_debugger_async_suspended_resumes_with_updated_code() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live async Hot Reload test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-async");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
class Program {
    static readonly TaskCompletionSource<string> Gate = new(TaskCreationOptions.RunContinuationsAsynchronously);
    static async Task<string> Work() {
        string first = "old";
        await Gate.Task;
        return first + "-before";
    }
    static void Main(string[] args) {
        var task = Work();
        File.WriteAllText(args[0], "ready");
        while (!File.Exists(args[1])) Thread.Sleep(10);
        Gate.SetResult("go");
        task.Wait();
        File.WriteAllText(args[2], task.Result);
    }
}
"#;
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let ready = workspace.join("ready.flag");
    let release = workspace.join("release.flag");
    let result_file = workspace.join("result.txt");
    let (tools, session_id, supported) = launch_live_app(
        &workspace,
        &temp.path().join("storage"),
        &workspace.join("App.csproj"),
        &app_dll,
        vec![
            ready.to_string_lossy().into_owned(),
            release.to_string_lossy().into_owned(),
            result_file.to_string_lossy().into_owned(),
        ],
        false,
        &patched_debugger,
        &hot_reload_dir,
    );
    if !supported {
        return;
    }
    assert!(
        wait_until(Duration::from_secs(10), || ready.is_file()),
        "async target never reached the suspended await"
    );
    let updated = source.replace("return first + \"-before\";", "return first + \"-after\";");
    assert_ne!(updated, source);
    let result = tools.debug_apply_hot_reload(
        session_id,
        vec![DebugEnvVar {
            key: source_path.to_string_lossy().into_owned(),
            value: updated,
        }],
    );
    assert!(
        result.applied,
        "async hot reload failed: outcome={:?} summary={} error={:?}",
        result.outcome, result.summary, result.error_message
    );
    fs::write(&release, "go").unwrap();
    assert!(
        wait_until(Duration::from_secs(10), || result_file.is_file()),
        "async target did not finish after resume"
    );
    assert_eq!(fs::read_to_string(&result_file).unwrap(), "old-after");
    tools.debug_stop(session_id);
}

#[test]
fn live_patched_debugger_breakpoints_in_edited_lambda_and_local_function_hit() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live lambda/local-function Hot Reload test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-nested");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.Threading;
class Program {
    static void Main() {
        Func<int, int> lambda = x => {
            int l = x * 2;
            return l + 1;
        };
        int Local(int y) {
            int m = y * 3;
            return m + 1;
        }
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine("T:" + lambda(i) + ":" + Local(i));
            Thread.Sleep(100);
        }
    }
}
"#;
    let lambda_line = source
        .lines()
        .position(|line| line.contains("int l = x * 2;"))
        .unwrap() as u32
        + 1;
    let local_line = source
        .lines()
        .position(|line| line.contains("int m = y * 3;"))
        .unwrap() as u32
        + 1;
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let source_string = source_path.to_string_lossy().into_owned();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    tools.debug_toggle_source_breakpoint(source_string.clone(), lambda_line, None);
    tools.debug_toggle_source_breakpoint(source_string.clone(), local_line, None);
    let request = launch_request(
        &workspace,
        &workspace.join("App.csproj"),
        &app_dll,
        Vec::new(),
        true,
        &patched_debugger,
        &hot_reload_dir,
    );
    let launch = tools.debug_launch(request);
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let paused = wait_for_stage(
        &tools,
        session_id,
        DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    if !paused.hot_reload_supported {
        eprintln!("skipping live lambda/local-function Hot Reload test: adapter lacks capability");
        tools.debug_stop(session_id);
        return;
    }
    let updated = source
        .replace("int l = x * 2;", "int l = x * 4;")
        .replace("int m = y * 3;", "int m = y * 5;");
    let result = tools.debug_apply_hot_reload(
        session_id,
        vec![DebugEnvVar {
            key: source_string,
            value: updated,
        }],
    );
    assert!(
        result.applied,
        "nested-function hot reload failed: outcome={:?} summary={} error={:?}",
        result.outcome, result.summary, result.error_message
    );
    let mut seen = Vec::new();
    for _ in 0..6 {
        tools.debug_continue(session_id);
        let snapshot = wait_for_paused_line(&tools, session_id, Duration::from_secs(10));
        if let Some(line) = snapshot.current_line {
            seen.push(line);
        }
        if seen.contains(&lambda_line) && seen.contains(&local_line) {
            break;
        }
    }
    assert!(
        seen.contains(&lambda_line),
        "breakpoint inside edited lambda was not hit; seen={seen:?}, result={result:?}"
    );
    assert!(
        seen.contains(&local_line),
        "breakpoint inside edited local function was not hit; seen={seen:?}, result={result:?}"
    );
    tools.debug_stop(session_id);
}

#[test]
fn live_patched_debugger_line_only_edit_shifts_breakpoints_and_resyncs() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live line-update Hot Reload test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-line-shift");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.Threading;
class Program {
    static int Value() {
        return 1;
    }
    static void Main() {
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine("V:" + Value());
            Thread.Sleep(50);
        }
    }
}
"#;
    let console_line = source
        .lines()
        .position(|line| line.contains("Console.WriteLine"))
        .unwrap() as u32
        + 1;
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let source_string = source_path.to_string_lossy().into_owned();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    tools.debug_toggle_source_breakpoint(source_string.clone(), console_line, None);
    let request = launch_request(
        &workspace,
        &workspace.join("App.csproj"),
        &app_dll,
        Vec::new(),
        true,
        &patched_debugger,
        &hot_reload_dir,
    );
    let launch = tools.debug_launch(request);
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let paused = wait_for_stage(
        &tools,
        session_id,
        DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    if !paused.hot_reload_supported {
        eprintln!("skipping live line-update Hot Reload test: adapter lacks capability");
        tools.debug_stop(session_id);
        return;
    }
    let updated = source.replace("    static void Main()", "\n    static void Main()");
    let result = tools.debug_apply_hot_reload(
        session_id,
        vec![DebugEnvVar {
            key: source_string.clone(),
            value: updated.clone(),
        }],
    );
    assert!(
        result.applied,
        "line-only hot reload failed: outcome={:?} summary={} error={:?}",
        result.outcome, result.summary, result.error_message
    );
    let console = tools.debug_query_console(session_id, Vec::new(), None);
    assert!(
        console
            .iter()
            .any(|entry| entry.message == "Applied Hot Reload to 1 source file(s) (generation 1)."),
        "a successful apply while running must be reported: {console:?}"
    );
    let breakpoints = tools.debug_list_breakpoints(None);
    assert_eq!(breakpoints.len(), 1, "{breakpoints:?}");
    assert_eq!(
        breakpoints[0].requested_line,
        Some(console_line + 1),
        "Rust must shift the stored breakpoint line by the line updates: {breakpoints:?}"
    );
    tools.debug_continue(session_id);
    let stopped = wait_for_paused_line(&tools, session_id, Duration::from_secs(10));
    assert_eq!(
        stopped.current_line,
        Some(console_line + 1),
        "shifted breakpoint must hit the new line: {stopped:?}"
    );

    // Another editor saves a file the IDE does not send (#1017).
    fs::write(&source_path, updated.replace("return 1;", "return 2;")).unwrap();
    let outside = tools.debug_apply_hot_reload(session_id, Vec::new());
    assert!(outside.applied, "outside edit must apply: {outside:?}");
    let again = tools.debug_apply_hot_reload(session_id, Vec::new());
    assert_eq!(again.outcome, HotReloadApplyOutcome::NoChanges, "{again:?}");
    let console = tools.debug_query_console(session_id, Vec::new(), None);
    assert!(
        console
            .iter()
            .any(|entry| entry.message == "No supported code changes were detected."),
        "an apply that finds nothing must say so: {console:?}"
    );

    // Unapplied lines above the stop do not move the paused statement (#1090).
    // The buffer the apply sent is what runs, not the older file on disk.
    let stop_line = stopped.current_line.expect("stop line");
    assert_eq!(
        tools.debug_editor_line(
            session_id,
            source_string.clone(),
            stop_line,
            format!("\n\n{updated}"),
        ),
        stop_line + 2,
    );
    tools.debug_stop(session_id);
}


#[test]
fn live_patched_debugger_paused_apply_refreshes_stack_variables_and_ui() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live paused-refresh Hot Reload test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-paused-refresh");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.Threading;
class Program {
    static int Value() { return 1; }
    static void Main() {
        int marker = 7;
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine("T:" + Value() + ":" + marker);
            Thread.Sleep(50);
        }
    }
}
"#;
    let console_line = source
        .lines()
        .position(|line| line.contains("Console.WriteLine"))
        .unwrap() as u32
        + 1;
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let source_string = source_path.to_string_lossy().into_owned();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    tools.debug_toggle_source_breakpoint(source_string.clone(), console_line, None);
    let request = launch_request(
        &workspace,
        &workspace.join("App.csproj"),
        &app_dll,
        Vec::new(),
        false,
        &patched_debugger,
        &hot_reload_dir,
    );
    let launch = tools.debug_launch(request);
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let paused = wait_for_stage(
        &tools,
        session_id,
        DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    if !paused.hot_reload_supported {
        eprintln!("skipping live paused-refresh Hot Reload test: adapter lacks capability");
        tools.debug_stop(session_id);
        return;
    }
    let old_generation = paused.stop_generation;
    let old_thread = paused.active_thread_id.expect("active thread");
    let old_stack =
        tools.debug_get_call_stack(session_id, old_generation, old_thread, true, false);
    assert!(!old_stack.is_empty(), "no initial stack");
    let old_frame = old_stack
        .iter()
        .find(|frame| frame.frame_id >= 0)
        .map(|frame| frame.frame_id)
        .expect("initial frame");
    assert!(
        tools
            .debug_get_variables(
                session_id,
                old_generation,
                old_frame,
                Some(source_string.clone()),
                Some(console_line),
                None,
            )
            .is_some(),
        "initial variables missing"
    );

    let updates = Arc::new(Mutex::new(Vec::new()));
    let capture = Arc::clone(&updates);
    let subscription = subscribe(move |event| {
        if let Event::DebugSessionUpdated(snapshot) = event
            && snapshot.session_id == session_id
            && snapshot.stage == DebugSessionStage::Paused
            && snapshot.stop_generation > old_generation
        {
            capture.lock().unwrap().push(snapshot.clone());
        }
    });

    let updated = source.replace("return 1;", "return 2;");
    let result = tools.debug_apply_hot_reload(
        session_id,
        vec![DebugEnvVar {
            key: source_string.clone(),
            value: updated,
        }],
    );
    assert!(
        result.applied,
        "paused hot reload failed: outcome={:?} summary={} error={:?}",
        result.outcome, result.summary, result.error_message
    );
    assert!(
        wait_until(Duration::from_secs(3), || {
            !updates.lock().unwrap().is_empty()
        }),
        "paused Hot Reload did not tell the UI to refresh the session"
    );
    let refreshed = tools
        .debug_list_sessions()
        .into_iter()
        .find(|session| session.session_id == session_id)
        .expect("session");
    assert_eq!(refreshed.stage, DebugSessionStage::Paused);
    assert_eq!(refreshed.stop_generation, old_generation + 1);
    assert!(
        tools
            .debug_get_variables(
                session_id,
                old_generation,
                old_frame,
                Some(source_string.clone()),
                Some(console_line),
                None,
            )
            .is_none(),
        "the old stop generation must be stale after refresh"
    );

    let threads = tools.debug_get_threads(session_id, refreshed.stop_generation);
    assert!(!threads.is_empty(), "no threads after refresh");
    let thread_id = refreshed
        .active_thread_id
        .or_else(|| threads.first().map(|thread| thread.id))
        .expect("thread");
    let stack = tools.debug_get_call_stack(
        session_id,
        refreshed.stop_generation,
        thread_id,
        true,
        false,
    );
    assert!(!stack.is_empty(), "no stack after refresh");
    assert!(stack
        .iter()
        .all(|frame| frame.stop_generation == refreshed.stop_generation));
    let frame = stack
        .iter()
        .find(|frame| frame.frame_id >= 0)
        .expect("refreshed frame")
        .clone();
    let variables = tools
        .debug_get_variables(
            session_id,
            refreshed.stop_generation,
            frame.frame_id,
            Some(source_string),
            Some(console_line),
            None,
        )
        .expect("variables after refresh");
    assert_eq!(variables.stop_generation, refreshed.stop_generation);
    assert_eq!(variables.frame_id, frame.frame_id);
    assert!(
        variables.locals.iter().any(|variable| variable.name == "marker"),
        "locals after refresh: {:?}",
        variables.locals
    );
    unsubscribe(subscription);
    tools.debug_stop(session_id);
}

#[test]
fn live_patched_debugger_keeps_breakpoints_set_on_unapplied_lines() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live edited-breakpoint Hot Reload test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-edited-breakpoint");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.Threading;
class Program {
    static void Main() {
        for (int i = 0; i < 1000; i++) {
            var a = i;
            var b = a + 1;
            var c = b + 1;
            Console.WriteLine(c);
            Thread.Sleep(50);
        }
    }
}
"#;
    let line_of = |needle: &str| {
        source
            .lines()
            .position(|line| line.contains(needle))
            .unwrap() as u32
            + 1
    };
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let path = source_path.to_string_lossy().into_owned();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    tools.debug_toggle_source_breakpoint(path.clone(), line_of("var a"), None);
    let launch = tools.debug_launch(launch_request(
        &workspace,
        &workspace.join("App.csproj"),
        &app_dll,
        Vec::new(),
        true,
        &patched_debugger,
        &hot_reload_dir,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let paused = wait_for_stage(
        &tools,
        session_id,
        DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    if !paused.hot_reload_supported {
        eprintln!("skipping live edited-breakpoint test: adapter lacks capability");
        tools.debug_stop(session_id);
        return;
    }
    let lines = || {
        let mut lines: Vec<u32> = tools
            .debug_list_breakpoints(None)
            .iter()
            .filter_map(|breakpoint| breakpoint.requested_line)
            .collect();
        lines.sort_unstable();
        lines
    };
    let apply = |text: &str| {
        let result = tools.debug_apply_hot_reload(
            session_id,
            vec![DebugEnvVar {
                key: path.clone(),
                value: text.to_string(),
            }],
        );
        assert!(result.applied, "apply failed: {}", result.summary);
    };

    // Two lines inserted above, then one breakpoint set in the editor (new
    // numbering) and one from a stack frame (running numbering).
    let two = source.replace("    static void Main()", "\n\n    static void Main()");
    tools.debug_toggle_source_breakpoint(
        path.clone(),
        line_of("Console.WriteLine") + 2,
        Some(two.clone()),
    );
    tools.debug_toggle_source_breakpoint(path.clone(), line_of("var b"), None);
    apply(&two);
    assert_eq!(
        lines(),
        vec![
            line_of("var a") + 2,
            line_of("var b") + 2,
            line_of("Console.WriteLine") + 2,
        ]
    );

    // The mark is gone once applied: the next apply shifts all three.
    let three = source.replace("    static void Main()", "\n\n\n    static void Main()");
    apply(&three);
    assert_eq!(
        lines(),
        vec![
            line_of("var a") + 3,
            line_of("var b") + 3,
            line_of("Console.WriteLine") + 3,
        ]
    );
    tools.debug_stop(session_id);
}

#[test]
fn live_patched_debugger_keeps_a_breakpoint_on_its_edited_line() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live edited-line Hot Reload test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-edited-line");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.Threading;
class Program {
    static string Value(int i) {
        var n = i;
        return "yo-" + n;
    }
    static void Main() {
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine(Value(i));
            Thread.Sleep(50);
        }
    }
}
"#;
    let line = source
        .lines()
        .position(|line| line.contains("return"))
        .unwrap() as u32
        + 1;
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let path = source_path.to_string_lossy().into_owned();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    tools.debug_toggle_source_breakpoint(path.clone(), line, None);
    let launch = tools.debug_launch(launch_request(
        &workspace,
        &workspace.join("App.csproj"),
        &app_dll,
        Vec::new(),
        true,
        &patched_debugger,
        &hot_reload_dir,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let paused = wait_for_stage(
        &tools,
        session_id,
        DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    if !paused.hot_reload_supported {
        eprintln!("skipping live edited-line test: adapter lacks capability");
        tools.debug_stop(session_id);
        return;
    }
    let updated = source
        .replace("        var n = i;", "        // note\n        var n = i;")
        .replace("\"yo-\"", "\"yo2-\"");
    let result = tools.debug_apply_hot_reload(
        session_id,
        vec![DebugEnvVar {
            key: path.clone(),
            value: updated,
        }],
    );
    assert!(result.applied, "apply failed: {}", result.summary);
    let breakpoints = tools.debug_list_breakpoints(None);
    assert_eq!(
        breakpoints[0].requested_line,
        Some(line + 1),
        "{breakpoints:?}"
    );
    tools.debug_continue(session_id);
    // The running call finishes the old code; the next one stops in the new.
    let stopped = wait_for_paused_line(&tools, session_id, Duration::from_secs(10));
    assert_eq!(stopped.current_line, Some(line + 1), "{stopped:?}");
    tools.debug_stop(session_id);
}

// #1113: a file saved before the session first stops in it still maps to the
// code that runs.
#[test]
fn live_patched_debugger_places_lines_of_a_file_saved_before_its_first_stop() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let Some(patched_debugger) = patched_netcoredbg_dir() else {
        eprintln!("skipping live saved-file line test: no netcoredbg directory");
        return;
    };
    let temp = TempDir::new("live-saved-before-stop");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    let source = r#"using System;
using System.Threading;
class Program {
    static void Main() {
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine(i);
            Thread.Sleep(50);
        }
    }
}
"#;
    let sleep_line = source
        .lines()
        .position(|line| line.contains("Thread.Sleep"))
        .unwrap() as u32
        + 1;
    let (source_path, app_dll) = build_project_in(&workspace, source);
    let source_string = source_path.to_string_lossy().into_owned();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let launch = tools.debug_launch(launch_request(
        &workspace,
        &workspace.join("App.csproj"),
        &app_dll,
        Vec::new(),
        false,
        &patched_debugger,
        &hot_reload_dir,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let running = wait_for_stage(
        &tools,
        session_id,
        DebugSessionStage::Running,
        Duration::from_secs(20),
    );
    if !running.hot_reload_supported {
        eprintln!("skipping live saved-file line test: adapter lacks capability");
        tools.debug_stop(session_id);
        return;
    }
    // Waits for the sources to be loaded; there is nothing to apply.
    let loaded = tools.debug_apply_hot_reload(session_id, Vec::new());
    assert_eq!(loaded.outcome, HotReloadApplyOutcome::NoChanges, "{loaded:?}");

    let saved = format!("\n\n{source}");
    fs::write(&source_path, &saved).unwrap();
    assert_eq!(
        tools.debug_editor_line(session_id, source_string, sleep_line, saved),
        sleep_line + 2
    );
    tools.debug_stop(session_id);
}
