//! Batched Debug Console and Diagnostic Tools timeline delivery (#858).
//!
//! High-volume output is coalesced before crossing the UniFFI boundary:
//! burst entries flush when 256 entries accumulate or after 50 ms, while
//! control timeline events flush any pending output batches first and then
//! dispatch immediately as a single-entry batch.

use std::cell::Cell;
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Condvar, LazyLock, Mutex, Weak};
use std::thread;
use std::time::{Duration, Instant};

use super::events_timeline::EventsTimelineStore;
use super::inspection::DebugConsoleStore;
use super::lock;
use super::model::{
    DebugConsoleBatchAppended, DebugConsoleCategory, DebugConsoleEntry,
    DebugTimelineBatchAppended, DiagnosticEventCategory, DiagnosticTimelineEvent,
};

/// Output batches flush at most this many milliseconds after the first pending
/// entry. Owner confirmation of the 50 ms / 256-entry limits is still pending.
pub const DEBUG_OUTPUT_FLUSH_INTERVAL_MS: u64 = 50;
/// Output batches flush immediately when either stream reaches this size.
pub const DEBUG_OUTPUT_FLUSH_MAX_ENTRIES: usize = 256;

static ACTIVE_BATCHERS: LazyLock<Mutex<Vec<Weak<BatcherInner>>>> =
    LazyLock::new(|| Mutex::new(Vec::new()));

thread_local! {
    static IN_DRAINER: Cell<bool> = const { Cell::new(false) };
}

struct DrainerGuard {
    shared: Arc<BatcherShared>,
}

impl Drop for DrainerGuard {
    fn drop(&mut self) {
        IN_DRAINER.with(|flag| flag.set(false));
        let mut state = lock(&self.shared.state);
        state.draining = false;
        self.shared.cv.notify_all();
    }
}

#[derive(Debug, Default)]
struct PendingSession {
    console: Vec<DebugConsoleEntry>,
    timeline: Vec<DiagnosticTimelineEvent>,
}

enum OutboundBatch {
    Console(DebugConsoleBatchAppended),
    Timeline(DebugTimelineBatchAppended),
}

impl OutboundBatch {
    fn session_id(&self) -> u64 {
        match self {
            Self::Console(batch) => batch.session_id,
            Self::Timeline(batch) => batch.session_id,
        }
    }

    fn dispatch(self) {
        match self {
            Self::Console(batch) => {
                crate::events::dispatch(batch);
            }
            Self::Timeline(batch) => {
                crate::events::dispatch(batch);
            }
        }
    }
}

#[derive(Default)]
struct BatchState {
    sessions: HashMap<u64, PendingSession>,
    deadline: Option<Instant>,
    cleared_console_seq: HashMap<u64, u64>,
    evicted_sessions: HashSet<u64>,
    outbound: VecDeque<OutboundBatch>,
    draining: bool,
    closed: bool,
}

struct BatcherShared {
    state: Mutex<BatchState>,
    cv: Condvar,
}

struct BatcherInner {
    shared: Arc<BatcherShared>,
    /// Serializes preparation and enqueueing of batch events. Never held while
    /// dispatching to listeners, so reentrant callbacks can safely call back in.
    build_lock: Mutex<()>,
    console_store: Arc<Mutex<DebugConsoleStore>>,
    timeline_store: Arc<Mutex<EventsTimelineStore>>,
}

impl Drop for BatcherInner {
    fn drop(&mut self) {
        let mut state = lock(&self.shared.state);
        state.closed = true;
        state.deadline = None;
        self.shared.cv.notify_all();
    }
}

#[derive(Clone)]
pub(crate) struct DebugOutputBatcher {
    inner: Arc<BatcherInner>,
}

fn is_burst_console_category(category: DebugConsoleCategory) -> bool {
    matches!(
        category,
        DebugConsoleCategory::Stdout
            | DebugConsoleCategory::Stderr
            | DebugConsoleCategory::DebugWrite
    )
}

fn is_burst_timeline_category(category: DiagnosticEventCategory) -> bool {
    matches!(category, DiagnosticEventCategory::Output)
}

impl BatcherInner {
    fn take_pending_all(&self) -> Vec<(u64, PendingSession)> {
        let mut state = lock(&self.shared.state);
        let sessions = std::mem::take(&mut state.sessions);
        state.deadline = None;
        self.shared.cv.notify_all();
        let mut ordered: Vec<(u64, PendingSession)> = sessions.into_iter().collect();
        ordered.sort_by_key(|(session_id, _)| *session_id);
        ordered
    }

