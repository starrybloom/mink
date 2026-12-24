//! Offline spelling diagnostics (#91).
//!
//! Pure, single-pass, zero-network and zero-dependency: a compact sorted
//! dictionary plus a curated misspelling map, with a bounded Damerau-Levenshtein
//! fallback. Code languages scan only comments and string literals; Markdown
//! scans prose while skipping fenced blocks, inline code and URLs.
//!
//! Positions are **one-based** UTF-16 coordinates: `start_line`/`end_line` are
//! 1-based line numbers and `start_column`/`end_column` are 1-based UTF-16
//! caret positions (end is exclusive), so a word of UTF-16 length `L` starting
//! at column `C` ends at `C + L`.

mod dictionary;

pub use dictionary::{DICTIONARY, MISSPELLINGS};

/// One spelling finding delivered to the editor.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpellingDiagnostic {
    pub code: String,
    pub source: String,
    pub severity: String,
    pub word: String,
    pub suggestion: Option<String>,
    pub message: String,
    pub start_line: u32,
    pub start_column: u32,
    pub end_line: u32,
    pub end_column: u32,
}

const MAX_SUGGESTION_LEN: usize = 32;
const MAX_EDIT_DISTANCE: usize = 2;

/// Checks `text` for spelling issues according to `language`'s regions.
pub fn check_spelling(
    text: &str,
    language: &str,
    custom_words: &[String],
) -> Vec<SpellingDiagnostic> {
    let mut custom: Vec<String> = custom_words
        .iter()
        .map(|word| word.trim().to_ascii_lowercase())
        .filter(|word| !word.is_empty())
        .collect();
    custom.sort();
    custom.dedup();

    let mut scanner = WordScanner {
        custom: &custom,
        lower: String::with_capacity(32),
        diagnostics: Vec::new(),
    };

    match language_kind(language) {
        LanguageKind::Code(syntax) => {
            for region in collect_code_regions(text, syntax) {
                scanner.scan_region(text, region);
            }
        }
        LanguageKind::Markdown => {
            for region in markdown_regions(text) {
                scanner.scan_region(text, region);
            }
        }
        LanguageKind::Plaintext => {
            let region = Region {
                start: 0,
                end: text.len(),
                line: 1,
                col: 1,
            };
            scanner.scan_region(text, region);
        }
    }
    scanner.diagnostics
}

// ---------------------------------------------------------------------------
// Language classification and syntax tables
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq)]
enum SingleQuote {
    None,
    /// Bounded char literal (C#, Rust): `'a'`, `'\n'`; never a Rust lifetime.
    CharLiteral,
    /// Full single-quoted string.
    String,
}

#[derive(Clone, Copy)]
struct Syntax {
    line_comments: &'static [&'static str],
    hash_needs_boundary: bool,
    block_comments: &'static [(&'static str, &'static str)],
    double_quote: bool,
    single_quote: SingleQuote,
    /// YAML plain scalars may contain apostrophes (`don't`); only quote
    /// characters at a token boundary open a single-quoted string.
    single_quote_needs_boundary: bool,
    backtick: bool,
    triple_double: bool,
    multiline_strings: bool,
}

enum LanguageKind {
    Code(Syntax),
    Markdown,
    Plaintext,
}

const C_LIKE: Syntax = Syntax {
    line_comments: &["//"],
    hash_needs_boundary: false,
    block_comments: &[("/*", "*/")],
    double_quote: true,
    single_quote: SingleQuote::String,
    single_quote_needs_boundary: false,
    backtick: false,
    triple_double: false,
    multiline_strings: false,
};

fn normalize_language(language: &str) -> String {
    match language.trim().to_ascii_lowercase().as_str() {
        "c#" | "cs" => "csharp".to_owned(),
        "ts" => "typescript".to_owned(),
        "typescriptreact" => "tsx".to_owned(),
        "js" | "mjs" | "cjs" => "javascript".to_owned(),
        "javascriptreact" => "jsx".to_owned(),
        "rs" => "rust".to_owned(),
        "md" => "markdown".to_owned(),
        "yml" => "yaml".to_owned(),
        "sh" | "bash" | "zsh" | "console" | "shellscript" => "shell".to_owned(),
        "proto" => "protobuf".to_owned(),
        "gql" => "graphql".to_owned(),
        "htm" | "xhtml" => "html".to_owned(),
        "cshtml" => "razor".to_owned(),
        "txt" | "text" | "plain" | "plain-text" => "plaintext".to_owned(),
        "diff" => "patch".to_owned(),
        other => other.to_owned(),
    }
}

