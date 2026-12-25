import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import Testing

private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.preferences.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

@Suite("Desktop personal preferences (#35)")
@MainActor
struct DesktopPreferencesTests {
    @Test("Fresh profile exposes documented defaults as absent entries")
    func freshProfileDefaults() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DesktopPreferencesStore(defaults: defaults)

        #expect(store.appZoomPercent == 100)
        #expect(store.editorZoomPercent == 100)
        #expect(store.sidebarWidth == 264)
        #expect(store.issues.isEmpty)
        #expect(store.warningMessage == nil)
        #expect(store.appZoomResolution == DesktopPreferenceResolution<Int>(value: 100, source: .absent))
        #expect(store.editorZoomResolution == DesktopPreferenceResolution<Int>(value: 100, source: .absent))
        #expect(store.sidebarWidthResolution == DesktopPreferenceResolution<Double>(value: 264, source: .absent))

        for id in DesktopPreferenceID.allCases {
            #expect(store.source(for: id) == .absent)
            #expect(store.issue(for: id) == nil)
            #expect(defaults.object(forKey: id.storageKey) == nil)
        }

        #expect(DesktopPreferenceID.appZoomPercent.storageKey == "mink.preferences.appZoomPercent")
        #expect(DesktopPreferenceID.editorZoomPercent.storageKey == "mink.preferences.editorZoomPercent")
        #expect(DesktopPreferenceID.sidebarWidth.storageKey == "mink.preferences.sidebarWidth")

