//! Pure-Rust .NET diagnostic IPC client, NetTrace parser, and live telemetry
//! collector (#250, Wave 1C).
//!
//! Everything here is self-contained: no `dotnet-counters`, `dotnet-trace` or
//! `dotnet-gcdump` binaries are required. The diagnostic socket protocol
//! (`DOTNET_IPC_V1`) and the NetTrace FastSerialization blocks are implemented
//! directly over `UnixStream` and byte buffers.

use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{Read, Write};
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::debug::model::DiagnosticTelemetrySample;

pub const DOTNET_IPC_MAGIC: [u8; 14] = *b"DOTNET_IPC_V1\0";
pub const IPC_HEADER_SIZE: usize = 20;

pub const EVENTPIPE_COMMAND_SET: u8 = 0x02;
pub const SERVER_COMMAND_SET: u8 = 0xFF;
pub const SERVER_COMMAND_OK: u8 = 0x00;
pub const SERVER_COMMAND_ERROR: u8 = 0xFF;

pub const EVENTPIPE_STOP_TRACING: u8 = 0x01;
pub const EVENTPIPE_COLLECT_TRACING: u8 = 0x02;
/// Official DOTNET_IPC_V1 `EventPipeCommandId::CollectTracing2`.
///
/// The runtime rejects CollectTracing2 (which carries `requestRundown` and
/// per-provider filter data) under the old `CollectTracing` id `0x02`; the
/// extended command is `0x03` in every supported .NET runtime.
pub const EVENTPIPE_COLLECT_TRACING2: u8 = 0x03;
pub const NETTRACE_FORMAT: u32 = 1;

pub const DEFAULT_MAX_TELEMETRY_SAMPLES: usize = 3_600;
pub const DEFAULT_TELEMETRY_INTERVAL: Duration = Duration::from_secs(1);

/// One provider enabled in a `CollectTracing2` request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EventPipeProviderConfig {
    pub name: String,
    pub keywords: u64,
    pub log_level: u32,
    pub filter_data: String,
}

impl EventPipeProviderConfig {
    pub fn new(
        name: impl Into<String>,
        keywords: u64,
        log_level: u32,
        filter_data: impl Into<String>,
    ) -> Self {
        Self {
            name: name.into(),
            keywords,
            log_level,
            filter_data: filter_data.into(),
        }
    }
}

/// Decoded diagnostic IPC reply message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IpcResponse {
    pub command_set: u8,
    pub command_id: u8,
    pub payload: Vec<u8>,
}

impl IpcResponse {
    pub fn is_ok(&self) -> bool {
        self.command_set == SERVER_COMMAND_SET && self.command_id == SERVER_COMMAND_OK
    }

    pub fn error_hresult(&self) -> Option<u32> {
        if self.command_set == SERVER_COMMAND_SET && self.command_id == SERVER_COMMAND_ERROR {
            self.payload
                .get(..4)
                .map(|bytes| u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]))
        } else {
            None
        }
    }
}

fn diagnostic_socket_file_name(pid: u32) -> (String, String) {
    (
        format!("dotnet-diagnostic-{pid}-"),
        "-socket".to_string(),
    )
}

/// Scans explicit directories for `dotnet-diagnostic-<pid>-*-socket`.
pub fn find_diagnostic_socket_in(pid: u32, dirs: &[PathBuf]) -> Option<PathBuf> {
    diagnostic_sockets_in(pid, dirs).into_iter().next()
}

fn diagnostic_sockets_in(pid: u32, dirs: &[PathBuf]) -> Vec<PathBuf> {
    let (prefix, suffix) = diagnostic_socket_file_name(pid);
    let mut sockets = Vec::new();
    let mut seen = Vec::new();
    for dir in dirs {
        if seen.contains(dir) {
            continue;
        }
        seen.push(dir.clone());
        let Ok(entries) = std::fs::read_dir(dir) else {
            continue;
        };
        let mut candidates: Vec<PathBuf> = entries
            .filter_map(Result::ok)
            .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_socket()))
            .map(|entry| entry.path())
            .filter(|path| {
                path.file_name()
                    .and_then(|name| name.to_str())
                    .is_some_and(|name| name.starts_with(&prefix) && name.ends_with(&suffix))
            })
            .collect();
        candidates.sort();
        sockets.extend(candidates);
    }
    sockets
}

/// Finds the .NET diagnostic Unix socket for `pid`, checking `$TMPDIR` and
/// `/tmp` (the runtime places sockets in `$TMPDIR` on macOS).
pub fn find_diagnostic_socket(pid: u32) -> Option<PathBuf> {
    diagnostic_sockets(pid).into_iter().next()
}

fn diagnostic_socket_dirs() -> Vec<PathBuf> {
    let mut dirs = vec![std::env::temp_dir()];
    let tmp = PathBuf::from("/tmp");
    if tmp != std::env::temp_dir() {
        dirs.push(tmp);
    }
    dirs
}

/// The first socket for `pid` that answers; a stale file left by an earlier process is skipped.
pub fn find_live_diagnostic_socket(pid: u32) -> Option<PathBuf> {
    diagnostic_sockets(pid)
        .into_iter()
        .find(|path| probe_diagnostic_socket(path).is_ok())
}

fn diagnostic_sockets(pid: u32) -> Vec<PathBuf> {
    diagnostic_sockets_in(pid, &diagnostic_socket_dirs())
}

/// Builds a 20-byte `DOTNET_IPC_V1` message header.
///
/// `payload_len` is the payload length without the header; the encoded `size`
/// field includes the header as required by the protocol.
pub fn build_ipc_header(
    command_set: u8,
    command_id: u8,
    payload_len: usize,
) -> Result<[u8; IPC_HEADER_SIZE], String> {
    let size = IPC_HEADER_SIZE
        .checked_add(payload_len)
        .ok_or_else(|| "diagnostic IPC payload too large".to_string())?;
    if size > u16::MAX as usize {
        return Err(format!(
            "diagnostic IPC message is too large ({size} bytes)"
        ));
    }
    let mut header = [0u8; IPC_HEADER_SIZE];
    header[..14].copy_from_slice(&DOTNET_IPC_MAGIC);
    header[14..16].copy_from_slice(&(size as u16).to_le_bytes());
    header[16] = command_set;
    header[17] = command_id;
    header[18..20].copy_from_slice(&0u16.to_le_bytes());
    Ok(header)
}

fn append_wide_string(payload: &mut Vec<u8>, value: &str) {
    let units: Vec<u16> = value.encode_utf16().collect();
    let length = (units.len() + 1) as u32;
    payload.extend_from_slice(&length.to_le_bytes());
    for unit in units {
        payload.extend_from_slice(&unit.to_le_bytes());
    }
    payload.extend_from_slice(&0u16.to_le_bytes());
}

/// Encodes the `CollectTracing2` payload (`circular_buffer_mb`, format,
/// `request_rundown`, provider configs with UTF-16LE length-prefixed strings).
pub fn build_collect_tracing2_payload(
    circular_buffer_mb: u32,
    format: u32,
    request_rundown: bool,
    providers: &[EventPipeProviderConfig],
) -> Vec<u8> {
    let mut payload = Vec::new();
    payload.extend_from_slice(&circular_buffer_mb.to_le_bytes());
    payload.extend_from_slice(&format.to_le_bytes());
    payload.push(u8::from(request_rundown));
    payload.extend_from_slice(&(providers.len() as u32).to_le_bytes());
    for provider in providers {
        payload.extend_from_slice(&provider.keywords.to_le_bytes());
        payload.extend_from_slice(&provider.log_level.to_le_bytes());
        append_wide_string(&mut payload, &provider.name);
        append_wide_string(&mut payload, &provider.filter_data);
    }
    payload
}

pub fn build_stop_tracing_payload(session_id: u64) -> Vec<u8> {
    session_id.to_le_bytes().to_vec()
}

/// Reads one diagnostic IPC response frame from a reader.
pub fn read_ipc_response<R: Read>(reader: &mut R) -> Result<IpcResponse, String> {
    let mut header = [0u8; IPC_HEADER_SIZE];
    reader
        .read_exact(&mut header)
        .map_err(|error| format!("failed to read diagnostic IPC header: {error}"))?;
    if header[..14] != DOTNET_IPC_MAGIC {
        return Err("invalid diagnostic IPC magic".to_string());
    }
    let size = u16::from_le_bytes([header[14], header[15]]) as usize;
    if size < IPC_HEADER_SIZE {
        return Err(format!("invalid diagnostic IPC response size {size}"));
    }
    let mut payload = vec![0u8; size - IPC_HEADER_SIZE];
    reader
        .read_exact(&mut payload)
        .map_err(|error| format!("failed to read diagnostic IPC payload: {error}"))?;
    Ok(IpcResponse {
        command_set: header[16],
        command_id: header[17],
        payload,
    })
}

/// Checks that a diagnostic socket accepts a connection, then closes it without
/// sending anything (#964, #977).
pub(crate) fn probe_diagnostic_socket(path: &Path) -> std::io::Result<()> {
    UnixStream::connect(path).map(|_| ())
}

/// Tries each matching socket for `pid` in sorted order, skipping endpoints that
/// refuse the connection, until a `CollectTracing2` handshake succeeds (#977).
pub fn connect_and_start_eventpipe_for_pid(
    pid: u32,
    providers: &[EventPipeProviderConfig],
    circular_buffer_mb: u32,
    request_rundown: bool,
    timeout: Duration,
) -> Result<(UnixStream, u64, PathBuf), String> {
    connect_and_start_eventpipe_for_pid_in(
        pid,
        &diagnostic_socket_dirs(),
        providers,
        circular_buffer_mb,
        request_rundown,
        timeout,
    )
}

/// Same as [`connect_and_start_eventpipe_for_pid`] with explicit socket
/// directories for tests. Returns the working socket path so `StopTracing` goes
/// to the same endpoint.
pub fn connect_and_start_eventpipe_for_pid_in(
    pid: u32,
    dirs: &[PathBuf],
    providers: &[EventPipeProviderConfig],
    circular_buffer_mb: u32,
    request_rundown: bool,
    timeout: Duration,
) -> Result<(UnixStream, u64, PathBuf), String> {
    let sockets = diagnostic_sockets_in(pid, dirs);
    if sockets.is_empty() {
        return Err(format!(
            "Diagnostic socket not found for process {pid}; the process may not be a .NET runtime or may have exited."
        ));
    }
    let mut last_failure = String::new();
    for socket_path in sockets {
        if let Err(error) = probe_diagnostic_socket(&socket_path) {
            last_failure = format!("{}: {error}", socket_path.display());
            continue;
        }
        match connect_and_start_eventpipe(
            &socket_path,
            providers,
            circular_buffer_mb,
            request_rundown,
            timeout,
        ) {
            Ok((stream, session_id)) => return Ok((stream, session_id, socket_path)),
            Err(error) => last_failure = error,
        }
    }
    Err(format!(
        "Failed to connect to a live diagnostic socket for process {pid}: {last_failure}"
    ))
}

