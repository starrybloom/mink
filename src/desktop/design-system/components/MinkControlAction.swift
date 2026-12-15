import Foundation

/// A shared activation helper for controls and buttons.
///
/// The action runs exactly once per `perform()` call while enabled and is
/// ignored when disabled or when derived from the `.disabled` state.
public struct MinkControlAction: Sendable {
    public let isEnabled: Bool
    private let handler: @MainActor @Sendable () -> Void

    public init(
        isEnabled: Bool = true,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        self.isEnabled = isEnabled
        self.handler = action
    }

    public init(
        state: MinkInteractionState,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        self.init(isEnabled: state.allowsActivation, action: action)
    }

    /// Invokes the wrapped action once when enabled. Returns whether the action
    /// ran.
    @MainActor
    @discardableResult
    public func perform() -> Bool {
        guard isEnabled else { return false }
        handler()
        return true
    }

    @MainActor
    public func action(for state: MinkInteractionState) -> MinkControlAction {
        MinkControlAction(isEnabled: state.allowsActivation && isEnabled, action: handler)
    }
}
