//! UniFFI-facing models for milestone 13 navigation, references, peek, and
//! declaration usage counts.

use crate::csharp::requests::{Position, Range};

/// Which navigation lookup was requested.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum NavigationOperation {
    Definition,
    Implementation,
    TypeDefinition,
}

/// Outcome of a navigation lookup. `Unsupported` is distinct from a successful
/// lookup with no destinations (`NotFound`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum NavigationStatus {
    Found,
    NotFound,
    Unsupported,
}

/// The symbol under the caller's caret when the lookup started.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OriginSymbol {
    pub name: String,
    pub path: String,
    pub uri: String,
    pub position: Position,
    pub range: Range,
    pub document_version: i64,
}

/// One decoded destination, with picker/preview context.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NavigationTarget {
    pub id: String,
    pub uri: String,
    pub path: String,
    pub range: Range,
    pub selection_range: Range,
    pub origin_selection_range: Option<Range>,
    pub preview: String,
    pub containing_type: String,
    pub project: String,
    pub project_path: String,
    pub document_version: i64,
    pub is_open: bool,
}

/// Result of go-to-definition, implementations, or type definition.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NavigationResult {
    pub operation: NavigationOperation,
    pub status: NavigationStatus,
    pub message: String,
    pub origin: OriginSymbol,
    pub targets: Vec<NavigationTarget>,
    pub truncated: bool,
}

/// State of one usage count value. `Pending` carries no count, so it can
/// never be mistaken for a confirmed zero.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum UsageCountState {
    Pending,
    Confirmed,
    Unsupported,
    Stale,
}

/// One reference or implementation count value.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UsageCountValue {
    pub state: UsageCountState,
    pub count: Option<u32>,
    pub truncated: bool,
}

/// A requested declaration site whose usages should be counted.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeclarationSite {
    pub id: String,
    pub path: String,
    pub range: Range,
    pub document_version: i64,
}

/// Reconciled counts for one requested declaration.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeclarationCounts {
    pub id: String,
    pub path: String,
    pub range: Range,
    pub document_version: i64,
    pub current_version: i64,
    pub references: UsageCountValue,
    pub implementations: UsageCountValue,
    pub message: String,
}

/// One bounded peek excerpt for a navigation target.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PeekPreview {
    pub target: NavigationTarget,
    pub document_version: i64,
    pub is_synced: bool,
    pub start_line: u32,
    pub end_line: u32,
    pub lines: Vec<String>,
    pub focus_range: Range,
    pub truncated: bool,
}

/// Peek definition result: the normal definition lookup plus bounded excerpts.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PeekResult {
    pub navigation: NavigationResult,
    pub previews: Vec<PeekPreview>,
    pub truncated: bool,
}

/// Outcome status for reference searches.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum ReferenceSearchStatus {
    Found,
    Empty,
    Unsupported,
    Cancelled,
}

/// Origin and scope of a reference search, repeated on every page so a tab
/// switch never changes the visible query.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceQuery {
    pub path: String,
    pub document_version: i64,
    pub position: Position,
    pub symbol: String,
    pub range: Range,
    pub include_declaration: bool,
    pub scope: String,
}

/// One selectable reference row; identical line previews remain distinct rows
/// when their exact ranges differ.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceRow {
    pub id: String,
    pub document_id: String,
    pub uri: String,
    pub path: String,
    pub range: Range,
    pub preview: String,
    pub document_version: i64,
    pub stale: bool,
}

/// Page rows grouped under their document identity.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceGroup {
    pub document_id: String,
    pub uri: String,
    pub path: String,
    pub document_version: i64,
    pub current_version: i64,
    pub stale: bool,
    pub rows: Vec<ReferenceRow>,
}

/// One page of a deduplicated grouped reference search.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceSearchPage {
    pub search_id: String,
    pub query: ReferenceQuery,
    pub status: ReferenceSearchStatus,
    pub message: String,
    pub groups: Vec<ReferenceGroup>,
    pub rows_on_page: u32,
    pub total_rows: u32,
    pub total_groups: u32,
    pub has_more: bool,
    pub next_offset: Option<u32>,
    pub truncated: bool,
}

/// Current staleness of one document referenced by a search.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceDocumentState {
    pub document_id: String,
    pub uri: String,
    pub path: String,
    pub document_version: i64,
    pub current_version: i64,
    pub stale: bool,
}

/// Revalidated staleness summary for an active reference search.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceSearchValidation {
    pub search_id: String,
    pub stale: bool,
    pub documents: Vec<ReferenceDocumentState>,
}

pub(crate) fn default_reference_query() -> ReferenceQuery {
    ReferenceQuery {
        path: String::new(),
        document_version: 0,
        position: Position::new(0, 0),
        symbol: String::new(),
        range: Range::new(Position::new(0, 0), Position::new(0, 0)),
        include_declaration: false,
        scope: String::new(),
    }
}