/// Connects to the diagnostic socket and starts a NetTrace EventPipe session.
pub fn connect_and_start_eventpipe(
    socket_path: &Path,
    providers: &[EventPipeProviderConfig],
    circular_buffer_mb: u32,
    request_rundown: bool,
    timeout: Duration,
) -> Result<(UnixStream, u64), String> {
    let payload = build_collect_tracing2_payload(
        circular_buffer_mb,
        NETTRACE_FORMAT,
        request_rundown,
        providers,
    );
    let header = build_ipc_header(EVENTPIPE_COMMAND_SET, EVENTPIPE_COLLECT_TRACING2, payload.len())?;
    let mut stream = UnixStream::connect(socket_path)
        .map_err(|error| format!("failed to connect to diagnostic socket {}: {error}", socket_path.display()))?;
    stream
        .set_read_timeout(Some(timeout))
        .map_err(|error| error.to_string())?;
    stream
        .set_write_timeout(Some(timeout))
        .map_err(|error| error.to_string())?;
    stream
        .write_all(&header)
        .and_then(|_| stream.write_all(&payload))
        .and_then(|_| stream.flush())
        .map_err(|error| format!("failed to send CollectTracing2: {error}"))?;
    let response = read_ipc_response(&mut stream)?;
    if response.is_ok() {
        if response.payload.len() < 8 {
            return Err("CollectTracing2 response did not include a session id".to_string());
        }
        let session_id = u64::from_le_bytes(
            response.payload[..8]
                .try_into()
                .map_err(|_| "invalid session id payload".to_string())?,
        );
        return Ok((stream, session_id));
    }
    if let Some(hresult) = response.error_hresult() {
        return Err(format!(
            "runtime rejected EventPipe request (HRESULT 0x{hresult:08X})"
        ));
    }
    Err(format!(
        "unexpected diagnostic IPC reply 0x{:02X}/0x{:02X}",
        response.command_set, response.command_id
    ))
}

/// Sends `StopTracing` on a fresh diagnostic connection (the protocol never
/// sends OS signals to the target process).
pub fn send_stop_tracing(socket_path: &Path, session_id: u64) -> Result<(), String> {
    let payload = build_stop_tracing_payload(session_id);
    let header = build_ipc_header(EVENTPIPE_COMMAND_SET, EVENTPIPE_STOP_TRACING, payload.len())?;
    let mut stream = UnixStream::connect(socket_path)
        .map_err(|error| format!("failed to connect to send StopTracing: {error}"))?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(1)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(1)));
    stream
        .write_all(&header)
        .and_then(|_| stream.write_all(&payload))
        .and_then(|_| stream.flush())
        .map_err(|error| format!("failed to send StopTracing: {error}"))?;
    let _ = read_ipc_response(&mut stream);
    Ok(())
}

// ---------------------------------------------------------------------------
// NetTrace FastSerialization parser
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NettraceHeader {
    pub version: u32,
    pub start_time_unix_ms: Option<u64>,
    pub sync_time_qpc: i64,
    pub qpc_frequency: i64,
    pub pointer_size: u32,
    pub process_id: u32,
    pub number_of_processors: u32,
    pub expected_cpu_sampling_rate: u32,
}

impl Default for NettraceHeader {
    fn default() -> Self {
        Self {
            version: 4,
            start_time_unix_ms: None,
            sync_time_qpc: 0,
            qpc_frequency: 0,
            pointer_size: 8,
            process_id: 0,
            number_of_processors: 1,
            expected_cpu_sampling_rate: 1_000_000,
        }
    }
}

impl NettraceHeader {
    pub fn relative_ms(&self, timestamp_ticks: u64) -> u64 {
        if self.qpc_frequency <= 0 {
            return 0;
        }
        let start = self.sync_time_qpc.max(0) as u64;
        let delta = timestamp_ticks.saturating_sub(start) as u128;
        (delta * 1000 / self.qpc_frequency as u128) as u64
    }

