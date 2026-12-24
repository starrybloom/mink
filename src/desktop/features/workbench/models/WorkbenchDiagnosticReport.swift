import Foundation

/// Canonical identity for documents and targets referenced by diagnostic
/// reports (`#55`).
///
/// Language servers, MSBuild and open documents can spell the same file path
/// differently (symlinked roots such as `/tmp` versus `/private/tmp`, or
/// non-standardized `..` segments). Report replacement and marker lookup
/// compare through this identity so stale rows and marks are retired on the
/// same document they describe. Exact string equality is checked first so the
/// common case never touches the filesystem.
enum DiagnosticTargetIdentity {
    static func standardizedPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    static func canonicalPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    static func pathsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs, !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        let left = standardizedPath(lhs)
        let right = standardizedPath(rhs)
        if left == right { return true }
        return canonicalPath(left) == canonicalPath(right)
    }
}

extension WorkbenchViewModel {
    /// Replaces the findings covered by one diagnostic report (`#55`).
    ///
    /// A report is scoped to its producing `source` and either one document
    /// (`path`), one build `target`, or the whole source when both are `nil`.
    /// Only findings covered by the report are removed, so independent tools
    /// reporting on the same document or line stay intact. Replaying the same
    /// report replaces its previous rows instead of appending duplicates.
    func replaceDiagnosticReport(
        source: String,
        path: String? = nil,
        target: String? = nil,
        framework: String? = nil,
        with reports: [WorkbenchDiagnostic]
    ) {
        let sourceName = source.trimmingCharacters(in: .whitespacesAndNewlines)
        var paths: [String: String] = [:]
        func canonical(_ path: String) -> String {
            if let cached = paths[path] { return cached }
            let key = DiagnosticTargetIdentity.canonicalPath(path)
            paths[path] = key
            return key
        }
        let reportPath = path.flatMap { $0.isEmpty ? nil : canonical($0) }
        let reportTarget = target.flatMap { $0.isEmpty ? nil : canonical($0) }
        let trimmedFramework = framework?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reportFramework = trimmedFramework?.isEmpty == false ? trimmedFramework : nil
        var previous: [WorkbenchDiagnostic] = []
        var updated = issues.filter { issue in
            guard issue.source.caseInsensitiveCompare(sourceName) == .orderedSame,
                  reportPath == nil || issue.path.map(canonical) == reportPath,
                  reportTarget == nil || issue.target.map(canonical) == reportTarget else {
                return true
            }
            if let reportFramework {
                let issueFramework = issue.framework?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard issueFramework == reportFramework else { return true }
            }
            previous.append(issue)
            return false
        }
        guard previous != reports else { return }
        if !reports.isEmpty {
            var ids = Set(updated.lazy.map(\.id))
            for report in reports where ids.insert(report.id).inserted {
                updated.append(report)
            }
        }
        issues = updated
    }

    /// Appends one finding streamed from an incremental report (for example
    /// MSBuild output lines). Replaying the same line keeps a single row,
    /// including when the report spells the same path differently.
    func appendDiagnosticFinding(_ finding: WorkbenchDiagnostic) {
        guard !issues.contains(where: {
            $0.id == finding.id || $0.representsSameFinding(as: finding)
        }) else { return }
        issues.append(finding)
    }
}

extension WorkbenchDiagnostic {
    /// Whether two findings describe the same problem from the same producing
    /// tool, document, target and range, ignoring path spelling.
    func representsSameFinding(as other: WorkbenchDiagnostic) -> Bool {
        guard source.caseInsensitiveCompare(other.source) == .orderedSame,
              code == other.code,
              message == other.message,
              severity == other.severity,
              line == other.line,
              column == other.column,
              endLine == other.endLine,
              endColumn == other.endColumn,
              framework?.trimmingCharacters(in: .whitespacesAndNewlines)
                == other.framework?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        guard target == other.target
            || DiagnosticTargetIdentity.pathsMatch(target, other.target) else {
            return false
        }
        if let path, let otherPath = other.path {
            return DiagnosticTargetIdentity.pathsMatch(path, otherPath)
        }
        return path == nil && other.path == nil && fileName == other.fileName
    }
}
