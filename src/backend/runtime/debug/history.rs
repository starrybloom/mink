//! Historical debugger snapshots and timeline navigation (#490, Wave 2).

use std::collections::{HashMap, HashSet, VecDeque};
use std::time::{SystemTime, UNIX_EPOCH};

use super::model::{
    DebugHistoricalSnapshot, DebugVariableNode, HistoricalNavigationState,
};

/// Default number of stop snapshots retained per session.
pub const DEFAULT_SNAPSHOT_BUDGET: usize = 64;
/// Minimum configurable snapshot budget.
pub const MIN_SNAPSHOT_BUDGET: usize = 1;
/// Maximum configurable snapshot budget.
pub const MAX_SNAPSHOT_BUDGET: usize = 512;

/// Honest explanation attached to [`HistoricalNavigationState`].
pub const LIVE_REVERSE_EXPLANATION: &str =
    "Read-only historical snapshots captured at previous stops. True reverse execution is disabled because the active .NET debug adapter does not support runtime rewind.";

/// Current wall-clock time in milliseconds since the Unix epoch.
pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

// ---------------------------------------------------------------------------
// PerfTips (#253)
// ---------------------------------------------------------------------------

/// Per-session execution stopwatch that only advances while the debuggee runs.
#[derive(Debug, Clone, Default)]
pub struct PerfTipSessionClock {
    running_since_ms: Option<u64>,
    last_elapsed_ms: Option<u64>,
    total_active_ms: u64,
}

/// Tracks execution time between resume and stop events independently per
/// session, excluding paused inspection time.
#[derive(Debug, Default)]
pub struct PerfTipTracker {
    sessions: HashMap<u64, PerfTipSessionClock>,
    ended: HashSet<u64>,
}

impl PerfTipTracker {
    pub fn new() -> Self {
        Self::default()
    }

    /// Starts (or restarts) active execution timing and clears the previous
    /// stop's elapsed value immediately.
    pub fn on_resumed(&mut self, session_id: u64, now_ms: u64) {
        if self.ended.contains(&session_id) {
            return;
        }
        let clock = self.sessions.entry(session_id).or_default();
        clock.running_since_ms = Some(now_ms);
        clock.last_elapsed_ms = None;
    }

    /// Stops active execution timing and returns the active execution duration
    /// since the last [`Self::on_resumed`] for `session_id`.
    pub fn on_stopped(&mut self, session_id: u64, now_ms: u64) -> Option<u64> {
        let clock = self.sessions.get_mut(&session_id)?;
        let started = clock.running_since_ms.take()?;
        let elapsed = now_ms.saturating_sub(started);
        clock.last_elapsed_ms = Some(elapsed);
        clock.total_active_ms = clock.total_active_ms.saturating_add(elapsed);
        Some(elapsed)
    }

    /// Stops active execution timing using the duration already measured by
    /// the session snapshot, so the PerfTip/timeline share one clock (#1047).
    pub fn on_stopped_with_elapsed(&mut self, session_id: u64, elapsed_ms: u64) -> Option<u64> {
        let clock = self.sessions.get_mut(&session_id)?;
        clock.running_since_ms.take()?;
        clock.last_elapsed_ms = Some(elapsed_ms);
        clock.total_active_ms = clock.total_active_ms.saturating_add(elapsed_ms);
        Some(elapsed_ms)
    }

    /// Last completed active execution duration, or `None` while running or
    /// before the first stop.
    pub fn last_elapsed_ms(&self, session_id: u64) -> Option<u64> {
        self.sessions.get(&session_id)?.last_elapsed_ms
    }

    /// Cumulative active execution time across all stops for a session.
    pub fn total_active_ms(&self, session_id: u64) -> u64 {
        self.sessions
            .get(&session_id)
            .map(|clock| clock.total_active_ms)
            .unwrap_or(0)
    }

    /// Whether active execution timing is currently running for `session_id`.
    pub fn is_running(&self, session_id: u64) -> bool {
        self.sessions
            .get(&session_id)
            .and_then(|clock| clock.running_since_ms)
            .is_some()
    }

    /// Drops all timing state for a session.
    pub fn end_session(&mut self, session_id: u64) {
        self.ended.insert(session_id);
        self.remove_session(session_id);
    }

    pub fn remove_session(&mut self, session_id: u64) {
        self.sessions.remove(&session_id);
    }
}

// ---------------------------------------------------------------------------
// Historical stop snapshots (#490)
// ---------------------------------------------------------------------------

#[derive(Debug)]
struct SessionHistory {
    snapshots: VecDeque<DebugHistoricalSnapshot>,
    next_snapshot_id: u64,
    evicted_count: u32,
    active_snapshot_index: Option<u32>,
}

