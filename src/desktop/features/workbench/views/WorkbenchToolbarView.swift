import MinkDesignSystem
import SwiftUI

/// Unified Workbench toolbar matching `toolbar-{ready,running,paused}-{dark,light}`.
@MainActor
public struct WorkbenchToolbarView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            toolbarContent(width: proxy.size.width)
        }
    }

    @ViewBuilder
    private func toolbarContent(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.canvas.color)
                .frame(width: width, height: 52)

            // Navigation chevrons
            WorkbenchIcon(
                .chevronLeft,
                x: 14,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )
            WorkbenchIcon(
                .chevronRight,
                x: 42,
                y: 17,
                width: 18,
                height: 18,
                tint: WorkbenchColors.chevronDisabled
            )

            // Workspace title and branch
            WorkbenchLabel(
                text: viewModel.workspaceTitle,
                x: 78,
                y: 9,
                font: WorkbenchFonts.ui14Semibold,
                color: MinkPalette.ink.color
            )
            WorkbenchIcon(
                .gitBranch,
                x: 78,
                y: 29,
                width: 12,
                height: 12,
                tint: MinkPalette.sub.color
            )
            WorkbenchLabel(
                text: viewModel.branchName,
                x: 95,
                y: 26,
                font: WorkbenchFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            WorkbenchIcon(
                .chevronDown,
                x: 129,
                y: 29,
                width: 12,
                height: 12,
                tint: MinkPalette.sub.color
            )

            // Scheme, destination, and configuration pill
            let pillWidth: CGFloat = viewModel.runState == .ready ? 576 : 712
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.toolbarPillBackground.color)
                .frame(width: pillWidth, height: 30)
                .offset(x: 164, y: 11)

            WorkbenchIcon(
                .box,
                x: 176,
                y: 18,
                width: 16,
                height: 16,
                tint: MinkPalette.iconProject.color
            )
            WorkbenchLabel(
                text: viewModel.targetName,
                x: 199,
                y: 18,
                font: WorkbenchFonts.ui13Medium,
                color: MinkPalette.ink.color
            )
            WorkbenchIcon(
                .chevronRight,
                x: 274,
                y: 20,
                width: 12,
                height: 12,
                tint: MinkPalette.sub.color
            )
            WorkbenchIcon(
                .laptop,
                x: 295,
                y: 18,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )
            WorkbenchLabel(
                text: viewModel.destinationName,
                x: 318,
                y: 18,
                font: WorkbenchFonts.ui13Regular,
                color: MinkPalette.ink.color
            )
            WorkbenchIcon(
                .chevronsUpDown,
                x: 375,
                y: 19,
                width: 14,
                height: 14,
                tint: MinkPalette.sub.color
            )

            WorkbenchSegmentedControl(
                titles: [BuildConfiguration.debug.title, BuildConfiguration.release.title],
                selectedIndex: viewModel.buildConfiguration == .debug ? 0 : 1,
                width: 144,
                identifiers: [
                    "workbench.toolbar.config.debug",
                    "workbench.toolbar.config.release",
                ],
                font: WorkbenchFonts.ui12Medium,
                activeText: WorkbenchColors.segmentActiveText,
                inactiveText: WorkbenchColors.segmentInactiveText,
                activeFill: WorkbenchColors.segmentActiveFill,
                trackFill: WorkbenchColors.segmentTrack
            ) { index in
                viewModel.setBuildConfiguration(index == 0 ? .debug : .release)
            }
            .offset(x: 406, y: 14)

            runAndDebugControls

            // Search
            WorkbenchIcon(
                .search,
                x: width - 40,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )

            // Transparent hit targets with VoiceOver labels
            toolbarHitTargets(width: width)
        }
        .frame(width: width, height: 52, alignment: .topLeading)
        .clipped()
    }

    // MARK: - Run and debug cluster

    private var statusColor: Color {
        switch viewModel.runState {
        case .ready:
            return MinkPalette.iconCSharp.color
        case .running:
            return MinkPalette.running.color
        case .paused:
            return MinkPalette.paused.color
        }
    }

    private var statusIcon: MinkIconName {
        switch viewModel.runState {
        case .ready:
            return .circleCheck
        case .running:
            return .activity
        case .paused:
            return .pause
        }
    }

    private var runControlLabel: String {
        switch viewModel.runState {
        case .ready:
            return "Run"
        case .running:
            return "Pause"
        case .paused:
            return "Continue"
        }
    }

    private var runControlIdentifier: String { "workbench.toolbar.run" }

    @ViewBuilder
    private var runAndDebugControls: some View {
        let state = viewModel.runState
        let stepsOpacity: Double = state == .running ? 0.35 : 1.0

        ZStack(alignment: .topLeading) {
            WorkbenchIcon(
                statusIcon,
                x: 10,
                y: 19,
                width: 14,
                height: 14,
                tint: statusColor
            )
            WorkbenchLabel(
                text: state.statusTitle,
                x: 30,
                y: 18,
                font: WorkbenchFonts.ui12Medium,
                color: statusColor
            )

            Rectangle()
                .fill(WorkbenchColors.runDivider)
                .frame(width: 1, height: 18)
                .offset(x: 90, y: 17)

            WorkbenchIcon(
                .hammer,
                x: 104,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.ink.color
            )

            switch state {
            case .ready:
                WorkbenchIcon(
                    .run,
                    x: 140,
                    y: 18,
                    width: 14,
                    height: 16,
                    tint: statusColor
                )
            case .running:
                runClusterVisibleControls(stepsOpacity: stepsOpacity)
                WorkbenchIcon(
                    .runPause,
                    x: 138,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: statusColor
                )
            case .paused:
                runClusterVisibleControls(stepsOpacity: stepsOpacity)
                WorkbenchIcon(
                    .continueExecution,
                    x: 138,
                    y: 17,
                    width: 18,
                    height: 18,
                    tint: statusColor
                )
            }

            // Hit targets
            Button {} label: {
                Color.clear.frame(width: 64, height: 26)
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: 13)
            .accessibilityLabel("Run status \(state.statusTitle)")
            .accessibilityIdentifier("workbench.toolbar.status")

            Button {} label: {
                Color.clear.frame(width: 26, height: 24)
            }
            .buttonStyle(.plain)
            .offset(x: 100, y: 14)
            .accessibilityLabel("Build")
            .accessibilityIdentifier("workbench.toolbar.build")

            Button {
                switch viewModel.runState {
                case .ready:
                    viewModel.run()
                case .running:
                    viewModel.pause()
                case .paused:
                    viewModel.continueExecution()
                }
            } label: {
                Color.clear.frame(width: 28, height: 26)
            }
            .buttonStyle(.plain)
            .offset(x: 132, y: 13)
            .accessibilityLabel(runControlLabel)
            .accessibilityIdentifier(runControlIdentifier)

            if state != .ready {
                Button {
                    viewModel.stop()
                } label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: 169, y: 14)
                .accessibilityLabel("Stop")
                .accessibilityIdentifier("workbench.toolbar.stop")

                Button {} label: {
                    Color.clear.frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .offset(x: 201, y: 13)
                .accessibilityLabel("Step Over")
                .accessibilityIdentifier("workbench.toolbar.stepOver")

                Button {} label: {
                    Color.clear.frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .offset(x: 235, y: 13)
                .accessibilityLabel("Step Into")
                .accessibilityIdentifier("workbench.toolbar.stepInto")

                Button {} label: {
                    Color.clear.frame(width: 28, height: 26)
                }
                .buttonStyle(.plain)
                .offset(x: 268, y: 13)
                .accessibilityLabel("Hot Reload")
                .accessibilityIdentifier("workbench.toolbar.hotReload")
            }
        }
        .frame(width: 302, height: 52, alignment: .topLeading)
        .offset(x: 572, y: 0)
    }

    @ViewBuilder
    private func runClusterVisibleControls(stepsOpacity: Double) -> some View {
        // Stop
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(MinkPalette.stop.color)
            .frame(width: 12, height: 12)
            .offset(x: 175, y: 20)

        // Step Over
        stepOverIcon
            .opacity(stepsOpacity)
            .offset(x: 204, y: 16)

        // Step Into
        stepIntoIcon
            .opacity(stepsOpacity)
            .offset(x: 238, y: 16)

        // Hot Reload
        WorkbenchIcon(
            .localFireDepartment,
            x: 271.5,
            y: 15.5,
            width: 21,
            height: 21,
            tint: MinkPalette.hotReload.color
        )
    }

    private var stepOverIcon: some View {
        ZStack(alignment: .topLeading) {
            MinkIcon(
                .stepDirection,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: WorkbenchColors.stepFill
            )
            .frame(width: 20, height: 20)

            Circle()
                .fill(WorkbenchColors.stepFill)
                .frame(width: 4, height: 4)
                .offset(x: 8, y: 12)
        }
        .frame(width: 20, height: 20, alignment: .topLeading)
    }

    private var stepIntoIcon: some View {
        ZStack(alignment: .topLeading) {
            MinkSVGPathParser.path(from: "M10 2v10m-4.5-4.5l4.5 4.5 4.5-4.5")
                .stroke(
                    WorkbenchColors.stepFill,
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 20, height: 20)

            Circle()
                .fill(WorkbenchColors.stepFill)
                .frame(width: 4, height: 4)
                .offset(x: 8, y: 15)
        }
        .frame(width: 20, height: 20, alignment: .topLeading)
    }

    // MARK: - Hit targets

    @ViewBuilder
    private func toolbarHitTargets(width: CGFloat) -> some View {
        transparentButton(
            x: 10, y: 14, width: 26, height: 24,
            label: "Back",
            identifier: "workbench.toolbar.back"
        ) {}

        transparentButton(
            x: 38, y: 14, width: 26, height: 24,
            label: "Forward",
            identifier: "workbench.toolbar.forward"
        ) {}

        transparentButton(
            x: 74, y: 22, width: 76, height: 26,
            label: "Branch \(viewModel.branchName)",
            identifier: "workbench.toolbar.branch"
        ) {}

        transparentButton(
            x: 170, y: 14, width: 100, height: 24,
            label: "Target \(viewModel.targetName)",
            identifier: "workbench.toolbar.target"
        ) {}

        transparentButton(
            x: 288, y: 14, width: 100, height: 24,
            label: "Destination \(viewModel.destinationName)",
            identifier: "workbench.toolbar.destination"
        ) {}

        transparentButton(
            x: width - 43, y: 14, width: 26, height: 24,
            label: "Search",
            identifier: "workbench.toolbar.search"
        ) {}
    }

    private func transparentButton(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: y)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