    pub fn sample_duration_ms(&self) -> f64 {
        if self.expected_cpu_sampling_rate == 0 || self.qpc_frequency <= 0 {
            return 1.0;
        }
        let ms = self.expected_cpu_sampling_rate as f64 * 1000.0
            / self.qpc_frequency as f64;
        if (0.01..=100.0).contains(&ms) {
            ms
        } else {
            1.0
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NettraceField {
    pub name: String,
    pub type_code: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NettraceMetadata {
    pub id: u32,
    pub provider: String,
    pub event_id: i32,
    pub name: String,
    pub keywords: u64,
    pub version: i32,
    pub level: i32,
    pub fields: Vec<NettraceField>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NettraceEvent {
    pub metadata_id: u32,
    pub timestamp_ticks: u64,
    pub stack_id: u32,
    pub thread_id: u64,
    pub sequence_number: u32,
    pub payload: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ParsedNettrace {
    pub header: NettraceHeader,
    pub metadata: HashMap<u32, NettraceMetadata>,
    pub stacks: HashMap<u32, Vec<u64>>,
    pub events: Vec<NettraceEvent>,
}

struct Cursor<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Cursor<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    fn remaining(&self) -> usize {
        self.data.len().saturating_sub(self.pos)
    }

    fn read_u8(&mut self) -> Option<u8> {
        let value = *self.data.get(self.pos)?;
        self.pos += 1;
        Some(value)
    }

    fn read_u16(&mut self) -> Option<u16> {
        let bytes = self.read_bytes(2)?;
        Some(u16::from_le_bytes([bytes[0], bytes[1]]))
    }

    fn read_i16(&mut self) -> Option<i16> {
        Some(self.read_u16()? as i16)
    }

    fn read_u32(&mut self) -> Option<u32> {
        let bytes = self.read_bytes(4)?;
        Some(u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]))
    }

    fn read_i32(&mut self) -> Option<i32> {
        Some(self.read_u32()? as i32)
    }

    fn read_u64(&mut self) -> Option<u64> {
        let bytes = self.read_bytes(8)?;
        let mut array = [0u8; 8];
        array.copy_from_slice(bytes);
        Some(u64::from_le_bytes(array))
    }

    fn read_i64(&mut self) -> Option<i64> {
        Some(self.read_u64()? as i64)
    }

    fn read_f32(&mut self) -> Option<f32> {
        Some(f32::from_bits(self.read_u32()?))
    }

    fn read_f64(&mut self) -> Option<f64> {
        Some(f64::from_bits(self.read_u64()?))
    }

    fn read_bytes(&mut self, count: usize) -> Option<&'a [u8]> {
        let end = self.pos.checked_add(count)?;
        if end > self.data.len() {
            return None;
        }
        let bytes = &self.data[self.pos..end];
        self.pos = end;
        Some(bytes)
    }

    fn skip(&mut self, count: usize) -> Option<()> {
        self.read_bytes(count).map(|_| ())
    }

    fn read_utf16z(&mut self) -> Option<String> {
        let start = self.pos;
        let mut end = start;
        while end + 1 < self.data.len() {
            if self.data[end] == 0 && self.data[end + 1] == 0 {
                let units: Vec<u16> = self.data[start..end]
                    .chunks_exact(2)
                    .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
                    .collect();
                self.pos = end + 2;
                return Some(String::from_utf16_lossy(&units));
            }
            end += 2;
        }
        None
    }

    fn read_var_u32(&mut self) -> Option<u32> {
        let mut value = 0u32;
        let mut shift = 0u32;
        for _ in 0..5 {
            let byte = self.read_u8()?;
            value |= ((byte & 0x7f) as u32).checked_shl(shift)?;
            shift += 7;
            if byte & 0x80 == 0 {
                return Some(value);
            }
        }
        None
    }

    fn read_var_u64(&mut self) -> Option<u64> {
        let mut value = 0u64;
        let mut shift = 0u32;
        for _ in 0..10 {
            let byte = self.read_u8()?;
            value |= ((byte & 0x7f) as u64).checked_shl(shift)?;
            shift += 7;
            if byte & 0x80 == 0 {
                return Some(value);
            }
        }
        None
    }
}

#[derive(Default, Clone)]
struct EventHeaderState {
    metadata_id: u32,
    sequence_number: u32,
    capture_thread: u64,
    capture_processor: u32,
    thread_id: u64,
    stack_id: u32,
    timestamp: u64,
    payload_size: u32,
    is_sorted: bool,
}

struct DecodedEventHeader {
    metadata_id: u32,
    sequence_number: u32,
    thread_id: u64,
    stack_id: u32,
    timestamp: u64,
    payload: Vec<u8>,
}

fn read_event_blob(
    cursor: &mut Cursor<'_>,
    compressed: bool,
    state: &mut EventHeaderState,
) -> Result<DecodedEventHeader, String> {
    if !compressed {
        let _event_size = cursor.read_i32().ok_or("truncated event header")?;
        let meta_raw = cursor.read_u32().ok_or("truncated event header")?;
        state.metadata_id = meta_raw & 0x7fff_ffff;
        state.is_sorted = (meta_raw & 0x8000_0000) == 0;
        state.sequence_number = cursor.read_i32().ok_or("truncated event header")? as u32;
        state.thread_id = cursor.read_i64().ok_or("truncated event header")? as u64;
        state.capture_thread = cursor.read_i64().ok_or("truncated event header")? as u64;
        state.capture_processor = cursor.read_i32().ok_or("truncated event header")? as u32;
        state.stack_id = cursor.read_i32().ok_or("truncated event header")? as u32;
        state.timestamp = cursor.read_i64().ok_or("truncated event header")? as u64;
        cursor.skip(16).ok_or("truncated activity id")?;
        cursor.skip(16).ok_or("truncated related activity id")?;
        state.payload_size = cursor.read_i32().ok_or("truncated payload size")? as u32;
    } else {
        let flags = cursor.read_u8().ok_or("truncated compressed event header")?;
        if flags & 0x01 != 0 {
            state.metadata_id = cursor
                .read_var_u32()
                .ok_or("truncated compressed metadata id")?;
        }
        if flags & 0x02 != 0 {
            let seq_delta = cursor
                .read_var_u32()
                .ok_or("truncated compressed sequence")?;
            state.sequence_number = state
                .sequence_number
                .wrapping_add(seq_delta)
                .wrapping_add(1);
            state.capture_thread = cursor
                .read_var_u64()
                .ok_or("truncated compressed capture thread")?;
            state.capture_processor = cursor
                .read_var_u32()
                .ok_or("truncated compressed processor")?;
        } else if state.metadata_id != 0 {
            state.sequence_number = state.sequence_number.wrapping_add(1);
        }
        if flags & 0x04 != 0 {
            state.thread_id = cursor
                .read_var_u64()
                .ok_or("truncated compressed thread id")?;
        }
        if flags & 0x08 != 0 {
            state.stack_id = cursor
                .read_var_u32()
                .ok_or("truncated compressed stack id")?;
        }
        let delta = cursor
            .read_var_u64()
            .ok_or("truncated compressed timestamp")?;
        state.timestamp = state.timestamp.wrapping_add(delta);
        if flags & 0x10 != 0 {
            cursor.skip(16).ok_or("truncated compressed activity id")?;
        }
        if flags & 0x20 != 0 {
            cursor
                .skip(16)
                .ok_or("truncated compressed related activity id")?;
        }
        state.is_sorted = flags & 0x40 != 0;
        if flags & 0x80 != 0 {
            state.payload_size = cursor
                .read_var_u32()
                .ok_or("truncated compressed payload size")?;
        }
    }
    let payload = cursor
        .read_bytes(state.payload_size as usize)
        .ok_or("truncated event payload")?;
    Ok(DecodedEventHeader {
        metadata_id: state.metadata_id,
        sequence_number: state.sequence_number,
        thread_id: state.thread_id,
        stack_id: state.stack_id,
        timestamp: state.timestamp,
        payload: payload.to_vec(),
    })
}

fn parse_v1_fields(cursor: &mut Cursor<'_>) -> Result<Vec<NettraceField>, String> {
    let count = cursor.read_i32().ok_or("truncated metadata field count")?;
    if count < 0 || count > 10_000 {
        return Err(format!("invalid metadata field count {count}"));
    }
    let mut fields = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let type_code = cursor.read_i32().ok_or("truncated metadata field type")?;
        if type_code == 1 {
            // Embedded object: recursively consume its field descriptions.
            let _ = parse_v1_fields(cursor)?;
        }
        let name = cursor
            .read_utf16z()
            .ok_or("truncated metadata field name")?;
        fields.push(NettraceField { name, type_code });
    }
    Ok(fields)
}

fn skip_v1_fields(cursor: &mut Cursor<'_>) -> Result<(), String> {
    let count = cursor.read_i32().ok_or("truncated field count")?;
    if count < 0 || count > 10_000 {
        return Err(format!("invalid field count {count}"));
    }
    for _ in 0..count {
        let type_code = cursor.read_i32().ok_or("truncated field type")?;
        if type_code == 1 {
            skip_v1_fields(cursor)?;
        }
        cursor
            .read_utf16z()
            .ok_or("truncated field name")?;
    }
    Ok(())
}

fn skip_v2_type(cursor: &mut Cursor<'_>) -> Result<(), String> {
    let type_code = cursor.read_i32().ok_or("truncated v2 field type")?;
    match type_code {
        1 => skip_v1_fields(cursor)?,
        19 => {
            let element_type = cursor.read_i32().ok_or("truncated array element type")?;
            if element_type == 1 {
                skip_v1_fields(cursor)?;
            }
        }
        _ => {}
    }
    Ok(())
}

fn skip_v2_fields(cursor: &mut Cursor<'_>) -> Result<(), String> {
    let count = cursor.read_i32().ok_or("truncated v2 field count")?;
    if count < 0 || count > 10_000 {
        return Err(format!("invalid v2 field count {count}"));
    }
    for _ in 0..count {
        let field_size = cursor.read_i32().ok_or("truncated v2 field size")?;
        if field_size < 4 || field_size as usize > cursor.remaining() + 4 {
            return Err(format!("invalid v2 field size {field_size}"));
        }
        let field_end = cursor.pos + field_size as usize - 4;
        let _field_name = cursor
            .read_utf16z()
            .ok_or("truncated v2 field name")?;
        skip_v2_type(cursor)?;
        if field_end > cursor.data.len() {
            return Err("truncated v2 field payload".to_string());
        }
        cursor.pos = field_end;
    }
    Ok(())
}

fn parse_metadata_payload(payload: &[u8]) -> Result<NettraceMetadata, String> {
    let mut cursor = Cursor::new(payload);
    let id = cursor.read_i32().ok_or("truncated metadata id")? as u32;
    let provider = cursor
        .read_utf16z()
        .ok_or("truncated metadata provider")?;
    let event_id = cursor.read_i32().ok_or("truncated metadata event id")?;
    let name = cursor.read_utf16z().ok_or("truncated metadata name")?;
    let keywords = cursor.read_i64().ok_or("truncated metadata keywords")? as u64;
    let version = cursor.read_i32().ok_or("truncated metadata version")?;
    let level = cursor.read_i32().ok_or("truncated metadata level")?;
    let fields = parse_v1_fields(&mut cursor)?;
    while cursor.remaining() > 0 {
        let tag_length = cursor.read_i32().ok_or("truncated metadata tag length")?;
        if tag_length <= 0 || tag_length as usize > cursor.remaining() {
            break;
        }
        let tag_kind = cursor.read_u8().ok_or("truncated metadata tag kind")?;
        let tag_data_length = tag_length as usize - 1;
        let tag_data = cursor
            .read_bytes(tag_data_length)
            .ok_or("truncated metadata tag data")?;
        match tag_kind {
            1 => {
                // Opcode tag; no field data needed.
            }
            2 => {
                let mut tag_cursor = Cursor::new(tag_data);
                skip_v2_fields(&mut tag_cursor)?;
            }
            _ => {}
        }
    }
    Ok(NettraceMetadata {
        id,
        provider,
        event_id,
        name,
        keywords,
        version,
        level,
        fields,
    })
}

struct MetadataBlockParse {
    metadata: Vec<NettraceMetadata>,
}

fn parse_metadata_block(payload: &[u8]) -> Result<MetadataBlockParse, String> {
    let mut cursor = Cursor::new(payload);
    let header_size = cursor.read_u16().ok_or("truncated metadata block header")? as usize;
    if header_size < 4 || header_size > payload.len() {
        return Err(format!("invalid metadata block header size {header_size}"));
    }
    let flags = cursor.read_u16().ok_or("truncated metadata block flags")?;
    cursor.pos = header_size;
    let compressed = flags & 1 != 0;
    let mut state = EventHeaderState::default();
    let mut metadata = Vec::new();
    while cursor.remaining() > 0 {
        let blob = read_event_blob(&mut cursor, compressed, &mut state)?;
        metadata.push(parse_metadata_payload(&blob.payload)?);
    }
    Ok(MetadataBlockParse { metadata })
}

fn parse_event_block(payload: &[u8]) -> Result<Vec<NettraceEvent>, String> {
    let mut cursor = Cursor::new(payload);
    let header_size = cursor.read_u16().ok_or("truncated event block header")? as usize;
    if header_size < 4 || header_size > payload.len() {
        return Err(format!("invalid event block header size {header_size}"));
    }
    let flags = cursor.read_u16().ok_or("truncated event block flags")?;
    cursor.pos = header_size;
    let compressed = flags & 1 != 0;
    let mut state = EventHeaderState::default();
    let mut events = Vec::new();
    while cursor.remaining() > 0 {
        let blob = read_event_blob(&mut cursor, compressed, &mut state)?;
        if blob.metadata_id != 0 {
            events.push(NettraceEvent {
                metadata_id: blob.metadata_id,
                timestamp_ticks: blob.timestamp,
                stack_id: blob.stack_id,
                thread_id: blob.thread_id,
                sequence_number: blob.sequence_number,
                payload: blob.payload,
            });
        }
    }
    Ok(events)
}

fn parse_stack_block(
    payload: &[u8],
    pointer_size: u32,
) -> Result<Vec<(u32, Vec<u64>)>, String> {
    let mut cursor = Cursor::new(payload);
    let first_id = cursor.read_i32().ok_or("truncated stack block")?;
    let count = cursor.read_i32().ok_or("truncated stack block")?;
    if first_id < 0 || count < 0 || count > 1_000_000 {
        return Err("invalid stack block header".to_string());
    }
    let mut stacks = Vec::with_capacity(count as usize);
    let pointer_size = if pointer_size == 4 { 4usize } else { 8usize };
    for index in 0..count {
        let stack_size = cursor.read_i32().ok_or("truncated stack size")?;
        if stack_size < 0 || stack_size as usize % pointer_size != 0 {
            return Err(format!("invalid stack size {stack_size}"));
        }
        let bytes = cursor
            .read_bytes(stack_size as usize)
            .ok_or("truncated stack bytes")?;
        let mut ips = Vec::with_capacity(bytes.len() / pointer_size);
        for chunk in bytes.chunks_exact(pointer_size) {
            if pointer_size == 8 {
                let mut array = [0u8; 8];
                array.copy_from_slice(chunk);
                ips.push(u64::from_le_bytes(array));
            } else {
                ips.push(u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]) as u64);
            }
        }
        stacks.push((first_id as u32 + index as u32, ips));
    }
    Ok(stacks)
}

fn system_time_to_unix_ms(fields: [i16; 8]) -> Option<u64> {
    let year = i64::from(fields[0]);
    let month = i64::from(fields[1]);
    let day = i64::from(fields[3]);
    let hour = i64::from(fields[4]);
    let minute = i64::from(fields[5]);
    let second = i64::from(fields[6]);
    let millisecond = i64::from(fields[7]);
    if !(1970..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || !(0..=23).contains(&hour)
        || !(0..=59).contains(&minute)
        || !(0..=59).contains(&second)
        || !(0..=999).contains(&millisecond)
    {
        return None;
    }
    let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    let days_in_month = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if leap => 29,
        2 => 28,
        _ => return None,
    };
    if !(1..=days_in_month).contains(&day) {
        return None;
    }
    // Civil date to Unix days (Howard Hinnant's algorithm).
    let adjusted_year = if month <= 2 { year - 1 } else { year };
    let era = adjusted_year.div_euclid(400);
    let year_of_era = adjusted_year - era * 400;
    let month_prime = (month + 9) % 12;
    let day_of_year = (153 * month_prime + 2) / 5 + day - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    let days = era * 146_097 + day_of_era - 719_468;
    if days < 0 {
        return None;
    }
    let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second;
    Some(seconds as u64 * 1_000 + millisecond as u64)
}

