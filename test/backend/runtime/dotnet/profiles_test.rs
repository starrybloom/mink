// Tests for dotnet::profiles (#98).
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use mink_runtime::dotnet::profiles::{
    DotnetLaunchProfilesReport, LaunchProfileValidationError, format_arg_tokens,
    inspect_launch_profiles, is_sensitive_env_key, mask_env_value, parse_command_line_args,
    resolve_launch_profile,
};

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_profiles_{label}_{}_{}",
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

fn project_with_settings(root: &Path, settings: &str) -> PathBuf {
    let project = root.join("Harbor.Api.csproj");
    write(&project, "<Project Sdk=\"Microsoft.NET.Sdk\"></Project>");
    write(&root.join("Properties/launchSettings.json"), settings);
    project
}

fn assert_invalid_profile(
    error: &LaunchProfileValidationError,
    profile_name: Option<&str>,
    field_path: &str,
) {
    assert_eq!(error.profile_name.as_deref(), profile_name);
    assert_eq!(error.field_path, field_path);
}

#[test]
fn masks_sensitive_environment_keys() {
    for key in [
        "API_KEY",
        "MY_SECRET",
        "ACCESS_TOKEN",
        "DB_PASSWORD",
        "ROOT_PWD",
        "PASS",
        "CREDENTIAL_DATA",
        "AUTH_HEADER",
        "ConnectionString",
        "CONNECTION_STRING",
        "CONNSTR",
        "CONN_STR",
        "PRIVATE_NOTE",
        "CERT_THUMBPRINT",
        "SIGNATURE",
        "APIKEY",
        "BEARER_VALUE",
        "COOKIE_VALUE",
        "SAS_TOKEN",
        "WEBHOOK_URL",
        "lowercase_key",
    ] {
        assert!(is_sensitive_env_key(key), "{key} should be sensitive");
        let summary = mask_env_value(key, "super-secret");
        assert!(summary.is_masked);
        assert_eq!(summary.key, key);
        assert_eq!(summary.display_value, "••••••••••••");
    }

    for key in ["ASPNETCORE_ENVIRONMENT", "DOTNET_ENVIRONMENT", "URLS", "HOST"] {
        assert!(!is_sensitive_env_key(key), "{key} should not be sensitive");
        let summary = mask_env_value(key, "Development");
        assert!(!summary.is_masked);
        assert_eq!(summary.display_value, "Development");
    }
}

