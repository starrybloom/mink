import Foundation
import MinkRuntime

/// Swift-facing pub/sub bridge over the Rust backend event bus.
///
/// Supports both directions:
/// - Swift dispatches: `dispatch(_:)` (typed payload or `BackendEvent`)
/// - Swift listens: `subscribe(_:)` / `subscribe(Type.self, handler:)` / `unsubscribe(_:)`
///
/// Listener closures may be invoked on any thread (usually the dispatching
/// thread); hop to `@MainActor` before updating UI state.
public final class EventService: @unchecked Sendable {
    public struct Subscription: Hashable, Sendable {
        public let id: UInt64

        fileprivate init(id: UInt64) {
            self.id = id
        }
    }

    private final class ListenerAdapter: EventListener, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable (BackendEvent) -> Void)?

        init(handler: @escaping @Sendable (BackendEvent) -> Void) {
            self.handler = handler
        }

        func onEvent(event: Event) {
            let handler = lock.withLock { self.handler }
            handler?(event)
        }

        func cancel() {
            lock.withLock { handler = nil }
        }
    }

    private let lock = NSLock()
    private var adapters: [UInt64: ListenerAdapter] = [:]

    public init() {}

    /// Subscribes `handler` to every backend event.
    @discardableResult
    public func subscribe(
        _ handler: @escaping @Sendable (BackendEvent) -> Void
    ) -> Subscription {
        let adapter = ListenerAdapter(handler: handler)
        let id = subscribeEvents(listener: adapter)
        lock.withLock { adapters[id] = adapter }
        return Subscription(id: id)
    }

    /// Subscribes `handler` only to events carrying the payload type `E`.
    @discardableResult
    public func subscribe<E: TypedEventPayload>(
        _ type: E.Type,
        handler: @escaping @Sendable (E) -> Void
    ) -> Subscription {
        subscribe { event in
            if let payload = E(event) {
                handler(payload)
            }
        }
    }

    /// Cancels a subscription; further events are not delivered.
    public func unsubscribe(_ subscription: Subscription) {
        let adapter = lock.withLock { adapters.removeValue(forKey: subscription.id) }
        adapter?.cancel()
        _ = unsubscribeEvents(subscriptionId: subscription.id)
    }

    /// Dispatches a raw backend event to all listeners (Swift and Rust).
    @discardableResult
    public func dispatch(_ event: BackendEvent) -> UInt32 {
        dispatchEvent(event: event)
    }

    /// Dispatches a typed payload to all listeners (Swift and Rust).
    @discardableResult
    public func dispatch<E: TypedEventPayload>(_ event: E) -> UInt32 {
        dispatch(event.event)
    }
}