impl SessionHistory {
    fn new() -> Self {
        Self {
            snapshots: VecDeque::new(),
            next_snapshot_id: 1,
            evicted_count: 0,
            active_snapshot_index: None,
        }
    }
}

/// Outcome of saving one stop snapshot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecordedHistoricalSnapshot {
    pub snapshot_id: u64,
    pub navigation_state: HistoricalNavigationState,
    pub evicted_snapshot_ids: Vec<u64>,
}

/// Bounded per-session ring buffer of historical stop snapshots with
/// chronological navigation.
#[derive(Debug)]
pub struct HistoricalSnapshotStore {
    budget: usize,
    sessions: HashMap<u64, SessionHistory>,
    evicted_sessions: HashSet<u64>,
}

impl Default for HistoricalSnapshotStore {
    fn default() -> Self {
        Self::new()
    }
}

impl HistoricalSnapshotStore {
    pub fn new() -> Self {
        Self::with_budget(DEFAULT_SNAPSHOT_BUDGET)
    }

    /// Creates a store whose per-session budget is clamped to
    /// `MIN_SNAPSHOT_BUDGET..=MAX_SNAPSHOT_BUDGET`.
    pub fn with_budget(budget: usize) -> Self {
        Self {
            budget: budget.clamp(MIN_SNAPSHOT_BUDGET, MAX_SNAPSHOT_BUDGET),
            evicted_sessions: HashSet::new(),
            sessions: HashMap::new(),
        }
    }

    /// Assigns the next snapshot ID under the history lock, appends the
    /// snapshot, and evicts the oldest snapshot when the session budget is
    /// exceeded. IDs are contiguous per session because assignment happens only
    /// when a capture commits.
    pub fn record_stop_snapshot(
        &mut self,
        mut snapshot: DebugHistoricalSnapshot,
    ) -> RecordedHistoricalSnapshot {
        if self.evicted_sessions.contains(&snapshot.session_id) {
            // Snapshot ID 0 means nothing was saved.
            return RecordedHistoricalSnapshot {
                snapshot_id: 0,
                navigation_state: state_for(None),
                evicted_snapshot_ids: Vec::new(),
            };
        }
        let budget = self.budget;
        let session = self
            .sessions
            .entry(snapshot.session_id)
            .or_insert_with(SessionHistory::new);
        let snapshot_id = session.next_snapshot_id;
        session.next_snapshot_id = session.next_snapshot_id.saturating_add(1);
        snapshot.snapshot_id = snapshot_id;
        let mut evicted_snapshot_ids = Vec::new();
        while session.snapshots.len() >= budget {
            let Some(evicted) = session.snapshots.pop_front() else {
                break;
            };
            evicted_snapshot_ids.push(evicted.snapshot_id);
            session.evicted_count = session.evicted_count.saturating_add(1);
            session.active_snapshot_index = match session.active_snapshot_index {
                Some(0) => None,
                Some(index) => Some(index - 1),
                None => None,
            };
        }
        session.snapshots.push_back(snapshot);
        RecordedHistoricalSnapshot {
            snapshot_id,
            navigation_state: state_for(Some(session)),
            evicted_snapshot_ids,
        }
    }

    /// Enters Historical mode from live (selecting the previous stop) or steps
    /// earlier by one snapshot.
    pub fn step_backward(
        &mut self,
        session_id: u64,
    ) -> (HistoricalNavigationState, Option<DebugHistoricalSnapshot>) {
        if self.evicted_sessions.contains(&session_id) {
            return (state_for(None), None);
        }
        let session = self
            .sessions
            .entry(session_id)
            .or_insert_with(SessionHistory::new);
        let len = session.snapshots.len();
        if len == 0 {
            return (state_for(Some(session)), None);
        }
        let target = match session.active_snapshot_index {
            None => {
                if len < 2 {
                    return (state_for(Some(session)), None);
                }
                len - 2
            }
            Some(index) => (index as usize).min(len - 1).saturating_sub(1),
        };
        session.active_snapshot_index = Some(target as u32);
        let snapshot = session.snapshots.get(target).cloned();
        (state_for(Some(session)), snapshot)
    }

