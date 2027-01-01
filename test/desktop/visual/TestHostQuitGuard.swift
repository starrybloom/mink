import AppKit
import Foundation

/// The test process is not an app anyone may quit. A Quit Apple Event handled
/// while a test pumps AppKit events ended the whole run with status 0 and tests
/// still pending (#987), so the test host takes the event over and drops it.
@MainActor
final class TestHostQuitGuard: NSObject {
    static let shared = TestHostQuitGuard()
    private(set) var refusedCount = 0

    /// Call after `finishLaunching`, which registers AppKit's own handler.
    func install() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(refuse(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEQuitApplication)
        )
    }

    @objc private func refuse(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        refusedCount += 1
        // Names the sender, which nothing else records.
        let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
        let name = NSRunningApplication(processIdentifier: sender)?.bundleIdentifier ?? "unknown"
        FileHandle.standardError.write(Data(
            "Test host refused a Quit event from pid \(sender) (\(name); this process is \(getpid())).\n".utf8
        ))
        // The sender learns that the quit was cancelled.
        reply.setParam(NSAppleEventDescriptor(int32: Int32(userCanceledErr)), forKeyword: AEKeyword(keyErrorNumber))
    }
}
