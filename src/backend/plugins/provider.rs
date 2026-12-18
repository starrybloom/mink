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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::plugin::{PluginAvailability, PluginDescriptor};

    fn provider(id: &str, languages: &[&str]) -> PluginDescriptor {
        PluginDescriptor::new(id, id).with_languages(languages.iter().copied())
    }

    fn roslyn() -> PluginDescriptor {
        provider("roslyn", &["csharp"])
    }

    fn typescript_provider() -> PluginDescriptor {
        provider("tsserver", &["typescript"])
    }

    #[test]
    fn starts_enabled_available_provider_in_trusted_workspace() {
        let plugins = [roslyn()];
        let resolution = resolve_provider("csharp", &plugins, true, None);
        assert_eq!(resolution, Resolution::Started("roslyn".to_owned()));
        assert_eq!(resolution.provider_id(), Some("roslyn"));
        assert_eq!(resolution.status(), "started");
    }

    #[test]
    fn builtin_csharp_resolves_to_csharp_provider_by_default() {
        let plugins = crate::plugin::builtin_descriptors();
        let resolution = resolve_provider("csharp", &plugins, true, None);
        assert_eq!(resolution, Resolution::Started("csharp".to_owned()));
        assert_eq!(resolution.provider_id(), Some("csharp"));
    }

    #[test]
    fn selects_deterministically_first_eligible_provider_only() {
        let disabled = provider("disabled", &["csharp"]).with_default_enabled(false);
        let unavailable = roslyn().unavailable("missing dotnet");
        let available = provider("lsp", &["csharp"]);
        let plugins = [disabled, unavailable, available.clone()];
        let resolution = resolve_provider("csharp", &plugins, true, None);
        assert_eq!(resolution, Resolution::Started("lsp".to_owned()));
        assert!(resolution.provider_id() == Some("lsp"));

        // Input order defines the default among multiple eligible providers.
        let both = [provider("a", &["csharp"]), provider("b", &["csharp"])];
        assert_eq!(
            resolve_provider("csharp", &both, true, None),
            Resolution::Started("a".to_owned())
        );
    }

    #[test]
    fn untrusted_workspace_is_local_only() {
        let plugins = [roslyn()];
        let resolution = resolve_provider("csharp", &plugins, false, None);
        match &resolution {
            Resolution::LocalOnly(reason) => {
                assert!(reason.contains(reason::WORKSPACE_UNTRUSTED), "{reason}");
            }
            other => panic!("expected LocalOnly, got {other:?}"),
        }
        assert!(resolution.is_local_only());
        assert!(resolution.local_only_reason().is_some());
    }

    #[test]
    fn disabled_provider_is_local_only() {
        let disabled = roslyn().with_default_enabled(false);
        let resolution = resolve_provider("csharp", &[disabled], true, None);
        match &resolution {
            Resolution::LocalOnly(reason) => {
                assert!(reason.contains("disabled"), "{reason}");
                assert!(reason.contains("roslyn"), "{reason}");
            }
            other => panic!("expected LocalOnly, got {other:?}"),
        }
    }

    #[test]
    fn unavailable_provider_is_local_only_with_reason() {
        let unavailable = roslyn().unavailable("omnisharp not installed");
        let resolution = resolve_provider("csharp", &[unavailable], true, None);
        match &resolution {
            Resolution::LocalOnly(reason) => {
                assert!(reason.contains("unavailable"), "{reason}");
                assert!(reason.contains("omnisharp not installed"), "{reason}");
            }
            other => panic!("expected LocalOnly, got {other:?}"),
        }
    }

    #[test]
    fn enabled_but_unavailable_reason_preferred_over_disabled() {
        let disabled = provider("disabled", &["csharp"]).with_default_enabled(false);
        let unavailable = roslyn().unavailable("not ready");
        let resolution = resolve_provider("csharp", &[disabled, unavailable], true, None);
        match resolution {
            Resolution::LocalOnly(reason) => assert!(reason.contains("unavailable"), "{reason}"),
            other => panic!("expected LocalOnly, got {other:?}"),
        }
    }

    #[test]
    fn language_mismatch_for_unsupported_language_is_none() {
        // Known language that no descriptor supports -> local only (missing).
        let plugins = [typescript_provider()];
        let resolution = resolve_provider("csharp", &plugins, true, None);
        match resolution {
            Resolution::LocalOnly(reason) => {
                assert!(reason.contains("no provider"), "{reason}");
            }
            other => panic!("expected LocalOnly, got {other:?}"),
        }

        // Language nobody knows about -> none.
        let resolution = resolve_provider("rust", &[roslyn()], true, None);
        assert_eq!(resolution, Resolution::None);
        assert!(resolution.is_none());
    }

    #[test]
    fn no_registered_provider_for_known_language_is_local_only() {
        let resolution = resolve_provider("csharp", &[], true, None);
        match resolution {
            Resolution::LocalOnly(reason) => assert!(reason.contains(reason::PROVIDER_MISSING)),
            other => panic!("expected LocalOnly, got {other:?}"),
        }
    }

    #[test]
    fn plain_text_resolves_to_none() {
        let plugins = [roslyn()];
        for language in ["", "   ", "plaintext", "plain-text", "text", "txt", "PLAINTEXT"] {
            assert_eq!(
                resolve_provider(language, &plugins, true, None),
                Resolution::None,
                "language {language:?} should resolve to none"
            );
        }
        // Even a plugin claiming plaintext support does not start a server.
        let claiming = [provider("plain", &["plaintext"])];
        assert_eq!(
            resolve_provider("plaintext", &claiming, true, None),
            Resolution::None
        );
    }

    #[test]
    fn language_aliases_match_descriptor_languages() {
        let plugins = [roslyn()];
        assert_eq!(
            resolve_provider("cs", &plugins, true, None),
            Resolution::Started("roslyn".to_owned())
        );
        assert_eq!(
            resolve_provider("C#", &plugins, true, None),
            Resolution::Started("roslyn".to_owned())
        );
        assert_eq!(
            resolve_provider(" csharp ", &plugins, true, None),
            Resolution::Started("roslyn".to_owned())
        );
    }

    #[test]
    fn personal_selection_overrides_default_when_available_and_enabled() {
        let plugins = [roslyn(), provider("lsp", &["csharp"])];
        // Default picks first descriptor.
        assert_eq!(
            resolve_provider("csharp", &plugins, true, None),
            Resolution::Started("roslyn".to_owned())
        );
        // Personal selection picks the second.
        assert_eq!(
            resolve_provider("csharp", &plugins, true, Some("lsp")),
            Resolution::Started("lsp".to_owned())
        );
    }

    #[test]
    fn personal_selection_is_ignored_when_disabled_or_unavailable() {
        let disabled_roslyn = roslyn().with_default_enabled(false);
        let lsp = provider("lsp", &["csharp"]);
        let plugins = [disabled_roslyn, lsp];
        // Selected disabled -> falls back to the default eligible provider.
        assert_eq!(
            resolve_provider("csharp", &plugins, true, Some("roslyn")),
            Resolution::Started("lsp".to_owned())
        );

        let unavailable_roslyn = roslyn().unavailable("crashed");
        let plugins = [unavailable_roslyn, provider("lsp", &["csharp"])];
        assert_eq!(
            resolve_provider("csharp", &plugins, true, Some("roslyn")),
            Resolution::Started("lsp".to_owned())
        );

        // Selected provider unsupported for the language, and unknown ids,
        // likewise fall back.
        let plugins = [roslyn(), typescript_provider()];
        assert_eq!(
            resolve_provider("csharp", &plugins, true, Some("tsserver")),
            Resolution::Started("roslyn".to_owned())
        );
        assert_eq!(
            resolve_provider("csharp", &plugins, true, Some("ghost")),
            Resolution::Started("roslyn".to_owned())
        );

        // Disabled selection with no alternative still explains why.
        let only_disabled = [roslyn().with_default_enabled(false)];
        match resolve_provider("csharp", &only_disabled, true, Some("roslyn")) {
            Resolution::LocalOnly(reason) => assert!(reason.contains("disabled"), "{reason}"),
            other => panic!("expected LocalOnly, got {other:?}"),
        }
    }

    #[test]
    fn personal_selection_does_not_bypass_workspace_trust() {
        let plugins = [roslyn(), provider("lsp", &["csharp"])];
        match resolve_provider("csharp", &plugins, false, Some("lsp")) {
            Resolution::LocalOnly(reason) => {
                assert!(reason.contains(reason::WORKSPACE_UNTRUSTED), "{reason}");
            }
            other => panic!("expected LocalOnly, got {other:?}"),
        }
    }

    #[test]
    fn resolution_helpers_report_variant_details() {
        let started = Resolution::Started("lsp".to_owned());
        assert_eq!(started.provider_id(), Some("lsp"));
        assert!(started.local_only_reason().is_none());

        let local = Resolution::LocalOnly("why".to_owned());
        assert_eq!(local.local_only_reason(), Some("why"));
        assert_eq!(local.provider_id(), None);
        assert_eq!(local.status(), "local-only");

        let none = Resolution::None;
        assert_eq!(none.status(), "none");
        assert!(none.provider_id().is_none());
        assert!(none.local_only_reason().is_none());

        // Availability helper sanity used by the resolver.
        let unavailable = PluginDescriptor::new("x", "X")
            .with_availability(PluginAvailability::Unavailable { reason: "r".into() });
        assert!(!unavailable.is_available());
    }
}
