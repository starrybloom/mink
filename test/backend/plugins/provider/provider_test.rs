use mink_plugins::plugin::{PluginAvailability, PluginDescriptor, builtin_descriptors};
use mink_plugins::provider::{Resolution, reason, resolve_provider};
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
fn builtin_language_plugins_resolve_to_their_provider() {
    let plugins = builtin_descriptors();
    for (language, provider) in [
        ("csharp", "csharp"),
        ("razor", "razor"),
        ("markdown", "markdown"),
    ] {
        let resolution = resolve_provider(language, &plugins, true, None);
        assert_eq!(
            resolution,
            Resolution::Started(provider.to_owned()),
            "{language} resolves to {provider}"
        );
    }

    // TypeScript is disabled by default and resolves local-only.
    assert_eq!(
        resolve_provider("typescript", &plugins, true, None),
        Resolution::LocalOnly(format!("{}: '{}'", reason::PROVIDER_DISABLED, "typescript"))
    );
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
    for language in [
        "",
        "   ",
        "plaintext",
        "plain-text",
        "text",
        "txt",
        "PLAINTEXT",
    ] {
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

#[test]
fn desktop_selection_respects_saved_overrides_and_trust() {
    use mink_plugins::builtin_provider;
    assert_eq!(
        builtin_provider("csharp".into(), None, true).as_deref(),
        Some("csharp")
    );
    assert_eq!(builtin_provider("csharp".into(), Some(false), true), None);
    assert_eq!(builtin_provider("csharp".into(), Some(true), false), None);
    assert_eq!(builtin_provider("typescript".into(), None, true), None);
    assert_eq!(builtin_provider("plaintext".into(), Some(true), true), None);
}
