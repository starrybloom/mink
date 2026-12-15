import Foundation

public struct CommitSummary: Sendable, Equatable {
    public let oid: String
    public let subject: String

    public init(oid: String, subject: String) {
        self.oid = oid
        self.subject = subject
    }
}
