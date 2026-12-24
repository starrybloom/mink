import CoreGraphics
import Foundation

/// The single source of truth for a document's language (`#47`).
///
/// Both the document's displayed `language` string and the syntax tokenizer's
/// lexer are derived from this resolver so they can never disagree. Resolution
/// is case-insensitive on the file name and falls back to Plain Text for
/// unknown formats.
public enum DocumentLanguage: String, Sendable, Hashable, CaseIterable {
    case csharp = "C#"
    case razor = "Razor"
    case swift = "Swift"
    case rust = "Rust"
    case json = "JSON"
    case jsonc = "JSONC"
    case yaml = "YAML"
    case toml = "TOML"
    case markdown = "Markdown"
    case typescript = "TypeScript"
    case tsx = "TSX"
    case javascript = "JavaScript"
    case jsx = "JSX"
    case xml = "XML"
    case msbuild = "MSBuild"
    case html = "HTML"
    case css = "CSS"
    case sql = "SQL"
    case graphql = "GraphQL"
    case protobuf = "Protocol Buffers"
    case shell = "Shell"
    case dockerfile = "Dockerfile"
    case patch = "Patch"
    case solution = "Solution"
    case plainText = "Plain Text"
    case git = "Git"
    case editorConfig = "EditorConfig"
    case fsharp = "F#"
    case visualBasic = "Visual Basic"

    public var displayName: String { rawValue }

    /// Resolves a language from a file name (extension is matched
    /// case-insensitively). Dotfiles such as `.gitignore` and
    /// `.editorconfig` are recognized by name. Unknown extensions resolve to
    /// Plain Text; when there is no extension at all, the workspace icon kind
    /// supplies a conservative C#/JSON hint.
    public init(fileName: String, iconKind: WorkspaceTreeIconKind? = nil) {
        let baseName = (fileName as NSString).lastPathComponent.lowercased()
        if baseName == ".gitignore" || baseName == ".gitattributes" {
            self = .git
            return
        }
        if baseName == ".editorconfig" {
            self = .editorConfig
            return
        }
        if baseName == ".bashrc" || baseName == ".zshrc" || baseName == ".profile" {
            self = .shell
            return
        }
        if baseName == "dockerfile"
            || baseName.hasPrefix("dockerfile.")
            || baseName.hasSuffix(".dockerfile") {
            self = .dockerfile
            return
        }
        let ext = (baseName as NSString).pathExtension
        if let resolved = Self.language(forExtension: ext) {
            self = resolved
            return
        }
        if ext.isEmpty {
            switch iconKind {
            case .csharp:
                self = .csharp
            case .braces:
                self = .json
            default:
                self = .plainText
            }
            return
        }
        self = .plainText
    }

    /// Resolves a language for a URL using its last path component.
    public init(url: URL) {
        self.init(fileName: url.lastPathComponent)
    }

    private static func language(forExtension ext: String) -> DocumentLanguage? {
        switch ext {
        case "cs", "csx": return .csharp
        case "razor", "cshtml": return .razor
        case "swift": return .swift
        case "rs": return .rust
        case "json": return .json
        case "jsonc": return .jsonc
        case "yml", "yaml": return .yaml
        case "toml": return .toml
        case "md", "markdown", "mdx": return .markdown
        case "ts", "mts", "cts": return .typescript
        case "tsx": return .tsx
        case "js", "mjs", "cjs": return .javascript
        case "jsx": return .jsx
        case "xml", "xaml", "props", "targets", "config", "svg", "resx", "nuspec", "plist":
            return .xml
        case "csproj", "fsproj", "vbproj", "proj": return .msbuild
        case "html", "htm": return .html
        case "css", "scss", "less": return .css
        case "sql": return .sql
        case "graphql", "gql": return .graphql
        case "proto": return .protobuf
        case "sh", "bash", "zsh", "ksh", "bashrc", "zshrc", "profile": return .shell
        case "patch", "diff": return .patch
        case "sln", "slnx": return .solution
        case "fs": return .fsharp
        case "vb": return .visualBasic
        case "txt", "text": return .plainText
        default: return nil
        }
    }
}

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
        case tag
        case attribute
        case punctuation
        case constant
        case diffAdded
        case diffRemoved
        case diffHeader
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
    /// Whole-line background treatment used by diff-style companion languages.
    public enum LineHighlightKind: String, Sendable, Hashable {
        case none
        case diffAdded
        case diffRemoved
    }

    public let number: Int
    public let tokens: [SyntaxToken]
    public let isFoldable: Bool
    public let highlightKind: LineHighlightKind

    public var id: Int { number }
    public var text: String { tokens.map(\.text).joined() }

    public init(
        number: Int,
        tokens: [SyntaxToken],
        isFoldable: Bool = false,
        highlightKind: LineHighlightKind = .none
    ) {
        self.number = number
        self.tokens = tokens
        self.isFoldable = isFoldable
        self.highlightKind = highlightKind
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
    /// Explicit language chosen for this document (for example from the
    /// status bar language picker). When set it overrides file-name
    /// resolution for tokenization and outline derivation.
    public var languageOverride: DocumentLanguage? = nil
    public var breadcrumbs: [BreadcrumbSegment]
    package var tokenizedLanguage: DocumentLanguage?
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
        recoveryRevision: Int = 0,
        languageOverride: DocumentLanguage? = nil
    ) {
        let resolvedLanguage = language ?? (
            languageOverride ?? DocumentLanguage(fileName: fileName, iconKind: iconKind)
        ).displayName
        self.id = id
        self.fileName = fileName
        self.iconKind = iconKind
        self.languageOverride = languageOverride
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

    /// Resolved language shared with the syntax tokenizer (`#47`).
    public var documentLanguage: DocumentLanguage {
        languageOverride ?? DocumentLanguage(fileName: fileName, iconKind: iconKind)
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
