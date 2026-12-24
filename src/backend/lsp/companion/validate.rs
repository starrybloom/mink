//! Zero-spawn local validators for configuration companions (#90, #91).
//!
//! Both validators are single-pass, allocation-light scanners with bounded
//! diagnostic counts. Ranges are zero-based UTF-16 coordinates matching LSP.

use super::CompanionDiagnostic;

const MAX_JSON_ERRORS: usize = 100;
const MAX_YAML_ERRORS: usize = 200;
const MAX_JSON_DEPTH: u32 = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Pos {
    line: u32,
    col: u32,
}

struct Cursor<'a> {
    text: &'a str,
    pos: usize,
    line: u32,
    col: u32,
}

impl<'a> Cursor<'a> {
    fn new(text: &'a str) -> Self {
        Self {
            text,
            pos: 0,
            line: 0,
            col: 0,
        }
    }

    fn position(&self) -> Pos {
        Pos {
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

    fn bump(&mut self) -> Option<char> {
        let ch = self.peek()?;
        self.pos += ch.len_utf8();
        match ch {
            '\n' => {
                self.line += 1;
                self.col = 0;
            }
            '\r' => {
                if self.peek() != Some('\n') {
                    self.line += 1;
                    self.col = 0;
                }
            }
            _ => self.col += ch.len_utf16() as u32,
        }
        Some(ch)
    }
}

struct JsonValidator<'a> {
    cur: Cursor<'a>,
    allow_comments: bool,
    path: &'a str,
    errors: Vec<CompanionDiagnostic>,
}

impl<'a> JsonValidator<'a> {
    fn new(text: &'a str, allow_comments: bool, path: &'a str) -> Self {
        Self {
            cur: Cursor::new(text),
            allow_comments,
            path,
            errors: Vec::new(),
        }
    }

    fn full(&self) -> bool {
        self.errors.len() >= MAX_JSON_ERRORS
    }

    fn push_error(&mut self, start: Pos, end: Pos, message: impl Into<String>) {
        if self.full() {
            return;
        }
        self.errors.push(CompanionDiagnostic {
            source: "JSON".to_owned(),
            code: "JSON001".to_owned(),
            message: message.into(),
            severity: "error".to_owned(),
            path: self.path.to_owned(),
            start_line: start.line,
            start_column: start.col,
            end_line: end.line,
            end_column: end.col,
        });
    }

    fn next_span(&mut self) -> (Pos, Pos) {
        let start = self.cur.position();
        if self.cur.bump().is_some() {
            (start, self.cur.position())
        } else {
            (start, start)
        }
    }

    fn skip_trivia(&mut self) {
        loop {
            while matches!(self.cur.peek(), Some(' ' | '\t' | '\n' | '\r')) {
                self.cur.bump();
            }
            if self.full() {
                return;
            }
            if self.cur.starts_with("//") {
                let start = self.cur.position();
                self.cur.bump();
                self.cur.bump();
                while let Some(ch) = self.cur.peek() {
                    if ch == '\n' || ch == '\r' {
                        break;
                    }
                    self.cur.bump();
                }
                let end = self.cur.position();
                if !self.allow_comments {
                    self.push_error(start, end, "Comments are not allowed in JSON");
                }
                continue;
            }
            if self.cur.starts_with("/*") {
                let start = self.cur.position();
                self.cur.bump();
                self.cur.bump();
                let mut closed = false;
                while self.cur.peek().is_some() {
                    if self.cur.starts_with("*/") {
                        self.cur.bump();
                        self.cur.bump();
                        closed = true;
                        break;
                    }
                    self.cur.bump();
                }
                let end = self.cur.position();
                if !closed {
                    self.push_error(start, end, "Unterminated block comment");
                } else if !self.allow_comments {
                    self.push_error(start, end, "Comments are not allowed in JSON");
                }
                continue;
            }
            return;
        }
    }

    fn validate_document(mut self) -> Vec<CompanionDiagnostic> {
        self.skip_trivia();
        if self.full() {
            return self.errors;
        }
        if self.cur.peek().is_none() {
            let pos = self.cur.position();
            self.push_error(pos, pos, "Unexpected end of JSON input");
            return self.errors;
        }
        if !self.parse_value(0) {
            return self.errors;
        }
        self.skip_trivia();
        if self.cur.peek().is_some() && !self.full() {
            let (start, end) = self.next_span();
            self.push_error(start, end, "Unexpected trailing content after JSON value");
        }
        self.errors
    }

