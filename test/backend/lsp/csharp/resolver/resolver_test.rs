use mink_lsp::csharp::resolver::{
    ROSLYN_EXECUTABLE, ResolveEnv, SPEC, resolve_command_in, resolve_program, roslyn_args,
};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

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
            "mink-lsp-csharp-{label}-{}-{nanos}-{nonce}",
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

#[test]
fn resolver_prefers_path_over_installed_locations() {
    let tree = TempTree::new("path");
    let path_dir = tree.root.join("bin");
    let path_exe = tree.file("bin/Microsoft.CodeAnalysis.LanguageServer");
    let home = tree.root.join("home");
    tree.file("home/.mink/tools/roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer");
    let resolved = resolve_program(&env(vec![path_dir], Some(home)), None).unwrap();
    assert_eq!(resolved, path_exe);
}

#[test]
fn resolver_prefers_bundled_directory_over_installed_locations() {
    let tree = TempTree::new("bundled");
    let bundled_dir = tree.root.join("bundle/roslyn-language-server");
    let bundled_exe =
        tree.file("bundle/roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer");
    let path_dir = tree.root.join("bin");
    tree.file("bin/Microsoft.CodeAnalysis.LanguageServer");
    let home = tree.root.join("home");
    tree.file("home/.mink/tools/roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer");

    let resolved = resolve_program(&env(vec![path_dir], Some(home)), Some(&bundled_dir)).unwrap();
    assert_eq!(resolved, bundled_exe);
}

#[test]
fn resolver_finds_mink_provisioned_net10_layout() {
    let tree = TempTree::new("mink-tools");
    let home = tree.root.join("home");
    let expected = tree.file(
        "home/.mink/tools/roslyn-language-server/tools/net10.0/osx-arm64/\
         Microsoft.CodeAnalysis.LanguageServer",
    );
    assert_eq!(
        resolve_program(&env(Vec::new(), Some(home)), None).unwrap(),
        expected
    );
}

#[test]
fn resolver_falls_back_to_dotnet_global_tool_shim() {
    let tree = TempTree::new("dotnet-tool");
    let home = tree.root.join("home");
    let expected = tree.file("home/.dotnet/tools/roslyn-language-server");
    assert_eq!(
        resolve_program(&env(Vec::new(), Some(home)), None).unwrap(),
        expected
    );
}

#[test]
fn resolver_finds_nuget_package_layout() {
    let tree = TempTree::new("nuget");
    let home = tree.root.join("home");
    let expected = tree.file(
        "home/.nuget/packages/microsoft.codeanalysis.languageserver/5.11.0/\
         tools/net10.0/osx-arm64/Microsoft.CodeAnalysis.LanguageServer",
    );
    assert_eq!(
        resolve_program(&env(Vec::new(), Some(home)), None).unwrap(),
        expected
    );
}

#[test]
fn resolver_returns_none_when_nothing_is_installed() {
    let tree = TempTree::new("missing");
    let empty_path = tree.root.join("empty-bin");
    fs::create_dir_all(&empty_path).unwrap();
    assert_eq!(
        resolve_program(
            &env(vec![empty_path], Some(tree.root.join("empty-home"))),
            None
        ),
        None
    );
    assert_eq!(resolve_program(&env(Vec::new(), None), None), None);
}

#[test]
fn roslyn_args_match_the_stdio_server_cli() {
    let log_dir = Path::new("/tmp/mink-roslyn-logs");
    let args = roslyn_args(log_dir, false);
    assert_eq!(args[0], "--stdio");
    assert!(
        args.windows(2)
            .any(|pair| pair == ["--logLevel", "Warning"])
    );
    assert!(
        args.windows(2)
            .any(|pair| pair == ["--telemetryLevel", "off"])
    );
    assert!(args.windows(2).any(|pair| {
        pair[0] == "--extensionLogDirectory" && pair[1] == "/tmp/mink-roslyn-logs"
    }));
    assert!(args.windows(2).any(|pair| {
        pair[0] == "--clientProcessId" && pair[1] == std::process::id().to_string()
    }));
    assert!(!args.iter().any(|arg| arg == "--autoLoadProjects"));

    let auto = roslyn_args(log_dir, true);
    assert!(auto.iter().any(|arg| arg == "--autoLoadProjects"));
}

#[test]
fn resolved_command_carries_program_and_args() {
    let tree = TempTree::new("command");
    let home = tree.root.join("home");
    let expected = tree.file("home/.dotnet/tools/roslyn-language-server");
    let command = resolve_command_in(
        &env(Vec::new(), Some(home)),
        Path::new("/tmp/logs"),
        true,
        None,
    )
    .unwrap();
    assert_eq!(command.program, expected);
    assert_eq!(command.args[0], "--stdio");
    assert!(command.args.iter().any(|arg| arg == "--autoLoadProjects"));

    let error = resolve_command_in(&env(Vec::new(), None), Path::new("/tmp/logs"), false, None)
        .unwrap_err();
    assert!(error.contains(ROSLYN_EXECUTABLE), "{error}");
}

#[test]
fn spec_describes_the_roslyn_stdio_server() {
    assert_eq!(SPEC.language, "csharp");
    assert_eq!(SPEC.command, "Microsoft.CodeAnalysis.LanguageServer");
    assert_eq!(SPEC.args, &["--stdio"]);
}