#[test]
fn parses_command_line_args_with_quotes_escapes_and_empty_tokens() {
    assert_eq!(parse_command_line_args(""), Ok(Vec::<String>::new()));
    assert_eq!(
        parse_command_line_args("   \t\n "),
        Ok(Vec::<String>::new())
    );
    assert_eq!(
        parse_command_line_args("--urls \"http://localhost:5080\" \"\" \"local dev\""),
        Ok(vec![
            "--urls".to_string(),
            "http://localhost:5080".to_string(),
            String::new(),
            "local dev".to_string(),
        ])
    );
    assert_eq!(
        parse_command_line_args("--name=\"local dev\" foo\"\"bar"),
        Ok(vec!["--name=local dev".to_string(), "foobar".to_string()])
    );
    assert_eq!(
        parse_command_line_args("''"),
        Ok(vec![String::new()])
    );
    assert_eq!(
        parse_command_line_args("'single quoted value' a'b c'd"),
        Ok(vec![
            "single quoted value".to_string(),
            "ab cd".to_string(),
        ])
    );
    assert_eq!(
        parse_command_line_args(r#"local\ dev C:\temp\path "say \"hi\"" "back\\slash""#),
        Ok(vec![
            "local dev".to_string(),
            r"C:\temp\path".to_string(),
            "say \"hi\"".to_string(),
            "back\\slash".to_string(),
        ])
    );
    assert_eq!(
        parse_command_line_args("--flag \"with 'single' inside\""),
        Ok(vec![
            "--flag".to_string(),
            "with 'single' inside".to_string(),
        ])
    );
    assert_eq!(
        parse_command_line_args("\"unterminated"),
        Err("Unterminated quoted argument.".to_string())
    );
    assert_eq!(
        parse_command_line_args("'unterminated"),
        Err("Unterminated quoted argument.".to_string())
    );
}

#[test]
fn formats_argument_tokens_preserving_empty_and_quoted_values() {
    assert_eq!(format_arg_tokens(&[]), "");
    assert_eq!(
        format_arg_tokens(&[
            "--urls".to_string(),
            "http://localhost:5080".to_string(),
            String::new(),
            "local dev".to_string(),
        ]),
        "--urls  http://localhost:5080  \"\"  \"local dev\""
    );
    assert_eq!(
        format_arg_tokens(&[
            "say \"hi\"".to_string(),
            "back\\slash value".to_string(),
        ]),
        "\"say \\\"hi\\\"\"  \"back\\\\slash value\""
    );
    // Round-trip parse for formatted tokens.
    let args = vec![
        "--name".to_string(),
        "local dev".to_string(),
        String::new(),
        "quote\"inside".to_string(),
    ];
    let formatted = format_arg_tokens(&args);
    assert_eq!(parse_command_line_args(&formatted), Ok(args));
}

#[test]
fn absent_settings_file_yields_synthesized_default_profile() {
    let workspace = temp_dir("absent");
    let project = workspace.join("src/Harbor.Api/Harbor.Api.csproj");
    write(&project, "<Project Sdk=\"Microsoft.NET.Sdk\"></Project>");

    let report: DotnetLaunchProfilesReport =
        inspect_launch_profiles(&project, Some(&workspace));
    assert_eq!(report.project_path, fs::canonicalize(&project).unwrap().to_string_lossy());
    assert_eq!(
        report.settings_file_path,
        fs::canonicalize(project.parent().unwrap())
            .unwrap()
            .join("Properties/launchSettings.json")
            .to_string_lossy()
    );
    assert!(!report.settings_file_exists);
    assert!(report.errors.is_empty());
    assert_eq!(report.default_profile_name.as_deref(), Some("Harbor.Api"));
    assert_eq!(report.profiles.len(), 1);
    let profile = &report.profiles[0];
    assert_eq!(profile.name, "Harbor.Api");
    assert_eq!(profile.command_name, "Project");
    assert!(profile.is_default);
    assert_eq!(profile.detail, "Project");
    assert_eq!(
        profile.working_directory,
        fs::canonicalize(project.parent().unwrap()).unwrap().to_string_lossy()
    );
    assert_eq!(profile.working_directory_display, "src/Harbor.Api");
    assert_eq!(profile.raw_command_line_args, "");
    assert!(profile.args.is_empty());
    assert_eq!(profile.args_display, "");
    assert_eq!(profile.launch_browser, false);
    assert_eq!(profile.launch_url, None);
    assert_eq!(profile.environment, vec![]);
    assert_eq!(profile.masked_env_count, 0);
    assert_eq!(profile.validation_error, None);

    let resolved = resolve_launch_profile(&project, Some(&workspace), None).expect("resolved");
    assert_eq!(resolved.name, "Harbor.Api");
    assert_eq!(resolved.summary, *profile);
    assert!(resolved.environment.is_empty());
    let by_stem =
        resolve_launch_profile(&project, Some(&workspace), Some("Harbor.Api")).expect("by stem");
    assert_eq!(by_stem.name, "Harbor.Api");
    let missing = resolve_launch_profile(&project, Some(&workspace), Some("Staging"))
        .expect_err("missing profile");
    assert_invalid_profile(&missing, Some("Staging"), "profiles.Staging");

    let _ = fs::remove_dir_all(&workspace);
}

#[test]
fn inspects_valid_profiles_preserving_json_order_and_masking_secrets() {
    let workspace = temp_dir("valid");
    let project = project_with_settings(
        &workspace,
        r#"{
  "iisSettings": { "windowsAuthentication": false },
  "profiles": {
    "Zeta": {
      "commandName": "Project",
      "commandLineArgs": "--urls \"http://localhost:5080\" \"\" \"local dev\"",
      "workingDirectory": "sub",
      "applicationUrl": "http://localhost:5080",
      "launchBrowser": true,
      "launchUrl": "swagger",
      "environmentVariables": {
        "ZEBRA": "last",
        "ASPNETCORE_ENVIRONMENT": "Development",
        "API_KEY": "super-secret",
        "DATABASE_PASSWORD": "hunter2"
      }
    },
    "Alpha": {
      "commandName": "Project",
      "environmentVariables": {
        "ASPNETCORE_ENVIRONMENT": "Staging"
      }
    },
    "RunTool": {
      "commandName": "Executable",
      "executablePath": "tools/run.sh",
      "commandLineArgs": ""
    }
  }
}"#,
    );
    fs::create_dir_all(workspace.join("sub")).unwrap();

    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert!(report.settings_file_exists);
    assert!(report.errors.is_empty());
    // JSON order preserved: Zeta before Alpha even though alphabetical would differ.
    let names: Vec<&str> = report.profiles.iter().map(|p| p.name.as_str()).collect();
    assert_eq!(names, vec!["Zeta", "Alpha", "RunTool"]);
    assert_eq!(report.default_profile_name.as_deref(), Some("Zeta"));

    let zeta = &report.profiles[0];
    assert!(zeta.is_default);
    assert_eq!(zeta.command_name, "Project");
    assert_eq!(zeta.detail, "Project · http://localhost:5080");
    assert_eq!(
        zeta.working_directory,
        fs::canonicalize(workspace.join("sub")).unwrap().to_string_lossy()
    );
    assert_eq!(zeta.working_directory_display, "sub");
    assert_eq!(
        zeta.raw_command_line_args,
        "--urls \"http://localhost:5080\" \"\" \"local dev\""
    );
    assert_eq!(
        zeta.args,
        vec![
            "--urls".to_string(),
            "http://localhost:5080".to_string(),
            String::new(),
            "local dev".to_string(),
        ]
    );
    assert_eq!(
        zeta.args_display,
        "--urls  http://localhost:5080  \"\"  \"local dev\""
    );
    assert_eq!(
        zeta.application_url.as_deref(),
        Some("http://localhost:5080")
    );
    assert!(zeta.launch_browser);
    assert_eq!(zeta.launch_url.as_deref(), Some("swagger"));
    assert_eq!(zeta.executable_path, None);
    assert_eq!(zeta.masked_env_count, 2);
    // Environment sorted by key and sensitive values masked.
    let env_keys: Vec<&str> = zeta.environment.iter().map(|e| e.key.as_str()).collect();
    assert_eq!(
        env_keys,
        vec![
            "API_KEY",
            "ASPNETCORE_ENVIRONMENT",
            "DATABASE_PASSWORD",
            "ZEBRA"
        ]
    );
    let api_key = zeta.environment.iter().find(|e| e.key == "API_KEY").unwrap();
    assert!(api_key.is_masked);
    assert_eq!(api_key.display_value, "••••••••••••");
    let db_pass = zeta
        .environment
        .iter()
        .find(|e| e.key == "DATABASE_PASSWORD")
        .unwrap();
    assert!(db_pass.is_masked);
    assert_eq!(db_pass.display_value, "••••••••••••");
    let aspnet = zeta
        .environment
        .iter()
        .find(|e| e.key == "ASPNETCORE_ENVIRONMENT")
        .unwrap();
    assert!(!aspnet.is_masked);
    assert_eq!(aspnet.display_value, "Development");
    assert_eq!(zeta.validation_error, None);
    // No raw secret anywhere in the report Debug output.
    let debug = format!("{report:?}");
    assert!(!debug.contains("super-secret"));
    assert!(!debug.contains("hunter2"));

    let alpha = &report.profiles[1];
    assert!(!alpha.is_default);
    assert_eq!(alpha.detail, "Project · Environment=Staging");
    assert_eq!(alpha.working_directory_display, ".");
    assert!(!alpha.launch_browser);
    assert_eq!(alpha.launch_url, None);

    let tool = &report.profiles[2];
    assert_eq!(tool.command_name, "Executable");
    assert_eq!(tool.detail, "Executable");
    assert_eq!(tool.executable_path.as_deref(), Some("tools/run.sh"));
    assert_eq!(tool.working_directory_display, ".");

    let resolved = resolve_launch_profile(&project, Some(&workspace), None).unwrap();
    assert_eq!(resolved.name, "Zeta");
    assert_eq!(
        resolved.working_directory,
        fs::canonicalize(workspace.join("sub")).unwrap()
    );
    // Raw unmasked env for child process only.
    let raw_env: std::collections::HashMap<_, _> = resolved.environment.iter().cloned().collect();
    assert_eq!(raw_env.get("API_KEY").map(String::as_str), Some("super-secret"));
    assert_eq!(
        raw_env.get("DATABASE_PASSWORD").map(String::as_str),
        Some("hunter2")
    );
    assert_eq!(
        raw_env.get("ASPNETCORE_ENVIRONMENT").map(String::as_str),
        Some("Development")
    );
    // Debug of ResolvedLaunchProfile must not leak secrets.
    let resolved_debug = format!("{resolved:?}");
    assert!(!resolved_debug.contains("super-secret"));
    assert!(!resolved_debug.contains("hunter2"));
    assert!(resolved_debug.contains("••••••••••••"));
    assert_eq!(resolved.summary, *zeta);

    let alpha_resolved =
        resolve_launch_profile(&project, Some(&workspace), Some("Alpha")).unwrap();
    assert_eq!(alpha_resolved.name, "Alpha");
    assert_eq!(alpha_resolved.summary.is_default, false);

    let tool_resolved =
        resolve_launch_profile(&project, Some(&workspace), Some("RunTool")).unwrap();
    assert_eq!(tool_resolved.command_name, "Executable");
    assert_eq!(
        tool_resolved.executable_path,
        Some(fs::canonicalize(workspace.join("tools/run.sh")).unwrap_or_else(|_| {
            let root = fs::canonicalize(&workspace).unwrap();
            root.join("tools/run.sh")
        }))
    );

    let _ = fs::remove_dir_all(&workspace);
}

