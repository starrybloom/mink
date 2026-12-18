//! Roslyn worker state machine, lifecycle, and service loop.

use std::io::{BufReader, BufWriter, Write};
use std::path::Path;
use std::process::Child;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, SyncSender};
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

use mink_runtime::events::LspServerState;
use serde_json::{Value, json};

use super::budget::RestartBudget;
use super::child::ChildGuard;
use super::commands::{
    CommandControl, CommandMessage, Incoming, InitializeControl, InitializeFailure, LoopEnd,
};
use super::options::RoslynOptions;
use super::pull::PullSchedule;
use super::{LANGUAGE, PROVIDER};
use crate::csharp::capabilities::{
    DEFAULT_REQUEST_TIMEOUT, LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_CHANGE, LSP_METHOD_DID_OPEN,
    LSP_METHOD_INITIALIZED, LanguageCapabilities,
};
use crate::csharp::diagnostics::{DiagnosticsReconciler, dispatch_server_state};
use crate::csharp::protocol::{Message, read_message, write_message};
use crate::csharp::requests::{file_uri, initialize_params};
use crate::csharp::resolver::resolve_command_with;
use crate::csharp::session::{LanguageSession, RequestSpec};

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

pub(super) fn run_worker(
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

// exposed for integration tests
pub struct Worker<'a> {
    pub options: &'a RoslynOptions,
    pub commands: &'a Receiver<Incoming>,
    pub inbound: &'a SyncSender<Incoming>,
    pub capabilities: &'a Arc<RwLock<Option<LanguageCapabilities>>>,
    pub session: &'a mut LanguageSession,
    pub reconciler: &'a mut DiagnosticsReconciler,
}

impl Worker<'_> {
    fn run_attempt(&mut self) -> LoopEnd {
        let command = match resolve_command_with(
            &self.options.log_dir,
            self.options.auto_load(),
            self.options.roslyn_dir.as_deref(),
        ) {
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

    // exposed for integration tests
    pub fn handle_command<W: Write>(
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

    // exposed for integration tests
    pub fn handle_server_message<W: Write>(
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
