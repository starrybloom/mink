//! Launch profile parsing, validation, argument tokenization, and secret masking (#98).

use std::env;
use std::fmt;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Component, Path, PathBuf};

use serde_json::Value;

const MAX_SETTINGS_BYTES: u64 = 1024 * 1024;
const MASKED_ENV_VALUE: &str =
    "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}";
const SENSITIVE_ENV_FRAGMENTS: &[&str] = &[
    "KEY",
    "SECRET",
    "TOKEN",
    "PASSWORD",
    "PWD",
    "PASS",
    "CREDENTIAL",
    "AUTH",
    "CONNECTIONSTRING",
    "CONNECTION_STRING",
    "CONNSTR",
    "CONN_STR",
    "PRIVATE",
    "CERT",
    "SIGNATURE",
    "APIKEY",
    "BEARER",
    "COOKIE",
    "SAS",
    "WEBHOOK",
];

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LaunchEnvSummary {
    pub key: String,
    pub display_value: String,
    pub is_masked: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LaunchProfileValidationError {
    pub profile_name: Option<String>,
    pub field_path: String,
    pub invalid_value: String,
    pub expected: String,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LaunchProfileSummary {
    pub name: String,
    pub command_name: String,
    pub is_default: bool,
    pub detail: String,
    pub working_directory: String,
    pub working_directory_display: String,
    pub raw_command_line_args: String,
    pub args: Vec<String>,
    pub args_display: String,
    pub application_url: Option<String>,
    pub launch_browser: bool,
    pub launch_url: Option<String>,
    pub executable_path: Option<String>,
    pub environment: Vec<LaunchEnvSummary>,
    pub masked_env_count: u32,
    pub validation_error: Option<LaunchProfileValidationError>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetLaunchProfilesReport {
    pub project_path: String,
    pub settings_file_path: String,
    pub settings_file_exists: bool,
    pub profiles: Vec<LaunchProfileSummary>,
    pub errors: Vec<LaunchProfileValidationError>,
    pub default_profile_name: Option<String>,
}

#[derive(Clone, PartialEq, Eq)]
pub struct ResolvedLaunchProfile {
    pub name: String,
    pub command_name: String,
    pub args: Vec<String>,
    pub working_directory: PathBuf,
    pub application_url: Option<String>,
    pub launch_browser: bool,
    pub launch_url: Option<String>,
    pub executable_path: Option<PathBuf>,
    pub environment: Vec<(String, String)>,
    pub summary: LaunchProfileSummary,
}

impl fmt::Debug for ResolvedLaunchProfile {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mut masked_environment = Vec::with_capacity(self.environment.len());
        for (key, value) in &self.environment {
            let display = if is_sensitive_env_key(key) {
                MASKED_ENV_VALUE.to_string()
            } else {
                value.clone()
            };
            masked_environment.push((key.clone(), display));
        }
        f.debug_struct("ResolvedLaunchProfile")
            .field("name", &self.name)
            .field("command_name", &self.command_name)
            .field("args", &self.args)
            .field("working_directory", &self.working_directory)
            .field("application_url", &self.application_url)
            .field("launch_browser", &self.launch_browser)
            .field("launch_url", &self.launch_url)
            .field("executable_path", &self.executable_path)
            .field("environment", &masked_environment)
            .field("summary", &self.summary)
            .finish()
    }
}

pub fn is_sensitive_env_key(key: &str) -> bool {
    let upper = key.to_ascii_uppercase();
    SENSITIVE_ENV_FRAGMENTS
        .iter()
        .any(|fragment| upper.contains(fragment))
}

pub fn mask_env_value(key: &str, value: &str) -> LaunchEnvSummary {
    if is_sensitive_env_key(key) {
        LaunchEnvSummary {
            key: key.to_string(),
            display_value: MASKED_ENV_VALUE.to_string(),
            is_masked: true,
        }
    } else {
        LaunchEnvSummary {
            key: key.to_string(),
            display_value: value.to_string(),
            is_masked: false,
        }
    }
}

pub fn parse_command_line_args(raw: &str) -> Result<Vec<String>, String> {
    let mut chars = raw.chars().peekable();
    let mut args = Vec::new();

    loop {
        while chars.peek().is_some_and(|c| c.is_whitespace()) {
            chars.next();
        }
        if chars.peek().is_none() {
            break;
        }

        let mut token = String::new();
        loop {
            match chars.peek().copied() {
                None => break,
                Some(c) if c.is_whitespace() => break,
                Some('"') => {
                    chars.next();
                    let mut closed = false;
                    while let Some(next) = chars.next() {
                        match next {
                            '"' => {
                                closed = true;
                                break;
                            }
                            '\\' => match chars.peek().copied() {
                                Some('"') => {
                                    chars.next();
                                    token.push('"');
                                }
                                Some('\\') => {
                                    chars.next();
                                    token.push('\\');
                                }
                                _ => token.push('\\'),
                            },
                            other => token.push(other),
                        }
                    }
                    if !closed {
                        return Err("Unterminated quoted argument.".to_string());
                    }
                }
                Some('\'') => {
                    chars.next();
                    let mut closed = false;
                    while let Some(next) = chars.next() {
                        if next == '\'' {
                            closed = true;
                            break;
                        }
                        token.push(next);
                    }
                    if !closed {
                        return Err("Unterminated quoted argument.".to_string());
                    }
                }
                Some('\\') => {
                    chars.next();
                    match chars.peek().copied() {
                        Some(next) if next.is_whitespace() => {
                            chars.next();
                            token.push(next);
                        }
                        _ => token.push('\\'),
                    }
                }
                Some(other) => {
                    chars.next();
                    token.push(other);
                }
            }
        }
        args.push(token);
    }

    Ok(args)
}

pub fn format_arg_tokens(args: &[String]) -> String {
    args.iter()
        .map(|arg| {
            if arg.is_empty() {
                return "\"\"".to_string();
            }
            let needs_quotes = arg
                .chars()
                .any(|c| c.is_whitespace() || c == '"');
            if !needs_quotes {
                return arg.clone();
            }
            let mut out = String::with_capacity(arg.len() + 2);
            out.push('"');
            for c in arg.chars() {
                match c {
                    '\\' => out.push_str("\\\\"),
                    '"' => out.push_str("\\\""),
                    other => out.push(other),
                }
            }
            out.push('"');
            out
        })
        .collect::<Vec<_>>()
        .join("  ")
}

pub fn inspect_launch_profiles(
    project_path: &Path,
    workspace_root: Option<&Path>,
) -> DotnetLaunchProfilesReport {
    analyze_launch_profiles(project_path, workspace_root).report
}

pub fn resolve_launch_profile(
    project_path: &Path,
    workspace_root: Option<&Path>,
    profile_name: Option<&str>,
) -> Result<ResolvedLaunchProfile, LaunchProfileValidationError> {
    let analysis = analyze_launch_profiles(project_path, workspace_root);
    if let Some(root_error) = analysis.root_error {
        return Err(root_error);
    }

    match profile_name {
        Some(name) => {
            let Some(entry) = analysis
                .entries
                .iter()
                .find(|entry| entry.summary.name == name)
            else {
                return Err(missing_profile_error(name));
            };
            if let Some(error) = &entry.error {
                return Err(error.clone());
            }
            entry
                .resolved
                .clone()
                .ok_or_else(|| missing_profile_error(name))
        }
        None => {
            if let Some(default_name) = &analysis.report.default_profile_name {
                if let Some(entry) = analysis
                    .entries
                    .iter()
                    .find(|entry| entry.summary.name == *default_name)
                {
                    if let Some(resolved) = &entry.resolved {
                        return Ok(resolved.clone());
                    }
                }
            }
            if analysis.entries.is_empty() {
                let context = ProjectContext::new(project_path, workspace_root);
                return Ok(synthesize_default_profile(&context));
            }
            if let Some(error) = analysis.entries.iter().find_map(|entry| entry.error.as_ref()) {
                return Err(error.clone());
            }
            let context = ProjectContext::new(project_path, workspace_root);
            Ok(synthesize_default_profile(&context))
        }
    }
}

struct ProfileEntry {
    summary: LaunchProfileSummary,
    resolved: Option<ResolvedLaunchProfile>,
    error: Option<LaunchProfileValidationError>,
}

struct LaunchProfilesAnalysis {
    report: DotnetLaunchProfilesReport,
    entries: Vec<ProfileEntry>,
    root_error: Option<LaunchProfileValidationError>,
}

struct ProjectContext {
    canonical_project: PathBuf,
    project_dir: PathBuf,
    project_stem: String,
    canonical_workspace: Option<PathBuf>,
}

impl ProjectContext {
    fn new(project_path: &Path, workspace_root: Option<&Path>) -> Self {
        let canonical_project = canonicalize_best(project_path);
        let project_is_dir = project_path.is_dir();
        let project_dir = if project_is_dir {
            canonical_project.clone()
        } else {
            canonical_project
                .parent()
                .map(Path::to_path_buf)
                .unwrap_or_else(|| canonical_project.clone())
        };
        let project_stem = if project_is_dir {
            canonical_project
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
        } else {
            canonical_project
                .file_stem()
                .map(|name| name.to_string_lossy().into_owned())
        }
        .filter(|stem| !stem.is_empty())
        .unwrap_or_else(|| "Project".to_string());
        let canonical_workspace = workspace_root.map(canonicalize_best);

        Self {
            canonical_project,
            project_dir,
            project_stem,
            canonical_workspace,
        }
    }

    fn settings_path(&self) -> PathBuf {
        self.project_dir
            .join("Properties")
            .join("launchSettings.json")
    }
}

fn analyze_launch_profiles(
    project_path: &Path,
    workspace_root: Option<&Path>,
) -> LaunchProfilesAnalysis {
    let context = ProjectContext::new(project_path, workspace_root);
    let settings_path = context.settings_path();
    let settings_file_path = path_to_display(&settings_path);
    let project_path_string = path_to_display(&context.canonical_project);

    if !settings_path.exists() {
        let resolved = synthesize_default_profile(&context);
        let summary = resolved.summary.clone();
        let report = DotnetLaunchProfilesReport {
            project_path: project_path_string,
            settings_file_path,
            settings_file_exists: false,
            profiles: vec![summary.clone()],
            errors: Vec::new(),
            default_profile_name: Some(summary.name.clone()),
        };
        return LaunchProfilesAnalysis {
            report,
            entries: vec![ProfileEntry {
                summary,
                resolved: Some(resolved),
                error: None,
            }],
            root_error: None,
        };
    }

    let root_error = |error: LaunchProfileValidationError| {
        let report = DotnetLaunchProfilesReport {
            project_path: project_path_string.clone(),
            settings_file_path: settings_file_path.clone(),
            settings_file_exists: true,
            profiles: Vec::new(),
            errors: vec![error.clone()],
            default_profile_name: None,
        };
        LaunchProfilesAnalysis {
            report,
            entries: Vec::new(),
            root_error: Some(error),
        }
    };

    let bytes = match read_bounded(&settings_path, MAX_SETTINGS_BYTES) {
        Ok(bytes) => bytes,
        Err(()) => {
            return root_error(make_root_error(
                "launchSettings.json",
                settings_path
                    .file_name()
                    .map(|n| n.to_string_lossy().into_owned())
                    .unwrap_or_default(),
                "Expected a readable launchSettings.json under 1 MiB.",
            ));
        }
    };
    let text = match String::from_utf8(bytes) {
        Ok(text) => text,
        Err(_) => {
            return root_error(make_root_error(
                "launchSettings.json",
                "invalid UTF-8".to_string(),
                "Expected UTF-8 encoded JSON.",
            ));
        }
    };
    let root_value: Value = match serde_json::from_str(&text) {
        Ok(value) => value,
        Err(error) => {
            return root_error(make_root_error(
                "launchSettings.json",
                error.to_string(),
                "Expected valid JSON.",
            ));
        }
    };
    let Some(root_object) = root_value.as_object() else {
        return root_error(make_root_error(
            "launchSettings.json",
            compact_json(&root_value),
            "Expected the root of launchSettings.json to be an object.",
        ));
    };

    let profiles_value = root_object.get("profiles");
    let ordered_profiles: Vec<(String, Value)> = match profiles_value {
        None => Vec::new(),
        Some(Value::Object(_)) => ordered_profiles_entries(&text).unwrap_or_else(|_| {
            profiles_value
                .and_then(Value::as_object)
                .map(|map| {
                    map.iter()
                        .map(|(key, value)| (key.clone(), value.clone()))
                        .collect()
                })
                .unwrap_or_default()
        }),
        Some(other) => {
            return root_error(make_root_error(
                "profiles",
                compact_json(other),
                "Expected the profiles field to be an object.",
            ));
        }
    };

    let mut entries: Vec<ProfileEntry> = Vec::new();
    let mut errors = Vec::new();
    for (name, value) in ordered_profiles {
        let entry = analyze_profile(
            &name,
            &value,
            &context.project_dir,
            context.canonical_workspace.as_deref(),
        );
        if let Some(error) = &entry.error {
            errors.push(error.clone());
        }
        entries.push(entry);
    }

    let first_valid = entries.iter().position(|entry| entry.error.is_none());
    let mut default_profile_name = None;
    if let Some(index) = first_valid {
        entries[index].summary.is_default = true;
        if let Some(resolved) = entries[index].resolved.as_mut() {
            resolved.summary.is_default = true;
        }
        default_profile_name = Some(entries[index].summary.name.clone());
    }

    let profiles = entries
        .iter()
        .map(|entry| entry.summary.clone())
        .collect();
    let report = DotnetLaunchProfilesReport {
        project_path: project_path_string,
        settings_file_path,
        settings_file_exists: true,
        profiles,
        errors,
        default_profile_name,
    };

    LaunchProfilesAnalysis {
        report,
        entries,
        root_error: None,
    }
}

fn analyze_profile(
    name: &str,
    value: &Value,
    project_dir: &Path,
    canonical_workspace: Option<&Path>,
) -> ProfileEntry {
    let working_directory = canonicalize_best(project_dir);
    let base_working_directory_display =
        working_directory_display(&working_directory, canonical_workspace);

    let Some(object) = value.as_object() else {
        let error = LaunchProfileValidationError {
            profile_name: Some(name.to_string()),
            field_path: format!("profiles.{name}"),
            invalid_value: compact_json(value),
            expected: format!(
                "Expected a profile object, but found a {}.",
                json_type_name(value)
            ),
            message: profile_error_message(name),
        };
        let summary = LaunchProfileSummary {
            name: name.to_string(),
            command_name: "Project".to_string(),
            is_default: false,
            detail: "Project".to_string(),
            working_directory: path_to_display(&working_directory),
            working_directory_display: base_working_directory_display,
            raw_command_line_args: String::new(),
            args: Vec::new(),
            args_display: String::new(),
            application_url: None,
            launch_browser: false,
            launch_url: None,
            executable_path: None,
            environment: Vec::new(),
            masked_env_count: 0,
            validation_error: Some(error.clone()),
        };
        return ProfileEntry {
            summary,
            resolved: None,
            error: Some(error),
        };
    };

    let mut error: Option<LaunchProfileValidationError> = None;
    let mut command_name = "Project".to_string();
    let mut raw_command_line_args = String::new();
    let mut args = Vec::new();
    let mut resolved_working_directory = working_directory.clone();
    let mut application_url: Option<String> = None;
    let mut launch_browser = false;
    let mut launch_url: Option<String> = None;
    let mut executable_path_raw: Option<String> = None;
    let mut raw_environment: Vec<(String, String)> = Vec::new();

    match object.get("commandName") {
        None | Some(Value::Null) => {}
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                command_name = trimmed.to_string();
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "commandName",
                compact_json(other),
                format!(
                    "Expected a string value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("commandLineArgs") {
        None | Some(Value::Null) => {}
        Some(Value::String(raw)) => {
            raw_command_line_args = raw.clone();
            match parse_command_line_args(raw) {
                Ok(parsed) => args = parsed,
                Err(parse_error) => {
                    set_first_error(
                        &mut error,
                        name,
                        "commandLineArgs",
                        format!("\"commandLineArgs\": {}", compact_json(&Value::String(raw.clone()))),
                        format!("Expected valid command-line arguments: {parse_error}"),
                    );
                }
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "commandLineArgs",
                compact_json(other),
                format!(
                    "Expected a string value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("workingDirectory") {
        None | Some(Value::Null) => {}
        Some(Value::String(raw)) => {
            if !raw.trim().is_empty() {
                resolved_working_directory =
                    canonicalize_best(&project_dir.join(Path::new(raw.as_str())));
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "workingDirectory",
                compact_json(other),
                format!(
                    "Expected a string value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("applicationUrl") {
        None | Some(Value::Null) => {}
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                application_url = Some(trimmed.to_string());
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "applicationUrl",
                compact_json(other),
                format!(
                    "Expected a string value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("launchBrowser") {
        None | Some(Value::Null) => {}
        Some(Value::Bool(value)) => launch_browser = *value,
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "launchBrowser",
                compact_json(other),
                format!(
                    "Expected a boolean value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("launchUrl") {
        None | Some(Value::Null) => {}
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                launch_url = Some(trimmed.to_string());
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "launchUrl",
                compact_json(other),
                format!(
                    "Expected a string value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("executablePath") {
        None | Some(Value::Null) => {}
        Some(Value::String(raw)) => {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                executable_path_raw = Some(trimmed.to_string());
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "executablePath",
                compact_json(other),
                format!(
                    "Expected a string value, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    match object.get("environmentVariables") {
        None | Some(Value::Null) => {}
        Some(Value::Object(env_object)) => {
            for (key, env_value) in env_object {
                match env_value {
                    Value::String(raw) => raw_environment.push((key.clone(), raw.clone())),
                    other => {
                        set_first_error(
                            &mut error,
                            name,
                            "environmentVariables",
                            format!("\"{}\": {}", key, compact_json(other)),
                            format!(
                                "Expected a string value, but found a {}.",
                                json_type_name(other)
                            ),
                        );
                    }
                }
            }
        }
        Some(other) => {
            set_first_error(
                &mut error,
                name,
                "environmentVariables",
                compact_json(other),
                format!(
                    "Expected an object, but found a {}.",
                    json_type_name(other)
                ),
            );
        }
    }

    raw_environment.sort_by(|a, b| a.0.cmp(&b.0));

    let environment: Vec<LaunchEnvSummary> = raw_environment
        .iter()
        .map(|(key, value)| mask_env_value(key, value))
        .collect();
    let masked_env_count = environment.iter().filter(|entry| entry.is_masked).count() as u32;

    let detail = if let Some(url) = application_url.as_deref() {
        format!("{command_name} · {url}")
    } else if let Some(env_value) = environment_detail_value(&raw_environment) {
        format!("{command_name} · Environment={env_value}")
    } else {
        command_name.clone()
    };

    let working_directory_display =
        working_directory_display(&resolved_working_directory, canonical_workspace);
    let args_display = format_arg_tokens(&args);
    let validation_error = error.clone();

    let summary = LaunchProfileSummary {
        name: name.to_string(),
        command_name: command_name.clone(),
        is_default: false,
        detail,
        working_directory: path_to_display(&resolved_working_directory),
        working_directory_display,
        raw_command_line_args,
        args: args.clone(),
        args_display,
        application_url: application_url.clone(),
        launch_browser,
        launch_url: launch_url.clone(),
        executable_path: executable_path_raw.clone(),
        environment,
        masked_env_count,
        validation_error: validation_error.clone(),
    };

    let resolved = if validation_error.is_none() {
        let executable_path = executable_path_raw.as_deref().map(|raw| {
            let path = Path::new(raw);
            let joined = if path.is_absolute() {
                path.to_path_buf()
            } else {
                project_dir.join(path)
            };
            canonicalize_best(&joined)
        });
        Some(ResolvedLaunchProfile {
            name: name.to_string(),
            command_name,
            args,
            working_directory: resolved_working_directory,
            application_url,
            launch_browser,
            launch_url,
            executable_path,
            environment: raw_environment,
            summary: summary.clone(),
        })
    } else {
        None
    };

    ProfileEntry {
        summary,
        resolved,
        error,
    }
}

fn set_first_error(
    slot: &mut Option<LaunchProfileValidationError>,
    name: &str,
    field: &str,
    invalid_value: String,
    expected: String,
) {
    if slot.is_none() {
        *slot = Some(LaunchProfileValidationError {
            profile_name: Some(name.to_string()),
            field_path: format!("profiles.{name}.{field}"),
            invalid_value,
            expected,
            message: profile_error_message(name),
        });
    }
}

fn profile_error_message(name: &str) -> String {
    format!("Profile ‘{name}’ was not started. Fix this field before running.")
}

fn make_root_error(
    field_path: &str,
    invalid_value: String,
    expected: &str,
) -> LaunchProfileValidationError {
    LaunchProfileValidationError {
        profile_name: None,
        field_path: field_path.to_string(),
        invalid_value,
        expected: expected.to_string(),
        message: "Launch profiles could not be loaded. Fix launchSettings.json before running."
            .to_string(),
    }
}

fn missing_profile_error(name: &str) -> LaunchProfileValidationError {
    LaunchProfileValidationError {
        profile_name: Some(name.to_string()),
        field_path: format!("profiles.{name}"),
        invalid_value: format!("\"{name}\": missing"),
        expected: format!("Expected a profile named ‘{name}’ in launchSettings.json."),
        message: profile_error_message(name),
    }
}

fn synthesize_default_profile(context: &ProjectContext) -> ResolvedLaunchProfile {
    let working_directory = canonicalize_best(&context.project_dir);
    let summary = LaunchProfileSummary {
        name: context.project_stem.clone(),
        command_name: "Project".to_string(),
        is_default: true,
        detail: "Project".to_string(),
        working_directory: path_to_display(&working_directory),
        working_directory_display: working_directory_display(
            &working_directory,
            context.canonical_workspace.as_deref(),
        ),
        raw_command_line_args: String::new(),
        args: Vec::new(),
        args_display: String::new(),
        application_url: None,
        launch_browser: false,
        launch_url: None,
        executable_path: None,
        environment: Vec::new(),
        masked_env_count: 0,
        validation_error: None,
    };
    ResolvedLaunchProfile {
        name: context.project_stem.clone(),
        command_name: "Project".to_string(),
        args: Vec::new(),
        working_directory,
        application_url: None,
        launch_browser: false,
        launch_url: None,
        executable_path: None,
        environment: Vec::new(),
        summary,
    }
}

fn environment_detail_value(environment: &[(String, String)]) -> Option<&str> {
    for key in ["ASPNETCORE_ENVIRONMENT", "DOTNET_ENVIRONMENT"] {
        if is_sensitive_env_key(key) {
            continue;
        }
        if let Some((_, value)) = environment
            .iter()
            .find(|(candidate, _)| candidate.eq_ignore_ascii_case(key))
        {
            let trimmed = value.trim();
            if !trimmed.is_empty() {
                return Some(value);
            }
        }
    }
    None
}

fn working_directory_display(
    working_directory: &Path,
    canonical_workspace: Option<&Path>,
) -> String {
    if let Some(workspace) = canonical_workspace {
        if let Ok(relative) = working_directory.strip_prefix(workspace) {
            if relative.as_os_str().is_empty() {
                return ".".to_string();
            }
            return path_to_display(relative);
        }
    }
    path_to_display(working_directory)
}

fn json_type_name(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "boolean",
        Value::Number(_) => "number",
        Value::String(_) => "string",
        Value::Array(_) => "array",
        Value::Object(_) => "object",
    }
}

fn compact_json(value: &Value) -> String {
    let raw = serde_json::to_string(value).unwrap_or_else(|_| "null".to_string());
    if raw.chars().count() <= 120 {
        raw
    } else {
        let mut truncated: String = raw.chars().take(117).collect();
        truncated.push_str("...");
        truncated
    }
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

fn path_to_display(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

// Minimal ordered-object scanner used only after serde_json has validated the
// text, so profile ordering survives serde_json's sorted map representation.
struct JsonCursor<'a> {
    text: &'a str,
    pos: usize,
}

impl<'a> JsonCursor<'a> {
    fn new(text: &'a str) -> Self {
        Self { text, pos: 0 }
    }

    fn skip_ws(&mut self) {
        let bytes = self.text.as_bytes();
        while self.pos < bytes.len()
            && matches!(bytes[self.pos], b' ' | b'\t' | b'\n' | b'\r')
        {
            self.pos += 1;
        }
    }

    fn peek(&self) -> Option<u8> {
        self.text.as_bytes().get(self.pos).copied()
    }

    fn expect(&mut self, byte: u8) -> Result<(), ()> {
        self.skip_ws();
        if self.peek() == Some(byte) {
            self.pos += 1;
            Ok(())
        } else {
            Err(())
        }
    }

    fn parse_string(&mut self) -> Result<String, ()> {
        self.skip_ws();
        if self.peek() != Some(b'"') {
            return Err(());
        }
        let start = self.pos;
        self.pos += 1;
        let bytes = self.text.as_bytes();
        while self.pos < bytes.len() {
            match bytes[self.pos] {
                b'\\' => self.pos += 2,
                b'"' => {
                    self.pos += 1;
                    let raw = &self.text[start..self.pos];
                    return serde_json::from_str::<String>(raw).map_err(|_| ());
                }
                _ => self.pos += 1,
            }
        }
        Err(())
    }

    fn skip_value(&mut self) -> Result<(), ()> {
        self.skip_ws();
        match self.peek() {
            Some(b'"') => {
                self.parse_string()?;
                Ok(())
            }
            Some(b'{') => self.skip_object(),
            Some(b'[') => self.skip_array(),
            Some(_) => self.skip_scalar(),
            None => Err(()),
        }
    }

    fn skip_scalar(&mut self) -> Result<(), ()> {
        let bytes = self.text.as_bytes();
        let start = self.pos;
        while self.pos < bytes.len() {
            match bytes[self.pos] {
                b',' | b'}' | b']' | b' ' | b'\t' | b'\n' | b'\r' => break,
                _ => self.pos += 1,
            }
        }
        if self.pos == start {
            Err(())
        } else {
            Ok(())
        }
    }

    fn skip_object(&mut self) -> Result<(), ()> {
        self.expect(b'{')?;
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(());
        }
        loop {
            self.parse_string()?;
            self.expect(b':')?;
            self.skip_value()?;
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(());
                }
                _ => return Err(()),
            }
        }
    }

    fn skip_array(&mut self) -> Result<(), ()> {
        self.expect(b'[')?;
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(());
        }
        loop {
            self.skip_value()?;
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b']') => {
                    self.pos += 1;
                    return Ok(());
                }
                _ => return Err(()),
            }
        }
    }

    fn parse_object_entries(&mut self) -> Result<Vec<(String, Value)>, ()> {
        self.expect(b'{')?;
        self.skip_ws();
        let mut entries = Vec::new();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(entries);
        }
        loop {
            let key = self.parse_string()?;
            self.expect(b':')?;
            self.skip_ws();
            let start = self.pos;
            self.skip_value()?;
            let end = self.pos;
            let value: Value =
                serde_json::from_str(&self.text[start..end]).map_err(|_| ())?;
            entries.push((key, value));
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(entries);
                }
                _ => return Err(()),
            }
        }
    }
}

fn ordered_profiles_entries(text: &str) -> Result<Vec<(String, Value)>, ()> {
    let mut cursor = JsonCursor::new(text);
    cursor.skip_ws();
    cursor.expect(b'{')?;
    cursor.skip_ws();
    if cursor.peek() == Some(b'}') {
        return Ok(Vec::new());
    }
    loop {
        let key = cursor.parse_string()?;
        cursor.expect(b':')?;
        cursor.skip_ws();
        if key == "profiles" {
            let entries = cursor.parse_object_entries()?;
            return Ok(entries);
        }
        cursor.skip_value()?;
        cursor.skip_ws();
        match cursor.peek() {
            Some(b',') => cursor.pos += 1,
            Some(b'}') => return Ok(Vec::new()),
            _ => return Err(()),
        }
    }
}
