import Foundation

public struct LanguageStatus: Equatable, Sendable {
    public var state = "idle"
    public var detail = ""
    public var attempt = 0
    public var retryAt: Date?
    public var project = ""
    public var language = "C#"
    var activity: WorkspaceActivity?
    /// Display name of the resolved companion provider, when one applies.
    public var providerName: String = ""
    /// Capabilities available from the resolved provider.
    public var activeCapabilities: [String] = []
    /// Capabilities the user could get by installing or enabling the provider.
    public var unavailableCapabilities: [String] = []
    /// True when a companion provider is missing while local highlighting
    /// remains active.
    public var isCompanionUnavailable: Bool = false
    /// True when the provider is blocked solely because the current workspace
    /// is not trusted.
    public var requiresWorkspaceTrust: Bool = false
}
