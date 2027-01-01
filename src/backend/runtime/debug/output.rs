//! Batched Debug Console and Diagnostic Tools timeline delivery (#858).
//!
//! High-volume output is coalesced before crossing the UniFFI boundary:
//! burst entries flush when 256 entries accumulate or after 50 ms, while
//! control timeline events flush any pending output batches first and then
//! dispatch immediately as a single-entry batch.

use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, Weak};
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
const TIMER_POLL_INTERVAL: Duration = Duration::from_millis(25);

static ACTIVE_BATCHERS: LazyLock<Mutex<Vec<Weak<BatcherInner>>>> =
    LazyLock::new(|| Mutex::new(Vec::new()));

#[derive(Debug, Default)]
struct PendingSession {
    console: Vec<DebugConsoleEntry>,
    timeline: Vec<DiagnosticTimelineEvent>,
}

#[derive(Debug, Default)]
struct BatchState {
    sessions: HashMap<u64, PendingSession>,
    deadline: Option<Instant>,
    cleared_console_seq: HashMap<u64, u64>,
}

struct BatcherInner {
    state: Mutex<BatchState>,
    flush_lock: Mutex<()>,
    console_store: Arc<Mutex<DebugConsoleStore>>,
    timeline_store: Arc<Mutex<EventsTimelineStore>>,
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
    fn flush_pending_locked(&self) {
        let pending = {
            let mut state = lock(&self.state);
            let sessions = std::mem::take(&mut state.sessions);
            state.deadline = None;
            let mut ordered: Vec<(u64, PendingSession)> = sessions.into_iter().collect();
            ordered.sort_by_key(|(session_id, _)| *session_id);
            ordered
        };
        self.dispatch_pending(pending);
    }

    fn flush_all(&self) {
        let _guard = lock(&self.flush_lock);
        self.flush_pending_locked();
    }

    fn flush_session(&self, session_id: u64) {
        let _guard = lock(&self.flush_lock);
        let pending = {
            let mut state = lock(&self.state);
            let pending = state
                .sessions
                .remove(&session_id)
                .map(|session| vec![(session_id, session)])
                .unwrap_or_default();
            if state.sessions.is_empty() {
                state.deadline = None;
            }
            pending
        };
        self.dispatch_pending(pending);
    }

    fn dispatch_pending(&self, pending: Vec<(u64, PendingSession)>) {
        for (session_id, mut session) in pending {
            let cleared_seq = lock(&self.state)
                .cleared_console_seq
                .get(&session_id)
                .copied()
                .unwrap_or(0);
            let oldest_seq = lock(&self.console_store).oldest_seq(session_id);
            session
                .console
                .retain(|entry| entry.seq > cleared_seq && oldest_seq.is_none_or(|oldest| entry.seq >= oldest));
            if !session.console.is_empty() {
                let evicted_count = lock(&self.console_store).evicted_count(session_id);
                let entries = std::mem::take(&mut session.console);
                crate::events::dispatch(DebugConsoleBatchAppended {
                    session_id,
                    entries,
                    evicted_count,
                });
            }
            if !session.timeline.is_empty() {
                let evicted_count = lock(&self.timeline_store).session_evicted_count(session_id);
                let entries = std::mem::take(&mut session.timeline);
                crate::events::dispatch(DebugTimelineBatchAppended {
                    session_id,
                    entries,
                    evicted_count,
                });
            }
        }
    }

    fn dispatch_appended_console_batch(&self, session_id: u64, entries: Vec<DebugConsoleEntry>) {
        if entries.is_empty() {
            return;
        }
        let _guard = lock(&self.flush_lock);
        self.flush_pending_locked();
        let cleared_seq = lock(&self.state)
            .cleared_console_seq
            .get(&session_id)
            .copied()
            .unwrap_or(0);
        let entries: Vec<DebugConsoleEntry> = entries
            .into_iter()
            .filter(|entry| entry.seq > cleared_seq)
            .collect();
        if entries.is_empty() {
            return;
        }
        let evicted_count = lock(&self.console_store).evicted_count(session_id);
        crate::events::dispatch(DebugConsoleBatchAppended {
            session_id,
            entries,
            evicted_count,
        });
    }

    fn dispatch_immediate_console(&self, entry: DebugConsoleEntry) {
        let _guard = lock(&self.flush_lock);
        self.flush_pending_locked();
        let cleared_seq = lock(&self.state)
            .cleared_console_seq
            .get(&entry.session_id)
            .copied()
            .unwrap_or(0);
        if entry.seq <= cleared_seq {
            return;
        }
        let evicted_count = lock(&self.console_store).evicted_count(entry.session_id);
        crate::events::dispatch(DebugConsoleBatchAppended {
            session_id: entry.session_id,
            entries: vec![entry],
            evicted_count,
        });
    }

