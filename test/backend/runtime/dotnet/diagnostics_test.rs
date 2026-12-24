// Tests for dotnet::diagnostics (#97).

use std::path::Path;

use mink_runtime::dotnet::diagnostics::{
    BuildDiagnosticRegistry, ParsedBuildDiagnostic, parse_build_diagnostic_line,
    target_display_for,
};

const ROOT: &str = "/Users/nina/Harbor";
const PROJECT: &str = "/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj";

#[test]
fn parses_compiler_warning_with_relative_path_and_target_suffix() {
    let line = "  Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference. [/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj::TargetFramework=net9.0]";
    let diagnostic =
        parse_build_diagnostic_line(line, Path::new(ROOT), None, None).expect("diagnostic");

    assert_eq!(diagnostic.severity, "warning");
    assert_eq!(diagnostic.code, "CS8602");
    assert_eq!(
        diagnostic.message,
        "Dereference of a possibly null reference."
    );
    assert_eq!(
        diagnostic.file_path,
        "/Users/nina/Harbor/src/Harbor.Api/Services/OrderService.cs"
    );
    assert_eq!(diagnostic.file_name, "OrderService.cs");
    assert_eq!(diagnostic.line, 18);
    assert_eq!(diagnostic.column, 9);
    assert_eq!(diagnostic.end_line, 18);
    assert_eq!(diagnostic.end_column, 9);
    assert_eq!(
        diagnostic.project_path.as_deref(),
        Some("/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj")
    );
    assert_eq!(diagnostic.project_name, "Harbor.Api");
    assert_eq!(diagnostic.framework.as_deref(), Some("net9.0"));
    assert_eq!(diagnostic.target_display, "Harbor.Api · net9.0");
    assert!(!diagnostic.id.is_empty());
}

#[test]
fn parses_error_with_msbuild_prefix_and_default_target() {
    let line = "  1>Services/OrderService.cs(42,21): error CS0103: The name 'customer' does not exist in the current context.";
    let diagnostic = parse_build_diagnostic_line(
        line,
        Path::new(ROOT),
        Some(Path::new(PROJECT)),
        Some("net9.0"),
    )
    .expect("diagnostic");

    assert_eq!(diagnostic.severity, "error");
    assert_eq!(diagnostic.code, "CS0103");
    assert_eq!(
        diagnostic.message,
        "The name 'customer' does not exist in the current context."
    );
    assert_eq!(
        diagnostic.file_path,
        "/Users/nina/Harbor/src/Harbor.Api/Services/OrderService.cs"
    );
    assert_eq!(diagnostic.file_name, "OrderService.cs");
    assert_eq!(diagnostic.line, 42);
    assert_eq!(diagnostic.column, 21);
    assert_eq!(diagnostic.end_line, 42);
    assert_eq!(diagnostic.end_column, 21);
    assert_eq!(diagnostic.project_path.as_deref(), Some(PROJECT));
    assert_eq!(diagnostic.project_name, "Harbor.Api");
    assert_eq!(diagnostic.framework.as_deref(), Some("net9.0"));
    assert_eq!(diagnostic.target_display, "Harbor.Api · net9.0");
}

#[test]
fn same_diagnostic_in_build_and_summary_has_identical_id() {
    let base_project = Some(Path::new(PROJECT));
    let build_line = "  1:2>Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference. [/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj::TargetFramework=net9.0]";
    let summary_line = "[Build] Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference. [src/Harbor.Api/Harbor.Api.csproj::TargetFramework=net9.0]";
    let plain_line = "  Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference.";

    let build =
        parse_build_diagnostic_line(build_line, Path::new(ROOT), None, None).expect("build");
    let summary = parse_build_diagnostic_line(
        summary_line,
        Path::new(ROOT),
        None,
        None,
    )
    .expect("summary");
    let plain_fallback = parse_build_diagnostic_line(
        plain_line,
        Path::new(ROOT),
        base_project,
        Some("net9.0"),
    )
    .expect("plain");

    assert_eq!(build.id, summary.id);
    assert_eq!(build.id, plain_fallback.id);
    // Same canonical fields produce the same canonical target.
    assert_eq!(build.file_path, summary.file_path);
    assert_eq!(build.project_path, summary.project_path);
}