fn parse_trace_payload(payload: &[u8], version: u32) -> Result<NettraceHeader, String> {
    if payload.len() < 48 {
        return Err("truncated Trace block".to_string());
    }
    let mut cursor = Cursor::new(payload);
    let mut time_fields = [0i16; 8];
    for field in &mut time_fields {
        *field = cursor.read_i16().ok_or("truncated Trace time")?;
    }
    let start_time_unix_ms = system_time_to_unix_ms(time_fields);
    let sync_time_qpc = cursor.read_i64().ok_or("truncated Trace QPC")?;
    let qpc_frequency = cursor.read_i64().ok_or("truncated Trace frequency")?;
    let pointer_size = cursor.read_i32().ok_or("truncated Trace pointer size")? as u32;
    let process_id = cursor.read_i32().ok_or("truncated Trace process id")? as u32;
    let number_of_processors = cursor.read_i32().ok_or("truncated Trace processors")? as u32;
    let expected_cpu_sampling_rate =
        cursor.read_i32().ok_or("truncated Trace sampling rate")? as u32;
    Ok(NettraceHeader {
        version,
        start_time_unix_ms,
        sync_time_qpc,
        qpc_frequency,
        pointer_size,
        process_id,
        number_of_processors,
        expected_cpu_sampling_rate,
    })
}

enum ParsedObject {
    Trace { header: NettraceHeader },
    Metadata { metadata: MetadataBlockParse },
    Events { events: Vec<NettraceEvent> },
    Stacks { stacks: Vec<(u32, Vec<u64>)> },
    SequencePoint,
    EndOfStream,
}

enum ParseObjectOutcome {
    NeedMore,
    Done { consumed: usize, object: ParsedObject },
    Error(String),
}

fn parse_fastserialization_header(buffer: &[u8]) -> Option<(usize, Result<(), String>)> {
    if buffer.len() < 8 {
        return None;
    }
    if &buffer[..8] != b"Nettrace" {
        return Some((0, Err("invalid NetTrace magic".to_string())));
    }
    if buffer.len() < 12 {
        return None;
    }
    let mut magic_len = 8usize;
    let mut reserved = u32::from_le_bytes([
        buffer[8],
        buffer[9],
        buffer[10],
        buffer[11],
    ]);
    // Tolerate callers/tests that write a NUL-terminated magic followed by a
    // FastSerialization header length; real NetTrace v4/v5 streams use the
    // 8-byte "Nettrace" spelling without a NUL byte.
    if buffer[8] == 0 && buffer.len() >= 13 {
        let nul_magic_length = u32::from_le_bytes([
            buffer[9],
            buffer[10],
            buffer[11],
            buffer[12],
        ]);
        if (1..=64).contains(&nul_magic_length) {
            magic_len = 9;
            reserved = nul_magic_length;
        }
    }
    if reserved == 0 {
        if buffer.len() < magic_len + 12 {
            return None;
        }
        let major = u32::from_le_bytes([
            buffer[magic_len + 4],
            buffer[magic_len + 5],
            buffer[magic_len + 6],
            buffer[magic_len + 7],
        ]);
        return Some((
            magic_len + 12,
            Err(format!(
                "NetTrace v{major} block format is not supported by the FastSerialization parser"
            )),
        ));
    }
    let length = reserved as usize;
    if length > 64 {
        return Some((0, Err("invalid FastSerialization header length".to_string())));
    }
    if buffer.len() < magic_len + 4 + length {
        return None;
    }
    let marker = &buffer[magic_len + 4..magic_len + 4 + length];
    if marker != b"!FastSerialization.1" {
        return Some((0, Err("invalid FastSerialization header marker".to_string())));
    }
    Some((magic_len + 4 + length, Ok(())))
}

fn parse_next_object(
    buffer: &[u8],
    absolute_base: u64,
    pointer_size: u32,
) -> ParseObjectOutcome {
    let mut cursor = Cursor::new(buffer);
    let Some(tag) = cursor.read_u8() else {
        return ParseObjectOutcome::NeedMore;
    };
    if tag == 1 {
        return ParseObjectOutcome::Done {
            consumed: 1,
            object: ParsedObject::EndOfStream,
        };
    }
    if tag != 5 {
        return ParseObjectOutcome::Error(format!("unexpected FastSerialization tag {tag}"));
    }
    match cursor.read_u8() {
        None => return ParseObjectOutcome::NeedMore,
        Some(5) => {}
        Some(_) => {
            return ParseObjectOutcome::Error("invalid FastSerialization object header".to_string());
        }
    }
    match cursor.read_u8() {
        None => return ParseObjectOutcome::NeedMore,
        Some(1) => {}
        Some(_) => {
            return ParseObjectOutcome::Error("invalid FastSerialization object header".to_string());
        }
    }
    let Some(version) = cursor.read_i32() else {
        return ParseObjectOutcome::NeedMore;
    };
    if cursor.read_i32().is_none() {
        return ParseObjectOutcome::NeedMore;
    }
    let Some(type_len) = cursor.read_i32() else {
        return ParseObjectOutcome::NeedMore;
    };
    if type_len < 0 || type_len > 128 {
        return ParseObjectOutcome::Error(format!("invalid object type length {type_len}"));
    }
    let Some(type_bytes) = cursor.read_bytes(type_len as usize) else {
        return ParseObjectOutcome::NeedMore;
    };
    let type_name = String::from_utf8_lossy(type_bytes).into_owned();
    match cursor.read_u8() {
        None => return ParseObjectOutcome::NeedMore,
        Some(6) => {}
        Some(_) => {
            return ParseObjectOutcome::Error("invalid FastSerialization type footer".to_string());
        }
    }
    if type_name == "Trace" || type_name == "Microsoft.DotNet.Runtime.EventPipeFile" {
        let Some(payload) = cursor.read_bytes(48) else {
            return ParseObjectOutcome::NeedMore;
        };
        match cursor.read_u8() {
            None => return ParseObjectOutcome::NeedMore,
            Some(6) => {}
            Some(_) => {
                return ParseObjectOutcome::Error("invalid Trace object footer".to_string());
            }
        }
        return match parse_trace_payload(payload, version as u32) {
            Ok(header) => ParseObjectOutcome::Done {
                consumed: cursor.pos,
                object: ParsedObject::Trace { header },
            },
            Err(error) => ParseObjectOutcome::Error(error),
        };
    }
    let Some(block_size) = cursor.read_i32() else {
        return ParseObjectOutcome::NeedMore;
    };
    if block_size < 0 || block_size as usize > 64 * 1024 * 1024 {
        return ParseObjectOutcome::Error(format!("invalid block size {block_size}"));
    }
    let absolute_after_size = absolute_base + cursor.pos as u64;
    let pad = ((4 - (absolute_after_size & 3)) & 3) as usize;
    if cursor.remaining() < pad {
        return ParseObjectOutcome::NeedMore;
    }
    cursor.skip(pad);
    let Some(payload) = cursor.read_bytes(block_size as usize) else {
        return ParseObjectOutcome::NeedMore;
    };
    match cursor.read_u8() {
        None => return ParseObjectOutcome::NeedMore,
        Some(6) => {}
        Some(_) => {
            return ParseObjectOutcome::Error(format!("invalid {type_name} block footer"));
        }
    }
    let consumed = cursor.pos;
    let result = match type_name.as_str() {
        "MetadataBlock" => parse_metadata_block(payload).map(|metadata| ParsedObject::Metadata { metadata }),
        "EventBlock" => parse_event_block(payload).map(|events| ParsedObject::Events { events }),
        "StackBlock" => parse_stack_block(payload, pointer_size).map(|stacks| ParsedObject::Stacks { stacks }),
        "SPBlock" => Ok(ParsedObject::SequencePoint),
        other => Err(format!("unrecognized NetTrace block type '{other}'")),
    };
    match result {
        Ok(object) => ParseObjectOutcome::Done { consumed, object },
        Err(error) => ParseObjectOutcome::Error(error),
    }
}

/// Incremental NetTrace FastSerialization parser for live streams and files.
pub struct NettraceStreamParser {
    buffer: Vec<u8>,
    buffered_base_offset: u64,
    header_parsed: bool,
    complete: bool,
    header: Option<NettraceHeader>,
    metadata: HashMap<u32, NettraceMetadata>,
    stacks: HashMap<u32, Vec<u64>>,
}

impl Default for NettraceStreamParser {
    fn default() -> Self {
        Self::new()
    }
}

impl NettraceStreamParser {
    pub fn new() -> Self {
        Self {
            buffer: Vec::new(),
            buffered_base_offset: 0,
            header_parsed: false,
            complete: false,
            header: None,
            metadata: HashMap::new(),
            stacks: HashMap::new(),
        }
    }

    pub fn push(&mut self, bytes: &[u8]) -> Result<Vec<NettraceEvent>, String> {
        if !bytes.is_empty() {
            self.buffer.extend_from_slice(bytes);
        }
        let mut events = Vec::new();
        if !self.header_parsed {
            match parse_fastserialization_header(&self.buffer) {
                None => return Ok(events),
                Some((_consumed, Err(error))) => return Err(error),
                Some((consumed, Ok(()))) => {
                    self.buffer.drain(..consumed);
                    self.buffered_base_offset += consumed as u64;
                    self.header_parsed = true;
                }
            }
        }
        loop {
            if self.complete {
                break;
            }
            if self.buffer.is_empty() {
                break;
            }
            let absolute_base = self.buffered_base_offset;
            let pointer_size = self.header.as_ref().map(|header| header.pointer_size).unwrap_or(8);
            match parse_next_object(&self.buffer, absolute_base, pointer_size) {
                ParseObjectOutcome::NeedMore => break,
                ParseObjectOutcome::Error(error) => return Err(error),
                ParseObjectOutcome::Done { consumed, object } => {
                    self.buffer.drain(..consumed);
                    self.buffered_base_offset += consumed as u64;
                    match object {
                        ParsedObject::Trace { header } => self.header = Some(header),
                        ParsedObject::Metadata { metadata } => {
                            for metadata in metadata.metadata {
                                self.metadata.insert(metadata.id, metadata);
                            }
                        }
                        ParsedObject::Stacks { stacks } => {
                            for (id, stack) in stacks {
                                self.stacks.insert(id, stack);
                            }
                        }
                        ParsedObject::Events { events: mut block_events } => {
                            events.append(&mut block_events);
                        }
                        ParsedObject::SequencePoint => {}
                        ParsedObject::EndOfStream => self.complete = true,
                    }
                }
            }
        }
        Ok(events)
    }

