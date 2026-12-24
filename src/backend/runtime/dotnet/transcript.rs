//! Per-operation bounded output transcripts with chunked line/UTF-8 reassembly (#93).

use std::collections::{HashMap, VecDeque};

/// Maximum retained transcript lines per operation. Matches the 4,096-line cap
/// shown in the output panel.
pub const DEFAULT_MAX_TRANSCRIPT_LINES: usize = 4096;
/// Maximum retained transcript bytes per operation (2 MiB).
pub const DEFAULT_MAX_TRANSCRIPT_BYTES: usize = 2 * 1024 * 1024;
/// Maximum completed transcripts retained by [`TranscriptStore`].
pub const DEFAULT_MAX_COMPLETED_OPERATIONS: usize = 32;
/// Upper bound for a single assembled line so an unbroken chunk stream cannot
/// grow memory without bound.
pub const MAX_SINGLE_LINE_BYTES: usize = 16 * 1024;

/// Which child process stream produced a transcript line.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OutputStreamKind {
    Stdout,
    Stderr,
}

/// One sequenced line in an operation transcript.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TranscriptLine {
    pub seq: u64,
    pub stream: OutputStreamKind,
    pub text: String,
}

/// Immutable snapshot of an operation transcript for the foreign boundary.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OperationTranscriptSnapshot {
    pub operation_id: u64,
    pub lines: Vec<TranscriptLine>,
    pub total_lines_seen: u64,
    pub omitted_lines: u64,
    pub omitted_bytes: u64,
    pub is_truncated: bool,
    pub truncation_notice: Option<String>,
    pub final_outcome: Option<String>,
}

/// Reassembles raw stdout/stderr bytes into complete lines without corrupting
/// UTF-8 sequences or `\r\n` pairs split across process read chunks.
///
/// Use one instance per stream so concurrent fragments cannot interleave.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LineAssembler {
    pending: Vec<u8>,
}

impl LineAssembler {
    pub fn new() -> Self {
        Self::default()
    }

    /// Consumes a raw chunk and returns all lines completed by it.
    pub fn push_chunk(&mut self, chunk: &[u8]) -> Vec<String> {
        let mut lines = Vec::new();
        let mut start = 0;
        while start < chunk.len() {
            match chunk[start..].iter().position(|&byte| byte == b'\n') {
                Some(offset) => {
                    let newline = start + offset;
                    self.append_bytes(&chunk[start..newline], &mut lines);
                    self.finish_line(&mut lines);
                    start = newline + 1;
                }
                None => {
                    self.append_bytes(&chunk[start..], &mut lines);
                    break;
                }
            }
        }
        lines
    }

    /// Flushes a trailing partial line at EOF, if any bytes are buffered.
    pub fn finish(&mut self) -> Option<String> {
        if self.pending.is_empty() {
            return None;
        }
        if self.pending.last() == Some(&b'\r') {
            self.pending.pop();
        }
        let bytes = std::mem::take(&mut self.pending);
        Some(String::from_utf8_lossy(&bytes).into_owned())
    }

    fn append_bytes(&mut self, mut bytes: &[u8], lines: &mut Vec<String>) {
        while !bytes.is_empty() {
            if self.pending.len() >= MAX_SINGLE_LINE_BYTES {
                self.flush_bounded_chunk(lines);
            }
            let space = MAX_SINGLE_LINE_BYTES.saturating_sub(self.pending.len());
            if space == 0 {
                self.flush_bounded_chunk(lines);
                continue;
            }
            let take = space.min(bytes.len());
            self.pending.extend_from_slice(&bytes[..take]);
            bytes = &bytes[take..];
        }
    }

    /// Emits at most `MAX_SINGLE_LINE_BYTES` of the buffered line, holding back
    /// an incomplete trailing UTF-8 sequence for the next chunk.
    fn flush_bounded_chunk(&mut self, lines: &mut Vec<String>) {
        if self.pending.is_empty() {
            return;
        }
        let (text, consumed) = decode_complete_prefix(&self.pending);
        if consumed == 0 {
            // The buffer is arbitrarily large at this point, so this fallback
            // only applies if the data were nothing but an incomplete sequence.
            let text = String::from_utf8_lossy(&self.pending).into_owned();
            self.pending.clear();
            lines.push(text);
            return;
        }
        self.pending.drain(..consumed);
        lines.push(text);
    }

    fn finish_line(&mut self, lines: &mut Vec<String>) {
        if self.pending.last() == Some(&b'\r') {
            self.pending.pop();
        }
        let bytes = std::mem::take(&mut self.pending);
        lines.push(String::from_utf8_lossy(&bytes).into_owned());
    }
}

