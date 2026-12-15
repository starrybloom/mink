pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Returns runtime metadata encoded as a JSON object.
pub fn runtime_info() -> String {
    format!("{{\"name\":\"mink-runtime\",\"version\":\"{VERSION}\",\"status\":\"ready\"}}")
}
