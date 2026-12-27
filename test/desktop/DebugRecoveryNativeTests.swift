import AppKit
import Foundation
import MinkFeatures
import MinkRuntime
@testable import MinkShell
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @MainActor
    struct DebugRecoveryNativeTests {
        private func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }

        private func node(_ object: NSObject, identifier: String) -> NSObject? {
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               object.value(forKey: "accessibilityIdentifier") as? String == identifier { return object }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")),
                  let children = object.value(forKey: "accessibilityChildren") as? [NSObject] else { return nil }
            return children.lazy.compactMap { node($0, identifier: identifier) }.first
        }

        @Test("Settings lower adapter card scrolls into view and Retry Check activates", arguments: [false, true])
        func scrolledAdapterCard(light: Bool) async throws {
            let suite = "mink.827.native.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = DesktopPreferencesStore(defaults: defaults)
            let directory = VisualSnapshotHarness.artifactsDirectory.appendingPathComponent("827-followup")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for size in [CGSize(width: 832, height: 701), CGSize(width: 832, height: 480), CGSize(width: 720, height: 480)] {
                var retries = 0
                // Intel resolver message fixture; platform guidance still follows this arm64 test host.
                let resolution = MinkFeatures.DebugAdapterResolution(
                    available: false, source: "none", state: "missing",
                    message: DebugAdapterRecovery.guidance(isIntelMac: true)
                )
                let helper = AccessibilityAuditHelper(
                    rootView: DebuggerSettingsView(preferences: preferences, adapterResolution: resolution,
                        onRetryAdapterCheck: { retries += 1 }),
                    size: size, appearance: light ? .aqua : .darkAqua
                )
                defer { helper.window.close() }
                let scroll = try #require(scrollView(in: helper.hostingView))
                let document = try #require(scroll.documentView)
                let bottom = document.isFlipped ? document.bounds.height - scroll.contentView.bounds.height : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, bottom)))
                scroll.reflectScrolledClipView(scroll.contentView)
                let elements = helper.snapshotElements()
                let retry = try #require(elements.first { $0.identifier == "settings.debugger.adapterStatus.retry" })
                let viewport = helper.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
                #expect(viewport.contains(retry.frame))
                #expect(retry.isEnabled)
                if size.width < SettingsMetrics.contentWidth {
                    withKnownIssue("Pre-existing fixed Settings width clips the unsupported 720-point content viewport") {
                        #expect(helper.window.frame.contains(retry.frame))
                    }
                } else {
                    #expect(helper.window.frame.contains(retry.frame))
                }
                let text = elements.compactMap { $0.label ?? $0.value ?? $0.title }.joined(separator: "\n")
                #expect(text.contains(DebugAdapterRecovery.guidance(isIntelMac: true)))
                #expect(text.contains("Not located"))
                let executable = try #require(elements.first { ($0.value ?? $0.label ?? $0.title) == "Not located" })
                #expect(helper.window.frame.contains(executable.frame))
                let control = try #require(node(helper.hostingView, identifier: "settings.debugger.adapterStatus.retry"))
                #expect(control.responds(to: NSSelectorFromString("accessibilityPerformPress")))
                control.perform(NSSelectorFromString("accessibilityPerformPress"))
                for _ in 0..<20 where retries == 0 { await Task.yield() }
                #expect(retries == 1)
                _ = helper.snapshotElements()
                let bitmap = try #require(helper.hostingView.bitmapImageRepForCachingDisplay(in: helper.hostingView.bounds))
                helper.hostingView.cacheDisplay(in: helper.hostingView.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: directory.appendingPathComponent("settings-scrolled-\(light ? "light" : "dark")-\(Int(size.width))x\(Int(size.height)).png"))
            }
        }
    }
}

struct DebugRecoveryResolverProcessTests {
    @Test("Real resolver disposable fixture", .enabled(if: ProcessInfo.processInfo.environment["MINK_827_FIXTURE"] != nil))
    func disposableResolver() throws {
        let environment = ProcessInfo.processInfo.environment
        let root = try #require(environment["MINK_827_FIXTURE"])
        let tools = WorkspaceTools(path: root, storageDir: root + "/storage")
        let result = tools.debugResolveAdapter(bundledDebuggerDir: root + "/absent", bundledHotReloadDir: nil)
        #expect(result.state == environment["MINK_827_EXPECT_STATE"])
        #expect(result.source == environment["MINK_827_EXPECT_SOURCE"])
        #expect(result.programPath == environment["MINK_827_EXPECT_PATH"])
        print("827 resolver: state=\(result.state) source=\(result.source) path=\(result.programPath ?? "nil")")
        if environment["MINK_827_REPLACE"] == "1" {
            let path = try #require(environment["MINK_827_EXPECT_PATH"])
            try "#!/bin/sh\necho NET Core debugger 3.2.0\n".write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            let replacement = tools.debugResolveAdapter(bundledDebuggerDir: root + "/absent", bundledHotReloadDir: nil)
            #expect(replacement.available)
            #expect(replacement.programPath == path)
            #expect(replacement.source == result.source)
            print("827 same-process replacement: \(replacement.state) \(replacement.version ?? "nil")")
        }
    }
}
