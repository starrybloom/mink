import CoreFoundation
import Foundation
import MinkFeatures
import MinkShell
import Testing

private func makeIsolatedPluginDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.plugins.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

private func postDefaultsChanged(_ defaults: UserDefaults) {
    NotificationCenter.default.post(
        name: UserDefaults.didChangeNotification,
        object: defaults
    )
}

@Suite("Language plugin settings (#60)")
@MainActor
struct LanguagePluginSettingsTests {
    @Test("Built-in plugins expose app-wide bool keys and documented defaults")
    func defaultsUseDocumentedKeys() {
        #expect(
            LanguagePluginID.allCases
                == [.csharp, .razor, .markdown, .typescript]
        )
        #expect(LanguagePluginID.csharp.storageKey == "languagePlugin.csharp.enabled")
        #expect(LanguagePluginID.razor.storageKey == "languagePlugin.razor.enabled")
        #expect(LanguagePluginID.markdown.storageKey == "languagePlugin.markdown.enabled")
        #expect(LanguagePluginID.typescript.storageKey == "languagePlugin.typescript.enabled")

        #expect(LanguagePluginID.csharp.defaultEnabled)
        #expect(LanguagePluginID.razor.defaultEnabled)
        #expect(LanguagePluginID.markdown.defaultEnabled)
        #expect(!LanguagePluginID.typescript.defaultEnabled)

        #expect(LanguagePluginID.csharp.displayName == "C#")
        #expect(LanguagePluginID.razor.displayName == "Razor")
        #expect(LanguagePluginID.markdown.displayName == "Markdown")
        #expect(LanguagePluginID.typescript.displayName == "TypeScript")

        #expect(LanguagePluginID.csharp.fileTypesSummary == ".cs, .csx")
        #expect(LanguagePluginID.razor.fileTypesSummary == ".razor, .cshtml")
        #expect(LanguagePluginID.markdown.fileTypesSummary == ".md, .markdown")
        #expect(LanguagePluginID.typescript.fileTypesSummary == ".ts, .tsx")

        #expect(LanguagePluginID.plugin(forLanguageIdentifier: "csharp") == .csharp)
        #expect(LanguagePluginID.plugin(forLanguageIdentifier: "c#") == .csharp)
        #expect(LanguagePluginID.plugin(forLanguageIdentifier: "razor") == .razor)
        #expect(LanguagePluginID.plugin(forLanguageIdentifier: "markdown") == .markdown)
        #expect(LanguagePluginID.plugin(forLanguageIdentifier: "typescript") == .typescript)
        #expect(LanguagePluginID.plugin(forLanguageIdentifier: "swift") == nil)

