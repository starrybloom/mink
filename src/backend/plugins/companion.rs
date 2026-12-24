//! Companion language routing (#90): choose the local-only or companion
//! provider for a document without ever starting an unrelated server.
//!
//! [`resolve_companion_provider`] is pure and deterministic: it never spawns a
//! process or reads the filesystem. Binary availability is probed separately
//! by [`binary_available_on_path`], which only inspects `PATH`.

use std::path::PathBuf;

use crate::plugin::normalize_language_id;

pub const CAPABILITY_LOCAL_SYNTAX_HIGHLIGHTING: &str = "Local syntax highlighting";
pub const CAPABILITY_COMPLETION_AND_DIAGNOSTICS: &str = "Completion and diagnostics";
pub const CAPABILITY_GO_TO_DEFINITION_AND_REFERENCES: &str =
    "Go to Definition and Find All References";

/// One capability exposed alongside a companion provider status.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CompanionCapability {
    pub name: String,
    pub available: bool,
}

/// Lifecycle state of the provider chosen for a language.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionProviderState {
    Active,
    Unavailable,
    Disabled,
    Untrusted,
    LocalOnly,
}

/// Resolved companion provider status for one document language.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CompanionProviderStatus {
    pub language: String,
    pub provider_id: Option<String>,
    pub provider_name: String,
    pub state: CompanionProviderState,
    pub reason: String,
    pub active_capabilities: Vec<String>,
    pub unavailable_capabilities: Vec<String>,
}

impl CompanionProviderStatus {
    /// Capabilities with their availability, suitable for display in settings
    /// and provider detail views.
    pub fn capabilities(&self) -> Vec<CompanionCapability> {
        let mut capabilities = Vec::with_capacity(
            self.active_capabilities.len() + self.unavailable_capabilities.len(),
        );
        capabilities.extend(
            self.active_capabilities
                .iter()
                .map(|name| CompanionCapability {
                    name: name.clone(),
                    available: true,
                }),
        );
        capabilities.extend(
            self.unavailable_capabilities
                .iter()
                .map(|name| CompanionCapability {
                    name: name.clone(),
                    available: false,
                }),
        );
        capabilities
    }
}

struct ProviderSpec {
    id: &'static str,
    name: &'static str,
    /// External server executable; `None` for built-in in-process providers.
    command: Option<&'static str>,
    /// Additional accepted executables (for example `sqls` alongside
    /// `postgres-language-server` for SQL).
    alternates: &'static [&'static str],
}

/// Languages that are intentionally local-only: no companion server is ever
/// spawned for them.
const PASSIVE_LANGUAGES: &[&str] = &[
    "shell",
    "dockerfile",
    "patch",
    "graphql",
    "protobuf",
    "toml",
    "xml",
    "xaml",
    "msbuild",
    "plaintext",
];

/// Languages served by built-in in-process providers (#816): no external
/// binary is required and no external code is executed, so the provider is
/// active whenever enabled (including untrusted workspaces and standalone
/// files).
const IN_PROCESS_LANGUAGES: &[&str] = &["html", "css", "scss", "less"];

/// Languages allowed without workspace trust: built-in in-process HTML/CSS
/// providers (#816) and bundled native Go `tsgo` (#817), which never executes
/// workspace code, npm scripts, or JS plugins. Other external companion
/// binaries (such as SQL) still strictly require workspace trust.
const TRUST_EXEMPT_LANGUAGES: &[&str] = &[
    "html",
    "css",
    "scss",
    "less",
    "typescript",
    "tsx",
    "javascript",
    "jsx",
];

