import Foundation

public struct LanguageStatus: Equatable, Sendable {
    public var state = "idle"
    public var detail = ""
    public var attempt = 0
    public var retryAt: Date?
    public var project = ""
    public var language = "C#"
    var activity: WorkspaceActivity?
}
