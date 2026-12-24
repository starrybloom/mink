//! Offline NuGet package source resolution (#100).

use std::collections::{HashMap, HashSet};
use std::env;
use std::fmt;
use std::fs;
use std::path::{Path, PathBuf};

use roxmltree::{Document, Node};

use super::{
    MAX_XML_BYTES, canonicalize_best, contains_forbidden_xml_decl, decode_xml_text, node_line,
    path_to_string, read_bounded,
};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetSourceScope {
    User,
    Workspace,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetSourceStatus {
    Enabled,
    Disabled,
    Cleared,
    Overridden,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetConfigFileRecord {
    pub path: String,
    pub display_name: String,
    pub scope: NugetSourceScope,
    pub summary: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetPackageSource {
    pub key: String,
    pub display_url: String,
    pub is_local: bool,
    pub priority: Option<u32>,
    pub status: NugetSourceStatus,
    pub scope: NugetSourceScope,
    pub config_file_label: String,
    pub config_file_path: String,
    pub line: Option<u32>,
    pub has_credentials: bool,
    pub status_detail: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetMalformedSource {
    pub entry_name: String,
    pub reason: String,
    pub sanitized_address: Option<String>,
    pub config_file_label: String,
    pub config_file_path: String,
    pub line: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetSourcesReport {
    pub workspace_path: String,
    pub sources: Vec<NugetPackageSource>,
    pub malformed_entries: Vec<NugetMalformedSource>,
    pub config_files: Vec<NugetConfigFileRecord>,
}

#[derive(Clone, PartialEq, Eq)]
pub(crate) struct ResolvedSourceCredentials {
    pub username: Option<String>,
    pub secret: Option<String>,
    pub is_cleartext: bool,
}

impl fmt::Debug for ResolvedSourceCredentials {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ResolvedSourceCredentials")
            .field("username", &self.username.as_ref().map(|_| "[redacted]"))
            .field("secret", &self.secret.as_ref().map(|_| "[redacted]"))
            .field("is_cleartext", &self.is_cleartext)
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub(crate) struct ResolvedSourceEndpoint {
    pub key: String,
    pub address: String,
    pub is_local: bool,
    pub credentials: Option<ResolvedSourceCredentials>,
}

impl fmt::Debug for ResolvedSourceEndpoint {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ResolvedSourceEndpoint")
            .field("key", &self.key)
            .field("address", &sanitize_source_url(&self.address))
            .field("is_local", &self.is_local)
            .field("credentials", &self.credentials)
            .finish()
    }
}

#[derive(Clone)]
struct WorkingSource {
    key: String,
    key_lower: String,
    raw_value: String,
    display_url: String,
    is_local: bool,
    priority: Option<u32>,
    status: NugetSourceStatus,
    scope: NugetSourceScope,
    config_label: String,
    config_path: String,
    line: Option<u32>,
    status_detail: String,
}

impl WorkingSource {
    fn into_public(self, has_credentials: bool) -> NugetPackageSource {
        NugetPackageSource {
            key: self.key,
            display_url: self.display_url,
            is_local: self.is_local,
            priority: self.priority,
            status: self.status,
            scope: self.scope,
            config_file_label: self.config_label,
            config_file_path: self.config_path,
            line: self.line,
            has_credentials,
            status_detail: self.status_detail,
        }
    }
}

#[derive(Default, Clone)]
struct CredentialFields {
    username: Option<String>,
    clear_text: Option<String>,
    encrypted: Option<String>,
}

impl CredentialFields {
    fn has_any(&self) -> bool {
        self.username.is_some() || self.clear_text.is_some() || self.encrypted.is_some()
    }

    fn resolve(&self) -> Option<ResolvedSourceCredentials> {
        if !self.has_any() {
            return None;
        }
        let is_cleartext = self.clear_text.is_some();
        let secret = self.clear_text.clone().or_else(|| self.encrypted.clone());
        Some(ResolvedSourceCredentials {
            username: self.username.clone(),
            secret,
            is_cleartext,
        })
    }
}

#[derive(Default)]
struct ResolverState {
    active: Vec<WorkingSource>,
    inactive: Vec<WorkingSource>,
    credentials: HashMap<String, CredentialFields>,
    disabled: HashMap<String, String>,
    config_files: Vec<NugetConfigFileRecord>,
    malformed: Vec<NugetMalformedSource>,
}

#[derive(Default)]
struct FileStats {
    added: usize,
    cleared: usize,
    removed: usize,
    disabled: usize,
    malformed: usize,
}

pub fn list_sources(workspace_path: &Path) -> NugetSourcesReport {
    let user_configs = default_user_config_paths();
    list_sources_with_user_config(workspace_path, &user_configs)
}

pub fn list_sources_with_user_config(
    workspace_path: &Path,
    user_config_paths: &[PathBuf],
) -> NugetSourcesReport {
    resolve_all(workspace_path, user_config_paths).0
}

#[allow(dead_code)]
pub(crate) fn resolve_source_endpoint(
    workspace_path: &Path,
    source_key: &str,
) -> Option<ResolvedSourceEndpoint> {
    let (_, endpoints) = resolve_all(workspace_path, &default_user_config_paths());
    endpoints
        .get(&source_key.trim().to_ascii_lowercase())
        .cloned()
}

#[uniffi::export]
pub fn nuget_list_sources(workspace_path: String) -> NugetSourcesReport {
    list_sources(Path::new(&workspace_path))
}

fn default_user_config_paths() -> Vec<PathBuf> {
    let Some(home) = env::var_os("HOME").or_else(|| env::var_os("USERPROFILE")) else {
        return Vec::new();
    };
    let home = PathBuf::from(home);
    let mut paths = vec![home.join(".nuget").join("NuGet").join("NuGet.Config")];
    #[cfg(unix)]
    {
        paths.push(home.join(".config").join("NuGet").join("NuGet.Config"));
    }
    paths
}

fn resolve_all(
    workspace_path: &Path,
    user_config_paths: &[PathBuf],
) -> (NugetSourcesReport, HashMap<String, ResolvedSourceEndpoint>) {
    let canonical_workspace = canonicalize_best(workspace_path);
    let workspace_dir = if canonical_workspace.is_file() {
        canonical_workspace
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| canonical_workspace.clone())
    } else {
        canonical_workspace
    };

    let mut config_paths: Vec<(NugetSourceScope, PathBuf)> = Vec::new();
    let mut seen_paths: HashSet<String> = HashSet::new();

    for raw_path in user_config_paths {
        if !raw_path.is_file() {
            continue;
        }
        let canonical = canonicalize_best(raw_path);
        let key = canonical.to_string_lossy().into_owned();
        if seen_paths.insert(key) {
            config_paths.push((NugetSourceScope::User, canonical));
        }
    }

    let mut ancestors: Vec<PathBuf> = Vec::new();
    let mut current = workspace_dir.clone();
    loop {
        ancestors.push(current.clone());
        let Some(parent) = current.parent() else {
            break;
        };
        if parent == current {
            break;
        }
        current = parent.to_path_buf();
    }
    ancestors.reverse();
    for directory in ancestors {
        if let Some(found) = find_config_file_in_directory(&directory) {
            let canonical = canonicalize_best(&found);
            let key = canonical.to_string_lossy().into_owned();
            if seen_paths.insert(key) {
                config_paths.push((NugetSourceScope::Workspace, canonical));
            }
        }
    }

    let mut state = ResolverState::default();
    for (scope, path) in config_paths {
        let label = config_label(scope.clone(), &path, &workspace_dir);
        state.process_config(scope, &path, &label);
    }

    for (index, source) in state.active.iter_mut().enumerate() {
        source.priority = Some(index as u32 + 1);
        let has_credentials = state
            .credentials
            .get(&source.key_lower)
            .is_some_and(CredentialFields::has_any);
        if let Some(disabled_label) = state.disabled.get(&source.key_lower) {
            source.status = NugetSourceStatus::Disabled;
            source.status_detail =
                format!("Disabled in config {disabled_label} · skipped for resolution");
        } else {
            source.status = NugetSourceStatus::Enabled;
            source.status_detail = if has_credentials {
                "Enabled · credentials configured · stripped from display".to_string()
            } else {
                "Enabled · no credentials required".to_string()
            };
        }
    }
    for source in &mut state.inactive {
        source.priority = None;
    }

    let mut endpoints: HashMap<String, ResolvedSourceEndpoint> = HashMap::new();
    for source in &state.active {
        if source.status == NugetSourceStatus::Enabled {
            endpoints.insert(
                source.key_lower.clone(),
                ResolvedSourceEndpoint {
                    key: source.key.clone(),
                    address: source.raw_value.clone(),
                    is_local: source.is_local,
                    credentials: state
                        .credentials
                        .get(&source.key_lower)
                        .and_then(CredentialFields::resolve),
                },
            );
        }
    }

    let ResolverState {
        active,
        inactive,
        credentials,
        malformed,
        config_files,
        ..
    } = state;
    let sources = active
        .into_iter()
        .chain(inactive)
        .map(|source| {
            let has_credentials = credentials
                .get(&source.key_lower)
                .is_some_and(CredentialFields::has_any);
            source.into_public(has_credentials)
        })
        .collect();

    let report = NugetSourcesReport {
        workspace_path: path_to_string(&workspace_dir),
        sources,
        malformed_entries: malformed,
        config_files,
    };
    (report, endpoints)
}

fn find_config_file_in_directory(directory: &Path) -> Option<PathBuf> {
    let entries = fs::read_dir(directory).ok()?;
    let mut candidates: Vec<PathBuf> = entries
        .flatten()
        .filter_map(|entry| {
            let file_type = entry.file_type().ok()?;
            if !file_type.is_file() {
                return None;
            }
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.eq_ignore_ascii_case("nuget.config") {
                Some(entry.path())
            } else {
                None
            }
        })
        .collect();
    candidates.sort();
    candidates.into_iter().next()
}

fn config_label(scope: NugetSourceScope, path: &Path, workspace_dir: &Path) -> String {
    let file_name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| path_to_string(path));
    match scope {
        NugetSourceScope::User => format!("User · {file_name}"),
        NugetSourceScope::Workspace => {
            let relative = path
                .strip_prefix(workspace_dir)
                .ok()
                .map(path_to_string)
                .filter(|relative| !relative.is_empty() && relative != ".");
            match relative {
                Some(relative) => format!("Workspace · {relative}"),
                None => format!("Workspace · {file_name}"),
            }
        }
    }
}

impl ResolverState {
    fn process_config(&mut self, scope: NugetSourceScope, path: &Path, label: &str) {
        let path_string = path_to_string(path);
        let file_name = path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_else(|| path_string.clone());

        let bytes = match read_bounded(path, MAX_XML_BYTES) {
            Ok(bytes) => bytes,
            Err(()) => {
                self.record_file_error(
                    scope,
                    &path_string,
                    label,
                    &file_name,
                    "NuGet.Config could not be read.".to_string(),
                    None,
                );
                return;
            }
        };
        let text = match decode_xml_text(&bytes) {
            Ok(text) => text,
            Err(()) => {
                self.record_file_error(
                    scope,
                    &path_string,
                    label,
                    &file_name,
                    "NuGet.Config XML could not be decoded.".to_string(),
                    None,
                );
                return;
            }
        };
        if contains_forbidden_xml_decl(&text) {
            self.record_file_error(
                scope,
                &path_string,
                label,
                &file_name,
                "NuGet.Config could not be parsed safely: DTD and entity declarations are not supported."
                    .to_string(),
                None,
            );
            return;
        }
        let doc = match Document::parse(&text) {
            Ok(doc) => doc,
            Err(error) => {
                let reason =
                    sanitize_credentials_text(&format!("Malformed NuGet.Config XML: {error}"));
                self.record_file_error(
                    scope,
                    &path_string,
                    label,
                    &file_name,
                    reason,
                    Some(error.pos().row),
                );
                return;
            }
        };
        let root = doc.root_element();
        if root.tag_name().name() != "configuration" {
            self.record_file_error(
                scope,
                &path_string,
                label,
                &file_name,
                "Unexpected NuGet.Config root element; expected <configuration>.".to_string(),
                node_line(root),
            );
            return;
        }

        let mut stats = FileStats::default();
        for child in root.children().filter(|node| node.is_element()) {
            match child.tag_name().name() {
                "packageSources" => self.process_package_sources(
                    child,
                    scope.clone(),
                    &path_string,
                    label,
                    &mut stats,
                ),
                "disabledPackageSources" => self.process_disabled_sources(child, label, &mut stats),
                "packageSourceCredentials" => self.process_credentials(child),
                _ => {}
            }
        }

        let summary = format!(
            "{} added · {} cleared · {} removed · {} disabled · {} malformed",
            stats.added, stats.cleared, stats.removed, stats.disabled, stats.malformed
        );
        self.config_files.push(NugetConfigFileRecord {
            path: path_string,
            display_name: label.to_string(),
            scope,
            summary,
        });
    }

    fn record_file_error(
        &mut self,
        scope: NugetSourceScope,
        path_string: &str,
        label: &str,
        file_name: &str,
        reason: String,
        line: Option<u32>,
    ) {
        let reason = sanitize_credentials_text(&reason);
        self.malformed.push(NugetMalformedSource {
            entry_name: file_name.to_string(),
            reason: reason.clone(),
            sanitized_address: None,
            config_file_label: label.to_string(),
            config_file_path: path_string.to_string(),
            line,
        });
        self.config_files.push(NugetConfigFileRecord {
            path: path_string.to_string(),
            display_name: label.to_string(),
            scope,
            summary: "Malformed configuration · file skipped".to_string(),
        });
    }

    fn push_malformed(
        &mut self,
        entry_name: &str,
        reason: &str,
        sanitized_address: Option<String>,
        path_string: &str,
        label: &str,
        line: Option<u32>,
        stats: &mut FileStats,
    ) {
        stats.malformed += 1;
        self.malformed.push(NugetMalformedSource {
            entry_name: sanitize_credentials_text(entry_name),
            reason: sanitize_credentials_text(reason),
            sanitized_address,
            config_file_label: label.to_string(),
            config_file_path: path_string.to_string(),
            line,
        });
    }

    fn process_package_sources(
        &mut self,
        node: Node<'_, '_>,
        scope: NugetSourceScope,
        path_string: &str,
        label: &str,
        stats: &mut FileStats,
    ) {
        for child in node.children().filter(|node| node.is_element()) {
            match child.tag_name().name() {
                "add" => self.process_add(child, scope.clone(), path_string, label, stats),
                "clear" => {
                    stats.cleared += 1;
                    let mut cleared = Vec::with_capacity(self.active.len());
                    for mut source in self.active.drain(..) {
                        source.status = NugetSourceStatus::Cleared;
                        source.priority = None;
                        source.status_detail = format!("Removed by <clear /> in {label}.");
                        cleared.push(source);
                    }
                    self.inactive.extend(cleared);
                }
                "remove" => {
                    let Some(key) = child
                        .attribute("key")
                        .map(str::trim)
                        .filter(|k| !k.is_empty())
                    else {
                        continue;
                    };
                    stats.removed += 1;
                    let key_lower = key.to_ascii_lowercase();
                    if let Some(position) = self
                        .active
                        .iter()
                        .position(|source| source.key_lower == key_lower)
                    {
                        let mut removed = self.active.remove(position);
                        removed.status = NugetSourceStatus::Overridden;
                        removed.priority = None;
                        removed.status_detail =
                            format!("Removed by <remove key=\"{key}\" /> in {label}.");
                        self.inactive.push(removed);
                    }
                }
                _ => {}
            }
        }
    }

    fn process_add(
        &mut self,
        node: Node<'_, '_>,
        scope: NugetSourceScope,
        path_string: &str,
        label: &str,
        stats: &mut FileStats,
    ) {
        let line = node_line(node);
        let key_attr = node.attribute("key");
        let value_attr = node.attribute("value");
        let key_trim = key_attr.map(str::trim).unwrap_or("");
        let value_trim = value_attr.map(str::trim).unwrap_or("");
        let sanitized_value = if value_trim.is_empty() {
            None
        } else {
            Some(sanitize_source_url(value_trim))
        };

        if key_attr.is_none() {
            self.push_malformed(
                "<missing key>",
                "Package source <add> is missing the required key attribute.",
                sanitized_value,
                path_string,
                label,
                line,
                stats,
            );
            return;
        }
        if key_trim.is_empty() {
            self.push_malformed(
                "<empty key>",
                "Package source key is empty.",
                sanitized_value,
                path_string,
                label,
                line,
                stats,
            );
            return;
        }
        if value_attr.is_none() {
            self.push_malformed(
                key_trim,
                "Package source <add> is missing the required value attribute.",
                None,
                path_string,
                label,
                line,
                stats,
            );
            return;
        }
        if value_trim.is_empty() {
            self.push_malformed(
                key_trim,
                "Package source address is empty.",
                None,
                path_string,
                label,
                line,
                stats,
            );
            return;
        }
        let is_local = match classify_source_address(value_trim) {
            Ok(is_local) => is_local,
            Err(reason) => {
                self.push_malformed(
                    key_trim,
                    reason,
                    Some(sanitize_source_url(value_trim)),
                    path_string,
                    label,
                    line,
                    stats,
                );
                return;
            }
        };

        let key = key_trim.to_string();
        let key_lower = key.to_ascii_lowercase();
        let entry = WorkingSource {
            key,
            key_lower: key_lower.clone(),
            raw_value: value_trim.to_string(),
            display_url: sanitize_source_url(value_trim),
            is_local,
            priority: None,
            status: NugetSourceStatus::Enabled,
            scope,
            config_label: label.to_string(),
            config_path: path_string.to_string(),
            line,
            status_detail: String::new(),
        };
        stats.added += 1;

        if let Some(position) = self
            .active
            .iter()
            .position(|source| source.key_lower == key_lower)
        {
            let mut overridden = self.active.remove(position);
            overridden.status = NugetSourceStatus::Overridden;
            overridden.priority = None;
            overridden.status_detail =
                format!("Overridden by source with the same key in {label}.");
            self.inactive.push(overridden);
            self.active.insert(position, entry);
        } else {
            self.active.push(entry);
        }
    }

    fn process_disabled_sources(&mut self, node: Node<'_, '_>, label: &str, stats: &mut FileStats) {
        for child in node.children().filter(|node| node.is_element()) {
            match child.tag_name().name() {
                "add" => {
                    let Some(key) = child
                        .attribute("key")
                        .map(str::trim)
                        .filter(|k| !k.is_empty())
                    else {
                        continue;
                    };
                    let value = child.attribute("value").map(str::trim).unwrap_or("");
                    let key_lower = key.to_ascii_lowercase();
                    if value.eq_ignore_ascii_case("true") {
                        self.disabled.insert(key_lower, label.to_string());
                        stats.disabled += 1;
                    } else if value.eq_ignore_ascii_case("false") {
                        self.disabled.remove(&key_lower);
                        stats.disabled += 1;
                    }
                }
                "clear" => {
                    self.disabled.clear();
                    stats.disabled += 1;
                }
                "remove" => {
                    if let Some(key) = child
                        .attribute("key")
                        .map(str::trim)
                        .filter(|k| !k.is_empty())
                    {
                        self.disabled.remove(&key.to_ascii_lowercase());
                        stats.disabled += 1;
                    }
                }
                _ => {}
            }
        }
    }

    fn process_credentials(&mut self, node: Node<'_, '_>) {
        for source_node in node.children().filter(|node| node.is_element()) {
            let tag = source_node.tag_name().name();
            if tag.eq_ignore_ascii_case("clear") {
                self.credentials.clear();
                continue;
            }
            let key_lower = tag.to_ascii_lowercase();
            let fields = self.credentials.entry(key_lower).or_default();
            for item in source_node.children().filter(|node| node.is_element()) {
                match item.tag_name().name() {
                    "add" => {
                        let Some(field_name) = item.attribute("key").map(str::trim) else {
                            continue;
                        };
                        let value = item.attribute("value").unwrap_or("").trim();
                        if value.is_empty() {
                            continue;
                        }
                        match field_name.to_ascii_lowercase().as_str() {
                            "username" => fields.username = Some(value.to_string()),
                            "cleartextpassword" => fields.clear_text = Some(value.to_string()),
                            "password" => fields.encrypted = Some(value.to_string()),
                            _ => {}
                        }
                    }
                    "remove" => {
                        let Some(field_name) = item.attribute("key").map(str::trim) else {
                            continue;
                        };
                        match field_name.to_ascii_lowercase().as_str() {
                            "username" => fields.username = None,
                            "cleartextpassword" => fields.clear_text = None,
                            "password" => fields.encrypted = None,
                            _ => {}
                        }
                    }
                    _ => {}
                }
            }
        }
    }
}

fn classify_source_address(raw: &str) -> Result<bool, &'static str> {
    let value = raw.trim();
    if value.is_empty() {
        return Err("Package source address is empty.");
    }
    if value.chars().any(char::is_control) {
        return Err("Package source address contains control characters.");
    }

    if let Some(scheme_end) = value.find("://") {
        let scheme = &value[..scheme_end];
        if scheme.is_empty() || !is_valid_scheme(scheme) {
            return Err("Malformed package source URI.");
        }
        let rest = &value[scheme_end + 3..];
        if rest.is_empty() || rest.chars().any(char::is_whitespace) {
            return Err("Malformed package source URI.");
        }
        let authority_end = rest
            .find(|c| c == '/' || c == '?' || c == '#')
            .unwrap_or(rest.len());
        let authority = &rest[..authority_end];
        let host = match authority.rfind('@') {
            Some(at) => &authority[at + 1..],
            None => authority,
        };
        match scheme.to_ascii_lowercase().as_str() {
            "http" | "https" => {
                if host.is_empty() || host.chars().any(char::is_whitespace) {
                    return Err("Malformed package source URI.");
                }
                Ok(false)
            }
            "file" => Ok(true),
            _ => Err("Unsupported package source URI scheme."),
        }
    } else if let Some(colon) = scheme_prefix_without_slashes(value) {
        if colon == 1
            && value.as_bytes()[0].is_ascii_alphabetic()
            && matches!(value.as_bytes().get(2), Some(b'\\' | b'/'))
        {
            return Ok(true);
        }
        Err("Unsupported package source URI scheme.")
    } else {
        let has_whitespace = value.chars().any(char::is_whitespace);
        let looks_path_like = value.starts_with('/')
            || value.starts_with("./")
            || value.starts_with("../")
            || value.starts_with('~')
            || value.starts_with("\\\\")
            || (value.len() >= 3
                && value.as_bytes()[0].is_ascii_alphabetic()
                && value.as_bytes()[1] == b':'
                && matches!(value.as_bytes()[2], b'\\' | b'/'));
        if has_whitespace && !looks_path_like {
            return Err("Malformed package source address.");
        }
        Ok(true)
    }
}

fn is_valid_scheme(scheme: &str) -> bool {
    let mut bytes = scheme.bytes();
    let Some(first) = bytes.next() else {
        return false;
    };
    first.is_ascii_alphabetic()
        && bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
}

fn scheme_prefix_without_slashes(value: &str) -> Option<usize> {
    let colon = value.find(':')?;
    let prefix = &value[..colon];
    if !prefix.is_empty() && is_valid_scheme(prefix) {
        Some(colon)
    } else {
        None
    }
}

/// Strips URL userinfo and credential-bearing query parameters from an address.
pub fn sanitize_source_url(raw: &str) -> String {
    let mut result = raw.to_string();

    if let Some(scheme_sep) = result.find("://") {
        let authority_start = scheme_sep + 3;
        let rest = &result[authority_start..];
        let authority_end = rest
            .find(|c| c == '/' || c == '?' || c == '#')
            .unwrap_or(rest.len());
        let authority = &rest[..authority_end];
        if let Some(at) = authority.rfind('@') {
            let cut_end = authority_start + at + 1;
            result.replace_range(authority_start..cut_end, "");
        }
    }

    let Some(query_start) = result.find('?') else {
        return result;
    };
    let after_query = &result[query_start + 1..];
    let (query, fragment) = match after_query.find('#') {
        Some(index) => (&after_query[..index], Some(&after_query[index..])),
        None => (after_query, None),
    };
    let kept: Vec<&str> = query
        .split('&')
        .filter(|param| !param.is_empty())
        .filter(|param| {
            let name = param.split_once('=').map(|(name, _)| name).unwrap_or(param);
            !is_sensitive_query_name(name)
        })
        .collect();

    let mut rebuilt = String::with_capacity(result.len());
    rebuilt.push_str(&result[..query_start]);
    if !kept.is_empty() {
        rebuilt.push('?');
        rebuilt.push_str(&kept.join("&"));
    }
    if let Some(fragment) = fragment {
        rebuilt.push_str(fragment);
    }
    rebuilt
}

fn is_sensitive_query_name(name: &str) -> bool {
    let lower = name.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return false;
    }
    if matches!(
        lower.as_str(),
        "token"
            | "pat"
            | "password"
            | "passwd"
            | "pwd"
            | "apikey"
            | "key"
            | "sig"
            | "signature"
            | "auth"
            | "authorization"
            | "secret"
            | "credential"
            | "credentials"
    ) {
        return true;
    }
    lower
        .split(|c| c == '_' || c == '-' || c == '.')
        .filter(|segment| !segment.is_empty())
        .any(|segment| {
            matches!(
                segment,
                "token"
                    | "pat"
                    | "password"
                    | "passwd"
                    | "pwd"
                    | "apikey"
                    | "key"
                    | "sig"
                    | "signature"
                    | "auth"
                    | "authorization"
                    | "secret"
                    | "credential"
                    | "credentials"
            )
        })
}

/// Removes credentials from arbitrary error text, labels, and addresses.
pub fn sanitize_credentials_text(input: &str) -> String {
    let without_authorization = redact_authorization_headers(input);
    let without_tokens = redact_scheme_tokens(&without_authorization);
    let without_url_secrets = redact_urls(&without_tokens);
    redact_password_values(&without_url_secrets)
}

fn find_ascii_ci(haystack: &str, needle: &str, from: usize) -> Option<usize> {
    let haystack_bytes = haystack.as_bytes();
    let needle_bytes = needle.as_bytes();
    if needle_bytes.is_empty() || from + needle_bytes.len() > haystack_bytes.len() {
        return None;
    }
    for index in from..=haystack_bytes.len() - needle_bytes.len() {
        if haystack_bytes[index..index + needle_bytes.len()]
            .iter()
            .zip(needle_bytes)
            .all(|(a, b)| a.eq_ignore_ascii_case(b))
        {
            return Some(index);
        }
    }
    None
}

fn is_word_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'_'
}

