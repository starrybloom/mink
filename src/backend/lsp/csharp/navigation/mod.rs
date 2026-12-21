//! Language navigation (milestone 13, #72–#78): go to definition,
//! implementations, type definition, grouped/paged references, peek previews,
//! and bounded declaration usage counts.

mod counts;
mod location;
mod references;
mod request;
mod service;
mod source;
mod types;

pub use counts::{
    InvalidCountResponse, MAX_COUNT_DECLARATIONS, MAX_COUNT_LOCATIONS, confirmed_value,
    count_unique_locations, pending_value, stale_value, unsupported_value,
};
pub use location::{
    MAX_NAVIGATION_TARGETS, RawLocation, dedupe_locations, parse_locations, parse_one,
};
pub use references::{
    DEFAULT_REFERENCE_PAGE_SIZE, MAX_REFERENCE_PAGE_SIZE, MAX_REFERENCE_ROWS,
    MAX_REFERENCE_SEARCHES, PageSnapshot, ReferenceSearchCache, StoredDocument, StoredRow,
    StoredSearch, build_page, clamp_page_size, document_states, evaluate_staleness, inactive_page,
    prepare_reference_search, validation_from,
};
pub use request::{
    RequestErrorKind, classify_request_error, identifier_at, method_for, navigation_params,
    not_found_message, origin_from, supports_operation, unsupported_message,
};
pub use service::ReferenceListener;
pub use source::{
    MAX_PEEK_CONTEXT_LINES, MAX_PEEK_EXCERPT_BYTES, MAX_PEEK_LINE_CHARS, MAX_PEEK_PREVIEWS,
    MAX_PREVIEW_CHARS, MAX_SOURCE_BYTES, SourceCache, containing_type, hash_file, hash_text,
    line_preview, project_context, split_logical_lines, truncate_chars,
};
pub use types::{
    DeclarationCounts, DeclarationSite, NavigationOperation, NavigationResult, NavigationStatus,
    NavigationTarget, OriginSymbol, PeekPreview, PeekResult, ReferenceDocumentState,
    ReferenceGroup, ReferenceQuery, ReferenceRow, ReferenceSearchPage, ReferenceSearchStatus,
    ReferenceSearchValidation, UsageCountState, UsageCountValue,
};
