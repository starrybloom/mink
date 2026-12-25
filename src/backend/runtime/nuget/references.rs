//! Offline direct package reference inspection (#101) and transitive
//! dependency graph inspection from project.assets.json (#106).

use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::path::{Path, PathBuf};

use roxmltree::{Document, Node};
use serde_json::Value;

use super::{
    MAX_XML_BYTES, canonicalize_best, contains_forbidden_xml_decl, decode_xml_text,
    lexical_normalize, metadata, node_line, path_to_string, read_bounded,
};

const MAX_ASSETS_BYTES: u64 = 32 * 1024 * 1024;
const MAX_SCAN_DEPTH: usize = 6;
const MAX_SCAN_PROJECTS: usize = 2000;
const SKIPPED_DIRS: &[&str] = &[
    ".git",
    "bin",
    "obj",
    "node_modules",
    ".build",
    "target",
    ".vs",
];

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetVersionProvenance {
    Inline,
    CentralInherited,
    CentralOverride,
    Conditional,
    Unresolved,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetDirectPackageReference {
    pub package_id: String,
    pub declared_version: Option<String>,
    pub resolved_version: Option<String>,
    pub provenance: NugetVersionProvenance,
    pub provenance_detail: String,
    pub declared_file_path: String,
    pub declared_file_name: String,
    pub declared_line: Option<u32>,
    pub condition: Option<String>,
    pub is_condition_active: Option<bool>,
    pub is_centrally_managed: bool,
    pub shared_project_names: Vec<String>,
    pub is_editable_direct: bool,
    pub metadata: Option<super::metadata::NugetPackageMetadata>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetTransitiveDependency {
    pub package_id: String,
    pub resolved_version: String,
    pub required_by: String,
    pub required_by_detail: String,
    pub resolution_chain: Vec<String>,
    pub metadata: Option<super::metadata::NugetPackageMetadata>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetProjectReferencesReport {
    pub project_path: String,
    pub project_name: String,
    pub target_frameworks: Vec<String>,
    pub manages_versions_centrally: bool,
    pub central_packages_file: Option<String>,
    pub direct_references: Vec<NugetDirectPackageReference>,
    pub transitive_dependencies: Vec<NugetTransitiveDependency>,
    pub error: Option<String>,
}

#[derive(Clone)]
struct RawReference {
    package_id: String,
    version_raw: Option<String>,
    version_override_raw: Option<String>,
    condition: Option<String>,
    declared_file_path: String,
    declared_file_name: String,
    declared_line: Option<u32>,
    is_update: bool,
}

#[derive(Default)]
struct FileData {
    unconditional: HashMap<String, String>,
    conditional: HashMap<String, String>,
    references: Vec<RawReference>,
    imports: Vec<String>,
}

struct PropsFileData {
    path: PathBuf,
    data: FileData,
}

#[derive(Clone)]
struct RawCentralVersion {
    id_lower: String,
    raw_version: Option<String>,
    condition: Option<String>,
    line: Option<u32>,
    file_path: String,
    file_name: String,
}

struct CentralFileData {
    unconditional: HashMap<String, String>,
    conditional: HashMap<String, String>,
    versions: Vec<RawCentralVersion>,
}

#[derive(Clone)]
enum VersionExpansion {
    Absent,
    Resolved(String),
    Unresolved(String),
}

#[derive(Clone)]
struct CentralPackage {
    version: VersionExpansion,
    file_path: String,
    file_name: String,
    line: Option<u32>,
}

pub fn inspect_references(
    project_path: &Path,
    workspace_root: Option<&Path>,
) -> NugetProjectReferencesReport {
    let canonical_project = canonicalize_best(project_path);
    let project_path_string = path_to_string(&canonical_project);
    let project_name = canonical_project
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let project_dir = canonical_project
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| canonical_project.clone());
    let project_file_name = canonical_project
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| project_name.clone());

    let canonical_workspace = workspace_root.map(|root| {
        let canonical = canonicalize_best(root);
        if canonical.is_file() {
            canonical
                .parent()
                .map(Path::to_path_buf)
                .unwrap_or(canonical)
        } else {
            canonical
        }
    });

    let error_report = |error: String| NugetProjectReferencesReport {
        project_path: project_path_string.clone(),
        project_name: project_name.clone(),
        target_frameworks: Vec::new(),
        manages_versions_centrally: false,
        central_packages_file: None,
        direct_references: Vec::new(),
        transitive_dependencies: Vec::new(),
        error: Some(error),
    };

    let project_bytes = match read_bounded(&canonical_project, MAX_XML_BYTES) {
        Ok(bytes) => bytes,
        Err(()) => return error_report("Project file could not be read.".to_string()),
    };
    let project_text = match decode_xml_text(&project_bytes) {
        Ok(text) => text,
        Err(()) => return error_report("Project XML could not be parsed".to_string()),
    };
    if contains_forbidden_xml_decl(&project_text) {
        return error_report("Project XML could not be parsed".to_string());
    }
    let project_doc = match Document::parse(&project_text) {
        Ok(doc) => doc,
        Err(_) => return error_report("Project XML could not be parsed".to_string()),
    };
    let project_root = project_doc.root_element();
    if !project_root
        .tag_name()
        .name()
        .eq_ignore_ascii_case("Project")
    {
        return error_report("Project XML could not be parsed".to_string());
    }

    let project_data = collect_file_data(project_root, &project_path_string, &project_file_name);

    let props_paths = ancestor_props_files(&project_dir, canonical_workspace.as_deref());
    let props_files: Vec<PropsFileData> = props_paths
        .into_iter()
        .filter_map(|path| {
            let canonical = canonicalize_best(&path);
            let path_string = path_to_string(&canonical);
            let file_name = canonical
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
                .unwrap_or_default();
            parse_props_file(&canonical, &path_string, &file_name).map(|data| PropsFileData {
                path: canonical,
                data,
            })
        })
        .collect();

    let central_path = find_central_packages_file(
        &project_dir,
        canonical_workspace.as_deref(),
        &project_data,
        &props_files,
    );
    let central_file_data = central_path
        .as_ref()
        .and_then(|path| parse_central_file(path));

    let mut properties: HashMap<String, String> = HashMap::new();
    properties.insert("msbuildprojectname".to_string(), project_name.clone());
    properties.insert(
        "msbuildprojectdirectory".to_string(),
        path_to_string(&project_dir),
    );
    for props in props_files.iter().rev() {
        for (key, value) in &props.data.unconditional {
            properties.insert(key.clone(), value.clone());
        }
    }
    if let Some(central) = &central_file_data {
        for (key, value) in &central.unconditional {
            properties.insert(key.clone(), value.clone());
        }
    }
    for (key, value) in &project_data.unconditional {
        properties.insert(key.clone(), value.clone());
    }

    let mut ancestor_unconditional: HashMap<String, String> = HashMap::new();
    let mut ancestor_conditional: HashMap<String, String> = HashMap::new();
    for props in &props_files {
        for (key, value) in &props.data.unconditional {
            ancestor_unconditional
                .entry(key.clone())
                .or_insert_with(|| value.clone());
        }
        for (key, value) in &props.data.conditional {
            ancestor_conditional
                .entry(key.clone())
                .or_insert_with(|| value.clone());
        }
    }

    let target_frameworks = resolve_target_frameworks(
        &project_data,
        &ancestor_unconditional,
        &ancestor_conditional,
        &properties,
    );

    let manages_versions_centrally = project_data
        .unconditional
        .get("managepackageversionscentrally")
        .or_else(|| {
            central_file_data
                .as_ref()
                .and_then(|central| central.unconditional.get("managepackageversionscentrally"))
        })
        .or_else(|| ancestor_unconditional.get("managepackageversionscentrally"))
        .is_some_and(|value| value.trim().eq_ignore_ascii_case("true"));

    let mut central_packages: HashMap<String, CentralPackage> = HashMap::new();
    if let Some(central) = &central_file_data {
        for raw_version in &central.versions {
            if let Some(condition) = raw_version.condition.as_deref() {
                if evaluate_condition(condition, &target_frameworks, &project_name) == Some(false) {
                    continue;
                }
            }
            let expansion = expand_version_option(raw_version.raw_version.as_deref(), &properties);
            central_packages.insert(
                raw_version.id_lower.clone(),
                CentralPackage {
                    version: expansion,
                    file_path: raw_version.file_path.clone(),
                    file_name: raw_version.file_name.clone(),
                    line: raw_version.line,
                },
            );
        }
    }

    let mut merged_references = merge_references(&project_data.references, &props_files);

    let mut shared_by_package: HashMap<String, Vec<String>> = HashMap::new();
    if let Some(workspace) = canonical_workspace.as_deref() {
        if manages_versions_centrally && !central_packages.is_empty() {
            let sibling_usage = scan_sibling_package_usage(workspace, &canonical_project);
            for id_lower in central_packages.keys() {
                let mut names: Vec<String> = sibling_usage
                    .iter()
                    .filter(|(_, ids)| ids.contains(id_lower))
                    .map(|(name, _)| name.clone())
                    .collect();
                names.sort_by(|a, b| {
                    a.to_ascii_lowercase()
                        .cmp(&b.to_ascii_lowercase())
                        .then_with(|| a.cmp(b))
                });
                names.dedup();
                if !names.is_empty() {
                    shared_by_package.insert(id_lower.clone(), names);
                }
            }
        }
    }

    let mut direct_references = Vec::with_capacity(merged_references.len());
    for raw in merged_references.drain(..) {
        let id_lower = raw.package_id.to_ascii_lowercase();
        let version_expansion = expand_version_option(raw.version_raw.as_deref(), &properties);
        let override_expansion =
            expand_version_option(raw.version_override_raw.as_deref(), &properties);
        let central_entry = if manages_versions_centrally {
            central_packages.get(&id_lower)
        } else {
            None
        };

        let mut provenance;
        let mut provenance_detail;
        let mut declared_version: Option<String> = None;
        let mut resolved_version: Option<String> = None;
        let mut declared_file_path = raw.declared_file_path.clone();
        let mut declared_file_name = raw.declared_file_name.clone();
        let mut declared_line = raw.declared_line;
        let mut is_centrally_managed = false;
        let mut is_editable_direct = false;

        if let VersionExpansion::Resolved(version) = &override_expansion {
            provenance = NugetVersionProvenance::CentralOverride;
            declared_version = Some(version.clone());
            resolved_version = Some(version.clone());
            is_centrally_managed = manages_versions_centrally;
            is_editable_direct = true;
            provenance_detail = match central_entry {
                Some(central) => match &central.version {
                    VersionExpansion::Resolved(central_version) => format!(
                        "VersionOverride {} overrides central version {} from {}.",
                        version, central_version, central.file_name
                    ),
                    _ => format!("VersionOverride {} declared on PackageReference.", version),
                },
                None => format!("VersionOverride {} declared on PackageReference.", version),
            };
        } else if let VersionExpansion::Unresolved(expression) = &override_expansion {
            provenance = NugetVersionProvenance::Unresolved;
            declared_version = Some(expression.clone());
            provenance_detail = format!(
                "Version expression {} could not be resolved offline.",
                expression
            );
        } else if let VersionExpansion::Resolved(version) = &version_expansion {
            provenance = NugetVersionProvenance::Inline;
            declared_version = Some(version.clone());
            resolved_version = Some(version.clone());
            is_editable_direct = true;
            provenance_detail = format!("Declared inline in {}.", raw.declared_file_name);
        } else if let VersionExpansion::Unresolved(expression) = &version_expansion {
            provenance = NugetVersionProvenance::Unresolved;
            declared_version = Some(expression.clone());
            provenance_detail = format!(
                "Version expression {} could not be resolved offline.",
                expression
            );
        } else if let Some(central) = central_entry {
            match &central.version {
                VersionExpansion::Resolved(version) => {
                    provenance = NugetVersionProvenance::CentralInherited;
                    declared_version = Some(version.clone());
                    resolved_version = Some(version.clone());
                    is_centrally_managed = true;
                    is_editable_direct = false;
                    declared_file_path = central.file_path.clone();
                    declared_file_name = central.file_name.clone();
                    declared_line = central.line;
                    provenance_detail = format!(
                        "Shared central version {} from {}.",
                        version, central.file_name
                    );
                }
                VersionExpansion::Unresolved(expression) => {
                    provenance = NugetVersionProvenance::Unresolved;
                    declared_version = Some(expression.clone());
                    declared_file_path = central.file_path.clone();
                    declared_file_name = central.file_name.clone();
                    declared_line = central.line;
                    provenance_detail = format!(
                        "Central version expression {} could not be resolved offline.",
                        expression
                    );
                }
                VersionExpansion::Absent => {
                    provenance = NugetVersionProvenance::Unresolved;
                    declared_file_path = central.file_path.clone();
                    declared_file_name = central.file_name.clone();
                    declared_line = central.line;
                    provenance_detail =
                        "Central PackageVersion does not declare a Version.".to_string();
                }
            }
        } else {
            provenance = NugetVersionProvenance::Unresolved;
            provenance_detail =
                "No Version attribute or VersionOverride; no matching PackageVersion in Directory.Packages.props."
                    .to_string();
        }

        let condition = raw.condition.clone();
        let is_condition_active = condition
            .as_deref()
            .and_then(|value| evaluate_condition(value, &target_frameworks, &project_name));
        if condition.is_some() && provenance != NugetVersionProvenance::Unresolved {
            provenance = NugetVersionProvenance::Conditional;
            let condition_text = condition.as_deref().unwrap_or("");
            let scope = if target_frameworks.is_empty() {
                "project".to_string()
            } else {
                target_frameworks.join(", ")
            };
            provenance_detail = match is_condition_active {
                Some(true) => format!("Condition {} is active for {}.", condition_text, scope),
                Some(false) => {
                    format!("Condition {} is not active for {}.", condition_text, scope)
                }
                None => format!(
                    "Condition {} could not be evaluated offline.",
                    condition_text
                ),
            };
        }

        let shared_project_names = if is_centrally_managed {
            shared_by_package
                .get(&id_lower)
                .cloned()
                .unwrap_or_default()
        } else {
            Vec::new()
        };

        let metadata = resolved_version
            .as_deref()
            .and_then(|version| metadata::read_local_package_metadata(&raw.package_id, version));

        direct_references.push(NugetDirectPackageReference {
            package_id: raw.package_id,
            declared_version,
            resolved_version,
            provenance,
            provenance_detail,
            declared_file_path,
            declared_file_name,
            declared_line,
            condition,
            is_condition_active,
            is_centrally_managed,
            shared_project_names,
            is_editable_direct,
            metadata,
        });
    }

    let direct_ids: HashSet<String> = direct_references
        .iter()
        .map(|reference| reference.package_id.to_ascii_lowercase())
        .collect();
    let transitive_dependencies =
        parse_transitive_assets(&project_dir, &project_name, &direct_ids, &target_frameworks);

    NugetProjectReferencesReport {
        project_path: project_path_string,
        project_name,
        target_frameworks,
        manages_versions_centrally,
        central_packages_file: central_path.map(|path| path_to_string(&path)),
        direct_references,
        transitive_dependencies,
        error: None,
    }
}

#[uniffi::export]
pub fn nuget_inspect_references(
    project_path: String,
    workspace_root: Option<String>,
) -> NugetProjectReferencesReport {
    inspect_references(
        Path::new(&project_path),
        workspace_root.as_deref().map(Path::new),
    )
}

fn attribute_ci<'a>(node: Node<'a, '_>, name: &str) -> Option<&'a str> {
    node.attributes()
        .find(|attribute| attribute.name().eq_ignore_ascii_case(name))
        .map(|attribute| attribute.value())
}

fn collect_file_data(root: Node<'_, '_>, file_path: &str, file_name: &str) -> FileData {
    let mut data = FileData::default();
    for child in root.children().filter(|node| node.is_element()) {
        let tag = child.tag_name().name();
        if tag.eq_ignore_ascii_case("PropertyGroup") {
            let group_conditional = attribute_ci(child, "Condition")
                .map(str::trim)
                .filter(|value| !value.is_empty());
            for property in child.children().filter(|node| node.is_element()) {
                let name = property.tag_name().name().to_ascii_lowercase();
                let value = property.text().unwrap_or("").trim();
                if value.is_empty() {
                    continue;
                }
                let is_conditional = group_conditional.is_some()
                    || attribute_ci(property, "Condition")
                        .map(str::trim)
                        .is_some_and(|value| !value.is_empty());
                if is_conditional {
                    data.conditional.insert(name, value.to_string());
                } else {
                    data.unconditional.insert(name, value.to_string());
                }
            }
        } else if tag.eq_ignore_ascii_case("ItemGroup") {
            let group_conditional = attribute_ci(child, "Condition")
                .map(str::trim)
                .filter(|value| !value.is_empty());
            for item in child.children().filter(|node| node.is_element()) {
                if item
                    .tag_name()
                    .name()
                    .eq_ignore_ascii_case("PackageReference")
                {
                    if let Some(reference) =
                        parse_raw_reference(item, group_conditional, file_path, file_name)
                    {
                        data.references.push(reference);
                    }
                }
            }
        } else if tag.eq_ignore_ascii_case("Import") {
            if let Some(import_path) = attribute_ci(child, "Project") {
                let trimmed = import_path.trim();
                if !trimmed.is_empty() {
                    data.imports.push(trimmed.to_string());
                }
            }
        }
    }
    data
}

fn parse_raw_reference(
    node: Node<'_, '_>,
    group_condition: Option<&str>,
    file_path: &str,
    file_name: &str,
) -> Option<RawReference> {
    let include = attribute_ci(node, "Include")
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let update = attribute_ci(node, "Update")
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let (package_id, is_update) = match (include, update) {
        (Some(id), _) => (id.to_string(), false),
        (None, Some(id)) => (id.to_string(), true),
        (None, None) => return None,
    };

    let mut version_attr = attribute_ci(node, "Version")
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string);
    let mut override_attr = attribute_ci(node, "VersionOverride")
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string);
    for child in node.children().filter(|node| node.is_element()) {
        let tag = child.tag_name().name();
        if tag.eq_ignore_ascii_case("Version") && version_attr.is_none() {
            let value = child.text().unwrap_or("").trim();
            if !value.is_empty() {
                version_attr = Some(value.to_string());
            }
        } else if tag.eq_ignore_ascii_case("VersionOverride") && override_attr.is_none() {
            let value = child.text().unwrap_or("").trim();
            if !value.is_empty() {
                override_attr = Some(value.to_string());
            }
        }
    }

    let element_condition = attribute_ci(node, "Condition")
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let condition = match (group_condition, element_condition) {
        (Some(group), Some(element)) => Some(format!("({group}) And ({element})")),
        (Some(group), None) => Some(group.to_string()),
        (None, Some(element)) => Some(element.to_string()),
        (None, None) => None,
    };

    Some(RawReference {
        package_id,
        version_raw: version_attr,
        version_override_raw: override_attr,
        condition,
        declared_file_path: file_path.to_string(),
        declared_file_name: file_name.to_string(),
        declared_line: node_line(node),
        is_update,
    })
}