fn redact_authorization_headers(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = String::with_capacity(input.len());
    let mut cursor = 0usize;
    let mut search = 0usize;
    while let Some(found) = find_ascii_ci(input, "authorization", search) {
        let keyword_end = found + "authorization".len();
        let boundary_before = found == 0 || !is_word_byte(bytes[found - 1]);
        let boundary_after = keyword_end >= bytes.len() || !is_word_byte(bytes[keyword_end]);
        if !boundary_before || !boundary_after {
            search = keyword_end;
            continue;
        }
        let mut pos = keyword_end;
        while pos < bytes.len()
            && bytes[pos].is_ascii_whitespace()
            && bytes[pos] != b'\n'
            && bytes[pos] != b'\r'
        {
            pos += 1;
        }
        if pos >= bytes.len() || bytes[pos] != b':' {
            search = keyword_end;
            continue;
        }
        pos += 1;
        let mut value_end = pos;
        while value_end < bytes.len() && bytes[value_end] != b'\n' && bytes[value_end] != b'\r' {
            value_end += 1;
        }
        output.push_str(&input[cursor..found]);
        output.push_str(&input[found..keyword_end]);
        output.push_str(": [redacted]");
        cursor = value_end;
        search = value_end;
    }
    output.push_str(&input[cursor..]);
    output
}

