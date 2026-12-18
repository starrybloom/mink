//! LSP wire protocol: JSON-RPC frame framing and a correlated client.
//!
//! TODO(milestone-11): implement `Message`, `read_message`/`write_message`
//! (Content-Length framing) and `LspClient` (request/response correlation,
//! `$/cancelRequest`, poll). Port from the POC `mink_processes::protocol`.
