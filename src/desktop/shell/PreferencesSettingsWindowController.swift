import AppKit
import MinkFeatures
import SwiftUI

/// Hosts the native Settings window (`#35`, `#60`) and opens Extensions
/// directly when `Notification.Name("MinkShowExtensions")` is posted.
private final class DebuggerSettingsBridge {
    var resolutionProvider: (() -> DebugAdapterResolution?)?
    var retry: (() async -> Void)?
}

@MainActor
public final class PreferencesSettingsWindowController: NSWindowController {
    public static let showExtensionsNotification = Notification.Name.minkShowExtensions
    public static let showTestingSettingsNotification = Notification.Name.minkShowTestingSettings
    public static let showDotnetSettingsNotification = Notification.Name.minkShowDotnetSettings
    public static let showDebuggerSettingsNotification = Notification.Name.minkShowDebuggerSettings

    private let contentView: PreferencesSettingsView
    public let preferences: DesktopPreferencesStore
    public let plugins: LanguagePluginPreferencesStore
    public let navigation: SettingsNavigationModel
    private let debuggerBridge: DebuggerSettingsBridge
    public var debuggerAdapterResolutionProvider: (() -> DebugAdapterResolution?)? {
        get { debuggerBridge.resolutionProvider }
        set { debuggerBridge.resolutionProvider = newValue }
    }
    public var onRetryDebuggerAdapterCheck: (() async -> Void)? {
        get { debuggerBridge.retry }
        set { debuggerBridge.retry = newValue }
    }

    public init(
        preferences: DesktopPreferencesStore,
        plugins: LanguagePluginPreferencesStore = .shared,
        navigation: SettingsNavigationModel = SettingsNavigationModel(),
        availability: [LanguagePluginID: LanguagePluginAvailability] = [:],
        onRestartServer: (() -> Void)? = nil,
        onOpenSettingsJSON: (() -> Void)? = nil,
        debuggerAdapterResolutionProvider: (() -> DebugAdapterResolution?)? = nil,
        onRetryDebuggerAdapterCheck: (() async -> Void)? = nil
    ) {
        self.preferences = preferences
        self.plugins = plugins
        self.navigation = navigation
        let bridge = DebuggerSettingsBridge()
        bridge.resolutionProvider = debuggerAdapterResolutionProvider
        bridge.retry = onRetryDebuggerAdapterCheck
        self.debuggerBridge = bridge

        contentView = PreferencesSettingsView(
            preferences: preferences,
            plugins: plugins,
            navigation: navigation,
            showsTrafficLights: false,
            availability: availability,
            onRestartServer: onRestartServer,
            onOpenSettingsJSON: onOpenSettingsJSON,
            debuggerAdapterResolutionProvider: {
                bridge.resolutionProvider?()
            },
            onRetryDebuggerAdapterCheck: {
                await bridge.retry?()
            }
        )
        super.init(window: nil)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShowExtensionsNotification(_:)),
            name: Self.showExtensionsNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShowTestingSettingsNotification(_:)),
            name: Self.showTestingSettingsNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShowDotnetSettingsNotification(_:)),
            name: Self.showDotnetSettingsNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleShowDebuggerSettingsNotification(_:)),
            name: Self.showDebuggerSettingsNotification,
            object: nil
        )
    }

    // Creating a hosting window during SwiftUI's initial render re-enters AttributeGraph.
    private func makeWindow() -> NSWindow {
        let hostingController = NSHostingController(rootView: contentView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.backgroundColor = SettingsTheme.windowBackground.dynamicNSColor
        window.setContentSize(SettingsMetrics.windowSize)
        window.minSize = SettingsMetrics.windowSize
        return window
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Selects Extensions and presents the Settings window, whether it was
    /// hidden or already open on another category.
    public func showExtensions() {
        navigation.showExtensions()
        present()
    }

    /// Selects Testing and presents the Settings window (#109).
    public func showTesting() {
        navigation.showTesting()
        present()
    }

    /// Selects C# & .NET and presents the Settings window.
    public func showDotnet() {
        navigation.showCSharpDotNet()
        present()
    }

    /// Selects Debugger and presents the Settings window (#116).
    public func showDebugger() {
        navigation.showDebugger()
        present()
    }

    public func present() {
        if window == nil { window = makeWindow() }
        guard let window else { return }
        if !window.isVisible {
            window.center()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func handleShowExtensionsNotification(_ notification: Notification) {
        showExtensions()
    }

    @objc private func handleShowTestingSettingsNotification(_ notification: Notification) {
        showTesting()
    }

    @objc private func handleShowDotnetSettingsNotification(_ notification: Notification) {
        showDotnet()
    }

    @objc private func handleShowDebuggerSettingsNotification(_ notification: Notification) {
        showDebugger()
    }
}
