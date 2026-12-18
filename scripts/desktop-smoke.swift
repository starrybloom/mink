// Run with just test-native in a logged-in macOS session.
import AppKit

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, key as CFString, &value)
    return value
}

func find(_ id: String, in element: AXUIElement) -> AXUIElement? {
    // A locked session can return the application itself as its own window.
    let role = read(element, "AXRole") as? String
    guard role != "AXApplication" else { return nil }
    // Skip file listings when locating the picker controls.
    if id == "CancelButton", role == "AXList" || role == "AXOutline" || role == "AXTable" { return nil }
    if let identifier = read(element, "AXIdentifier") as? String,
       identifier == id || (id == "home.recentRow." && identifier.hasPrefix(id)) { return element }
    for child in read(element, "AXChildren") as? [AXUIElement] ?? [] {
        if let match = find(id, in: child) { return match }
    }
    return nil
}

let suite = "mink.smoke." + UUID().uuidString
defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

func check(_ arguments: [String], title: String, identifier: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(["MINK_TEST_DEFAULTS_SUITE": suite]) { _, new in new }
    let start = ProcessInfo.processInfo.systemUptime
    try process.run()
    defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
    let app = AXUIElementCreateApplication(process.processIdentifier)

    func expect(_ message: String, _ matches: (AXUIElement) -> Bool) throws {
        let start = ProcessInfo.processInfo.systemUptime
        while process.isRunning && ProcessInfo.processInfo.systemUptime - start < 6 {
            if let windows = read(app, "AXWindows") as? [AXUIElement], windows.count == 1, matches(windows[0]) {
                return
            }
            usleep(50_000)
        }
        throw Failure("Expected one Mink window with \(message) for \(arguments)")
    }

    func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) throws {
        guard process.isRunning else { throw Failure("Mink exited during the walkthrough") }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            event.flags = flags
            event.postToPid(process.processIdentifier)
        }
        usleep(200_000)
    }

    try expect(title + " and " + identifier) {
        read($0, "AXTitle") as? String == title && find(identifier, in: $0) != nil
    }
    let startup = ProcessInfo.processInfo.systemUptime - start
    print("\(identifier) ready in \(Int(startup * 1000)) ms")
    if identifier == "workbench.standalone.documentMenu" {
        let file = URL(fileURLWithPath: arguments[0])
        try Data("external".utf8).write(to: file, options: .atomic)
        try expect("clean editor reloaded after atomic replacement") { _ in
            guard let focus = read(app, "AXFocusedUIElement") else { return false }
            return read(focus as! AXUIElement, "AXValue") as? String == "external"
        }
        try key(0, .maskCommand) // Select All
        try key(7) // X
        try key(6, .maskCommand) // Undo
        try key(6, [.maskCommand, .maskShift]) // Redo
        guard try Data(contentsOf: file) == Data("external".utf8) else {
            throw Failure("Editing wrote to disk before Save")
        }
        try key(1, .maskCommand)
        try expect("saved replacement text") { _ in (try? Data(contentsOf: file)) == Data("x".utf8) }
        return
    }
    if identifier == "workbench.region.sidebar" {
        try key(1) // S selects Sources
        try key(124) // Right loads the directory
        let child = "file.Sources/Example.swift"
        try expect("expanded Sources folder") { find("workbench.tree.node." + child, in: $0) != nil }
        try key(53) // Escape clears the prefix
        try key(125) // Down highlights the child
        try expect("accessible Explorer selection without opening a tab") { window in
            guard let parent = find("workbench.tree.node.file.Sources", in: window),
                  let selected = find("workbench.tree.node." + child, in: window) else { return false }
            return read(parent, "AXDescription") as? String == "Sources, level 2, expanded"
                && read(selected, "AXDescription") as? String == "Example.swift, level 3, selected"
                && find("workbench.tab." + child, in: window) == nil
        }
        try key(36)
        try expect("activated file") { find("workbench.tab." + child, in: $0) != nil }
        return
    }
    if identifier == "home.action.newFile" {
        // Traverse Open Folder and Open File before activating New File.
        for _ in 0..<3 { try key(48) }
        try key(49)
        try expect("keyboard-created untitled document") {
            read($0, "AXTitle") as? String == "Untitled.cs — Mink"
        }
        return
    }
    if identifier == "home.recentRow." {
        try key(36) // Return opens the restored selection.
        try expect("restored folder") { find("workbench.region.sidebar", in: $0) != nil }
        return
    }
    if arguments.isEmpty {
        try expect("keyboard focus on Open Solution or Project") { _ in
            guard let focus = read(app, "AXFocusedUIElement") else { return false }
            return find("home.openProjectOrSolution", in: focus as! AXUIElement) != nil
        }
        try key(49) // Space activates the focused primary action.
        try cancelPicker()
        try expect("Home after Space") { sheet($0) == nil }
        try key(43, .maskCommand) // Settings
        for _ in 0..<60 {
            let windows = read(app, "AXWindows") as? [AXUIElement] ?? []
            if windows.contains(where: { read($0, "AXTitle") as? String == "Settings" }) { return }
            usleep(50_000)
        }
        throw Failure("Settings did not open")
    }
    guard arguments == ["--demo-harbor"] else { return }
    func openHarbor() throws {
        try key(126) // Up to the first recent even after returning Home.
        try key(36) // Return
        try expect("Harbor editor") { find("workbench.tab.OrderService.cs", in: $0) != nil }
    }

    func closeWorkspace() throws {
        try key(13, [.maskCommand, .maskAlternate, .maskShift])
        try expect("Home without workspace controls") {
            read($0, "AXTitle") as? String == "Mink"
                && find("home.searchField", in: $0) != nil
                && find("workbench.toolbar.branch", in: $0) == nil
                && find("workbench.region.editor", in: $0) == nil
        }
    }

    try key(3, .maskCommand) // Focus search on the first launch.
    try key(4) // H
    try key(0, .maskCommand) // Select All stays in the field.
    try expect("selected search text") { _ in
        guard let focus = read(app, "AXFocusedUIElement") else { return false }
        let field = focus as! AXUIElement
        return read(field, "AXIdentifier") as? String == "home.searchField"
            && (read(field, "AXSelectedText") as? String)?.lowercased() == "h"
    }
    try key(51) // Delete selection.
    try openHarbor()
    try key(30, [.maskCommand, .maskShift]) // Next document
    try expect("Order.cs active") {
        guard let tab = find("workbench.tab.Order.cs", in: $0) else { return false }
        return (read(tab, "AXDescription") as? String)?.contains("active tab") == true
    }
    try key(31, [.maskControl, .maskCommand]) // Open documents
    try expect("document chooser") { find("workbench.chooser.filter", in: $0) != nil }
    try key(53) // Escape
    try expect("editor focus") { _ in
        guard let focus = read(app, "AXFocusedUIElement") else { return false }
        return read(focus as! AXUIElement, "AXIdentifier") as? String == "workbench.region.editor"
    }
    try key(97, [.maskSecondaryFn, .maskShift]) // Shift-F6 to the sidebar
    try key(48) // Filter
    try key(48) // Divider
    for (code, width) in [(124, 274), (53, 264), (124, 274), (36, 274)] {
        try key(CGKeyCode(code))
        try expect("sidebar at \(width) points") {
            guard let divider = find("workbench.sidebar.divider", in: $0) else { return false }
            return (read(divider, "AXValue") as? String)?.hasPrefix(String(width)) == true
        }
    }
    try key(18, .maskCommand) // Focus Editor
    try expect("editor focus after keyboard resize") { _ in
        guard let focus = read(app, "AXFocusedUIElement") else { return false }
        return read(focus as! AXUIElement, "AXIdentifier") as? String == "workbench.region.editor"
    }
    try closeWorkspace()
    try openHarbor()
    guard let window = (read(app, "AXWindows") as? [AXUIElement])?.first else {
        throw Failure("No workspace window")
    }
    var compact = CGSize(width: 720, height: 480)
    guard let size = AXValueCreate(.cgSize, &compact),
          AXUIElementSetAttributeValue(window, "AXSize" as CFString, size) == .success else {
        throw Failure("Could not resize the workspace")
    }
    try expect("compact editor without hidden dividers") {
        find("workbench.region.editor", in: $0) != nil
            && find("workbench.sidebar.divider", in: $0) == nil
            && find("workbench.properties.divider", in: $0) == nil
    }
    for _ in 0..<4 { try key(13, .maskCommand) } // Close each sample tab.
    try expect("empty Harbor workspace") {
        read($0, "AXTitle") as? String == "Harbor — Mink"
            && find("workbench.compactToolbar.toggleSidebar", in: $0) != nil
            && find("workbench.tab.OrderService.cs", in: $0) == nil
            && find("workbench.tab.Program.cs", in: $0) == nil
            && find("workbench.tab.Order.cs", in: $0) == nil
            && find("workbench.tab.OrdersController.cs", in: $0) == nil
    }
    try closeWorkspace()
    try expect("search focus after closing the workspace") { _ in
        guard let focus = read(app, "AXFocusedUIElement") else { return false }
        return read(focus as! AXUIElement, "AXIdentifier") as? String == "home.searchField"
    }
    try key(31, .maskCommand) // Open Solution or Project
    func sheet(_ window: AXUIElement) -> AXUIElement? {
        (read(window, "AXChildren") as? [AXUIElement] ?? []).first {
            read($0, "AXRole") as? String == "AXSheet"
        }
    }
    func cancelPicker() throws {
        // The system picker handles cancellation in its own view service.
        try expect("system picker") { window in
            guard let panel = sheet(window) else { return false }
            return find("CancelButton", in: panel) != nil
        }
        guard let running = NSRunningApplication(processIdentifier: process.processIdentifier) else { throw Failure("Mink exited") }
        running.activate(options: [.activateAllWindows])
        try expect("foreground picker") { running.isActive && sheet($0) != nil }
        // The picker enters the AX tree before its presentation animation ends.
        usleep(650_000)
        guard running.isActive, let host = (read(app, "AXWindows") as? [AXUIElement])?.first, sheet(host) != nil else { throw Failure("Picker lost focus") }
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }
    try cancelPicker()
    try expect("Home after picker cancellation") {
        guard sheet($0) == nil, let focus = read(app, "AXFocusedUIElement") else { return false }
        return read(focus as! AXUIElement, "AXIdentifier") as? String == "home.searchField"
    }
    try key(13, [.maskCommand, .maskShift]) // Close the last window.
    for _ in 0..<60 {
        if (read(app, "AXWindows") as? [AXUIElement])?.isEmpty == true { break }
        usleep(50_000)
    }
    guard process.isRunning, (read(app, "AXWindows") as? [AXUIElement])?.isEmpty == true else {
        throw Failure("Closing the last window should leave Mink running without windows")
    }
    let reopen = NSAppleEventDescriptor(
        eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
        targetDescriptor: NSAppleEventDescriptor(processIdentifier: process.processIdentifier),
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    _ = try reopen.sendEvent(options: .noReply, timeout: 2)
    try expect("one Home window after reopening") { find("home.searchField", in: $0) != nil }
    try key(12, .maskCommand)
    for _ in 0..<60 where process.isRunning { usleep(50_000) }
    guard !process.isRunning, process.terminationStatus == 0 else {
        throw Failure("Confirmed Quit did not exit cleanly")
    }
}

do {
    guard CommandLine.arguments.count == 2 else { throw Failure("Run with just test-native") }
    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow" else {
        throw Failure("Unlock the macOS session before running just test-native.")
    }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
        throw Failure("This test needs macOS Accessibility access for the invoking terminal.")
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Note.swift")
    try "let value = 42".write(to: file, atomically: true, encoding: .utf8)
    try check([], title: "Mink", identifier: "home.emptyRecents")
    try check([], title: "Mink", identifier: "home.action.newFile")
    try check([file.path], title: "Note.swift — Mink", identifier: "workbench.standalone.documentMenu")
    let sources = folder.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: false)
    try "let example = 1".write(to: sources.appendingPathComponent("Example.swift"), atomically: true, encoding: .utf8)
    try check([folder.path], title: folder.lastPathComponent + " — Mink", identifier: "workbench.region.sidebar")
    try check([], title: "Mink", identifier: "home.recentRow.")
    try check(["--demo-harbor"], title: "Mink", identifier: "home.searchField")
    print("Native launch and keyboard walkthrough passed")
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
