import Foundation

/// One usage-count state on a declaration. `.calculating` is deliberately
/// distinct from `.confirmed(0)`: a zero is an authoritative answer, while a
/// pending count is still being calculated.
public enum CodeLensCountState: Sendable, Equatable {
    case calculating
    case confirmed(Int)
    case capped(Int)
    case unsupported
    case stale

    public var isCalculating: Bool {
        if case .calculating = self { return true }
        return false
    }

    public var confirmedCount: Int? {
        switch self {
        case .confirmed(let count), .capped(let count): return max(0, count)
        default: return nil
        }
    }

    public var isConfirmedZero: Bool {
        confirmedCount == 0
    }

    public var isUnsupported: Bool {
        if case .unsupported = self { return true }
        return false
    }

    public var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
}

/// One actionable count in a CodeLens row.
public enum CodeLensSegment: Sendable, Equatable, Hashable {
    case references(Int)
    case cappedReferences(Int)
    case implementations(Int)

    public var count: Int {
        switch self {
        case .references(let count), .cappedReferences(let count), .implementations(let count): return count
        }
    }

    public var title: String {
        switch self {
        case .cappedReferences(let count): return "\(count)+ references"
        case .references(let count):
            return "\(count) \(count == 1 ? "reference" : "references")"
        case .implementations(let count):
            return "\(count) \(count == 1 ? "implementation" : "implementations")"
        }
    }

    public var action: CodeLensAction {
        switch self {
        case .references, .cappedReferences: return .references
        case .implementations: return .implementations
        }
    }
}

public enum CodeLensAction: Sendable, Equatable, Hashable {
    case references
    case implementations
    case runTest
    case runAllTests
    case cancelTestRun
    case inspectTestLens
}

/// A usage-count annotation attached to a declaration range, never to source
/// storage. `anchorAfterLine` matches the existing Workbench `CodeLensLine`
/// convention: it is the 0-based declaration line (equivalently the 1-based
/// number of the line immediately above the declaration).
public struct CodeLensAnnotation: Identifiable, Sendable, Equatable {
    public let id: String
    public let documentId: String?
    public let path: String
    public let name: String
    public let qualifiedName: String?
    public let kind: DocumentOutlineEntry.Kind
    public let range: LspRange
    public let documentVersion: Int
    public var references: CodeLensCountState
    var showsProgress = true
    public var implementations: CodeLensCountState
    public var testLens: InlineTestLens?
    public let isTestLensOnly: Bool

    public init(
        id: String,
        documentId: String? = nil,
        path: String,
        name: String,
        qualifiedName: String? = nil,
        kind: DocumentOutlineEntry.Kind,
        range: LspRange,
        documentVersion: Int,
        references: CodeLensCountState = .calculating,
        implementations: CodeLensCountState = .calculating,
        testLens: InlineTestLens? = nil,
        isTestLensOnly: Bool = false
    ) {
        self.id = id
        self.documentId = documentId
        self.path = path
        self.name = name
        self.qualifiedName = qualifiedName
        self.kind = kind
        self.range = range
        self.documentVersion = documentVersion
        self.references = references
        self.implementations = implementations
        self.testLens = testLens
        self.isTestLensOnly = isTestLensOnly
    }

    /// A declaration sits on 0-based line `range.start.line`, so its annotation
    /// row is anchored after the preceding line.
    public var anchorAfterLine: Int { range.start.line }

    /// Zero-based declaration line used for visibility culling.
    public var anchorLine: Int { range.start.line }

    public var isCalculating: Bool {
        showsProgress && !hasConfirmedCounts && (references.isCalculating || implementations.isCalculating)
    }

    public var hasConfirmedCounts: Bool {
        references.confirmedCount != nil || implementations.confirmedCount != nil
    }

    /// Stale responses are ignored by the controller; unsupported counts are
    /// hidden. A row remains visible while calculating, when it has at least
    /// one confirmed (including zero) count, or when an inline test lens is
    /// attached.
    public var isVisible: Bool {
        testLens != nil || isCalculating || hasConfirmedCounts
    }

    public var referencesText: String? {
        referenceSegment?.title
    }

    private var referenceSegment: CodeLensSegment? {
        if case .capped(let count) = references { return .cappedReferences(count) }
        return references.confirmedCount.map(CodeLensSegment.references)
    }

    public var implementationsText: String? {
        implementations.confirmedCount.map { CodeLensSegment.implementations($0).title }
    }

