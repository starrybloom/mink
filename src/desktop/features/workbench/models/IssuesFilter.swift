import Foundation

/// Personal filter choices for the Workbench Issues panel (`#56`).
///
/// Filtering is a view over the current findings: the underlying issues stay
/// intact so pre-filter totals remain discoverable and a resolved issue
/// leaves the totals while a hidden one stays counted.
public struct IssuesFilterState: Codable, Equatable, Hashable, Sendable {
    /// Selected severities. An empty set means no severity restriction.
    public var severities: Set<WorkbenchDiagnosticSeverity>
    /// Selected producing tool, or `nil` for All Sources.
    public var source: String?
    /// Case-insensitive text matched against code, message, file, source,
    /// detail, path and target.
    public var text: String

    public init(
        severities: Set<WorkbenchDiagnosticSeverity> = [],
        source: String? = nil,
        text: String = ""
    ) {
        self.severities = severities
        let trimmedSource = source?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = trimmedSource?.isEmpty == false ? trimmedSource : nil
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case severities
        case source
        case text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawSeverities = try container.decodeIfPresent([String].self, forKey: .severities) ?? []
        self.severities = Set(rawSeverities.compactMap(WorkbenchDiagnosticSeverity.init(rawValue:)))
        let rawSource = try container.decodeIfPresent(String.self, forKey: .source)
        let trimmedSource = rawSource?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = trimmedSource?.isEmpty == false ? trimmedSource : nil
        self.text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(
            severities.map(\.rawValue).sorted(),
            forKey: .severities
        )
        try container.encodeIfPresent(source, forKey: .source)
        try container.encode(text, forKey: .text)
    }

    public var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when any condition would hide rows.
    public var isActive: Bool {
        !severities.isEmpty || source != nil || !trimmedText.isEmpty
    }

    /// True when the issue satisfies every active condition.
    public func matches(_ issue: WorkbenchDiagnostic) -> Bool {
        matches(issue, query: trimmedText)
    }

    func matches(_ issue: WorkbenchDiagnostic, query: String) -> Bool {
        if !severities.isEmpty, !severities.contains(issue.severity) {
            return false
        }
        if let source, issue.source.caseInsensitiveCompare(source) != .orderedSame {
            return false
        }
        if !query.isEmpty, !Self.matchesText(query, issue: issue) {
            return false
        }
        return true
    }

    public mutating func clear() {
        severities.removeAll()
        source = nil
        text = ""
    }

    private static func matchesText(_ query: String, issue: WorkbenchDiagnostic) -> Bool {
        if issue.code.localizedCaseInsensitiveContains(query) { return true }
        if issue.message.localizedCaseInsensitiveContains(query) { return true }
        if issue.fileName.localizedCaseInsensitiveContains(query) { return true }
        if issue.source.localizedCaseInsensitiveContains(query) { return true }
        if issue.detail.localizedCaseInsensitiveContains(query) { return true }
        if let path = issue.path, path.localizedCaseInsensitiveContains(query) { return true }
        if let target = issue.target, target.localizedCaseInsensitiveContains(query) { return true }
        return false
    }
}

public extension WorkbenchDiagnosticSeverity {
    /// Plural filter chip label shown in the Issues filter bar.
    var filterTitle: String {
        switch self {
        case .error:
            return "Errors"
        case .warning:
            return "Warnings"
        case .info:
            return "Info"
        }
    }
}

/// Stores personal Issues filter choices outside project settings and
/// workspace sessions so they survive reopening (`#56`).
public struct IssuesFilterStore {
    public static let defaultKey = "mink.issues.filter"

    public let defaults: UserDefaults
    public let key: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = IssuesFilterStore.defaultKey
    ) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> IssuesFilterState {
        guard let data = defaults.data(forKey: key),
              let state = try? JSONDecoder().decode(IssuesFilterState.self, from: data) else {
            return IssuesFilterState()
        }
        return state
    }

    public func save(_ state: IssuesFilterState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }
}
