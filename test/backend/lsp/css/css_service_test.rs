use std::time::{Duration, Instant};

use mink_lsp::csharp::CompletionResult;
use mink_lsp::csharp::completion::TextEdit;
use mink_lsp::csharp::requests::{Position, Range};
use mink_lsp::css::mdn_data::{
    CSS_AT_RULES, CSS_PROPERTIES, CSS_PSEUDO_CLASSES, CSS_PSEUDO_ELEMENTS, property,
};
use mink_lsp::css::{CssDialect, CssLanguageService};

fn at(line: u32, character: u32) -> Position {
    Position::new(line, character)
}

fn range(sl: u32, sc: u32, el: u32, ec: u32) -> Range {
    Range::new(at(sl, sc), at(el, ec))
}

fn byte_offset(text: &str, position: Position) -> usize {
    let mut line_start = 0usize;
    let mut current_line = 0u32;
    let bytes = text.as_bytes();
    let mut index = 0usize;
    while current_line < position.line && index < bytes.len() {
        match bytes[index] {
            b'\r' => {
                index += if bytes.get(index + 1) == Some(&b'\n') {
                    2
                } else {
                    1
                };
                current_line += 1;
                line_start = index;
            }
            b'\n' => {
                index += 1;
                current_line += 1;
                line_start = index;
            }
            _ => index += 1,
        }
    }
    let line_end = text[line_start..]
        .find(['\r', '\n'])
        .map(|offset| line_start + offset)
        .unwrap_or(text.len());
    let line_text = &text[line_start..line_end];
    let mut units = 0u32;
    for (byte, ch) in line_text.char_indices() {
        if units >= position.character {
            return line_start + byte;
        }
        units += ch.len_utf16() as u32;
    }
    line_start + line_text.len()
}

fn apply_edits(text: &str, edits: &[TextEdit]) -> String {
    let mut ordered: Vec<&TextEdit> = edits.iter().collect();
    ordered
        .sort_by_key(|edit| std::cmp::Reverse((edit.range.start.line, edit.range.start.character)));
    let mut result = text.to_string();
    for edit in ordered {
        let start = byte_offset(text, edit.range.start);
        let end = byte_offset(text, edit.range.end);
        assert!(
            start <= end && end <= result.len(),
            "invalid edit range {:?} in {:?}",
            edit.range,
            text
        );
        result.replace_range(start..end, &edit.new_text);
    }
    result
}

fn labels(result: &CompletionResult) -> Vec<&str> {
    result
        .items
        .iter()
        .map(|item| item.label.as_str())
        .collect()
}

fn find<'a>(result: &'a CompletionResult, label: &str) -> &'a mink_lsp::csharp::CompletionItem {
    result
        .items
        .iter()
        .find(|item| item.label == label)
        .unwrap_or_else(|| {
            panic!(
                "completion item {label:?} not found in {:?}",
                labels(result)
            )
        })
}

