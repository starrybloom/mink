//! Offline .NET project and solution target discovery and combination selection (#92).

use std::collections::{HashMap, HashSet};
use std::env;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Component, Path, PathBuf};

use roxmltree::Document;

const MAX_XML_BYTES: u64 = 2 * 1024 * 1024;
const MAX_SCAN_DEPTH: usize = 4;
const SKIPPED_DIRS: &[&str] = &[".git", "bin", "obj", "node_modules", ".build", "target"];
const SOLUTION_FOLDER_GUIDS: &[&str] = &[
    "2150e333-8fdc-42a3-9474-1a3956d46de8",
    "66a26720-8fb5-11d2-aa7e-00c04f688dde",
];

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum DotnetTargetKind {
    Solution,
    Project,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum DotnetConfiguration {
    Debug,
    Release,
}

impl DotnetConfiguration {
    pub fn as_str(&self) -> &'static str {
        match self {
            DotnetConfiguration::Debug => "Debug",
            DotnetConfiguration::Release => "Release",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetTargetDescriptor {
    pub id: String,
    pub name: String,
    pub path: String,
    pub kind: DotnetTargetKind,
    pub frameworks: Vec<String>,
    pub is_runnable: bool,
    pub output_type: Option<String>,
    pub sdk: Option<String>,
    pub assembly_name: String,
    pub output_path: Option<String>,
    pub append_target_framework_to_output_path: bool,
    pub is_test_project: bool,
    pub member_project_paths: Vec<String>,
    pub unavailable_reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetTargetSelection {
    pub target_id: String,
    pub configuration: DotnetConfiguration,
    pub framework: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetTargetSelectionResult {
    pub selection: DotnetTargetSelection,
    pub target: Option<DotnetTargetDescriptor>,
    pub is_valid: bool,
    pub framework_reset_notice: Option<String>,
    pub preserved_configuration: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetWorkspaceTargets {
    pub workspace_path: String,
    pub targets: Vec<DotnetTargetDescriptor>,
    pub default_selection: Option<DotnetTargetSelection>,
}

pub fn discover_dotnet_targets(workspace_path: &Path) -> DotnetWorkspaceTargets {
    let is_dir = workspace_path.is_dir();
    let extension = workspace_path
        .extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase);

    if !is_dir {
        match extension.as_deref() {
            Some("sln" | "slnx") => {
                return discover_solution(workspace_path);
            }
            Some("csproj" | "fsproj" | "vbproj") => {
                return discover_single_project(workspace_path);
            }
            _ => {}
        }
    }

    discover_directory(workspace_path)
}

pub fn select_target_combination(
    targets: &DotnetWorkspaceTargets,
    current: Option<&DotnetTargetSelection>,
    target_id: &str,
    configuration: DotnetConfiguration,
    framework: Option<&str>,
) -> DotnetTargetSelectionResult {
    let preserved_configuration = current.is_some_and(|c| c.configuration == configuration);

    let Some(target) = find_target(targets, target_id) else {
        return DotnetTargetSelectionResult {
            selection: DotnetTargetSelection {
                target_id: target_id.to_string(),
                configuration,
                framework: framework.map(str::to_string),
            },
            target: None,
            is_valid: false,
            framework_reset_notice: None,
            preserved_configuration,
        };
    };

    let (effective_framework, framework_reset_notice) = match target.kind {
        DotnetTargetKind::Solution => (None, None),
        DotnetTargetKind::Project => {
            let requested = framework.and_then(|f| {
                let trimmed = f.trim();
                if trimmed.is_empty() {
                    None
                } else {
                    Some(trimmed)
                }
            });

            if let Some(req) = requested {
                if target.frameworks.iter().any(|f| f == req) {
                    (Some(req.to_string()), None)
                } else {
                    let new_framework = target.frameworks.first().cloned();
                    let notice = match &new_framework {
                        Some(new_fw) => format!(
                            "Framework reset to {new_fw} — {} does not target {req}. Configuration remains {}.",
                            target.name,
                            configuration.as_str()
                        ),
                        None => format!(
                            "Framework cleared — {} does not target {req}. Configuration remains {}.",
                            target.name,
                            configuration.as_str()
                        ),
                    };
                    (new_framework, Some(notice))
                }
            } else if let Some(old_fw) = current
                .and_then(|c| c.framework.as_deref())
                .map(str::trim)
                .filter(|f| !f.is_empty())
            {
                if target.frameworks.iter().any(|f| f == old_fw) {
                    (Some(old_fw.to_string()), None)
                } else {
                    let new_framework = target.frameworks.first().cloned();
                    let notice = match &new_framework {
                        Some(new_fw) => format!(
                            "Framework reset to {new_fw} — {} does not target {old_fw}. Configuration remains {}.",
                            target.name,
                            configuration.as_str()
                        ),
                        None => format!(
                            "Framework cleared — {} declares no target frameworks. Configuration remains {}.",
                            target.name,
                            configuration.as_str()
                        ),
                    };
                    (new_framework, Some(notice))
                }
            } else {
                (target.frameworks.first().cloned(), None)
            }
        }
    };

    DotnetTargetSelectionResult {
        selection: DotnetTargetSelection {
            target_id: target.id.clone(),
            configuration,
            framework: effective_framework,
        },
        target: Some(target.clone()),
        is_valid: true,
        framework_reset_notice,
        preserved_configuration,
    }
}

fn find_target<'a>(
    targets: &'a DotnetWorkspaceTargets,
    target_id: &str,
) -> Option<&'a DotnetTargetDescriptor> {
    if let Some(target) = targets
        .targets
        .iter()
        .find(|t| t.id == target_id || t.path == target_id)
    {
        return Some(target);
    }
    let candidate = path_to_string(&canonicalize_best(Path::new(target_id)));
    targets
        .targets
        .iter()
        .find(|t| t.path == candidate || t.id == candidate)
}

fn discover_single_project(project_path: &Path) -> DotnetWorkspaceTargets {
    let canonical_project = canonicalize_best(project_path);
    let workspace_dir = canonical_project
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| canonical_project.clone());
    let targets = vec![build_project_target(&canonical_project, None)];
    let default_selection = default_selection_for(&targets);

    DotnetWorkspaceTargets {
        workspace_path: path_to_string(&workspace_dir),
        targets,
        default_selection,
    }
}

fn discover_solution(solution_path: &Path) -> DotnetWorkspaceTargets {
    let canonical_solution = canonicalize_best(solution_path);
    let solution_dir = canonical_solution
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| canonical_solution.clone());

    let members = parse_solution_members(&canonical_solution);
    let mut project_paths: Vec<PathBuf> = Vec::new();
    let mut seen_projects = HashSet::new();
    let mut member_strings = Vec::new();

    for member in members {
        member_strings.push(path_to_string(&member));
        if is_supported_project_file(&member)
            && member.is_file()
            && seen_projects.insert(member.clone())
        {
            project_paths.push(member);
        }
    }

    let solution_target = build_solution_target(&canonical_solution, member_strings);
    let mut solution_targets = vec![solution_target];
    let mut runnable = Vec::new();
    let mut non_runnable = Vec::new();

    for path in project_paths {
        let target = build_project_target(&path, Some(&solution_dir));
        if target.is_runnable {
            runnable.push(target);
        } else {
            non_runnable.push(target);
        }
    }

    solution_targets.sort_by(compare_targets);
    runnable.sort_by(compare_targets);
    non_runnable.sort_by(compare_targets);

    let mut targets = solution_targets;
    targets.extend(runnable);
    targets.extend(non_runnable);
    let default_selection = default_selection_for(&targets);

    DotnetWorkspaceTargets {
        workspace_path: path_to_string(&solution_dir),
        targets,
        default_selection,
    }
}

fn discover_directory(directory: &Path) -> DotnetWorkspaceTargets {
    let canonical_root = canonicalize_best(directory);
    let (solution_files, project_files) = scan_directory(&canonical_root);

    let mut solutions = Vec::new();
    let mut project_paths: Vec<PathBuf> = Vec::new();
    let mut seen_projects = HashSet::new();

    for path in project_files {
        let canonical = canonicalize_best(&path);
        if seen_projects.insert(canonical.clone()) {
            project_paths.push(canonical);
        }
    }

    for solution_file in solution_files {
        let canonical_solution = canonicalize_best(&solution_file);
        let members = parse_solution_members(&canonical_solution);
        let mut member_strings = Vec::new();
        for member in members {
            member_strings.push(path_to_string(&member));
            if is_supported_project_file(&member)
                && member.is_file()
                && seen_projects.insert(member.clone())
            {
                project_paths.push(member);
            }
        }
        solutions.push(build_solution_target(
            &canonical_solution,
            member_strings,
        ));
    }

    solutions.sort_by(compare_targets);

    let mut runnable = Vec::new();
    let mut non_runnable = Vec::new();
    for path in project_paths {
        let target = build_project_target(&path, Some(&canonical_root));
        if target.is_runnable {
            runnable.push(target);
        } else {
            non_runnable.push(target);
        }
    }
    runnable.sort_by(compare_targets);
    non_runnable.sort_by(compare_targets);

    let mut targets = solutions;
    targets.extend(runnable);
    targets.extend(non_runnable);
    let default_selection = default_selection_for(&targets);

    DotnetWorkspaceTargets {
        workspace_path: path_to_string(&canonical_root),
        targets,
        default_selection,
    }
}

fn scan_directory(root: &Path) -> (Vec<PathBuf>, Vec<PathBuf>) {
    let mut solution_files = Vec::new();
    let mut project_files = Vec::new();
    let mut stack = vec![(root.to_path_buf(), 0usize)];

    while let Some((dir, depth)) = stack.pop() {
        let Ok(read_dir) = fs::read_dir(&dir) else {
            continue;
        };
        for entry in read_dir.flatten() {
            let path = entry.path();
            let Ok(file_type) = entry.file_type() else {
                continue;
            };
            if file_type.is_dir() {
                if depth >= MAX_SCAN_DEPTH {
                    continue;
                }
                let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
                if SKIPPED_DIRS.contains(&name.as_str()) {
                    continue;
                }
                stack.push((path, depth + 1));
            } else if file_type.is_file() {
                if is_supported_solution_file(&path) {
                    solution_files.push(path);
                } else if is_supported_project_file(&path) {
                    project_files.push(path);
                }
            }
        }
    }

    (solution_files, project_files)
}

fn parse_solution_members(solution_path: &Path) -> Vec<PathBuf> {
    let Some(parent) = solution_path.parent() else {
        return Vec::new();
    };
    let Ok(bytes) = read_bounded(solution_path, MAX_XML_BYTES) else {
        return Vec::new();
    };
    let is_xml = solution_path
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("slnx"));

    let raw_paths = if is_xml {
        parse_slnx_members(&bytes)
    } else {
        parse_sln_members(&bytes)
    };

    let mut members = Vec::new();
    let mut seen = HashSet::new();
    for raw in raw_paths {
        let trimmed = raw.trim();
        if trimmed.is_empty() || is_unresolved_msbuild(trimmed) {
            continue;
        }
        let normalized = trimmed.replace('\\', "/");
        let candidate = Path::new(&normalized);
        let resolved = if candidate.is_absolute() {
            candidate.to_path_buf()
        } else {
            parent.join(candidate)
        };
        let canonical = canonicalize_best(&resolved);
        if seen.insert(canonical.clone()) {
            members.push(canonical);
        }
    }
    members
}

