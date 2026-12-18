//! LSP wire protocol: Content-Length framed JSON-RPC transport and a
//! correlated client.
//!
//! Frames are `Content-Length: N\r\n\r\n` followed by exactly N bytes of
//! UTF-8 JSON. Requests carry monotonic ids and can be cancelled with
//! `$/cancelRequest`; responses for cancelled ids are dropped before they can
//! reach a caller.

use std::collections::HashSet;
use std::fmt;
use std::io::{self, BufRead, Write};

use serde_json::{Value, json};

use super::capabilities::{
    LSP_METHOD_CANCEL_REQUEST, LSP_METHOD_INITIALIZE, LSP_METHOD_INITIALIZED,
};
use super::requests::initialize_params;

pub const HEADER_CONTENT_LENGTH: &str = "Content-Length";
pub const MAX_FRAME_BYTES: usize = 64 * 1024 * 1024;
// exposed for integration tests
pub const MAX_HEADER_BYTES: usize = 8 * 1024;

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq)]
pub enum Message {
    Request {
        id: i64,
        method: String,
        params: Value,
    },
    Response {
        id: i64,
        result: Value,
    },
    Error {
        id: i64,
        code: i64,
        message: String,
        /// Optional structured error payload (e.g. pull-diagnostic retry hints).
        data: Option<Value>,
    },
    Notification {
        method: String,
        params: Value,
    },
}

impl Message {
    pub fn to_json(&self) -> Value {
        match self {
            Message::Request { id, method, params } => {
                json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params })
            }
            Message::Response { id, result } => {
                json!({ "jsonrpc": "2.0", "id": id, "result": result })
            }
            Message::Error {
                id,
                code,
                message,
                data,
            } => {
                let mut error = json!({ "code": code, "message": message });
                if let Some(data) = data {
                    error["data"] = data.clone();
                }
                json!({ "jsonrpc": "2.0", "id": id, "error": error })
            }
            Message::Notification { method, params } => {
                json!({ "jsonrpc": "2.0", "method": method, "params": params })
            }
        }
    }

    pub fn from_json(value: &Value) -> Option<Message> {
        let obj = value.as_object()?;
        let id = obj.get("id").and_then(Value::as_i64);
        if let Some(id) = id {
            if obj.contains_key("result") {
                return Some(Message::Response {
                    id,
                    result: obj.get("result").cloned().unwrap_or(Value::Null),
                });
            }
            if let Some(err) = obj.get("error") {
                let code = err.get("code").and_then(Value::as_i64).unwrap_or(0);
                let message = err
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                return Some(Message::Error {
                    id,
                    code,
                    message,
                    data: err.get("data").cloned(),
                });
            }
            let method = obj.get("method").and_then(Value::as_str)?.to_string();
            return Some(Message::Request {
                id,
                method,
                params: obj.get("params").cloned().unwrap_or(Value::Null),
            });
        }
        let method = obj.get("method").and_then(Value::as_str)?.to_string();
        Some(Message::Notification {
            method,
            params: obj.get("params").cloned().unwrap_or(Value::Null),
        })
    }

    /// Owned counterpart of [`Message::from_json`]. Large result, params and
    /// error payloads are moved out of the object with `Value::remove`, so a
    /// completion frame with thousands of items is never deep-cloned while
    /// decoding.
    pub fn from_json_owned(value: Value) -> Option<Message> {
        let Value::Object(mut obj) = value else {
            return None;
        };
        let id = obj.remove("id").and_then(|id| id.as_i64());
        if let Some(id) = id {
            if let Some(result) = obj.remove("result") {
                return Some(Message::Response { id, result });
            }
            if let Some(error) = obj.remove("error") {
                let (code, message, data) = match error {
                    Value::Object(mut error) => (
                        error.remove("code").and_then(|code| code.as_i64()),
                        error.remove("message").and_then(|message| match message {
                            Value::String(message) => Some(message),
                            _ => None,
                        }),
                        error.remove("data"),
                    ),
                    _ => (None, None, None),
                };
                return Some(Message::Error {
                    id,
                    code: code.unwrap_or(0),
                    message: message.unwrap_or_default(),
                    data,
                });
            }
            let method = obj.remove("method").and_then(|method| match method {
                Value::String(method) => Some(method),
                _ => None,
            })?;
            return Some(Message::Request {
                id,
                method,
                params: obj.remove("params").unwrap_or(Value::Null),
            });
        }
        let method = obj.remove("method").and_then(|method| match method {
            Value::String(method) => Some(method),
            _ => None,
        })?;
        Some(Message::Notification {
            method,
            params: obj.remove("params").unwrap_or(Value::Null),
        })
    }
}

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------

