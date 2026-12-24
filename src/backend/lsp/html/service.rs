//! Pure-Rust in-process HTML language service (milestone 15, #816).
//!
//! Delegates parsing, completion, hover, formatting, rename and tag
//! highlights to `html-languageservice` and adds zero-spawn tag-structure
//! diagnostics, same-document definition lookup and UTF-16 range conversion.
//! All positions are zero-based LSP UTF-16 coordinates.

use std::str::FromStr;
use std::sync::OnceLock;

use html_languageservice::parser::html_document::Node;
use html_languageservice::parser::html_scanner::{Scanner, ScannerState, TokenType};
use html_languageservice::{
    DefaultDocumentContext, HTMLDataManager, HTMLFormatConfiguration, HTMLLanguageService,
    HTMLLanguageServiceOptions,
};
use lsp_textdocument::FullTextDocument;
use lsp_types::{
    CompletionItem as LspCompletionItem, CompletionItemKind as LspCompletionItemKind,
    CompletionTextEdit, DocumentHighlight, HoverContents, MarkedString, Range as LspRange, Uri,
};

use crate::csharp::completion::{CompletionItem, CompletionResult, TextEdit};
use crate::csharp::rename::PrepareRename;
use crate::csharp::requests::{Position, Range};
use crate::csharp::{HoverResult, LanguageDiagnostic};

static LANGUAGE_SERVICE: OnceLock<HTMLLanguageService> = OnceLock::new();
static DATA_MANAGER: OnceLock<HTMLDataManager> = OnceLock::new();

fn language_service() -> &'static HTMLLanguageService {
    LANGUAGE_SERVICE
        .get_or_init(|| HTMLLanguageService::new(&HTMLLanguageServiceOptions::default()))
}

fn data_manager() -> &'static HTMLDataManager {
    DATA_MANAGER.get_or_init(|| language_service().create_data_manager(true, None))
}

/// In-process HTML language service. Thread-safe and zero-subprocess.
#[derive(Debug, Clone, Copy, Default)]
pub struct HtmlLanguageService;

impl HtmlLanguageService {
    /// Create a service handle. Internal parser tables are initialized once.
    pub fn new() -> Self {
        Self
    }

