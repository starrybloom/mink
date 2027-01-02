use mink_runtime::debug::history::{HistoricalSnapshotStore, PerfTipTracker};
use mink_runtime::debug::model::{
    DebugHistoricalSnapshot, DebugStackFrame, DebugStopReason, DebugVariableNode,
};

fn snapshot(
    session_id: u64,
    snapshot_id: u64,
    stop_generation: u64,
    timestamp_ms: u64,
    reason: DebugStopReason,
) -> DebugHistoricalSnapshot {
    DebugHistoricalSnapshot {
        snapshot_id,
        session_id,
        stop_generation,
        timestamp_ms,
        reason,
        source_file: Some("Program.cs".to_string()),
        source_line: Some(10),
        elapsed_ms: Some(42),
        active_thread_id: Some(1),
        frames: Vec::new(),
        locals: Vec::new(),
        autos: Vec::new(),
    }
}

#[test]
fn perf_tips_measure_active_execution_only_and_clear_on_resume() {
    let mut tracker = PerfTipTracker::new();
    tracker.on_resumed(1, 1000);
    assert!(tracker.is_running(1));
    assert!(tracker.last_elapsed_ms(1).is_none());

    assert_eq!(tracker.on_stopped(1, 1350), Some(350));
    assert!(!tracker.is_running(1));
    assert_eq!(tracker.last_elapsed_ms(1), Some(350));
    assert_eq!(tracker.total_active_ms(1), 350);

    // Paused inspection time between stop and resume is excluded.
    assert_eq!(tracker.on_stopped(1, 2000), None);
    assert_eq!(tracker.last_elapsed_ms(1), Some(350));
    assert_eq!(tracker.total_active_ms(1), 350);

    tracker.on_resumed(1, 5000);
    assert!(tracker.last_elapsed_ms(1).is_none());
    assert_eq!(tracker.on_stopped(1, 5200), Some(200));
    assert_eq!(tracker.last_elapsed_ms(1), Some(200));
    assert_eq!(tracker.total_active_ms(1), 550);

    // A backwards clock never produces a negative elapsed duration.
    tracker.on_resumed(1, 1000);
    assert_eq!(tracker.on_stopped(1, 900), Some(0));
    assert_eq!(tracker.total_active_ms(1), 550);

    tracker.remove_session(1);
    assert!(tracker.last_elapsed_ms(1).is_none());
    assert_eq!(tracker.total_active_ms(1), 0);
    assert!(!tracker.is_running(1));
}

#[test]
fn perf_tips_timers_are_independent_across_sessions() {
    let mut tracker = PerfTipTracker::new();
    tracker.on_resumed(1, 100);
    tracker.on_resumed(2, 120);
    assert!(tracker.is_running(1));
    assert!(tracker.is_running(2));

    assert_eq!(tracker.on_stopped(2, 200), Some(80));
    assert!(tracker.is_running(1));
    assert!(tracker.last_elapsed_ms(1).is_none());
    assert_eq!(tracker.last_elapsed_ms(2), Some(80));

    assert_eq!(tracker.on_stopped(1, 250), Some(150));
    assert_eq!(tracker.total_active_ms(1), 150);
    assert_eq!(tracker.total_active_ms(2), 80);

    tracker.on_resumed(2, 300);
    tracker.on_resumed(1, 400);
    assert_eq!(tracker.on_stopped(1, 440), Some(40));
    assert_eq!(tracker.on_stopped(2, 380), Some(80));
    assert_eq!(tracker.total_active_ms(1), 190);
    assert_eq!(tracker.total_active_ms(2), 160);
    assert!(tracker.last_elapsed_ms(1).is_some());
    assert!(tracker.last_elapsed_ms(2).is_some());
}

