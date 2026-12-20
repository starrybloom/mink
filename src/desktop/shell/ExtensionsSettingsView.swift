import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Settings → Extensions → Language plugins (#60), matching Pencil
/// `LIX3u`/`J8DST` and the C#-off relaunch state `uDEbc`/`bes8q`.
@MainActor
public struct ExtensionsSettingsView: View {
    public let plugins: LanguagePluginPreferencesStore
    public let availability: [LanguagePluginID: LanguagePluginAvailability]
    public let restartRoslyn: (() -> Void)?

    @State private var selectedPlugin: LanguagePluginID

    public init(
        plugins: LanguagePluginPreferencesStore,
        selectedPlugin: LanguagePluginID = .csharp,
        availability: [LanguagePluginID: LanguagePluginAvailability] = [:],
        restartRoslyn: (() -> Void)? = nil
    ) {
        self.plugins = plugins
        self._selectedPlugin = State(initialValue: selectedPlugin)
        self.availability = availability
        self.restartRoslyn = restartRoslyn
    }

    public var body: some View {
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
