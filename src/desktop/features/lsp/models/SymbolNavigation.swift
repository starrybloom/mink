import Foundation

/// The symbol navigation operations offered by the editor (#72, #74, #75).
public enum NavigationKind: String, Sendable, Equatable, CaseIterable {
    case definition
    case implementation
    case typeDefinition

    public var title: String {
        switch self {
        case .definition: return "Go to Definition"
        case .implementation: return "Go to Implementation"
        case .typeDefinition: return "Go to Type Definition"
        }
    }

    public var pickerWidth: CGFloat {
        switch self {
        case .implementation: return 476
        case .definition, .typeDefinition: return 350
        }
    }

    /// Empty-result explanation naming the requested operation and symbol.
    public func emptyMessage(for symbol: String) -> String {
        let name = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.isEmpty ? "this symbol" : name
        switch self {
        case .definition:
            return "No definition found for ‘\(label)’."
        case .implementation:
            return "No implementations found for ‘\(label)’."
        case .typeDefinition:
            return "No type definition is available for ‘\(label)’."
        }
    }

    public static let unsupportedMessage = "The active language service doesn’t support this operation."

    public static func unavailableMessage(fileName: String) -> String {
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Skipped \(name.isEmpty ? "the file" : name) because the file is unavailable."
    }
}

/// One destination for definition, implementation, type definition and
/// reference rows. Positions are zero-based LSP UTF-16 positions.
public struct NavigationTarget: Identifiable, Sendable, Equatable, Hashable {
    public let uri: String
    public let path: String?
    public let fileName: String
    public let project: String?
    public let folder: String?
    public let line: Int
    public let character: Int
    public let symbol: String
    public let detail: String?
    public let range: LspRange?

    public var id: String {
        "\(uri)|\(line)|\(character)|\(symbol)"
    }

    /// One-based display line matching the location picker and peek header.
    public var displayLine: Int { line + 1 }

