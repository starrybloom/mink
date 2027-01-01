import CoreFoundation
import Foundation
import MinkDesignSystem
import MinkFeatures
import Observation

/// Documented defaults and bounds for personal desktop preferences (#35).
///
/// Bounds mirror the live Workbench model (`WorkbenchViewModel` zoom and
/// sidebar limits); `DesktopPreferencesTests` keeps the two in lockstep.
public enum DesktopPreferenceDefaults {
    public static let zoomRange: ClosedRange<Int> = 50...200
    public static let defaultZoomPercent: Int = 100
    public static let sidebarWidthRange: ClosedRange<Double> = 200...420
    public static let defaultSidebarWidth: Double = Double(MinkMetrics.navigatorWidth)
    // #53: Display-only editor options default to the prior behavior.
    public static let defaultEditorSoftWrap: Bool = false
    public static let defaultEditorShowWhitespace: Bool = false
    // #91: Offline spelling diagnostics are opt-in.
    public static let defaultEditorSpellingEnabled: Bool = false
    public static let defaultEditorSpellingCustomWords: [String] = []
    // #109: Automatic test discovery is opt-in for each trusted solution.
    public static let defaultTestingAutoDiscoveryEnabled: Bool = false
    public static let defaultTestingRunTestsAfterBuild: Bool = false
    // Milestone 19: debugger preferences (#116, #250, #259, #490).
    public static let defaultDebuggerJustMyCode: Bool = true
    public static let defaultDebuggerStepOverPropertiesAndOperators: Bool = true
    public static let defaultDebuggerHotReloadOnFileSave: Bool = false
    public static let defaultDebuggerDiagnosticToolsEnabled: Bool = true
    public static let defaultDebuggerAutoEvaluatePinnedValues: Bool = true
    public static let defaultDebuggerHistoricalSnapshotLimit: Int = 64
    public static let debuggerHistoricalSnapshotLimitRange: ClosedRange<Int> = 8...256
}

/// Stable identifiers for preferences stored in the user's defaults domain.
///
/// Each preference has its own key so one damaged entry never invalidates
/// unrelated personal choices.
public enum DesktopPreferenceID: String, CaseIterable, Hashable, Sendable {
    case appZoomPercent
    case editorZoomPercent
    case sidebarWidth
    // #53: visual-only editor display toggles.
    case editorSoftWrap
    case editorShowWhitespace
    // #91: offline spelling diagnostics and custom dictionary.
    case editorSpellingEnabled
    case editorSpellingCustomWords
    // #109: opt-in automatic test discovery.
    case testingAutoDiscoveryEnabled
    case testingRunTestsAfterBuild
    // Milestone 19: debugger preferences (#116, #250, #259, #490).
    case debuggerJustMyCode
    case debuggerStepOverPropertiesAndOperators
    case debuggerHotReloadOnFileSave
    case debuggerDiagnosticToolsEnabled
    case debuggerAutoEvaluatePinnedValues
    case debuggerHistoricalSnapshotLimit

    public static let storageKeyPrefix = "mink.preferences."

    public var storageKey: String {
        Self.storageKeyPrefix + rawValue
    }

    public var displayName: String {
        switch self {
        case .appZoomPercent:
            return "App zoom"
        case .editorZoomPercent:
            return "Editor zoom"
        case .sidebarWidth:
            return "Sidebar width"
        case .editorSoftWrap:
            return "Soft wrap"
        case .editorShowWhitespace:
            return "Show whitespace"
        case .editorSpellingEnabled:
            return "Spelling"
        case .editorSpellingCustomWords:
            return "Custom spelling words"
        case .testingAutoDiscoveryEnabled:
            return "Discover tests automatically"
        case .testingRunTestsAfterBuild:
            return "Run tests after build"
        case .debuggerJustMyCode:
            return "Just My Code"
        case .debuggerStepOverPropertiesAndOperators:
            return "Step over properties and operators"
        case .debuggerHotReloadOnFileSave:
            return "Hot Reload on file save"
        case .debuggerDiagnosticToolsEnabled:
            return "Diagnostic Tools"
        case .debuggerAutoEvaluatePinnedValues:
            return "Auto-evaluate pinned values"
        case .debuggerHistoricalSnapshotLimit:
            return "Historical snapshot limit"
        }
    }

    public var defaultDescription: String {
        switch self {
        case .appZoomPercent, .editorZoomPercent:
            return "\(DesktopPreferenceDefaults.defaultZoomPercent)%"
        case .sidebarWidth:
            return "\(Int(DesktopPreferenceDefaults.defaultSidebarWidth)) pt"
        case .editorSoftWrap:
            return DesktopPreferenceDefaults.defaultEditorSoftWrap ? "On" : "Off"
        case .editorShowWhitespace:
            return DesktopPreferenceDefaults.defaultEditorShowWhitespace ? "On" : "Off"
        case .editorSpellingEnabled:
            return DesktopPreferenceDefaults.defaultEditorSpellingEnabled ? "On" : "Off"
        case .editorSpellingCustomWords:
            return DesktopPreferenceDefaults.defaultEditorSpellingCustomWords.isEmpty ? "None" : "Words"
        case .testingAutoDiscoveryEnabled:
            return DesktopPreferenceDefaults.defaultTestingAutoDiscoveryEnabled ? "On" : "Off"
        case .testingRunTestsAfterBuild:
            return DesktopPreferenceDefaults.defaultTestingRunTestsAfterBuild ? "On" : "Off"
        case .debuggerJustMyCode:
            return DesktopPreferenceDefaults.defaultDebuggerJustMyCode ? "On" : "Off"
        case .debuggerStepOverPropertiesAndOperators:
            return DesktopPreferenceDefaults.defaultDebuggerStepOverPropertiesAndOperators ? "On" : "Off"
        case .debuggerHotReloadOnFileSave:
            return DesktopPreferenceDefaults.defaultDebuggerHotReloadOnFileSave ? "On" : "Off"
        case .debuggerDiagnosticToolsEnabled:
            return DesktopPreferenceDefaults.defaultDebuggerDiagnosticToolsEnabled ? "On" : "Off"
        case .debuggerAutoEvaluatePinnedValues:
            return DesktopPreferenceDefaults.defaultDebuggerAutoEvaluatePinnedValues ? "On" : "Off"
        case .debuggerHistoricalSnapshotLimit:
            return "\(DesktopPreferenceDefaults.defaultDebuggerHistoricalSnapshotLimit)"
        }
    }

