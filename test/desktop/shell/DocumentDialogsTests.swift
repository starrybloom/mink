import AppKit
import Foundation
@testable import MinkShell
import Testing

@Suite("Document dialogs (#18, #20, #21)")
@MainActor
struct DocumentDialogsTests {
    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scrollView = view as? NSScrollView {
            result.append(scrollView)
        }
        for subview in view.subviews {
            result.append(contentsOf: scrollViews(in: subview))
        }
        return result
    }

    @Test("Save destination helpers preserve proposed names and source directory")
    func destinationHelpers() {
        #expect(DocumentDialogs.proposedFileName("Draft.cs") == "Draft.cs")
        #expect(DocumentDialogs.proposedFileName("") == "Untitled")

        #expect(DocumentDialogs.initialDirectory(for: nil) == nil)
        let source = URL(fileURLWithPath: "/example/project/Models/Order.cs")
        #expect(
            DocumentDialogs.initialDirectory(for: source)?.path
                == "/example/project/Models"
        )
        let folder = URL(fileURLWithPath: "/example/project", isDirectory: true)
        #expect(DocumentDialogs.initialDirectory(for: folder)?.path == "/example/project")
    }

    @Test("Existing disk conflict offers reload, overwrite, and safe Escape")
    func existingConflictButtons() {
        let buttons = DocumentDialogs.conflictButtons(diskIsMissing: false)
        #expect(buttons.map(\.choice) == [.cancel, .reload, .overwrite])
        #expect(buttons.filter(\.isEscape).map(\.choice) == [.cancel])
        #expect(DocumentDialogs.choice(forButtonIndex: 0, diskIsMissing: false) == .cancel)
        #expect(DocumentDialogs.choice(forButtonIndex: 1, diskIsMissing: false) == .reload)
        #expect(DocumentDialogs.choice(forButtonIndex: 2, diskIsMissing: false) == .overwrite)
        #expect(DocumentDialogs.choice(forButtonIndex: 99, diskIsMissing: false) == .cancel)
        #expect(DocumentDialogs.choice(forButtonIndex: -1, diskIsMissing: false) == .cancel)
    }

    @Test("Missing disk conflict omits reload and requires explicit recreation")
    func missingDiskConflictButtons() {
        let buttons = DocumentDialogs.conflictButtons(diskIsMissing: true)
        #expect(buttons.map(\.choice) == [.cancel, .overwrite])
        #expect(buttons.map(\.title) == ["Cancel", "Recreate File"])
        #expect(!buttons.contains { $0.choice == .reload })
        #expect(buttons.filter(\.isEscape).map(\.choice) == [.cancel])
        #expect(DocumentDialogs.choice(forButtonIndex: 0, diskIsMissing: true) == .cancel)
        #expect(DocumentDialogs.choice(forButtonIndex: 1, diskIsMissing: true) == .overwrite)
        #expect(DocumentDialogs.choice(forButtonIndex: 2, diskIsMissing: true) == .cancel)
    }

    @Test("Conflict alert wires buttons, Escape, and three readable scrollable versions")
    func conflictAlertConfiguration() throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: "/example/Notes.cs")
        let alert = DocumentDialogs.makeConflictAlert(
            url: url,
            baseline: "last saved\n",
            local: "unsaved edit\n",
            disk: "external edit\n"
        )

        #expect(alert.messageText.contains("Notes.cs"))
        #expect(alert.buttons.map(\.title) == ["Cancel", "Reload from Disk", "Overwrite"])
        let escapeButtons = alert.buttons.filter { $0.keyEquivalent == "\u{1b}" }
        #expect(escapeButtons.map(\.title) == ["Cancel"])
        #expect(alert.buttons.filter { $0.keyEquivalent == "\r" }.isEmpty)

        let accessory = try #require(alert.accessoryView)
        let columns = scrollViews(in: accessory)
        #expect(columns.count == 3)
        let texts = columns.compactMap { ($0.documentView as? NSTextView)?.string }
        #expect(texts == ["last saved\n", "unsaved edit\n", "external edit\n"])
        for scrollView in columns {
            #expect(scrollView.hasVerticalScroller)
            let textView = try #require(scrollView.documentView as? NSTextView)
            #expect(!textView.isEditable)
            #expect(textView.isSelectable)
            #expect(textView.isVerticallyResizable)
            #expect(textView.font?.isFixedPitch == true)
        }
    }

    @Test("Missing disk alert reports deletion and recreates explicitly")
    func missingDiskAlertConfiguration() throws {
        _ = NSApplication.shared
        let alert = DocumentDialogs.makeConflictAlert(
            url: URL(fileURLWithPath: "/example/Deleted.cs"),
            baseline: "last saved\n",
            local: "unsaved edit\n",
            disk: nil
        )

        #expect(alert.messageText.contains("Deleted"))
        #expect(alert.buttons.map(\.title) == ["Cancel", "Recreate File"])
        #expect(alert.buttons.filter { $0.keyEquivalent == "\u{1b}" }.map(\.title) == ["Cancel"])

        let accessory = try #require(alert.accessoryView)
        let texts = scrollViews(in: accessory).compactMap {
            ($0.documentView as? NSTextView)?.string
        }
        #expect(texts == ["last saved\n", "unsaved edit\n", DocumentDialogs.missingDiskText])
    }

    @Test("Windows-1252 choice requires explicit selection and cancels safely")
    func windows1252AlertConfiguration() {
        _ = NSApplication.shared
        let alert = DocumentDialogs.makeWindows1252Alert(
            url: URL(fileURLWithPath: "/example/quotes.txt")
        )

        #expect(alert.messageText.contains("quotes.txt"))
        #expect(alert.buttons.map(\.title) == ["Use Windows-1252", "Cancel"])
        #expect(alert.buttons[0].keyEquivalent == "\r")
        #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
    }

    @Test("Error alert presents the provided message")
    func errorAlertConfiguration() {
        _ = NSApplication.shared
        let alert = DocumentDialogs.makeErrorAlert("Could not write the file.")
        #expect(alert.messageText == "Could not write the file.")
        #expect(alert.buttons.map(\.title) == ["OK"])
        let emptyAlert = DocumentDialogs.makeErrorAlert("")
        #expect(!emptyAlert.messageText.isEmpty)
    }
}