#[test]
fn reports_environment_value_validation_error_and_ignores_other_profiles_when_resolving() {
    let workspace = temp_dir("env_invalid");
    let project = project_with_settings(
        &workspace,
        r#"{
  "profiles": {
    "Staging": {
      "commandName": "Project",
      "environmentVariables": {
        "ASPNETCORE_ENVIRONMENT": 123,
        "VALID": "yes"
      }
    },
    "Development": {
      "commandName": "Project",
      "applicationUrl": "http://localhost:5080"
    }
  }
}"#,
    );

    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert!(report.settings_file_exists);
    assert_eq!(report.errors.len(), 1);
    let error = &report.errors[0];
    assert_invalid_profile(
        error,
        Some("Staging"),
        "profiles.Staging.environmentVariables",
    );
    assert_eq!(error.invalid_value, "\"ASPNETCORE_ENVIRONMENT\": 123");
    assert_eq!(
        error.expected,
        "Expected a string value, but found a number."
    );
    assert_eq!(
        error.message,
        "Profile ‘Staging’ was not started. Fix this field before running."
    );

    // Both profiles kept in JSON order; invalid marked with validation_error.
    let names: Vec<&str> = report.profiles.iter().map(|p| p.name.as_str()).collect();
    assert_eq!(names, vec!["Staging", "Development"]);
    let staging = &report.profiles[0];
    assert!(!staging.is_default);
    assert_eq!(staging.validation_error.as_ref(), Some(error));
    let development = &report.profiles[1];
    assert!(development.is_default);
    assert_eq!(report.default_profile_name.as_deref(), Some("Development"));

    // Default resolution skips malformed first profile and picks first valid.
    let resolved = resolve_launch_profile(&project, Some(&workspace), None).unwrap();
    assert_eq!(resolved.name, "Development");

    // Explicitly selecting malformed profile fails.
    let err = resolve_launch_profile(&project, Some(&workspace), Some("Staging"))
        .expect_err("staging invalid");
    assert_eq!(&err, error);

    // Explicitly selecting valid profile succeeds even with unrelated errors.
    let dev = resolve_launch_profile(&project, Some(&workspace), Some("Development")).unwrap();
    assert_eq!(dev.name, "Development");

    let _ = fs::remove_dir_all(&workspace);
}

