//! Typed correlated LSP request descriptor.
//!
//! The handle turns one of these into a [`crate::csharp::session::RequestSpec`],
//! submits it, and blocks for the correlated reply up to `timeout`.

use std::path::PathBuf;
use std::time::Duration;

use serde_json::Value;

use crate::csharp::capabilities::DEFAULT_REQUEST_TIMEOUT;

/// One correlated LSP request with the document snapshot it was computed for.
#[derive(Debug, Clone)]
pub struct TypedRequest {
    pub path: PathBuf,
    pub text: String,
    pub version: i64,
    pub method: String,
    pub params: Value,
    pub timeout: Duration,
    pub cancel_key: Option<String>,
    pub supersede: bool,
}

impl TypedRequest {
    pub fn new(
        path: impl Into<PathBuf>,
        text: impl Into<String>,
        version: i64,
        method: impl Into<String>,
        params: Value,
    ) -> Self {
        Self {
            path: path.into(),
            text: text.into(),
            version,
            method: method.into(),
            params,
            timeout: DEFAULT_REQUEST_TIMEOUT,
            cancel_key: None,
            supersede: true,
        }
    }

    pub fn with_timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    pub fn with_cancel_key(mut self, cancel_key: impl Into<String>) -> Self {
        self.cancel_key = Some(cancel_key.into());
        self
    }

    pub fn with_supersede(mut self, supersede: bool) -> Self {
        self.supersede = supersede;
        self
    }

    /// Workflow group used for superseding and cancellation. Defaults to
    /// `method|path`, matching the session's own default.
    pub fn resolved_cancel_key(&self) -> String {
        self.cancel_key
            .clone()
            .unwrap_or_else(|| format!("{}|{}", self.method, self.path.to_string_lossy()))
    }
}