    public var validRangeDescription: String {
        switch self {
        case .appZoomPercent, .editorZoomPercent:
            let range = DesktopPreferenceDefaults.zoomRange
            return "\(range.lowerBound)–\(range.upperBound)%"
        case .sidebarWidth:
            let range = DesktopPreferenceDefaults.sidebarWidthRange
            return "\(Int(range.lowerBound))–\(Int(range.upperBound)) pt"
        case .editorSoftWrap, .editorShowWhitespace, .editorSpellingEnabled, .testingAutoDiscoveryEnabled, .testingRunTestsAfterBuild, .debuggerJustMyCode, .debuggerStepOverPropertiesAndOperators, .debuggerHotReloadOnFileSave, .debuggerDiagnosticToolsEnabled, .debuggerAutoEvaluatePinnedValues:
            return "On or Off"
        case .editorSpellingCustomWords:
            return "A list of words"
        case .debuggerHistoricalSnapshotLimit:
            let range = DesktopPreferenceDefaults.debuggerHistoricalSnapshotLimitRange
            return "\(range.lowerBound)–\(range.upperBound)"
        }
    }
}

/// Whether a resolved preference came from an absent key, a valid saved key,
/// or an invalid saved key that fell back to its documented default.
public enum DesktopPreferenceSource: String, Equatable, Sendable {
    /// No value is stored; the documented default is in effect.
    case absent
    /// A valid value is stored, even when it equals the documented default.
    case explicit
    /// A saved value failed validation; the default is in effect with a warning.
    case invalidFallback

    public var displayName: String {
        switch self {
        case .absent:
            return "Default"
        case .explicit:
            return "Saved"
        case .invalidFallback:
            return "Default (saved value invalid)"
        }
    }
}

/// The effective value plus its provenance so the settings UI and shell can
/// distinguish an absent preference from an explicitly chosen value.
public struct DesktopPreferenceResolution<Value: Equatable & Sendable>: Equatable, Sendable {
    public let value: Value
    public let source: DesktopPreferenceSource

    public init(value: Value, source: DesktopPreferenceSource) {
        self.value = value
        self.source = source
    }
}

public enum DesktopPreferenceIssueReason: String, Equatable, Sendable {
    case notANumber
    case notAWholeNumber
    case outOfRange
    case notFinite
    case notABoolean
    case notAStringList
}

/// A readable warning for one damaged saved preference.
public struct DesktopPreferenceIssue: Identifiable, Equatable, Sendable {
    public let preference: DesktopPreferenceID
    public let reason: DesktopPreferenceIssueReason
    public let storedValueSummary: String
    public let fallbackDescription: String

    public var id: DesktopPreferenceID { preference }
    public var storageKey: String { preference.storageKey }

    public init(
        preference: DesktopPreferenceID,
        reason: DesktopPreferenceIssueReason,
        storedValueSummary: String,
        fallbackDescription: String
    ) {
        self.preference = preference
        self.reason = reason
        self.storedValueSummary = storedValueSummary
        self.fallbackDescription = fallbackDescription
    }

    public var message: String {
        let name = preference.displayName.lowercased()
        switch reason {
        case .notANumber:
            return "The saved \(name) \(storedValueSummary) isn’t a number. Using the default of \(fallbackDescription)."
        case .notAWholeNumber:
            return "The saved \(name) \(storedValueSummary) isn’t a whole number. Using the default of \(fallbackDescription)."
        case .outOfRange:
            return "The saved \(name) \(storedValueSummary) is outside the valid range of \(preference.validRangeDescription). Using the default of \(fallbackDescription)."
        case .notFinite:
            return "The saved \(name) isn’t a finite number. Using the default of \(fallbackDescription)."
        case .notABoolean:
            return "The saved \(name) \(storedValueSummary) isn’t on or off. Using the default of \(fallbackDescription)."
        case .notAStringList:
            return "The saved \(name) \(storedValueSummary) isn’t a list of words. Using the default of \(fallbackDescription)."
        }
    }
}

/// Loads, validates, persists, and repairs personal desktop preferences in
/// `UserDefaults` (#35).
///
/// Every preference is stored under its own key. A missing key resolves to the
/// documented default with `.absent`; an explicit choice is always written
/// even when it equals the default. Damaged entries fall back to the default
/// with a readable warning, and repair only removes the damaged keys.
@MainActor
@Observable
public final class DesktopPreferencesStore {
    @ObservationIgnored private let workbenches = NSHashTable<WorkbenchViewModel>.weakObjects()

    func bind(_ model: WorkbenchViewModel) {
        workbenches.add(model)
        apply(to: model)
    }


