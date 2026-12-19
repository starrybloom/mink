import Foundation

extension WorkbenchDiagnostic {
    /// MSBuild may repeat a diagnostic in the final summary. Use the same ID for both.
    static func buildOutput(_ line: String) -> WorkbenchDiagnostic? {
        guard line.contains(": warning ") || line.contains(": error "),
              let match = line.wholeMatch(of: /(?:\[(?:Build|Check)\] )?\s*(.+?)\(([0-9]+),([0-9]+)(?:,([0-9]+),([0-9]+))?\): (warning|error) ([^:]+): (.*?)(?: \[.+\])?\s*/),
              let row = Int(match.2), let column = Int(match.3),
              let severity = WorkbenchDiagnosticSeverity(rawValue: String(match.6)) else { return nil }
        let path = String(match.1)
        return WorkbenchDiagnostic(
            id: "build-\(path)-\(row)-\(column)-\(match.7)-\(match.8)",
            code: String(match.7), message: String(match.8),
            fileName: (path as NSString).lastPathComponent, line: row,
            severity: severity, source: "Build", column: column,
            endLine: match.4.flatMap { Int($0) } ?? row,
            endColumn: match.5.flatMap { Int($0) } ?? column, path: path
        )
    }
}
