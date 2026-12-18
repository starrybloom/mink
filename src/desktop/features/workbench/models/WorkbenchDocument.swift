import CoreGraphics
import Foundation

/// A colored token in a C# source line.
public struct SyntaxToken: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case plain
        case keyword
        case activeKeyword
        case type
        case symbol
        case interface
        case method
        case flow
        case number
        case string
        case comment
    }

    public let text: String
    public let kind: Kind
    /// Optional explicit zero-based column for Pencil-matched source layouts
    /// where a token is positioned independently of preceding token widths.
    public let columnOverride: Int?

    public init(_ text: String, _ kind: Kind, column: Int? = nil) {
        self.text = text
        self.kind = kind
        self.columnOverride = column
    }

    public var characterCount: Int { text.count }
}

/// One numbered source line with its syntax-colored tokens.
public struct CodeLine: Identifiable, Sendable, Equatable, Hashable {
    public let number: Int
    public let tokens: [SyntaxToken]
    public let isFoldable: Bool

    public var id: Int { number }
    public var text: String { tokens.map(\.text).joined() }

    public init(number: Int, tokens: [SyntaxToken], isFoldable: Bool = false) {
        self.number = number
        self.tokens = tokens
        self.isFoldable = isFoldable
    }
}

/// A metadata row rendered beneath a source line (references and test lens).
public struct CodeLensLine: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let anchorAfterLine: Int
    public let leadingText: String
    public let testsPassedText: String?
    public let actionsText: String?
    public let indentColumns: Int

    public init(
        id: String,
        anchorAfterLine: Int,
        leadingText: String,
        testsPassedText: String? = nil,
        actionsText: String? = nil,
        indentColumns: Int = 0
    ) {
        self.id = id
        self.anchorAfterLine = anchorAfterLine
        self.leadingText = leadingText
        self.testsPassedText = testsPassedText
        self.actionsText = actionsText
        self.indentColumns = indentColumns
    }
}

/// An inline debugger value annotation displayed after a line of code.
public struct InlineDebugHint: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let lineNumber: Int
    public let text: String
    /// Horizontal offset in points from the editor's leading edge.
    public let xOffset: CGFloat

    public init(id: String, lineNumber: Int, text: String, xOffset: CGFloat) {
        self.id = id
        self.lineNumber = lineNumber
        self.text = text
        self.xOffset = xOffset
    }
}

/// A vertical indentation guide rendered in the editor.
public struct EditorGuide: Identifiable, Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case scope
        case initializer
    }

    public let id: String
    public let kind: Kind
    public let x: CGFloat
    public let y: CGFloat
    public let height: CGFloat

    public init(id: String, kind: Kind, x: CGFloat, y: CGFloat, height: CGFloat) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.height = height
    }
}

/// A segment in the editor symbol-path bar.
public struct BreadcrumbSegment: Identifiable, Sendable, Equatable, Hashable {
    public enum Icon: String, Sendable, Hashable {
        case project
        case folder
        case fileCode
        case symbol
        case method
        case braces
    }

    public let id: String
    public let icon: Icon
    public let title: String
    public let isCurrent: Bool

    public init(id: String, icon: Icon, title: String, isCurrent: Bool = false) {
        self.id = id
        self.icon = icon
        self.title = title
        self.isCurrent = isCurrent
    }
}