#[test]
fn mdn_tables_are_sorted_compact_and_comprehensive() {
    assert!(
        CSS_PROPERTIES.len() >= 150,
        "only {} CSS properties",
        CSS_PROPERTIES.len()
    );
    for pair in CSS_PROPERTIES.windows(2) {
        assert!(
            pair[0].name < pair[1].name,
            "properties not strictly sorted: {:?} >= {:?}",
            pair[0].name,
            pair[1].name
        );
    }
    for property in CSS_PROPERTIES {
        assert!(!property.name.is_empty());
        assert!(
            property
                .name
                .chars()
                .all(|ch| ch.is_ascii_lowercase() || ch == '-' || ch.is_ascii_digit()),
            "unexpected property name {:?}",
            property.name
        );
        assert!(
            !property.syntax.is_empty(),
            "{} has empty syntax",
            property.name
        );
        assert!(
            !property.description.is_empty(),
            "{} has empty description",
            property.name
        );
        for pair in property.values.windows(2) {
            assert!(
                pair[0] < pair[1],
                "{} values not strictly sorted: {:?} >= {:?}",
                property.name,
                pair[0],
                pair[1]
            );
        }
    }

    for pair in CSS_PSEUDO_CLASSES.windows(2) {
        assert!(
            pair[0].name < pair[1].name,
            "pseudo-classes not sorted: {:?} >= {:?}",
            pair[0].name,
            pair[1].name
        );
    }
    for pair in CSS_PSEUDO_ELEMENTS.windows(2) {
        assert!(
            pair[0].name < pair[1].name,
            "pseudo-elements not sorted: {:?} >= {:?}",
            pair[0].name,
            pair[1].name
        );
    }
    for pair in CSS_AT_RULES.windows(2) {
        assert!(
            pair[0].name < pair[1].name,
            "at-rules not sorted: {:?} >= {:?}",
            pair[0].name,
            pair[1].name
        );
    }

    for name in [
        "align-items",
        "animation",
        "background-color",
        "border-radius",
        "box-shadow",
        "color",
        "cursor",
        "display",
        "flex",
        "font-size",
        "gap",
        "grid-template-columns",
        "height",
        "justify-content",
        "margin",
        "opacity",
        "overflow",
        "padding",
        "position",
        "transition",
        "transform",
        "width",
        "z-index",
    ] {
        let info = property(name).unwrap_or_else(|| panic!("missing property {name}"));
        assert_eq!(info.name, name);
    }
    let display = property("display").unwrap();
    for value in ["block", "flex", "grid", "inline", "none"] {
        assert!(display.values.contains(&value), "display missing {value}");
    }
    let position_property = property("position").unwrap();
    for value in ["absolute", "fixed", "relative", "static", "sticky"] {
        assert!(
            position_property.values.contains(&value),
            "position missing {value}"
        );
    }

    for pseudo in [
        "active",
        "checked",
        "disabled",
        "first-child",
        "focus",
        "hover",
        "not",
        "root",
    ] {
        assert!(
            CSS_PSEUDO_CLASSES.iter().any(|item| item.name == pseudo),
            "missing pseudo-class {pseudo}"
        );
    }
    for pseudo in ["after", "before", "first-line", "placeholder", "selection"] {
        assert!(
            CSS_PSEUDO_ELEMENTS.iter().any(|item| item.name == pseudo),
            "missing pseudo-element {pseudo}"
        );
    }
    for at_rule in [
        "container",
        "font-face",
        "import",
        "keyframes",
        "layer",
        "media",
        "supports",
    ] {
        assert!(
            CSS_AT_RULES.iter().any(|item| item.name == at_rule),
            "missing at-rule {at_rule}"
        );
    }
}

#[test]
fn css_diagnostics_report_syntax_unknown_property_and_lint_warnings() {
    let service = CssLanguageService::new();

    let valid = service.diagnostics("styles.css", "a { color: red; }", CssDialect::Css);
    assert!(valid.is_empty(), "{valid:?}");

    let syntax = service.diagnostics("styles.css", "a { color: red", CssDialect::Css);
    assert!(!syntax.is_empty());
    assert!(
        syntax
            .iter()
            .any(|item| item.severity == "error" && !item.message.is_empty()),
        "{syntax:?}"
    );

    let unknown = service.diagnostics("styles.css", "a { colr: blue; }", CssDialect::Css);
    let property_diagnostic = unknown
        .iter()
        .find(|item| item.code.contains("noUnknownProperty"))
        .unwrap_or_else(|| panic!("missing noUnknownProperty in {unknown:?}"));
    assert_eq!(property_diagnostic.severity, "error");
    assert_eq!(
        (
            property_diagnostic.start_line,
            property_diagnostic.start_column,
            property_diagnostic.end_line,
            property_diagnostic.end_column
        ),
        (0, 4, 0, 8)
    );

    let pseudo = service.diagnostics("styles.css", "a:unknown { color: red; }", CssDialect::Css);
    assert!(
        pseudo
            .iter()
            .any(|item| item.code.contains("noUnknownPseudoClass")),
        "{pseudo:?}"
    );

    let empty_block = service.diagnostics("styles.css", "a {}", CssDialect::Css);
    let warning = empty_block
        .iter()
        .find(|item| item.code.contains("noEmptyBlock"))
        .unwrap_or_else(|| panic!("missing noEmptyBlock in {empty_block:?}"));
    assert_eq!(warning.severity, "warning");
}

