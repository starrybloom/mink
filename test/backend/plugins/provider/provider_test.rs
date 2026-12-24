use mink_plugins::companion::{
    CompanionCapability, CompanionProviderState, CompanionProviderStatus, binary_available_in_dirs,
    command_for_language, is_in_process_provider, resolve_companion_provider,
};
use mink_plugins::plugin::{PluginAvailability, PluginDescriptor, builtin_descriptors};
use mink_plugins::provider::{Resolution, reason, resolve_provider};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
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

const COMPANION_LANGUAGES: &[(&str, &str, &str)] = &[
    ("typescript", "typescript", "TypeScript"),
    ("ts", "typescript", "TypeScript"),
    ("tsx", "tsx", "TypeScript"),
    ("javascript", "javascript", "JavaScript"),
    ("js", "javascript", "JavaScript"),
    ("jsx", "jsx", "JavaScript"),
    ("yaml", "yaml", "YAML"),
    ("yml", "yaml", "YAML"),
    ("json", "json", "JSON"),
    ("jsonc", "jsonc", "JSON"),
    ("html", "html", "HTML"),
    ("css", "css", "CSS"),
    ("scss", "scss", "CSS"),
    ("less", "less", "CSS"),
    ("razor", "razor", "Razor"),
    ("markdown", "markdown", "Markdown"),
    ("mdx", "mdx", "Markdown"),
    ("sql", "sql", "SQL"),
];

/// Languages served by built-in in-process providers (#816).
const IN_PROCESS_LANGUAGES: &[&str] = &["html", "css", "scss", "less"];

/// Languages that run without workspace trust: built-in in-process HTML/CSS
/// providers (#816) and bundled native Go `tsgo` (#817), which never executes
/// workspace code, npm scripts, or JS plugins.
const TRUST_EXEMPT_LANGUAGES: &[&str] = &[
    "html",
    "css",
    "scss",
    "less",
    "typescript",
    "ts",
    "tsx",
    "javascript",
    "js",
    "jsx",
];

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
];

const LOCAL_SYNTAX: &str = "Local syntax highlighting";
const SEMANTIC_CAPABILITIES: &[&str] = &[
    "Completion and diagnostics",
    "Go to Definition and Find All References",
];

fn strings(items: &[&str]) -> Vec<String> {
    items.iter().map(|item| (*item).to_owned()).collect()
}

#[test]
fn companion_languages_route_to_active_own_provider() {
    for &(input, provider_id, provider_name) in COMPANION_LANGUAGES {
        let status = resolve_companion_provider(input, true, true, true);
        assert_eq!(
            status.language, provider_id,
            "normalized language for {input}"
        );
        assert_eq!(status.provider_id.as_deref(), Some(provider_id), "{input}");
        assert_eq!(status.provider_name, provider_name, "{input}");
        assert_eq!(status.state, CompanionProviderState::Active, "{input}");
        assert_eq!(
            status.active_capabilities,
            strings(&[
                LOCAL_SYNTAX,
                "Completion and diagnostics",
                "Go to Definition and Find All References",
            ]),
            "{input}"
        );
        assert!(status.unavailable_capabilities.is_empty(), "{input}");
        assert!(!status.reason.is_empty(), "{input}");
    }
}

#[test]
fn companion_languages_never_route_to_csharp_or_another_provider() {
    for &(input, provider_id, _) in COMPANION_LANGUAGES {
        let status = resolve_companion_provider(input, true, true, true);
        let selected = status.provider_id.as_deref().expect("provider id");
        assert_ne!(selected, "csharp", "{input}");
        assert_ne!(selected, "roslyn", "{input}");
        assert!(!selected.to_ascii_lowercase().contains("roslyn"), "{input}");
        assert_eq!(selected, provider_id, "{input}");
    }
    let csharp = resolve_companion_provider("csharp", true, true, true);
    assert_eq!(csharp.state, CompanionProviderState::LocalOnly);
    assert_eq!(csharp.provider_id, None);
    assert_eq!(csharp.active_capabilities, strings(&[LOCAL_SYNTAX]));
}

