use mink_lsp::spelling::{DICTIONARY, MISSPELLINGS, SpellingDiagnostic, check_spelling};
use std::time::{Duration, Instant};

fn words(diagnostics: &[SpellingDiagnostic]) -> Vec<&str> {
    diagnostics.iter().map(|d| d.word.as_str()).collect()
}

fn suggestions(diagnostics: &[SpellingDiagnostic]) -> Vec<Option<&str>> {
    diagnostics
        .iter()
        .map(|d| d.suggestion.as_deref())
        .collect()
}

#[test]
fn dictionary_is_strictly_sorted_compact_and_contains_core_vocabulary() {
    assert!(
        DICTIONARY.len() >= 1200,
        "dictionary has only {} words",
        DICTIONARY.len()
    );
    for word in DICTIONARY {
        assert!(!word.is_empty(), "empty dictionary entry");
        assert!(
            word.chars().all(|c| c.is_ascii_lowercase() || c == '\''),
            "dictionary entry must be lowercase ASCII: {word:?}"
        );
    }
    for pair in DICTIONARY.windows(2) {
        assert!(
            pair[0] < pair[1],
            "dictionary not strictly sorted / duplicate: {:?} >= {:?}",
            pair[0],
            pair[1]
        );
    }
    for required in [
        "the",
        "receive",
        "separate",
        "occurred",
        "definitely",
        "until",
        "reference",
        "success",
        "failure",
        "existence",
        "parameter",
        "responsibility",
        "independent",
        "configuration",
        "diagnostic",
        "environment",
        "available",
        "function",
        "variable",
        "component",
        "element",
        "document",
        "provider",
        "workspace",
        "session",
        "diagnostics",
        "typescript",
        "yaml",
        "json",
        "completion",
        "navigation",
    ] {
        assert!(
            DICTIONARY.binary_search(&required).is_ok(),
            "dictionary is missing {required:?}"
        );
    }
}

#[test]
fn misspellings_are_sorted_and_cover_curated_words() {
    assert!(MISSPELLINGS.len() >= 40, "{}", MISSPELLINGS.len());
    for pair in MISSPELLINGS.windows(2) {
        assert!(
            pair[0].0 < pair[1].0,
            "misspellings not sorted / duplicate: {:?} >= {:?}",
            pair[0].0,
            pair[1].0
        );
    }
    for required in [
        ("recieve", "receive"),
        ("seperate", "separate"),
        ("occured", "occurred"),
        ("definately", "definitely"),
        ("teh", "the"),
        ("untill", "until"),
        ("referance", "reference"),
        ("sucess", "success"),
        ("faliure", "failure"),
        ("existance", "existence"),
        ("paramter", "parameter"),
        ("responsiblity", "responsibility"),
        ("independant", "independent"),
        ("configuraton", "configuration"),
        ("diagostic", "diagnostic"),
        ("enviroment", "environment"),
        ("availible", "available"),
    ] {
        let found = MISSPELLINGS
            .binary_search_by_key(&required.0, |entry| entry.0)
            .ok()
            .map(|index| MISSPELLINGS[index].1);
        assert_eq!(found, Some(required.1), "missing {}", required.0);
    }
}

#[test]
fn reports_curated_misspellings_with_suggestions_and_messages() {
    let text = "recieve seperate occured definately teh untill referance sucess faliure existance paramter responsiblity independant configuraton diagostic enviroment availible";
    let diagnostics = check_spelling(text, "plaintext", &[]);
    assert_eq!(diagnostics.len(), 17, "{diagnostics:?}");
    assert_eq!(
        words(&diagnostics),
        vec![
            "recieve",
            "seperate",
            "occured",
            "definately",
            "teh",
            "untill",
            "referance",
            "sucess",
            "faliure",
            "existance",
            "paramter",
            "responsiblity",
            "independant",
            "configuraton",
            "diagostic",
            "enviroment",
            "availible",
        ]
    );
    assert_eq!(
        suggestions(&diagnostics),
        vec![
            Some("receive"),
            Some("separate"),
            Some("occurred"),
            Some("definitely"),
            Some("the"),
            Some("until"),
            Some("reference"),
            Some("success"),
            Some("failure"),
            Some("existence"),
            Some("parameter"),
            Some("responsibility"),
            Some("independent"),
            Some("configuration"),
            Some("diagnostic"),
            Some("environment"),
            Some("available"),
        ]
    );
    let first = &diagnostics[0];
    assert_eq!(first.code, "SPELL");
    assert_eq!(first.source, "Spelling");
    assert_eq!(first.severity, "info");
    assert_eq!(first.word, "recieve");
    assert_eq!(
        first.message,
        "Unknown word 'recieve'. Did you mean 'receive'?"
    );
    assert_eq!(first.start_line, 1);
    assert_eq!(first.start_column, 1);
    assert_eq!(first.end_line, 1);
    assert_eq!(first.end_column, 8);
}

