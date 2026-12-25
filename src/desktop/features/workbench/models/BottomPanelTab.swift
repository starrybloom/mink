import Foundation

/// Tabs in the collapsible bottom panel.
public enum BottomPanelTab: String, Sendable, Hashable, CaseIterable, Identifiable {
    case debugConsole
    case build
    case issues
    case terminal
    case debugTools

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .debugConsole:
            return "Debug Console"
        case .build:
            return "Build"
        case .issues:
            return "Issues"
        case .terminal:
            return "Terminal"
        case .debugTools:
            return "Debug Tools"
        }
    }

    public var accessibilityIdentifier: String {
        "workbench.bottomPanel.tab.\(rawValue)"
    }
}

/// Category styling for a Debug Console row.
public enum ConsoleLogCategory: String, Sendable, Hashable {
    case build
    case debug
    case info
    case pause

    public var label: String {
        switch self {
        case .build:
            return "build"
        case .debug:
            return "debug"
        case .info:
            return "info"
        case .pause:
            return "pause"
        }
    }
}

/// One timestamped row in the Debug Console.
public struct ConsoleLogEntry: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let timestamp: String
    public let category: ConsoleLogCategory
    public let message: String
    public let isEmphasized: Bool

    public init(
        id: String,
        timestamp: String,
        category: ConsoleLogCategory,
        message: String,
        isEmphasized: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.message = message
        self.isEmphasized = isEmphasized
    }

    public var categoryLabel: String { category.label }
}
