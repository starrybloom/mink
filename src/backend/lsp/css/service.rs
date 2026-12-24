//! Pure-Rust in-process CSS/SCSS/Less language service (milestone 15, #816).
//!
//! CSS and SCSS diagnostics and formatting are powered by Biome's CSS parser,
//! analyzer and formatter in-process. Less is intentionally limited to
//! completion and hover so valid Less syntax is never flagged with CSS parse
//! errors. All positions are zero-based LSP UTF-16 coordinates.

use std::ops::ControlFlow;

use biome_analyze::{
    ActionFilter, AnalysisFilter, AnalyzerOptions, Never, RuleCategoriesBuilder, RuleFilter,
};
use biome_css_analyze::{CssAnalyzerServices, analyze};
use biome_css_formatter::context::CssFormatOptions;
use biome_css_formatter::{format_node, format_range as biome_format_range};
use biome_css_parser::{CssParserOptions, parse_css};
use biome_diagnostics::{Applicability, Diagnostic, Severity};
use biome_formatter::{IndentStyle, IndentWidth};
use biome_languages::CssFileSource;
use biome_rowan::{TextRange, TextSize};
use serde::{Deserialize, Serialize};

use super::mdn_data::{
    self, CSS_AT_RULES, CSS_GLOBAL_VALUES, CSS_PSEUDO_CLASSES, CSS_PSEUDO_ELEMENTS, CssPropertyInfo,
};
use crate::csharp::completion::{CompletionItem, CompletionResult, TextEdit};
use crate::csharp::requests::{Position, Range};
use crate::csharp::{HoverResult, LanguageDiagnostic, QuickAction};

/// Stylesheet dialect. Less is supported for completion and hover only.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CssDialect {
    Css,
    Scss,
    Less,
}

impl CssDialect {
    /// Resolve the dialect from a language identifier, falling back to the
    /// file extension when the language is empty or unrecognized.
    pub fn from_language_or_path(language: &str, path: &str) -> Self {
        match language.trim().to_ascii_lowercase().as_str() {
            "css" => return Self::Css,
            "scss" | "sass" => return Self::Scss,
            "less" => return Self::Less,
            _ => {}
        }
        let lower_path = path.to_ascii_lowercase();
        if lower_path.ends_with(".scss") || lower_path.ends_with(".sass") {
            Self::Scss
        } else if lower_path.ends_with(".less") {
            Self::Less
        } else {
            Self::Css
        }
    }

    fn is_css_supported(self) -> bool {
        !matches!(self, Self::Less)
    }

    fn allows_line_comments(self) -> bool {
        matches!(self, Self::Scss | Self::Less)
    }
}

fn file_source(dialect: CssDialect) -> CssFileSource {
    match dialect {
        CssDialect::Scss => CssFileSource::scss(),
        CssDialect::Css | CssDialect::Less => CssFileSource::css(),
    }
}

/// Biome's recommended CSS lint rules (Biome 0.7.3 metadata).
static RECOMMENDED_CSS_RULES: &[RuleFilter<'static>] = &[
    RuleFilter::Rule("a11y", "useGenericFontNames"),
    RuleFilter::Rule("complexity", "noImportantStyles"),
    RuleFilter::Rule("correctness", "noInvalidDirectionInLinearGradient"),
    RuleFilter::Rule("correctness", "noInvalidGridAreas"),
    RuleFilter::Rule("correctness", "noInvalidPositionAtImportRule"),
    RuleFilter::Rule("correctness", "noMissingVarFunction"),
    RuleFilter::Rule("correctness", "noUnknownFunction"),
    RuleFilter::Rule("correctness", "noUnknownMediaFeatureName"),
    RuleFilter::Rule("correctness", "noUnknownProperty"),
    RuleFilter::Rule("correctness", "noUnknownPseudoClass"),
    RuleFilter::Rule("correctness", "noUnknownPseudoElement"),
    RuleFilter::Rule("correctness", "noUnknownTypeSelector"),
    RuleFilter::Rule("correctness", "noUnknownUnit"),
    RuleFilter::Rule("correctness", "noUnmatchableAnbSelector"),
    RuleFilter::Rule("nursery", "noInvalidPropertyInitValue"),
    RuleFilter::Rule("nursery", "noScssNullComparison"),
    RuleFilter::Rule("nursery", "noZeroLengthUnit"),
    RuleFilter::Rule("style", "noDescendingSpecificity"),
    RuleFilter::Rule("suspicious", "noDeprecatedMediaType"),
    RuleFilter::Rule("suspicious", "noDuplicateAtImportRules"),
    RuleFilter::Rule("suspicious", "noDuplicateCustomProperties"),
    RuleFilter::Rule("suspicious", "noDuplicateFontNames"),
    RuleFilter::Rule("suspicious", "noDuplicateProperties"),
    RuleFilter::Rule("suspicious", "noDuplicateSelectorsKeyframeBlock"),
    RuleFilter::Rule("suspicious", "noEmptyBlock"),
    RuleFilter::Rule("suspicious", "noImportantInKeyframe"),
    RuleFilter::Rule("suspicious", "noIrregularWhitespace"),
    RuleFilter::Rule("suspicious", "noShorthandPropertyOverrides"),
    RuleFilter::Rule("suspicious", "noUnknownAtRules"),
    RuleFilter::Rule("suspicious", "noUselessEscapeInString"),
];

fn lint_filter(range: Option<TextRange>) -> AnalysisFilter<'static> {
    AnalysisFilter {
        categories: RuleCategoriesBuilder::default().with_lint().build(),
        enabled_rules: Some(RECOMMENDED_CSS_RULES),
        disabled_rules: &[],
        range,
    }
}

/// In-process CSS/SCSS/Less language service. Thread-safe and zero-subprocess.
#[derive(Debug, Clone, Copy, Default)]
pub struct CssLanguageService;

impl CssLanguageService {
    pub fn new() -> Self {
        Self
    }