fn parse_sln_members(bytes: &[u8]) -> Vec<String> {
    let text = decode_text(bytes);
    if contains_forbidden_xml_decl(&text) {
        return Vec::new();
    }
    let mut paths = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim_start();
        if !trimmed.starts_with("Project(") && !trimmed.to_ascii_lowercase().starts_with("project(") {
            continue;
        }
        let fields = extract_quoted_fields(trimmed);
        if fields.len() < 3 {
            continue;
        }
        let type_guid = fields[0]
            .trim()
            .trim_matches(|c| c == '{' || c == '}')
            .to_ascii_lowercase();
        if SOLUTION_FOLDER_GUIDS.contains(&type_guid.as_str()) {
            continue;
        }
        paths.push(fields[2].clone());
    }
    paths
}

fn extract_quoted_fields(line: &str) -> Vec<String> {
    let mut fields = Vec::new();
    let mut chars = line.chars();
    while let Some(c) = chars.next() {
        if c != '"' {
            continue;
        }
        let mut value = String::new();
        for next in chars.by_ref() {
            if next == '"' {
                break;
            }
            value.push(next);
        }
        fields.push(value);
    }
    fields
}

fn parse_slnx_members(bytes: &[u8]) -> Vec<String> {
    let Ok(text) = decode_xml_text(bytes) else {
        return Vec::new();
    };
    if contains_forbidden_xml_decl(&text) {
        return Vec::new();
    }
    let Ok(doc) = Document::parse(&text) else {
        return Vec::new();
    };
    let root = doc.root_element();
    if root.tag_name().name() != "Solution" {
        return Vec::new();
    }
    doc.descendants()
        .filter(|node| node.is_element() && node.tag_name().name() == "Project")
        .filter_map(|node| node.attribute("Path"))
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string)
        .collect()
}

