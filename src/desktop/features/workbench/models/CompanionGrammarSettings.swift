import CoreFoundation
import Foundation
import Observation

/// Built-in companion grammar switches (milestone 15, #84–#89).
///
/// The eight groups mirror the Pencil companion grammar tiles (`MZqA3` /
/// `Halbt`). Each group is persisted independently in `UserDefaults` under
/// `companionGrammar.<id>.enabled` and defaults to enabled. These local
/// grammars are intentionally separate from C#/Roslyn `LanguagePluginID`.
public enum CompanionGrammarGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case xmlRazor
    case html
    case css
    case javascript
    case typescript
    case configData
    case dataQueries
    case shellContainerPatch

    public static let storageKeyPrefix = "companionGrammar."
    public static let storageKeySuffix = ".enabled"

    public var id: String { rawValue }

    /// `UserDefaults` key holding the group's Boolean preference.
    public var storageKey: String {
        "\(Self.storageKeyPrefix)\(rawValue)\(Self.storageKeySuffix)"
    }

    public var displayName: String {
        switch self {
        case .xmlRazor: return "XML & Razor"
        case .html: return "HTML"
        case .css: return "CSS"
        case .javascript: return "JavaScript"
        case .typescript: return "TypeScript"
        case .configData: return "JSON, JSONC, YAML & TOML"
        case .dataQueries: return "Data and queries"
        case .shellContainerPatch: return "Shell, Dockerfile & Patch"
        }
    }

    public var fileTypesSummary: String {
        switch self {
        case .xmlRazor: return ".xml, .xaml, .razor, .cshtml"
        case .html: return ".html, .htm"
        case .css: return ".css, .scss, .less"
        case .javascript: return ".js, .mjs, .jsx"
        case .typescript: return ".ts, .tsx"
        case .configData: return ".json, .jsonc, .yaml, .yml, .toml"
        case .dataQueries: return ".sql, .graphql, .gql, .proto"
        case .shellContainerPatch: return ".sh, .bash, Dockerfile, .patch, .diff"
        }
    }

    /// Solid tile color from the Pencil companion grammar groups.
    public var tileHex: String {
        switch self {
        case .xmlRazor: return "#914279"
        case .html: return "#C2672A"
        case .css: return "#2A7F9E"
        case .javascript: return "#A88200"
        case .typescript: return "#3178C6"
        case .configData: return "#435D73"
        case .dataQueries: return "#6843A5"
        case .shellContainerPatch: return "#5B6B3C"
        }
    }

    /// Symbol hint used by the extensions settings tile.
    public var iconName: String {
        switch self {
        case .xmlRazor: return "chevron.left.forwardslash.chevron.right"
        case .html: return "globe"
        case .css: return "paintbrush"
        case .javascript: return "curlybraces"
        case .typescript: return "curlybraces.square"
        case .configData: return "doc.text"
        case .dataQueries: return "cylinder.split.1x2"
        case .shellContainerPatch: return "terminal"
        }
    }

    /// Enabled state used when no valid saved value exists.
    public var defaultEnabled: Bool { true }
}

/// Immutable snapshot of the eight companion grammar switches, safe to read
/// from background loaders or pure helpers.
public struct CompanionGrammarState: Sendable, Equatable {
    public var enabled: Set<CompanionGrammarGroup>

    public init(enabled: Set<CompanionGrammarGroup>) {
        self.enabled = enabled
    }

    public init(defaults: UserDefaults = .standard) {
        self.enabled = Set(CompanionGrammarGroup.allCases.filter {
            CompanionGrammarDefaults.bool(for: $0, defaults: defaults)
        })
    }

    public static var current: CompanionGrammarState {
        CompanionGrammarState(defaults: .standard)
    }

    public func isEnabled(_ group: CompanionGrammarGroup) -> Bool {
        enabled.contains(group)
    }

    /// Disabled local grammars fall back to plain text without changing the
    /// document's resolved language identity.
    public func effectiveLanguage(for language: DocumentLanguage) -> DocumentLanguage {
        guard let group = language.companionGrammarGroup, !isEnabled(group) else {
            return language
        }
        return .plainText
    }
}

public extension DocumentLanguage {
    /// The companion grammar group that owns this language's local tokens, or
    /// `nil` for languages handled by Roslyn plugins or core grammars.
    var companionGrammarGroup: CompanionGrammarGroup? {
        switch self {
        case .xml, .msbuild, .razor:
            return .xmlRazor
        case .html:
            return .html
        case .css:
            return .css
        case .javascript, .jsx:
            return .javascript
        case .typescript, .tsx:
            return .typescript
        case .json, .jsonc, .yaml, .toml:
            return .configData
        case .sql, .graphql, .protobuf:
            return .dataQueries
        case .shell, .dockerfile, .patch:
            return .shellContainerPatch
        default:
            return nil
        }
    }
}

