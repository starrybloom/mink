import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Settings → Debugger panel matching Pencil `u13EG` / `mRF3l` and
/// `TestingSettingsView` / `SettingsTheme` conventions (#116, #250, #259, #490).
@MainActor
public struct DebuggerSettingsView: View {
    public let preferences: DesktopPreferencesStore
    public let adapterResolution: DebugAdapterResolution?
    @FocusState private var isRetryFocused: Bool
    @State private var isCheckingAdapter = false
    public let onRetryAdapterCheck: (() async -> Void)?

    @State private var snapshotLimitDraft: String = ""
    @State private var snapshotLimitError: String?

    private static let debuggerPreferenceIDs: [DesktopPreferenceID] = [
        .debuggerJustMyCode,
        .debuggerStepOverPropertiesAndOperators,
        .debuggerHotReloadOnFileSave,
        .debuggerDiagnosticToolsEnabled,
        .debuggerAutoEvaluatePinnedValues,
        .debuggerHistoricalSnapshotLimit,
    ]

    public init(
        preferences: DesktopPreferencesStore,
        adapterResolution: DebugAdapterResolution? = nil,
        onRetryAdapterCheck: (() async -> Void)? = nil
    ) {
        self.preferences = preferences
        self.adapterResolution = adapterResolution
        self.onRetryAdapterCheck = onRetryAdapterCheck
        self._snapshotLimitDraft = State(initialValue: "\(preferences.debuggerHistoricalSnapshotLimit)")
    }

    private var debuggerIssues: [DesktopPreferenceIssue] {
        preferences.issues.filter { Self.debuggerPreferenceIDs.contains($0.preference) }
    }

    private var hasAnySavedDebuggerPreference: Bool {
        Self.debuggerPreferenceIDs.contains { preferences.source(for: $0) != .absent }
    }

    public func resetDebuggerDefaults() {
        for id in Self.debuggerPreferenceIDs {
            preferences.resetToDefault(id)
        }
        snapshotLimitDraft = "\(preferences.debuggerHistoricalSnapshotLimit)"
        snapshotLimitError = nil
    }

