import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

/// Formatting and notification helpers shared by Test Explorer views.
public enum TestExplorerViewSupport {
    public static let showTestingSettingsNotification = Notification.Name("MinkShowTestingSettings")
    public static let showDotnetSettingsNotification = Notification.Name("MinkShowDotnetSettings")

    public static func postShowTestingSettings() {
        NotificationCenter.default.post(name: showTestingSettingsNotification, object: nil)
    }

    public static func postShowDotnetSettings() {
        NotificationCenter.default.post(name: showDotnetSettingsNotification, object: nil)
    }

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    public static func formatCount(_ count: Int) -> String {
        integerFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    public static func formatDuration(milliseconds: UInt64) -> String {
        if milliseconds < 1_000 {
            return "\(milliseconds) ms"
        }
        if milliseconds < 60_000 {
            let seconds = Double(milliseconds) / 1_000.0
            if milliseconds % 1_000 == 0 && milliseconds >= 10_000 {
                return "\(milliseconds / 1_000) sec"
            }
            return String(format: "%.1f sec", locale: Locale(identifier: "en_US_POSIX"), seconds)
        }
        let totalSeconds = milliseconds / 1_000
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return "\(minutes) min \(seconds) sec"
    }

    public static func formatRelativeTime(
        sinceMs timestampMs: UInt64,
        now: Date = Date()
    ) -> String {
        let nowMs = UInt64(max(0, now.timeIntervalSince1970 * 1_000))
        guard nowMs >= timestampMs else { return "just now" }
        let elapsedSeconds = (nowMs - timestampMs) / 1_000
        if elapsedSeconds < 60 {
            return "just now"
        }
        if elapsedSeconds < 3_600 {
            let mins = elapsedSeconds / 60
            return "\(mins) min ago"
        }
        if elapsedSeconds < 86_400 {
            let hours = elapsedSeconds / 3_600
            return "\(hours) \(hours == 1 ? "hour" : "hours") ago"
        }
        let days = elapsedSeconds / 86_400
        return "\(days) \(days == 1 ? "day" : "days") ago"
    }

    static var warningBannerFill: Color { MinkPalette.homeMissingCardFill.color }
    static var warningBannerBorder: Color { MinkPalette.homeMissingCardBorder.color }
    static var errorBannerFill: Color { MinkPalette.fail.color.opacity(0.14) }
    static var errorBannerBorder: Color { MinkPalette.fail.color.opacity(0.35) }
}

/// 444 pt right inspector for Test Explorer discovery, grouping/filtering,
/// group/single runs, live outcomes, rerun-failed, and declaration navigation
/// (Milestone 18, #107–#115, synced with Pencil Section 33).
@MainActor
public struct TestExplorerInspectorView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    private var controller: TestExplorerController {
        viewModel.testExplorerController
    }

    private var snapshot: TestDiscoverySnapshot {
        controller.discoverySnapshot
    }

    private var tree: TestExplorerTree {
        controller.tree
    }

    private var summary: TestExplorerSummary {
        tree.summary
    }

    private var isRestrictedWorkspace: Bool {
        !controller.isWorkspaceTrusted
    }

    private var isCachedUnverified: Bool {
        snapshot.isUnverifiedCache && !controller.effectiveTests.isEmpty
    }

    private var isStaleDiscovery: Bool {
        snapshot.state == .failedStale || (snapshot.isStale && snapshot.errorMessage != nil)
    }

    private var showsFullBodyMissingRuntime: Bool {
        snapshot.state == .missingRuntime && controller.effectiveTests.isEmpty
    }

    private var showsFullBodyNoTests: Bool {
        snapshot.state == .noTests && controller.effectiveTests.isEmpty
    }

    private var showsFullBodyFilterEmpty: Bool {
        tree.rows.isEmpty && summary.isFiltered
            && !controller.effectiveTests.isEmpty && !controller.isDiscovering
    }

    private var showsFullBodyIdleEmpty: Bool {
        tree.rows.isEmpty
            && !controller.isDiscovering
            && controller.effectiveTests.isEmpty
            && !showsFullBodyMissingRuntime
            && !showsFullBodyNoTests
    }

    private var showsFailureOrActiveFooter: Bool {
        if controller.isRunning { return true }
        guard controller.selectedTest != nil, let result = controller.selectedResult else {
            return false
        }
        return result.outcome == .failed || result.outcome == .skipped || result.hasOutput
    }

    private var workspaceDisplayLabel: String {
        let name = (viewModel.workspaceDisplayName ?? viewModel.workspaceTitle)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "this workspace" : name
    }

