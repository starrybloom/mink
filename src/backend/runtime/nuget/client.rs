//! NuGet v3 HTTP and local-folder feed client (#102 search, #104 update check).

use std::cmp::Ordering;
use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering as AtomicOrdering};
use std::time::Duration;

use serde_json::Value;

use super::metadata;
use super::references;
use super::sources::{
    self, NugetSourceStatus, ResolvedSourceCredentials, ResolvedSourceEndpoint,
};
use super::version::{compare_nuget_versions, is_prerelease, parse_nuget_version};
use super::{MAX_XML_BYTES, canonicalize_best, path_to_string};
use crate::events::{
    NugetFeedCheckFailure, NugetPackageDetailsEvent, NugetPackageUpdateItem, NugetSearchEvent,
    NugetSearchOutcome, NugetSearchPackage, NugetUpdateCheckEvent, NugetUpdateCheckState,
    NugetUpdateStatus,
};

const HTTP_TIMEOUT: Duration = Duration::from_secs(15);
const MAX_RESPONSE_BYTES: usize = 4 * 1024 * 1024;
const SEARCH_TAKE: u32 = 25;

fn http_agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(HTTP_TIMEOUT)
        .timeout_read(HTTP_TIMEOUT)
        .timeout_write(HTTP_TIMEOUT)
        .timeout(HTTP_TIMEOUT)
        // Credentials must only ever reach the exact configured source.
        .redirects(0)
        .build()
}

fn cancelled(cancel: &AtomicBool) -> bool {
    cancel.load(AtomicOrdering::SeqCst)
}

fn sanitize_text(text: &str) -> String {
    sources::sanitize_credentials_text(text)
}

fn sanitize_message(message: Option<String>) -> Option<String> {
    message.map(|text| sanitize_text(&text))
}

fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] =
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut output = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = *chunk.get(1).unwrap_or(&0) as u32;
        let b2 = *chunk.get(2).unwrap_or(&0) as u32;
        let triple = (b0 << 16) | (b1 << 8) | b2;
        output.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        output.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        if chunk.len() > 1 {
            output.push(TABLE[((triple >> 6) & 0x3F) as usize] as char);
        } else {
            output.push('=');
        }
        if chunk.len() > 2 {
            output.push(TABLE[(triple & 0x3F) as usize] as char);
        } else {
            output.push('=');
        }
    }
    output
}

fn authorization_header(credentials: Option<&ResolvedSourceCredentials>) -> Option<String> {
    let credentials = credentials?;
    if credentials.username.is_none() && credentials.secret.is_none() {
        return None;
    }
    let username = credentials.username.as_deref().unwrap_or("");
    let secret = credentials.secret.as_deref().unwrap_or("");
    Some(format!(
        "Basic {}",
        base64_encode(format!("{username}:{secret}").as_bytes())
    ))
}

enum HttpOutcome {
    Ok(Vec<u8>),
    Auth(u16),
    Status(u16),
    Transport(String),
    TooLarge,
    Cancelled,
}

fn http_get_bounded(
    agent: &ureq::Agent,
    url: &str,
    credentials: Option<&ResolvedSourceCredentials>,
    cancel: &AtomicBool,
    accept: &str,
    max_bytes: usize,
) -> HttpOutcome {
    if cancelled(cancel) {
        return HttpOutcome::Cancelled;
    }
    let mut request = agent
        .get(url)
        .set("Accept", accept)
        .set("User-Agent", "mink-runtime/0.1");
    if let Some(header) = authorization_header(credentials) {
        request = request.set("Authorization", &header);
    }
    let response = match request.call() {
        Ok(response) => response,
        Err(ureq::Error::Status(status, _)) => {
            if cancelled(cancel) {
                return HttpOutcome::Cancelled;
            }
            return if status == 401 || status == 403 {
                HttpOutcome::Auth(status)
            } else {
                HttpOutcome::Status(status)
            };
        }
        Err(ureq::Error::Transport(error)) => {
            if cancelled(cancel) {
                return HttpOutcome::Cancelled;
            }
            return HttpOutcome::Transport(sanitize_text(&error.to_string()));
        }
    };
    let mut bytes = Vec::new();
    let mut reader = response.into_reader();
    if reader
        .by_ref()
        .take(max_bytes as u64 + 1)
        .read_to_end(&mut bytes)
        .is_err()
    {
        if cancelled(cancel) {
            return HttpOutcome::Cancelled;
        }
        return HttpOutcome::Transport("Response body could not be read.".to_string());
    }
    if cancelled(cancel) {
        return HttpOutcome::Cancelled;
    }
    if bytes.len() > max_bytes {
        return HttpOutcome::TooLarge;
    }
    HttpOutcome::Ok(bytes)
}

fn http_get(
    agent: &ureq::Agent,
    url: &str,
    credentials: Option<&ResolvedSourceCredentials>,
    cancel: &AtomicBool,
) -> HttpOutcome {
    http_get_bounded(
        agent,
        url,
        credentials,
        cancel,
        "application/json",
        MAX_RESPONSE_BYTES,
    )
}

fn percent_encode(input: &str) -> String {
    let mut output = String::with_capacity(input.len());
    for byte in input.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                output.push(*byte as char);
            }
            _ => output.push_str(&format!("%{byte:02X}")),
        }
    }
    output
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' && index + 2 < bytes.len() {
            let high = (bytes[index + 1] as char).to_digit(16);
            let low = (bytes[index + 2] as char).to_digit(16);
            if let (Some(high), Some(low)) = (high, low) {
                output.push(((high << 4) | low) as u8);
                index += 3;
                continue;
            }
        }
        output.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&output).into_owned()
}

fn append_query(base: &str, params: &[(&str, String)]) -> String {
    let mut url = base.to_string();
    let mut separator = if url.contains('?') { '&' } else { '?' };
    for (key, value) in params {
        url.push(separator);
        url.push_str(key);
        url.push('=');
        url.push_str(&percent_encode(value));
        separator = '&';
    }
    url
}

fn resolve_enabled_source(
    workspace: &Path,
    source_key: &str,
) -> Result<ResolvedSourceEndpoint, String> {
    let trimmed = source_key.trim();
    if trimmed.is_empty() {
        return Err("No package source is selected.".to_string());
    }
    let report = sources::list_sources(workspace);
    let found = report
        .sources
        .iter()
        .find(|source| source.key.eq_ignore_ascii_case(trimmed));
    if let Some(source) = found {
        if source.status != NugetSourceStatus::Enabled {
            let reason = match source.status {
                NugetSourceStatus::Disabled => {
                    format!("Package source '{}' is disabled.", source.key)
                }
                NugetSourceStatus::Cleared => {
                    format!("Package source '{}' was cleared by configuration.", source.key)
                }
                NugetSourceStatus::Overridden => format!(
                    "Package source '{}' was overridden by another configuration.",
                    source.key
                ),
                NugetSourceStatus::Enabled => unreachable!(),
            };
            return Err(sanitize_text(&reason));
        }
    }
    sources::resolve_source_endpoint(workspace, trimmed).ok_or_else(|| {
        let reason = match found {
            Some(source) => format!(
                "Package source '{}' is unavailable: {}",
                source.key, source.status_detail
            ),
            None => format!("Package source '{trimmed}' is unknown."),
        };
        sanitize_text(&reason)
    })
}

fn is_service_index_url(url: &str) -> bool {
    url.split('?')
        .next()
        .unwrap_or(url)
        .to_ascii_lowercase()
        .ends_with("index.json")
}