    fn parse_value(&mut self, depth: u32) -> bool {
        self.skip_trivia();
        if self.full() {
            return false;
        }
        match self.cur.peek() {
            Some('{') => self.parse_object(depth),
            Some('[') => self.parse_array(depth),
            Some('"') => self.parse_string(),
            Some('t') => self.parse_literal("true"),
            Some('f') => self.parse_literal("false"),
            Some('n') => self.parse_literal("null"),
            Some(ch) if ch == '-' || ch.is_ascii_digit() => self.parse_number(),
            Some(_) => {
                let (start, end) = self.next_span();
                self.push_error(start, end, "Unexpected token in JSON value");
                false
            }
            None => {
                let pos = self.cur.position();
                self.push_error(pos, pos, "Unexpected end of JSON input");
                false
            }
        }
    }

    fn parse_object(&mut self, depth: u32) -> bool {
        let start = self.cur.position();
        if depth >= MAX_JSON_DEPTH {
            let (_, end) = self.next_span();
            self.push_error(start, end, "Maximum JSON nesting depth exceeded");
            return false;
        }
        self.cur.bump();
        self.skip_trivia();
        if self.cur.peek() == Some('}') {
            self.cur.bump();
            return true;
        }
        loop {
            self.skip_trivia();
            if self.full() {
                return false;
            }
            match self.cur.peek() {
                Some('"') => {
                    if !self.parse_string() {
                        return false;
                    }
                }
                Some(_) => {
                    let (start, end) = self.next_span();
                    self.push_error(start, end, "Expected property name in double quotes");
                    return false;
                }
                None => {
                    let pos = self.cur.position();
                    self.push_error(pos, pos, "Unterminated object");
                    return false;
                }
            }
            self.skip_trivia();
            if self.cur.peek() != Some(':') {
                let (start, end) = self.next_span();
                self.push_error(start, end, "Expected ':' after property name");
                return false;
            }
            self.cur.bump();
            if !self.parse_value(depth + 1) {
                return false;
            }
            self.skip_trivia();
            match self.cur.peek() {
                Some(',') => {
                    let comma = self.cur.position();
                    self.cur.bump();
                    self.skip_trivia();
                    if self.cur.peek() == Some('}') {
                        let comma_end = Pos {
                            line: comma.line,
                            col: comma.col + 1,
                        };
                        self.push_error(comma, comma_end, "Trailing comma is not allowed");
                        self.cur.bump();
                        return true;
                    }
                    continue;
                }
                Some('}') => {
                    self.cur.bump();
                    return true;
                }
                Some(_) => {
                    let (start, end) = self.next_span();
                    self.push_error(start, end, "Expected ',' or '}'");
                    return false;
                }
                None => {
                    let pos = self.cur.position();
                    self.push_error(pos, pos, "Unterminated object");
                    return false;
                }
            }
        }
    }

    fn parse_array(&mut self, depth: u32) -> bool {
        let start = self.cur.position();
        if depth >= MAX_JSON_DEPTH {
            let (_, end) = self.next_span();
            self.push_error(start, end, "Maximum JSON nesting depth exceeded");
            return false;
        }
        self.cur.bump();
        self.skip_trivia();
        if self.cur.peek() == Some(']') {
            self.cur.bump();
            return true;
        }
        loop {
            if !self.parse_value(depth + 1) {
                return false;
            }
            self.skip_trivia();
            match self.cur.peek() {
                Some(',') => {
                    let comma = self.cur.position();
                    self.cur.bump();
                    self.skip_trivia();
                    if self.cur.peek() == Some(']') {
                        let comma_end = Pos {
                            line: comma.line,
                            col: comma.col + 1,
                        };
                        self.push_error(comma, comma_end, "Trailing comma is not allowed");
                        self.cur.bump();
                        return true;
                    }
                    continue;
                }
                Some(']') => {
                    self.cur.bump();
                    return true;
                }
                Some(_) => {
                    let (start, end) = self.next_span();
                    self.push_error(start, end, "Expected ',' or ']'");
                    return false;
                }
                None => {
                    let pos = self.cur.position();
                    self.push_error(pos, pos, "Unterminated array");
                    return false;
                }
            }
        }
    }