    /// Syntax and lint diagnostics for CSS and SCSS. Less returns no
    /// diagnostics to avoid false parse errors for valid Less syntax.
    pub fn diagnostics(
        &self,
        path: &str,
        text: &str,
        dialect: CssDialect,
    ) -> Vec<LanguageDiagnostic> {
        if !dialect.is_css_supported() {
            return Vec::new();
        }
        let map = LineMap::new(text);
        let source = file_source(dialect);
        let options = CssParserOptions::from(&source);
        let parsed = parse_css(text, source, options);

        let mut diagnostics: Vec<LanguageDiagnostic> = parsed
            .diagnostics()
            .iter()
            .map(|diagnostic| convert_diagnostic(diagnostic, &map))
            .collect();

        let root = parsed.tree();
        let filter = lint_filter(None);
        let analyzer_options = AnalyzerOptions::default().with_file_path(path.to_string());
        let services = CssAnalyzerServices::default().with_file_source(source);
        let mut lint_diagnostics = Vec::new();
        let _ = analyze(&root, filter, &analyzer_options, services, &[], |signal| {
            if let Some(diagnostic) = signal.diagnostic() {
                lint_diagnostics.push(convert_diagnostic(&diagnostic, &map));
            }
            ControlFlow::<Never>::Continue(())
        });
        diagnostics.extend(lint_diagnostics);
        diagnostics.sort_by_key(|item| {
            (
                item.start_line,
                item.start_column,
                item.end_line,
                item.end_column,
                item.code.clone(),
            )
        });
        diagnostics
    }

    /// Format the whole CSS or SCSS document. Returns no edits when parsing
    /// fails so a broken buffer is never rewritten destructively.
    pub fn format_document(
        &self,
        _path: &str,
        text: &str,
        dialect: CssDialect,
        tab_size: u32,
        insert_spaces: bool,
    ) -> Vec<TextEdit> {
        if !dialect.is_css_supported() {
            return Vec::new();
        }
        let source = file_source(dialect);
        let options = CssParserOptions::from(&source);
        let parsed = parse_css(text, source, options);
        if parsed.has_errors() {
            return Vec::new();
        }
        let format_options = format_options(source, tab_size, insert_spaces);
        let Ok(formatted) = format_node(format_options, &parsed.syntax()) else {
            return Vec::new();
        };
        let Ok(printed) = formatted.print() else {
            return Vec::new();
        };
        let code = printed.as_code();
        if code == text {
            return Vec::new();
        }
        let map = LineMap::new(text);
        vec![TextEdit {
            range: map.range(0, text.len()),
            new_text: code.to_string(),
        }]
    }

    /// Format a range of a CSS or SCSS document.
    pub fn format_range(
        &self,
        _path: &str,
        text: &str,
        range: Range,
        dialect: CssDialect,
        tab_size: u32,
        insert_spaces: bool,
    ) -> Vec<TextEdit> {
        if !dialect.is_css_supported() {
            return Vec::new();
        }
        let source = file_source(dialect);
        let options = CssParserOptions::from(&source);
        let parsed = parse_css(text, source, options);
        if parsed.has_errors() {
            return Vec::new();
        }
        let map = LineMap::new(text);
        let (start, end) = resolve_byte_range(&map, text, range);
        let text_range = text_range(start, end);
        let format_options = format_options(source, tab_size, insert_spaces);
        let Ok(printed) = biome_format_range(format_options, &parsed.syntax(), text_range) else {
            return Vec::new();
        };
        let code = printed.as_code();
        if code.is_empty() {
            return Vec::new();
        }
        let overwritten = printed.range().unwrap_or(text_range);
        let edit_start = text_size_to_usize(overwritten.start());
        let edit_end = text_size_to_usize(overwritten.end());
        if text.get(edit_start..edit_end) == Some(code) {
            return Vec::new();
        }
        vec![TextEdit {
            range: map.range(edit_start, edit_end),
            new_text: code.to_string(),
        }]
    }

    /// Safe Biome analyzer quick fixes intersecting `range`.
    pub fn code_actions(
        &self,
        path: &str,
        text: &str,
        range: Range,
        dialect: CssDialect,
    ) -> Vec<QuickAction> {
        if !dialect.is_css_supported() {
            return Vec::new();
        }
        let map = LineMap::new(text);
        let (start, end) = resolve_byte_range(&map, text, range);
        let candidates = analyze_actions(text, path, file_source(dialect), Some((start, end)));
        let mut actions: Vec<QuickAction> = Vec::new();
        for candidate in candidates {
            let payload = ActionPayload {
                rule: candidate.rule.clone(),
                title: candidate.title.clone(),
                start: candidate.changed_start as u32,
                end: candidate.changed_end as u32,
            };
            let Ok(payload) = serde_json::to_string(&payload) else {
                continue;
            };
            if actions.iter().any(|action| action.payload == payload) {
                continue;
            }
            actions.push(QuickAction {
                title: candidate.title,
                description: "quickfix".to_string(),
                payload,
            });
        }
        actions
    }

    /// Resolve a payload returned by [`Self::code_actions`] into text edits.
    pub fn resolve_code_action_edits(
        &self,
        path: &str,
        text: &str,
        range: Range,
        dialect: CssDialect,
        payload: &str,
    ) -> Vec<TextEdit> {
        if !dialect.is_css_supported() {
            return Vec::new();
        }
        let Ok(payload) = serde_json::from_str::<ActionPayload>(payload) else {
            return Vec::new();
        };
        let map = LineMap::new(text);
        let (start, end) = resolve_byte_range(&map, text, range);
        let candidates = analyze_actions(text, path, file_source(dialect), Some((start, end)));
        let Some(candidate) = candidates.into_iter().find(|candidate| {
            candidate.rule == payload.rule
                && candidate.title == payload.title
                && candidate.changed_start == payload.start as usize
                && candidate.changed_end == payload.end as usize
        }) else {
            return Vec::new();
        };
        let Some(((edit_start, edit_end), new_text)) = diff_edit(text, &candidate.new_text) else {
            return Vec::new();
        };
        vec![TextEdit {
            range: map.range(edit_start, edit_end),
            new_text,
        }]
    }