    pub fn header(&self) -> Option<&NettraceHeader> {
        self.header.as_ref()
    }

    pub fn metadata(&self) -> &HashMap<u32, NettraceMetadata> {
        &self.metadata
    }

    pub fn stacks(&self) -> &HashMap<u32, Vec<u64>> {
        &self.stacks
    }

    pub fn is_complete(&self) -> bool {
        self.complete
    }

    pub fn relative_ms(&self, timestamp_ticks: u64) -> u64 {
        self.header
            .as_ref()
            .map(|header| header.relative_ms(timestamp_ticks))
            .unwrap_or(0)
    }
}

/// Parses a complete NetTrace byte buffer.
pub fn parse_nettrace(bytes: &[u8]) -> Result<ParsedNettrace, String> {
    let mut parser = NettraceStreamParser::new();
    let events = parser.push(bytes)?;
    if !parser.header_parsed {
        return Err("missing NetTrace stream header".to_string());
    }
    let header = parser.header.clone().unwrap_or_default();
    Ok(ParsedNettrace {
        header,
        metadata: parser.metadata.clone(),
        stacks: parser.stacks.clone(),
        events,
    })
}

// ---------------------------------------------------------------------------
// EventCounters / GC event decoding
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq)]
pub struct DecodedCounterPayload {
    pub name: String,
    pub display_name: String,
    pub value: f64,
    pub interval_sec: f32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DecodedCounterSample {
    pub name: String,
    pub display_name: String,
    pub value: f64,
    pub interval_sec: f32,
    pub timestamp_ticks: u64,
    pub relative_ms: u64,
}

pub fn decode_event_counter_payload(
    metadata: &NettraceMetadata,
    payload: &[u8],
) -> Option<DecodedCounterPayload> {
    if metadata.name != "EventCounters" || metadata.provider != "System.Runtime" {
        return None;
    }
    // TraceLogging allocates event IDs dynamically; the payload identifies its layout.
    for counter_type in ["Mean", "Sum"] {
        let decode = || {
            let mut cursor = Cursor::new(payload);
            let name = cursor.read_utf16z()?;
            let display_name = cursor.read_utf16z()?;
            if counter_type == "Sum" {
                cursor.read_utf16z()?; // DisplayRateTimeScale
            }
            let value = cursor.read_f64()?;
            if counter_type == "Mean" {
                cursor.skip(8 + 4 + 8 + 8)?;
            }
            let interval_sec = cursor.read_f32()?;
            if counter_type == "Sum" {
                cursor.read_utf16z()?; // Metadata
            }
            cursor.read_utf16z()?; // Series
            if cursor.read_utf16z()? != counter_type {
                return None;
            }
            if counter_type == "Mean" {
                cursor.read_utf16z()?; // Metadata
            }
            cursor.read_utf16z()?; // DisplayUnits
            if cursor.remaining() != 0 {
                return None;
            }
            Some(DecodedCounterPayload {
                name,
                display_name,
                value,
                interval_sec,
            })
        };
        if let Some(counter) = decode() {
            return Some(counter);
        }
    }
    None
}

pub fn decode_event_counters(parsed: &ParsedNettrace) -> Vec<DecodedCounterSample> {
    let mut samples = Vec::new();
    for event in &parsed.events {
        let Some(metadata) = parsed.metadata.get(&event.metadata_id) else {
            continue;
        };
        let Some(decoded) = decode_event_counter_payload(metadata, &event.payload) else {
            continue;
        };
        samples.push(DecodedCounterSample {
            name: decoded.name,
            display_name: decoded.display_name,
            value: decoded.value,
            interval_sec: decoded.interval_sec,
            timestamp_ticks: event.timestamp_ticks,
            relative_ms: parsed.header.relative_ms(event.timestamp_ticks),
        });
    }
    samples.sort_by_key(|sample| sample.timestamp_ticks);
    samples
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GcEventKind {
    Start,
    End,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedGcPayload {
    pub kind: GcEventKind,
    pub count: u32,
    pub generation: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedGcEvent {
    pub kind: GcEventKind,
    pub count: u32,
    pub generation: u32,
    pub timestamp_ticks: u64,
    pub relative_ms: u64,
}

pub fn decode_gc_payload(
    metadata: &NettraceMetadata,
    payload: &[u8],
) -> Option<DecodedGcPayload> {
    if metadata.provider != "Microsoft-Windows-DotNETRuntime" {
        return None;
    }
    if payload.len() < 8 {
        return None;
    }
    let count = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]);
    let generation = u32::from_le_bytes([payload[4], payload[5], payload[6], payload[7]]);
    match metadata.event_id {
        1 => Some(DecodedGcPayload {
            kind: GcEventKind::Start,
            count,
            generation,
        }),
        2 => Some(DecodedGcPayload {
            kind: GcEventKind::End,
            count,
            generation,
        }),
        _ => None,
    }
}

pub fn decode_gc_events(parsed: &ParsedNettrace) -> Vec<DecodedGcEvent> {
    let mut events = Vec::new();
    for event in &parsed.events {
        let Some(metadata) = parsed.metadata.get(&event.metadata_id) else {
            continue;
        };
        let Some(decoded) = decode_gc_payload(metadata, &event.payload) else {
            continue;
        };
        events.push(DecodedGcEvent {
            kind: decoded.kind,
            count: decoded.count,
            generation: decoded.generation,
            timestamp_ticks: event.timestamp_ticks,
            relative_ms: parsed.header.relative_ms(event.timestamp_ticks),
        });
    }
    events.sort_by_key(|event| event.timestamp_ticks);
    events
}

// ---------------------------------------------------------------------------
// Live telemetry collector with macOS OS fallback
// ---------------------------------------------------------------------------

fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

pub(crate) struct ProcessSample {
    pub(crate) memory_bytes: u64,
    pub(crate) cpu_percent_hundredths: u32,
}

fn logical_cpu_count() -> usize {
    static COUNT: OnceLock<usize> = OnceLock::new();
    *COUNT.get_or_init(|| thread::available_parallelism().map_or(1, usize::from))
}

#[cfg(any(target_os = "macos", test))]
fn cpu_hundredths(
    current_ticks: u64,
    previous_ticks: u64,
    elapsed_ns: u128,
    numer: u32,
    denom: u32,
    cores: usize,
) -> u32 {
    if elapsed_ns == 0 || denom == 0 || cores == 0 {
        return 0;
    }
    let numerator =
        u128::from(current_ticks.saturating_sub(previous_ticks)) * u128::from(numer) * 10_000;
    let denominator = elapsed_ns
        .saturating_mul(u128::from(denom))
        .saturating_mul(cores as u128);
    (numerator / denominator).min(10_000) as u32
}

fn ps_cpu_hundredths(percent: f64, cores: usize) -> u32 {
    if !percent.is_finite() || cores == 0 {
        return 0;
    }
    (percent * 100.0 / cores as f64)
        .round()
        .clamp(0.0, 10_000.0) as u32
}

#[cfg(target_os = "macos")]
#[expect(
    deprecated,
    reason = "reuse libc for the platform timebase without adding a dependency"
)]
fn mach_timebase() -> Option<(u32, u32)> {
    static TIMEBASE: OnceLock<Option<(u32, u32)>> = OnceLock::new();
    *TIMEBASE.get_or_init(|| {
        let mut info = libc::mach_timebase_info { numer: 0, denom: 0 };
        // SAFETY: info points to a valid, writable Mach timebase structure.
        (unsafe { libc::mach_timebase_info(&mut info) } == 0 && info.numer > 0 && info.denom > 0)
            .then_some((info.numer, info.denom))
    })
}

