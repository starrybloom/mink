use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use mink_runtime::capability::{STATE_AVAILABLE, STATE_FAILED, STATE_INCOMPATIBLE, STATE_MISSING};
use mink_runtime::debug::resolver::{
    resolve_debugger_in, resolve_hot_reload_dir_in, ResolverPaths,
};

// Bundled-first shell fixtures apply off Intel macOS; Intel Mach-O policy is
// covered by the resolver unit tests, including architecture checks and retry.
static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = env::temp_dir().join(format!(
            "mink-debug-resolver-{label}-{}-{id}",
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

fn write_script(dir: &Path, body: &str) -> PathBuf {
    write_named_script(dir, "netcoredbg", body)
}

fn write_named_script(dir: &Path, name: &str, body: &str) -> PathBuf {
    fs::create_dir_all(dir).expect("create script dir");
    let path = dir.join(name);
    fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("write script");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod script");
    path
}

fn version_script(dir: &Path, version_line: &str) -> PathBuf {
    write_script(
        dir,
        &format!(r#"[ "$1" = "--version" ] && echo "{version_line}""#),
    )
}

fn make_hot_reload_dir(dir: &Path, hook: bool, delta: bool) {
    fs::create_dir_all(dir).expect("create hot reload dir");
    if hook {
        fs::write(dir.join("MinkHotReloadHook.dll"), b"hook").expect("write hook");
    }
    if delta {
        fs::write(dir.join("MinkHotReloadDelta.dll"), b"delta").expect("write delta");
    }
}

#[test]
#[cfg(not(all(target_os = "macos", target_arch = "x86_64")))]
fn bundled_precedes_executable_env_path_and_cache() {
    let temp = TempDir::new("precedence");
    let bundled = version_script(&temp.path().join("bundled"), "NET Core debugger 3.2.0-1 (bundled, Release)");
    let exe = temp.path().join("exe");
    fs::create_dir_all(&exe).expect("create exe dir");
    let exe_relative = version_script(
        &temp.path().join("Resources/netcoredbg"),
        "NET Core debugger 3.2.0-2 (exe, Release)",
    );
    let env = version_script(&temp.path().join("env"), "NET Core debugger 3.2.0-3 (env, Release)");
    let path_bin = version_script(&temp.path().join("path"), "NET Core debugger 3.2.0-4 (path, Release)");
    let cache = version_script(
        &temp.path().join("home/.mink/tools/netcoredbg"),
        "NET Core debugger 3.2.0-5 (cache, Release)",
    );
    let paths = ResolverPaths {
        bundled_debugger_dir: Some(temp.path().join("bundled")),
        executable_dir: Some(exe),
        env_debugger_path: Some(env),
        path_dirs: vec![path_bin.parent().unwrap().to_path_buf()],
        home_dir: Some(temp.path().join("home")),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert!(resolution.available);
    assert_eq!(resolution.state, STATE_AVAILABLE);
    assert_eq!(resolution.source, "bundled");
    assert_eq!(resolution.version.as_deref(), Some("3.2.0-1"));
    assert_eq!(
        resolution.program_path.as_deref(),
        Some(bundled.to_string_lossy().as_ref())
    );
    assert!(exe_relative.exists());

    // Without the bundled candidate, executable-relative wins over env/PATH.
    let paths = ResolverPaths {
        bundled_debugger_dir: None,
        ..paths
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert_eq!(resolution.state, STATE_AVAILABLE);
    assert_eq!(resolution.source, "executable-relative");
    assert_eq!(
        resolution.program_path.as_deref(),
        Some(exe_relative.to_string_lossy().as_ref())
    );
    assert!(cache.exists());
}

#[test]
#[cfg(not(all(target_os = "macos", target_arch = "x86_64")))]
fn env_then_path_then_cache_fallbacks() {
    let temp = TempDir::new("fallbacks");
    let env = version_script(&temp.path().join("env"), "NET Core debugger 3.2.0-1 (env, Release)");
    let path_dir = temp.path().join("path");
    version_script(&path_dir, "NET Core debugger 3.2.0-2 (path, Release)");
    let cache_dir = temp.path().join("home/.mink/tools/netcoredbg");
    version_script(&cache_dir, "NET Core debugger 3.2.0-3 (cache, Release)");

    let paths = ResolverPaths {
        env_debugger_path: Some(env.clone()),
        path_dirs: vec![path_dir.clone()],
        home_dir: Some(temp.path().join("home")),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert_eq!(resolution.state, STATE_AVAILABLE);
    assert_eq!(resolution.source, "env");
    assert_eq!(
        resolution.program_path.as_deref(),
        Some(env.to_string_lossy().as_ref())
    );

    let paths = ResolverPaths {
        env_debugger_path: None,
        ..paths
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert_eq!(resolution.state, STATE_AVAILABLE);
    assert_eq!(resolution.source, "path");
    assert_eq!(
        resolution.program_path.as_deref(),
        Some(path_dir.join("netcoredbg").to_string_lossy().as_ref())
    );

    let paths = ResolverPaths {
        path_dirs: Vec::new(),
        ..paths
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert_eq!(resolution.state, STATE_AVAILABLE);
    assert_eq!(resolution.source, "cache");
    assert_eq!(
        resolution.program_path.as_deref(),
        Some(cache_dir.join("netcoredbg").to_string_lossy().as_ref())
    );
}

#[test]
fn missing_executable_reports_missing_with_recovery() {
    let temp = TempDir::new("missing");
    let paths = ResolverPaths {
        home_dir: Some(temp.path().join("home")),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert!(!resolution.available);
    assert_eq!(resolution.state, STATE_MISSING);
    assert_eq!(resolution.source, "none");
    assert_eq!(resolution.program_path, None);
    assert_eq!(resolution.version, None);
    let recovery = if cfg!(all(target_os = "macos", target_arch = "x86_64")) {
        "x86_64"
    } else {
        "provision-netcoredbg.sh"
    };
    assert!(resolution.message.contains(recovery));
    assert!(resolution.message.contains("NETCOREDBG_PATH"));
}

#[test]
#[cfg(not(all(target_os = "macos", target_arch = "x86_64")))]
fn failing_version_output_reports_failed() {
    let temp = TempDir::new("failing");
    let script = write_script(&temp.path().join("bundled"), "echo boom >&2; exit 1");
    let paths = ResolverPaths {
        bundled_debugger_dir: Some(temp.path().join("bundled")),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert!(!resolution.available);
    assert_eq!(resolution.state, STATE_FAILED);
    assert_eq!(resolution.source, "bundled");
    assert_eq!(
        resolution.program_path.as_deref(),
        Some(script.to_string_lossy().as_ref())
    );
    assert!(resolution.message.contains("boom"));
    assert!(resolution.message.contains("provision-netcoredbg.sh"));
}

#[test]
#[cfg(not(all(target_os = "macos", target_arch = "x86_64")))]
fn incompatible_version_output_reports_incompatible() {
    let temp = TempDir::new("incompatible");
    let garbage_dir = temp.path().join("garbage");
    write_script(&garbage_dir, r#"echo "not netcoredbg"; exit 0"#);
    let paths = ResolverPaths {
        bundled_debugger_dir: Some(garbage_dir),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert!(!resolution.available);
    assert_eq!(resolution.state, STATE_INCOMPATIBLE);
    assert_eq!(resolution.version, None);
    assert!(resolution.message.contains("unrecognized"));

    let old_dir = temp.path().join("old");
    write_script(
        &old_dir,
        r#"echo "NET Core debugger 2.5.0 (1234, Release)"; exit 0"#,
    );
    let paths = ResolverPaths {
        bundled_debugger_dir: Some(old_dir),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert!(!resolution.available);
    assert_eq!(resolution.state, STATE_INCOMPATIBLE);
    assert_eq!(resolution.version.as_deref(), Some("2.5.0"));
    assert!(resolution.message.contains("too old"));
}

#[test]
#[cfg(not(all(target_os = "macos", target_arch = "x86_64")))]
fn hanging_probe_is_killed_at_timeout() {
    let temp = TempDir::new("hanging");
    write_script(&temp.path().join("bundled"), "exec sleep 30");
    let paths = ResolverPaths {
        bundled_debugger_dir: Some(temp.path().join("bundled")),
        ..Default::default()
    };
    let started = Instant::now();
    let resolution = resolve_debugger_in(&paths, Duration::from_millis(400));
    let elapsed = started.elapsed();
    assert!(!resolution.available);
    assert_eq!(resolution.state, STATE_FAILED);
    assert!(resolution.message.contains("timed out"));
    assert!(
        elapsed < Duration::from_secs(3),
        "hanging probe should be killed promptly, took {elapsed:?}"
    );
}

#[test]
fn hot_reload_dir_prefers_bundled_and_requires_both_dlls() {
    let temp = TempDir::new("hotreload");
    let bundled = temp.path().join("bundled-hot-reload");
    let exe_dir = temp.path().join("exe");
    fs::create_dir_all(&exe_dir).expect("create exe dir");
    let exe_relative = temp.path().join("Resources/hot-reload");
    let bundle_relative = exe_dir.join("mink-native_MinkFeatures.bundle/Contents/Resources/hot-reload");
    make_hot_reload_dir(&bundled, true, true);
    make_hot_reload_dir(&exe_relative, true, true);
    make_hot_reload_dir(&bundle_relative, true, true);

    let paths = ResolverPaths {
        bundled_hot_reload_dir: Some(bundled.clone()),
        executable_dir: Some(exe_dir.clone()),
        ..Default::default()
    };
    assert_eq!(resolve_hot_reload_dir_in(&paths), Some(bundled));

    // Bundled directory missing the delta DLL falls through to executable-relative.
    let incomplete = temp.path().join("incomplete");
    make_hot_reload_dir(&incomplete, true, false);
    let paths = ResolverPaths {
        bundled_hot_reload_dir: Some(incomplete),
        executable_dir: Some(exe_dir),
        ..Default::default()
    };
    assert_eq!(resolve_hot_reload_dir_in(&paths), Some(exe_relative));

    // Only bundle-relative copy exists.
    let empty = temp.path().join("empty");
    fs::create_dir_all(&empty).expect("create empty dir");
    let paths = ResolverPaths {
        bundled_hot_reload_dir: Some(empty.clone()),
        env_hot_reload_dir: Some(empty.clone()),
        ..Default::default()
    };
    assert_eq!(resolve_hot_reload_dir_in(&paths), None);
}

#[test]
#[cfg(not(all(target_os = "macos", target_arch = "x86_64")))]
fn adapter_resolution_reports_hot_reload_directory() {
    let temp = TempDir::new("adapter-hotreload");
    let debugger_dir = temp.path().join("debugger");
    let hot_reload_dir = temp.path().join("hot-reload");
    write_script(
        &debugger_dir,
        r#"[ "$1" = "--version" ] && echo "NET Core debugger 3.2.0-1 (9744e1f, Release)""#,
    );
    make_hot_reload_dir(&hot_reload_dir, true, true);
    let paths = ResolverPaths {
        bundled_debugger_dir: Some(debugger_dir),
        bundled_hot_reload_dir: Some(hot_reload_dir.clone()),
        ..Default::default()
    };
    let resolution = resolve_debugger_in(&paths, Duration::from_secs(2));
    assert!(resolution.available);
    assert_eq!(
        resolution.hot_reload_dir.as_deref(),
        Some(hot_reload_dir.to_string_lossy().as_ref())
    );
}
