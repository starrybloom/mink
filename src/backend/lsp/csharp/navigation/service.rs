//! UniFFI-facing milestone 13 navigation, peek, references, and usage-count
//! methods on [`CSharpSession`].

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;

use serde_json::Value;

use super::counts::{
    MAX_COUNT_DECLARATIONS, confirmed_value, count_unique_locations, pending_value, stale_value,
    unsupported_value,
};
use super::location::{RawLocation, dedupe_locations, parse_locations};
use super::references::{
    ReferenceBuilder, StoredDocument, build_page, clamp_page_size, evaluate_staleness,
    inactive_page, validation_from,
};
use super::request::{
    RequestErrorKind, classify_request_error, identifier_at, method_for, navigation_params,
    not_found_message, origin_from, supports_operation, unsupported_message,
};
use super::source::{MAX_PEEK_PREVIEWS, SourceCache};
use super::types::{
    DeclarationCounts, DeclarationSite, NavigationOperation, NavigationResult, NavigationStatus,
    NavigationTarget, PeekPreview, PeekResult, ReferenceQuery, ReferenceSearchPage,
    ReferenceSearchStatus, ReferenceSearchValidation, UsageCountState, UsageCountValue,
};
use crate::csharp::capabilities::{LSP_METHOD_IMPLEMENTATION, LSP_METHOD_REFERENCES};
use crate::csharp::requests::{Position, TypedRequest, file_uri, references_params};
use crate::csharp::service::{CSharpSession, LspError};

fn build_targets<F>(
    cache: &mut SourceCache<'_, F>,
    raw: Vec<RawLocation>,
    workspace_root: &Path,
) -> (Vec<NavigationTarget>, bool)
where
    F: Fn(&Path) -> Option<(Arc<String>, i64)>,
{
    let (raw, truncated) = dedupe_locations(raw);
    let mut targets = Vec::with_capacity(raw.len());
    for location in raw {
        let path_string = location
            .path
            .as_ref()
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_default();
        let (preview, containing, project, project_path, document_version, is_open) =
            if let Some(path) = &location.path {
                let line = location.selection_range.start.line;
                let preview = cache.preview_at(path, line);
                let containing =
                    cache.containing_type_at(path, line, location.selection_range.end.character);
                let (project, project_path) = cache.project_for(path, Some(workspace_root));
                let (version, open) = cache
                    .document(path)
                    .map_or((0, false), |document| (document.version, document.is_open));
                (preview, containing, project, project_path, version, open)
            } else {
                (
                    String::new(),
                    String::new(),
                    String::new(),
                    String::new(),
                    0,
                    false,
                )
            };
        let identity = if path_string.is_empty() {
            location.uri.clone()
        } else {
            path_string.clone()
        };
        let id = format!(
            "{}#{}-{}:{}-{}",
            identity,
            location.selection_range.start.line,
            location.selection_range.start.character,
            location.selection_range.end.line,
            location.selection_range.end.character
        );
        targets.push(NavigationTarget {
            id,
            uri: location.uri,
            path: path_string,
            range: location.range,
            selection_range: location.selection_range,
            origin_selection_range: location.origin_selection_range,
            preview,
            containing_type: containing,
            project,
            project_path,
            document_version,
            is_open,
        });
    }
    (targets, truncated)
}

struct CountOutcome {
    value: UsageCountValue,
    message: Option<String>,
}

struct UsageQuery<'a> {
    path: &'a Path,
    text: &'a str,
    version: i64,
    method: &'a str,
    params: Value,
    cancel_key: String,
    label: &'a str,
}

impl CSharpSession {
    async fn resolve_navigation(
        &self,
        path: String,
        line: u32,
        character: u32,
        operation: NavigationOperation,
        peek_context: Option<u32>,
    ) -> Result<(NavigationResult, Vec<PeekPreview>), LspError> {
        let (path_buf, text, version) = self.snapshot(&path)?;
        let position = Position::new(line, character);
        let origin = origin_from(&path_buf, &text, version, position);
        let capabilities = self.roslyn_handle().capabilities();
        if !supports_operation(capabilities.as_ref(), operation) {
            return Ok((
                NavigationResult {
                    operation,
                    status: NavigationStatus::Unsupported,
                    message: unsupported_message(operation),
                    origin,
                    targets: Vec::new(),
                    truncated: false,
                },
                Vec::new(),
            ));
        }
        let method = method_for(operation);
        let params = navigation_params(&file_uri(&path_buf), position);
        let request = TypedRequest::new(&path_buf, text.as_ref(), version, method, params)
            .with_timeout(self.request_timeout())
            .with_cancel_key(format!("{method}|{}", path_buf.display()))
            .with_supersede(true);
        let value = self
            .roslyn_handle()
            .request(request)
            .map_err(|message| LspError::RequestFailed { message })?;
        let raw = parse_locations(&value);
        if raw.is_empty() {
            return Ok((
                NavigationResult {
                    operation,
                    status: NavigationStatus::NotFound,
                    message: not_found_message(operation, &origin.name, position),
                    origin,
                    targets: Vec::new(),
                    truncated: false,
                },
                Vec::new(),
            ));
        }
        let open = |candidate: &Path| self.open_document_text(candidate);
        let mut cache = SourceCache::new(&open);
        let (targets, truncated) = build_targets(&mut cache, raw, self.workspace_root_path());
        if targets.is_empty() {
            return Ok((
                NavigationResult {
                    operation,
                    status: NavigationStatus::NotFound,
                    message: not_found_message(operation, &origin.name, position),
                    origin,
                    targets,
                    truncated: false,
                },
                Vec::new(),
            ));
        }
        let previews = match peek_context {
            Some(context) => targets
                .iter()
                .take(MAX_PEEK_PREVIEWS)
                .map(|target| cache.peek_preview(target, context))
                .collect(),
            None => Vec::new(),
        };
        Ok((
            NavigationResult {
                operation,
                status: NavigationStatus::Found,
                message: String::new(),
                origin,
                targets,
                truncated,
            },
            previews,
        ))
    }

