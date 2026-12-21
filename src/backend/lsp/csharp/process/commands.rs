//! Worker command and control message types.

use std::path::PathBuf;

use crate::csharp::protocol::Message;
use crate::csharp::session::RequestSpec;

// exposed for integration tests
pub enum CommandMessage {
    Sync {
        path: PathBuf,
        text: String,
        version: i64,
    },
    Close {
        path: PathBuf,
    },
    Request(RequestSpec),
    Index(RequestSpec),
    Lookup {
        path: PathBuf,
        version: i64,
        position: crate::csharp::requests::Position,
        reply: std::sync::mpsc::Sender<Option<super::usage::Counts>>,
    },
    Cancel {
        id: i64,
    },
    CancelGroup {
        key: String,
    },
    WorkspaceChanged,
    /// Manual restart (also the retry path after the automatic budget is spent).
    Restart,
    Shutdown,
}

// exposed for integration tests
pub enum Incoming {
    Command(CommandMessage),
    Server {
        generation: u64,
        message: Result<Message, String>,
    },
}

// exposed for integration tests
pub enum LoopEnd {
    Failed(String),
    Fatal(String),
    LoadFailed(String),
    Restart,
    Shutdown,
}

// exposed for integration tests
pub enum CommandControl {
    Continue,
    Restart,
    Shutdown,
}

pub(super) enum InitializeControl {
    Continue,
    Restart,
    Shutdown,
}

pub(super) enum InitializeFailure {
    Failed(String),
    Restart,
    Shutdown,
}