    /// Locate the `--custom-property` declaration for the symbol at `position`.
    pub fn find_custom_property_definition(
        &self,
        documents: &[(String, String)],
        path: &str,
        text: &str,
        position: Position,
    ) -> Option<(String, Range)> {
        let map = LineMap::new(text);
        let offset = map.resolve(position);
        let occurrences = scan_custom_properties(text);
        let occurrence = occurrence_at(&occurrences, offset)?;
        let name = occurrence.name.clone();

        if let Some(definition) = occurrences
            .iter()
            .find(|item| item.kind == CustomPropertyKind::Definition && item.name == name)
        {
            return Some((
                path.to_string(),
                map.range(definition.start, definition.end),
            ));
        }
        for (document_path, document_text) in documents {
            if document_path == path {
                continue;
            }
            let document_map = LineMap::new(document_text);
            if let Some(definition) = scan_custom_properties(document_text)
                .into_iter()
                .find(|item| item.kind == CustomPropertyKind::Definition && item.name == name)
            {
                return Some((
                    document_path.clone(),
                    document_map.range(definition.start, definition.end),
                ));
            }
        }
        None
    }

    /// Find all `var(--custom-property)` references across synced documents.
    pub fn find_custom_property_references(
        &self,
        documents: &[(String, String)],
        path: &str,
        text: &str,
        position: Position,
    ) -> Vec<(String, Range)> {
        let map = LineMap::new(text);
        let offset = map.resolve(position);
        let occurrences = scan_custom_properties(text);
        let Some(occurrence) = occurrence_at(&occurrences, offset) else {
            return Vec::new();
        };
        let name = occurrence.name.clone();
        let mut references = Vec::new();
        for reference in occurrences
            .iter()
            .filter(|item| item.kind == CustomPropertyKind::Reference && item.name == name)
        {
            references.push((path.to_string(), map.range(reference.start, reference.end)));
        }
        for (document_path, document_text) in documents {
            if document_path == path {
                continue;
            }
            let document_map = LineMap::new(document_text);
            for reference in scan_custom_properties(document_text)
                .into_iter()
                .filter(|item| item.kind == CustomPropertyKind::Reference && item.name == name)
            {
                references.push((
                    document_path.clone(),
                    document_map.range(reference.start, reference.end),
                ));
            }
        }
        references
    }

    /// Rename a custom property declaration and all of its `var()` references
    /// across the supplied synced buffers.
    pub fn rename_custom_property(
        &self,
        documents: &[(String, String)],
        path: &str,
        text: &str,
        position: Position,
        new_name: &str,
    ) -> Vec<(String, Vec<TextEdit>)> {
        let map = LineMap::new(text);
        let offset = map.resolve(position);
        let occurrences = scan_custom_properties(text);
        let Some(occurrence) = occurrence_at(&occurrences, offset) else {
            return Vec::new();
        };
        let old_name = occurrence.name.clone();
        let Some(new_name) = normalize_custom_property_name(new_name) else {
            return Vec::new();
        };
        if new_name == old_name {
            return Vec::new();
        }

        let mut updates = Vec::new();
        let current_edits: Vec<TextEdit> = occurrences
            .iter()
            .filter(|item| item.name == old_name)
            .map(|item| TextEdit {
                range: map.range(item.start, item.end),
                new_text: new_name.clone(),
            })
            .collect();
        if !current_edits.is_empty() {
            updates.push((path.to_string(), current_edits));
        }
        for (document_path, document_text) in documents {
            if document_path == path {
                continue;
            }
            let document_map = LineMap::new(document_text);
            let edits: Vec<TextEdit> = scan_custom_properties(document_text)
                .into_iter()
                .filter(|item| item.name == old_name)
                .map(|item| TextEdit {
                    range: document_map.range(item.start, item.end),
                    new_text: new_name.clone(),
                })
                .collect();
            if !edits.is_empty() {
                updates.push((document_path.clone(), edits));
            }
        }
        updates
    }