    fn take_pending_session(&self, session_id: u64) -> Vec<(u64, PendingSession)> {
        let mut state = lock(&self.shared.state);
        let pending = state
            .sessions
            .remove(&session_id)
            .map(|session| vec![(session_id, session)])
            .unwrap_or_default();
        if state.sessions.is_empty() {
            state.deadline = None;
            self.shared.cv.notify_all();
        }
        pending
    }

    fn build_pending_batches(&self, pending: Vec<(u64, PendingSession)>) -> Vec<OutboundBatch> {
        let (cleared, evicted): (HashMap<u64, u64>, HashSet<u64>) = {
            let state = lock(&self.shared.state);
            (
                state.cleared_console_seq.clone(),
                state.evicted_sessions.clone(),
            )
        };
        let mut batches = Vec::new();
        for (session_id, mut session) in pending {
            if evicted.contains(&session_id) {
                continue;
            }
            let cleared_seq = cleared.get(&session_id).copied().unwrap_or(0);
            let oldest_seq = lock(&self.console_store).oldest_seq(session_id);
            session.console.retain(|entry| {
                entry.seq != 0
                    && entry.seq > cleared_seq
                    && oldest_seq.is_none_or(|oldest| entry.seq >= oldest)
            });
            session.timeline.retain(|event| event.id != 0);
            if !session.console.is_empty() {
                let evicted_count = lock(&self.console_store).evicted_count(session_id);
                let entries = std::mem::take(&mut session.console);
                batches.push(OutboundBatch::Console(DebugConsoleBatchAppended {
                    session_id,
                    entries,
                    evicted_count,
                }));
            }
            if !session.timeline.is_empty() {
                let (evicted_count, output_evicted_count) = {
                    let store = lock(&self.timeline_store);
                    (
                        store.session_evicted_count(session_id),
                        store.session_output_evicted_count(session_id),
                    )
                };
                let entries = std::mem::take(&mut session.timeline);
                batches.push(OutboundBatch::Timeline(DebugTimelineBatchAppended {
                    session_id,
                    entries,
                    evicted_count,
                    output_evicted_count,
                }));
            }
        }
        batches
    }

    fn enqueue_outbound(&self, batches: Vec<OutboundBatch>) {
        if batches.is_empty() {
            return;
        }
        let mut state = lock(&self.shared.state);
        if state.closed {
            return;
        }
        state.outbound.extend(batches);
        self.shared.cv.notify_all();
    }

    fn flush_all(&self) {
        let build = lock(&self.build_lock);
        let pending = self.take_pending_all();
        let batches = self.build_pending_batches(pending);
        self.enqueue_outbound(batches);
        drop(build);
        self.drain_outbound_wait();
    }

    fn flush_session(&self, session_id: u64) {
        let build = lock(&self.build_lock);
        let pending = self.take_pending_session(session_id);
        let batches = self.build_pending_batches(pending);
        self.enqueue_outbound(batches);
        drop(build);
        self.drain_outbound_wait();
    }

    fn drain_outbound_wait(&self) {
        if IN_DRAINER.with(|flag| flag.get()) {
            // Reentrant calls from a listener only enqueue; the active drainer
            // delivers newly queued batches in order after the callback returns.
            return;
        }
        loop {
            let mut state = lock(&self.shared.state);
            if state.draining {
                state = self
                    .shared
                    .cv
                    .wait(state)
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                continue;
            }
            if state.outbound.is_empty() {
                return;
            }
            state.draining = true;
            drop(state);
            IN_DRAINER.with(|flag| flag.set(true));
            let guard = DrainerGuard {
                shared: Arc::clone(&self.shared),
            };
            loop {
                let batch = {
                    let mut state = lock(&self.shared.state);
                    if state.closed {
                        state.outbound.clear();
                        None
                    } else {
                        let batch = state.outbound.pop_front();
                        batch.filter(|batch| {
                            !state.evicted_sessions.contains(&batch.session_id())
                        })
                    }
                };
                let Some(batch) = batch else {
                    break;
                };
                batch.dispatch();
            }
            drop(guard);
        }
    }

