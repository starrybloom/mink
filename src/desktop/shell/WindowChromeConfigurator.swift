import AppKit
import CoreGraphics
import MinkDesignSystem
import SwiftUI

/// Configures the hosting `NSWindow` for Mink's hidden-titlebar chrome, tracks
/// key-window activation, and smoothly resizes the window within the visible
/// screen frame when the shell surface changes.
@MainActor
public struct WindowChromeConfigurator: NSViewRepresentable {
    private let shellState: DesktopShellState
    private let title: String
    private let surface: DesktopSurface
    private let desiredWindowSize: CGSize

    public static let homeMinimumWindowSize = CGSize(width: 620, height: 480)
    public static let workbenchMinimumWindowSize = CGSize(width: 720, height: 480)

    private static let homeBackgroundColor = MinkPalette.homeWindowBackground.dynamicNSColor
    private static let workbenchBackgroundColor = MinkPalette.canvas.dynamicNSColor

    public static func minimumWindowSize(for surface: DesktopSurface) -> CGSize {
        switch surface {
        case .home:
            return homeMinimumWindowSize
        case .workbench:
            return workbenchMinimumWindowSize
        }
    }

    public static func backgroundColor(for surface: DesktopSurface) -> NSColor {
        switch surface {
        case .home:
            return homeBackgroundColor
        case .workbench:
            return workbenchBackgroundColor
        }
    }

