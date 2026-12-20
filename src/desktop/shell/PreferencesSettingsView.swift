import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Native Settings window matching the Pencil Settings shell (`W5BvR` /
/// `CJFee`, `LIX3u` / `J8DST`): a category sidebar, adaptive title bar and
/// footer, the existing personal preferences in Editor, and the app-wide
/// Language plugins screen in Extensions (#35, #60).
@MainActor
public struct PreferencesSettingsView: View {
    public let preferences: DesktopPreferencesStore
    public let plugins: LanguagePluginPreferencesStore
    public let navigation: SettingsNavigationModel
    public let showsTrafficLights: Bool
    public let availability: [LanguagePluginID: LanguagePluginAvailability]
    public let onRestartServer: (() -> Void)?
    public let onOpenSettingsJSON: (() -> Void)?

    @State private var showsResetConfirmation = false
    @State private var resetTarget: SettingsCategory?

    public init(
        preferences: DesktopPreferencesStore,
        plugins: LanguagePluginPreferencesStore = .shared,
        navigation: SettingsNavigationModel = SettingsNavigationModel(),
        showsTrafficLights: Bool = true,
        availability: [LanguagePluginID: LanguagePluginAvailability] = [:],
        onRestartServer: (() -> Void)? = nil,
        onOpenSettingsJSON: (() -> Void)? = nil
    ) {
        self.preferences = preferences
        self.plugins = plugins
        self.navigation = navigation
        self.showsTrafficLights = showsTrafficLights
        self.availability = availability
        self.onRestartServer = onRestartServer
        self.onOpenSettingsJSON = onOpenSettingsJSON
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            SettingsTheme.windowBackground.color
            sidebar
            mainArea
        }
        .frame(
            width: SettingsMetrics.windowSize.width,
            height: SettingsMetrics.windowSize.height,
            alignment: .topLeading
        )
        .background(SettingsTheme.windowBackground.color)
        .clipShape(
            RoundedRectangle(
                cornerRadius: SettingsMetrics.windowCornerRadius,
                style: .continuous
            )
        )
        .overlay(
            RoundedRectangle(
                cornerRadius: SettingsMetrics.windowCornerRadius,
                style: .continuous
            )
            .strokeBorder(SettingsTheme.windowBorder.color, lineWidth: 1)
        )
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: .minkShowExtensions)) { _ in
            navigation.showExtensions()
        }
        .alert(resetAlertTitle, isPresented: $showsResetConfirmation) {
            Button("Cancel", role: .cancel) {
                resetTarget = nil
            }
            Button("Reset", role: .destructive) {
                let target = resetTarget ?? navigation.selectedCategory
                resetTarget = nil
                performReset(for: target)
            }
        } message: {
            Text(resetAlertMessage)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ZStack(alignment: .topLeading) {
            SettingsTheme.sidebarBackground.color
                .frame(
                    width: SettingsMetrics.sidebarWidth,
                    height: SettingsMetrics.windowSize.height
                )

            if showsTrafficLights {
                trafficLights
            }

            Text("Settings")
                .font(MinkTypography.font(size: 15, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.sidebarPrimaryText.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("settings.header")
                .settingsPlaced(x: 95, y: 16)

            searchField
                .settingsPlaced(x: 13, y: 56, width: 222, height: 29)

            ForEach(SettingsCategoryGroup.allCases, id: \.rawValue) { group in
                Text(group.rawValue)
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(SettingsTheme.sidebarSecondaryText.color)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(group.rawValue)
                    .settingsPlaced(x: 20, y: headingY(for: group))

                ForEach(Array(group.categories.enumerated()), id: \.element) { index, category in
                    sidebarRow(category)
                        .settingsPlaced(
                            x: SettingsMetrics.sidebarRowInset,
                            y: firstRowY(for: group)
                                + CGFloat(index) * SettingsMetrics.sidebarRowStep,
                            width: SettingsMetrics.sidebarRowWidth,
                            height: SettingsMetrics.sidebarRowHeight
                        )
                }
            }

            Rectangle()
                .fill(SettingsTheme.utilityDivider.color)
                .frame(width: 220, height: 1)
                .accessibilityHidden(true)
                .settingsPlaced(x: 14, y: 756)

            settingsJSONRow
                .settingsPlaced(
                    x: SettingsMetrics.sidebarRowInset,
                    y: 765,
                    width: SettingsMetrics.sidebarRowWidth,
                    height: 31
                )

            Rectangle()
                .fill(SettingsTheme.sidebarEdge.color)
                .frame(width: 1, height: SettingsMetrics.windowSize.height)
                .accessibilityHidden(true)
                .settingsPlaced(x: 247, y: 0)
        }
        .frame(
            width: SettingsMetrics.sidebarWidth,
            height: SettingsMetrics.windowSize.height,
            alignment: .topLeading
        )
    }

    private var trafficLights: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(MinkPalette.windowControlClose.color)
                .settingsPlaced(x: 17, y: 20, width: 12, height: 12)
            Circle()
                .fill(MinkPalette.windowControlMinimize.color)
                .settingsPlaced(x: 37, y: 20, width: 12, height: 12)
            Circle()
                .fill(MinkPalette.windowControlZoom.color)
                .settingsPlaced(x: 57, y: 20, width: 12, height: 12)
        }
        .accessibilityHidden(true)
    }

    private var searchField: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(SettingsTheme.searchFieldBackground.color)
            MinkIcon(.search, size: 15, tint: SettingsTheme.chromeIcon.color)
                .settingsPlaced(x: 9, y: 7, width: 15, height: 15)
            Text("Search settings")
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.chromeIcon.color)
                .lineLimit(1)
                .fixedSize()
                .settingsPlaced(x: 32, y: 6)
            Text("⌘F")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.chromeIcon.color)
                .lineLimit(1)
                .fixedSize()
                .settingsPlaced(x: 192, y: 7)
        }
        .frame(width: 222, height: 29)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Search settings")
        .accessibilityIdentifier("settings.search")
    }

    private func sidebarRow(_ category: SettingsCategory) -> some View {
        let isSelected = navigation.selectedCategory == category
        let iconColor: Color = isSelected
            ? SettingsTheme.sidebarIconSelected.color
            : (category == .nuget
                ? SettingsTheme.sidebarIconPurple.color
                : SettingsTheme.sidebarIcon.color)
        return ZStack(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(SettingsTheme.sidebarSelection.color)
                    .accessibilityHidden(true)
            }
            Button {
                navigation.select(category)
            } label: {
                HStack(spacing: 11) {
                    MinkIcon(category.icon, size: 17, tint: iconColor)
                        .frame(width: 17, height: 17)
                    Text(category.title)
                        .font(MinkTypography.font(
                            size: 13,
                            weight: isSelected ? .semibold : .regular,
                            family: .ui
                        ))
                        .foregroundStyle(SettingsTheme.sidebarPrimaryText.color)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(
                    width: SettingsMetrics.sidebarRowWidth,
                    height: SettingsMetrics.sidebarRowHeight,
                    alignment: .leading
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(category.title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("settings.category.\(category.rawValue)")
        }
        .frame(
            width: SettingsMetrics.sidebarRowWidth,
            height: SettingsMetrics.sidebarRowHeight
        )
    }

    private var settingsJSONRow: some View {
        Button {
            onOpenSettingsJSON?()
        } label: {
            ZStack(alignment: .topLeading) {
                MinkIcon(.fileText, size: 16, tint: SettingsTheme.chromeIcon.color)
                    .settingsPlaced(x: 11, y: 8, width: 16, height: 16)
                Text("Open Settings JSON")
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sidebarPrimaryText.color)
                    .lineLimit(1)
                    .fixedSize()
                    .settingsPlaced(x: 38, y: 8)
                MinkIcon(.arrowUpRight, size: 13, tint: SettingsTheme.chromeIcon.color)
                    .settingsPlaced(x: 201, y: 10, width: 13, height: 13)
            }
            .frame(width: SettingsMetrics.sidebarRowWidth, height: 31, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Settings JSON")
        .accessibilityIdentifier("settings.openJSON")
    }

    private func headingY(for group: SettingsCategoryGroup) -> CGFloat {
        switch group {
        case .application: return 103
        case .development: return 272
        case .modules: return 573
        }
    }

    private func firstRowY(for group: SettingsCategoryGroup) -> CGFloat {
        switch group {
        case .application: return 127
        case .development: return 296
        case .modules: return 597
        }
    }

    // MARK: - Main area

    private var mainArea: some View {
        ZStack(alignment: .topLeading) {
            SettingsTheme.titleBarBackground.color
                .frame(width: SettingsMetrics.contentWidth, height: SettingsMetrics.titleBarHeight)

            MinkIcon(.chevronLeft, size: 17, tint: SettingsTheme.chromeIcon.color)
                .accessibilityHidden(true)
                .settingsPlaced(x: 17, y: 19, width: 17, height: 17)
            MinkIcon(.chevronRight, size: 17, tint: SettingsTheme.chromeIconDisabled.color)
                .accessibilityHidden(true)
                .settingsPlaced(x: 45, y: 19, width: 17, height: 17)

            Text(navigation.selectedCategory.title)
                .font(MinkTypography.font(size: 17, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.chromePrimaryText.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(navigation.selectedCategory.title)
                .accessibilityIdentifier("settings.title")
                .settingsPlaced(x: 81, y: 16)

            MinkIcon(.ellipsis, size: 18, tint: SettingsTheme.chromeIcon.color)
                .accessibilityHidden(true)
                .settingsPlaced(x: 789, y: 18, width: 18, height: 18)

            Rectangle()
                .fill(SettingsTheme.titleSeparator.color)
                .frame(width: SettingsMetrics.contentWidth, height: 1)
                .accessibilityHidden(true)
                .settingsPlaced(x: 0, y: SettingsMetrics.titleBarHeight)

            contentArea
                .settingsPlaced(
                    x: 0,
                    y: SettingsMetrics.contentTop,
                    width: SettingsMetrics.contentWidth,
                    height: SettingsMetrics.contentHeight
                )

            footer
                .settingsPlaced(x: 0, y: SettingsMetrics.footerDividerY)
        }
        .frame(
            width: SettingsMetrics.contentWidth,
            height: SettingsMetrics.windowSize.height,
            alignment: .topLeading
        )
        .settingsPlaced(x: SettingsMetrics.sidebarWidth, y: 0)
    }

    @ViewBuilder
    private var contentArea: some View {
        switch navigation.selectedCategory {
        case .extensions:
            ExtensionsSettingsView(
                plugins: plugins,
                availability: availability,
                restartRoslyn: onRestartServer
            )
        case .workspaceTrust:
            WorkspaceTrustSettingsView()
        case .editor:
            EditorPreferencesContent(preferences: preferences)
        default:
            SettingsPlaceholderView(category: navigation.selectedCategory)
        }
    }

    private var footer: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(SettingsTheme.footerDivider.color)
                .frame(width: SettingsMetrics.contentWidth, height: 1)
                .accessibilityHidden(true)

            MinkIcon(.info, size: 15, tint: SettingsTheme.footerText.color)
                .accessibilityHidden(true)
                .settingsPlaced(x: 29, y: 19, width: 15, height: 15)

            Text(navigation.selectedCategory.footerScopeText)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.footerText.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(navigation.selectedCategory.footerScopeText)
                .settingsPlaced(x: 52, y: 18)

            if let actionTitle = navigation.selectedCategory.footerActionTitle {
                Button {
                    resetTarget = navigation.selectedCategory
                    showsResetConfirmation = true
                } label: {
                    Text(actionTitle)
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(SettingsTheme.footerAction.color)
                        .lineLimit(1)
                        .frame(width: 186, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(actionTitle)
                .accessibilityIdentifier(
                    navigation.selectedCategory == .extensions
                        ? "settings.extensions.resetDefaults"
                        : "settings.editor.resetDefaults"
                )
                .settingsPlaced(x: 617, y: 18, width: 186, height: 16)
            }
        }
        .frame(width: SettingsMetrics.contentWidth, height: 52, alignment: .topLeading)
    }

    // MARK: - Reset confirmation

    private var resetAlertTitle: String {
        (resetTarget ?? navigation.selectedCategory) == .extensions
            ? "Reset Plugin Defaults?"
            : "Reset Editor Defaults?"
    }

    private var resetAlertMessage: String {
        (resetTarget ?? navigation.selectedCategory) == .extensions
            ? "C#, Razor and Markdown return to On; TypeScript returns to Off."
            : "All editor preferences return to their default values."
    }

    private func performReset(for category: SettingsCategory) {
        switch category {
        case .extensions:
            plugins.resetToDefaults()
        case .editor:
            for id in DesktopPreferenceID.allCases {
                preferences.resetToDefault(id)
            }
        default:
            break
        }
    }
}

// MARK: - Editor preferences (#35, #53)

@MainActor
private struct EditorPreferencesContent: View {
    let preferences: DesktopPreferencesStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MinkMetrics.spacingLG) {
                header
                if !preferences.issues.isEmpty {
                    invalidPreferencesBanner
                }
                preferencesGroup
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(
            width: SettingsMetrics.contentWidth,
            height: SettingsMetrics.contentHeight,
            alignment: .topLeading
        )
        .background(SettingsTheme.windowBackground.color)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Preferences")
                .font(MinkTypography.font(for: .homeTitle))
                .foregroundStyle(MinkPalette.homeTextPrimary.color)
                .accessibilityIdentifier("settings.preferences")
            Text("Personal choices saved for this user across projects.")
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
        }
    }

    private var preferencesGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: MinkMetrics.spacingSM) {
                Text("Appearance")
                    .font(MinkTypography.font(for: .sectionHeader))
                    .foregroundStyle(MinkPalette.homeTextSecondary.color)
                scopeBadge
                Spacer()
            }
            .padding(.horizontal, MinkMetrics.spacingMD)
            .padding(.bottom, 6)
            .accessibilityIdentifier("settings.preferences.group.appearance")

            VStack(spacing: 0) {
                PreferenceSliderRow(
                    id: .appZoomPercent,
                    helpText: "Scales the workbench interface without changing source text.",
                    value: Binding(
                        get: { Double(preferences.appZoomPercent) },
                        set: { newValue in
                            _ = preferences.setAppZoomPercent(Int(newValue.rounded()))
                        }
                    ),
                    range: zoomRange,
                    step: Double(WorkbenchViewModel.zoomStepPercent),
                    valueText: "\(preferences.appZoomPercent)%",
                    source: preferences.source(for: .appZoomPercent),
                    onReset: { preferences.resetToDefault(.appZoomPercent) }
                )
                rowDivider
                PreferenceSliderRow(
                    id: .editorZoomPercent,
                    helpText: "Scales source editors in every workspace.",
                    value: Binding(
                        get: { Double(preferences.editorZoomPercent) },
                        set: { newValue in
                            _ = preferences.setEditorZoomPercent(Int(newValue.rounded()))
                        }
                    ),
                    range: zoomRange,
                    step: Double(WorkbenchViewModel.zoomStepPercent),
                    valueText: "\(preferences.editorZoomPercent)%",
                    source: preferences.source(for: .editorZoomPercent),
                    onReset: { preferences.resetToDefault(.editorZoomPercent) }
                )
                rowDivider
                PreferenceSliderRow(
                    id: .sidebarWidth,
                    helpText: "Sets the navigator width in workspaces.",
                    value: Binding(
                        get: { preferences.sidebarWidth },
                        set: { newValue in
                            _ = preferences.setSidebarWidth(newValue.rounded())
                        }
                    ),
                    range: DesktopPreferenceDefaults.sidebarWidthRange,
                    step: 1,
                    valueText: "\(Int(preferences.sidebarWidth.rounded())) pt",
                    source: preferences.source(for: .sidebarWidth),
                    onReset: { preferences.resetToDefault(.sidebarWidth) }
                )
                // #53: Display-only editor options.
                rowDivider
                PreferenceToggleRow(
                    id: .editorSoftWrap,
                    helpText: "Wraps long source lines at the editor width without inserting line breaks.",
                    isOn: Binding(
                        get: { preferences.editorSoftWrap },
                        set: { _ = preferences.setEditorSoftWrap($0) }
                    ),
                    source: preferences.source(for: .editorSoftWrap),
                    onReset: { preferences.resetToDefault(.editorSoftWrap) }
                )
                rowDivider
                PreferenceToggleRow(
                    id: .editorShowWhitespace,
                    helpText: "Shows dots for spaces and arrows for tabs without changing the source text.",
                    isOn: Binding(
                        get: { preferences.editorShowWhitespace },
                        set: { _ = preferences.setEditorShowWhitespace($0) }
                    ),
                    source: preferences.source(for: .editorShowWhitespace),
                    onReset: { preferences.resetToDefault(.editorShowWhitespace) }
                )
            }
            .background(
                RoundedRectangle(
                    cornerRadius: MinkMetrics.controlCornerRadius,
                    style: .continuous
                )
                .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: MinkMetrics.controlCornerRadius,
                    style: .continuous
                )
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
        }
    }

    private var scopeBadge: some View {
        Text("User")
            .font(MinkTypography.font(for: .badge))
            .foregroundStyle(MinkPalette.link.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(
                    cornerRadius: MinkMetrics.badgeCornerRadius,
                    style: .continuous
                )
                .fill(MinkPalette.homeSelectedRow.color)
            )
            .accessibilityLabel("User scope")
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(height: MinkMetrics.hairlineThickness)
            .padding(.leading, MinkMetrics.spacingMD)
            .accessibilityHidden(true)
    }

    private var zoomRange: ClosedRange<Double> {
        Double(DesktopPreferenceDefaults.zoomRange.lowerBound)...Double(DesktopPreferenceDefaults.zoomRange.upperBound)
    }

    private var invalidPreferencesBanner: some View {
        VStack(alignment: .leading, spacing: MinkMetrics.spacingSM) {
            HStack(spacing: MinkMetrics.spacingSM) {
                MinkIcon(.triangleAlert, size: 16, tint: MinkPalette.warn.color)
                    .accessibilityHidden(true)
                Text(preferences.warningTitle)
                    .font(MinkTypography.font(for: .groupHeading))
                    .foregroundStyle(MinkPalette.homeTextPrimary.color)
                    .accessibilityIdentifier("settings.preferences.warning.title")
            }
            ForEach(preferences.issues) { issue in
                Text(issue.message)
                    .font(MinkTypography.font(for: .body))
                    .foregroundStyle(MinkPalette.homeTextSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.preferences.issue.\(issue.preference.rawValue)")
            }
            HStack {
                Spacer()
                Button("Use Defaults") {
                    preferences.repairInvalidPreferences()
                }
                .accessibilityIdentifier("settings.preferences.repair")
            }
        }
        .padding(MinkMetrics.spacingMD)
        .background(
            RoundedRectangle(
                cornerRadius: MinkMetrics.controlCornerRadius,
                style: .continuous
            )
            .fill(MinkPalette.homeMissingCardFill.color)
        )
        .overlay(
            RoundedRectangle(
                cornerRadius: MinkMetrics.controlCornerRadius,
                style: .continuous
            )
            .strokeBorder(MinkPalette.homeMissingCardBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(preferences.warningTitle). \(preferences.warningMessage ?? "")")
        .accessibilityIdentifier("settings.preferences.warning")
    }
}

@MainActor
private struct SettingsPlaceholderView: View {
    let category: SettingsCategory

    var body: some View {
        VStack(alignment: .leading, spacing: MinkMetrics.spacingSM) {
            Text(category.title)
                .font(MinkTypography.font(size: 16, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
            Text("\(category.title) settings aren’t available yet.")
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
        }
        .padding(28)
        .frame(
            width: SettingsMetrics.contentWidth,
            height: SettingsMetrics.contentHeight,
            alignment: .topLeading
        )
        .background(SettingsTheme.windowBackground.color)
        .accessibilityIdentifier("settings.placeholder.\(category.rawValue)")
    }
}

// #53: Boolean preference row matching the slider row's layout and metadata.
@MainActor
private struct PreferenceToggleRow: View {
    let id: DesktopPreferenceID
    let helpText: String
    let isOn: Binding<Bool>
    let source: DesktopPreferenceSource
    let onReset: () -> Void

    private var valueText: String {
        isOn.wrappedValue ? "On" : "Off"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: MinkMetrics.spacingSM) {
                Toggle(isOn: isOn) {
                    Text(id.displayName)
                        .font(MinkTypography.font(for: .rowTitle))
                        .foregroundStyle(MinkPalette.homeTextPrimary.color)
                }
                .toggleStyle(.switch)
                .accessibilityLabel(id.displayName)
                .accessibilityIdentifier("settings.preferences.\(id.rawValue).toggle")
                Spacer(minLength: MinkMetrics.spacingSM)
                Text(valueText)
                    .font(MinkTypography.font(for: .control))
                    .foregroundStyle(MinkPalette.homeTextPrimary.color)
                    .accessibilityIdentifier("settings.preferences.\(id.rawValue).value")
                Button("Reset", action: onReset)
                    .controlSize(.small)
                    .disabled(source == .absent)
                    .accessibilityLabel("Reset \(id.displayName)")
                    .accessibilityIdentifier("settings.preferences.\(id.rawValue).reset")
            }
            Text("\(helpText) \(source.displayName).")
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.preferences.\(id.rawValue).source")
        }
        .padding(.horizontal, MinkMetrics.spacingMD)
        .padding(.vertical, MinkMetrics.spacingSM)
        .frame(minHeight: MinkMetrics.settingsRowWithHelpHeight, alignment: .leading)
    }
}

@MainActor
private struct PreferenceSliderRow: View {
    let id: DesktopPreferenceID
    let helpText: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String
    let source: DesktopPreferenceSource
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: MinkMetrics.spacingSM) {
                Text(id.displayName)
                    .font(MinkTypography.font(for: .rowTitle))
                    .foregroundStyle(MinkPalette.homeTextPrimary.color)
                Spacer(minLength: MinkMetrics.spacingSM)
                Text(valueText)
                    .font(MinkTypography.font(for: .control))
                    .monospacedDigit()
                    .foregroundStyle(MinkPalette.homeTextPrimary.color)
                    .accessibilityIdentifier("settings.preferences.\(id.rawValue).value")
                Button("Reset", action: onReset)
                    .controlSize(.small)
                    .disabled(source == .absent)
                    .accessibilityLabel("Reset \(id.displayName)")
                    .accessibilityIdentifier("settings.preferences.\(id.rawValue).reset")
            }
            Slider(value: value, in: range, step: step) {
                Text(id.displayName)
            }
            .labelsHidden()
            .accessibilityLabel(id.displayName)
            .accessibilityValue(Text(valueText))
            .accessibilityIdentifier("settings.preferences.\(id.rawValue).slider")
            Text("\(helpText) \(source.displayName).")
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.preferences.\(id.rawValue).source")
        }
        .padding(.horizontal, MinkMetrics.spacingMD)
        .padding(.vertical, MinkMetrics.spacingSM)
        .frame(minHeight: MinkMetrics.settingsRowWithHelpHeight, alignment: .leading)
    }
}