    /// Context-aware completion for CSS, SCSS and Less.
    pub fn completion(
        &self,
        _path: &str,
        text: &str,
        position: Position,
        dialect: CssDialect,
        workspace_texts: &[&str],
    ) -> CompletionResult {
        let map = LineMap::new(text);
        let context = completion_context(text, position, &map, dialect.allows_line_comments());
        let current_occurrences = scan_custom_properties(text);
        let custom_names =
            collect_custom_property_names(current_occurrences.as_slice(), workspace_texts);
        let mut items = Vec::new();
        let replacement = context.replacement;

        match context.kind {
            CompletionKind::None => {}
            CompletionKind::Property => {
                let lower = context.prefix.to_ascii_lowercase();
                for info in mdn_data::properties_with_prefix(&lower) {
                    push_item(
                        &mut items,
                        info.name,
                        10,
                        Some(info.syntax.to_string()),
                        Some(info.description.to_string()),
                        info.name,
                        replacement,
                    );
                }
                for name in &custom_names {
                    if custom_name_matches(name, &context.prefix) {
                        push_item(
                            &mut items,
                            name,
                            10,
                            Some("custom property".to_string()),
                            custom_property_documentation(&current_occurrences, text, name),
                            name,
                            replacement,
                        );
                    }
                }
            }
            CompletionKind::Value {
                property,
                property_name,
            } => {
                let mut emitted: Vec<&str> = Vec::new();
                if let Some(info) = property {
                    for value in info.values {
                        if starts_with_ignore_ascii_case(value, &context.prefix) {
                            emitted.push(value);
                            push_item(
                                &mut items,
                                value,
                                12,
                                Some(format!("value for {}", info.name)),
                                Some(format!(
                                    "Value `{}` of the `{}` property. {}",
                                    value, info.name, info.description
                                )),
                                value,
                                replacement,
                            );
                        }
                    }
                }
                for global in CSS_GLOBAL_VALUES {
                    if starts_with_ignore_ascii_case(global, &context.prefix)
                        && !emitted.contains(global)
                    {
                        push_item(
                            &mut items,
                            global,
                            12,
                            Some("CSS-wide keyword".to_string()),
                            mdn_data::global_value_description(global).map(str::to_string),
                            global,
                            replacement,
                        );
                    }
                }
                if context.prefix.starts_with("--") || property_name.starts_with("--") {
                    for name in &custom_names {
                        if custom_name_matches(name, &context.prefix) {
                            push_item(
                                &mut items,
                                name,
                                12,
                                Some("custom property".to_string()),
                                custom_property_documentation(&current_occurrences, text, name),
                                name,
                                replacement,
                            );
                        }
                    }
                }
            }
            CompletionKind::CustomProperty => {
                for name in &custom_names {
                    if custom_name_matches(name, &context.prefix) {
                        push_item(
                            &mut items,
                            name,
                            6,
                            Some("custom property".to_string()),
                            custom_property_documentation(&current_occurrences, text, name),
                            name,
                            replacement,
                        );
                    }
                }
            }
            CompletionKind::Pseudo { classes, elements } => {
                let lower = context.prefix.to_ascii_lowercase();
                if classes {
                    for info in CSS_PSEUDO_CLASSES {
                        if info.name.starts_with(&lower) {
                            push_item(
                                &mut items,
                                info.name,
                                14,
                                Some("pseudo-class".to_string()),
                                Some(info.description.to_string()),
                                info.name,
                                replacement,
                            );
                        }
                    }
                }
                if elements {
                    for info in CSS_PSEUDO_ELEMENTS {
                        if info.name.starts_with(&lower) {
                            push_item(
                                &mut items,
                                info.name,
                                14,
                                Some("pseudo-element".to_string()),
                                Some(info.description.to_string()),
                                info.name,
                                replacement,
                            );
                        }
                    }
                }
            }
            CompletionKind::AtRule => {
                let lower = context.prefix.to_ascii_lowercase();
                for info in CSS_AT_RULES {
                    if info.name.starts_with(&lower) {
                        let label = format!("@{}", info.name);
                        push_item(
                            &mut items,
                            &label,
                            14,
                            Some(info.syntax.to_string()),
                            Some(info.description.to_string()),
                            &label,
                            replacement,
                        );
                    }
                }
            }
        }
        items.sort_by(|left, right| left.label.cmp(&right.label));
        CompletionResult {
            items,
            is_incomplete: false,
        }
    }

    /// MDN documentation hover for properties, values, pseudo-classes,
    /// pseudo-elements, at-rules and custom properties.
    pub fn hover(
        &self,
        _path: &str,
        text: &str,
        position: Position,
        dialect: CssDialect,
    ) -> HoverResult {
        let map = LineMap::new(text);
        let offset = map.resolve(position);
        let lexical = scan_lexical_state(text, offset, dialect.allows_line_comments());
        if lexical.in_comment || lexical.in_string {
            return empty_hover();
        }
        let Some(token) = hover_token_at(text, offset) else {
            return empty_hover();
        };
        let token_text = &text[token.name_start..token.end];
        let range = map.range(token.range_start, token.end);
        let markdown = match token.prefix {
            HoverPrefix::AtRule => {
                let lower = token_text.to_ascii_lowercase();
                mdn_data::at_rule(&lower).map(at_rule_markdown)
            }
            HoverPrefix::PseudoClass => {
                let lower = token_text.to_ascii_lowercase();
                mdn_data::pseudo_class(&lower)
                    .map(|info| pseudo_markdown(":", info.name, info.description))
                    .or_else(|| {
                        mdn_data::pseudo_element(&lower)
                            .map(|info| pseudo_markdown(":", info.name, info.description))
                    })
            }
            HoverPrefix::PseudoElement => {
                let lower = token_text.to_ascii_lowercase();
                mdn_data::pseudo_element(&lower)
                    .map(|info| pseudo_markdown("::", info.name, info.description))
            }
            HoverPrefix::None => {
                if token_text.starts_with("--") {
                    Some(custom_property_markdown(text, token_text))
                } else {
                    hover_ident_markdown(text, token.name_start, token_text, dialect)
                }
            }
        };
        match markdown {
            Some(contents) => HoverResult {
                contents,
                range: Some(range),
            },
            None => empty_hover(),
        }
    }
}

fn empty_hover() -> HoverResult {
    HoverResult {
        contents: String::new(),
        range: None,
    }
}

fn format_options(source: CssFileSource, tab_size: u32, insert_spaces: bool) -> CssFormatOptions {
    let indent_width = u8::try_from(tab_size)
        .ok()
        .and_then(|width| IndentWidth::try_from(width.min(24)).ok())
        .unwrap_or_default();
    CssFormatOptions::new(source)
        .with_indent_style(if insert_spaces {
            IndentStyle::Space
        } else {
            IndentStyle::Tab
        })
        .with_indent_width(indent_width)
}

fn text_size_to_usize(size: TextSize) -> usize {
    usize::try_from(u32::from(size)).unwrap_or(0)
}

fn text_range(start: usize, end: usize) -> TextRange {
    TextRange::new(
        TextSize::from(u32::try_from(start).unwrap_or(u32::MAX)),
        TextSize::from(u32::try_from(end).unwrap_or(u32::MAX)),
    )
}

fn resolve_byte_range(map: &LineMap, text: &str, range: Range) -> (usize, usize) {
    let start = map.resolve(range.start).min(text.len());
    let end = map.resolve(range.end).min(text.len());
    if start <= end {
        (start, end)
    } else {
        (end, start)
    }
}

fn severity_name(severity: Severity) -> &'static str {
    match severity {
        Severity::Fatal | Severity::Error => "error",
        Severity::Warning => "warning",
        Severity::Information => "info",
        Severity::Hint => "hint",
    }
}