nonisolated enum CompanionGrammarDefaults {
    static func bool(for group: CompanionGrammarGroup, defaults: UserDefaults) -> Bool {
        guard let raw = defaults.object(forKey: group.storageKey) else {
            return group.defaultEnabled
        }
        // Accept only real stored booleans; damaged values fall back to the
        // documented default instead of being interpreted loosely.
        if let number = raw as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        return group.defaultEnabled
    }
}

/// Persists the eight companion grammar switches, refreshes when
/// `UserDefaults` changes from elsewhere, and publishes effective changes.
@MainActor
@Observable
public final class CompanionGrammarPreferencesStore {
    public nonisolated static let didChangeNotification = Notification.Name(
        "MinkCompanionGrammarPreferencesDidChange"
    )
    public nonisolated static let groupUserInfoKey = "group"
    public nonisolated static let enabledUserInfoKey = "enabled"

    public static let shared = CompanionGrammarPreferencesStore()

    /// Called on the main actor after an effective grammar value changes.
    @ObservationIgnored public var onChange: ((CompanionGrammarGroup) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: NSObjectProtocol?

    private var enabledValues: [CompanionGrammarGroup: Bool]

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

    public func isEnabled(_ group: CompanionGrammarGroup) -> Bool {
        enabledValues[group] ?? group.defaultEnabled
    }

    public var enabledGroups: Set<CompanionGrammarGroup> {
        Set(CompanionGrammarGroup.allCases.filter { isEnabled($0) })
    }

    public var state: CompanionGrammarState {
        CompanionGrammarState(enabled: enabledGroups)
    }

    /// Effective language for local features in open documents. Reads the
    /// observable cache so SwiftUI views update when a grammar changes.
    public func effectiveLanguage(for language: DocumentLanguage) -> DocumentLanguage {
        guard let group = language.companionGrammarGroup, !isEnabled(group) else {
            return language
        }
        return .plainText
    }

    /// True when a user-facing toggle is currently different from the
    /// documented default (an explicit key is present).
    public func hasExplicitValue(_ group: CompanionGrammarGroup) -> Bool {
        defaults.object(forKey: group.storageKey) != nil
    }

    // MARK: - Writes

    /// Stores an explicit Boolean for one grammar. Only that grammar's key is
    /// touched; the other grammar preferences remain unchanged.
    public func setEnabled(_ enabled: Bool, for group: CompanionGrammarGroup) {
        let changed = updateCached(group, to: enabled)
        defaults.set(enabled, forKey: group.storageKey)
        if changed {
            publishChange(for: group)
        }
    }

    /// Removes one saved key so the documented default applies again.
    public func resetToDefault(_ group: CompanionGrammarGroup) {
        let changed = updateCached(group, to: group.defaultEnabled)
        defaults.removeObject(forKey: group.storageKey)
        if changed {
            publishChange(for: group)
        }
    }

    /// Removes every companion grammar key so all eight return to their
    /// documented defaults. Unrelated defaults are left untouched.
    public func resetToDefaults() {
        for group in CompanionGrammarGroup.allCases {
            let changed = updateCached(group, to: group.defaultEnabled)
            defaults.removeObject(forKey: group.storageKey)
            if changed {
                publishChange(for: group)
            }
        }
    }

    // MARK: - Refresh

    /// Re-reads the eight keys immediately. Normally called automatically from
    /// `UserDefaults.didChangeNotification`.
    public func refreshFromDefaults() {
        let loaded = Self.loadEnabled(defaults: defaults)
        guard loaded != enabledValues else { return }
        let changed = CompanionGrammarGroup.allCases.filter {
            loaded[$0] != enabledValues[$0]
        }
        enabledValues = loaded
        for group in changed {
            publishChange(for: group)
        }
    }

    // MARK: - Private

    private func updateCached(_ group: CompanionGrammarGroup, to value: Bool) -> Bool {
        let previous = enabledValues[group] ?? group.defaultEnabled
        guard previous != value else { return false }
        enabledValues[group] = value
        return true
    }

    private func publishChange(for group: CompanionGrammarGroup) {
        onChange?(group)
        NotificationCenter.default.post(
            name: Self.didChangeNotification,
            object: self,
            userInfo: [
                Self.groupUserInfoKey: group.rawValue,
                Self.enabledUserInfoKey: isEnabled(group),
            ]
        )
    }

    private nonisolated static func handleDefaultsChanged(
        observer: CompanionGrammarPreferencesStore?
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
    ) -> [CompanionGrammarGroup: Bool] {
        var loaded: [CompanionGrammarGroup: Bool] = [:]
        for group in CompanionGrammarGroup.allCases {
            loaded[group] = CompanionGrammarDefaults.bool(for: group, defaults: defaults)
        }
        return loaded
    }
}