    fn reference_page(
        &self,
        search_id: &str,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        let snapshot = {
            let cache = self.lock_reference_searches();
            cache
                .get(search_id)
                .map(|search| search.page_snapshot(offset, page_size))
        };
        let Some(snapshot) = snapshot else {
            return Ok(inactive_page(search_id));
        };
        let states = self.staleness_states(&snapshot.documents);
        Ok(build_page(search_id, snapshot, &states))
    }

    fn staleness_states(&self, documents: &[StoredDocument]) -> HashMap<String, (i64, bool)> {
        documents
            .iter()
            .map(|document| {
                let open = self.open_document_text(&document.path);
                let state = evaluate_staleness(document, open);
                (document.document_id.clone(), state)
            })
            .collect()
    }

    fn query_usage_count(&self, query: UsageQuery<'_>) -> Result<CountOutcome, LspError> {
        let request = TypedRequest::new(
            query.path,
            query.text,
            query.version,
            query.method,
            query.params,
        )
        .with_timeout(self.request_timeout())
        .with_cancel_key(query.cancel_key)
        .with_supersede(true);
        match self.roslyn_handle().request(request) {
            Err(error) => match classify_request_error(&error) {
                RequestErrorKind::Pending => Ok(CountOutcome {
                    value: pending_value(),
                    message: Some(error),
                }),
                RequestErrorKind::Stale => Ok(CountOutcome {
                    value: stale_value(),
                    message: Some(error),
                }),
                RequestErrorKind::Failed => Err(LspError::RequestFailed { message: error }),
            },
            Ok(value) => {
                // The session drops version-advanced replies, but a sync can
                // land between reply delivery and this check; never let an old
                // revision's count attach to a moved declaration.
                let current = self
                    .open_document_text(query.path)
                    .map(|(_, current_version)| current_version);
                if current != Some(query.version) {
                    return Ok(CountOutcome {
                        value: stale_value(),
                        message: Some("Document changed while counting usages".to_string()),
                    });
                }
                match count_unique_locations(&value) {
                    Ok((count, truncated)) => Ok(CountOutcome {
                        value: confirmed_value(count, truncated),
                        message: None,
                    }),
                    Err(_) => Ok(CountOutcome {
                        value: pending_value(),
                        message: Some(format!("Invalid {} response", query.label)),
                    }),
                }
            }
        }
    }

    fn stale_declaration(
        &self,
        declaration: &DeclarationSite,
        current_version: i64,
    ) -> DeclarationCounts {
        DeclarationCounts {
            id: declaration.id.clone(),
            path: declaration.path.clone(),
            range: declaration.range,
            document_version: declaration.document_version,
            current_version,
            references: stale_value(),
            implementations: stale_value(),
            message: format!(
                "Document changed since the declaration was requested \
                 (requested version {}, current version {})",
                declaration.document_version, current_version
            ),
        }
    }