#[derive(Debug)]
pub enum ProtocolError {
    Io(io::Error),
    MissingContentLength,
    InvalidContentLength(String),
    Truncated { expected: usize },
    InvalidJson(serde_json::Error),
    InvalidMessage(&'static str),
    ServerError { code: i64, message: String },
}

impl fmt::Display for ProtocolError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ProtocolError::Io(e) => write!(f, "protocol I/O error: {e}"),
            ProtocolError::MissingContentLength => write!(f, "missing Content-Length header"),
            ProtocolError::InvalidContentLength(v) => {
                write!(f, "invalid Content-Length value: {v}")
            }
            ProtocolError::Truncated { expected } => {
                write!(f, "truncated frame body: expected {expected} bytes")
            }
            ProtocolError::InvalidJson(e) => write!(f, "invalid JSON in frame: {e}"),
            ProtocolError::InvalidMessage(m) => write!(f, "invalid message shape: {m}"),
            ProtocolError::ServerError { code, message } => {
                write!(f, "language server error {code}: {message}")
            }
        }
    }
}

impl std::error::Error for ProtocolError {}

impl From<io::Error> for ProtocolError {
    fn from(e: io::Error) -> Self {
        ProtocolError::Io(e)
    }
}

// ---------------------------------------------------------------------------
// Framing
// ---------------------------------------------------------------------------

/// Read one Content-Length framed body. Headers end at a blank line.
pub fn read_frame<R: BufRead>(reader: &mut R) -> Result<Vec<u8>, ProtocolError> {
    let mut content_length: Option<usize> = None;
    let mut line = String::new();
    let mut header_bytes = 0;
    loop {
        line.clear();
        let remaining = MAX_HEADER_BYTES - header_bytes;
        let n = io::Read::take(&mut *reader, (remaining + 1) as u64)
            .read_line(&mut line)
            .map_err(ProtocolError::Io)?;
        if n > remaining {
            return Err(ProtocolError::InvalidMessage("frame headers exceed 8 KiB"));
        }
        if n == 0 {
            return Err(ProtocolError::InvalidMessage("unterminated frame headers"));
        }
        header_bytes += n;
        let trimmed = line.trim_end_matches(['\r', '\n']);
        if trimmed.is_empty() {
            break;
        }
        if let Some((name, value)) = trimmed.split_once(':')
            && name.trim().eq_ignore_ascii_case(HEADER_CONTENT_LENGTH)
        {
            if content_length.is_some() {
                return Err(ProtocolError::InvalidMessage("duplicate Content-Length"));
            }
            let v = value.trim();
            content_length = Some(
                v.parse::<usize>()
                    .map_err(|_| ProtocolError::InvalidContentLength(v.to_string()))?,
            );
        }
    }

    let len = content_length.ok_or(ProtocolError::MissingContentLength)?;
    if len > MAX_FRAME_BYTES {
        return Err(ProtocolError::InvalidContentLength(format!(
            "{len} exceeds the {MAX_FRAME_BYTES}-byte frame limit"
        )));
    }
    let mut body = vec![0u8; len];
    reader.read_exact(&mut body).map_err(|e| {
        if e.kind() == io::ErrorKind::UnexpectedEof {
            ProtocolError::Truncated { expected: len }
        } else {
            ProtocolError::Io(e)
        }
    })?;
    Ok(body)
}

pub fn read_message<R: BufRead>(reader: &mut R) -> Result<Message, ProtocolError> {
    let body = read_frame(reader)?;
    let value: Value = serde_json::from_slice(&body).map_err(ProtocolError::InvalidJson)?;
    Message::from_json_owned(value)
        .ok_or(ProtocolError::InvalidMessage("unrecognized message shape"))
}

/// Write exactly one frame: nothing but `Content-Length` and the body.
pub fn write_frame<W: Write>(writer: &mut W, body: &[u8]) -> io::Result<()> {
    write!(writer, "Content-Length: {}\r\n\r\n", body.len())?;
    writer.write_all(body)?;
    writer.flush()
}

pub fn write_message<W: Write>(writer: &mut W, message: &Message) -> io::Result<()> {
    let body = serde_json::to_vec(&message.to_json()).map_err(io::Error::other)?;
    write_frame(writer, &body)
}

// ---------------------------------------------------------------------------
// Correlated IDs and cancellation
// ---------------------------------------------------------------------------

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
