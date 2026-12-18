//! Correlated request IDs, cancellation, and the transport-generic LSP client.

use std::collections::HashSet;
use std::io::{self, BufRead, Write};

use serde_json::{Value, json};

use super::framing::{ProtocolError, read_message, write_message};
use super::message::Message;
use crate::csharp::capabilities::{
    LSP_METHOD_CANCEL_REQUEST, LSP_METHOD_INITIALIZE, LSP_METHOD_INITIALIZED,
};
use crate::csharp::requests::initialize_params;

#[derive(Debug)]
pub struct JsonRpc {
    next_id: i64,
}

impl Default for JsonRpc {
    fn default() -> Self {
        Self { next_id: 1 }
    }
}

impl JsonRpc {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn next_id(&mut self) -> i64 {
        let id = self.next_id;
        self.next_id += 1;
        id
    }

    pub fn request(&mut self, method: &str, params: Value) -> Message {
        let id = self.next_id();
        Message::Request {
            id,
            method: method.to_string(),
            params,
        }
    }

    pub fn response(id: i64, result: Value) -> Message {
        Message::Response { id, result }
    }

    pub fn error(id: i64, code: i64, message: &str) -> Message {
        Message::Error {
            id,
            code,
            message: message.to_string(),
            data: None,
        }
    }

    pub fn notification(method: &str, params: Value) -> Message {
        Message::Notification {
            method: method.to_string(),
            params,
        }
    }
}

/// Tracks in-flight request IDs and which of them have been cancelled so late
/// responses can be discarded instead of delivered.
#[derive(Debug, Default)]
pub struct RequestRegistry {
    pending: HashSet<i64>,
    cancelled: HashSet<i64>,
}

impl RequestRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn register(&mut self, id: i64) {
        self.pending.insert(id);
    }

    /// Marks a pending request cancelled. Returns true if it was in flight.
    pub fn cancel(&mut self, id: i64) -> bool {
        if !self.pending.contains(&id) {
            return false;
        }
        self.cancelled.insert(id);
        true
    }

    pub fn is_cancelled(&self, id: i64) -> bool {
        self.cancelled.contains(&id)
    }

    pub fn complete(&mut self, id: i64) {
        self.pending.remove(&id);
        self.cancelled.remove(&id);
    }
}

// ---------------------------------------------------------------------------
// Stdio-style client over any reader/writer pair
// ---------------------------------------------------------------------------

/// A transport-generic LSP client over the shared framing. `request` /
/// `notify` write; `cancel` writes `$/cancelRequest` and remembers the id;
/// `poll` reads frames and discards responses whose request was cancelled
/// before clearing their state, so a cancelled result never reaches a caller.
pub struct LspClient<R: BufRead, W: Write> {
    rpc: JsonRpc,
    reader: R,
    writer: W,
    registry: RequestRegistry,
}

impl<R: BufRead, W: Write> LspClient<R, W> {
    pub fn new(reader: R, writer: W) -> Self {
        LspClient {
            rpc: JsonRpc::new(),
            reader,
            writer,
            registry: RequestRegistry::default(),
        }
    }

    pub fn request(&mut self, method: &str, params: Value) -> io::Result<i64> {
        let message = self.rpc.request(method, params);
        let id = match &message {
            Message::Request { id, .. } => *id,
            _ => unreachable!(),
        };
        write_message(&mut self.writer, &message)?;
        self.registry.register(id);
        Ok(id)
    }

    pub fn notify(&mut self, message: Message) -> io::Result<()> {
        write_message(&mut self.writer, &message)
    }

    pub fn notify_method(&mut self, method: &str, params: Value) -> io::Result<()> {
        self.notify(Message::Notification {
            method: method.to_string(),
            params,
        })
    }

    /// Cancel an in-flight request on the wire (`$/cancelRequest`) and mark it
    /// so a late response is discarded by [`LspClient::poll`]. Returns false
    /// when the id was not pending (nothing is sent).
    pub fn cancel(&mut self, id: i64) -> io::Result<bool> {
        if !self.registry.cancel(id) {
            return Ok(false);
        }
        self.notify(Message::Notification {
            method: LSP_METHOD_CANCEL_REQUEST.to_string(),
            params: json!({ "id": id }),
        })?;
        Ok(true)
    }

    pub fn is_cancelled(&self, id: i64) -> bool {
        self.registry.is_cancelled(id)
    }

    /// Read the next non-cancelled frame. A response/error for a cancelled
    /// request is dropped and its state cleared before it could be returned.
    pub fn poll(&mut self) -> Result<Message, ProtocolError> {
        loop {
            let message = read_message(&mut self.reader)?;
            match &message {
                Message::Response { id, .. } | Message::Error { id, .. } => {
                    if self.registry.is_cancelled(*id) {
                        self.registry.complete(*id);
                        continue;
                    }
                    self.registry.complete(*id);
                    return Ok(message);
                }
                _ => return Ok(message),
            }
        }
    }
}

/// Perform the `initialize` -> `initialized` sequence over an existing client.
/// Reads frames until the `initialize` response for the issued id arrives,
/// skipping server-initiated notifications and unrelated responses, then
/// sends the `initialized` notification. Returns the initialize response id
/// and result.
pub fn initialize_sequence<R: BufRead, W: Write>(
    client: &mut LspClient<R, W>,
    root_uri: Option<&str>,
    workspace_name: Option<&str>,
) -> Result<(i64, Value), ProtocolError> {
    let id = client
        .request(
            LSP_METHOD_INITIALIZE,
            initialize_params(root_uri, workspace_name),
        )
        .map_err(ProtocolError::Io)?;
    loop {
        match client.poll()? {
            Message::Response {
                id: resp_id,
                result,
            } if resp_id == id => {
                client
                    .notify(Message::Notification {
                        method: LSP_METHOD_INITIALIZED.to_string(),
                        params: json!({}),
                    })
                    .map_err(ProtocolError::Io)?;
                return Ok((id, result));
            }
            Message::Error {
                id: resp_id,
                code,
                message,
                ..
            } if resp_id == id => {
                return Err(ProtocolError::ServerError { code, message });
            }
            // Server-initiated notifications and unrelated responses are skipped.
            _ => {}
        }
    }
}
