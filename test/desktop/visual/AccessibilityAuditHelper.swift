import AppKit
import CoreFoundation
import Foundation
import SwiftUI

/// Snapshot of a single macOS accessibility element discovered in a hosted SwiftUI view.
struct AccessibleElementSnapshot: Sendable, Hashable {
    let role: String?
    let subrole: String?
    let label: String?
    let title: String?
    let value: String?
    let identifier: String?
    let isEnabled: Bool
    let frame: CGRect
}

/// Mounts a SwiftUI view in an offscreen `NSWindow` and walks the real macOS
/// accessibility tree so tests can inspect roles, labels, identifiers, and frames.
@MainActor
final class AccessibilityAuditHelper {
    let window: NSWindow
    let hostingView: NSView
    private let unmount: () -> Void

    init<V: View>(
        rootView: V,
        size: CGSize = CGSize(width: 800, height: 600),
        appearance: NSAppearance.Name = .aqua,
        isActiveWindow: Bool = true
    ) {
        Self.installMainRunLoopGuardIfNeeded()
        _ = NSApplication.shared
        // SwiftUI only materializes its accessibility node tree when the app
        // runs with a regular activation policy. The window itself stays
        // offscreen and is never ordered front.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }

        let colorScheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let wrapped = rootView
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, colorScheme)
            .environment(\.controlActiveState, isActiveWindow ? .key : .inactive)

        let hostingView = NSHostingView(rootView: Optional(wrapped))
        let contentRect = NSRect(origin: .zero, size: size)
        hostingView.frame = contentRect

        let window = NSWindow(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        hostingView.wantsLayer = true

        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        hostingView.displayIfNeeded()
        Self.pumpApplicationEvents(hostingView: hostingView)

        self.window = window
        self.hostingView = hostingView
        self.unmount = {
            hostingView.rootView = nil
            hostingView.layoutSubtreeIfNeeded()
        }
    }

    /// Walks the accessibility tree rooted at the hosted view and returns every
    /// element with accessibility information.
    func snapshotElements() -> [AccessibleElementSnapshot] {
        Self.pumpApplicationEvents(hostingView: hostingView)

        var results: [AccessibleElementSnapshot] = []
        var visited = Set<ObjectIdentifier>()
        collect(from: hostingView, visited: &visited, into: &results)
        return results
    }

    /// Looks up the first element matching the given identifier.
    func element(withIdentifier identifier: String) -> AccessibleElementSnapshot? {
        snapshotElements().first { $0.identifier == identifier }
    }

