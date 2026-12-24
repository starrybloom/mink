use mink_lsp::server_spec;

#[test]
fn resolves_supported_language_servers() {
    assert_eq!(server_spec("typescript").unwrap().command, "tsgo");
    assert_eq!(server_spec("ts").unwrap().command, "tsgo");
    assert_eq!(
        server_spec("csharp").unwrap().command,
        "Microsoft.CodeAnalysis.LanguageServer"
    );
    assert_eq!(
        server_spec("C#").unwrap().command,
        "Microsoft.CodeAnalysis.LanguageServer"
    );
    assert_eq!(server_spec("razor").unwrap().command, "rzls");
    assert_eq!(server_spec("markdown").unwrap().command, "marksman");
    assert_eq!(
        server_spec("sql").unwrap().command,
        "postgres-language-server"
    );
    assert_eq!(
        server_spec("pgsql").unwrap().command,
        "postgres-language-server"
    );
    assert_eq!(
        server_spec("psql").unwrap().command,
        "postgres-language-server"
    );
}

#[test]
fn typescript_uses_native_tsgo_without_nodejs() {
    let spec = server_spec("typescript").unwrap();
    assert_eq!(spec.command, "tsgo");
    assert_eq!(spec.args, &["--lsp", "--stdio"]);
    assert_ne!(spec.command, "typescript-language-server");
    for alias in ["ts", "tsx", "javascript", "js", "jsx"] {
        let alias_spec = server_spec(alias).unwrap();
        assert_eq!(alias_spec.command, "tsgo", "{alias}");
        assert_eq!(alias_spec.args, &["--lsp", "--stdio"], "{alias}");
    }
}

#[test]
fn sql_specs_use_backend_flags() {
    let postgres = server_spec("sql").unwrap();
    assert_eq!(postgres.language, "sql");
    assert_eq!(postgres.args, &["lsp-proxy"]);
}

#[test]
fn trims_and_lowercases_the_language_identifier() {
    assert_eq!(
        server_spec("  TypeScript  ").unwrap().language,
        "typescript"
    );
    assert_eq!(server_spec("  SQL  ").unwrap().language, "sql");
}

#[test]
fn returns_none_for_unknown_languages() {
    assert!(server_spec("cobol").is_none());
    assert!(server_spec("").is_none());
}
