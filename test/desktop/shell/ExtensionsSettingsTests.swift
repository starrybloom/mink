import AppKit
import Foundation
import MinkFeatures
import MinkDesignSystem
import MinkShell
import SwiftUI
import Testing

private func makeExtensionsTestDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.extensions-ui.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

extension DesktopAppKitTestSuite {
    @Suite("Extensions settings UI (#60)")
    @MainActor
    struct ExtensionsSettingsTests {
        private let windowSize = CGSize(width: 1080, height: 808)

        private func audit<V: View>(
            _ view: V,
            appearance: NSAppearance.Name = .darkAqua
        ) -> [AccessibleElementSnapshot] {
            AccessibilityAuditHelper.audit(
                view,
                size: windowSize,
                appearance: appearance
            )
        }

        private func labels(_ elements: [AccessibleElementSnapshot]) -> [String] {
            elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value)
        }

        private func text(of element: AccessibleElementSnapshot?) -> String? {
            element?.label ?? element?.title ?? element?.value
        }

        private func makeSettingsView(
            preferences: DesktopPreferencesStore,
            plugins: LanguagePluginPreferencesStore,
            navigation: SettingsNavigationModel = SettingsNavigationModel(selectedCategory: .extensions),
            availability: [LanguagePluginID: LanguagePluginAvailability] = [:]
        ) -> some View {
            PreferencesSettingsView(
                preferences: preferences,
                plugins: plugins,
                navigation: navigation,
                showsTrafficLights: true,
                availability: availability
            )
        }

