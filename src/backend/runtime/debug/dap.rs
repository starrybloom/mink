//! Debug Adapter Protocol (DAP) transport and typed client (#116, #122).
//!
//! Framing is `Content-Length: N\r\n\r\n<json>` (LF-only headers are also
//! accepted). A dedicated reader thread parses frames, correlates responses to
//! requests, and hands events/reverse requests to a dispatcher thread so
//! callbacks may safely issue blocking DAP requests without deadlocking.

use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::io::{ErrorKind, Read, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};

pub const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(10);
/// Maximum number of DAP output events allowed to wait in the event queue.
/// Control events are never dropped; excess output drops the oldest line and
/// reports one `"N lines omitted"` entry instead (#858).
pub const MAX_QUEUED_OUTPUT_EVENTS: usize = 1_000;
const SHUTDOWN_DISCONNECT_TIMEOUT: Duration = Duration::from_millis(600);
const SHUTDOWN_EXIT_TIMEOUT: Duration = Duration::from_millis(600);
const MAX_FRAME_BYTES: usize = 256 * 1024 * 1024;
const STDERR_TAIL_LIMIT: usize = 16 * 1024;

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DapError {
    Io(String),
    Closed,
    Timeout { command: String, timeout: Duration },
    RequestFailed { command: String, message: String },
    Protocol(String),
    InvalidResponse(String),
}

impl fmt::Display for DapError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(message) => write!(formatter, "Debug adapter I/O error: {message}"),
            Self::Closed => write!(formatter, "Debug adapter connection is closed."),
            Self::Timeout { command, timeout } => write!(
                formatter,
                "Debug adapter request '{command}' timed out after {} ms.",
                timeout.as_millis()
            ),
            Self::RequestFailed { command, message } => {
                write!(
                    formatter,
                    "Debug adapter request '{command}' failed: {message}"
                )
            }
            Self::Protocol(message) => write!(formatter, "Debug adapter protocol error: {message}"),
            Self::InvalidResponse(message) => {
                write!(formatter, "Debug adapter response error: {message}")
            }
        }
    }
}

impl std::error::Error for DapError {}

/// netcoredbg sends only `error: 0x<HRESULT>` when the runtime gives no text,
/// which says nothing to a reader (#1088).
fn explain_bare_code(message: String) -> String {
    match message.strip_prefix("error: 0x") {
        Some(code) if code.len() == 8 && code.bytes().all(|byte| byte.is_ascii_hexdigit()) => {
            format!("error: The debugger cannot evaluate this here (0x{code}).")
        }
        _ => message,
    }
}