#[test]
fn validates_other_profile_fields_types_and_quotes() {
    let workspace = temp_dir("field_invalid");
    let project = project_with_settings(
        &workspace,
        r#"{
  "profiles": {
    "Args": {
      "commandName": "Project",
      "commandLineArgs": "--urls \"unterminated"
    },
    "NotObject": "nope",
    "BadCommand": {
      "commandName": 42
    },
    "BadWorking": {
      "workingDirectory": false
    }
  }
}"#,
    );

    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert!(report.profiles.iter().all(|p| !p.is_default));
    assert_eq!(report.default_profile_name, None);
    assert_eq!(report.errors.len(), 4);

    let find_err = |name: &str| {
        report
            .errors
            .iter()
            .find(|e| e.profile_name.as_deref() == Some(name))
            .unwrap_or_else(|| panic!("missing error for {name}"))
    };
    assert_invalid_profile(find_err("Args"), Some("Args"), "profiles.Args.commandLineArgs");
    assert_invalid_profile(find_err("NotObject"), Some("NotObject"), "profiles.NotObject");
    assert_invalid_profile(
        find_err("BadCommand"),
        Some("BadCommand"),
        "profiles.BadCommand.commandName",
    );
    assert_invalid_profile(
        find_err("BadWorking"),
        Some("BadWorking"),
        "profiles.BadWorking.workingDirectory",
    );
    assert!(find_err("BadCommand").expected.contains("string"));

    let resolved = resolve_launch_profile(&project, Some(&workspace), None)
        .expect_err("all invalid");
    assert!(resolved.field_path.starts_with("profiles."));

    let _ = fs::remove_dir_all(&workspace);
}