/// Lossily decodes all complete UTF-8 / invalid byte sequences at the front of
/// `bytes`, leaving an incomplete trailing multi-byte sequence unconsumed.
fn decode_complete_prefix(bytes: &[u8]) -> (String, usize) {
    let mut decoded = String::new();
    let mut offset = 0;
    while offset < bytes.len() {
        match std::str::from_utf8(&bytes[offset..]) {
            Ok(valid) => {
                decoded.push_str(valid);
                offset = bytes.len();
                break;
            }
            Err(error) => {
                let valid_up_to = error.valid_up_to();
                if valid_up_to > 0 {
                    if let Ok(valid) = std::str::from_utf8(&bytes[offset..offset + valid_up_to]) {
                        decoded.push_str(valid);
                    }
                    offset += valid_up_to;
                }
                match error.error_len() {
                    Some(length) => {
                        decoded.push('\u{FFFD}');
                        offset += length;
                    }
                    None => break,
                }
            }
        }
    }
    (decoded, offset)
}

/// Bounded transcript for a single tool operation.
#[derive(Debug, Clone)]
pub struct OperationTranscript {
    operation_id: u64,
    max_lines: usize,
    max_bytes: usize,
    lines: VecDeque<TranscriptLine>,
    retained_bytes: usize,
    next_seq: u64,
    total_lines_seen: u64,
    omitted_lines: u64,
    omitted_bytes: u64,
    is_truncated: bool,
    line_cap_hit: bool,
    byte_cap_hit: bool,
    truncation_notice: Option<String>,
    final_outcome: Option<String>,
}

impl OperationTranscript {
    pub fn new(operation_id: u64) -> Self {
        Self::with_limits(
            operation_id,
            DEFAULT_MAX_TRANSCRIPT_LINES,
            DEFAULT_MAX_TRANSCRIPT_BYTES,
        )
    }

    pub fn with_limits(operation_id: u64, max_lines: usize, max_bytes: usize) -> Self {
        Self {
            operation_id,
            max_lines,
            max_bytes,
            lines: VecDeque::new(),
            retained_bytes: 0,
            next_seq: 1,
            total_lines_seen: 0,
            omitted_lines: 0,
            omitted_bytes: 0,
            is_truncated: false,
            line_cap_hit: false,
            byte_cap_hit: false,
            truncation_notice: None,
            final_outcome: None,
        }
    }

    pub fn append_line(&mut self, stream: OutputStreamKind, text: String) -> TranscriptLine {
        let seq = self.next_seq;
        self.next_seq = self.next_seq.saturating_add(1);
        self.total_lines_seen = self.total_lines_seen.saturating_add(1);
        let text_len = text.len();
        let line = TranscriptLine { seq, stream, text };

        self.lines.push_back(line.clone());
        self.retained_bytes = self.retained_bytes.saturating_add(text_len);

        while self.lines.len() > self.max_lines {
            let Some(removed) = self.lines.pop_front() else {
                break;
            };
            let removed_len = removed.text.len();
            self.omitted_lines = self.omitted_lines.saturating_add(1);
            self.omitted_bytes = self.omitted_bytes.saturating_add(removed_len as u64);
            self.retained_bytes = self.retained_bytes.saturating_sub(removed_len);
            self.line_cap_hit = true;
        }

        while self.retained_bytes > self.max_bytes && self.lines.len() > 1 {
            let Some(removed) = self.lines.pop_front() else {
                break;
            };
            let removed_len = removed.text.len();
            self.omitted_lines = self.omitted_lines.saturating_add(1);
            self.omitted_bytes = self.omitted_bytes.saturating_add(removed_len as u64);
            self.retained_bytes = self.retained_bytes.saturating_sub(removed_len);
            self.byte_cap_hit = true;
        }
        // Keep the newest line even if it alone exceeds the byte budget so a
        // final outcome line is never lost.
        if self.retained_bytes > self.max_bytes && !self.lines.is_empty() {
            self.byte_cap_hit = true;
        }

        if self.line_cap_hit || self.byte_cap_hit {
            self.is_truncated = true;
            self.truncation_notice = self.build_truncation_notice();
        }
        line
    }

    pub fn set_final_outcome(&mut self, outcome: String) {
        self.final_outcome = Some(outcome);
    }

    pub fn is_truncated(&self) -> bool {
        self.is_truncated
    }

    pub fn omitted_lines(&self) -> u64 {
        self.omitted_lines
    }

    pub fn truncation_notice(&self) -> Option<&str> {
        self.truncation_notice.as_deref()
    }

