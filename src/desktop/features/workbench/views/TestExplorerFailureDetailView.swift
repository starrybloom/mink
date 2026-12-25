import AppKit
import MinkDesignSystem
import SwiftUI

/// Bottom panel pinned inside the Test Explorer inspector: displays the live
/// active-test footer while a run is executing (`FIdMl`), or the selected test's
/// Failure / Output / Stack trace details (`EXoCS`, `VptoG`, `#112`, `#114`).
@MainActor
public struct TestExplorerFailureDetailView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    @State private var copiedTestID: String?
    @State private var copiedResetTask: Task<Void, Never>?

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    /// Formats a plain-text report of the selected test's failure, output, and
    /// stack trace for clipboard copy.
    public static func formattedFailureDetails(
        test: TestCaseIdentity,
        result: TestCaseResult
    ) -> String {
        var lines: [String] = []
        lines.append(test.displayName)
        let contextParts = [
            test.projectName.isEmpty ? nil : test.projectName,
            test.framework.isEmpty ? nil : test.framework,
            test.runner == .unknown ? nil : test.runner.displayName,
            test.className.isEmpty ? nil : test.className,
        ].compactMap { $0 }
        if !contextParts.isEmpty {
            lines.append("Target: \(contextParts.joined(separator: " · "))")
        }
        if let durationMs = result.durationMs {
            lines.append("Duration: \(TestExplorerViewSupport.formatDuration(milliseconds: durationMs))")
        }
        if result.outcome == .skipped {
            let reason = result.skipReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            lines.append(reason.isEmpty ? "Outcome: Skipped" : "Outcome: Skipped · \(reason)")
        }
        if let message = result.errorMessage, !message.isEmpty {
            lines.append("")
            lines.append("Error:")
            lines.append(message)
        }
        if let expected = result.expected, !expected.isEmpty {
            lines.append("Expected: \(expected)")
        }
        if let actual = result.actual, !actual.isEmpty {
            lines.append("Actual: \(actual)")
        }
        let output = result.outputText
        if !output.isEmpty {
            lines.append("")
            lines.append("Output:")
            lines.append(output)
        }
        if !result.stackFrames.isEmpty {
            lines.append("")
            lines.append("Stack trace:")
            for frame in result.stackFrames {
                let location = frame.displayLocation
                if frame.symbol.isEmpty {
                    lines.append("  at \(location)")
                } else if location.isEmpty {
                    lines.append("  at \(frame.symbol)")
                } else {
                    lines.append("  at \(frame.symbol) in \(location)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private var controller: TestExplorerController {
        viewModel.testExplorerController
    }

    public var body: some View {
        Group {
            if let activeRun = controller.activeRun, !activeRun.state.isTerminal {
                activeRunFooter(activeRun)
            } else if let test = controller.selectedTest,
                      let result = controller.selectedResult {
                selectedResultDetail(test: test, result: result)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(MinkPalette.rail.color)
    }

    // MARK: - Active Run Footer (`FIdMl`, ~78 pt)

    private func activeRunFooter(_ run: TestRunSnapshot) -> some View {
        let runningCase = run.results.first { $0.outcome == .running }
            ?? controller.latestResultsByTestID.values.first { $0.outcome == .running }
        let title = runningCase?.displayName
            ?? (run.scopeLabel.isEmpty ? "Running tests…" : run.scopeLabel)
        let elapsedMs = runningCase?.durationMs ?? run.durationMs
        let contextParts: [String] = [
            runningCase?.projectName,
            runningCase?.framework,
            runningCase.map { $0.runner.displayName },
            "\(TestExplorerViewSupport.formatDuration(milliseconds: elapsedMs)) elapsed",
        ].compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                MinkIcon(.loaderCircle, size: 14, tint: MinkPalette.link.color)
                    .accessibilityHidden(true)
                Text(title)
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("workbench.tests.activeFooter.title")
                Spacer(minLength: 0)
            }

            Text(contextParts.joined(separator: " · "))
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .accessibilityIdentifier("workbench.tests.activeFooter.context")

            Text("Cancel stops this test, clears queued tests and keeps completed outcomes.")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 78, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.activeFooter")
    }

    // MARK: - Failure / Output / Stack Trace Detail Panel (`EXoCS`, `VptoG`)

    private func selectedResultDetail(
        test: TestCaseIdentity,
        result: TestCaseResult
    ) -> some View {
        let contextParts = [
            test.projectName.isEmpty ? nil : test.projectName,
            test.framework.isEmpty ? nil : test.framework,
            test.runner == .unknown ? nil : test.runner.displayName,
            test.simpleClassName.isEmpty ? nil : test.simpleClassName,
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(test.displayName)
                    .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("workbench.tests.detail.title")

                Spacer(minLength: 4)

                if let durationMs = result.durationMs {
                    Text("Duration \(TestExplorerViewSupport.formatDuration(milliseconds: durationMs))")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .monospacedDigit()
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(MinkPalette.canvas.color)
                        )
                        .accessibilityIdentifier("workbench.tests.detail.duration")
                }

                copyDetailsButton(test: test, result: result)

                detailIconButton(
                    icon: .play,
                    label: "Run \(test.displayName)",
                    identifier: "workbench.tests.detail.run"
                ) {
                    controller.runSingleTest(test.id)
                }

                detailIconButton(
                    icon: .fileCode,
                    label: "Open declaration",
                    identifier: "workbench.tests.detail.openDeclaration"
                ) {
                    Task { await controller.openDeclaration(for: test.id, in: viewModel) }
                }
            }

            HStack(spacing: 6) {
                Text(contextParts.joined(separator: " · "))
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("workbench.tests.detail.context")

                Spacer(minLength: 4)

                if let navLabel = controller.failureNavigationLabel {
                    HStack(spacing: 4) {
                        Text(navLabel)
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .accessibilityIdentifier("workbench.tests.detail.failureCount")

                        detailIconButton(
                            icon: .chevronUp,
                            label: "Previous failure",
                            identifier: "workbench.tests.detail.prevFailure"
                        ) {
                            controller.selectPreviousFailure()
                        }

                        detailIconButton(
                            icon: .chevronDown,
                            label: "Next failure",
                            identifier: "workbench.tests.detail.nextFailure"
                        ) {
                            controller.selectNextFailure()
                        }
                    }
                }
            }

            detailTabsRow

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    switch controller.selectedFailureTab {
                    case .failure:
                        failureTabContent(result: result)
                    case .output:
                        outputTabContent(result: result)
                    case .stackTrace:
                        stackTraceTabContent(result: result)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 110, maxHeight: 210)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.detail")
    }

    private var detailTabsRow: some View {
        HStack(spacing: 16) {
            ForEach(TestFailureDetailTab.allCases) { tab in
                let isSelected = controller.selectedFailureTab == tab
                let tabTitle = tab == .stackTrace ? "Stack trace" : tab.title
                Button {
                    controller.selectedFailureTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Text(tabTitle)
                            .font(MinkTypography.font(
                                size: 13,
                                weight: isSelected ? .semibold : .regular,
                                family: .ui
                            ))
                            .foregroundStyle(isSelected ? MinkPalette.ink.color : MinkPalette.sub.color)
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(isSelected ? MinkPalette.link.color : Color.clear)
                            .frame(height: 2)
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tabTitle)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("workbench.tests.detail.tab.\(tab.rawValue)")
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func failureTabContent(result: TestCaseResult) -> some View {
        if result.outcome == .skipped {
            let reason = result.skipReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            HStack(alignment: .top, spacing: 6) {
                MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.warn.color)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text(reason.isEmpty ? "Test was skipped." : "Skipped · \(reason)")
                    .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.warn.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .accessibilityIdentifier("workbench.tests.detail.skipReason")
        }

        if let message = result.errorMessage, !message.isEmpty {
            Text(message)
                .font(MinkTypography.font(size: 13, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.fail.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityIdentifier("workbench.tests.detail.errorMessage")
        } else if result.outcome != .skipped {
            Text("No failure message recorded.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
        }

        if result.expected != nil || result.actual != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let expected = result.expected, !expected.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Expected:")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .frame(width: 60, alignment: .leading)
                        Text(expected)
                            .font(MinkTypography.font(size: 13, weight: .medium, family: .monospaced))
                            .foregroundStyle(MinkPalette.pass.color)
                            .textSelection(.enabled)
                    }
                    .accessibilityIdentifier("workbench.tests.detail.expected")
                }
                if let actual = result.actual, !actual.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Actual:")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .frame(width: 60, alignment: .leading)
                        Text(actual)
                            .font(MinkTypography.font(size: 13, weight: .medium, family: .monospaced))
                            .foregroundStyle(MinkPalette.fail.color)
                            .textSelection(.enabled)
                    }
                    .accessibilityIdentifier("workbench.tests.detail.actual")
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.canvas.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
        }

        if !result.stackFrames.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Stack trace")
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                    Spacer(minLength: 4)
                    Text("\(result.stackFrames.count) clickable \(result.stackFrames.count == 1 ? "frame" : "frames")")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                }

                ForEach(Array(result.stackFrames.prefix(3).enumerated()), id: \.offset) { index, frame in
                    stackFrameButton(frame: frame, index: index)
                }
            }
        }
    }

    @ViewBuilder
    private func outputTabContent(result: TestCaseResult) -> some View {
        let output = result.outputText
        if output.isEmpty {
            Text("No output captured for this test.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .accessibilityIdentifier("workbench.tests.detail.output.empty")
        } else {
            Text(output)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.ink.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.console.color)
                )
                .accessibilityIdentifier("workbench.tests.detail.output.text")
        }
    }

    @ViewBuilder
    private func stackTraceTabContent(result: TestCaseResult) -> some View {
        if result.stackFrames.isEmpty {
            Text("No stack frames available.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .accessibilityIdentifier("workbench.tests.detail.stack.empty")
        } else {
            HStack {
                Text("Stack trace")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 4)
                Text("\(result.stackFrames.count) clickable \(result.stackFrames.count == 1 ? "frame" : "frames")")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            }
            ForEach(Array(result.stackFrames.enumerated()), id: \.offset) { index, frame in
                stackFrameButton(frame: frame, index: index)
            }
        }
    }

    private func stackFrameButton(frame: TestStackFrame, index: Int) -> some View {
        let isClickable = !(frame.filePath?.isEmpty ?? true)
        return Button {
            guard isClickable else { return }
            Task { await controller.openStackFrame(frame, in: viewModel) }
        } label: {
            HStack(spacing: 8) {
                Text(frame.displayLocation)
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(isClickable ? MinkPalette.link.color : MinkPalette.sub.color)
                    .lineLimit(1)
                if !frame.symbol.isEmpty {
                    Text(frame.symbol)
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 22, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isClickable)
        .accessibilityLabel("\(frame.displayLocation) \(frame.symbol)")
        .accessibilityIdentifier("workbench.tests.detail.frame.\(index)")
    }

    private func copyDetailsButton(
        test: TestCaseIdentity,
        result: TestCaseResult
    ) -> some View {
        let isCopied = copiedTestID == test.id
        return Button {
            let formatted = Self.formattedFailureDetails(test: test, result: result)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(formatted, forType: .string)
            copiedTestID = test.id
            copiedResetTask?.cancel()
            copiedResetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1_500))
                guard !Task.isCancelled else { return }
                if copiedTestID == test.id {
                    copiedTestID = nil
                }
            }
        } label: {
            HStack(spacing: 4) {
                MinkIcon(
                    isCopied ? .check : .copy,
                    size: 13,
                    tint: isCopied ? MinkPalette.pass.color : MinkPalette.sub.color
                )
                if isCopied {
                    Text("Copied")
                        .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.pass.color)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, isCopied ? 5 : 0)
            .frame(minWidth: 22, minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isCopied ? "Copied failure details" : "Copy failure details")
        .accessibilityLabel("Copy failure details")
        .accessibilityValue(isCopied ? "Copied" : "")
        .accessibilityIdentifier("workbench.tests.failure.copy")
    }

    private func detailIconButton(
        icon: MinkIconName,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkIcon(icon, size: 13, tint: MinkPalette.sub.color)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
