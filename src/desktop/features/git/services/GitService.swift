import Foundation
import MinkCore

public struct GitService: Sendable {
    public init() {}

    public func isBranchNameValid(_ name: String) -> Bool {
        MinkFFI.gitBranchIsValid(name)
    }

    public func commitSummary(oid: String, subject: String) -> String? {
        MinkFFI.gitCommitSummary(oid: oid, subject: subject)
    }

    public func languageServerCommand(for language: String) -> String? {
        MinkFFI.lspServerCommand(language: language)
    }

    public func builtinPluginCount() -> UInt32 {
        MinkFFI.builtinPluginCount()
    }
}
