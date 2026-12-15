import AppKit
import CoreGraphics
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
        if let window = nsView.window {
            context.coordinator.sync(
                window: window,
                shellState: shellState,
                title: title,
                surface: surface,
                desiredSize: desiredWindowSize
            )
        }
    }

    @MainActor
    public final class Coordinator {
        private weak var configuredWindow: NSWindow?
        private var keyObserver: WindowKeyObserver?
        private var lastSurface: DesktopSurface?
        private var lastSize: CGSize?

        public init() {}

        func sync(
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
            lastSize = nil

            shellState.attachWindow(window)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true

            let observer = WindowKeyObserver()
            observer.shellState = shellState
            keyObserver = observer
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

            guard let screen = window.screen ?? NSScreen.main else { return }
            let visibleFrame = screen.visibleFrame
            let size = CGSize(
                width: min(desiredSize.width, visibleFrame.width),
                height: min(desiredSize.height, visibleFrame.height)
            )
            guard size.width > 0, size.height > 0 else { return }

            let targetFrame = Self.centeredFrame(size: size, in: visibleFrame)
            let surfaceChanged = lastSurface != nil && lastSurface != surface
            let needsFrameUpdate = lastSurface != surface
                || lastSize != size
                || window.frame.size != size

            if needsFrameUpdate {
                let shouldAnimate = surfaceChanged
                    && window.isVisible
                    && window.frame.size != size
                window.setFrame(targetFrame, display: true, animate: shouldAnimate)
            }

            lastSurface = surface
            lastSize = size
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

    @objc func windowDidBecomeKey(_ notification: Notification) {
        shellState?.setWindowActive(true)
    }

    @objc func windowDidResignKey(_ notification: Notification) {
        shellState?.setWindowActive(false)
    }
}