fn ancestor_props_files(project_dir: &Path, workspace_root: Option<&Path>) -> Vec<PathBuf> {
    let mut files = Vec::new();
    let mut current = project_dir.to_path_buf();
    for _ in 0..64 {
        let candidate = current.join("Directory.Build.props");
        if candidate.is_file() {
            files.push(candidate);
        }
        if let Some(workspace) = workspace_root {
            if current == workspace || !current.starts_with(workspace) {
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
    files
}

fn parse_props_file(path: &Path, path_string: &str, file_name: &str) -> Option<FileData> {
    let bytes = read_bounded(path, MAX_XML_BYTES).ok()?;
    let text = decode_xml_text(&bytes).ok()?;
    if contains_forbidden_xml_decl(&text) {
        return None;
    }
    let doc = Document::parse(&text).ok()?;
    let root = doc.root_element();
    if !root.tag_name().name().eq_ignore_ascii_case("Project") {
        return None;
    }
    Some(collect_file_data(root, path_string, file_name))
}

fn find_central_packages_file(
    project_dir: &Path,
    workspace_root: Option<&Path>,
    project_data: &FileData,
    props_files: &[PropsFileData],
) -> Option<PathBuf> {
    let mut imports: Vec<PathBuf> = Vec::new();
    for import in &project_data.imports {
        if let Some(resolved) = resolve_import_path(project_dir, import) {
            imports.push(resolved);
        }
    }
    for props in props_files {
        let base = props
            .path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| props.path.clone());
        for import in &props.data.imports {
            if let Some(resolved) = resolve_import_path(&base, import) {
                imports.push(resolved);
            }
        }
    }
    for import in imports {
        if import.is_file() {
            let is_central_name = import
                .file_name()
                .map(|name| {
                    name.to_string_lossy()
                        .eq_ignore_ascii_case("Directory.Packages.props")
                })
                .unwrap_or(false);
            if is_central_name {
                return Some(canonicalize_best(&import));
            }
        }
    }

    let mut current = project_dir.to_path_buf();
    for _ in 0..64 {
        let candidate = current.join("Directory.Packages.props");
        if candidate.is_file() {
            return Some(canonicalize_best(&candidate));
        }
        if let Some(workspace) = workspace_root {
            if current == workspace || !current.starts_with(workspace) {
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
    None
}

fn resolve_import_path(base_dir: &Path, raw: &str) -> Option<PathBuf> {
    let mut trimmed = raw.trim().to_string();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(stripped) = trimmed
        .strip_prefix("$(MSBuildThisFileDirectory)")
        .or_else(|| {
            trimmed.strip_prefix("$(MSBuildThisFileDirectory)".to_ascii_lowercase().as_str())
        })
    {
        let base = path_to_string(base_dir);
        trimmed = format!("{base}/{}", stripped.trim_start_matches(['/', '\\']));
    }
    let normalized = trimmed.replace('\\', "/");
    let candidate = Path::new(&normalized);
    let joined = if candidate.is_absolute() {
        candidate.to_path_buf()
    } else {
        base_dir.join(candidate)
    };
    Some(lexical_normalize(&joined))
}

fn parse_central_file(path: &Path) -> Option<CentralFileData> {
    let bytes = read_bounded(path, MAX_XML_BYTES).ok()?;
    let text = decode_xml_text(&bytes).ok()?;
    if contains_forbidden_xml_decl(&text) {
        return None;
    }
    let doc = Document::parse(&text).ok()?;
    let root = doc.root_element();
    if !root.tag_name().name().eq_ignore_ascii_case("Project") {
        return None;
    }
    let file_path = path_to_string(path);
    let file_name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    let mut data = CentralFileData {
        unconditional: HashMap::new(),
        conditional: HashMap::new(),
        versions: Vec::new(),
    };
    for child in root.children().filter(|node| node.is_element()) {
        let tag = child.tag_name().name();
        if tag.eq_ignore_ascii_case("PropertyGroup") {
            let group_conditional = attribute_ci(child, "Condition")
                .map(str::trim)
                .filter(|value| !value.is_empty());
            for property in child.children().filter(|node| node.is_element()) {
                let name = property.tag_name().name().to_ascii_lowercase();
                let value = property.text().unwrap_or("").trim();
                if value.is_empty() {
                    continue;
                }
                let is_conditional = group_conditional.is_some()
                    || attribute_ci(property, "Condition")
                        .map(str::trim)
                        .is_some_and(|value| !value.is_empty());
                if is_conditional {
                    data.conditional.insert(name, value.to_string());
                } else {
                    data.unconditional.insert(name, value.to_string());
                }
            }
        } else if tag.eq_ignore_ascii_case("ItemGroup") {
            let group_conditional = attribute_ci(child, "Condition")
                .map(str::trim)
                .filter(|value| !value.is_empty());
            for item in child.children().filter(|node| node.is_element()) {
                if !item
                    .tag_name()
                    .name()
                    .eq_ignore_ascii_case("PackageVersion")
                {
                    continue;
                }
                let Some(id) = attribute_ci(item, "Include")
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .or_else(|| {
                        attribute_ci(item, "Update")
                            .map(str::trim)
                            .filter(|value| !value.is_empty())
                    })
                else {
                    continue;
                };
                let mut raw_version = attribute_ci(item, "Version")
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .map(str::to_string);
                if raw_version.is_none() {
                    for version_child in item.children().filter(|node| node.is_element()) {
                        if version_child
                            .tag_name()
                            .name()
                            .eq_ignore_ascii_case("Version")
                        {
                            let value = version_child.text().unwrap_or("").trim();
                            if !value.is_empty() {
                                raw_version = Some(value.to_string());
                            }
                        }
                    }
                }
                let element_condition = attribute_ci(item, "Condition")
                    .map(str::trim)
                    .filter(|value| !value.is_empty());
                let condition = match (group_conditional, element_condition) {
                    (Some(group), Some(element)) => Some(format!("({group}) And ({element})")),
                    (Some(group), None) => Some(group.to_string()),
                    (None, Some(element)) => Some(element.to_string()),
                    (None, None) => None,
                };
                data.versions.push(RawCentralVersion {
                    id_lower: id.to_ascii_lowercase(),
                    raw_version,
                    condition,
                    line: node_line(item),
                    file_path: file_path.clone(),
                    file_name: file_name.clone(),
                });
            }
        }
    }
    Some(data)
}

fn resolve_target_frameworks(
    project_data: &FileData,
    ancestor_unconditional: &HashMap<String, String>,
    ancestor_conditional: &HashMap<String, String>,
    properties: &HashMap<String, String>,
) -> Vec<String> {
    let candidates = [
        project_data.unconditional.get("targetframeworks"),
        project_data.unconditional.get("targetframework"),
        project_data.conditional.get("targetframeworks"),
        project_data.conditional.get("targetframework"),
        ancestor_unconditional.get("targetframeworks"),
        ancestor_unconditional.get("targetframework"),
        ancestor_conditional.get("targetframeworks"),
        ancestor_conditional.get("targetframework"),
    ];
    for raw in candidates.into_iter().flatten() {
        let expanded = expand_msbuild_properties(raw.trim(), properties);
        let mut frameworks = Vec::new();
        for part in expanded.split(';') {
            let trimmed = part.trim();
            if trimmed.is_empty() || contains_msbuild_expression(trimmed) {
                continue;
            }
            if !frameworks.iter().any(|existing| existing == trimmed) {
                frameworks.push(trimmed.to_string());
            }
        }
        if !frameworks.is_empty() {
            return frameworks;
        }
    }
    Vec::new()
}

fn merge_references(
    project_references: &[RawReference],
    props_files: &[PropsFileData],
) -> Vec<RawReference> {
    let mut merged: Vec<RawReference> = Vec::new();
    let mut index_by_id: HashMap<String, usize> = HashMap::new();

    for raw in project_references {
        let id_lower = raw.package_id.to_ascii_lowercase();
        if raw.is_update {
            if let Some(&index) = index_by_id.get(&id_lower) {
                apply_update(&mut merged[index], raw);
            } else if raw.version_raw.is_some() || raw.version_override_raw.is_some() {
                let mut declaration = raw.clone();
                declaration.is_update = false;
                index_by_id.insert(id_lower, merged.len());
                merged.push(declaration);
            }
        } else if let Some(&index) = index_by_id.get(&id_lower) {
            merged[index] = raw.clone();
        } else {
            index_by_id.insert(id_lower, merged.len());
            merged.push(raw.clone());
        }
    }

    for props in props_files {
        for raw in &props.data.references {
            let id_lower = raw.package_id.to_ascii_lowercase();
            if raw.is_update {
                if let Some(&index) = index_by_id.get(&id_lower) {
                    apply_update(&mut merged[index], raw);
                } else if raw.version_raw.is_some() || raw.version_override_raw.is_some() {
                    let mut declaration = raw.clone();
                    declaration.is_update = false;
                    index_by_id.insert(id_lower, merged.len());
                    merged.push(declaration);
                }
            } else if !index_by_id.contains_key(&id_lower) {
                index_by_id.insert(id_lower, merged.len());
                merged.push(raw.clone());
            }
        }
    }

    merged
}

fn apply_update(target: &mut RawReference, update: &RawReference) {
    if update.version_override_raw.is_some() {
        target.version_override_raw = update.version_override_raw.clone();
    }
    if update.version_raw.is_some() {
        target.version_raw = update.version_raw.clone();
    }
    if update.version_override_raw.is_some() || update.version_raw.is_some() {
        target.declared_file_path = update.declared_file_path.clone();
        target.declared_file_name = update.declared_file_name.clone();
        target.declared_line = update.declared_line;
    }
    if update.condition.is_some() {
        target.condition = update.condition.clone();
    }
}

fn expand_version_option(
    raw: Option<&str>,
    properties: &HashMap<String, String>,
) -> VersionExpansion {
    let Some(raw) = raw else {
        return VersionExpansion::Absent;
    };
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return VersionExpansion::Absent;
    }
    let expanded = expand_msbuild_properties(trimmed, properties);
    if contains_msbuild_expression(&expanded) {
        return VersionExpansion::Unresolved(trimmed.to_string());
    }
    let trimmed_expanded = expanded.trim();
    if trimmed_expanded.is_empty() {
        VersionExpansion::Unresolved(trimmed.to_string())
    } else {
        VersionExpansion::Resolved(trimmed_expanded.to_string())
    }
}

fn contains_msbuild_expression(value: &str) -> bool {
    value.contains("$(") || value.contains("@(") || value.contains("%(")
}

fn expand_msbuild_properties(value: &str, properties: &HashMap<String, String>) -> String {
    let mut current = value.to_string();
    for _ in 0..6 {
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
                let name = after_open[..end].trim().to_ascii_lowercase();
                if let Some(replacement) = properties.get(&name) {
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

fn evaluate_condition(
    condition: &str,
    target_frameworks: &[String],
    project_name: &str,
) -> Option<bool> {
    let trimmed = condition.trim();
    if trimmed.is_empty() {
        return None;
    }
    evaluate_condition_expression(trimmed, target_frameworks, project_name)
}

fn evaluate_condition_expression(
    expression: &str,
    target_frameworks: &[String],
    project_name: &str,
) -> Option<bool> {
    let expression = strip_outer_parens(expression.trim());

    if let Some(parts) = split_top_level_keyword(expression, "or") {
        let mut unknown = false;
        for part in parts {
            match evaluate_condition_expression(part, target_frameworks, project_name) {
                Some(true) => return Some(true),
                Some(false) => {}
                None => unknown = true,
            }
        }
        return if unknown { None } else { Some(false) };
    }

    if let Some(parts) = split_top_level_keyword(expression, "and") {
        let mut unknown = false;
        for part in parts {
            match evaluate_condition_expression(part, target_frameworks, project_name) {
                Some(false) => return Some(false),
                Some(true) => {}
                None => unknown = true,
            }
        }
        return if unknown { None } else { Some(true) };
    }

    if let Some((left, operator, right)) = split_comparison(expression) {
        let left = left.trim();
        let right = right.trim();
        let has_property = left.contains("$(") || right.contains("$(");
        if has_property {
            let candidates: Vec<String> = if target_frameworks.is_empty() {
                vec![String::new()]
            } else {
                target_frameworks.to_vec()
            };
            let mut saw_unknown = false;
            for framework in candidates {
                let left_value = expand_condition_operand(left, &framework, project_name);
                let right_value = expand_condition_operand(right, &framework, project_name);
                match (left_value, right_value) {
                    (Some(left_value), Some(right_value)) => {
                        let equal = left_value.eq_ignore_ascii_case(&right_value);
                        let result = if operator == "==" { equal } else { !equal };
                        if result {
                            return Some(true);
                        }
                    }
                    _ => saw_unknown = true,
                }
            }
            if saw_unknown { None } else { Some(false) }
        } else {
            let left_value = unquote(left);
            let right_value = unquote(right);
            let equal = left_value.eq_ignore_ascii_case(&right_value);
            Some(if operator == "==" { equal } else { !equal })
        }
    } else {
        let operand = unquote(expression);
        if operand.eq_ignore_ascii_case("true") {
            Some(true)
        } else if operand.eq_ignore_ascii_case("false") {
            Some(false)
        } else {
            None
        }
    }
}

fn strip_outer_parens(mut expression: &str) -> &str {
    loop {
        let trimmed = expression.trim();
        if !trimmed.starts_with('(') || !trimmed.ends_with(')') {
            return trimmed;
        }
        let mut depth = 0i32;
        let mut quote: Option<u8> = None;
        let mut matching_close = None;
        for (index, byte) in trimmed.bytes().enumerate() {
            if let Some(q) = quote {
                if byte == q {
                    quote = None;
                }
                continue;
            }
            match byte {
                b'\'' | b'"' => quote = Some(byte),
                b'(' => depth += 1,
                b')' => {
                    depth -= 1;
                    if depth == 0 {
                        matching_close = Some(index);
                        break;
                    }
                }
                _ => {}
            }
        }
        if matching_close == Some(trimmed.len() - 1) {
            expression = &trimmed[1..trimmed.len() - 1];
        } else {
            return trimmed;
        }
    }
}

fn split_top_level_keyword<'a>(expression: &'a str, keyword: &str) -> Option<Vec<&'a str>> {
    let bytes = expression.as_bytes();
    let keyword_bytes = keyword.as_bytes();
    let mut parts = Vec::new();
    let mut segment_start = 0usize;
    let mut depth = 0i32;
    let mut quote: Option<u8> = None;
    let mut index = 0usize;
    while index < bytes.len() {
        let byte = bytes[index];
        if let Some(q) = quote {
            if byte == q {
                quote = None;
            }
            index += 1;
            continue;
        }
        match byte {
            b'\'' | b'"' => {
                quote = Some(byte);
                index += 1;
            }
            b'(' => {
                depth += 1;
                index += 1;
            }
            b')' => {
                depth -= 1;
                index += 1;
            }
            _ => {
                if depth == 0
                    && byte.is_ascii_whitespace()
                    && index + 1 + keyword_bytes.len() < bytes.len()
                    && bytes[index..index + 1 + keyword_bytes.len()]
                        .get(1..)
                        .is_some_and(|slice| slice.eq_ignore_ascii_case(keyword_bytes))
                    && bytes[index + 1 + keyword_bytes.len()].is_ascii_whitespace()
                {
                    let part = expression[segment_start..index].trim();
                    if !part.is_empty() {
                        parts.push(part);
                    }
                    index += 1 + keyword_bytes.len();
                    while index < bytes.len() && bytes[index].is_ascii_whitespace() {
                        index += 1;
                    }
                    segment_start = index;
                } else {
                    index += 1;
                }
            }
        }
    }
    if parts.is_empty() {
        return None;
    }
    let tail = expression[segment_start..].trim();
    if !tail.is_empty() {
        parts.push(tail);
    }
    if parts.len() >= 2 { Some(parts) } else { None }
}

fn split_comparison(expression: &str) -> Option<(&str, &str, &str)> {
    let bytes = expression.as_bytes();
    let mut depth = 0i32;
    let mut quote: Option<u8> = None;
    let mut index = 0usize;
    while index < bytes.len() {
        let byte = bytes[index];
        if let Some(q) = quote {
            if byte == q {
                quote = None;
            }
            index += 1;
            continue;
        }
        match byte {
            b'\'' | b'"' => {
                quote = Some(byte);
                index += 1;
            }
            b'(' => {
                depth += 1;
                index += 1;
            }
            b')' => {
                depth -= 1;
                index += 1;
            }
            _ => {
                if depth == 0 && index + 1 < bytes.len() {
                    let two = &expression[index..index + 2];
                    if two == "==" || two == "!=" {
                        return Some((&expression[..index], two, &expression[index + 2..]));
                    }
                }
                index += 1;
            }
        }
    }
    None
}

fn unquote(value: &str) -> &str {
    let trimmed = value.trim();
    let bytes = trimmed.as_bytes();
    if bytes.len() >= 2
        && ((bytes[0] == b'\'' && bytes[bytes.len() - 1] == b'\'')
            || (bytes[0] == b'"' && bytes[bytes.len() - 1] == b'"'))
    {
        &trimmed[1..trimmed.len() - 1]
    } else {
        trimmed
    }
}

fn expand_condition_operand(operand: &str, framework: &str, project_name: &str) -> Option<String> {
    let mut current = unquote(operand).trim().to_string();
    for _ in 0..4 {
        if !current.contains("$(") {
            return Some(current);
        }
        let mut next = String::with_capacity(current.len());
        let mut rest = current.as_str();
        let mut changed = false;
        while let Some(start) = rest.find("$(") {
            next.push_str(&rest[..start]);
            let after_open = &rest[start + 2..];
            if let Some(end) = after_open.find(')') {
                let name = after_open[..end].trim();
                let replacement = if name.eq_ignore_ascii_case("TargetFramework") {
                    Some(framework.to_string())
                } else if name.eq_ignore_ascii_case("MSBuildProjectName") {
                    Some(project_name.to_string())
                } else {
                    None
                };
                match replacement {
                    Some(value) => {
                        next.push_str(&value);
                        changed = true;
                    }
                    None => {
                        next.push_str(&rest[start..start + 2 + end + 1]);
                    }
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
            return None;
        }
    }
    if current.contains("$(") {
        None
    } else {
        Some(current)
    }
}

fn scan_sibling_package_usage(
    workspace_root: &Path,
    current_project: &Path,
) -> Vec<(String, HashSet<String>)> {
    let canonical_current = canonicalize_best(current_project);
    let mut results = Vec::new();
    let mut stack = vec![(workspace_root.to_path_buf(), 0usize)];
    let mut scanned_projects = 0usize;

    while let Some((directory, depth)) = stack.pop() {
        let Ok(read_dir) = fs::read_dir(&directory) else {
            continue;
        };
        let mut entries: Vec<_> = read_dir.flatten().collect();
        entries.sort_by_key(|entry| entry.file_name());
        for entry in entries {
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
            } else if file_type.is_file() && is_project_file(&path) {
                scanned_projects += 1;
                if scanned_projects > MAX_SCAN_PROJECTS {
                    return results;
                }
                let canonical = canonicalize_best(&path);
                if canonical == canonical_current {
                    continue;
                }
                if let Some(ids) = parse_project_package_ids(&canonical) {
                    let name = canonical
                        .file_stem()
                        .map(|stem| stem.to_string_lossy().into_owned())
                        .unwrap_or_default();
                    results.push((name, ids));
                }
            }
        }
    }
    results
}

fn is_project_file(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            matches!(
                extension.to_ascii_lowercase().as_str(),
                "csproj" | "fsproj" | "vbproj"
            )
        })
}

fn parse_project_package_ids(path: &Path) -> Option<HashSet<String>> {
    let bytes = read_bounded(path, MAX_XML_BYTES).ok()?;
    let text = decode_xml_text(&bytes).ok()?;
    if contains_forbidden_xml_decl(&text) {
        return None;
    }
    let doc = Document::parse(&text).ok()?;
    let root = doc.root_element();
    if !root.tag_name().name().eq_ignore_ascii_case("Project") {
        return None;
    }
    let mut ids = HashSet::new();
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
            if let Some(include) = attribute_ci(item, "Include")
                .map(str::trim)
                .filter(|value| !value.is_empty())
            {
                ids.insert(include.to_ascii_lowercase());
            }
        }
    }
    Some(ids)
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum AssetNodeKind {
    Package,
    Project,
}

struct AssetNode {
    id: String,
    version: String,
    display: String,
    kind: AssetNodeKind,
    dependencies: Vec<String>,
}

fn parse_transitive_assets(
    project_dir: &Path,
    project_name: &str,
    direct_ids: &HashSet<String>,
    target_frameworks: &[String],
) -> Vec<NugetTransitiveDependency> {
    let assets_path = project_dir.join("obj").join("project.assets.json");
    if !assets_path.is_file() {
        return Vec::new();
    }
    let Ok(bytes) = read_bounded(&assets_path, MAX_ASSETS_BYTES) else {
        return Vec::new();
    };
    let Ok(value) = serde_json::from_slice::<Value>(&bytes) else {
        return Vec::new();
    };
    let Some(targets_object) = value.get("targets").and_then(Value::as_object) else {
        return Vec::new();
    };
    if targets_object.is_empty() {
        return Vec::new();
    }
    let Some(selected_target_key) = select_target_key(targets_object.keys(), target_frameworks)
    else {
        return Vec::new();
    };
    let Some(target_section) = targets_object
        .get(&selected_target_key)
        .and_then(Value::as_object)
    else {
        return Vec::new();
    };
    let libraries = value.get("libraries").and_then(Value::as_object);

    let mut keys: Vec<&String> = target_section.keys().collect();
    keys.sort();
    let mut nodes: Vec<AssetNode> = Vec::new();
    let mut node_by_id: HashMap<String, usize> = HashMap::new();
    for key in keys {
        let Some(entry) = target_section.get(key).and_then(Value::as_object) else {
            continue;
        };
        let Some((id, version)) = key.rsplit_once('/') else {
            continue;
        };
        if id.is_empty() || version.is_empty() {
            continue;
        }
        let id_lower = id.to_ascii_lowercase();
        if node_by_id.contains_key(&id_lower) {
            continue;
        }
        let entry_type = entry.get("type").and_then(Value::as_str);
        let library_type = libraries
            .and_then(|libraries| libraries.get(key))
            .and_then(|library| library.get("type"))
            .and_then(Value::as_str);
        let kind = match entry_type.or(library_type) {
            Some(value) if value.eq_ignore_ascii_case("project") => AssetNodeKind::Project,
            _ => AssetNodeKind::Package,
        };
        let mut dependencies: Vec<String> = entry
            .get("dependencies")
            .and_then(Value::as_object)
            .map(|dependencies| {
                dependencies
                    .keys()
                    .map(|dependency| dependency.to_ascii_lowercase())
                    .collect()
            })
            .unwrap_or_default();
        dependencies.sort();
        dependencies.dedup();
        let display = match kind {
            AssetNodeKind::Package => format!("{id} {version}"),
            AssetNodeKind::Project => id.to_string(),
        };
        let index = nodes.len();
        node_by_id.insert(id_lower, index);
        nodes.push(AssetNode {
            id: id.to_string(),
            version: version.to_string(),
            display,
            kind,
            dependencies,
        });
    }

    let mut neighbors: Vec<Vec<usize>> = vec![Vec::new(); nodes.len()];
    for index in 0..nodes.len() {
        let mut targets: Vec<usize> = Vec::new();
        for dependency in &nodes[index].dependencies {
            if let Some(&target) = node_by_id.get(dependency) {
                if !targets.contains(&target) {
                    targets.push(target);
                }
            }
        }
        targets.sort_by(|a, b| {
            nodes[*a]
                .display
                .to_ascii_lowercase()
                .cmp(&nodes[*b].display.to_ascii_lowercase())
        });
        neighbors[index] = targets;
    }

    let mut root_edges: Vec<usize> = Vec::new();

    if let Some(groups) = value
        .get("projectFileDependencyGroups")
        .and_then(Value::as_object)
    {
        for (group, list) in groups {
            if !group.eq_ignore_ascii_case(&selected_target_key)
                && !selected_target_key.starts_with(&format!("{group}/"))
            {
                continue;
            }
            if let Some(items) = list.as_array() {
                for item in items {
                    if let Some(item) = item.as_str() {
                        if let Some(id) = parse_dependency_group_id(item) {
                            if let Some(&index) = node_by_id.get(&id.to_ascii_lowercase()) {
                                push_root_edge(&mut root_edges, index);
                            }
                        }
                    }
                }
            }
        }
    }
    if let Some(frameworks) = value
        .get("project")
        .and_then(|project| project.get("frameworks"))
        .and_then(Value::as_object)
    {
        for framework in frameworks.values() {
            if let Some(dependencies) = framework.get("dependencies").and_then(Value::as_object) {
                for dependency in dependencies.keys() {
                    if let Some(&index) = node_by_id.get(&dependency.to_ascii_lowercase()) {
                        push_root_edge(&mut root_edges, index);
                    }
                }
            }
        }
    }
    for direct_id in direct_ids {
        if let Some(&index) = node_by_id.get(direct_id) {
            push_root_edge(&mut root_edges, index);
        }
    }

    let mut has_incoming = vec![false; nodes.len()];
    for list in &neighbors {
        for &target in list {
            has_incoming[target] = true;
        }
    }
    let reachable = reachable_from_roots(nodes.len(), &neighbors, &root_edges);
    for index in 0..nodes.len() {
        if nodes[index].kind == AssetNodeKind::Project && !has_incoming[index] && !reachable[index]
        {
            push_root_edge(&mut root_edges, index);
        }
    }
    let reachable = reachable_from_roots(nodes.len(), &neighbors, &root_edges);
    for index in 0..nodes.len() {
        if nodes[index].kind == AssetNodeKind::Package && !has_incoming[index] && !reachable[index]
        {
            push_root_edge(&mut root_edges, index);
        }
    }
    root_edges.sort_by(|a, b| {
        nodes[*a]
            .display
            .to_ascii_lowercase()
            .cmp(&nodes[*b].display.to_ascii_lowercase())
    });

    let parents = shortest_paths(nodes.len(), &neighbors, &root_edges);
    let mut results = Vec::new();
    for (index, node) in nodes.iter().enumerate() {
        if node.kind != AssetNodeKind::Package {
            continue;
        }
        if direct_ids.contains(&node.id.to_ascii_lowercase()) {
            continue;
        }
        let (chain, path_indices) = match reconstruct_path(index, &parents) {
            Some(path_indices) => {
                let mut chain = Vec::with_capacity(path_indices.len() + 1);
                chain.push(project_name.to_string());
                for &path_index in &path_indices {
                    chain.push(nodes[path_index].display.clone());
                }
                (chain, path_indices)
            }
            None => (
                vec![project_name.to_string(), node.display.clone()],
                vec![index],
            ),
        };
        let required_by = if chain.len() >= 2 {
            chain[chain.len() - 2].clone()
        } else {
            project_name.to_string()
        };
        let required_by_detail =
            compute_required_by_detail(&chain, &path_indices, &nodes, project_name);
        let metadata = metadata::read_local_package_metadata(&node.id, &node.version);
        results.push(NugetTransitiveDependency {
            package_id: node.id.clone(),
            resolved_version: node.version.clone(),
            required_by,
            required_by_detail,
            resolution_chain: chain,
            metadata,
        });
    }

    results.sort_by(|left, right| {
        left.package_id
            .to_ascii_lowercase()
            .cmp(&right.package_id.to_ascii_lowercase())
            .then_with(|| left.package_id.cmp(&right.package_id))
            .then_with(|| left.resolved_version.cmp(&right.resolved_version))
    });
    results
}

fn push_root_edge(root_edges: &mut Vec<usize>, index: usize) {
    if !root_edges.contains(&index) {
        root_edges.push(index);
    }
}

fn select_target_key<'a>(
    keys: impl Iterator<Item = &'a String>,
    target_frameworks: &[String],
) -> Option<String> {
    let mut keys: Vec<String> = keys.cloned().collect();
    keys.sort();
    let first = keys.first()?.clone();
    if target_frameworks.is_empty() {
        return Some(first);
    }
    for framework in target_frameworks {
        for key in &keys {
            let key_lower = key.to_ascii_lowercase();
            let framework_lower = framework.to_ascii_lowercase();
            if key_lower == framework_lower || key_lower.starts_with(&format!("{framework_lower}/"))
            {
                return Some(key.clone());
            }
        }
    }
    Some(first)
}

fn parse_dependency_group_id(raw: &str) -> Option<String> {
    let token = raw.split_whitespace().next()?.trim_matches('"').trim();
    if token.is_empty() {
        None
    } else {
        Some(token.to_string())
    }
}

fn reachable_from_roots(node_count: usize, neighbors: &[Vec<usize>], roots: &[usize]) -> Vec<bool> {
    let mut reachable = vec![false; node_count];
    let mut queue = VecDeque::new();
    for &root in roots {
        if !reachable[root] {
            reachable[root] = true;
            queue.push_back(root);
        }
    }
    while let Some(current) = queue.pop_front() {
        for &next in &neighbors[current] {
            if !reachable[next] {
                reachable[next] = true;
                queue.push_back(next);
            }
        }
    }
    reachable
}

fn shortest_paths(
    node_count: usize,
    neighbors: &[Vec<usize>],
    roots: &[usize],
) -> Vec<Option<usize>> {
    let mut parents: Vec<Option<usize>> = vec![None; node_count];
    let mut queue = VecDeque::new();
    for &root in roots {
        if parents[root].is_none() {
            parents[root] = Some(usize::MAX);
            queue.push_back(root);
        }
    }
    while let Some(current) = queue.pop_front() {
        for &next in &neighbors[current] {
            if parents[next].is_none() {
                parents[next] = Some(current);
                queue.push_back(next);
            }
        }
    }
    parents
}

fn reconstruct_path(target: usize, parents: &[Option<usize>]) -> Option<Vec<usize>> {
    let mut parent = parents[target]?;
    let mut path = vec![target];
    while parent != usize::MAX {
        path.push(parent);
        parent = parents[parent]?;
    }
    path.reverse();
    Some(path)
}

fn compute_required_by_detail(
    chain: &[String],
    path_indices: &[usize],
    nodes: &[AssetNode],
    project_name: &str,
) -> String {
    if path_indices.len() >= 2 {
        let immediate_parent = path_indices[path_indices.len() - 2];
        if nodes[immediate_parent].kind == AssetNodeKind::Project {
            return format!("From {} project reference", nodes[immediate_parent].display);
        }
        if path_indices.len() >= 3 {
            let grandparent = path_indices[path_indices.len() - 3];
            if nodes[grandparent].kind == AssetNodeKind::Project {
                return format!("From {} project reference", nodes[grandparent].display);
            }
        }
    }
    if path_indices.len() == 1 {
        return format!("From {} project reference", project_name);
    }
    if chain.len() >= 2 {
        format!("Required by {}", chain[chain.len() - 2])
    } else {
        format!("From {} project reference", project_name)
    }
}
