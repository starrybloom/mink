import Combine
import Foundation

@MainActor
public final class GitViewModel: ObservableObject {
    @Published public var branchName: String = "main"
    @Published public var commitOID: String = "abc1234def"
    @Published public var commitSubject: String = "Initial commit"
    @Published public private(set) var branchIsValid: Bool = true
    @Published public private(set) var summary: String = ""
    @Published public private(set) var serverCommand: String = ""

    private let service: GitService

    public init(service: GitService = GitService()) {
        self.service = service
        refresh()
    }

    public func refresh() {
        branchIsValid = service.isBranchNameValid(branchName)
        summary = service.commitSummary(oid: commitOID, subject: commitSubject) ?? ""
        serverCommand = service.languageServerCommand(for: "typescript") ?? "Unsupported"
    }
}