fn build_solution_target(
    canonical_solution: &Path,
    member_project_paths: Vec<String>,
) -> DotnetTargetDescriptor {
    let name = canonical_solution
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let assembly_name = canonical_solution
        .file_stem()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let path = path_to_string(canonical_solution);

    DotnetTargetDescriptor {
        id: path.clone(),
        name,
        path,
        kind: DotnetTargetKind::Solution,
        frameworks: Vec::new(),
        is_runnable: false,
        output_type: None,
        sdk: None,
        assembly_name,
        output_path: None,
        append_target_framework_to_output_path: true,
        is_test_project: false,
        member_project_paths,
        unavailable_reason: Some("Solution · Build all".to_string()),
    }
}

fn build_project_target(
    canonical_project: &Path,
    workspace_root: Option<&Path>,
) -> DotnetTargetDescriptor {
    let path = path_to_string(canonical_project);
    let stem = canonical_project
        .file_stem()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();

    match parse_project_file(canonical_project, &stem, workspace_root) {
        Ok(facts) => DotnetTargetDescriptor {
            id: path.clone(),
            name: stem.clone(),
            path,
            kind: DotnetTargetKind::Project,
            frameworks: facts.frameworks,
            is_runnable: facts.is_runnable,
            output_type: facts.output_type,
            sdk: facts.sdk,
            assembly_name: facts.assembly_name.unwrap_or_else(|| stem.clone()),
            output_path: facts.output_path,
            append_target_framework_to_output_path: facts.append_target_framework_to_output_path,
            is_test_project: facts.is_test_project,
            member_project_paths: Vec::new(),
            unavailable_reason: facts.unavailable_reason,
        },
        Err(reason) => DotnetTargetDescriptor {
            id: path.clone(),
            name: stem.clone(),
            path,
            kind: DotnetTargetKind::Project,
            frameworks: Vec::new(),
            is_runnable: false,
            output_type: None,
            sdk: None,
            assembly_name: stem,
            output_path: None,
            append_target_framework_to_output_path: true,
            is_test_project: false,
            member_project_paths: Vec::new(),
            unavailable_reason: Some(reason.to_string()),
        },
    }
}

