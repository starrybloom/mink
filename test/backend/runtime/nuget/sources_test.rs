// Tests for nuget::sources (#100).
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use mink_runtime::nuget::sources::{
    NugetSourceScope, NugetSourceStatus, list_sources_with_user_config, sanitize_credentials_text,
    sanitize_source_url,
};

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_nuget_sources_{label}_{}_{}",
        std::process::id(),
        id
    ));
    fs::create_dir_all(&path).expect("create temp dir");
    path
}

fn write(path: &Path, contents: impl AsRef<[u8]>) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("create parent");
    }
    fs::write(path, contents).expect("write file");
}

fn canonical(path: &Path) -> String {
    fs::canonicalize(path)
        .unwrap()
        .to_string_lossy()
        .into_owned()
}

fn line_of(contents: &str, needle: &str) -> u32 {
    contents
        .lines()
        .position(|line| line.contains(needle))
        .map(|index| index as u32 + 1)
        .expect("needle in contents")
}

fn active<'a>(
    report: &'a mink_runtime::nuget::sources::NugetSourcesReport,
) -> Vec<&'a mink_runtime::nuget::sources::NugetPackageSource> {
    let mut sources: Vec<_> = report
        .sources
        .iter()
        .filter(|s| s.priority.is_some())
        .collect();
    sources.sort_by_key(|s| s.priority.unwrap());
    sources
}