    /// Tag-structure diagnostics: unclosed non-void tags, mismatched closing
    /// tags and stray closing tags.
    pub fn diagnostics(&self, _path: &str, text: &str) -> Vec<LanguageDiagnostic> {
        struct OpenTag {
            display: String,
            lower: String,
            start: usize,
            end: usize,
        }

        let map = LineMap::new(text);
        let mut scanner = Scanner::new(text, 0, ScannerState::WithinContent, true, false);
        let mut stack: Vec<OpenTag> = Vec::new();
        let mut pending_start: Option<(String, usize, usize)> = None;
        let mut pending_end: Option<(String, usize, usize)> = None;
        let mut diagnostics = Vec::new();
        let mut token = scanner.scan();
        while token != TokenType::EOS {
            match token {
                TokenType::StartTag => {
                    let raw = scanner.get_token_text();
                    pending_start = Some((
                        raw.to_string(),
                        scanner.get_token_offset(),
                        scanner.get_token_end(),
                    ));
                }
                TokenType::StartTagSelfClose => {
                    pending_start = None;
                }
                TokenType::StartTagClose => {
                    if let Some((name, start, end)) = pending_start.take() {
                        let lower = name.to_ascii_lowercase();
                        if !is_void_element(&lower) {
                            stack.push(OpenTag {
                                display: name,
                                lower,
                                start,
                                end,
                            });
                        }
                    }
                }
                TokenType::EndTag => {
                    let raw = scanner.get_token_text();
                    pending_end = Some((
                        raw.to_string(),
                        scanner.get_token_offset(),
                        scanner.get_token_end(),
                    ));
                }
                TokenType::EndTagClose => {
                    if let Some((name, start, end)) = pending_end.take() {
                        let lower = name.to_ascii_lowercase();
                        let top_matches = stack.last().map(|open| open.lower == lower);
                        match top_matches {
                            Some(true) => {
                                stack.pop();
                            }
                            Some(false) => {
                                if let Some(index) =
                                    stack.iter().rposition(|open| open.lower == lower)
                                {
                                    let expected = stack
                                        .last()
                                        .map(|open| open.display.clone())
                                        .unwrap_or_default();
                                    diagnostics.push(diagnostic(
                                        "mismatched-tag",
                                        format!(
                                            "Mismatched closing tag `</{name}>`: expected `</{expected}>`"
                                        ),
                                        &map,
                                        start,
                                        end,
                                    ));
                                    stack.truncate(index);
                                } else {
                                    diagnostics.push(diagnostic(
                                        "stray-tag",
                                        format!("Stray closing tag `</{name}>`"),
                                        &map,
                                        start,
                                        end,
                                    ));
                                }
                            }
                            None => {
                                diagnostics.push(diagnostic(
                                    "stray-tag",
                                    format!("Stray closing tag `</{name}>`"),
                                    &map,
                                    start,
                                    end,
                                ));
                            }
                        }
                    }
                }
                _ => {}
            }
            token = scanner.scan();
        }

        if let Some((name, start, end)) = pending_start {
            let lower = name.to_ascii_lowercase();
            if !is_void_element(&lower) {
                diagnostics.push(diagnostic(
                    "unclosed-tag",
                    format!("Unclosed tag `<{name}>`"),
                    &map,
                    start,
                    end,
                ));
            }
        }
        for open in stack {
            diagnostics.push(diagnostic(
                "unclosed-tag",
                format!("Unclosed tag `<{}>`", open.display),
                &map,
                open.start,
                open.end,
            ));
        }
        diagnostics.sort_by_key(|item| {
            (
                item.start_line,
                item.start_column,
                item.end_line,
                item.end_column,
            )
        });
        diagnostics
    }

    /// Context-aware HTML completion (tags, attributes, values, closing tags).
    pub fn completion(&self, _path: &str, text: &str, position: Position) -> CompletionResult {
        let document = full_document(text);
        let lsp_position = lsp_position(position);
        let map = LineMap::new(text);
        let service = language_service();
        let html_document = service.parse_html_document(&document, data_manager());
        let list = service.do_complete(
            &document,
            &lsp_position,
            &html_document,
            &DefaultDocumentContext,
            None,
            data_manager(),
        );
        let fallback_range = trailing_range(text, &map, position);
        let items = list
            .items
            .into_iter()
            .map(|item| convert_completion_item(item, fallback_range))
            .collect();
        CompletionResult {
            items,
            is_incomplete: list.is_incomplete,
        }
    }

    /// Markdown hover for tags, attributes and attribute values.
    pub fn hover(&self, _path: &str, text: &str, position: Position) -> HoverResult {
        let document = full_document(text);
        let lsp_position = lsp_position(position);
        let service = language_service();
        let html_document = service.parse_html_document(&document, data_manager());
        match service.do_hover(
            &document,
            &lsp_position,
            &html_document,
            None,
            data_manager(),
        ) {
            Some(hover) => HoverResult {
                contents: hover_contents_to_string(hover.contents),
                range: hover.range.map(convert_range),
            },
            None => HoverResult {
                contents: String::new(),
                range: None,
            },
        }
    }

    /// Format the whole document.
    pub fn format_document(
        &self,
        _path: &str,
        text: &str,
        tab_size: u32,
        insert_spaces: bool,
    ) -> Vec<TextEdit> {
        let document = full_document(text);
        let config = format_configuration(tab_size, insert_spaces);
        let edits = language_service().format(&document, None, &config);
        convert_text_edits(edits)
    }

