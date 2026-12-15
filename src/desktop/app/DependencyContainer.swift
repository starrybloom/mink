import Foundation
import MinkFeatures

public struct DependencyContainer: Sendable {
    public let gitService: GitService

    public init(gitService: GitService = GitService()) {
        self.gitService = gitService
    }

    public static let live = DependencyContainer()
}