#[test]
fn parses_all_source_location_shapes() {
    let four = parse_build_diagnostic_line(
        "src/Program.cs(10,5,12,8): error CS1002: ; expected",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("four coordinates");
    assert_eq!((four.line, four.column, four.end_line, four.end_column), (10, 5, 12, 8));
    assert_eq!(four.file_path, "/Users/nina/Harbor/src/Program.cs");
    assert_eq!(four.file_name, "Program.cs");

    let one = parse_build_diagnostic_line(
        "src/Program.cs(7): warning CS0168: The variable 'x' is declared but never used",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("one coordinate");
    assert_eq!((one.line, one.column, one.end_line, one.end_column), (7, 1, 7, 1));

    let none = parse_build_diagnostic_line(
        "Harbor.Core.csproj : warning NU1903: Package 'Foo' has a known high severity vulnerability",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("no coordinates");
    assert_eq!((none.line, none.column, none.end_line, none.end_column), (0, 0, 0, 0));
    assert_eq!(none.file_path, "/Users/nina/Harbor/Harbor.Core.csproj");
    assert_eq!(none.file_name, "Harbor.Core.csproj");
    assert_eq!(none.project_path, None);
    assert_eq!(none.project_name, "");
    assert_eq!(none.framework, None);
    assert_eq!(none.target_display, "");
}

#[test]
fn parses_project_file_diagnostic_with_default_project_metadata() {
    let diagnostic = parse_build_diagnostic_line(
        "Harbor.Core.csproj : warning NU1903: Package 'Foo' has a known high severity vulnerability",
        Path::new(ROOT),
        Some(Path::new("/Users/nina/Harbor/src/Harbor.Core/Harbor.Core.csproj")),
        Some("net9.0"),
    )
    .expect("nuget warning");

    assert_eq!(diagnostic.severity, "warning");
    assert_eq!(diagnostic.code, "NU1903");
    assert_eq!(
        diagnostic.file_path,
        "/Users/nina/Harbor/src/Harbor.Core/Harbor.Core.csproj"
    );
    assert_eq!(diagnostic.file_name, "Harbor.Core.csproj");
    assert_eq!((diagnostic.line, diagnostic.column), (0, 0));
    assert_eq!(
        diagnostic.project_path.as_deref(),
        Some("/Users/nina/Harbor/src/Harbor.Core/Harbor.Core.csproj")
    );
    assert_eq!(diagnostic.project_name, "Harbor.Core");
    assert_eq!(diagnostic.framework.as_deref(), Some("net9.0"));
    assert_eq!(diagnostic.target_display, "Harbor.Core · net9.0");
}

#[test]
fn parses_tool_origins_without_resolving_them_as_files() {
    let msbuild = parse_build_diagnostic_line(
        "MSBUILD : error MSB1009: Project file does not exist.",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("msbuild diagnostic");
    assert_eq!(msbuild.file_path, "MSBUILD");
    assert_eq!(msbuild.file_name, "MSBUILD");
    assert_eq!(msbuild.code, "MSB1009");
    assert_eq!(msbuild.severity, "error");
    assert_eq!((msbuild.line, msbuild.column), (0, 0));

    let csc = parse_build_diagnostic_line(
        "CSC : error CS5001: Program does not contain a static 'Main' method suitable for an entry point",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("csc diagnostic");
    assert_eq!(csc.file_path, "CSC");
    assert_eq!(csc.file_name, "CSC");
    assert_eq!(csc.code, "CS5001");

    let dotnet = parse_build_diagnostic_line(
        "dotnet : warning NETSDK1045: The current .NET SDK does not support targeting .NET 10.0.",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("dotnet diagnostic");
    assert_eq!(dotnet.file_path, "dotnet");
    assert_eq!(dotnet.file_name, "dotnet");
    assert_eq!(dotnet.code, "NETSDK1045");
}

#[test]
fn parses_tool_origin_with_trailing_target_suffix() {
    let diagnostic = parse_build_diagnostic_line(
        "MSBUILD : error MSB1009: Project file does not exist. [src/Harbor.Api/Harbor.Api.csproj::TargetFramework=net9.0]",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("msbuild suffix diagnostic");
    assert_eq!(diagnostic.file_path, "MSBUILD");
    assert_eq!(diagnostic.file_name, "MSBUILD");
    assert_eq!(
        diagnostic.project_path.as_deref(),
        Some("/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj")
    );
    assert_eq!(diagnostic.project_name, "Harbor.Api");
    assert_eq!(diagnostic.framework.as_deref(), Some("net9.0"));
    assert_eq!(diagnostic.target_display, "Harbor.Api · net9.0");
    assert_eq!(
        diagnostic.message,
        "Project file does not exist."
    );
}

#[test]
fn rejects_ordinary_build_output_and_malformed_diagnostics() {
    let root = Path::new(ROOT);
    let rejected = [
        "",
        "   ",
        "Build succeeded.",
        "    0 Warning(s)",
        "    0 Error(s)",
        "Time Elapsed 00:00:03.87",
        "Harbor.Core -> /Users/nina/Harbor/src/Harbor.Core/bin/Debug/net9.0/Harbor.Core.dll",
        "  Restoring packages for Harbor.Api.csproj...",
        "error: something went wrong",
        "warning CS8602: missing marker colon",
        "foo.cs(1,2): error : missing code",
        "foo.cs(1,2): error BAD CODE: code with space",
        "foo.cs(1,2): warning CS8602 missing colon after code",
    ];
    for line in rejected {
        assert_eq!(
            parse_build_diagnostic_line(line, root, None, None),
            None,
            "line should be rejected: {line:?}"
        );
    }
}

#[test]
fn keeps_unrelated_brackets_in_message_and_parses_plain_project_suffix() {
    let message_bracket = parse_build_diagnostic_line(
        "src/Program.cs(1,2): warning CS0168: The variable 'x' is declared [preview]",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("bracket message");
    assert_eq!(
        message_bracket.message,
        "The variable 'x' is declared [preview]"
    );
    assert_eq!(message_bracket.project_path, None);

    let project_suffix = parse_build_diagnostic_line(
        "src/Program.cs(1,2): warning CS0168: The variable 'x' is declared [src/Harbor.Api/Harbor.Api.csproj]",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("project suffix");
    assert_eq!(
        project_suffix.message,
        "The variable 'x' is declared"
    );
    assert_eq!(
        project_suffix.project_path.as_deref(),
        Some("/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj")
    );
    assert_eq!(project_suffix.project_name, "Harbor.Api");
    assert_eq!(project_suffix.framework, None);
    assert_eq!(project_suffix.target_display, "Harbor.Api");
}

#[test]
fn handles_unix_paths_with_spaces_windows_paths_and_parent_segments() {
    let spaced = parse_build_diagnostic_line(
        "/Users/nina/My Projects/Harbor.Api/Services/OrderService.cs(5,3): error CS0103: bad name",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("spaced path");
    assert_eq!(
        spaced.file_path,
        "/Users/nina/My Projects/Harbor.Api/Services/OrderService.cs"
    );
    assert_eq!(spaced.file_name, "OrderService.cs");
    assert_eq!((spaced.line, spaced.column), (5, 3));

    let windows = parse_build_diagnostic_line(
        "C:\\src\\Program.cs(10,5): error CS0103: The name 'x' does not exist",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("windows path");
    assert_eq!(windows.file_path, "C:\\src\\Program.cs");
    assert_eq!(windows.file_name, "Program.cs");
    assert_eq!((windows.line, windows.column, windows.end_line, windows.end_column), (10, 5, 10, 5));
    assert_eq!(windows.code, "CS0103");

    let parent_segment = parse_build_diagnostic_line(
        "../Shared/Thing.cs(1,1): error CS0246: missing type",
        Path::new(ROOT),
        Some(Path::new(PROJECT)),
        None,
    )
    .expect("parent segment");
    assert_eq!(
        parent_segment.file_path,
        "/Users/nina/Harbor/src/Shared/Thing.cs"
    );
}

#[test]
fn maps_message_severity_to_info_and_supports_framework_only_target_display() {
    let info = parse_build_diagnostic_line(
        "src/Program.cs(1,2): message IDE0005: Remove unnecessary using",
        Path::new(ROOT),
        None,
        Some("net9.0"),
    )
    .expect("info diagnostic");
    assert_eq!(info.severity, "info");
    assert_eq!(info.code, "IDE0005");
    assert_eq!(info.project_path, None);
    assert_eq!(info.project_name, "");
    assert_eq!(info.framework.as_deref(), Some("net9.0"));
    assert_eq!(info.target_display, "net9.0");
}

#[test]
fn target_display_helper_formats_all_combinations() {
    let project = Path::new("/src/Harbor.Api/Harbor.Api.csproj");
    assert_eq!(
        target_display_for(Some(project), Some("net9.0")),
        "Harbor.Api · net9.0"
    );
    assert_eq!(target_display_for(Some(project), None), "Harbor.Api");
    assert_eq!(target_display_for(None, Some("net9.0")), "net9.0");
    assert_eq!(target_display_for(None, None), "");
    assert_eq!(
        target_display_for(Some(Path::new("Harbor.Api.csproj")), Some(" ")),
        "Harbor.Api"
    );
}

#[test]
fn registry_replaces_only_target_bucket_and_reports_cleared_rows() {
    let mut registry = BuildDiagnosticRegistry::new();
    let warning = parse_build_diagnostic_line(
        "Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference.",
        Path::new(ROOT),
        Some(Path::new(PROJECT)),
        Some("net9.0"),
    )
    .expect("warning");
    let error = parse_build_diagnostic_line(
        "Services/OrderService.cs(42,21): error CS0103: The name 'customer' does not exist in the current context.",
        Path::new(ROOT),
        Some(Path::new(PROJECT)),
        Some("net9.0"),
    )
    .expect("error");

    let first = registry.replace_target_diagnostics(
        PROJECT,
        "Harbor.Api · net9.0",
        Some("net9.0"),
        vec![warning.clone(), error.clone()],
    );
    assert_eq!(first.target_key, PROJECT);
    assert_eq!(first.target_display, "Harbor.Api · net9.0");
    assert_eq!(first.framework.as_deref(), Some("net9.0"));
    assert_eq!(first.cleared_previous_count, 0);
    assert_eq!(first.diagnostics, vec![warning.clone(), error.clone()]);
    assert_eq!(
        registry.diagnostics_for_target(PROJECT, Some("net9.0")),
        vec![warning, error]
    );

    let clean_rebuild = registry.replace_target_diagnostics(
        PROJECT,
        "Harbor.Api · net9.0",
        Some("net9.0"),
        Vec::new(),
    );
    assert_eq!(clean_rebuild.cleared_previous_count, 2);
    assert!(clean_rebuild.diagnostics.is_empty());
    assert!(registry
        .diagnostics_for_target(PROJECT, Some("net9.0"))
        .is_empty());
    assert!(registry.all_diagnostics().is_empty());
}

#[test]
fn registry_deduplicates_in_order_and_isolates_target_framework_buckets() {
    let mut registry = BuildDiagnosticRegistry::new();
    let build = parse_build_diagnostic_line(
        "1>Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference. [/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj::TargetFramework=net9.0]",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("build");
    let summary = parse_build_diagnostic_line(
        "Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference. [/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj::TargetFramework=net9.0]",
        Path::new(ROOT),
        None,
        None,
    )
    .expect("summary");
    assert_eq!(build.id, summary.id);

    let other = parse_build_diagnostic_line(
        "Services/OrderService.cs(42,21): error CS0103: The name 'customer' does not exist in the current context.",
        Path::new(ROOT),
        Some(Path::new(PROJECT)),
        Some("net9.0"),
    )
    .expect("other");
    let net8 = parse_build_diagnostic_line(
        "Services/OrderService.cs(7,1): warning CS0168: The variable 'x' is declared but never used",
        Path::new(ROOT),
        Some(Path::new(PROJECT)),
        Some("net8.0"),
    )
    .expect("net8");

    let update = registry.replace_target_diagnostics(
        PROJECT,
        "Harbor.Api · net9.0",
        Some("net9.0"),
        vec![build.clone(), summary, other.clone()],
    );
    assert_eq!(update.cleared_previous_count, 0);
    assert_eq!(update.diagnostics, vec![build.clone(), other.clone()]);

    let normalized_key = "/Users/nina/Harbor/src/../src/Harbor.Api/Harbor.Api.csproj";
    let net8_update = registry.replace_target_diagnostics(
        normalized_key,
        "Harbor.Api · net8.0",
        Some(" net8.0 "),
        vec![net8.clone()],
    );
    assert_eq!(
        net8_update.target_key,
        "/Users/nina/Harbor/src/Harbor.Api/Harbor.Api.csproj"
    );
    assert_eq!(net8_update.framework.as_deref(), Some("net8.0"));
    assert_eq!(net8_update.cleared_previous_count, 0);

    assert_eq!(
        registry.diagnostics_for_target(PROJECT, Some("net9.0")),
        vec![build.clone(), other.clone()]
    );
    assert_eq!(
        registry.diagnostics_for_target(PROJECT, Some("net8.0")),
        vec![net8.clone()]
    );
    assert_eq!(
        registry.diagnostics_for_target(PROJECT, Some("NET8.0")),
        vec![net8]
    );
    assert_eq!(
        registry.diagnostics_for_target(PROJECT, None),
        Vec::<ParsedBuildDiagnostic>::new()
    );
    assert_eq!(registry.all_diagnostics().len(), 3);

    // Replacing net9.0 leaves the net8.0 bucket intact.
    let replacement = registry.replace_target_diagnostics(
        PROJECT,
        "Harbor.Api · net9.0",
        Some("net9.0"),
        vec![other.clone()],
    );
    assert_eq!(replacement.cleared_previous_count, 2);
    assert_eq!(replacement.diagnostics, vec![other]);
    assert_eq!(
        registry.diagnostics_for_target(PROJECT, Some("net8.0")).len(),
        1
    );

    registry.clear();
    assert!(registry.all_diagnostics().is_empty());
    assert!(registry
        .diagnostics_for_target(PROJECT, Some("net9.0"))
        .is_empty());
}