/// An open source document with its editor state and source content.
public struct WorkbenchDocument: Identifiable, Sendable, Equatable {
    public package(set) var id: String
    /// Identity of this editing lifetime for recoverable-draft storage
    /// (`#24`). It is unique per created document and stays stable across
    /// saves/renames. Restoring a recovered draft into a new editing lifetime
    /// should assign a fresh value, or keep the stored draft's `id` only when
    /// also starting `recoveryRevision` above that draft's `revision`.
    public var recoveryID: String
    /// Monotonic text revision within this editing lifetime. The draft hooks
    /// increment it on every accepted text change. When restoring a draft
    /// under the same `recoveryID`, set this to at least the stored draft's
    /// `revision`; otherwise a later snapshot would be rejected as stale.
    public var recoveryRevision: Int
    public package(set) var fileURL: URL?
    public package(set) var baseline: DocumentFile?
    public package(set) var editableText: String?
    public var fileName: String
    public var iconKind: WorkspaceTreeIconKind
    public var breadcrumbs: [BreadcrumbSegment]
    public var codeLines: [CodeLine] {
        didSet {
            indentationStyle = Self.detectIndentation(codeLines)
            symbolAccessibility = Self.detectAccessibility(codeLines)
        }
    }
    public private(set) var indentationStyle: String?
    public private(set) var symbolAccessibility: String?
    public var codeLensLines: [CodeLensLine]
    public var breakpointLine: Int?
    public var pausedLine: Int?
    public var inlineDebugHints: [InlineDebugHint]
    public var editorGuides: [EditorGuide]
    public var cursorLine: Int
    public var cursorColumn: Int
    /// UTF-16 text selection for the active editor session, or `nil` when only
    /// the caret line/column is known.
    public var selection: WorkbenchSelection?
    public var encoding: String
    public var lineEnding: String
    public var language: String
    public var sdkLabel: String
    public var scrollOffset: CGFloat
    public var isDirty: Bool
    public var isPinned: Bool

    public init(
        id: String,
        fileName: String,
        iconKind: WorkspaceTreeIconKind = .csharp,
        breadcrumbs: [BreadcrumbSegment] = [],
        codeLines: [CodeLine] = [],
        codeLensLines: [CodeLensLine] = [],
        breakpointLine: Int? = nil,
        pausedLine: Int? = nil,
        inlineDebugHints: [InlineDebugHint] = [],
        editorGuides: [EditorGuide] = [],
        cursorLine: Int = 1,
        cursorColumn: Int = 1,
        selection: WorkbenchSelection? = nil,
        encoding: String = "UTF-8",
        lineEnding: String = "LF",
        language: String? = nil,
        sdkLabel: String? = nil,
        scrollOffset: CGFloat = 0,
        isDirty: Bool = false,
        isPinned: Bool = false,
        recoveryID: String = UUID().uuidString,
        recoveryRevision: Int = 0
    ) {
        let resolvedLanguage = language ?? Self.defaultLanguage(
            for: fileName,
            iconKind: iconKind
        )
        self.id = id
        self.fileName = fileName
        self.iconKind = iconKind
        self.breadcrumbs = breadcrumbs
        self.codeLines = codeLines
        indentationStyle = Self.detectIndentation(codeLines)
        symbolAccessibility = Self.detectAccessibility(codeLines)
        self.codeLensLines = codeLensLines
        self.breakpointLine = breakpointLine
        self.pausedLine = pausedLine
        self.inlineDebugHints = inlineDebugHints
        self.editorGuides = editorGuides
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.selection = selection
        self.encoding = encoding
        self.lineEnding = lineEnding
        self.language = resolvedLanguage
        self.sdkLabel = sdkLabel ?? Self.defaultSDKLabel(for: fileName)
        self.scrollOffset = scrollOffset
        self.isDirty = isDirty
        self.isPinned = isPinned
        self.recoveryID = recoveryID
        self.recoveryRevision = recoveryRevision
    }

    /// The cursor position formatted for the global status strip.
    public var cursorLabel: String {
        "Ln \(cursorLine), Col \(cursorColumn)"
    }

    public var lineCount: Int { codeLines.count }

    // MARK: - Document-derived metadata (#772, #777)

    /// Detected indentation style (`Tabs`, `2 spaces`, `4 spaces`, …) from the
    /// first indented source line. `nil` when the document has no indented
    /// content yet; callers should avoid presenting a fabricated value.
    private static func detectIndentation(_ codeLines: [CodeLine]) -> String? {
        for line in codeLines {
            let text = line.text
            guard !text.isEmpty else { continue }
            if text.hasPrefix("\t") {
                return "Tabs"
            }
            let spaces = text.prefix(while: { $0 == " " }).count
            if spaces > 0 {
                return "\(spaces) spaces"
            }
        }
        return nil
    }

    /// Compact indentation description used by the global status strip.
    public var indentationLabel: String {
        guard let style = indentationStyle else { return "Spaces: 4" }
        if style == "Tabs" { return "Tabs" }
        let count = style.split(separator: " ").first.map(String.init) ?? "4"
        return "Spaces: \(count)"
    }

