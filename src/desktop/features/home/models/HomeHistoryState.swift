import Foundation

/// Lifecycle state of the Home screen's recent-workspaces history read (#782).
public enum HomeHistoryState: Hashable, Sendable {
    public static let defaultUnavailableMessage = "You can still open a project directly."

    case loaded
    case loading
    case unavailable(message: String)

    public static var unavailable: HomeHistoryState {
        .unavailable(message: defaultUnavailableMessage)
    }

    public var isLoaded: Bool {
        if case .loaded = self {
            return true
        }
        return false
    }

    public var isLoading: Bool {
        if case .loading = self {
            return true
        }
        return false
    }

    public var isUnavailable: Bool {
        if case .unavailable = self {
            return true
        }
        return false
    }

    public var unavailableMessage: String? {
        if case let .unavailable(message) = self {
            return message
        }
        return nil
    }
}