#[test]
fn reports_root_json_and_profiles_shape_errors() {
    let workspace = temp_dir("root_invalid");

    let project = project_with_settings(&workspace, "{ not json");
    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert!(report.settings_file_exists);
    assert_eq!(report.errors.len(), 1);
    assert_invalid_profile(&report.errors[0], None, "launchSettings.json");
    assert!(report.profiles.is_empty());
    assert_eq!(report.default_profile_name, None);
    let err = resolve_launch_profile(&project, Some(&workspace), None).expect_err("bad json");
    assert_eq!(err.field_path, "launchSettings.json");

    let project = project_with_settings(&workspace, "[]");
    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert_eq!(report.errors.len(), 1);
    assert_invalid_profile(&report.errors[0], None, "launchSettings.json");

    let project = project_with_settings(&workspace, r#"{"profiles": []}"#);
    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert_eq!(report.errors.len(), 1);
    assert_invalid_profile(&report.errors[0], None, "profiles");
    assert_eq!(report.profiles.len(), 0);

    let project = project_with_settings(&workspace, r#"{"profiles": null}"#);
    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert_eq!(report.errors.len(), 1);
    assert_invalid_profile(&report.errors[0], None, "profiles");

    // Oversized settings file is rejected with a root error.
    let huge = " ".repeat(1024 * 1024 + 1);
    let project = project_with_settings(&workspace, &huge);
    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert_eq!(report.errors.len(), 1);
    assert_invalid_profile(&report.errors[0], None, "launchSettings.json");

    let _ = fs::remove_dir_all(&workspace);
}

#[test]
fn empty_profiles_or_missing_profiles_key_have_no_default() {
    let workspace = temp_dir("empty_profiles");
    let project = project_with_settings(&workspace, r#"{"profiles": {}}"#);
    let report = inspect_launch_profiles(&project, Some(&workspace));
    assert!(report.settings_file_exists);
    assert!(report.errors.is_empty());
    assert!(report.profiles.is_empty());
    assert_eq!(report.default_profile_name, None);
    // Falling back to synthesized default when no profiles are declared.
    let resolved = resolve_launch_profile(&project, Some(&workspace), None).unwrap();
    assert_eq!(resolved.name, "Harbor.Api");

    let _ = fs::remove_dir_all(&workspace);
}


#[test]
fn resolves_launch_browser_and_launch_url_and_validates_their_types() {
    let workspace = temp_dir("browser_fields");
    let project = project_with_settings(
        &workspace,
        r#"{
  "profiles": {
    "Web": {
      "commandName": "Project",
      "applicationUrl": "https://localhost:7080;http://localhost:5080",
      "launchBrowser": true,
      "launchUrl": "/swagger/index.html"
    },
    "NoBrowser": {
      "commandName": "Project",
      "applicationUrl": "http://localhost:5080",
      "launchBrowser": false
    },
    "BadBrowser": {
      "commandName": "Project",
      "launchBrowser": "yes"
    },
    "BadUrl": {
      "commandName": "Project",
      "launchBrowser": true,
      "launchUrl": 42
    }
  }
}"#,
    );
    let report = inspect_launch_profiles(&project, Some(&workspace));
    let web = report
        .profiles
        .iter()
        .find(|profile| profile.name == "Web")
        .unwrap();
    assert!(web.launch_browser);
    assert_eq!(web.launch_url.as_deref(), Some("/swagger/index.html"));
    assert_eq!(
        web.application_url.as_deref(),
        Some("https://localhost:7080;http://localhost:5080")
    );
    assert!(web.validation_error.is_none());
    let no_browser = report
        .profiles
        .iter()
        .find(|profile| profile.name == "NoBrowser")
        .unwrap();
    assert!(!no_browser.launch_browser);
    assert_eq!(no_browser.launch_url, None);
    assert!(no_browser.validation_error.is_none());

    let bad_browser = report
        .errors
        .iter()
        .find(|error| error.profile_name.as_deref() == Some("BadBrowser"))
        .unwrap();
    assert_invalid_profile(
        bad_browser,
        Some("BadBrowser"),
        "profiles.BadBrowser.launchBrowser",
    );
    assert!(bad_browser.expected.contains("boolean"));
    let bad_url = report
        .errors
        .iter()
        .find(|error| error.profile_name.as_deref() == Some("BadUrl"))
        .unwrap();
    assert_invalid_profile(bad_url, Some("BadUrl"), "profiles.BadUrl.launchUrl");
    assert!(bad_url.expected.contains("string"));

    let resolved = resolve_launch_profile(&project, Some(&workspace), Some("Web")).unwrap();
    assert!(resolved.launch_browser);
    assert_eq!(resolved.launch_url.as_deref(), Some("/swagger/index.html"));
    assert_eq!(resolved.summary, *web);
    assert!(resolve_launch_profile(&project, Some(&workspace), Some("BadBrowser")).is_err());
    assert!(resolve_launch_profile(&project, Some(&workspace), Some("BadUrl")).is_err());

    let _ = fs::remove_dir_all(&workspace);
}