        #expect(
            DesktopPreferenceDefaults.zoomRange
                == WorkbenchViewModel.minimumZoomPercent...WorkbenchViewModel.maximumZoomPercent
        )
        #expect(DesktopPreferenceDefaults.defaultZoomPercent == 100)
        #expect(
            DesktopPreferenceDefaults.sidebarWidthRange
                == (Double(WorkbenchViewModel.sidebarMinimumWidth)...Double(WorkbenchViewModel.sidebarMaximumWidth))
        )
        #expect(DesktopPreferenceDefaults.defaultSidebarWidth == Double(MinkMetrics.navigatorWidth))
    }

    @Test("Changing one preference persists across relaunch without changing others")
    func changingOnePreferencePersistsIndependently() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = DesktopPreferencesStore(defaults: defaults)
        #expect(first.setEditorZoomPercent(150))
        #expect(first.editorZoomPercent == 150)
        #expect(first.appZoomPercent == 100)
        #expect(first.sidebarWidth == 264)
        #expect(first.source(for: .editorZoomPercent) == .explicit)
        #expect(first.source(for: .appZoomPercent) == .absent)
        #expect(first.source(for: .sidebarWidth) == .absent)
        #expect(first.issues.isEmpty)
        #expect(
            ((defaults.object(forKey: DesktopPreferenceID.editorZoomPercent.storageKey) as? NSNumber)?.intValue ?? -1)
                == 150
        )
        #expect(defaults.object(forKey: DesktopPreferenceID.appZoomPercent.storageKey) == nil)
        #expect(defaults.object(forKey: DesktopPreferenceID.sidebarWidth.storageKey) == nil)

        // A new store over the same defaults domain simulates a relaunch.
        let second = DesktopPreferencesStore(defaults: defaults)
        #expect(second.editorZoomPercent == 150)
        #expect(second.appZoomPercent == 100)
        #expect(second.sidebarWidth == 264)
        #expect(second.source(for: .editorZoomPercent) == .explicit)
        #expect(second.source(for: .appZoomPercent) == .absent)
        #expect(second.source(for: .sidebarWidth) == .absent)
        #expect(second.issues.isEmpty)

        #expect(second.setSidebarWidth(320))
        let third = DesktopPreferencesStore(defaults: defaults)
        #expect(third.editorZoomPercent == 150)
        #expect(third.appZoomPercent == 100)
        #expect(third.sidebarWidth == 320)
        #expect(third.source(for: .editorZoomPercent) == .explicit)
        #expect(third.source(for: .appZoomPercent) == .absent)
        #expect(third.source(for: .sidebarWidth) == .explicit)
    }

    @Test("An explicitly chosen default is distinct from an absent preference")
    func explicitDefaultDistinctFromAbsent() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DesktopPreferencesStore(defaults: defaults)
        let key = DesktopPreferenceID.editorZoomPercent.storageKey

        #expect(store.source(for: .editorZoomPercent) == .absent)
        #expect(store.editorZoomPercent == 100)

        #expect(store.setEditorZoomPercent(100))
        #expect(store.editorZoomPercent == 100)
        #expect(store.source(for: .editorZoomPercent) == .explicit)
        #expect(defaults.object(forKey: key) != nil)

        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.editorZoomPercent == 100)
        #expect(reloaded.source(for: .editorZoomPercent) == .explicit)
        #expect(reloaded.source(for: .appZoomPercent) == .absent)

        store.resetToDefault(.editorZoomPercent)
        #expect(store.editorZoomPercent == 100)
        #expect(store.source(for: .editorZoomPercent) == .absent)
        #expect(defaults.object(forKey: key) == nil)
    }

    @Test("Invalid entries fall back with readable warnings while valid preferences remain")
    func invalidEntriesFallBackWithReadableWarning() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let editorKey = DesktopPreferenceID.editorZoomPercent.storageKey
        let appKey = DesktopPreferenceID.appZoomPercent.storageKey
        let sidebarKey = DesktopPreferenceID.sidebarWidth.storageKey
        defaults.set("abc", forKey: editorKey)
        defaults.set(250, forKey: appKey)
        defaults.set(320.0, forKey: sidebarKey)

        let store = DesktopPreferencesStore(defaults: defaults)

        #expect(store.editorZoomPercent == 100)
        #expect(store.appZoomPercent == 100)
        #expect(store.sidebarWidth == 320)
        #expect(store.source(for: .editorZoomPercent) == .invalidFallback)
        #expect(store.source(for: .appZoomPercent) == .invalidFallback)
        #expect(store.source(for: .sidebarWidth) == .explicit)
        #expect(store.issues.count == 2)

        let editorIssue = try #require(store.issue(for: .editorZoomPercent))
        #expect(editorIssue.reason == .notANumber)
        #expect(editorIssue.storageKey == editorKey)
        #expect(editorIssue.message.localizedCaseInsensitiveContains("Editor zoom"))
        #expect(editorIssue.message.contains("abc"))
        #expect(editorIssue.message.contains("default"))
        #expect(editorIssue.message.contains("100%"))

        let appIssue = try #require(store.issue(for: .appZoomPercent))
        #expect(appIssue.reason == .outOfRange)
        #expect(appIssue.message.contains("250"))
        #expect(appIssue.message.contains("50–200%"))

        let warning = try #require(store.warningMessage)
        #expect(warning.contains(editorIssue.message))
        #expect(warning.contains(appIssue.message))

        store.repairInvalidPreferences()

        #expect(store.issues.isEmpty)
        #expect(store.warningMessage == nil)
        #expect(defaults.object(forKey: editorKey) == nil)
        #expect(defaults.object(forKey: appKey) == nil)
        #expect(store.sidebarWidth == 320)
        #expect(store.source(for: .sidebarWidth) == .explicit)
        #expect(((defaults.object(forKey: sidebarKey) as? NSNumber)?.doubleValue ?? 0) == 320)

        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.issues.isEmpty)
        #expect(reloaded.sidebarWidth == 320)
        #expect(reloaded.source(for: .sidebarWidth) == .explicit)
        #expect(reloaded.editorZoomPercent == 100)
        #expect(reloaded.source(for: .editorZoomPercent) == .absent)
    }

    @Test("Malformed or out-of-range stored values warn instead of crashing")
    func malformedValuesWarn() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: DesktopPreferenceID.appZoomPercent.storageKey)
        defaults.set(125.5, forKey: DesktopPreferenceID.editorZoomPercent.storageKey)
        defaults.set("wide", forKey: DesktopPreferenceID.sidebarWidth.storageKey)

        let store = DesktopPreferencesStore(defaults: defaults)
        #expect(store.appZoomPercent == 100)
        #expect(store.editorZoomPercent == 100)
        #expect(store.sidebarWidth == 264)
        #expect(store.source(for: .appZoomPercent) == .invalidFallback)
        #expect(store.source(for: .editorZoomPercent) == .invalidFallback)
        #expect(store.source(for: .sidebarWidth) == .invalidFallback)
        #expect(store.issues.count == 3)

        #expect(store.issue(for: .appZoomPercent)?.reason == .notANumber)
        #expect(store.issue(for: .editorZoomPercent)?.reason == .notAWholeNumber)
        #expect(store.issue(for: .sidebarWidth)?.reason == .notANumber)
        #expect(store.issue(for: .appZoomPercent)?.message.contains("true") == true)
        #expect(store.issue(for: .editorZoomPercent)?.message.contains("125.5") == true)
        #expect(store.issue(for: .sidebarWidth)?.message.contains("wide") == true)

        defaults.set(999.0, forKey: DesktopPreferenceID.sidebarWidth.storageKey)
        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.sidebarWidth == 264)
        let sidebarIssue = try #require(reloaded.issue(for: .sidebarWidth))
        #expect(sidebarIssue.reason == .outOfRange)
        #expect(sidebarIssue.message.contains("200–420 pt"))
        #expect(sidebarIssue.message.contains("264 pt"))

        #expect(!reloaded.setSidebarWidth(.nan))
        #expect(!reloaded.setEditorZoomPercent(250))
        #expect(reloaded.sidebarWidth == 264)
    }

    @Test("Repairing damaged entries notifies the shell and preserves valid choices")
    func repairNotifiesChangeWithoutResettingOtherChoices() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let editorKey = DesktopPreferenceID.editorZoomPercent.storageKey
        let appKey = DesktopPreferenceID.appZoomPercent.storageKey
        defaults.set("broken", forKey: editorKey)
        defaults.set(120, forKey: appKey)

        let store = DesktopPreferencesStore(defaults: defaults)
        var changes: [DesktopPreferenceID] = []
        store.onChange = { changes.append($0) }

        store.repairInvalidPreferences()

        #expect(changes == [.editorZoomPercent])
        #expect(store.issues.isEmpty)
        #expect(defaults.object(forKey: editorKey) == nil)
        #expect(store.appZoomPercent == 120)
        #expect(store.source(for: .appZoomPercent) == .explicit)
        #expect(((defaults.object(forKey: appKey) as? NSNumber)?.intValue ?? 0) == 120)

        changes.removeAll()
        store.setEditorZoomPercent(140)
        store.resetToDefault(.appZoomPercent)
        #expect(changes == [.editorZoomPercent, .appZoomPercent])
        #expect(store.appZoomPercent == 100)
        #expect(store.source(for: .appZoomPercent) == .absent)
        #expect(defaults.object(forKey: appKey) == nil)
        #expect(store.editorZoomPercent == 140)
        #expect(store.source(for: .editorZoomPercent) == .explicit)
    }

    @Test("Spelling preferences default off and custom words normalize and persist")
    func spellingPreferences() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DesktopPreferencesStore(defaults: defaults)
        #expect(!store.editorSpellingEnabled)
        #expect(store.editorSpellingCustomWords.isEmpty)
        #expect(store.editorSpellingEnabledResolution == DesktopPreferenceResolution<Bool>(value: false, source: .absent))
        #expect(store.editorSpellingCustomWordsResolution == DesktopPreferenceResolution<[String]>(value: [], source: .absent))
        #expect(store.source(for: .editorSpellingEnabled) == .absent)
        #expect(store.source(for: .editorSpellingCustomWords) == .absent)
        #expect(DesktopPreferenceID.editorSpellingEnabled.storageKey == "mink.preferences.editorSpellingEnabled")
        #expect(DesktopPreferenceID.editorSpellingCustomWords.storageKey == "mink.preferences.editorSpellingCustomWords")

        #expect(store.setEditorSpellingEnabled(true))
        #expect(store.editorSpellingEnabled)
        #expect(store.source(for: .editorSpellingEnabled) == .explicit)
        let storedEnabled = try #require(defaults.object(forKey: "mink.preferences.editorSpellingEnabled") as? NSNumber)
        #expect(storedEnabled.boolValue)

        #expect(store.setEditorSpellingCustomWords([
            "  MinkZinvok ", "minkzinvok", "", "   ", "Harbor", "HARBOR", "Order",
        ]))
        #expect(store.editorSpellingCustomWords == ["minkzinvok", "harbor", "order"])
        #expect(store.source(for: .editorSpellingCustomWords) == .explicit)
        #expect(
            defaults.stringArray(forKey: "mink.preferences.editorSpellingCustomWords")
                == ["minkzinvok", "harbor", "order"]
        )

        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.editorSpellingEnabled)
        #expect(reloaded.editorSpellingCustomWords == ["minkzinvok", "harbor", "order"])
        #expect(reloaded.source(for: .editorSpellingEnabled) == .explicit)
        #expect(reloaded.source(for: .editorSpellingCustomWords) == .explicit)

        #expect(reloaded.addSpellingCustomWord("  TypeScript  "))
        #expect(reloaded.editorSpellingCustomWords == ["minkzinvok", "harbor", "order", "typescript"])
        #expect(!reloaded.addSpellingCustomWord("typescript"))
        #expect(!reloaded.addSpellingCustomWord("   "))
        #expect(reloaded.removeSpellingCustomWord(" HARBOR "))
        #expect(reloaded.editorSpellingCustomWords == ["minkzinvok", "order", "typescript"])
        #expect(!reloaded.removeSpellingCustomWord("missing"))

        reloaded.resetToDefault(.editorSpellingEnabled)
        reloaded.resetToDefault(.editorSpellingCustomWords)
        #expect(!reloaded.editorSpellingEnabled)
        #expect(reloaded.editorSpellingCustomWords.isEmpty)
        #expect(reloaded.source(for: .editorSpellingEnabled) == .absent)
        #expect(reloaded.source(for: .editorSpellingCustomWords) == .absent)
        #expect(defaults.object(forKey: DesktopPreferenceID.editorSpellingEnabled.storageKey) == nil)
        #expect(defaults.object(forKey: DesktopPreferenceID.editorSpellingCustomWords.storageKey) == nil)
    }

    @Test("Damaged custom spelling word lists fall back with a readable warning")
    func damagedSpellingCustomWordsWarn() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("not a list", forKey: DesktopPreferenceID.editorSpellingCustomWords.storageKey)
        let store = DesktopPreferencesStore(defaults: defaults)
        #expect(store.editorSpellingCustomWords.isEmpty)
        #expect(store.source(for: .editorSpellingCustomWords) == .invalidFallback)
        let issue = try #require(store.issue(for: .editorSpellingCustomWords))
        #expect(issue.reason == .notAStringList)
        #expect(issue.message.localizedCaseInsensitiveContains("custom spelling words"))
        store.repairInvalidPreferences()
        #expect(store.issue(for: .editorSpellingCustomWords) == nil)
        #expect(defaults.object(forKey: DesktopPreferenceID.editorSpellingCustomWords.storageKey) == nil)
    }

    @Test("Spelling preferences apply to the workbench and record user changes")
    func spellingPreferencesApplyAndRecord() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DesktopPreferencesStore(defaults: defaults)
        let viewModel = WorkbenchViewModel()
        #expect(!viewModel.editorSpellingEnabled)
        #expect(viewModel.editorSpellingCustomWords.isEmpty)

        store.setEditorSpellingEnabled(true)
        store.setEditorSpellingCustomWords(["Harbor", " harbor ", "MinkZinvok"])
        store.apply(to: viewModel)
        #expect(viewModel.editorSpellingEnabled)
        #expect(viewModel.editorSpellingCustomWords == ["harbor", "minkzinvok"])
        #expect(!store.record(from: viewModel))

        store.setEditorSpellingEnabled(false)
        store.setEditorSpellingCustomWords(["Harbor"])
        store.apply(.editorSpellingEnabled, to: viewModel)
        store.apply(.editorSpellingCustomWords, to: viewModel)
        #expect(!viewModel.editorSpellingEnabled)
        #expect(viewModel.editorSpellingCustomWords == ["harbor"])

        viewModel.setEditorSpellingEnabled(true)
        viewModel.setEditorSpellingCustomWords(["  Custom  ", "custom", "Harbor"])
        #expect(store.record(from: viewModel))
        #expect(store.editorSpellingEnabled)
        #expect(store.editorSpellingCustomWords == ["custom", "harbor"])

        // Syncing from the workbench mirrors the same recording path.
        let synced = DesktopPreferencesStore(defaults: defaults)
        viewModel.setEditorSpellingEnabled(false)
        viewModel.setEditorSpellingCustomWords([])
        #expect(synced.syncFromWorkbench(from: viewModel))
        #expect(!synced.editorSpellingEnabled)
        #expect(synced.editorSpellingCustomWords.isEmpty)
    }

    @Test("Preferences apply to the workbench and only user changes are recorded")
    func applyAndRecordToWorkbench() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DesktopPreferencesStore(defaults: defaults)
        let viewModel = WorkbenchViewModel()
        store.setAppZoomPercent(120)
        store.setEditorZoomPercent(150)
        store.setSidebarWidth(320)

        var changes: [DesktopPreferenceID] = []
        store.onChange = { changes.append($0) }
        store.apply(to: viewModel)

        #expect(viewModel.appZoomPercent == 120)
        #expect(viewModel.editorZoomPercent == 150)
        #expect(viewModel.preferredSidebarWidth == 320)
        #expect(changes.isEmpty)

        #expect(!store.record(from: viewModel))

        let (freshDefaults, freshSuiteName) = makeIsolatedDefaults()
        defer { freshDefaults.removePersistentDomain(forName: freshSuiteName) }
        let freshStore = DesktopPreferencesStore(defaults: freshDefaults)
        let freshViewModel = WorkbenchViewModel()

        // Unchanged defaults must stay absent rather than becoming explicit.
        #expect(!freshStore.record(from: freshViewModel))
        for id in DesktopPreferenceID.allCases {
            #expect(freshStore.source(for: id) == .absent)
            #expect(freshDefaults.object(forKey: id.storageKey) == nil)
        }

        freshViewModel.stepEditorZoom(delta: 10)
        #expect(freshStore.record(from: freshViewModel))
        #expect(freshStore.editorZoomPercent == 110)
        #expect(freshStore.source(for: .editorZoomPercent) == .explicit)
        #expect(freshStore.source(for: .appZoomPercent) == .absent)
        #expect(freshStore.source(for: .sidebarWidth) == .absent)

        freshViewModel.setSidebarWidth(300)
        #expect(freshStore.record(from: freshViewModel))
        #expect(freshStore.sidebarWidth == 300)
        #expect(freshStore.source(for: .sidebarWidth) == .explicit)
        #expect(freshStore.source(for: .appZoomPercent) == .absent)

        // Applying a changed preference updates only that live property.
        freshViewModel.appZoomPercent = 100
        freshViewModel.editorZoomPercent = 100
        freshStore.apply(.editorZoomPercent, to: freshViewModel)
        #expect(freshViewModel.editorZoomPercent == 110)
        #expect(freshViewModel.appZoomPercent == 100)
    }

    @Test("Testing auto discovery defaults off, persists, validates and resets (#109)")
    func testingAutoDiscoveryPreference() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!DesktopPreferenceDefaults.defaultTestingAutoDiscoveryEnabled)
        #expect(DesktopPreferenceID.testingAutoDiscoveryEnabled.displayName == "Discover tests automatically")
        #expect(DesktopPreferenceID.testingAutoDiscoveryEnabled.defaultDescription == "Off")
        #expect(DesktopPreferenceID.testingAutoDiscoveryEnabled.validRangeDescription == "On or Off")
        #expect(
            DesktopPreferenceID.testingAutoDiscoveryEnabled.storageKey
                == "mink.preferences.testingAutoDiscoveryEnabled"
        )

        let store = DesktopPreferencesStore(defaults: defaults)
        #expect(!store.testingAutoDiscoveryEnabled)
        #expect(store.source(for: .testingAutoDiscoveryEnabled) == .absent)
        #expect(
            store.testingAutoDiscoveryEnabledResolution
                == DesktopPreferenceResolution<Bool>(value: false, source: .absent)
        )

        // Explicit opt-in persists across relaunch.
        #expect(store.setTestingAutoDiscoveryEnabled(true))
        #expect(store.testingAutoDiscoveryEnabled)
        #expect(store.source(for: .testingAutoDiscoveryEnabled) == .explicit)
        let stored = try #require(
            defaults.object(forKey: DesktopPreferenceID.testingAutoDiscoveryEnabled.storageKey) as? NSNumber
        )
        #expect(stored.boolValue)

        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.testingAutoDiscoveryEnabled)
        #expect(reloaded.source(for: .testingAutoDiscoveryEnabled) == .explicit)

        // Workbench forwarding and recording.
        let viewModel = WorkbenchViewModel()
        reloaded.apply(to: viewModel)
        #expect(viewModel.testingAutoDiscoveryEnabled)
        #expect(viewModel.testExplorerController.autoDiscoverEnabled)
        #expect(!reloaded.record(from: viewModel))
        viewModel.setTestingAutoDiscoveryEnabled(false)
        #expect(reloaded.record(from: viewModel))
        #expect(!reloaded.testingAutoDiscoveryEnabled)
        #expect(!viewModel.testExplorerController.autoDiscoverEnabled)

        // Reset removes the saved value and reapplies the default.
        reloaded.resetToDefault(.testingAutoDiscoveryEnabled)
        #expect(!reloaded.testingAutoDiscoveryEnabled)
        #expect(reloaded.source(for: .testingAutoDiscoveryEnabled) == .absent)
        #expect(defaults.object(forKey: DesktopPreferenceID.testingAutoDiscoveryEnabled.storageKey) == nil)
        #expect(!viewModel.testingAutoDiscoveryEnabled)

        // Invalid values fall back with a readable warning and can be repaired.
        defaults.set("sometimes", forKey: DesktopPreferenceID.testingAutoDiscoveryEnabled.storageKey)
        let damaged = DesktopPreferencesStore(defaults: defaults)
        #expect(!damaged.testingAutoDiscoveryEnabled)
        #expect(damaged.source(for: .testingAutoDiscoveryEnabled) == .invalidFallback)
        let issue = try #require(damaged.issue(for: .testingAutoDiscoveryEnabled))
        #expect(issue.reason == .notABoolean)
        #expect(issue.message.localizedCaseInsensitiveContains("discover tests automatically"))
        #expect(issue.message.contains("sometimes"))
        damaged.repairInvalidPreferences()
        #expect(damaged.issue(for: .testingAutoDiscoveryEnabled) == nil)
        #expect(defaults.object(forKey: DesktopPreferenceID.testingAutoDiscoveryEnabled.storageKey) == nil)
    }

    @Test("Testing run tests after build defaults off, persists, validates and resets")
    func testingRunTestsAfterBuildPreference() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!DesktopPreferenceDefaults.defaultTestingRunTestsAfterBuild)
        #expect(DesktopPreferenceID.testingRunTestsAfterBuild.displayName == "Run tests after build")
        #expect(DesktopPreferenceID.testingRunTestsAfterBuild.defaultDescription == "Off")
        #expect(DesktopPreferenceID.testingRunTestsAfterBuild.validRangeDescription == "On or Off")
        #expect(
            DesktopPreferenceID.testingRunTestsAfterBuild.storageKey
                == "mink.preferences.testingRunTestsAfterBuild"
        )

        let store = DesktopPreferencesStore(defaults: defaults)
        #expect(!store.testingRunTestsAfterBuild)
        #expect(store.source(for: .testingRunTestsAfterBuild) == .absent)
        #expect(
            store.testingRunTestsAfterBuildResolution
                == DesktopPreferenceResolution<Bool>(value: false, source: .absent)
        )

        #expect(store.setTestingRunTestsAfterBuild(true))
        #expect(store.testingRunTestsAfterBuild)
        #expect(store.source(for: .testingRunTestsAfterBuild) == .explicit)
        let stored = try #require(
            defaults.object(forKey: DesktopPreferenceID.testingRunTestsAfterBuild.storageKey) as? NSNumber
        )
        #expect(stored.boolValue)

        let reloaded = DesktopPreferencesStore(defaults: defaults)
        #expect(reloaded.testingRunTestsAfterBuild)
        #expect(reloaded.source(for: .testingRunTestsAfterBuild) == .explicit)

        let viewModel = WorkbenchViewModel()
        reloaded.apply(to: viewModel)
        #expect(viewModel.testingRunTestsAfterBuild)
        #expect(viewModel.testExplorerController.runTestsAfterBuild)
        #expect(!reloaded.record(from: viewModel))
        viewModel.setTestingRunTestsAfterBuild(false)
        #expect(reloaded.record(from: viewModel))
        #expect(!reloaded.testingRunTestsAfterBuild)
        #expect(!viewModel.testExplorerController.runTestsAfterBuild)

        reloaded.resetToDefault(.testingRunTestsAfterBuild)
        #expect(!reloaded.testingRunTestsAfterBuild)
        #expect(reloaded.source(for: .testingRunTestsAfterBuild) == .absent)
        #expect(defaults.object(forKey: DesktopPreferenceID.testingRunTestsAfterBuild.storageKey) == nil)
        #expect(!viewModel.testingRunTestsAfterBuild)
        #expect(!viewModel.testExplorerController.runTestsAfterBuild)

        defaults.set("sometimes", forKey: DesktopPreferenceID.testingRunTestsAfterBuild.storageKey)
        let damaged = DesktopPreferencesStore(defaults: defaults)
        #expect(!damaged.testingRunTestsAfterBuild)
        #expect(damaged.source(for: .testingRunTestsAfterBuild) == .invalidFallback)
        let issue = try #require(damaged.issue(for: .testingRunTestsAfterBuild))
        #expect(issue.reason == .notABoolean)
        #expect(issue.message.localizedCaseInsensitiveContains("run tests after build"))
        #expect(issue.message.contains("sometimes"))
        damaged.repairInvalidPreferences()
        #expect(damaged.issue(for: .testingRunTestsAfterBuild) == nil)
        #expect(defaults.object(forKey: DesktopPreferenceID.testingRunTestsAfterBuild.storageKey) == nil)
    }
}