fn local_feed_path(address: &str, workspace: &Path) -> PathBuf {
    let trimmed = address.trim();
    let raw = if let Some(rest) = trimmed.strip_prefix("file://") {
        let rest = rest.strip_prefix("localhost").unwrap_or(rest);
        percent_decode(rest)
    } else if let Some(rest) = trimmed.strip_prefix("file:") {
        percent_decode(rest)
    } else if let Some(rest) = trimmed.strip_prefix("~/") {
        std::env::var_os("HOME")
            .map(|home| PathBuf::from(home).join(rest).to_string_lossy().into_owned())
            .unwrap_or_else(|| rest.to_string())
    } else {
        trimmed.to_string()
    };
    let path = PathBuf::from(raw);
    if path.is_absolute() {
        path
    } else {
        workspace.join(path)
    }
}

struct LocalPackage {
    id: String,
    versions: Vec<String>,
}

enum LocalScan {
    Ok(Vec<LocalPackage>),
    Cancelled,
    Error(String),
}

fn parse_nupkg_filename(file_name: &str) -> Option<(String, String)> {
    if file_name.len() <= 6 || !file_name.to_ascii_lowercase().ends_with(".nupkg") {
        return None;
    }
    let stem = &file_name[..file_name.len() - 6];
    let bytes = stem.as_bytes();
    for (index, ch) in stem.char_indices() {
        if ch != '.' || index == 0 || index + 1 >= bytes.len() {
            continue;
        }
        if !bytes[index + 1].is_ascii_digit() {
            continue;
        }
        let id = &stem[..index];
        let version = &stem[index + 1..];
        if !id.is_empty() && parse_nuget_version(version).is_some() {
            return Some((id.to_string(), version.to_string()));
        }
    }
    None
}

fn record_local_package(
    packages: &mut BTreeMap<String, LocalPackage>,
    id: &str,
    version: &str,
) {
    let key = id.to_ascii_lowercase();
    let entry = packages.entry(key).or_insert_with(|| LocalPackage {
        id: id.to_string(),
        versions: Vec::new(),
    });
    if !entry
        .versions
        .iter()
        .any(|existing| existing.eq_ignore_ascii_case(version))
    {
        entry.versions.push(version.to_string());
    }
}

fn scan_local_feed(path: &Path, cancel: &AtomicBool) -> LocalScan {
    if cancelled(cancel) {
        return LocalScan::Cancelled;
    }
    let entries = match fs::read_dir(path) {
        Ok(entries) => entries,
        Err(_) => {
            return LocalScan::Error(
                "Local package source directory could not be read.".to_string(),
            );
        }
    };
    let mut entries: Vec<_> = entries.flatten().collect();
    entries.sort_by_key(|entry| entry.file_name());
    let mut packages: BTreeMap<String, LocalPackage> = BTreeMap::new();
    for entry in entries {
        if cancelled(cancel) {
            return LocalScan::Cancelled;
        }
        let file_type = match entry.file_type() {
            Ok(file_type) => file_type,
            Err(_) => continue,
        };
        if file_type.is_file() {
            let file_name = entry.file_name().to_string_lossy().into_owned();
            if let Some((id, version)) = parse_nupkg_filename(&file_name) {
                record_local_package(&mut packages, &id, &version);
            }
        } else if file_type.is_dir() {
            let id_dir = entry.file_name().to_string_lossy().into_owned();
            let Ok(version_entries) = fs::read_dir(entry.path()) else {
                continue;
            };
            let mut version_entries: Vec<_> = version_entries.flatten().collect();
            version_entries.sort_by_key(|entry| entry.file_name());
            for version_entry in version_entries {
                if cancelled(cancel) {
                    return LocalScan::Cancelled;
                }
                let Ok(version_type) = version_entry.file_type() else {
                    continue;
                };
                if !version_type.is_dir() {
                    continue;
                }
                let version_dir = version_entry.file_name().to_string_lossy().into_owned();
                let Ok(package_entries) = fs::read_dir(version_entry.path()) else {
                    continue;
                };
                for package_entry in package_entries.flatten() {
                    if cancelled(cancel) {
                        return LocalScan::Cancelled;
                    }
                    let Ok(package_type) = package_entry.file_type() else {
                        continue;
                    };
                    if !package_type.is_file() {
                        continue;
                    }
                    let file_name = package_entry.file_name().to_string_lossy().into_owned();
                    if !file_name.to_ascii_lowercase().ends_with(".nupkg") {
                        continue;
                    }
                    if parse_nuget_version(&version_dir).is_none() {
                        continue;
                    }
                    let id = if !id_dir.is_empty() {
                        id_dir.clone()
                    } else {
                        match parse_nupkg_filename(&file_name) {
                            Some((id, _)) => id,
                            None => continue,
                        }
                    };
                    record_local_package(&mut packages, &id, &version_dir);
                }
            }
        }
    }
    if cancelled(cancel) {
        return LocalScan::Cancelled;
    }
    LocalScan::Ok(packages.into_values().collect())
}

fn sort_versions_desc(versions: &mut Vec<String>, include_prerelease: bool) {
    let mut filtered: Vec<String> = Vec::with_capacity(versions.len());
    for version in versions.drain(..) {
        if !include_prerelease && is_prerelease(&version) {
            continue;
        }
        if !filtered
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(&version))
        {
            filtered.push(version);
        }
    }
    filtered.sort_by(|left, right| match compare_nuget_versions(left, right) {
        Some(Ordering::Greater) => Ordering::Less,
        Some(Ordering::Less) => Ordering::Greater,
        Some(Ordering::Equal) => left.cmp(right),
        None => right.cmp(left),
    });
    *versions = filtered;
}

fn search_event(
    workspace_path: &str,
    request_id: u64,
    source_key: &str,
    query: &str,
    outcome: NugetSearchOutcome,
    packages: Vec<NugetSearchPackage>,
    total_hits: u64,
    sanitized_url: Option<String>,
    message: Option<String>,
) -> NugetSearchEvent {
    NugetSearchEvent {
        workspace_path: workspace_path.to_string(),
        request_id,
        source_key: sanitize_text(source_key),
        query: query.to_string(),
        outcome,
        packages,
        total_hits,
        sanitized_url: sanitized_url.map(|url| sources::sanitize_source_url(&url)),
        message: sanitize_message(message),
    }
}

fn http_failure_search_event(
    failure: HttpOutcome,
    workspace_path: &str,
    request_id: u64,
    source_key: &str,
    query: &str,
    sanitized_url: Option<String>,
) -> NugetSearchEvent {
    match failure {
        HttpOutcome::Cancelled => search_event(
            workspace_path,
            request_id,
            source_key,
            query,
            NugetSearchOutcome::Cancelled,
            Vec::new(),
            0,
            sanitized_url,
            None,
        ),
        HttpOutcome::Auth(status) => search_event(
            workspace_path,
            request_id,
            source_key,
            query,
            NugetSearchOutcome::AuthFailed,
            Vec::new(),
            0,
            sanitized_url,
            Some(format!(
                "Authentication failed (HTTP {status}) for source '{source_key}'. Check the configured credentials."
            )),
        ),
        HttpOutcome::Status(status) => search_event(
            workspace_path,
            request_id,
            source_key,
            query,
            NugetSearchOutcome::Error,
            Vec::new(),
            0,
            sanitized_url,
            Some(format!("Package source '{source_key}' returned HTTP {status}.")),
        ),
        HttpOutcome::Transport(message) => search_event(
            workspace_path,
            request_id,
            source_key,
            query,
            NugetSearchOutcome::Error,
            Vec::new(),
            0,
            sanitized_url,
            Some(format!(
                "Package source '{source_key}' could not be reached: {message}"
            )),
        ),
        HttpOutcome::TooLarge => search_event(
            workspace_path,
            request_id,
            source_key,
            query,
            NugetSearchOutcome::Error,
            Vec::new(),
            0,
            sanitized_url,
            Some(format!(
                "Package source '{source_key}' response exceeded the 4 MiB limit."
            )),
        ),
        HttpOutcome::Ok(_) => search_event(
            workspace_path,
            request_id,
            source_key,
            query,
            NugetSearchOutcome::Error,
            Vec::new(),
            0,
            sanitized_url,
            Some(format!("Package source '{source_key}' returned an invalid response.")),
        ),
    }
}