    /// Steps forward chronologically; moving past the newest snapshot returns
    /// to Live mode.
    pub fn step_forward(
        &mut self,
        session_id: u64,
    ) -> (HistoricalNavigationState, Option<DebugHistoricalSnapshot>) {
        if self.evicted_sessions.contains(&session_id) {
            return (state_for(None), None);
        }
        let session = self
            .sessions
            .entry(session_id)
            .or_insert_with(SessionHistory::new);
        let Some(index) = session.active_snapshot_index else {
            return (state_for(Some(session)), None);
        };
        let next = index as usize + 1;
        if next >= session.snapshots.len() {
            session.active_snapshot_index = None;
            return (state_for(Some(session)), None);
        }
        session.active_snapshot_index = Some(next as u32);
        let snapshot = session.snapshots.get(next).cloned();
        (state_for(Some(session)), snapshot)
    }

    /// Jumps directly to a snapshot by ID (for example from Diagnostic Tools
    /// events).
    pub fn select_snapshot_by_id(
        &mut self,
        session_id: u64,
        snapshot_id: u64,
    ) -> Option<DebugHistoricalSnapshot> {
        let session = self.sessions.get_mut(&session_id)?;
        let index = session
            .snapshots
            .iter()
            .position(|snapshot| snapshot.snapshot_id == snapshot_id)?;
        session.active_snapshot_index = Some(index as u32);
        session.snapshots.get(index).cloned()
    }

    /// Exits Historical mode back to the live stop.
    pub fn return_to_live(&mut self, session_id: u64) -> HistoricalNavigationState {
        if let Some(session) = self.sessions.get_mut(&session_id) {
            session.active_snapshot_index = None;
        }
        self.navigation_state(session_id)
    }

    /// Current navigation state for a session (or an empty live state for an
    /// unknown session).
    pub fn navigation_state(&self, session_id: u64) -> HistoricalNavigationState {
        state_for(self.sessions.get(&session_id))
    }

    /// Lists retained snapshots for a session in chronological order.
    pub fn list_snapshots(&self, session_id: u64) -> Vec<DebugHistoricalSnapshot> {
        self.sessions
            .get(&session_id)
            .map(|history| history.snapshots.iter().cloned().collect())
            .unwrap_or_default()
    }

    /// Updates the per-session snapshot budget and trims existing snapshots
    /// from the oldest end when the budget shrinks. Returns the
    /// `(session_id, snapshot_id)` pairs that were evicted so timeline links
    /// can be cleared.
    pub fn set_budget(&mut self, budget: usize) -> Vec<(u64, u64)> {
        self.budget = budget.clamp(MIN_SNAPSHOT_BUDGET, MAX_SNAPSHOT_BUDGET);
        let budget = self.budget;
        let mut evicted = Vec::new();
        for (session_id, session) in self.sessions.iter_mut() {
            while session.snapshots.len() > budget {
                let Some(old) = session.snapshots.pop_front() else {
                    break;
                };
                evicted.push((*session_id, old.snapshot_id));
                session.evicted_count = session.evicted_count.saturating_add(1);
                session.active_snapshot_index = match session.active_snapshot_index {
                    Some(0) => None,
                    Some(index) => Some(index - 1),
                    None => None,
                };
            }
        }
        evicted
    }

    /// Replaces the saved variables for the most recent snapshot at
    /// `(session_id, stop_generation)` so live and historical reads agree when
    /// a live request supplies editor text after the capture.
    pub fn update_snapshot_variables(
        &mut self,
        session_id: u64,
        stop_generation: u64,
        locals: &[DebugVariableNode],
        autos: &[DebugVariableNode],
    ) -> bool {
        let Some(session) = self.sessions.get_mut(&session_id) else {
            return false;
        };
        let Some(snapshot) = session
            .snapshots
            .iter_mut()
            .rev()
            .find(|snapshot| snapshot.stop_generation == stop_generation)
        else {
            return false;
        };
        snapshot.locals = locals.to_vec();
        snapshot.autos = autos.to_vec();
        true
    }

    /// Releases the session and refuses late writes from it.
    pub fn evict_session(&mut self, session_id: u64) {
        self.evicted_sessions.insert(session_id);
        self.clear_session(session_id);
    }

    /// Releases all snapshot memory for a finished session.
    pub fn clear_session(&mut self, session_id: u64) {
        self.sessions.remove(&session_id);
    }
}

fn state_for(session: Option<&SessionHistory>) -> HistoricalNavigationState {
    HistoricalNavigationState {
        active_snapshot_index: session.and_then(|history| history.active_snapshot_index),
        total_snapshots: session
            .map(|history| history.snapshots.len() as u32)
            .unwrap_or(0),
        evicted_count: session
            .map(|history| history.evicted_count)
            .unwrap_or(0),
        live_reverse_execution_supported: false,
        live_reverse_explanation: LIVE_REVERSE_EXPLANATION.to_string(),
    }
}