#[test]
fn css_diagnostics_use_utf16_columns_with_emoji() {
    let service = CssLanguageService::new();
    let diagnostics = service.diagnostics(
        "emoji.css",
        "a { content: \"😀\"; colr: blue; }",
        CssDialect::Css,
    );
    let diagnostic = diagnostics
        .iter()
        .find(|item| item.code.contains("noUnknownProperty"))
        .unwrap_or_else(|| panic!("missing noUnknownProperty in {diagnostics:?}"));
    assert_eq!(
        (
            diagnostic.start_line,
            diagnostic.start_column,
            diagnostic.end_line,
            diagnostic.end_column
        ),
        (0, 19, 0, 23)
    );
}

#[test]
fn scss_parses_variables_nesting_and_line_comments_without_false_errors() {
    let service = CssLanguageService::new();
    let scss = "$brand: red;\n@mixin flex($gap: 4px) {\n  display: flex;\n  gap: $gap;\n}\n.card {\n  @include flex(8px);\n  color: $brand;\n  &:hover {\n    opacity: 0.9;\n  }\n}\n";
    let diagnostics = service.diagnostics("styles.scss", scss, CssDialect::Scss);
    assert!(diagnostics.is_empty(), "{diagnostics:?}");

    let nested_comments = "// line comment\n.a {\n  color: red;\n}\n";
    let scss_diagnostics = service.diagnostics("styles.scss", nested_comments, CssDialect::Scss);
    assert!(scss_diagnostics.is_empty(), "{scss_diagnostics:?}");
    let css_diagnostics = service.diagnostics("styles.css", nested_comments, CssDialect::Css);
    assert!(!css_diagnostics.is_empty(), "CSS should reject // comments");
}

#[test]
fn css_formats_document_and_range_and_skips_on_syntax_errors() {
    let service = CssLanguageService::new();

    let unformatted = "a{color:red;margin:0  4px}";
    let edits = service.format_document("styles.css", unformatted, CssDialect::Css, 2, true);
    assert!(!edits.is_empty());
    assert_eq!(
        apply_edits(unformatted, &edits),
        "a {\n  color: red;\n  margin: 0 4px;\n}\n"
    );

    let formatted = "a {\n  color: red;\n}\n";
    assert!(
        service
            .format_document("styles.css", formatted, CssDialect::Css, 2, true)
            .is_empty()
    );

    let range_doc = "a { color: red; }\n.b{color:blue}\n.c { margin: 0; }";
    let range_edits = service.format_range(
        "styles.css",
        range_doc,
        range(1, 0, 1, 15),
        CssDialect::Css,
        2,
        true,
    );
    assert!(!range_edits.is_empty());
    let ranged = apply_edits(range_doc, &range_edits);
    assert!(ranged.starts_with("a { color: red; }\n"), "{ranged:?}");
    assert!(ranged.ends_with("\n.c { margin: 0; }"), "{ranged:?}");
    assert!(ranged.contains(".b {\n  color: blue;\n}"), "{ranged:?}");

    let broken = "a { color: red";
    assert!(
        service
            .format_document("styles.css", broken, CssDialect::Css, 2, true)
            .is_empty()
    );
    assert!(
        service
            .format_range(
                "styles.css",
                broken,
                range(0, 0, 0, 5),
                CssDialect::Css,
                2,
                true
            )
            .is_empty()
    );

    let scss = "$c:red;.a{color:$c;&:hover{opacity:.5}}";
    let scss_edits = service.format_document("styles.scss", scss, CssDialect::Scss, 2, true);
    let formatted_scss = apply_edits(scss, &scss_edits);
    assert!(formatted_scss.contains("$c: red;"), "{formatted_scss:?}");
    assert!(formatted_scss.contains("&:hover {"), "{formatted_scss:?}");

    let emoji = "a{content:\"😀\";color:red}";
    let emoji_edits = service.format_document("emoji.css", emoji, CssDialect::Css, 2, true);
    let edit = emoji_edits
        .iter()
        .find(|edit| edit.range.start == at(0, 0))
        .unwrap_or_else(|| panic!("no full document edit in {emoji_edits:?}"));
    // 25 UTF-16 code units, not 27 UTF-8 bytes.
    assert_eq!(edit.range.end, at(0, 25));
    assert!(edit.new_text.contains("\"😀\""));
}

