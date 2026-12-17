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
    guard read(element, "AXRole") as? String != "AXApplication" else { return nil }
    if read(element, "AXIdentifier") as? String == id { return element }
    for child in read(element, "AXChildren") as? [AXUIElement] ?? [] {
        if let match = find(id, in: child) { return match }
    }
    return nil
}

func check(_ arguments: [String], title: String, identifier: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    process.arguments = arguments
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
    guard arguments == ["--demo-harbor"] else { return }
    try key(3, .maskCommand) // Find
    try key(125) // Down
    try key(36) // Return
    try expect("Harbor editor") { find("workbench.tab.OrderService.cs", in: $0) != nil }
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
    try key(13, [.maskCommand, .maskAlternate, .maskShift]) // Close Workspace
    try expect("Home") { find("home.searchField", in: $0) != nil }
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
    try check([file.path], title: "Note.swift — Mink", identifier: "workbench.standalone.documentMenu")
    try check([folder.path], title: folder.lastPathComponent + " — Mink", identifier: "workbench.region.sidebar")
    try check(["--demo-harbor"], title: "Mink", identifier: "home.searchField")
    print("Native launch and keyboard walkthrough passed")
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
