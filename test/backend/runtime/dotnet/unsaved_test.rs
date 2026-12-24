// Tests for dotnet::unsaved (#94).
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use mink_runtime::dotnet::unsaved::{
    DirtyDocumentInput, UnsavedAffectedFile, UnsavedResolution, resolve_unsaved_inputs,
};

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_unsaved_{label}_{}_{}",
        std::process::id(),
        id
    ));
    fs::create_dir_all(&path).expect("create temp dir");
    fs::canonicalize(&path).expect("canonical temp dir")
}

fn write(path: &Path, contents: &str) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("create parent");
    }
    fs::write(path, contents).expect("write file");
}

fn doc(
    id: &str,
    path: Option<&str>,
    display_name: &str,
    relative_detail: &str,
    is_untitled: bool,
) -> DirtyDocumentInput {
    DirtyDocumentInput {
        id: id.to_string(),
        path: path.map(str::to_string),
        display_name: display_name.to_string(),
        relative_detail: relative_detail.to_string(),
        is_untitled,
    }
}

#[test]
fn includes_workspace_files_derives_missing_detail_and_summarizes() {
    let workspace = temp_dir("workspace");
    let service = workspace.join("src/Harbor.Api/Service.cs");
    write(&service, "class Service {}");
    let program = workspace.join("Program.cs");
    write(&program, "Console.WriteLine();");

    let one = resolve_unsaved_inputs(
        &workspace.to_string_lossy(),
        &[doc("a", Some(&service.to_string_lossy()), "Service.cs", "", false)],
    );
    assert!(one.requires_confirmation);
    assert_eq!(one.ignored_external_count, 0);
    assert_eq!(one.ignored_untitled_count, 0);
    assert_eq!(one.affected_files.len(), 1);
    let expected_service = fs::canonicalize(&service).unwrap();
    assert_eq!(one.affected_files[0].id, "a");
    assert_eq!(
        one.affected_files[0].path,
        expected_service.to_string_lossy()
    );
    assert_eq!(one.affected_files[0].display_name, "Service.cs");
    assert_eq!(
        one.affected_files[0].relative_detail,
        "src/Harbor.Api · unsaved changes"
    );
    assert_eq!(
        one.summary_message,
        "The tool will read the saved version of this workspace file from disk."
    );

    let two = resolve_unsaved_inputs(
        &workspace.to_string_lossy(),
        &[
            doc("a", Some(&service.to_string_lossy()), "Service.cs", "Provided detail", false),
            doc("b", Some(&program.to_string_lossy()), "Program.cs", "", false),
        ],
    );
    assert_eq!(two.affected_files.len(), 2);
    assert_eq!(two.affected_files[0].relative_detail, "Provided detail");
    assert_eq!(two.affected_files[1].relative_detail, "unsaved changes");
    assert_eq!(
        two.summary_message,
        "The tool will read the saved versions of these 2 workspace files from disk."
    );
    assert!(two.requires_confirmation);

    let _ = fs::remove_dir_all(&workspace);
}

#[test]
fn handles_untitled_external_dedup_and_nonexistent_inside_paths() {
    let root = temp_dir("outside");
    let workspace = root.join("ws");
    let sibling = root.join("ws-extra");
    fs::create_dir_all(workspace.join("src/App")).unwrap();
    fs::create_dir_all(&sibling).unwrap();

    let inside = workspace.join("src/App/NewFile.cs");
    let inside_str = inside.to_string_lossy().to_string();
    let external = sibling.join("Outside.cs");
    write(&external, "outside");
    let escape = workspace.join("../ws-extra/Outside.cs");

    let untitled = doc("u1", None, "Untitled-1", "", true);
    let empty_path = doc("u2", Some(""), "Untitled-2", "", true);
    let external_doc = doc("ext", Some(&external.to_string_lossy()), "Outside.cs", "", false);
    let escape_doc = doc(
        "esc",
        Some(&escape.to_string_lossy()),
        "Outside.cs",
        "",
        false,
    );
    let inside_doc = doc("in", Some(&inside_str), "NewFile.cs", "", false);
    let dup_doc = doc("in", Some(&inside_str), "NewFile.cs", "", false);

    let resolution: UnsavedResolution = resolve_unsaved_inputs(
        &workspace.to_string_lossy(),
        &[untitled, empty_path, external_doc, escape_doc, inside_doc, dup_doc],
    );

    assert!(resolution.requires_confirmation);
    assert_eq!(resolution.ignored_untitled_count, 2);
    assert_eq!(resolution.ignored_external_count, 2);
    assert_eq!(resolution.affected_files.len(), 1);
    let affected: &UnsavedAffectedFile = &resolution.affected_files[0];
    assert_eq!(affected.id, "in");
    // Nonexistent file still resolves through canonical ancestor (macOS /var -> /private/var).
    assert!(Path::new(&affected.path).starts_with(fs::canonicalize(&workspace).unwrap()));
    assert_eq!(
        affected.path,
        fs::canonicalize(&workspace)
            .unwrap()
            .join("src/App/NewFile.cs")
            .to_string_lossy()
    );
    assert_eq!(affected.relative_detail, "src/App · unsaved changes");

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn empty_result_does_not_require_confirmation() {
    let workspace = temp_dir("empty");
    let resolution = resolve_unsaved_inputs(
        &workspace.to_string_lossy(),
        &[doc("u", None, "Untitled", "", true)],
    );
    assert!(!resolution.requires_confirmation);
    assert!(resolution.affected_files.is_empty());
    assert_eq!(resolution.ignored_untitled_count, 1);
    assert_eq!(resolution.ignored_external_count, 0);
    assert_eq!(resolution.summary_message, "");
    let _ = fs::remove_dir_all(&workspace);
}

#[cfg(unix)]
#[test]
fn canonicalizes_workspace_and_paths_through_symlinks() {
    use std::os::unix::fs::symlink;

    let root = temp_dir("symlink");
    let real_workspace = root.join("real");
    let alias = root.join("alias");
    fs::create_dir_all(real_workspace.join("src")).unwrap();
    symlink(&real_workspace, &alias).unwrap();
    let real_file = real_workspace.join("src/App.cs");
    write(&real_file, "class App {}");
    let alias_file = alias.join("src/App.cs");

    let resolution = resolve_unsaved_inputs(
        &alias.to_string_lossy(),
        &[doc(
            "x",
            Some(&alias_file.to_string_lossy()),
            "App.cs",
            "alias detail",
            false,
        )],
    );
    assert!(resolution.requires_confirmation);
    assert_eq!(resolution.affected_files.len(), 1);
    assert_eq!(
        resolution.affected_files[0].path,
        fs::canonicalize(&real_file).unwrap().to_string_lossy()
    );

    let _ = fs::remove_dir_all(&root);
}