#[test]
fn css_code_actions_extract_and_resolve_safe_biome_fixes() {
    let service = CssLanguageService::new();
    let text = "a::after { content: \"\\z\"; }\n.b { color: red; }";

    let actions = service.code_actions("styles.css", text, range(0, 0, 0, 27), CssDialect::Css);
    let action = actions
        .iter()
        .find(|action| action.title.contains("Unescape"))
        .unwrap_or_else(|| panic!("missing unescape action in {actions:?}"));
    assert_eq!(action.description, "quickfix");
    assert!(!action.payload.is_empty());

    let edits = service.resolve_code_action_edits(
        "styles.css",
        text,
        range(0, 0, 0, 27),
        CssDialect::Css,
        &action.payload,
    );
    assert!(!edits.is_empty());
    let resolved = apply_edits(text, &edits);
    assert!(
        resolved.starts_with("a::after { content: \"z\"; }"),
        "{resolved:?}"
    );
    assert!(resolved.ends_with("\n.b { color: red; }"), "{resolved:?}");

    let outside = service.code_actions("styles.css", text, range(1, 0, 1, 18), CssDialect::Css);
    assert!(outside.is_empty(), "{outside:?}");

    assert!(
        service
            .resolve_code_action_edits(
                "styles.css",
                text,
                range(0, 0, 0, 27),
                CssDialect::Css,
                "not-json",
            )
            .is_empty()
    );
}

#[test]
fn custom_properties_support_definition_references_and_rename_across_files() {
    let service = CssLanguageService::new();
    let a_text = ":root {\n  --brand: #ff0000;\n}\n.card {\n  color: var(--brand);\n  border-color: var(--brand, #000);\n}\n";
    let b_text = ".button {\n  background: var(--brand);\n}\n";
    let documents = vec![
        ("a.css".to_string(), a_text.to_string()),
        ("b.css".to_string(), b_text.to_string()),
    ];

    let definition = service
        .find_custom_property_definition(&documents, "a.css", a_text, at(4, 15))
        .expect("definition of --brand");
    assert_eq!(definition.0, "a.css");
    assert_eq!(definition.1, range(1, 2, 1, 9));

    let from_definition = service
        .find_custom_property_definition(&documents, "a.css", a_text, at(1, 4))
        .expect("definition from declaration");
    assert_eq!(from_definition.0, "a.css");
    assert_eq!(from_definition.1, range(1, 2, 1, 9));

    let references =
        service.find_custom_property_references(&documents, "a.css", a_text, at(4, 15));
    assert_eq!(
        references,
        vec![
            ("a.css".to_string(), range(4, 13, 4, 20)),
            ("a.css".to_string(), range(5, 20, 5, 27)),
            ("b.css".to_string(), range(1, 18, 1, 25)),
        ]
    );

    let renamed =
        service.rename_custom_property(&documents, "a.css", a_text, at(4, 15), "--accent");
    assert_eq!(renamed.len(), 2, "{renamed:?}");
    assert_eq!(renamed[0].0, "a.css");
    assert_eq!(renamed[0].1.len(), 3);
    assert_eq!(renamed[1].0, "b.css");
    assert_eq!(renamed[1].1.len(), 1);
    let new_a = apply_edits(a_text, &renamed[0].1);
    let new_b = apply_edits(b_text, &renamed[1].1);
    assert_eq!(
        new_a,
        ":root {\n  --accent: #ff0000;\n}\n.card {\n  color: var(--accent);\n  border-color: var(--accent, #000);\n}\n"
    );
    assert_eq!(new_b, ".button {\n  background: var(--accent);\n}\n");

    let normalized =
        service.rename_custom_property(&documents, "a.css", a_text, at(1, 4), "accent");
    assert_eq!(normalized[0].1[0].new_text, "--accent");

    let invalid = service.rename_custom_property(&documents, "a.css", a_text, at(4, 15), "");
    assert!(invalid.is_empty());
    assert!(
        service
            .find_custom_property_definition(&documents, "a.css", a_text, at(0, 1))
            .is_none()
    );
}

