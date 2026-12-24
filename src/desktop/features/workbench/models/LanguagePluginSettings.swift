import CoreFoundation
import Foundation
import Observation

/// Built-in language plugins that can be switched on or off app-wide (#60).
///
/// Each plugin is persisted as a `Bool` in `UserDefaults` under
/// `languagePlugin.<id>.enabled`. An absent (or damaged) key resolves to the
/// plugin's documented default: C#, Razor and Markdown are on; TypeScript is
/// off.
public enum LanguagePluginID: String, CaseIterable, Identifiable, Hashable, Sendable {
    case csharp
    case razor
    case markdown
    case typescript

    public static let storageKeyPrefix = "languagePlugin."
    public static let storageKeySuffix = ".enabled"

    public var id: String { rawValue }

    /// `UserDefaults` key holding the app-wide Boolean preference.
    public var storageKey: String {
        "\(Self.storageKeyPrefix)\(rawValue)\(Self.storageKeySuffix)"
    }

    public var displayName: String {
        switch self {
        case .csharp: return "C#"
        case .razor: return "Razor"
        case .markdown: return "Markdown"
        case .typescript: return "TypeScript"
        }
    }

    /// Enabled state used when no valid saved value exists.
    public var defaultEnabled: Bool {
        self != .typescript
    }

    /// Short mark shown in the plugin's colored file tile.
    public var mark: String {
        switch self {
        case .csharp: return "C#"
        case .razor: return "@"
        case .markdown: return "M↓"
        case .typescript: return "TS"
        }
    }

    public var markPointSize: CGFloat {
        switch self {
        case .razor: return 21
        case .csharp, .markdown, .typescript: return 15
        }
    }

    /// Solid tile color from Pencil `M33e1Z`.
    public var tileHex: String {
        switch self {
        case .csharp: return "#6843A5"
        case .razor: return "#914279"
        case .markdown: return "#435D73"
        case .typescript: return "#236BB0"
        }
    }

    public var fileTypesSummary: String {
        switch self {
        case .csharp: return ".cs, .csx"
        case .razor: return ".razor, .cshtml"
        case .markdown: return ".md, .markdown"
        case .typescript: return ".ts, .tsx"
        }
    }

    public var supportedFilesDescription: String {
        switch self {
        case .csharp: return "C# source (.cs) and scripts (.csx)"
        case .razor: return "Razor components (.razor) and pages (.cshtml)"
        case .markdown: return "Markdown documents (.md, .markdown)"
        case .typescript: return "TypeScript source (.ts) and TSX (.tsx)"
        }
    }

    public var featuresDescription: String {
        switch self {
        case .csharp, .typescript:
            return "Code completion, diagnostics, navigation and refactoring"
        case .razor, .markdown:
            return "Local syntax highlighting"
        }
    }

    public var serverDescription: String {
        switch self {
        case .csharp: return "Roslyn (bundled)"
        case .typescript: return "tsgo (bundled)"
        case .razor, .markdown: return "Built-in"
        }
    }

    /// Maps a language identifier (`DocumentLanguage.lspLanguageIdentifier`
    /// or a common alias) onto the plugin that owns it.
    public static func plugin(forLanguageIdentifier identifier: String) -> LanguagePluginID? {
        switch identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "csharp", "c#", "cs":
            return .csharp
        case "razor", "cshtml":
            return .razor
        case "markdown", "md":
            return .markdown
        case "typescript", "ts", "tsx":
            return .typescript
        default:
            return nil
        }
    }

    /// Maps a resolved document language onto the plugin that owns its local
    /// feature contributions.
    public static func plugin(for language: DocumentLanguage) -> LanguagePluginID? {
        switch language {
        case .csharp: return .csharp
        case .razor: return .razor
        case .markdown: return .markdown
        case .typescript, .tsx: return .typescript
        default: return nil
        }
    }

    /// False for C#, whose local syntax highlighting and outline remain as a
    /// fallback when its Roslyn-backed plugin is switched off. Razor, Markdown
    /// and TypeScript contribute only local features, so disabling them
    /// removes those contributions.
    public var ownsLocalSyntaxFeatures: Bool {
        self != .csharp
    }
}

public extension DocumentLanguage {
    /// The built-in plugin that owns this language's local feature
    /// contributions, or `nil` for languages with no plugin.
    var languagePlugin: LanguagePluginID? {
        LanguagePluginID.plugin(for: self)
    }
}

/// Immutable snapshot of the four language plugin switches, safe to read from
/// background loaders or pure helpers.
public struct LanguagePluginState: Sendable, Equatable {
    public var enabled: Set<LanguagePluginID>

    public init(enabled: Set<LanguagePluginID>) {
        self.enabled = enabled
    }

    public init(defaults: UserDefaults = .standard) {
        self.enabled = Set(LanguagePluginID.allCases.filter {
            LanguagePluginDefaults.bool(for: $0, defaults: defaults)
        })
    }

    public static var current: LanguagePluginState {
        LanguagePluginState(defaults: .standard)
    }

    public func isEnabled(_ plugin: LanguagePluginID) -> Bool {
        enabled.contains(plugin)
    }

    /// The language whose local features should run for a document owned by
    /// `language`. C# keeps its local fallback; disabled plugin-only languages
    /// fall back to plain text.
    public func effectiveLanguage(for language: DocumentLanguage) -> DocumentLanguage {
        guard let plugin = language.languagePlugin,
              plugin.ownsLocalSyntaxFeatures,
              !isEnabled(plugin) else {
            return language
        }
        return .plainText
    }
}