    /// Format a range of the document.
    pub fn format_range(
        &self,
        _path: &str,
        text: &str,
        range: Range,
        tab_size: u32,
        insert_spaces: bool,
    ) -> Vec<TextEdit> {
        let map = LineMap::new(text);
        let first = map.resolve(range.start).min(text.len());
        let second = map.resolve(range.end).min(text.len());
        let (start_offset, end_offset) = if first <= second {
            (first, second)
        } else {
            (second, first)
        };
        let bytes = text.as_bytes();

        let mut start = start_offset;
        let mut extended_start = start;
        while extended_start > 0 && is_html_whitespace(bytes[extended_start - 1]) {
            extended_start -= 1;
        }
        if extended_start == 0 || is_eol_at(text, extended_start - 1) {
            start = extended_start;
        } else if extended_start < start {
            start = extended_start + 1;
        }

        let mut end = end_offset;
        let mut extended_end = end;
        while extended_end < bytes.len() && is_html_whitespace(bytes[extended_end]) {
            extended_end += 1;
        }
        if extended_end == bytes.len() || is_eol_at(text, extended_end) {
            end = extended_end;
        }
        if start >= end {
            return Vec::new();
        }

        // Do not modify when the range starts inside an element tag.
        if let Some(last_open) = text[..start].rfind('<') {
            let last_close = text[..start].rfind('>');
            if last_close.is_none_or(|close| close < last_open) {
                return Vec::new();
            }
        }

        let slice = &text[start..end];
        if slice.trim().is_empty() {
            return Vec::new();
        }

        // `html-languageservice::format` has line-index bugs for ranges that
        // start on line 0 or at a line start after a newline. Drive it from a
        // synthetic single-line prefix instead, then map the edit back.
        const SYNTHETIC_PREFIX: &str = "x\nx ";
        let synthetic = format!("{SYNTHETIC_PREFIX}{slice}");
        let document = full_document(&synthetic);
        let synthetic_range = LspRange::new(
            document.position_at(SYNTHETIC_PREFIX.len() as u32),
            document.position_at((SYNTHETIC_PREFIX.len() + slice.len()) as u32),
        );
        let config = format_configuration(tab_size, insert_spaces);
        let edits = language_service().format(&document, Some(synthetic_range), &config);
        let Some(edit) = edits.into_iter().next() else {
            return Vec::new();
        };
        let edit_start = document.offset_at(edit.range.start) as usize;
        let edit_end = document.offset_at(edit.range.end) as usize;
        if edit_start < SYNTHETIC_PREFIX.len() || edit_end < edit_start {
            return Vec::new();
        }
        let relative_start = edit_start - SYNTHETIC_PREFIX.len();
        let relative_end = edit_end - SYNTHETIC_PREFIX.len();
        let original_start = start + relative_start.min(slice.len());
        let original_end = start + relative_end.min(slice.len());

        let line = map.position(start).line as usize;
        let line_start = map.starts.get(line).copied().unwrap_or(0);
        let base_indent = if start == line_start {
            let mut indent_end = line_start;
            while indent_end < bytes.len() && is_html_whitespace(bytes[indent_end]) {
                indent_end += 1;
            }
            &text[line_start..indent_end]
        } else {
            ""
        };
        let new_text = indent_formatted_html(&edit.new_text, base_indent);
        if text.get(original_start..original_end) == Some(new_text.as_str()) {
            return Vec::new();
        }
        vec![TextEdit {
            range: map.range(original_start, original_end),
            new_text,
        }]
    }