// ---------------------------------------------------------------------------
// Protocol payload types
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapExceptionFilter {
    pub filter: String,
    pub label: String,
    pub default: bool,
    pub supports_condition: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapCapabilities {
    pub supports_configuration_done: bool,
    pub supports_function_breakpoints: bool,
    pub supports_conditional_breakpoints: bool,
    pub supports_hit_conditional_breakpoints: bool,
    pub supports_exception_info: bool,
    pub supports_exception_filter_options: bool,
    pub supports_exception_options: bool,
    pub supports_set_variable: bool,
    pub supports_evaluate_for_hovers: bool,
    pub supports_terminate_request: bool,
    pub supports_terminate_debuggee: bool,
    pub supports_mink_hot_reload: bool,
    pub exception_breakpoint_filters: Vec<DapExceptionFilter>,
}

impl DapCapabilities {
    pub fn from_json(value: &Value) -> Self {
        let bool_field = |name: &str| value.get(name).and_then(Value::as_bool).unwrap_or(false);
        let filters = value
            .get("exceptionBreakpointFilters")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .filter_map(|item| {
                        let filter = item.get("filter").and_then(Value::as_str)?.to_string();
                        Some(DapExceptionFilter {
                            filter,
                            label: item
                                .get("label")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string(),
                            default: item
                                .get("default")
                                .and_then(Value::as_bool)
                                .unwrap_or(false),
                            supports_condition: item
                                .get("supportsCondition")
                                .and_then(Value::as_bool)
                                .unwrap_or(false),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();
        Self {
            supports_configuration_done: bool_field("supportsConfigurationDoneRequest"),
            supports_function_breakpoints: bool_field("supportsFunctionBreakpoints"),
            supports_conditional_breakpoints: bool_field("supportsConditionalBreakpoints"),
            supports_hit_conditional_breakpoints: bool_field("supportsHitConditionalBreakpoints"),
            supports_exception_info: bool_field("supportsExceptionInfoRequest"),
            supports_exception_filter_options: bool_field("supportsExceptionFilterOptions"),
            supports_exception_options: bool_field("supportsExceptionOptions"),
            supports_set_variable: bool_field("supportsSetVariable"),
            supports_evaluate_for_hovers: bool_field("supportsEvaluateForHovers"),
            supports_terminate_request: bool_field("supportsTerminateRequest"),
            supports_terminate_debuggee: bool_field("supportsTerminateDebuggee")
                || bool_field("supportTerminateDebuggee"),
            supports_mink_hot_reload: bool_field("supportsMinkHotReload"),
            exception_breakpoint_filters: filters,
        }
    }

    pub fn has_exception_filter(&self, filter_id: &str) -> bool {
        self.exception_breakpoint_filters
            .iter()
            .any(|filter| filter.filter.eq_ignore_ascii_case(filter_id))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapStoppedEvent {
    pub reason: String,
    pub thread_id: Option<i64>,
    pub all_threads_stopped: Option<bool>,
    pub description: Option<String>,
    pub text: Option<String>,
    pub hit_breakpoint_ids: Vec<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapContinuedEvent {
    pub thread_id: Option<i64>,
    pub all_threads_continued: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapExitedEvent {
    pub exit_code: Option<i32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapThreadEvent {
    pub reason: String,
    pub thread_id: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapOutputEvent {
    pub category: Option<String>,
    pub output: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapBreakpoint {
    pub id: Option<i64>,
    pub verified: bool,
    pub line: Option<u32>,
    pub end_line: Option<u32>,
    pub column: Option<u32>,
    pub source_path: Option<String>,
    pub message: Option<String>,
    pub reason: Option<String>,
}

impl DapBreakpoint {
    pub fn from_json(value: &Value) -> Self {
        let source_path = value
            .get("source")
            .and_then(|source| source.get("path"))
            .and_then(Value::as_str)
            .map(str::to_string);
        Self {
            id: value.get("id").and_then(Value::as_i64),
            verified: value
                .get("verified")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            line: value
                .get("line")
                .and_then(Value::as_u64)
                .map(|line| line as u32),
            end_line: value
                .get("endLine")
                .and_then(Value::as_u64)
                .map(|line| line as u32),
            column: value
                .get("column")
                .and_then(Value::as_u64)
                .map(|column| column as u32),
            source_path,
            message: value
                .get("message")
                .and_then(Value::as_str)
                .map(str::to_string),
            reason: value
                .get("reason")
                .and_then(Value::as_str)
                .map(str::to_string),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapBreakpointEvent {
    pub reason: String,
    pub breakpoint: Option<DapBreakpoint>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapModule {
    pub id: String,
    pub name: String,
    pub path: Option<String>,
    pub symbol_status: Option<String>,
    pub symbol_file_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapModuleEvent {
    pub reason: String,
    pub module: Option<DapModule>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapProcessEvent {
    pub name: String,
    pub pid: Option<u32>,
    pub start_method: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum DapEvent {
    Initialized,
    Stopped(DapStoppedEvent),
    Continued(DapContinuedEvent),
    Exited(DapExitedEvent),
    Terminated,
    Thread(DapThreadEvent),
    Output(DapOutputEvent),
    Breakpoint(DapBreakpointEvent),
    Module(DapModuleEvent),
    Process(DapProcessEvent),
    Closed { message: Option<String> },
    Raw { event: String, body: Value },
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapSourceBreakpoint {
    pub line: u32,
    pub column: Option<u32>,
    pub condition: Option<String>,
    pub hit_condition: Option<String>,
    pub log_message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapFunctionBreakpoint {
    pub name: String,
    pub condition: Option<String>,
    pub hit_condition: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapExceptionFilterOption {
    pub filter_id: String,
    pub condition: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapExceptionBreakpoints {
    pub filters: Vec<String>,
    pub filter_options: Vec<DapExceptionFilterOption>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DapResponse {
    pub command: String,
    pub success: bool,
    pub message: Option<String>,
    pub body: Value,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapContinueResult {
    pub all_threads_continued: bool,
    pub thread_id: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapThread {
    pub id: i64,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapStackFrame {
    pub id: i64,
    pub name: String,
    pub source_path: Option<String>,
    pub source_name: Option<String>,
    pub line: Option<u32>,
    pub column: Option<u32>,
    pub module_id: Option<String>,
    pub presentation_hint: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapScope {
    pub name: String,
    pub variables_reference: u64,
    pub expensive: bool,
    pub named_variables: Option<i64>,
    pub indexed_variables: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapVariable {
    pub name: String,
    pub value: String,
    pub type_name: Option<String>,
    pub evaluate_name: Option<String>,
    pub variables_reference: u64,
    pub named_variables: Option<i64>,
    pub indexed_variables: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapSetVariableResult {
    pub value: String,
    pub type_name: Option<String>,
    pub variables_reference: Option<i64>,
    pub named_variables: Option<i64>,
    pub indexed_variables: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DapEvaluateResult {
    pub result: String,
    pub type_name: Option<String>,
    pub variables_reference: u64,
    pub named_variables: Option<i64>,
    pub indexed_variables: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DapExceptionInfo {
    pub exception_id: String,
    pub description: Option<String>,
    pub break_mode: Option<String>,
    pub details: Value,
}

// ---------------------------------------------------------------------------
// Framing
// ---------------------------------------------------------------------------

struct FrameReader<R> {
    reader: R,
    buffer: Vec<u8>,
}

impl<R: Read> FrameReader<R> {
    fn new(reader: R) -> Self {
        Self {
            reader,
            buffer: Vec::new(),
        }
    }

    fn read_more(&mut self) -> Result<bool, DapError> {
        let mut chunk = [0u8; 8192];
        loop {
            match self.reader.read(&mut chunk) {
                Ok(0) => return Ok(false),
                Ok(read) => {
                    self.buffer.extend_from_slice(&chunk[..read]);
                    return Ok(true);
                }
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) => return Err(DapError::Io(error.to_string())),
            }
        }
    }

    fn read_frame(&mut self) -> Result<Option<Vec<u8>>, DapError> {
        loop {
            if let Some((header_end, separator_len)) = find_header_separator(&self.buffer) {
                let header = String::from_utf8_lossy(&self.buffer[..header_end]);
                let length = parse_content_length(&header)?;
                let body_start = header_end + separator_len;
                let frame_end = body_start
                    .checked_add(length)
                    .ok_or_else(|| DapError::Protocol("Content-Length overflow".to_string()))?;
                if frame_end > MAX_FRAME_BYTES {
                    return Err(DapError::Protocol(format!(
                        "DAP frame size {length} exceeds limit"
                    )));
                }
                while self.buffer.len() < frame_end {
                    if !self.read_more()? {
                        return Err(DapError::Protocol(
                            "Unexpected EOF while reading DAP message body".to_string(),
                        ));
                    }
                }
                let body = self.buffer[body_start..frame_end].to_vec();
                self.buffer.drain(..frame_end);
                return Ok(Some(body));
            }
            if !self.read_more()? {
                if self.buffer.iter().all(|byte| byte.is_ascii_whitespace()) {
                    return Ok(None);
                }
                return Err(DapError::Protocol(
                    "Unexpected EOF while reading DAP headers".to_string(),
                ));
            }
        }
    }
}

fn find_header_separator(buffer: &[u8]) -> Option<(usize, usize)> {
    let crlf = buffer.windows(4).position(|window| window == b"\r\n\r\n");
    let lf = buffer.windows(2).position(|window| window == b"\n\n");
    match (crlf, lf) {
        (Some(a), Some(b)) => {
            if a <= b {
                Some((a, 4))
            } else {
                Some((b, 2))
            }
        }
        (Some(a), None) => Some((a, 4)),
        (None, Some(b)) => Some((b, 2)),
        (None, None) => None,
    }
}

fn parse_content_length(header: &str) -> Result<usize, DapError> {
    for line in header.split('\n') {
        let line = line.trim_end_matches('\r').trim();
        if let Some((key, value)) = line.split_once(':') {
            if key.trim().eq_ignore_ascii_case("content-length") {
                return value.trim().parse::<usize>().map_err(|_| {
                    DapError::Protocol(format!("Invalid Content-Length header: {line}"))
                });
            }
        }
    }
    Err(DapError::Protocol(
        "Missing Content-Length header in DAP message".to_string(),
    ))
}

// ---------------------------------------------------------------------------
// Core state shared with reader/dispatcher threads
// ---------------------------------------------------------------------------

struct PendingSlot {
    result: Mutex<Option<Result<DapResponse, DapError>>>,
    ready: Condvar,
}

impl PendingSlot {
    fn new() -> Self {
        Self {
            result: Mutex::new(None),
            ready: Condvar::new(),
        }
    }

    fn complete(&self, result: Result<DapResponse, DapError>) {
        let mut guard = self
            .result
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if guard.is_none() {
            *guard = Some(result);
        }
        self.ready.notify_all();
    }

    fn wait(&self, timeout: Duration) -> Option<Result<DapResponse, DapError>> {
        let deadline = Instant::now() + timeout;
        let mut guard = self
            .result
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        loop {
            if let Some(result) = guard.take() {
                return Some(result);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            let (next, wait_result) = self
                .ready
                .wait_timeout(guard, remaining)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard = next;
            if wait_result.timed_out() && guard.is_none() {
                return None;
            }
        }
    }
}

enum Incoming {
    Event {
        name: String,
        raw: Value,
        parsed: DapEvent,
    },
    ReverseRequest {
        seq: i64,
        command: String,
        arguments: Value,
    },
    Closed {
        message: Option<String>,
    },
    OmittedOutput {
        count: usize,
    },
}

#[derive(Default)]
struct IncomingQueueState {
    entries: VecDeque<Incoming>,
    queued_outputs: usize,
    closed: bool,
}

/// Non-blocking event queue with a bounded output backlog. The DAP reader
/// never blocks on a full channel, so responses and control events keep
/// flowing during an output flood.
struct IncomingQueue {
    state: Mutex<IncomingQueueState>,
    cv: Condvar,
}

impl IncomingQueue {
    fn new() -> Self {
        Self {
            state: Mutex::new(IncomingQueueState::default()),
            cv: Condvar::new(),
        }
    }

    fn is_output(incoming: &Incoming) -> bool {
        matches!(
            incoming,
            Incoming::Event {
                parsed: DapEvent::Output(_),
                ..
            }
        )
    }

    fn push(&self, incoming: Incoming) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if state.closed {
            return;
        }
        if Self::is_output(&incoming) {
            if state.queued_outputs < MAX_QUEUED_OUTPUT_EVENTS {
                state.queued_outputs += 1;
                state.entries.push_back(incoming);
            } else if let Some(index) = state.entries.iter().position(Self::is_output) {
                let _ = state.entries.remove(index);
                if let Some(count) = state.entries.iter_mut().find_map(|entry| match entry {
                    Incoming::OmittedOutput { count } => Some(count),
                    _ => None,
                }) {
                    *count = count.saturating_add(1);
                } else {
                    let insert_at = index.min(state.entries.len());
                    state
                        .entries
                        .insert(insert_at, Incoming::OmittedOutput { count: 1 });
                }
                state.entries.push_back(incoming);
            } else {
                state.queued_outputs = 1;
                state.entries.push_back(incoming);
            }
        } else {
            state.entries.push_back(incoming);
        }
        self.cv.notify_all();
    }

    fn close(&self) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        state.closed = true;
        self.cv.notify_all();
    }

    fn recv(&self) -> Option<Incoming> {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        loop {
            if let Some(incoming) = state.entries.pop_front() {
                if Self::is_output(&incoming) {
                    state.queued_outputs = state.queued_outputs.saturating_sub(1);
                }
                return Some(incoming);
            }
            if state.closed {
                return None;
            }
            state = self
                .cv
                .wait(state)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
        }
    }
}

type EventCallback = Arc<dyn Fn(DapEvent) + Send + Sync>;
type RawEventCallback = Arc<dyn Fn(&str, &Value) + Send + Sync>;
type ReverseRequestHandler = Arc<dyn Fn(Value) -> Result<Value, String> + Send + Sync>;

struct DapCore {
    writer: Mutex<Option<Box<dyn Write + Send>>>,
    pending: Mutex<HashMap<i64, Arc<PendingSlot>>>,
    next_seq: AtomicI64,
    next_callback_id: AtomicU64,
    callbacks: Mutex<Vec<(u64, EventCallback)>>,
    raw_callbacks: Mutex<Vec<(u64, RawEventCallback)>>,
    reverse_handlers: Mutex<HashMap<String, ReverseRequestHandler>>,
    closed: AtomicBool,
    timeout_ms: AtomicU64,
    queue: Arc<IncomingQueue>,
    stderr_tail: Arc<Mutex<VecDeque<u8>>>,
}

impl DapCore {
    fn new(
        writer: Box<dyn Write + Send>,
        stderr_tail: Arc<Mutex<VecDeque<u8>>>,
        queue: Arc<IncomingQueue>,
    ) -> Self {
        Self {
            writer: Mutex::new(Some(writer)),
            pending: Mutex::new(HashMap::new()),
            next_seq: AtomicI64::new(0),
            next_callback_id: AtomicU64::new(1),
            callbacks: Mutex::new(Vec::new()),
            raw_callbacks: Mutex::new(Vec::new()),
            reverse_handlers: Mutex::new(HashMap::new()),
            closed: AtomicBool::new(false),
            timeout_ms: AtomicU64::new(DEFAULT_REQUEST_TIMEOUT.as_millis() as u64),
            queue,
            stderr_tail,
        }
    }

    fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }

    fn request_timeout(&self) -> Duration {
        Duration::from_millis(self.timeout_ms.load(Ordering::Relaxed))
    }

    fn set_request_timeout(&self, timeout: Duration) {
        self.timeout_ms
            .store(timeout.as_millis() as u64, Ordering::Relaxed);
    }

    fn allocate_seq(&self) -> i64 {
        self.next_seq.fetch_add(1, Ordering::SeqCst) + 1
    }

    fn send_message(&self, value: &Value) -> Result<(), DapError> {
        let body = serde_json::to_vec(value).map_err(|error| {
            DapError::Protocol(format!("Could not encode DAP message: {error}"))
        })?;
        let mut guard = self
            .writer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(writer) = guard.as_mut() else {
            return Err(DapError::Closed);
        };
        let header = format!("Content-Length: {}\r\n\r\n", body.len());
        writer
            .write_all(header.as_bytes())
            .and_then(|_| writer.write_all(&body))
            .and_then(|_| writer.flush())
            .map_err(|error| DapError::Io(error.to_string()))
    }

    fn request_raw(
        &self,
        command: &str,
        arguments: Option<Value>,
        timeout: Duration,
    ) -> Result<DapResponse, DapError> {
        if self.is_closed() {
            return Err(DapError::Closed);
        }
        let seq = self.allocate_seq();
        let slot = Arc::new(PendingSlot::new());
        self.pending
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(seq, slot.clone());
        let mut message = Map::new();
        message.insert("seq".to_string(), json!(seq));
        message.insert("type".to_string(), json!("request"));
        message.insert("command".to_string(), json!(command));
        if let Some(arguments) = arguments {
            message.insert("arguments".to_string(), arguments);
        }
        if let Err(error) = self.send_message(&Value::Object(message)) {
            self.pending
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .remove(&seq);
            return Err(error);
        }
        match slot.wait(timeout) {
            Some(result) => result,
            None => {
                self.pending
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .remove(&seq);
                Err(DapError::Timeout {
                    command: command.to_string(),
                    timeout,
                })
            }
        }
    }

    fn fail_pending(&self) {
        let drained: Vec<Arc<PendingSlot>> = {
            let mut pending = self
                .pending
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            pending.drain().map(|(_, slot)| slot).collect()
        };
        for slot in drained {
            slot.complete(Err(DapError::Closed));
        }
    }

    fn mark_closed(&self, reason: Option<String>) {
        let was_closed = self.closed.swap(true, Ordering::SeqCst);
        self.writer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        self.fail_pending();
        if !was_closed {
            self.queue.push(Incoming::Closed { message: reason });
            self.queue.close();
        }
    }

    fn stderr_tail_string(&self) -> String {
        let guard = self
            .stderr_tail
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        String::from_utf8_lossy(&guard.iter().copied().collect::<Vec<_>>()).into_owned()
    }

    fn handle_message(&self, message: Value) {
        match message.get("type").and_then(Value::as_str).unwrap_or("") {
            "response" => {
                let request_seq = message
                    .get("request_seq")
                    .and_then(Value::as_i64)
                    .unwrap_or(0);
                let response = DapResponse {
                    command: message
                        .get("command")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    success: message
                        .get("success")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                    message: message
                        .get("message")
                        .and_then(Value::as_str)
                        .map(str::to_string),
                    body: message.get("body").cloned().unwrap_or(Value::Null),
                };
                let slot = self
                    .pending
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .remove(&request_seq);
                if let Some(slot) = slot {
                    slot.complete(Ok(response));
                }
            }
            "event" => {
                let name = message
                    .get("event")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let raw = message.get("body").cloned().unwrap_or(Value::Null);
                let parsed = parse_event(&name, &raw);
                self.send_incoming(Incoming::Event { name, raw, parsed });
            }
            "request" => {
                let seq = message.get("seq").and_then(Value::as_i64).unwrap_or(0);
                let command = message
                    .get("command")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let arguments = message.get("arguments").cloned().unwrap_or(Value::Null);
                self.send_incoming(Incoming::ReverseRequest {
                    seq,
                    command,
                    arguments,
                });
            }
            _ => {}
        }
    }

    fn send_incoming(&self, incoming: Incoming) {
        self.queue.push(incoming);
    }
}

fn parse_event(name: &str, body: &Value) -> DapEvent {
    match name {
        "initialized" => DapEvent::Initialized,
        "stopped" => DapEvent::Stopped(DapStoppedEvent {
            reason: string_field(body, "reason").unwrap_or_default(),
            thread_id: body.get("threadId").and_then(Value::as_i64),
            all_threads_stopped: body.get("allThreadsStopped").and_then(Value::as_bool),
            description: string_field(body, "description"),
            text: string_field(body, "text"),
            hit_breakpoint_ids: body
                .get("hitBreakpointIds")
                .and_then(Value::as_array)
                .map(|items| items.iter().filter_map(Value::as_i64).collect::<Vec<_>>())
                .unwrap_or_default(),
        }),
        "continued" => DapEvent::Continued(DapContinuedEvent {
            thread_id: body.get("threadId").and_then(Value::as_i64),
            all_threads_continued: body.get("allThreadsContinued").and_then(Value::as_bool),
        }),
        "exited" => DapEvent::Exited(DapExitedEvent {
            exit_code: body
                .get("exitCode")
                .and_then(Value::as_i64)
                .map(|code| code as i32),
        }),
        "terminated" => DapEvent::Terminated,
        "thread" => DapEvent::Thread(DapThreadEvent {
            reason: string_field(body, "reason").unwrap_or_default(),
            thread_id: body.get("threadId").and_then(Value::as_i64),
        }),
        "output" => DapEvent::Output(DapOutputEvent {
            category: string_field(body, "category"),
            output: string_field(body, "output").unwrap_or_default(),
        }),
        "breakpoint" => DapEvent::Breakpoint(DapBreakpointEvent {
            reason: string_field(body, "reason").unwrap_or_default(),
            breakpoint: body.get("breakpoint").map(DapBreakpoint::from_json),
        }),
        "module" => DapEvent::Module(DapModuleEvent {
            reason: string_field(body, "reason").unwrap_or_default(),
            module: body.get("module").map(|module| DapModule {
                id: module
                    .get("id")
                    .map(|id| match id {
                        Value::String(text) => text.clone(),
                        other => other.to_string(),
                    })
                    .unwrap_or_default(),
                name: string_field(module, "name").unwrap_or_default(),
                path: string_field(module, "path"),
                symbol_status: string_field(module, "symbolStatus"),
                symbol_file_path: string_field(module, "symbolFilePath"),
            }),
        }),
        "process" => DapEvent::Process(DapProcessEvent {
            name: string_field(body, "name").unwrap_or_default(),
            pid: body
                .get("systemProcessId")
                .and_then(Value::as_u64)
                .map(|pid| pid as u32),
            start_method: string_field(body, "startMethod"),
        }),
        other => DapEvent::Raw {
            event: other.to_string(),
            body: body.clone(),
        },
    }
}

fn string_field(value: &Value, name: &str) -> Option<String> {
    value.get(name).and_then(Value::as_str).map(str::to_string)
}

fn reader_loop<R: Read>(reader: R, core: Arc<DapCore>) {
    let mut frames = FrameReader::new(reader);
    loop {
        match frames.read_frame() {
            Ok(Some(body)) => match serde_json::from_slice::<Value>(&body) {
                Ok(message) => core.handle_message(message),
                Err(error) => {
                    core.mark_closed(Some(format!("Invalid DAP JSON payload: {error}")));
                    return;
                }
            },
            Ok(None) => {
                core.mark_closed(None);
                return;
            }
            Err(error) => {
                core.mark_closed(Some(error.to_string()));
                return;
            }
        }
    }
}

fn dispatch_incoming_event(core: &Arc<DapCore>, name: &str, raw: &Value, parsed: DapEvent) {
    let raw_callbacks: Vec<RawEventCallback> = core
        .raw_callbacks
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
        .map(|(_, callback)| callback.clone())
        .collect();
    for callback in raw_callbacks {
        callback(name, raw);
    }
    let callbacks: Vec<EventCallback> = core
        .callbacks
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
        .map(|(_, callback)| callback.clone())
        .collect();
    for callback in callbacks {
        callback(parsed.clone());
    }
}

fn dispatcher_loop(queue: Arc<IncomingQueue>, core: Arc<DapCore>) {
    while let Some(incoming) = queue.recv() {
        match incoming {
            Incoming::Event { name, raw, parsed } => {
                dispatch_incoming_event(&core, &name, &raw, parsed);
            }
            Incoming::OmittedOutput { count } => {
                let output = format!("{count} lines omitted");
                let raw = json!({"category": "stdout", "output": output});
                let parsed = DapEvent::Output(DapOutputEvent {
                    category: Some("stdout".to_string()),
                    output,
                });
                dispatch_incoming_event(&core, "output", &raw, parsed);
            }
            Incoming::ReverseRequest {
                seq: request_seq,
                command,
                arguments,
            } => {
                let handler = core
                    .reverse_handlers
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .get(&command)
                    .cloned();
                let (success, body, message) = match handler {
                    Some(handler) => match handler(arguments) {
                        Ok(body) => (true, Some(body), None),
                        Err(message) => (false, None, Some(message)),
                    },
                    None => (
                        false,
                        None,
                        Some(format!("Unsupported reverse request: {command}")),
                    ),
                };
                let seq = core.allocate_seq();
                let mut response = Map::new();
                response.insert("seq".to_string(), json!(seq));
                response.insert("type".to_string(), json!("response"));
                response.insert("request_seq".to_string(), json!(request_seq));
                response.insert("command".to_string(), json!(command));
                response.insert("success".to_string(), json!(success));
                if success {
                    if let Some(body) = body {
                        response.insert("body".to_string(), body);
                    }
                } else if let Some(message) = message {
                    response.insert("message".to_string(), json!(message));
                }
                let _ = core.send_message(&Value::Object(response));
            }
            Incoming::Closed { message } => {
                let parsed = DapEvent::Closed { message };
                let callbacks: Vec<EventCallback> = core
                    .callbacks
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .iter()
                    .map(|(_, callback)| callback.clone())
                    .collect();
                for callback in callbacks {
                    callback(parsed.clone());
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Process owner and public client
// ---------------------------------------------------------------------------

struct AdapterProcess {
    pid: i32,
    pgid: i32,
    exit_state: Arc<(Mutex<Option<Option<i32>>>, Condvar)>,
    waiter: Mutex<Option<JoinHandle<()>>>,
}

impl AdapterProcess {
    fn is_exited(&self) -> bool {
        self.exit_state
            .0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .is_some()
    }

    fn wait_exit(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        let mut guard = self
            .exit_state
            .0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        while guard.is_none() {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return false;
            }
            let (next, _) = self
                .exit_state
                .1
                .wait_timeout(guard, remaining)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard = next;
        }
        true
    }

    fn signal_pid(&self, signal: i32) {
        if self.pid > 0 {
            unsafe {
                libc::kill(self.pid, signal);
            }
        }
    }

    fn signal_group(&self, signal: i32) {
        if self.pgid > 0 {
            unsafe {
                libc::kill(-self.pgid, signal);
            }
        }
    }

    fn join_waiter(&self) {
        let handle = self
            .waiter
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        if let Some(handle) = handle
            && self.is_exited()
        {
            let _ = handle.join();
        }
    }
}

enum ShutdownState {
    Idle,
    InProgress,
    Done,
}

struct DapInner {
    core: Arc<DapCore>,
    process: Mutex<Option<Arc<AdapterProcess>>>,
    shutdown: Mutex<ShutdownState>,
    shutdown_cv: Condvar,
}

impl DapInner {
    fn shutdown(&self, terminate_debuggee: bool) {
        {
            let mut state = self
                .shutdown
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            match *state {
                ShutdownState::Done => return,
                ShutdownState::InProgress => {
                    while matches!(*state, ShutdownState::InProgress) {
                        state = self
                            .shutdown_cv
                            .wait(state)
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                    }
                    return;
                }
                ShutdownState::Idle => {
                    *state = ShutdownState::InProgress;
                }
            }
        }

        if !self.core.is_closed() {
            let _ = self.core.request_raw(
                "disconnect",
                Some(json!({
                    "terminateDebuggee": terminate_debuggee,
                    "restart": false,
                })),
                SHUTDOWN_DISCONNECT_TIMEOUT,
            );
        }
        self.core
            .mark_closed(Some("Debug adapter shut down.".to_string()));

        let process = self
            .process
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        if let Some(process) = process {
            if !process.wait_exit(SHUTDOWN_EXIT_TIMEOUT) {
                if terminate_debuggee {
                    process.signal_group(libc::SIGKILL);
                } else {
                    process.signal_pid(libc::SIGKILL);
                }
                process.wait_exit(SHUTDOWN_EXIT_TIMEOUT);
            }
            if terminate_debuggee {
                // Ensure any launched child left behind in the adapter's own
                // process group is reaped/killed; never touches external
                // attached targets which live in another process group.
                process.signal_group(libc::SIGKILL);
                process.wait_exit(Duration::from_millis(200));
            }
            process.join_waiter();
        }

        {
            let mut state = self
                .shutdown
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            *state = ShutdownState::Done;
            self.shutdown_cv.notify_all();
        }
    }

    fn force_shutdown(&self) {
        self.core.mark_closed(None);
        let process = self
            .process
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        if let Some(process) = process {
            if !process.is_exited() {
                process.signal_group(libc::SIGKILL);
                process.wait_exit(Duration::from_millis(400));
            }
            process.join_waiter();
        }
    }
}

pub struct DapClient {
    inner: Arc<DapInner>,
}

impl Drop for DapClient {
    fn drop(&mut self) {
        self.inner.force_shutdown();
    }
}

impl DapClient {
    pub fn from_streams<R, W>(reader: R, writer: W) -> Self
    where
        R: Read + Send + 'static,
        W: Write + Send + 'static,
    {
        Self::build(
            Box::new(reader),
            Box::new(writer),
            None,
            Arc::new(Mutex::new(VecDeque::new())),
        )
    }

    pub fn spawn(program: &Path, args: &[String], cwd: Option<&Path>) -> Result<Self, DapError> {
        let mut command = Command::new(program);
        command.args(args);
        if let Some(cwd) = cwd {
            command.current_dir(cwd);
        }
        Self::spawn_command(command)
    }

    pub fn spawn_command(mut command: Command) -> Result<Self, DapError> {
        command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            command.process_group(0);
            // Dispatch workers can mask SIGCHLD; netcoredbg needs it unblocked.
            unsafe {
                command.pre_exec(|| {
                    let mut signals = std::mem::zeroed();
                    libc::sigemptyset(&mut signals);
                    libc::sigaddset(&mut signals, libc::SIGCHLD);
                    if libc::sigprocmask(libc::SIG_UNBLOCK, &signals, std::ptr::null_mut()) != 0 {
                        return Err(std::io::Error::last_os_error());
                    }
                    Ok(())
                });
            }
        }
        let mut child: Child = command
            .spawn()
            .map_err(|error| DapError::Io(error.to_string()))?;
        let pid = child.id() as i32;
        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| DapError::Io("Could not capture adapter stdin".to_string()))?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| DapError::Io("Could not capture adapter stdout".to_string()))?;
        let stderr = child.stderr.take();
        let stderr_tail = Arc::new(Mutex::new(VecDeque::new()));
        if let Some(stderr) = stderr {
            let tail = stderr_tail.clone();
            let _ = thread::Builder::new()
                .name("mink-dap-stderr".to_string())
                .spawn(move || drain_stderr(stderr, tail));
        }

        let exit_state = Arc::new((Mutex::new(None), Condvar::new()));
        let exit_clone = exit_state.clone();
        let waiter = thread::Builder::new()
            .name("mink-dap-waiter".to_string())
            .spawn(move || {
                let status = child.wait().ok().and_then(|status| status.code());
                let (lock, ready) = &*exit_clone;
                let mut guard = lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                *guard = Some(status);
                ready.notify_all();
            })
            .map_err(|error| DapError::Io(error.to_string()))?;
        let process = Arc::new(AdapterProcess {
            pid,
            pgid: pid,
            exit_state,
            waiter: Mutex::new(Some(waiter)),
        });
        Ok(Self::build(
            Box::new(stdout),
            Box::new(stdin),
            Some(process),
            stderr_tail,
        ))
    }

    fn build(
        reader: Box<dyn Read + Send>,
        writer: Box<dyn Write + Send>,
        process: Option<Arc<AdapterProcess>>,
        stderr_tail: Arc<Mutex<VecDeque<u8>>>,
    ) -> Self {
        let queue = Arc::new(IncomingQueue::new());
        let core = Arc::new(DapCore::new(writer, stderr_tail, Arc::clone(&queue)));
        let dispatcher_core = core.clone();
        let dispatcher_queue = Arc::clone(&queue);
        let _ = thread::Builder::new()
            .name("mink-dap-events".to_string())
            .spawn(move || dispatcher_loop(dispatcher_queue, dispatcher_core));
        let reader_core = core.clone();
        let _ = thread::Builder::new()
            .name("mink-dap-reader".to_string())
            .spawn(move || reader_loop(reader, reader_core));
        Self {
            inner: Arc::new(DapInner {
                core,
                process: Mutex::new(process),
                shutdown: Mutex::new(ShutdownState::Idle),
                shutdown_cv: Condvar::new(),
            }),
        }
    }

    pub fn set_request_timeout(&self, timeout: Duration) {
        self.inner.core.set_request_timeout(timeout);
    }

    pub fn request_timeout(&self) -> Duration {
        self.inner.core.request_timeout()
    }

    pub fn on_event(&self, callback: impl Fn(DapEvent) + Send + Sync + 'static) -> u64 {
        let id = self
            .inner
            .core
            .next_callback_id
            .fetch_add(1, Ordering::Relaxed);
        self.inner
            .core
            .callbacks
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push((id, Arc::new(callback)));
        id
    }

    pub fn on_raw_event(&self, callback: impl Fn(&str, &Value) + Send + Sync + 'static) -> u64 {
        let id = self
            .inner
            .core
            .next_callback_id
            .fetch_add(1, Ordering::Relaxed);
        self.inner
            .core
            .raw_callbacks
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push((id, Arc::new(callback)));
        id
    }

    pub fn unsubscribe(&self, id: u64) -> bool {
        let mut removed = false;
        if let Ok(mut callbacks) = self.inner.core.callbacks.lock() {
            let before = callbacks.len();
            callbacks.retain(|(callback_id, _)| *callback_id != id);
            removed |= callbacks.len() != before;
        }
        if let Ok(mut callbacks) = self.inner.core.raw_callbacks.lock() {
            let before = callbacks.len();
            callbacks.retain(|(callback_id, _)| *callback_id != id);
            removed |= callbacks.len() != before;
        }
        removed
    }

    pub fn register_reverse_request_handler(
        &self,
        command: &str,
        handler: impl Fn(Value) -> Result<Value, String> + Send + Sync + 'static,
    ) {
        self.inner
            .core
            .reverse_handlers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(command.to_string(), Arc::new(handler));
    }

    pub fn is_closed(&self) -> bool {
        self.inner.core.is_closed()
    }

    pub fn adapter_pid(&self) -> Option<u32> {
        self.inner
            .process
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .as_ref()
            .map(|process| process.pid as u32)
    }

    pub fn stderr_tail(&self) -> String {
        self.inner.core.stderr_tail_string()
    }

    pub fn close(&self) {
        self.inner
            .core
            .mark_closed(Some("Connection closed.".to_string()));
    }

    pub fn shutdown(&self, terminate_debuggee: bool) {
        self.inner.shutdown(terminate_debuggee);
    }

    pub fn request_raw(
        &self,
        command: &str,
        arguments: Option<Value>,
    ) -> Result<DapResponse, DapError> {
        self.inner
            .core
            .request_raw(command, arguments, self.request_timeout())
    }

    pub fn request_with_timeout(
        &self,
        command: &str,
        arguments: Option<Value>,
        timeout: Duration,
    ) -> Result<Value, DapError> {
        let response = self.inner.core.request_raw(command, arguments, timeout)?;
        Self::check_response(command, response)
    }

    pub fn request(&self, command: &str, arguments: Option<Value>) -> Result<Value, DapError> {
        self.request_with_timeout(command, arguments, self.request_timeout())
    }

    fn check_response(command: &str, response: DapResponse) -> Result<Value, DapError> {
        if response.success {
            Ok(response.body)
        } else {
            Err(DapError::RequestFailed {
                command: command.to_string(),
                message: explain_bare_code(
                    response
                        .message
                        .or(response.body.as_str().map(str::to_string))
                        .unwrap_or_else(|| "request rejected by debug adapter".to_string()),
                ),
            })
        }
    }

    pub fn initialize(&self, adapter_id: &str) -> Result<DapCapabilities, DapError> {
        let body = self.request(
            "initialize",
            Some(json!({
                "clientID": "mink",
                "clientName": "Mink",
                "adapterID": adapter_id,
                "locale": "en-US",
                "linesStartAt1": true,
                "columnsStartAt1": true,
                "pathFormat": "path",
                "supportsVariableType": true,
                "supportsVariablePaging": true,
                "supportsRunInTerminalRequest": false,
                "supportsMemoryReferences": false,
                "supportsProgressReporting": false,
                "supportsInvalidatedEvent": false,
            })),
        )?;
        let capabilities = body.get("capabilities").cloned().unwrap_or(body);
        Ok(DapCapabilities::from_json(&capabilities))
    }

    pub fn launch(&self, arguments: Value) -> Result<(), DapError> {
        self.request("launch", Some(arguments)).map(|_| ())
    }

    pub fn attach(&self, arguments: Value) -> Result<(), DapError> {
        self.request("attach", Some(arguments)).map(|_| ())
    }

    pub fn configuration_done(&self) -> Result<(), DapError> {
        self.request("configurationDone", None).map(|_| ())
    }

    pub fn set_breakpoints(
        &self,
        source_path: &str,
        breakpoints: &[DapSourceBreakpoint],
    ) -> Result<Vec<DapBreakpoint>, DapError> {
        let items: Vec<Value> = breakpoints
            .iter()
            .map(|breakpoint| {
                let mut object = Map::new();
                object.insert("line".to_string(), json!(breakpoint.line));
                if let Some(column) = breakpoint.column {
                    object.insert("column".to_string(), json!(column));
                }
                if let Some(condition) = breakpoint
                    .condition
                    .as_deref()
                    .filter(|condition| !condition.trim().is_empty())
                {
                    object.insert("condition".to_string(), json!(condition));
                }
                if let Some(hit_condition) = breakpoint
                    .hit_condition
                    .as_deref()
                    .filter(|condition| !condition.trim().is_empty())
                {
                    object.insert("hitCondition".to_string(), json!(hit_condition));
                }
                if let Some(log_message) = breakpoint
                    .log_message
                    .as_deref()
                    .filter(|message| !message.trim().is_empty())
                {
                    object.insert("logMessage".to_string(), json!(log_message));
                }
                Value::Object(object)
            })
            .collect();
        let source = json!({ "path": source_path });
        let body = self.request(
            "setBreakpoints",
            Some(json!({
                "source": source,
                "breakpoints": items,
                "lines": breakpoints.iter().map(|breakpoint| breakpoint.line).collect::<Vec<_>>(),
            })),
        )?;
        Ok(parse_breakpoints(&body))
    }

    pub fn set_function_breakpoints(
        &self,
        breakpoints: &[DapFunctionBreakpoint],
    ) -> Result<Vec<DapBreakpoint>, DapError> {
        let items: Vec<Value> = breakpoints
            .iter()
            .map(|breakpoint| {
                let mut object = Map::new();
                object.insert("name".to_string(), json!(breakpoint.name));
                if let Some(condition) = breakpoint
                    .condition
                    .as_deref()
                    .filter(|condition| !condition.trim().is_empty())
                {
                    object.insert("condition".to_string(), json!(condition));
                }
                if let Some(hit_condition) = breakpoint
                    .hit_condition
                    .as_deref()
                    .filter(|condition| !condition.trim().is_empty())
                {
                    object.insert("hitCondition".to_string(), json!(hit_condition));
                }
                Value::Object(object)
            })
            .collect();
        let body = self.request(
            "setFunctionBreakpoints",
            Some(json!({ "breakpoints": items })),
        )?;
        Ok(parse_breakpoints(&body))
    }

    pub fn set_exception_breakpoints(
        &self,
        filters: &[String],
        filter_options: &[DapExceptionFilterOption],
    ) -> Result<(), DapError> {
        let mut arguments = Map::new();
        arguments.insert("filters".to_string(), json!(filters));
        if !filter_options.is_empty() {
            let options: Vec<Value> = filter_options
                .iter()
                .map(|option| {
                    let mut object = Map::new();
                    object.insert("filterId".to_string(), json!(option.filter_id));
                    if let Some(condition) = option.condition.as_deref() {
                        object.insert("condition".to_string(), json!(condition));
                    }
                    Value::Object(object)
                })
                .collect();
            arguments.insert("filterOptions".to_string(), Value::Array(options));
        }
        self.request("setExceptionBreakpoints", Some(Value::Object(arguments)))
            .map(|_| ())
    }

    pub fn set_exception_breakpoints_config(
        &self,
        config: &DapExceptionBreakpoints,
    ) -> Result<(), DapError> {
        self.set_exception_breakpoints(&config.filters, &config.filter_options)
    }

    pub fn continue_execution(&self, thread_id: i64) -> Result<DapContinueResult, DapError> {
        let body = self.request("continue", Some(json!({ "threadId": thread_id })))?;
        Ok(DapContinueResult {
            all_threads_continued: body
                .get("allThreadsContinued")
                .and_then(Value::as_bool)
                .unwrap_or(true),
            thread_id: body.get("threadId").and_then(Value::as_i64),
        })
    }

    pub fn pause(&self, thread_id: i64) -> Result<(), DapError> {
        self.request("pause", Some(json!({ "threadId": thread_id })))
            .map(|_| ())
    }

    pub fn next(&self, thread_id: i64) -> Result<(), DapError> {
        self.request("next", Some(json!({ "threadId": thread_id })))
            .map(|_| ())
    }

    pub fn step_in(&self, thread_id: i64) -> Result<(), DapError> {
        self.request("stepIn", Some(json!({ "threadId": thread_id })))
            .map(|_| ())
    }

    pub fn step_out(&self, thread_id: i64) -> Result<(), DapError> {
        self.request("stepOut", Some(json!({ "threadId": thread_id })))
            .map(|_| ())
    }

    pub fn threads(&self) -> Result<Vec<DapThread>, DapError> {
        let body = self.request("threads", None)?;
        Ok(body
            .get("threads")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .map(|thread| DapThread {
                        id: thread.get("id").and_then(Value::as_i64).unwrap_or(0),
                        name: string_field(thread, "name").unwrap_or_default(),
                    })
                    .collect()
            })
            .unwrap_or_default())
    }

    pub fn stack_trace(
        &self,
        thread_id: i64,
        start_frame: Option<i64>,
        levels: Option<i64>,
    ) -> Result<Vec<DapStackFrame>, DapError> {
        let mut arguments = Map::new();
        arguments.insert("threadId".to_string(), json!(thread_id));
        if let Some(start_frame) = start_frame {
            arguments.insert("startFrame".to_string(), json!(start_frame));
        }
        if let Some(levels) = levels {
            arguments.insert("levels".to_string(), json!(levels));
        }
        let body = self.request("stackTrace", Some(Value::Object(arguments)))?;
        Ok(body
            .get("stackFrames")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .map(|frame| DapStackFrame {
                        id: frame.get("id").and_then(Value::as_i64).unwrap_or(0),
                        name: string_field(frame, "name").unwrap_or_default(),
                        source_path: frame
                            .get("source")
                            .and_then(|source| source.get("path"))
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        source_name: frame
                            .get("source")
                            .and_then(|source| source.get("name"))
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        line: frame
                            .get("line")
                            .and_then(Value::as_u64)
                            .map(|line| line as u32),
                        column: frame
                            .get("column")
                            .and_then(Value::as_u64)
                            .map(|column| column as u32),
                        module_id: frame.get("moduleId").map(|id| match id {
                            Value::String(text) => text.clone(),
                            other => other.to_string(),
                        }),
                        presentation_hint: string_field(frame, "presentationHint"),
                    })
                    .collect()
            })
            .unwrap_or_default())
    }

    pub fn scopes(&self, frame_id: i64) -> Result<Vec<DapScope>, DapError> {
        let body = self.request("scopes", Some(json!({ "frameId": frame_id })))?;
        Ok(body
            .get("scopes")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .map(|scope| DapScope {
                        name: string_field(scope, "name").unwrap_or_default(),
                        variables_reference: scope
                            .get("variablesReference")
                            .and_then(Value::as_u64)
                            .unwrap_or(0),
                        expensive: scope
                            .get("expensive")
                            .and_then(Value::as_bool)
                            .unwrap_or(false),
                        named_variables: scope.get("namedVariables").and_then(Value::as_i64),
                        indexed_variables: scope.get("indexedVariables").and_then(Value::as_i64),
                    })
                    .collect()
            })
            .unwrap_or_default())
    }

    pub fn variables(
        &self,
        variables_reference: u64,
        start: Option<i64>,
        count: Option<i64>,
    ) -> Result<Vec<DapVariable>, DapError> {
        let mut arguments = Map::new();
        arguments.insert("variablesReference".to_string(), json!(variables_reference));
        if let Some(start) = start {
            arguments.insert("start".to_string(), json!(start));
        }
        if let Some(count) = count {
            arguments.insert("count".to_string(), json!(count));
        }
        let body = self.request("variables", Some(Value::Object(arguments)))?;
        Ok(body
            .get("variables")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .map(|variable| DapVariable {
                        name: string_field(variable, "name").unwrap_or_default(),
                        value: string_field(variable, "value").unwrap_or_default(),
                        type_name: string_field(variable, "type"),
                        evaluate_name: string_field(variable, "evaluateName"),
                        variables_reference: variable
                            .get("variablesReference")
                            .and_then(Value::as_u64)
                            .unwrap_or(0),
                        named_variables: variable.get("namedVariables").and_then(Value::as_i64),
                        indexed_variables: variable.get("indexedVariables").and_then(Value::as_i64),
                    })
                    .collect()
            })
            .unwrap_or_default())
    }

    pub fn set_variable(
        &self,
        variables_reference: u64,
        name: &str,
        value: &str,
    ) -> Result<DapSetVariableResult, DapError> {
        let body = self.request(
            "setVariable",
            Some(json!({
                "variablesReference": variables_reference,
                "name": name,
                "value": value,
            })),
        )?;
        Ok(DapSetVariableResult {
            value: string_field(&body, "value").unwrap_or_default(),
            type_name: string_field(&body, "type"),
            variables_reference: body.get("variablesReference").and_then(Value::as_i64),
            named_variables: body.get("namedVariables").and_then(Value::as_i64),
            indexed_variables: body.get("indexedVariables").and_then(Value::as_i64),
        })
    }

    pub fn evaluate(
        &self,
        expression: &str,
        frame_id: Option<i64>,
        context: Option<&str>,
    ) -> Result<DapEvaluateResult, DapError> {
        let mut arguments = Map::new();
        arguments.insert("expression".to_string(), json!(expression));
        if let Some(frame_id) = frame_id {
            arguments.insert("frameId".to_string(), json!(frame_id));
        }
        if let Some(context) = context {
            arguments.insert("context".to_string(), json!(context));
        }
        let body = self.request("evaluate", Some(Value::Object(arguments)))?;
        Ok(DapEvaluateResult {
            result: string_field(&body, "result").unwrap_or_default(),
            type_name: string_field(&body, "type"),
            variables_reference: body
                .get("variablesReference")
                .and_then(Value::as_u64)
                .unwrap_or(0),
            named_variables: body.get("namedVariables").and_then(Value::as_i64),
            indexed_variables: body.get("indexedVariables").and_then(Value::as_i64),
        })
    }

    pub fn exception_info(&self, thread_id: i64) -> Result<Option<DapExceptionInfo>, DapError> {
        let body = self.request("exceptionInfo", Some(json!({ "threadId": thread_id })))?;
        let Some(exception_id) = string_field(&body, "exceptionId").filter(|id| !id.is_empty())
        else {
            return Ok(None);
        };
        Ok(Some(DapExceptionInfo {
            exception_id,
            description: string_field(&body, "description"),
            break_mode: string_field(&body, "breakMode"),
            details: body.get("details").cloned().unwrap_or(Value::Null),
        }))
    }

    pub fn disconnect(&self, terminate_debuggee: bool, restart: bool) -> Result<(), DapError> {
        self.request(
            "disconnect",
            Some(json!({
                "terminateDebuggee": terminate_debuggee,
                "restart": restart,
            })),
        )
        .map(|_| ())
    }

    pub fn terminate(&self) -> Result<(), DapError> {
        self.request("terminate", Some(json!({}))).map(|_| ())
    }
}

fn parse_breakpoints(body: &Value) -> Vec<DapBreakpoint> {
    body.get("breakpoints")
        .and_then(Value::as_array)
        .map(|items| items.iter().map(DapBreakpoint::from_json).collect())
        .unwrap_or_default()
}

fn drain_stderr<R: Read>(mut stderr: R, tail: Arc<Mutex<VecDeque<u8>>>) {
    let mut buffer = [0u8; 4096];
    loop {
        match stderr.read(&mut buffer) {
            Ok(0) => return,
            Ok(read) => {
                let mut guard = tail.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                guard.extend(&buffer[..read]);
                while guard.len() > STDERR_TAIL_LIMIT {
                    guard.pop_front();
                }
            }
            Err(error) if error.kind() == ErrorKind::Interrupted => continue,
            Err(_) => return,
        }
    }
}
