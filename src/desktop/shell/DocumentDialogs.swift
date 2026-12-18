import AppKit
import Foundation

/// Native macOS dialogs used by document save, conflict resolution and
/// encoding confirmation flows (#18, #20, #21).
///
/// Every dialog is presented synchronously on the main actor so it can be
/// invoked from an existing window-owned review sheet as well as directly.
@MainActor
package enum DocumentDialogs {
    /// The user's decision after reviewing a file that changed outside Mink.
    package enum Choice: Equatable, Sendable {
        case cancel
        case reload
        case overwrite
    }

    /// Describes one button of the conflict alert in display order.
    struct ConflictButton: Equatable {
        let title: String
        let choice: Choice
        let isEscape: Bool
    }

    /// Text shown in the disk column when the file no longer exists.
    static let missingDiskText =
        "The file was deleted outside Mink. There is no current version on disk."

    // MARK: - Save destination (#20)

    /// Presents the native save panel for `fileName`, suggesting the directory
    /// of `source` when there is one, and returns the confirmed destination.
    ///
    /// The panel keeps AppKit's native replacement confirmation: cancelling or
    /// declining replacement returns `nil` without touching the original file.
    package static func destination(fileName: String, source: URL?) -> URL? {
        let panel = NSSavePanel()
        let proposedName = proposedFileName(fileName)
        panel.nameFieldStringValue = proposedName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.message = "Choose where to save “\(proposedName)”"
        panel.prompt = "Save"

        if let directory = initialDirectory(for: source),
           FileManager.default.fileExists(atPath: directory.path) {
            panel.directoryURL = directory
        }

        let response = panel.runModal()
        guard response == .OK else { return nil }
        return panel.url
    }

    static func proposedFileName(_ fileName: String) -> String {
        fileName.isEmpty ? "Untitled" : fileName
    }

    static func initialDirectory(for source: URL?) -> URL? {
        guard let source else { return nil }
        if source.hasDirectoryPath {
            return source
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return source
        }
        guard !source.path.isEmpty else { return nil }
        return source.deletingLastPathComponent()
    }

    // MARK: - External change conflict (#21)

    /// Compares the last loaded disk version, the local unsaved text and the
    /// current disk version, then returns the user's explicit choice.
    ///
    /// `disk == nil` means the file is missing: reloading is not offered and
    /// the destructive action becomes an explicit "Recreate File". A missing
    /// or dismissed response always resolves to `.cancel`.
    package static func conflict(
        url: URL,
        baseline: String,
        local: String,
        disk: String?
    ) -> Choice {
        let alert = makeConflictAlert(
            url: url,
            baseline: baseline,
            local: local,
            disk: disk
        )
        let response = alert.runModal()
        let buttonIndex =
            response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choice(forButtonIndex: buttonIndex, diskIsMissing: disk == nil)
    }

    static func conflictButtons(diskIsMissing: Bool) -> [ConflictButton] {
        if diskIsMissing {
            return [
                ConflictButton(title: "Cancel", choice: .cancel, isEscape: true),
                ConflictButton(title: "Recreate File", choice: .overwrite, isEscape: false),
            ]
        }
        return [
            ConflictButton(title: "Cancel", choice: .cancel, isEscape: true),
            ConflictButton(title: "Reload from Disk", choice: .reload, isEscape: false),
            ConflictButton(title: "Overwrite", choice: .overwrite, isEscape: false),
        ]
    }

    static func choice(forButtonIndex index: Int, diskIsMissing: Bool) -> Choice {
        let buttons = conflictButtons(diskIsMissing: diskIsMissing)
        guard buttons.indices.contains(index) else { return .cancel }
        return buttons[index].choice
    }

    static func makeConflictAlert(
        url: URL,
        baseline: String,
        local: String,
        disk: String?
    ) -> NSAlert {
        let diskIsMissing = disk == nil
        let name = url.lastPathComponent
        let buttons = conflictButtons(diskIsMissing: diskIsMissing)

        let alert = NSAlert()
        alert.alertStyle = .warning
        if diskIsMissing {
            alert.messageText = "“\(name)” Was Deleted Outside Mink"
            alert.informativeText =
                "Compare the last loaded version and your unsaved changes. The file no longer exists on disk. Recreate writes your unsaved changes to a new file at this location."
        } else {
            alert.messageText = "“\(name)” Changed Outside Mink"
            alert.informativeText =
                "Compare the last loaded version, your unsaved changes, and the current file on disk. Reload discards your unsaved changes and loads the file from disk. Overwrite replaces the file on disk with your unsaved changes."
        }

        for button in buttons {
            alert.addButton(withTitle: button.title)
        }
        for (index, button) in buttons.enumerated() {
            // Clear any automatic key equivalents so Escape can only reach the
            // explicit cancel choice and no destructive button is the default.
            alert.buttons[index].keyEquivalent = button.isEscape ? "\u{1b}" : ""
        }

        alert.accessoryView = makeComparisonAccessory(
            baseline: baseline,
            local: local,
            disk: disk
        )
        return alert
    }

    static let comparisonAccessorySize = NSSize(width: 840, height: 320)

    static func makeComparisonAccessory(
        baseline: String,
        local: String,
        disk: String?
    ) -> NSView {
        let size = comparisonAccessorySize
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]

        let diskColumn: (title: String, text: String)
        if let disk {
            diskColumn = ("Current File on Disk", disk)
        } else {
            diskColumn = ("Current File on Disk (Deleted)", missingDiskText)
        }
        let columns: [(title: String, text: String)] = [
            ("Last Loaded from Disk", baseline),
            ("Your Unsaved Changes", local),
            diskColumn,
        ]

        let margin: CGFloat = 12
        let spacing: CGFloat = 10
        let labelHeight: CGFloat = 18
        let labelGap: CGFloat = 6
        let columnWidth = floor((size.width - (margin * 2) - (spacing * 2)) / 3)
        let scrollHeight = size.height - (margin * 2) - labelHeight - labelGap

        for (index, column) in columns.enumerated() {
            let x = margin + (CGFloat(index) * (columnWidth + spacing))
            let label = NSTextField(labelWithString: column.title)
            label.frame = NSRect(
                x: x,
                y: size.height - margin - labelHeight,
                width: columnWidth,
                height: labelHeight
            )
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .labelColor
            label.lineBreakMode = .byTruncatingTail
            container.addSubview(label)

            let scrollView = NSScrollView(
                frame: NSRect(
                    x: x,
                    y: margin,
                    width: columnWidth,
                    height: scrollHeight
                )
            )
            scrollView.borderType = .bezelBorder
            scrollView.drawsBackground = true
            scrollView.backgroundColor = .textBackgroundColor
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.hasHorizontalScroller = false

            let contentSize = scrollView.contentSize
            let textView = NSTextView(
                frame: NSRect(origin: .zero, size: contentSize)
            )
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.importsGraphics = false
            textView.usesFontPanel = false
            textView.allowsUndo = false
            textView.drawsBackground = true
            textView.backgroundColor = .textBackgroundColor
            textView.textColor = .textColor
            textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.textContainerInset = NSSize(width: 4, height: 6)
            textView.minSize = NSSize(
                width: 0,
                height: contentSize.height
            )
            textView.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.containerSize = NSSize(
                width: contentSize.width,
                height: CGFloat.greatestFiniteMagnitude
            )
            textView.setAccessibilityLabel(column.title)
            textView.string = column.text
            if let layoutManager = textView.layoutManager,
               let textContainer = textView.textContainer {
                layoutManager.ensureLayout(for: textContainer)
                let used = layoutManager.usedRect(for: textContainer)
                let inset = textView.textContainerInset
                let requiredHeight = ceil(used.height + (inset.height * 2)) + 4
                if requiredHeight > textView.frame.height {
                    textView.frame.size.height = requiredHeight
                }
            }
            scrollView.documentView = textView
            container.addSubview(scrollView)
        }

        return container
    }

    // MARK: - Encoding choice (#18)

    /// Asks whether the file at `url` should be decoded using Windows-1252.
    ///
    /// Returns `true` only when the user explicitly chooses Windows-1252;
    /// Cancel or Escape returns `false` and leaves the document unchanged.
    package static func chooseWindows1252(url: URL) -> Bool {
        let alert = makeWindows1252Alert(url: url)
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func makeWindows1252Alert(url: URL) -> NSAlert {
        let name = url.lastPathComponent
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Use Windows-1252 for “\(name)”?"
        alert.informativeText =
            "This file isn’t valid UTF-8. Choose Use Windows-1252 to decode it with Windows-1252, or Cancel to leave the file unchanged."
        alert.addButton(withTitle: "Use Windows-1252")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = "\u{1b}"
        return alert
    }

    // MARK: - Error presentation

    /// Presents a native warning alert with the given message.
    package static func error(_ message: String) {
        let alert = makeErrorAlert(message)
        alert.runModal()
    }

    static func makeErrorAlert(_ message: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message.isEmpty ? "An unexpected error occurred." : message
        alert.addButton(withTitle: "OK")
        return alert
    }
}