    /// Range and placeholder for a renameable tag name at the caret.
    pub fn prepare_rename(
        &self,
        _path: &str,
        text: &str,
        position: Position,
    ) -> Option<PrepareRename> {
        let map = LineMap::new(text);
        let offset = map.resolve(position);
        let document = full_document(text);
        let service = language_service();
        let html_document = service.parse_html_document(&document, data_manager());
        let node = html_document.find_node_at(offset, &mut Vec::new())?;
        let tag = node.tag.as_ref()?;
        let open_start = node.start + 1;
        let open_end = open_start + tag.len();
        if offset >= open_start && offset <= open_end {
            return Some(PrepareRename {
                range: map.range(open_start, open_end),
                placeholder: text.get(open_start..open_end).unwrap_or(tag).to_string(),
            });
        }
        if let Some(end_tag_start) = node.end_tag_start {
            let close_start = end_tag_start + 2;
            let close_end = close_start + tag.len();
            if offset >= close_start && offset <= close_end {
                return Some(PrepareRename {
                    range: map.range(close_start, close_end),
                    placeholder: text.get(close_start..close_end).unwrap_or(tag).to_string(),
                });
            }
        }
        None
    }

    /// Rename a tag and its matching close tag.
    pub fn rename(
        &self,
        _path: &str,
        text: &str,
        position: Position,
        new_name: &str,
    ) -> Vec<TextEdit> {
        let document = full_document(text);
        let service = language_service();
        let html_document = service.parse_html_document(&document, data_manager());
        let Ok(uri) = Uri::from_str("file:///mink/document.html") else {
            return Vec::new();
        };
        let Some(workspace_edit) = HTMLLanguageService::do_rename(
            uri.clone(),
            &document,
            lsp_position(position),
            new_name,
            &html_document,
        ) else {
            return Vec::new();
        };
        let Some(changes) = workspace_edit.changes else {
            return Vec::new();
        };
        changes
            .get(&uri)
            .map(|edits| convert_text_edits(edits.clone()))
            .unwrap_or_default()
    }

    /// Same-document definition: matching open/close tag or `#id` anchor target.
    pub fn find_definition(&self, _path: &str, text: &str, position: Position) -> Option<Range> {
        let map = LineMap::new(text);
        let offset = map.resolve(position);
        let document = full_document(text);
        let service = language_service();
        let html_document = service.parse_html_document(&document, data_manager());

        if let Some(anchor) = anchor_at(text, offset)
            && let Some(node) = find_node_with_id(&html_document.roots, &anchor)
            && let Some(range) = id_value_range(text, node, &map)
        {
            return Some(range);
        }

        let node = html_document.find_node_at(offset, &mut Vec::new())?;
        let tag = node.tag.as_ref()?;
        let open_start = node.start + 1;
        let open_end = open_start + tag.len();
        if offset >= open_start && offset <= open_end {
            let end_tag_start = node.end_tag_start?;
            let close_start = end_tag_start + 2;
            return Some(map.range(close_start, close_start + tag.len()));
        }
        if let Some(end_tag_start) = node.end_tag_start {
            let close_start = end_tag_start + 2;
            let close_end = close_start + tag.len();
            if offset >= close_start && offset <= close_end {
                return Some(map.range(open_start, open_end));
            }
        }
        None
    }

    /// Matching open/close tag name highlights.
    pub fn document_highlights(&self, _path: &str, text: &str, position: Position) -> Vec<Range> {
        let document = full_document(text);
        let service = language_service();
        let html_document = service.parse_html_document(&document, data_manager());
        service
            .find_document_highlights(&document, &lsp_position(position), &html_document)
            .into_iter()
            .map(|highlight: DocumentHighlight| convert_range(highlight.range))
            .collect()
    }
}

fn full_document(text: &str) -> FullTextDocument {
    FullTextDocument::new("html".to_string(), 0, text.to_string())
}

fn lsp_position(position: Position) -> lsp_types::Position {
    lsp_types::Position::new(position.line, position.character)
}

fn convert_range(range: LspRange) -> Range {
    Range::new(
        Position::new(range.start.line, range.start.character),
        Position::new(range.end.line, range.end.character),
    )
}

fn convert_text_edits(edits: Vec<lsp_types::TextEdit>) -> Vec<TextEdit> {
    edits
        .into_iter()
        .map(|edit| TextEdit {
            range: convert_range(edit.range),
            new_text: edit.new_text,
        })
        .collect()
}