fn language_kind(language: &str) -> LanguageKind {
    let normalized = normalize_language(language);
    let syntax = match normalized.as_str() {
        "csharp" => Syntax {
            line_comments: &["//"],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::CharLiteral,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: false,
        },
        "typescript" | "tsx" | "javascript" | "jsx" => Syntax {
            line_comments: &["//"],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: true,
            triple_double: false,
            multiline_strings: false,
        },
        "swift" => Syntax {
            line_comments: &["//"],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::None,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: true,
            multiline_strings: false,
        },
        "rust" => Syntax {
            line_comments: &["//"],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::CharLiteral,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: false,
        },
        "sql" => Syntax {
            line_comments: &["--"],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: true,
        },
        "graphql" => Syntax {
            line_comments: &["#"],
            hash_needs_boundary: false,
            block_comments: &[],
            double_quote: true,
            single_quote: SingleQuote::None,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: true,
            multiline_strings: false,
        },
        "protobuf" => C_LIKE,
        "css" => Syntax {
            line_comments: &[],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: false,
        },
        "scss" | "less" => C_LIKE,
        "json" => Syntax {
            line_comments: &[],
            hash_needs_boundary: false,
            block_comments: &[],
            double_quote: true,
            single_quote: SingleQuote::None,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: false,
        },
        "jsonc" => Syntax {
            line_comments: &["//"],
            hash_needs_boundary: false,
            block_comments: &[("/*", "*/")],
            double_quote: true,
            single_quote: SingleQuote::None,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: false,
        },
        "yaml" => Syntax {
            line_comments: &["#"],
            hash_needs_boundary: true,
            block_comments: &[],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: true,
            backtick: false,
            triple_double: false,
            multiline_strings: true,
        },
        "toml" => Syntax {
            line_comments: &["#"],
            hash_needs_boundary: false,
            block_comments: &[],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: true,
            multiline_strings: false,
        },
        "shell" | "dockerfile" => Syntax {
            line_comments: &["#"],
            hash_needs_boundary: true,
            block_comments: &[],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: true,
        },
        "xml" | "xaml" | "msbuild" | "html" => Syntax {
            line_comments: &[],
            hash_needs_boundary: false,
            block_comments: &[("<!--", "-->")],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: true,
        },
        "razor" => Syntax {
            line_comments: &["//"],
            hash_needs_boundary: false,
            block_comments: &[("@*", "*@"), ("/*", "*/"), ("<!--", "-->")],
            double_quote: true,
            single_quote: SingleQuote::String,
            single_quote_needs_boundary: false,
            backtick: false,
            triple_double: false,
            multiline_strings: true,
        },
        "markdown" | "mdx" => return LanguageKind::Markdown,
        _ => return LanguageKind::Plaintext,
    };
    LanguageKind::Code(syntax)
}

// ---------------------------------------------------------------------------
// Single-pass code region extraction
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
struct Region {
    start: usize,
    end: usize,
    line: u32,
    col: u32,
}

#[derive(Clone, Copy, Debug)]
struct Position {
    line: u32,
    col: u32,
}

#[derive(Clone)]
struct Scanner<'a> {
    text: &'a str,
    pos: usize,
    line: u32,
    col: u32,
}

impl<'a> Scanner<'a> {
    fn new(text: &'a str) -> Self {
        Self {
            text,
            pos: 0,
            line: 1,
            col: 1,
        }
    }

    fn position(&self) -> Position {
        Position {
            line: self.line,
            col: self.col,
        }
    }

    fn peek(&self) -> Option<char> {
        self.text[self.pos..].chars().next()
    }

    fn starts_with(&self, needle: &str) -> bool {
        self.text[self.pos..].starts_with(needle)
    }

    fn previous_char(&self) -> Option<char> {
        self.text[..self.pos].chars().next_back()
    }

