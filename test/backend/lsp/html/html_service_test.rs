use std::time::{Duration, Instant};

use mink_lsp::csharp::completion::TextEdit;
use mink_lsp::csharp::rename::PrepareRename;
use mink_lsp::csharp::requests::{Position, Range};
use mink_lsp::csharp::{CompletionResult, HoverResult};
use mink_lsp::html::{HtmlLanguageService, SPEC};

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
fn spec_is_preserved() {
    assert_eq!(SPEC.language, "html");
}

#[test]
fn completion_offers_tags_attributes_values_and_closing_tags() {
    let service = HtmlLanguageService::new();

    let tags = service.completion("index.html", "<di", at(0, 3));
    let div = find(&tags, "div");
    assert_eq!(div.insert_text, "div");
    assert_eq!(div.replacement_range, range(0, 1, 0, 3));

    let attributes = service.completion("index.html", "<div ", at(0, 5));
    assert!(labels(&attributes).contains(&"class"));

    let values = service.completion("index.html", "<input type=\"", at(0, 13));
    assert!(labels(&values).contains(&"text"), "{:?}", labels(&values));
    assert!(labels(&values).contains(&"checkbox"));

    let closing = service.completion("index.html", "<div></", at(0, 7));
    let close = closing
        .items
        .iter()
        .find(|item| item.label == "/div")
        .unwrap_or_else(|| panic!("no closing tag item in {:?}", labels(&closing)));
    assert!(
        close.insert_text.contains("/div"),
        "insert text was {:?}",
        close.insert_text
    );
}

#[test]
fn completion_positions_are_utf16_aware_after_emoji() {
    let service = HtmlLanguageService::new();
    let text = "<p>😀</p><di";
    // `<p>` (3) + emoji (2 UTF-16 units) + `</p>` (4) + `<di` (3) = 12
    let result = service.completion("emoji.html", text, at(0, 12));
    assert!(labels(&result).contains(&"div"), "{:?}", labels(&result));
}

#[test]
fn hover_returns_markdown_documentation_and_utf16_range() {
    let service = HtmlLanguageService::new();
    let hover = service.hover("index.html", "<div>hello</div>", at(0, 2));
    let expected = HoverResult {
        contents: hover.contents.clone(),
        range: Some(range(0, 1, 0, 4)),
    };
    assert_eq!(hover, expected);
    assert!(
        hover.contents.to_ascii_lowercase().contains("div"),
        "hover contents: {:?}",
        hover.contents
    );

    let emoji = service.hover("emoji.html", "😀<div></div>", at(0, 4));
    assert_eq!(emoji.range, Some(range(0, 3, 0, 6)));
    assert!(emoji.contents.to_ascii_lowercase().contains("div"));

    let none = service.hover("index.html", "<div>hello</div>", at(0, 6));
    assert!(none.contents.is_empty());
    assert!(none.range.is_none());
}

#[test]
fn formats_document_and_range() {
    let service = HtmlLanguageService::new();

    let unformatted = "<div  class=\"foo\">\n<br>\n </div>";
    let edits = service.format_document("index.html", unformatted, 2, true);
    assert!(!edits.is_empty());
    assert_eq!(
        apply_edits(unformatted, &edits),
        "<div class=\"foo\">\n  <br />\n</div>"
    );

    let document = "<div  class=\"foo\">\n  <img  src=\"foo\">\n </div>";
    let range_edits = service.format_range("index.html", document, range(1, 2, 1, 18), 2, true);
    assert!(!range_edits.is_empty());
    assert_eq!(
        apply_edits(document, &range_edits),
        "<div  class=\"foo\">\n  <img src=\"foo\" />\n </div>"
    );

    let first_line = "<div  class=\"foo\"></div>";
    let first_line_edits =
        service.format_range("index.html", first_line, range(0, 0, 0, 24), 2, true);
    assert!(!first_line_edits.is_empty());
    assert_eq!(
        apply_edits(first_line, &first_line_edits),
        "<div class=\"foo\"></div>"
    );
}

