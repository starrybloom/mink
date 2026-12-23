//! UniFFI-facing milestone 13 navigation, peek, references, and usage-count
//! methods on [`CSharpSession`].

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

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
use crate::csharp::capabilities::LSP_METHOD_REFERENCES;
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
        let epoch = self.roslyn_handle().usage.revision();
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
        let valid = value.is_array() || value.is_null() || !raw.is_empty();
        let open = |candidate: &Path| self.open_document_text(candidate);
        let mut cache = SourceCache::new(&open);
        let (targets, truncated) = build_targets(&mut cache, raw, self.workspace_root_path());
        if operation == NavigationOperation::Implementation && valid && !truncated {
            self.roslyn_handle().usage.remember(
                epoch,
                &path_buf,
                super::hash_text(&text),
                origin.range.start,
                None,
                Some(targets.len() as u32),
            );
        }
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

    fn query_usage_count(
        &self,
        path: &Path,
        text: &str,
        version: i64,
        position: Position,
        epoch: u64,
        deadline: Instant,
    ) -> Result<CountOutcome, LspError> {
        let native = self
            .roslyn_handle()
            .capabilities()
            .is_some_and(|c| c.supports_code_lens_resolve());
        let request = |method: &str, params| {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err("CodeLens batch timed out".to_string());
            }
            let timeout = if method == "codeLens/resolve" {
                remaining
            } else {
                remaining.min(self.request_timeout())
            };
            self.roslyn_handle().request(
                TypedRequest::new(path, text, version, method, params)
                    .with_timeout(timeout)
                    .with_cancel_key(format!(
                        "usage_references|{}|{}:{}",
                        path.display(),
                        position.line,
                        position.character
                    )),
            )
        };
        let response = if native {
            request("textDocument/codeLens", serde_json::json!({})).and_then(|lenses| {
                let Some(lens) = lenses.as_array().and_then(|items| {
                    items
                        .iter()
                        .find(|item| Position::from_json(&item["range"]["start"]) == Some(position))
                }) else {
                    return Ok(Value::Null);
                };
                // Roslyn validates the opaque data and syntax version on resolve.
                request("codeLens/resolve", lens.clone())
            })
        } else {
            request(LSP_METHOD_REFERENCES, references_params(position, false))
        };
        match response {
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
                    .open_document_text(path)
                    .map(|(_, current_version)| current_version);
                if current != Some(version) || self.roslyn_handle().usage.revision() != epoch {
                    return Ok(CountOutcome {
                        value: stale_value(),
                        message: Some("Document changed while counting usages".to_string()),
                    });
                }
                let count = if native {
                    super::counts::native_count(&value)
                } else {
                    count_unique_locations(&value).ok()
                };
                match count {
                    Some((count, truncated)) => {
                        if !truncated {
                            let index = &self.roslyn_handle().usage;
                            index.remember(
                                epoch,
                                path,
                                super::hash_text(text),
                                position,
                                Some(count),
                                None,
                            );
                            if !native && count > 0 {
                                index.save_locations(epoch, path, position, &value);
                            }
                        }
                        Ok(CountOutcome {
                            value: confirmed_value(count, truncated),
                            message: None,
                        })
                    }
                    None => Ok(CountOutcome {
                        value: pending_value(),
                        message: Some("Invalid references response".into()),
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
        deadline: Instant,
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
        let cached = self
            .roslyn_handle()
            .indexed_counts(&path, version, position);
        let epoch = self.roslyn_handle().usage.revision();
        let mut messages: Vec<String> = Vec::new();
        let reference_value;
        let implementation_value;

        if let Some((references, _)) = &cached
            && references.state == UsageCountState::Confirmed
        {
            reference_value = references.clone();
        } else if refs_supported {
            let outcome =
                self.query_usage_count(&path, &text, version, position, epoch, deadline)?;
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
            // Only explicit Go to Implementation requests populate this half of the lens.
            implementation_value = cached.map_or_else(pending_value, |(_, value)| value);
        } else {
            implementation_value = unsupported_value();
            messages
                .push("Implementations are not supported by the C# language server".to_string());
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
        let epoch = self.roslyn_handle().usage.revision();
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
        let cached = if !include_declaration && !query.symbol.is_empty() {
            self.roslyn_handle()
                .indexed_counts(&path_buf, version, range.start)
                .and_then(|_| {
                    self.roslyn_handle()
                        .usage
                        .locations(epoch, &path_buf, range.start)
                })
        } else {
            None
        };
        let hit = cached.is_some();
        let value = if let Some(rows) = cached {
            progress(&rows);
            Value::Null
        } else {
            self.roslyn_handle()
                .request_with_progress(
                    request,
                    if listener.is_some() {
                        Some(&mut progress)
                    } else {
                        None
                    },
                )
                .map_err(|message| LspError::RequestFailed { message })?
        };
        builder.push(&value, &mut cache);
        let stored = builder.finish(query, fixed);
        if !hit && !include_declaration && !stored.truncated && !stored.query.symbol.is_empty() {
            if stored.total_rows > 0 {
                let uris: HashMap<_, _> = stored
                    .documents
                    .iter()
                    .map(|doc| (&doc.document_id, &doc.uri))
                    .collect();
                let locations = Value::Array(
                    stored
                        .rows
                        .iter()
                        .map(|row| {
                            serde_json::json!({
                                "uri":uris[&row.document_id], "range":row.range
                            })
                        })
                        .collect(),
                );
                self.roslyn_handle().usage.save_locations(
                    epoch,
                    &path_buf,
                    range.start,
                    &locations,
                );
            }
            self.roslyn_handle().usage.remember(
                epoch,
                &path_buf,
                super::hash_text(&text),
                range.start,
                Some(stored.total_rows),
                None,
            );
        }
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
        // Cold project checksums can take over 90 seconds. Share one deadline
        // across the batch so a slow solution never multiplies it by 64.
        let deadline = Instant::now() + Duration::from_secs(150);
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
                counts.push(self.count_declaration(declaration, current_version, deadline)?);
            }
        }
        Ok(counts)
    }
}
