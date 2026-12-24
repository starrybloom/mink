import AppKit
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import SwiftUI
import Testing

private func makeSpellingSettingsDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.spelling-settings.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

extension DesktopAppKitTestSuite {
    @Suite("Spelling & Companion Languages Settings UI (#90, #91)")
    @MainActor
    struct SpellingSettingsTests {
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

        private func allText(in elements: [AccessibleElementSnapshot]) -> String {
            (elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value))
                .joined(separator: "\n")
        }

        @Test("Settings -> Editor -> Diagnostics renders Pencil spelling controls in Dark & Light")
        func editorDiagnosticsSpellingTab() throws {
            let (defaults, suiteName) = makeSpellingSettingsDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            var spellingOn = true
            var customWords = ["Mink", "Roslyn"]

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let companionGrammars = CompanionGrammarPreferencesStore(defaults: defaults)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = PreferencesSettingsView(
                    preferences: preferences,
                    plugins: plugins,
                    companionGrammars: companionGrammars,
                    navigation: SettingsNavigationModel(selectedCategory: .editor),
                    initialEditorSection: .diagnostics,
                    spellingEnabled: Binding(get: { spellingOn }, set: { spellingOn = $0 }),
                    spellingCustomWords: Binding(get: { customWords }, set: { customWords = $0 })
                )
                let elements = audit(view, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                // Sub-tabs matching Pencil Fb5HB/Nig0M
                for section in PreferencesSettingsView.EditorSection.allCases {
                    #expect(ids.contains("settings.editor.section.\(section.rawValue)"))
                }

                // Diagnostics / Spelling controls
                #expect(ids.contains("settings.editor.diagnostics.title"))
                #expect(ids.contains("settings.editor.diagnostics.spelling.toggle"))
                #expect(ids.contains("settings.editor.diagnostics.spelling.editWords"))

                #expect(text.contains("Diagnostics"))
                #expect(text.contains("Choose which diagnostics appear in the editor and the Error List."))
                #expect(text.contains("Spelling"))
                #expect(text.contains("Underline misspelled words in comments, strings and Markdown."))
                #expect(text.contains("Comments, string literals, Markdown and plain text"))
                #expect(text.contains("Built-in · Offline, no provider required"))
                #expect(text.contains("Edit words…"))
                #expect(text.contains("Spelling uses teal dotted underlines and the Information severity in the Error List."))
                #expect(text.contains("Where it appears"))
                #expect(text.contains("Teal dotted underline alongside compiler squiggles"))
                #expect(text.contains("Severity Information · Code SPELL · Source Spelling"))
                #expect(text.contains("Spelling is optional and works without a language service provider. Related provider settings stay in Extensions."))

                let toggle = try #require(elements.first { $0.identifier == "settings.editor.diagnostics.spelling.toggle" })
                #expect(toggle.value == "On")
            }

            // Verify toggling off reflects immediately in the Diagnostics tab.
            spellingOn = false
            let offView = PreferencesSettingsView(
                preferences: preferences,
                plugins: plugins,
                companionGrammars: companionGrammars,
                navigation: SettingsNavigationModel(selectedCategory: .editor),
                initialEditorSection: .diagnostics,
                spellingEnabled: Binding(get: { spellingOn }, set: { spellingOn = $0 }),
                spellingCustomWords: Binding(get: { customWords }, set: { customWords = $0 })
            )
            let offElements = audit(offView, appearance: .darkAqua)
            let offToggle = try #require(offElements.first { $0.identifier == "settings.editor.diagnostics.spelling.toggle" })
            #expect(offToggle.value == "Off")
        }

        @Test("Settings -> Extensions exposes built-in Language plugins and all 8 Companion language grammars in Dark & Light")
        func extensionsCompanionGrammarsSection() throws {
            let (defaults, suiteName) = makeSpellingSettingsDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let companionGrammars = CompanionGrammarPreferencesStore(defaults: defaults)
            companionGrammars.setEnabled(false, for: .html)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                // Default view still exposes Language plugins immediately.
                let defaultView = PreferencesSettingsView(
                    preferences: preferences,
                    plugins: plugins,
                    companionGrammars: companionGrammars,
                    navigation: SettingsNavigationModel(selectedCategory: .extensions)
                )
                let defaultElements = audit(defaultView, appearance: appearance)
                let defaultIDs = Set(defaultElements.compactMap(\.identifier))
                #expect(defaultIDs.contains("settings.extensions.title"))
                #expect(defaultIDs.contains("settings.extensions.plugin.csharp.toggle"))
                #expect(defaultIDs.contains("settings.extensions.companion.title"))

                for group in CompanionGrammarGroup.allCases {
                    #expect(defaultIDs.contains("settings.extensions.companion.\(group.rawValue).row"))
                    #expect(defaultIDs.contains("settings.extensions.companion.\(group.rawValue).toggle"))
                }

                let text = allText(in: defaultElements)
                #expect(text.contains("Companion language grammars"))
                #expect(text.contains("Local grammars for companion files. C#, Razor, Markdown and TypeScript providers stay in Language plugins."))
                #expect(text.contains("Selected grammar ·"))
                #expect(text.contains("Syntax highlighting, bracket matching and folding — no provider required"))

                let htmlToggle = try #require(defaultElements.first { $0.identifier == "settings.extensions.companion.html.toggle" })
                #expect(htmlToggle.value == "Off")
                let cssToggle = try #require(defaultElements.first { $0.identifier == "settings.extensions.companion.css.toggle" })
                #expect(cssToggle.value == "On")
            }
        }

        @Test("Settings -> Editor -> Diagnostics binds directly to DesktopPreferencesStore when overrides are omitted")
        func editorDiagnosticsBindsToPreferencesStore() throws {
            let (defaults, suiteName) = makeSpellingSettingsDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let plugins = LanguagePluginPreferencesStore(defaults: defaults)
            let companionGrammars = CompanionGrammarPreferencesStore(defaults: defaults)
            #expect(preferences.editorSpellingEnabled == false)

            let defaultElements = audit(
                PreferencesSettingsView(
                    preferences: preferences,
                    plugins: plugins,
                    companionGrammars: companionGrammars,
                    navigation: SettingsNavigationModel(selectedCategory: .editor),
                    initialEditorSection: .diagnostics
                ),
                appearance: .darkAqua
            )
            let offToggle = try #require(defaultElements.first { $0.identifier == "settings.editor.diagnostics.spelling.toggle" })
            #expect(offToggle.value == "Off")

            #expect(preferences.setEditorSpellingEnabled(true))
            let enabledElements = audit(
                PreferencesSettingsView(
                    preferences: preferences,
                    plugins: plugins,
                    companionGrammars: companionGrammars,
                    navigation: SettingsNavigationModel(selectedCategory: .editor),
                    initialEditorSection: .diagnostics
                ),
                appearance: .aqua
            )
            let onToggle = try #require(enabledElements.first { $0.identifier == "settings.editor.diagnostics.spelling.toggle" })
            #expect(onToggle.value == "On")
        }
    }
}
