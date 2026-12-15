import Combine
import Foundation
import MinkFeatures
import MinkRuntime

@MainActor
final class AppCoordinator: ObservableObject {
    @Published private(set) var backendStatus: String = "Starting backend…"
    @Published private(set) var latestEventMessage: String?

    let dependencies: DependencyContainer

    private let eventService = EventService()
    private var eventSubscription: EventService.Subscription?
    private var didStart = false

    init(dependencies: DependencyContainer = .live) {
        self.dependencies = dependencies
    }

    func start() {
        guard !didStart else { return }
        didStart = true

        backendStatus = MinkRuntime.runtimeInit()

        // Listen for the demo event the Rust backend dispatches after 10s.
        eventSubscription = eventService.subscribe(MinkFeatures.CustomEvent.self) { [weak self] event in
            let message = "\(event.name): \(event.payload)"
            Task { @MainActor [weak self] in
                self?.latestEventMessage = message
            }
        }
        MinkRuntime.scheduleDemoEvent()
    }
}
