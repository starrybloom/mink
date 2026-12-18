import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Simple native settings for personal preferences that already exist in the
/// workbench model (#35). All choices are stored per user and apply across
/// projects.
@MainActor
public struct PreferencesSettingsView: View {
    public let preferences: DesktopPreferencesStore

    public init(preferences: DesktopPreferencesStore) {
        self.preferences = preferences
    }

    public var body: some View {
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
        .background(MinkPalette.homeWindowBackground.color)
        .accessibilityIdentifier("settings.preferences")
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Preferences")
                .font(MinkTypography.font(for: .homeTitle))
                .foregroundStyle(MinkPalette.homeTextPrimary.color)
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