struct ProjectFacts {
    frameworks: Vec<String>,
    output_type: Option<String>,
    sdk: Option<String>,
    assembly_name: Option<String>,
    output_path: Option<String>,
    append_target_framework_to_output_path: bool,
    is_test_project: bool,
    is_runnable: bool,
    unavailable_reason: Option<String>,
}

const TEST_SDKS: &[&str] = &["mstest.sdk", "tunit", "tunit.sdk"];
const TEST_PACKAGES: &[&str] = &[
    "microsoft.net.test.sdk",
    "mstest",
    "mstest.testadapter",
    "mstest.testframework",
    "xunit",
    "xunit.v3",
    "xunit.v3.mtp-v1",
    "xunit.v3.mtp-v2",
    "xunit.runner.visualstudio",
    "nunit3testadapter",
    "tunit",
    "tunit.engine",
    "aspire.hosting.testing",
];
const MAX_PROPS_WALK_DEPTH: usize = 8;

/// Resolves the .NET artifacts root when an ancestor `Directory.Build.props`
/// enables `<UseArtifactsOutput>true</UseArtifactsOutput>`.
pub fn resolve_artifacts_root(project_path: &Path, workspace_root: Option<&Path>) -> Option<PathBuf> {
    let start_dir = project_path.parent()?;
    let canonical_ws = workspace_root.map(canonicalize_best);
    let mut current = canonicalize_best(start_dir);

    for _ in 0..MAX_PROPS_WALK_DEPTH {
        let props_path = current.join("Directory.Build.props");
        if props_path.is_file()
            && let Some(decision) = parse_artifacts_props(&props_path, &current)
        {
            return decision;
        }
        if let Some(ws) = &canonical_ws
            && (current == *ws || !current.starts_with(ws))
        {
            break;
        }
        let Some(parent) = current.parent() else {
            break;
        };
        if parent == current {
            break;
        }
        current = parent.to_path_buf();
    }

    None
}

