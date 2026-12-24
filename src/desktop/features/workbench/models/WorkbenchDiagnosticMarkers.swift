import Foundation

/// One current diagnostic resolved onto a document's UTF-16 text (`#58`).
///
/// The marker carries the source diagnostic plus the exact UTF-16 range in the
/// editor text it describes. Presentation layers never store markers in text
/// storage, so marking a range cannot dirty the document or enter undo history.
struct WorkbenchDiagnosticMarker: Equatable, Sendable {
    let diagnostic: WorkbenchDiagnostic
    /// UTF-16 range in the editor text the diagnostic describes.
    let characterRange: NSRange

    var id: String { diagnostic.id }
    var code: String { diagnostic.code }
    var message: String { diagnostic.message }
    var severity: WorkbenchDiagnosticSeverity { diagnostic.severity }
    var isSpelling: Bool { diagnostic.isSpelling }
    /// Hover text for the underlined range.
    var tooltipText: String {
        let title = code.isEmpty ? severity.displayName : "\(severity.displayName) \(code)"
        return "\(title) · \(message)"
    }
    /// Label exposed to accessibility clients when the range is focused.
    var accessibilityLabel: String { tooltipText }
}

/// Pure resolution of diagnostic positions against editor text (`#58`).
///
/// Diagnostic coordinates are one-based UTF-16 lines and columns. Resolution is
/// strict about bounds so a report for another revision cannot be clamped into
/// condemning unrelated text, and it snaps outward to composed character
/// boundaries so a range never splits a surrogate pair or combining sequence.
enum DocumentDiagnosticMarkers {
    /// Keeps only live editor reports that belong to the displayed document.
    static func relevantDiagnostics(
        in diagnostics: [WorkbenchDiagnostic],
        documentPath: String?,
        fileName: String
    ) -> [WorkbenchDiagnostic] {
        var matches: [String: Bool] = [:]
        return diagnostics.filter { diagnostic in
            // Every live editor, companion and spelling source can mark inline
            // ranges; Build output stays confined to the Issues panel.
            guard diagnostic.source.caseInsensitiveCompare("Build") != .orderedSame else {
                return false
            }
            if let diagnosticPath = diagnostic.path,
               let documentPath,
               !documentPath.isEmpty,
               !diagnosticPath.isEmpty {
                if diagnosticPath == documentPath { return true }
                if let cached = matches[diagnosticPath] { return cached }
                let match = DiagnosticTargetIdentity.pathsMatch(diagnosticPath, documentPath)
                matches[diagnosticPath] = match
                return match
            }
            return diagnostic.fileName == fileName
        }
    }

    /// Resolves one diagnostic to a UTF-16 range in `text`, or `nil` when its
    /// reported position does not fit the current text.
    static func resolvedRange(
        for diagnostic: WorkbenchDiagnostic,
        in text: NSString,
        lineStarts: [Int]? = nil
    ) -> NSRange? {
        let starts = lineStarts ?? DocumentEditorText.lineStarts(in: text)
        guard !starts.isEmpty else { return nil }
        let startLine = diagnostic.line
        let endLine = diagnostic.endLine
        guard startLine >= 1, endLine >= startLine,
              startLine <= starts.count, endLine <= starts.count,
              diagnostic.column >= 1, diagnostic.endColumn >= 1 else {
            return nil
        }

        let startLineStart = starts[startLine - 1]
        let startLineNext = startLine < starts.count ? starts[startLine] : text.length
        let startContentEnd = DocumentEditorText.lineContentEnd(
            lineStart: startLineStart,
            nextLineStart: startLineNext,
            in: text
        )
        let endLineStart = starts[endLine - 1]
        let endLineNext = endLine < starts.count ? starts[endLine] : text.length
        let endContentEnd = DocumentEditorText.lineContentEnd(
            lineStart: endLineStart,
            nextLineStart: endLineNext,
            in: text
        )
        let startContentLength = max(0, startContentEnd - startLineStart)
        let endContentLength = max(0, endContentEnd - endLineStart)
        guard diagnostic.column - 1 <= startContentLength,
              diagnostic.endColumn - 1 <= endContentLength else {
            return nil
        }

        var location = startLineStart + (diagnostic.column - 1)
        var end = endLineStart + (diagnostic.endColumn - 1)
        guard end >= location else { return nil }

        // Snap outward to composed character boundaries so multi-unit
        // characters (emoji surrogate pairs, combining sequences) are never
        // underlined partially or split at an invalid UTF-16 offset.
        if location < startContentEnd {
            let cluster = text.rangeOfComposedCharacterSequence(at: location)
            if cluster.location < location {
                location = max(startLineStart, cluster.location)
            }
        }
        if end > location, end < endContentEnd {
            let cluster = text.rangeOfComposedCharacterSequence(at: end)
            if cluster.location < end {
                end = min(endContentEnd, NSMaxRange(cluster))
            }
        }
        guard end >= location else { return nil }
        return NSRange(location: location, length: end - location)
    }

    /// Resolves a list of relevant diagnostics into visible marker ranges.
    static func markers(
        for diagnostics: [WorkbenchDiagnostic],
        in text: NSString,
        lineStarts: [Int]? = nil
    ) -> [WorkbenchDiagnosticMarker] {
        guard !diagnostics.isEmpty else { return [] }
        let starts = lineStarts ?? DocumentEditorText.lineStarts(in: text)
        guard !starts.isEmpty else { return [] }
        var result: [WorkbenchDiagnosticMarker] = []
        result.reserveCapacity(diagnostics.count)
        for diagnostic in diagnostics {
            guard let range = visibleRange(
                for: diagnostic,
                in: text,
                lineStarts: starts
            ) else {
                continue
            }
            result.append(
                WorkbenchDiagnosticMarker(diagnostic: diagnostic, characterRange: range)
            )
        }
        return result
    }

