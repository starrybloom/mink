use mink_lsp::server_spec;

#[test]
fn resolves_supported_language_servers() {
    assert_eq!(
        server_spec("typescript").unwrap().command,
        "typescript-language-server"
    );
    assert_eq!(
        server_spec("ts").unwrap().command,
        "typescript-language-server"
    );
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
}

#[test]
fn trims_and_lowercases_the_language_identifier() {
    assert_eq!(
        server_spec("  TypeScript  ").unwrap().language,
        "typescript"
    );
}

#[test]
fn returns_none_for_unknown_languages() {
    assert!(server_spec("cobol").is_none());
    assert!(server_spec("").is_none());
}