    fn parse_string(&mut self) -> bool {
        let start = self.cur.position();
        self.cur.bump();
        loop {
            match self.cur.peek() {
                Some('"') => {
                    self.cur.bump();
                    return true;
                }
                Some('\\') => {
                    let escape_start = self.cur.position();
                    self.cur.bump();
                    match self.cur.bump() {
                        Some('"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't') => {}
                        Some('u') => {
                            for _ in 0..4 {
                                match self.cur.bump() {
                                    Some(ch) if ch.is_ascii_hexdigit() => {}
                                    _ => {
                                        let end = self.cur.position();
                                        self.push_error(
                                            escape_start,
                                            end,
                                            "Invalid unicode escape sequence",
                                        );
                                        return false;
                                    }
                                }
                            }
                        }
                        Some(_) => {
                            let end = self.cur.position();
                            self.push_error(escape_start, end, "Invalid escape sequence");
                            return false;
                        }
                        None => {
                            let end = self.cur.position();
                            self.push_error(start, end, "Unterminated string");
                            return false;
                        }
                    }
                }
                Some('\n' | '\r') => {
                    let end = self.cur.position();
                    self.push_error(start, end, "Unterminated string");
                    return false;
                }
                Some(ch) if (ch as u32) < 0x20 => {
                    let (s, e) = self.next_span();
                    self.push_error(s, e, "Unescaped control character in string");
                    return false;
                }
                Some(_) => {
                    self.cur.bump();
                }
                None => {
                    let end = self.cur.position();
                    self.push_error(start, end, "Unterminated string");
                    return false;
                }
            }
        }
    }

    fn parse_number(&mut self) -> bool {
        let start = self.cur.position();
        if self.cur.peek() == Some('-') {
            self.cur.bump();
        }
        match self.cur.peek() {
            Some('0') => {
                self.cur.bump();
                if matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                    while matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                        self.cur.bump();
                    }
                    let end = self.cur.position();
                    self.push_error(start, end, "Leading zeros are not allowed in JSON numbers");
                    return false;
                }
            }
            Some(ch) if ('1'..='9').contains(&ch) => {
                while matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                    self.cur.bump();
                }
            }
            _ => {
                let end = self.cur.position();
                self.push_error(start, end, "Invalid number");
                return false;
            }
        }
        if self.cur.peek() == Some('.') {
            self.cur.bump();
            if !matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                let end = self.cur.position();
                self.push_error(start, end, "Expected digit after decimal point");
                return false;
            }
            while matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                self.cur.bump();
            }
        }
        if matches!(self.cur.peek(), Some('e' | 'E')) {
            self.cur.bump();
            if matches!(self.cur.peek(), Some('+' | '-')) {
                self.cur.bump();
            }
            if !matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                let end = self.cur.position();
                self.push_error(start, end, "Expected digit in exponent");
                return false;
            }
            while matches!(self.cur.peek(), Some(ch) if ch.is_ascii_digit()) {
                self.cur.bump();
            }
        }
        if let Some(ch) = self.cur.peek()
            && (ch.is_ascii_alphanumeric() || matches!(ch, '.' | '+' | '-'))
        {
            let (_, end) = self.next_span();
            self.push_error(start, end, "Invalid character after number");
            return false;
        }
        true
    }

    fn parse_literal(&mut self, literal: &str) -> bool {
        let start = self.cur.position();
        for expected in literal.chars() {
            if self.cur.peek() != Some(expected) {
                let end = self.cur.position();
                self.push_error(start, end, "Invalid literal");
                return false;
            }
            self.cur.bump();
        }
        if let Some(ch) = self.cur.peek()
            && (ch.is_ascii_alphanumeric() || ch == '_')
        {
            let (_, end) = self.next_span();
            self.push_error(start, end, "Invalid literal");
            return false;
        }
        true
    }
}

/// Validates JSON (`is_jsonc == false`) or JSONC (`is_jsonc == true`).
///
/// Plain `.json` rejects `//` and `/* */` comments; `.jsonc` allows them.
/// Emits at most 100 `JSON001` diagnostics with zero-based UTF-16 ranges.
pub fn validate_json_or_jsonc(text: &str, is_jsonc: bool, path: &str) -> Vec<CompanionDiagnostic> {
    JsonValidator::new(text, is_jsonc, path).validate_document()
}

// ---------------------------------------------------------------------------
// YAML
// ---------------------------------------------------------------------------

fn utf16_col(line: &str, byte_offset: usize) -> u32 {
    let mut offset = byte_offset.min(line.len());
    while !line.is_char_boundary(offset) && offset > 0 {
        offset -= 1;
    }
    line[..offset].encode_utf16().count() as u32
}