    fn dispatch_immediate_timeline(&self, event: DiagnosticTimelineEvent) {
        let _guard = lock(&self.flush_lock);
        self.flush_pending_locked();
        let evicted_count = lock(&self.timeline_store).session_evicted_count(event.session_id);
        crate::events::dispatch(DebugTimelineBatchAppended {
            session_id: event.session_id,
            entries: vec![event],
            evicted_count,
        });
    }
}

impl DebugOutputBatcher {
    pub(crate) fn new(
        console_store: Arc<Mutex<DebugConsoleStore>>,
        timeline_store: Arc<Mutex<EventsTimelineStore>>,
    ) -> Self {
        let inner = Arc::new(BatcherInner {
            state: Mutex::new(BatchState::default()),
            flush_lock: Mutex::new(()),
            console_store,
            timeline_store,
        });
        {
            let mut registry = lock(&ACTIVE_BATCHERS);
            registry.retain(|weak| weak.strong_count() > 0);
            registry.push(Arc::downgrade(&inner));
        }
        let weak = Arc::downgrade(&inner);
        let _ = thread::Builder::new()
            .name("mink-debug-batches".to_string())
            .spawn(move || timer_loop(weak));
        Self { inner }
    }

    /// Appends a console entry to the session store and queues its batch event.
    pub(crate) fn append_console(&self, entry: DebugConsoleEntry) -> DebugConsoleEntry {
        let entry = {
            let mut store = lock(&self.inner.console_store);
            store.append(entry)
        };
        let burst = is_burst_console_category(entry.category);
        if !burst {
            self.inner.dispatch_immediate_console(entry.clone());
            return entry;
        }
        let should_flush = {
            let mut state = lock(&self.inner.state);
            let pending = state.sessions.entry(entry.session_id).or_default();
            pending.console.push(entry.clone());
            let should_flush = pending.console.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES
                || pending.timeline.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES;
            if state.deadline.is_none() {
                state.deadline = Some(
                    Instant::now() + Duration::from_millis(DEBUG_OUTPUT_FLUSH_INTERVAL_MS),
                );
            }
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
        let event = {
            let mut store = lock(&self.inner.timeline_store);
            store.record_event_with_context(
                session_id,
                super::history::now_ms(),
                category,
                title,
                detail,
                source_file,
                source_line,
                snapshot_id,
                elapsed_ms,
            )
        };
        if !is_burst_timeline_category(category) {
            self.inner.dispatch_immediate_timeline(event.clone());
            return event;
        }
        let should_flush = {
            let mut state = lock(&self.inner.state);
            let pending = state.sessions.entry(session_id).or_default();
            pending.timeline.push(event.clone());
            let should_flush = pending.console.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES
                || pending.timeline.len() >= DEBUG_OUTPUT_FLUSH_MAX_ENTRIES;
            if state.deadline.is_none() {
                state.deadline = Some(
                    Instant::now() + Duration::from_millis(DEBUG_OUTPUT_FLUSH_INTERVAL_MS),
                );
            }
            should_flush
        };
        if should_flush {
            self.inner.flush_session(session_id);
        }
        event
    }

    /// Clears the console store and filters any queued batch. Returns the last
    /// cleared console sequence number so late batches can be ignored.
    pub(crate) fn clear_console(&self, session_id: u64) -> u64 {
        let cleared_seq = {
            let mut store = lock(&self.inner.console_store);
            store.clear(session_id)
        };
        let mut state = lock(&self.inner.state);
        state
            .cleared_console_seq
            .insert(session_id, cleared_seq);
        if let Some(pending) = state.sessions.get_mut(&session_id) {
            pending.console.retain(|entry| entry.seq > cleared_seq);
        }
        cleared_seq
    }

    pub(crate) fn flush_all(&self) {
        self.inner.flush_all();
    }
}

fn timer_loop(weak: Weak<BatcherInner>) {
    loop {
        let wait = {
            let Some(inner) = weak.upgrade() else {
                break;
            };
            let state = lock(&inner.state);
            match state.deadline {
                Some(deadline) => {
                    let now = Instant::now();
                    if now >= deadline {
                        drop(state);
                        inner.flush_all();
                        continue;
                    }
                    deadline.saturating_duration_since(now)
                }
                None => TIMER_POLL_INTERVAL,
            }
        };
        thread::sleep(wait);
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
mod tests {
    use super::*;
    use crate::debug::model::{
        BreakpointUpdateEvent, DebugConsoleBatchAppended, DebugTimelineBatchAppended,
    };
    use crate::events::{Event, subscribe, unsubscribe};
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::sync::OnceLock;

    static TEST_LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    static NEXT_SESSION: AtomicU64 = AtomicU64::new(800_000);

    fn lock_tests() -> std::sync::MutexGuard<'static, ()> {
        TEST_LOCK
            .get_or_init(|| Mutex::new(()))
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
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
        // Store query sees entries before the batch event is flushed.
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
        assert_eq!(first_batches[0].entries, vec![a2, a3.clone()]);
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
}
