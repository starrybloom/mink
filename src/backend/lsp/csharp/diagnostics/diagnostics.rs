//! Diagnostics reconciliation: push (`textDocument/publishDiagnostics`) and
//! pull (`textDocument/diagnostic`, including `relatedDocuments`) reports are
//! folded into per-provider state, guarded by document version and closure,
//! and emitted as [`mink_runtime::events::LspDiagnosticsUpdated`] events.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::Arc;

use mink_runtime::events::{LspDiagnosticsUpdated, dispatch};

use crate::csharp::listener::{LanguageDiagnostic, LanguageEvents};
use crate::csharp::requests::{Diagnostic, file_uri, uri_path};
use crate::csharp::session::{PullAnswer, PullPublish, SessionNotification};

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
    /// Optional live listener for the default provider's entries.
    events: Option<Arc<LanguageEvents>>,
}

impl DiagnosticsReconciler {
    pub fn new(language: impl Into<String>, provider: impl Into<String>) -> Self {
        Self {
            language: language.into(),
            provider: provider.into(),
            versions: BTreeMap::new(),
            closed: BTreeSet::new(),
            reports: BTreeMap::new(),
            events: None,
        }
    }

    /// Attach the live listener that receives the default provider's accepted
    /// reports (including empty clears) with UTF-16 ranges.
    pub fn with_events(mut self, events: Arc<LanguageEvents>) -> Self {
        self.events = Some(events);
        self
    }

    fn notify(&self, uri: &str, version: Option<i64>, diagnostics: &[Diagnostic]) {
        if let Some(events) = &self.events {
            let path = uri_path(uri)
                .map(|path| path.to_string_lossy().into_owned())
                .unwrap_or_else(|| uri.to_string());
            let version = version
                .or_else(|| self.versions.get(uri).copied().flatten())
                .unwrap_or(0);
            let items: Vec<LanguageDiagnostic> =
                diagnostics.iter().map(LanguageDiagnostic::from).collect();
            events.diagnostics(path, version, items);
        }
    }

    fn notify_provider(&self, provider: &str, uri: &str, version: Option<i64>) {
        if provider != self.provider {
            return;
        }
        self.notify(uri, version, self.diagnostics_for(uri, provider));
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
        let previous_version = self.versions.remove(uri);
        let tracked = previous_version.is_some();
        let had_entries = self.reports.remove(uri).is_some();
        self.closed.insert(uri.to_string());
        if tracked || had_entries {
            let summary = DiagnosticsSummary::default();
            self.publish(uri, summary);
            let version = previous_version.flatten();
            self.notify(uri, version, &[]);
            Some(summary)
        } else {
            None
        }
    }

    /// Remove every report owned by `provider` (for example when that service
    /// is disabled). Returns how many documents were cleared.
    pub fn remove_provider(&mut self, provider: &str) -> usize {
        let uris: Vec<String> = self
            .reports
            .iter()
            .filter(|(_, providers)| providers.contains_key(provider))
            .map(|(uri, _)| uri.clone())
            .collect();
        for uri in &uris {
            if let Some(providers) = self.reports.get_mut(uri) {
                providers.remove(provider);
                if providers.is_empty() {
                    self.reports.remove(uri);
                }
            }
            let summary = self.count_providers(uri);
            self.publish(uri, summary);
            if provider == self.provider {
                let version = self.versions.get(uri).copied().flatten();
                self.notify(uri, version, &[]);
            }
        }
        uris.len()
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
        if let Some(report_version) = version {
            self.versions.insert(uri.to_string(), Some(report_version));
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
        self.notify_provider(provider, uri, version);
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
