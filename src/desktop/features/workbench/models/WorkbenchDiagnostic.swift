import Foundation

/// Severity of a Harbor diagnostic surfaced in the Workbench Issues panel.
public enum WorkbenchDiagnosticSeverity: String, Sendable, Hashable, CaseIterable {
    case error
    case warning
    case info

    /// Asset glyph tint category for the severity marker.
    public var glyphName: String {
        switch self {
        case .error:
            return "circle-x"
        case .warning:
            return "triangle-alert"
        case .info:
            return "info"
        }
    }

    /// Human-readable severity label shown in the Issues table (#64).
    public var displayName: String {
        switch self {
        case .error:
            return "Error"
        case .warning:
            return "Warning"
        case .info:
            return "Info"
        }
    }
}

/// One compiler or analyzer diagnostic listed in the Workbench Issues panel
/// (`MmAwX` / `vlxUZ` / `FvtJX`).
public struct WorkbenchDiagnostic: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let code: String
    public let message: String
    public let fileName: String
    public let line: Int
    public let detail: String
    public let severity: WorkbenchDiagnosticSeverity
    /// Producing tool shown in the Source column: `Roslyn` for the language
    /// service, `Build` for compiler output (#64).
    public let source: String
    /// One-based UTF-16 column of the diagnostic start.
    public let column: Int
    /// One-based line of the exclusive diagnostic end.
    public let endLine: Int
    /// One-based UTF-16 column of the exclusive diagnostic end.
    public let endColumn: Int
    /// Filesystem location used to reconcile a provider report with its file.
    public let path: String?

    public init(
        id: String? = nil,
        code: String,
        message: String,
        fileName: String,
        line: Int,
        detail: String? = nil,
        severity: WorkbenchDiagnosticSeverity = .info,
        source: String = "Build",
        column: Int = 1,
        endLine: Int? = nil,
        endColumn: Int? = nil,
        path: String? = nil
    ) {
        self.id = id ?? "\(code)-\(fileName)-\(line)"
        self.code = code
        self.message = message
        self.fileName = fileName
        self.line = line
        self.detail = detail
            ?? "\(fileName)   ›   Line \(line)      \(message)."
        self.severity = severity
        let resolvedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = resolvedSource.isEmpty ? "Build" : resolvedSource
        self.column = column
        self.endLine = endLine ?? line
        self.endColumn = endColumn ?? column
        self.path = path
    }

    /// Location label shown at the trailing edge of a diagnostic row.
    public var locationLabel: String {
        "\(fileName) : \(line)"
    }

    /// One-based `line:column – endLine:endColumn` range label with an
    /// exclusive end (#64).
    public var rangeLabel: String {
        "\(line):\(column) – \(endLine):\(endColumn)"
    }

    /// Sample Harbor diagnostics matching the Issues checkpoint reference
    /// (`MmAwX` / `vlxUZ`).
    public static let harborSample: [WorkbenchDiagnostic] = [
        WorkbenchDiagnostic(
            id: "IDE0005-Program.cs-3",
            code: "IDE0005",
            message: "Remove unnecessary using directive",
            fileName: "Program.cs",
            line: 3,
            detail: "Program.cs   ›   Line 3      Remove the unused import to keep the file clean.",
            severity: .info
        ),
        WorkbenchDiagnostic(
            id: "IDE0300-OrderService.cs-42",
            code: "IDE0300",
            message: "Use a collection expression",
            fileName: "OrderService.cs",
            line: 42,
            detail: "OrderService.cs   ›   Line 42      Use a collection expression for the items array.",
            severity: .info
        ),
    ]
}