    public private(set) var appZoomPercent: Int
    public private(set) var editorZoomPercent: Int
    public private(set) var sidebarWidth: Double
    // #53: Visual-only editor display options.
    public private(set) var editorSoftWrap: Bool
    public private(set) var editorShowWhitespace: Bool
    // #91: Offline spelling diagnostics and custom dictionary.
    public private(set) var editorSpellingEnabled: Bool
    public private(set) var editorSpellingCustomWords: [String]
    // #109: Opt-in automatic test discovery.
    public private(set) var testingAutoDiscoveryEnabled: Bool
    public private(set) var testingRunTestsAfterBuild: Bool
    // Milestone 19: debugger preferences.
    public private(set) var debuggerJustMyCode: Bool
    public private(set) var debuggerStepOverPropertiesAndOperators: Bool
    public private(set) var debuggerHotReloadOnFileSave: Bool
    public private(set) var debuggerDiagnosticToolsEnabled: Bool
    public private(set) var debuggerAutoEvaluatePinnedValues: Bool
    public private(set) var debuggerHistoricalSnapshotLimit: Int
    public private(set) var issues: [DesktopPreferenceIssue]
    public private(set) var sources: [DesktopPreferenceID: DesktopPreferenceSource]

    /// Called on the main actor after a preference changes or is reset so a
    /// live shell can apply the new value immediately.
    @ObservationIgnored public var onChange: ((DesktopPreferenceID) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let appZoom = Self.loadZoom(.appZoomPercent, defaults: defaults)
        let editorZoom = Self.loadZoom(.editorZoomPercent, defaults: defaults)
        let width = Self.loadSidebarWidth(defaults: defaults)
        let softWrap = Self.loadBoolean(
            .editorSoftWrap,
            defaultValue: DesktopPreferenceDefaults.defaultEditorSoftWrap,
            defaults: defaults
        )
        let showWhitespace = Self.loadBoolean(
            .editorShowWhitespace,
            defaultValue: DesktopPreferenceDefaults.defaultEditorShowWhitespace,
            defaults: defaults
        )
        let spellingEnabled = Self.loadBoolean(
            .editorSpellingEnabled,
            defaultValue: DesktopPreferenceDefaults.defaultEditorSpellingEnabled,
            defaults: defaults
        )
        let spellingCustomWords = Self.loadCustomWords(
            .editorSpellingCustomWords,
            defaults: defaults
        )
        let testingAutoDiscovery = Self.loadBoolean(
            .testingAutoDiscoveryEnabled,
            defaultValue: DesktopPreferenceDefaults.defaultTestingAutoDiscoveryEnabled,
            defaults: defaults
        )
        let testingRunTestsAfterBuild = Self.loadBoolean(
            .testingRunTestsAfterBuild,
            defaultValue: DesktopPreferenceDefaults.defaultTestingRunTestsAfterBuild,
            defaults: defaults
        )
        let debuggerJustMyCode = Self.loadBoolean(
            .debuggerJustMyCode,
            defaultValue: DesktopPreferenceDefaults.defaultDebuggerJustMyCode,
            defaults: defaults
        )
        let debuggerStepOverPropertiesAndOperators = Self.loadBoolean(
            .debuggerStepOverPropertiesAndOperators,
            defaultValue: DesktopPreferenceDefaults.defaultDebuggerStepOverPropertiesAndOperators,
            defaults: defaults
        )
        let debuggerHotReloadOnFileSave = Self.loadBoolean(
            .debuggerHotReloadOnFileSave,
            defaultValue: DesktopPreferenceDefaults.defaultDebuggerHotReloadOnFileSave,
            defaults: defaults
        )
        let debuggerDiagnosticToolsEnabled = Self.loadBoolean(
            .debuggerDiagnosticToolsEnabled,
            defaultValue: DesktopPreferenceDefaults.defaultDebuggerDiagnosticToolsEnabled,
            defaults: defaults
        )
        let debuggerAutoEvaluatePinnedValues = Self.loadBoolean(
            .debuggerAutoEvaluatePinnedValues,
            defaultValue: DesktopPreferenceDefaults.defaultDebuggerAutoEvaluatePinnedValues,
            defaults: defaults
        )
        let debuggerHistoricalSnapshotLimit = Self.loadHistoricalSnapshotLimit(defaults: defaults)

        self.appZoomPercent = appZoom.value
        self.editorZoomPercent = editorZoom.value
        self.sidebarWidth = width.value
        self.editorSoftWrap = softWrap.value
        self.editorShowWhitespace = showWhitespace.value
        self.editorSpellingEnabled = spellingEnabled.value
        self.editorSpellingCustomWords = spellingCustomWords.value
        self.testingAutoDiscoveryEnabled = testingAutoDiscovery.value
        self.testingRunTestsAfterBuild = testingRunTestsAfterBuild.value
        self.debuggerJustMyCode = debuggerJustMyCode.value
        self.debuggerStepOverPropertiesAndOperators = debuggerStepOverPropertiesAndOperators.value
        self.debuggerHotReloadOnFileSave = debuggerHotReloadOnFileSave.value
        self.debuggerDiagnosticToolsEnabled = debuggerDiagnosticToolsEnabled.value
        self.debuggerAutoEvaluatePinnedValues = debuggerAutoEvaluatePinnedValues.value
        self.debuggerHistoricalSnapshotLimit = debuggerHistoricalSnapshotLimit.value

        var loadedSources: [DesktopPreferenceID: DesktopPreferenceSource] = [:]
        var loadedIssues: [DesktopPreferenceIssue] = []
        loadedSources[.appZoomPercent] = appZoom.source
        loadedSources[.editorZoomPercent] = editorZoom.source
        loadedSources[.sidebarWidth] = width.source
        loadedSources[.editorSoftWrap] = softWrap.source
        loadedSources[.editorShowWhitespace] = showWhitespace.source
        loadedSources[.editorSpellingEnabled] = spellingEnabled.source
        loadedSources[.editorSpellingCustomWords] = spellingCustomWords.source
        loadedSources[.testingAutoDiscoveryEnabled] = testingAutoDiscovery.source
        loadedSources[.testingRunTestsAfterBuild] = testingRunTestsAfterBuild.source
        loadedSources[.debuggerJustMyCode] = debuggerJustMyCode.source
        loadedSources[.debuggerStepOverPropertiesAndOperators] = debuggerStepOverPropertiesAndOperators.source
        loadedSources[.debuggerHotReloadOnFileSave] = debuggerHotReloadOnFileSave.source
        loadedSources[.debuggerDiagnosticToolsEnabled] = debuggerDiagnosticToolsEnabled.source
        loadedSources[.debuggerAutoEvaluatePinnedValues] = debuggerAutoEvaluatePinnedValues.source
        loadedSources[.debuggerHistoricalSnapshotLimit] = debuggerHistoricalSnapshotLimit.source
        if let issue = appZoom.issue { loadedIssues.append(issue) }
        if let issue = editorZoom.issue { loadedIssues.append(issue) }
        if let issue = width.issue { loadedIssues.append(issue) }
        if let issue = softWrap.issue { loadedIssues.append(issue) }
        if let issue = showWhitespace.issue { loadedIssues.append(issue) }
        if let issue = spellingEnabled.issue { loadedIssues.append(issue) }
        if let issue = spellingCustomWords.issue { loadedIssues.append(issue) }
        if let issue = testingAutoDiscovery.issue { loadedIssues.append(issue) }
        if let issue = testingRunTestsAfterBuild.issue { loadedIssues.append(issue) }
        if let issue = debuggerJustMyCode.issue { loadedIssues.append(issue) }
        if let issue = debuggerStepOverPropertiesAndOperators.issue { loadedIssues.append(issue) }
        if let issue = debuggerHotReloadOnFileSave.issue { loadedIssues.append(issue) }
        if let issue = debuggerDiagnosticToolsEnabled.issue { loadedIssues.append(issue) }
        if let issue = debuggerAutoEvaluatePinnedValues.issue { loadedIssues.append(issue) }
        if let issue = debuggerHistoricalSnapshotLimit.issue { loadedIssues.append(issue) }
        self.sources = loadedSources
        self.issues = loadedIssues
    }

