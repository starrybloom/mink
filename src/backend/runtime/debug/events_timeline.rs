//! Diagnostic Tools timeline events (#248, Wave 1C).
//!
//! Stores one bounded, chronological ring buffer per debug session and keeps
//! enough bookkeeping (`evicted_count`, `retained_from_ms`) for the UI to show
//! the retained time window instead of silently hiding dropped events.

use std::collections::{HashMap, HashSet, VecDeque};

use crate::debug::model::{DiagnosticEventCategory, DiagnosticTimelineEvent};

pub const DEFAULT_TIMELINE_CAPACITY: usize = 2_000;
pub const DEFAULT_OUTPUT_TIMELINE_CAPACITY: usize = 1_000;
pub const DEFAULT_IMPORTANT_TIMELINE_CAPACITY: usize =
    DEFAULT_TIMELINE_CAPACITY - DEFAULT_OUTPUT_TIMELINE_CAPACITY;

/// Result of filtering one session's diagnostic timeline.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TimelineQueryResult {
    pub events: Vec<DiagnosticTimelineEvent>,
    pub evicted_count: u64,
    /// Relative timestamp (ms from session start) of the oldest retained event
    /// once older entries had to be evicted; `None` while nothing was evicted.
    pub retained_from_ms: Option<u64>,
    /// Same for output events alone, which are evicted on their own budget;
    /// `None` while no output was evicted.
    pub output_retained_from_ms: Option<u64>,
    /// The output events included in `evicted_count`.
    pub output_evicted_count: u64,
}

struct SessionTimeline {
    events: VecDeque<DiagnosticTimelineEvent>,
    evicted_count: u64,
    retained_from_ms: Option<u64>,
    output_evicted_count: u64,
    session_start_ms: u64,
    next_event_id: u64,
    output_count: usize,
    important_count: usize,
}

impl SessionTimeline {
    fn new(session_start_ms: u64) -> Self {
        Self {
            events: VecDeque::new(),
            evicted_count: 0,
            retained_from_ms: None,
            output_evicted_count: 0,
            session_start_ms,
            next_event_id: 1,
            output_count: 0,
            important_count: 0,
        }
    }
}

fn is_output_category(category: DiagnosticEventCategory) -> bool {
    matches!(category, DiagnosticEventCategory::Output)
}

/// Per-session bounded chronological timeline of debug diagnostics (#248).
/// Output events and important events have separate budgets so a burst of
/// output cannot evict breakpoints, exceptions, or lifecycle events (#858).
pub struct EventsTimelineStore {
    important_capacity: usize,
    output_capacity: usize,
    total_capacity: Option<usize>,
    sessions: HashMap<u64, SessionTimeline>,
    evicted_sessions: HashSet<u64>,
}

impl Default for EventsTimelineStore {
    fn default() -> Self {
        Self::with_budgets(
            DEFAULT_IMPORTANT_TIMELINE_CAPACITY,
            DEFAULT_OUTPUT_TIMELINE_CAPACITY,
        )
    }
}

impl EventsTimelineStore {
    /// Legacy total-capacity constructor; used by focused tests that expect a
    /// single combined cap. Production uses [`Self::default`] with separate
    /// output and important budgets.
    pub fn new(max_capacity: usize) -> Self {
        let cap = max_capacity.max(1);
        Self {
            important_capacity: cap,
            output_capacity: cap,
            total_capacity: Some(cap),
            sessions: HashMap::new(),
            evicted_sessions: HashSet::new(),
        }
    }

    pub fn with_budgets(important_capacity: usize, output_capacity: usize) -> Self {
        Self {
            important_capacity: important_capacity.max(1),
            output_capacity: output_capacity.max(1),
            total_capacity: None,
            sessions: HashMap::new(),
            evicted_sessions: HashSet::new(),
        }
    }

    pub fn max_capacity(&self) -> usize {
        self.total_capacity
            .unwrap_or(self.important_capacity.saturating_add(self.output_capacity))
    }

    pub fn output_capacity(&self) -> usize {
        self.output_capacity
    }

    pub fn important_capacity(&self) -> usize {
        self.important_capacity
    }

    /// Pins the session start used to compute `relative_ms`.
    pub fn start_session(&mut self, session_id: u64, session_start_ms: u64) {
        if self.evicted_sessions.contains(&session_id) {
            return;
        }
        let timeline = self
            .sessions
            .entry(session_id)
            .or_insert_with(|| SessionTimeline::new(session_start_ms));
        timeline.session_start_ms = session_start_ms;
    }