    fn count_declaration(
        &self,
        declaration: DeclarationSite,
        current_version: i64,
    ) -> Result<DeclarationCounts, LspError> {
        if declaration.document_version != current_version {
            return Ok(self.stale_declaration(&declaration, current_version));
        }
        let (path, text, version) = self.snapshot(&declaration.path)?;
        if version != declaration.document_version {
            return Ok(self.stale_declaration(&declaration, version));
        }
        let capabilities = self.roslyn_handle().capabilities();
        let refs_supported = capabilities
            .as_ref()
            .is_none_or(|capabilities| capabilities.supports_references());
        let impls_supported = capabilities
            .as_ref()
            .is_none_or(|capabilities| capabilities.supports_implementation());
        let position = declaration.range.start;
        if let Some((references, implementations)) = self
            .roslyn_handle()
            .indexed_counts(&path, version, position)
        {
            return Ok(DeclarationCounts {
                id: declaration.id,
                path: declaration.path,
                range: declaration.range,
                document_version: version,
                current_version: version,
                references,
                implementations,
                message: String::new(),
            });
        }
        let mut messages: Vec<String> = Vec::new();
        let reference_value;
        let mut implementation_value;

        if refs_supported {
            let params = references_params(position, false);
            let key = format!(
                "usage_references|{}|{}:{}",
                path.display(),
                position.line,
                position.character
            );
            let outcome = self.query_usage_count(UsageQuery {
                path: &path,
                text: text.as_ref(),
                version,
                method: LSP_METHOD_REFERENCES,
                params,
                cancel_key: key,
                label: "references",
            })?;
            reference_value = outcome.value;
            if let Some(message) = outcome.message {
                messages.push(message);
            }
        } else {
            reference_value = unsupported_value();
            messages.push("References are not supported by the C# language server".to_string());
        }

        if reference_value.state == UsageCountState::Stale {
            implementation_value = stale_value();
        } else if impls_supported {
            let params = navigation_params(&file_uri(&path), position);
            let key = format!(
                "usage_implementations|{}|{}:{}",
                path.display(),
                position.line,
                position.character
            );
            let outcome = self.query_usage_count(UsageQuery {
                path: &path,
                text: text.as_ref(),
                version,
                method: LSP_METHOD_IMPLEMENTATION,
                params,
                cancel_key: key,
                label: "implementations",
            })?;
            implementation_value = outcome.value;
            if let Some(message) = outcome.message {
                messages.push(message);
            }
        } else {
            implementation_value = unsupported_value();
            messages
                .push("Implementations are not supported by the C# language server".to_string());
        }

        if reference_value.state == UsageCountState::Stale
            && implementation_value.state != UsageCountState::Stale
        {
            implementation_value = stale_value();
        }

        let mut unique_messages: Vec<String> = Vec::new();
        for message in messages {
            if !message.is_empty() && !unique_messages.contains(&message) {
                unique_messages.push(message);
            }
        }
        Ok(DeclarationCounts {
            id: declaration.id,
            path: declaration.path,
            range: declaration.range,
            document_version: declaration.document_version,
            current_version,
            references: reference_value,
            implementations: implementation_value,
            message: unique_messages.join("; "),
        })
    }
}

#[uniffi::export(with_foreign)]
pub trait ReferenceListener: Send + Sync {
    fn first_page(&self, page: ReferenceSearchPage);
}