    public var contextPath: String {
        [project, folder, fileName]
            .compactMap { value -> String? in
                guard let value else { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            .joined(separator: " / ")
    }

    public var locationLabel: String {
        "\(contextPath) · \(displayLine)"
    }

    public init(
        uri: String,
        path: String? = nil,
        fileName: String,
        project: String? = nil,
        folder: String? = nil,
        line: Int,
        character: Int,
        symbol: String,
        detail: String? = nil,
        range: LspRange? = nil
    ) {
        self.uri = uri
        self.path = path
        self.fileName = fileName
        self.project = project
        self.folder = folder
        self.line = max(0, line)
        self.character = max(0, character)
        self.symbol = symbol
        self.detail = detail
        self.range = range
    }

    /// Removes leading declaration modifiers that the design omits from
    /// picker rows (`public async Task...` → `Task...`, keeping `partial`).
    public static func declarationSummary(from preview: String) -> String {
        var words = preview
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)
        let strip: Set<String> = [
            "public", "private", "protected", "internal", "file",
            "static", "async", "sealed", "abstract", "virtual", "override",
            "extern", "unsafe", "new", "required", "readonly",
        ]
        while let first = words.first, strip.contains(first), words.count > 1 {
            words.removeFirst()
        }
        var summary = words.joined(separator: " ")
        for marker in [" => ", " {"] {
            if let range = summary.range(of: marker) {
                summary = String(summary[..<range.lowerBound])
            }
        }
        return summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Result of a definition, implementation or type-definition lookup.
/// `targets.isEmpty && !isUnsupported` is a successful empty search.
public struct SymbolNavigationResult: Sendable, Equatable {
    public let targets: [NavigationTarget]
    public let originSymbol: String
    public let isUnsupported: Bool
    public let isTruncated: Bool

    public init(
        targets: [NavigationTarget],
        originSymbol: String = "",
        isUnsupported: Bool = false,
        isTruncated: Bool = false
    ) {
        self.targets = targets
        self.originSymbol = originSymbol
        self.isUnsupported = isUnsupported
        self.isTruncated = isTruncated
    }

    public static func unsupported(originSymbol: String = "") -> SymbolNavigationResult {
        SymbolNavigationResult(targets: [], originSymbol: originSymbol, isUnsupported: true)
    }
}

/// A bounded source excerpt around one peek destination.
public struct PeekDefinitionPreview: Sendable, Equatable {
    public let target: NavigationTarget
    public let startLine: Int
    public let lines: [String]
    public let focusRange: LspRange?
    public let truncated: Bool

    public init(
        target: NavigationTarget,
        startLine: Int,
        lines: [String],
        focusRange: LspRange? = nil,
        truncated: Bool = false
    ) {
        self.target = target
        self.startLine = max(0, startLine)
        self.lines = lines
        self.focusRange = focusRange
        self.truncated = truncated
    }
}

public struct SymbolPeekResult: Sendable, Equatable {
    public let navigation: SymbolNavigationResult
    public let previews: [PeekDefinitionPreview]

    public init(navigation: SymbolNavigationResult, previews: [PeekDefinitionPreview]) {
        self.navigation = navigation
        self.previews = previews
    }

    public static func unsupported(originSymbol: String = "") -> SymbolPeekResult {
        SymbolPeekResult(navigation: .unsupported(originSymbol: originSymbol), previews: [])
    }
}

/// Visible state for the symbol location picker (#72, #74).
public struct NavigationPickerState: Identifiable, Equatable {
    public let id: UUID
    public let kind: NavigationKind
    public let symbol: String
    public let targets: [NavigationTarget]
    public let isTruncated: Bool
    public var selectedIndex: Int {
        didSet {
            let clamped = min(max(0, selectedIndex), max(0, targets.count - 1))
            if selectedIndex != clamped { selectedIndex = clamped }
        }
    }
    /// Preview lines keyed by `NavigationTarget.id` (two source lines).
    public var previews: [String: [String]]
    public var pendingPreviewIDs: Set<String>

    public init(
        id: UUID = UUID(),
        kind: NavigationKind,
        symbol: String,
        targets: [NavigationTarget],
        isTruncated: Bool = false,
        selectedIndex: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.symbol = symbol
        self.targets = targets
        self.isTruncated = isTruncated
        self.selectedIndex = min(max(0, selectedIndex), max(0, targets.count - 1))
        self.previews = [:]
        self.pendingPreviewIDs = []
    }

    public var selectedTarget: NavigationTarget? {
        guard targets.indices.contains(selectedIndex) else { return nil }
        return targets[selectedIndex]
    }

    public var title: String {
        "\(kind.title) · \(symbol)"
    }

    public var countLabel: String {
        let count = targets.count
        let suffix = isTruncated ? "+" : ""
        return count == 1 ? "1 location" : "\(count)\(suffix) locations"
    }

    public var footerHint: String {
        "↑↓  Navigate       Return  Open       Escape  Cancel"
    }

    public func previewLines(for target: NavigationTarget) -> [String]? {
        previews[target.id]
    }
}

/// Visible state for the Peek Definition panel (#77).
public struct PeekPresentation: Identifiable, Equatable {
    public let id: UUID
    public let target: NavigationTarget
    public let startLine: Int
    public let lines: [String]
    public let focusRange: LspRange?
    public let truncated: Bool

    public init(
        id: UUID = UUID(),
        target: NavigationTarget,
        startLine: Int,
        lines: [String],
        focusRange: LspRange? = nil,
        truncated: Bool = false
    ) {
        self.id = id
        self.target = target
        self.startLine = max(0, startLine)
        self.lines = lines
        self.focusRange = focusRange
        self.truncated = truncated
    }

    public var title: String { target.fileName }

    /// Header context with the design's spaced separators.
    public var headerContext: String {
        let parts = [target.project, target.folder]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let context = parts.isEmpty ? target.fileName : parts.joined(separator: "   /   ")
        return "\(context)    ·    \(target.displayLine)"
    }

    /// Highlight column range (UTF-16 offsets within the line) for a line index.
    public func highlightRange(forLineIndex index: Int) -> (lineIndex: Int, start: Int, length: Int)? {
        guard index >= 0, index < lines.count else { return nil }
        if let focusRange {
            let local = focusRange.start.line - startLine
            guard local == index, focusRange.end.line == focusRange.start.line else {
                return nil
            }
            let length = max(0, focusRange.end.character - focusRange.start.character)
            guard length > 0 else { return nil }
            return (local, max(0, focusRange.start.character), length)
        }
        // Fall back to highlighting the declaration symbol on its line.
        let local = target.line - startLine
        guard local == index else { return nil }
        let line = lines[local] as NSString
        let name = target.symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let found = line.range(of: name)
        if found.location != NSNotFound {
            return (local, found.location, found.length)
        }
        return nil
    }
}

/// Brief feedback message for unavailable or empty navigation (#72, #73, #74, #75).
public struct NavigationFeedback: Identifiable, Equatable {
    public let id: UUID
    public let message: String

    public init(id: UUID = UUID(), message: String) {
        self.id = id
        self.message = message
    }
}