#[test]
fn suggestion_case_matches_original_word_case() {
    let diagnostics = check_spelling("Recieve seperate Seperate", "plaintext", &[]);
    assert_eq!(words(&diagnostics), vec!["Recieve", "seperate", "Seperate"]);
    assert_eq!(
        suggestions(&diagnostics),
        vec![Some("Receive"), Some("separate"), Some("Separate")]
    );
    assert_eq!(diagnostics[0].word, "Recieve");
    assert_eq!(
        diagnostics[0].message,
        "Unknown word 'Recieve'. Did you mean 'Receive'?"
    );
    assert_eq!(diagnostics[2].start_column, 18);
    assert_eq!(diagnostics[2].end_column, 26);

    // All-caps acronym-like tokens are skipped, not flagged.
    assert!(check_spelling("SEPERATE HTTP JSON UTF API SDK SQL TEH", "plaintext", &[]).is_empty());
}

#[test]
fn ranges_are_exact_one_based_utf16_columns() {
    let text = "Hi 😀 recieve\ncafé seperate\n";
    let diagnostics = check_spelling(text, "plaintext", &[]);
    assert_eq!(words(&diagnostics), vec!["recieve", "seperate"]);

    assert_eq!(diagnostics[0].start_line, 1);
    assert_eq!(diagnostics[0].start_column, 7);
    assert_eq!(diagnostics[0].end_line, 1);
    assert_eq!(diagnostics[0].end_column, 14);

    assert_eq!(diagnostics[1].start_line, 2);
    assert_eq!(diagnostics[1].start_column, 6);
    assert_eq!(diagnostics[1].end_line, 2);
    assert_eq!(diagnostics[1].end_column, 14);
}

#[test]
fn markdown_skips_fenced_code_inline_code_and_urls() {
    let markdown = "# Recieve heading\n\nThis `recieve` and ``seperate`` stay hidden.\n\n```rust\nlet recieve = \"seperate\";\n```\n\n[recieve](https://example.com/seperate) and <https://example.com/occured>\n\n~~~~\navailible\n~~~~\n\ndefinately\n";
    let diagnostics = check_spelling(markdown, "markdown", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["Recieve", "recieve", "definately"],
        "{diagnostics:?}"
    );
    assert_eq!(
        suggestions(&diagnostics),
        vec![Some("Receive"), Some("receive"), Some("definitely")]
    );
    assert_eq!(diagnostics[0].start_line, 1);
    assert_eq!(diagnostics[0].start_column, 3);
    assert_eq!(diagnostics[0].end_line, 1);
    assert_eq!(diagnostics[0].end_column, 10);
    assert_eq!(diagnostics[2].start_line, 15);
}

#[test]
fn markdown_fences_match_char_and_length() {
    // A four-backtick fence contains a three-backtick line; neither closes it.
    let markdown =
        "````md\n```\nrecieve\n```\n````\n\n~~~~\n`still code` seperate\n~~~~\n\noccured\n";
    let diagnostics = check_spelling(markdown, "mdx", &[]);
    assert_eq!(words(&diagnostics), vec!["occured"]);
}

#[test]
fn code_languages_scan_only_comments_and_strings() {
    let csharp = r#"
public class Recieve
{
    // This is teh comment about definately something.
    /* block occured here */
    string value = "seperate value";
    int availible = 1;
    char ch = 'x';
}
"#;
    let diagnostics = check_spelling(csharp, "csharp", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["teh", "definately", "occured", "seperate"],
        "{diagnostics:?}"
    );

    let rust =
        "fn foo<'a>(value: &'a str) -> &'a str {\n    // teh lifetime\n    \"seperate\"\n}\n";
    let diagnostics = check_spelling(rust, "rust", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["teh", "seperate"],
        "{diagnostics:?}"
    );

    let typescript =
        "// teh script\nconst value: string = `recieve ${value}`;\nconst other = 'seperate';\n";
    let diagnostics = check_spelling(typescript, "typescript", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["teh", "recieve", "seperate"],
        "{diagnostics:?}"
    );

    let yaml = "# recieve comment\nkey: availible\nname: \"seperate\"\n";
    let diagnostics = check_spelling(yaml, "yaml", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["recieve", "seperate"],
        "{diagnostics:?}"
    );

    let sql = "-- teh query\nSELECT 'seperate' FROM availible;\n";
    let diagnostics = check_spelling(sql, "sql", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["teh", "seperate"],
        "{diagnostics:?}"
    );

    let html = "<!-- occured comment -->\n<p title=\"definately\">recieve</p>\n";
    let diagnostics = check_spelling(html, "html", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["occured", "definately"],
        "{diagnostics:?}"
    );

    let razor =
        "@* recieve comment *@\n<p>availible</p>\n@{\n // teh code\n var x = \"seperate\";\n}\n";
    let diagnostics = check_spelling(razor, "razor", &[]);
    assert_eq!(
        words(&diagnostics),
        vec!["recieve", "teh", "seperate"],
        "{diagnostics:?}"
    );
}

