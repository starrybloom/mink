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
}

/// One compiler or analyzer diagnostic listed in the Workbench Issues panel
/// (`MmAwX` / `vlxUZ`).
public struct WorkbenchDiagnostic: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let code: String
    public let message: String
    public let fileName: String
    public let line: Int
    public let detail: String
    public let severity: WorkbenchDiagnosticSeverity

    public init(
        id: String? = nil,
        code: String,
        message: String,
        fileName: String,
        line: Int,
        detail: String? = nil,
        severity: WorkbenchDiagnosticSeverity = .info
    ) {
        self.id = id ?? "\(code)-\(fileName)-\(line)"
        self.code = code
        self.message = message
        self.fileName = fileName
        self.line = line
        self.detail = detail
            ?? "\(fileName)   ›   Line \(line)      \(message)."
        self.severity = severity
    }

    /// Location label shown at the trailing edge of a diagnostic row.
    public var locationLabel: String {
        "\(fileName) : \(line)"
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