fn format_configuration(tab_size: u32, insert_spaces: bool) -> HTMLFormatConfiguration {
    HTMLFormatConfiguration {
        tab_size: u8::try_from(tab_size).unwrap_or(4),
        insert_spaces,
        ..HTMLFormatConfiguration::default()
    }
}

fn is_html_whitespace(byte: u8) -> bool {
    byte == b' ' || byte == b'\t'
}

fn is_eol_at(text: &str, byte: usize) -> bool {
    text.as_bytes().get(byte) == Some(&b'\n')
}

fn indent_formatted_html(result: &str, indent: &str) -> String {
    if indent.is_empty() {
        return result.to_string();
    }
    if let Some(body) = result.strip_suffix('\n') {
        let joined = body
            .split('\n')
            .collect::<Vec<_>>()
            .join(&format!("\n{indent}"));
        format!("{indent}{joined}\n")
    } else {
        let joined = result
            .split('\n')
            .collect::<Vec<_>>()
            .join(&format!("\n{indent}"));
        format!("{indent}{joined}")
    }
}

fn is_void_element(lower_name: &str) -> bool {
    const VOID_ELEMENTS: [&str; 15] = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr", "!doctype",
    ];
    VOID_ELEMENTS.contains(&lower_name)
}

fn diagnostic(
    code: &str,
    message: String,
    map: &LineMap,
    start: usize,
    end: usize,
) -> LanguageDiagnostic {
    let range = map.range(start, end);
    LanguageDiagnostic {
        code: code.to_string(),
        message,
        severity: "error".to_string(),
        start_line: range.start.line,
        start_column: range.start.character,
        end_line: range.end.line,
        end_column: range.end.character,
    }
}

fn convert_completion_item(item: LspCompletionItem, fallback_range: Range) -> CompletionItem {
    let label = item.label;
    let (insert_text, replacement_range) = match item.text_edit {
        Some(CompletionTextEdit::Edit(edit)) => (edit.new_text, convert_range(edit.range)),
        Some(CompletionTextEdit::InsertAndReplace(edit)) => {
            (edit.new_text, convert_range(edit.replace))
        }
        None => (
            item.insert_text.unwrap_or_else(|| label.clone()),
            fallback_range,
        ),
    };
    let additional_text_edits = item
        .additional_text_edits
        .unwrap_or_default()
        .into_iter()
        .map(|edit| TextEdit {
            range: convert_range(edit.range),
            new_text: edit.new_text,
        })
        .collect();
    let documentation = item.documentation.map(|documentation| match documentation {
        lsp_types::Documentation::String(text) => text,
        lsp_types::Documentation::MarkupContent(markup) => markup.value,
    });
    CompletionItem {
        label,
        kind: item.kind.and_then(completion_kind_to_u32),
        detail: item.detail,
        documentation,
        insert_text,
        replacement_range,
        additional_text_edits,
        sort_text: item.sort_text,
        filter_text: item.filter_text,
        preselect: item.preselect.unwrap_or(false),
        resolve_data: item.data.map(|data| data.to_string()),
    }
}

fn completion_kind_to_u32(kind: LspCompletionItemKind) -> Option<u32> {
    use LspCompletionItemKind as K;
    let value = if kind == K::TEXT {
        1
    } else if kind == K::METHOD {
        2
    } else if kind == K::FUNCTION {
        3
    } else if kind == K::CONSTRUCTOR {
        4
    } else if kind == K::FIELD {
        5
    } else if kind == K::VARIABLE {
        6
    } else if kind == K::CLASS {
        7
    } else if kind == K::INTERFACE {
        8
    } else if kind == K::MODULE {
        9
    } else if kind == K::PROPERTY {
        10
    } else if kind == K::UNIT {
        11
    } else if kind == K::VALUE {
        12
    } else if kind == K::ENUM {
        13
    } else if kind == K::KEYWORD {
        14
    } else if kind == K::SNIPPET {
        15
    } else if kind == K::COLOR {
        16
    } else if kind == K::FILE {
        17
    } else if kind == K::REFERENCE {
        18
    } else if kind == K::FOLDER {
        19
    } else if kind == K::ENUM_MEMBER {
        20
    } else if kind == K::CONSTANT {
        21
    } else if kind == K::STRUCT {
        22
    } else if kind == K::EVENT {
        23
    } else if kind == K::OPERATOR {
        24
    } else if kind == K::TYPE_PARAMETER {
        25
    } else {
        return serde_json::to_value(kind)
            .ok()
            .and_then(|value| value.as_u64())
            .and_then(|value| u32::try_from(value).ok());
    };
    Some(value)
}