    fn bump(&mut self) -> Option<char> {
        let ch = self.peek()?;
        self.pos += ch.len_utf8();
        match ch {
            '\n' => {
                self.line += 1;
                self.col = 1;
            }
            '\r' => {
                if self.peek() != Some('\n') {
                    self.line += 1;
                    self.col = 1;
                }
            }
            _ => {
                self.col += ch.len_utf16() as u32;
            }
        }
        Some(ch)
    }

    fn advance_str(&mut self, value: &str) {
        let target = self.pos + value.len();
        while self.pos < target {
            if self.bump().is_none() {
                break;
            }
        }
    }
}

fn push_region(regions: &mut Vec<Region>, start: usize, end: usize, pos: Position) {
    if end > start {
        regions.push(Region {
            start,
            end,
            line: pos.line,
            col: pos.col,
        });
    }
}

fn hash_comment_allowed(scanner: &Scanner<'_>) -> bool {
    match scanner.previous_char() {
        None => true,
        Some(ch) => ch.is_whitespace() || matches!(ch, ';' | '|' | '&' | '(' | ')' | '{' | '}'),
    }
}

fn match_line_comment(scanner: &Scanner<'_>, syntax: Syntax) -> Option<&'static str> {
    for prefix in syntax.line_comments {
        if scanner.starts_with(prefix) {
            if *prefix == "#" && syntax.hash_needs_boundary && !hash_comment_allowed(scanner) {
                continue;
            }
            return Some(prefix);
        }
    }
    None
}

fn skip_char_literal(scanner: &mut Scanner<'_>) -> bool {
    let mut probe = scanner.clone();
    if probe.peek() != Some('\'') {
        return false;
    }
    probe.bump();
    if probe.peek() == Some('\\') {
        probe.bump();
        let mut steps = 0usize;
        while let Some(ch) = probe.peek() {
            if ch == '\n' || ch == '\r' || steps > 12 {
                return false;
            }
            if ch == '\'' {
                probe.bump();
                *scanner = probe;
                return true;
            }
            probe.bump();
            steps += 1;
        }
        return false;
    }
    if let Some(ch) = probe.peek()
        && ch != '\n'
        && ch != '\r'
        && ch != '\''
    {
        probe.bump();
        if probe.peek() == Some('\'') {
            probe.bump();
            *scanner = probe;
            return true;
        }
    }
    false
}

fn scan_quoted_region(
    scanner: &mut Scanner<'_>,
    regions: &mut Vec<Region>,
    quote: char,
    multiline: bool,
) {
    scanner.bump(); // opening quote
    let start_pos = scanner.position();
    let start_byte = scanner.pos;
    loop {
        match scanner.peek() {
            None => {
                let end_byte = scanner.pos;
                push_region(regions, start_byte, end_byte, start_pos);
                return;
            }
            Some('\\') => {
                scanner.bump();
                if scanner.peek().is_some() {
                    scanner.bump();
                }
            }
            Some(ch) if ch == quote => {
                let close_byte = scanner.pos;
                scanner.bump();
                if scanner.peek() == Some(quote) {
                    scanner.bump();
                    continue;
                }
                push_region(regions, start_byte, close_byte, start_pos);
                return;
            }
            Some('\n') | Some('\r') if !multiline => {
                let end_byte = scanner.pos;
                push_region(regions, start_byte, end_byte, start_pos);
                return;
            }
            Some(_) => {
                scanner.bump();
            }
        }
    }
}

fn scan_triple_quoted_region(
    scanner: &mut Scanner<'_>,
    regions: &mut Vec<Region>,
    delimiter: &str,
) {
    scanner.advance_str(delimiter);
    let start_pos = scanner.position();
    let start_byte = scanner.pos;
    loop {
        if scanner.peek().is_none() {
            let end_byte = scanner.pos;
            push_region(regions, start_byte, end_byte, start_pos);
            return;
        }
        if scanner.starts_with(delimiter) {
            let end_byte = scanner.pos;
            scanner.advance_str(delimiter);
            push_region(regions, start_byte, end_byte, start_pos);
            return;
        }
        scanner.bump();
    }
}

fn collect_code_regions(text: &str, syntax: Syntax) -> Vec<Region> {
    let mut regions = Vec::new();
    let mut scanner = Scanner::new(text);

    while let Some(ch) = scanner.peek() {
        if let Some(prefix) = match_line_comment(&scanner, syntax) {
            scanner.advance_str(prefix);
            // Skip doc-comment markers (`///`, `//!`) so their punctuation is
            // not mistaken for a path separator inside the comment region.
            if prefix == "//" && matches!(scanner.peek(), Some('/' | '!')) {
                scanner.bump();
            }
            let start_pos = scanner.position();
            let start_byte = scanner.pos;
            while let Some(ch) = scanner.peek() {
                if ch == '\n' || ch == '\r' {
                    break;
                }
                scanner.bump();
            }
            let end_byte = scanner.pos;
            push_region(&mut regions, start_byte, end_byte, start_pos);
            continue;
        }

        if let Some((open, close)) = syntax
            .block_comments
            .iter()
            .find(|(open, _)| scanner.starts_with(open))
        {
            scanner.advance_str(open);
            let start_pos = scanner.position();
            let start_byte = scanner.pos;
            let end_byte = loop {
                if scanner.peek().is_none() {
                    break scanner.pos;
                }
                if scanner.starts_with(close) {
                    let end = scanner.pos;
                    scanner.advance_str(close);
                    break end;
                }
                scanner.bump();
            };
            push_region(&mut regions, start_byte, end_byte, start_pos);
            continue;
        }

        if syntax.double_quote && syntax.triple_double && scanner.starts_with("\"\"\"") {
            scan_triple_quoted_region(&mut scanner, &mut regions, "\"\"\"");
            continue;
        }

        if syntax.double_quote && ch == '"' {
            scan_quoted_region(&mut scanner, &mut regions, '"', syntax.multiline_strings);
            continue;
        }
        if syntax.single_quote == SingleQuote::String && ch == '\'' {
            let boundary = !syntax.single_quote_needs_boundary
                || !scanner
                    .previous_char()
                    .is_some_and(|previous| previous.is_alphanumeric());
            if boundary {
                scan_quoted_region(&mut scanner, &mut regions, '\'', syntax.multiline_strings);
                continue;
            }
            scanner.bump();
            continue;
        }
        if syntax.single_quote == SingleQuote::CharLiteral && ch == '\'' {
            if skip_char_literal(&mut scanner) {
                continue;
            }
            scanner.bump();
            continue;
        }
        if syntax.backtick && ch == '`' {
            scan_quoted_region(&mut scanner, &mut regions, '`', true);
            continue;
        }
        scanner.bump();
    }

    regions
}

// ---------------------------------------------------------------------------
// Markdown prose region extraction
// ---------------------------------------------------------------------------

fn count_run(text: &str, ch: char) -> usize {
    text.chars()
        .take_while(|candidate| *candidate == ch)
        .count()
}

fn find_backtick_close(rest: &str, run_len: usize) -> Option<usize> {
    let mut index = 0usize;
    while index < rest.len() {
        let ch = rest[index..].chars().next()?;
        if ch == '`' {
            let run = count_run(&rest[index..], '`');
            if run == run_len {
                return Some(index);
            }
            index += run;
        } else {
            index += ch.len_utf8();
        }
    }
    None
}

fn emit_md_region(
    regions: &mut Vec<Region>,
    line_start: usize,
    line: &str,
    line_no: u32,
    start: usize,
    end: usize,
) {
    if end <= start {
        return;
    }
    let col = line[..start].encode_utf16().count() as u32 + 1;
    regions.push(Region {
        start: line_start + start,
        end: line_start + end,
        line: line_no,
        col,
    });
}

fn markdown_regions(text: &str) -> Vec<Region> {
    let mut regions = Vec::new();
    let mut fence: Option<(char, usize)> = None;
    let mut in_html_comment = false;
    let mut line_no: u32 = 0;
    let mut line_start = 0usize;

    for raw in text.split_inclusive('\n') {
        line_no += 1;
        let line = raw.strip_suffix('\n').unwrap_or(raw);
        let line = line.strip_suffix('\r').unwrap_or(line);
        let trimmed = line.trim_start();

        if let Some((fence_char, fence_len)) = fence {
            let run = count_run(trimmed, fence_char);
            if run >= fence_len && trimmed[run..].trim().is_empty() {
                fence = None;
            }
            line_start += raw.len();
            continue;
        }
        if let Some(first @ ('`' | '~')) = trimmed.chars().next() {
            let run = count_run(trimmed, first);
            if run >= 3 {
                fence = Some((first, run));
                line_start += raw.len();
                continue;
            }
        }

        let mut segment_start = 0usize;
        let mut index = 0usize;
        while index < line.len() {
            if in_html_comment {
                if line[index..].starts_with("-->") {
                    in_html_comment = false;
                    index += 3;
                    segment_start = index;
                } else {
                    index += line[index..].chars().next().map_or(1, char::len_utf8);
                }
                continue;
            }
            let ch = line[index..].chars().next().unwrap_or(' ');
            if line[index..].starts_with("<!--") {
                emit_md_region(
                    &mut regions,
                    line_start,
                    line,
                    line_no,
                    segment_start,
                    index,
                );
                in_html_comment = true;
                index += 4;
                continue;
            }
            if ch == '`' {
                let run = count_run(&line[index..], '`');
                if let Some(close_rel) = find_backtick_close(&line[index + run..], run) {
                    let close_start = index + run + close_rel;
                    emit_md_region(
                        &mut regions,
                        line_start,
                        line,
                        line_no,
                        segment_start,
                        index,
                    );
                    index = close_start + run;
                    segment_start = index;
                } else {
                    index += run;
                }
                continue;
            }
            if ch == '<' {
                if let Some(rel) = line[index + 1..].find('>') {
                    let next_char = line[index + 1..].chars().next();
                    if matches!(next_char, Some(c) if c.is_ascii_alphabetic() || matches!(c, '/' | '!' | '?'))
                    {
                        emit_md_region(
                            &mut regions,
                            line_start,
                            line,
                            line_no,
                            segment_start,
                            index,
                        );
                        index = index + 1 + rel + 1;
                        segment_start = index;
                        continue;
                    }
                }
                index += 1;
                continue;
            }
            if ch == ']' && line[index + 1..].starts_with('(') {
                emit_md_region(
                    &mut regions,
                    line_start,
                    line,
                    line_no,
                    segment_start,
                    index + 1,
                );
                let mut cursor = index + 2;
                let mut depth = 1usize;
                while cursor < line.len() {
                    let c = line[cursor..].chars().next().unwrap_or(' ');
                    match c {
                        '(' => {
                            depth += 1;
                            cursor += 1;
                        }
                        ')' => {
                            depth -= 1;
                            cursor += 1;
                            if depth == 0 {
                                break;
                            }
                        }
                        '\\' => {
                            cursor += 1;
                            if cursor < line.len() {
                                cursor += line[cursor..].chars().next().map_or(0, char::len_utf8);
                            }
                        }
                        _ => cursor += c.len_utf8(),
                    }
                }
                index = cursor;
                segment_start = cursor;
                continue;
            }
            index += ch.len_utf8();
        }
        if !in_html_comment {
            emit_md_region(
                &mut regions,
                line_start,
                line,
                line_no,
                segment_start,
                line.len(),
            );
        }
        line_start += raw.len();
    }
    regions
}

// ---------------------------------------------------------------------------
// Word scanning, dictionary lookup and suggestions
// ---------------------------------------------------------------------------

struct WordScanner<'a> {
    custom: &'a [String],
    lower: String,
    diagnostics: Vec<SpellingDiagnostic>,
}

