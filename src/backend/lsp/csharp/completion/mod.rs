//! C# completion: request parameters, response parsing, and import edits.

mod imports;
mod params;
mod request;
mod types;

pub use imports::{existing_imports, filter_import_edits, normalize_using};
pub use params::{CompletionReason, completion_params};
pub use request::request_completion;
pub use types::{
    CompletionItem, CompletionResult, TextEdit, parse_completion, trailing_identifier_range,
};