/// Searches exactly one configured NuGet source without contacting any other
/// source. Returns the terminal search event; callers emit `Searching` first.
pub fn perform_search(
    workspace_path: &Path,
    source_key: &str,
    query: &str,
    include_prerelease: bool,
    request_id: u64,
    cancel: &AtomicBool,
) -> NugetSearchEvent {
    let workspace = canonicalize_best(workspace_path);
    let workspace_string = path_to_string(&workspace);
    let requested_key = sanitize_text(source_key.trim());
    if cancelled(cancel) {
        return search_event(
            &workspace_string,
            request_id,
            &requested_key,
            query,
            NugetSearchOutcome::Cancelled,
            Vec::new(),
            0,
            None,
            None,
        );
    }
    let endpoint = match resolve_enabled_source(&workspace, source_key) {
        Ok(endpoint) => endpoint,
        Err(reason) => {
            return search_event(
                &workspace_string,
                request_id,
                &requested_key,
                query,
                NugetSearchOutcome::SourceUnavailable,
                Vec::new(),
                0,
                None,
                Some(reason),
            );
        }
    };
    let canonical_key = sanitize_text(&endpoint.key);
    let sanitized_url = Some(sources::sanitize_source_url(&endpoint.address));
    if cancelled(cancel) {
        return search_event(
            &workspace_string,
            request_id,
            &canonical_key,
            query,
            NugetSearchOutcome::Cancelled,
            Vec::new(),
            0,
            sanitized_url,
            None,
        );
    }
    if endpoint.is_local {
        let path = local_feed_path(&endpoint.address, &workspace);
        return match scan_local_feed(&path, cancel) {
            LocalScan::Cancelled => search_event(
                &workspace_string,
                request_id,
                &canonical_key,
                query,
                NugetSearchOutcome::Cancelled,
                Vec::new(),
                0,
                sanitized_url,
                None,
            ),
            LocalScan::Error(message) => search_event(
                &workspace_string,
                request_id,
                &canonical_key,
                query,
                NugetSearchOutcome::Error,
                Vec::new(),
                0,
                sanitized_url,
                Some(message),
            ),
            LocalScan::Ok(local_packages) => {
                let needle = query.trim().to_lowercase();
                let mut packages = Vec::new();
                for local in local_packages {
                    if !local.id.to_lowercase().contains(&needle) {
                        continue;
                    }
                    let mut versions = local.versions;
                    sort_versions_desc(&mut versions, include_prerelease);
                    let Some(latest_version) = versions.first().cloned() else {
                        continue;
                    };
                    packages.push(NugetSearchPackage {
                        package_id: sanitize_text(&local.id),
                        authors: String::new(),
                        description: String::new(),
                        latest_version: sanitize_text(&latest_version),
                        available_versions: versions
                            .iter()
                            .map(|version| sanitize_text(version))
                            .collect(),
                        source_key: canonical_key.clone(),
                        project_url: None,
                        license_expression: None,
                        repository_url: None,
                        total_downloads: None,
                        owners: String::new(),
                        icon_url: None,
                        license_url: None,
                        tags: Vec::new(),
                        verified: false,
                    });
                }
                packages.sort_by(|left, right| {
                    left.package_id
                        .to_ascii_lowercase()
                        .cmp(&right.package_id.to_ascii_lowercase())
                        .then_with(|| left.package_id.cmp(&right.package_id))
                });
                let total_hits = packages.len() as u64;
                let outcome = if packages.is_empty() {
                    NugetSearchOutcome::Empty
                } else {
                    NugetSearchOutcome::Results
                };
                search_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    query,
                    outcome,
                    packages,
                    total_hits,
                    sanitized_url,
                    None,
                )
            }
        };
    }

    let agent = http_agent();
    let search_url = if is_service_index_url(&endpoint.address) {
        let outcome = http_get(
            &agent,
            &endpoint.address,
            endpoint.credentials.as_ref(),
            cancel,
        );
        let bytes = match outcome {
            HttpOutcome::Ok(bytes) => bytes,
            failure => {
                return http_failure_search_event(
                    failure,
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    query,
                    sanitized_url,
                );
            }
        };
        if cancelled(cancel) {
            return search_event(
                &workspace_string,
                request_id,
                &canonical_key,
                query,
                NugetSearchOutcome::Cancelled,
                Vec::new(),
                0,
                sanitized_url,
                None,
            );
        }
        let value: Value = match serde_json::from_slice(&bytes) {
            Ok(value) => value,
            Err(_) => {
                return search_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    query,
                    NugetSearchOutcome::Error,
                    Vec::new(),
                    0,
                    sanitized_url,
                    Some("Source index could not be parsed.".to_string()),
                );
            }
        };
        let endpoints = parse_service_index(&value);
        match endpoints.search_query_service {
            Some(url) => url,
            None => {
                return search_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    query,
                    NugetSearchOutcome::Error,
                    Vec::new(),
                    0,
                    sanitized_url,
                    Some("Package source does not advertise a SearchQueryService.".to_string()),
                );
            }
        }
    } else {
        endpoint.address.trim().to_string()
    };
    let search_url = append_query(
        &search_url,
        &[
            ("q", query.to_string()),
            (
                "prerelease",
                if include_prerelease { "true" } else { "false" }.to_string(),
            ),
            ("semVerLevel", "2.0.0".to_string()),
            ("take", SEARCH_TAKE.to_string()),
        ],
    );
    let outcome = http_get(&agent, &search_url, endpoint.credentials.as_ref(), cancel);
    let bytes = match outcome {
        HttpOutcome::Ok(bytes) => bytes,
        failure => {
            return http_failure_search_event(
                failure,
                &workspace_string,
                request_id,
                &canonical_key,
                query,
                sanitized_url,
            );
        }
    };
    if cancelled(cancel) {
        return search_event(
            &workspace_string,
            request_id,
            &canonical_key,
            query,
            NugetSearchOutcome::Cancelled,
            Vec::new(),
            0,
            sanitized_url,
            None,
        );
    }
    let value: Value = match serde_json::from_slice(&bytes) {
        Ok(value) => value,
        Err(_) => {
            return search_event(
                &workspace_string,
                request_id,
                &canonical_key,
                query,
                NugetSearchOutcome::Error,
                Vec::new(),
                0,
                sanitized_url,
                Some("Search response could not be parsed.".to_string()),
            );
        }
    };
    let Some(data) = value.get("data").and_then(Value::as_array) else {
        return search_event(
            &workspace_string,
            request_id,
            &canonical_key,
            query,
            NugetSearchOutcome::Error,
            Vec::new(),
            0,
            sanitized_url,
            Some("Search response did not contain a package list.".to_string()),
        );
    };
    let mut packages = Vec::new();
    for entry in data {
        let Some(object) = entry.as_object() else {
            continue;
        };
        let Some(package_id) = object
            .get("id")
            .or_else(|| object.get("packageId"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
        else {
            continue;
        };
        let declared_version = object
            .get("version")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        let mut versions: Vec<String> = object
            .get("versions")
            .and_then(Value::as_array)
            .map(|versions| {
                versions
                    .iter()
                    .filter_map(|version| {
                        version
                            .get("version")
                            .and_then(Value::as_str)
                            .or_else(|| version.as_str())
                    })
                    .map(str::trim)
                    .filter(|version| !version.is_empty())
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default();
        if versions.is_empty() && !declared_version.is_empty() {
            versions.push(declared_version.clone());
        }
        sort_versions_desc(&mut versions, include_prerelease);
        let latest_version = versions
            .first()
            .cloned()
            .unwrap_or(declared_version);
        if latest_version.is_empty() && versions.is_empty() {
            continue;
        }
        let authors = match object.get("authors") {
            Some(Value::String(value)) => value.clone(),
            Some(Value::Array(values)) => values
                .iter()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join(", "),
            _ => String::new(),
        };
        let description = object
            .get("description")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let project_url = object
            .get("projectUrl")
            .or_else(|| object.get("project_url"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| !url.is_empty())
            .map(sources::sanitize_source_url);
        let license_expression = object
            .get("licenseExpression")
            .or_else(|| object.get("license_expression"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string);
        let repository_url = object
            .get("repositoryUrl")
            .or_else(|| object.get("repository_url"))
            .or_else(|| object.get("repository").and_then(|value| value.get("url")))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| !url.is_empty())
            .map(sources::sanitize_source_url);
        let total_downloads = object.get("totalDownloads").and_then(|value| {
            value
                .as_u64()
                .or_else(|| value.as_str().and_then(|text| text.parse::<u64>().ok()))
        });
        let owners = match object.get("owners") {
            Some(Value::String(value)) => value.clone(),
            Some(Value::Array(values)) => values
                .iter()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join(", "),
            _ => String::new(),
        };
        let icon_url = object
            .get("iconUrl")
            .or_else(|| object.get("icon_url"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| !url.is_empty())
            .map(sources::sanitize_source_url);
        let license_url = object
            .get("licenseUrl")
            .or_else(|| object.get("license_url"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| !url.is_empty())
            .map(sources::sanitize_source_url);
        let tags: Vec<String> = match object.get("tags") {
            Some(Value::String(value)) => value
                .split(|ch: char| ch.is_whitespace() || ch == ',')
                .map(str::trim)
                .filter(|tag| !tag.is_empty())
                .map(str::to_string)
                .collect(),
            Some(Value::Array(values)) => values
                .iter()
                .filter_map(Value::as_str)
                .map(str::trim)
                .filter(|tag| !tag.is_empty())
                .map(str::to_string)
                .collect(),
            _ => Vec::new(),
        };
        let verified = object
            .get("verified")
            .map(|value| {
                value.as_bool().unwrap_or_else(|| {
                    value
                        .as_str()
                        .is_some_and(|text| text.trim().eq_ignore_ascii_case("true"))
                })
            })
            .unwrap_or(false);
        packages.push(NugetSearchPackage {
            package_id: sanitize_text(package_id),
            authors: sanitize_text(&authors),
            description: sanitize_text(&description),
            latest_version: sanitize_text(&latest_version),
            available_versions: versions
                .iter()
                .map(|version| sanitize_text(version))
                .collect(),
            source_key: canonical_key.clone(),
            project_url,
            license_expression: license_expression.map(|value| sanitize_text(&value)),
            repository_url,
            total_downloads,
            owners: sanitize_text(&owners),
            icon_url,
            license_url,
            tags: tags.iter().map(|tag| sanitize_text(tag)).collect(),
            verified,
        });
    }
    let total_hits = value
        .get("totalHits")
        .and_then(|value| {
            value
                .as_u64()
                .or_else(|| value.as_f64().map(|number| number.max(0.0) as u64))
        })
        .unwrap_or(packages.len() as u64);
    let outcome = if packages.is_empty() {
        NugetSearchOutcome::Empty
    } else {
        NugetSearchOutcome::Results
    };
    search_event(
        &workspace_string,
        request_id,
        &canonical_key,
        query,
        outcome,
        packages,
        total_hits,
        sanitized_url,
        None,
    )
}

struct ServiceIndexEndpoints {
    search_query_service: Option<String>,
    package_base_address: Option<String>,
}

fn parse_service_index(value: &Value) -> ServiceIndexEndpoints {
    let mut endpoints = ServiceIndexEndpoints {
        search_query_service: None,
        package_base_address: None,
    };
    let Some(resources) = value.get("resources").and_then(Value::as_array) else {
        return endpoints;
    };
    for resource in resources {
        let Some(resource_type) = resource.get("@type").and_then(|value| {
            value
                .as_str()
                .map(|text| vec![text.to_string()])
                .or_else(|| {
                    value.as_array().map(|types| {
                        types
                            .iter()
                            .filter_map(Value::as_str)
                            .map(str::to_string)
                            .collect()
                    })
                })
        }) else {
            continue;
        };
        let Some(id) = resource
            .get("@id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
        else {
            continue;
        };
        for resource_type in resource_type {
            let lower = resource_type.to_ascii_lowercase();
            if lower.starts_with("searchqueryservice")
                && endpoints.search_query_service.is_none()
            {
                endpoints.search_query_service = Some(id.to_string());
            } else if lower.starts_with("packagebaseaddress/3.0.0")
                && endpoints.package_base_address.is_none()
            {
                endpoints.package_base_address = Some(id.to_string());
            }
        }
    }
    endpoints
}

// ---------------------------------------------------------------------------
// Manual update check (#104)
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct FeedSpec {
    key: String,
    address: String,
    credentials: Option<ResolvedSourceCredentials>,
    is_local: bool,
    sanitized_url: String,
}

fn update_event(
    workspace_path: &str,
    request_id: u64,
    project_path: &str,
    include_prerelease: bool,
    state: NugetUpdateCheckState,
    checked_feed_count: u32,
    confirmed_feed_names: Vec<String>,
    items: Vec<NugetPackageUpdateItem>,
    failed_feeds: Vec<NugetFeedCheckFailure>,
    message: Option<String>,
) -> NugetUpdateCheckEvent {
    NugetUpdateCheckEvent {
        workspace_path: workspace_path.to_string(),
        request_id,
        project_path: project_path.to_string(),
        include_prerelease,
        state,
        checked_feed_count,
        confirmed_feed_names: confirmed_feed_names
            .into_iter()
            .map(|name| sanitize_text(&name))
            .collect(),
        items,
        failed_feeds,
        message: sanitize_message(message),
    }
}

fn feed_failure(source_key: &str, sanitized_url: &str, message: &str) -> NugetFeedCheckFailure {
    NugetFeedCheckFailure {
        source_key: sanitize_text(source_key),
        sanitized_url: sources::sanitize_source_url(sanitized_url),
        message: sanitize_text(message),
    }
}

fn feed_failure_message(source_key: &str, failure: HttpOutcome) -> Option<String> {
    let message = match failure {
        HttpOutcome::Cancelled => return None,
        HttpOutcome::Auth(status) => format!(
            "Authentication failed (HTTP {status}) for source '{source_key}'. Check the configured credentials."
        ),
        HttpOutcome::Status(status) => {
            format!("Package source '{source_key}' returned HTTP {status}.")
        }
        HttpOutcome::Transport(message) => {
            format!("Package source '{source_key}' could not be reached: {message}")
        }
        HttpOutcome::TooLarge => {
            format!("Package source '{source_key}' response exceeded the 4 MiB limit.")
        }
        HttpOutcome::Ok(_) => format!("Package source '{source_key}' returned an invalid response."),
    };
    Some(sanitize_text(&message))
}

fn fetch_feed_endpoints(
    agent: &ureq::Agent,
    feed: &FeedSpec,
    cancel: &AtomicBool,
) -> Result<ServiceIndexEndpoints, Option<HttpOutcome>> {
    if cancelled(cancel) {
        return Err(Some(HttpOutcome::Cancelled));
    }
    if is_service_index_url(&feed.address) {
        let outcome = http_get(agent, &feed.address, feed.credentials.as_ref(), cancel);
        let bytes = match outcome {
            HttpOutcome::Ok(bytes) => bytes,
            failure => return Err(Some(failure)),
        };
        if cancelled(cancel) {
            return Err(Some(HttpOutcome::Cancelled));
        }
        let value: Value = serde_json::from_slice(&bytes)
            .map_err(|_| Some(HttpOutcome::Ok(Vec::new())))?;
        Ok(parse_service_index(&value))
    } else if feed.address.trim_end().ends_with('/') {
        Ok(ServiceIndexEndpoints {
            search_query_service: None,
            package_base_address: Some(feed.address.trim().to_string()),
        })
    } else {
        Ok(ServiceIndexEndpoints {
            search_query_service: Some(feed.address.trim().to_string()),
            package_base_address: None,
        })
    }
}

fn parse_flat_container_versions(bytes: &[u8]) -> Result<Vec<String>, ()> {
    let value: Value = serde_json::from_slice(bytes).map_err(|_| ())?;
    let Some(versions) = value.get("versions").and_then(Value::as_array) else {
        return Err(());
    };
    Ok(versions
        .iter()
        .filter_map(Value::as_str)
        .map(str::trim)
        .filter(|version| !version.is_empty())
        .map(str::to_string)
        .collect())
}

fn parse_search_versions(bytes: &[u8], package_id: &str) -> Result<Vec<String>, ()> {
    let value: Value = serde_json::from_slice(bytes).map_err(|_| ())?;
    let Some(data) = value.get("data").and_then(Value::as_array) else {
        return Err(());
    };
    for entry in data {
        let Some(object) = entry.as_object() else {
            continue;
        };
        let Some(id) = object
            .get("id")
            .or_else(|| object.get("packageId"))
            .and_then(Value::as_str)
        else {
            continue;
        };
        if !id.eq_ignore_ascii_case(package_id) {
            continue;
        }
        let mut versions: Vec<String> = object
            .get("versions")
            .and_then(Value::as_array)
            .map(|versions| {
                versions
                    .iter()
                    .filter_map(|version| {
                        version
                            .get("version")
                            .and_then(Value::as_str)
                            .or_else(|| version.as_str())
                    })
                    .map(str::trim)
                    .filter(|version| !version.is_empty())
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default();
        if versions.is_empty()
            && let Some(version) = object.get("version").and_then(Value::as_str)
        {
            versions.push(version.trim().to_string());
        }
        return Ok(versions);
    }
    Ok(Vec::new())
}

struct HttpFeedResult {
    key: String,
    versions: HashMap<String, Vec<String>>,
}

enum FeedCheckOutcome {
    Healthy(HttpFeedResult),
    Failed(NugetFeedCheckFailure),
    Cancelled,
}

fn search_url_for_package(search_url: &str, package_id: &str) -> String {
    append_query(
        search_url,
        &[
            ("q", package_id.to_string()),
            ("prerelease", "true".to_string()),
            ("semVerLevel", "2.0.0".to_string()),
            ("take", "20".to_string()),
        ],
    )
}

fn check_http_feed(
    agent: &ureq::Agent,
    feed: &FeedSpec,
    package_ids: &[(String, String)],
    cancel: &AtomicBool,
) -> FeedCheckOutcome {
    let endpoints = match fetch_feed_endpoints(agent, feed, cancel) {
        Ok(endpoints) => endpoints,
        Err(Some(HttpOutcome::Cancelled)) => return FeedCheckOutcome::Cancelled,
        Err(Some(failure)) => {
            if cancelled(cancel) {
                return FeedCheckOutcome::Cancelled;
            }
            let message = feed_failure_message(&feed.key, failure)
                .unwrap_or_else(|| "Package source returned an invalid response.".to_string());
            return FeedCheckOutcome::Failed(feed_failure(
                &feed.key,
                &feed.sanitized_url,
                &message,
            ));
        }
        Err(None) => {
            return FeedCheckOutcome::Failed(feed_failure(
                &feed.key,
                &feed.sanitized_url,
                "Source index could not be parsed.",
            ));
        }
    };
    if endpoints.package_base_address.is_none() && endpoints.search_query_service.is_none() {
        return FeedCheckOutcome::Failed(feed_failure(
            &feed.key,
            &feed.sanitized_url,
            "Package source does not advertise PackageBaseAddress or SearchQueryService.",
        ));
    }
    let mut versions_by_package: HashMap<String, Vec<String>> = HashMap::new();
    for (package_id, id_lower) in package_ids {
        if cancelled(cancel) {
            return FeedCheckOutcome::Cancelled;
        }
        let mut versions: Option<Vec<String>> = None;
        let mut flat_fallback = false;
        if let Some(base) = endpoints.package_base_address.as_deref() {
            let base = if base.ends_with('/') {
                base.to_string()
            } else {
                format!("{base}/")
            };
            let url = format!(
                "{}{}/index.json",
                base,
                percent_encode(&id_lower.to_ascii_lowercase())
            );
            match http_get(agent, &url, feed.credentials.as_ref(), cancel) {
                HttpOutcome::Ok(bytes) => {
                    if cancelled(cancel) {
                        return FeedCheckOutcome::Cancelled;
                    }
                    match parse_flat_container_versions(&bytes) {
                        Ok(parsed) => versions = Some(parsed),
                        Err(()) => {
                            return FeedCheckOutcome::Failed(feed_failure(
                                &feed.key,
                                &feed.sanitized_url,
                                &format!(
                                    "Package metadata for '{package_id}' could not be parsed."
                                ),
                            ));
                        }
                    }
                }
                HttpOutcome::Status(404) => {
                    flat_fallback = true;
                }
                HttpOutcome::Cancelled => return FeedCheckOutcome::Cancelled,
                failure => {
                    if cancelled(cancel) {
                        return FeedCheckOutcome::Cancelled;
                    }
                    let message = feed_failure_message(&feed.key, failure).unwrap_or_else(|| {
                        "Package source returned an invalid response.".to_string()
                    });
                    return FeedCheckOutcome::Failed(feed_failure(
                        &feed.key,
                        &feed.sanitized_url,
                        &message,
                    ));
                }
            }
        } else {
            flat_fallback = true;
        }
        if versions.is_none() && flat_fallback {
            if let Some(search_url) = endpoints.search_query_service.as_deref() {
                let url = search_url_for_package(search_url, package_id);
                match http_get(agent, &url, feed.credentials.as_ref(), cancel) {
                    HttpOutcome::Ok(bytes) => {
                        if cancelled(cancel) {
                            return FeedCheckOutcome::Cancelled;
                        }
                        match parse_search_versions(&bytes, package_id) {
                            Ok(parsed) => versions = Some(parsed),
                            Err(()) => {
                                return FeedCheckOutcome::Failed(feed_failure(
                                    &feed.key,
                                    &feed.sanitized_url,
                                    &format!(
                                        "Package metadata for '{package_id}' could not be parsed."
                                    ),
                                ));
                            }
                        }
                    }
                    HttpOutcome::Status(404) => {
                        versions = Some(Vec::new());
                    }
                    HttpOutcome::Cancelled => return FeedCheckOutcome::Cancelled,
                    failure => {
                        if cancelled(cancel) {
                            return FeedCheckOutcome::Cancelled;
                        }
                        let message =
                            feed_failure_message(&feed.key, failure).unwrap_or_else(|| {
                                "Package source returned an invalid response.".to_string()
                            });
                        return FeedCheckOutcome::Failed(feed_failure(
                            &feed.key,
                            &feed.sanitized_url,
                            &message,
                        ));
                    }
                }
            } else if versions.is_none() {
                versions = Some(Vec::new());
            }
        }
        if let Some(parsed) = versions
            && !parsed.is_empty()
        {
            versions_by_package.insert(id_lower.clone(), parsed);
        }
        if cancelled(cancel) {
            return FeedCheckOutcome::Cancelled;
        }
    }
    FeedCheckOutcome::Healthy(HttpFeedResult {
        key: feed.key.clone(),
        versions: versions_by_package,
    })
}

/// Checks configured (or one selected) feeds for available updates without
/// writing or mutating any project file. Returns the terminal event; callers
/// emit `Running` first.
pub fn perform_update_check(
    workspace_path: &Path,
    project_path: &Path,
    include_prerelease: bool,
    only_source_key: Option<&str>,
    request_id: u64,
    cancel: &AtomicBool,
) -> NugetUpdateCheckEvent {
    let workspace = canonicalize_best(workspace_path);
    let workspace_string = path_to_string(&workspace);
    let project_canonical = canonicalize_best(project_path);
    let project_string = path_to_string(&project_canonical);
    if cancelled(cancel) {
        return update_event(
            &workspace_string,
            request_id,
            &project_string,
            include_prerelease,
            NugetUpdateCheckState::Cancelled,
            0,
            Vec::new(),
            Vec::new(),
            Vec::new(),
            None,
        );
    }
    let project_reports: Vec<references::NugetProjectReferencesReport> =
        if project_canonical.is_dir() {
            let discovered = crate::dotnet::targets::discover_dotnet_targets(&workspace);
            let mut reports = Vec::new();
            for target in discovered.targets {
                if target.kind == crate::dotnet::targets::DotnetTargetKind::Project {
                    let report = references::inspect_references(
                        Path::new(&target.path),
                        Some(&workspace),
                    );
                    if report.error.is_none() {
                        reports.push(report);
                    }
                }
            }
            reports
        } else {
            let report = references::inspect_references(project_path, Some(&workspace));
            if let Some(error) = &report.error {
                return update_event(
                    &workspace_string,
                    request_id,
                    &report.project_path,
                    include_prerelease,
                    NugetUpdateCheckState::Failed,
                    0,
                    Vec::new(),
                    Vec::new(),
                    Vec::new(),
                    Some(error.clone()),
                );
            }
            vec![report]
        };
    let project_string = if project_canonical.is_dir() {
        project_string
    } else {
        project_reports
            .first()
            .map(|report| report.project_path.clone())
            .unwrap_or(project_string)
    };

    let sources_report = sources::list_sources(&workspace);
    let mut feeds: Vec<FeedSpec> = Vec::new();
    let mut failed_feeds: Vec<NugetFeedCheckFailure> = Vec::new();
    if let Some(only_key) = only_source_key {
        let trimmed = only_key.trim();
        if trimmed.is_empty() {
            failed_feeds.push(feed_failure(
                "",
                "",
                "No package source was selected for this update check.",
            ));
        } else {
            let found = sources_report
                .sources
                .iter()
                .find(|source| source.key.eq_ignore_ascii_case(trimmed));
            match found {
                Some(source) if source.status != NugetSourceStatus::Enabled => {
                    let reason = match source.status {
                        NugetSourceStatus::Disabled => {
                            format!("Package source '{}' is disabled.", source.key)
                        }
                        NugetSourceStatus::Cleared => {
                            format!("Package source '{}' was cleared by configuration.", source.key)
                        }
                        NugetSourceStatus::Overridden => format!(
                            "Package source '{}' was overridden by another configuration.",
                            source.key
                        ),
                        NugetSourceStatus::Enabled => unreachable!(),
                    };
                    failed_feeds.push(feed_failure(
                        &source.key,
                        &sources::sanitize_source_url(&source.display_url),
                        &reason,
                    ));
                }
                Some(source) => match sources::resolve_source_endpoint(&workspace, trimmed) {
                    Some(endpoint) => feeds.push(FeedSpec {
                        key: endpoint.key.clone(),
                        address: endpoint.address.clone(),
                        credentials: endpoint.credentials.clone(),
                        is_local: endpoint.is_local,
                        sanitized_url: sources::sanitize_source_url(&endpoint.address),
                    }),
                    None => failed_feeds.push(feed_failure(
                        &source.key,
                        &sources::sanitize_source_url(&source.display_url),
                        &format!("Package source '{}' is unavailable.", source.key),
                    )),
                },
                None => failed_feeds.push(feed_failure(
                    trimmed,
                    "",
                    &format!("Package source '{trimmed}' is unknown."),
                )),
            }
        }
    } else {
        let mut enabled: Vec<_> = sources_report
            .sources
            .iter()
            .filter(|source| source.status == NugetSourceStatus::Enabled)
            .collect();
        enabled.sort_by_key(|source| source.priority.unwrap_or(u32::MAX));
        for source in enabled {
            match sources::resolve_source_endpoint(&workspace, &source.key) {
                Some(endpoint) => feeds.push(FeedSpec {
                    key: endpoint.key.clone(),
                    address: endpoint.address.clone(),
                    credentials: endpoint.credentials.clone(),
                    is_local: endpoint.is_local,
                    sanitized_url: sources::sanitize_source_url(&endpoint.address),
                }),
                None => failed_feeds.push(feed_failure(
                    &source.key,
                    &sources::sanitize_source_url(&source.display_url),
                    &format!("Package source '{}' is unavailable.", source.key),
                )),
            }
        }
    }

    let mut confirmed_feed_names: Vec<String> = Vec::new();
    let mut healthy_results: Vec<HttpFeedResult> = Vec::new();
    let agent = http_agent();
    let mut seen_package_ids: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut package_ids: Vec<(String, String)> = Vec::new();
    for report in &project_reports {
        for reference in &report.direct_references {
            let lower = reference.package_id.to_ascii_lowercase();
            if seen_package_ids.insert(lower.clone()) {
                package_ids.push((reference.package_id.clone(), lower));
            }
        }
    }

    for feed in &feeds {
        if cancelled(cancel) {
            return update_event(
                &workspace_string,
                request_id,
                &project_string,
                include_prerelease,
                NugetUpdateCheckState::Cancelled,
                (confirmed_feed_names.len() + failed_feeds.len()) as u32,
                confirmed_feed_names,
                Vec::new(),
                failed_feeds,
                None,
            );
        }
        if feed.is_local {
            let path = local_feed_path(&feed.address, &workspace);
            match scan_local_feed(&path, cancel) {
                LocalScan::Cancelled => {
                    return update_event(
                        &workspace_string,
                        request_id,
                        &project_string,
                        include_prerelease,
                        NugetUpdateCheckState::Cancelled,
                        (confirmed_feed_names.len() + failed_feeds.len()) as u32,
                        confirmed_feed_names,
                        Vec::new(),
                        failed_feeds,
                        None,
                    );
                }
                LocalScan::Error(message) => {
                    failed_feeds.push(feed_failure(
                        &feed.key,
                        &feed.sanitized_url,
                        &message,
                    ));
                }
                LocalScan::Ok(packages) => {
                    let mut versions = HashMap::new();
                    for package in packages {
                        versions.insert(
                            package.id.to_ascii_lowercase(),
                            package.versions,
                        );
                    }
                    confirmed_feed_names.push(feed.key.clone());
                    healthy_results.push(HttpFeedResult {
                        key: feed.key.clone(),
                        versions,
                    });
                }
            }
        } else {
            match check_http_feed(&agent, feed, &package_ids, cancel) {
                FeedCheckOutcome::Cancelled => {
                    return update_event(
                        &workspace_string,
                        request_id,
                        &project_string,
                        include_prerelease,
                        NugetUpdateCheckState::Cancelled,
                        (confirmed_feed_names.len() + failed_feeds.len()) as u32,
                        confirmed_feed_names,
                        Vec::new(),
                        failed_feeds,
                        None,
                    );
                }
                FeedCheckOutcome::Failed(failure) => failed_feeds.push(failure),
                FeedCheckOutcome::Healthy(result) => {
                    confirmed_feed_names.push(result.key.clone());
                    healthy_results.push(result);
                }
            }
        }
    }
    if cancelled(cancel) {
        return update_event(
            &workspace_string,
            request_id,
            &project_string,
            include_prerelease,
            NugetUpdateCheckState::Cancelled,
            (confirmed_feed_names.len() + failed_feeds.len()) as u32,
            confirmed_feed_names,
            Vec::new(),
            failed_feeds,
            None,
        );
    }

    let total_refs: usize = project_reports
        .iter()
        .map(|report| report.direct_references.len())
        .sum();
    let mut items = Vec::with_capacity(total_refs);
    for report in &project_reports {
        let item_project_path = report.project_path.clone();
        for reference in &report.direct_references {
            let id_lower = reference.package_id.to_ascii_lowercase();
            let installed = reference
                .resolved_version
                .clone()
                .or_else(|| reference.declared_version.clone());
            let unresolved = reference.resolved_version.is_none()
                && (reference.declared_version.is_none()
                    || reference.provenance == references::NugetVersionProvenance::Unresolved);
            let installed_version = if reference.resolved_version.is_none()
                && reference.declared_version.is_none()
            {
                None
            } else {
                installed.clone()
            };
            let mut item = NugetPackageUpdateItem {
                package_id: sanitize_text(&reference.package_id),
                project_path: item_project_path.clone(),
                project_name: report.project_name.clone(),
            installed_version: installed_version
                .clone()
                .map(|value| sanitize_text(&value)),
            latest_version: None,
            status: NugetUpdateStatus::Unknown,
            status_detail: String::new(),
            source_key: None,
            is_prerelease: false,
        };
        if unresolved || installed.is_none() {
            item.status = NugetUpdateStatus::Unknown;
            item.status_detail = if reference.resolved_version.is_none()
                && reference.declared_version.is_none()
            {
                "Version not declared".to_string()
            } else {
                sanitize_text(&reference.provenance_detail)
            };
            items.push(item);
            continue;
        }
        let installed_text = installed.unwrap_or_default();
        if parse_nuget_version(&installed_text).is_none() {
            item.status = NugetUpdateStatus::Unknown;
            item.status_detail = "Installed version could not be compared.".to_string();
            items.push(item);
            continue;
        }
        let mut highest: Option<(String, String)> = None; // (version, source_key)
        let mut found_on_any_feed = false;
        let mut confirming_feed: Option<String> = None;
        for feed in &healthy_results {
            let Some(raw_versions) = feed.versions.get(&id_lower) else {
                continue;
            };
            if raw_versions.is_empty() {
                continue;
            }
            found_on_any_feed = true;
            if confirming_feed.is_none() {
                confirming_feed = Some(feed.key.clone());
            }
            for version in raw_versions {
                if !include_prerelease && is_prerelease(version) {
                    continue;
                }
                if parse_nuget_version(version).is_none() {
                    continue;
                }
                let replace = match &highest {
                    None => true,
                    Some((current, _)) => {
                        compare_nuget_versions(version, current) == Some(Ordering::Greater)
                    }
                };
                if replace {
                    highest = Some((version.clone(), feed.key.clone()));
                }
            }
        }
        let newest = highest.as_ref().map(|(version, _)| version.clone());
        let newest_source = highest.map(|(_, key)| key);
        match compare_nuget_versions(
            newest.as_deref().unwrap_or(&installed_text),
            &installed_text,
        ) {
            Some(Ordering::Greater) => {
                let latest = newest.unwrap_or_default();
                item.status = NugetUpdateStatus::UpdateAvailable;
                item.status_detail = format!("Update {} → {} available", installed_text, latest);
                item.is_prerelease = is_prerelease(&latest);
                item.latest_version = Some(sanitize_text(&latest));
                item.source_key = newest_source.map(|key| sanitize_text(&key));
            }
            _ => {
                if failed_feeds.is_empty() && found_on_any_feed {
                    let latest = newest.unwrap_or_else(|| installed_text.clone());
                    item.status = NugetUpdateStatus::UpToDate;
                    item.status_detail = "Up to date".to_string();
                    item.is_prerelease = is_prerelease(&latest);
                    item.latest_version = Some(sanitize_text(&latest));
                    item.source_key = newest_source
                        .or(confirming_feed)
                        .map(|key| sanitize_text(&key));
                } else {
                    item.status = NugetUpdateStatus::Unknown;
                    item.latest_version = newest.map(|value| sanitize_text(&value));
                    item.source_key = newest_source.map(|key| sanitize_text(&key));
                    item.status_detail = if !failed_feeds.is_empty() {
                        "Package update status could not be confirmed because one or more feeds failed.".to_string()
                    } else {
                        "Package was not found on any confirmed source.".to_string()
                    };
                    if let Some(latest) = item.latest_version.as_deref() {
                        item.is_prerelease = is_prerelease(latest);
                    }
                }
            }
        }
        item.status_detail = sanitize_text(&item.status_detail);
        items.push(item);
        }
    }

    let checked_feed_count = (confirmed_feed_names.len() + failed_feeds.len()) as u32;
    let state = if failed_feeds.is_empty() {
        NugetUpdateCheckState::Completed
    } else {
        NugetUpdateCheckState::Incomplete
    };
    let message = if failed_feeds.is_empty() {
        None
    } else {
        Some(format!(
            "{} package feed(s) could not be checked.",
            failed_feeds.len()
        ))
    };
    update_event(
        &workspace_string,
        request_id,
        &project_string,
        include_prerelease,
        state,
        checked_feed_count,
        confirmed_feed_names,
        items,
        failed_feeds,
        message,
    )
}


// ---------------------------------------------------------------------------
// On-demand package details & README (#100–#106)
// ---------------------------------------------------------------------------

fn sanitize_metadata(
    mut metadata: metadata::NugetPackageMetadata,
) -> metadata::NugetPackageMetadata {
    metadata.authors = metadata.authors.map(|value| sanitize_text(&value));
    metadata.owners = metadata.owners.map(|value| sanitize_text(&value));
    metadata.description = metadata.description.map(|value| sanitize_text(&value));
    metadata.license_expression = metadata
        .license_expression
        .map(|value| sanitize_text(&value));
    metadata.license_url = metadata
        .license_url
        .map(|url| sources::sanitize_source_url(&url));
    metadata.project_url = metadata
        .project_url
        .map(|url| sources::sanitize_source_url(&url));
    metadata.repository_url = metadata
        .repository_url
        .map(|url| sources::sanitize_source_url(&url));
    metadata.tags = metadata
        .tags
        .into_iter()
        .map(|tag| sanitize_text(&tag))
        .collect();
    metadata
}

fn details_event(
    workspace_path: &str,
    request_id: u64,
    source_key: &str,
    package_id: &str,
    version: &str,
    metadata: Option<metadata::NugetPackageMetadata>,
    error: Option<String>,
) -> NugetPackageDetailsEvent {
    NugetPackageDetailsEvent {
        workspace_path: workspace_path.to_string(),
        request_id,
        source_key: sanitize_text(source_key),
        package_id: sanitize_text(package_id),
        version: sanitize_text(version),
        metadata: metadata.map(sanitize_metadata),
        error: sanitize_message(error),
    }
}

fn details_http_error(
    source_key: &str,
    failure: HttpOutcome,
    too_large_detail: &str,
) -> Option<String> {
    let message = match failure {
        HttpOutcome::Cancelled => return None,
        HttpOutcome::Auth(status) => format!(
            "Authentication failed (HTTP {status}) for source '{source_key}'. Check the configured credentials."
        ),
        HttpOutcome::Status(status) => {
            format!("Package source '{source_key}' returned HTTP {status}.")
        }
        HttpOutcome::Transport(message) => {
            format!("Package source '{source_key}' could not be reached: {message}")
        }
        HttpOutcome::TooLarge => format!("Package source '{source_key}' {too_large_detail}"),
        HttpOutcome::Ok(_) => format!("Package source '{source_key}' returned an invalid response."),
    };
    Some(sanitize_text(&message))
}

/// Fetches rich metadata and README for one package version, checking the
/// local NuGet global packages folder first and only contacting the selected
/// configured source when needed.
pub fn perform_fetch_package_details(
    workspace_path: &Path,
    source_key: &str,
    package_id: &str,
    version: &str,
    request_id: u64,
    cancel: &AtomicBool,
) -> NugetPackageDetailsEvent {
    let workspace = canonicalize_best(workspace_path);
    let workspace_string = path_to_string(&workspace);
    let requested_key = sanitize_text(source_key.trim());
    let package_id = package_id.trim().to_string();
    let version = version.trim().to_string();

    if cancelled(cancel) {
        return details_event(
            &workspace_string,
            request_id,
            &requested_key,
            &package_id,
            &version,
            None,
            None,
        );
    }
    if package_id.is_empty() || version.is_empty() {
        return details_event(
            &workspace_string,
            request_id,
            &requested_key,
            &package_id,
            &version,
            None,
            Some("Package ID and version are required.".to_string()),
        );
    }
    let endpoint = match resolve_enabled_source(&workspace, source_key) {
        Ok(endpoint) => endpoint,
        Err(reason) => {
            return details_event(
                &workspace_string,
                request_id,
                &requested_key,
                &package_id,
                &version,
                None,
                Some(reason),
            );
        }
    };
    let canonical_key = sanitize_text(&endpoint.key);

    let local_lookup = metadata::global_packages_dir()
        .and_then(|dir| metadata::read_local_package_for_details(&dir, &package_id, &version));

    if endpoint.is_local {
        return match local_lookup {
            Some((local_metadata, _)) => details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                Some(local_metadata),
                None,
            ),
            None => details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                Some(format!(
                    "Package '{package_id}' {version} metadata was not found in the local NuGet cache."
                )),
            ),
        };
    }
    if let Some((local_metadata, true)) = &local_lookup {
        return details_event(
            &workspace_string,
            request_id,
            &canonical_key,
            &package_id,
            &version,
            Some(local_metadata.clone()),
            None,
        );
    }

    let feed = FeedSpec {
        key: canonical_key.clone(),
        address: endpoint.address.clone(),
        credentials: endpoint.credentials.clone(),
        is_local: false,
        sanitized_url: sources::sanitize_source_url(&endpoint.address),
    };
    let agent = http_agent();
    let endpoints = match fetch_feed_endpoints(&agent, &feed, cancel) {
        Ok(endpoints) => endpoints,
        Err(Some(HttpOutcome::Cancelled)) => {
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                None,
            );
        }
        Err(Some(failure)) => {
            if cancelled(cancel) {
                return details_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    &package_id,
                    &version,
                    None,
                    None,
                );
            }
            if let Some((local_metadata, _)) = &local_lookup {
                return details_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    &package_id,
                    &version,
                    Some(local_metadata.clone()),
                    None,
                );
            }
            let message = details_http_error(
                &canonical_key,
                failure,
                "response exceeded the 4 MiB limit.",
            );
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                message,
            );
        }
        Err(None) => {
            if let Some((local_metadata, _)) = &local_lookup {
                return details_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    &package_id,
                    &version,
                    Some(local_metadata.clone()),
                    None,
                );
            }
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                Some("Source index could not be parsed.".to_string()),
            );
        }
    };
    if cancelled(cancel) {
        return details_event(
            &workspace_string,
            request_id,
            &canonical_key,
            &package_id,
            &version,
            None,
            None,
        );
    }
    let Some(base) = endpoints.package_base_address.as_deref() else {
        if let Some((local_metadata, _)) = &local_lookup {
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                Some(local_metadata.clone()),
                None,
            );
        }
        return details_event(
            &workspace_string,
            request_id,
            &canonical_key,
            &package_id,
            &version,
            None,
            Some(format!(
                "Package source '{canonical_key}' does not advertise a PackageBaseAddress."
            )),
        );
    };
    let base = if base.ends_with('/') {
        base.to_string()
    } else {
        format!("{base}/")
    };
    let id_lower = package_id.to_ascii_lowercase();
    let version_lower = version.to_ascii_lowercase();
    let encoded_id = percent_encode(&id_lower);
    let encoded_version = percent_encode(&version_lower);
    let nuspec_url = format!("{base}{encoded_id}/{encoded_version}/{encoded_id}.nuspec");

    let outcome = http_get_bounded(
        &agent,
        &nuspec_url,
        feed.credentials.as_ref(),
        cancel,
        "*/*",
        MAX_XML_BYTES as usize,
    );
    let bytes = match outcome {
        HttpOutcome::Ok(bytes) => bytes,
        HttpOutcome::Cancelled => {
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                None,
            );
        }
        failure => {
            if cancelled(cancel) {
                return details_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    &package_id,
                    &version,
                    None,
                    None,
                );
            }
            if let Some((local_metadata, _)) = &local_lookup {
                return details_event(
                    &workspace_string,
                    request_id,
                    &canonical_key,
                    &package_id,
                    &version,
                    Some(local_metadata.clone()),
                    None,
                );
            }
            let message = details_http_error(
                &canonical_key,
                failure,
                "package metadata exceeded the 2 MiB limit.",
            );
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                message,
            );
        }
    };
    if cancelled(cancel) {
        return details_event(
            &workspace_string,
            request_id,
            &canonical_key,
            &package_id,
            &version,
            None,
            None,
        );
    }
    let Some(parsed) = metadata::parse_nuspec_bytes(&bytes) else {
        if let Some((local_metadata, _)) = &local_lookup {
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                Some(local_metadata.clone()),
                None,
            );
        }
        return details_event(
            &workspace_string,
            request_id,
            &canonical_key,
            &package_id,
            &version,
            None,
            Some("Package metadata could not be parsed.".to_string()),
        );
    };
    let mut package_metadata = parsed.metadata;
    if let Some((local_metadata, _)) = &local_lookup {
        package_metadata.icon_path = local_metadata.icon_path.clone();
    }

    let readme_url = format!("{base}{encoded_id}/{encoded_version}/readme");
    let readme_outcome = http_get_bounded(
        &agent,
        &readme_url,
        feed.credentials.as_ref(),
        cancel,
        "*/*",
        metadata::MAX_README_BYTES as usize,
    );
    match readme_outcome {
        HttpOutcome::Ok(bytes) => {
            if !bytes.is_empty() {
                let slice = bytes
                    .strip_prefix(&[0xEF, 0xBB, 0xBF][..])
                    .unwrap_or(&bytes);
                package_metadata.readme_content =
                    Some(String::from_utf8_lossy(slice).into_owned());
            }
        }
        HttpOutcome::Cancelled => {
            return details_event(
                &workspace_string,
                request_id,
                &canonical_key,
                &package_id,
                &version,
                None,
                None,
            );
        }
        _ => {}
    }
    if cancelled(cancel) {
        return details_event(
            &workspace_string,
            request_id,
            &canonical_key,
            &package_id,
            &version,
            None,
            None,
        );
    }
    details_event(
        &workspace_string,
        request_id,
        &canonical_key,
        &package_id,
        &version,
        Some(package_metadata),
        None,
    )
}