impl WordScanner<'_> {
    fn scan_region(&mut self, text: &str, region: Region) {
        let segment = &text[region.start..region.end];
        let mut byte = 0usize;
        let mut line = region.line;
        let mut col = region.col;

        while byte < segment.len() {
            // Skip whitespace while maintaining one-based line/UTF-16 column.
            while byte < segment.len() {
                let ch = segment[byte..].chars().next().unwrap_or(' ');
                if !ch.is_whitespace() {
                    break;
                }
                let next_ch = segment[byte + ch.len_utf8()..].chars().next();
                match ch {
                    '\n' => {
                        line += 1;
                        col = 1;
                    }
                    '\r' => {
                        if next_ch != Some('\n') {
                            line += 1;
                            col = 1;
                        }
                    }
                    _ => col += ch.len_utf16() as u32,
                }
                byte += ch.len_utf8();
            }
            if byte >= segment.len() {
                break;
            }

            // Non-whitespace chunk: no newlines inside, so columns advance by
            // the chunk's UTF-16 length.
            let chunk_start = byte;
            while byte < segment.len() {
                let ch = segment[byte..].chars().next().unwrap_or(' ');
                if ch.is_whitespace() {
                    break;
                }
                byte += ch.len_utf8();
            }
            let chunk = &segment[chunk_start..byte];
            let chunk_col = col;
            self.process_chunk(chunk, line, chunk_col);
            col += chunk.encode_utf16().count() as u32;
        }
    }

    fn process_chunk(&mut self, raw: &str, line: u32, base_col: u32) {
        if raw.is_empty() {
            return;
        }
        // Fast whole-chunk skips: paths, URLs, emails, escapes, placeholders,
        // hex/numbers, code tokens with underscores or digits.
        if raw.chars().any(|ch| {
            matches!(
                ch,
                '\\' | '/' | '@' | '_' | '$' | '{' | '}' | '%' | '0'..='9'
            )
        }) {
            return;
        }
        const TRIM: &[char] = &[
            '"', '\'', '(', ')', '[', ']', '<', '>', ',', '.', ';', ':', '!', '?', '*', '“', '”',
            '‘', '’',
        ];
        let trimmed = raw.trim_matches(TRIM);
        if trimmed.is_empty() {
            return;
        }
        // Filenames, domain names, abbreviations and code scopes contain
        // internal dots/colons and are never prose words.
        if trimmed.contains('.') || trimmed.contains(':') {
            return;
        }

        let mut index = 0usize;
        while index < raw.len() {
            let ch = raw[index..].chars().next().unwrap_or(' ');
            if ch.is_alphabetic() || ch == '\'' {
                let token_start = index;
                let mut token_end = index;
                let mut has_non_ascii = false;
                while token_end < raw.len() {
                    let candidate = raw[token_end..].chars().next().unwrap_or(' ');
                    if candidate.is_alphabetic() || candidate == '\'' {
                        if !candidate.is_ascii() {
                            has_non_ascii = true;
                        }
                        token_end += candidate.len_utf8();
                    } else {
                        break;
                    }
                }
                index = token_end;
                if has_non_ascii {
                    continue;
                }
                let mut start = token_start;
                let mut end = token_end;
                let bytes = raw.as_bytes();
                while start < end && bytes[start] == b'\'' {
                    start += 1;
                }
                while end > start && bytes[end - 1] == b'\'' {
                    end -= 1;
                }
                if end <= start {
                    continue;
                }
                let word = &raw[start..end];
                let start_col = base_col + raw[..start].encode_utf16().count() as u32;
                let end_col = base_col + raw[..end].encode_utf16().count() as u32;
                self.check_token(word, line, start_col, end_col);
            } else {
                index += ch.len_utf8();
            }
        }
    }

    fn check_token(&mut self, word: &str, line: u32, start_col: u32, end_col: u32) {
        // Compound code tokens (camelCase, PascalCase with internal capitals,
        // acronyms) are skipped: any uppercase letter after the first.
        if word
            .char_indices()
            .any(|(index, ch)| index > 0 && ch.is_ascii_uppercase())
        {
            return;
        }

        let mut lower = std::mem::take(&mut self.lower);
        lower.clear();
        lower.extend(word.chars().map(|ch| ch.to_ascii_lowercase()));

        if lower.contains('\'') {
            if dict_has(&lower) {
                // Known contraction (it's, don't, they've, ...).
            } else if lower.ends_with("'s") && lower.len() > 2 {
                let base_len = lower.len() - 2;
                if base_len >= 3 {
                    let base_word = &word[..base_len];
                    let base_lower = &lower[..base_len];
                    self.check_base(base_word, base_lower, line, start_col, end_col - 2);
                }
            }
            // Unknown contractions are intentionally skipped to avoid false
            // positives on natural language.
        } else if lower.len() >= 3 {
            self.check_base(word, &lower, line, start_col, end_col);
        }

        self.lower = lower;
    }

    fn check_base(&mut self, word: &str, lower: &str, line: u32, start_col: u32, end_col: u32) {
        if self
            .custom
            .binary_search_by(|custom| custom.as_str().cmp(lower))
            .is_ok()
        {
            return;
        }
        let suggestion =
            if let Ok(index) = MISSPELLINGS.binary_search_by_key(&lower, |entry| entry.0) {
                Some(match_case(word, MISSPELLINGS[index].1))
            } else if is_known(lower) {
                return;
            } else {
                suggest(lower).map(|candidate| match_case(word, candidate))
            };
        let message = match &suggestion {
            Some(suggestion) => format!("Unknown word '{word}'. Did you mean '{suggestion}'?"),
            None => format!("Unknown word '{word}'."),
        };
        self.diagnostics.push(SpellingDiagnostic {
            code: "SPELL".to_owned(),
            source: "Spelling".to_owned(),
            severity: "info".to_owned(),
            word: word.to_owned(),
            suggestion,
            message,
            start_line: line,
            start_column: start_col,
            end_line: line,
            end_column: end_col,
        });
    }
}

