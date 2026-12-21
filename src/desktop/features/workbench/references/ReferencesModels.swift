import Foundation

/// Scope offered by the References panel. The Roslyn backend currently keeps
/// every search scoped to the whole solution; the value stays attached to the
/// query so a tab switch never changes what the panel says it is searching.
public enum ReferenceScope: String, Sendable, Hashable, CaseIterable, Codable {
    case entireSolution = "solution"

    public var title: String {
        switch self {
        case .entireSolution: return "Entire Solution"
        }
    }
}

/// A source line split around the matched identifier so the row can highlight
/// the exact occurrence without rebuilding the preview during layout.
public struct ReferencePreview: Sendable, Equatable, Hashable {
    public let prefix: String
    public let match: String
    public let suffix: String
    public let lineText: String

    public init(prefix: String, match: String, suffix: String) {
        self.prefix = prefix
        self.match = match
        self.suffix = suffix
        self.lineText = prefix + match + suffix
    }

    public init(lineText: String, range: LspRange, symbol: String = "") {
        let resolved = Self.resolve(lineText: lineText, range: range, symbol: symbol)
        self.prefix = resolved.prefix
        self.match = resolved.match
        self.suffix = resolved.suffix
        self.lineText = resolved.lineText
    }

    private static func resolve(
        lineText: String,
        range: LspRange,
        symbol: String
    ) -> ReferencePreview {
        let preview = lineText
        let ns = preview as NSString
        let length = ns.length
        let loweredSymbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines)

        func occurrence(at location: Int, length matchLength: Int) -> ReferencePreview? {
            guard location >= 0, location <= length else { return nil }
            let clampedLength = min(max(0, matchLength), length - location)
            guard clampedLength > 0 else { return nil }
            let prefix = ns.substring(to: location)
            let match = ns.substring(with: NSRange(location: location, length: clampedLength))
            let suffix = ns.substring(from: location + clampedLength)
            return ReferencePreview(prefix: prefix, match: match, suffix: suffix)
        }

        if range.start.line == range.end.line {
            let rawLength = max(0, range.end.character - range.start.character)
            let symbolLength = (loweredSymbol as NSString).length
            let expectedLength = rawLength > 0 ? rawLength : symbolLength
            if !loweredSymbol.isEmpty {
                var candidates: [Int] = []
                var search = NSRange(location: 0, length: length)
                while search.length > 0 {
                    let found = ns.range(of: loweredSymbol, options: [], range: search)
                    if found.location == NSNotFound { break }
                    candidates.append(found.location)
                    let next = NSMaxRange(found)
                    guard next < length else { break }
                    search = NSRange(location: next, length: length - next)
                }
                if let chosen = closestCandidate(
                    candidates,
                    expectedColumn: range.start.character,
                    lineLength: length,
                    matchLength: symbolLength
                ), let preview = occurrence(at: chosen, length: symbolLength) {
                    return preview
                }
            }
            if expectedLength > 0 {
                let maxStart = max(0, length - expectedLength)
                let start = min(max(0, range.start.character), maxStart)
                if let preview = occurrence(at: start, length: expectedLength) {
                    return preview
                }
            }
        }

        if !loweredSymbol.isEmpty {
            let symbolLength = (loweredSymbol as NSString).length
            let start = min(max(0, range.start.character), max(0, length - symbolLength))
            if let found = occurrence(at: start, length: symbolLength) {
                return found
            }
        }
        return ReferencePreview(prefix: "", match: preview, suffix: "")
    }

    private static func closestCandidate(
        _ candidates: [Int],
        expectedColumn: Int,
        lineLength: Int,
        matchLength: Int
    ) -> Int? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let estimate = min(max(0, expectedColumn), max(0, lineLength - matchLength))
        return candidates.min { lhs, rhs in
            let left = abs(lhs - estimate)
            let right = abs(rhs - estimate)
            if left != right { return left < right }
            return lhs < rhs
        }
    }

    public var isEmpty: Bool {
        prefix.isEmpty && match.isEmpty && suffix.isEmpty
    }
}

/// One exact reference location. Identity is the canonical document plus the
/// exact UTF-16 range, so duplicated pages and path spellings collapse to one
/// selectable row while identical previews at different ranges stay distinct.
public struct ReferenceLocation: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let documentId: String
    public let uri: String
    public let path: String
    public let fileName: String
    public let range: LspRange
    public let preview: ReferencePreview
    public let isDeclaration: Bool
    public let documentVersion: Int
    public var stale: Bool

    public init(
        id: String? = nil,
        documentId: String,
        uri: String,
        path: String,
        fileName: String? = nil,
        range: LspRange,
        preview: ReferencePreview,
        isDeclaration: Bool = false,
        documentVersion: Int = 0,
        stale: Bool = false
    ) {
        self.id = id ?? Self.deduplicationKey(documentId: documentId, range: range)
        self.documentId = documentId
        self.uri = uri
        self.path = path
        self.fileName = fileName ?? (path as NSString).lastPathComponent
        self.range = range
        self.preview = preview
        self.isDeclaration = isDeclaration
        self.documentVersion = documentVersion
        self.stale = stale
    }

    public static func deduplicationKey(documentId: String, range: LspRange) -> String {
        "\(documentId)|\(range.start.line):\(range.start.character)-\(range.end.line):\(range.end.character)"
    }

    public var displayLine: Int { range.start.line + 1 }

    /// One-based `line:column` label matching the design (`24:39`).
    public var positionLabel: String {
        "\(range.start.line + 1):\(range.start.character + 1)"
    }

    public var languageLabel: String {
        ReferenceDocumentMetadata.languageLabel(forPath: path)
    }

    public var projectLabel: String? {
        ReferenceDocumentMetadata.projectLabel(forPath: path)
    }

    /// Merges duplicate metadata without changing its position in the result.
    public func merging(with other: ReferenceLocation) -> ReferenceLocation {
        ReferenceLocation(
            id: id,
            documentId: documentId,
            uri: uri,
            path: path,
            fileName: fileName,
            range: range,
            preview: preview,
            isDeclaration: isDeclaration || other.isDeclaration,
            documentVersion: max(documentVersion, other.documentVersion),
            stale: stale || other.stale
        )
    }
}