        let (defaults, suiteName) = makeIsolatedPluginDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LanguagePluginPreferencesStore(defaults: defaults)
        #expect(store.isEnabled(.csharp))
        #expect(store.isEnabled(.razor))
        #expect(store.isEnabled(.markdown))
        #expect(!store.isEnabled(.typescript))
        for plugin in LanguagePluginID.allCases {
            #expect(defaults.object(forKey: plugin.storageKey) == nil)
        }
    }

    @Test("Toggling one plugin persists as a bool without changing others across relaunch")
    func togglesPersistAcrossRelaunch() throws {
        let (defaults, suiteName) = makeIsolatedPluginDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LanguagePluginPreferencesStore(defaults: defaults)
        store.setEnabled(false, for: .csharp)

        #expect(!store.isEnabled(.csharp))
        #expect(store.isEnabled(.razor))
        #expect(store.isEnabled(.markdown))
        #expect(!store.isEnabled(.typescript))

        let stored = try #require(defaults.object(forKey: "languagePlugin.csharp.enabled") as? NSNumber)
        #expect(CFGetTypeID(stored) == CFBooleanGetTypeID())
        #expect(!stored.boolValue)
        #expect(defaults.object(forKey: LanguagePluginID.razor.storageKey) == nil)
        #expect(defaults.object(forKey: LanguagePluginID.markdown.storageKey) == nil)
        #expect(defaults.object(forKey: LanguagePluginID.typescript.storageKey) == nil)

        // A new store over the same defaults domain simulates a relaunch.
        let relaunched = LanguagePluginPreferencesStore(defaults: defaults)
        #expect(!relaunched.isEnabled(.csharp))
        #expect(relaunched.isEnabled(.razor))
        #expect(relaunched.isEnabled(.markdown))
        #expect(!relaunched.isEnabled(.typescript))

        relaunched.setEnabled(true, for: .typescript)
        relaunched.setEnabled(false, for: .markdown)
        let third = LanguagePluginPreferencesStore(defaults: defaults)
        #expect(!third.isEnabled(.csharp))
        #expect(third.isEnabled(.razor))
        #expect(!third.isEnabled(.markdown))
        #expect(third.isEnabled(.typescript))

        // Writing true to a previously disabled plugin persists explicitly.
        third.setEnabled(true, for: .csharp)
        let fourth = LanguagePluginPreferencesStore(defaults: defaults)
        #expect(fourth.isEnabled(.csharp))
    }

    @Test("Reset removes only language plugin keys and restores defaults")
    func resetRemovesOnlyPluginKeys() {
        let (defaults, suiteName) = makeIsolatedPluginDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: LanguagePluginID.csharp.storageKey)
        defaults.set(true, forKey: LanguagePluginID.typescript.storageKey)
        defaults.set(false, forKey: LanguagePluginID.markdown.storageKey)
        defaults.set(123, forKey: "mink.preferences.appZoomPercent")
        defaults.set("kept", forKey: "unrelated.key")

        let store = LanguagePluginPreferencesStore(defaults: defaults)
        var changes: [LanguagePluginID] = []
        store.onChange = { changes.append($0) }

        store.resetToDefaults()

        #expect(store.isEnabled(.csharp))
        #expect(store.isEnabled(.razor))
        #expect(store.isEnabled(.markdown))
        #expect(!store.isEnabled(.typescript))
        for plugin in LanguagePluginID.allCases {
            #expect(defaults.object(forKey: plugin.storageKey) == nil)
        }
        #expect(defaults.integer(forKey: "mink.preferences.appZoomPercent") == 123)
        #expect(defaults.string(forKey: "unrelated.key") == "kept")
        #expect(changes == [.csharp, .markdown, .typescript])
    }

    @Test("External defaults changes refresh through UserDefaults.didChangeNotification")
    func externalChangesRefreshAndCoalesce() throws {
        let (defaults, suiteName) = makeIsolatedPluginDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LanguagePluginPreferencesStore(defaults: defaults)
        var changes: [LanguagePluginID] = []
        store.onChange = { changes.append($0) }

        defaults.set(false, forKey: LanguagePluginID.csharp.storageKey)
        postDefaultsChanged(defaults)
        #expect(!store.isEnabled(.csharp))
        #expect(changes == [.csharp])

        // Another window or process writing the same value causes no extra change.
        postDefaultsChanged(defaults)
        #expect(changes == [.csharp])

        // Writing the default value explicitly does not change the effective
        // state and therefore emits no callback.
        defaults.set(true, forKey: LanguagePluginID.razor.storageKey)
        postDefaultsChanged(defaults)
        #expect(changes == [.csharp])

        defaults.set(false, forKey: LanguagePluginID.razor.storageKey)
        defaults.set(true, forKey: LanguagePluginID.typescript.storageKey)
        postDefaultsChanged(defaults)
        #expect(!store.isEnabled(.razor))
        #expect(store.isEnabled(.typescript))
        #expect(changes == [.csharp, .razor, .typescript])

        // Unrelated defaults changes are ignored without invoking callbacks.
        defaults.set("elsewhere", forKey: "unrelated.setting")
        postDefaultsChanged(defaults)
        #expect(changes == [.csharp, .razor, .typescript])
    }

    @Test("Invalid stored values fall back to each plugin’s default")
    func invalidStoredValuesFallBack() {
        let (defaults, suiteName) = makeIsolatedPluginDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("no", forKey: LanguagePluginID.csharp.storageKey)
        defaults.set("yes", forKey: LanguagePluginID.typescript.storageKey)
        defaults.set([true], forKey: LanguagePluginID.razor.storageKey)

        let store = LanguagePluginPreferencesStore(defaults: defaults)
        #expect(store.isEnabled(.csharp))
        #expect(store.isEnabled(.razor))
        #expect(store.isEnabled(.markdown))
        #expect(!store.isEnabled(.typescript))

        // The next explicit write replaces the damaged value with a bool.
        store.setEnabled(false, for: .csharp)
        #expect(!store.isEnabled(.csharp))
        let stored = defaults.object(forKey: LanguagePluginID.csharp.storageKey) as? NSNumber
        #expect(stored.map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true)
    }
}
