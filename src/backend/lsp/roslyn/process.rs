//! Roslyn LSP process lifecycle: spawn, blocking reader thread, writer loop,
//! initialize handshake, open-document replay after restarts, bounded automatic
//! restarts with a manual-retry path, and background pull-diagnostics
//! scheduling.
//!
//! The worker blocks on its command channel until the next request deadline or
//! pull deadline; the reader thread performs blocking protocol reads and feeds
//! frames into the same channel, so there is no busy polling.

use std::collections::BTreeMap;
use std::io::{self, BufReader, BufWriter, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, SyncSender, TrySendError};
use std::sync::{Arc, RwLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use mink_runtime::events::LspServerState;
use serde_json::{Value, json};

use crate::csharp::{self, RoslynCommand};

use super::capabilities::{
    DEFAULT_REQUEST_TIMEOUT, LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_CHANGE, LSP_METHOD_DID_OPEN,
    LSP_METHOD_INITIALIZED, LanguageCapabilities, MAX_RESTARTS_WINDOW, restart_allowed,
};
use super::diagnostics::{DiagnosticsReconciler, dispatch_server_state};
use super::protocol::{Message, read_message, write_message};
use super::requests::{file_uri, initialize_params, project_open_params, solution_open_params};
use super::session::{LanguageSession, RequestSpec};

pub const LANGUAGE: &str = "csharp";
const PROVIDER: &str = "roslyn";
const SERVICE_QUEUE: usize = 32;

/// Deadline for one background pull-diagnostics request. The first pull can
/// wait on Roslyn's analyzer initialization.
pub const DIAGNOSTIC_PULL_TIMEOUT: Duration = Duration::from_secs(100);
/// Coalescing delay between a document change and its diagnostics pull.
pub const DIAGNOSTIC_PULL_DEBOUNCE: Duration = Duration::from_millis(250);
/// Delay before retrying a failed or superseded pull.
pub const DIAGNOSTIC_PULL_RETRY_DELAY: Duration = Duration::from_secs(1);
/// Diagnostics pulls yield to interactive work for this quiet window.
pub const DIAGNOSTIC_PULL_QUIET: Duration = Duration::from_secs(2);

/// Bounded automatic-restart budget: at most three restarts in a rolling
/// 60-second window. A manual retry resets the budget.
#[derive(Debug, Default)]
pub struct RestartBudget {
    attempts: Vec<Instant>,
}

impl RestartBudget {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn can_restart(&self, now: Instant) -> bool {
        restart_allowed(&self.attempts, now)
    }

    pub fn note_restart(&mut self, now: Instant) {
        self.attempts
            .retain(|attempt| now.saturating_duration_since(*attempt) <= MAX_RESTARTS_WINDOW);
        self.attempts.push(now);
    }

    pub fn remaining(&self, now: Instant) -> usize {
        let recent = self
            .attempts
            .iter()
            .filter(|attempt| now.saturating_duration_since(**attempt) <= MAX_RESTARTS_WINDOW)
            .count();
        super::capabilities::MAX_RESTARTS_PER_MINUTE.saturating_sub(recent)
    }

    /// Manual retry path: forget the exhausted window.
    pub fn reset(&mut self) {
        self.attempts.clear();
    }
}

/// Workspace and launch options for one Roslyn worker.
#[derive(Debug, Clone)]
pub struct RoslynOptions {
    pub workspace_root: PathBuf,
    pub workspace_name: Option<String>,
    pub solution: Option<PathBuf>,
    pub projects: Vec<PathBuf>,
    pub auto_load_projects: bool,
    pub log_dir: PathBuf,
}

impl RoslynOptions {
    pub fn new(workspace_root: impl Into<PathBuf>) -> Self {
        let workspace_root = workspace_root.into();
        let workspace_name = workspace_root
            .file_name()
            .map(|name| name.to_string_lossy().into_owned());
        Self {
            workspace_root,
            workspace_name,
            solution: None,
            projects: Vec::new(),
            auto_load_projects: false,
            log_dir: super::capabilities::roslyn_log_dir(),
        }
    }

    pub fn with_solution(mut self, solution: impl Into<PathBuf>) -> Self {
        self.solution = Some(solution.into());
        self
    }

    pub fn with_projects(mut self, projects: impl IntoIterator<Item = impl Into<PathBuf>>) -> Self {
        self.projects = projects.into_iter().map(Into::into).collect();
        self
    }

    pub fn with_auto_load_projects(mut self, auto_load_projects: bool) -> Self {
        self.auto_load_projects = auto_load_projects;
        self
    }

    pub fn with_log_dir(mut self, log_dir: impl Into<PathBuf>) -> Self {
        self.log_dir = log_dir.into();
        self
    }

    fn auto_load(&self) -> bool {
        self.auto_load_projects || (self.solution.is_none() && self.projects.is_empty())
    }

    /// `solution/open` / `project/open` notification sent after `initialized`.
    pub fn workspace_open_notification(&self) -> Option<Message> {
        if let Some(solution) = &self.solution {
            return Some(Message::Notification {
                method: "solution/open".to_string(),
                params: solution_open_params(&file_uri(solution)),
            });
        }
        if !self.projects.is_empty() {
            let uris: Vec<String> = self.projects.iter().map(|path| file_uri(path)).collect();
            return Some(Message::Notification {
                method: "project/open".to_string(),
                params: project_open_params(&uris),
            });
        }
        None
    }
}

enum CommandMessage {
    Sync {
        path: PathBuf,
        text: String,
        version: i64,
    },
    Close {
        path: PathBuf,
    },
    Request(RequestSpec),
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

enum Incoming {
    Command(CommandMessage),
    Server {
        generation: u64,
        message: Result<Message, String>,
    },
}

/// Handle to a running Roslyn worker thread.
pub struct RoslynHandle {
    commands: SyncSender<Incoming>,
    capabilities: Arc<RwLock<Option<LanguageCapabilities>>>,
    join: Option<JoinHandle<()>>,
}

impl RoslynHandle {
    /// Start the worker thread. The `LspServerStateChanged` lifecycle events
    /// report progress; the handle is immediately usable (commands queue).
    pub fn start(options: RoslynOptions) -> io::Result<Self> {
        let (commands, receiver) = mpsc::sync_channel::<Incoming>(SERVICE_QUEUE);
        let inbound = commands.clone();
        let capabilities = Arc::new(RwLock::new(None));
        let retained = Arc::clone(&capabilities);
        let join = std::thread::Builder::new()
            .name("mink-roslyn".to_string())
            .spawn(move || run_worker(options, receiver, inbound, retained))?;
        Ok(Self {
            commands,
            capabilities,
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

    pub fn submit_request(&self, spec: RequestSpec) -> Result<(), String> {
        self.send(CommandMessage::Request(spec))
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

fn clear_shared_capabilities(capabilities: &Arc<RwLock<Option<LanguageCapabilities>>>) {
    if let Ok(mut slot) = capabilities.write() {
        *slot = None;
    }
}

fn dispatch_running() {
    dispatch_server_state(LANGUAGE, LspServerState::Running);
}

fn dispatch_starting() {
    dispatch_server_state(LANGUAGE, LspServerState::Starting);
}

fn dispatch_stopped() {
    dispatch_server_state(LANGUAGE, LspServerState::Stopped);
}

fn dispatch_failed(reason: String) {
    dispatch_server_state(LANGUAGE, LspServerState::Failed { reason });
}

fn run_worker(
    options: RoslynOptions,
    commands: Receiver<Incoming>,
    inbound: SyncSender<Incoming>,
    capabilities: Arc<RwLock<Option<LanguageCapabilities>>>,
) {
    let mut session = LanguageSession::new();
    let mut reconciler = DiagnosticsReconciler::new(LANGUAGE, PROVIDER);
    let mut budget = RestartBudget::new();

    loop {
        dispatch_starting();
        let outcome = {
            let mut worker = Worker {
                options: &options,
                commands: &commands,
                inbound: &inbound,
                capabilities: &capabilities,
                session: &mut session,
                reconciler: &mut reconciler,
            };
            worker.run_attempt()
        };
        match outcome {
            LoopEnd::Shutdown => {
                session.disconnect("C# language service stopped");
                clear_shared_capabilities(&capabilities);
                dispatch_stopped();
                return;
            }
            LoopEnd::Restart => {
                session.disconnect("C# language server restart requested");
                clear_shared_capabilities(&capabilities);
                budget.reset();
                session.begin_restart();
            }
            LoopEnd::Failed(reason) => {
                session.disconnect(&reason);
                clear_shared_capabilities(&capabilities);
                let now = Instant::now();
                if budget.can_restart(now) {
                    budget.note_restart(now);
                    session.begin_restart();
                    continue;
                }
                dispatch_failed(reason.clone());
                if !wait_for_manual_retry(
                    &commands,
                    &mut session,
                    &mut reconciler,
                    &mut budget,
                    reason,
                ) {
                    dispatch_stopped();
                    return;
                }
                session.begin_restart();
            }
            LoopEnd::Fatal(reason) => {
                session.disconnect(&reason);
                clear_shared_capabilities(&capabilities);
                dispatch_failed(reason.clone());
                if !wait_for_manual_retry(
                    &commands,
                    &mut session,
                    &mut reconciler,
                    &mut budget,
                    reason,
                ) {
                    dispatch_stopped();
                    return;
                }
                session.begin_restart();
            }
        }
    }
}

/// Wait in the failed state until a manual retry or shutdown. Returns true when
/// a manual retry was requested; the caller replays via `begin_restart`. Edits keep updating the document records so a retry replays
/// the latest buffers.
fn wait_for_manual_retry(
    commands: &Receiver<Incoming>,
    session: &mut LanguageSession,
    reconciler: &mut DiagnosticsReconciler,
    budget: &mut RestartBudget,
    reason: String,
) -> bool {
    loop {
        match commands.recv() {
            Ok(Incoming::Server { .. }) => {}
            Ok(Incoming::Command(command)) => match command {
                CommandMessage::Sync {
                    path,
                    text,
                    version,
                } => {
                    session.record_sync(&path, &text, version);
                    if let Some(document) = session.documents().get(&path) {
                        reconciler.open_document(&document.uri, Some(document.version));
                    }
                }
                CommandMessage::Close { path } => {
                    reconciler.close_document(&file_uri(&path));
                    session.record_close(&path);
                }
                CommandMessage::Request(spec) => {
                    let _ = spec
                        .reply
                        .send(Err(format!("C# language service is unavailable: {reason}")));
                }
                CommandMessage::Cancel { .. } | CommandMessage::CancelGroup { .. } => {}
                CommandMessage::WorkspaceChanged => {
                    let uris: Vec<String> = session
                        .documents()
                        .values()
                        .map(|document| document.uri.clone())
                        .collect();
                    let _ = session.workspace_changed();
                    for uri in uris {
                        reconciler.close_document(&uri);
                    }
                }
                CommandMessage::Restart => {
                    budget.reset();
                    return true;
                }
                CommandMessage::Shutdown => {
                    session.disconnect("C# language service stopped");
                    return false;
                }
            },
            Err(_) => {
                session.disconnect("C# language service stopped");
                return false;
            }
        }
    }
}

enum LoopEnd {
    Failed(String),
    Fatal(String),
    Restart,
    Shutdown,
}

enum CommandControl {
    Continue,
    Restart,
    Shutdown,
}

enum InitializeControl {
    Continue,
    Restart,
    Shutdown,
}

struct Worker<'a> {
    options: &'a RoslynOptions,
    commands: &'a Receiver<Incoming>,
    inbound: &'a SyncSender<Incoming>,
    capabilities: &'a Arc<RwLock<Option<LanguageCapabilities>>>,
    session: &'a mut LanguageSession,
    reconciler: &'a mut DiagnosticsReconciler,
}

impl Worker<'_> {
    fn run_attempt(&mut self) -> LoopEnd {
        let command =
            match csharp::resolve_command_with(&self.options.log_dir, self.options.auto_load()) {
                Ok(command) => command,
                Err(error) => return LoopEnd::Fatal(error),
            };
        let mut guard = match ChildGuard::spawn(&command, &self.options.workspace_root) {
            Ok(guard) => guard,
            Err(error) => return LoopEnd::Fatal(format!("failed to spawn Roslyn: {error}")),
        };
        let stdin = match guard.child.stdin.take() {
            Some(stdin) => stdin,
            None => return LoopEnd::Fatal("Roslyn stdin is unavailable".to_string()),
        };
        let stdout = match guard.child.stdout.take() {
            Some(stdout) => stdout,
            None => return LoopEnd::Fatal("Roslyn stdout is unavailable".to_string()),
        };
        let mut writer = BufWriter::new(stdin);
        let generation = self.session.generation();
        {
            let inbound = self.inbound.clone();
            let spawned = std::thread::Builder::new()
                .name(format!("mink-roslyn-reader-{generation}"))
                .spawn(move || {
                    // Roslyn completion/diagnostic frames routinely span
                    // hundreds of KiB; a 64 KiB buffer avoids repeated reads.
                    let mut stdout = BufReader::with_capacity(64 * 1024, stdout);
                    loop {
                        let message = read_message(&mut stdout).map_err(|error| error.to_string());
                        let terminal = message.is_err();
                        if inbound
                            .send(Incoming::Server {
                                generation,
                                message,
                            })
                            .is_err()
                            || terminal
                        {
                            break;
                        }
                    }
                });
            if let Err(error) = spawned {
                return LoopEnd::Fatal(format!("failed to start Roslyn reader: {error}"));
            }
        }

        let mut pulls = PullSchedule::new();
        match self.initialize_phase(&mut writer, &generation, &mut pulls) {
            Ok(initialize_result) => {
                if let Err(error) = self.session.set_capabilities(initialize_result) {
                    return LoopEnd::Failed(error);
                }
                if let Err(error) = write_message(
                    &mut writer,
                    &Message::Notification {
                        method: LSP_METHOD_INITIALIZED.to_string(),
                        params: json!({}),
                    },
                ) {
                    return LoopEnd::Failed(error.to_string());
                }
                if let Some(notification) = self.options.workspace_open_notification()
                    && let Err(error) = write_message(&mut writer, &notification)
                {
                    return LoopEnd::Failed(error.to_string());
                }
                for document in self.session.documents().values() {
                    self.reconciler
                        .open_document(&document.uri, Some(document.version));
                }
                for message in self.session.replay_open_documents() {
                    if let Err(error) = write_message(&mut writer, &message) {
                        return LoopEnd::Failed(error.to_string());
                    }
                }
                if let Some(capabilities) = self.session.capabilities() {
                    if let Ok(mut slot) = self.capabilities.write() {
                        *slot = Some(capabilities.clone());
                    }
                    pulls.set_enabled(capabilities.pull_diagnostics);
                }
                pulls.schedule_all(self.session.documents().keys().cloned(), Instant::now());
                dispatch_running();
                self.service_loop(&mut guard.child, &mut writer, &mut pulls)
            }
            Err(InitializeFailure::Shutdown) => LoopEnd::Shutdown,
            Err(InitializeFailure::Restart) => LoopEnd::Restart,
            Err(InitializeFailure::Failed(error)) => LoopEnd::Failed(error),
        }
    }

    fn initialize_phase<W: Write>(
        &mut self,
        writer: &mut W,
        generation: &u64,
        pulls: &mut PullSchedule,
    ) -> Result<Value, InitializeFailure> {
        let root_uri = file_uri(&self.options.workspace_root);
        let params = initialize_params(Some(&root_uri), self.options.workspace_name.as_deref());
        let (initialize_id, initialize_request) = self.session.begin_initialize(params);
        write_message(writer, &initialize_request)
            .map_err(|error| InitializeFailure::Failed(error.to_string()))?;
        let deadline = Instant::now() + DEFAULT_REQUEST_TIMEOUT;
        loop {
            let now = Instant::now();
            if now >= deadline {
                return Err(InitializeFailure::Failed(
                    "Roslyn initialize timed out".to_string(),
                ));
            }
            let incoming = match self
                .commands
                .recv_timeout(deadline.saturating_duration_since(now))
            {
                Ok(incoming) => incoming,
                Err(RecvTimeoutError::Timeout) => continue,
                Err(RecvTimeoutError::Disconnected) => return Err(InitializeFailure::Shutdown),
            };
            match incoming {
                Incoming::Server {
                    generation: message_generation,
                    message,
                } if message_generation == *generation => match message {
                    Ok(Message::Response { id, result }) if id == initialize_id => {
                        return Ok(result);
                    }
                    Ok(Message::Error {
                        id, code, message, ..
                    }) if id == initialize_id => {
                        return Err(InitializeFailure::Failed(format!(
                            "Roslyn initialize failed ({code}): {message}"
                        )));
                    }
                    Ok(message) => self
                        .handle_server_message(writer, message, pulls)
                        .map_err(InitializeFailure::Failed)?,
                    Err(error) => return Err(InitializeFailure::Failed(error)),
                },
                Incoming::Server { .. } => {}
                Incoming::Command(command) => match self.handle_initialize_command(command) {
                    InitializeControl::Continue => {}
                    InitializeControl::Restart => return Err(InitializeFailure::Restart),
                    InitializeControl::Shutdown => return Err(InitializeFailure::Shutdown),
                },
            }
        }
    }

    fn handle_initialize_command(&mut self, command: CommandMessage) -> InitializeControl {
        match command {
            CommandMessage::Sync {
                path,
                text,
                version,
            } => {
                self.session.record_sync(&path, &text, version);
                if let Some(document) = self.session.documents().get(&path) {
                    self.reconciler
                        .open_document(&document.uri, Some(document.version));
                }
                InitializeControl::Continue
            }
            CommandMessage::Close { path } => {
                self.reconciler.close_document(&file_uri(&path));
                self.session.record_close(&path);
                InitializeControl::Continue
            }
            CommandMessage::Request(spec) => {
                let _ = spec
                    .reply
                    .send(Err("C# language service is initializing".to_string()));
                InitializeControl::Continue
            }
            CommandMessage::Cancel { .. } | CommandMessage::CancelGroup { .. } => {
                InitializeControl::Continue
            }
            CommandMessage::WorkspaceChanged => {
                let uris: Vec<String> = self
                    .session
                    .documents()
                    .values()
                    .map(|document| document.uri.clone())
                    .collect();
                let _ = self.session.workspace_changed();
                for uri in uris {
                    self.reconciler.close_document(&uri);
                }
                InitializeControl::Continue
            }
            CommandMessage::Restart => InitializeControl::Restart,
            CommandMessage::Shutdown => InitializeControl::Shutdown,
        }
    }

    fn service_loop<W: Write>(
        &mut self,
        child: &mut Child,
        writer: &mut W,
        pulls: &mut PullSchedule,
    ) -> LoopEnd {
        loop {
            let now = Instant::now();
            for message in self.session.expire(now) {
                if let Err(error) = write_message(writer, &message) {
                    return LoopEnd::Failed(error.to_string());
                }
            }
            pulls.watchdog(now);
            if pulls.enabled() && !self.session.has_interactive_pending() && pulls.may_pull(now) {
                for path in pulls.due_now(now) {
                    if let Err(error) = self.submit_pull(writer, &path, pulls, now) {
                        return LoopEnd::Failed(error);
                    }
                }
            }
            if let Ok(Some(status)) = child.try_wait() {
                return LoopEnd::Failed(format!("Roslyn language server exited ({status})"));
            }
            let wait = self.next_wait(now, pulls);
            let incoming = match wait {
                Some(duration) => match self.commands.recv_timeout(duration) {
                    Ok(incoming) => incoming,
                    Err(RecvTimeoutError::Timeout) => continue,
                    Err(RecvTimeoutError::Disconnected) => return LoopEnd::Shutdown,
                },
                None => match self.commands.recv() {
                    Ok(incoming) => incoming,
                    Err(_) => return LoopEnd::Shutdown,
                },
            };
            match incoming {
                Incoming::Server {
                    generation,
                    message,
                } => {
                    if generation != self.session.generation() {
                        continue;
                    }
                    match message {
                        Ok(message) => {
                            if let Err(error) = self.handle_server_message(writer, message, pulls) {
                                return LoopEnd::Failed(error);
                            }
                        }
                        Err(error) => return LoopEnd::Failed(error),
                    }
                }
                Incoming::Command(command) => match self.handle_command(writer, command, pulls) {
                    Ok(CommandControl::Continue) => {}
                    Ok(CommandControl::Restart) => return LoopEnd::Restart,
                    Ok(CommandControl::Shutdown) => return LoopEnd::Shutdown,
                    Err(error) => return LoopEnd::Failed(error),
                },
            }
        }
    }

    fn next_wait(&self, now: Instant, pulls: &PullSchedule) -> Option<Duration> {
        let mut next: Option<Instant> = self.session.next_deadline();
        if let Some(pull_deadline) = pulls.next_deadline(now) {
            next = Some(next.map_or(pull_deadline, |at| at.min(pull_deadline)));
        }
        next.map(|at| at.saturating_duration_since(now))
    }

    fn handle_command<W: Write>(
        &mut self,
        writer: &mut W,
        command: CommandMessage,
        pulls: &mut PullSchedule,
    ) -> Result<CommandControl, String> {
        let now = Instant::now();
        match command {
            CommandMessage::Sync {
                path,
                text,
                version,
            } => {
                let already_open = self.session.documents().contains_key(&path);
                if already_open {
                    let (cancels, cancelled_paths) = self.session.cancel_pending_pulls();
                    send_all(writer, &cancels)?;
                    for cancelled in cancelled_paths {
                        pulls.requeue(cancelled, now);
                    }
                    pulls.note_interactive(now);
                }
                let messages = self.session.sync(&path, &text, version);
                if messages.iter().any(is_open_or_change) {
                    if let Some(document) = self.session.documents().get(&path) {
                        self.reconciler
                            .open_document(&document.uri, Some(document.version));
                    }
                    pulls.schedule(path, now);
                }
                send_all(writer, &messages)?;
                Ok(CommandControl::Continue)
            }
            CommandMessage::Close { path } => {
                pulls.clear_path(&path);
                let messages = self.session.close(&path);
                self.reconciler.close_document(&file_uri(&path));
                send_all(writer, &messages)?;
                Ok(CommandControl::Continue)
            }
            CommandMessage::Request(spec) => {
                let path = spec.path.clone();
                if spec.method != LSP_METHOD_DIAGNOSTIC {
                    let (cancels, cancelled_paths) = self.session.cancel_pending_pulls();
                    send_all(writer, &cancels)?;
                    for cancelled in cancelled_paths {
                        pulls.requeue(cancelled, now);
                    }
                    pulls.note_interactive(now);
                }
                let messages = self.session.submit(spec, now);
                if messages.iter().any(is_open_or_change) {
                    if let Some(document) = self.session.documents().get(&path) {
                        self.reconciler
                            .open_document(&document.uri, Some(document.version));
                    }
                    pulls.schedule(path, now);
                }
                send_all(writer, &messages)?;
                Ok(CommandControl::Continue)
            }
            CommandMessage::Cancel { id } => {
                let messages = self.session.cancel(id);
                send_all(writer, &messages)?;
                Ok(CommandControl::Continue)
            }
            CommandMessage::CancelGroup { key } => {
                let messages = self.session.cancel_group(&key);
                send_all(writer, &messages)?;
                Ok(CommandControl::Continue)
            }
            CommandMessage::WorkspaceChanged => {
                pulls.clear_all();
                let uris: Vec<String> = self
                    .session
                    .documents()
                    .values()
                    .map(|document| document.uri.clone())
                    .collect();
                let messages = self.session.workspace_changed();
                for uri in uris {
                    self.reconciler.close_document(&uri);
                }
                clear_shared_capabilities(self.capabilities);
                send_all(writer, &messages)?;
                Ok(CommandControl::Continue)
            }
            CommandMessage::Restart => Ok(CommandControl::Restart),
            CommandMessage::Shutdown => Ok(CommandControl::Shutdown),
        }
    }

    fn submit_pull<W: Write>(
        &mut self,
        writer: &mut W,
        path: &Path,
        pulls: &mut PullSchedule,
        now: Instant,
    ) -> Result<(), String> {
        let Some((text, version)) = self
            .session
            .documents()
            .get(path)
            .map(|document| (document.text.clone(), document.version))
        else {
            pulls.finished(path);
            return Ok(());
        };
        let (reply, _response) = mpsc::channel();
        let spec = RequestSpec {
            path: path.to_path_buf(),
            text,
            version,
            method: LSP_METHOD_DIAGNOSTIC.to_string(),
            params: json!({ "textDocument": { "uri": file_uri(path) } }),
            timeout: pulls.timeout,
            cancel_key: Some(format!("diagnostics:{}", path.to_string_lossy())),
            supersede: true,
            reply,
        };
        let messages = self.session.submit(spec, now);
        send_all(writer, &messages)?;
        if messages
            .iter()
            .any(|message| matches!(message, Message::Request { .. }))
        {
            pulls.mark_submitted(path, now);
        } else {
            pulls.retry(path.to_path_buf(), now);
        }
        Ok(())
    }

    fn handle_server_message<W: Write>(
        &mut self,
        writer: &mut W,
        message: Message,
        pulls: &mut PullSchedule,
    ) -> Result<(), String> {
        match message {
            Message::Response { id, result } => {
                let pending_pull_path = self.session.pending_diagnostics_pull(id);
                let pull = self.session.take_diagnostic_pull(id, &result);
                if let Some(path) = pull
                    .as_ref()
                    .map(|answer| answer.primary.clone())
                    .or(pending_pull_path)
                {
                    pulls.finished(&path);
                }
                let completed = self.session.complete(id, Ok(result));
                if completed && let Some(answer) = pull {
                    for report in &answer.reports {
                        let _ = self.reconciler.apply_pull_report(PROVIDER, report);
                    }
                }
            }
            Message::Error {
                id,
                code,
                message,
                data,
            } => {
                if let Some(path) = self.session.pending_diagnostics_pull(id) {
                    let retrigger = data
                        .as_ref()
                        .and_then(|data| data.get("retriggerRequest"))
                        .and_then(Value::as_bool)
                        .unwrap_or(code == -32802);
                    if retrigger {
                        pulls.retry(path, Instant::now());
                    } else {
                        pulls.finished(&path);
                    }
                }
                let _ = self.session.complete(id, Err(message));
            }
            Message::Notification { method, params } => {
                if method == "workspace/projectInitializationComplete" {
                    if !self.session.has_interactive_pending() {
                        pulls.clear_interactive_quiet();
                    }
                    pulls.schedule_all(self.session.documents().keys().cloned(), Instant::now());
                }
                if let Some(notification) = self.session.notification(&method, &params) {
                    let _ = self.reconciler.apply_push(&notification);
                }
            }
            Message::Request { id, method, params } => {
                let response = self.server_request_response(id, &method, &params, pulls);
                write_message(writer, &response).map_err(|error| error.to_string())?;
            }
        }
        Ok(())
    }

    fn server_request_response(
        &mut self,
        id: i64,
        method: &str,
        params: &Value,
        pulls: &mut PullSchedule,
    ) -> Message {
        let result = match method {
            "window/workDoneProgress/create" => Value::Null,
            "workspace/configuration" => {
                let count = params["items"].as_array().map_or(0, |items| items.len());
                json!(vec![Value::Null; count])
            }
            "client/registerCapability" => {
                let mut changed = false;
                if let Some(registrations) = params["registrations"].as_array() {
                    for registration in registrations {
                        match registration["method"].as_str() {
                            Some(LSP_METHOD_DIAGNOSTIC) => {
                                self.session.enable_pull_diagnostics();
                                let enabled = self
                                    .session
                                    .capabilities()
                                    .is_some_and(|capabilities| capabilities.pull_diagnostics);
                                pulls.set_enabled(enabled);
                                pulls.schedule_all(
                                    self.session.documents().keys().cloned(),
                                    Instant::now(),
                                );
                                changed = true;
                            }
                            Some(LSP_METHOD_DID_CHANGE)
                                if registration["registerOptions"]["syncKind"].as_i64()
                                    == Some(2) =>
                            {
                                self.session.set_incremental_sync(true);
                                changed = true;
                            }
                            _ => {}
                        }
                    }
                }
                if changed {
                    self.refresh_shared_capabilities();
                }
                Value::Null
            }
            "client/unregisterCapability" => Value::Null,
            "workspace/workspaceFolders" => {
                let root = &self.options.workspace_root;
                let name = self.options.workspace_name.clone().unwrap_or_else(|| {
                    root.file_name()
                        .unwrap_or_default()
                        .to_string_lossy()
                        .into_owned()
                });
                json!([{ "uri": file_uri(root), "name": name }])
            }
            "workspace/applyEdit" => json!({
                "applied": false,
                "failureReason": "Workspace edits require an explicit editor operation"
            }),
            "workspace/diagnostic/refresh" => {
                pulls.schedule_all(self.session.documents().keys().cloned(), Instant::now());
                Value::Null
            }
            _ => {
                return Message::Error {
                    id,
                    code: -32601,
                    message: format!("Unsupported server request: {method}"),
                    data: None,
                };
            }
        };
        Message::Response { id, result }
    }

    fn refresh_shared_capabilities(&self) {
        if let Some(capabilities) = self.session.capabilities()
            && let Ok(mut slot) = self.capabilities.write()
        {
            *slot = Some(capabilities.clone());
        }
    }
}

fn is_open_or_change(message: &Message) -> bool {
    matches!(
        message,
        Message::Notification { method, .. }
            if matches!(method.as_str(), LSP_METHOD_DID_OPEN | LSP_METHOD_DID_CHANGE)
    )
}

fn send_all<W: Write>(writer: &mut W, messages: &[Message]) -> Result<(), String> {
    for message in messages {
        write_message(writer, message).map_err(|error| error.to_string())?;
    }
    Ok(())
}

enum InitializeFailure {
    Failed(String),
    Restart,
    Shutdown,
}

struct ChildGuard {
    child: Child,
}

impl ChildGuard {
    fn spawn(command: &RoslynCommand, cwd: &Path) -> io::Result<Self> {
        let mut child = Command::new(&command.program);
        child
            .args(&command.args)
            .current_dir(cwd)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        for (name, value) in runtime_env(&command.program) {
            child.env(name, value);
        }
        Ok(Self {
            child: child.spawn()?,
        })
    }
}

impl Drop for ChildGuard {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// If the resolved apphost sits next to a private `.NET` runtime directory,
/// point the child at it (matching the POC's provisioned tool layout).
fn runtime_env(program: &Path) -> Vec<(String, String)> {
    let Some(parent) = program.parent() else {
        return Vec::new();
    };
    let runtime = parent.join("dotnet");
    let dotnet = runtime.join(format!("dotnet{}", std::env::consts::EXE_SUFFIX));
    if !dotnet.is_file() {
        return Vec::new();
    }
    let root = runtime.to_string_lossy().into_owned();
    let arch = if cfg!(target_arch = "aarch64") {
        "ARM64"
    } else {
        "X64"
    };
    vec![
        ("DOTNET_ROOT".to_string(), root.clone()),
        (format!("DOTNET_ROOT_{arch}"), root),
    ]
}

/// Pull-diagnostics scheduling for one server generation. Pulls are debounced,
/// yield to interactive work, are cancelled when an interactive request
/// arrives, and are retried on failure or timeout.
struct PullSchedule {
    enabled: bool,
    debounce: Duration,
    retry_delay: Duration,
    quiet_delay: Duration,
    timeout: Duration,
    due: BTreeMap<PathBuf, Instant>,
    in_flight: BTreeMap<PathBuf, Instant>,
    last_interactive: Option<Instant>,
}

impl PullSchedule {
    fn new() -> Self {
        Self {
            enabled: false,
            debounce: DIAGNOSTIC_PULL_DEBOUNCE,
            retry_delay: DIAGNOSTIC_PULL_RETRY_DELAY,
            quiet_delay: DIAGNOSTIC_PULL_QUIET,
            timeout: DIAGNOSTIC_PULL_TIMEOUT,
            due: BTreeMap::new(),
            in_flight: BTreeMap::new(),
            last_interactive: None,
        }
    }

    fn enabled(&self) -> bool {
        self.enabled
    }

    fn set_enabled(&mut self, enabled: bool) {
        self.enabled = enabled;
        if !enabled {
            self.clear_all();
        }
    }

    fn schedule(&mut self, path: PathBuf, now: Instant) {
        if !self.enabled {
            return;
        }
        self.due.entry(path).or_insert(now + self.debounce);
    }

    fn schedule_all(&mut self, paths: impl Iterator<Item = PathBuf>, now: Instant) {
        if !self.enabled {
            return;
        }
        for path in paths {
            self.due.insert(path, now);
        }
    }

    fn note_interactive(&mut self, now: Instant) {
        self.last_interactive = Some(now);
    }

    fn clear_interactive_quiet(&mut self) {
        self.last_interactive = None;
    }

    fn may_pull(&self, now: Instant) -> bool {
        self.enabled
            && self
                .last_interactive
                .is_none_or(|at| now.saturating_duration_since(at) >= self.quiet_delay)
    }

    fn requeue(&mut self, path: PathBuf, now: Instant) {
        self.in_flight.remove(&path);
        self.due.entry(path).or_insert(now + self.debounce);
    }

    fn due_now(&mut self, now: Instant) -> Vec<PathBuf> {
        if !self.enabled {
            return Vec::new();
        }
        let due: Vec<PathBuf> = self
            .due
            .iter()
            .filter(|(_, at)| **at <= now)
            .map(|(path, _)| path.clone())
            .collect();
        for path in &due {
            self.due.remove(path);
        }
        due
    }

    fn mark_submitted(&mut self, path: &Path, now: Instant) {
        self.in_flight.insert(path.to_path_buf(), now);
    }

    fn finished(&mut self, path: &Path) {
        self.in_flight.remove(path);
    }

    fn retry(&mut self, path: PathBuf, now: Instant) {
        self.in_flight.remove(&path);
        self.due.insert(path, now + self.retry_delay);
    }

    /// In-flight pulls past the timeout are rescheduled rather than silently
    /// dropping coverage.
    fn watchdog(&mut self, now: Instant) {
        let expired: Vec<PathBuf> = self
            .in_flight
            .iter()
            .filter(|(_, at)| now.saturating_duration_since(**at) >= self.timeout)
            .map(|(path, _)| path.clone())
            .collect();
        for path in expired {
            self.retry(path, now);
        }
    }

    fn clear_path(&mut self, path: &Path) {
        self.due.remove(path);
        self.in_flight.remove(path);
    }

    fn clear_all(&mut self) {
        self.due.clear();
        self.in_flight.clear();
        self.last_interactive = None;
    }

    fn next_deadline(&self, now: Instant) -> Option<Instant> {
        if !self.enabled {
            return None;
        }
        let quiet_until = self
            .last_interactive
            .map(|at| at + self.quiet_delay)
            .filter(|until| *until > now);
        let mut next: Option<Instant> = None;
        if let Some(due_at) = self.due.values().min().copied() {
            // A due pull still has to wait for the interactive quiet window.
            next = Some(quiet_until.map_or(due_at, |until| due_at.max(until)));
        }
        for submitted in self.in_flight.values() {
            let expired = *submitted + self.timeout;
            next = Some(next.map_or(expired, |existing| existing.min(expired)));
        }
        next
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::roslyn::capabilities::{LSP_METHOD_DIAGNOSTIC, LSP_METHOD_HOVER};
    use crate::roslyn::protocol::read_message;
    use crate::roslyn::session::{LanguageSession, RequestSpec};
    use std::sync::{Mutex, mpsc};
    use std::time::Duration;

    use crate::roslyn::capabilities::MAX_RESTARTS_PER_MINUTE;

    #[test]
    fn restart_budget_allows_three_per_minute_and_manual_reset() {
        let now = Instant::now();
        let mut budget = RestartBudget::new();
        assert!(budget.can_restart(now));
        assert_eq!(budget.remaining(now), MAX_RESTARTS_PER_MINUTE);

        for attempt in 0..MAX_RESTARTS_PER_MINUTE {
            assert!(budget.can_restart(now), "attempt {attempt} is allowed");
            budget.note_restart(now);
        }
        assert!(!budget.can_restart(now));
        assert_eq!(budget.remaining(now), 0);

        // Retrying after the rolling window is allowed again.
        let later = now + MAX_RESTARTS_WINDOW + Duration::from_secs(1);
        assert!(budget.can_restart(later));
        assert_eq!(budget.remaining(later), MAX_RESTARTS_PER_MINUTE);

        // Manual retry resets an exhausted budget immediately.
        budget.reset();
        assert!(budget.can_restart(now));
    }

    #[test]
    fn options_build_workspace_open_notifications() {
        let root = Path::new("/w/project");
        let solution = RoslynOptions::new(root).with_solution("/w/project/Demo.sln");
        assert!(!solution.auto_load());
        match solution.workspace_open_notification().unwrap() {
            Message::Notification { method, params } => {
                assert_eq!(method, "solution/open");
                assert_eq!(
                    params["solution"],
                    file_uri(Path::new("/w/project/Demo.sln"))
                );
            }
            other => panic!("expected notification, got {other:?}"),
        }

        let projects =
            RoslynOptions::new(root).with_projects(["/w/project/A.csproj", "/w/project/B.csproj"]);
        match projects.workspace_open_notification().unwrap() {
            Message::Notification { method, params } => {
                assert_eq!(method, "project/open");
                assert_eq!(
                    params["projects"],
                    json!([
                        file_uri(Path::new("/w/project/A.csproj")),
                        file_uri(Path::new("/w/project/B.csproj"))
                    ])
                );
            }
            other => panic!("expected notification, got {other:?}"),
        }

        let auto = RoslynOptions::new(root);
        assert!(auto.auto_load());
        assert!(auto.workspace_open_notification().is_none());
    }

    #[test]
    fn pull_schedule_debounces_yields_and_retries() {
        let now = Instant::now();
        let mut schedule = PullSchedule::new();
        assert!(!schedule.may_pull(now));
        schedule.set_enabled(true);
        assert!(schedule.may_pull(now));

        let path = PathBuf::from("/w/a.cs");
        schedule.schedule(path.clone(), now);
        assert!(schedule.due_now(now).is_empty(), "debounced");
        assert_eq!(
            schedule.due_now(now + DIAGNOSTIC_PULL_DEBOUNCE),
            vec![path.clone()]
        );

        // Interactive work blocks pulls for the quiet window; the scheduler's
        // deadline must be the quiet boundary, never a zero-delay spin.
        schedule.schedule(path.clone(), now);
        schedule.note_interactive(now);
        assert!(!schedule.may_pull(now));
        assert_eq!(
            schedule.next_deadline(now),
            Some(now + DIAGNOSTIC_PULL_QUIET)
        );
        assert!(schedule.may_pull(now + DIAGNOSTIC_PULL_QUIET));

        // Requeue after cancellation waits for another debounce.
        schedule.requeue(path.clone(), now);
        assert!(schedule.due_now(now).is_empty());
        assert_eq!(
            schedule.due_now(now + DIAGNOSTIC_PULL_DEBOUNCE),
            vec![path.clone()]
        );

        // An in-flight pull past the timeout is rescheduled once.
        schedule.mark_submitted(&path, now);
        schedule.watchdog(now + DIAGNOSTIC_PULL_TIMEOUT);
        assert!(
            schedule
                .due_now(now + DIAGNOSTIC_PULL_TIMEOUT + DIAGNOSTIC_PULL_RETRY_DELAY)
                .contains(&path)
        );
    }

    fn test_session() -> LanguageSession {
        let mut session = LanguageSession::new();
        session
            .set_capabilities(json!({
                "capabilities": {
                    "positionEncoding": "utf-16",
                    "textDocumentSync": 2,
                    "diagnosticProvider": {}
                }
            }))
            .unwrap();
        session
    }

    #[test]
    fn server_requests_are_answered_and_update_negotiated_capabilities() {
        let options = RoslynOptions::new("/w");
        let (inbound, commands) = mpsc::sync_channel(8);
        let capabilities = Arc::new(RwLock::new(None));
        let mut session = LanguageSession::new();
        session
            .set_capabilities(json!({ "capabilities": { "positionEncoding": "utf-16" } }))
            .unwrap();
        let mut reconciler = DiagnosticsReconciler::new("csharp-test-process-caps", PROVIDER);
        let mut pulls = PullSchedule::new();
        let mut writer = Vec::new();
        {
            let mut worker = Worker {
                options: &options,
                commands: &commands,
                inbound: &inbound,
                capabilities: &capabilities,
                session: &mut session,
                reconciler: &mut reconciler,
            };
            worker
                .handle_server_message(
                    &mut writer,
                    Message::Request {
                        id: 7,
                        method: "workspace/configuration".into(),
                        params: json!({ "items": [{ "section": "a" }, { "section": "b" }] }),
                    },
                    &mut pulls,
                )
                .unwrap();
            worker
                .handle_server_message(
                    &mut writer,
                    Message::Request {
                        id: 8,
                        method: "client/registerCapability".into(),
                        params: json!({
                            "registrations": [
                                { "method": "textDocument/diagnostic", "registerOptions": {} },
                                { "method": "textDocument/didChange", "registerOptions": { "syncKind": 2 } }
                            ]
                        }),
                    },
                    &mut pulls,
                )
                .unwrap();
            assert!(pulls.enabled());
        }
        assert!(session.capabilities().unwrap().pull_diagnostics);
        assert!(session.capabilities().unwrap().incremental_sync);
        assert!(capabilities.read().unwrap().is_some());
        let mut reader = std::io::Cursor::new(writer);
        assert_eq!(
            read_message(&mut reader).unwrap(),
            Message::Response {
                id: 7,
                result: json!([null, null]),
            }
        );
        assert_eq!(
            read_message(&mut reader).unwrap(),
            Message::Response {
                id: 8,
                result: Value::Null,
            }
        );
    }

    #[test]
    fn pull_response_reaches_reconciler_and_dispatches_diagnostics_event() {
        use mink_runtime::events::{Event, subscribe, unsubscribe};
        let language = "csharp-test-process-pull";
        let events = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            sink.lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });

        let options = RoslynOptions::new("/w");
        let (inbound, commands) = mpsc::sync_channel(8);
        let capabilities = Arc::new(RwLock::new(None));
        let mut session = test_session();
        session.sync(Path::new("/w/a.cs"), "class A {}", 1);
        let (reply, response) = mpsc::channel();
        let out = session.submit(
            RequestSpec {
                path: PathBuf::from("/w/a.cs"),
                text: "class A {}".into(),
                version: 1,
                method: LSP_METHOD_DIAGNOSTIC.into(),
                params: json!({}),
                timeout: Duration::from_secs(5),
                cancel_key: Some("diagnostics:/w/a.cs".into()),
                supersede: true,
                reply,
            },
            Instant::now(),
        );
        let pull_id = out
            .iter()
            .find_map(|message| match message {
                Message::Request { id, .. } => Some(*id),
                _ => None,
            })
            .unwrap();
        let mut reconciler = DiagnosticsReconciler::new(language, PROVIDER);
        let mut pulls = PullSchedule::new();
        pulls.set_enabled(true);
        pulls.mark_submitted(Path::new("/w/a.cs"), Instant::now());
        let mut writer = Vec::new();
        {
            let mut worker = Worker {
                options: &options,
                commands: &commands,
                inbound: &inbound,
                capabilities: &capabilities,
                session: &mut session,
                reconciler: &mut reconciler,
            };
            worker
                .handle_server_message(
                    &mut writer,
                    Message::Response {
                        id: pull_id,
                        result: json!({
                            "kind": "full",
                            "resultId": "r1",
                            "items": [{
                                "range": {
                                    "start": { "line": 0, "character": 0 },
                                    "end": { "line": 0, "character": 5 }
                                },
                                "severity": 1,
                                "message": "boom"
                            }]
                        }),
                    },
                    &mut pulls,
                )
                .unwrap();
        }
        assert!(writer.is_empty(), "responses do not write frames");
        assert!(response.recv().unwrap().is_ok());
        assert!(!pulls.in_flight.contains_key(Path::new("/w/a.cs")));
        let events = events.lock().unwrap();
        let updated: Vec<&mink_runtime::events::LspDiagnosticsUpdated> = events
            .iter()
            .filter_map(|event| match event {
                Event::LspDiagnosticsUpdated(payload) if payload.language == language => {
                    Some(payload)
                }
                _ => None,
            })
            .collect();
        assert_eq!(updated.len(), 1);
        assert_eq!(updated[0].uri, file_uri(Path::new("/w/a.cs")));
        assert_eq!(updated[0].error_count, 1);
        assert_eq!(updated[0].warning_count, 0);
        unsubscribe(subscription);
    }

    #[test]
    fn hover_request_is_forwarded_and_answered() {
        // Guards the generic request path: no subprocess, in-memory writer.
        let options = RoslynOptions::new("/w");
        let (inbound, commands) = mpsc::sync_channel(8);
        let capabilities = Arc::new(RwLock::new(None));
        let mut session = test_session();
        let mut reconciler = DiagnosticsReconciler::new("csharp-test-process-hover", PROVIDER);
        let mut pulls = PullSchedule::new();
        let (reply, response) = mpsc::channel();
        let mut writer = Vec::new();
        {
            let mut worker = Worker {
                options: &options,
                commands: &commands,
                inbound: &inbound,
                capabilities: &capabilities,
                session: &mut session,
                reconciler: &mut reconciler,
            };
            let control = worker
                .handle_command(
                    &mut writer,
                    CommandMessage::Request(RequestSpec {
                        path: PathBuf::from("/w/a.cs"),
                        text: "class A {}".into(),
                        version: 1,
                        method: LSP_METHOD_HOVER.into(),
                        params: json!({ "position": { "line": 0, "character": 1 } }),
                        timeout: Duration::from_secs(5),
                        cancel_key: None,
                        supersede: true,
                        reply,
                    }),
                    &mut pulls,
                )
                .unwrap();
            assert!(matches!(control, CommandControl::Continue));
        }
        let mut reader = std::io::Cursor::new(writer);
        // First frame opens the document, second is the hover request.
        let open = read_message(&mut reader).unwrap();
        assert!(matches!(
            open,
            Message::Notification { method, .. } if method == LSP_METHOD_DID_OPEN
        ));
        let request = read_message(&mut reader).unwrap();
        let id = match request {
            Message::Request { id, method, .. } => {
                assert_eq!(method, LSP_METHOD_HOVER);
                id
            }
            other => panic!("expected request, got {other:?}"),
        };
        let mut sink = Vec::new();
        {
            let mut worker = Worker {
                options: &options,
                commands: &commands,
                inbound: &inbound,
                capabilities: &capabilities,
                session: &mut session,
                reconciler: &mut reconciler,
            };
            worker
                .handle_server_message(
                    &mut sink,
                    Message::Response {
                        id,
                        result: json!({ "contents": "class A" }),
                    },
                    &mut pulls,
                )
                .unwrap();
        }
        assert!(sink.is_empty(), "responses do not write frames");
        assert_eq!(response.recv().unwrap().unwrap()["contents"], "class A");
    }
}