enum ReferenceDocumentMetadata {
    static func languageLabel(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "cs", "csx": return "C#"
        case "fs", "fsx": return "F#"
        case "vb": return "Visual Basic"
        case "": return "C#"
        default: return (path as NSString).pathExtension.uppercased()
        }
    }

    static func projectLabel(forPath path: String) -> String? {
        let directory = (path as NSString).deletingLastPathComponent
        let components = directory.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return nil }
        let trailing = components.suffix(2)
        return trailing.joined(separator: " / ")
    }
}

/// One document group in the References panel.
public struct ReferenceGroup: Identifiable, Sendable, Equatable {
    public let documentId: String
    public let uri: String
    public let path: String
    public let fileName: String
    public let languageLabel: String
    public let projectLabel: String?
    public let rows: [ReferenceLocation]
    public let isExpanded: Bool
    public let isStale: Bool

    public var id: String { documentId }
    public var count: Int { rows.count }
    public var countText: String { "\(rows.count)" }

    public init(
        documentId: String,
        uri: String,
        path: String,
        fileName: String,
        languageLabel: String,
        projectLabel: String?,
        rows: [ReferenceLocation],
        isExpanded: Bool,
        isStale: Bool
    ) {
        self.documentId = documentId
        self.uri = uri
        self.path = path
        self.fileName = fileName
        self.languageLabel = languageLabel
        self.projectLabel = projectLabel
        self.rows = rows
        self.isExpanded = isExpanded
        self.isStale = isStale
    }
}

/// Query attached to a reference search. Kept across editor tab switches so
/// the panel continues to show the originating symbol, scope and declaration
/// toggle until the user starts a new search or dismisses the panel.
public struct ReferenceQuery: Sendable, Equatable {
    public let path: String
    public let uri: String
    public let position: LspPosition
    public let originRange: LspRange?
    public let symbol: String
    public let displaySymbol: String
    public let includeDeclaration: Bool
    public let scope: ReferenceScope
    public let originDocumentId: String?

    public init(
        path: String,
        uri: String,
        position: LspPosition,
        originRange: LspRange? = nil,
        symbol: String,
        displaySymbol: String? = nil,
        includeDeclaration: Bool = false,
        scope: ReferenceScope = .entireSolution,
        originDocumentId: String? = nil
    ) {
        self.path = path
        self.uri = uri
        self.position = position
        self.originRange = originRange
        self.symbol = symbol
        let trimmedDisplay = displaySymbol?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displaySymbol = trimmedDisplay?.isEmpty == false ? trimmedDisplay! : symbol
        self.includeDeclaration = includeDeclaration
        self.scope = scope
        self.originDocumentId = originDocumentId
    }

    public var symbolHeaderText: String {
        let trimmed = displaySymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? symbol : trimmed
    }
}

public enum ReferenceSearchPhase: Sendable, Equatable {
    case idle
    case searching
    case complete
    case cancelled
    case failed(String)

    public var isSearching: Bool {
        if case .searching = self { return true }
        return false
    }
}

// MARK: - Backend seam

enum ReferenceBackendStatus: Sendable, Equatable {
    case found
    case empty
    case unsupported
    case cancelled
}

struct ReferenceBackendQuery: Sendable, Equatable {
    let path: String
    let line: Int
    let character: Int
    let includeDeclaration: Bool
    let pageSize: Int
}

struct ReferenceBackendRow: Sendable, Equatable {
    let id: String
    let documentId: String
    let uri: String
    let path: String
    let range: LspRange
    let preview: String
    let documentVersion: Int
    let stale: Bool
}

struct ReferenceBackendGroupInfo: Sendable, Equatable {
    let documentId: String
    let uri: String
    let path: String
    let documentVersion: Int
    let currentVersion: Int
    let stale: Bool
}

struct ReferenceBackendPage: Sendable, Equatable {
    let searchId: String
    let status: ReferenceBackendStatus
    let message: String
    let rows: [ReferenceBackendRow]
    let groups: [ReferenceBackendGroupInfo]
    let totalRows: Int
    let totalGroups: Int
    let hasMore: Bool
    let nextOffset: Int?
    let truncated: Bool
    let querySymbol: String?
    let queryIncludeDeclaration: Bool?
    let queryScope: String?
}

struct ReferenceBackendValidation: Sendable, Equatable {
    let stale: Bool
    let staleDocumentIds: Set<String>
}

protocol ReferenceSearchBackend: Sendable {
    func start(
        _ query: ReferenceBackendQuery,
        onFirstPage: @escaping @MainActor @Sendable (ReferenceBackendPage) -> Void
    ) async throws -> ReferenceBackendPage
    func page(searchId: String, offset: Int, pageSize: Int) async throws -> ReferenceBackendPage
    func cancel(searchId: String) async -> Bool
    func validate(searchId: String) async throws -> ReferenceBackendValidation
}