/// Returns `Some(Some(root))` when enabled, `Some(None)` when explicitly
/// disabled, and `None` when the file does not set `UseArtifactsOutput` or
/// cannot be parsed safely.
fn parse_artifacts_props(props_path: &Path, props_dir: &Path) -> Option<Option<PathBuf>> {
    let bytes = read_bounded(props_path, MAX_XML_BYTES).ok()?;
    let text = decode_xml_text(&bytes).ok()?;
    if contains_forbidden_xml_decl(&text) {
        return None;
    }
    let doc = Document::parse(&text).ok()?;
    let root = doc.root_element();
    if root.tag_name().name() != "Project" {
        return None;
    }

    let mut use_artifacts: Option<String> = None;
    let mut artifacts_path: Option<String> = None;
    for group in root
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == "PropertyGroup")
    {
        if group.attribute("Condition").is_some() {
            continue;
        }
        for property in group.children().filter(|n| n.is_element()) {
            if property.attribute("Condition").is_some() {
                continue;
            }
            let value = property.text().unwrap_or("").trim();
            if value.is_empty() {
                continue;
            }
            match property.tag_name().name() {
                "UseArtifactsOutput" if use_artifacts.is_none() => {
                    use_artifacts = Some(value.to_string());
                }
                "ArtifactsPath" if artifacts_path.is_none() => {
                    artifacts_path = Some(value.to_string());
                }
                _ => {}
            }
        }
    }

    let enabled = use_artifacts?;
    if enabled.eq_ignore_ascii_case("false") {
        return Some(None);
    }
    if !enabled.eq_ignore_ascii_case("true") {
        return None;
    }

    if let Some(raw_path) = artifacts_path.as_deref() {
        let trimmed = raw_path.trim();
        if !trimmed.is_empty() && !is_unresolved_msbuild(trimmed) {
            let normalized = trimmed.replace('\\', "/");
            let candidate = Path::new(&normalized);
            let resolved = if candidate.is_absolute() {
                candidate.to_path_buf()
            } else {
                props_dir.join(candidate)
            };
            return Some(Some(lexical_normalize(&resolved)));
        }
    }

    Some(Some(props_dir.join("artifacts")))
}

#[derive(Default)]
struct RawProperties {
    target_frameworks: Option<String>,
    target_framework: Option<String>,
    output_type: Option<String>,
    assembly_name: Option<String>,
    output_path: Option<String>,
    append_tfm_to_output_path: Option<String>,
    is_test_project: Option<String>,
    testing_platform_dotnet_test_support: Option<String>,
    use_microsoft_testing_platform_runner: Option<String>,
    enable_mstest_runner: Option<String>,
    use_vstest: Option<String>,
}

impl RawProperties {
    fn record(&mut self, name: &str, value: &str) {
        if value.is_empty() {
            return;
        }
        let slot = match name {
            "TargetFrameworks" => &mut self.target_frameworks,
            "TargetFramework" => &mut self.target_framework,
            "OutputType" => &mut self.output_type,
            "AssemblyName" => &mut self.assembly_name,
            "OutputPath" => &mut self.output_path,
            "AppendTargetFrameworkToOutputPath" => &mut self.append_tfm_to_output_path,
            "IsTestProject" => &mut self.is_test_project,
            "TestingPlatformDotnetTestSupport" => &mut self.testing_platform_dotnet_test_support,
            "UseMicrosoftTestingPlatformRunner" => &mut self.use_microsoft_testing_platform_runner,
            "EnableMSTestRunner" => &mut self.enable_mstest_runner,
            "UseVSTest" => &mut self.use_vstest,
            _ => return,
        };
        if slot.is_none() {
            *slot = Some(value.to_string());
        }
    }

    fn has_test_runner_flag(&self) -> bool {
        [
            self.testing_platform_dotnet_test_support.as_deref(),
            self.use_microsoft_testing_platform_runner.as_deref(),
            self.enable_mstest_runner.as_deref(),
            self.use_vstest.as_deref(),
        ]
        .into_iter()
        .flatten()
        .any(|v| v.trim().eq_ignore_ascii_case("true"))
    }
}

struct AncestorProps {
    unconditional: RawProperties,
    conditional: RawProperties,
    scalars: HashMap<String, String>,
    has_test_package: bool,
}

fn collect_ancestor_props(project_path: &Path, workspace_root: Option<&Path>) -> AncestorProps {
    let mut collected = AncestorProps {
        unconditional: RawProperties::default(),
        conditional: RawProperties::default(),
        scalars: HashMap::new(),
        has_test_package: false,
    };
    let Some(start_dir) = project_path.parent() else {
        return collected;
    };
    let canonical_ws = workspace_root.map(canonicalize_best);
    let mut current = canonicalize_best(start_dir);

    for _ in 0..MAX_PROPS_WALK_DEPTH {
        let props_path = current.join("Directory.Build.props");
        if props_path.is_file() {
            read_props_into(&props_path, &mut collected);
        }
        if let Some(ws) = &canonical_ws {
            if current == *ws || !current.starts_with(ws) {
                break;
            }
        } else if current.join(".git").exists() {
            break;
        }
        let Some(parent) = current.parent() else {
            break;
        };
        if parent == current {
            break;
        }
        current = parent.to_path_buf();
    }

    collected
}

