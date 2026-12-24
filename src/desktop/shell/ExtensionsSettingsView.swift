import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Settings → Extensions → Language plugins (#60) and Companion language
/// grammars (#90), matching Pencil `LIX3u`/`J8DST`, `uDEbc`/`bes8q`, and
/// `MZqA3`/`Halbt`.
@MainActor
public struct ExtensionsSettingsView: View {
    public let plugins: LanguagePluginPreferencesStore
    public let companionGrammars: CompanionGrammarPreferencesStore
    public let availability: [LanguagePluginID: LanguagePluginAvailability]
    public let restartRoslyn: (() -> Void)?

    @State private var selectedPlugin: LanguagePluginID
    @State private var selectedCompanionGrammar: CompanionGrammarGroup

    public init(
        plugins: LanguagePluginPreferencesStore,
        selectedPlugin: LanguagePluginID = .csharp,
        companionGrammars: CompanionGrammarPreferencesStore = .shared,
        selectedCompanionGrammar: CompanionGrammarGroup = .html,
        availability: [LanguagePluginID: LanguagePluginAvailability] = [:],
        restartRoslyn: (() -> Void)? = nil
    ) {
        self.plugins = plugins
        self.companionGrammars = companionGrammars
        self._selectedPlugin = State(initialValue: selectedPlugin)
        self._selectedCompanionGrammar = State(initialValue: selectedCompanionGrammar)
        self.availability = availability
        self.restartRoslyn = restartRoslyn
    }

    public var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    SettingsTheme.windowBackground.color

                    sectionTitle
                    behaviorText
                    pluginCard
                    detailsHeading
                    detailsCard
                }
                .frame(
                    width: SettingsMetrics.contentWidth,
                    height: 678,
                    alignment: .topLeading
                )

                companionGrammarsSection
            }
            .frame(width: SettingsMetrics.contentWidth, alignment: .topLeading)
        }
        .frame(
            width: SettingsMetrics.contentWidth,
            height: SettingsMetrics.contentHeight,
            alignment: .topLeading
        )
        .background(SettingsTheme.windowBackground.color)
    }

    // MARK: - Header

    private var sectionTitle: some View {
        Text("Language plugins")
            .font(MinkTypography.font(size: 16, weight: .semibold, family: .ui))
            .foregroundStyle(SettingsTheme.ink.color)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("Language plugins")
            .accessibilityIdentifier("settings.extensions.title")
            .settingsPlaced(x: 28, y: 23)
    }

    private var behaviorText: some View {
        Text("Mink remembers these settings after restart. Turning off a plugin removes its language features.")
            .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
            .foregroundStyle(SettingsTheme.sub.color)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("Mink remembers these settings after restart. Turning off a plugin removes its language features.")
            .accessibilityIdentifier("settings.extensions.behavior")
            .settingsPlaced(x: 28, y: 51)
    }

    // MARK: - Plugin list

    private var pluginCard: some View {
        VStack(spacing: 0) {
            ForEach(LanguagePluginID.allCases) { plugin in
                pluginRow(plugin)
                    .overlay(alignment: .bottom) {
                        if plugin != LanguagePluginID.allCases.last {
                            Rectangle()
                                .fill(SettingsTheme.line.color)
                                .frame(height: 1)
                                .padding(.horizontal, 16)
                                .accessibilityHidden(true)
                        }
                    }
            }
        }
        .frame(
            width: SettingsMetrics.pluginCardWidth,
            height: SettingsMetrics.pluginCardHeight,
            alignment: .topLeading
        )
        .background(SettingsTheme.cardSurface.color)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
        )
        .settingsPlaced(x: 28, y: 85)
    }

    private func pluginRow(_ plugin: LanguagePluginID) -> some View {
        let isSelected = selectedPlugin == plugin
        return ZStack(alignment: .topLeading) {
            if isSelected {
                SettingsTheme.selection.color
                    .frame(width: SettingsMetrics.pluginCardWidth, height: SettingsMetrics.pluginRowHeight)
                    .accessibilityHidden(true)
            }

            pluginTile(plugin)
                .settingsPlaced(x: 16, y: 18, width: 36, height: 36)

            Text(plugin.displayName)
                .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .lineLimit(1)
                .fixedSize()
                .settingsPlaced(x: 66, y: 15)

            Text(plugin.fileTypesSummary)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .lineLimit(1)
                .fixedSize()
                .settingsPlaced(x: 66, y: 38)

            statusIcon(plugin)
                .settingsPlaced(x: 578, y: 29, width: 14, height: 14)

            Text(statusText(plugin))
                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                .foregroundStyle(statusColor(plugin).color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(statusText(plugin))
                .accessibilityIdentifier("settings.extensions.plugin.\(plugin.rawValue).status")
                .settingsPlaced(x: 599, y: 28)

            // Full-row selection target sits above the static content; the
            // switch is placed after it so its own click area stays separate.
            Button {
                selectedPlugin = plugin
            } label: {
                Color.clear
                    .frame(
                        width: SettingsMetrics.pluginCardWidth,
                        height: SettingsMetrics.pluginRowHeight
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rowAccessibilityLabel(plugin))
            .accessibilityValue(isSelected ? "Selected" : "")
            .accessibilityIdentifier("settings.extensions.plugin.\(plugin.rawValue).row")

            pluginSwitch(plugin)
                .settingsPlaced(x: 726, y: 26, width: 34, height: 20)
        }
        .frame(
            width: SettingsMetrics.pluginCardWidth,
            height: SettingsMetrics.pluginRowHeight,
            alignment: .topLeading
        )
    }

    private func pluginTile(_ plugin: LanguagePluginID) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(hex: plugin.tileHex))
            .overlay {
                Text(plugin.mark)
                    .font(MinkTypography.font(size: plugin.markPointSize, weight: .bold, family: .ui))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func statusIcon(_ plugin: LanguagePluginID) -> some View {
        let pluginAvailability = availability(for: plugin)
        if !pluginAvailability.isAvailable {
            MinkIcon(.triangleAlert, size: 14, tint: SettingsTheme.warn.color)
                .accessibilityHidden(true)
        } else if selectedPlugin == plugin && plugins.isEnabled(plugin) {
            MinkIcon(.circleCheck, size: 14, tint: SettingsTheme.pass.color)
                .accessibilityHidden(true)
        } else {
            ZStack {
                Circle()
                    .strokeBorder(SettingsTheme.sub.color, lineWidth: 1.4)
                    .frame(width: 12, height: 12)
            }
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
        }
    }

    private func pluginSwitch(_ plugin: LanguagePluginID) -> some View {
        let isOn = plugins.isEnabled(plugin)
        return Button {
            plugins.setEnabled(!isOn, for: plugin)
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill((isOn ? SettingsTheme.switchOn : SettingsTheme.switchOff).color)
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(SettingsTheme.switchThumb.color)
                    .frame(width: 17, height: 17)
                    .offset(x: isOn ? 15 : 2)
            }
            .frame(width: 34, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Enable \(plugin.displayName)")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityIdentifier("settings.extensions.plugin.\(plugin.rawValue).toggle")
    }

    // MARK: - Details

    private var selectedPluginAvailability: LanguagePluginAvailability {
        availability(for: selectedPlugin)
    }

    private var detailsHeading: some View {
        Text("\(selectedPlugin.displayName) extension details")
            .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
            .foregroundStyle(SettingsTheme.ink.color)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("\(selectedPlugin.displayName) extension details")
            .accessibilityIdentifier("settings.extensions.details.heading")
            .settingsPlaced(x: 28, y: 403)
    }

    private var detailsCard: some View {
        let isCSharp = selectedPlugin == .csharp
        let serverValue = serverValueText
        let serverUnavailable = isCSharp && !selectedPluginAvailability.isAvailable
        let message = detailMessage
        return ZStack(alignment: .topLeading) {
            SettingsTheme.cardSurface.color

            detailRow(
                label: "Server",
                value: serverValue,
                valueIsWarning: serverUnavailable,
                valueIdentifier: "settings.extensions.details.serverValue",
                y: 14
            )
            detailSeparator(y: 44)
            detailRow(
                label: "Extension ID",
                value: selectedPlugin.rawValue,
                valueIsWarning: false,
                valueIdentifier: "settings.extensions.details.extensionID",
                y: 58
            )
            detailSeparator(y: 88)
            detailRow(
                label: "Supported files",
                value: selectedPlugin.supportedFilesDescription,
                valueIsWarning: false,
                valueIdentifier: "settings.extensions.details.supportedFiles",
                y: 102
            )
            detailSeparator(y: 132)
            detailRow(
                label: "Features",
                value: selectedPlugin.featuresDescription,
                valueIsWarning: false,
                valueIdentifier: "settings.extensions.details.features",
                y: 146
            )
            detailSeparator(y: 176)

            Text(message)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(message)
                .accessibilityIdentifier("settings.extensions.details.message")
                .settingsPlaced(x: 16, y: 192)

            if isCSharp {
                serverActionButton
                    .settingsPlaced(x: 650, y: 191)
            }
        }
        .frame(
            width: SettingsMetrics.pluginCardWidth,
            height: SettingsMetrics.detailsCardHeight,
            alignment: .topLeading
        )
        .background(SettingsTheme.cardSurface.color)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
        )
        .settingsPlaced(x: 28, y: 434)
    }

    private func detailRow(
        label: String,
        value: String,
        valueIsWarning: Bool,
        valueIdentifier: String,
        y: CGFloat
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Text(label)
                .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(label)
                .settingsPlaced(x: 16, y: y)

            Text(value)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle((valueIsWarning ? SettingsTheme.warn : SettingsTheme.sub).color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(value)
                .accessibilityIdentifier(valueIdentifier)
                .settingsPlaced(x: 190, y: y)
        }
    }

    private func detailSeparator(y: CGFloat) -> some View {
        Rectangle()
            .fill(SettingsTheme.line.color)
            .frame(width: 744, height: 1)
            .accessibilityHidden(true)
            .settingsPlaced(x: 16, y: y)
    }

    private var serverActionButton: some View {
        let isAvailable = selectedPluginAvailability.isAvailable
        let title = isAvailable ? "Restart server" : "Retry"
        let isEnabled = plugins.isEnabled(.csharp)
        return Button {
            requestServerRestart()
        } label: {
            HStack(spacing: 6) {
                MinkIcon(.rotateCcw, size: 15, tint: SettingsTheme.link.color)
                    .rotationEffect(.degrees(180))
                    .accessibilityHidden(true)
                Text(title)
                    .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                    .foregroundStyle(SettingsTheme.link.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(SettingsLinkButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier("settings.extensions.restartServer")
    }

    // MARK: - Derived state

    private func availability(for plugin: LanguagePluginID) -> LanguagePluginAvailability {
        availability[plugin] ?? .available
    }

    private func statusText(_ plugin: LanguagePluginID) -> String {
        availability(for: plugin).isAvailable ? "Available" : "Unavailable"
    }

    private func statusColor(_ plugin: LanguagePluginID) -> MinkColorToken {
        if !availability(for: plugin).isAvailable {
            return SettingsTheme.warn
        }
        if selectedPlugin == plugin && plugins.isEnabled(plugin) {
            return SettingsTheme.pass
        }
        return SettingsTheme.sub
    }

    private func rowAccessibilityLabel(_ plugin: LanguagePluginID) -> String {
        "\(plugin.displayName), \(plugin.fileTypesSummary), \(statusText(plugin))"
    }

    private var serverValueText: String {
        if selectedPlugin == .csharp,
           case .unavailable(let reason) = selectedPluginAvailability {
            return reason
        }
        return selectedPlugin.serverDescription
    }

    private var detailMessage: String {
        if selectedPlugin == .csharp {
            if case .unavailable = selectedPluginAvailability {
                return "Install Roslyn or add roslyn-language-server to PATH, then retry."
            }
            if !plugins.isEnabled(.csharp) {
                return "C# is off. Only local syntax highlighting remains available."
            }
            return "Roslyn is ready for C# files."
        }
        if plugins.isEnabled(selectedPlugin) {
            return "\(selectedPlugin.displayName) is on."
        }
        return "\(selectedPlugin.displayName) is off. Its language features are disabled."
    }

    private func requestServerRestart() {
        if let restartRoslyn {
            restartRoslyn()
        } else {
            NotificationCenter.default.post(name: .minkRestartRoslyn, object: nil)
        }
    }

    // MARK: - Companion language grammars (Pencil `MZqA3` / `Halbt`)

    private static let companionRowHeight: CGFloat = 56

    private var companionGrammarsSection: some View {
        let introText = "Local grammars for companion files. C#, Razor, Markdown and TypeScript providers stay in Language plugins."
        let detailHeadingText = "Selected grammar · \(selectedCompanionGrammar.displayName)"
        let keepsActiveText = "Syntax highlighting, bracket matching and folding — no provider required"

        return VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(SettingsTheme.line.color)
                .frame(width: SettingsMetrics.pluginCardWidth, height: 1)
                .padding(.bottom, 20)
                .accessibilityHidden(true)

            Text("Companion language grammars")
                .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel("Companion language grammars")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("settings.extensions.companion.title")

            Text(introText)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, 6)
                .accessibilityLabel(introText)
                .accessibilityIdentifier("settings.extensions.companion.intro")

            VStack(spacing: 0) {
                ForEach(CompanionGrammarGroup.allCases) { group in
                    companionGrammarRow(group)
                        .overlay(alignment: .bottom) {
                            if group != CompanionGrammarGroup.allCases.last {
                                Rectangle()
                                    .fill(SettingsTheme.line.color)
                                    .frame(height: 1)
                                    .padding(.horizontal, 16)
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }
            .frame(
                width: SettingsMetrics.pluginCardWidth,
                height: CGFloat(CompanionGrammarGroup.allCases.count) * Self.companionRowHeight,
                alignment: .topLeading
            )
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )
            .padding(.top, 14)

            Text(detailHeadingText)
                .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, 18)
                .accessibilityLabel(detailHeadingText)
                .accessibilityIdentifier("settings.extensions.companion.details.heading")

            ZStack(alignment: .topLeading) {
                SettingsTheme.cardSurface.color

                Text("File types")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .lineLimit(1)
                    .fixedSize()
                    .settingsPlaced(x: 16, y: 14)

                Text(selectedCompanionGrammar.fileTypesSummary)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(selectedCompanionGrammar.fileTypesSummary)
                    .accessibilityIdentifier("settings.extensions.companion.details.fileTypes")
                    .settingsPlaced(x: 190, y: 14)

                Rectangle()
                    .fill(SettingsTheme.line.color)
                    .frame(width: 744, height: 1)
                    .accessibilityHidden(true)
                    .settingsPlaced(x: 16, y: 40)

                Text("Keeps active")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .lineLimit(1)
                    .fixedSize()
                    .settingsPlaced(x: 16, y: 54)

                Text(keepsActiveText)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(keepsActiveText)
                    .accessibilityIdentifier("settings.extensions.companion.details.keepsActive")
                    .settingsPlaced(x: 190, y: 54)
            }
            .frame(width: SettingsMetrics.pluginCardWidth, height: 84, alignment: .topLeading)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
            )
            .padding(.top, 8)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 28)
        .frame(width: SettingsMetrics.contentWidth, alignment: .topLeading)
    }

    private func companionGrammarRow(_ group: CompanionGrammarGroup) -> some View {
        let isSelected = selectedCompanionGrammar == group
        let isOn = companionGrammars.isEnabled(group)
        return ZStack(alignment: .topLeading) {
            if isSelected {
                SettingsTheme.selection.color
                    .frame(width: SettingsMetrics.pluginCardWidth, height: Self.companionRowHeight)
                    .accessibilityHidden(true)
            }

            companionGrammarTile(group)
                .settingsPlaced(x: 14, y: 10, width: 36, height: 36)

            Text(group.displayName)
                .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .lineLimit(1)
                .fixedSize()
                .settingsPlaced(x: 62, y: 8)

            Text(group.fileTypesSummary)
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .lineLimit(1)
                .fixedSize()
                .settingsPlaced(x: 62, y: 28)

            MinkIcon(
                .circleCheck,
                size: 14,
                tint: isOn ? SettingsTheme.pass.color : SettingsTheme.sub.color
            )
            .accessibilityHidden(true)
            .settingsPlaced(x: 566, y: 19, width: 14, height: 14)

            Text("Local")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel("Local")
                .accessibilityIdentifier("settings.extensions.companion.\(group.rawValue).status")
                .settingsPlaced(x: 587, y: 18)

            Button {
                selectedCompanionGrammar = group
            } label: {
                Color.clear
                    .frame(width: SettingsMetrics.pluginCardWidth, height: Self.companionRowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.displayName), \(group.fileTypesSummary), Local")
            .accessibilityValue(isSelected ? "Selected" : "")
            .accessibilityIdentifier("settings.extensions.companion.\(group.rawValue).row")

            companionGrammarSwitch(group)
                .settingsPlaced(x: 726, y: 17, width: 34, height: 20)
        }
        .frame(
            width: SettingsMetrics.pluginCardWidth,
            height: Self.companionRowHeight,
            alignment: .topLeading
        )
    }

    private func companionGrammarTile(_ group: CompanionGrammarGroup) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(hex: group.tileHex))
            .overlay {
                MinkIcon(companionTileIcon(for: group), size: 18, tint: .white)
            }
            .accessibilityHidden(true)
    }

    private func companionTileIcon(for group: CompanionGrammarGroup) -> MinkIconName {
        switch group {
        case .xmlRazor: return .fileCode
        case .html: return .squareCode
        case .css: return .palette
        case .javascript: return .braces
        case .typescript: return .fileText
        case .configData: return .fileCog
        case .dataQueries: return .layers
        case .shellContainerPatch: return .terminal
        }
    }

    private func companionGrammarSwitch(_ group: CompanionGrammarGroup) -> some View {
        let isOn = companionGrammars.isEnabled(group)
        return Button {
            companionGrammars.setEnabled(!isOn, for: group)
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill((isOn ? SettingsTheme.switchOn : SettingsTheme.switchOff).color)
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(SettingsTheme.switchThumb.color)
                    .frame(width: 17, height: 17)
                    .offset(x: isOn ? 15 : 2)
            }
            .frame(width: 34, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Enable \(group.displayName)")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityIdentifier("settings.extensions.companion.\(group.rawValue).toggle")
    }
}


/// Keeps link-colored footer/action controls at full contrast when disabled
/// (matching Pencil `uDEbc`, where Restart server is unavailable but still
/// uses the link color).
private struct SettingsLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
