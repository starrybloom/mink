//! Open-document tracking, coalescing text sync, and restart buffer replay.

use crate::csharp::capabilities::{
    LSP_METHOD_DID_CHANGE, LSP_METHOD_DID_CLOSE, LSP_METHOD_DID_OPEN,
};
use crate::csharp::protocol::Message;
use crate::csharp::requests::{
    compute_incremental_change, did_change_incremental_params, did_change_params, did_close_params,
    did_open_params,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpenDocument {
    pub uri: String,
    pub version: i64,
    pub text: String,
}

/// Text sync state for one open document. Edits coalesce into the latest text;
/// `flush` transmits exactly one `didChange` before dependent requests, using
/// an incremental range when the server negotiated incremental sync and a full
/// text replacement otherwise.
#[derive(Debug)]
pub struct TextSync {
    uri: String,
    version: i64,
    pending: Option<String>,
    opened: bool,
    text: String,
    incremental: bool,
}

impl TextSync {
    pub fn new(uri: impl Into<String>) -> Self {
        TextSync {
            uri: uri.into(),
            version: 0,
            pending: None,
            opened: false,
            text: String::new(),
            incremental: false,
        }
    }

    pub fn with_incremental(uri: impl Into<String>, incremental: bool) -> Self {
        let mut sync = Self::new(uri);
        sync.incremental = incremental;
        sync
    }

    pub fn uri(&self) -> &str {
        &self.uri
    }

    pub fn version(&self) -> i64 {
        self.version
    }

    pub fn is_incremental(&self) -> bool {
        self.incremental
    }

    pub fn set_incremental(&mut self, incremental: bool) {
        self.incremental = incremental;
    }

    /// The `didOpen` notification; versions start at 1.
    pub fn open(&mut self, text: &str) -> Message {
        self.opened = true;
        self.version += 1;
        self.pending = None;
        self.text = text.to_string();
        Message::Notification {
            method: LSP_METHOD_DID_OPEN.to_string(),
            params: did_open_params(&self.uri, self.version, text),
        }
    }

    /// Record a newer full text. Only the latest survives until `flush`.
    pub fn change(&mut self, text: &str) {
        self.version += 1;
        self.pending = Some(text.to_string());
    }

    /// Emit the coalesced `didChange` if an unflushed edit is pending. When
    /// incremental sync is negotiated only the changed range is sent.
    pub fn flush(&mut self) -> Option<Message> {
        let text = self.pending.take()?;
        if !self.incremental {
            self.text = text.clone();
            return Some(Message::Notification {
                method: LSP_METHOD_DID_CHANGE.to_string(),
                params: did_change_params(&self.uri, self.version, &text),
            });
        }
        let change = compute_incremental_change(&self.text, &text).map(|(range, inserted)| {
            did_change_incremental_params(&self.uri, self.version, range, inserted)
        });
        self.text = text;
        change.map(|params| Message::Notification {
            method: LSP_METHOD_DID_CHANGE.to_string(),
            params,
        })
    }

    pub fn close(&mut self) -> Message {
        self.opened = false;
        self.pending = None;
        Message::Notification {
            method: LSP_METHOD_DID_CLOSE.to_string(),
            params: did_close_params(&self.uri),
        }
    }

    pub fn is_open(&self) -> bool {
        self.opened
    }
}

/// Replay open buffers after a restart: one `didOpen` per buffer with its actual
/// current version, in the given order, never reloaded from disk.
pub fn replay_open_buffers(buffers: &[(String, i64, String)]) -> Vec<Message> {
    buffers
        .iter()
        .map(|(uri, version, text)| Message::Notification {
            method: LSP_METHOD_DID_OPEN.to_string(),
            params: did_open_params(uri, *version, text),
        })
        .collect()
}