fn read_props_into(props_path: &Path, target: &mut AncestorProps) {
    let Ok(bytes) = read_bounded(props_path, MAX_XML_BYTES) else {
        return;
    };
    let Ok(text) = decode_xml_text(&bytes) else {
        return;
    };
    if contains_forbidden_xml_decl(&text) {
        return;
    }
    let Ok(doc) = Document::parse(&text) else {
        return;
    };
    let root = doc.root_element();
    if root.tag_name().name() != "Project" {
        return;
    }
    if has_test_package_reference(&root) {
        target.has_test_package = true;
    }
    for group in root
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == "PropertyGroup")
    {
        let group_conditional = group.attribute("Condition").is_some();
        for property in group.children().filter(|n| n.is_element()) {
            let name = property.tag_name().name();
            let value = property.text().unwrap_or("").trim();
            if value.is_empty() {
                continue;
            }
            let is_conditional = group_conditional || property.attribute("Condition").is_some();
            if is_conditional {
                target.conditional.record(name, value);
            } else {
                target.unconditional.record(name, value);
                target
                    .scalars
                    .entry(name.to_ascii_lowercase())
                    .or_insert_with(|| value.to_string());
            }
        }
    }
}

fn expand_msbuild_properties(value: &str, scalars: &HashMap<String, String>) -> String {
    let mut current = value.to_string();
    for _ in 0..4 {
        if !current.contains("$(") {
            break;
        }
        let mut next = String::with_capacity(current.len());
        let mut rest = current.as_str();
        let mut changed = false;
        while let Some(start) = rest.find("$(") {
            next.push_str(&rest[..start]);
            let after_open = &rest[start + 2..];
            if let Some(end) = after_open.find(')') {
                let name = after_open[..end].trim();
                let key = name.to_ascii_lowercase();
                if let Some(replacement) = scalars.get(&key) {
                    next.push_str(replacement);
                    changed = true;
                } else {
                    next.push_str(&rest[start..start + 2 + end + 1]);
                }
                rest = &after_open[end + 1..];
            } else {
                next.push_str(&rest[start..]);
                rest = "";
                break;
            }
        }
        next.push_str(rest);
        current = next;
        if !changed {
            break;
        }
    }
    current
}

fn parse_project_file(
    path: &Path,
    stem: &str,
    workspace_root: Option<&Path>,
) -> Result<ProjectFacts, &'static str> {
    let bytes = read_bounded(path, MAX_XML_BYTES).map_err(|_| "Project file could not be read")?;
    let text = decode_xml_text(&bytes).map_err(|_| "Project XML could not be parsed")?;
    if contains_forbidden_xml_decl(&text) {
        return Err("Project XML could not be parsed");
    }
    let doc = Document::parse(&text).map_err(|_| "Project XML could not be parsed")?;
    let root = doc.root_element();
    if root.tag_name().name() != "Project" {
        return Err("Project XML could not be parsed");
    }

    let sdk = root
        .attribute("Sdk")
        .map(|s| {
            s.split(';')
                .map(str::trim)
                .filter(|part| !part.is_empty())
                .collect::<Vec<_>>()
                .join(";")
        })
        .filter(|s| !s.is_empty());

    let mut unconditional = RawProperties::default();
    let mut conditional = RawProperties::default();
    let mut scalars: HashMap<String, String> = HashMap::new();
    if !stem.is_empty() {
        scalars.insert("msbuildprojectname".to_string(), stem.to_string());
    }

    for group in root
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == "PropertyGroup")
    {
        let group_conditional = group.attribute("Condition").is_some();
        for property in group.children().filter(|n| n.is_element()) {
            let name = property.tag_name().name();
            let value = property.text().unwrap_or("").trim();
            if value.is_empty() {
                continue;
            }
            let is_conditional = group_conditional || property.attribute("Condition").is_some();
            if is_conditional {
                conditional.record(name, value);
            } else {
                unconditional.record(name, value);
                scalars
                    .entry(name.to_ascii_lowercase())
                    .or_insert_with(|| value.to_string());
            }
        }
    }

    let ancestor = collect_ancestor_props(path, workspace_root);
    for (k, v) in ancestor.scalars {
        scalars.entry(k).or_insert(v);
    }

    let frameworks = resolve_frameworks(
        &unconditional,
        &conditional,
        &ancestor.unconditional,
        &ancestor.conditional,
        &scalars,
    );
    let output_type = [
        unconditional.output_type.as_deref(),
        conditional.output_type.as_deref(),
        ancestor.unconditional.output_type.as_deref(),
        ancestor.conditional.output_type.as_deref(),
    ]
    .into_iter()
    .flatten()
    .map(|s| expand_msbuild_properties(s.trim(), &scalars))
    .find(|s| !s.is_empty() && !is_unresolved_msbuild(s));

    let parse_bool = |raw: Option<&str>| -> Option<bool> {
        let expanded = expand_msbuild_properties(raw?.trim(), &scalars);
        if expanded.eq_ignore_ascii_case("true") {
            Some(true)
        } else if expanded.eq_ignore_ascii_case("false") {
            Some(false)
        } else {
            None
        }
    };

    let explicit_project_test = parse_bool(unconditional.is_test_project.as_deref());
    let explicit_ancestor_test = parse_bool(ancestor.unconditional.is_test_project.as_deref());
    let is_test_project = explicit_project_test.unwrap_or_else(|| {
        if is_test_sdk(sdk.as_deref())
            || unconditional.has_test_runner_flag()
            || has_test_package_reference(&root)
        {
            return true;
        }
        explicit_ancestor_test.unwrap_or_else(|| {
            ancestor.unconditional.has_test_runner_flag() || ancestor.has_test_package
        })
    });

    let append_target_framework_to_output_path = parse_bool(
        unconditional
            .append_tfm_to_output_path
            .as_deref()
            .or(ancestor.unconditional.append_tfm_to_output_path.as_deref()),
    )
    .unwrap_or(true);

    let output_path = unconditional
        .output_path
        .as_deref()
        .or(ancestor.unconditional.output_path.as_deref())
        .map(|v| expand_msbuild_properties(v.trim(), &scalars))
        .filter(|v| !v.is_empty() && !is_unresolved_msbuild(v))
        .map(|v| v.replace('\\', "/"));

    let assembly_name = unconditional
        .assembly_name
        .as_deref()
        .or(ancestor.unconditional.assembly_name.as_deref())
        .map(|v| expand_msbuild_properties(v.trim(), &scalars))
        .filter(|v| !v.is_empty() && !is_unresolved_msbuild(v));

    let is_runnable = compute_is_runnable(is_test_project, output_type.as_deref(), sdk.as_deref());
    let unavailable_reason = if is_test_project {
        Some("Test project · run from Test Explorer".to_string())
    } else if !is_runnable {
        Some("Library · not runnable".to_string())
    } else {
        None
    };

    Ok(ProjectFacts {
        frameworks,
        output_type,
        sdk,
        assembly_name,
        output_path,
        append_target_framework_to_output_path,
        is_test_project,
        is_runnable,
        unavailable_reason,
    })
}

