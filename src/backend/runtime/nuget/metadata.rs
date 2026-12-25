//! Offline NuGet local-cache metadata parsing (.nuspec/README/icon/dependencies).

use std::env;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use roxmltree::{Document, Node};

use super::sources;
use super::{
    MAX_XML_BYTES, canonicalize_best, contains_forbidden_xml_decl, decode_xml_text,
    path_to_string, read_bounded,
};

pub(crate) const MAX_README_BYTES: u64 = 64 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetPackageDependency {
    pub package_id: String,
    pub version_range: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetDependencyGroup {
    pub target_framework: String,
    pub dependencies: Vec<NugetPackageDependency>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetPackageMetadata {
    pub authors: Option<String>,
    pub owners: Option<String>,
    pub description: Option<String>,
    pub license_expression: Option<String>,
    pub license_url: Option<String>,
    pub project_url: Option<String>,
    pub repository_url: Option<String>,
    pub tags: Vec<String>,
    pub published: Option<String>,
    pub icon_path: Option<String>,
    pub readme_content: Option<String>,
    pub dependency_groups: Vec<NugetDependencyGroup>,
}

pub(crate) struct ParsedNuspec {
    pub metadata: NugetPackageMetadata,
    pub icon_declared: Option<String>,
    pub readme_declared: Option<String>,
}

/// Resolves the NuGet global packages folder, honoring `NUGET_PACKAGES`.
pub(crate) fn global_packages_dir() -> Option<PathBuf> {
    if let Some(raw) = env::var_os("NUGET_PACKAGES") {
        let text = raw.to_string_lossy().trim().to_string();
        if !text.is_empty() {
            return Some(PathBuf::from(text));
        }
    }
    env::var_os("HOME")
        .map(PathBuf::from)
        .map(|home| home.join(".nuget").join("packages"))
}

fn safe_package_segment(value: &str) -> Option<&str> {
    let trimmed = value.trim();
    if trimmed.is_empty()
        || trimmed == "."
        || trimmed == ".."
        || trimmed.contains('/')
        || trimmed.contains('\\')
        || trimmed.contains('\0')
    {
        return None;
    }
    Some(trimmed)
}

fn attribute_ci<'a>(node: Node<'a, '_>, name: &str) -> Option<&'a str> {
    node.attributes()
        .find(|attribute| attribute.name().eq_ignore_ascii_case(name))
        .map(|attribute| attribute.value())
}

fn child_element<'a, 'input>(
    node: Node<'a, 'input>,
    name: &str,
) -> Option<Node<'a, 'input>> {
    node.children()
        .find(|child| child.is_element() && child.tag_name().name().eq_ignore_ascii_case(name))
}

fn child_text(node: Node<'_, '_>, name: &str) -> Option<String> {
    child_element(node, name)
        .and_then(|child| child.text())
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(str::to_string)
}

fn parse_dependency(node: Node<'_, '_>) -> Option<NugetPackageDependency> {
    let package_id = attribute_ci(node, "id")
        .map(str::trim)
        .filter(|value| !value.is_empty())?
        .to_string();
    let version_range = attribute_ci(node, "version")
        .map(str::trim)
        .unwrap_or("")
        .to_string();
    Some(NugetPackageDependency {
        package_id,
        version_range,
    })
}

fn parse_dependencies(metadata_node: Node<'_, '_>) -> Vec<NugetDependencyGroup> {
    let Some(dependencies_node) = child_element(metadata_node, "dependencies") else {
        return Vec::new();
    };
    let mut groups: Vec<NugetDependencyGroup> = Vec::new();
    let mut ungrouped: Vec<NugetPackageDependency> = Vec::new();
    for child in dependencies_node.children().filter(|node| node.is_element()) {
        let tag = child.tag_name().name();
        if tag.eq_ignore_ascii_case("group") {
            let target_framework = attribute_ci(child, "targetFramework")
                .map(str::trim)
                .unwrap_or("")
                .to_string();
            let dependencies = child
                .children()
                .filter(|node| {
                    node.is_element()
                        && node.tag_name().name().eq_ignore_ascii_case("dependency")
                })
                .filter_map(parse_dependency)
                .collect();
            groups.push(NugetDependencyGroup {
                target_framework,
                dependencies,
            });
        } else if tag.eq_ignore_ascii_case("dependency")
            && let Some(dependency) = parse_dependency(child)
        {
            ungrouped.push(dependency);
        }
    }
    if !ungrouped.is_empty() {
        groups.insert(
            0,
            NugetDependencyGroup {
                target_framework: String::new(),
                dependencies: ungrouped,
            },
        );
    }
    groups
}

/// Parses a bounded `.nuspec` document (local file or HTTP response body).
pub(crate) fn parse_nuspec_bytes(bytes: &[u8]) -> Option<ParsedNuspec> {
    if bytes.len() as u64 > MAX_XML_BYTES {
        return None;
    }
    let text = decode_xml_text(bytes).ok()?;
    if contains_forbidden_xml_decl(&text) {
        return None;
    }
    let doc = Document::parse(&text).ok()?;
    let root = doc.root_element();
    if !root.tag_name().name().eq_ignore_ascii_case("package") {
        return None;
    }
    let metadata_node = child_element(root, "metadata")?;
    let license_node = child_element(metadata_node, "license");
    let license_expression = license_node
        .filter(|node| {
            attribute_ci(*node, "type").is_some_and(|value| {
                value.trim().eq_ignore_ascii_case("expression")
            })
        })
        .and_then(|node| node.text())
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(str::to_string);
    let license_url = child_text(metadata_node, "licenseUrl")
        .map(|url| sources::sanitize_source_url(&url));
    let project_url = child_text(metadata_node, "projectUrl")
        .map(|url| sources::sanitize_source_url(&url));
    let repository_url = child_element(metadata_node, "repository")
        .and_then(|node| attribute_ci(node, "url"))
        .map(str::trim)
        .filter(|url| !url.is_empty())
        .map(sources::sanitize_source_url);
    let tags = child_text(metadata_node, "tags")
        .map(|raw| {
            raw.split(|ch: char| ch.is_whitespace() || ch == ',')
                .map(str::trim)
                .filter(|tag| !tag.is_empty())
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();
    let icon_declared = child_text(metadata_node, "icon");
    let readme_declared = child_text(metadata_node, "readme");
    let dependency_groups = parse_dependencies(metadata_node);

    Some(ParsedNuspec {
        metadata: NugetPackageMetadata {
            authors: child_text(metadata_node, "authors"),
            owners: child_text(metadata_node, "owners"),
            description: child_text(metadata_node, "description"),
            license_expression,
            license_url,
            project_url,
            repository_url,
            tags,
            published: None,
            icon_path: None,
            readme_content: None,
            dependency_groups,
        },
        icon_declared,
        readme_declared,
    })
}

/// Resolves a package-relative file only when it stays inside `package_dir`.
fn resolve_contained_file(package_dir: &Path, relative: &str) -> Option<PathBuf> {
    let normalized = relative.trim().replace('\\', "/");
    if normalized.is_empty() || normalized.starts_with('/') {
        return None;
    }
    let mut candidate = PathBuf::new();
    for part in normalized.split('/') {
        if part.is_empty() || part == "." {
            continue;
        }
        if part == ".." || part.contains(':') {
            return None;
        }
        candidate.push(part);
    }
    if candidate.as_os_str().is_empty() {
        return None;
    }
    let joined = package_dir.join(candidate);
    if !joined.is_file() {
        return None;
    }
    let canonical_dir = canonicalize_best(package_dir);
    let canonical_file = canonicalize_best(&joined);
    if !canonical_file.starts_with(&canonical_dir) {
        return None;
    }
    Some(canonical_file)
}

fn read_contained_readme(package_dir: &Path, relative: &str) -> Option<String> {
    let path = resolve_contained_file(package_dir, relative)?;
    let file = File::open(path).ok()?;
    let mut bytes = Vec::new();
    file.take(MAX_README_BYTES)
        .read_to_end(&mut bytes)
        .ok()?;
    let slice = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF][..]).unwrap_or(&bytes);
    Some(String::from_utf8_lossy(slice).into_owned())
}

struct LocalCacheLookup {
    metadata: NugetPackageMetadata,
    complete: bool,
}

fn read_local_cache_lookup(
    global_packages_dir: &Path,
    package_id: &str,
    version: &str,
) -> Option<LocalCacheLookup> {
    let id_lower = safe_package_segment(package_id)?.to_ascii_lowercase();
    let version_lower = safe_package_segment(version)?.to_ascii_lowercase();
    let package_dir = global_packages_dir.join(&id_lower).join(&version_lower);
    let nuspec_path = package_dir.join(format!("{id_lower}.nuspec"));
    if !nuspec_path.is_file() {
        return None;
    }
    let bytes = read_bounded(&nuspec_path, MAX_XML_BYTES).ok()?;
    let mut parsed = parse_nuspec_bytes(&bytes)?;
    if let Some(icon) = parsed.icon_declared.as_deref() {
        parsed.metadata.icon_path =
            resolve_contained_file(&package_dir, icon).map(|path| path_to_string(&path));
    }
    let mut complete = true;
    if let Some(readme) = parsed.readme_declared.as_deref() {
        parsed.metadata.readme_content = read_contained_readme(&package_dir, readme);
        complete = parsed.metadata.readme_content.is_some();
    }
    Some(LocalCacheLookup {
        metadata: parsed.metadata,
        complete,
    })
}

/// Reads metadata for an installed package from a specific global packages folder.
pub fn read_local_package_metadata_from(
    global_packages_dir: &Path,
    package_id: &str,
    version: &str,
) -> Option<NugetPackageMetadata> {
    read_local_cache_lookup(global_packages_dir, package_id, version).map(|lookup| lookup.metadata)
}

/// Reads metadata from the active global packages folder (offline only).
pub(crate) fn read_local_package_metadata(
    package_id: &str,
    version: &str,
) -> Option<NugetPackageMetadata> {
    let global = global_packages_dir()?;
    read_local_package_metadata_from(&global, package_id, version)
}

/// Returns local-cache metadata plus whether a declared README is present locally.
pub(crate) fn read_local_package_for_details(
    global_packages_dir: &Path,
    package_id: &str,
    version: &str,
) -> Option<(NugetPackageMetadata, bool)> {
    read_local_cache_lookup(global_packages_dir, package_id, version)
        .map(|lookup| (lookup.metadata, lookup.complete))
}
