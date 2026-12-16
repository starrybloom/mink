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
    public let id: String
    public var fileName: String
    public var iconKind: WorkspaceTreeIconKind
    public var breadcrumbs: [BreadcrumbSegment]
    public var codeLines: [CodeLine]
    public var codeLensLines: [CodeLensLine]
    public var breakpointLine: Int?
    public var pausedLine: Int?
    public var inlineDebugHints: [InlineDebugHint]
    public var editorGuides: [EditorGuide]
    public var cursorLine: Int
    public var cursorColumn: Int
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
        encoding: String = "UTF-8",
        lineEnding: String = "LF",
        language: String = "C#",
        sdkLabel: String = ".NET 9.0",
        scrollOffset: CGFloat = 0,
        isDirty: Bool = false,
        isPinned: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.iconKind = iconKind
        self.breadcrumbs = breadcrumbs
        self.codeLines = codeLines
        self.codeLensLines = codeLensLines
        self.breakpointLine = breakpointLine
        self.pausedLine = pausedLine
        self.inlineDebugHints = inlineDebugHints
        self.editorGuides = editorGuides
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.encoding = encoding
        self.lineEnding = lineEnding
        self.language = language
        self.sdkLabel = sdkLabel
        self.scrollOffset = scrollOffset
        self.isDirty = isDirty
        self.isPinned = isPinned
    }

    /// The cursor position formatted for the global status strip.
    public var cursorLabel: String {
        "Ln \(cursorLine), Col \(cursorColumn)"
    }

    public var lineCount: Int { codeLines.count }
}
