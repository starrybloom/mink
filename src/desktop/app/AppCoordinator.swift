import Combine
import Foundation
import MinkRuntime

@MainActor
final class AppCoordinator: ObservableObject {
    @Published private(set) var backendStatus: String = "Starting backend…"

    let dependencies: DependencyContainer

    init(dependencies: DependencyContainer = .live) {
        self.dependencies = dependencies
    }

    func start() {
        backendStatus = MinkRuntime.runtimeInit()
    }
}