fn match_case(original: &str, suggestion: &str) -> String {
    let first_upper = original
        .chars()
        .next()
        .map(|ch| ch.is_ascii_uppercase())
        .unwrap_or(false);
    if first_upper {
        let mut chars = suggestion.chars();
        match chars.next() {
            Some(first) => {
                let mut output = String::with_capacity(suggestion.len());
                output.push(first.to_ascii_uppercase());
                output.push_str(chars.as_str());
                output
            }
            None => String::new(),
        }
    } else {
        suggestion.to_owned()
    }
}

fn dict_has(word: &str) -> bool {
    DICTIONARY.binary_search(&word).is_ok()
}

/// Checks a stripped stem against the dictionary, including the common
/// inflection variants (`make` from `making`, `stop` from `stopped`, `city`
/// from `cities`).
fn stem_variants_known(stem: &str) -> bool {
    if dict_has(stem) {
        return true;
    }
    if stem.len() >= 2 && stem.ends_with('i') {
        let mut candidate = String::with_capacity(stem.len() + 1);
        candidate.push_str(&stem[..stem.len() - 1]);
        candidate.push('y');
        if dict_has(&candidate) {
            return true;
        }
    }
    if stem.len() >= 3 {
        let bytes = stem.as_bytes();
        let last = bytes[stem.len() - 1];
        if last == bytes[stem.len() - 2]
            && last.is_ascii_alphabetic()
            && !matches!(last, b'a' | b'e' | b'i' | b'o' | b'u' | b'y')
            && dict_has(&stem[..stem.len() - 1])
        {
            return true;
        }
    }
    if stem.len() >= 2 && !stem.ends_with('e') {
        let mut candidate = String::with_capacity(stem.len() + 1);
        candidate.push_str(stem);
        candidate.push('e');
        if dict_has(&candidate) {
            return true;
        }
    }
    false
}