    public var segments: [CodeLensSegment] {
        guard !isCalculating else { return [] }
        var result: [CodeLensSegment] = []
        if let referenceSegment {
            result.append(referenceSegment)
        }
        if let implementations = implementations.confirmedCount {
            result.append(.implementations(implementations))
        }
        return result
    }

    public var accessibilitySummary: String {
        if isCalculating { return "Calculating…" }
        let parts = segments.map(\.title)
        return parts.isEmpty ? "No usage counts" : parts.joined(separator: " · ")
    }
}

/// One declaration parsed from the document text. Declarations are only data
/// derived from the outline; the editor text/lines are never rewritten.
public struct CodeLensDeclaration: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let path: String
    public let name: String
    public let qualifiedName: String
    public let kind: DocumentOutlineEntry.Kind
    public let range: LspRange
    public let documentVersion: Int

    public var anchorAfterLine: Int { range.start.line }

    public init(
        id: String,
        path: String,
        name: String,
        qualifiedName: String,
        kind: DocumentOutlineEntry.Kind,
        range: LspRange,
        documentVersion: Int
    ) {
        self.id = id
        self.path = path
        self.name = name
        self.qualifiedName = qualifiedName
        self.kind = kind
        self.range = range
        self.documentVersion = documentVersion
    }
}

enum CodeLensDeclarationBuilder {
    static func declarations(
        text: String,
        path: String,
        version: Int,
        language: DocumentLanguage = .csharp,
        lineStarts: [Int]? = nil
    ) -> [CodeLensDeclaration] {
        guard language == .csharp else { return [] }
        let outline = DocumentOutline.parse(text, language: language)
        guard !outline.isEmpty else { return [] }
        let lineStarts = lineStarts ?? DocumentEditorText.lineStarts(in: text)
        let ns = text as NSString
        var result: [CodeLensDeclaration] = []

        func isCountable(_ kind: DocumentOutlineEntry.Kind) -> Bool {
            switch kind {
            case .namespace, .module, .heading:
                return false
            case .type, .interface, .enumType, .method, .constructor,
                 .property, .field, .event:
                return true
            }
        }

        func visit(_ entries: [DocumentOutlineEntry], parents: [String]) {
            for entry in entries {
                let qualifiedParts = parents + [entry.name]
                let qualified = qualifiedParts.joined(separator: ".")
                if isCountable(entry.kind), entry.line >= 1, entry.line <= lineStarts.count {
                    let lineIndex = entry.line - 1
                    let lineStart = lineStarts[lineIndex]
                    let lineEnd: Int = {
                        if lineIndex + 1 < lineStarts.count {
                            return lineStarts[lineIndex + 1]
                        }
                        return ns.length
                    }()
                    let lineLength = max(0, min(lineEnd, ns.length) - lineStart)
                    let requestedColumn = max(0, entry.column - 1)
                    let startCharacter = min(requestedColumn, lineLength)
                    let identifierLength = (entry.name as NSString).length
                    let endCharacter = min(startCharacter + identifierLength, lineLength)
                    let range = LspRange(
                        start: LspPosition(line: lineIndex, character: startCharacter),
                        end: LspPosition(line: lineIndex, character: endCharacter)
                    )
                    let id = "\(path)|\(entry.kind.rawValue)|\(qualified)|\(entry.line):\(entry.column)"
                    result.append(
                        CodeLensDeclaration(
                            id: id,
                            path: path,
                            name: entry.name,
                            qualifiedName: qualified,
                            kind: entry.kind,
                            range: range,
                            documentVersion: version
                        )
                    )
                }
                if !entry.children.isEmpty {
                    visit(entry.children, parents: qualifiedParts)
                }
            }
        }
        visit(outline.entries, parents: [])
        return result
    }
}

// MARK: - Backend seam

struct CodeLensBackendSite: Sendable, Equatable {
    let id: String
    let path: String
    let range: LspRange
    let documentVersion: Int
}

struct CodeLensBackendCount: Sendable, Equatable {
    let id: String
    let path: String
    let range: LspRange
    let requestedVersion: Int
    let currentVersion: Int
    let message: String
    let references: CodeLensCountState
    var implementations: CodeLensCountState
}

protocol CodeLensBackend: Sendable {
    func usageCounts(declarations: [CodeLensBackendSite]) async throws -> [CodeLensBackendCount]
}
