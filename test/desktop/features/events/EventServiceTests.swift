import Foundation
import Testing
import MinkFeatures

private final class EventRecorder<Value: Sendable & Equatable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    func append(_ value: Value) {
        lock.withLock { storage.append(value) }
    }

    var values: [Value] {
        lock.withLock { storage }
    }
}

@Suite("EventService")
struct EventServiceTests {
    @Test func typedSubscriptionReceivesOnlyMatchingEvents() {
        let service = EventService()
        let recorder = EventRecorder<GitBranchChanged>()

        let subscription = service.subscribe(GitBranchChanged.self) { payload in
            recorder.append(payload)
        }

        let gitEvent = GitBranchChanged(repoPath: "/tmp/repo", branch: "feature/events")
        let notified = service.dispatch(gitEvent)
        #expect(notified >= 1)
        #expect(recorder.values == [gitEvent])

        // A different event variant must not reach the GitBranchChanged subscriber.
        service.dispatch(WorkspaceOpened(path: "/tmp/workspace"))
        #expect(recorder.values == [gitEvent])

        service.unsubscribe(subscription)
        service.dispatch(GitBranchChanged(repoPath: "/tmp/repo", branch: "main"))
        #expect(recorder.values == [gitEvent])
    }

    @Test func rawSubscriptionReceivesMultipleEventVariants() {
        let service = EventService()
        let recorder = EventRecorder<BackendEvent>()

        let subscription = service.subscribe { event in
            // Ignore events emitted by other tests sharing the global bus.
            switch event {
            case .lspDiagnosticsUpdated, .lspServerStateChanged:
                recorder.append(event)
            default:
                break
            }
        }

        let diagnostics = LspDiagnosticsUpdated(
            language: "csharp",
            uri: "file:///Program.cs",
            errorCount: 1,
            warningCount: 2
        )
        let serverState = LspServerStateChanged(language: "csharp", state: .running)

        service.dispatch(diagnostics)
        service.dispatch(serverState)

        #expect(
            recorder.values == [
                .lspDiagnosticsUpdated(diagnostics),
                .lspServerStateChanged(serverState),
            ]
        )
        service.unsubscribe(subscription)
    }
}
