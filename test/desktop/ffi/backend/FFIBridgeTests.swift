import Foundation
import Testing
import MinkGit
import MinkLsp
import MinkPlugins
import MinkRuntime

@Suite("MinkBackend UniFFI bindings")
struct FFIBridgeTests {
    @Test func runtimeInitReturnsReadyJSON() {
        let info = runtimeInit()
        #expect(info.contains("\"status\":\"ready\""))
        #expect(info.contains("mink-runtime"))
    }

    @Test func gitBranchValidation() {
        #expect(gitBranchIsValid(name: "main"))
        #expect(gitBranchIsValid(name: "feature/git"))
        #expect(!gitBranchIsValid(name: "bad branch"))
        #expect(!gitBranchIsValid(name: "a..b"))
    }

    @Test func commitSummary() {
        let summary = gitCommitSummary(oid: "abc1234def", subject: " Initial commit ")
        #expect(summary == "abc1234 Initial commit")
    }

    @Test func greetingReturnsHello() {
        let result = greeting(name: "Islam")
        #expect(result == "hello, Islam")
    }

    @Test func languageServerLookup() throws {
        let command = try #require(lspServerCommand(language: "typescript"))
        #expect(command == "typescript-language-server")
        #expect(lspServerCommand(language: "cobol") == nil)
    }

    @Test func builtinPluginCountReturnsFour() {
        // csharp, razor and markdown ship enabled; typescript ships opt-in.
        let count = builtinPluginCount()
        #expect(count == 4)
    }

    @Test func swiftListenerReceivesBackendEvents() {
        final class RecordingListener: EventListener, @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [Event] = []

            func onEvent(event: Event) {
                // Ignore events emitted by other tests sharing the global bus.
                if case .pluginEvent = event {
                    lock.withLock { storage.append(event) }
                }
            }

            var events: [Event] {
                lock.withLock { storage }
            }
        }

        let listener = RecordingListener()
        let subscriptionId = subscribeEvents(listener: listener)
        defer { _ = unsubscribeEvents(subscriptionId: subscriptionId) }

        let event = Event.pluginEvent(
            PluginEvent(pluginId: "git", name: "Git", payload: "ready")
        )
        let notified = dispatchEvent(event: event)
        #expect(notified >= 1)
        #expect(listener.events == [event])

        #expect(unsubscribeEvents(subscriptionId: subscriptionId))
        #expect(!unsubscribeEvents(subscriptionId: subscriptionId))
    }
}
