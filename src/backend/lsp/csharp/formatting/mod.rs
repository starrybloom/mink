//! On-demand C# document formatting via CSharpier (milestone 14, #83).
//!
//! Formatting runs CSharpier exactly once per explicit request as a one-shot
//! child process: the synced buffer is piped to stdin, the document's
//! directory is the working directory (so project `.csharpierrc` and
//! `.editorconfig` context applies), and stdout becomes a bounded
//! edit script. Nothing is ever written to disk; unchanged output is reported
//! as a no-op.
//!
//! [`format_snapshot`] is the entry point for the language session: it formats
//! the snapshot text and version, then re-checks the document version through
//! the caller's closure before returning edits, so text edited while CSharpier
//! ran is never clobbered.

mod diff;
mod resolve;
mod run;
mod types;

pub use diff::compute_format_result;
pub use resolve::{
    CSHARPIER_EXECUTABLE, CSHARPIER_SHIM, DOTNET_EXECUTABLE, FormatCommand, format_args,
    resolve_command, resolve_command_in, resolve_program,
};
pub use run::{DEFAULT_FORMAT_TIMEOUT, MAX_FORMAT_OUTPUT, run_formatter, run_formatter_bounded};
pub use types::{FormatError, FormatResult};

use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

fn document_dir(path: &Path) -> &Path {
    match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    }
}

/// Format `text` as the C# document at `path` without reading or writing the
/// file on disk. The formatter directory is an optional bundled/explicit
/// CSharpier location searched before PATH and installed tools.
pub async fn format_text(
    path: &Path,
    text: &str,
    formatter_dir: Option<&Path>,
    timeout: Duration,
) -> Result<FormatResult, FormatError> {
    let command = resolve_command(path, formatter_dir)?;
    let formatted = run_formatter(&command, document_dir(path), text, timeout)?;
    Ok(compute_format_result(text, &formatted))
}

/// Format one synced buffer snapshot.
///
/// `still_current` is evaluated once after CSharpier returns and must yield
/// the document's current synced version (or `None` when it was closed). If
/// the version moved while formatting ran, the result is discarded with
/// [`FormatError::StaleDocument`] so the caller keeps the latest text and no
/// stale edit is applied.
pub async fn format_snapshot(
    path: &Path,
    text: &str,
    version: i64,
    still_current: impl FnOnce() -> Option<i64>,
    formatter_dir: Option<&Path>,
    timeout: Duration,
) -> Result<FormatResult, FormatError> {
    format_shared_snapshot(
        path, Arc::new(text.to_owned()), version, still_current, formatter_dir, timeout,
    )
}

pub(crate) fn format_shared_snapshot(
    path: &Path,
    text: Arc<String>,
    version: i64,
    still_current: impl FnOnce() -> Option<i64>,
    formatter_dir: Option<&Path>,
    timeout: Duration,
) -> Result<FormatResult, FormatError> {
    let command = resolve_command(path, formatter_dir)?;
    let formatted = run::run_shared(
        &command, document_dir(path), Arc::clone(&text), timeout, MAX_FORMAT_OUTPUT,
    )?;
    match still_current() {
        Some(current) if current == version => Ok(compute_format_result(&text, &formatted)),
        Some(current) => Err(FormatError::StaleDocument {
            message: format!(
                "{} changed while formatting (requested version {version}, current version \
                 {current}); the latest text was kept",
                path.display()
            ),
        }),
        None => Err(FormatError::StaleDocument {
            message: format!(
                "{} was closed while formatting; the formatting result was discarded",
                path.display()
            ),
        }),
    }
}
