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
pub mod code_actions;
pub mod completion;
pub mod diagnostics;
pub mod edits;
pub mod formatting;
pub mod hover;
pub mod listener;
pub mod navigation;
pub mod process;
pub mod protocol;
pub mod rename;
pub mod requests;
pub mod resolver;
pub mod service;
pub mod session;
pub mod signature;
pub mod spec;

pub use completion::{CompletionItem, CompletionResult, TextEdit};
pub use diagnostics::{DiagnosticsReconciler, DiagnosticsSummary, ReportRejection};
pub use listener::{LanguageDiagnostic, LanguageListener};
pub use navigation::{
    DeclarationCounts, DeclarationSite, NavigationOperation, NavigationResult, NavigationStatus,
    NavigationTarget, OriginSymbol, PeekPreview, PeekResult, ReferenceDocumentState,
    ReferenceGroup, ReferenceQuery, ReferenceRow, ReferenceSearchPage, ReferenceSearchStatus,
    ReferenceSearchValidation, UsageCountState, UsageCountValue,
};
pub use process::{RoslynHandle, RoslynOptions};
pub use resolver::{ResolveEnv, RoslynCommand};
pub use service::{CSharpSession, HoverResult, LspError, QuickAction, ReviewChange};
pub use session::LanguageSession;
pub use spec::SPEC;