nonisolated enum LanguagePluginDefaults {
    static func bool(for plugin: LanguagePluginID, defaults: UserDefaults) -> Bool {
        guard let raw = defaults.object(forKey: plugin.storageKey) else {
            return plugin.defaultEnabled
        }
        // Accept only real stored booleans; damaged values fall back to the
        // documented default instead of being interpreted loosely.
        if let number = raw as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        return plugin.defaultEnabled
    }
}

/// Availability of a plugin's tools, independent of its saved preference.
public enum LanguagePluginAvailability: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// Persists the app-wide language plugin switches (#60), refreshes when
/// `UserDefaults` changes from elsewhere, and publishes effective changes.
@MainActor
@Observable
public final class LanguagePluginPreferencesStore {
    /// Settings observer posted whenever an effective plugin preference
    /// changes, including external defaults writes observed through
    /// `UserDefaults.didChangeNotification`.
    public nonisolated static let didChangeNotification = Notification.Name(
        "MinkLanguagePluginPreferencesDidChange"
    )
    public nonisolated static let pluginUserInfoKey = "plugin"
    public nonisolated static let enabledUserInfoKey = "enabled"

    public static let shared = LanguagePluginPreferencesStore()

    /// Called on the main actor after an effective plugin value changes.
    @ObservationIgnored public var onChange: ((LanguagePluginID) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: NSObjectProtocol?

    private var enabledValues: [LanguagePluginID: Bool]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.enabledValues = Self.loadEnabled(defaults: defaults)
        self.defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Self.handleDefaultsChanged(observer: self)
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    // MARK: - Reads

    public func isEnabled(_ plugin: LanguagePluginID) -> Bool {
        enabledValues[plugin] ?? plugin.defaultEnabled
    }

    public var enabledPlugins: Set<LanguagePluginID> {
        Set(LanguagePluginID.allCases.filter { isEnabled($0) })
    }

    public var state: LanguagePluginState {
        LanguagePluginState(enabled: enabledPlugins)
    }

    /// Effective language for local features in open documents. Reads the
    /// observable cache so SwiftUI views update when a plugin changes.
    public func effectiveLanguage(for language: DocumentLanguage) -> DocumentLanguage {
        guard let plugin = language.languagePlugin,
              plugin.ownsLocalSyntaxFeatures,
              !isEnabled(plugin) else {
            return language
        }
        return .plainText
    }

    /// True when a user-facing toggle is currently different from the
    /// plugin's documented default (an explicit key is present).
    public func hasExplicitValue(_ plugin: LanguagePluginID) -> Bool {
        defaults.object(forKey: plugin.storageKey) != nil
    }

    // MARK: - Writes

    /// Stores an explicit Boolean for one plugin. Only that plugin's key is
    /// touched; the other plugin preferences remain unchanged.
    public func setEnabled(_ enabled: Bool, for plugin: LanguagePluginID) {
        let changed = updateCached(plugin, to: enabled)
        defaults.set(enabled, forKey: plugin.storageKey)
        if changed {
            publishChange(for: plugin)
        }
    }

    /// Removes one saved key so the documented default applies again.
    public func resetToDefault(_ plugin: LanguagePluginID) {
        let changed = updateCached(plugin, to: plugin.defaultEnabled)
        defaults.removeObject(forKey: plugin.storageKey)
        if changed {
            publishChange(for: plugin)
        }
    }

    /// Removes every language plugin key so all four return to their
    /// documented defaults. Unrelated defaults are left untouched.
    public func resetToDefaults() {
        for plugin in LanguagePluginID.allCases {
            let changed = updateCached(plugin, to: plugin.defaultEnabled)
            defaults.removeObject(forKey: plugin.storageKey)
            if changed {
                publishChange(for: plugin)
            }
        }
    }

    // MARK: - Refresh

    /// Re-reads the four keys immediately. Normally called automatically from
    /// `UserDefaults.didChangeNotification`.
    public func refreshFromDefaults() {
        let loaded = Self.loadEnabled(defaults: defaults)
        guard loaded != enabledValues else { return }
        let changed = LanguagePluginID.allCases.filter {
            loaded[$0] != enabledValues[$0]
        }
        enabledValues = loaded
        for plugin in changed {
            publishChange(for: plugin)
        }
    }

    // MARK: - Private

    private func updateCached(_ plugin: LanguagePluginID, to value: Bool) -> Bool {
        let previous = enabledValues[plugin] ?? plugin.defaultEnabled
        guard previous != value else { return false }
        enabledValues[plugin] = value
        return true
    }

    private func publishChange(for plugin: LanguagePluginID) {
        onChange?(plugin)
        NotificationCenter.default.post(
            name: Self.didChangeNotification,
            object: self,
            userInfo: [
                Self.pluginUserInfoKey: plugin.rawValue,
                Self.enabledUserInfoKey: isEnabled(plugin),
            ]
        )
    }

    private nonisolated static func handleDefaultsChanged(
        observer: LanguagePluginPreferencesStore?
    ) {
        guard let observer else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                observer.refreshFromDefaults()
            }
        } else {
            Task { @MainActor [weak observer] in
                observer?.refreshFromDefaults()
            }
        }
    }

    private static func loadEnabled(
        defaults: UserDefaults
    ) -> [LanguagePluginID: Bool] {
        var loaded: [LanguagePluginID: Bool] = [:]
        for plugin in LanguagePluginID.allCases {
            loaded[plugin] = LanguagePluginDefaults.bool(for: plugin, defaults: defaults)
        }
        return loaded
    }
}