#[cfg(target_os = "macos")]
pub(crate) fn sample_os_process(
    pid: u32,
    previous: &mut Option<(Instant, u64)>,
) -> Option<ProcessSample> {
    let mut info: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
    let rc = unsafe {
        libc::proc_pid_rusage(
            pid as libc::c_int,
            libc::RUSAGE_INFO_V4,
            (&mut info as *mut libc::rusage_info_v4).cast(),
        )
    };
    if rc == 0 {
        let memory = if info.ri_phys_footprint > 0 {
            info.ri_phys_footprint
        } else {
            info.ri_resident_size
        };
        if memory > 0 {
            let Some((numer, denom)) = mach_timebase() else {
                *previous = None;
                return sample_ps_process(pid);
            };
            let cpu_ticks = info.ri_user_time.saturating_add(info.ri_system_time);
            let now = Instant::now();
            let cpu_hundredths = match previous {
                Some((last_time, last_cpu)) => cpu_hundredths(
                    cpu_ticks,
                    *last_cpu,
                    now.duration_since(*last_time).as_nanos(),
                    numer,
                    denom,
                    logical_cpu_count(),
                ),
                None => 0,
            };
            *previous = Some((now, cpu_ticks));
            return Some(ProcessSample {
                memory_bytes: memory,
                cpu_percent_hundredths: cpu_hundredths,
            });
        }
    }
    *previous = None;
    sample_ps_process(pid)
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn sample_os_process(
    pid: u32,
    _previous: &mut Option<(Instant, u64)>,
) -> Option<ProcessSample> {
    sample_ps_process(pid)
}

fn sample_ps_process(pid: u32) -> Option<ProcessSample> {
    let output = Command::new("ps")
        .args(["-p", &pid.to_string(), "-o", "rss=,%cpu="])
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8_lossy(&output.stdout);
    let line = text.lines().map(str::trim).find(|line| !line.is_empty())?;
    let mut parts = line.split_whitespace();
    let rss_kb: u64 = parts.next()?.parse().ok()?;
    let cpu_percent: f64 = parts
        .next()
        .and_then(|value| value.parse().ok())
        .unwrap_or(0.0);
    let memory_bytes = rss_kb.saturating_mul(1024);
    if memory_bytes == 0 {
        return None;
    }
    let cpu_percent_hundredths = ps_cpu_hundredths(cpu_percent, logical_cpu_count());
    Some(ProcessSample {
        memory_bytes,
        cpu_percent_hundredths,
    })
}

#[derive(Default)]
struct SampleRing {
    samples: VecDeque<DiagnosticTelemetrySample>,
}

#[derive(Default, Clone, Copy)]
struct PauseFlags {
    paused: bool,
    recording_paused: bool,
    epoch: u64,
}

impl PauseFlags {
    fn is_suppressed(self) -> bool {
        self.paused || self.recording_paused
    }
}

struct ActiveCollector {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

struct CollectorState {
    samples: HashMap<u64, SampleRing>,
    pause: HashMap<u64, PauseFlags>,
    session_start_ms: HashMap<u64, u64>,
    active: HashMap<u64, ActiveCollector>,
    evicted: HashSet<u64>,
}

struct CollectorInner {
    interval: Duration,
    max_samples: usize,
    state: Mutex<CollectorState>,
}

impl CollectorInner {
    fn new(interval: Duration, max_samples: usize) -> Self {
        Self {
            interval,
            max_samples: max_samples.max(1),
            state: Mutex::new(CollectorState {
                samples: HashMap::new(),
                pause: HashMap::new(),
                session_start_ms: HashMap::new(),
                active: HashMap::new(),
                evicted: HashSet::new(),
            }),
        }
    }

    fn push_sample_locked(
        &self,
        state: &mut CollectorState,
        session_id: u64,
        sample: DiagnosticTelemetrySample,
    ) {
        if state.evicted.contains(&session_id) {
            return;
        }
        let ring = state.samples.entry(session_id).or_default();
        ring.samples.push_back(sample);
        while ring.samples.len() > self.max_samples {
            ring.samples.pop_front();
        }
    }

    fn push_sample(&self, session_id: u64, mut sample: DiagnosticTelemetrySample) {
        let mut state = self.state.lock().unwrap();
        if state.evicted.contains(&session_id) {
            return;
        }
        let origin = *state
            .session_start_ms
            .entry(session_id)
            .or_insert_with(|| sample.timestamp_ms.saturating_sub(sample.relative_ms));
        sample.relative_ms = sample.timestamp_ms.saturating_sub(origin);
        self.push_sample_locked(&mut state, session_id, sample);
    }

    fn push_gap(&self, session_id: u64) -> DiagnosticTelemetrySample {
        let mut state = self.state.lock().unwrap();
        self.push_gap_locked(&mut state, session_id)
    }

    fn push_gap_locked(
        &self,
        state: &mut CollectorState,
        session_id: u64,
    ) -> DiagnosticTelemetrySample {
        let timestamp_ms = now_unix_ms();
        let start = if state.evicted.contains(&session_id) {
            timestamp_ms
        } else {
            *state
                .session_start_ms
                .entry(session_id)
                .or_insert(timestamp_ms)
        };
        let sample = DiagnosticTelemetrySample {
            session_id,
            timestamp_ms,
            relative_ms: timestamp_ms.saturating_sub(start),
            process_memory_bytes: 0,
            gc_heap_bytes: 0,
            cpu_percent_hundredths: 0,
            is_gap: true,
            gc_generation: None,
        };
        self.push_sample_locked(state, session_id, sample.clone());
        sample
    }
}

/// Live diagnostic telemetry collector (#250).
///
/// Samples arrive in a bounded per-session ring buffer. When the diagnostic
/// socket is available and EventPipe counters are flowing they augment the
/// OS-level process metrics; on macOS `libc::proc_pid_rusage` (with `ps`
/// fallback) always keeps CPU and memory populated.
pub struct TelemetryCollector {
    inner: Arc<CollectorInner>,
}

impl Default for TelemetryCollector {
    fn default() -> Self {
        Self::new()
    }
}

impl TelemetryCollector {
    pub fn new() -> Self {
        Self::with_interval(DEFAULT_TELEMETRY_INTERVAL, DEFAULT_MAX_TELEMETRY_SAMPLES)
    }

    pub fn with_interval(interval: Duration, max_samples: usize) -> Self {
        Self {
            inner: Arc::new(CollectorInner::new(interval, max_samples)),
        }
    }

    pub fn max_samples(&self) -> usize {
        self.inner.max_samples
    }

    pub fn start_collector(&self, session_id: u64, pid: u32) -> Result<(), String> {
        self.start_collector_with_origin(session_id, pid, now_unix_ms())
    }

    /// Starts telemetry collection using the shared session timeline origin so
    /// samples that attach late still use session-relative milliseconds.
    pub fn start_collector_with_origin(
        &self,
        session_id: u64,
        pid: u32,
        session_origin_ms: u64,
    ) -> Result<(), String> {
        if pid == 0 {
            return Err("invalid process id".to_string());
        }
        let identity =
            process_identity(pid).ok_or_else(|| "target process is unavailable".to_string())?;
        let stop = Arc::new(AtomicBool::new(false));
        let previous = {
            let mut state = self.inner.state.lock().unwrap();
            if state.evicted.contains(&session_id) {
                return Err("The debug session is no longer available.".to_string());
            }
            let previous = state.active.remove(&session_id);
            if let Some(previous) = &previous {
                previous.stop.store(true, Ordering::Relaxed);
            }
            state.active.insert(
                session_id,
                ActiveCollector {
                    stop: Arc::clone(&stop),
                    thread: None,
                },
            );
            state
                .session_start_ms
                .insert(session_id, session_origin_ms);
            previous
        };
        if let Some(previous) = previous {
            finish_collector(previous);
        }
        let mut state = self.inner.state.lock().unwrap();
        let Some(active) = state
            .active
            .get_mut(&session_id)
            .filter(|active| Arc::ptr_eq(&active.stop, &stop))
        else {
            return Ok(());
        };
        let inner = Arc::clone(&self.inner);
        let thread_stop = Arc::clone(&stop);
        match thread::Builder::new()
            .name(format!("mink-telemetry-{session_id}"))
            .spawn(move || collector_loop(inner, session_id, pid, identity, thread_stop))
        {
            Ok(handle) => active.thread = Some(handle),
            Err(error) => {
                state.active.remove(&session_id);
                return Err(format!("failed to spawn telemetry collector: {error}"));
            }
        }
        Ok(())
    }

    /// Stops sampling and joins the collector, which owns EventPipe cleanup.
    /// No collector state lock is held during IO or the join.
    pub fn stop_collector(&self, session_id: u64) {
        let active = self.inner.state.lock().unwrap().active.remove(&session_id);
        if let Some(active) = active {
            finish_collector(active);
        }
    }

    pub fn is_collecting(&self, session_id: u64) -> bool {
        self.inner
            .state
            .lock()
            .unwrap()
            .active
            .contains_key(&session_id)
    }

    pub fn set_paused(&self, session_id: u64, paused: bool) {
        self.set_pause_flag(session_id, |flags| &mut flags.paused, paused);
    }

    pub fn set_recording_paused(&self, session_id: u64, paused: bool) {
        self.set_pause_flag(session_id, |flags| &mut flags.recording_paused, paused);
    }

    fn set_pause_flag(
        &self,
        session_id: u64,
        selector: impl FnOnce(&mut PauseFlags) -> &mut bool,
        value: bool,
    ) {
        let changed = {
            let mut state = self.inner.state.lock().unwrap();
            if state.evicted.contains(&session_id) {
                return;
            }
            let flags = state.pause.entry(session_id).or_default();
            let slot = selector(flags);
            let changed = *slot != value;
            *slot = value;
            if changed {
                flags.epoch = flags.epoch.wrapping_add(1);
            }
            changed
        };
        if changed {
            let _ = self.inner.push_gap(session_id);
        }
    }

    /// Pins the shared session timeline origin used for telemetry timestamps.
    pub fn set_session_origin(&self, session_id: u64, session_origin_ms: u64) {
        self.inner
            .state
            .lock()
            .unwrap()
            .session_start_ms
            .insert(session_id, session_origin_ms);
    }

    pub fn push_sample(&self, session_id: u64, sample: DiagnosticTelemetrySample) {
        self.inner.push_sample(session_id, sample);
    }

    pub fn samples_in_range(
        &self,
        session_id: u64,
        range_start_ms: u64,
        range_end_ms: u64,
    ) -> Vec<DiagnosticTelemetrySample> {
        if range_start_ms > range_end_ms {
            return Vec::new();
        }
        let state = self.inner.state.lock().unwrap();
        let Some(ring) = state.samples.get(&session_id) else {
            return Vec::new();
        };
        ring.samples
            .iter()
            .filter(|sample| {
                sample.relative_ms >= range_start_ms && sample.relative_ms <= range_end_ms
            })
            .cloned()
            .collect()
    }

    pub fn latest_sample(&self, session_id: u64) -> Option<DiagnosticTelemetrySample> {
        let state = self.inner.state.lock().unwrap();
        state
            .samples
            .get(&session_id)
            .and_then(|ring| ring.samples.back().cloned())
    }

    /// Releases the session and refuses late samples from it.
    pub fn evict_session(&self, session_id: u64) {
        self.stop_collector(session_id);
        self.inner.state.lock().unwrap().evicted.insert(session_id);
        self.clear_session(session_id);
    }

    pub fn clear_session(&self, session_id: u64) {
        self.stop_collector(session_id);
        let mut state = self.inner.state.lock().unwrap();
        state.samples.remove(&session_id);
        state.pause.remove(&session_id);
        state.session_start_ms.remove(&session_id);
    }
}

impl Drop for TelemetryCollector {
    fn drop(&mut self) {
        let active: Vec<(u64, ActiveCollector)> = {
            let mut state = self.inner.state.lock().unwrap();
            state.active.drain().collect()
        };
        for (_session_id, active) in active {
            finish_collector(active);
        }
    }
}

fn finish_collector(active: ActiveCollector) {
    active.stop.store(true, Ordering::Relaxed);
    if let Some(thread) = active.thread {
        thread.thread().unpark();
        let _ = thread.join();
    }
}

#[cfg(target_os = "macos")]
fn process_identity(pid: u32) -> Option<u64> {
    let mut info: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
    // SAFETY: info is the correctly sized output buffer for RUSAGE_INFO_V4.
    let result = unsafe {
        libc::proc_pid_rusage(
            pid as libc::c_int,
            libc::RUSAGE_INFO_V4,
            (&mut info as *mut libc::rusage_info_v4).cast(),
        )
    };
    (result == 0).then_some(info.ri_proc_start_abstime)
}

#[cfg(not(target_os = "macos"))]
fn process_identity(pid: u32) -> Option<u64> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    stat.rsplit_once(')')?
        .1
        .split_whitespace()
        .nth(19)?
        .parse()
        .ok()
}

fn connect_nonblocking(path: &Path) -> std::io::Result<UnixStream> {
    let bytes = path.as_os_str().as_bytes();
    // SAFETY: a zeroed sockaddr_un is valid before setting family and path.
    let mut address: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    if bytes.contains(&0) || bytes.len() >= address.sun_path.len() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "invalid diagnostic socket path",
        ));
    }
    address.sun_family = libc::AF_UNIX as libc::sa_family_t;
    for (out, byte) in address.sun_path.iter_mut().zip(bytes) {
        *out = *byte as libc::c_char;
    }
    let length = std::mem::size_of::<libc::sockaddr_un>() as libc::socklen_t;
    #[cfg(target_os = "macos")]
    {
        address.sun_len = length as u8;
    }
    // SAFETY: socket returns a new owned descriptor, checked before taking ownership.
    let fd = unsafe { libc::socket(libc::AF_UNIX, libc::SOCK_STREAM, 0) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    // SAFETY: fd is a valid, uniquely owned Unix stream descriptor.
    let stream = unsafe { UnixStream::from_raw_fd(fd) };
    // SAFETY: fd is owned by stream; do not inherit diagnostic sockets into tools.
    if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return Err(std::io::Error::last_os_error());
    }
    #[cfg(target_os = "macos")]
    {
        let enabled: libc::c_int = 1;
        // SAFETY: enabled is a valid integer option for this owned socket.
        if unsafe {
            libc::setsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_NOSIGPIPE,
                (&enabled as *const libc::c_int).cast(),
                std::mem::size_of_val(&enabled) as libc::socklen_t,
            )
        } < 0
        {
            return Err(std::io::Error::last_os_error());
        }
    }
    stream.set_nonblocking(true)?;
    // SAFETY: address and length describe a valid Unix socket address.
    if unsafe {
        libc::connect(
            stream.as_raw_fd(),
            (&address as *const libc::sockaddr_un).cast(),
            length,
        )
    } != 0
    {
        let error = std::io::Error::last_os_error();
        if error.raw_os_error() != Some(libc::EINPROGRESS) {
            return Err(error);
        }
    }
    Ok(stream)
}