fn diagnostic_message<D: Diagnostic + ?Sized>(diagnostic: &D) -> String {
    struct Message<'a, D: Diagnostic + ?Sized>(&'a D);
    impl<D: Diagnostic + ?Sized> std::fmt::Display for Message<'_, D> {
        fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            self.0.description(formatter)
        }
    }
    Message(diagnostic).to_string()
}

fn convert_diagnostic<D: Diagnostic + ?Sized>(diagnostic: &D, map: &LineMap) -> LanguageDiagnostic {
    let span = diagnostic.location().span;
    let (start, end) = span
        .map(|span| {
            (
                text_size_to_usize(span.start()),
                text_size_to_usize(span.end()),
            )
        })
        .unwrap_or((0, 0));
    let range = map.range(start, end);
    LanguageDiagnostic {
        code: diagnostic
            .category()
            .map(|category| category.name().to_string())
            .unwrap_or_default(),
        message: diagnostic_message(diagnostic),
        severity: severity_name(diagnostic.severity()).to_string(),
        start_line: range.start.line,
        start_column: range.start.character,
        end_line: range.end.line,
        end_column: range.end.character,
    }
}

#[derive(Debug, Serialize, Deserialize)]
struct ActionPayload {
    rule: String,
    title: String,
    start: u32,
    end: u32,
}

struct ActionCandidate {
    rule: String,
    title: String,
    changed_start: usize,
    changed_end: usize,
    new_text: String,
}

fn analyze_actions(
    text: &str,
    path: &str,
    source: CssFileSource,
    requested: Option<(usize, usize)>,
) -> Vec<ActionCandidate> {
    let options = CssParserOptions::from(&source);
    let parsed = parse_css(text, source, options);
    let filter = lint_filter(requested.map(|(start, end)| text_range(start, end)));
    let root = parsed.tree();
    let analyzer_options = AnalyzerOptions::default().with_file_path(path.to_string());
    let services = CssAnalyzerServices::default().with_file_source(source);
    let mut candidates = Vec::new();
    let _ = analyze(&root, filter, &analyzer_options, services, &[], |signal| {
        for action in signal.actions(ActionFilter::rule_fix()) {
            if action.applicability != Applicability::Always {
                continue;
            }
            let rule = action
                .rule_name
                .map(|(group, name)| format!("{group}/{name}"))
                .unwrap_or_default();
            let title: String = action
                .message
                .0
                .iter()
                .map(|node| node.content.as_str())
                .collect();
            let mutation = action.mutation;
            let text_edit = action.text_edit;
            let Some((changed, edit)) = text_edit.or_else(|| mutation.to_text_range_and_edit())
            else {
                continue;
            };
            let changed_start = text_size_to_usize(changed.start());
            let changed_end = text_size_to_usize(changed.end());
            if let Some((request_start, request_end)) = requested
                && !ranges_intersect(request_start, request_end, changed_start, changed_end)
            {
                continue;
            }
            candidates.push(ActionCandidate {
                rule,
                title,
                changed_start,
                changed_end,
                new_text: edit.new_string(text),
            });
        }
        ControlFlow::<Never>::Continue(())
    });
    candidates
}

fn ranges_intersect(
    first_start: usize,
    first_end: usize,
    second_start: usize,
    second_end: usize,
) -> bool {
    if first_start == first_end {
        return second_start <= first_start && first_start <= second_end;
    }
    if second_start == second_end {
        return first_start <= second_start && second_start <= first_end;
    }
    first_start < second_end && second_start < first_end
}