#[test]
fn resolves_priority_order_across_user_and_workspace_configs() {
    let root = temp_dir("priority");
    let user_config = root.join("home/NuGet.Config");
    write(
        &user_config,
        r#"<configuration>
  <packageSources>
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
    <add key="private" value="https://pkgs.contoso.com/nuget/v3/index.json" />
    <add key="legacy" value="https://legacy.contoso.com/nuget/v2" />
  </packageSources>
</configuration>"#,
    );
    let workspace = root.join("workspace");
    let workspace_config = workspace.join("NuGet.Config");
    write(
        &workspace_config,
        r#"<configuration>
  <packageSources>
    <add key="local" value="/tmp/packages" />
    <add key="PRIVATE" value="https://workspace.contoso.com/v3/index.json" />
  </packageSources>
</configuration>"#,
    );

    let report = list_sources_with_user_config(&workspace, &[user_config.clone()]);

    assert_eq!(report.workspace_path, canonical(&workspace));
    assert_eq!(report.malformed_entries, vec![]);
    assert_eq!(report.config_files.len(), 2);
    assert_eq!(report.config_files[0].scope, NugetSourceScope::User);
    assert_eq!(report.config_files[0].path, canonical(&user_config));
    assert_eq!(report.config_files[1].scope, NugetSourceScope::Workspace);
    assert_eq!(report.config_files[1].path, canonical(&workspace_config));

    let effective = active(&report);
    let keys: Vec<&str> = effective.iter().map(|s| s.key.as_str()).collect();
    assert_eq!(keys, vec!["nuget.org", "PRIVATE", "legacy", "local"]);
    let priorities: Vec<u32> = effective.iter().map(|s| s.priority.unwrap()).collect();
    assert_eq!(priorities, vec![1, 2, 3, 4]);

    let private = effective
        .iter()
        .find(|s| s.key.eq_ignore_ascii_case("private"))
        .unwrap();
    assert_eq!(
        private.display_url,
        "https://workspace.contoso.com/v3/index.json"
    );
    assert_eq!(private.status, NugetSourceStatus::Enabled);
    assert_eq!(private.scope, NugetSourceScope::Workspace);
    assert_eq!(private.config_file_path, canonical(&workspace_config));
    assert_eq!(private.line, Some(4));

    let local = effective.iter().find(|s| s.key == "local").unwrap();
    assert!(local.is_local);
    assert!(!local.display_url.contains("http"));
    assert_eq!(local.scope, NugetSourceScope::Workspace);

    let overridden: Vec<_> = report
        .sources
        .iter()
        .filter(|s| {
            s.key.eq_ignore_ascii_case("private") && s.status == NugetSourceStatus::Overridden
        })
        .collect();
    assert_eq!(overridden.len(), 1);
    assert_eq!(
        overridden[0].display_url,
        "https://pkgs.contoso.com/nuget/v3/index.json"
    );
    assert_eq!(overridden[0].priority, None);
    assert_eq!(overridden[0].scope, NugetSourceScope::User);
    assert_eq!(overridden[0].config_file_path, canonical(&user_config));
    assert_eq!(overridden[0].line, Some(4));
    assert!(
        overridden[0]
            .status_detail
            .to_lowercase()
            .contains("overrid")
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn applies_clear_remove_and_disabled_sources_in_precedence_order() {
    let root = temp_dir("clear");
    let user_config = root.join("user/NuGet.Config");
    write(
        &user_config,
        r#"<configuration>
  <packageSources>
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
    <add key="legacy" value="https://legacy.contoso.com/nuget/v2" />
    <add key="internal" value="https://internal.contoso.com/v3/index.json" />
  </packageSources>
  <disabledPackageSources>
    <add key="internal" value="true" />
  </disabledPackageSources>
</configuration>"#,
    );
    let workspace = root.join("workspace");
    let workspace_config = workspace.join("nuget.config");
    write(
        &workspace_config,
        r#"<configuration>
  <packageSources>
    <clear />
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
    <add key="contoso" value="https://pkgs.contoso.com/v3/index.json" />
    <add key="local-feed" value="file:///Users/dev/packages" />
    <remove key="contoso" />
  </packageSources>
  <disabledPackageSources>
    <add key="local-feed" value="true" />
  </disabledPackageSources>
</configuration>"#,
    );

    let report = list_sources_with_user_config(&workspace, &[user_config.clone()]);

    let effective = active(&report);
    assert_eq!(
        effective
            .iter()
            .map(|s| (s.key.as_str(), s.priority, s.status.clone()))
            .collect::<Vec<_>>(),
        vec![
            ("nuget.org", Some(1), NugetSourceStatus::Enabled),
            ("local-feed", Some(2), NugetSourceStatus::Disabled),
        ]
    );
    let local_feed = effective[1];
    assert!(local_feed.is_local);
    assert!(local_feed.status_detail.to_lowercase().contains("disabled"));
    assert_eq!(local_feed.config_file_path, canonical(&workspace_config));

    let legacy = report.sources.iter().find(|s| s.key == "legacy").unwrap();
    assert_eq!(legacy.status, NugetSourceStatus::Cleared);
    assert_eq!(legacy.priority, None);
    assert_eq!(legacy.scope, NugetSourceScope::User);
    assert!(legacy.status_detail.contains("<clear />"));
    assert_eq!(legacy.config_file_label, "User · NuGet.Config");

    let old_nuget = report
        .sources
        .iter()
        .find(|s| s.key == "nuget.org" && s.status == NugetSourceStatus::Cleared)
        .expect("cleared user nuget.org entry");
    assert_eq!(old_nuget.priority, None);
    assert_eq!(old_nuget.scope, NugetSourceScope::User);

    let internal = report.sources.iter().find(|s| s.key == "internal").unwrap();
    assert_eq!(internal.status, NugetSourceStatus::Cleared);
    assert_eq!(internal.priority, None);

    let contoso = report.sources.iter().find(|s| s.key == "contoso").unwrap();
    assert_eq!(contoso.status, NugetSourceStatus::Overridden);
    assert_eq!(contoso.priority, None);
    assert!(contoso.status_detail.to_lowercase().contains("removed"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn disabled_sources_can_be_reenabled_removed_or_cleared() {
    let root = temp_dir("disabled");
    let user_config = root.join("user/NuGet.Config");
    write(
        &user_config,
        r#"<configuration>
  <packageSources>
    <add key="a" value="https://a.example/v3/index.json" />
    <add key="b" value="https://b.example/v3/index.json" />
    <add key="c" value="https://c.example/v3/index.json" />
    <add key="d" value="https://d.example/v3/index.json" />
    <add key="e" value="https://e.example/v3/index.json" />
  </packageSources>
  <disabledPackageSources>
    <add key="a" value="true" />
    <add key="b" value="true" />
    <add key="c" value="true" />
    <add key="e" value="true" />
  </disabledPackageSources>
</configuration>"#,
    );
    let workspace = root.join("workspace");
    write(
        &workspace.join("NuGet.Config"),
        r#"<configuration>
  <disabledPackageSources>
    <remove key="a" />
    <add key="b" value="false" />
    <remove key="c" />
    <add key="d" value="true" />
    <clear />
    <add key="e" value="true" />
  </disabledPackageSources>
</configuration>"#,
    );

    let report = list_sources_with_user_config(&workspace, &[user_config]);
    let effective = active(&report);
    let statuses: Vec<(&str, NugetSourceStatus)> = effective
        .iter()
        .map(|s| (s.key.as_str(), s.status.clone()))
        .collect();
    assert_eq!(
        statuses,
        vec![
            ("a", NugetSourceStatus::Enabled),
            ("b", NugetSourceStatus::Enabled),
            ("c", NugetSourceStatus::Enabled),
            ("d", NugetSourceStatus::Enabled),
            ("e", NugetSourceStatus::Disabled),
        ]
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn reads_ancestor_workspace_configs_outer_to_inner_with_case_insensitive_names() {
    let root = temp_dir("ancestors");
    let outer = root.join("NuGet.Config");
    write(
        &outer,
        r#"<configuration>
  <packageSources>
    <add key="nuget.org" value="https://outer.example/v3/index.json" />
    <add key="outer-only" value="https://outer-only.example/v3/index.json" />
  </packageSources>
</configuration>"#,
    );
    let middle = root.join("src/nuget.config");
    write(
        &middle,
        r#"<configuration>
  <packageSources>
    <add key="nuget.org" value="https://near.example/v3/index.json" />
    <add key="near-only" value="/opt/feed" />
  </packageSources>
  <disabledPackageSources>
    <add key="near-only" value="true" />
  </disabledPackageSources>
</configuration>"#,
    );
    let workspace = root.join("src/App");
    fs::create_dir_all(&workspace).unwrap();

    let report = list_sources_with_user_config(&workspace, &[]);
    assert_eq!(report.config_files.len(), 2);
    assert_eq!(report.config_files[0].path, canonical(&outer));
    assert_eq!(report.config_files[1].path, canonical(&middle));
    assert_eq!(report.config_files[0].scope, NugetSourceScope::Workspace);

    let effective = active(&report);
    assert_eq!(
        effective
            .iter()
            .map(|s| (s.key.as_str(), s.priority.unwrap()))
            .collect::<Vec<_>>(),
        vec![("nuget.org", 1), ("outer-only", 2), ("near-only", 3)]
    );
    assert_eq!(
        effective[0].display_url,
        "https://near.example/v3/index.json"
    );
    assert_eq!(effective[0].config_file_path, canonical(&middle));
    assert_eq!(
        effective[1].display_url,
        "https://outer-only.example/v3/index.json"
    );
    assert_eq!(effective[2].status, NugetSourceStatus::Disabled);
    assert_eq!(effective[2].scope, NugetSourceScope::Workspace);

    let overridden = report
        .sources
        .iter()
        .find(|s| s.key == "nuget.org" && s.status == NugetSourceStatus::Overridden)
        .expect("outer nuget.org overridden");
    assert_eq!(
        overridden.display_url,
        "https://outer.example/v3/index.json"
    );
    assert_eq!(overridden.config_file_path, canonical(&outer));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn malformed_entries_and_malformed_xml_do_not_hide_valid_sources() {
    let root = temp_dir("malformed");
    let valid_user = root.join("user/valid/NuGet.Config");
    write(
        &valid_user,
        r#"<configuration>
  <packageSources>
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
  </packageSources>
</configuration>"#,
    );
    let broken_user = root.join("user/broken/NuGet.Config");
    write(
        &broken_user,
        r#"<configuration>
  <packageSources>
    <add key="broken" value="https://broken.example/v3
"#,
    );
    let workspace = root.join("workspace");
    let workspace_config = workspace.join("NuGet.Config");
    let workspace_xml = r#"<configuration>
  <packageSources>
    <add key="good-one" value="https://good.example/v3/index.json" />
    <add value="https://missing-key.example/v3/index.json" />
    <add key="missing-value" />
    <add key="" value="https://empty-key.example/v3/index.json" />
    <add key="empty-value" value="   " />
    <add key="bad-scheme" value="ftp://user:secret@bad.example/feed?token=abc123" />
    <add key="good-two" value="https://good2.example/v3/index.json" />
  </packageSources>
</configuration>"#;
    write(&workspace_config, workspace_xml);

    let report =
        list_sources_with_user_config(&workspace, &[valid_user.clone(), broken_user.clone()]);

    let keys: Vec<&str> = active(&report).iter().map(|s| s.key.as_str()).collect();
    assert_eq!(keys, vec!["nuget.org", "good-one", "good-two"]);

    assert_eq!(report.config_files.len(), 3);
    assert_eq!(report.config_files[0].scope, NugetSourceScope::User);
    assert_eq!(report.config_files[1].scope, NugetSourceScope::User);
    assert_eq!(report.config_files[2].scope, NugetSourceScope::Workspace);

    assert!(report.malformed_entries.len() >= 6);
    for malformed in &report.malformed_entries {
        assert!(!malformed.reason.is_empty());
        assert_eq!(malformed.config_file_path.is_empty(), false);
        assert_eq!(malformed.config_file_label.is_empty(), false);
        let combined = format!(
            "{} {} {:?}",
            malformed.entry_name, malformed.reason, malformed.sanitized_address
        );
        assert!(!combined.contains("secret"), "leaked secret: {combined}");
        assert!(!combined.contains("abc123"), "leaked token: {combined}");
        assert!(
            !combined.contains("user:secret"),
            "leaked userinfo: {combined}"
        );
    }

    let bad_scheme = report
        .malformed_entries
        .iter()
        .find(|m| m.entry_name == "bad-scheme")
        .expect("bad-scheme malformed entry");
    assert_eq!(
        bad_scheme.sanitized_address.as_deref(),
        Some("ftp://bad.example/feed")
    );
    assert_eq!(bad_scheme.line, Some(line_of(workspace_xml, "bad-scheme")));
    assert_eq!(bad_scheme.config_file_path, canonical(&workspace_config));

    let missing_key = report
        .malformed_entries
        .iter()
        .find(|m| m.line == Some(line_of(workspace_xml, "missing-key.example")))
        .expect("missing key entry");
    assert!(!missing_key.entry_name.is_empty());

    let broken_xml = report
        .malformed_entries
        .iter()
        .find(|m| m.config_file_path == canonical(&broken_user))
        .expect("broken XML entry");
    assert!(!broken_xml.reason.is_empty());
    assert_eq!(broken_xml.sanitized_address, None);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn detects_credentials_without_leaking_them_into_display_or_errors() {
    let root = temp_dir("credentials");
    let workspace = root.join("workspace");
    write(
        &workspace.join("NuGet.Config"),
        r#"<configuration>
  <packageSources>
    <add key="private-feed" value="https://token:hunter2@pkgs.contoso.com/nuget/v3/index.json?api_key=supersecret&amp;sig=abc&amp;foo=1" />
    <add key="cred-feed" value="https://pkgs.contoso.com/v3/index.json" />
    <add key="plain-feed" value="https://plain.contoso.com/v3/index.json" />
  </packageSources>
  <packageSourceCredentials>
    <private-feed>
      <add key="Username" value="alice" />
      <add key="ClearTextPassword" value="hunter2" />
    </private-feed>
    <cred-feed>
      <add key="Username" value="bob" />
      <add key="Password" value="encrypted-secret" />
    </cred-feed>
  </packageSourceCredentials>
</configuration>"#,
    );

    let report = list_sources_with_user_config(&workspace, &[]);
    let by_key = |key: &str| {
        report
            .sources
            .iter()
            .find(|s| s.key == key)
            .unwrap_or_else(|| panic!("missing {key}"))
    };
    let private = by_key("private-feed");
    assert!(private.has_credentials);
    assert_eq!(
        private.display_url,
        "https://pkgs.contoso.com/nuget/v3/index.json?foo=1"
    );
    let cred_feed = by_key("cred-feed");
    assert!(cred_feed.has_credentials);
    assert_eq!(
        cred_feed.display_url,
        "https://pkgs.contoso.com/v3/index.json"
    );
    assert!(!by_key("plain-feed").has_credentials);

    let serialized_debug = format!("{:?}", report);
    for secret in ["hunter2", "supersecret", "encrypted-secret", "alice", "bob"] {
        assert!(
            !serialized_debug.contains(secret),
            "report leaked credential {secret}"
        );
        assert!(
            !private.display_url.contains(secret)
                && !private.status_detail.contains(secret)
                && !private.config_file_label.contains(secret)
        );
    }

    assert_eq!(
        sanitize_source_url(
            "https://user:pass@example.com/v3/index.json?token=abc&foo=bar&password=xyz&sig=1&apikey=2&key=3&pat=4&auth=5"
        ),
        "https://example.com/v3/index.json?foo=bar"
    );
    assert_eq!(
        sanitize_source_url("https://token@example.com/v3/index.json"),
        "https://example.com/v3/index.json"
    );
    assert_eq!(
        sanitize_source_url("https://example.com/v3/index.json?token=abc"),
        "https://example.com/v3/index.json"
    );
    assert_eq!(
        sanitize_source_url("https://example.com/v3/index.json?token=abc#section"),
        "https://example.com/v3/index.json#section"
    );
    assert_eq!(
        sanitize_source_url("/tmp/my packages/@scope"),
        "/tmp/my packages/@scope"
    );

    assert_eq!(
        sanitize_credentials_text(
            "GET https://user:pw@feed.example.com/v3/index.json?api_key=abc&foo=1 failed"
        ),
        "GET https://feed.example.com/v3/index.json?foo=1 failed"
    );
    let auth = sanitize_credentials_text("Authorization: Bearer topsecret123\nretry");
    assert!(!auth.contains("topsecret123"));
    assert!(auth.contains("retry"));
    let basic = sanitize_credentials_text("Authorization: Basic dXNlcjpwYXNz");
    assert!(!basic.contains("dXNlcjpwYXNz"));
    let bearer = sanitize_credentials_text("request failed: Bearer tok_abc and Basic ZHVtbXk=");
    assert!(!bearer.contains("tok_abc"));
    assert!(!bearer.contains("ZHVtbXk="));
    for text in [
        r#"ClearTextPassword="hunter2""#,
        "Password=encryptedSecret",
        r#"<add key="Password" value="xmlsecret" />"#,
        "ClearTextPassword: plainsecret",
        r#"{"Password": "jsonsecret"}"#,
    ] {
        let sanitized = sanitize_credentials_text(text);
        for secret in [
            "hunter2",
            "encryptedSecret",
            "xmlsecret",
            "plainsecret",
            "jsonsecret",
        ] {
            assert!(
                !sanitized.contains(secret),
                "sanitize_credentials_text({text:?}) leaked {secret}: {sanitized}"
            );
        }
    }

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn skips_missing_user_configs_and_handles_empty_workspaces() {
    let root = temp_dir("empty");
    let workspace = root.join("workspace");
    fs::create_dir_all(&workspace).unwrap();
    let missing = root.join("does/not/exist/NuGet.Config");

    let report = list_sources_with_user_config(&workspace, &[missing]);
    assert_eq!(report.workspace_path, canonical(&workspace));
    assert_eq!(report.sources, vec![]);
    assert_eq!(report.malformed_entries, vec![]);
    assert_eq!(report.config_files, vec![]);

    let _ = fs::remove_dir_all(&root);
}
