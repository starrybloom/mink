import Foundation

/// Editor commands routed to the language services.
public enum EditorAssistanceKey: Sendable, Equatable {
    case moveUp
    case moveDown
    case accept
    case dismiss
    case showCompletion
    case quickActions
    case formatSelection
    case showQuickInfo
    case renameSymbol
}