fn diff_edit(old: &str, new: &str) -> Option<((usize, usize), String)> {
    if old == new {
        return None;
    }
    let old_bytes = old.as_bytes();
    let new_bytes = new.as_bytes();
    let mut prefix = 0usize;
    while prefix < old_bytes.len()
        && prefix < new_bytes.len()
        && old_bytes[prefix] == new_bytes[prefix]
    {
        prefix += 1;
    }
    while prefix > 0 && !old.is_char_boundary(prefix) {
        prefix -= 1;
    }
    let mut old_end = old_bytes.len();
    let mut new_end = new_bytes.len();
    while old_end > prefix && new_end > prefix && old_bytes[old_end - 1] == new_bytes[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    while old_end < old.len() && !old.is_char_boundary(old_end) {
        old_end += 1;
    }
    while new_end < new.len() && !new.is_char_boundary(new_end) {
        new_end += 1;
    }
    Some(((prefix, old_end), new[prefix..new_end].to_string()))
}

// ---------------------------------------------------------------------------
// Custom property scanning
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CustomPropertyKind {
    Definition,
    Reference,
}

#[derive(Debug, Clone)]
struct CustomPropertyOccurrence {
    name: String,
    start: usize,
    end: usize,
    kind: CustomPropertyKind,
}

fn is_ident_char(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || ch == '_' || ch == '-' || !ch.is_ascii()
}

fn scan_custom_properties(text: &str) -> Vec<CustomPropertyOccurrence> {
    let bytes = text.as_bytes();
    let len = text.len();
    let mut occurrences = Vec::new();
    let mut index = 0usize;
    while index < len {
        let byte = bytes[index];
        if byte == b'/' && bytes.get(index + 1) == Some(&b'*') {
            index += 2;
            while index < len {
                if bytes[index] == b'*' && bytes.get(index + 1) == Some(&b'/') {
                    index += 2;
                    break;
                }
                index += 1;
            }
            continue;
        }
        if byte == b'"' || byte == b'\'' {
            let quote = byte;
            index += 1;
            while index < len {
                if bytes[index] == b'\\' {
                    index += 2;
                    continue;
                }
                if bytes[index] == quote {
                    index += 1;
                    break;
                }
                index += 1;
            }
            continue;
        }
        if (byte == b'v' || byte == b'V')
            && bytes
                .get(index..index.saturating_add(4))
                .is_some_and(|slice| slice.eq_ignore_ascii_case(b"var("))
            && (index == 0 || !previous_is_ident(text, index))
        {
            let mut cursor = index + 4;
            while cursor < len && bytes[cursor].is_ascii_whitespace() {
                cursor += 1;
            }
            if bytes.get(cursor) == Some(&b'-') && bytes.get(cursor + 1) == Some(&b'-') {
                let start = cursor;
                let end = ident_end(text, start + 2);
                if end > start + 2 {
                    occurrences.push(CustomPropertyOccurrence {
                        name: text[start..end].to_string(),
                        start,
                        end,
                        kind: CustomPropertyKind::Reference,
                    });
                    index = end;
                    continue;
                }
            }
            index += 4;
            continue;
        }
        if byte == b'-' && bytes.get(index + 1) == Some(&b'-') && index + 2 < len {
            let previous_ok = index == 0 || {
                let previous = bytes[index - 1];
                previous.is_ascii_whitespace() || matches!(previous, b'{' | b';' | b'}')
            };
            if previous_ok {
                let start = index;
                let end = ident_end(text, start + 2);
                if end > start + 2 {
                    let mut cursor = end;
                    while cursor < len && bytes[cursor].is_ascii_whitespace() {
                        cursor += 1;
                    }
                    if bytes.get(cursor) == Some(&b':') {
                        occurrences.push(CustomPropertyOccurrence {
                            name: text[start..end].to_string(),
                            start,
                            end,
                            kind: CustomPropertyKind::Definition,
                        });
                        index = end;
                        continue;
                    }
                }
            }
        }
        index += 1;
    }
    occurrences
}

fn previous_is_ident(text: &str, index: usize) -> bool {
    text[..index].chars().next_back().is_some_and(is_ident_char)
}

fn ident_end(text: &str, mut index: usize) -> usize {
    while index < text.len() {
        let Some(ch) = text[index..].chars().next() else {
            break;
        };
        if is_ident_char(ch) {
            index += ch.len_utf8();
        } else {
            break;
        }
    }
    index
}

fn occurrence_at(
    occurrences: &[CustomPropertyOccurrence],
    offset: usize,
) -> Option<&CustomPropertyOccurrence> {
    occurrences
        .iter()
        .find(|item| offset >= item.start && offset < item.end)
        .or_else(|| occurrences.iter().find(|item| offset == item.end))
}

fn custom_property_value(text: &str, definition_start: usize) -> Option<String> {
    let bytes = text.as_bytes();
    let len = text.len();
    let colon_offset = text.get(definition_start..)?.find(':')?;
    let colon = definition_start + colon_offset;
    let mut index = colon + 1;
    while index < len && bytes[index].is_ascii_whitespace() {
        index += 1;
    }
    let value_start = index;
    let mut depth = 0i32;
    while index < len {
        let byte = bytes[index];
        if byte == b'/' && bytes.get(index + 1) == Some(&b'*') {
            index += 2;
            while index < len {
                if bytes[index] == b'*' && bytes.get(index + 1) == Some(&b'/') {
                    index += 2;
                    break;
                }
                index += 1;
            }
            continue;
        }
        if byte == b'"' || byte == b'\'' {
            let quote = byte;
            index += 1;
            while index < len {
                if bytes[index] == b'\\' {
                    index += 2;
                    continue;
                }
                if bytes[index] == quote {
                    index += 1;
                    break;
                }
                index += 1;
            }
            continue;
        }
        match byte {
            b'(' => depth += 1,
            b')' => depth -= 1,
            b';' if depth <= 0 => break,
            b'}' if depth <= 0 => break,
            _ => {}
        }
        index += 1;
    }
    let end = index.min(len);
    let value = text.get(value_start..end)?.trim();
    (!value.is_empty()).then(|| value.to_string())
}

fn normalize_custom_property_name(name: &str) -> Option<String> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return None;
    }
    let normalized = if trimmed.starts_with("--") {
        trimmed.to_string()
    } else {
        format!("--{trimmed}")
    };
    let suffix = normalized.strip_prefix("--")?;
    if suffix.is_empty() || !suffix.chars().all(is_ident_char) {
        return None;
    }
    Some(normalized)
}

fn collect_custom_property_names(
    current_occurrences: &[CustomPropertyOccurrence],
    workspace_texts: &[&str],
) -> Vec<String> {
    let mut names: Vec<String> = current_occurrences
        .iter()
        .filter(|item| item.kind == CustomPropertyKind::Definition)
        .map(|item| item.name.clone())
        .collect();
    for workspace_text in workspace_texts {
        for occurrence in scan_custom_properties(workspace_text) {
            if occurrence.kind == CustomPropertyKind::Definition {
                names.push(occurrence.name);
            }
        }
    }
    names.sort();
    names.dedup();
    names
}

fn custom_name_matches(name: &str, prefix: &str) -> bool {
    if prefix.is_empty() || name.starts_with(prefix) {
        return true;
    }
    !prefix.starts_with("--")
        && name
            .strip_prefix("--")
            .is_some_and(|rest| rest.starts_with(prefix))
}

fn custom_property_documentation(
    occurrences: &[CustomPropertyOccurrence],
    text: &str,
    name: &str,
) -> Option<String> {
    let definition = occurrences
        .iter()
        .find(|item| item.kind == CustomPropertyKind::Definition && item.name == name)?;
    let value = custom_property_value(text, definition.start)?;
    Some(format!(
        "CSS custom property `{name}` defined as `{name}: {value};`."
    ))
}

fn custom_property_markdown(text: &str, name: &str) -> String {
    let occurrences = scan_custom_properties(text);
    let value = occurrences
        .iter()
        .find(|item| item.kind == CustomPropertyKind::Definition && item.name == name)
        .and_then(|definition| custom_property_value(text, definition.start));
    match value {
        Some(value) => {
            format!("**`{name}`**\n\nCSS custom property.\n\n```css\n{name}: {value};\n```")
        }
        None => format!("**`{name}`**\n\nCSS custom property."),
    }
}