    private static func visibleRange(
        for diagnostic: WorkbenchDiagnostic,
        in text: NSString,
        lineStarts: [Int]
    ) -> NSRange? {
        guard let range = resolvedRange(
            for: diagnostic,
            in: text,
            lineStarts: lineStarts
        ) else {
            return nil
        }
        if range.length > 0 { return range }

        // A zero-length diagnostic still needs a visible range to underline
        // and to receive hover/keyboard focus. Cover the composed character at
        // the position, or immediately before it at the end of a line.
        let position = range.location
        if position < text.length {
            let unit = text.character(at: position)
            if unit != 0x000A, unit != 0x000D {
                let cluster = text.rangeOfComposedCharacterSequence(at: position)
                if cluster.length > 0 { return cluster }
            }
        }
        if position > 0 {
            let previous = position - 1
            let unit = text.character(at: previous)
            if unit != 0x000A, unit != 0x000D {
                let cluster = text.rangeOfComposedCharacterSequence(at: previous)
                if cluster.length > 0 { return cluster }
            }
        }
        return nil
    }
}

public extension WorkbenchDiagnostic {
    /// True for offline spelling findings (`#91`).
    var isSpelling: Bool {
        source.caseInsensitiveCompare("Spelling") == .orderedSame || code == "SPELL"
    }
}

/// Per-editor revision gate and cached resolution for inline diagnostic
/// markers (`#58`).
///
/// Markers are tied to the text revision they were resolved against. When the
/// text changes, the previous resolution is retired; if the unchanged old
/// report is replayed it is rejected as stale instead of being re-resolved
/// against the edited text. A changed report (a new Roslyn version id or an
/// empty replacement report) resolves fresh against the current text.
struct DocumentDiagnosticMarkerState {
    private static let maximumRetiredReports = 16

    private(set) var documentId: String?
    private(set) var textRevision = 0
    private(set) var markers: [WorkbenchDiagnosticMarker] = []
    /// Number of times diagnostics were resolved against text, for cache tests.
    private(set) var resolutionCount = 0

    private var resolvedDiagnostics: [WorkbenchDiagnostic] = []
    private var hasResolvedReport = false
    /// Bounded record of reports retired by edits so an earlier revision's
    /// report cannot mark new text after a newer report has resolved.
    private var retiredReportSignatures: [Int] = []
    private var cachedLineStarts: [Int] = [0]
    private var cachedLineStartsRevision = -1

    private static func reportSignature(_ diagnostics: [WorkbenchDiagnostic]) -> Int {
        var hasher = Hasher()
        for diagnostic in diagnostics { hasher.combine(diagnostic.id) }
        return hasher.finalize()
    }

    private mutating func rememberRetired(_ signature: Int) {
        retiredReportSignatures.removeAll { $0 == signature }
        retiredReportSignatures.append(signature)
        if retiredReportSignatures.count > Self.maximumRetiredReports {
            retiredReportSignatures.removeFirst(
                retiredReportSignatures.count - Self.maximumRetiredReports
            )
        }
    }

    /// Rebinds the gate to another document and drops its cached resolution.
    mutating func reset(documentId: String?) {
        self.documentId = documentId
        textRevision &+= 1
        markers = []
        resolvedDiagnostics = []
        hasResolvedReport = false
        retiredReportSignatures = []
        cachedLineStarts = [0]
        cachedLineStartsRevision = -1
    }

    /// Records a text edit or external replacement. Existing markers are
    /// retired immediately; the previous report becomes stale for this text.
    mutating func invalidateText() {
        if hasResolvedReport, !resolvedDiagnostics.isEmpty {
            rememberRetired(Self.reportSignature(resolvedDiagnostics))
        }
        textRevision &+= 1
        markers = []
        cachedLineStarts = [0]
        cachedLineStartsRevision = -1
    }

    /// Returns the markers that should be shown for the current report/text.
    /// `textProvider` is only called when a new resolution is required.
    mutating func update(
        documentId: String,
        diagnostics: [WorkbenchDiagnostic],
        documentPath: String?,
        fileName: String,
        textProvider: () -> NSString
    ) -> [WorkbenchDiagnosticMarker] {
        if self.documentId != documentId {
            reset(documentId: documentId)
        }
        let relevant = DocumentDiagnosticMarkers.relevantDiagnostics(
            in: diagnostics,
            documentPath: documentPath,
            fileName: fileName
        )
        if hasResolvedReport, relevant == resolvedDiagnostics {
            // invalidateText already retired any stale markers.
            return markers
        }
        guard !relevant.isEmpty else {
            markers = []
            resolvedDiagnostics = []
            hasResolvedReport = true
            return []
        }
        if retiredReportSignatures.contains(Self.reportSignature(relevant)) {
            // A report from an earlier text revision is replayed. Reject it
            // without scanning text or disturbing the current report state.
            return markers
        }

        let text = textProvider()
        let starts: [Int]
        if cachedLineStartsRevision == textRevision {
            starts = cachedLineStarts
        } else {
            starts = DocumentEditorText.lineStarts(in: text)
            cachedLineStarts = starts
            cachedLineStartsRevision = textRevision
        }
        markers = DocumentDiagnosticMarkers.markers(
            for: relevant,
            in: text,
            lineStarts: starts
        )
        resolvedDiagnostics = relevant
        hasResolvedReport = true
        resolutionCount &+= 1
        return markers
    }
}