fn yaml_error(
    errors: &mut Vec<CompanionDiagnostic>,
    line: u32,
    start_col: u32,
    end_col: u32,
    message: impl Into<String>,
    path: &str,
) {
    if errors.len() >= MAX_YAML_ERRORS {
        return;
    }
    errors.push(CompanionDiagnostic {
        source: "YAML".to_owned(),
        code: "YAML001".to_owned(),
        message: message.into(),
        severity: "error".to_owned(),
        path: path.to_owned(),
        start_line: line,
        start_column: start_col,
        end_line: line,
        end_column: end_col,
    });
}

/// Finds the byte offset just after a closing quote starting at `start`.
/// Escapes (`\"`) and doubled quotes (`''`, `""`) are honored.
fn closing_quote_end(text: &str, start: usize, quote: char) -> Option<usize> {
    let mut chars = text[start..].char_indices();
    let (_, first) = chars.next()?;
    if first != quote {
        return None;
    }
    let mut escaped = false;
    while let Some((offset, ch)) = chars.next() {
        let absolute = start + offset;
        if quote == '"' && escaped {
            escaped = false;
            continue;
        }
        if quote == '"' && ch == '\\' {
            escaped = true;
            continue;
        }
        if ch == quote {
            if quote == '\'' && text[absolute + 1..].starts_with('\'') {
                chars.next();
                continue;
            }
            if quote == '"' {
                // YAML double-quoted scalars also allow doubled quotes.
                if let Some((next_offset, next)) = chars.clone().next()
                    && next == '"'
                {
                    chars.next();
                    let _ = next_offset;
                    continue;
                }
            }
            return Some(absolute + ch.len_utf8());
        }
    }
    None
}

fn is_mapping_colon(text: &str, colon_offset: usize) -> bool {
    let next = text[colon_offset + 1..].chars().next();
    match next {
        None => true,
        Some(' ' | '\t') => true,
        Some(_) => false,
    }
}

fn find_plain_mapping_colon(content: &str) -> Option<usize> {
    let bytes = content.as_bytes();
    for (index, ch) in content.char_indices() {
        if ch == '#' && (index == 0 || matches!(bytes.get(index - 1), Some(b' ' | b'\t'))) {
            break;
        }
        if ch == ':' && is_mapping_colon(content, index) {
            return Some(index);
        }
    }
    None
}

fn check_yaml_content(
    line: &str,
    line_no: u32,
    content_offset: usize,
    path: &str,
    errors: &mut Vec<CompanionDiagnostic>,
) {
    if errors.len() >= MAX_YAML_ERRORS {
        return;
    }
    let content = &line[content_offset..];
    if content.is_empty() || content.starts_with('#') {
        return;
    }

    let colon: Option<usize> = if let Some(quote @ ('"' | '\'')) = content.chars().next() {
        match closing_quote_end(content, 0, quote) {
            Some(close_end) => {
                let mut after = close_end;
                let bytes = content.as_bytes();
                while after < content.len() && matches!(bytes.get(after), Some(b' ' | b'\t')) {
                    after += 1;
                }
                if after < content.len()
                    && content.as_bytes()[after] == b':'
                    && is_mapping_colon(content, after)
                {
                    Some(after)
                } else {
                    return;
                }
            }
            None => {
                let start = utf16_col(line, content_offset);
                let end = line.encode_utf16().count() as u32;
                yaml_error(
                    errors,
                    line_no,
                    start,
                    end,
                    "Unterminated quoted scalar",
                    path,
                );
                return;
            }
        }
    } else {
        find_plain_mapping_colon(content)
    };

    let Some(colon_index) = colon else {
        return;
    };

    let key = content[..colon_index].trim_end();
    let colon_byte = content_offset + colon_index;
    if key.is_empty() {
        let start = utf16_col(line, colon_byte);
        yaml_error(
            errors,
            line_no,
            start,
            start + 1,
            "Missing mapping key",
            path,
        );
        return;
    }

    let mut value_index = colon_index + 1;
    let bytes = content.as_bytes();
    while value_index < content.len() && matches!(bytes.get(value_index), Some(b' ' | b'\t')) {
        value_index += 1;
    }
    let value = &content[value_index..];
    if value.is_empty() || value.starts_with('#') {
        return;
    }

    if let Some(quote @ ('"' | '\'')) = value.chars().next() {
        if closing_quote_end(value, 0, quote).is_none() {
            let start = utf16_col(line, content_offset + value_index);
            let end = line.encode_utf16().count() as u32;
            yaml_error(
                errors,
                line_no,
                start,
                end,
                "Unterminated quoted scalar",
                path,
            );
        }
        return;
    }

    // A quoted or flow collection value may legitimately contain colons.
    let first = value.chars().next().unwrap_or(' ');
    if matches!(first, '{' | '[') {
        return;
    }
    let value_bytes = value.as_bytes();
    for (index, ch) in value.char_indices() {
        if ch == '#' && (index == 0 || matches!(value_bytes.get(index - 1), Some(b' ' | b'\t'))) {
            break;
        }
        if matches!(ch, '{' | '[') {
            break;
        }
        if ch == ':' && is_mapping_colon(value, index) {
            let start = utf16_col(line, content_offset + value_index + index);
            yaml_error(
                errors,
                line_no,
                start,
                start + 1,
                "Malformed mapping: unexpected ':' in value",
                path,
            );
            return;
        }
    }
}