// ---------------------------------------------------------------------------
// Completion context and items
// ---------------------------------------------------------------------------

#[derive(Debug, Clone)]
enum CompletionKind {
    None,
    Property,
    Value {
        property: Option<&'static CssPropertyInfo>,
        property_name: String,
    },
    CustomProperty,
    Pseudo {
        classes: bool,
        elements: bool,
    },
    AtRule,
}

struct CompletionContext {
    kind: CompletionKind,
    prefix: String,
    replacement: Range,
}

fn is_prefix_char(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '%') || !ch.is_ascii()
}

fn prefix_start_at(text: &str, caret: usize) -> usize {
    let mut start = caret.min(text.len());
    while start > 0 {
        let Some(ch) = text[..start].chars().next_back() else {
            break;
        };
        if is_prefix_char(ch) {
            start -= ch.len_utf8();
        } else {
            break;
        }
    }
    start
}

fn is_property_like(name: &str) -> bool {
    if name.is_empty() || !name.chars().all(is_ident_char) {
        return false;
    }
    if name.starts_with("--") {
        return true;
    }
    let lower = name.to_ascii_lowercase();
    mdn_data::property(&lower).is_some() || name.starts_with('-')
}

fn completion_context(
    text: &str,
    position: Position,
    map: &LineMap,
    allow_line_comments: bool,
) -> CompletionContext {
    let caret = map.resolve(position).min(text.len());
    let none = || CompletionContext {
        kind: CompletionKind::None,
        prefix: String::new(),
        replacement: Range::new(map.position(caret), map.position(caret)),
    };
    let state = scan_lexical_state(text, caret, allow_line_comments);
    if state.in_comment || state.in_string {
        return none();
    }
    let prefix_start = prefix_start_at(text, caret);
    let prefix = text[prefix_start..caret].to_string();
    let before = &text[..prefix_start];
    let replacement = map.range(prefix_start, caret);

    if before.ends_with('@') {
        let replacement_start = prefix_start.saturating_sub(1);
        return CompletionContext {
            kind: CompletionKind::AtRule,
            prefix,
            replacement: map.range(replacement_start, caret),
        };
    }

    let trimmed_before = before.trim_end();
    if let Some(head) = trimmed_before.strip_suffix('(') {
        let head = head.trim_end();
        let head_bytes = head.as_bytes();
        if head_bytes.len() >= 3 && head_bytes[head_bytes.len() - 3..].eq_ignore_ascii_case(b"var")
        {
            let boundary_ok = head_bytes.len() == 3 || {
                let prefix_part = &head[..head.len() - 3];
                prefix_part
                    .chars()
                    .next_back()
                    .is_none_or(|ch| !is_ident_char(ch))
            };
            if boundary_ok {
                return CompletionContext {
                    kind: CompletionKind::CustomProperty,
                    prefix,
                    replacement,
                };
            }
        }
    }

    let statement = if state.statement_start <= prefix_start {
        &text[state.statement_start..prefix_start]
    } else {
        ""
    };
    if state.brace_depth > 0
        && let Some(colon) = statement.find(':')
    {
        let name = statement[..colon].trim();
        if is_property_like(name) {
            let lower = name.to_ascii_lowercase();
            return CompletionContext {
                kind: CompletionKind::Value {
                    property: mdn_data::property(&lower),
                    property_name: lower,
                },
                prefix,
                replacement,
            };
        }
    }

    if before.ends_with("::") {
        return CompletionContext {
            kind: CompletionKind::Pseudo {
                classes: false,
                elements: true,
            },
            prefix,
            replacement,
        };
    }
    if before.ends_with(':') {
        return CompletionContext {
            kind: CompletionKind::Pseudo {
                classes: true,
                elements: true,
            },
            prefix,
            replacement,
        };
    }

    if state.brace_depth > 0 {
        let previous = before.trim_end().chars().next_back();
        if matches!(previous, Some('{') | Some(';') | Some('}')) {
            return CompletionContext {
                kind: CompletionKind::Property,
                prefix,
                replacement,
            };
        }
    }
    none()
}

fn starts_with_ignore_ascii_case(haystack: &str, needle: &str) -> bool {
    needle.is_empty()
        || (haystack.len() >= needle.len()
            && haystack.as_bytes()[..needle.len()].eq_ignore_ascii_case(needle.as_bytes()))
}

fn push_item(
    items: &mut Vec<CompletionItem>,
    label: &str,
    kind: u32,
    detail: Option<String>,
    documentation: Option<String>,
    insert_text: &str,
    replacement: Range,
) {
    items.push(CompletionItem {
        label: label.to_string(),
        kind: Some(kind),
        detail,
        documentation,
        insert_text: insert_text.to_string(),
        replacement_range: replacement,
        additional_text_edits: Vec::new(),
        sort_text: None,
        filter_text: None,
        preselect: false,
        resolve_data: None,
    });
}

// ---------------------------------------------------------------------------
// Lexical scanning shared by completion and hover
// ---------------------------------------------------------------------------

struct LexState {
    in_comment: bool,
    in_string: bool,
    brace_depth: i32,
    statement_start: usize,
}