fn is_known(lower: &str) -> bool {
    if dict_has(lower) {
        return true;
    }
    let len = lower.len();
    if len < 4 {
        return false;
    }

    // -ies / -ied / -ier / -iest / -ily -> y (cities, tried, happier, happily)
    for suffix in ["ies", "ied", "ier"] {
        if len >= suffix.len() + 2 && lower.ends_with(suffix) {
            let mut candidate = String::with_capacity(len);
            candidate.push_str(&lower[..len - suffix.len()]);
            candidate.push('y');
            if dict_has(&candidate) {
                return true;
            }
        }
    }
    if len >= 5 && lower.ends_with("iest") {
        let mut candidate = String::with_capacity(len);
        candidate.push_str(&lower[..len - 4]);
        candidate.push('y');
        if dict_has(&candidate) {
            return true;
        }
    }
    if len >= 5 && lower.ends_with("ily") {
        let mut candidate = String::with_capacity(len);
        candidate.push_str(&lower[..len - 3]);
        candidate.push('y');
        if dict_has(&candidate) {
            return true;
        }
    }

    // Plural -es first (boxes, classes, watches), then -s.
    if len >= 5 && lower.ends_with("es") && stem_variants_known(&lower[..len - 2]) {
        return true;
    }
    if len >= 4 && lower.ends_with('s') && stem_variants_known(&lower[..len - 1]) {
        return true;
    }

    // -ing, -ed
    if len >= 5 && lower.ends_with("ing") && stem_variants_known(&lower[..len - 3]) {
        return true;
    }
    if len >= 4 && lower.ends_with("ed") && stem_variants_known(&lower[..len - 2]) {
        return true;
    }

    // -ly
    if len >= 5 && lower.ends_with("ly") && stem_variants_known(&lower[..len - 2]) {
        return true;
    }

    // -er, -est (runner, writer, manager, fastest)
    if len >= 5 && lower.ends_with("er") && stem_variants_known(&lower[..len - 2]) {
        return true;
    }
    if len >= 6 && lower.ends_with("est") && stem_variants_known(&lower[..len - 3]) {
        return true;
    }

    // -ful, -less, -ness, -able, -ible, -ive, -al, -ous
    for (suffix, min_len) in [
        ("ness", 6),
        ("less", 6),
        ("able", 6),
        ("ible", 6),
        ("ful", 6),
        ("ive", 6),
        ("ous", 6),
        ("al", 5),
    ] {
        if len >= min_len && lower.ends_with(suffix) {
            let stem = &lower[..len - suffix.len()];
            if stem_variants_known(stem) {
                return true;
            }
        }
    }

    // -ation / -ion (configuration, communication, connection, completion)
    if len >= 7 && lower.ends_with("ation") {
        let stem = &lower[..len - 5];
        if stem_variants_known(stem) {
            return true;
        }
        let mut candidate = String::with_capacity(stem.len() + 3);
        candidate.push_str(stem);
        candidate.push_str("ate");
        if dict_has(&candidate) {
            return true;
        }
    }
    if len >= 6 && lower.ends_with("ion") {
        let stem = &lower[..len - 3];
        if stem_variants_known(stem) {
            return true;
        }
    }

    // -ity, -ize
    if len >= 6 && lower.ends_with("ity") && stem_variants_known(&lower[..len - 3]) {
        return true;
    }
    if len >= 6 && lower.ends_with("ize") && stem_variants_known(&lower[..len - 3]) {
        return true;
    }

    false
}

