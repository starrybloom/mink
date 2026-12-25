//! Runtime domain: process bootstrap, version metadata, and the event bus.

uniffi::setup_scaffolding!();

pub mod capability;
pub mod debug;
pub mod dotnet;
pub mod events;
pub mod info;
pub mod nuget;
pub mod testing;
pub mod tools;

use std::sync::Arc;

use events::Event;

pub use capability::ToolStatus;
pub use tools::{ToolListener, WorkspaceTools};

/// Listener implemented by the foreign side (Swift) to receive typed backend
/// events.
///
/// Callbacks may be invoked synchronously on the thread that dispatched the
/// event; hop to the main actor before touching UI state.
#[uniffi::export(with_foreign)]
pub trait EventListener: Send + Sync {
    fn on_event(&self, event: Event);
}

/// Returns runtime metadata as a JSON string.
#[uniffi::export]
pub fn runtime_init() -> String {
    info::runtime_info()
}

/// Dispatches a typed event to every listener (Rust and Swift) and returns how
/// many listeners were notified.
#[uniffi::export]
pub fn dispatch_event(event: Event) -> u32 {
    events::dispatch(event) as u32
}

/// Schedules the example event that the backend dispatches 10 seconds after
/// this call, on a background thread.
#[uniffi::export]
pub fn schedule_demo_event() {
    events::schedule_delayed(
        std::time::Duration::from_secs(10),
        events::CustomEvent::new("demo.timer", "Hello from Rust after 10 seconds!"),
    );
}

/// Subscribes a Swift listener to the backend event bus and returns a
/// subscription id for [`unsubscribe_events`].
#[uniffi::export]
pub fn subscribe_events(listener: Arc<dyn EventListener>) -> u64 {
    events::subscribe(move |event| listener.on_event(event.clone()))
}

/// Cancels a listener subscription; returns `true` if the subscription existed.
#[uniffi::export]
pub fn unsubscribe_events(subscription_id: u64) -> bool {
    events::unsubscribe(subscription_id)
}