fn resolve_frameworks(
    unconditional: &RawProperties,
    conditional: &RawProperties,
    ancestor_unconditional: &RawProperties,
    ancestor_conditional: &RawProperties,
    scalars: &HashMap<String, String>,
) -> Vec<String> {
    for raw in [
        unconditional.target_frameworks.as_deref(),
        unconditional.target_framework.as_deref(),
        conditional.target_frameworks.as_deref(),
        conditional.target_framework.as_deref(),
        ancestor_unconditional.target_frameworks.as_deref(),
        ancestor_unconditional.target_framework.as_deref(),
        ancestor_conditional.target_frameworks.as_deref(),
        ancestor_conditional.target_framework.as_deref(),
    ]
    .into_iter()
    .flatten()
    {
        let expanded = expand_msbuild_properties(raw, scalars);
        let frameworks = split_frameworks(&expanded);
        if !frameworks.is_empty() {
            return frameworks;
        }
    }
    Vec::new()
}

fn split_frameworks(raw: &str) -> Vec<String> {
    let mut frameworks = Vec::new();
    for part in raw.split(';') {
        let trimmed = part.trim();
        if trimmed.is_empty() || is_unresolved_msbuild(trimmed) {
            continue;
        }
        if !frameworks.iter().any(|f| f == trimmed) {
            frameworks.push(trimmed.to_string());
        }
    }
    frameworks
}

fn is_unresolved_msbuild(value: &str) -> bool {
    value.contains("$(") || value.contains("@(") || value.contains("%(")
}

fn is_test_sdk(sdk: Option<&str>) -> bool {
    sdk.is_some_and(|raw| {
        raw.split(';').any(|segment| {
            let trimmed = segment.trim();
            let base = trimmed
                .split('/')
                .next()
                .unwrap_or(trimmed)
                .trim()
                .to_ascii_lowercase();
            TEST_SDKS.contains(&base.as_str())
        })
    })
}

fn has_test_package_reference(root: &roxmltree::Node<'_, '_>) -> bool {
    root.children()
        .filter(|n| n.is_element() && n.tag_name().name() == "ItemGroup")
        .flat_map(|group| group.children())
        .filter(|n| n.is_element() && n.tag_name().name() == "PackageReference")
        .filter_map(|pkg| pkg.attribute("Include"))
        .any(|include| {
            let normalized = include.trim().to_ascii_lowercase();
            TEST_PACKAGES.contains(&normalized.as_str())
        })
}

