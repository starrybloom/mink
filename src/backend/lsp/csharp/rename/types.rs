//! `textDocument/prepareRename` result parsing.

use serde_json::Value;

use super::error::RenameError;
use crate::csharp::requests::Range;

/// Range and placeholder for a renameable symbol at the requested position.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrepareRename {
    pub range: Range,
    pub placeholder: String,
}

fn malformed(message: impl Into<String>) -> RenameError {
    RenameError::MalformedPrepareRename {
        message: message.into(),
    }
}

/// Parse a `textDocument/prepareRename` result. A null result (or an
/// unsupported default-behavior reply) means no renameable symbol was found
/// and returns a typed error so application is prevented.
pub fn parse_prepare_rename(value: &Value) -> Result<PrepareRename, RenameError> {
    match value {
        Value::Null => Err(RenameError::UnresolvedSymbol {
            message: "No renameable symbol at the requested position".to_string(),
        }),
        Value::Object(object) => {
            if object.get("start").is_some() && object.get("end").is_some() {
                let range = Range::from_json(value)
                    .ok_or_else(|| malformed("prepareRename returned an invalid range"))?;
                return Ok(PrepareRename {
                    range,
                    placeholder: String::new(),
                });
            }
            if let Some(range_value) = object.get("range") {
                let range = Range::from_json(range_value)
                    .ok_or_else(|| malformed("prepareRename returned an invalid range"))?;
                let placeholder = object
                    .get("placeholder")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_string();
                return Ok(PrepareRename { range, placeholder });
            }
            if object.contains_key("defaultBehavior") {
                return Err(RenameError::UnresolvedSymbol {
                    message: "Server did not provide a rename range for this position".to_string(),
                });
            }
            Err(malformed("prepareRename result is missing a range"))
        }
        _ => Err(malformed(
            "prepareRename result must be a range, an object, or null",
        )),
    }
}