fn hover_contents_to_string(contents: HoverContents) -> String {
    match contents {
        HoverContents::Markup(markup) => markup.value,
        HoverContents::Scalar(marked) => marked_string_to_string(marked),
        HoverContents::Array(items) => items
            .into_iter()
            .map(marked_string_to_string)
            .filter(|piece| !piece.trim().is_empty())
            .collect::<Vec<_>>()
            .join("\n\n"),
    }
}

fn marked_string_to_string(marked: MarkedString) -> String {
    match marked {
        MarkedString::String(text) => text,
        MarkedString::LanguageString(language_string) => language_string.value,
    }
}

fn trailing_range(text: &str, map: &LineMap, position: Position) -> Range {
    let offset = map.resolve(position);
    let line = position.line as usize;
    let line_start = map.starts.get(line).copied().unwrap_or(offset).min(offset);
    let mut start = offset;
    for ch in text[line_start..offset].chars().rev() {
        if ch.is_ascii_alphanumeric() || ch == '_' || ch == '-' {
            start -= ch.len_utf8();
        } else {
            break;
        }
    }
    Range::new(map.position(start), map.position(offset))
}

fn anchor_at(text: &str, offset: usize) -> Option<String> {
    fn is_anchor_char(ch: char) -> bool {
        ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | ':')
    }

    let offset = if offset < text.len() && text.as_bytes()[offset] == b'#' {
        offset + 1
    } else {
        offset
    };
    let mut start = offset;
    while start > 0 {
        let previous = text[..start].chars().next_back()?;
        if is_anchor_char(previous) {
            start -= previous.len_utf8();
        } else {
            break;
        }
    }
    let mut end = offset;
    while end < text.len() {
        let next = text[end..].chars().next()?;
        if is_anchor_char(next) {
            end += next.len_utf8();
        } else {
            break;
        }
    }
    if start == end || start == 0 || text.as_bytes()[start - 1] != b'#' {
        return None;
    }
    let hash = start - 1;
    if !is_attribute_anchor_ref(text, hash) {
        return None;
    }
    Some(text[start..end].to_string())
}

fn is_attribute_anchor_ref(text: &str, hash: usize) -> bool {
    if hash == 0 {
        return false;
    }
    let Some(&quote) = text.as_bytes().get(hash - 1) else {
        return false;
    };
    if !matches!(quote, b'"' | b'\'') {
        return false;
    }
    let before = &text[..hash - 1];
    let Some(without_eq) = before.trim_end().strip_suffix('=') else {
        return false;
    };
    let name: String = without_eq
        .trim_end()
        .chars()
        .rev()
        .take_while(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | ':'))
        .collect::<String>()
        .chars()
        .rev()
        .collect();
    let name = name.to_ascii_lowercase();
    name == "href" || name.ends_with(":href")
}

fn find_node_with_id<'a>(nodes: &'a [Node], id: &str) -> Option<&'a Node> {
    for node in nodes {
        if node.attributes.iter().any(|(name, attribute)| {
            name.eq_ignore_ascii_case("id")
                && attribute
                    .value
                    .as_deref()
                    .is_some_and(|value| strip_quotes(value) == id)
        }) {
            return Some(node);
        }
        if let Some(found) = find_node_with_id(&node.children, id) {
            return Some(found);
        }
    }
    None
}