struct TraceSession {
    path: PathBuf,
    id: u64,
    pid: u32,
    identity: u64,
}

impl Drop for TraceSession {
    fn drop(&mut self) {
        // A reused PID/socket must never receive cleanup for its predecessor.
        if process_identity(self.pid) != Some(self.identity) {
            return;
        }
        if let Ok(mut stream) = connect_nonblocking(&self.path)
            && let Ok(header) = build_ipc_header(EVENTPIPE_COMMAND_SET, EVENTPIPE_STOP_TRACING, 8)
        {
            let mut request = [0; IPC_HEADER_SIZE + 8];
            request[..IPC_HEADER_SIZE].copy_from_slice(&header);
            request[IPC_HEADER_SIZE..].copy_from_slice(&self.id.to_le_bytes());
            // StopTracing needs no reply; never wait on the runtime during cancellation.
            let _ = stream.write_all(&request);
        }
    }
}

struct PendingTrace {
    stream: UnixStream,
    path: PathBuf,
    request: Vec<u8>,
    written: usize,
    response: Vec<u8>,
    started: Instant,
}

impl PendingTrace {
    fn new(path: PathBuf, providers: &[EventPipeProviderConfig]) -> Result<Self, String> {
        let payload = build_collect_tracing2_payload(64, NETTRACE_FORMAT, false, providers);
        let mut request = build_ipc_header(
            EVENTPIPE_COMMAND_SET,
            EVENTPIPE_COLLECT_TRACING2,
            payload.len(),
        )?
        .to_vec();
        request.extend_from_slice(&payload);
        let stream = connect_nonblocking(&path).map_err(|error| error.to_string())?;
        Ok(Self {
            stream,
            path,
            request,
            written: 0,
            response: Vec::new(),
            started: Instant::now(),
        })
    }

    fn poll(&mut self) -> Result<Option<u64>, String> {
        if self.started.elapsed() >= Duration::from_secs(2) {
            return Err("EventPipe handshake timed out".to_string());
        }
        if self.written < self.request.len() {
            match self.stream.write(&self.request[self.written..]) {
                Ok(0) => return Err("EventPipe handshake closed".to_string()),
                Ok(count) => self.written += count,
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => return Ok(None),
                Err(error) => return Err(error.to_string()),
            }
            if self.written < self.request.len() {
                return Ok(None);
            }
        }
        loop {
            let size = if self.response.len() < IPC_HEADER_SIZE {
                IPC_HEADER_SIZE
            } else {
                let size = u16::from_le_bytes([self.response[14], self.response[15]]) as usize;
                if self.response[..14] != DOTNET_IPC_MAGIC || size < IPC_HEADER_SIZE {
                    return Err("invalid EventPipe response".to_string());
                }
                if self.response.len() == size {
                    break;
                }
                size
            };
            let mut buffer = [0; 1024];
            let remaining = (size - self.response.len()).min(buffer.len());
            match self.stream.read(&mut buffer[..remaining]) {
                Ok(0) => return Err("EventPipe handshake closed".to_string()),
                Ok(count) => self.response.extend_from_slice(&buffer[..count]),
                Err(error)
                    if matches!(
                        error.kind(),
                        std::io::ErrorKind::WouldBlock | std::io::ErrorKind::Interrupted
                    ) =>
                {
                    return Ok(None);
                }
                Err(error) => return Err(error.to_string()),
            }
        }
        let response = read_ipc_response(&mut self.response.as_slice())?;
        if !response.is_ok() || response.payload.len() < 8 {
            return Err("EventPipe request rejected or missing session id".to_string());
        }
        let mut id = [0; 8];
        id.copy_from_slice(&response.payload[..8]);
        Ok(Some(u64::from_le_bytes(id)))
    }
}

fn collector_loop(
    inner: Arc<CollectorInner>,
    session_id: u64,
    pid: u32,
    identity: u64,
    stop: Arc<AtomicBool>,
) {
    let providers = [
        EventPipeProviderConfig::new("System.Runtime", u64::MAX, 5, "EventCounterIntervalSec=1"),
        EventPipeProviderConfig::new("Microsoft-Windows-DotNETRuntime", 0x1, 5, ""),
    ];
    let mut stream: Option<UnixStream> = None;
    let mut pending: Option<PendingTrace> = None;
    let mut trace: Option<TraceSession> = None;
    let mut parser = NettraceStreamParser::new();
    let mut retry_at = Instant::now();
    let mut backoff = Duration::from_millis(100);
    let mut last_socket = None;
    let mut ep_working_set_bytes = 0;
    let mut ep_gc_heap_bytes = 0;
    let mut ep_cpu_hundredths = None;
    let mut latest_gc_generation = None;
    let mut pause_epoch = 0;
    let mut previous_cpu = None;
    let mut last_sample = Instant::now();
    let mut buffer = [0; 8192];
    let mut interrupted = false;

    while !stop.load(Ordering::Relaxed) {
        let flags = {
            let state = inner.state.lock().unwrap();
            if !state
                .active
                .get(&session_id)
                .is_some_and(|active| Arc::ptr_eq(&active.stop, &stop))
            {
                break;
            }
            state.pause.get(&session_id).copied().unwrap_or_default()
        };
        if flags.is_suppressed() || pause_epoch != flags.epoch {
            latest_gc_generation = None;
        }
        pause_epoch = flags.epoch;

        if stream.is_none() && pending.is_none() && Instant::now() >= retry_at {
            if process_identity(pid) != Some(identity) {
                interrupted = true;
                break;
            }
            let sockets = diagnostic_sockets(pid);
            if !sockets.is_empty() {
                // Rotate on every attempt so a stale or unresponsive peer cannot hide a live one.
                let index = last_socket.as_ref()
                    .and_then(|last| sockets.iter().position(|path| path == last))
                    .map_or(0, |index| (index + 1) % sockets.len());
                let path = sockets[index].clone();
                last_socket = Some(path.clone());
                pending = PendingTrace::new(path, &providers).ok();
            }
            retry_at = Instant::now() + backoff;
            backoff = (backoff * 2).min(Duration::from_secs(2));
        }
        if let Some(handshake) = pending.as_mut() {
            match handshake.poll() {
                Ok(Some(id)) => {
                    if let Some(connected) = pending.take() {
                        trace = Some(TraceSession {
                            path: connected.path,
                            id,
                            pid,
                            identity,
                        });
                        // Every connection starts a distinct FastSerialization stream.
                        parser = NettraceStreamParser::new();
                        if process_identity(pid) != Some(identity) {
                            interrupted = true;
                            break;
                        }
                        if stop.load(Ordering::Relaxed) {
                            break;
                        }
                        stream = Some(connected.stream);
                        backoff = Duration::from_millis(100);
                    }
                }
                Ok(None) => {}
                Err(_) => {
                    pending = None;
                    retry_at = Instant::now() + backoff;
                }
            }
        }

        let mut disconnected = false;
        if let Some(active_stream) = stream.as_mut() {
            match active_stream.read(&mut buffer) {
                Ok(0) => disconnected = true,
                Ok(count) => match parser.push(&buffer[..count]) {
                    Ok(events) => {
                        if parser
                            .header()
                            .is_some_and(|header| header.process_id != pid)
                        {
                            interrupted = true;
                            break;
                        }
                        for event in events {
                            let Some(metadata) = parser.metadata().get(&event.metadata_id) else {
                                continue;
                            };
                            if let Some(counter) =
                                decode_event_counter_payload(metadata, &event.payload)
                            {
                                let value = if counter.value.is_finite() {
                                    counter.value.max(0.0)
                                } else {
                                    0.0
                                };
                                match counter.name.as_str() {
                                    "working-set" => {
                                        ep_working_set_bytes = (value * 1_000_000.0).round() as u64
                                    }
                                    "gc-heap-size" => {
                                        ep_gc_heap_bytes = (value * 1_000_000.0).round() as u64
                                    }
                                    "cpu-usage" => {
                                        ep_cpu_hundredths = Some(
                                            (value * 100.0).round().clamp(0.0, 10_000.0) as u32,
                                        )
                                    }
                                    _ => {}
                                }
                            }
                            if !flags.is_suppressed()
                                && let Some(gc) = decode_gc_payload(metadata, &event.payload)
                            {
                                latest_gc_generation = Some(gc.generation);
                            }
                        }
                    }
                    Err(_) => disconnected = true,
                },
                Err(error)
                    if matches!(
                        error.kind(),
                        std::io::ErrorKind::WouldBlock | std::io::ErrorKind::Interrupted
                    ) => {}
                Err(_) => disconnected = true,
            }
        }
        if disconnected {
            stream = None;
            drop(trace.take());
            ep_working_set_bytes = 0;
            ep_gc_heap_bytes = 0;
            ep_cpu_hundredths = None;
            retry_at = Instant::now() + backoff;
        }

        if last_sample.elapsed() >= inner.interval {
            last_sample = Instant::now();
            if process_identity(pid) != Some(identity) {
                interrupted = true;
                break;
            }
            let os_sample = sample_os_process(pid, &mut previous_cpu);
            let sample = {
                let mut state = inner.state.lock().unwrap();
                let current = state
                    .active
                    .get(&session_id)
                    .is_some_and(|active| Arc::ptr_eq(&active.stop, &stop));
                if !current || stop.load(Ordering::Relaxed) {
                    break;
                }
                let flags = state.pause.get(&session_id).copied().unwrap_or_default();
                if flags.is_suppressed() || pause_epoch != flags.epoch {
                    latest_gc_generation = None;
                }
                if flags.is_suppressed() {
                    None
                } else if let Some(os_sample) = os_sample {
                    let timestamp_ms = now_unix_ms();
                    let start = *state
                        .session_start_ms
                        .entry(session_id)
                        .or_insert(timestamp_ms);
                    let sample = DiagnosticTelemetrySample {
                        session_id,
                        timestamp_ms,
                        relative_ms: timestamp_ms.saturating_sub(start),
                        process_memory_bytes: if ep_working_set_bytes > 0 {
                            ep_working_set_bytes
                        } else {
                            os_sample.memory_bytes
                        },
                        gc_heap_bytes: ep_gc_heap_bytes,
                        cpu_percent_hundredths: ep_cpu_hundredths
                            .unwrap_or(os_sample.cpu_percent_hundredths),
                        is_gap: false,
                        gc_generation: latest_gc_generation.take(),
                    };
                    inner.push_sample_locked(&mut state, session_id, sample.clone());
                    Some(sample)
                } else {
                    None
                }
            };
            if let Some(sample) = sample {
                crate::events::dispatch(sample);
            }
        }
        // Bound both stream polling and cancellation latency without another thread.
        thread::park_timeout(Duration::from_millis(50));
    }
    if interrupted {
        let gap = {
            let mut state = inner.state.lock().unwrap();
            if !stop.load(Ordering::Relaxed)
                && state
                    .active
                    .get(&session_id)
                    .is_some_and(|active| Arc::ptr_eq(&active.stop, &stop))
            {
                Some(inner.push_gap_locked(&mut state, session_id))
            } else {
                None
            }
        };
        if let Some(gap) = gap {
            crate::events::dispatch(gap);
        }
    }
    // Capture an already available handshake reply before cancellation closes it.
    if let Some(mut handshake) = pending
        && let Ok(Some(id)) = handshake.poll()
    {
        trace = Some(TraceSession {
            path: handshake.path,
            id,
            pid,
            identity,
        });
    }
    drop(trace);
    let mut state = inner.state.lock().unwrap();
    if state
        .active
        .get(&session_id)
        .is_some_and(|active| Arc::ptr_eq(&active.stop, &stop))
    {
        state.active.remove(&session_id);
    }
}