#[test]
fn custom_property_ranges_account_for_utf16_across_emoji() {
    let service = CssLanguageService::new();
    let text = "a { content: \"😀\"; --brand: red; color: var(--brand); }";
    let definition = service
        .find_custom_property_definition(&[], "a.css", text, at(0, 21))
        .expect("definition");
    assert_eq!(definition.0, "a.css");
    assert_eq!(definition.1, range(0, 19, 0, 26));

    let references = service.find_custom_property_references(&[], "a.css", text, at(0, 21));
    assert_eq!(references, vec![("a.css".to_string(), range(0, 44, 0, 51))]);
}

#[test]
fn completion_is_context_aware_for_properties_values_pseudos_at_rules_and_custom_properties() {
    let service = CssLanguageService::new();

    let properties = service.completion("styles.css", "a {\n  \n}", at(1, 2), CssDialect::Css, &[]);
    assert!(
        properties.items.len() >= 150,
        "{} items",
        properties.items.len()
    );
    assert!(labels(&properties).contains(&"display"));
    assert!(labels(&properties).contains(&"color"));
    assert!(labels(&properties).contains(&"background-color"));

    let prefixed = service.completion(
        "styles.css",
        "a {\n  dis\n}",
        at(1, 5),
        CssDialect::Css,
        &[],
    );
    let display = find(&prefixed, "display");
    assert_eq!(display.replacement_range, range(1, 2, 1, 5));
    assert_eq!(display.insert_text, "display");
    assert!(display.documentation.is_some());
    assert!(!labels(&prefixed).contains(&"color"));

    let values = service.completion(
        "styles.css",
        "a {\n  display: fl\n}",
        at(1, 13),
        CssDialect::Css,
        &[],
    );
    let flex = find(&values, "flex");
    assert_eq!(flex.replacement_range, range(1, 11, 1, 13));
    assert_eq!(flex.insert_text, "flex");
    assert!(flex.documentation.is_some());

    let positioned = service.completion(
        "styles.css",
        "a {\n  position: ab\n}",
        at(1, 14),
        CssDialect::Css,
        &[],
    );
    assert!(labels(&positioned).contains(&"absolute"));
    assert!(!labels(&positioned).contains(&"static"));

    let globals = service.completion(
        "styles.css",
        "a {\n  display: in\n}",
        at(1, 13),
        CssDialect::Css,
        &[],
    );
    assert!(labels(&globals).contains(&"inherit"));
    assert!(labels(&globals).contains(&"initial"));
    assert!(labels(&globals).contains(&"inline"));

    let custom = service.completion(
        "styles.css",
        ":root { --brand: red; }\n.a { color: var(--",
        at(1, 18),
        CssDialect::Css,
        &[":root { --workspace-color: blue; }"],
    );
    let brand = find(&custom, "--brand");
    assert_eq!(brand.replacement_range, range(1, 16, 1, 18));
    assert_eq!(brand.insert_text, "--brand");
    assert!(labels(&custom).contains(&"--workspace-color"));

    let property_custom = service.completion(
        "styles.css",
        ":root { --brand: red; }\n.a {\n  --\n}",
        at(2, 4),
        CssDialect::Css,
        &[],
    );
    assert!(labels(&property_custom).contains(&"--brand"));

    let pseudo_class = service.completion("styles.css", "a:hov", at(0, 5), CssDialect::Css, &[]);
    let hover = find(&pseudo_class, "hover");
    assert_eq!(hover.replacement_range, range(0, 2, 0, 5));

    let pseudo_element = service.completion("styles.css", "a::bef", at(0, 6), CssDialect::Css, &[]);
    let before = find(&pseudo_element, "before");
    assert_eq!(before.replacement_range, range(0, 3, 0, 6));

    let at_rules = service.completion("styles.css", "@med", at(0, 4), CssDialect::Css, &[]);
    let media = find(&at_rules, "@media");
    assert_eq!(media.replacement_range, range(0, 0, 0, 4));
    assert_eq!(media.insert_text, "@media");

    let less = service.completion(
        "styles.less",
        ".a {\n  dis\n}",
        at(1, 5),
        CssDialect::Less,
        &[],
    );
    assert!(labels(&less).contains(&"display"));
}