fn bounded_damerau(a: &str, b: &str, max: usize) -> Option<usize> {
    let a = a.as_bytes();
    let b = b.as_bytes();
    if a.len().abs_diff(b.len()) > max {
        return None;
    }
    if a.len() > MAX_SUGGESTION_LEN || b.len() > MAX_SUGGESTION_LEN {
        return None;
    }
    let mut prev2 = [0usize; MAX_SUGGESTION_LEN + 1];
    let mut prev = [0usize; MAX_SUGGESTION_LEN + 1];
    let mut curr = [0usize; MAX_SUGGESTION_LEN + 1];
    for (index, slot) in prev.iter_mut().enumerate().take(b.len() + 1) {
        *slot = index;
    }
    for i in 1..=a.len() {
        curr[0] = i;
        let mut row_min = curr[0];
        for j in 1..=b.len() {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            let mut value = (prev[j] + 1).min(curr[j - 1] + 1).min(prev[j - 1] + cost);
            if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                value = value.min(prev2[j - 2] + 1);
            }
            curr[j] = value;
            if value < row_min {
                row_min = value;
            }
        }
        let remaining_a = a.len() - i;
        if row_min > max + remaining_a {
            return None;
        }
        prev2.copy_from_slice(&prev);
        prev.copy_from_slice(&curr);
    }
    let distance = prev[b.len()];
    (distance <= max).then_some(distance)
}

fn suggest(lower: &str) -> Option<&'static str> {
    if lower.len() < 3 || lower.len() > MAX_SUGGESTION_LEN {
        return None;
    }
    let mut best: Option<(usize, &'static str)> = None;
    for &candidate in DICTIONARY {
        if candidate.bytes().any(|byte| byte == b'\'') {
            continue;
        }
        let Some(distance) = bounded_damerau(lower, candidate, MAX_EDIT_DISTANCE) else {
            continue;
        };
        let replace = match best {
            Some((best_distance, _)) => distance < best_distance,
            None => true,
        };
        if replace {
            best = Some((distance, candidate));
        }
        if distance == 1 {
            break;
        }
    }
    best.map(|(_, candidate)| candidate)
}