#[test]
fn skips_urls_paths_emails_escapes_hex_placeholders_and_code_tokens() {
    let text = r#"https://example.com/recieve http://example.com/seperate www.example.com/occured src/main/seperate.rs C:\Users\occured\file.txt user@example.com \n \t \r \\ \" \u0041 0xDEADBEEF 12345 1e9 {0} %s %d $1 ${name} HTTP JSON UTF API SDK SQL TEH recieve_value recieve2 recieveValue my_var Name2 a I to is ok"#;
    let diagnostics = check_spelling(text, "plaintext", &[]);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");

    // Tokens that look like normal prose after the skipped material still get checked.
    let mixed = "https://example.com/recieve then recieve";
    let diagnostics = check_spelling(mixed, "plaintext", &[]);
    assert_eq!(words(&diagnostics), vec!["recieve"]);
}

#[test]
fn custom_words_are_case_insensitive_and_do_not_hide_other_errors() {
    let custom = vec![
        "RECieve".to_owned(),
        "MinkZinvok".to_owned(),
        "CustomWord".to_owned(),
    ];
    let diagnostics = check_spelling(
        "recieve minkzinvok customword unknownword",
        "plaintext",
        &custom,
    );
    assert_eq!(words(&diagnostics), vec!["unknownword"]);
}

#[test]
fn normal_csharp_typescript_and_markdown_samples_have_no_false_positives() {
    let csharp =
        "// Restore the previous session when the workspace opens.\npublic class Config { }\n";
    assert!(
        check_spelling(csharp, "csharp", &[]).is_empty(),
        "{:?}",
        check_spelling(csharp, "csharp", &[])
    );

    let typescript = "const message = \"The request completed successfully. Please check the configuration.\";\n// Each provider handles diagnostics independently.\n";
    assert!(
        check_spelling(typescript, "typescript", &[]).is_empty(),
        "{:?}",
        check_spelling(typescript, "typescript", &[])
    );

    let markdown = "# Configuration overview\n\nThis document explains the available options and how each provider handles diagnostics.\n\nRun `dotnet build` and read the [guide](https://example.com/docs/guide).\n";
    assert!(
        check_spelling(markdown, "markdown", &[]).is_empty(),
        "{:?}",
        check_spelling(markdown, "markdown", &[])
    );

    let contractions =
        "It's fine; don't worry, they've already read the user's guide and we're ready.";
    assert!(
        check_spelling(contractions, "plaintext", &[]).is_empty(),
        "{:?}",
        check_spelling(contractions, "plaintext", &[])
    );
}

#[test]
fn falls_back_to_edit_distance_suggestions_or_none() {
    let diagnostics = check_spelling("elemnt", "plaintext", &[]);
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].word, "elemnt");
    assert_eq!(diagnostics[0].suggestion.as_deref(), Some("element"));
    assert_eq!(
        diagnostics[0].message,
        "Unknown word 'elemnt'. Did you mean 'element'?"
    );
    assert_eq!(diagnostics[0].start_column, 1);
    assert_eq!(diagnostics[0].end_column, 7);

    let diagnostics = check_spelling("Elemnt", "plaintext", &[]);
    assert_eq!(diagnostics[0].suggestion.as_deref(), Some("Element"));

    let diagnostics = check_spelling("zzzzqqqq", "plaintext", &[]);
    assert_eq!(diagnostics.len(), 1);
    assert_eq!(diagnostics[0].suggestion, None);
    assert_eq!(diagnostics[0].message, "Unknown word 'zzzzqqqq'.");
}

#[test]
fn large_input_scans_single_pass_within_budget() {
    let sentence = "The configured provider reports diagnostics for the selected document and handles the request quickly. ";
    let repeats = (100 * 1024) / sentence.len() + 1;
    let text = sentence.repeat(repeats);
    assert!(text.len() >= 100 * 1024);

    let started = Instant::now();
    let diagnostics = check_spelling(&text, "markdown", &[]);
    let elapsed = started.elapsed();
    assert!(diagnostics.is_empty(), "{}", diagnostics.len());
    assert!(
        elapsed < Duration::from_secs(2),
        "100 KB spelling check took {elapsed:?}"
    );
}

#[test]
fn exported_check_spelling_supports_uniffi_signature() {
    let diagnostics = mink_lsp::check_spelling(
        "Recieve the configured value".to_owned(),
        "plaintext".to_owned(),
        vec!["configured".to_owned()],
    );
    assert_eq!(diagnostics.len(), 1);
    assert_eq!(diagnostics[0].word, "Recieve");
    assert_eq!(diagnostics[0].suggestion.as_deref(), Some("Receive"));
}

#[test]
fn lsp_language_identifiers_scan_only_comments_and_strings() {
    let tsx = "const recieve = 1; // seperate value\n";
    let tsx_findings = check_spelling(tsx, "typescriptreact", &[]);
    assert_eq!(tsx_findings.len(), 1);
    assert_eq!(tsx_findings[0].word, "seperate");

    let jsx = "const occurence = 2; // definately ok\n";
    let jsx_findings = check_spelling(jsx, "javascriptreact", &[]);
    assert_eq!(jsx_findings.len(), 1);
    assert_eq!(jsx_findings[0].word, "definately");

    let shell = "recieve_var=1\n# seperate comment\n";
    let shell_findings = check_spelling(shell, "shellscript", &[]);
    assert_eq!(shell_findings.len(), 1);
    assert_eq!(shell_findings[0].word, "seperate");
}
