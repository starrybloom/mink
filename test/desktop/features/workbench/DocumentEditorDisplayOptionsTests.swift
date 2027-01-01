import AppKit
import Foundation
@testable import MinkFeatures
import MinkShell
import SwiftUI
import Testing

private func makeIsolatedDisplayDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.display-options.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

@Suite("Editor display options (#53)")
@MainActor
struct DocumentEditorDisplayOptionsTests {
    // MARK: - Helpers

    private func apply(
        _ coordinator: DocumentEditorCoordinator,
        session: DocumentEditorSession,
        documentId: String = "doc",
        text: String,
        lineEnding: String = "LF",
        cursorLine: Int = 1,
        cursorColumn: Int = 1,
        softWrap: Bool = false,
        showsWhitespace: Bool = false
    ) {
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: true,
            lineEnding: lineEnding,
            cursorLine: cursorLine,
            cursorColumn: cursorColumn,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            softWrap: softWrap,
            showsWhitespace: showsWhitespace
        )
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }

    private func settle(
        _ scrollView: NativeEditorScrollView,
        _ coordinator: DocumentEditorCoordinator
    ) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        scrollView.tile()
        scrollView.layoutSubtreeIfNeeded()
        coordinator.layoutDidChange()
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func visualFragmentCharacterLocations(
        in layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) -> [Int] {
        layoutManager.ensureLayout(for: textContainer)
        var locations: [Int] = []
        var glyphIndex = 0
        let glyphCount = layoutManager.numberOfGlyphs
        while glyphIndex < glyphCount {
            var effectiveRange = NSRange(location: 0, length: 0)
            _ = layoutManager.lineFragmentRect(
                forGlyphAt: glyphIndex,
                effectiveRange: &effectiveRange
            )
            guard effectiveRange.length > 0 else { break }
            let characterRange = layoutManager.characterRange(
                forGlyphRange: effectiveRange,
                actualGlyphRange: nil
            )
            locations.append(characterRange.location)
            let nextIndex = NSMaxRange(effectiveRange)
            guard nextIndex > glyphIndex else { break }
            glyphIndex = nextIndex
        }
        return locations
    }

    // MARK: - Soft wrap

    @Test("Soft wrap changes visual rows while preserving logical line numbers and caret")
    func softWrapPreservesLogicalLinesAndCaret() throws {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 240, height: 180)
        let session = DocumentEditorSession()
        let longLine = String(repeating: "alpha ", count: 24) + "beta"
        let text = "\(longLine)\ngamma\ndelta"
        let expectedLineStarts = DocumentEditorText.lineStarts(in: text)
        #expect(expectedLineStarts.count == 3)

        apply(coordinator, session: session, text: text, softWrap: true)
        settle(scrollView, coordinator)

        let textView = session.textView
        #expect(textView.textContainer?.widthTracksTextView == true)
        #expect(!scrollView.hasHorizontalScroller)
        #expect(session.softWrap)

        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        let fragmentLocations = visualFragmentCharacterLocations(
            in: layoutManager,
            textContainer: textContainer
        )
        // The first logical line wraps onto several visual rows.
        #expect(fragmentLocations.count > expectedLineStarts.count)
        #expect(fragmentLocations[0] == 0)

        let rulerNumbers = fragmentLocations.map {
            DocumentEditorText.rulerLineNumber(
                forVisualFragmentAtUTF16Location: $0,
                lineStarts: expectedLineStarts
            )
        }
        // Only the first visual fragment of each logical line gets a number.
        #expect(rulerNumbers.compactMap { $0 } == [1, 2, 3])
        #expect(rulerNumbers.contains(nil))

        let ruler = try #require(coordinator.rulerView)
        #expect(ruler.lineStarts == expectedLineStarts)
        #expect(ruler.lineNumber(atUTF16Location: expectedLineStarts[0]) == 1)
        #expect(ruler.lineNumber(atUTF16Location: expectedLineStarts[1]) == 2)
        #expect(ruler.lineNumber(atUTF16Location: expectedLineStarts[2]) == 3)

        // A caret inside the wrapped second line maps to the same logical
        // line/column and survives toggling wrapping off and on.
        let caretLocation = DocumentEditorText.utf16Location(line: 2, column: 3, in: text)
        let selection = NSRange(location: caretLocation, length: 4)
        textView.setSelectedRange(selection)
        coordinator.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
        )
        let position = DocumentEditorText.lineColumn(
            forUTF16Location: selection.location,
            in: textView.string
        )
        #expect(position.line == 2)
        #expect(position.column == 3)

        apply(coordinator, session: session, text: text, softWrap: false)
        settle(scrollView, coordinator)
        #expect(textView.textContainer?.widthTracksTextView == false)
        #expect(scrollView.hasHorizontalScroller)
        #expect(!session.softWrap)
        #expect(textView.selectedRange() == selection)
        #expect(textView.string == text)
        #expect(ruler.lineNumber(atUTF16Location: selection.location) == 2)

        apply(coordinator, session: session, text: text, softWrap: true)
        settle(scrollView, coordinator)
        #expect(textView.selectedRange() == selection)
        #expect(textView.string == text)
        #expect(textView.textContainer?.widthTracksTextView == true)
        #expect(ruler.lineNumber(atUTF16Location: selection.location) == 2)
    }

    @Test("Wrapping reflows to the viewport width without rebuilding text storage")
    func softWrapReflowsToViewportWidth() throws {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 260, height: 180)
        let session = DocumentEditorSession()
        let text = "one\n" + String(repeating: "word ", count: 30) + "\nthree"
        apply(coordinator, session: session, text: text, softWrap: false)
        settle(scrollView, coordinator)

        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        let storage = try #require(textView.textStorage)
        let unwrappedHeight = layoutManager.usedRect(for: textContainer).height
        let unwrappedWidth = textView.frame.width
        let characterLength = (text as NSString).length

        apply(coordinator, session: session, text: text, softWrap: true)
        settle(scrollView, coordinator)

        #expect(textView.textStorage === storage)
        #expect(textView.string == text)
        #expect(storage.length == characterLength)
        let wrappedUsed = layoutManager.usedRect(for: textContainer)
        #expect(wrappedUsed.height > unwrappedHeight)
        let clip = scrollView.contentView
        let expectedVisibleWidth = max(
            clip.bounds.width - clip.contentInsets.left - clip.contentInsets.right,
            1
        )
        #expect(textView.frame.width <= max(expectedVisibleWidth, unwrappedWidth) + 1)
        #expect(abs(textView.frame.width - expectedVisibleWidth) < 1.5)
        #expect(layoutManager.numberOfGlyphs <= characterLength)
    }

    @Test("Toggling display options keeps editor focus, selection, and vertical scroll")
    func displayToggleKeepsFocusAndScroll() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 360, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        let session = DocumentEditorSession()
        let text = (1...60).map { "line \($0) " + String(repeating: "x", count: 40) }
            .joined(separator: "\n")
        coordinator.update(
            session: session,
            documentId: "doc",
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: true
        )
        settle(scrollView, coordinator)
        coordinator.windowDidChange()
        let textView = session.textView
        #expect(window.firstResponder === textView)

        let selection = NSRange(location: 320, length: 5)
        textView.setSelectedRange(selection)
        coordinator.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
        )
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 60))
        scrollView.reflectScrolledClipView(clip)
        coordinator.clipViewBoundsDidChange()
        let scrollBefore = clip.bounds.origin.y

        coordinator.update(
            session: session,
            documentId: "doc",
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: scrollBefore,
            zoomPercent: 100,
            isFocused: true,
            softWrap: true,
            showsWhitespace: true
        )
        settle(scrollView, coordinator)
        #expect(window.firstResponder === textView)
        #expect(textView.selectedRange() == selection)
        #expect(textView.textContainer?.widthTracksTextView == true)
        #expect(abs(clip.bounds.origin.x + clip.contentInsets.left) < 0.5)
        #expect(abs(clip.bounds.origin.y - scrollBefore) < 1.5)
        #expect(textView.string == text)
    }

    // MARK: - Whitespace markers

    @Test("Whitespace markers distinguish spaces from tabs without mutating text")
    func whitespaceMarkersDistinguishSpacesAndTabs() throws {
        #expect(DocumentWhitespaceKind.kind(for: 0x20) == .space)
        #expect(DocumentWhitespaceKind.kind(for: 0x09) == .tab)
        #expect(DocumentWhitespaceKind.kind(for: 0x0A) == nil)
        #expect(DocumentWhitespaceKind.kind(for: 0x41) == nil)
        #expect(DocumentWhitespaceKind.space.symbol != DocumentWhitespaceKind.tab.symbol)

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 140)
        let session = DocumentEditorSession()
        let text = "a\tb c d"
        apply(coordinator, session: session, text: text, showsWhitespace: true)
        settle(scrollView, coordinator)

        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager as? DocumentEditorLayoutManager)
        let textContainer = try #require(textView.textContainer)
        #expect(session.showsWhitespace)
        #expect(layoutManager.showsWhitespaceMarkers)
        #expect(textView.string == text)
        #expect(textView.textStorage?.length == (text as NSString).length)

        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        let markers = layoutManager.whitespaceMarkers(inGlyphRange: glyphRange)
        #expect(markers.map(\.kind) == [.tab, .space, .space])
        #expect(Set(markers.map(\.kind.symbol)).count == 2)
        // The tab marker spans the tab stop, not just a single space advance.
        let tabMarker = markers[0]
        let spaceWidth = markers[1].rect.width
        #expect(tabMarker.rect.width > spaceWidth)
        #expect(tabMarker.characterRange == NSRange(location: 1, length: 1))
        #expect(spaceWidth > 0)
        #expect(markers[1].characterRange == NSRange(location: 3, length: 1))

        apply(coordinator, session: session, text: text, showsWhitespace: false)
        settle(scrollView, coordinator)
        #expect(!session.showsWhitespace)
        #expect(!layoutManager.showsWhitespaceMarkers)

        let disabledMarkers = layoutManager.whitespaceMarkers(inGlyphRange: glyphRange)
        // Marker geometry stays queryable, but rendering is disabled.
        #expect(disabledMarkers.count == 3)
        #expect(textView.string == text)
    }

    @Test("Whitespace markers draw distinct ink for tabs and spaces only when enabled")
    func whitespaceMarkersRenderDistinctInk() throws {
        let session = DocumentEditorSession()
        _ = session.loadIfNeeded(
            documentId: "render",
            text: "a\tb c",
            lineEnding: "LF",
            initialLine: 1,
            initialColumn: 1,
            initialScrollOffset: 0,
            isEditable: true,
            zoomPercent: 100
        )
        let textView = session.textView
        textView.frame = NSRect(x: 0, y: 0, width: 220, height: 60)
        let layoutManager = try #require(textView.layoutManager as? DocumentEditorLayoutManager)
        let textContainer = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        let markers = layoutManager.whitespaceMarkers(inGlyphRange: glyphRange)
        let tab = try #require(markers.first { $0.kind == .tab })
        let space = try #require(markers.first { $0.kind == .space })
        let origin = NSPoint(x: 12, y: 8)

        func inkColumns(
            enabled: Bool,
            marker: DocumentWhitespaceMarker
        ) throws -> Set<Int> {
            session.applyShowWhitespace(enabled)
            let width = 220
            let height = 60
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)).fill()
            layoutManager.drawBackground(forGlyphRange: glyphRange, at: origin)
            NSGraphicsContext.restoreGraphicsState()

            let minX = max(0, Int((origin.x + marker.rect.minX).rounded(.down)))
            let maxX = min(width - 1, Int((origin.x + marker.rect.maxX).rounded(.up)))
            var columns = Set<Int>()
            guard minX <= maxX else { return columns }
            for x in minX...maxX {
                for y in 0..<height {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                        continue
                    }
                    if color.redComponent < 0.9,
                       color.greenComponent < 0.9,
                       color.blueComponent < 0.9 {
                        columns.insert(x)
                    }
                }
            }
            return columns
        }

        let disabledTab = try inkColumns(enabled: false, marker: tab)
        let disabledSpace = try inkColumns(enabled: false, marker: space)
        #expect(disabledTab.isEmpty)
        #expect(disabledSpace.isEmpty)

        let enabledTab = try inkColumns(enabled: true, marker: tab)
        let enabledSpace = try inkColumns(enabled: true, marker: space)
        #expect(!enabledTab.isEmpty)
        #expect(!enabledSpace.isEmpty)
        // The tab arrow spans the tab stop; the space dot stays near its center.
        #expect(enabledTab.count > enabledSpace.count)
        #expect(enabledTab.count >= 8)
    }

    // MARK: - Purity: no dirty flag, no undo, no text change

    @Test("Toggling wrap and whitespace never marks the document dirty or touches undo")
    func displayTogglesStayVisualOnly() throws {
        let model = WorkbenchViewModel()
        let text = "  alpha\n\tbeta"
        var document = WorkbenchDocument(id: "Doc.cs", fileName: "Doc.cs", lineEnding: "LF")
        document.editableText = text
        document.baseline = try? DocumentFile(data: Data(text.utf8))
        model.configureWorkspace(solutionTree: [], fileTree: [], documents: ["Doc.cs": document])
        model.openDocument("Doc.cs")
        let initialRevision = try #require(model.documents["Doc.cs"]?.recoveryRevision)

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: 160)
        coordinator.configureCallbacks(for: model)
        var emittedTextChanges: [(String, String)] = []
        let modelTextChange = coordinator.onTextChange
        coordinator.onTextChange = { documentId, newText in
            emittedTextChanges.append((documentId, newText))
            modelTextChange?(documentId, newText)
        }

        let session = model.editorSession(for: "Doc.cs")
        apply(coordinator, session: session, documentId: "Doc.cs", text: text)
        settle(scrollView, coordinator)
        let textView = session.textView
        let selection = NSRange(location: 3, length: 2)
        textView.setSelectedRange(selection)

        // Every display option toggled on: still clean, no undo, same text.
        apply(
            coordinator,
            session: session,
            documentId: "Doc.cs",
            text: text,
            softWrap: true,
            showsWhitespace: true
        )
        settle(scrollView, coordinator)
        #expect(emittedTextChanges.isEmpty)
        #expect(model.documents["Doc.cs"]?.isDirty == false)
        #expect(model.documents["Doc.cs"]?.editableText == text)
        #expect(model.documents["Doc.cs"]?.recoveryRevision == initialRevision)
        #expect(!session.undoManager.canUndo)
        #expect(!session.undoManager.canRedo)
        #expect(session.textView.string == text)
        #expect(session.textView.selectedRange() == selection)

        // Toggling back off is equally pure.
        apply(coordinator, session: session, documentId: "Doc.cs", text: text)
        settle(scrollView, coordinator)
        #expect(emittedTextChanges.isEmpty)
        #expect(model.documents["Doc.cs"]?.isDirty == false)
        #expect(model.documents["Doc.cs"]?.editableText == text)
        #expect(model.documents["Doc.cs"]?.recoveryRevision == initialRevision)
        #expect(!session.undoManager.canUndo)
        #expect(session.textView.string == text)
        #expect(session.textView.selectedRange() == selection)

        // With an existing edit in undo history, toggles keep the stack intact.
        let sessionTwo = DocumentEditorSession()
        apply(coordinator, session: sessionTwo, documentId: "Doc.cs", text: text)
        settle(scrollView, coordinator)
        let editingView = sessionTwo.textView
        editingView.setSelectedRange(NSRange(location: 0, length: 2))
        editingView.insertText("Z", replacementRange: editingView.selectedRange())
        let editedText = editingView.string
        #expect(editedText != text)
        let revisionAfterEdit = try #require(model.documents["Doc.cs"]?.recoveryRevision)
        #expect(sessionTwo.undoManager.canUndo)

        apply(
            coordinator,
            session: sessionTwo,
            documentId: "Doc.cs",
            text: editedText,
            softWrap: true,
            showsWhitespace: true
        )
        settle(scrollView, coordinator)
        #expect(editingView.string == editedText)
        #expect(sessionTwo.undoManager.canUndo)
        #expect(model.documents["Doc.cs"]?.recoveryRevision == revisionAfterEdit)

        apply(
            coordinator,
            session: sessionTwo,
            documentId: "Doc.cs",
            text: editedText,
            softWrap: false,
            showsWhitespace: false
        )
        settle(scrollView, coordinator)
        #expect(editingView.string == editedText)
        #expect(sessionTwo.undoManager.canUndo)
        #expect(model.documents["Doc.cs"]?.recoveryRevision == revisionAfterEdit)

        editingView.undo(nil)
        #expect(editingView.string == text)
        editingView.redo(nil)
        #expect(editingView.string == editedText)
    }

    // MARK: - View model, preferences and menus

    @Test("View model toggles editor display options and commits them to preferences")
    func viewModelDisplayOptionToggles() {
        let viewModel = WorkbenchViewModel()
        #expect(!viewModel.editorSoftWrap)
        #expect(!viewModel.editorShowWhitespace)

        var softWrapCommits: [Bool] = []
        var whitespaceCommits: [Bool] = []
        viewModel.onEditorSoftWrapCommit = { softWrapCommits.append($0) }
        viewModel.onEditorShowWhitespaceCommit = { whitespaceCommits.append($0) }

        viewModel.toggleEditorSoftWrap()
        #expect(viewModel.editorSoftWrap)
        viewModel.toggleEditorSoftWrap()
        #expect(!viewModel.editorSoftWrap)
        #expect(softWrapCommits == [true, false])

        viewModel.toggleEditorShowWhitespace()
        #expect(viewModel.editorShowWhitespace)
        viewModel.toggleEditorShowWhitespace()
        #expect(!viewModel.editorShowWhitespace)
        #expect(whitespaceCommits == [true, false])

        // Setting the same value again does not emit another commit.
        viewModel.setEditorSoftWrap(false)
        viewModel.setEditorShowWhitespace(false)
        #expect(softWrapCommits == [true, false])
        #expect(whitespaceCommits == [true, false])
    }

    @Test("Menu availability exposes editor display toggles only with an active document")
    func menuAvailabilityForDisplayOptions() {
        let noWindow = ShellCommandAvailability.noWindow
        #expect(!noWindow.canToggleSoftWrap)
        #expect(!noWindow.canToggleShowWhitespace)

        let model = WorkbenchViewModel()
        let home = ShellCommandAvailability.make(surface: .home, workbench: model)
        #expect(!home.canToggleSoftWrap)
        #expect(!home.canToggleShowWhitespace)

        let emptyWorkbench = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(!emptyWorkbench.canToggleSoftWrap)
        #expect(!emptyWorkbench.canToggleShowWhitespace)

        var document = WorkbenchDocument(id: "Doc.cs", fileName: "Doc.cs", lineEnding: "LF")
        document.editableText = "class C {}"
        model.configureWorkspace(solutionTree: [], fileTree: [], documents: ["Doc.cs": document])
        model.openDocument("Doc.cs")
        let workbench = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(workbench.canToggleSoftWrap)
        #expect(workbench.canToggleShowWhitespace)
    }

    @Test("Preferences persist soft wrap and whitespace independently and repair invalid values")
    func preferencesPersistDisplayOptions() throws {
        let (defaults, suiteName) = makeIsolatedDisplayDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DesktopPreferencesStore(defaults: defaults)
        #expect(!store.editorSoftWrap)
        #expect(!store.editorShowWhitespace)
        #expect(store.source(for: .editorSoftWrap) == .absent)
        #expect(store.source(for: .editorShowWhitespace) == .absent)
        #expect(defaults.object(forKey: DesktopPreferenceID.editorSoftWrap.storageKey) == nil)
        #expect(defaults.object(forKey: DesktopPreferenceID.editorShowWhitespace.storageKey) == nil)
        #expect(DesktopPreferenceID.editorSoftWrap.storageKey == "mink.preferences.editorSoftWrap")
        #expect(DesktopPreferenceID.editorShowWhitespace.storageKey == "mink.preferences.editorShowWhitespace")

        #expect(store.setEditorSoftWrap(true))
        #expect(store.editorSoftWrap)
        #expect(!store.editorShowWhitespace)
        #expect(store.source(for: .editorSoftWrap) == .explicit)
        #expect(store.source(for: .editorShowWhitespace) == .absent)

        #expect(store.setEditorShowWhitespace(true))
        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.editorSoftWrap)
        #expect(reloaded.editorShowWhitespace)
        #expect(reloaded.source(for: .editorSoftWrap) == .explicit)
        #expect(reloaded.source(for: .editorShowWhitespace) == .explicit)

        let viewModel = WorkbenchViewModel()
        reloaded.apply(to: viewModel)
        #expect(viewModel.editorSoftWrap)
        #expect(viewModel.editorShowWhitespace)

        reloaded.resetToDefault(.editorSoftWrap)
        #expect(!reloaded.editorSoftWrap)
        #expect(reloaded.editorShowWhitespace)
        #expect(reloaded.source(for: .editorSoftWrap) == .absent)
        #expect(defaults.object(forKey: DesktopPreferenceID.editorSoftWrap.storageKey) == nil)
        reloaded.apply(to: viewModel)
        #expect(!viewModel.editorSoftWrap)
        #expect(viewModel.editorShowWhitespace)

        // A damaged boolean entry falls back with a readable warning.
        defaults.set("yes", forKey: DesktopPreferenceID.editorShowWhitespace.storageKey)
        defaults.set(true, forKey: DesktopPreferenceID.editorSoftWrap.storageKey)
        let damaged = DesktopPreferencesStore(defaults: defaults)
        #expect(damaged.editorSoftWrap)
        #expect(!damaged.editorShowWhitespace)
        #expect(damaged.source(for: .editorSoftWrap) == .explicit)
        #expect(damaged.source(for: .editorShowWhitespace) == .invalidFallback)
        let issue = try #require(damaged.issue(for: .editorShowWhitespace))
        #expect(issue.reason == .notABoolean)
        #expect(issue.message.localizedCaseInsensitiveContains("whitespace"))
        #expect(issue.message.contains("Off"))
        #expect(damaged.issues.count == 1)

        damaged.repairInvalidPreferences()
        #expect(damaged.issues.isEmpty)
        #expect(damaged.source(for: .editorShowWhitespace) == .absent)
        #expect(damaged.editorSoftWrap)
        #expect(damaged.source(for: .editorSoftWrap) == .explicit)

        // Direct view model changes are recorded; applying updates only that model value.
        let freshDefaults = makeIsolatedDisplayDefaults()
        defer { freshDefaults.defaults.removePersistentDomain(forName: freshDefaults.suiteName) }
        let freshStore = DesktopPreferencesStore(defaults: freshDefaults.defaults)
        let freshModel = WorkbenchViewModel()
        #expect(!freshStore.record(from: freshModel))
        freshModel.editorShowWhitespace = true
        #expect(freshStore.record(from: freshModel))
        #expect(freshStore.editorShowWhitespace)
        #expect(!freshStore.editorSoftWrap)
        #expect(freshStore.source(for: .editorShowWhitespace) == .explicit)
        #expect(freshStore.source(for: .editorSoftWrap) == .absent)

        freshStore.setEditorSoftWrap(true)
        freshStore.apply(.editorSoftWrap, to: freshModel)
        #expect(freshModel.editorSoftWrap)
        freshStore.apply(.editorShowWhitespace, to: freshModel)
        #expect(freshModel.editorShowWhitespace)
    }
}
