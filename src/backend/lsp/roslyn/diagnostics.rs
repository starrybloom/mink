//! Diagnostics reconciliation: push (`textDocument/publishDiagnostics`) and
//! pull (`textDocument/diagnostic`, including `relatedDocuments`) reports are
//! folded into per-provider state, guarded by document version and closure,
//! and emitted as [`mink_runtime::events::LspDiagnosticsUpdated`] events.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use mink_runtime::events::{
    LspDiagnosticsUpdated, LspServerState, LspServerStateChanged, dispatch,
};

use super::requests::{Diagnostic, file_uri};
use super::session::{PullAnswer, PullPublish, SessionNotification};

/// Aggregate diagnostic counts for one document URI.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct DiagnosticsSummary {
    pub error_count: u32,
    pub warning_count: u32,
}

/// Why a pushed or pulled report was discarded.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReportRejection {
    /// The document was closed; late statements about it are never shown.
    Closed,
    /// The report was produced for an older document version.
    Stale {
        report_version: i64,
        current_version: i64,
    },
}

/// Per-provider diagnostics state for one language.
///
/// Diagnostics from multiple providers (for example Roslyn plus a future
/// spell-checker) are stored independently per document and aggregated into
/// the counts published to the UI. An empty report clears only the reporting
/// provider's entries; other providers survive.
#[derive(Debug, Clone)]
pub struct DiagnosticsReconciler {
    language: String,
    provider: String,
    /// Known open documents and their latest version (some servers omit it).
    versions: BTreeMap<String, Option<i64>>,
    /// Explicitly closed URIs, retained so late reports are rejected.
    closed: BTreeSet<String>,
    /// uri -> provider -> diagnostics.
    reports: BTreeMap<String, BTreeMap<String, Vec<Diagnostic>>>,
}

impl DiagnosticsReconciler {
    pub fn new(language: impl Into<String>, provider: impl Into<String>) -> Self {
        Self {
            language: language.into(),
            provider: provider.into(),
            versions: BTreeMap::new(),
            closed: BTreeSet::new(),
            reports: BTreeMap::new(),
        }
    }

    pub fn language(&self) -> &str {
        &self.language
    }

    pub fn provider(&self) -> &str {
        &self.provider
    }

    /// Record that a document opened (or track a fresh version).
    pub fn open_document(&mut self, uri: &str, version: Option<i64>) {
        self.closed.remove(uri);
        self.versions.insert(uri.to_string(), version);
    }

    /// Update the known version of an already open document.
    pub fn update_version(&mut self, uri: &str, version: i64) {
        if !self.closed.contains(uri) {
            self.versions.insert(uri.to_string(), Some(version));
        }
    }

    /// Close a document: drop its entries, reject future stale reports and
    /// publish a zero count so the UI clears it.
    pub fn close_document(&mut self, uri: &str) -> Option<DiagnosticsSummary> {
        let tracked = self.versions.remove(uri).is_some();
        let had_entries = self.reports.remove(uri).is_some();
        self.closed.insert(uri.to_string());
        if tracked || had_entries {
            let summary = DiagnosticsSummary::default();
            self.publish(uri, summary);
            Some(summary)
        } else {
            None
        }
    }

    /// Diagnostics currently stored for one provider.
    pub fn diagnostics_for(&self, uri: &str, provider: &str) -> &[Diagnostic] {
        self.reports
            .get(uri)
            .and_then(|providers| providers.get(provider))
            .map(Vec::as_slice)
            .unwrap_or(&[])
    }

    /// Aggregate counts currently stored for a document.
    pub fn summary_for(&self, uri: &str) -> DiagnosticsSummary {
        self.count_providers(uri)
    }

    fn count_providers(&self, uri: &str) -> DiagnosticsSummary {
        let Some(providers) = self.reports.get(uri) else {
            return DiagnosticsSummary::default();
        };
        let mut summary = DiagnosticsSummary::default();
        for diagnostics in providers.values() {
            for diagnostic in diagnostics {
                match diagnostic.severity {
                    Some(2) => summary.warning_count += 1,
                    // LSP omits severity for errors in practice; count unknown
                    // severities as errors so nothing is silently hidden.
                    Some(1) | None => summary.error_count += 1,
                    _ => {}
                }
            }
        }
        summary
    }

    fn publish(&self, uri: &str, summary: DiagnosticsSummary) {
        dispatch(LspDiagnosticsUpdated {
            language: self.language.clone(),
            uri: uri.to_string(),
            error_count: summary.error_count,
            warning_count: summary.warning_count,
        });
    }

    /// Fold a report attributed to the reconciler's default provider.
    pub fn reconcile(
        &mut self,
        uri: &str,
        version: Option<i64>,
        diagnostics: &[Diagnostic],
    ) -> Result<DiagnosticsSummary, ReportRejection> {
        let provider = self.provider.clone();
        self.reconcile_with_provider(&provider, uri, version, diagnostics)
    }

    /// Fold a report for a document path attributed to the default provider.
    pub fn reconcile_path(
        &mut self,
        path: &Path,
        version: Option<i64>,
        diagnostics: &[Diagnostic],
    ) -> Result<DiagnosticsSummary, ReportRejection> {
        self.reconcile(&file_uri(path), version, diagnostics)
    }