#[test]
fn historical_snapshots_evict_oldest_within_budget() {
    let mut store = HistoricalSnapshotStore::with_budget(3);
    for id in 1..=5u64 {
        store.record_stop_snapshot(snapshot(
            1,
            id,
            id,
            1000 + id,
            DebugStopReason::Breakpoint,
        ));
    }
    let state = store.navigation_state(1);
    assert_eq!(state.active_snapshot_index, None);
    assert_eq!(state.total_snapshots, 3);
    assert_eq!(state.evicted_count, 2);
    assert!(!state.live_reverse_execution_supported);
    assert_eq!(
        state.live_reverse_explanation,
        "Read-only historical snapshots captured at previous stops. True reverse execution is disabled because the active .NET debug adapter does not support runtime rewind."
    );

    let (back_state, previous) = store.step_backward(1);
    assert_eq!(back_state.active_snapshot_index, Some(1));
    assert_eq!(back_state.total_snapshots, 3);
    assert_eq!(back_state.evicted_count, 2);
    assert_eq!(previous.unwrap().snapshot_id, 4);

    let (older_state, older) = store.step_backward(1);
    assert_eq!(older_state.active_snapshot_index, Some(0));
    assert_eq!(older.unwrap().snapshot_id, 3);

    let (clamped_state, clamped) = store.step_backward(1);
    assert_eq!(clamped_state.active_snapshot_index, Some(0));
    assert_eq!(clamped.unwrap().snapshot_id, 3);

    let (_, forward_one) = store.step_forward(1);
    assert_eq!(forward_one.unwrap().snapshot_id, 4);
    let (_, forward_two) = store.step_forward(1);
    assert_eq!(forward_two.unwrap().snapshot_id, 5);
    let (live_state, past_newest) = store.step_forward(1);
    assert_eq!(live_state.active_snapshot_index, None);
    assert!(past_newest.is_none());
    let (live_again_state, live_again) = store.step_forward(1);
    assert_eq!(live_again_state.active_snapshot_index, None);
    assert!(live_again.is_none());

    // Budget clamping: min 1, max 512.
    let mut tiny = HistoricalSnapshotStore::with_budget(0);
    tiny.record_stop_snapshot(snapshot(2, 1, 1, 1, DebugStopReason::Step));
    tiny.record_stop_snapshot(snapshot(2, 2, 2, 2, DebugStopReason::Step));
    let tiny_state = tiny.navigation_state(2);
    assert_eq!(tiny_state.total_snapshots, 1);
    assert_eq!(tiny_state.evicted_count, 1);

    let mut huge = HistoricalSnapshotStore::with_budget(10_000);
    for id in 1..=513u64 {
        huge.record_stop_snapshot(snapshot(3, id, id, id, DebugStopReason::Step));
    }
    let huge_state = huge.navigation_state(3);
    assert_eq!(huge_state.total_snapshots, 512);
    assert_eq!(huge_state.evicted_count, 1);
}

#[test]
fn historical_snapshots_select_by_id_return_to_live_and_clear_session() {
    let mut store = HistoricalSnapshotStore::with_budget(4);
    let first = store.record_stop_snapshot(snapshot(1, 0, 1, 100, DebugStopReason::Breakpoint));
    let second = store.record_stop_snapshot(snapshot(1, 0, 2, 200, DebugStopReason::Step));
    let third = store.record_stop_snapshot(snapshot(1, 0, 3, 300, DebugStopReason::Pause));
    let other = store.record_stop_snapshot(snapshot(2, 0, 1, 400, DebugStopReason::Exception));
    assert_eq!((first.snapshot_id, second.snapshot_id, third.snapshot_id), (1, 2, 3));
    assert_eq!(other.snapshot_id, 1);

    let selected = store.select_snapshot_by_id(1, 2).unwrap();
    assert_eq!(selected.snapshot_id, 2);
    assert_eq!(store.navigation_state(1).active_snapshot_index, Some(1));
    assert!(store.select_snapshot_by_id(1, 999).is_none());
    assert_eq!(store.navigation_state(1).active_snapshot_index, Some(1));

    let live_state = store.return_to_live(1);
    assert_eq!(live_state.active_snapshot_index, None);
    assert_eq!(store.navigation_state(1).active_snapshot_index, None);

    assert_eq!(store.select_snapshot_by_id(1, 1).unwrap().snapshot_id, 1);
    assert_eq!(store.navigation_state(1).active_snapshot_index, Some(0));

    // Recording a new stop evicts the oldest snapshot; if the evicted snapshot
    // was selected, navigation returns to live instead of pointing at a stale index.
    let fourth = store.record_stop_snapshot(snapshot(1, 0, 4, 400, DebugStopReason::Step));
    assert_eq!(fourth.snapshot_id, 4);
    assert!(fourth.evicted_snapshot_ids.is_empty());
    assert_eq!(store.navigation_state(1).total_snapshots, 4);
    assert_eq!(store.navigation_state(1).active_snapshot_index, Some(0));
    let fifth = store.record_stop_snapshot(snapshot(1, 0, 5, 500, DebugStopReason::Step));
    assert_eq!(fifth.snapshot_id, 5);
    assert_eq!(fifth.evicted_snapshot_ids, vec![1]);
    let after_eviction = store.navigation_state(1);
    assert_eq!(after_eviction.total_snapshots, 4);
    assert_eq!(after_eviction.evicted_count, 1);
    assert_eq!(after_eviction.active_snapshot_index, None);

    assert_eq!(store.select_snapshot_by_id(1, 3).unwrap().snapshot_id, 3);
    assert_eq!(store.navigation_state(1).active_snapshot_index, Some(1));
    let (_, next) = store.step_forward(1);
    assert_eq!(next.unwrap().snapshot_id, 4);
    let (_, next2) = store.step_forward(1);
    assert_eq!(next2.unwrap().snapshot_id, 5);
    let (live, done) = store.step_forward(1);
    assert_eq!(live.active_snapshot_index, None);
    assert!(done.is_none());

    // A single snapshot cannot step backward from live; selecting it and
    // stepping forward returns to live.
    let single = store.record_stop_snapshot(snapshot(3, 0, 1, 100, DebugStopReason::Entry));
    assert_eq!(single.snapshot_id, 1);
    let (single_state, single_prev) = store.step_backward(3);
    assert_eq!(single_state.active_snapshot_index, None);
    assert!(single_prev.is_none());
    assert_eq!(store.select_snapshot_by_id(3, single.snapshot_id).unwrap().snapshot_id, single.snapshot_id);
    assert_eq!(store.navigation_state(3).active_snapshot_index, Some(0));
    let (single_live, single_done) = store.step_forward(3);
    assert_eq!(single_live.active_snapshot_index, None);
    assert!(single_done.is_none());

    store.clear_session(1);
    let cleared = store.navigation_state(1);
    assert_eq!(cleared.total_snapshots, 0);
    assert_eq!(cleared.evicted_count, 0);
    assert_eq!(cleared.active_snapshot_index, None);
    assert_eq!(store.navigation_state(2).total_snapshots, 1);
    assert_eq!(store.select_snapshot_by_id(2, other.snapshot_id).unwrap().snapshot_id, other.snapshot_id);

    let unknown = store.navigation_state(42);
    assert_eq!(unknown.active_snapshot_index, None);
    assert_eq!(unknown.total_snapshots, 0);
    assert_eq!(unknown.evicted_count, 0);
    assert!(!unknown.live_reverse_execution_supported);
    assert_eq!(
        unknown.live_reverse_explanation,
        "Read-only historical snapshots captured at previous stops. True reverse execution is disabled because the active .NET debug adapter does not support runtime rewind."
    );
}

