//! Bounded, deduplicated usage counting and usage-count value constructors.

use std::collections::HashSet;

use serde_json::Value;

use super::location::parse_one;
use super::types::{UsageCountState, UsageCountValue};

/// Maximum declarations actually calculated per call; any excess request
/// entries are returned as `Pending` so the caller can request them again.
pub const MAX_COUNT_DECLARATIONS: usize = 64;
/// Maximum unique locations counted per declaration/count; exceeding the cap
/// is reported with `truncated = true` instead of growing without bound.
pub const MAX_COUNT_LOCATIONS: usize = 5000;

pub fn pending_value() -> UsageCountValue {
    UsageCountValue {
        state: UsageCountState::Pending,
        count: None,
        truncated: false,
    }
}

pub fn confirmed_value(count: u32, truncated: bool) -> UsageCountValue {
    UsageCountValue {
        state: UsageCountState::Confirmed,
        count: Some(count),
        truncated,
    }
}

pub fn unsupported_value() -> UsageCountValue {
    UsageCountValue {
        state: UsageCountState::Unsupported,
        count: None,
        truncated: false,
    }
}

pub fn stale_value() -> UsageCountValue {
    UsageCountValue {
        state: UsageCountState::Stale,
        count: None,
        truncated: false,
    }
}

/// The count response had a shape that is neither a location, an array, nor
/// null; the caller keeps the count pending so it can be retried.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct InvalidCountResponse;

/// Count unique exact ranges in a `Location[]`, `LocationLink[]`, single
/// location, or null result. The iteration stops at [`MAX_COUNT_LOCATIONS`]
/// unique locations, so huge solutions cannot make counting unbounded.
pub fn count_unique_locations(value: &Value) -> Result<(u32, bool), InvalidCountResponse> {
    match value {
        Value::Null => Ok((0, false)),
        Value::Array(items) => {
            let mut seen: HashSet<(String, u32, u32, u32, u32)> = HashSet::new();
            let mut count = 0u32;
            for item in items {
                let Some(location) = parse_one(item) else {
                    continue;
                };
                // Match the References panel, which can only navigate file-backed rows.
                if location.path.is_none() {
                    continue;
                }
                let selection = location.range;
                let key = (
                    location.uri,
                    selection.start.line,
                    selection.start.character,
                    selection.end.line,
                    selection.end.character,
                );
                if !seen.insert(key) {
                    continue;
                }
                if count as usize >= MAX_COUNT_LOCATIONS {
                    return Ok((count, true));
                }
                count += 1;
            }
            Ok((count, false))
        }
        Value::Object(_) => parse_one(value)
            .map(|item| (u32::from(item.path.is_some()), false))
            .ok_or(InvalidCountResponse),
        _ => Err(InvalidCountResponse),
    }
}

// Roslyn exposes the capped count only in the localized command title.
pub(super) fn native_count(lens: &Value) -> Option<(u32, bool)> {
    let command = &lens["command"];
    if command["command"] != "roslyn.client.peekReferences" {
        return None;
    }
    let title = command["title"].as_str()?;
    let token = title
        .split_whitespace()
        .find(|word| word.starts_with(|c: char| c.is_ascii_digit()))?;
    let number = token.strip_suffix('+').unwrap_or(token);
    Some((number.parse().ok()?, token != number))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_titles_never_invent_zero() {
        let parse = |title: &str| {
            native_count(
                &serde_json::json!({"command":{"title":title,"command":"roslyn.client.peekReferences"}}),
            )
        };
        assert_eq!(parse("0 references"), Some((0, false)));
        assert_eq!(parse("1 reference"), Some((1, false)));
        assert_eq!(parse("99+ références"), Some((99, true)));
        assert_eq!(parse("- references"), None);
        assert_eq!(native_count(&Value::Null), None);
    }
}
