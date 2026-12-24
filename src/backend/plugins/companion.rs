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
    command: &'static str,
}

/// Languages that are intentionally local-only: no companion server is ever
/// spawned for them.
const PASSIVE_LANGUAGES: &[&str] = &[
    "shell",
    "dockerfile",
    "patch",
    "sql",
    "graphql",
    "protobuf",
    "toml",
    "xml",
    "xaml",
    "msbuild",
    "plaintext",
];

fn provider_spec(normalized: &str) -> Option<ProviderSpec> {
    let (id, name, command) = match normalized {
        "typescript" => ("typescript", "TypeScript", "typescript-language-server"),
        "tsx" => ("tsx", "TypeScript", "typescript-language-server"),
        "javascript" => ("javascript", "JavaScript", "typescript-language-server"),
        "jsx" => ("jsx", "JavaScript", "typescript-language-server"),
        "yaml" => ("yaml", "YAML", "yaml-language-server"),
        "json" => ("json", "JSON", "vscode-json-language-server"),
        "jsonc" => ("jsonc", "JSON", "vscode-json-language-server"),
        "html" => ("html", "HTML", "vscode-html-language-server"),
        "css" => ("css", "CSS", "vscode-css-language-server"),
        "scss" => ("scss", "CSS", "vscode-css-language-server"),
        "less" => ("less", "CSS", "vscode-css-language-server"),
        "razor" => ("razor", "Razor", "rzls"),
        "markdown" => ("markdown", "Markdown", "marksman"),
        "mdx" => ("mdx", "Markdown", "marksman"),
        _ => return None,
    };
    Some(ProviderSpec { id, name, command })
}

/// The executable a companion language's server is launched from, if the
/// language has one. Passive and unknown languages return `None`.
pub fn command_for_language(language: &str) -> Option<&'static str> {
    let normalized = normalize_language_id(language);
    provider_spec(&normalized).map(|spec| spec.command)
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

    let (state, reason) = if !enabled {
        (
            CompanionProviderState::Disabled,
            format!("{} provider is disabled", spec.name),
        )
    } else if !trusted {
        (
            CompanionProviderState::Untrusted,
            "workspace is not trusted".to_owned(),
        )
    } else if !binary_available {
        (
            CompanionProviderState::Unavailable,
            format!("`{}` is not installed or not on PATH", spec.command),
        )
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
/// inspects file existence; nothing is executed.
pub fn binary_available_in_dirs(language: &str, path_dirs: &[PathBuf], exe_suffix: &str) -> bool {
    let Some(command) = command_for_language(language) else {
        return false;
    };
    let file = executable_name(command, exe_suffix);
    path_dirs.iter().any(|dir| dir.join(&file).is_file())
}

/// Checks whether a companion server binary is on the process `PATH` without
/// spawning it. Passive, C# and unknown languages always return `false`.
pub fn binary_available_on_path(language: &str) -> bool {
    if command_for_language(language).is_none() {
        return false;
    }
    let path_dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|path| {
            std::env::split_paths(&path)
                .filter(|dir| dir.is_absolute())
                .collect()
        })
        .unwrap_or_default();
    binary_available_in_dirs(language, &path_dirs, std::env::consts::EXE_SUFFIX)
}
