use std::sync::{Arc, Mutex};

use std::sync::mpsc;
use std::time::Duration;

use mink_runtime::events::{
    CustomEvent, Event, EventBus, GitBranchChanged, GitCommitCreated, LspServerState,
    LspServerStateChanged, PluginEvent, WorkspaceOpened,
};
use mink_runtime::{
    EventListener, dispatch_event, subscribe_events, unsubscribe_events,
};

#[test]
fn rust_listeners_receive_typed_events() {
    let bus = EventBus::new();
    let received = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&received);

    let id = bus.subscribe(Arc::new(move |event: &Event| {
        sink.lock().unwrap().push(event.clone());
    }));

    let payload = GitBranchChanged {
        repo_path: "/tmp/demo".to_string(),
        branch: "feature/events".to_string(),
    };
    assert_eq!(bus.dispatch(payload.clone()), 1);
    assert_eq!(
        received.lock().unwrap().as_slice(),
        &[Event::GitBranchChanged(payload)]
    );
    assert_eq!(bus.listener_count(), 1);

    assert!(bus.unsubscribe(id));
    assert!(!bus.unsubscribe(id));
    assert_eq!(bus.dispatch(WorkspaceOpened { path: "/tmp/x".into() }), 0);
    assert_eq!(received.lock().unwrap().len(), 1, "no extra delivery");
}

// The FFI listener records every event on the process-wide bus.
static GLOBAL_BUS_TEST: Mutex<()> = Mutex::new(());

#[test]
fn global_rust_listener_can_match_typed_variants() {
    let _guard = GLOBAL_BUS_TEST.lock().unwrap();
    let received = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&received);

    let id = mink_runtime::events::subscribe(move |event| {
        if let Event::LspServerStateChanged(change) = event {
            sink.lock().unwrap().push(change.state.clone());
        }
    });

    mink_runtime::events::dispatch(LspServerStateChanged {
        language: "csharp".to_string(),
        state: LspServerState::Running,
    });

    assert_eq!(received.lock().unwrap().as_slice(), &[LspServerState::Running]);
    assert!(mink_runtime::events::unsubscribe(id));
    assert!(!mink_runtime::events::unsubscribe(id));
}

struct RecordingListener {
    events: Mutex<Vec<Event>>,
}

impl EventListener for RecordingListener {
    fn on_event(&self, event: Event) {
        self.events.lock().unwrap().push(event);
    }
}

#[test]
fn foreign_listener_receives_typed_events_via_ffi() {
    let _guard = GLOBAL_BUS_TEST.lock().unwrap();
    let listener = Arc::new(RecordingListener {
        events: Mutex::new(Vec::new()),
    });
    let id = subscribe_events(listener.clone());

    let event = Event::GitCommitCreated(GitCommitCreated {
        repo_path: "/tmp/repo".to_string(),
        oid: "abc1234".to_string(),
        summary: "Add typed events".to_string(),
    });
    let notified = dispatch_event(event.clone());
    assert!(notified >= 1);
    assert_eq!(listener.events.lock().unwrap().as_slice(), &[event]);

    assert!(unsubscribe_events(id));
    assert!(!unsubscribe_events(id));

    dispatch_event(Event::Custom(CustomEvent::new("after", "")));
    assert_eq!(listener.events.lock().unwrap().len(), 1);
}

#[test]
fn scheduled_event_is_dispatched_from_background_thread() {
    let _guard = GLOBAL_BUS_TEST.lock().unwrap();
    let (sender, receiver) = mpsc::channel();
    let id = mink_runtime::events::subscribe(move |event| {
        if let Event::PluginEvent(plugin_event) = event {
            let _ = sender.send(plugin_event.clone());
        }
    });

    mink_runtime::events::schedule_delayed(
        Duration::from_millis(20),
        PluginEvent {
            plugin_id: "demo".to_string(),
            name: "Demo".to_string(),
            payload: "delayed".to_string(),
        },
    );

    let received = receiver
        .recv_timeout(Duration::from_secs(2))
        .expect("delayed event should arrive");
    assert_eq!(received.plugin_id, "demo");
    assert_eq!(received.payload, "delayed");
    assert!(mink_runtime::events::unsubscribe(id));
}
