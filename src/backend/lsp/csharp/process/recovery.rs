//! Keep open buffers current while waiting for automatic or manual recovery.
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use super::{CommandMessage, Incoming, RestartBudget};
use crate::csharp::diagnostics::DiagnosticsReconciler;
use crate::csharp::requests::file_uri;
use crate::csharp::session::LanguageSession;

/// Outcome of waiting for a restart countdown or a manual retry command.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DownOutcome {
    /// Automatic countdown elapsed: retry with the scheduled attempt.
    Retry,
    /// A manual `Restart` command reset the budget: start over.
    ManualRetry,
    /// The session is shutting down (workspace closed).
    Shutdown,
}

enum DownCommand {
    Continue,
    Restart,
    Shutdown,
}

fn apply_down_command(
    command: CommandMessage,
    session: &mut LanguageSession,
    reconciler: &mut DiagnosticsReconciler,
    budget: &mut RestartBudget,
    unavailable: &str,
) -> DownCommand {
    match command {
        CommandMessage::Sync {
            path,
            text,
            version,
        } => {
            session.record_sync(&path, &text, version);
            if let Some(document) = session.documents().get(&path) {
                reconciler.open_document(&document.uri, Some(document.version));
            }
            DownCommand::Continue
        }
        CommandMessage::Close { path } => {
            reconciler.close_document(&file_uri(&path));
            session.record_close(&path);
            DownCommand::Continue
        }
        CommandMessage::Request(spec) | CommandMessage::Index(spec) => {
            let _ = spec.reply.send(Err(unavailable.to_string()));
            DownCommand::Continue
        }
        CommandMessage::Lookup { .. }
        | CommandMessage::Cancel { .. }
        | CommandMessage::CancelGroup { .. } => DownCommand::Continue,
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
            DownCommand::Continue
        }
        CommandMessage::Restart => {
            budget.reset();
            DownCommand::Restart
        }
        CommandMessage::Shutdown => {
            session.disconnect("C# language service stopped");
            DownCommand::Shutdown
        }
    }
}

/// Wait in the failed state until a manual retry or shutdown. Edits keep
/// updating the document records so a retry replays the latest buffers.
pub fn wait_for_manual_retry(
    commands: &Receiver<Incoming>,
    session: &mut LanguageSession,
    reconciler: &mut DiagnosticsReconciler,
    budget: &mut RestartBudget,
    reason: &str,
) -> DownOutcome {
    let unavailable = format!("C# language service is unavailable: {reason}");
    loop {
        match commands.recv() {
            Ok(Incoming::Server { .. }) => {}
            Ok(Incoming::Command(command)) => {
                match apply_down_command(command, session, reconciler, budget, &unavailable) {
                    DownCommand::Continue => {}
                    DownCommand::Restart => return DownOutcome::ManualRetry,
                    DownCommand::Shutdown => return DownOutcome::Shutdown,
                }
            }
            Err(_) => {
                session.disconnect("C# language service stopped");
                return DownOutcome::Shutdown;
            }
        }
    }
}

/// Wait out the visible restart countdown. Edits, closes and shutdown still
/// run during the countdown; shutdown cancels the pending restart at once and
/// a manual retry skips the remaining wait.
// exposed for integration tests
pub fn wait_for_restart_countdown(
    commands: &Receiver<Incoming>,
    session: &mut LanguageSession,
    reconciler: &mut DiagnosticsReconciler,
    budget: &mut RestartBudget,
    delay: Duration,
    reason: &str,
) -> DownOutcome {
    let unavailable = format!("C# language service is restarting: {reason}");
    let deadline = Instant::now() + delay;
    loop {
        let now = Instant::now();
        if now >= deadline {
            return DownOutcome::Retry;
        }
        match commands.recv_timeout(deadline.saturating_duration_since(now)) {
            Ok(Incoming::Server { .. }) => {}
            Ok(Incoming::Command(command)) => {
                match apply_down_command(command, session, reconciler, budget, &unavailable) {
                    DownCommand::Continue => {}
                    DownCommand::Restart => return DownOutcome::ManualRetry,
                    DownCommand::Shutdown => return DownOutcome::Shutdown,
                }
            }
            Err(RecvTimeoutError::Timeout) => return DownOutcome::Retry,
            Err(RecvTimeoutError::Disconnected) => {
                session.disconnect("C# language service stopped");
                return DownOutcome::Shutdown;
            }
        }
    }
}