    fn dispatch_appended_console_batch(&self, session_id: u64, entries: Vec<DebugConsoleEntry>) {
        if entries.is_empty() {
            return;
        }
        let build = lock(&self.build_lock);
        let pending = self.take_pending_all();
        let mut batches = self.build_pending_batches(pending);
        let (cleared_seq, evicted, oldest_seq) = {
            let state = lock(&self.shared.state);
            (
                state.cleared_console_seq.get(&session_id).copied().unwrap_or(0),
                state.evicted_sessions.contains(&session_id),
                lock(&self.console_store).oldest_seq(session_id),
            )
        };
        if !evicted {
            let entries: Vec<DebugConsoleEntry> = entries
                .into_iter()
                .filter(|entry| {
                    entry.seq != 0
                        && entry.seq > cleared_seq
                        && oldest_seq.is_none_or(|oldest| entry.seq >= oldest)
                })
                .collect();
            if !entries.is_empty() {
                let evicted_count = lock(&self.console_store).evicted_count(session_id);
                batches.push(OutboundBatch::Console(DebugConsoleBatchAppended {
                    session_id,
                    entries,
                    evicted_count,
                }));
            }
        }
        self.enqueue_outbound(batches);
        drop(build);
        self.drain_outbound_wait();
    }

    fn dispatch_immediate_console(&self, entry: DebugConsoleEntry) {
        if entry.seq == 0 {
            return;
        }
        let build = lock(&self.build_lock);
        let pending = self.take_pending_all();
        let mut batches = self.build_pending_batches(pending);
        let (cleared_seq, evicted) = {
            let state = lock(&self.shared.state);
            (
                state
                    .cleared_console_seq
                    .get(&entry.session_id)
                    .copied()
                    .unwrap_or(0),
                state.evicted_sessions.contains(&entry.session_id),
            )
        };
        if !evicted && entry.seq > cleared_seq {
            let evicted_count = lock(&self.console_store).evicted_count(entry.session_id);
            batches.push(OutboundBatch::Console(DebugConsoleBatchAppended {
                session_id: entry.session_id,
                entries: vec![entry],
                evicted_count,
            }));
        }
        self.enqueue_outbound(batches);
        drop(build);
        self.drain_outbound_wait();
    }

    fn dispatch_immediate_timeline(&self, event: DiagnosticTimelineEvent) {
        if event.id == 0 {
            return;
        }
        let build = lock(&self.build_lock);
        let pending = self.take_pending_all();
        let mut batches = self.build_pending_batches(pending);
        let evicted = lock(&self.shared.state)
            .evicted_sessions
            .contains(&event.session_id);
        if !evicted {
            let (evicted_count, output_evicted_count) = {
                let store = lock(&self.timeline_store);
                (
                    store.session_evicted_count(event.session_id),
                    store.session_output_evicted_count(event.session_id),
                )
            };
            batches.push(OutboundBatch::Timeline(DebugTimelineBatchAppended {
                session_id: event.session_id,
                entries: vec![event],
                evicted_count,
                output_evicted_count,
            }));
        }
        self.enqueue_outbound(batches);
        drop(build);
        self.drain_outbound_wait();
    }
}

impl DebugOutputBatcher {
    pub(crate) fn new(
        console_store: Arc<Mutex<DebugConsoleStore>>,
        timeline_store: Arc<Mutex<EventsTimelineStore>>,
    ) -> Self {
        let shared = Arc::new(BatcherShared {
            state: Mutex::new(BatchState::default()),
            cv: Condvar::new(),
        });
        let inner = Arc::new(BatcherInner {
            shared: Arc::clone(&shared),
            build_lock: Mutex::new(()),
            console_store,
            timeline_store,
        });
        {
            let mut registry = lock(&ACTIVE_BATCHERS);
            registry.retain(|weak| weak.strong_count() > 0);
            registry.push(Arc::downgrade(&inner));
        }
        let weak = Arc::downgrade(&inner);
        let timer_thread = thread::Builder::new()
            .name("mink-debug-batches".to_string())
            .spawn(move || timer_loop(weak, shared));
        let _ = timer_thread;
        Self { inner }
    }

    /// Appends a console entry to the session store and queues its batch event.
    pub(crate) fn append_console(&self, entry: DebugConsoleEntry) -> DebugConsoleEntry {
        let entry = {
            let mut store = lock(&self.inner.console_store);
            store.append(entry)
        };
        // Sequence 0 means a released/evicted session refused the write (#860).
        if entry.seq == 0 {
            return entry;
        }
        let burst = is_burst_console_category(entry.category);
        if !burst {
            self.inner.dispatch_immediate_console(entry.clone());
            return entry;
        }
        let should_flush = {
            let mut state = lock(&self.inner.shared.state);
            if state.evicted_sessions.contains(&entry.session_id) {
                return entry;
            }
            let pending = state.sessions.entry(entry.session_id).or_default();
            pending.console.push(entry.clone());
            let should_flush = pending.console.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES
                || pending.timeline.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES;
            if state.deadline.is_none() {
                state.deadline = Some(
                    Instant::now() + Duration::from_millis(DEBUG_OUTPUT_FLUSH_INTERVAL_MS),
                );
            }
            self.inner.shared.cv.notify_all();
            should_flush
        };
        if should_flush {
            self.inner.flush_session(entry.session_id);
        }
        entry
    }