    pub fn snapshot(&self) -> OperationTranscriptSnapshot {
        OperationTranscriptSnapshot {
            operation_id: self.operation_id,
            lines: self.lines.iter().cloned().collect(),
            total_lines_seen: self.total_lines_seen,
            omitted_lines: self.omitted_lines,
            omitted_bytes: self.omitted_bytes,
            is_truncated: self.is_truncated,
            truncation_notice: self.truncation_notice.clone(),
            final_outcome: self.final_outcome.clone(),
        }
    }

    fn build_truncation_notice(&self) -> Option<String> {
        let line_phrase = if self.max_lines == DEFAULT_MAX_TRANSCRIPT_LINES {
            "the 4,096-line cap".to_string()
        } else {
            format!("the {}-line cap", self.max_lines)
        };
        let byte_phrase = if self.max_bytes == DEFAULT_MAX_TRANSCRIPT_BYTES {
            "the 2 MB cap".to_string()
        } else {
            format!("the {}-byte cap", self.max_bytes)
        };
        let cap = match (self.line_cap_hit, self.byte_cap_hit) {
            (true, true) => format!("{line_phrase} and {byte_phrase}"),
            (true, false) => line_phrase,
            (false, true) => byte_phrase,
            (false, false) => return None,
        };
        Some(format!(
            "Earlier output omitted — transcript exceeded {cap}. Recent output and final outcome are kept."
        ))
    }
}

#[derive(Debug, Clone)]
struct StoredTranscript {
    transcript: OperationTranscript,
    completed: bool,
}

/// Keeps active operation transcripts indefinitely and retains a bounded FIFO
/// of completed transcripts.
#[derive(Debug, Clone)]
pub struct TranscriptStore {
    max_lines: usize,
    max_bytes: usize,
    max_completed: usize,
    entries: HashMap<u64, StoredTranscript>,
    completed_order: VecDeque<u64>,
}

impl Default for TranscriptStore {
    fn default() -> Self {
        Self::new()
    }
}

impl TranscriptStore {
    pub fn new() -> Self {
        Self::with_limits(
            DEFAULT_MAX_TRANSCRIPT_LINES,
            DEFAULT_MAX_TRANSCRIPT_BYTES,
            DEFAULT_MAX_COMPLETED_OPERATIONS,
        )
    }

    pub fn with_limits(max_lines: usize, max_bytes: usize, max_completed: usize) -> Self {
        Self {
            max_lines,
            max_bytes,
            max_completed,
            entries: HashMap::new(),
            completed_order: VecDeque::new(),
        }
    }

    pub fn create_operation(&mut self, operation_id: u64) {
        if let Some(existing) = self.entries.remove(&operation_id) {
            if existing.completed {
                self.completed_order.retain(|&id| id != operation_id);
            }
        }
        self.entries.insert(
            operation_id,
            StoredTranscript {
                transcript: OperationTranscript::with_limits(
                    operation_id,
                    self.max_lines,
                    self.max_bytes,
                ),
                completed: false,
            },
        );
    }

    /// Appends a line and returns `(line, is_truncated, omitted_lines, notice)`
    /// so callers can update UI state without cloning a full snapshot.
    pub fn append_line(
        &mut self,
        operation_id: u64,
        stream: OutputStreamKind,
        text: String,
    ) -> Option<(TranscriptLine, bool, u64, Option<String>)> {
        let entry = self.entries.get_mut(&operation_id)?;
        let line = entry.transcript.append_line(stream, text);
        Some((
            line,
            entry.transcript.is_truncated(),
            entry.transcript.omitted_lines(),
            entry.transcript.truncation_notice().map(str::to_string),
        ))
    }

    pub fn mark_completed(&mut self, operation_id: u64, final_outcome: String) {
        let Some(entry) = self.entries.get_mut(&operation_id) else {
            return;
        };
        entry.transcript.set_final_outcome(final_outcome);
        if !entry.completed {
            entry.completed = true;
            self.completed_order.push_back(operation_id);
        }
        self.evict_completed();
    }

    pub fn snapshot(&self, operation_id: u64) -> Option<OperationTranscriptSnapshot> {
        self.entries
            .get(&operation_id)
            .map(|entry| entry.transcript.snapshot())
    }

    pub fn operation_ids(&self) -> Vec<u64> {
        let mut ids: Vec<u64> = self.entries.keys().copied().collect();
        ids.sort_unstable();
        ids
    }

    pub fn remove_operation(&mut self, operation_id: u64) {
        self.entries.remove(&operation_id);
        self.completed_order.retain(|&id| id != operation_id);
    }

    fn evict_completed(&mut self) {
        while self.completed_order.len() > self.max_completed {
            let Some(oldest) = self.completed_order.pop_front() else {
                break;
            };
            self.entries.remove(&oldest);
        }
    }
}