fn provider_spec(normalized: &str) -> Option<ProviderSpec> {
    let (id, name, command, alternates): (&'static str, &'static str, Option<&'static str>, &'static [&'static str]) =
        match normalized {
            "typescript" => ("typescript", "TypeScript", Some("tsgo"), &[]),
            "tsx" => ("tsx", "TypeScript", Some("tsgo"), &[]),
            "javascript" => ("javascript", "JavaScript", Some("tsgo"), &[]),
            "jsx" => ("jsx", "JavaScript", Some("tsgo"), &[]),
            "yaml" => ("yaml", "YAML", Some("yaml-language-server"), &[]),
            "json" => ("json", "JSON", Some("vscode-json-language-server"), &[]),
            "jsonc" => ("jsonc", "JSON", Some("vscode-json-language-server"), &[]),
            // Built-in in-process providers (#816).
            "html" => ("html", "HTML", None, &[]),
            "css" => ("css", "CSS", None, &[]),
            "scss" => ("scss", "CSS", None, &[]),
            "less" => ("less", "CSS", None, &[]),
            "razor" => ("razor", "Razor", Some("rzls"), &[]),
            "markdown" => ("markdown", "Markdown", Some("marksman"), &[]),
            "mdx" => ("mdx", "Markdown", Some("marksman"), &[]),
            "sql" => (
                "sql",
                "SQL",
                Some("postgres-language-server"),
                &["sqls"],
            ),
            _ => return None,
        };
    Some(ProviderSpec {
        id,
        name,
        command,
        alternates,
    })
}

/// All external executables that can satisfy a companion language's server.
fn candidate_commands(spec: &ProviderSpec) -> Vec<&'static str> {
    spec.command
        .into_iter()
        .chain(spec.alternates.iter().copied())
        .collect()
}

/// True when `language` is served by a built-in in-process provider instead of
/// an external companion binary.
pub fn is_in_process_provider(language: &str) -> bool {
    let normalized = normalize_language_id(language);
    IN_PROCESS_LANGUAGES.contains(&normalized.as_str())
}

/// The executable a companion language's server is launched from, if the
/// language has one. Passive, in-process and unknown languages return `None`.
pub fn command_for_language(language: &str) -> Option<&'static str> {
    let normalized = normalize_language_id(language);
    provider_spec(&normalized).and_then(|spec| spec.command)
}

/// True when `language` is explicitly served by local editor features only.
pub fn is_passive_language(language: &str) -> bool {
    let normalized = normalize_language_id(language);
    PASSIVE_LANGUAGES.contains(&normalized.as_str())
}

fn local_capabilities() -> Vec<String> {
    vec![CAPABILITY_LOCAL_SYNTAX_HIGHLIGHTING.to_owned()]
}

fn semantic_capabilities() -> Vec<String> {
    vec![
        CAPABILITY_COMPLETION_AND_DIAGNOSTICS.to_owned(),
        CAPABILITY_GO_TO_DEFINITION_AND_REFERENCES.to_owned(),
    ]
}

fn local_only_status(language: String, reason: String) -> CompanionProviderStatus {
    CompanionProviderStatus {
        language,
        provider_id: None,
        provider_name: "Local editor".to_owned(),
        state: CompanionProviderState::LocalOnly,
        reason,
        active_capabilities: local_capabilities(),
        unavailable_capabilities: Vec::new(),
    }
}

/// Resolves the companion provider for `language` from its enabled preference,
/// workspace trust and whether its server binary is installed.
///
/// Companion languages always route to their own provider and never to C# /
/// Roslyn or another language's provider. Operational and schema languages
/// stay local-only regardless of `binary_available`.
pub fn resolve_companion_provider(
    language: &str,
    enabled: bool,
    trusted: bool,
    binary_available: bool,
) -> CompanionProviderStatus {
    let normalized = normalize_language_id(language);

    let Some(spec) = provider_spec(&normalized) else {
        let reason = if normalized == "csharp" {
            "C# is handled by the Roslyn language server, not a companion provider".to_owned()
        } else if normalized.is_empty() || normalized == "plaintext" {
            "No companion language server is available; local syntax highlighting only".to_owned()
        } else if PASSIVE_LANGUAGES.contains(&normalized.as_str()) {
            format!("{normalized} is handled locally without a language server")
        } else {
            "No companion provider is registered for this language".to_owned()
        };
        return local_only_status(normalized, reason);
    };

    let in_process = is_in_process_provider(&normalized);
    let trust_exempt = TRUST_EXEMPT_LANGUAGES.contains(&normalized.as_str());
    let (state, reason) = if !enabled {
        (
            CompanionProviderState::Disabled,
            format!("{} provider is disabled", spec.name),
        )
    } else if !trust_exempt && !trusted {
        (
            CompanionProviderState::Untrusted,
            "workspace is not trusted".to_owned(),
        )
    } else if !in_process && !binary_available {
        let commands = candidate_commands(&spec);
        let message = match commands.as_slice() {
            [] => format!("{} provider is unavailable", spec.name),
            [command] => format!("`{command}` is not installed or not on PATH"),
            commands => format!(
                "{} are not installed or not on PATH",
                commands
                    .iter()
                    .map(|command| format!("`{command}`"))
                    .collect::<Vec<_>>()
                    .join(" or ")
            ),
        };
        (CompanionProviderState::Unavailable, message)
    } else {
        (
            CompanionProviderState::Active,
            format!("{} provider is active", spec.name),
        )
    };

    let active = state == CompanionProviderState::Active;
    let active_capabilities = if active {
        let mut capabilities = local_capabilities();
        capabilities.extend(semantic_capabilities());
        capabilities
    } else {
        local_capabilities()
    };
    let unavailable_capabilities = if active {
        Vec::new()
    } else {
        semantic_capabilities()
    };

    CompanionProviderStatus {
        language: normalized,
        provider_id: Some(spec.id.to_owned()),
        provider_name: spec.name.to_owned(),
        state,
        reason,
        active_capabilities,
        unavailable_capabilities,
    }
}