    /// Queues console entries that were already appended to the store (for
    /// example Immediate Window input/output/error rows).
    pub(crate) fn dispatch_appended_console_entries(
        &self,
        session_id: u64,
        entries: Vec<DebugConsoleEntry>,
    ) {
        self.inner
            .dispatch_appended_console_batch(session_id, entries);
    }

    /// Records a timeline event and queues its batch event. Output category
    /// events are batched; control categories flush pending output batches and
    /// dispatch immediately.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn record_timeline_event(
        &self,
        session_id: u64,
        category: DiagnosticEventCategory,
        title: impl Into<String>,
        detail: impl Into<String>,
        source_file: Option<String>,
        source_line: Option<u32>,
        snapshot_id: Option<u64>,
        elapsed_ms: Option<u64>,
    ) -> DiagnosticTimelineEvent {
        self.record_stop_timeline_event(
            session_id,
            category,
            title,
            detail,
            source_file,
            source_line,
            snapshot_id,
            elapsed_ms,
            None,
            None,
        )
    }

    /// [`Self::record_timeline_event`] for the event of one debugger stop.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn record_stop_timeline_event(
        &self,
        session_id: u64,
        category: DiagnosticEventCategory,
        title: impl Into<String>,
        detail: impl Into<String>,
        source_file: Option<String>,
        source_line: Option<u32>,
        snapshot_id: Option<u64>,
        elapsed_ms: Option<u64>,
        stop_generation: Option<u64>,
        thread_id: Option<i64>,
    ) -> DiagnosticTimelineEvent {
        self.record_and_queue(
            session_id,
            category,
            title,
            detail,
            source_file,
            source_line,
            snapshot_id,
            elapsed_ms,
            None,
            stop_generation,
            thread_id,
        )
    }

    pub(crate) fn record_memory_snapshot_event(
        &self,
        session_id: u64,
        title: String,
        detail: String,
        memory_snapshot_id: Option<u64>,
    ) -> DiagnosticTimelineEvent {
        self.record_and_queue(
            session_id,
            DiagnosticEventCategory::MemorySnapshot,
            title,
            detail,
            None,
            None,
            None,
            None,
            memory_snapshot_id,
            None,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn record_and_queue(
        &self,
        session_id: u64,
        category: DiagnosticEventCategory,
        title: impl Into<String>,
        detail: impl Into<String>,
        source_file: Option<String>,
        source_line: Option<u32>,
        snapshot_id: Option<u64>,
        elapsed_ms: Option<u64>,
        memory_snapshot_id: Option<u64>,
        stop_generation: Option<u64>,
        thread_id: Option<i64>,
    ) -> DiagnosticTimelineEvent {
        let event = {
            let mut store = lock(&self.inner.timeline_store);
            let mut event = store.record_stop_event(
                session_id,
                super::history::now_ms(),
                category,
                title,
                detail,
                source_file,
                source_line,
                snapshot_id,
                elapsed_ms,
                stop_generation,
                thread_id,
            );
            // Linked under the same lock, so a query never sees it unlinked.
            if let Some(snapshot_id) = memory_snapshot_id {
                store.link_memory_snapshot(session_id, event.id, snapshot_id);
                event.memory_snapshot_id = memory_snapshot_id;
            }
            event
        };
        // Event ID 0 means a released/evicted session refused the write (#860).
        if event.id == 0 {
            return event;
        }
        if !is_burst_timeline_category(category) {
            self.inner.dispatch_immediate_timeline(event.clone());
            return event;
        }
        let should_flush = {
            let mut state = lock(&self.inner.shared.state);
            if state.evicted_sessions.contains(&session_id) {
                return event;
            }
            let pending = state.sessions.entry(session_id).or_default();
            pending.timeline.push(event.clone());
            let should_flush = pending.console.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES
                || pending.timeline.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES;
            if state.deadline.is_none() {
                state.deadline = Some(
                    Instant::now() + Duration::from_millis(DEBUG_OUTPUT_FLUSH_INTERVAL_MS),
                );
            }
            self.inner.shared.cv.notify_all();
            should_flush
        };
        if should_flush {
            self.inner.flush_session(session_id);
        }
        event
    }

    /// Records the "Debug session started" event at the session origin, so its
    /// relative time is zero.
    pub(crate) fn record_session_start(&self, session_id: u64, origin_ms: u64, detail: String) {
        let event = lock(&self.inner.timeline_store).record_event(
            session_id,
            origin_ms,
            DiagnosticEventCategory::Lifecycle,
            "Debug session started",
            detail,
        );
        self.inner.dispatch_immediate_timeline(event);
    }

    /// Clears the console store and filters any queued batch. Returns the last
    /// cleared console sequence number so late batches can be ignored.
    pub(crate) fn clear_console(&self, session_id: u64) -> u64 {
        let build = lock(&self.inner.build_lock);
        let cleared_seq = {
            let mut store = lock(&self.inner.console_store);
            store.clear(session_id)
        };
        let mut state = lock(&self.inner.shared.state);
        if !state.evicted_sessions.contains(&session_id) {
            state
                .cleared_console_seq
                .insert(session_id, cleared_seq);
            if let Some(pending) = state.sessions.get_mut(&session_id) {
                pending.console.retain(|entry| entry.seq > cleared_seq);
                if pending.console.is_empty() && pending.timeline.is_empty() {
                    state.sessions.remove(&session_id);
                }
            }
            if state.sessions.is_empty() {
                state.deadline = None;
            }
            self.inner.shared.cv.notify_all();
        }
        drop(state);
        drop(build);
        cleared_seq
    }

    /// Drops pending/outbound batches and clear tracking for an evicted session
    /// (#860) so late entries from the released session are never delivered.
    pub(crate) fn evict_session(&self, session_id: u64) {
        let build = lock(&self.inner.build_lock);
        let mut state = lock(&self.inner.shared.state);
        state.evicted_sessions.insert(session_id);
        state.sessions.remove(&session_id);
        state.cleared_console_seq.remove(&session_id);
        state
            .outbound
            .retain(|batch| batch.session_id() != session_id);
        if state.sessions.is_empty() {
            state.deadline = None;
        }
        self.inner.shared.cv.notify_all();
        drop(state);
        drop(build);
    }

    pub(crate) fn flush_all(&self) {
        self.inner.flush_all();
    }
}

fn timer_loop(weak: Weak<BatcherInner>, shared: Arc<BatcherShared>) {
    let mut state = lock(&shared.state);
    loop {
        if state.closed {
            return;
        }
        let Some(deadline) = state.deadline else {
            state = shared
                .cv
                .wait(state)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            continue;
        };
        let now = Instant::now();
        if now >= deadline {
            drop(state);
            if let Some(inner) = weak.upgrade() {
                inner.flush_all();
            }
            state = lock(&shared.state);
            continue;
        }
        let wait = deadline.saturating_duration_since(now);
        let (guard, _) = shared
            .cv
            .wait_timeout(state, wait)
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        state = guard;
    }
}

/// Flush pending output batches before a control debug event is delivered to
/// listeners, preserving console/timeline order around stops, exceptions,
/// breakpoint updates, and terminal session updates.
pub(crate) fn flush_before_control_event(event: &crate::events::Event) {
    let control = matches!(
        event,
        crate::events::Event::DebugSessionUpdated(_)
            | crate::events::Event::DebugExceptionPaused(_)
            | crate::events::Event::DebugBreakpointsUpdated(_)
            | crate::events::Event::DebugWebLaunchUpdated(_)
    );
    if !control {
        return;
    }
    let batchers: Vec<Arc<BatcherInner>> = {
        let mut registry = lock(&ACTIVE_BATCHERS);
        registry.retain(|weak| weak.strong_count() > 0);
        registry.iter().filter_map(Weak::upgrade).collect()
    };
    for inner in batchers {
        inner.flush_all();
    }
}

#[cfg(test)]
pub(crate) fn debug_test_lock() -> std::sync::MutexGuard<'static, ()> {
    static LOCK: std::sync::OnceLock<Mutex<()>> = std::sync::OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::debug::model::{
        BreakpointUpdateEvent, DebugConsoleBatchAppended, DebugTimelineBatchAppended,
    };
    use crate::events::{Event, subscribe, unsubscribe};
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

    static NEXT_SESSION: AtomicU64 = AtomicU64::new(800_000);

    fn lock_tests() -> std::sync::MutexGuard<'static, ()> {
        debug_test_lock()
    }

    fn next_session() -> u64 {
        NEXT_SESSION.fetch_add(1, Ordering::Relaxed)
    }

    fn console_entry(
        session_id: u64,
        category: DebugConsoleCategory,
        message: &str,
    ) -> DebugConsoleEntry {
        DebugConsoleEntry {
            session_id,
            seq: 0,
            timestamp_ms: 1_000,
            category,
            message: message.to_string(),
            variables_reference: 0,
            has_children: false,
            type_name: None,
        }
    }

    fn wait_until(timeout: Duration, mut predicate: impl FnMut() -> bool) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if predicate() {
                return;
            }
            thread::sleep(Duration::from_millis(5));
        }
        assert!(predicate(), "timed out waiting for condition");
    }

    fn console_batches(events: &[Event], session_id: u64) -> Vec<DebugConsoleBatchAppended> {
        events
            .iter()
            .filter_map(|event| match event {
                Event::DebugConsoleBatchAppended(batch) if batch.session_id == session_id => {
                    Some(batch.clone())
                }
                _ => None,
            })
            .collect()
    }

    fn timeline_batches(events: &[Event], session_id: u64) -> Vec<DebugTimelineBatchAppended> {
        events
            .iter()
            .filter_map(|event| match event {
                Event::DebugTimelineBatchAppended(batch) if batch.session_id == session_id => {
                    Some(batch.clone())
                }
                _ => None,
            })
            .collect()
    }

    #[test]
    fn output_batches_flush_after_interval_and_keep_entries_ordered() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::new()));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            captured
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        let session = next_session();

        let first = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "line one",
        ));
        let second = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "line two",
        ));
        let timeline_event = batcher.record_timeline_event(
            session,
            DiagnosticEventCategory::Output,
            "Output",
            "line two",
            None,
            None,
            None,
            None,
        );
        assert_eq!(
            lock(&timeline).query(session, None, None, None).events,
            vec![timeline_event.clone()]
        );
        assert!(console_batches(&events.lock().unwrap(), session).is_empty());
        wait_until(Duration::from_millis(300), || {
            let events = events.lock().unwrap();
            !console_batches(&events, session).is_empty()
                && !timeline_batches(&events, session).is_empty()
        });
        let captured = events.lock().unwrap();
        let batches = console_batches(&captured, session);
        assert_eq!(batches.len(), 1);
        assert_eq!(batches[0].entries, vec![first, second]);
        assert_eq!(batches[0].evicted_count, 0);
        let timeline_batches = timeline_batches(&captured, session);
        assert_eq!(timeline_batches.len(), 1);
        assert_eq!(timeline_batches[0].entries, vec![timeline_event]);
        assert_eq!(timeline_batches[0].evicted_count, 0);
        unsubscribe(subscription);
    }

    #[test]
    fn output_batches_flush_at_256_entries_without_waiting_for_timer() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::new()));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            captured
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        let session = next_session();

        for index in 0..DEBUG_OUTPUT_FLUSH_MAX_ENTRIES {
            let _ = batcher.append_console(console_entry(
                session,
                DebugConsoleCategory::Stdout,
                &format!("line {index}"),
            ));
        }
        let captured = events.lock().unwrap();
        let batches = console_batches(&captured, session);
        let entries: Vec<&DebugConsoleEntry> =
            batches.iter().flat_map(|batch| batch.entries.iter()).collect();
        assert_eq!(entries.len(), DEBUG_OUTPUT_FLUSH_MAX_ENTRIES);
        assert!(
            batches
                .iter()
                .all(|batch| batch.entries.len() <= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES)
        );
        assert!(
            entries
                .windows(2)
                .all(|pair| pair[0].seq + 1 == pair[1].seq)
        );
        unsubscribe(subscription);
    }

    #[test]
    fn control_events_flush_pending_output_batches_first() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::new()));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            captured
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        let session = next_session();

        let c1 = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "before stop 1",
        ));
        let _ = batcher.record_timeline_event(
            session,
            DiagnosticEventCategory::Output,
            "Output",
            "before stop 1",
            None,
            None,
            None,
            None,
        );
        let c2 = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "before stop 2",
        ));
        crate::events::dispatch(BreakpointUpdateEvent {
            workspace_path: "workspace".to_string(),
            session_id: Some(session),
            breakpoints: Vec::new(),
            bindings: Vec::new(),
            warning_message: None,
        });
        let captured = events.lock().unwrap();
        let console_index = captured
            .iter()
            .position(|event| {
                matches!(event, Event::DebugConsoleBatchAppended(batch) if batch.session_id == session)
            })
            .expect("console batch flushed");
        let timeline_index = captured
            .iter()
            .position(|event| {
                matches!(event, Event::DebugTimelineBatchAppended(batch) if batch.session_id == session)
            })
            .expect("timeline batch flushed");
        let control_index = captured
            .iter()
            .position(|event| matches!(event, Event::DebugBreakpointsUpdated(_)))
            .expect("control event");
        assert!(console_index < control_index);
        assert!(timeline_index < control_index);
        assert_eq!(console_batches(&captured, session)[0].entries, vec![c1, c2]);
        unsubscribe(subscription);
    }

    #[test]
    fn control_timeline_event_flushes_pending_output_then_publishes_itself() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::new()));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            captured
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        let session = next_session();

        let _ = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "output before stop",
        ));
        let stop_event = batcher.record_timeline_event(
            session,
            DiagnosticEventCategory::Breakpoint,
            "Breakpoint hit",
            "Paused",
            None,
            None,
            None,
            Some(10),
        );
        let captured = events.lock().unwrap();
        let console_index = captured
            .iter()
            .position(|event| {
                matches!(event, Event::DebugConsoleBatchAppended(batch) if batch.session_id == session)
            })
            .expect("console batch");
        let stop_index = captured
            .iter()
            .position(|event| {
                matches!(event, Event::DebugTimelineBatchAppended(batch) if batch.session_id == session && batch.entries.contains(&stop_event))
            })
            .expect("stop timeline batch");
        assert!(console_index < stop_index);
        unsubscribe(subscription);
    }

    #[test]
    fn output_batches_are_partitioned_per_session_and_clear_filters_pending() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::with_capacity(2)));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            captured
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        let first_session = next_session();
        let second_session = next_session();

        let a1 = batcher.append_console(console_entry(
            first_session,
            DebugConsoleCategory::Stdout,
            "a1",
        ));
        let b1 = batcher.append_console(console_entry(
            second_session,
            DebugConsoleCategory::Stdout,
            "b1",
        ));
        let a2 = batcher.append_console(console_entry(
            first_session,
            DebugConsoleCategory::Stdout,
            "a2",
        ));
        let a3 = batcher.append_console(console_entry(
            first_session,
            DebugConsoleCategory::Stdout,
            "a3",
        ));
        let queried = lock(&console).query(first_session, None, None);
        assert_eq!(
            queried.iter().map(|entry| entry.message.as_str()).collect::<Vec<_>>(),
            vec!["a2", "a3"]
        );
        assert_eq!(lock(&console).evicted_count(first_session), 1);
        batcher.flush_all();
        let captured = events.lock().unwrap();
        let first_batches = console_batches(&captured, first_session);
        assert_eq!(first_batches.len(), 1);
        assert_eq!(
            first_batches[0].entries,
            vec![a2.clone(), a3.clone()]
        );
        assert_eq!(first_batches[0].evicted_count, 1);
        let second_batches = console_batches(&captured, second_session);
        assert_eq!(second_batches.len(), 1);
        assert_eq!(second_batches[0].entries, vec![b1]);
        drop(captured);

        let event_count_before_clear = events.lock().unwrap().len();
        let cleared_seq = batcher.clear_console(first_session);
        assert_eq!(cleared_seq, a3.seq);
        assert!(lock(&console).query(first_session, None, None).is_empty());
        batcher.flush_all();
        let new_entry = batcher.append_console(console_entry(
            first_session,
            DebugConsoleCategory::Stdout,
            "after clear",
        ));
        assert_eq!(new_entry.seq, a3.seq + 1);
        batcher.flush_all();
        let captured = events.lock().unwrap();
        let after_clear = &captured[event_count_before_clear..];
        let batches = console_batches(after_clear, first_session);
        assert_eq!(batches.len(), 1, "cleared batch must not be dispatched");
        assert_eq!(batches[0].entries, vec![new_entry]);
        assert!(
            batches
                .iter()
                .all(|batch| batch.entries.iter().all(|entry| entry.seq > cleared_seq))
        );
        let _ = a1;
        unsubscribe(subscription);
    }

    #[test]
    fn timeline_output_budget_does_not_evict_important_events() {
        let mut store = EventsTimelineStore::with_budgets(2, 2);
        store.start_session(1, 1_000);
        store.record_event(
            1,
            1_000,
            DiagnosticEventCategory::Breakpoint,
            "Breakpoint hit",
            "Paused",
        );
        for index in 0..3 {
            store.record_event(
                1,
                1_100 + index,
                DiagnosticEventCategory::Output,
                "Output",
                format!("line {index}"),
            );
        }
        store.record_event(
            1,
            1_200,
            DiagnosticEventCategory::Exception,
            "Exception thrown",
            "Boom",
        );
        let result = store.query(1, None, None, None);
        let categories: Vec<DiagnosticEventCategory> =
            result.events.iter().map(|event| event.category).collect();
        assert_eq!(
            categories,
            vec![
                DiagnosticEventCategory::Breakpoint,
                DiagnosticEventCategory::Output,
                DiagnosticEventCategory::Output,
                DiagnosticEventCategory::Exception,
            ]
        );
        let details: Vec<&str> = result
            .events
            .iter()
            .filter(|event| event.category == DiagnosticEventCategory::Output)
            .map(|event| event.detail.as_str())
            .collect();
        assert_eq!(details, vec!["line 1", "line 2"]);
        assert_eq!(result.evicted_count, 1);
        assert_eq!(store.output_capacity(), 2);
        assert_eq!(store.important_capacity(), 2);
    }

    #[test]
    fn listener_can_reenter_batcher_without_deadlock() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::new()));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let session = next_session();
        let reentered = Arc::new(AtomicBool::new(false));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let events_cb = Arc::clone(&events);
        let reentered_cb = Arc::clone(&reentered);
        let batcher_cb = batcher.clone();
        let subscription = subscribe(move |event| {
            events_cb
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
            if let Event::DebugConsoleBatchAppended(batch) = event
                && batch.session_id == session
                && !reentered_cb.swap(true, Ordering::SeqCst)
            {
                // Listener callback into Rust: append burst + immediate console
                // entries and dispatch a control event that flushes batches.
                let _ = batcher_cb.append_console(console_entry(
                    session,
                    DebugConsoleCategory::Stdout,
                    "reentrant burst",
                ));
                let _ = batcher_cb.append_console(console_entry(
                    session,
                    DebugConsoleCategory::Pause,
                    "reentrant control line",
                ));
                crate::events::dispatch(BreakpointUpdateEvent {
                    workspace_path: "workspace".to_string(),
                    session_id: Some(session),
                    breakpoints: Vec::new(),
                    bindings: Vec::new(),
                    warning_message: None,
                });
            }
        });
        let _ = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "initial batch line",
        ));
        batcher.flush_all();
        wait_until(Duration::from_secs(2), || {
            let events = events.lock().unwrap();
            events.iter().any(|event| {
                matches!(event, Event::DebugConsoleBatchAppended(batch) if batch.session_id == session && batch.entries.iter().any(|entry| entry.message == "reentrant control line"))
            })
        });
        let captured = events.lock().unwrap();
        let messages: Vec<String> = console_batches(&captured, session)
            .into_iter()
            .flat_map(|batch| batch.entries.into_iter().map(|entry| entry.message))
            .collect();
        assert!(messages.contains(&"initial batch line".to_string()));
        assert!(messages.contains(&"reentrant burst".to_string()));
        assert!(messages.contains(&"reentrant control line".to_string()));
        assert!(
            captured
                .iter()
                .any(|event| matches!(event, Event::DebugBreakpointsUpdated(_)))
        );
        unsubscribe(subscription);
    }

    #[test]
    fn released_session_writes_are_not_queued_and_eviction_drops_pending_state() {
        let _guard = lock_tests();
        let console = Arc::new(Mutex::new(DebugConsoleStore::new()));
        let timeline = Arc::new(Mutex::new(EventsTimelineStore::default()));
        let batcher = DebugOutputBatcher::new(Arc::clone(&console), Arc::clone(&timeline));
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            captured
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
        });
        let session = next_session();

        // Pending output + clear tracking must be dropped when evicted.
        let pending_console = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "pending console",
        ));
        let pending_timeline = batcher.record_timeline_event(
            session,
            DiagnosticEventCategory::Output,
            "Output",
            "pending timeline",
            None,
            None,
            None,
            None,
        );
        assert!(pending_console.seq > 0);
        assert!(pending_timeline.id > 0);
        lock(&console).evict_session(session);
        lock(&timeline).evict_session(session);
        batcher.evict_session(session);

        // Late writes from the released session return seq 0 / id 0 and are
        // neither queued nor dispatched.
        let late_console = batcher.append_console(console_entry(
            session,
            DebugConsoleCategory::Stdout,
            "late console",
        ));
        let late_timeline = batcher.record_timeline_event(
            session,
            DiagnosticEventCategory::Output,
            "Output",
            "late timeline",
            None,
            None,
            None,
            None,
        );
        let late_control = batcher.record_timeline_event(
            session,
            DiagnosticEventCategory::Lifecycle,
            "Lifecycle",
            "late control",
            None,
            None,
            None,
            None,
        );
        assert_eq!(late_console.seq, 0);
        assert_eq!(late_timeline.id, 0);
        assert_eq!(late_control.id, 0);
        batcher.flush_all();
        let captured = events.lock().unwrap();
        assert!(console_batches(&captured, session).is_empty());
        assert!(timeline_batches(&captured, session).is_empty());
        let state = lock(&batcher.inner.shared.state);
        assert!(!state.sessions.contains_key(&session));
        assert!(!state.cleared_console_seq.contains_key(&session));
        assert!(state.evicted_sessions.contains(&session));
        unsubscribe(subscription);
    }
}