    /// Records a simple timeline event using only the category/title/detail.
    pub fn record_event(
        &mut self,
        session_id: u64,
        timestamp_ms: u64,
        category: DiagnosticEventCategory,
        title: impl Into<String>,
        detail: impl Into<String>,
    ) -> DiagnosticTimelineEvent {
        self.record_event_with_context(
            session_id,
            timestamp_ms,
            category,
            title,
            detail,
            None,
            None,
            None,
            None,
        )
    }

    /// Records a timeline event with the optional debugger context fields.
    #[allow(clippy::too_many_arguments)]
    pub fn record_event_with_context(
        &mut self,
        session_id: u64,
        timestamp_ms: u64,
        category: DiagnosticEventCategory,
        title: impl Into<String>,
        detail: impl Into<String>,
        source_file: Option<String>,
        source_line: Option<u32>,
        snapshot_id: Option<u64>,
        elapsed_ms: Option<u64>,
    ) -> DiagnosticTimelineEvent {
        self.record_stop_event(
            session_id,
            timestamp_ms,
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

    /// [`Self::record_event_with_context`] for the event of one debugger stop.
    #[allow(clippy::too_many_arguments)]
    pub fn record_stop_event(
        &mut self,
        session_id: u64,
        timestamp_ms: u64,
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
        if self.evicted_sessions.contains(&session_id) {
            // Event ID 0 means nothing was recorded.
            return DiagnosticTimelineEvent {
                id: 0,
                session_id,
                timestamp_ms,
                relative_ms: 0,
                elapsed_ms,
                category,
                title: title.into(),
                detail: detail.into(),
                source_file,
                source_line,
                snapshot_id,
                memory_snapshot_id: None,
                stop_generation,
                thread_id,
            };
        }
        let timeline = self
            .sessions
            .entry(session_id)
            .or_insert_with(|| SessionTimeline::new(timestamp_ms));
        let relative_ms = timestamp_ms.saturating_sub(timeline.session_start_ms);
        let id = timeline.next_event_id;
        timeline.next_event_id += 1;
        let event = DiagnosticTimelineEvent {
            id,
            session_id,
            timestamp_ms,
            relative_ms,
            elapsed_ms,
            category,
            title: title.into(),
            detail: detail.into(),
            source_file,
            source_line,
            snapshot_id,
            memory_snapshot_id: None,
            stop_generation,
            thread_id,
        };

        // Events normally arrive in order; binary insertion keeps the buffer
        // chronological even if a late event reports an earlier timestamp.
        if timeline
            .events
            .back()
            .is_some_and(|last| last.timestamp_ms > event.timestamp_ms)
        {
            let index = timeline
                .events
                .iter()
                .position(|existing| existing.timestamp_ms > event.timestamp_ms)
                .unwrap_or(timeline.events.len());
            timeline.events.insert(index, event.clone());
        } else {
            timeline.events.push_back(event.clone());
        }
        if is_output_category(event.category) {
            timeline.output_count += 1;
        } else {
            timeline.important_count += 1;
        }

        if let Some(total_capacity) = self.total_capacity {
            while timeline.events.len() > total_capacity {
                let Some(removed) = timeline.events.pop_front() else {
                    break;
                };
                if is_output_category(removed.category) {
                    timeline.output_count = timeline.output_count.saturating_sub(1);
                    timeline.output_evicted_count += 1;
                } else {
                    timeline.important_count = timeline.important_count.saturating_sub(1);
                }
                timeline.evicted_count += 1;
            }
        }
        while timeline.output_count > self.output_capacity {
            let Some(index) = timeline
                .events
                .iter()
                .position(|existing| is_output_category(existing.category))
            else {
                break;
            };
            let _ = timeline.events.remove(index);
            timeline.output_count = timeline.output_count.saturating_sub(1);
            timeline.output_evicted_count += 1;
            timeline.evicted_count += 1;
        }
        while timeline.important_count > self.important_capacity {
            let Some(index) = timeline
                .events
                .iter()
                .position(|existing| !is_output_category(existing.category))
            else {
                break;
            };
            let _ = timeline.events.remove(index);
            timeline.important_count = timeline.important_count.saturating_sub(1);
            timeline.evicted_count += 1;
        }
        timeline.retained_from_ms = if timeline.evicted_count > 0 {
            timeline.events.front().map(|event| event.relative_ms)
        } else {
            None
        };
        event
    }

    /// Links a saved historical snapshot to its timeline event in place.
    pub fn link_snapshot(&mut self, session_id: u64, event_id: u64, snapshot_id: u64) -> bool {
        let Some(timeline) = self.sessions.get_mut(&session_id) else {
            return false;
        };
        let Some(event) = timeline.events.iter_mut().find(|event| event.id == event_id) else {
            return false;
        };
        event.snapshot_id = Some(snapshot_id);
        true
    }

    /// Links a completed memory snapshot to the event that reports it.
    pub fn link_memory_snapshot(&mut self, session_id: u64, event_id: u64, snapshot_id: u64) {
        let event = self
            .sessions
            .get_mut(&session_id)
            .and_then(|timeline| timeline.events.iter_mut().rfind(|event| event.id == event_id));
        if let Some(event) = event {
            event.memory_snapshot_id = Some(snapshot_id);
        }
    }

    /// Clears all timeline event links to an evicted snapshot; returns the
    /// number of links cleared.
    pub fn clear_snapshot_links(&mut self, session_id: u64, snapshot_id: u64) -> usize {
        let Some(timeline) = self.sessions.get_mut(&session_id) else {
            return 0;
        };
        let mut cleared = 0;
        for event in timeline.events.iter_mut() {
            if event.snapshot_id == Some(snapshot_id) {
                event.snapshot_id = None;
                cleared += 1;
            }
        }
        cleared
    }

    /// Queries one session's retained timeline in chronological order.
    pub fn query(
        &self,
        session_id: u64,
        categories: Option<&[DiagnosticEventCategory]>,
        search: Option<&str>,
        range_ms: Option<(u64, u64)>,
    ) -> TimelineQueryResult {
        let Some(timeline) = self.sessions.get(&session_id) else {
            return TimelineQueryResult::default();
        };
        let needle = search
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_lowercase);
        let events = timeline
            .events
            .iter()
            .filter(|event| {
                let category_ok = match categories {
                    Some(categories) => categories.contains(&event.category),
                    None => true,
                };
                let range_ok = match range_ms {
                    Some((start, end)) => {
                        event.relative_ms >= start && event.relative_ms <= end
                    }
                    None => true,
                };
                let search_ok = match &needle {
                    Some(needle) => {
                        event.title.to_lowercase().contains(needle)
                            || event.detail.to_lowercase().contains(needle)
                            || event
                                .source_file
                                .as_ref()
                                .is_some_and(|file| file.to_lowercase().contains(needle))
                    }
                    None => true,
                };
                category_ok && range_ok && search_ok
            })
            .cloned()
            .collect();
        TimelineQueryResult {
            events,
            evicted_count: timeline.evicted_count,
            retained_from_ms: timeline.retained_from_ms,
            output_evicted_count: timeline.output_evicted_count,
            output_retained_from_ms: (timeline.output_evicted_count > 0)
                .then(|| {
                    timeline
                        .events
                        .iter()
                        .find(|event| is_output_category(event.category))
                        .map(|event| event.relative_ms)
                })
                .flatten(),
        }
    }

    /// Releases the session and refuses late writes from it.
    pub fn evict_session(&mut self, session_id: u64) {
        self.evicted_sessions.insert(session_id);
        self.clear_session(session_id);
    }

    pub fn clear_session(&mut self, session_id: u64) {
        self.sessions.remove(&session_id);
    }

    pub fn session_evicted_count(&self, session_id: u64) -> u64 {
        self.sessions
            .get(&session_id)
            .map(|timeline| timeline.evicted_count)
            .unwrap_or(0)
    }

    pub fn session_output_evicted_count(&self, session_id: u64) -> u64 {
        self.sessions
            .get(&session_id)
            .map(|timeline| timeline.output_evicted_count)
            .unwrap_or(0)
    }

    pub fn session_retained_from_ms(&self, session_id: u64) -> Option<u64> {
        self.sessions
            .get(&session_id)
            .and_then(|timeline| timeline.retained_from_ms)
    }

    pub fn session_event_count(&self, session_id: u64) -> usize {
        self.sessions
            .get(&session_id)
            .map(|timeline| timeline.events.len())
            .unwrap_or(0)
    }
}