    private var targetMenuDescriptors: [DotnetTargetDescriptor] {
        if !controller.availableTargets.isEmpty {
            return controller.availableTargets
        }
        let effectiveTests = controller.effectiveTests
        var seen = Set<String>()
        var derived: [DotnetTargetDescriptor] = []
        for test in effectiveTests where seen.insert(test.projectPath).inserted {
            let name = test.projectName.isEmpty
                ? ((test.projectPath as NSString).lastPathComponent as NSString).deletingPathExtension
                : test.projectName
            let frameworks = Array(Set(
                effectiveTests.filter { $0.projectPath == test.projectPath }.map(\.framework)
            )).sorted()
            derived.append(
                DotnetTargetDescriptor(
                    id: test.projectPath,
                    name: name,
                    path: test.projectPath,
                    kind: .project,
                    frameworks: frameworks,
                    isTestProject: true
                )
            )
        }
        return derived.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedTargetLabel: String {
        guard let selectedTargetID = controller.selectedTargetID else {
            return "All targets"
        }
        if let descriptor = targetMenuDescriptors.first(where: { $0.id == selectedTargetID }) {
            return descriptor.name
        }
        let file = (selectedTargetID as NSString).lastPathComponent
        let stem = (file as NSString).deletingPathExtension
        return stem.isEmpty ? "All targets" : stem
    }

    public var body: some View {
        let _ = controller.stateRevision
        VStack(spacing: 0) {
            headerBar
            hairline
            searchAndActionControls
            contextualTopBanners
            summaryStrip
            contextualPostSummaryBanners
            if !showsFullBodyMissingRuntime && !showsFullBodyNoTests {
                hairline
                groupHeaderBar
            }
            hairline
            mainContentArea
            contextualFooterNotices
            if showsFailureOrActiveFooter {
                hairline
                TestExplorerFailureDetailView(viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.bar.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tests")
        .accessibilityIdentifier("workbench.tests.inspector")
    }

    private var hairline: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    // MARK: - Header (44 pt)

    private var headerBar: some View {
        HStack(spacing: 4) {
            Text("Tests")
                .font(MinkTypography.font(size: 15, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("workbench.tests.title")

            Spacer(minLength: 4)

            headerIconButton(
                icon: .refreshCw,
                label: "Discover tests",
                identifier: "workbench.tests.refresh",
                disabled: controller.isDiscovering
            ) {
                controller.discoverTests(isAutomatic: false)
            }

            headerIconButton(
                icon: .unfoldVertical,
                label: "Expand all",
                identifier: "workbench.tests.header.expandAll",
                disabled: controller.effectiveTests.isEmpty
            ) {
                controller.expandAll()
            }

            headerIconButton(
                icon: .chevronsDownUp,
                label: "Collapse all",
                identifier: "workbench.tests.header.collapseAll",
                disabled: controller.effectiveTests.isEmpty
            ) {
                controller.collapseAll()
            }

            headerIconButton(
                icon: .settings,
                label: "Testing Settings",
                identifier: "workbench.tests.settings"
            ) {
                TestExplorerViewSupport.postShowTestingSettings()
            }

            headerIconButton(
                icon: .minus,
                label: "Hide Tests",
                identifier: "workbench.tests.hide"
            ) {
                viewModel.toggleInspector()
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 44)
    }

    private func headerIconButton(
        icon: MinkIconName,
        label: String,
        identifier: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkIcon(
                icon,
                size: 15,
                appliesBakedRotation: false,
                tint: disabled ? MinkPalette.sub.color.opacity(0.45) : MinkPalette.sub.color
            )
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Search & Actions

    private var searchAndActionControls: some View {
        VStack(spacing: 8) {
            searchField
            actionBar
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var searchField: some View {
        let placeholder = (isRestrictedWorkspace || isCachedUnverified)
            ? "Search cached tests"
            : "Search tests, classes or traits"
        let queryBinding = Binding(
            get: { controller.searchQuery },
            set: { controller.searchQuery = $0 }
        )

        return HStack(spacing: 6) {
            MinkIcon(.search, size: 14, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)

            TextField(
                "",
                text: queryBinding,
                prompt: Text(placeholder)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            )
            .textFieldStyle(.plain)
            .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
            .foregroundStyle(MinkPalette.ink.color)
            .accessibilityLabel(placeholder)
            .accessibilityIdentifier("workbench.tests.search")

            if !controller.searchQuery.isEmpty {
                Button {
                    controller.clearSearch()
                } label: {
                    MinkIcon(.x, size: 13, tint: MinkPalette.sub.color)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear filter")
                .accessibilityLabel("Clear filter")
                .accessibilityIdentifier("workbench.tests.search.clear")
            }

            Menu {
                Section("Group by") {
                    ForEach(TestGroupingMode.allCases) { mode in
                        Button {
                            controller.groupingMode = mode
                        } label: {
                            HStack {
                                Text(mode.title)
                                if controller.groupingMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                if !controller.searchQuery.isEmpty || !controller.activeOutcomeFilters.isEmpty {
                    Divider()
                    Button("Clear Filter") {
                        controller.clearAllFilters()
                    }
                }
            } label: {
                MinkIcon(
                    .listFilter,
                    size: 15,
                    tint: summary.isFiltered ? MinkPalette.link.color : MinkPalette.sub.color
                )
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filter and grouping options")
            .accessibilityLabel("Filter and grouping options")
            .accessibilityIdentifier("workbench.tests.filterMenu")
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.canvas.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    private var canRunAll: Bool {
        !controller.effectiveTests.isEmpty
            && snapshot.state != .missingRuntime
            && !controller.isDiscovering
    }

    private var rerunFailedLabel: String {
        let count = controller.failedTestsInScope.count
        if count > 0 {
            return "Rerun failed (\(count))"
        }
        if showsFullBodyNoTests || showsFullBodyMissingRuntime || showsFullBodyFilterEmpty || isCachedUnverified {
            return "Rerun failed"
        }
        return "Rerun failed (0)"
    }

    private var canRunNotRun: Bool {
        canRunAll && summary.totalNotRunCount > 0
    }

    private var moreRunActionsMenu: some View {
        Menu {
            Button("Run All Tests") {
                controller.runAllTests()
            }
            .disabled(!canRunAll)

            Button("Rerun Failed Tests") {
                controller.rerunFailedTests()
            }
            .disabled(!controller.canRerunFailed)

            Button("Run Not Run Tests") {
                controller.rerunNotRunTests()
            }
            .disabled(!canRunNotRun)

            Button("Repeat Last Run") {
                controller.repeatLastRun()
            }
            .disabled(!controller.canRepeatLastRun)

            Divider()

            Button {
                viewModel.setTestingRunTestsAfterBuild(!viewModel.testingRunTestsAfterBuild)
            } label: {
                HStack {
                    Text("Run Tests After Build")
                    if viewModel.testingRunTestsAfterBuild {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            MinkIcon(.ellipsis, size: 13, tint: MinkPalette.sub.color)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.canvas.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More run actions")
        .accessibilityLabel("More run actions")
        .accessibilityIdentifier("workbench.tests.runMenu")
    }

    private var actionBar: some View {
        HStack(spacing: 6) {
            Button {
                controller.runAllTests()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(
                        .play,
                        size: 12,
                        tint: canRunAll ? MinkPalette.ink.color : MinkPalette.sub.color
                    )
                    Text("Run all")
                        .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                        .foregroundStyle(canRunAll ? MinkPalette.ink.color : MinkPalette.sub.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.canvas.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canRunAll)
            .accessibilityLabel("Run all")
            .accessibilityIdentifier("workbench.tests.runAll")

            if controller.isRunning {
                Button {
                    controller.cancelActiveRun()
                } label: {
                    HStack(spacing: 5) {
                        MinkIcon(.square, size: 11, tint: MinkPalette.canvas.color)
                        Text("Cancel")
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.canvas.color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.link.color)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("workbench.tests.cancelRun")
            } else {
                Button {
                    controller.rerunFailedTests()
                } label: {
                    HStack(spacing: 5) {
                        MinkIcon(
                            .rotateCcw,
                            size: 12,
                            tint: controller.canRerunFailed ? MinkPalette.ink.color : MinkPalette.sub.color
                        )
                        Text(rerunFailedLabel)
                            .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                            .foregroundStyle(
                                controller.canRerunFailed ? MinkPalette.ink.color : MinkPalette.sub.color
                            )
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.canvas.color.opacity(controller.canRerunFailed ? 1 : 0.6))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!controller.canRerunFailed)
                .help(
                    controller.canRerunFailed
                        ? "Rerun failed tests in the current scope"
                        : "No failed tests to rerun in this scope"
                )
                .accessibilityLabel(rerunFailedLabel)
                .accessibilityIdentifier("workbench.tests.rerunFailed")
            }

            moreRunActionsMenu

            Spacer(minLength: 4)

            targetPickerMenu
        }
    }

    private var targetPickerMenu: some View {
        Menu {
            Button {
                controller.selectedTargetID = nil
            } label: {
                HStack {
                    Text("All targets")
                    if controller.selectedTargetID == nil {
                        Image(systemName: "checkmark")
                    }
                }
            }

            if !targetMenuDescriptors.isEmpty {
                Divider()
                ForEach(targetMenuDescriptors) { target in
                    Button {
                        controller.selectedTargetID = target.id
                    } label: {
                        HStack {
                            Text(target.name)
                            if controller.selectedTargetID == target.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selectedTargetLabel)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                MinkIcon(.chevronDown, size: 12, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.canvas.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("Target scope: \(selectedTargetLabel)")
        .accessibilityIdentifier("workbench.tests.targetPicker")
    }

    // MARK: - Contextual Top Banners

    @ViewBuilder
    private var contextualTopBanners: some View {
        if isRestrictedWorkspace {
            restrictedWorkspaceBanner
        }
        if isCachedUnverified {
            unverifiedCachedBanner
        }
        if isStaleDiscovery {
            discoveryErrorBanner
        }
        if let notice = controller.statusNotice, !notice.isEmpty, !isStaleDiscovery {
            statusNoticeBanner(notice)
        }
    }

    private var restrictedWorkspaceBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MinkIcon(.lockKeyhole, size: 14, tint: MinkPalette.warn.color)
                    .accessibilityHidden(true)
                Text("Restricted workspace")
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Text("Untrusted")
                    .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.warn.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.warn.color.opacity(0.16))
                    )
                Spacer(minLength: 0)
            }

            Text("Automatic test discovery is off. Mink won't run test adapters or other external tools automatically in \(workspaceDisplayLabel).")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    viewModel.workspaceTools?.requestWorkspaceTrust()
                } label: {
                    Text("Trust workspace…")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.canvas.color)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.link.color)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Trust workspace…")
                .accessibilityIdentifier("workbench.tests.trustWorkspace")

                Button {
                    controller.discoverTests(isAutomatic: false)
                } label: {
                    Text("Discover manually")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.canvas.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Discover manually")
                .accessibilityIdentifier("workbench.tests.discoverManually")

                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(TestExplorerViewSupport.warningBannerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(TestExplorerViewSupport.warningBannerBorder, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.banner.restricted")
    }

    private var unverifiedCachedBanner: some View {
        let countText = TestExplorerViewSupport.formatCount(controller.effectiveTests.count)
        let relativeAge = snapshot.cachedTimestampMs.map {
            TestExplorerViewSupport.formatRelativeTime(sinceMs: $0)
        } ?? "Previous session"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Cached results · Unverified")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 4)
                Text(relativeAge)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            }

            Text("Reopened from a previous session. These \(countText) results have not been refreshed against the current workspace.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    controller.discoverTests(isAutomatic: false)
                } label: {
                    Text("Refresh results")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(MinkPalette.canvas.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh results")
                .accessibilityIdentifier("workbench.tests.refreshCached")

                Text("Runs only when you choose it")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.canvas.color.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.banner.cached")
    }

    private var discoveryErrorBanner: some View {
        let reason = snapshot.errorMessage ?? "Test discovery failed. Last successful results are still shown below."
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.fail.color)
                    .accessibilityHidden(true)
                Text("Discovery failed")
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 4)
                Text(selectedTargetLabel)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
            }

            Text(reason)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                controller.retryDiscovery()
            } label: {
                Text("Retry discovery")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 10)
                    .frame(height: 25)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.canvas.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retry discovery")
            .accessibilityIdentifier("workbench.tests.retryDiscovery")
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(TestExplorerViewSupport.errorBannerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(TestExplorerViewSupport.errorBannerBorder, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.banner.discoveryFailed")
    }

    private func statusNoticeBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            MinkIcon(.info, size: 14, tint: MinkPalette.link.color)
                .accessibilityHidden(true)
            Text(message)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                controller.dismissStatusNotice()
            } label: {
                MinkIcon(.x, size: 12, tint: MinkPalette.sub.color)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.canvas.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityIdentifier("workbench.tests.banner.statusNotice")
    }

    // MARK: - Summary Strip

    private var summaryTitle: String {
        if controller.isDiscovering {
            return "Discovering tests…"
        }
        if let activeRun = controller.activeRun, !activeRun.state.isTerminal {
            let scope = activeRun.scopeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return scope.isEmpty ? "Running tests" : "Running \(scope)"
        }
        if showsFullBodyMissingRuntime {
            return "Test runtime not found"
        }
        if showsFullBodyNoTests {
            return "0 tests"
        }
        let total = summary.totalDiscoveredCount
        let formattedTotal = TestExplorerViewSupport.formatCount(total)
        if isCachedUnverified && !summary.isFiltered {
            return "\(formattedTotal) cached results"
        }
        if let cancelled = controller.lastCompletedRun,
           cancelled.state == .cancelled,
           !cancelled.scopeLabel.isEmpty,
           !summary.isFiltered {
            return cancelled.scopeLabel
        }
        if summary.isFiltered && (!summary.query.isEmpty || !summary.outcomeFilters.isEmpty) {
            let formattedVisible = TestExplorerViewSupport.formatCount(summary.visibleCount)
            return "\(formattedVisible) of \(formattedTotal) tests"
        }
        let count = summary.isFiltered ? summary.visibleCount : total
        return "\(TestExplorerViewSupport.formatCount(count)) \(count == 1 ? "test" : "tests")"
    }

    private var summaryBadge: (title: String, tint: Color)? {
        if isStaleDiscovery {
            return ("Stale", MinkPalette.warn.color)
        }
        if isCachedUnverified {
            return ("Unverified", MinkPalette.warn.color)
        }
        if !controller.isRunning, controller.lastCompletedRun?.state == .cancelled {
            return ("Cancelled", MinkPalette.warn.color)
        }
        return nil
    }

    private var summaryMeta: String? {
        if controller.isDiscovering {
            if snapshot.totalTargets > 0 {
                return "\(snapshot.completedTargets) of \(snapshot.totalTargets) projects"
            }
            return nil
        }
        if let activeRun = controller.activeRun, !activeRun.state.isTerminal {
            return "\(TestExplorerViewSupport.formatDuration(milliseconds: activeRun.durationMs)) elapsed"
        }
        if showsFullBodyMissingRuntime {
            if let required = snapshot.requiredRuntime, !required.isEmpty {
                return "\(required) required"
            }
            return "SDK required"
        }
        if isStaleDiscovery, let succeededMs = snapshot.lastSucceededTimestampMs {
            return "Last succeeded \(TestExplorerViewSupport.formatRelativeTime(sinceMs: succeededMs))"
        }
        if !controller.isRunning, let cancelled = controller.lastCompletedRun, cancelled.state == .cancelled {
            return "Cancelled after \(TestExplorerViewSupport.formatDuration(milliseconds: cancelled.durationMs))"
        }
        if showsFullBodyFilterEmpty {
            return "Filter active"
        }
        if !summary.query.isEmpty {
            return "Filtered: \(summary.query)"
        }
        if !summary.outcomeFilters.isEmpty {
            let activeNames = TestOutcomeFilter.allCases
                .filter { summary.outcomeFilters.contains($0) }
                .map(\.displayName)
                .joined(separator: ", ")
            return "Filtered: \(activeNames)"
        }
        if let lastRun = controller.lastCompletedRun, lastRun.durationMs > 0 {
            return TestExplorerViewSupport.formatDuration(milliseconds: lastRun.durationMs)
        }
        return nil
    }

    private var summaryStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(summaryTitle)
                    .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .accessibilityIdentifier("workbench.tests.summary.title")

                if let badge = summaryBadge {
                    Text(badge.title)
                        .font(MinkTypography.font(size: 11, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.canvas.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(badge.tint)
                        )
                        .accessibilityIdentifier("workbench.tests.summary.badge")
                }

                Spacer(minLength: 4)

                if let meta = summaryMeta {
                    Text(meta)
                        .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .lineLimit(1)
                        .accessibilityIdentifier("workbench.tests.summary.meta")
                }
            }

            summaryPillsRow
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.summary")
    }

    @ViewBuilder
    private var summaryPillsRow: some View {
        if controller.isDiscovering {
            HStack(spacing: 12) {
                summaryCounter(
                    text: "\(TestExplorerViewSupport.formatCount(controller.effectiveTests.count)) found",
                    dotColor: MinkPalette.link.color,
                    emphasized: true
                )
                summaryCounter(
                    text: "\(TestExplorerViewSupport.formatCount(snapshot.executedCount)) executed",
                    dotColor: MinkPalette.sub.color,
                    emphasized: false
                )
                Spacer(minLength: 0)
            }
        } else if showsFullBodyMissingRuntime {
            let frameworkLabel = snapshot.targetStatuses.first?.framework
                ?? snapshot.requiredRuntime
                ?? "net9.0"
            HStack(spacing: 10) {
                summaryCounter(text: "SDK missing", dotColor: MinkPalette.fail.color, emphasized: true)
                Text("\(frameworkLabel) target")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                Text(missingRuntimeRunnerLabel)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                Spacer(minLength: 0)
            }
        } else {
            let subdued = isCachedUnverified || showsFullBodyNoTests || showsFullBodyFilterEmpty
            HStack(spacing: 6) {
                outcomeFilterPill(
                    filter: .passed,
                    count: summary.totalPassedCount,
                    suffix: "passed",
                    dotColor: MinkPalette.pass.color,
                    subdued: subdued
                )
                outcomeFilterPill(
                    filter: .failed,
                    count: summary.totalFailedCount,
                    suffix: "failed",
                    dotColor: MinkPalette.fail.color,
                    subdued: subdued
                )
                outcomeFilterPill(
                    filter: .skipped,
                    count: summary.totalSkippedCount,
                    suffix: "skipped",
                    dotColor: MinkPalette.warn.color,
                    subdued: subdued
                )
                outcomeFilterPill(
                    filter: .notRun,
                    count: summary.totalNotRunCount,
                    suffix: "not run",
                    dotColor: MinkPalette.sub.color,
                    subdued: subdued
                )

                if !controller.activeOutcomeFilters.isEmpty {
                    Button {
                        controller.clearAllFilters()
                    } label: {
                        Text("Clear")
                            .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.link.color)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("Clear all filters")
                    .accessibilityLabel("Clear")
                    .accessibilityIdentifier("workbench.tests.filter.clear")
                }

                if let activeRun = controller.activeRun, !activeRun.state.isTerminal {
                    let remaining = max(0, activeRun.queuedCount + activeRun.runningCount)
                    let total = max(1, activeRun.completedCount + remaining)
                    Spacer(minLength: 4)
                    Text("\(activeRun.completedCount) / \(total)")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .monospacedDigit()
                        .foregroundStyle(MinkPalette.sub.color)
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func outcomeFilterPill(
        filter: TestOutcomeFilter,
        count: Int,
        suffix: String,
        dotColor: Color,
        subdued: Bool
    ) -> some View {
        let isActive = controller.activeOutcomeFilters.contains(filter)
        let labelText = "\(TestExplorerViewSupport.formatCount(count)) \(suffix)"
        let emphasized = isActive || (!subdued && count > 0 && filter != .notRun)
        return Button {
            controller.toggleOutcomeFilter(filter)
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(labelText)
                    .font(MinkTypography.font(
                        size: 11.5,
                        weight: emphasized ? .medium : .regular,
                        family: .ui
                    ))
                    .foregroundStyle(emphasized ? MinkPalette.ink.color : MinkPalette.sub.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? MinkPalette.selection.color : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isActive ? MinkPalette.link.color : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isActive ? "Remove \(filter.displayName) filter" : "Filter by \(filter.displayName) tests")
        .accessibilityLabel(labelText)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("workbench.tests.filter.\(filter.rawValue)")
    }

    private func summaryCounter(text: String, dotColor: Color, emphasized: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(text)
                .font(MinkTypography.font(size: 12, weight: emphasized ? .medium : .regular, family: .ui))
                .foregroundStyle(emphasized ? MinkPalette.ink.color : MinkPalette.sub.color)
                .lineLimit(1)
        }
    }

    // MARK: - Post-summary Banners

    @ViewBuilder
    private var contextualPostSummaryBanners: some View {
        if isStaleDiscovery {
            Text("Showing the last successful discovery. Treat these results as stale until discovery succeeds.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .accessibilityIdentifier("workbench.tests.notice.stale")
        }

        if !controller.isRunning,
           controller.lastCompletedRun?.state == .cancelled,
           controller.notRunCountFromLastCancelledRun > 0 {
            cancelledRunBanner(notRunCount: controller.notRunCountFromLastCancelledRun)
        }

        if !controller.unavailableFailedTests.isEmpty {
            unavailableTestsBanner
        }
    }

    private func cancelledRunBanner(notRunCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Queued tests were cleared and marked Not run. Completed outcomes are retained.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("\(TestExplorerViewSupport.formatCount(notRunCount)) \(notRunCount == 1 ? "test" : "tests") did not run")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                Spacer(minLength: 4)
                Button {
                    controller.rerunNotRunTests()
                } label: {
                    HStack(spacing: 4) {
                        MinkIcon(.rotateCcw, size: 12, tint: MinkPalette.ink.color)
                        Text("Rerun not run (\(notRunCount))")
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.canvas.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Rerun not run (\(notRunCount))")
                .accessibilityIdentifier("workbench.tests.rerunNotRun")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(TestExplorerViewSupport.warningBannerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(TestExplorerViewSupport.warningBannerBorder, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.banner.cancelled")
    }

    private var unavailableTestsBanner: some View {
        let items = controller.unavailableFailedTests
        let title = items.count == 1 ? "Unavailable test" : "Unavailable tests"
        let explanation: String = {
            if items.count == 1, let first = items.first {
                return "\(first.displayName) was previously failed, but it is no longer in the discovered tests. It was not run and no similar test was substituted."
            }
            let names = items.prefix(2).map(\.displayName).joined(separator: ", ")
            return "\(names) were previously failed, but they are no longer in the discovered tests. They were not run and no similar tests were substituted."
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                MinkIcon(.triangleAlert, size: 13, tint: MinkPalette.warn.color)
                    .accessibilityHidden(true)
                Text(title)
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 0)
            }
            Text(explanation)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(TestExplorerViewSupport.warningBannerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(TestExplorerViewSupport.warningBannerBorder, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.banner.unavailable")
    }

    // MARK: - Group Header (34 pt)

    private var columnMetaTitle: String {
        if controller.isDiscovering { return "Tests / status" }
        if isStaleDiscovery { return "Count / status" }
        if isCachedUnverified { return "Cached / status" }
        if summary.isFiltered { return "Visible / time" }
        if controller.isRunning || controller.lastCompletedRun?.state == .cancelled {
            return "State / duration"
        }
        return "Count / time"
    }

    private var groupHeaderBar: some View {
        HStack(spacing: 4) {
            Text("Group by:")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            Menu {
                ForEach(TestGroupingMode.allCases) { mode in
                    Button {
                        controller.groupingMode = mode
                    } label: {
                        HStack {
                            Text(mode.title)
                            if controller.groupingMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(controller.groupingMode.title)
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    MinkIcon(.chevronDown, size: 11, tint: MinkPalette.sub.color)
                        .accessibilityHidden(true)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Group by: \(controller.groupingMode.title)")
            .accessibilityIdentifier("workbench.tests.groupBy")

            Spacer(minLength: 4)

            Text(columnMetaTitle)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    // MARK: - Main Content Area

    @ViewBuilder
    private var mainContentArea: some View {
        if showsFullBodyMissingRuntime {
            missingRuntimeStateView
        } else if showsFullBodyNoTests {
            noTestsFoundStateView
        } else if showsFullBodyFilterEmpty {
            noFilterMatchesStateView
        } else if showsFullBodyIdleEmpty {
            idleEmptyStateView
        } else {
            treeScrollView
        }
    }

    private var missingRuntimeRunnerLabel: String {
        controller.effectiveTests.first?.runner.displayName ?? "xUnit"
    }

    private var missingRuntimeStateView: some View {
        let required = snapshot.requiredRuntime ?? ".NET SDK"
        let detected = snapshot.detectedRuntime ?? "None detected"
        let framework = snapshot.targetStatuses.first?.framework ?? required
        let explanation = snapshot.errorMessage
            ?? "\(selectedTargetLabel) targets \(framework), but Mink couldn't find an SDK to start its \(missingRuntimeRunnerLabel) test runner. Tests can't be discovered until a compatible runtime is available."

        return ScrollView(.vertical) {
            VStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(MinkPalette.rail.color)
                    .frame(width: 50, height: 50)
                    .overlay {
                        MinkIcon(.triangleAlert, size: 22, tint: MinkPalette.warn.color)
                    }
                    .accessibilityHidden(true)

                Text(explanation)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    runtimeDetailRow(label: "Required runtime", value: required)
                    hairline
                    runtimeDetailRow(label: "Detected", value: detected)
                    hairline
                    runtimeDetailRow(label: "Project target", value: "\(framework) · \(missingRuntimeRunnerLabel)")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MinkPalette.canvas.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )

                HStack(spacing: 10) {
                    Button {
                        controller.retryDiscovery()
                    } label: {
                        Text("Retry discovery")
                            .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.canvas.color)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MinkPalette.link.color)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retry discovery")
                    .accessibilityIdentifier("workbench.tests.missingRuntime.retry")

                    Button {
                        TestExplorerViewSupport.postShowDotnetSettings()
                    } label: {
                        Text("Open .NET settings")
                            .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MinkPalette.canvas.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open .NET settings")
                    .accessibilityIdentifier("workbench.tests.missingRuntime.openSettings")
                }

                Text("Installing the SDK won't change or close open files. Retry discovery when it is ready.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.state.missingRuntime")
    }

    private func runtimeDetailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
            Spacer(minLength: 8)
            Text(value)
                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
        }
    }

    private var noTestsFoundStateView: some View {
        let frameworks = Array(Set(snapshot.targetStatuses.map(\.framework).filter { !$0.isEmpty })).sorted()
        let frameworkClause = frameworks.isEmpty ? "" : " for \(frameworks.joined(separator: " and "))"
        let targetDetails = [
            selectedTargetLabel,
            frameworks.isEmpty ? nil : frameworks.joined(separator: ", "),
            "xUnit",
        ].compactMap { $0 }.joined(separator: " · ")

        return VStack(spacing: 14) {
            Spacer(minLength: 16)

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MinkPalette.rail.color)
                .frame(width: 50, height: 50)
                .overlay {
                    MinkIcon(.flaskConical, size: 23, tint: MinkPalette.sub.color)
                }
                .accessibilityHidden(true)

            Text("Discovery finished\(frameworkClause), but this project reported no tests. Check that it references a test framework and that the matching test adapter is available.")
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(targetDetails)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            HStack(spacing: 10) {
                Button {
                    controller.discoverTests(isAutomatic: false)
                } label: {
                    Text("Rediscover")
                        .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.canvas.color)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.link.color)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Rediscover")
                .accessibilityIdentifier("workbench.tests.noTests.rediscover")

                Menu {
                    Button("All targets") {
                        controller.selectedTargetID = nil
                    }
                    ForEach(targetMenuDescriptors) { target in
                        Button(target.name) {
                            controller.selectedTargetID = target.id
                        }
                    }
                } label: {
                    Text("Change target")
                        .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.canvas.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Change target")
                .accessibilityIdentifier("workbench.tests.noTests.changeTarget")
            }

            Text("No tests were executed.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            Spacer(minLength: 16)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.state.noTests")
    }

    private var noFilterMatchesStateView: some View {
        let totalText = TestExplorerViewSupport.formatCount(summary.totalDiscoveredCount)
        return VStack(spacing: 14) {
            Spacer(minLength: 16)

            Text("No test names, classes or traits match in \(selectedTargetLabel). Your previous tree, expansion and selection are kept until you clear the filter.")
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                controller.clearAllFilters()
            } label: {
                Text("Clear Filter")
                    .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.canvas.color)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.link.color)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear Filter")
            .accessibilityIdentifier("workbench.tests.clearFilter")

            Text("Clearing restores \(totalText) tests and restores your prior selection.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)

            Spacer(minLength: 16)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.state.filterEmpty")
    }

    private var idleEmptyStateView: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 16)

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MinkPalette.rail.color)
                .frame(width: 48, height: 48)
                .overlay {
                    MinkIcon(.flaskConical, size: 22, tint: MinkPalette.sub.color)
                }
                .accessibilityHidden(true)

            Text("Discover tests to populate the Test Explorer without running test bodies.")
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                controller.discoverTests(isAutomatic: false)
            } label: {
                Text("Run Discovery")
                    .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.canvas.color)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.link.color)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Run Discovery")
            .accessibilityIdentifier("workbench.tests.idle.discover")

            Text("No tests were executed.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            Spacer(minLength: 16)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.state.idle")
    }

    // MARK: - Discovery Progress Banner & Tree

    private var discoveryProgressBanner: some View {
        let currentProjectLine: String = {
            if let current = snapshot.currentProject, !current.isEmpty {
                return "\(snapshot.completedTargets) of \(snapshot.totalTargets) projects · \(current)"
            }
            return "\(snapshot.completedTargets) of \(snapshot.totalTargets) projects"
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Discovering test assemblies")
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 4)
                Text("\(snapshot.completedTargets) / \(snapshot.totalTargets)")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .monospacedDigit()
                    .foregroundStyle(MinkPalette.sub.color)
            }

            ProgressView(value: snapshot.progressFraction)
                .progressViewStyle(.linear)
                .tint(MinkPalette.link.color)

            Text("Reading metadata only — test bodies are not executed.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            HStack {
                Text(currentProjectLine)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Button {
                    controller.cancelDiscovery()
                } label: {
                    Text("Cancel")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(MinkPalette.bar.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel discovery")
                .accessibilityIdentifier("workbench.tests.cancelDiscovery")
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.canvas.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.banner.discovering")
    }

    private var treeScrollView: some View {
        let rows = tree.rows
        let targetStatusByProject = Dictionary(
            grouping: snapshot.targetStatuses,
            by: \.projectPath
        )

        return ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                if controller.isDiscovering {
                    discoveryProgressBanner
                }

                ForEach(rows) { row in
                    TestExplorerTreeRowView(
                        row: row,
                        isSelected: row.node.kind == .test && row.node.testID == controller.selectedTestID,
                        isCachedUnverified: isCachedUnverified,
                        isStaleDiscovery: isStaleDiscovery,
                        isFiltered: !summary.query.isEmpty || !summary.outcomeFilters.isEmpty,
                        isRunning: controller.isRunning,
                        projectTargetStatuses: row.node.projectPath.flatMap { targetStatusByProject[$0] } ?? [],
                        onToggleExpand: { controller.toggleExpanded(row.node.id) },
                        onSelectTest: { testID in controller.selectTest(testID) },
                        onOpenDeclaration: { testID in
                            Task { await controller.openDeclaration(for: testID, in: viewModel) }
                        },
                        onRunSingleTest: { testID in controller.runSingleTest(testID) },
                        onRunProject: { path in controller.runProject(path) },
                        onRunFramework: { path, fw in controller.runFramework(projectPath: path, framework: fw) },
                        onRunClass: { path, fw, cls in
                            controller.runClass(projectPath: path, framework: fw, className: cls)
                        },
                        onRunMethod: { path, fw, cls, method in
                            controller.runMethod(
                                projectPath: path,
                                framework: fw,
                                className: cls,
                                methodName: method
                            )
                        },
                        onRunExplicitTests: { ids, projectPath, framework in
                            controller.runExplicitTests(ids, projectPath: projectPath, framework: framework)
                        },
                        onRevealMoreTests: { controller.revealMoreTests(in: row.node) },
                        onRevealMoreClasses: { controller.revealMoreClasses(in: row.node) }
                    )
                }

                if !controller.unavailableFailedTests.isEmpty {
                    ForEach(controller.unavailableFailedTests) { item in
                        unavailableTestRow(item)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onKeyPress(.return) {
            guard let selectedID = controller.selectedTestID else { return .ignored }
            Task { await controller.openDeclaration(for: selectedID, in: viewModel) }
            return .handled
        }
        .accessibilityIdentifier("workbench.tests.tree")
    }

    private func unavailableTestRow(_ item: TestUnavailableItem) -> some View {
        HStack(spacing: 6) {
            MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.warn.color)
                .accessibilityHidden(true)
            Text(item.displayName)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Text(item.statusText)
                .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.warn.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.warn.color.opacity(0.16))
                )
        }
        .padding(.leading, 44)
        .padding(.trailing, 8)
        .frame(height: 29)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), Unavailable")
        .accessibilityIdentifier("workbench.tests.unavailable.\(item.testID)")
    }

    // MARK: - Contextual Footer Notices

    @ViewBuilder
    private var contextualFooterNotices: some View {
        if let notice = controller.missingSourceNotice {
            missingSourceNoticeView(notice)
        }

        if let paramNotice = parameterizedNoticeText {
            HStack(alignment: .top, spacing: 8) {
                MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.warn.color)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(paramNotice)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(TestExplorerViewSupport.warningBannerFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(TestExplorerViewSupport.warningBannerBorder, lineWidth: 1)
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .accessibilityIdentifier("workbench.tests.notice.parameterized")
        }

        if !controller.isRunning,
           controller.lastCompletedRun?.state == .cancelled,
           controller.notRunCountFromLastCancelledRun > 0 {
            Text("Unrun tests never count as passing. Rerun them to get a verified outcome.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .accessibilityIdentifier("workbench.tests.footnote.cancelled")
        } else if !controller.canRerunFailed && !controller.unavailableFailedTests.isEmpty {
            Text("Rerun Failed is disabled while this scope has no failed tests.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .accessibilityIdentifier("workbench.tests.footnote.rerunDisabled")
        }
    }

    private var parameterizedNoticeText: String? {
        if let ambiguity = controller.pendingAmbiguity {
            let count = max(2, ambiguity.matchingTestIDs.count)
            return "A single InlineData case can't be isolated. The runner filters by method, so one row would run all \(count) cases."
        }
        if let selected = controller.selectedTest, selected.isParameterized {
            let count = controller.effectiveTests.filter { $0.parameterGroupKey == selected.parameterGroupKey }.count
            if count > 1 {
                return "A single InlineData case can't be isolated. The runner filters by method, so one row would run all \(count) cases."
            }
        }
        return nil
    }

    private func missingSourceNoticeView(_ notice: TestMissingSourceNotice) -> some View {
        HStack(alignment: .top, spacing: 8) {
            MinkIcon(.info, size: 14, tint: MinkPalette.warn.color)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Text(notice.explanation)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button {
                controller.dismissMissingSourceNotice()
            } label: {
                MinkIcon(.x, size: 13, tint: MinkPalette.sub.color)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss source unavailable notice")
            .accessibilityIdentifier("workbench.tests.missingSource.dismiss")
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.canvas.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.notice.missingSource")
    }
}

// MARK: - Lightweight Tree Row

@MainActor
private struct TestExplorerTreeRowView: View {
    let row: TestExplorerRow
    let isSelected: Bool
    let isCachedUnverified: Bool
    let isStaleDiscovery: Bool
    let isFiltered: Bool
    let isRunning: Bool
    let projectTargetStatuses: [TestTargetStatus]
    let onToggleExpand: () -> Void
    let onSelectTest: (String) -> Void
    let onOpenDeclaration: (String) -> Void
    let onRunSingleTest: (String) -> Void
    let onRunProject: (String) -> Void
    let onRunFramework: (String, String) -> Void
    let onRunClass: (String, String?, String) -> Void
    let onRunMethod: (String, String?, String?, String) -> Void
    let onRunExplicitTests: ([String], String?, String?) -> Void
    let onRevealMoreTests: () -> Void
    let onRevealMoreClasses: () -> Void

    @State private var isHovered = false

    private var node: TestExplorerNode { row.node }

    private var indent: CGFloat {
        CGFloat(row.depth) * 14
    }

    private var skipReason: String? {
        guard node.kind == .test, node.outcome == .skipped else { return nil }
        let trimmed = node.result?.skipReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private var rowHeight: CGFloat {
        skipReason != nil ? 44 : 29
    }

    var body: some View {
        switch node.kind {
        case .showMoreTests:
            showMoreRow(action: onRevealMoreTests)
        case .showMoreClasses:
            showMoreRow(action: onRevealMoreClasses)
        case .test:
            testCaseRow
        case .project, .framework, .namespaceGroup, .classGroup, .theoryMethod, .outcomeGroup, .traitGroup:
            groupRow
        }
    }

    private func showMoreRow(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(node.title)
                    .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, indent + 24)
            .padding(.trailing, 8)
            .frame(height: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(node.title)
        .accessibilityIdentifier("workbench.tests.showMore.\(node.id)")
    }

    private var groupRow: some View {
        HStack(spacing: 5) {
            Button(action: onToggleExpand) {
                MinkIcon(
                    node.isExpanded ? .chevronDown : .chevronRight,
                    size: 12,
                    tint: MinkPalette.sub.color
                )
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(node.isExpanded ? "Collapse \(node.title)" : "Expand \(node.title)")

            if node.kind != .outcomeGroup {
                groupAggregateOutcomeIcon
            }

            groupIcon

            highlightedTitle(
                weight: node.kind == .project || node.kind == .theoryMethod || node.kind == .traitGroup
                    ? .semibold
                    : (node.kind == .framework || node.kind == .namespaceGroup ? .medium : .regular),
                color: MinkPalette.ink.color
            )

            if node.kind == .framework, let runner = node.runner, runner != .unknown {
                pillBadge(runner.displayName, tint: MinkPalette.sub.color)
            } else if node.kind == .theoryMethod {
                pillBadge("Theory", tint: MinkPalette.sub.color)
            }

            Spacer(minLength: 4)

            if isHovered {
                groupHoverRunButton
            } else {
                groupRightMeta
            }
        }
        .padding(.leading, indent + 6)
        .padding(.trailing, 8)
        .frame(height: 29)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onToggleExpand()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            groupContextMenuItems
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(node.title)
        .accessibilityIdentifier("workbench.tests.node.\(node.id)")
    }

    @ViewBuilder
    private var groupAggregateOutcomeIcon: some View {
        let aggregate = node.counts.aggregateOutcome
        let spec: (icon: MinkIconName, tint: Color) = {
            let base: (MinkIconName, Color) = {
                switch aggregate {
                case .running, .queued: return (.loaderCircle, MinkPalette.link.color)
                case .failed: return (.circleX, MinkPalette.fail.color)
                case .skipped: return (.triangleAlert, MinkPalette.warn.color)
                case .passed: return (.circleCheck, MinkPalette.pass.color)
                case .notRun: return (.circle, MinkPalette.sub.color)
                }
            }()
            return (base.0, isCachedUnverified ? MinkPalette.sub.color : base.1)
        }()
        MinkIcon(
            spec.icon,
            size: 13,
            accessibilityLabel: aggregate.displayName,
            tint: spec.tint
        )
        .accessibilityIdentifier("workbench.tests.node.outcome.\(node.id)")
    }

    @ViewBuilder
    private var groupIcon: some View {
        switch node.kind {
        case .project:
            let tint = isCachedUnverified ? MinkPalette.sub.color : MinkPalette.link.color
            MinkIcon(.folderCode, size: 14, tint: tint)
                .accessibilityHidden(true)
        case .framework:
            let tint = isCachedUnverified ? MinkPalette.sub.color : MinkPalette.link.color
            MinkIcon(.layers, size: 14, tint: tint)
                .accessibilityHidden(true)
        case .namespaceGroup:
            MinkIcon(.braces, size: 14, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)
        case .classGroup:
            MinkIcon(.box, size: 14, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)
        case .theoryMethod:
            MinkIcon(.flaskConical, size: 14, tint: MinkPalette.link.color)
                .accessibilityHidden(true)
        case .traitGroup:
            let tint = isCachedUnverified ? MinkPalette.sub.color : MinkPalette.link.color
            MinkIcon(.tag, size: 14, tint: tint)
                .accessibilityHidden(true)
        case .outcomeGroup:
            outcomeGroupIcon
                .accessibilityHidden(true)
        default:
            EmptyView()
        }
    }

    private func descendantTestIDs(in root: TestExplorerNode) -> [String] {
        var ids: [String] = []
        func walk(_ current: TestExplorerNode) {
            if let testID = current.testID {
                ids.append(testID)
            }
            for child in current.children {
                walk(child)
            }
        }
        walk(root)
        return ids
    }

    @ViewBuilder
    private var outcomeGroupIcon: some View {
        switch node.title.lowercased() {
        case "passed": MinkIcon(.circleCheck, size: 14, tint: MinkPalette.pass.color)
        case "failed": MinkIcon(.circleX, size: 14, tint: MinkPalette.fail.color)
        case "skipped": MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.warn.color)
        case "running": MinkIcon(.loaderCircle, size: 14, tint: MinkPalette.link.color)
        default: MinkIcon(.circle, size: 14, tint: MinkPalette.sub.color)
        }
    }

    @ViewBuilder
    private var groupHoverRunButton: some View {
        switch node.kind {
        case .project:
            if let path = node.projectPath {
                rowActionIcon(.play, label: "Run project \(node.title)", identifier: "workbench.tests.run.project.\(node.id)") {
                    onRunProject(path)
                }
            }
        case .framework:
            if let path = node.projectPath, let fw = node.framework {
                rowActionIcon(.play, label: "Run framework \(node.title)", identifier: "workbench.tests.run.framework.\(node.id)") {
                    onRunFramework(path, fw)
                }
            }
        case .classGroup:
            if let path = node.projectPath, let cls = node.className {
                rowActionIcon(.play, label: "Run class \(node.title)", identifier: "workbench.tests.run.class.\(node.id)") {
                    onRunClass(path, node.framework, cls)
                }
            }
        case .theoryMethod:
            if let path = node.projectPath, let method = node.methodName {
                rowActionIcon(.play, label: "Run \(node.title) cases", identifier: "workbench.tests.run.method.\(node.id)") {
                    onRunMethod(path, node.framework, node.className, method)
                }
            }
        case .namespaceGroup:
            let testIDs = descendantTestIDs(in: node)
            if !testIDs.isEmpty {
                rowActionIcon(.play, label: "Run namespace \(node.title)", identifier: "workbench.tests.run.namespace.\(node.id)") {
                    onRunExplicitTests(testIDs, node.projectPath, node.framework)
                }
            } else {
                groupRightMeta
            }
        case .traitGroup:
            let testIDs = descendantTestIDs(in: node)
            if !testIDs.isEmpty {
                rowActionIcon(.play, label: "Run trait \(node.title)", identifier: "workbench.tests.run.trait.\(node.id)") {
                    onRunExplicitTests(testIDs, nil, nil)
                }
            } else {
                groupRightMeta
            }
        default:
            groupRightMeta
        }
    }

    @ViewBuilder
    private var groupContextMenuItems: some View {
        switch node.kind {
        case .project:
            if let path = node.projectPath {
                Button("Run Project Tests") { onRunProject(path) }
            }
        case .framework:
            if let path = node.projectPath, let fw = node.framework {
                Button("Run \(fw) Tests") { onRunFramework(path, fw) }
            }
        case .namespaceGroup:
            let testIDs = descendantTestIDs(in: node)
            if !testIDs.isEmpty {
                Button("Run Namespace Tests") {
                    onRunExplicitTests(testIDs, node.projectPath, node.framework)
                }
            }
        case .classGroup:
            if let path = node.projectPath, let cls = node.className {
                Button("Run Class Tests") { onRunClass(path, node.framework, cls) }
            }
        case .theoryMethod:
            if let path = node.projectPath, let method = node.methodName {
                Button("Run All \(node.title) Cases") {
                    onRunMethod(path, node.framework, node.className, method)
                }
            }
        case .traitGroup:
            let testIDs = descendantTestIDs(in: node)
            if !testIDs.isEmpty {
                Button("Run Trait Tests") {
                    onRunExplicitTests(testIDs, nil, nil)
                }
            }
        default:
            EmptyView()
        }
        Button(node.isExpanded ? "Collapse" : "Expand") {
            onToggleExpand()
        }
    }

    private var shouldShowGroupDuration: Bool {
        node.counts.totalDurationMs > 0
            && !isCachedUnverified
            && !isStaleDiscovery
            && !(isRunning && (node.runningCount + node.queuedCount) > 0)
    }

    @ViewBuilder
    private var groupDurationLabel: some View {
        if shouldShowGroupDuration {
            Text(TestExplorerViewSupport.formatDuration(milliseconds: node.counts.totalDurationMs))
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .monospacedDigit()
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .accessibilityIdentifier("workbench.tests.node.duration.\(node.id)")
        }
    }

    @ViewBuilder
    private var groupRightMeta: some View {
        HStack(spacing: 6) {
            if node.kind == .project {
                if let statusMeta = projectStatusMeta {
                    Text(statusMeta.text)
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(statusMeta.color)
                } else if isCachedUnverified {
                    Text("Cached")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                } else if isRunning && node.runningCount > 0 {
                    Text("Running")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                } else if isFiltered {
                    groupDurationLabel
                    Text("\(TestExplorerViewSupport.formatCount(node.visibleCount)) visible")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                } else {
                    groupDurationLabel
                    Text(TestExplorerViewSupport.formatCount(node.visibleCount))
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .monospacedDigit()
                        .foregroundStyle(MinkPalette.sub.color)
                    if node.failedCount > 0 {
                        Text(TestExplorerViewSupport.formatCount(node.failedCount))
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .monospacedDigit()
                            .foregroundStyle(MinkPalette.fail.color)
                    }
                }
            } else if node.kind == .framework {
                if isCachedUnverified {
                    Text("Unverified")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.warn.color)
                } else {
                    groupDurationLabel
                    Text("\(TestExplorerViewSupport.formatCount(node.visibleCount)) \(node.visibleCount == 1 ? "test" : "tests")")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .monospacedDigit()
                        .foregroundStyle(MinkPalette.sub.color)
                }
            } else if node.kind == .theoryMethod {
                groupDurationLabel
                Text("\(node.visibleCount) cases")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            } else {
                let completed = node.passedCount + node.failedCount + node.skippedCount
                if isRunning && node.runningCount + node.queuedCount > 0 {
                    Text("\(completed) / \(node.visibleCount)")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .monospacedDigit()
                        .foregroundStyle(MinkPalette.sub.color)
                } else {
                    groupDurationLabel
                    Text(TestExplorerViewSupport.formatCount(node.visibleCount))
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .monospacedDigit()
                        .foregroundStyle(MinkPalette.sub.color)
                    if node.failedCount > 0 && !isCachedUnverified {
                        Text(TestExplorerViewSupport.formatCount(node.failedCount))
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .monospacedDigit()
                            .foregroundStyle(MinkPalette.fail.color)
                    }
                }
            }
        }
    }

    private var projectStatusMeta: (text: String, color: Color)? {
        if projectTargetStatuses.contains(where: { $0.state == .notRefreshed || $0.state == .failed }) {
            return ("Not refreshed", MinkPalette.warn.color)
        }
        if projectTargetStatuses.contains(where: { $0.state == .pending }) {
            return ("Discovering…", MinkPalette.sub.color)
        }
        return nil
    }

    // MARK: - Test Case Row

    private var testCaseRow: some View {
        let testID = node.testID ?? node.id
        let outcome = node.outcome ?? .notRun
        let titleColor: Color = {
            if isSelected { return MinkPalette.ink.color }
            if isCachedUnverified || outcome == .queued || outcome == .notRun {
                return MinkPalette.sub.color
            }
            return MinkPalette.ink.color
        }()

        return HStack(spacing: 6) {
            testOutcomeIcon(outcome)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                highlightedTitle(
                    weight: isSelected ? .semibold : (skipReason != nil ? .medium : .regular),
                    color: titleColor
                )
                if let skipReason {
                    Text("Skipped · \(skipReason)")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isHovered {
                HStack(spacing: 2) {
                    rowActionIcon(.play, label: "Run \(node.title)", identifier: "workbench.tests.run.test.\(testID)") {
                        onRunSingleTest(testID)
                    }
                    rowActionIcon(.fileCode, label: "Open declaration for \(node.title)", identifier: "workbench.tests.open.test.\(testID)") {
                        onOpenDeclaration(testID)
                    }
                }
            } else {
                testMetaView(outcome)
            }
        }
        .padding(.leading, indent + 20)
        .padding(.trailing, 8)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    isSelected
                        ? MinkPalette.selection.color
                        : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onSelectTest(testID)
            onOpenDeclaration(testID)
        }
        .onTapGesture(count: 1) {
            onSelectTest(testID)
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button("Run Test") {
                onSelectTest(testID)
                onRunSingleTest(testID)
            }
            Button("Open Declaration") {
                onSelectTest(testID)
                onOpenDeclaration(testID)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            skipReason.map { "\(node.title), Skipped · \($0)" }
                ?? "\(node.title), \(outcome.displayName)"
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("workbench.tests.test.\(testID)")
    }

    @ViewBuilder
    private func testOutcomeIcon(_ outcome: TestOutcomeKind) -> some View {
        let tint: Color = {
            if isCachedUnverified { return MinkPalette.sub.color }
            switch outcome {
            case .passed: return MinkPalette.pass.color
            case .failed: return MinkPalette.fail.color
            case .skipped: return MinkPalette.warn.color
            case .running: return MinkPalette.link.color
            case .queued, .notRun: return MinkPalette.sub.color
            }
        }()

        let icon: MinkIconName = {
            switch outcome {
            case .passed: return .circleCheck
            case .failed: return .circleX
            case .skipped: return .triangleAlert
            case .running: return .loaderCircle
            case .queued, .notRun: return .circle
            }
        }()

        MinkIcon(icon, size: 14, tint: tint)
    }

    @ViewBuilder
    private func testMetaView(_ outcome: TestOutcomeKind) -> some View {
        switch outcome {
        case .running:
            let text = node.durationMs.map { "Running · \($0) ms" } ?? "Running"
            Text(text)
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.link.color)
                .lineLimit(1)
        case .queued:
            Text("Queued")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
        case .notRun:
            Text("Not run")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
        case .skipped:
            Text("Skipped")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(isCachedUnverified ? MinkPalette.sub.color : MinkPalette.warn.color)
                .lineLimit(1)
        case .passed, .failed:
            if let durationMs = node.durationMs {
                Text(TestExplorerViewSupport.formatDuration(milliseconds: durationMs))
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                    .monospacedDigit()
                    .foregroundStyle(
                        outcome == .failed && isSelected && !isCachedUnverified
                            ? MinkPalette.fail.color
                            : MinkPalette.sub.color
                    )
                    .lineLimit(1)
            }
        }
    }

    private func highlightedTitle(weight: MinkTypography.Weight, color: Color) -> some View {
        let segments = node.highlightSegments
        let baseFont = MinkTypography.font(size: 13, weight: weight, family: .ui)
        let matchFont = MinkTypography.font(size: 13, weight: .bold, family: .ui)

        var attributed = AttributedString()
        for segment in segments {
            var part = AttributedString(segment.text)
            part.font = segment.isMatch ? matchFont : baseFont
            part.foregroundColor = segment.isMatch ? MinkPalette.link.color : color
            attributed.append(part)
        }
        return Text(attributed)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func pillBadge(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.canvas.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
    }

    private func rowActionIcon(
        _ icon: MinkIconName,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkIcon(icon, size: 13, tint: MinkPalette.ink.color)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
