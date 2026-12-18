//! Content-Length framed JSON-RPC transport.

use std::fmt;
use std::io::{self, BufRead, Write};

use serde_json::Value;

use super::message::Message;

pub const HEADER_CONTENT_LENGTH: &str = "Content-Length";
pub const MAX_FRAME_BYTES: usize = 64 * 1024 * 1024;
// exposed for integration tests
pub const MAX_HEADER_BYTES: usize = 8 * 1024;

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
