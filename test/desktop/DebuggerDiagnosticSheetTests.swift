import AppKit
@testable import MinkFeatures
@testable import MinkShell
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Debugger diagnostic sheet (#911, #912)")
    @MainActor
    struct DebuggerDiagnosticSheetTests {
        @Test("Attaches one sheet that fits a 720x480 window and restores focus on close", arguments: [100, 200])
        func sheetFitsWindow(zoom: Int) async throws {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: -5000, y: -5000, width: 720, height: 480),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let field = NSTextField(string: "invoker")
            window.contentView?.addSubview(field)
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            #expect(window.makeFirstResponder(field))
            let invoker = window.firstResponder

            let controller = DebugController()
            var escapes = 0
            let presenter = DebuggerDiagnosticSheetPresenter()
            presenter.attach(to: window)
            func sync(_ open: Bool, zoom: Int) {
                presenter.sync(
                    isOpen: open, zoomPercent: zoom,
                    content: { DebugUnavailableDiagnosticView(controller: controller, onOpenDebuggerSettings: {}) },
                    onEscape: { escapes += 1 }
                )
            }
            sync(true, zoom: zoom)
            try await Task.sleep(for: .milliseconds(200))
            let sheet = try #require(presenter.sheet)
            #expect(window.attachedSheet === sheet)
            #expect(sheet.frame.width <= 720 - 32)
            #expect(sheet.frame.height <= 480 - 32)
            if zoom == 200 { #expect(sheet.frame.width == 688) }

            sync(true, zoom: zoom)
            #expect(presenter.sheet === sheet)
            sheet.cancelOperation(nil)
            #expect(escapes == 1)

            sync(false, zoom: zoom)
            try await Task.sleep(for: .milliseconds(200))
            #expect(presenter.sheet == nil)
            #expect(window.attachedSheet == nil)
            #expect(window.firstResponder === invoker || window.firstResponder === field.currentEditor())
        }
    }
}