    /// Validate and fold one provider's report. Returns `Ok` with the published
    /// counts when accepted, or the rejection reason when stale/closed.
    pub fn reconcile_with_provider(
        &mut self,
        provider: &str,
        uri: &str,
        version: Option<i64>,
        diagnostics: &[Diagnostic],
    ) -> Result<DiagnosticsSummary, ReportRejection> {
        if self.closed.contains(uri) {
            return Err(ReportRejection::Closed);
        }
        if let (Some(report_version), Some(current_version)) =
            (version, self.versions.get(uri).copied().flatten())
            && report_version < current_version
        {
            return Err(ReportRejection::Stale {
                report_version,
                current_version,
            });
        }
        if diagnostics.is_empty() {
            let remove_uri = match self.reports.get_mut(uri) {
                Some(providers) => {
                    providers.remove(provider);
                    providers.is_empty()
                }
                None => false,
            };
            if remove_uri {
                self.reports.remove(uri);
            }
        } else {
            self.reports
                .entry(uri.to_string())
                .or_default()
                .insert(provider.to_string(), diagnostics.to_vec());
        }
        let summary = self.count_providers(uri);
        self.publish(uri, summary);
        Ok(summary)
    }

    /// Fold a `textDocument/publishDiagnostics` notification from the session.
    pub fn apply_push(
        &mut self,
        notification: &SessionNotification,
    ) -> Option<Result<DiagnosticsSummary, ReportRejection>> {
        match notification {
            SessionNotification::Diagnostics {
                path,
                version,
                diagnostics,
            } => Some(self.reconcile_path(path, *version, diagnostics)),
        }
    }

    /// Fold one pull-diagnostics publishable set.
    pub fn apply_pull_report(
        &mut self,
        provider: &str,
        report: &PullPublish,
    ) -> Result<DiagnosticsSummary, ReportRejection> {
        let uri = file_uri(&report.path);
        self.reconcile_with_provider(provider, &uri, report.version, &report.diagnostics)
    }

    /// Fold every publishable report from one pull answer with the default
    /// provider. Unchanged reports produce an empty answer and dispatch nothing.
    pub fn apply_pull(
        &mut self,
        answer: &PullAnswer,
    ) -> Vec<Result<DiagnosticsSummary, ReportRejection>> {
        let provider = self.provider.clone();
        answer
            .reports
            .iter()
            .map(|report| self.apply_pull_report(&provider, report))
            .collect()
    }
}