fn compute_is_runnable(
    is_test_project: bool,
    output_type: Option<&str>,
    sdk: Option<&str>,
) -> bool {
    if is_test_project {
        return false;
    }
    if let Some(output_type) = output_type {
        if output_type.eq_ignore_ascii_case("Exe") || output_type.eq_ignore_ascii_case("WinExe") {
            return true;
        }
        if output_type.eq_ignore_ascii_case("Library") || output_type.eq_ignore_ascii_case("Module")
        {
            return false;
        }
    }
    sdk.is_some_and(|raw| {
        raw.split(';').any(|segment| {
            let trimmed = segment.trim();
            let base = trimmed.split('/').next().unwrap_or(trimmed).trim();
            base.eq_ignore_ascii_case("Microsoft.NET.Sdk.Web")
                || base.eq_ignore_ascii_case("Microsoft.NET.Sdk.Worker")
                || base.eq_ignore_ascii_case("Microsoft.NET.Sdk.BlazorWebAssembly")
        })
    })
}

fn default_selection_for(targets: &[DotnetTargetDescriptor]) -> Option<DotnetTargetSelection> {
    let target = targets
        .iter()
        .find(|t| t.kind == DotnetTargetKind::Project && t.is_runnable)
        .or_else(|| targets.iter().find(|t| t.kind == DotnetTargetKind::Solution))
        .or_else(|| targets.iter().find(|t| t.kind == DotnetTargetKind::Project))?;

    let framework = match target.kind {
        DotnetTargetKind::Solution => None,
        DotnetTargetKind::Project => target.frameworks.first().cloned(),
    };

    Some(DotnetTargetSelection {
        target_id: target.id.clone(),
        configuration: DotnetConfiguration::Debug,
        framework,
    })
}

fn compare_targets(a: &DotnetTargetDescriptor, b: &DotnetTargetDescriptor) -> std::cmp::Ordering {
    a.name
        .to_ascii_lowercase()
        .cmp(&b.name.to_ascii_lowercase())
        .then_with(|| a.name.cmp(&b.name))
        .then_with(|| a.id.cmp(&b.id))
}

fn canonicalize_best(path: &Path) -> PathBuf {
    if let Ok(canonical) = fs::canonicalize(path) {
        return canonical;
    }
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    lexical_normalize(&absolute)
}

fn lexical_normalize(path: &Path) -> PathBuf {
    let mut result = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                result.pop();
            }
            other => result.push(other.as_os_str()),
        }
    }
    result
}

fn path_to_string(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

fn extension_lower(path: &Path) -> Option<String> {
    path.extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase)
}

fn is_supported_solution_file(path: &Path) -> bool {
    extension_lower(path).is_some_and(|ext| ext == "sln" || ext == "slnx")
}

fn is_supported_project_file(path: &Path) -> bool {
    extension_lower(path).is_some_and(|ext| matches!(ext.as_str(), "csproj" | "fsproj" | "vbproj"))
}

fn read_bounded(path: &Path, limit: u64) -> Result<Vec<u8>, ()> {
    let file = File::open(path).map_err(|_| ())?;
    let metadata = file.metadata().map_err(|_| ())?;
    if metadata.len() > limit {
        return Err(());
    }
    let mut bytes = Vec::new();
    file.take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| ())?;
    if bytes.len() as u64 > limit {
        return Err(());
    }
    Ok(bytes)
}

fn decode_xml_text(bytes: &[u8]) -> Result<String, ()> {
    if bytes.starts_with(&[0xFF, 0xFE]) {
        if (bytes.len() - 2) % 2 != 0 {
            return Err(());
        }
        let units: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|chunk| u16::from_le_bytes([chunk[0], chunk[1]]))
            .collect();
        return String::from_utf16(&units).map_err(|_| ());
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        if (bytes.len() - 2) % 2 != 0 {
            return Err(());
        }
        let units: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|chunk| u16::from_be_bytes([chunk[0], chunk[1]]))
            .collect();
        return String::from_utf16(&units).map_err(|_| ());
    }
    let slice = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF][..]).unwrap_or(bytes);
    String::from_utf8(slice.to_vec()).map_err(|_| ())
}

fn decode_text(bytes: &[u8]) -> String {
    decode_xml_text(bytes).unwrap_or_else(|_| String::from_utf8_lossy(bytes).into_owned())
}

fn contains_forbidden_xml_decl(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    lower.contains("<!doctype") || lower.contains("<!entity")
}
