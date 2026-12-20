//! Discover transitive `<ProjectReference>` entries for explicitly opened
//! C# projects.
//!
//! Roslyn's language server only loads projects named in `project/open` (or
//! listed by a solution); a referenced project is not loaded from source
//! automatically. Expanding references lets the selected project resolve its
//! dependencies even when it sits beside an unrelated solution.

use std::collections::HashSet;
use std::path::PathBuf;

pub(super) fn expand_project_references(selected: &[PathBuf]) -> Vec<PathBuf> {
    let mut projects = selected.to_vec();
    let mut seen: HashSet<_> = selected
        .iter()
        .filter_map(|path| path.canonicalize().ok())
        .collect();
    let mut index = 0;
    while index < projects.len() {
        let project = &projects[index];
        index += 1;
        let Some(base) = project.parent().map(PathBuf::from) else {
            continue;
        };
        let Ok(xml) = std::fs::read_to_string(project) else {
            continue;
        };
        let Ok(document) = roxmltree::Document::parse(&xml) else {
            continue;
        };
        // Leave conditional items and imported targets to MSBuild. Opening them
        // explicitly could run a project excluded by the selected configuration.
        let groups = document
            .root_element()
            .children()
            .filter(|n| n.has_tag_name("ItemGroup") && !n.has_attribute("Condition"));
        for item in groups.flat_map(|group| group.children()) {
            if !item.has_tag_name("ProjectReference") || item.has_attribute("Condition") {
                continue;
            }
            let Some(include) = item.attribute("Include") else {
                continue;
            };
            let directory = base.to_string_lossy();
            let path = include
                .replace('\\', "/")
                .replace("$(MSBuildThisFileDirectory)", &format!("{directory}/"))
                .replace("$(MSBuildProjectDirectory)", &directory);
            if path.contains("$(") || !path.to_ascii_lowercase().ends_with(".csproj") {
                continue;
            }
            // Roslyn matches references by path. Keep the workspace's symlink
            // spelling (e.g. /var vs /private/var) and deduplicate by identity.
            let mut reference = PathBuf::new();
            for component in base.join(path).components() {
                match component {
                    std::path::Component::ParentDir => {
                        reference.pop();
                    }
                    std::path::Component::CurDir => {}
                    other => reference.push(other),
                }
            }
            if reference.is_file()
                && let Ok(identity) = reference.canonicalize()
                && seen.insert(identity)
            {
                projects.push(reference);
            }
        }
    }
    projects
}