fn executable_name(name: &str, exe_suffix: &str) -> String {
    if exe_suffix.is_empty() || name.ends_with(exe_suffix) {
        name.to_owned()
    } else {
        format!("{name}{exe_suffix}")
    }
}

/// Pure `PATH` probe used by [`binary_available_on_path`] and tests. Only
/// inspects file existence; nothing is executed. In-process providers are
/// always available; SQL accepts either of its two binaries.
pub fn binary_available_in_dirs(language: &str, path_dirs: &[PathBuf], exe_suffix: &str) -> bool {
    let normalized = normalize_language_id(language);
    if is_in_process_provider(&normalized) {
        return true;
    }
    let Some(spec) = provider_spec(&normalized) else {
        return false;
    };
    let commands = candidate_commands(&spec);
    commands.iter().any(|command| {
        let file = executable_name(command, exe_suffix);
        path_dirs.iter().any(|dir| dir.join(&file).is_file())
    })
}

fn path_dirs() -> Vec<PathBuf> {
    std::env::var_os("PATH")
        .map(|path| {
            std::env::split_paths(&path)
                .filter(|dir| dir.is_absolute())
                .collect()
        })
        .unwrap_or_default()
}

fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
}

/// Checks whether a companion server binary is on the process `PATH` without
/// spawning it. Passive, C# and unknown languages always return `false`;
/// in-process providers are always available.
pub fn binary_available_on_path(language: &str) -> bool {
    let normalized = normalize_language_id(language);
    if is_in_process_provider(&normalized) {
        return true;
    }
    if provider_spec(&normalized).and_then(|spec| spec.command).is_none() {
        return false;
    }
    binary_available_in_dirs(&normalized, &path_dirs(), std::env::consts::EXE_SUFFIX)
}

/// Bundled-first availability probe matching the shared engine tool
/// resolution order without spawning anything: `<tools_dir>/<tool>/<bin>`,
/// `<tools_dir>/<bin>`, `~/.mink/tools/<tool>/<bin>`, then `PATH`.
pub fn binary_available_in_tools(language: &str, tools_dir: Option<&std::path::Path>) -> bool {
    let normalized = normalize_language_id(language);
    if is_in_process_provider(&normalized) {
        return true;
    }
    let Some(spec) = provider_spec(&normalized) else {
        return false;
    };
    let commands = candidate_commands(&spec);
    if commands.is_empty() {
        return false;
    }
    let suffix = std::env::consts::EXE_SUFFIX;
    let path_dirs = path_dirs();
    let home = home_dir();
    for command in commands {
        let file = executable_name(command, suffix);
        if let Some(dir) = tools_dir {
            if dir.join(command).join(&file).is_file() || dir.join(&file).is_file() {
                return true;
            }
        }
        if let Some(home) = &home
            && home
                .join(".mink")
                .join("tools")
                .join(command)
                .join(&file)
                .is_file()
        {
            return true;
        }
        if path_dirs.iter().any(|dir| dir.join(&file).is_file()) {
            return true;
        }
    }
    false
}