    public init(shellState: DesktopShellState) {
        self.shellState = shellState
        self.title = shellState.activeWindowTitle
        self.surface = shellState.surface
        self.desiredWindowSize = shellState.desiredWindowSize
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> NSView {
        let view = WindowTrackerView()
        let state = shellState
        let coordinator = context.coordinator
        view.onMoveToWindow = { [weak coordinator, weak state] window in
            guard let coordinator, let state else { return }
            coordinator.sync(
                window: window,
                shellState: state,
                title: state.activeWindowTitle,
                surface: state.surface,
                desiredSize: state.desiredWindowSize
            )
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let nsView = nsView as? WindowTrackerView else { return }
        guard let window = nsView.window else { return }
        let coordinator = context.coordinator
        // AppKit frame changes can synchronously re-enter SwiftUI during a surface switch.
        if coordinator.lastSurface != surface {
            Task { @MainActor [weak window, weak coordinator] in
                guard let window, nsView.window === window, shellState.surface == surface else { return }
                coordinator?.sync(window: window, shellState: shellState, title: shellState.activeWindowTitle,
                                  surface: surface, desiredSize: shellState.desiredWindowSize)
            }
        } else {
            coordinator.sync(window: window, shellState: shellState, title: title,
                             surface: surface, desiredSize: desiredWindowSize)
        }
    }

    @MainActor
    public final class Coordinator {
        private weak var configuredWindow: NSWindow?
        private var keyObserver: WindowKeyObserver?
        fileprivate var lastSurface: DesktopSurface?

        public init() {}

        public func sync(
            window: NSWindow?,
            shellState: DesktopShellState,
            title: String,
            surface: DesktopSurface,
            desiredSize: CGSize
        ) {
            guard let window else { return }
            configureIfNeeded(window: window, shellState: shellState)
            guard configuredWindow === window else { return }
            apply(
                surface: surface,
                title: title,
                desiredSize: desiredSize,
                to: window
            )
        }

        private func configureIfNeeded(window: NSWindow, shellState: DesktopShellState) {
            guard window.styleMask.contains(.titled) else { return }
            guard configuredWindow !== window else { return }

            if let keyObserver {
                NotificationCenter.default.removeObserver(keyObserver)
            }

            configuredWindow = window
            lastSurface = nil

            shellState.attachWindow(window)
            window.styleMask.insert(.fullSizeContentView)
            if window.toolbar == nil {
                let toolbar = NSToolbar(identifier: "MinkUnifiedToolbar")
                window.toolbar = toolbar
            }
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isOpaque = true

            let observer = WindowKeyObserver()
            observer.shellState = shellState
            keyObserver = observer
            // Keep SwiftUI's window delegate while routing the traffic light through dirty review.
            if let close = window.standardWindowButton(.closeButton) {
                close.target = observer
                close.action = #selector(WindowKeyObserver.requestClose(_:))
            }
            shellState.setFullScreen(window.styleMask.contains(.fullScreen))
            if shellState.isFullScreen { window.toolbar?.isVisible = false }
            NotificationCenter.default.addObserver(
                observer,
                selector: #selector(WindowKeyObserver.windowDidBecomeKey(_:)),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
            NotificationCenter.default.addObserver(
                observer,
                selector: #selector(WindowKeyObserver.windowDidResignKey(_:)),
                name: NSWindow.didResignKeyNotification,
                object: window
            )
            NotificationCenter.default.addObserver(
                observer,
                selector: #selector(WindowKeyObserver.windowDidEnterFullScreen(_:)),
                name: NSWindow.didEnterFullScreenNotification,
                object: window
            )
            NotificationCenter.default.addObserver(
                observer,
                selector: #selector(WindowKeyObserver.windowDidExitFullScreen(_:)),
                name: NSWindow.didExitFullScreenNotification,
                object: window
            )
        }

        private func apply(
            surface: DesktopSurface,
            title: String,
            desiredSize: CGSize,
            to window: NSWindow
        ) {
            if window.title != title {
                window.title = title
            }

            if !window.isOpaque {
                window.isOpaque = true
            }

            let targetBackgroundColor = WindowChromeConfigurator.backgroundColor(for: surface)
            if window.backgroundColor !== targetBackgroundColor {
                window.backgroundColor = targetBackgroundColor
            }

            // Update minSize before resizing so shrinking back to Home is never
            // blocked by Workbench's larger minimum window size. AppKit adds
            // the unified toolbar height delta to `minSize.height`, so
            // compensate when needed to keep the effective frame minimum exact.
            let targetMinSize = WindowChromeConfigurator.minimumWindowSize(for: surface)
            if window.minSize != targetMinSize {
                window.minSize = targetMinSize
                let toolbarDelta = window.minSize.height - targetMinSize.height
                if toolbarDelta > 0 {
                    window.minSize = CGSize(
                        width: targetMinSize.width,
                        height: max(0, targetMinSize.height - toolbarDelta)
                    )
                }
            }

            let isInitialAttachment = lastSurface == nil
            let surfaceChanged = lastSurface != nil && lastSurface != surface
            let needsFrameUpdate = isInitialAttachment || surfaceChanged

            guard needsFrameUpdate else { return }
            // Background dragging lets AppKit take over panel divider drags.
            window.isMovableByWindowBackground = surface == .home

            // AppKit owns the frame in a full-screen Space and while zoomed.
            if window.styleMask.contains(.fullScreen) || (surfaceChanged && window.isZoomed) {
                lastSurface = surface
                return
            }

            guard let screen = window.screen ?? NSScreen.main else { return }
            let visibleFrame = screen.visibleFrame
            let size = CGSize(
                width: min(desiredSize.width, visibleFrame.width),
                height: min(desiredSize.height, visibleFrame.height)
            )
            guard size.width > 0, size.height > 0 else { return }

            let targetFrame = Self.centeredFrame(size: size, in: visibleFrame)
            let shouldAnimate = surfaceChanged
                && window.isVisible
                && window.frame.size != size
            lastSurface = surface
            window.setFrame(targetFrame, display: true, animate: shouldAnimate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }

        private static func centeredFrame(size: CGSize, in visibleFrame: NSRect) -> NSRect {
            var origin = NSPoint(
                x: visibleFrame.midX - size.width / 2,
                y: visibleFrame.midY - size.height / 2
            )
            let maximumX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
            let maximumY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
            origin.x = min(max(visibleFrame.minX, origin.x), maximumX)
            origin.y = min(max(visibleFrame.minY, origin.y), maximumY)
            return NSRect(origin: origin, size: size)
        }
    }
}

/// Transparent view used only to observe window attachment and to report key
/// window transitions.
@MainActor
final class WindowTrackerView: NSView {
    var onMoveToWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?(window)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

@MainActor
private final class WindowKeyObserver: NSObject {
    weak var shellState: DesktopShellState?

    @objc func requestClose(_ sender: NSButton) {
        shellState?.requestCloseWindow()
    }

    @objc func windowDidBecomeKey(_ notification: Notification) {
        shellState?.setWindowActive(true)
    }

    @objc func windowDidResignKey(_ notification: Notification) {
        shellState?.setWindowActive(false)
    }

    @objc func windowDidEnterFullScreen(_ notification: Notification) {
        // The empty AppKit toolbar otherwise masks the custom full-screen controls.
        (notification.object as? NSWindow)?.toolbar?.isVisible = false
        shellState?.setFullScreen(true)
    }

    @objc func windowDidExitFullScreen(_ notification: Notification) {
        (notification.object as? NSWindow)?.toolbar?.isVisible = true
        shellState?.setFullScreen(false)
    }
}