#[test]
fn hover_documents_properties_values_pseudos_at_rules_and_custom_properties() {
    let service = CssLanguageService::new();

    let property_hover = service.hover(
        "styles.css",
        "a {\n  display: flex;\n}",
        at(1, 4),
        CssDialect::Css,
    );
    assert_eq!(property_hover.range, Some(range(1, 2, 1, 9)));
    let contents = property_hover.contents.to_ascii_lowercase();
    assert!(
        contents.contains("display"),
        "{:?}",
        property_hover.contents
    );
    assert!(contents.contains("flex"), "{:?}", property_hover.contents);

    let value_hover = service.hover(
        "styles.css",
        "a {\n  display: flex;\n}",
        at(1, 13),
        CssDialect::Css,
    );
    assert_eq!(value_hover.range, Some(range(1, 11, 1, 15)));
    let contents = value_hover.contents.to_ascii_lowercase();
    assert!(contents.contains("flex"), "{:?}", value_hover.contents);
    assert!(contents.contains("display"), "{:?}", value_hover.contents);

    let pseudo_class = service.hover(
        "styles.css",
        "a:hover { color: red; }",
        at(0, 4),
        CssDialect::Css,
    );
    assert_eq!(pseudo_class.range, Some(range(0, 1, 0, 7)));
    assert!(pseudo_class.contents.to_ascii_lowercase().contains("hover"));

    let pseudo_element = service.hover(
        "styles.css",
        "a::before { content: ''; }",
        at(0, 5),
        CssDialect::Css,
    );
    assert_eq!(pseudo_element.range, Some(range(0, 1, 0, 9)));
    assert!(
        pseudo_element
            .contents
            .to_ascii_lowercase()
            .contains("before")
    );

    let at_rule = service.hover(
        "styles.css",
        "@media (min-width: 600px) { a { color: red; } }",
        at(0, 3),
        CssDialect::Css,
    );
    assert_eq!(at_rule.range, Some(range(0, 0, 0, 6)));
    assert!(at_rule.contents.to_ascii_lowercase().contains("media"));

    let custom = service.hover(
        "styles.css",
        ":root { --brand: #ff0000; }\n.a { color: var(--brand); }",
        at(1, 19),
        CssDialect::Css,
    );
    assert_eq!(custom.range, Some(range(1, 16, 1, 23)));
    assert!(custom.contents.contains("--brand"), "{:?}", custom.contents);
    assert!(
        custom.contents.contains("#ff0000"),
        "custom property value missing: {:?}",
        custom.contents
    );

    let unknown = service.hover("styles.css", "a { colr: blue; }", at(0, 6), CssDialect::Css);
    assert!(unknown.contents.is_empty());
    assert!(unknown.range.is_none());

    let less = service.hover(
        "styles.less",
        "@brand: red;\n.a { color: @brand; }",
        at(1, 7),
        CssDialect::Less,
    );
    assert!(less.contents.to_ascii_lowercase().contains("color"));
    assert_eq!(less.range, Some(range(1, 5, 1, 10)));
}

#[test]
fn less_returns_no_diagnostics_formatting_or_code_actions_but_serves_mdn() {
    let service = CssLanguageService::new();
    let less = "@brand: red;\n.mixin(@size) when (@size > 10px) {\n  width: @size;\n}\n.card {\n  .mixin(20px);\n  color: @brand;\n  &:hover { color: lighten(@brand, 10%); }\n}\n";

    assert!(
        service
            .diagnostics("styles.less", less, CssDialect::Less)
            .is_empty()
    );
    assert!(
        !service
            .diagnostics("styles.less", less, CssDialect::Css)
            .is_empty()
    );
    assert!(
        service
            .format_document("styles.less", less, CssDialect::Less, 2, true)
            .is_empty()
    );
    assert!(
        service
            .format_range(
                "styles.less",
                less,
                range(0, 0, 0, 13),
                CssDialect::Less,
                2,
                true
            )
            .is_empty()
    );
    assert!(
        service
            .code_actions(
                "styles.less",
                "a::after { content: \"\\z\"; }",
                range(0, 0, 0, 27),
                CssDialect::Less,
            )
            .is_empty()
    );

    let completion = service.completion(
        "styles.less",
        ".card {\n  col\n}",
        at(1, 5),
        CssDialect::Less,
        &[],
    );
    assert!(labels(&completion).contains(&"color"));

    let hover = service.hover(
        "styles.less",
        ".card {\n  display: flex;\n}",
        at(1, 4),
        CssDialect::Less,
    );
    assert!(hover.contents.to_ascii_lowercase().contains("display"));
}