/// Emit a language-server lifecycle transition on the runtime event bus.
pub fn dispatch_server_state(language: &str, state: LspServerState) {
    dispatch(LspServerStateChanged {
        language: language.to_string(),
        state,
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::roslyn::requests::{Position, Range};
    use mink_runtime::events::{Event, subscribe, unsubscribe};
    use std::sync::{Arc, Mutex};

    fn diagnostic(severity: Option<u32>, message: &str) -> Diagnostic {
        Diagnostic {
            range: Range::new(Position::new(0, 0), Position::new(0, 1)),
            severity,
            code: None,
            source: None,
            message: message.to_string(),
            related_information: None,
        }
    }

    fn capture() -> (Arc<Mutex<Vec<Event>>>, u64) {
        let events = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&events);
        let id = subscribe(move |event| {
            sink.lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        (events, id)
    }

    fn diagnostics_events(
        events: &Arc<Mutex<Vec<Event>>>,
        language: &str,
    ) -> Vec<(String, u32, u32)> {
        events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .iter()
            .filter_map(|event| match event {
                Event::LspDiagnosticsUpdated(payload) if payload.language == language => Some((
                    payload.uri.clone(),
                    payload.error_count,
                    payload.warning_count,
                )),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn push_reports_fold_per_provider_and_empty_report_clears_only_that_provider() {
        let language = "csharp-test-push-fold";
        let (events, subscription) = capture();
        let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
        let uri = "file:///w/a.cs";
        reconciler.open_document(uri, Some(2));

        let summary = reconciler
            .reconcile(
                uri,
                Some(2),
                &[diagnostic(Some(1), "err"), diagnostic(Some(2), "warn")],
            )
            .unwrap();
        assert_eq!(
            summary,
            DiagnosticsSummary {
                error_count: 1,
                warning_count: 1
            }
        );
        assert_eq!(
            diagnostics_events(&events, language),
            vec![(uri.to_string(), 1, 1)]
        );

        // A second provider adds to the aggregate without touching Roslyn's entries.
        let summary = reconciler
            .reconcile_with_provider("cspell", uri, Some(2), &[diagnostic(Some(2), "typo")])
            .unwrap();
        assert_eq!(
            summary,
            DiagnosticsSummary {
                error_count: 1,
                warning_count: 2
            }
        );
        assert_eq!(reconciler.diagnostics_for(uri, "roslyn").len(), 2);

        // An empty report clears only the reporting provider.
        let summary = reconciler.reconcile(uri, Some(2), &[]).unwrap();
        assert_eq!(
            summary,
            DiagnosticsSummary {
                error_count: 0,
                warning_count: 1
            }
        );
        assert!(reconciler.diagnostics_for(uri, "roslyn").is_empty());
        assert_eq!(reconciler.diagnostics_for(uri, "cspell").len(), 1);
        assert_eq!(
            diagnostics_events(&events, language).last().cloned(),
            Some((uri.to_string(), 0, 1))
        );

        let summary = reconciler
            .reconcile_with_provider("cspell", uri, Some(2), &[])
            .unwrap();
        assert_eq!(summary, DiagnosticsSummary::default());
        assert_eq!(reconciler.summary_for(uri), DiagnosticsSummary::default());
        unsubscribe(subscription);
    }

    #[test]
    fn pull_reports_publish_primary_and_related_documents() {
        let language = "csharp-test-pull-fold";
        let (events, subscription) = capture();
        let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
        let primary = "file:///w/a.cs";
        let related = "file:///w/b.cs";
        reconciler.open_document(primary, Some(1));
        reconciler.open_document(related, Some(1));

        let answer = PullAnswer {
            primary: Path::new("/w/a.cs").to_path_buf(),
            reports: vec![
                PullPublish {
                    path: Path::new("/w/a.cs").to_path_buf(),
                    version: Some(1),
                    diagnostics: vec![diagnostic(Some(1), "boom")],
                },
                PullPublish {
                    path: Path::new("/w/b.cs").to_path_buf(),
                    version: Some(1),
                    diagnostics: vec![diagnostic(Some(2), "warn")],
                },
            ],
        };
        let results = reconciler.apply_pull(&answer);
        assert_eq!(results.len(), 2);
        assert!(results.iter().all(Result::is_ok));
        assert_eq!(
            diagnostics_events(&events, language),
            vec![(primary.to_string(), 1, 0), (related.to_string(), 0, 1)]
        );
        unsubscribe(subscription);
    }

    #[test]
    fn stale_and_closed_reports_are_rejected_without_dispatch() {
        let language = "csharp-test-reject";
        let (events, subscription) = capture();
        let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
        let uri = "file:///w/a.cs";
        reconciler.open_document(uri, Some(3));

        assert_eq!(
            reconciler.reconcile(uri, Some(2), &[diagnostic(Some(1), "old")]),
            Err(ReportRejection::Stale {
                report_version: 2,
                current_version: 3
            })
        );
        assert_eq!(reconciler.summary_for(uri), DiagnosticsSummary::default());
        assert!(diagnostics_events(&events, language).is_empty());

        // Closing clears entries and emits a zero count once.
        reconciler
            .reconcile(uri, Some(3), &[diagnostic(Some(1), "current")])
            .unwrap();
        let closed = reconciler.close_document(uri).expect("tracked doc clears");
        assert_eq!(closed, DiagnosticsSummary::default());
        assert_eq!(
            reconciler.reconcile(uri, Some(3), &[diagnostic(Some(1), "late")]),
            Err(ReportRejection::Closed)
        );
        assert_eq!(
            diagnostics_events(&events, language),
            vec![(uri.to_string(), 1, 0), (uri.to_string(), 0, 0),]
        );
        // Reopening accepts reports again, starting from a clean slate.
        reconciler.open_document(uri, Some(1));
        assert!(reconciler.reconcile(uri, Some(1), &[]).is_ok());
        unsubscribe(subscription);
    }

    #[test]
    fn push_notification_folds_into_reconciler() {
        let language = "csharp-test-notification";
        let (events, subscription) = capture();
        let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
        let path = Path::new("/w/a.cs");
        reconciler.open_document(&file_uri(path), Some(1));
        let notification = SessionNotification::Diagnostics {
            path: path.to_path_buf(),
            version: Some(1),
            diagnostics: vec![diagnostic(Some(2), "unused")],
        };
        let result = reconciler.apply_push(&notification).unwrap().unwrap();
        assert_eq!(result.warning_count, 1);
        assert_eq!(
            diagnostics_events(&events, language),
            vec![(file_uri(path), 0, 1)]
        );
        unsubscribe(subscription);
    }

    #[test]
    fn server_state_transitions_are_dispatched() {
        let language = "csharp-test-state";
        let (events, subscription) = capture();
        dispatch_server_state(language, LspServerState::Starting);
        dispatch_server_state(language, LspServerState::Running);
        dispatch_server_state(
            language,
            LspServerState::Failed {
                reason: "boom".into(),
            },
        );
        dispatch_server_state(language, LspServerState::Stopped);
        let states: Vec<LspServerState> = events
            .lock()
            .unwrap()
            .iter()
            .filter_map(|event| match event {
                Event::LspServerStateChanged(payload) if payload.language == language => {
                    Some(payload.state.clone())
                }
                _ => None,
            })
            .collect();
        assert_eq!(
            states,
            vec![
                LspServerState::Starting,
                LspServerState::Running,
                LspServerState::Failed {
                    reason: "boom".into()
                },
                LspServerState::Stopped,
            ]
        );
        unsubscribe(subscription);
    }
}
