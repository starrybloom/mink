import AppKit
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Test host survives Quit (#987)")
    @MainActor
    struct TestHostQuitGuardTests {
        @Test("a Quit event handled while events are pumped does not end the run")
        func refusesQuit() throws {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            AccessibilityAuditHelper.pumpApplicationEvents(hostingView: view)
            let before = TestHostQuitGuard.shared.refusedCount

            let quit = NSAppleEventDescriptor(
                eventClass: AEEventClass(kCoreEventClass),
                eventID: AEEventID(kAEQuitApplication),
                targetDescriptor: .currentProcess(),
                returnID: AEReturnID(kAutoGenerateReturnID),
                transactionID: AETransactionID(kAnyTransactionID)
            )
            _ = try quit.sendEvent(options: [.noReply], timeout: 1)
            for _ in 0..<40 where TestHostQuitGuard.shared.refusedCount == before {
                AccessibilityAuditHelper.pumpApplicationEvents(hostingView: view)
            }

            #expect(TestHostQuitGuard.shared.refusedCount > before)
        }
    }
}