fn process_yaml_line(
    line: &str,
    line_no: u32,
    path: &str,
    indent_stack: &mut Vec<usize>,
    errors: &mut Vec<CompanionDiagnostic>,
) {
    if errors.len() >= MAX_YAML_ERRORS {
        return;
    }
    if line.trim().is_empty() {
        return;
    }
    let trimmed_start = line.trim_start_matches([' ', '\t']);
    if trimmed_start.starts_with('#') {
        return;
    }

    let mut first_non_ws = line.len();
    let mut first_tab: Option<usize> = None;
    for (index, ch) in line.char_indices() {
        if ch == ' ' || ch == '\t' {
            if ch == '\t' && first_tab.is_none() {
                first_tab = Some(index);
            }
        } else {
            first_non_ws = index;
            break;
        }
    }
    if first_non_ws == line.len() {
        return;
    }

    if let Some(tab_index) = first_tab {
        let start = utf16_col(line, tab_index);
        yaml_error(
            errors,
            line_no,
            start,
            start + 1,
            "Tabs cannot be used for indentation",
            path,
        );
    }

    if first_non_ws == 0 && (line == "---" || line == "...") {
        indent_stack.clear();
        indent_stack.push(0);
        return;
    }

    if first_tab.is_none() {
        let indent = first_non_ws;
        let top = *indent_stack.last().unwrap_or(&0);
        if indent > top {
            indent_stack.push(indent);
        } else if indent < top {
            while indent_stack.len() > 1 && *indent_stack.last().unwrap_or(&0) > indent {
                indent_stack.pop();
            }
            if *indent_stack.last().unwrap_or(&0) != indent {
                let end = utf16_col(line, first_non_ws);
                yaml_error(errors, line_no, 0, end, "Inconsistent indentation", path);
                indent_stack.push(indent);
            }
        }
    }

    let content = &line[first_non_ws..];
    if let Some(rest) = content.strip_prefix('-')
        && (rest.is_empty() || rest.starts_with([' ', '\t']))
    {
        let bytes = line.as_bytes();
        let mut rest_offset = first_non_ws + 1;
        while rest_offset < line.len() && matches!(bytes.get(rest_offset), Some(b' ' | b'\t')) {
            rest_offset += 1;
        }
        if rest_offset >= line.len() {
            return;
        }
        check_yaml_content(line, line_no, rest_offset, path, errors);
    } else {
        check_yaml_content(line, line_no, first_non_ws, path, errors);
    }
}

/// Lightweight single-pass YAML checker for indentation, tabs, unclosed
/// quoted scalars and malformed mappings. Emits at most 200 `YAML001`
/// diagnostics with zero-based UTF-16 ranges.
pub fn validate_yaml_basic(text: &str, path: &str) -> Vec<CompanionDiagnostic> {
    let mut errors = Vec::new();
    let mut indent_stack: Vec<usize> = vec![0];
    let mut line_no: u32 = 0;
    for raw in text.split_inclusive('\n') {
        if errors.len() >= MAX_YAML_ERRORS {
            break;
        }
        let line = raw.strip_suffix('\n').unwrap_or(raw);
        let line = line.strip_suffix('\r').unwrap_or(line);
        process_yaml_line(line, line_no, path, &mut indent_stack, &mut errors);
        line_no += 1;
    }
    errors
}