    // MARK: - Resolution

    public func source(for id: DesktopPreferenceID) -> DesktopPreferenceSource {
        sources[id] ?? .absent
    }

    public func issue(for id: DesktopPreferenceID) -> DesktopPreferenceIssue? {
        issues.first { $0.preference == id }
    }

    public var appZoomResolution: DesktopPreferenceResolution<Int> {
        DesktopPreferenceResolution(
            value: appZoomPercent,
            source: source(for: .appZoomPercent)
        )
    }

    public var editorZoomResolution: DesktopPreferenceResolution<Int> {
        DesktopPreferenceResolution(
            value: editorZoomPercent,
            source: source(for: .editorZoomPercent)
        )
    }

    public var sidebarWidthResolution: DesktopPreferenceResolution<Double> {
        DesktopPreferenceResolution(
            value: sidebarWidth,
            source: source(for: .sidebarWidth)
        )
    }

    // #53
    public var editorSoftWrapResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: editorSoftWrap,
            source: source(for: .editorSoftWrap)
        )
    }

    public var editorShowWhitespaceResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: editorShowWhitespace,
            source: source(for: .editorShowWhitespace)
        )
    }

    // #91
    public var editorSpellingEnabledResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: editorSpellingEnabled,
            source: source(for: .editorSpellingEnabled)
        )
    }

    public var editorSpellingCustomWordsResolution: DesktopPreferenceResolution<[String]> {
        DesktopPreferenceResolution(
            value: editorSpellingCustomWords,
            source: source(for: .editorSpellingCustomWords)
        )
    }

    // #109
    public var testingAutoDiscoveryEnabledResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: testingAutoDiscoveryEnabled,
            source: source(for: .testingAutoDiscoveryEnabled)
        )
    }

    public var testingRunTestsAfterBuildResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: testingRunTestsAfterBuild,
            source: source(for: .testingRunTestsAfterBuild)
        )
    }

    // Milestone 19: debugger preference resolutions.
    public var debuggerAutoEvaluatePinnedDataTips: Bool {
        get { debuggerAutoEvaluatePinnedValues }
        set { _ = setDebuggerAutoEvaluatePinnedValues(newValue) }
    }

    @discardableResult
    public func setDebuggerAutoEvaluatePinnedDataTips(_ isOn: Bool) -> Bool {
        setDebuggerAutoEvaluatePinnedValues(isOn)
    }

    public var debuggerJustMyCodeResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(value: debuggerJustMyCode, source: source(for: .debuggerJustMyCode))
    }

    public var debuggerStepOverPropertiesAndOperatorsResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: debuggerStepOverPropertiesAndOperators,
            source: source(for: .debuggerStepOverPropertiesAndOperators)
        )
    }

    public var debuggerHotReloadOnFileSaveResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: debuggerHotReloadOnFileSave,
            source: source(for: .debuggerHotReloadOnFileSave)
        )
    }

    public var debuggerDiagnosticToolsEnabledResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: debuggerDiagnosticToolsEnabled,
            source: source(for: .debuggerDiagnosticToolsEnabled)
        )
    }

    public var debuggerAutoEvaluatePinnedValuesResolution: DesktopPreferenceResolution<Bool> {
        DesktopPreferenceResolution(
            value: debuggerAutoEvaluatePinnedValues,
            source: source(for: .debuggerAutoEvaluatePinnedValues)
        )
    }

    public var debuggerHistoricalSnapshotLimitResolution: DesktopPreferenceResolution<Int> {
        DesktopPreferenceResolution(
            value: debuggerHistoricalSnapshotLimit,
            source: source(for: .debuggerHistoricalSnapshotLimit)
        )
    }

    public var warningTitle: String {
        "Some saved preferences couldn’t be loaded"
    }

    public var warningMessage: String? {
        guard !issues.isEmpty else { return nil }
        return issues.map(\.message).joined(separator: "\n")
    }

    // MARK: - Mutation

    @discardableResult
    public func setAppZoomPercent(_ percent: Int) -> Bool {
        guard DesktopPreferenceDefaults.zoomRange.contains(percent) else { return false }
        defaults.set(percent, forKey: DesktopPreferenceID.appZoomPercent.storageKey)
        appZoomPercent = percent
        markExplicit(.appZoomPercent)
        return true
    }

    @discardableResult
    public func setEditorZoomPercent(_ percent: Int) -> Bool {
        guard DesktopPreferenceDefaults.zoomRange.contains(percent) else { return false }
        defaults.set(percent, forKey: DesktopPreferenceID.editorZoomPercent.storageKey)
        editorZoomPercent = percent
        markExplicit(.editorZoomPercent)
        return true
    }

    @discardableResult
    public func setSidebarWidth(_ width: Double) -> Bool {
        guard width.isFinite,
              DesktopPreferenceDefaults.sidebarWidthRange.contains(width) else {
            return false
        }
        defaults.set(width, forKey: DesktopPreferenceID.sidebarWidth.storageKey)
        sidebarWidth = width
        markExplicit(.sidebarWidth)
        return true
    }

    // #53
    @discardableResult
    public func setEditorSoftWrap(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.editorSoftWrap.storageKey)
        editorSoftWrap = isOn
        markExplicit(.editorSoftWrap)
        return true
    }

    @discardableResult
    public func setEditorShowWhitespace(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.editorShowWhitespace.storageKey)
        editorShowWhitespace = isOn
        markExplicit(.editorShowWhitespace)
        return true
    }

    // #91
    @discardableResult
    public func setEditorSpellingEnabled(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.editorSpellingEnabled.storageKey)
        editorSpellingEnabled = isOn
        markExplicit(.editorSpellingEnabled)
        return true
    }

    @discardableResult
    public func setEditorSpellingCustomWords(_ words: [String]) -> Bool {
        let normalized = Self.normalizedCustomWords(words)
        defaults.set(normalized, forKey: DesktopPreferenceID.editorSpellingCustomWords.storageKey)
        editorSpellingCustomWords = normalized
        markExplicit(.editorSpellingCustomWords)
        return true
    }

    // #109
    @discardableResult
    public func setTestingAutoDiscoveryEnabled(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.testingAutoDiscoveryEnabled.storageKey)
        testingAutoDiscoveryEnabled = isOn
        markExplicit(.testingAutoDiscoveryEnabled)
        return true
    }

    @discardableResult
    public func setTestingRunTestsAfterBuild(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.testingRunTestsAfterBuild.storageKey)
        testingRunTestsAfterBuild = isOn
        markExplicit(.testingRunTestsAfterBuild)
        return true
    }

    // Milestone 19: debugger preferences.
    @discardableResult
    public func setDebuggerJustMyCode(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.debuggerJustMyCode.storageKey)
        debuggerJustMyCode = isOn
        markExplicit(.debuggerJustMyCode)
        return true
    }

    @discardableResult
    public func setDebuggerStepOverPropertiesAndOperators(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.debuggerStepOverPropertiesAndOperators.storageKey)
        debuggerStepOverPropertiesAndOperators = isOn
        markExplicit(.debuggerStepOverPropertiesAndOperators)
        return true
    }

    @discardableResult
    public func setDebuggerHotReloadOnFileSave(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.debuggerHotReloadOnFileSave.storageKey)
        debuggerHotReloadOnFileSave = isOn
        markExplicit(.debuggerHotReloadOnFileSave)
        return true
    }

    @discardableResult
    public func setDebuggerDiagnosticToolsEnabled(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.debuggerDiagnosticToolsEnabled.storageKey)
        debuggerDiagnosticToolsEnabled = isOn
        markExplicit(.debuggerDiagnosticToolsEnabled)
        return true
    }

    @discardableResult
    public func setDebuggerAutoEvaluatePinnedValues(_ isOn: Bool) -> Bool {
        defaults.set(isOn, forKey: DesktopPreferenceID.debuggerAutoEvaluatePinnedValues.storageKey)
        debuggerAutoEvaluatePinnedValues = isOn
        markExplicit(.debuggerAutoEvaluatePinnedValues)
        return true
    }

    @discardableResult
    public func setDebuggerHistoricalSnapshotLimit(_ limit: Int) -> Bool {
        guard DesktopPreferenceDefaults.debuggerHistoricalSnapshotLimitRange.contains(limit) else {
            return false
        }
        defaults.set(limit, forKey: DesktopPreferenceID.debuggerHistoricalSnapshotLimit.storageKey)
        debuggerHistoricalSnapshotLimit = limit
        markExplicit(.debuggerHistoricalSnapshotLimit)
        return true
    }

    /// Adds one word after trimming and case-folding. Duplicates and blank
    /// entries leave the dictionary and its saved source untouched.
    @discardableResult
    public func addSpellingCustomWord(_ word: String) -> Bool {
        let normalized = Self.normalizeCustomWord(word)
        guard !normalized.isEmpty, !editorSpellingCustomWords.contains(normalized) else {
            return false
        }
        return setEditorSpellingCustomWords(editorSpellingCustomWords + [normalized])
    }

    /// Removes one saved word; matching is trimmed and case-insensitive.
    @discardableResult
    public func removeSpellingCustomWord(_ word: String) -> Bool {
        let normalized = Self.normalizeCustomWord(word)
        guard !normalized.isEmpty else { return false }
        let remaining = editorSpellingCustomWords.filter { $0 != normalized }
        guard remaining.count != editorSpellingCustomWords.count else { return false }
        return setEditorSpellingCustomWords(remaining)
    }

    /// Removes one saved choice so the documented default applies again. Other
    /// preferences are left untouched.
    public func resetToDefault(_ id: DesktopPreferenceID) {
        defaults.removeObject(forKey: id.storageKey)
        switch id {
        case .appZoomPercent:
            appZoomPercent = DesktopPreferenceDefaults.defaultZoomPercent
        case .editorZoomPercent:
            editorZoomPercent = DesktopPreferenceDefaults.defaultZoomPercent
        case .sidebarWidth:
            sidebarWidth = DesktopPreferenceDefaults.defaultSidebarWidth
        case .editorSoftWrap:
            editorSoftWrap = DesktopPreferenceDefaults.defaultEditorSoftWrap
        case .editorShowWhitespace:
            editorShowWhitespace = DesktopPreferenceDefaults.defaultEditorShowWhitespace
        case .editorSpellingEnabled:
            editorSpellingEnabled = DesktopPreferenceDefaults.defaultEditorSpellingEnabled
        case .editorSpellingCustomWords:
            editorSpellingCustomWords = DesktopPreferenceDefaults.defaultEditorSpellingCustomWords
        case .testingAutoDiscoveryEnabled:
            testingAutoDiscoveryEnabled = DesktopPreferenceDefaults.defaultTestingAutoDiscoveryEnabled
        case .testingRunTestsAfterBuild:
            testingRunTestsAfterBuild = DesktopPreferenceDefaults.defaultTestingRunTestsAfterBuild
        case .debuggerJustMyCode:
            debuggerJustMyCode = DesktopPreferenceDefaults.defaultDebuggerJustMyCode
        case .debuggerStepOverPropertiesAndOperators:
            debuggerStepOverPropertiesAndOperators = DesktopPreferenceDefaults.defaultDebuggerStepOverPropertiesAndOperators
        case .debuggerHotReloadOnFileSave:
            debuggerHotReloadOnFileSave = DesktopPreferenceDefaults.defaultDebuggerHotReloadOnFileSave
        case .debuggerDiagnosticToolsEnabled:
            debuggerDiagnosticToolsEnabled = DesktopPreferenceDefaults.defaultDebuggerDiagnosticToolsEnabled
        case .debuggerAutoEvaluatePinnedValues:
            debuggerAutoEvaluatePinnedValues = DesktopPreferenceDefaults.defaultDebuggerAutoEvaluatePinnedValues
        case .debuggerHistoricalSnapshotLimit:
            debuggerHistoricalSnapshotLimit = DesktopPreferenceDefaults.defaultDebuggerHistoricalSnapshotLimit
        }

        var updatedSources = sources
        updatedSources[id] = .absent
        sources = updatedSources
        if issues.contains(where: { $0.preference == id }) {
            issues = issues.filter { $0.preference != id }
        }
        for model in workbenches.allObjects { apply(id, to: model) }
        onChange?(id)
    }

    /// Repairs one damaged entry without resetting unrelated preferences.
    public func repairInvalidPreference(_ id: DesktopPreferenceID) {
        guard issue(for: id) != nil else { return }
        resetToDefault(id)
    }

    /// Removes only the damaged entries so every invalid preference returns to
    /// its documented default; valid saved choices remain effective.
    public func repairInvalidPreferences() {
        for id in issues.map(\.preference) {
            resetToDefault(id)
        }
    }

    // MARK: - Workbench wiring

    /// Loads every effective preference into the workbench model before its
    /// controls are presented. Call again after workspace state resets.
    public func apply(to viewModel: WorkbenchViewModel) {
        viewModel.appZoomPercent = appZoomPercent
        viewModel.editorZoomPercent = editorZoomPercent
        viewModel.setSidebarWidth(CGFloat(sidebarWidth))
        // #53
        viewModel.editorSoftWrap = editorSoftWrap
        viewModel.editorShowWhitespace = editorShowWhitespace
        // #91
        viewModel.setEditorSpellingEnabled(editorSpellingEnabled)
        viewModel.setEditorSpellingCustomWords(editorSpellingCustomWords)
        // #109
        viewModel.setTestingAutoDiscoveryEnabled(testingAutoDiscoveryEnabled)
        viewModel.setTestingRunTestsAfterBuild(testingRunTestsAfterBuild)
        // Milestone 19
        viewModel.debugController.justMyCode = debuggerJustMyCode
        viewModel.debugController.stepOverPropertiesAndOperators = debuggerStepOverPropertiesAndOperators
        viewModel.debugController.hotReloadOnFileSave = debuggerHotReloadOnFileSave
        viewModel.debugController.diagnosticToolsEnabled = debuggerDiagnosticToolsEnabled
        viewModel.debugController.autoEvaluatePinnedValues = debuggerAutoEvaluatePinnedValues
        viewModel.debugController.setHistoricalSnapshotLimit(debuggerHistoricalSnapshotLimit)
    }

    /// Applies one changed preference to the live workbench.
    public func apply(_ id: DesktopPreferenceID, to viewModel: WorkbenchViewModel) {
        switch id {
        case .appZoomPercent:
            viewModel.appZoomPercent = appZoomPercent
        case .editorZoomPercent:
            viewModel.editorZoomPercent = editorZoomPercent
        case .sidebarWidth:
            viewModel.setSidebarWidth(CGFloat(sidebarWidth))
        case .editorSoftWrap:
            viewModel.editorSoftWrap = editorSoftWrap
        case .editorShowWhitespace:
            viewModel.editorShowWhitespace = editorShowWhitespace
        case .editorSpellingEnabled:
            viewModel.setEditorSpellingEnabled(editorSpellingEnabled)
        case .editorSpellingCustomWords:
            viewModel.setEditorSpellingCustomWords(editorSpellingCustomWords)
        case .testingAutoDiscoveryEnabled:
            viewModel.setTestingAutoDiscoveryEnabled(testingAutoDiscoveryEnabled)
        case .testingRunTestsAfterBuild:
            viewModel.setTestingRunTestsAfterBuild(testingRunTestsAfterBuild)
        case .debuggerJustMyCode:
            viewModel.debugController.justMyCode = debuggerJustMyCode
        case .debuggerStepOverPropertiesAndOperators:
            viewModel.debugController.stepOverPropertiesAndOperators = debuggerStepOverPropertiesAndOperators
        case .debuggerHotReloadOnFileSave:
            viewModel.debugController.hotReloadOnFileSave = debuggerHotReloadOnFileSave
        case .debuggerDiagnosticToolsEnabled:
            viewModel.debugController.diagnosticToolsEnabled = debuggerDiagnosticToolsEnabled
        case .debuggerAutoEvaluatePinnedValues:
            viewModel.debugController.autoEvaluatePinnedValues = debuggerAutoEvaluatePinnedValues
        case .debuggerHistoricalSnapshotLimit:
            viewModel.debugController.setHistoricalSnapshotLimit(debuggerHistoricalSnapshotLimit)
        }
    }

    /// Persists user-initiated changes made through existing workbench
    /// commands or sidebar resizing. Defaults that were never changed stay
    /// absent instead of becoming explicit choices.
    ///
    /// Call after explicit zoom or resize actions, not after workspace resets.
    @discardableResult
    public func record(from viewModel: WorkbenchViewModel) -> Bool {
        var didRecord = false
        if viewModel.appZoomPercent != appZoomPercent,
           setAppZoomPercent(viewModel.appZoomPercent) {
            didRecord = true
        }
        if viewModel.editorZoomPercent != editorZoomPercent,
           setEditorZoomPercent(viewModel.editorZoomPercent) {
            didRecord = true
        }
        let width = Double(viewModel.preferredSidebarWidth)
        if width.isFinite, width != sidebarWidth, setSidebarWidth(width) {
            didRecord = true
        }
        // #53
        if viewModel.editorSoftWrap != editorSoftWrap,
           setEditorSoftWrap(viewModel.editorSoftWrap) {
            didRecord = true
        }
        if viewModel.editorShowWhitespace != editorShowWhitespace,
           setEditorShowWhitespace(viewModel.editorShowWhitespace) {
            didRecord = true
        }
        // #91
        if viewModel.editorSpellingEnabled != editorSpellingEnabled,
           setEditorSpellingEnabled(viewModel.editorSpellingEnabled) {
            didRecord = true
        }
        let customWords = Self.normalizedCustomWords(viewModel.editorSpellingCustomWords)
        if customWords != editorSpellingCustomWords,
           setEditorSpellingCustomWords(customWords) {
            didRecord = true
        }
        // #109
        if viewModel.testingAutoDiscoveryEnabled != testingAutoDiscoveryEnabled,
           setTestingAutoDiscoveryEnabled(viewModel.testingAutoDiscoveryEnabled) {
            didRecord = true
        }
        if viewModel.testingRunTestsAfterBuild != testingRunTestsAfterBuild,
           setTestingRunTestsAfterBuild(viewModel.testingRunTestsAfterBuild) {
            didRecord = true
        }
        // Milestone 19
        let debugController = viewModel.debugController
        if debugController.justMyCode != debuggerJustMyCode,
           setDebuggerJustMyCode(debugController.justMyCode) {
            didRecord = true
        }
        if debugController.stepOverPropertiesAndOperators != debuggerStepOverPropertiesAndOperators,
           setDebuggerStepOverPropertiesAndOperators(debugController.stepOverPropertiesAndOperators) {
            didRecord = true
        }
        if debugController.hotReloadOnFileSave != debuggerHotReloadOnFileSave,
           setDebuggerHotReloadOnFileSave(debugController.hotReloadOnFileSave) {
            didRecord = true
        }
        if debugController.diagnosticToolsEnabled != debuggerDiagnosticToolsEnabled,
           setDebuggerDiagnosticToolsEnabled(debugController.diagnosticToolsEnabled) {
            didRecord = true
        }
        if debugController.autoEvaluatePinnedValues != debuggerAutoEvaluatePinnedValues,
           setDebuggerAutoEvaluatePinnedValues(debugController.autoEvaluatePinnedValues) {
            didRecord = true
        }
        if debugController.historicalSnapshotLimit != debuggerHistoricalSnapshotLimit,
           setDebuggerHistoricalSnapshotLimit(debugController.historicalSnapshotLimit) {
            didRecord = true
        }
        return didRecord
    }

    /// Mirrors `record(from:)` under its descriptive sync name.
    @discardableResult
    public func syncFromWorkbench(from viewModel: WorkbenchViewModel) -> Bool {
        record(from: viewModel)
    }

    // MARK: - Private

    private func markExplicit(_ id: DesktopPreferenceID) {
        var updatedSources = sources
        updatedSources[id] = .explicit
        sources = updatedSources
        if issues.contains(where: { $0.preference == id }) {
            issues = issues.filter { $0.preference != id }
        }
        for model in workbenches.allObjects { apply(id, to: model) }
        onChange?(id)
    }

    private static func loadZoom(
        _ id: DesktopPreferenceID,
        defaults: UserDefaults
    ) -> (value: Int, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
        guard let raw = defaults.object(forKey: id.storageKey) else {
            return (DesktopPreferenceDefaults.defaultZoomPercent, .absent, nil)
        }
        let summary = storedValueDescription(raw)
        guard let number = raw as? NSNumber, !isBoolean(number) else {
            return invalidZoom(id, reason: .notANumber, summary: summary)
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite else {
            return invalidZoom(id, reason: .notFinite, summary: summary)
        }
        guard doubleValue == doubleValue.rounded() else {
            return invalidZoom(id, reason: .notAWholeNumber, summary: summary)
        }
        let range = DesktopPreferenceDefaults.zoomRange
        guard doubleValue >= Double(range.lowerBound),
              doubleValue <= Double(range.upperBound),
              let integer = Int(exactly: doubleValue) else {
            return invalidZoom(id, reason: .outOfRange, summary: summary)
        }
        return (integer, .explicit, nil)
    }

    private static func invalidZoom(
        _ id: DesktopPreferenceID,
        reason: DesktopPreferenceIssueReason,
        summary: String
    ) -> (value: Int, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
        let issue = DesktopPreferenceIssue(
            preference: id,
            reason: reason,
            storedValueSummary: summary,
            fallbackDescription: id.defaultDescription
        )
        return (
            DesktopPreferenceDefaults.defaultZoomPercent,
            .invalidFallback,
            issue
        )
    }

    // #53: Boolean preferences accept only real stored booleans; anything else
    // falls back to the documented default with a readable warning.
    private static func loadBoolean(
        _ id: DesktopPreferenceID,
        defaultValue: Bool,
        defaults: UserDefaults
    ) -> (value: Bool, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
        guard let raw = defaults.object(forKey: id.storageKey) else {
            return (defaultValue, .absent, nil)
        }
        let summary = storedValueDescription(raw)
        if let number = raw as? NSNumber, isBoolean(number) {
            return (number.boolValue, .explicit, nil)
        }
        let issue = DesktopPreferenceIssue(
            preference: id,
            reason: .notABoolean,
            storedValueSummary: summary,
            fallbackDescription: id.defaultDescription
        )
        return (defaultValue, .invalidFallback, issue)
    }

    private static func loadCustomWords(
        _ id: DesktopPreferenceID,
        defaults: UserDefaults
    ) -> (value: [String], source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
        guard let raw = defaults.object(forKey: id.storageKey) else {
            return (DesktopPreferenceDefaults.defaultEditorSpellingCustomWords, .absent, nil)
        }
        if let words = raw as? [String] {
            return (normalizedCustomWords(words), .explicit, nil)
        }
        let issue = DesktopPreferenceIssue(
            preference: id,
            reason: .notAStringList,
            storedValueSummary: storedValueDescription(raw),
            fallbackDescription: id.defaultDescription
        )
        return (DesktopPreferenceDefaults.defaultEditorSpellingCustomWords, .invalidFallback, issue)
    }

    private static func normalizedCustomWords(_ words: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(words.count)
        for word in words {
            let normalized = normalizeCustomWord(word)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }

    private static func normalizeCustomWord(_ word: String) -> String {
        word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func loadHistoricalSnapshotLimit(
        defaults: UserDefaults
    ) -> (value: Int, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
        let id = DesktopPreferenceID.debuggerHistoricalSnapshotLimit
        let fallback = DesktopPreferenceDefaults.defaultDebuggerHistoricalSnapshotLimit
        guard let raw = defaults.object(forKey: id.storageKey) else {
            return (fallback, .absent, nil)
        }
        let summary = storedValueDescription(raw)
        func invalid(_ reason: DesktopPreferenceIssueReason)
            -> (value: Int, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
            let issue = DesktopPreferenceIssue(
                preference: id,
                reason: reason,
                storedValueSummary: summary,
                fallbackDescription: id.defaultDescription
            )
            return (fallback, .invalidFallback, issue)
        }
        guard let number = raw as? NSNumber, !isBoolean(number) else {
            return invalid(.notANumber)
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite else {
            return invalid(.notFinite)
        }
        guard doubleValue == doubleValue.rounded() else {
            return invalid(.notAWholeNumber)
        }
        let range = DesktopPreferenceDefaults.debuggerHistoricalSnapshotLimitRange
        guard doubleValue >= Double(range.lowerBound),
              doubleValue <= Double(range.upperBound),
              let integer = Int(exactly: doubleValue) else {
            return invalid(.outOfRange)
        }
        return (integer, .explicit, nil)
    }

    private static func loadSidebarWidth(
        defaults: UserDefaults
    ) -> (value: Double, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
        let id = DesktopPreferenceID.sidebarWidth
        guard let raw = defaults.object(forKey: id.storageKey) else {
            return (DesktopPreferenceDefaults.defaultSidebarWidth, .absent, nil)
        }
        let summary = storedValueDescription(raw)
        let fallback = DesktopPreferenceDefaults.defaultSidebarWidth
        func invalid(_ reason: DesktopPreferenceIssueReason)
            -> (value: Double, source: DesktopPreferenceSource, issue: DesktopPreferenceIssue?) {
            let issue = DesktopPreferenceIssue(
                preference: id,
                reason: reason,
                storedValueSummary: summary,
                fallbackDescription: id.defaultDescription
            )
            return (fallback, .invalidFallback, issue)
        }

        guard let number = raw as? NSNumber, !isBoolean(number) else {
            return invalid(.notANumber)
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite else {
            return invalid(.notFinite)
        }
        guard DesktopPreferenceDefaults.sidebarWidthRange.contains(doubleValue) else {
            return invalid(.outOfRange)
        }
        return (doubleValue, .explicit, nil)
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func storedValueDescription(_ raw: Any) -> String {
        if let string = raw as? String {
            return "“\(sanitized(string))”"
        }
        if let number = raw as? NSNumber {
            if isBoolean(number) {
                return "“\(number.boolValue ? "true" : "false")”"
            }
            return "“\(number.stringValue)”"
        }
        if raw is [Any] { return "a list" }
        if raw is [String: Any] { return "a dictionary" }
        if raw is Date { return "a date" }
        if raw is Data { return "binary data" }
        return "an unsupported value"
    }

    private static func sanitized(_ text: String) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let limit = 32
        if collapsed.count > limit {
            return String(collapsed.prefix(limit)) + "…"
        }
        return collapsed
    }
}