fn scan_lexical_state(text: &str, limit: usize, allow_line_comments: bool) -> LexState {
    let bytes = text.as_bytes();
    let limit = limit.min(bytes.len());
    let mut index = 0usize;
    let mut in_comment = false;
    let mut quote: Option<u8> = None;
    let mut depth = 0i32;
    let mut statement_start = 0usize;
    while index < limit {
        if in_comment {
            if bytes[index] == b'*' && bytes.get(index + 1) == Some(&b'/') {
                index += 2;
                in_comment = false;
            } else {
                index += 1;
            }
            continue;
        }
        if let Some(active_quote) = quote {
            if bytes[index] == b'\\' {
                index += 2;
                continue;
            }
            if bytes[index] == active_quote {
                quote = None;
            }
            index += 1;
            continue;
        }
        let byte = bytes[index];
        if byte == b'/' && bytes.get(index + 1) == Some(&b'*') {
            in_comment = true;
            index += 2;
            continue;
        }
        if allow_line_comments && byte == b'/' && bytes.get(index + 1) == Some(&b'/') {
            index += 2;
            while index < limit && bytes[index] != b'\n' && bytes[index] != b'\r' {
                index += 1;
            }
            continue;
        }
        if byte == b'"' || byte == b'\'' {
            quote = Some(byte);
            index += 1;
            continue;
        }
        match byte {
            b'{' => {
                depth += 1;
                statement_start = index + 1;
            }
            b'}' => {
                depth = (depth - 1).max(0);
                statement_start = index + 1;
            }
            b';' => {
                statement_start = index + 1;
            }
            _ => {}
        }
        index += 1;
    }
    LexState {
        in_comment,
        in_string: quote.is_some(),
        brace_depth: depth,
        statement_start,
    }
}

// ---------------------------------------------------------------------------
// Hover
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum HoverPrefix {
    None,
    AtRule,
    PseudoClass,
    PseudoElement,
}

struct HoverToken {
    name_start: usize,
    end: usize,
    range_start: usize,
    prefix: HoverPrefix,
}

fn hover_token_at(text: &str, offset: usize) -> Option<HoverToken> {
    let bytes = text.as_bytes();
    let len = text.len();
    let offset = offset.min(len);
    if offset < len && bytes[offset] == b'@' {
        let end = ident_end(text, offset + 1);
        if end > offset + 1 {
            return Some(HoverToken {
                name_start: offset + 1,
                end,
                range_start: offset,
                prefix: HoverPrefix::AtRule,
            });
        }
        return None;
    }
    if offset < len && bytes[offset] == b':' {
        let mut colons = 0usize;
        while offset + colons < len && bytes[offset + colons] == b':' && colons < 2 {
            colons += 1;
        }
        let end = ident_end(text, offset + colons);
        if end > offset + colons {
            return Some(HoverToken {
                name_start: offset + colons,
                end,
                range_start: offset,
                prefix: if colons == 2 {
                    HoverPrefix::PseudoElement
                } else {
                    HoverPrefix::PseudoClass
                },
            });
        }
        return None;
    }
    let mut start = offset;
    while start > 0 {
        let previous = text[..start].chars().next_back()?;
        if is_ident_char(previous) {
            start -= previous.len_utf8();
        } else {
            break;
        }
    }
    let mut end = offset;
    while end < len {
        let next = text[end..].chars().next()?;
        if is_ident_char(next) {
            end += next.len_utf8();
        } else {
            break;
        }
    }
    if start == end {
        return None;
    }
    if start > 0 && bytes[start - 1] == b'@' {
        return Some(HoverToken {
            name_start: start,
            end,
            range_start: start - 1,
            prefix: HoverPrefix::AtRule,
        });
    }
    if start > 0 && bytes[start - 1] == b':' {
        let double_colon = start >= 2 && bytes[start - 2] == b':';
        return Some(HoverToken {
            name_start: start,
            end,
            range_start: if double_colon { start - 2 } else { start - 1 },
            prefix: if double_colon {
                HoverPrefix::PseudoElement
            } else {
                HoverPrefix::PseudoClass
            },
        });
    }
    Some(HoverToken {
        name_start: start,
        end,
        range_start: start,
        prefix: HoverPrefix::None,
    })
}

fn property_markdown(info: &CssPropertyInfo) -> String {
    format!(
        "**`{}`**\n\n{}\n\n```css\n{}: {};\n```",
        info.name, info.description, info.name, info.syntax
    )
}

fn value_markdown(info: Option<&CssPropertyInfo>, property_name: &str, value: &str) -> String {
    match info {
        Some(info) => format!(
            "**`{}: {}`**\n\nValue `{}` of the `{}` property.\n\n{}",
            info.name, value, value, info.name, info.description
        ),
        None => format!(
            "**`{}`**\n\nValue `{}` for the `{}` property.",
            value, value, property_name
        ),
    }
}

fn pseudo_markdown(prefix: &str, name: &str, description: &str) -> String {
    format!("**`{prefix}{name}`**\n\n{description}")
}

fn at_rule_markdown(info: &mdn_data::CssAtRuleInfo) -> String {
    format!(
        "**`@{}`**\n\n```css\n{}\n```\n\n{}",
        info.name, info.syntax, info.description
    )
}

fn hover_ident_markdown(
    text: &str,
    token_start: usize,
    token_name: &str,
    dialect: CssDialect,
) -> Option<String> {
    let state = scan_lexical_state(text, token_start, dialect.allows_line_comments());
    let statement = if state.statement_start <= token_start {
        &text[state.statement_start..token_start]
    } else {
        ""
    };
    if let Some(colon) = statement.find(':') {
        let property_name = statement[..colon].trim();
        if is_property_like(property_name) {
            let lower_property = property_name.to_ascii_lowercase();
            let info = mdn_data::property(&lower_property);
            if let Some(info) = info
                && info
                    .values
                    .iter()
                    .any(|value| value.eq_ignore_ascii_case(token_name))
            {
                return Some(value_markdown(Some(info), info.name, token_name));
            }
            let lower_token = token_name.to_ascii_lowercase();
            if let Some(description) = mdn_data::global_value_description(&lower_token) {
                let owner = info.map(|info| info.name).unwrap_or(&lower_property);
                return Some(format!(
                    "**`{lower_token}`**\n\n{description} Used as a value for `{owner}`."
                ));
            }
            return None;
        }
    }
    let lower_token = token_name.to_ascii_lowercase();
    if let Some(info) = mdn_data::property(&lower_token) {
        return Some(property_markdown(info));
    }
    if let Some(description) = mdn_data::global_value_description(&lower_token) {
        return Some(format!("**`{lower_token}`**\n\n{description}"));
    }
    None
}

// ---------------------------------------------------------------------------
// UTF-16 line map
// ---------------------------------------------------------------------------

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
