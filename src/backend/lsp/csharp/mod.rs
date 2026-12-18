//! C# language server: descriptor, Roslyn launch command resolution, and the
//! Roslyn LSP client engine.
//!
//! The official Roslyn language server is
//! `Microsoft.CodeAnalysis.LanguageServer`, a .NET tool speaking LSP over
//! stdio. It takes no `initializationOptions`, supports incremental sync and
//! both push and pull diagnostics.
//!
//! The client engine is headless: no UI, no Swift dependency. The production
//! worker is wired in `process`; the session state machine lives in `session`.

pub mod capabilities;
pub mod diagnostics;
pub mod process;
pub mod protocol;
pub mod requests;
pub mod resolver;
pub mod session;
pub mod spec;

pub use diagnostics::{DiagnosticsReconciler, DiagnosticsSummary, ReportRejection};
pub use process::{RoslynHandle, RoslynOptions};
pub use resolver::{ResolveEnv, RoslynCommand};
pub use session::LanguageSession;
pub use spec::SPEC;
