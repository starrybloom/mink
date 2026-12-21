//! Handle to a running Roslyn worker thread.

use std::io;
use std::path::PathBuf;
use std::sync::mpsc::{self, SyncSender, TrySendError};
use std::sync::{Arc, RwLock};
use std::thread::JoinHandle;

use serde_json::Value;

use super::SERVICE_QUEUE;
use super::commands::{CommandMessage, Incoming};
use super::options::RoslynOptions;
use super::worker::run_worker;
use crate::csharp::capabilities::LanguageCapabilities;
use crate::csharp::listener::LanguageEvents;
use crate::csharp::requests::TypedRequest;
use crate::csharp::session::{REQUEST_TIMEOUT_ERROR, RequestSpec, await_reply_with_progress};

/// Handle to a running Roslyn worker thread.
pub struct RoslynHandle {
    pub(crate) usage: super::usage::UsageIndex,
    commands: SyncSender<Incoming>,
    capabilities: Arc<RwLock<Option<LanguageCapabilities>>>,
    events: Arc<LanguageEvents>,
    join: Option<JoinHandle<()>>,
}

impl RoslynHandle {
    /// Start the worker thread. The `LspServerStateChanged` lifecycle events
    /// report progress; the handle is immediately usable (commands queue).
    pub fn start(options: RoslynOptions) -> io::Result<Self> {
        Self::start_with_events(options, Arc::new(LanguageEvents::none()))
    }

    /// Start the worker with a live-event sink. Used by
    /// [`crate::csharp::CSharpSession::open_project`].
    pub(crate) fn start_with_events(
        mut options: RoslynOptions,
        events: Arc<LanguageEvents>,
    ) -> io::Result<Self> {
        // Cloned launch options must never share results between live servers.
        options.usage = Default::default();
        let (commands, receiver) = mpsc::sync_channel::<Incoming>(SERVICE_QUEUE);
        let usage = options.usage.clone();
        let inbound = commands.clone();
        let capabilities = Arc::new(RwLock::new(None));
        let retained = Arc::clone(&capabilities);
        let worker_events = Arc::clone(&events);
        let join = std::thread::Builder::new()
            .name("mink-roslyn".to_string())
            .spawn(move || run_worker(options, receiver, inbound, retained, worker_events))?;
        Ok(Self {
            usage,
            commands,
            capabilities,
            events,
            join: Some(join),
        })
    }

    fn send(&self, command: CommandMessage) -> Result<(), String> {
        self.commands
            .try_send(Incoming::Command(command))
            .map_err(|error| match error {
                TrySendError::Full(_) => {
                    "C# language service is busy; the update was not queued".to_string()
                }
                TrySendError::Disconnected(_) => "C# language service disconnected".to_string(),
            })
    }

    pub fn sync_document(
        &self,
        path: impl Into<PathBuf>,
        text: impl Into<String>,
        version: i64,
    ) -> Result<(), String> {
        self.send(CommandMessage::Sync {
            path: path.into(),
            text: text.into(),
            version,
        })
    }

    pub fn close_document(&self, path: impl Into<PathBuf>) -> Result<(), String> {
        self.send(CommandMessage::Close { path: path.into() })
    }

    pub(crate) fn indexed_counts(
        &self,
        path: &std::path::Path,
        version: i64,
        position: crate::csharp::requests::Position,
    ) -> Option<super::usage::Counts> {
        // Queue behind edits so even a change in a different file invalidates the lookup first.
        let (reply, result) = mpsc::channel();
        self.send(CommandMessage::Lookup {
            path: path.to_owned(),
            version,
            position,
            reply,
        })
        .ok()?;
        result
            .recv_timeout(std::time::Duration::from_millis(100))
            .ok()?
    }

    pub fn submit_request(&self, spec: RequestSpec) -> Result<(), String> {
        self.send(CommandMessage::Request(spec))
    }

    /// Submit one correlated request and block until its reply arrives or the
    /// timeout expires. Requests sharing the resolved cancel key supersede an
    /// earlier in-flight request; a local timeout also cancels the group on
    /// the worker so a late server reply is dropped.
    pub fn request(&self, request: TypedRequest) -> Result<Value, String> {
        self.request_with_progress(request, None)
    }

    pub(crate) fn request_with_progress(
        &self,
        mut request: TypedRequest,
        progress: Option<&mut dyn FnMut(&Value)>,
    ) -> Result<Value, String> {
        if progress.is_some() {
            use std::sync::atomic::{AtomicU64, Ordering};
            static NEXT: AtomicU64 = AtomicU64::new(1);
            request.params["partialResultToken"] =
                Value::String(format!("refs-{}", NEXT.fetch_add(1, Ordering::Relaxed)));
        }
        let key = request.resolved_cancel_key();
        let timeout = request.timeout;
        let (reply, response) = mpsc::channel();
        let spec = RequestSpec {
            path: request.path,
            text: request.text,
            version: request.version,
            method: request.method,
            params: request.params,
            timeout,
            cancel_key: Some(key.clone()),
            supersede: request.supersede,
            reply,
        };
        self.submit_request(spec)?;
        match await_reply_with_progress(response, timeout, progress) {
            Ok(value) => Ok(value),
            Err(error) => {
                if error == REQUEST_TIMEOUT_ERROR {
                    let _ = self.cancel_group(key);
                }
                Err(error)
            }
        }
    }

    pub fn cancel(&self, id: i64) -> Result<(), String> {
        self.send(CommandMessage::Cancel { id })
    }

    pub fn cancel_group(&self, key: impl Into<String>) -> Result<(), String> {
        self.send(CommandMessage::CancelGroup { key: key.into() })
    }

    pub fn workspace_changed(&self) -> Result<(), String> {
        self.send(CommandMessage::WorkspaceChanged)
    }

    /// Manual restart / retry after the automatic restart budget is exhausted.
    pub fn restart(&self) -> Result<(), String> {
        self.send(CommandMessage::Restart)
    }

    pub fn capabilities(&self) -> Option<LanguageCapabilities> {
        self.capabilities
            .read()
            .ok()
            .and_then(|capabilities| capabilities.clone())
    }

    pub fn shutdown(mut self) {
        self.stop();
    }

    fn stop(&mut self) {
        // Silence live callbacks before waking the worker so no late status or
        // diagnostics from this session can reach the listener after release.
        self.events.deactivate();
        match self
            .commands
            .try_send(Incoming::Command(CommandMessage::Shutdown))
        {
            Ok(()) => {}
            Err(TrySendError::Full(incoming)) => {
                let _ = self.commands.send(incoming);
            }
            Err(TrySendError::Disconnected(_)) => {}
        }
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

impl Drop for RoslynHandle {
    fn drop(&mut self) {
        self.stop();
    }
}