#[uniffi::export]
impl CSharpSession {
    /// #72 Go to a symbol definition. A unique result is the exact
    /// `selection_range`; multiple targets are returned for a location picker.
    pub async fn find_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        self.resolve_navigation(path, line, character, NavigationOperation::Definition, None)
            .await
            .map(|(result, _)| result)
    }

    /// #74 Find concrete implementations of a contract member.
    pub async fn find_implementations(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        self.resolve_navigation(
            path,
            line,
            character,
            NavigationOperation::Implementation,
            None,
        )
        .await
        .map(|(result, _)| result)
    }

    /// #75 Navigate to the declared type of the selected expression.
    pub async fn find_type_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
    ) -> Result<NavigationResult, LspError> {
        self.resolve_navigation(
            path,
            line,
            character,
            NavigationOperation::TypeDefinition,
            None,
        )
        .await
        .map(|(result, _)| result)
    }

    /// #77 Peek a definition in place: the same target resolution as
    /// [`Self::find_definition`] plus bounded source excerpts anchored to the
    /// target's selection range. Caller buffers and selection are untouched.
    pub async fn peek_definition(
        &self,
        path: String,
        line: u32,
        character: u32,
        context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        let (navigation, previews) = self
            .resolve_navigation(
                path,
                line,
                character,
                NavigationOperation::Definition,
                Some(context_lines),
            )
            .await?;
        let truncated = navigation.truncated
            || navigation.targets.len() > previews.len()
            || previews.iter().any(|preview| preview.truncated);
        Ok(PeekResult {
            navigation,
            previews,
            truncated,
        })
    }

    /// #76 Start a paged, grouped, exact-range-deduplicated reference search.
    pub async fn start_reference_search(
        &self,
        path: String,
        line: u32,
        character: u32,
        include_declaration: bool,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        self.stream_reference_search(path, line, character, include_declaration, page_size, None)
            .await
    }

    pub async fn stream_reference_search(
        &self,
        path: String,
        line: u32,
        character: u32,
        include_declaration: bool,
        page_size: u32,
        listener: Option<Arc<dyn ReferenceListener>>,
    ) -> Result<ReferenceSearchPage, LspError> {
        let (path_buf, text, version) = self.snapshot(&path)?;
        let position = Position::new(line, character);
        let (symbol, range) = identifier_at(&text, position);
        let query = ReferenceQuery {
            path: path_buf.to_string_lossy().into_owned(),
            document_version: version,
            position,
            symbol,
            range,
            include_declaration,
            scope: "solution".to_string(),
        };
        let capabilities = self.roslyn_handle().capabilities();
        if !capabilities
            .as_ref()
            .is_none_or(|capabilities| capabilities.supports_references())
        {
            return Ok(ReferenceSearchPage {
                search_id: String::new(),
                query,
                status: ReferenceSearchStatus::Unsupported,
                message: "Find references is not supported by the C# language server".to_string(),
                groups: Vec::new(),
                rows_on_page: 0,
                total_rows: 0,
                total_groups: 0,
                has_more: false,
                next_offset: None,
                truncated: false,
            });
        }
        let params = references_params(position, include_declaration);
        let request = TypedRequest::new(
            &path_buf,
            text.as_ref(),
            version,
            LSP_METHOD_REFERENCES,
            params,
        )
        .with_timeout(self.request_timeout())
        .with_cancel_key(format!("references|{}", path_buf.display()))
        .with_supersede(true);
        let open = |candidate: &Path| self.open_document_text(candidate);
        let mut cache = SourceCache::new(&open);
        let mut builder = ReferenceBuilder::default();
        let size = clamp_page_size(page_size);
        let mut fixed = 0;
        let mut progress = |chunk: &Value| {
            builder.push(chunk, &mut cache);
            if fixed == 0
                && let Some(listener) = &listener
                && let Some(page) = builder.preview(&query, size)
            {
                let states = self.staleness_states(&page.documents);
                listener.first_page(build_page("", page, &states));
                fixed = size;
            }
        };
        let value = self
            .roslyn_handle()
            .request_with_progress(
                request,
                if listener.is_some() {
                    Some(&mut progress)
                } else {
                    None
                },
            )
            .map_err(|message| LspError::RequestFailed { message })?;
        builder.push(&value, &mut cache);
        let stored = builder.finish(query, fixed);
        let search_id = self.lock_reference_searches().insert(stored);
        self.reference_page(&search_id, 0, page_size)
    }

    /// #76 Load a page from an active reference search; deduplication happens
    /// before paging so retries/reloads never add duplicate rows.
    pub fn reference_search_page(
        &self,
        search_id: String,
        offset: u32,
        page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        self.reference_page(&search_id, offset, page_size)
    }

    /// #76 Stop further additions; retained rows are released immediately.
    pub fn cancel_reference_search(&self, search_id: String) -> bool {
        self.lock_reference_searches().cancel(&search_id)
    }

    /// #76 Reconcile stale flags after edits by comparing each result
    /// document's recorded revision/content with current state.
    pub fn validate_reference_search(
        &self,
        search_id: String,
    ) -> Result<ReferenceSearchValidation, LspError> {
        let documents = {
            let cache = self.lock_reference_searches();
            match cache.documents(&search_id) {
                Some((true, _)) => {
                    return Err(LspError::RequestFailed {
                        message: "Reference search is cancelled".to_string(),
                    });
                }
                Some((false, documents)) => documents,
                None => {
                    return Err(LspError::RequestFailed {
                        message: "Reference search is no longer active".to_string(),
                    });
                }
            }
        };
        Ok(validation_from(&search_id, &documents, |path| {
            self.open_document_text(path)
        }))
    }

    /// #78 Count usages for only the requested declarations. Bounded to
    /// [`MAX_COUNT_DECLARATIONS`] calculated entries per call; excess entries
    /// come back `Pending`.
    pub async fn usage_counts(
        &self,
        declarations: Vec<DeclarationSite>,
    ) -> Result<Vec<DeclarationCounts>, LspError> {
        let mut current_versions = Vec::with_capacity(declarations.len());
        for declaration in &declarations {
            let (_, _, version) = self.snapshot(&declaration.path)?;
            current_versions.push(version);
        }
        let mut counts = Vec::with_capacity(declarations.len());
        for (index, declaration) in declarations.into_iter().enumerate() {
            let current_version = current_versions[index];
            if index >= MAX_COUNT_DECLARATIONS {
                counts.push(DeclarationCounts {
                    id: declaration.id,
                    path: declaration.path,
                    range: declaration.range,
                    document_version: declaration.document_version,
                    current_version,
                    references: pending_value(),
                    implementations: pending_value(),
                    message: format!(
                        "Not calculated: at most {MAX_COUNT_DECLARATIONS} declarations are \
                         counted per request; request again"
                    ),
                });
            } else {
                counts.push(self.count_declaration(declaration, current_version)?);
            }
        }
        Ok(counts)
    }
}