    /// Best-effort access modifier found on the first declaration line. Used by
    /// the Properties inspector when no symbol index is available.
    private static func detectAccessibility(_ codeLines: [CodeLine]) -> String? {
        let modifiers: Set<String> = [
            "public", "private", "internal", "protected", "fileprivate", "open", "package",
        ]
        for line in codeLines {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("//"),
                  !trimmed.hasPrefix("/*"),
                  !trimmed.hasPrefix("*"),
                  !trimmed.hasPrefix("using "),
                  !trimmed.hasPrefix("namespace ") else { continue }
            let words = trimmed
                .split(whereSeparator: { !$0.isLetter })
                .prefix(4)
                .map(String.init)
            if let match = words.first(where: { modifiers.contains($0) }) {
                return match
            }
        }
        return nil
    }

    /// Build action inferred from the document type without fabricating a
    /// project configuration.
    public var inferredBuildAction: String {
        fileName.lowercased().hasSuffix(".cs") ? "Compile" : "Content"
    }

    /// Ordered, non-empty metric components derived from this document.
    public var statusDocumentMetrics: [String] {
        var metrics = [cursorLabel, indentationLabel]
        if !encoding.isEmpty { metrics.append(encoding) }
        if !lineEnding.isEmpty { metrics.append(lineEnding) }
        if !language.isEmpty { metrics.append(language) }
        if !sdkLabel.isEmpty { metrics.append(sdkLabel) }
        return metrics
    }

    /// Full document metrics line for the 24pt checkpoint status strip.
    public var statusMetricsText: String {
        let metrics = statusDocumentMetrics
        guard let cursor = metrics.first else { return "" }
        let separator = String(repeating: " ", count: 7)
        let cursorPadding = String(repeating: " ", count: max(1, 18 - cursor.count))
        let remainder = metrics.dropFirst().joined(separator: separator)
        return remainder.isEmpty ? cursor : cursor + cursorPadding + remainder
    }

    /// Compact metrics line used by 720pt compact windows.
    public var compactStatusMetricsText: String {
        var compact = Array(statusDocumentMetrics.prefix(2))
        if !language.isEmpty { compact.append(language) }
        return compact.joined(separator: String(repeating: " ", count: 7))
    }

    /// Human-readable encoding detail for the status detail popover.
    public var encodingDetail: String {
        switch encoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "utf-8":
            return "UTF-8 without byte order mark"
        case "utf-8 with bom":
            return "UTF-8 with byte order mark"
        case "utf-16":
            return "UTF-16"
        case "ascii":
            return "ASCII"
        default:
            return encoding
        }
    }

    /// Human-readable line-ending detail for the status detail popover.
    public var lineEndingDetail: String {
        switch lineEnding.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "CRLF":
            return "Windows line endings (CRLF)"
        case "CR":
            return "Classic Mac line endings (CR)"
        case "", "LF":
            return "Unix line endings (LF)"
        default:
            return "\(lineEnding) line endings"
        }
    }

    /// Complete document detail summary displayed by the status detail popover.
    public var statusDetailText: String {
        "\(encodingDetail) · \(lineEndingDetail)"
    }

    private static func defaultLanguage(
        for fileName: String,
        iconKind: WorkspaceTreeIconKind
    ) -> String {
        let name = fileName.lowercased()
        let ext = (fileName as NSString).pathExtension.lowercased()
        if name == ".gitignore" || name == ".gitattributes" { return "Git" }
        if name == ".editorconfig" { return "EditorConfig" }
        switch ext {
        case "cs": return "C#"
        case "swift": return "Swift"
        case "rs": return "Rust"
        case "json": return "JSON"
        case "md", "markdown": return "Markdown"
        case "yml", "yaml": return "YAML"
        case "sln": return "Solution"
        case "csproj": return "MSBuild"
        case "props", "targets", "config", "xml": return "XML"
        case "txt", "text": return "Plain Text"
        default: break
        }
        switch iconKind {
        case .csharp: return "C#"
        case .braces: return "JSON"
        case .fileText, .fileCode: return "Plain Text"
        default: return "Plain Text"
        }
    }

    private static func defaultSDKLabel(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "cs", "sln", "csproj", "props", "targets":
            return ".NET 9.0"
        case "swift":
            return "Swift"
        case "rs":
            return "Rust"
        default:
            return ""
        }
    }
}