#[test]
fn missing_companion_binary_reports_unavailable_with_local_fallback() {
    for &(input, provider_id, provider_name) in COMPANION_LANGUAGES {
        if IN_PROCESS_LANGUAGES.contains(&input) {
            // Built-in in-process providers never need an external binary.
            let status = resolve_companion_provider(input, true, true, false);
            assert_eq!(status.state, CompanionProviderState::Active, "{input}");
            continue;
        }
        let status = resolve_companion_provider(input, true, true, false);
        assert_eq!(status.state, CompanionProviderState::Unavailable, "{input}");
        assert_eq!(status.provider_id.as_deref(), Some(provider_id), "{input}");
        assert_eq!(status.provider_name, provider_name, "{input}");
        assert_eq!(
            status.active_capabilities,
            strings(&[LOCAL_SYNTAX]),
            "{input}"
        );
        assert_eq!(
            status.unavailable_capabilities,
            strings(SEMANTIC_CAPABILITIES),
            "{input}"
        );
        assert!(
            status.reason.to_ascii_lowercase().contains("not"),
            "reason should explain missing binary for {input}: {}",
            status.reason
        );
    }
}

#[test]
fn disabled_and_untrusted_companions_keep_only_local_syntax() {
    for &(input, provider_id, _) in COMPANION_LANGUAGES {
        let disabled = resolve_companion_provider(input, false, true, true);
        assert_eq!(disabled.state, CompanionProviderState::Disabled, "{input}");
        assert_eq!(
            disabled.provider_id.as_deref(),
            Some(provider_id),
            "{input}"
        );
        assert_eq!(disabled.active_capabilities, strings(&[LOCAL_SYNTAX]));
        assert_eq!(
            disabled.unavailable_capabilities,
            strings(SEMANTIC_CAPABILITIES)
        );
        assert!(disabled.reason.contains("disabled"), "{}", disabled.reason);

        let untrusted = resolve_companion_provider(input, true, false, true);
        if TRUST_EXEMPT_LANGUAGES.contains(&input) {
            assert_eq!(
                untrusted.state,
                CompanionProviderState::Active,
                "{input} is trust-exempt and must stay active without workspace trust"
            );
            assert_eq!(
                untrusted.provider_id.as_deref(),
                Some(provider_id),
                "{input}"
            );
            assert!(untrusted.unavailable_capabilities.is_empty(), "{input}");

            if !IN_PROCESS_LANGUAGES.contains(&input) {
                let missing = resolve_companion_provider(input, true, false, false);
                assert_eq!(
                    missing.state,
                    CompanionProviderState::Unavailable,
                    "{input} should report unavailable when binary is missing without trust"
                );
            }
        } else {
            assert_eq!(
                untrusted.state,
                CompanionProviderState::Untrusted,
                "{input}"
            );
            assert_eq!(
                untrusted.provider_id.as_deref(),
                Some(provider_id),
                "{input}"
            );
            assert_eq!(untrusted.active_capabilities, strings(&[LOCAL_SYNTAX]));
            assert_eq!(
                untrusted.unavailable_capabilities,
                strings(SEMANTIC_CAPABILITIES)
            );
            assert!(untrusted.reason.contains("trusted"), "{}", untrusted.reason);
        }
    }
    let both_off = resolve_companion_provider("yaml", false, false, false);
    assert_eq!(both_off.state, CompanionProviderState::Disabled);
}

#[test]
fn operational_and_schema_languages_stay_passive_local_only() {
    for language in PASSIVE_LANGUAGES {
        for binary_available in [true, false] {
            let status = resolve_companion_provider(language, true, true, binary_available);
            assert_eq!(
                status.state,
                CompanionProviderState::LocalOnly,
                "{language}"
            );
            assert_eq!(status.provider_id, None, "{language}");
            assert_eq!(status.active_capabilities, strings(&[LOCAL_SYNTAX]));
            assert!(status.unavailable_capabilities.is_empty(), "{language}");
            assert!(!status.reason.is_empty(), "{language}");
        }
        assert_eq!(command_for_language(language), None, "{language}");
    }
}

#[test]
fn plaintext_and_unknown_languages_are_local_only() {
    for language in ["plaintext", "txt", "", "cobol", "  "] {
        let status = resolve_companion_provider(language, true, true, true);
        assert_eq!(
            status.state,
            CompanionProviderState::LocalOnly,
            "{language:?}"
        );
        assert_eq!(status.provider_id, None, "{language:?}");
        assert_eq!(status.active_capabilities, strings(&[LOCAL_SYNTAX]));
        assert!(status.unavailable_capabilities.is_empty(), "{language:?}");
    }
}