fn strip_quotes(value: &str) -> &str {
    let trimmed = value.trim();
    if trimmed.len() >= 2
        && ((trimmed.starts_with('"') && trimmed.ends_with('"'))
            || (trimmed.starts_with('\'') && trimmed.ends_with('\'')))
    {
        &trimmed[1..trimmed.len() - 1]
    } else {
        trimmed
    }
}

fn id_value_range(text: &str, node: &Node, map: &LineMap) -> Option<Range> {
    let mut scanner = Scanner::new(text, node.start, ScannerState::WithinContent, false, false);
    let mut token = scanner.scan();
    let mut saw_id = false;
    while token != TokenType::EOS {
        match token {
            TokenType::StartTagClose | TokenType::StartTagSelfClose => break,
            TokenType::AttributeName => {
                saw_id = scanner.get_token_text().eq_ignore_ascii_case("id");
            }
            TokenType::AttributeValue if saw_id => {
                let start = scanner.get_token_offset();
                let end = scanner.get_token_end();
                let raw = &text[start..end];
                let bytes = raw.as_bytes();
                if bytes.len() >= 2
                    && ((bytes[0] == b'"' && bytes[bytes.len() - 1] == b'"')
                        || (bytes[0] == b'\'' && bytes[bytes.len() - 1] == b'\''))
                {
                    return Some(map.range(start + 1, end - 1));
                }
                return Some(map.range(start, end));
            }
            _ => {}
        }
        token = scanner.scan();
    }
    None
}

/// Precomputed logical-line map for O(log n) byte -> UTF-16 position conversion.
struct LineMap<'a> {
    text: &'a str,
    starts: Vec<usize>,
}

impl<'a> LineMap<'a> {
    fn new(text: &'a str) -> Self {
        let bytes = text.as_bytes();
        let mut starts = Vec::with_capacity(bytes.len() / 32 + 1);
        starts.push(0);
        let mut index = 0usize;
        while index < bytes.len() {
            match bytes[index] {
                b'\n' => {
                    index += 1;
                    starts.push(index);
                }
                b'\r' => {
                    index += if bytes.get(index + 1) == Some(&b'\n') {
                        2
                    } else {
                        1
                    };
                    starts.push(index);
                }
                _ => index += 1,
            }
        }
        Self { text, starts }
    }

    fn line_content_end(&self, line: usize) -> usize {
        let Some(&next) = self.starts.get(line + 1) else {
            return self.text.len();
        };
        let bytes = self.text.as_bytes();
        if bytes.get(next.wrapping_sub(1)) == Some(&b'\n') {
            if next >= 2 && bytes.get(next - 2) == Some(&b'\r') {
                next - 2
            } else {
                next - 1
            }
        } else {
            next - 1
        }
    }

    fn position(&self, byte: usize) -> Position {
        let mut byte = byte.min(self.text.len());
        while byte > 0 && !self.text.is_char_boundary(byte) {
            byte -= 1;
        }
        let line = self
            .starts
            .partition_point(|&start| start <= byte)
            .saturating_sub(1);
        let start = self.starts[line];
        let end = self.line_content_end(line).max(start);
        let slice_end = byte.clamp(start, end);
        let character = self.text[start..slice_end].encode_utf16().count() as u32;
        Position::new(line as u32, character)
    }

    fn range(&self, start: usize, end: usize) -> Range {
        Range::new(self.position(start), self.position(end))
    }

    fn resolve(&self, position: Position) -> usize {
        let Some(&start) = self.starts.get(position.line as usize) else {
            return self.text.len();
        };
        let end = self.line_content_end(position.line as usize).max(start);
        let line_text = &self.text[start..end];
        let mut units = 0u32;
        for (index, ch) in line_text.char_indices() {
            if units >= position.character {
                return start + index;
            }
            let width = ch.len_utf16() as u32;
            if units < position.character && position.character < units + width {
                return start + index;
            }
            units += width;
        }
        end
    }
}