#[cfg(test)]
mod telemetry_tests {
    use super::*;

    #[test]
    fn mach_cpu_conversion_handles_fractional_timebases_cores_overflow_and_resets() {
        assert_eq!(
            cpu_hundredths(24_000_000, 0, 1_000_000_000, 125, 3, 8),
            1250
        );
        assert_eq!(
            cpu_hundredths(1_000_000_000, 0, 1_000_000_000, 1, 1, 4),
            2500
        );
        assert_eq!(
            cpu_hundredths(8_000_000_000, 0, 1_000_000_000, 1, 1, 4),
            10_000
        );
        assert_eq!(cpu_hundredths(u64::MAX, 0, 1, u32::MAX, 1, 1), 10_000);
        assert_eq!(
            cpu_hundredths(u64::MAX, 0, u128::MAX, u32::MAX, u32::MAX, usize::MAX),
            0
        );
        assert_eq!(cpu_hundredths(10, 20, 1, 125, 3, 4), 0);
        assert_eq!(cpu_hundredths(20, 20, 1, 125, 3, 4), 0);
        assert_eq!(cpu_hundredths(20, 0, 0, 125, 3, 4), 0);
        assert_eq!(cpu_hundredths(20, 0, 1, 125, 0, 4), 0);
    }

    #[test]
    fn ps_cpu_conversion_normalizes_clamps_and_rejects_nonfinite_values() {
        for (percent, cores, expected) in [
            (100.0, 8, 1250),
            (800.0, 8, 10_000),
            (900.0, 8, 10_000),
            (-1.0, 8, 0),
            (0.0, 8, 0),
            (f64::NAN, 8, 0),
            (f64::INFINITY, 8, 0),
            (100.0, 0, 0),
        ] {
            assert_eq!(ps_cpu_hundredths(percent, cores), expected);
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn os_sampling_initializes_and_resets_cpu_baseline() {
        let mut previous = None;
        let initial = sample_os_process(std::process::id(), &mut previous).unwrap();
        assert_eq!(initial.cpu_percent_hundredths, 0);
        assert!(initial.memory_bytes > 0);
        assert!(previous.is_some());
        previous = Some((Instant::now() - Duration::from_secs(1), u64::MAX));
        let reset = sample_os_process(std::process::id(), &mut previous).unwrap();
        assert_eq!(reset.cpu_percent_hundredths, 0);
        assert!(previous.unwrap().1 < u64::MAX);
    }

    #[test]
    fn trace_cleanup_does_not_contact_a_reused_process() {
        let path = std::env::temp_dir().join(format!("mink-trace-identity-{}", std::process::id()));
        let listener = std::os::unix::net::UnixListener::bind(&path).unwrap();
        listener.set_nonblocking(true).unwrap();
        drop(TraceSession {
            path: path.clone(),
            id: 7,
            pid: std::process::id(),
            identity: u64::MAX,
        });
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn handshake_validates_frames_and_leaves_stream_bytes_for_the_parser() {
        for reply in [
            b"invalid IPC header!!!".to_vec(),
            build_ipc_header(SERVER_COMMAND_SET, SERVER_COMMAND_ERROR, 0)
                .unwrap()
                .to_vec(),
            build_ipc_header(SERVER_COMMAND_SET, SERVER_COMMAND_OK, 0)
                .unwrap()
                .to_vec(),
        ] {
            let (stream, mut peer) = UnixStream::pair().unwrap();
            stream.set_nonblocking(true).unwrap();
            peer.write_all(&reply).unwrap();
            let mut pending = PendingTrace {
                stream,
                path: PathBuf::new(),
                request: Vec::new(),
                written: 0,
                response: Vec::new(),
                started: Instant::now(),
            };
            assert!(pending.poll().is_err());
        }
        let (stream, mut peer) = UnixStream::pair().unwrap();
        stream.set_nonblocking(true).unwrap();
        let mut reply = build_ipc_header(SERVER_COMMAND_SET, SERVER_COMMAND_OK, 8)
            .unwrap()
            .to_vec();
        reply.extend_from_slice(&123u64.to_le_bytes());
        reply.extend_from_slice(b"Nettrace");
        peer.write_all(&reply).unwrap();
        let mut pending = PendingTrace {
            stream,
            path: PathBuf::new(),
            request: Vec::new(),
            written: 0,
            response: Vec::new(),
            started: Instant::now(),
        };
        assert_eq!(pending.poll().unwrap(), Some(123));
        let mut magic = [0; 8];
        pending.stream.read_exact(&mut magic).unwrap();
        assert_eq!(&magic, b"Nettrace");
        pending.started = Instant::now() - Duration::from_secs(3);
        assert!(pending.poll().is_err());
    }

    #[test]
    fn collector_rejects_reused_pid_before_discovery_or_sampling() {
        let inner = Arc::new(CollectorInner::new(
            DEFAULT_TELEMETRY_INTERVAL,
            DEFAULT_MAX_TELEMETRY_SAMPLES,
        ));
        let stop = Arc::new(AtomicBool::new(false));
        inner.state.lock().unwrap().active.insert(
            1,
            ActiveCollector {
                stop: Arc::clone(&stop),
                thread: None,
            },
        );
        collector_loop(Arc::clone(&inner), 1, std::process::id(), u64::MAX, stop);
        let state = inner.state.lock().unwrap();
        assert!(state.active.is_empty());
        let samples = &state.samples[&1].samples;
        assert_eq!(samples.len(), 1);
        assert!(samples[0].is_gap);
    }

    #[test]
    fn cancelled_or_replaced_collector_does_not_record_or_dispatch_a_gap() {
        let (sender, receiver) = std::sync::mpsc::channel();
        let subscription = crate::events::subscribe(move |event| {
            if let crate::events::Event::DebugTelemetrySampled(sample) = event
                && sample.session_id == 8904
            {
                let _ = sender.send(sample.clone());
            }
        });
        for cancelled in [false, true] {
            let inner = Arc::new(CollectorInner::new(DEFAULT_TELEMETRY_INTERVAL, 100));
            let stop = Arc::new(AtomicBool::new(cancelled));
            let current = Arc::new(AtomicBool::new(false));
            inner.state.lock().unwrap().active.insert(
                8904,
                ActiveCollector {
                    stop: if cancelled {
                        Arc::clone(&stop)
                    } else {
                        Arc::clone(&current)
                    },
                    thread: None,
                },
            );
            collector_loop(Arc::clone(&inner), 8904, std::process::id(), u64::MAX, stop);
            let state = inner.state.lock().unwrap();
            assert!(state.samples.is_empty());
            assert_eq!(state.active.len(), usize::from(!cancelled));
        }
        assert!(receiver.try_recv().is_err());
        crate::events::unsubscribe(subscription);
    }

    #[test]
    #[ignore = "release performance check"]
    fn cpu_conversion_performance() {
        let started = Instant::now();
        for tick in 1..=1_000_000 {
            let result = cpu_hundredths(std::hint::black_box(tick), 0, 1_000_000_000, 125, 3, 8);
            assert!(std::hint::black_box(result) <= 10_000);
        }
        eprintln!("1,000,000 cached CPU conversions: {:?}", started.elapsed());
        assert!(started.elapsed() < Duration::from_secs(2));
    }
}
