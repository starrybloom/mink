import Foundation

/// Editor commands routed to the completion and Quick Info controllers.
public enum EditorAssistanceKey: Sendable, Equatable {
    case moveUp
    case moveDown
    case accept
    case dismiss
    case showCompletion
    case showQuickInfo
}