        @Test("Workspace Trust is reachable and searchable in both appearances")
        func workspaceTrustScreen() {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let view = makeSettingsView(
                    preferences: DesktopPreferencesStore(defaults: defaults),
                    plugins: LanguagePluginPreferencesStore(defaults: defaults),
                    navigation: SettingsNavigationModel(selectedCategory: .workspaceTrust)
                )
                let ids = Set(audit(view, appearance: appearance).compactMap(\.identifier))
                #expect(ids.contains("settings.category.workspaceTrust"))
                #expect(ids.contains("settings.trust.search"))
            }
        }

        @Test("Extensions screen lists built-in plugins, details, and footer actions")
        func extensionsScreenMatchesPencilContent() throws {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let elements = audit(makeSettingsView(preferences: preferences, plugins: plugins))
            let identifiers = Set(elements.compactMap(\.identifier))

            #expect(identifiers.contains("settings.title"))
            #expect(identifiers.contains("settings.category.extensions"))
            #expect(identifiers.contains("settings.extensions.title"))

            for plugin in LanguagePluginID.allCases {
                #expect(identifiers.contains("settings.extensions.plugin.\(plugin.rawValue).row"))
                #expect(identifiers.contains("settings.extensions.plugin.\(plugin.rawValue).toggle"))
                #expect(identifiers.contains("settings.extensions.plugin.\(plugin.rawValue).status"))
            }
            #expect(identifiers.contains("settings.extensions.details.serverValue"))
            #expect(identifiers.contains("settings.extensions.details.extensionID"))
            #expect(identifiers.contains("settings.extensions.details.supportedFiles"))
            #expect(identifiers.contains("settings.extensions.details.features"))
            #expect(identifiers.contains("settings.extensions.details.message"))
            #expect(identifiers.contains("settings.extensions.restartServer"))
            #expect(identifiers.contains("settings.extensions.resetDefaults"))

            let allText = labels(elements).joined(separator: "\n")
            #expect(allText.contains("Language plugins"))
            #expect(allText.contains("Mink remembers these settings after restart. Turning off a plugin removes its language features."))
            #expect(allText.contains("C# extension details"))
            #expect(allText.contains("Roslyn (bundled)"))
            #expect(allText.contains("csharp"))
            #expect(allText.contains("C# source (.cs) and scripts (.csx)"))
            #expect(allText.contains("Code completion, diagnostics, navigation and refactoring"))
            #expect(allText.contains("Roslyn is ready for C# files."))
            #expect(allText.contains("Restart server"))
            #expect(allText.contains("Extension settings apply to all Mink windows and workspaces."))
            #expect(allText.contains("Reset Plugin Defaults…"))

            let csharpToggle = try #require(elements.first { $0.identifier == "settings.extensions.plugin.csharp.toggle" })
            #expect(csharpToggle.label == "Enable C#")
            #expect(csharpToggle.value == "On")
            let razorToggle = try #require(elements.first { $0.identifier == "settings.extensions.plugin.razor.toggle" })
            #expect(razorToggle.value == "On")
            let markdownToggle = try #require(elements.first { $0.identifier == "settings.extensions.plugin.markdown.toggle" })
            #expect(markdownToggle.value == "On")
            let typeScriptToggle = try #require(elements.first { $0.identifier == "settings.extensions.plugin.typescript.toggle" })
            #expect(typeScriptToggle.value == "Off")

            let restart = try #require(elements.first { $0.identifier == "settings.extensions.restartServer" })
            #expect(restart.isEnabled)

            let csharpStatus = try #require(elements.first { $0.identifier == "settings.extensions.plugin.csharp.status" })
            #expect(text(of: csharpStatus) == "Available")
        }

        @Test("C# disabled after relaunch stays off with local-only explanation and disabled Restart")
        func csharpOffAfterRelaunch() throws {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let first = LanguagePluginPreferencesStore(defaults: defaults)
            first.setEnabled(false, for: .csharp)

            // Relaunch: a fresh store and settings view over the same defaults.
            let relaunched = LanguagePluginPreferencesStore(defaults: defaults)
            let preferences = DesktopPreferencesStore(defaults: defaults)
            let elements = audit(
                makeSettingsView(preferences: preferences, plugins: relaunched),
                appearance: .aqua
            )
            let identifiers = Set(elements.compactMap(\.identifier))

            let csharpToggle = try #require(elements.first { $0.identifier == "settings.extensions.plugin.csharp.toggle" })
            #expect(csharpToggle.value == "Off")

            let message = try #require(elements.first { $0.identifier == "settings.extensions.details.message" })
            #expect(text(of: message) == "C# is off. Only local syntax highlighting remains available.")

            // Availability is independent of the saved app-wide preference.
            let csharpStatus = try #require(elements.first { $0.identifier == "settings.extensions.plugin.csharp.status" })
            #expect(text(of: csharpStatus) == "Available")
            let serverValue = try #require(elements.first { $0.identifier == "settings.extensions.details.serverValue" })
            #expect(text(of: serverValue) == "Roslyn (bundled)")

            let restart = try #require(elements.first { $0.identifier == "settings.extensions.restartServer" })
            #expect(!restart.isEnabled)

            // Other plugin states are unchanged by relaunching.
            #expect(elements.first { $0.identifier == "settings.extensions.plugin.razor.toggle" }?.value == "On")
            #expect(elements.first { $0.identifier == "settings.extensions.plugin.markdown.toggle" }?.value == "On")
            #expect(elements.first { $0.identifier == "settings.extensions.plugin.typescript.toggle" }?.value == "Off")
            #expect(identifiers.contains("settings.extensions.title"))
        }

        @Test("Changing plugin preferences updates the live Extensions screen")
        func liveScreenUpdatesWithStore() throws {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let view = makeSettingsView(preferences: preferences, plugins: plugins)

            let before = audit(view)
            let beforeToggle = try #require(before.first { $0.identifier == "settings.extensions.plugin.csharp.toggle" })
            #expect(beforeToggle.value == "On")

            plugins.setEnabled(false, for: .csharp)
            let afterOff = audit(view)
            let afterOffToggle = try #require(afterOff.first { $0.identifier == "settings.extensions.plugin.csharp.toggle" })
            #expect(afterOffToggle.value == "Off")
            #expect(text(of: afterOff.first { $0.identifier == "settings.extensions.details.message" })
                == "C# is off. Only local syntax highlighting remains available.")
            #expect(afterOff.first { $0.identifier == "settings.extensions.restartServer" }?.isEnabled == false)

            // External defaults write + didChangeNotification refreshes the UI too.
            defaults.set(true, forKey: LanguagePluginID.csharp.storageKey)
            NotificationCenter.default.post(
                name: UserDefaults.didChangeNotification,
                object: defaults
            )
            let afterExternal = audit(view)
            #expect(afterExternal.first { $0.identifier == "settings.extensions.plugin.csharp.toggle" }?.value == "On")
            #expect(afterExternal.first { $0.identifier == "settings.extensions.restartServer" }?.isEnabled == true)
        }

        @Test("Roslyn unavailable keeps the saved switch on and offers Retry")
        func unavailableRoslynState() throws {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let elements = audit(makeSettingsView(
                preferences: preferences,
                plugins: plugins,
                availability: [.csharp: .unavailable(reason: "Roslyn executable not found")]
            ))
            let identifiers = Set(elements.compactMap(\.identifier))
            let allText = labels(elements).joined(separator: "\n")

            #expect(plugins.isEnabled(.csharp))
            #expect(elements.first { $0.identifier == "settings.extensions.plugin.csharp.toggle" }?.value == "On")
            #expect(text(of: elements.first { $0.identifier == "settings.extensions.plugin.csharp.status" }) == "Unavailable")
            #expect(text(of: elements.first { $0.identifier == "settings.extensions.details.serverValue" }) == "Roslyn executable not found")
            #expect(allText.contains("Install Roslyn or add roslyn-language-server to PATH, then retry."))
            #expect(text(of: elements.first { $0.identifier == "settings.extensions.restartServer" }) == "Retry")
            #expect(identifiers.contains("settings.extensions.restartServer"))
        }

        @Test("Startup registers Extensions without laying out a second SwiftUI window")
        func settingsWindowLoadsOnFirstRequest() throws {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let controller = PreferencesSettingsWindowController(
                preferences: DesktopPreferencesStore(defaults: defaults),
                plugins: LanguagePluginPreferencesStore(defaults: defaults)
            )
            defer { controller.close() }
            try #require(controller.window == nil)
            NotificationCenter.default.post(name: .minkShowExtensions, object: nil)
            #expect(controller.navigation.selectedCategory == .extensions)
            let window = try #require(controller.window)
            #expect(window.isVisible)
            controller.present()
            #expect(controller.window === window)
        }

        @Test("MinkShowExtensions notification opens Settings directly on Extensions")
        func showExtensionsNotificationSelectsCategory() throws {
            let (defaults, suiteName) = makeExtensionsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let navigation = SettingsNavigationModel(selectedCategory: .editor)
            let view = PreferencesSettingsView(
                preferences: preferences,
                plugins: plugins,
                navigation: navigation,
                showsTrafficLights: false
            )

            let helper = AccessibilityAuditHelper(
                rootView: view,
                size: windowSize,
                appearance: .darkAqua
            )
            defer {
                helper.window.orderOut(nil)
                helper.window.close()
                AccessibilityAuditHelper.drainMainRunLoopStop()
            }

            let before = Set(helper.snapshotElements().compactMap(\.identifier))
            #expect(containsEditorPreferences(before))
            #expect(!before.contains("settings.extensions.title"))

            #expect(Notification.Name("MinkShowExtensions") == Notification.Name.minkShowExtensions)
            NotificationCenter.default.post(
                name: Notification.Name("MinkShowExtensions"),
                object: nil
            )

            let after = Set(helper.snapshotElements().compactMap(\.identifier))
            #expect(navigation.selectedCategory == .extensions)
            #expect(after.contains("settings.extensions.title"))
            #expect(after.contains("settings.extensions.plugin.csharp.toggle"))
            #expect(!containsEditorPreferences(after))
        }

        private func containsEditorPreferences(_ identifiers: Set<String>) -> Bool {
            identifiers.contains("settings.preferences")
        }
    }
}
