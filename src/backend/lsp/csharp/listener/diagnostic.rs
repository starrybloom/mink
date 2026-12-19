//! Lean UniFFI diagnostic record delivered to [`super::LanguageListener`].

use serde_json::Value;

use crate::csharp::requests::Diagnostic;

/// One diagnostic item reported to Swift. Positions are zero-based UTF-16
/// coordinates, matching the editor buffer and the LSP wire format.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LanguageDiagnostic {
    /// Diagnostic code (`CS0103`, `IDE0005`, ...); empty when the server sent
    /// none.
    pub code: String,
    pub message: String,
    /// `error`, `warning`, `info` or `hint`.
    pub severity: String,
    pub start_line: u32,
    pub start_column: u32,
    pub end_line: u32,
    pub end_column: u32,
}

impl From<&Diagnostic> for LanguageDiagnostic {
    fn from(diagnostic: &Diagnostic) -> Self {
        Self {
            code: diagnostic_code(diagnostic.code.as_ref()),
            message: diagnostic.message.clone(),
            severity: severity_name(diagnostic.severity).to_string(),
            start_line: diagnostic.range.start.line,
            start_column: diagnostic.range.start.character,
            end_line: diagnostic.range.end.line,
            end_column: diagnostic.range.end.character,
        }
    }
}

fn diagnostic_code(code: Option<&Value>) -> String {
    match code {
        None | Some(Value::Null) => String::new(),
        Some(Value::String(text)) => text.clone(),
        Some(other) => other.to_string(),
    }
}

/// LSP severities: 1 Error, 2 Warning, 3 Information, 4 Hint. Missing
/// severities are treated as errors, matching the diagnostics summary counts.
fn severity_name(severity: Option<u32>) -> &'static str {
    match severity {
        Some(2) => "warning",
        Some(3) => "info",
        Some(4) => "hint",
        Some(1) | None => "error",
        Some(_) => "info",
    }
}