#[test]
fn companion_capabilities_reflect_status() {
    let active = resolve_companion_provider("yaml", true, true, true);
    let caps = active.capabilities();
    assert_eq!(
        caps,
        vec![
            CompanionCapability {
                name: LOCAL_SYNTAX.to_owned(),
                available: true,
            },
            CompanionCapability {
                name: "Completion and diagnostics".to_owned(),
                available: true,
            },
            CompanionCapability {
                name: "Go to Definition and Find All References".to_owned(),
                available: true,
            },
        ]
    );
    let unavailable = resolve_companion_provider("yaml", true, true, false);
    let caps = unavailable.capabilities();
    assert_eq!(
        caps,
        vec![
            CompanionCapability {
                name: LOCAL_SYNTAX.to_owned(),
                available: true,
            },
            CompanionCapability {
                name: "Completion and diagnostics".to_owned(),
                available: false,
            },
            CompanionCapability {
                name: "Go to Definition and Find All References".to_owned(),
                available: false,
            },
        ]
    );
    let passive = resolve_companion_provider("shell", true, true, true);
    assert_eq!(
        passive.capabilities(),
        vec![CompanionCapability {
            name: LOCAL_SYNTAX.to_owned(),
            available: true,
        }]
    );
}

#[test]
fn companion_binary_commands_match_server_specs() {
    for (language, command) in [
        ("typescript", "tsgo"),
        ("tsx", "tsgo"),
        ("javascript", "tsgo"),
        ("jsx", "tsgo"),
        ("yaml", "yaml-language-server"),
        ("json", "vscode-json-language-server"),
        ("jsonc", "vscode-json-language-server"),
        ("razor", "rzls"),
        ("markdown", "marksman"),
        ("mdx", "marksman"),
        ("sql", "postgres-language-server"),
    ] {
        assert_eq!(command_for_language(language), Some(command), "{language}");
    }
    // In-process HTML/CSS providers have no external binary command.
    for language in IN_PROCESS_LANGUAGES {
        assert_eq!(command_for_language(language), None, "{language}");
        assert!(is_in_process_provider(language), "{language}");
    }
    for language in [
        "typescript",
        "tsx",
        "javascript",
        "jsx",
        "yaml",
        "json",
        "razor",
        "markdown",
        "sql",
        "csharp",
        "shell",
        "graphql",
    ] {
        assert!(!is_in_process_provider(language), "{language}");
    }
    assert_eq!(command_for_language("csharp"), None);
    assert_eq!(command_for_language("shell"), None);
}

#[test]
fn in_process_providers_are_active_regardless_of_missing_binary() {
    for language in IN_PROCESS_LANGUAGES {
        let active = resolve_companion_provider(language, true, true, false);
        assert_eq!(active.state, CompanionProviderState::Active, "{language}");
        assert_eq!(
            active.provider_id.as_deref(),
            Some(*language),
            "{language}"
        );
        assert!(active.unavailable_capabilities.is_empty(), "{language}");

        let disabled = resolve_companion_provider(language, false, true, false);
        assert_eq!(disabled.state, CompanionProviderState::Disabled, "{language}");
        let untrusted = resolve_companion_provider(language, true, false, false);
        assert_eq!(untrusted.state, CompanionProviderState::Active, "{language}");
        assert!(untrusted.unavailable_capabilities.is_empty(), "{language}");
    }
}

