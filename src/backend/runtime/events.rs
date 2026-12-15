use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};

/// Payload for [`Event::WorkspaceOpened`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct WorkspaceOpened {
    pub path: String,
}

/// Payload for [`Event::GitBranchChanged`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GitBranchChanged {
    pub repo_path: String,
    pub branch: String,
}

/// Payload for [`Event::GitCommitCreated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GitCommitCreated {
    pub repo_path: String,
    pub oid: String,
    pub summary: String,
}

/// Lifecycle state of a language server.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum LspServerState {
    Stopped,
    Starting,
    Running,
    Failed { reason: String },
}

/// Payload for [`Event::LspServerStateChanged`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LspServerStateChanged {
    pub language: String,
    pub state: LspServerState,
}

/// Payload for [`Event::LspDiagnosticsUpdated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LspDiagnosticsUpdated {
    pub language: String,
    pub uri: String,
    pub error_count: u32,
    pub warning_count: u32,
}

/// Payload for [`Event::PluginEvent`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginEvent {
    pub plugin_id: String,
    pub name: String,
    pub payload: String,
}

/// Escape hatch for dynamic / custom events not yet modelled as a variant.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CustomEvent {
    pub name: String,
    pub payload: String,
}

impl CustomEvent {
    pub fn new(name: impl Into<String>, payload: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            payload: payload.into(),
        }
    }
}

/// Typed event envelope transported across the Rust/Swift boundary.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum Event {
    WorkspaceOpened(WorkspaceOpened),
    GitBranchChanged(GitBranchChanged),
    GitCommitCreated(GitCommitCreated),
    LspServerStateChanged(LspServerStateChanged),
    LspDiagnosticsUpdated(LspDiagnosticsUpdated),
    PluginEvent(PluginEvent),
    Custom(CustomEvent),
}

/// Converts a typed payload into an [`Event`] for dispatching.
pub trait IntoEvent {
    fn into_event(self) -> Event;
}

impl IntoEvent for Event {
    fn into_event(self) -> Event {
        self
    }
}

impl IntoEvent for WorkspaceOpened {
    fn into_event(self) -> Event {
        Event::WorkspaceOpened(self)
    }
}

impl IntoEvent for GitBranchChanged {
    fn into_event(self) -> Event {
        Event::GitBranchChanged(self)
    }
}

impl IntoEvent for GitCommitCreated {
    fn into_event(self) -> Event {
        Event::GitCommitCreated(self)
    }
}

impl IntoEvent for LspServerStateChanged {
    fn into_event(self) -> Event {
        Event::LspServerStateChanged(self)
    }
}

impl IntoEvent for LspDiagnosticsUpdated {
    fn into_event(self) -> Event {
        Event::LspDiagnosticsUpdated(self)
    }
}

impl IntoEvent for PluginEvent {
    fn into_event(self) -> Event {
        Event::PluginEvent(self)
    }
}

impl IntoEvent for CustomEvent {
    fn into_event(self) -> Event {
        Event::Custom(self)
    }
}

/// Listener callback used by the Rust-side event bus.
pub type EventCallback = Arc<dyn Fn(&Event) + Send + Sync>;

/// Thread-safe in-process pub/sub bus.
#[derive(Default)]
pub struct EventBus {
    next_id: AtomicU64,
    listeners: Mutex<HashMap<u64, EventCallback>>,
}

impl EventBus {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers a listener and returns its subscription id.
    pub fn subscribe(&self, listener: EventCallback) -> u64 {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
        self.listeners
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, listener);
        id
    }

    /// Removes a listener; returns `true` if the subscription existed.
    pub fn unsubscribe(&self, subscription_id: u64) -> bool {
        self.listeners
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&subscription_id)
            .is_some()
    }

    /// Dispatches a typed event (or an [`Event`] value) to all current
    /// listeners and returns how many were notified. Listeners are snapshotted
    /// before invocation, so a listener may subscribe/unsubscribe/dispatch
    /// without deadlocking.
    pub fn dispatch(&self, event: impl IntoEvent) -> usize {
        let event = event.into_event();
        let listeners: Vec<EventCallback> = {
            let listeners = self
                .listeners
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            listeners.values().cloned().collect()
        };
        for listener in &listeners {
            listener(&event);
        }
        listeners.len()
    }

    pub fn listener_count(&self) -> usize {
        self.listeners
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .len()
    }
}

static EVENT_BUS: LazyLock<EventBus> = LazyLock::new(EventBus::new);

/// Subscribes a Rust listener to the global event bus.
pub fn subscribe(listener: impl Fn(&Event) + Send + Sync + 'static) -> u64 {
    EVENT_BUS.subscribe(Arc::new(listener))
}

/// Removes a listener from the global event bus.
pub fn unsubscribe(subscription_id: u64) -> bool {
    EVENT_BUS.unsubscribe(subscription_id)
}

/// Dispatches a typed event on the global event bus and returns the listener count.
pub fn dispatch(event: impl IntoEvent) -> usize {
    EVENT_BUS.dispatch(event)
}

/// Spawns a background thread that dispatches `event` after `delay`.
pub fn schedule_delayed(delay: std::time::Duration, event: impl IntoEvent + Send + 'static) {
    let event = event.into_event();
    std::thread::spawn(move || {
        std::thread::sleep(delay);
        dispatch(event);
    });
}

/// Number of listeners currently registered on the global event bus.
pub fn listener_count() -> usize {
    EVENT_BUS.listener_count()
}
