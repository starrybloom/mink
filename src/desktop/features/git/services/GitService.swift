import Foundation
import MinkGit
import MinkLsp
import MinkPlugins

public struct GitService: Sendable {
    public init() {}

    public func isBranchNameValid(_ name: String) -> Bool {
        MinkGit.gitBranchIsValid(name: name)
    }

    public func commitSummary(oid: String, subject: String) -> String {
        MinkGit.gitCommitSummary(oid: oid, subject: subject)
    }

    public func languageServerCommand(for language: String) -> String? {
        MinkLsp.lspServerCommand(language: language)
    }

    public func builtinPluginCount() -> UInt32 {
        MinkPlugins.builtinPluginCount()
    }

    public func greeting() -> String {
        MinkGit.greeting(name: "Islam")
    }
}