#[test]
fn sql_provider_checks_both_postgres_and_sqls_binaries() {
    static NEXT_TOOLS_ID: AtomicUsize = AtomicUsize::new(0);
    let root = std::env::temp_dir().join(format!(
        "mink-plugin-sql-tools-{}-{}",
        std::process::id(),
        NEXT_TOOLS_ID.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&root);
    let postgres_dir = root.join("postgres");
    let sqls_dir = root.join("sqls");
    let empty_dir = root.join("empty");
    std::fs::create_dir_all(&postgres_dir).unwrap();
    std::fs::create_dir_all(&sqls_dir).unwrap();
    std::fs::create_dir_all(&empty_dir).unwrap();
    std::fs::write(postgres_dir.join("postgres-language-server"), b"#!/bin/sh\n").unwrap();
    std::fs::write(sqls_dir.join("sqls"), b"#!/bin/sh\n").unwrap();

    assert!(binary_available_in_dirs(
        "sql",
        &[PathBuf::from(&postgres_dir)],
        ""
    ));
    assert!(binary_available_in_dirs(
        "sql",
        &[PathBuf::from(&sqls_dir)],
        ""
    ));
    assert!(!binary_available_in_dirs(
        "sql",
        &[PathBuf::from(&empty_dir)],
        ""
    ));
    assert!(is_in_process_provider("html"));
    assert!(!is_in_process_provider("sql"));

    // Bundled-first tools lookup: nested <tools>/<tool>/<bin> and direct layouts.
    let bundled = root.join("bundle");
    std::fs::create_dir_all(bundled.join("sqls")).unwrap();
    std::fs::write(bundled.join("sqls/sqls"), b"#!/bin/sh\n").unwrap();
    use mink_plugins::companion_binary_available_in;
    assert!(companion_binary_available_in(
        "sql".to_owned(),
        Some(bundled.to_string_lossy().into_owned())
    ));
    let tsgo_bundle = root.join("tsgo-bundle");
    std::fs::create_dir_all(tsgo_bundle.join("tsgo")).unwrap();
    std::fs::write(tsgo_bundle.join("tsgo/tsgo"), b"#!/bin/sh\n").unwrap();
    assert!(companion_binary_available_in(
        "typescript".to_owned(),
        Some(tsgo_bundle.to_string_lossy().into_owned())
    ));
    let direct_bundle = root.join("direct-bundle");
    std::fs::create_dir_all(&direct_bundle).unwrap();
    std::fs::write(direct_bundle.join("postgres-language-server"), b"#!/bin/sh\n").unwrap();
    assert!(companion_binary_available_in(
        "sql".to_owned(),
        Some(direct_bundle.to_string_lossy().into_owned())
    ));
    // In-process providers are always available; passive/unknown never are.
    assert!(companion_binary_available_in("html".to_owned(), None));
    assert!(!companion_binary_available_in("shell".to_owned(), None));
    assert!(!companion_binary_available_in("cobol".to_owned(), None));

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn companion_binary_availability_checks_path_without_spawning() {
    static NEXT_BIN_ID: AtomicUsize = AtomicUsize::new(0);
    let root = std::env::temp_dir().join(format!(
        "mink-plugin-binaries-{}-{}",
        std::process::id(),
        NEXT_BIN_ID.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::create_dir_all(&root).expect("create temp dir");
    let empty = root.join("empty");
    std::fs::create_dir_all(&empty).expect("create empty dir");
    let full = root.join("full");
    std::fs::create_dir_all(&full).expect("create full dir");
    std::fs::write(full.join("yaml-language-server"), b"#!/bin/sh\n").expect("write fake binary");

    assert!(binary_available_in_dirs(
        "yaml",
        &[PathBuf::from(&full)],
        "",
    ));
    assert!(binary_available_in_dirs("yml", &[PathBuf::from(&full)], ""));
    assert!(!binary_available_in_dirs(
        "yaml",
        &[PathBuf::from(&empty)],
        ""
    ));
    assert!(!binary_available_in_dirs(
        "shell",
        &[PathBuf::from(&full)],
        ""
    ));
    assert!(!binary_available_in_dirs(
        "csharp",
        &[PathBuf::from(&full)],
        ""
    ));
    assert!(binary_available_in_dirs(
        "yaml",
        &[PathBuf::from(&empty), PathBuf::from(&full)],
        ""
    ));

    // Exported helper never claims passive or unknown languages have a binary.
    use mink_plugins::{companion_binary_available, companion_provider_status};
    assert!(!companion_binary_available("shell".to_owned()));
    assert!(!companion_binary_available("cobol".to_owned()));
    let status = companion_provider_status("yaml".to_owned(), true, true, false);
    assert_eq!(status.state, CompanionProviderState::Unavailable);
    let caps = mink_plugins::companion_capabilities("yaml".to_owned(), true, true, false);
    assert_eq!(caps.len(), 3);
    assert!(!caps[1].available);
    let _type_check: CompanionProviderStatus = status;

    let _ = std::fs::remove_dir_all(&root);
}
