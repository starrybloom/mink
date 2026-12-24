//! Lean UniFFI diagnostic record shared by companion providers.

/// One diagnostic reported by a companion language tool or local validator.
///
/// Positions are zero-based UTF-16 coordinates, matching
/// [`crate::csharp::LanguageDiagnostic`] and the LSP wire format.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CompanionDiagnostic {
    /// Diagnostic provider name, e.g. `TypeScript`, `YAML` or `JSON`.
    pub source: String,
    /// Stable diagnostic code such as `JSON001`, `YAML001` or a server code.
    pub code: String,
    pub message: String,
    /// `error`, `warning` or `info`.
    pub severity: String,
    /// Document path the diagnostic belongs to.
    pub path: String,
    pub start_line: u32,
    pub start_column: u32,
    pub end_line: u32,
    pub end_column: u32,
}
