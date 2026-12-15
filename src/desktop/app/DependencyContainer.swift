import Foundation
import MinkFeatures
import MinkShell

public struct DependencyContainer: Sendable {
    public let gitService: GitService
    public let workspacePickerService: any WorkspacePickerService

    public init(
        gitService: GitService = GitService(),
        workspacePickerService: any WorkspacePickerService = LiveWorkspacePickerService()
    ) {
        self.gitService = gitService
        self.workspacePickerService = workspacePickerService
    }

    public static let live = DependencyContainer()
}