#[test]
fn dialect_from_language_or_path() {
    assert_eq!(
        CssDialect::from_language_or_path("css", "a.txt"),
        CssDialect::Css
    );
    assert_eq!(
        CssDialect::from_language_or_path("scss", "a.css"),
        CssDialect::Scss
    );
    assert_eq!(
        CssDialect::from_language_or_path("less", "a.css"),
        CssDialect::Less
    );
    assert_eq!(
        CssDialect::from_language_or_path("unknown", "a.txt"),
        CssDialect::Css
    );
    assert_eq!(
        CssDialect::from_language_or_path("scss", "styles.scss"),
        CssDialect::Scss
    );
    assert_eq!(
        CssDialect::from_language_or_path("", "styles.scss"),
        CssDialect::Scss
    );
    assert_eq!(
        CssDialect::from_language_or_path("unknown", "styles.less"),
        CssDialect::Less
    );
    assert_eq!(
        CssDialect::from_language_or_path("unknown", "styles.CSS"),
        CssDialect::Css
    );
}

#[test]
fn service_is_thread_safe() {
    fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<CssLanguageService>();
}

#[test]
fn large_stylesheet_operations_stay_under_fifty_milliseconds() {
    let service = CssLanguageService::new();
    let mut stylesheet = String::with_capacity(55_000);
    for index in 0..500 {
        stylesheet.push_str(&format!(
            ".rule-{index} {{ display: flex; color: blue; margin: 0 4px; padding: 8px; border: 1px solid red; }}\n"
        ));
    }
    assert!(
        stylesheet.len() >= 45_000,
        "stylesheet was {} bytes",
        stylesheet.len()
    );

    let _ = service.hover("large.css", &stylesheet, at(0, 12), CssDialect::Css);

    let started = Instant::now();
    let diagnostics = service.diagnostics("large.css", &stylesheet, CssDialect::Css);
    let diagnostics_elapsed = started.elapsed();
    assert!(diagnostics.is_empty(), "{diagnostics:?}");

    let last_line = stylesheet.lines().count() as u32;
    let completion_text = format!("{stylesheet}.x {{ disp");
    let started = Instant::now();
    let completion = service.completion(
        "large.css",
        &completion_text,
        at(last_line, 9),
        CssDialect::Css,
        &[],
    );
    let completion_elapsed = started.elapsed();
    assert!(
        completion.items.iter().any(|item| item.label == "display"),
        "property completion missing"
    );

    let started = Instant::now();
    let hover = service.hover("large.css", &stylesheet, at(0, 12), CssDialect::Css);
    let hover_elapsed = started.elapsed();
    assert!(hover.contents.to_ascii_lowercase().contains("display"));

    // Release builds must stay under 50 ms. Debug builds run Biome's parser
    // and analyzer unoptimized, so they get a proportionally larger budget.
    let budget = if cfg!(debug_assertions) {
        Duration::from_millis(750)
    } else {
        Duration::from_millis(50)
    };
    assert!(
        diagnostics_elapsed < budget,
        "diagnostics took {diagnostics_elapsed:?} (budget {budget:?})"
    );
    assert!(
        completion_elapsed < Duration::from_millis(50),
        "completion took {completion_elapsed:?}"
    );
    assert!(
        hover_elapsed < Duration::from_millis(50),
        "hover took {hover_elapsed:?}"
    );
}