#[test]
fn renames_matching_open_and_close_tag_pair() {
    let service = HtmlLanguageService::new();
    let text = "<section><div class=\"a\">x</div></section>";

    let prepared = service
        .prepare_rename("index.html", text, at(0, 11))
        .expect("open tag should be renameable");
    assert_eq!(
        prepared,
        PrepareRename {
            range: range(0, 10, 0, 13),
            placeholder: "div".to_string(),
        }
    );

    let prepared_close = service
        .prepare_rename("index.html", text, at(0, 28))
        .expect("close tag should be renameable");
    assert_eq!(prepared_close.range, range(0, 27, 0, 30));
    assert_eq!(prepared_close.placeholder, "div");

    assert!(
        service
            .prepare_rename("index.html", text, at(0, 24))
            .is_none()
    );

    let edits = service.rename("index.html", text, at(0, 11), "article");
    assert_eq!(edits.len(), 2);
    assert_eq!(
        apply_edits(text, &edits),
        "<section><article class=\"a\">x</article></section>"
    );

    assert!(
        service
            .rename("index.html", text, at(0, 24), "article")
            .is_empty()
    );
}

#[test]
fn diagnostics_report_unclosed_mismatched_and_stray_tags_but_not_voids() {
    let service = HtmlLanguageService::new();

    let mismatched = service.diagnostics("index.html", "<div><span></div>");
    assert_eq!(mismatched.len(), 1, "{mismatched:?}");
    let diagnostic = &mismatched[0];
    assert!(diagnostic.message.contains("Mismatched"), "{diagnostic:?}");
    assert_eq!(diagnostic.severity, "error");
    assert_eq!((diagnostic.start_line, diagnostic.start_column), (0, 13));
    assert_eq!((diagnostic.end_line, diagnostic.end_column), (0, 16));

    let unclosed = service.diagnostics("index.html", "<div><p>hello");
    assert_eq!(unclosed.len(), 2, "{unclosed:?}");
    assert!(
        unclosed
            .iter()
            .all(|item| item.message.contains("Unclosed"))
    );
    assert_eq!((unclosed[0].start_line, unclosed[0].start_column), (0, 1));
    assert_eq!((unclosed[0].end_line, unclosed[0].end_column), (0, 4));
    assert_eq!((unclosed[1].start_line, unclosed[1].start_column), (0, 6));
    assert_eq!((unclosed[1].end_line, unclosed[1].end_column), (0, 7));

    let stray = service.diagnostics("index.html", "<div></div></div>");
    assert_eq!(stray.len(), 1, "{stray:?}");
    assert!(stray[0].message.contains("Stray"), "{:?}", stray[0]);
    assert_eq!((stray[0].start_line, stray[0].start_column), (0, 13));
    assert_eq!((stray[0].end_line, stray[0].end_column), (0, 16));

    let empty_close = service.diagnostics("index.html", "</div>");
    assert_eq!(empty_close.len(), 1, "{empty_close:?}");
    assert!(empty_close[0].message.contains("Stray"));

    let valid_with_voids =
        "<!doctype html>\n<div><br><img src=\"x\"><input><hr><meta charset=\"utf-8\"></div>";
    assert!(
        service
            .diagnostics("index.html", valid_with_voids)
            .is_empty(),
        "{:?}",
        service.diagnostics("index.html", valid_with_voids)
    );

    let void_unclosed_parent = service.diagnostics("index.html", "<div><br><img src=\"x\">");
    assert_eq!(void_unclosed_parent.len(), 1, "{void_unclosed_parent:?}");
    assert_eq!(
        (
            void_unclosed_parent[0].start_column,
            void_unclosed_parent[0].end_column
        ),
        (1, 4)
    );
}

#[test]
fn diagnostics_use_utf16_columns_with_emoji_and_multiline() {
    let service = HtmlLanguageService::new();

    // Byte offsets would be 16..19 because the emoji is 4 UTF-8 bytes.
    let stray = service.diagnostics("emoji.html", "<div>😀</div></div>");
    assert_eq!(stray.len(), 1, "{stray:?}");
    assert!(stray[0].message.contains("Stray"));
    assert_eq!((stray[0].start_line, stray[0].start_column), (0, 15));
    assert_eq!((stray[0].end_line, stray[0].end_column), (0, 18));

    let multiline = service.diagnostics("emoji.html", "<br>\n</div>");
    assert_eq!(multiline.len(), 1, "{multiline:?}");
    assert_eq!((multiline[0].start_line, multiline[0].start_column), (1, 2));
    assert_eq!((multiline[0].end_line, multiline[0].end_column), (1, 5));

    let unclosed = service.diagnostics("emoji.html", "😀<div>");
    assert_eq!(unclosed.len(), 1, "{unclosed:?}");
    assert_eq!((unclosed[0].start_line, unclosed[0].start_column), (0, 3));
    assert_eq!((unclosed[0].end_line, unclosed[0].end_column), (0, 6));
}