    /// Convenience factory: mount, walk, and return snapshots for a view.
    static func audit<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 800, height: 600),
        appearance: NSAppearance.Name = .aqua,
        isActiveWindow: Bool = true
    ) -> [AccessibleElementSnapshot] {
        let helper = AccessibilityAuditHelper(
            rootView: view,
            size: size,
            appearance: appearance,
            isActiveWindow: isActiveWindow
        )
        let elements = helper.snapshotElements()
        // Closing a window leaves its SwiftUI root alive and able to reattach shared editor sessions.
        helper.unmount()
        helper.window.orderOut(nil)
        helper.window.close()
        drainMainRunLoopStop()
        return elements
    }

    private static var isMainRunLoopGuardInstalled = false
    private static var nestedDefaultModeDepth = 0
    private static var isRunningReplacementLoop = false

    /// Prevents asynchronous `HIToolbox` `CFRunLoopStop(CFRunLoopGetMain())`
    /// callbacks posted by AppKit's `_NSEventThread` from causing
    /// `swift_task_asyncMainDrainQueueImpl`'s outer `CFRunLoopRun()` to return
    /// and prematurely call `exit(0)` during `swift test`.
    static func installMainRunLoopGuardIfNeeded() {
        guard !isMainRunLoopGuardInstalled else { return }
        let processInfo = ProcessInfo.processInfo
        guard processInfo.processName.contains("testing-helper")
            || processInfo.arguments.contains("--testing-library")
        else {
            return
        }
        isMainRunLoopGuardInstalled = true

        let activities = CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.exit.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            activities,
            true,
            Int.max
        ) { observer, activity in
            MainActor.assumeIsolated {
                if activity == .entry {
                    nestedDefaultModeDepth += 1
                } else if activity == .exit {
                    if nestedDefaultModeDepth > 0 {
                        nestedDefaultModeDepth -= 1
                    } else if !isRunningReplacementLoop {
                        isRunningReplacementLoop = true
                        if let observer {
                            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .defaultMode)
                        }
                        while true {
                            CFRunLoopRun()
                        }
                    }
                }
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
        }
    }

    static func drainMainRunLoopStop() {
        for _ in 0..<5 {
            let result = CFRunLoopRunInMode(.defaultMode, 0.001, false)
            if result == .timedOut {
                break
            }
        }
    }

    // MARK: - Application event pump

    private static var didFinishLaunching = false

    /// SwiftUI lazily builds its accessibility nodes through the AppKit event
    /// loop. Pumping events once materializes nodes, and draining `.defaultMode`
    /// afterward clears the pending stop so Swift Testing keeps running.
    static func pumpApplicationEvents(hostingView: NSView) {
        if !didFinishLaunching {
            didFinishLaunching = true
            NSApplication.shared.finishLaunching()
            // A self-query activates SwiftUI accessibility even without an external AX client.
            var windows: CFTypeRef?
            AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
        }
        TestHostQuitGuard.shared.install()
        for _ in 0..<10 {
            let until = Date(timeIntervalSinceNow: 0.005)
            while let event = NSApp.nextEvent(
                matching: .any,
                until: until,
                inMode: .default,
                dequeue: true
            ) {
                NSApp.sendEvent(event)
            }
            hostingView.layoutSubtreeIfNeeded()
        }
        drainMainRunLoopStop()
    }

    // MARK: - Traversal

    private func collect(
        from object: NSObject,
        visited: inout Set<ObjectIdentifier>,
        into results: inout [AccessibleElementSnapshot]
    ) {
        let objectID = ObjectIdentifier(object)
        guard !visited.contains(objectID) else { return }
        visited.insert(objectID)

        if let snapshot = Self.snapshot(of: object), Self.shouldInclude(snapshot) {
            results.append(snapshot)
        }

        for child in Self.accessibilityChildren(of: object) {
            if let childObject = child as? NSObject {
                collect(from: childObject, visited: &visited, into: &results)
            }
        }
    }

    private static func accessibilityChildren(of object: NSObject) -> [Any] {
        if let accessible = object as? any NSAccessibilityProtocol {
            if let children = accessible.accessibilityChildren(), !children.isEmpty {
                return children
            }
            if let ordered = accessible.accessibilityChildrenInNavigationOrder(), !ordered.isEmpty {
                return ordered
            }
        }
        // SwiftUI's private AccessibilityNode class implements the
        // accessibility accessors without conforming to NSAccessibilityProtocol
        // in Swift; KVC invokes those Objective-C accessors.
        if let children = value(forKey: "accessibilityChildren", on: object) as? [Any],
           !children.isEmpty {
            return children
        }
        if let ordered = value(forKey: "accessibilityChildrenInNavigationOrder", on: object) as? [Any],
           !ordered.isEmpty {
            return ordered
        }
        return []
    }

    private static func shouldInclude(_ snapshot: AccessibleElementSnapshot) -> Bool {
        if let role = snapshot.role, !role.isEmpty { return true }
        if let label = snapshot.label, !label.isEmpty { return true }
        if let title = snapshot.title, !title.isEmpty { return true }
        if let identifier = snapshot.identifier, !identifier.isEmpty { return true }
        return false
    }

    private static func snapshot(of object: NSObject) -> AccessibleElementSnapshot? {
        let role = roleString(from: value(forKey: "accessibilityRole", on: object))
        let subrole = subroleString(from: value(forKey: "accessibilitySubrole", on: object))
        let label = string(from: value(forKey: "accessibilityLabel", on: object))
        let title = string(from: value(forKey: "accessibilityTitle", on: object))
        let identifier = string(from: value(forKey: "accessibilityIdentifier", on: object))
        let elementValue = string(from: value(forKey: "accessibilityValue", on: object))
            ?? string(from: value(forKey: "accessibilityValueDescription", on: object))
        let isEnabled = bool(from: value(forKey: "accessibilityEnabled", on: object)) ?? true
        let frame = rect(from: value(forKey: "accessibilityFrame", on: object))

        guard role != nil
            || label != nil
            || title != nil
            || identifier != nil
            || elementValue != nil
        else {
            return nil
        }

        return AccessibleElementSnapshot(
            role: role,
            subrole: subrole,
            label: label,
            title: title,
            value: elementValue,
            identifier: identifier,
            isEnabled: isEnabled,
            frame: frame
        )
    }

    // MARK: - Dynamic accessibility value extraction

    private static func value(forKey key: String, on object: NSObject) -> Any? {
        let capitalized = key.prefix(1).uppercased() + key.dropFirst()
        let selectors = [
            key,
            "is" + capitalized,
            "get" + capitalized,
        ]
        guard selectors.contains(where: { object.responds(to: NSSelectorFromString($0)) }) else {
            return nil
        }
        return object.value(forKey: key)
    }

    private static func roleString(from raw: Any?) -> String? {
        guard let raw else { return nil }
        if let role = raw as? NSAccessibility.Role {
            return role.rawValue
        }
        if let string = raw as? String, !string.isEmpty {
            return string
        }
        return nil
    }

    private static func subroleString(from raw: Any?) -> String? {
        guard let raw else { return nil }
        if let subrole = raw as? NSAccessibility.Subrole {
            return subrole.rawValue
        }
        if let string = raw as? String, !string.isEmpty {
            return string
        }
        return nil
    }

    private static func string(from raw: Any?) -> String? {
        guard let raw else { return nil }
        if let string = raw as? String {
            return string.isEmpty ? nil : string
        }
        if let attributed = raw as? NSAttributedString {
            return attributed.string.isEmpty ? nil : attributed.string
        }
        if let number = raw as? NSNumber {
            return number.stringValue
        }
        return String(describing: raw)
    }

    private static func bool(from raw: Any?) -> Bool? {
        guard let raw else { return nil }
        if let number = raw as? NSNumber {
            return number.boolValue
        }
        if let boolean = raw as? Bool {
            return boolean
        }
        return nil
    }

    private static func rect(from raw: Any?) -> CGRect {
        guard let raw else { return .zero }
        if let value = raw as? NSValue {
            return value.rectValue
        }
        if let rect = raw as? CGRect {
            return rect
        }
        return .zero
    }
}