fn redact_scheme_tokens(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = String::with_capacity(input.len());
    let mut cursor = 0usize;
    let mut search = 0usize;
    loop {
        let bearer = find_ascii_ci(input, "bearer", search);
        let basic = find_ascii_ci(input, "basic", search);
        let found = match (bearer, basic) {
            (Some(a), Some(b)) => Some((a.min(b), if a <= b { "bearer" } else { "basic" })),
            (Some(a), None) => Some((a, "bearer")),
            (None, Some(b)) => Some((b, "basic")),
            (None, None) => None,
        };
        let Some((start, keyword)) = found else {
            break;
        };
        let keyword_end = start + keyword.len();
        let boundary_before = start == 0 || !is_word_byte(bytes[start - 1]);
        let boundary_after = keyword_end >= bytes.len() || !is_word_byte(bytes[keyword_end]);
        if !boundary_before || !boundary_after {
            search = keyword_end;
            continue;
        }
        let mut pos = keyword_end;
        let whitespace_start = pos;
        while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
            pos += 1;
        }
        if pos == whitespace_start || pos >= bytes.len() {
            search = keyword_end;
            continue;
        }
        let (token_start, token_end) = if matches!(bytes[pos], b'"' | b'\'') {
            let quote = bytes[pos];
            let start = pos + 1;
            let mut end = start;
            while end < bytes.len() && bytes[end] != quote {
                end += 1;
            }
            if end == start {
                search = keyword_end;
                continue;
            }
            (start, end)
        } else {
            let start = pos;
            let mut end = pos;
            while end < bytes.len() {
                let byte = bytes[end];
                if byte.is_ascii_whitespace()
                    || matches!(
                        byte,
                        b'"' | b'\'' | b',' | b';' | b')' | b']' | b'}' | b'<' | b'>'
                    )
                {
                    break;
                }
                end += 1;
            }
            if end == start {
                search = keyword_end;
                continue;
            }
            (start, end)
        };
        output.push_str(&input[cursor..token_start]);
        output.push_str("[redacted]");
        cursor = token_end;
        search = token_end;
    }
    output.push_str(&input[cursor..]);
    output
}