#[test]
fn historical_snapshot_budget_trim_reports_evicted_ids_and_updates_variables() {
    let mut store = HistoricalSnapshotStore::with_budget(4);
    for generation in 1..=3u64 {
        store.record_stop_snapshot(snapshot(1, 0, generation, generation * 100, DebugStopReason::Step));
    }
    let evicted = store.set_budget(1);
    assert_eq!(evicted, vec![(1, 1), (1, 2)]);
    let retained = store.list_snapshots(1);
    assert_eq!(retained.len(), 1);
    assert_eq!(retained[0].snapshot_id, 3);
    assert_eq!(retained[0].stop_generation, 3);

    let locals = vec![DebugVariableNode {
        id: "local:1".to_string(),
        name: "x".to_string(),
        value: "130".to_string(),
        type_name: "int".to_string(),
        evaluate_name: Some("x".to_string()),
        variables_reference: 0,
        has_children: false,
        changed: true,
        error_message: None,
        can_set_value: true,
    }];
    assert!(store.update_snapshot_variables(1, 3, &locals, &[]));
    assert!(!store.update_snapshot_variables(1, 1, &locals, &[]));
    let updated = store.select_snapshot_by_id(1, 3).unwrap();
    assert_eq!(updated.locals.len(), 1);
    assert_eq!(updated.locals[0].value, "130");
    assert!(updated.locals[0].changed);
    assert!(updated.autos.is_empty());
}

#[test]
fn historical_snapshots_carry_collapsed_frame_count() {
    let mut store = HistoricalSnapshotStore::new();
    let mut stopped = snapshot(7, 1, 1, 1_000, DebugStopReason::Breakpoint);
    stopped.frames = vec![
        DebugStackFrame {
            stop_generation: 1,
            thread_id: 1,
            frame_id: 100,
            module_name: "Program".to_string(),
            method_signature: "Program.Main()".to_string(),
            source_file: Some("Program.cs".to_string()),
            source_line: Some(10),
            source_column: Some(1),
            is_external_code: false,
            has_source: true,
            collapsed_frame_count: 0,
        },
        DebugStackFrame {
            stop_generation: 1,
            thread_id: 1,
            frame_id: -1,
            module_name: String::new(),
            method_signature: "[External Code]".to_string(),
            source_file: None,
            source_line: None,
            source_column: None,
            is_external_code: true,
            has_source: false,
            collapsed_frame_count: 4,
        },
    ];
    store.record_stop_snapshot(stopped);

    let selected = store.select_snapshot_by_id(7, 1).unwrap();
    assert_eq!(selected.frames.len(), 2);
    assert_eq!(selected.frames[0].collapsed_frame_count, 0);
    assert_eq!(selected.frames[1].method_signature, "[External Code]");
    assert_eq!(selected.frames[1].collapsed_frame_count, 4);
    assert!(selected.frames[1].frame_id < 0);
}


#[test]
fn perf_tip_tracker_can_record_session_measured_elapsed() {
    let mut tracker = PerfTipTracker::new();
    tracker.on_resumed(1, 1000);
    assert_eq!(tracker.on_stopped_with_elapsed(1, 31), Some(31));
    assert_eq!(tracker.last_elapsed_ms(1), Some(31));
    assert_eq!(tracker.total_active_ms(1), 31);
    assert!(!tracker.is_running(1));
    assert_eq!(tracker.on_stopped_with_elapsed(1, 32), None);
}
