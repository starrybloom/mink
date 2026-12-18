//! LSP wire protocol: Content-Length framed JSON-RPC transport and a
//! correlated client.
//!
//! Frames are `Content-Length: N\r\n\r\n` followed by exactly N bytes of
//! UTF-8 JSON. Requests carry monotonic ids and can be cancelled with
//! `$/cancelRequest`; responses for cancelled ids are dropped before they can
//! reach a caller.

mod client;
mod framing;
mod message;

pub use client::{JsonRpc, LspClient, RequestRegistry, initialize_sequence};
pub use framing::{
    HEADER_CONTENT_LENGTH, MAX_FRAME_BYTES, MAX_HEADER_BYTES, ProtocolError, read_frame,
    read_message, write_frame, write_message,
};
pub use message::Message;
