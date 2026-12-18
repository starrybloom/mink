//! Language-provider resolution (#61): choose a provider for a document from
//! the active language, enabled plugins, personal selection and workspace
//! trust, without starting unused providers.
//!
//! This module is pure and deterministic: it never spawns processes, touches
//! the filesystem, or depends on the current time or environment.

use crate::plugin::{PluginDescriptor, normalize_language_id};

/// Stable human-readable reason prefixes for [`Resolution::LocalOnly`].
pub mod reason {
    pub const WORKSPACE_UNTRUSTED: &str = "workspace is not trusted";
    pub const PROVIDER_DISABLED: &str = "provider is disabled";
    pub const PROVIDER_UNAVAILABLE: &str = "provider is unavailable";
    pub const PROVIDER_MISSING: &str = "no provider is registered for this language";
}

/// Languages Mink recognizes as having language-server support. Languages
/// outside this set are treated as unsupported (resolving to `None`) unless a
/// descriptor explicitly claims them.
const KNOWN_LANGUAGES: &[&str] = &["csharp", "typescript", "razor", "markdown"];
const PLAIN_TEXT: &str = "plaintext";

/// Result of choosing a language-service provider for a document.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Resolution {
    /// Start (or reuse) exactly this provider. Other candidates stay idle.
    Started(String),
    /// No server should run, but local editor features (syntax highlighting,
    /// etc.) continue. The string explains why.
    LocalOnly(String),
    /// The document has no language service at all (plain text or an
    /// unsupported language).
    None,
}

impl Resolution {
    /// The provider id when a provider was selected.
    pub fn provider_id(&self) -> Option<&str> {
        match self {
            Self::Started(provider_id) => Some(provider_id.as_str()),
            Self::LocalOnly(_) | Self::None => None,
        }
    }

    /// The explanation when resolution is local-only.
    pub fn local_only_reason(&self) -> Option<&str> {
        match self {
            Self::LocalOnly(reason) => Some(reason.as_str()),
            Self::Started(_) | Self::None => None,
        }
    }

    pub fn is_started(&self) -> bool {
        matches!(self, Self::Started(_))
    }

    pub fn is_local_only(&self) -> bool {
        matches!(self, Self::LocalOnly(_))
    }

    pub fn is_none(&self) -> bool {
        matches!(self, Self::None)
    }

    /// Short status label suitable for UI or diagnostics.
    pub fn status(&self) -> &'static str {
        match self {
            Self::Started(_) => "started",
            Self::LocalOnly(_) => "local-only",
            Self::None => "none",
        }
    }
}

/// Resolves which language-service provider should serve a document.
///
/// A provider is a candidate only when it is enabled, available, supports the
/// active language, and the workspace is trusted. `personal_selection`
/// overrides the default choice only when the selected provider itself is an
/// enabled, available candidate for the language; otherwise default resolution
/// applies. Selection is deterministic: the first eligible descriptor in
/// `plugins` order wins.
pub fn resolve_provider(
    language: &str,
    plugins: &[PluginDescriptor],
    workspace_trusted: bool,
    personal_selection: Option<&str>,
) -> Resolution {
    let normalized = normalize_language_id(language);

    // Plain text and empty documents never start a language service.
    if normalized.is_empty() || normalized == PLAIN_TEXT {
        return Resolution::None;
    }

    let supporting: Vec<&PluginDescriptor> = plugins
        .iter()
        .filter(|plugin| plugin.supports_language(language))
        .collect();

    if supporting.is_empty() {
        if is_known_language(&normalized) {
            return Resolution::LocalOnly(format!(
                "{} ({normalized})",
                reason::PROVIDER_MISSING
            ));
        }
        // Unsupported / mismatched language: no language service applies.
        return Resolution::None;
    }

    // Trust gates every provider, including a personal selection.
    if !workspace_trusted {
        return Resolution::LocalOnly(reason::WORKSPACE_UNTRUSTED.to_owned());
    }

    // A personal selection overrides the default only when it is itself
    // enabled and available for this language.
    if let Some(selected_id) = personal_selection
        && let Some(selected) = supporting.iter().find(|plugin| plugin.id == selected_id)
        && selected.is_enabled()
        && selected.is_available()
    {
        return Resolution::Started(selected.id.clone());
    }

    // Default: first enabled + available provider supporting the language.
    if let Some(candidate) = supporting
        .iter()
        .find(|plugin| plugin.is_enabled() && plugin.is_available())
    {
        return Resolution::Started(candidate.id.clone());
    }

    // Something supports the language, but nothing can start. Explain why,
    // preferring an enabled-but-unavailable provider over a disabled one.
    if let Some(provider) = supporting
        .iter()
        .find(|plugin| plugin.is_enabled() && !plugin.is_available())
    {
        let detail = provider
            .availability
            .unavailable_reason()
            .unwrap_or("unknown reason");
        return Resolution::LocalOnly(format!(
            "{}: '{}' ({detail})",
            reason::PROVIDER_UNAVAILABLE,
            provider.id
        ));
    }
    if let Some(provider) = supporting.iter().find(|plugin| !plugin.is_enabled()) {
        return Resolution::LocalOnly(format!(
            "{}: '{}'",
            reason::PROVIDER_DISABLED,
            provider.id
        ));
    }

    // Defensive fallback; the cases above cover every descriptor state.
    Resolution::LocalOnly(reason::PROVIDER_UNAVAILABLE.to_owned())
}

fn is_known_language(normalized: &str) -> bool {
    KNOWN_LANGUAGES.contains(&normalized)
}