    public var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !debuggerIssues.isEmpty {
                    invalidPreferencesBanner
                }
                managedDebuggingCard
                hotReloadAndDiagnosticsCard
                historicalSnapshotsCard
                adapterStatusCard
                footerActions
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(width: SettingsMetrics.contentWidth, alignment: .topLeading)
        }
        .frame(
            width: SettingsMetrics.contentWidth,
            alignment: .topLeading
        )
        .background(SettingsTheme.windowBackground.color)
        .onChange(of: preferences.debuggerHistoricalSnapshotLimit) { _, newValue in
            snapshotLimitDraft = "\(newValue)"
            snapshotLimitError = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debugger settings")
        .accessibilityIdentifier("settings.debugger.panel")
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Managed debugging & Hot Reload")
                .font(MinkTypography.font(size: 18, weight: .bold, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("settings.debugger.title")

            Text("Configure .NET stepping, Hot Reload on save, Diagnostic Tools, historical snapshot retention, and inspect netcoredbg status.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.debugger.description")
        }
    }

    // MARK: - Invalid Preferences Banner

    private var invalidPreferencesBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                MinkIcon(.triangleAlert, size: 15, appliesBakedRotation: false, tint: SettingsTheme.warn.color)
                    .accessibilityHidden(true)
                Text(preferences.warningTitle)
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(SettingsTheme.ink.color)
            }
            ForEach(debuggerIssues) { issue in
                Text(issue.message)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
            }
            HStack {
                Spacer()
                Button("Use Defaults") {
                    for issue in debuggerIssues {
                        preferences.repairInvalidPreference(issue.preference)
                    }
                }
                .accessibilityIdentifier("settings.debugger.repair")
            }
        }
        .padding(14)
        .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
        .background(MinkPalette.homeMissingCardFill.color)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(MinkPalette.homeMissingCardBorder.color, lineWidth: 1)
        )
    }

    // MARK: - Card 1: Managed Debugging

    private var managedDebuggingCard: some View {
        settingsCard(title: "Stepping & user code") {
            toggleSettingRow(
                id: .debuggerJustMyCode,
                title: "Just My Code",
                description: "Step through and display only user code by default, collapsing external framework frames in the Call Stack.",
                identifierPrefix: "settings.debugger.justMyCode",
                isOn: Binding(
                    get: { preferences.debuggerJustMyCode },
                    set: { _ = preferences.setDebuggerJustMyCode($0) }
                )
            )

            cardDivider

            toggleSettingRow(
                id: .debuggerStepOverPropertiesAndOperators,
                title: "Step over properties and operators",
                description: "Request step filtering. netcoredbg support is best effort; some properties or operators may still be stepped into.",
                identifierPrefix: "settings.debugger.stepOverProperties",
                isOn: Binding(
                    get: { preferences.debuggerStepOverPropertiesAndOperators },
                    set: { _ = preferences.setDebuggerStepOverPropertiesAndOperators($0) }
                )
            )

            cardDivider

            toggleSettingRow(
                id: .debuggerAutoEvaluatePinnedValues,
                title: "Auto-evaluate pinned DataTips",
                description: "Automatically evaluate pinned values at each paused stop. Turn off to send no pinned expressions to the debugger until you explicitly refresh them.",
                identifierPrefix: "settings.debugger.autoEvaluatePinnedValues",
                isOn: Binding(
                    get: { preferences.debuggerAutoEvaluatePinnedValues },
                    set: { _ = preferences.setDebuggerAutoEvaluatePinnedValues($0) }
                )
            )
        }
    }

    // MARK: - Card 2: Hot Reload & Diagnostics

    private var hotReloadAndDiagnosticsCard: some View {
        settingsCard(title: "Hot Reload & diagnostics") {
            toggleSettingRow(
                id: .debuggerHotReloadOnFileSave,
                title: "Hot Reload on File Save",
                description: "Automatically apply supported C# code edits to the running debug session whenever you save a file.",
                identifierPrefix: "settings.debugger.hotReloadOnSave",
                isOn: Binding(
                    get: { preferences.debuggerHotReloadOnFileSave },
                    set: { _ = preferences.setDebuggerHotReloadOnFileSave($0) }
                )
            )

            cardDivider

            toggleSettingRow(
                id: .debuggerDiagnosticToolsEnabled,
                title: "Enable Diagnostic Tools",
                description: "Collect Events timeline, CPU Usage profiling, and Memory Usage snapshots while debugging.",
                identifierPrefix: "settings.debugger.diagnosticTools",
                isOn: Binding(
                    get: { preferences.debuggerDiagnosticToolsEnabled },
                    set: { _ = preferences.setDebuggerDiagnosticToolsEnabled($0) }
                )
            )
        }
    }

    // MARK: - Card 3: Historical Snapshots

    private var historicalSnapshotsCard: some View {
        let range = DesktopPreferenceDefaults.debuggerHistoricalSnapshotLimitRange
        let source = preferences.source(for: .debuggerHistoricalSnapshotLimit)

        return settingsCard(title: "Historical snapshots") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Historical Snapshot Limit")
                                .font(MinkTypography.font(size: 13.5, weight: .semibold, family: .ui))
                                .foregroundStyle(SettingsTheme.ink.color)
                            provenanceBadge(source: source, identifier: "settings.debugger.historicalLimit.source")
                        }
                        Text("Maximum stop snapshots kept per debug session for Step Backward and Step Forward (\(range.lowerBound)–\(range.upperBound), default \(DesktopPreferenceDefaults.defaultDebuggerHistoricalSnapshotLimit)).")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(SettingsTheme.sub.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        TextField("", text: $snapshotLimitDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(MinkTypography.font(size: 12.5, weight: .medium, family: .monospaced))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .onSubmit(commitSnapshotLimitDraft)
                            .accessibilityLabel("Historical Snapshot Limit value")
                            .accessibilityIdentifier("settings.debugger.historicalLimit.field")

                        Stepper(
                            "",
                            value: Binding(
                                get: { preferences.debuggerHistoricalSnapshotLimit },
                                set: { newValue in
                                    _ = preferences.setDebuggerHistoricalSnapshotLimit(newValue)
                                }
                            ),
                            in: range,
                            step: 8
                        )
                        .labelsHidden()
                        .accessibilityLabel("Historical Snapshot Limit")
                        .accessibilityValue("\(preferences.debuggerHistoricalSnapshotLimit)")
                        .accessibilityIdentifier("settings.debugger.historicalLimit.stepper")

                        Text("\(preferences.debuggerHistoricalSnapshotLimit)")
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .monospaced))
                            .foregroundStyle(SettingsTheme.ink.color)
                            .monospacedDigit()
                            .frame(minWidth: 28, alignment: .trailing)
                            .accessibilityIdentifier("settings.debugger.historicalLimit.value")
                    }
                }

                if let snapshotLimitError {
                    Text(snapshotLimitError)
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.fail.color)
                        .accessibilityIdentifier("settings.debugger.historicalLimit.error")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
        }
    }

    private func commitSnapshotLimitDraft() {
        let trimmed = snapshotLimitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = DesktopPreferenceDefaults.debuggerHistoricalSnapshotLimitRange
        guard let parsed = Int(trimmed), range.contains(parsed) else {
            snapshotLimitError = "Enter a whole number between \(range.lowerBound) and \(range.upperBound)."
            snapshotLimitDraft = "\(preferences.debuggerHistoricalSnapshotLimit)"
            return
        }
        snapshotLimitError = nil
        _ = preferences.setDebuggerHistoricalSnapshotLimit(parsed)
    }

    // MARK: - Card 4: Bundled Debugger Status (`netcoredbg`)

    private var adapterStatusCard: some View {
        let isAvailable = adapterResolution?.available == true
        let statusTint: Color = adapterResolution == nil
            ? SettingsTheme.sub.color
            : (isAvailable ? SettingsTheme.pass.color : SettingsTheme.warn.color)
        let statusText: String = {
            guard let resolution = adapterResolution else { return "Not checked" }
            return DebugAdapterRecovery.status(resolution)
        }()
        let statusIcon: MinkIconName = adapterResolution == nil
            ? .info
            : (isAvailable ? .circleCheck : .triangleAlert)

        return settingsCard(title: "Managed debugger adapter (netcoredbg)") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    HStack(spacing: 5) {
                        MinkIcon(statusIcon, size: 12.5, appliesBakedRotation: false, tint: statusTint)
                            .accessibilityHidden(true)
                        Text(statusText)
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .foregroundStyle(statusTint)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(statusTint.opacity(0.15))
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Debugger adapter status: \(statusText)")
                    .accessibilityIdentifier("settings.debugger.adapterStatus.badge")

                    Text(adapterResolution?.message.isEmpty == false
                        ? adapterResolution!.message
                        : "Start a debug session or run a check to verify netcoredbg availability.")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(SettingsTheme.sub.color)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    if let onRetryAdapterCheck {
                        Button {
                            Task {
                                isCheckingAdapter = true
                                defer { isCheckingAdapter = false }
                                await onRetryAdapterCheck()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                MinkIcon(.refreshCw, size: 11.5, appliesBakedRotation: false, tint: SettingsTheme.ink.color)
                                    .accessibilityHidden(true)
                                Text(isCheckingAdapter ? "Checking…" : "Retry Check")
                                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                                    .foregroundStyle(SettingsTheme.ink.color)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MinkPalette.dialogButtonFill.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isCheckingAdapter)
                        .help(DebugAdapterRecovery.retryHelp)
                        .accessibilityLabel("Retry Check")
                        .accessibilityValue(isCheckingAdapter ? "Checking" : statusText)
                        .accessibilityIdentifier("settings.debugger.adapterStatus.retry")
                        .focused($isRetryFocused)
                        .minkFocusRing(isFocused: isRetryFocused)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                if adapterResolution?.available != true {
                    Text(DebugAdapterRecovery.guidance)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(SettingsTheme.sub.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                }
                Text(DebugAdapterRecovery.retryHelp)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)

                cardDivider
                detailRow(label: "Source", value: adapterResolution?.source ?? "Not checked")

                cardDivider
                detailRow(label: "Version", value: adapterResolution?.version ?? "—")

                cardDivider
                detailRow(
                    label: "Executable",
                    value: adapterResolution?.programPath ?? "Not located",
                    monospaced: adapterResolution?.programPath != nil
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.debugger.adapterStatus")
        }
    }

    // MARK: - Footer Actions

    private var footerActions: some View {
        HStack(spacing: 10) {
            MinkIcon(.info, size: 14, appliesBakedRotation: false, tint: SettingsTheme.link.color)
                .accessibilityHidden(true)
            Text("Debugger settings apply across solutions unless overridden by a launch profile.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(SettingsTheme.sub.color)
            Spacer(minLength: 8)
            Button {
                resetDebuggerDefaults()
            } label: {
                Text("Reset Debugger Defaults")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(hasAnySavedDebuggerPreference ? SettingsTheme.footerAction.color : SettingsTheme.sub.color)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(SettingsTheme.cardSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!hasAnySavedDebuggerPreference)
            .opacity(hasAnySavedDebuggerPreference ? 1 : 0.55)
            .help("Restore all debugger settings to their documented defaults")
            .accessibilityLabel("Reset Debugger Defaults")
            .accessibilityIdentifier("settings.debugger.resetDefaults")
        }
        .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
    }

    // MARK: - Shared Card & Row Helpers

    private func settingsCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 8)

            content()
        }
        .frame(width: SettingsMetrics.pluginCardWidth, alignment: .leading)
        .background(SettingsTheme.cardSurface.color)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(SettingsTheme.line.color, lineWidth: 1)
        )
    }

    private func toggleSettingRow(
        id: DesktopPreferenceID,
        title: String,
        description: String,
        identifierPrefix: String,
        isOn: Binding<Bool>
    ) -> some View {
        let source = preferences.source(for: id)
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(MinkTypography.font(size: 13.5, weight: .semibold, family: .ui))
                        .foregroundStyle(SettingsTheme.ink.color)
                    provenanceBadge(source: source, identifier: "\(identifierPrefix).source")
                }
                Text(description)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(SettingsTheme.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(identifierPrefix).description")
            }

            Spacer(minLength: 12)

            Toggle(isOn: isOn) {
                Text(title)
            }
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue(isOn.wrappedValue ? "On" : "Off")
            .accessibilityIdentifier("\(identifierPrefix).toggle")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func provenanceBadge(source: DesktopPreferenceSource, identifier: String) -> some View {
        let isSaved = source == .explicit
        let tint: Color = switch source {
        case .absent: SettingsTheme.sub.color
        case .explicit: SettingsTheme.link.color
        case .invalidFallback: SettingsTheme.warn.color
        }
        return Text(source.displayName)
            .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isSaved ? SettingsTheme.selection.color : tint.opacity(0.12))
            )
            .accessibilityLabel(source.displayName)
            .accessibilityIdentifier(identifier)
    }

    private func detailRow(label: String, value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(MinkTypography.font(size: 12.5, weight: .medium, family: .ui))
                .foregroundStyle(SettingsTheme.ink.color)
                .frame(width: 140, alignment: .leading)
            Text(value)
                .font(MinkTypography.font(size: 12, weight: .regular, family: monospaced ? .monospaced : .ui))
                .foregroundStyle(SettingsTheme.sub.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(SettingsTheme.line.color)
            .frame(width: 744, height: 1)
            .padding(.horizontal, 16)
            .accessibilityHidden(true)
    }
}