fn redact_urls(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = String::with_capacity(input.len());
    let mut cursor = 0usize;
    let mut search = 0usize;
    while let Some(sep) = find_ascii_ci(input, "://", search) {
        let mut scheme_start = sep;
        while scheme_start > 0 {
            let byte = bytes[scheme_start - 1];
            if byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.') {
                scheme_start -= 1;
            } else {
                break;
            }
        }
        if scheme_start == sep {
            search = sep + 3;
            continue;
        }
        let mut url_end = sep + 3;
        while url_end < bytes.len() {
            let byte = bytes[url_end];
            if byte.is_ascii_whitespace()
                || matches!(
                    byte,
                    b'"' | b'\'' | b'<' | b'>' | b')' | b']' | b'}' | b',' | b';'
                )
            {
                break;
            }
            url_end += 1;
        }
        output.push_str(&input[cursor..scheme_start]);
        output.push_str(&sanitize_source_url(&input[scheme_start..url_end]));
        cursor = url_end;
        search = url_end;
    }
    output.push_str(&input[cursor..]);
    output
}

fn redact_password_values(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = String::with_capacity(input.len());
    let mut cursor = 0usize;
    let mut search = 0usize;
    loop {
        let clear_text = find_ascii_ci(input, "cleartextpassword", search);
        let password = find_ascii_ci(input, "password", search);
        let found = match (clear_text, password) {
            (Some(a), Some(b)) => Some((
                a.min(b),
                if a <= b {
                    "cleartextpassword"
                } else {
                    "password"
                },
            )),
            (Some(a), None) => Some((a, "cleartextpassword")),
            (None, Some(b)) => Some((b, "password")),
            (None, None) => None,
        };
        let Some((start, keyword)) = found else {
            break;
        };
        let keyword_end = start + keyword.len();
        let boundary_before = start == 0 || !is_word_byte(bytes[start - 1]);
        let boundary_after = keyword_end >= bytes.len() || !is_word_byte(bytes[keyword_end]);
        if !boundary_before || !boundary_after {
            search = keyword_end;
            continue;
        }

        let mut pos = keyword_end;
        while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
            pos += 1;
        }
        if pos >= bytes.len() {
            search = keyword_end;
            continue;
        }

        // XML attribute / JSON key style: key="Password" value="secret"
        // or "Password": "secret".
        if matches!(bytes[pos], b'"' | b'\'') {
            pos += 1;
            while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
                pos += 1;
            }
            if find_ascii_ci(input, "value", pos) == Some(pos) {
                pos += "value".len();
                while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
                    pos += 1;
                }
                if pos < bytes.len() && bytes[pos] == b'=' {
                    pos += 1;
                    while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
                        pos += 1;
                    }
                    if let Some((value_start, value_end)) = credential_value_span(bytes, pos) {
                        output.push_str(&input[cursor..value_start]);
                        output.push_str("[redacted]");
                        cursor = value_end;
                        search = value_end;
                        continue;
                    }
                }
            }
            // JSON/quoted-key style: "Password": "secret".
            if pos < bytes.len() && matches!(bytes[pos], b':' | b'=') {
                pos += 1;
                while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
                    pos += 1;
                }
                if let Some((value_start, value_end)) = credential_value_span(bytes, pos) {
                    output.push_str(&input[cursor..value_start]);
                    output.push_str("[redacted]");
                    cursor = value_end;
                    search = value_end;
                    continue;
                }
            }
            search = keyword_end;
            continue;
        }

        if !matches!(bytes[pos], b'=' | b':') {
            search = keyword_end;
            continue;
        }
        pos += 1;
        while pos < bytes.len() && bytes[pos].is_ascii_whitespace() {
            pos += 1;
        }
        if let Some((value_start, value_end)) = credential_value_span(bytes, pos) {
            output.push_str(&input[cursor..value_start]);
            output.push_str("[redacted]");
            cursor = value_end;
            search = value_end;
        } else {
            search = keyword_end;
        }
    }
    output.push_str(&input[cursor..]);
    output
}

fn credential_value_span(bytes: &[u8], pos: usize) -> Option<(usize, usize)> {
    if pos >= bytes.len() {
        return None;
    }
    let byte = bytes[pos];
    if byte == b'"' || byte == b'\'' {
        let quote = byte;
        let start = pos + 1;
        let mut end = start;
        while end < bytes.len() && bytes[end] != quote {
            end += 1;
        }
        if end == start {
            return None;
        }
        if end < bytes.len() {
            return Some((start, end));
        }
        return Some((start, end));
    }
    let start = pos;
    let mut end = pos;
    while end < bytes.len() {
        let current = bytes[end];
        if current.is_ascii_whitespace()
            || matches!(
                current,
                b';' | b',' | b'&' | b'<' | b'>' | b')' | b']' | b'}' | b'"' | b'\''
            )
        {
            break;
        }
        end += 1;
    }
    if end == start {
        None
    } else {
        Some((start, end))
    }
}