#[test]
fn finds_same_document_definition_for_anchors_and_tags() {
    let service = HtmlLanguageService::new();

    let anchor_doc = "<a href=\"#section\">Go</a>\n<h2 id=\"section\">Section</h2>";
    assert_eq!(
        service.find_definition("index.html", anchor_doc, at(0, 12)),
        Some(range(1, 8, 1, 15))
    );
    assert_eq!(
        service.find_definition("index.html", anchor_doc, at(0, 9)),
        Some(range(1, 8, 1, 15))
    );
    assert_eq!(
        service.find_definition("index.html", anchor_doc, at(0, 16)),
        Some(range(1, 8, 1, 15))
    );

    let tags = "<div><span>x</span></div>";
    assert_eq!(
        service.find_definition("index.html", tags, at(0, 2)),
        Some(range(0, 21, 0, 24))
    );
    assert_eq!(
        service.find_definition("index.html", tags, at(0, 22)),
        Some(range(0, 1, 0, 4))
    );
    assert_eq!(
        service.find_definition("index.html", tags, at(0, 7)),
        Some(range(0, 14, 0, 18))
    );
    assert!(
        service
            .find_definition("index.html", tags, at(0, 12))
            .is_none()
    );
    assert!(
        service
            .find_definition("index.html", "<a href=\"#missing\">x</a>", at(0, 11))
            .is_none()
    );
}

#[test]
fn document_highlights_matching_open_and_close_tags() {
    let service = HtmlLanguageService::new();
    let text = "<div><span></span></div>";

    let div = service.document_highlights("index.html", text, at(0, 2));
    assert_eq!(div, vec![range(0, 1, 0, 4), range(0, 20, 0, 23)]);

    let span = service.document_highlights("index.html", text, at(0, 7));
    assert_eq!(span, vec![range(0, 6, 0, 10), range(0, 13, 0, 17)]);

    let void = service.document_highlights("index.html", "<img src=\"x\">", at(0, 2));
    assert_eq!(void, vec![range(0, 1, 0, 4)]);
}

#[test]
fn service_is_thread_safe() {
    fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<HtmlLanguageService>();
}

#[test]
fn large_document_operations_stay_under_fifty_milliseconds() {
    let service = HtmlLanguageService::new();
    let line = "<div class=\"item\"><span>Hello 😀 world</span><br></div>\n";
    let mut document = String::with_capacity(50_000);
    for index in 0..900 {
        if index == 450 {
            document.push_str("<p id=\"anchor\">mark</p>\n");
        }
        document.push_str(line);
    }
    assert!(
        document.len() >= 45_000,
        "document was {} bytes",
        document.len()
    );

    // Warm the once-initialized service tables before measuring.
    let _ = service.hover("large.html", &document, at(0, 2));

    let started = Instant::now();
    let diagnostics = service.diagnostics("large.html", &document);
    let diagnostics_elapsed = started.elapsed();
    assert!(diagnostics.is_empty(), "{diagnostics:?}");

    let line_count = document.lines().count() as u32;
    let completion_text = format!("{document}<di");
    let started = Instant::now();
    let completion = service.completion("large.html", &completion_text, at(line_count, 3));
    let completion_elapsed = started.elapsed();
    assert!(
        completion.items.iter().any(|item| item.label == "div"),
        "tag completion missing"
    );

    let started = Instant::now();
    let hover = service.hover("large.html", &document, at(0, 2));
    let hover_elapsed = started.elapsed();
    assert!(hover.contents.to_ascii_lowercase().contains("div"));

    assert!(
        diagnostics_elapsed < Duration::from_millis(50),
        "diagnostics took {diagnostics_elapsed:?}"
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
