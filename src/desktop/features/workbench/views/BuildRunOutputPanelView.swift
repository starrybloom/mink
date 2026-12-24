import MinkDesignSystem
import SwiftUI

/// Build / Output panel (`U5HftC`, #93, #95, #96, #99): concurrent and recent
/// operation selector plus a bounded, per-operation transcript with outcome
/// pill, truncation notice, and contextual footer.
@MainActor
public struct BuildRunOutputPanelView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    @Bindable private var buildRun: BuildRunController
    public let width: CGFloat
    public let height: CGFloat
    public let topInset: CGFloat
    public let scale: CGFloat

    private static let sidebarWidth: CGFloat = 230
    private static let headerHeight: CGFloat = 34
    private static let truncationHeight: CGFloat = 34
    private static let footerHeight: CGFloat = 30
    private static let maximumDisplayedLines = 4096

    public init(
        viewModel: WorkbenchViewModel,
        buildRun: BuildRunController,
        width: CGFloat,
        height: CGFloat,
        topInset: CGFloat,
        scale: CGFloat = 1
    ) {
        self.viewModel = viewModel
        self.buildRun = buildRun
        self.width = width
        self.height = height
        self.topInset = topInset
        self.scale = scale
    }

    private var s: CGFloat { max(0.5, scale) }
    private var bodyTop: CGFloat { min(max(0, topInset), height) }
    private var bodyHeight: CGFloat { max(0, height - bodyTop) }
    private var sidebarWidth: CGFloat {
        let baseWidth = Self.sidebarWidth * s
        let maxAdaptive = min(320 * s, width * 0.36)
        guard maxAdaptive > baseWidth else { return min(baseWidth, width) }
        let titleFont = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let detailFont = MinkTypography.nsFont(size: 11 * s, weight: .regular, family: .ui)
        var widest = baseWidth
        for operation in buildRun.concurrentOperations {
            let t = ceil(MinkTypography.measuredTextWidth(activeOperationTitle(operation), font: titleFont))
            let d = ceil(MinkTypography.measuredTextWidth(activeOperationDetail(operation), font: detailFont))
            widest = max(widest, max(t, d) + 52 * s)
        }
        for operation in buildRun.recentOperations {
            let title = "\(operation.kind.title) · \(operation.capturedProfileName ?? operation.capturedTargetName)"
            let t = ceil(MinkTypography.measuredTextWidth(title, font: titleFont))
            let d = ceil(MinkTypography.measuredTextWidth(recentOperationDetail(operation), font: detailFont))
            widest = max(widest, max(t, d) + 52 * s)
        }
        return min(max(baseWidth, ceil(widest)), maxAdaptive)
    }
    private var rightWidth: CGFloat { max(0, width - sidebarWidth) }
    private var selectedOperation: BuildRunOperation? { buildRun.selectedOperation }
    private var selectedTranscript: BuildRunTranscript? { buildRun.selectedTranscript }
    private var showsTruncation: Bool { selectedTranscript?.isTruncated == true }
    private var transcriptTop: CGFloat {
        bodyTop + Self.headerHeight * s + (showsTruncation ? Self.truncationHeight * s : 0)
    }
    private var footerTop: CGFloat { max(bodyTop, height - Self.footerHeight * s) }
    private var transcriptHeight: CGFloat { max(0, footerTop - transcriptTop) }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.console.color)
                .frame(width: width, height: bodyHeight)
                .offset(y: bodyTop)
                .accessibilityHidden(true)

            operationsSidebar
            transcriptArea
            headerAndOutcome
            if showsTruncation { truncationBanner }
            footerBar
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.output")
    }

    // MARK: - Operations sidebar

    private var operationsSidebar: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.rail.color)
                .frame(width: sidebarWidth, height: bodyHeight)
                .offset(y: bodyTop)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: bodyHeight)
                .offset(x: sidebarWidth - 1, y: bodyTop)
                .accessibilityHidden(true)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    sidebarHeader("CONCURRENT")
                        .padding(.top, 12 * s)

                    if buildRun.concurrentOperations.isEmpty {
                        sidebarEmptyLabel("No active operations")
                    } else {
                        ForEach(
                            buildRun.concurrentOperations.map { (id: "active-\($0.id)", operation: $0) },
                            id: \.id
                        ) { entry in
                            activeOperationRow(entry.operation)
                        }
                    }

                    sidebarHeader("RECENT")
                        .padding(.top, 14 * s)

                    if buildRun.recentOperations.isEmpty {
                        sidebarEmptyLabel("No completed operations")
                    } else {
                        ForEach(
                            buildRun.recentOperations.map {
                                (id: "recent-\($0.id)-\($0.state.rawValue)", operation: $0)
                            },
                            id: \.id
                        ) { entry in
                            recentOperationRow(entry.operation)
                        }
                    }
                }
                .padding(.bottom, 10 * s)
                .frame(width: sidebarWidth - 1, alignment: .leading)
            }
            .frame(width: sidebarWidth - 1, height: bodyHeight, alignment: .topLeading)
            .offset(y: bodyTop)
        }
        .frame(width: sidebarWidth, height: height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.output.sidebar")
    }

    private func sidebarHeader(_ title: String) -> some View {
        MinkCrispText(
            title,
            size: 10 * s,
            weight: .regular,
            family: .monospaced,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 14 * s)
        .padding(.bottom, 6 * s)
    }

    private func sidebarEmptyLabel(_ text: String) -> some View {
        MinkCrispText(
            text,
            size: 11 * s,
            weight: .regular,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 14 * s)
        .padding(.vertical, 4 * s)
    }

    private func activeOperationRow(_ operation: BuildRunOperation) -> some View {
        let selected = buildRun.selectedTranscriptOperationID == operation.id
        let title = activeOperationTitle(operation)
        let detail = activeOperationDetail(operation)
        let icon: MinkIconName
        switch operation.kind {
        case .run: icon = .play
        case .build: icon = .hammer
        case .restore: icon = .loaderCircle
        }
        return operationRow(
            operation: operation,
            selected: selected,
            icon: icon,
            iconTint: MinkPalette.link.color,
            title: title,
            detail: detail,
            titleWeight: .medium
        )
        .id("active-\(operation.id)-\(operation.state.rawValue)")
    }

    private func recentOperationRow(_ operation: BuildRunOperation) -> some View {
        let selected = buildRun.selectedTranscriptOperationID == operation.id
        let icon: MinkIconName
        let tint: Color
        switch operation.state {
        case .succeeded, .exited, .stopped:
            icon = .circleCheck
            tint = MinkPalette.pass.color
        case .cancelled:
            icon = .triangleAlert
            tint = MinkPalette.warn.color
        case .failed, .launchFailed, .running:
            icon = .circleX
            tint = MinkPalette.fail.color
        }
        let title = "\(operation.kind.title) · \(operation.capturedProfileName ?? operation.capturedTargetName)"
        let detail = recentOperationDetail(operation)
        return operationRow(
            operation: operation,
            selected: selected,
            icon: icon,
            iconTint: tint,
            title: title,
            detail: detail,
            titleWeight: .regular
        )
        .id("recent-\(operation.id)-\(operation.state.rawValue)")
    }

    private func recentOperationDetail(_ operation: BuildRunOperation) -> String {
        let duration = Self.durationLabel(ms: operation.elapsedMs)
        switch (operation.kind, operation.state) {
        case (.build, .succeeded):
            let parts = [
                operation.capturedConfiguration?.title,
                operation.capturedFramework,
                duration,
            ].compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            return parts.joined(separator: " · ")
        case (.restore, .succeeded):
            return "\(duration) · completed"
        default:
            return "\(duration) · \(operation.state.title.lowercased())"
        }
    }

    private func activeOperationTitle(_ operation: BuildRunOperation) -> String {
        "\(operation.kind.title) · \(operation.capturedProfileName ?? operation.capturedTargetName)"
    }

    private func activeOperationDetail(_ operation: BuildRunOperation) -> String {
        switch operation.kind {
        case .run:
            return "\(operation.capturedTargetName) · Session \(operation.sessionTag ?? "")"
        case .restore, .build:
            let configuration = operation.capturedConfiguration?.title ?? ""
            let framework = operation.capturedFramework ?? "All"
            return "\(configuration) · \(framework)"
        }
    }

    private func operationRow(
        operation: BuildRunOperation,
        selected: Bool,
        icon: MinkIconName,
        iconTint: Color,
        title: String,
        detail: String,
        titleWeight: MinkTypography.Weight
    ) -> some View {
        Button {
            buildRun.selectTranscript(id: operation.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                MinkIcon(
                    icon,
                    size: 15 * s,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: iconTint
                )
                .padding(.top, 3 * s)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3 * s) {
                    MinkCrispText(
                        title,
                        size: 12 * s,
                        weight: titleWeight,
                        color: MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    MinkCrispText(
                        detail,
                        size: 11 * s,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8 * s)
            .padding(.vertical, 8 * s)
            .frame(minHeight: 48 * s, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(selected ? MinkPalette.selection.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6 * s)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.output.op.\(operation.id)")
    }

    // MARK: - Header and outcome

    private var headerAndOutcome: some View {
        ZStack(alignment: .topLeading) {
            if let operation = selectedOperation {
                let spec = outcomeSpec(for: operation)
                let outcomeFont = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
                let outcomeWidth = 15 * s + 5 * s + ceil(MinkTypography.measuredTextWidth(spec.label, font: outcomeFont)) + 8 * s
                MinkCrispText(
                    transcriptTitle(for: operation),
                    size: 13 * s,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                .frame(width: max(0, rightWidth - 40 * s - outcomeWidth - 12 * s), alignment: .leading)
                .offset(x: sidebarWidth + 20 * s, y: bodyTop + 10 * s)
                .accessibilityIdentifier("buildRun.output.title")

                outcomePill(for: operation)
                    .frame(maxWidth: rightWidth - 40 * s, alignment: .trailing)
                    .offset(x: sidebarWidth + 20 * s, y: bodyTop + 10 * s)
            } else {
                MinkCrispText(
                    "Output",
                    size: 13 * s,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                .offset(x: sidebarWidth + 20 * s, y: bodyTop + 10 * s)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func transcriptTitle(for operation: BuildRunOperation) -> String {
        var parts: [String] = [operation.kind.title, operation.capturedTargetName]
        switch operation.kind {
        case .restore:
            if let framework = operation.capturedFramework, !framework.isEmpty {
                parts.append(framework)
            }
        case .build:
            if let configuration = operation.capturedConfiguration {
                parts.append(configuration.title)
            }
            if let framework = operation.capturedFramework, !framework.isEmpty {
                parts.append(framework)
            }
        case .run:
            if let framework = operation.capturedFramework, !framework.isEmpty {
                parts.append(framework)
            }
            if let profile = operation.capturedProfileName, !profile.isEmpty {
                parts.append(profile)
            }
            if let tag = operation.sessionTag, !tag.isEmpty {
                parts.append("Session \(tag)")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func outcomeSpec(for operation: BuildRunOperation) -> (label: String, icon: MinkIconName, tint: Color) {
        switch operation.kind {
        case .restore:
            switch operation.state {
            case .running: return ("Restoring…", .loaderCircle, MinkPalette.link.color)
            case .succeeded: return ("Restore succeeded", .circleCheck, MinkPalette.pass.color)
            case .failed, .launchFailed: return ("Restore failed", .circleX, MinkPalette.fail.color)
            case .cancelled: return ("Restore cancelled", .triangleAlert, MinkPalette.warn.color)
            case .exited, .stopped: return ("Restore succeeded", .circleCheck, MinkPalette.pass.color)
            }
        case .build:
            switch operation.state {
            case .running: return ("Building…", .loaderCircle, MinkPalette.link.color)
            case .succeeded: return ("Build succeeded", .circleCheck, MinkPalette.pass.color)
            case .failed, .launchFailed: return ("Build failed", .circleX, MinkPalette.fail.color)
            case .cancelled: return ("Build cancelled", .triangleAlert, MinkPalette.warn.color)
            case .exited, .stopped: return ("Build succeeded", .circleCheck, MinkPalette.pass.color)
            }
        case .run:
            switch operation.state {
            case .running: return ("Running", .play, MinkPalette.link.color)
            case .exited, .stopped: return ("Run ended", .circleCheck, MinkPalette.pass.color)
            case .cancelled: return ("Run ended", .triangleAlert, MinkPalette.warn.color)
            case .launchFailed, .failed: return ("Launch failed", .circleX, MinkPalette.fail.color)
            case .succeeded: return ("Run ended", .circleCheck, MinkPalette.pass.color)
            }
        }
    }

    private func outcomePill(for operation: BuildRunOperation) -> some View {
        let spec = outcomeSpec(for: operation)
        return HStack(spacing: 5 * s) {
            MinkIcon(
                spec.icon,
                size: 15 * s,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: spec.tint
            )
            .accessibilityHidden(true)
            MinkCrispText(
                spec.label,
                size: 12 * s,
                weight: .medium,
                color: MinkPalette.ink.color,
                lineLimit: 1,
                accessibilityHidden: true
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spec.label)
        .accessibilityIdentifier("buildRun.output.outcome")
    }

    // MARK: - Truncation banner

    private var truncationBanner: some View {
        let notice = selectedTranscript?.truncationNotice
            ?? "Earlier output omitted — transcript exceeded the 4,096-line cap. Recent output and final outcome are kept."
        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .frame(maxHeight: .infinity, alignment: .bottom)
            HStack(spacing: 8) {
                MinkIcon(
                    .triangleAlert,
                    size: 14 * s,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    notice,
                    size: 12 * s,
                    weight: .regular,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16 * s)
        }
        .frame(width: rightWidth, height: Self.truncationHeight * s)
        .offset(x: sidebarWidth, y: bodyTop + Self.headerHeight * s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.output.truncationBanner")
    }

    // MARK: - Transcript

    private var transcriptArea: some View {
        ZStack(alignment: .topLeading) {
            if let operation = selectedOperation, let transcript = selectedTranscript {
                transcriptLines(transcript, operation: operation)
            } else if selectedOperation == nil {
                emptyState
            } else {
                emptyTranscriptState
            }
        }
        .frame(width: rightWidth, height: transcriptHeight, alignment: .topLeading)
        .offset(x: sidebarWidth, y: transcriptTop)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.output.transcript")
    }

    private func transcriptLines(
        _ transcript: BuildRunTranscript,
        operation: BuildRunOperation
    ) -> some View {
        let lines = transcript.lines.count > Self.maximumDisplayedLines
            ? Array(transcript.lines.suffix(Self.maximumDisplayedLines))
            : transcript.lines
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2 * s) {
                ForEach(lines) { line in
                    transcriptLine(line, operation: operation)
                }
            }
            .padding(.horizontal, 18 * s)
            .padding(.vertical, 8 * s)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }

    enum LineKind: Equatable {
        case pass
        case fail
        case warn
        case progress
        case normal
    }

    private func transcriptLine(_ line: BuildRunTranscriptLine, operation: BuildRunOperation) -> some View {
        let kind = Self.lineKind(
            for: line.text,
            stream: line.stream,
            isRunning: operation.state == .running
        )
        let tint: Color
        switch kind {
        case .pass: tint = MinkPalette.pass.color
        case .fail: tint = MinkPalette.fail.color
        case .warn: tint = MinkPalette.warn.color
        case .progress: tint = MinkPalette.link.color
        case .normal: tint = MinkPalette.code.color
        }
        let streamTag = line.stream == .stderr ? "err" : "out"
        let streamTint: Color
        if line.stream == .stderr {
            streamTint = kind == .warn ? MinkPalette.warn.color : MinkPalette.fail.color
        } else {
            streamTint = MinkPalette.sub.color
        }
        return HStack(alignment: .top, spacing: 8 * s) {
            MinkCrispText(
                streamTag,
                size: 11 * s,
                weight: .regular,
                family: .monospaced,
                color: streamTint,
                lineLimit: 1,
                accessibilityHidden: true
            )
            .frame(width: 28 * s, alignment: .leading)

            MinkCrispText(
                line.text,
                size: 12 * s,
                weight: .regular,
                family: .monospaced,
                color: tint,
                horizontalAlignment: .leading,
                lineLimit: nil,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .textSelection(.enabled)
            .help(line.text)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(streamTag), \(line.text)")
        .accessibilityIdentifier("buildRun.output.line.\(line.seq)")
    }

    static func lineKind(for text: String, stream: BuildRunOutputStream, isRunning: Bool) -> LineKind {
        let lowered = text.lowercased()
        let trimmed = lowered.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("Build succeeded")
            || text.contains("Process exited with code 0")
            || text.contains("Restore succeeded") {
            return .pass
        }
        if text.contains("FAILED")
            || text.contains("Restore failed")
            || text.contains("Failed to launch")
            || lowered.contains("could not be resolved") {
            return .fail
        }
        if let summaryKind = msbuildSummaryLineKind(trimmed) {
            return summaryKind
        }
        if hasNonZeroDiagnostic(lowered, noun: "error") || lowered.contains("failed") {
            return .fail
        }
        if hasNonZeroDiagnostic(lowered, noun: "warning")
            || lowered.contains("warn:")
            || lowered.contains("cancelled")
            || lowered.contains("retry scheduled") {
            return .warn
        }
        if lowered.contains("restoring packages")
            || lowered.contains("compiling")
            || lowered.contains("installing ")
            || lowered.contains("launching ") {
            return .progress
        }
        if isRunning, stream == .stderr {
            return .warn
        }
        return .normal
    }

    private static func msbuildSummaryLineKind(_ trimmedLowered: String) -> LineKind? {
        let parts = trimmedLowered.split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2, let count = Int(parts[0]) else { return nil }
        let label = parts[1]
        if label == "warning(s)" || label == "warnings" || label == "warning" {
            return count == 0 ? .normal : .warn
        }
        if label == "error(s)" || label == "errors" || label == "error" {
            return count == 0 ? .normal : .fail
        }
        return nil
    }

    private static func hasNonZeroDiagnostic(_ lowered: String, noun: String) -> Bool {
        if !lowered.contains(noun) { return false }
        let tokens = lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        var sawZeroMatch = false
        for (index, token) in tokens.enumerated() {
            let matchesNoun = token == noun || token == "\(noun)s"
            guard matchesNoun else { continue }
            if index > 0, tokens[index - 1] == "0" {
                sawZeroMatch = true
                continue
            }
            return true
        }
        return !sawZeroMatch
    }

    private var emptyState: some View {
        VStack(spacing: 8 * s) {
            MinkIcon(
                .hammer,
                size: 16 * s,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.sub.color
            )
            MinkCrispText(
                "No build or run output yet",
                size: 13 * s,
                weight: .medium,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center,
                lineLimit: 1
            )
            MinkCrispText(
                "Restore Dependencies or Build to start a transcript.",
                size: 12 * s,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center,
                lineLimit: 1
            )
            HStack(spacing: 8 * s) {
                Button {
                    buildRun.requestRestore()
                } label: {
                    MinkCrispText(
                        "Restore Dependencies",
                        size: 11 * s,
                        weight: .medium,
                        color: MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .padding(.horizontal, 10 * s)
                    .frame(height: 26 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.bar.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Restore Dependencies")
                .accessibilityIdentifier("buildRun.output.empty.restore")

                Button {
                    buildRun.requestBuild()
                } label: {
                    MinkCrispText(
                        "Build",
                        size: 11 * s,
                        weight: .medium,
                        color: MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .padding(.horizontal, 12 * s)
                    .frame(height: 26 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.bar.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Build")
                .accessibilityIdentifier("buildRun.output.empty.build")
            }
            .padding(.top, 2 * s)
        }
        .padding(.horizontal, 18 * s)
        .frame(width: rightWidth, height: transcriptHeight, alignment: .center)
    }

    private var emptyTranscriptState: some View {
        MinkCrispText(
            "Waiting for output…",
            size: 12 * s,
            weight: .regular,
            color: MinkPalette.sub.color,
            horizontalAlignment: .center,
            lineLimit: 1
        )
        .frame(width: rightWidth, height: transcriptHeight, alignment: .center)
    }

    // MARK: - Contextual footer

    private struct FooterSpec {
        let message: String
        let color: Color
        let actionLabel: String?
        let actionTint: Color
        let action: (() -> Void)?
    }

    private func footerSpec() -> FooterSpec? {
        guard let operation = selectedOperation else { return nil }
        let target = operation.capturedTargetName
        switch operation.kind {
        case .restore:
            switch operation.state {
            case .running:
                return FooterSpec(
                    message: "Restoring \(target)…",
                    color: MinkPalette.sub.color,
                    actionLabel: "Cancel Restore",
                    actionTint: MinkPalette.link.color,
                    action: { buildRun.cancelOperation(id: operation.id) }
                )
            case .failed:
                return FooterSpec(
                    message: "Restore failed · No build was started.",
                    color: MinkPalette.fail.color,
                    actionLabel: "Retry Restore",
                    actionTint: MinkPalette.fail.color,
                    action: { buildRun.retryOperation(id: operation.id) }
                )
            case .cancelled:
                return FooterSpec(
                    message: "Restore cancelled · No build was started.",
                    color: MinkPalette.warn.color,
                    actionLabel: "Retry Restore",
                    actionTint: MinkPalette.warn.color,
                    action: { buildRun.retryOperation(id: operation.id) }
                )
            case .succeeded, .exited, .stopped, .launchFailed:
                return FooterSpec(
                    message: "Restore succeeded · \(target) is ready to build.",
                    color: MinkPalette.sub.color,
                    actionLabel: nil,
                    actionTint: MinkPalette.link.color,
                    action: nil
                )
            }
        case .build:
            let configuration = operation.capturedConfiguration?.title ?? "Debug"
            let framework = operation.capturedFramework ?? "All"
            switch operation.state {
            case .running:
                var message = "Building \(target) · \(configuration) · \(framework) · target captured for this build"
                if buildRun.pickerChangedDuringActiveBuild {
                    message += " · Picker changed for next build"
                }
                return FooterSpec(
                    message: message,
                    color: MinkPalette.sub.color,
                    actionLabel: "Cancel Build",
                    actionTint: MinkPalette.link.color,
                    action: { buildRun.cancelOperation(id: operation.id) }
                )
            case .failed:
                let errors = operation.errorCount == 1 ? "1 error" : "\(operation.errorCount) errors"
                let warnings = operation.warningCount == 1 ? "1 warning" : "\(operation.warningCount) warnings"
                return FooterSpec(
                    message: "Build failed · \(errors) · \(warnings)",
                    color: MinkPalette.fail.color,
                    actionLabel: "View Issues",
                    actionTint: MinkPalette.link.color,
                    action: {
                        viewModel.bottomPanelVisible = true
                        viewModel.selectBottomPanelTab(.issues)
                    }
                )
            case .cancelled:
                return FooterSpec(
                    message: "Build cancelled · No new \(target) output was written.",
                    color: MinkPalette.warn.color,
                    actionLabel: "Build Again",
                    actionTint: MinkPalette.ink.color,
                    action: { buildRun.retryOperation(id: operation.id) }
                )
            case .succeeded:
                if selectedTranscript?.isTruncated == true {
                    return FooterSpec(
                        message: "Transcript capped at 4,096 lines · recent output kept",
                        color: MinkPalette.sub.color,
                        actionLabel: nil,
                        actionTint: MinkPalette.link.color,
                        action: nil
                    )
                }
                return FooterSpec(
                    message: "Build succeeded · \(target) is ready.",
                    color: MinkPalette.sub.color,
                    actionLabel: nil,
                    actionTint: MinkPalette.link.color,
                    action: nil
                )
            case .exited, .stopped, .launchFailed:
                return FooterSpec(
                    message: "Build failed · \(operation.errorCount) errors · \(operation.warningCount) warnings",
                    color: MinkPalette.fail.color,
                    actionLabel: "Build Again",
                    actionTint: MinkPalette.ink.color,
                    action: { buildRun.retryOperation(id: operation.id) }
                )
            }
        case .run:
            switch operation.state {
            case .running:
                return FooterSpec(
                    message: "Session \(operation.sessionTag ?? "") · PID \(operation.pid ?? 0) · stdout/stderr streaming without debugger",
                    color: MinkPalette.sub.color,
                    actionLabel: "Stop",
                    actionTint: MinkPalette.fail.color,
                    action: {
                        if buildRun.activeRunOperation?.id == operation.id {
                            buildRun.stopActiveRun()
                        } else {
                            buildRun.cancelOperation(id: operation.id)
                        }
                    }
                )
            case .exited, .stopped, .cancelled, .succeeded:
                return FooterSpec(
                    message: "Run session \(operation.sessionTag ?? "") ended · exit code \(operation.exitCode ?? 0) · Run is ready again.",
                    color: MinkPalette.pass.color,
                    actionLabel: "Run Again",
                    actionTint: MinkPalette.link.color,
                    action: { buildRun.retryOperation(id: operation.id) }
                )
            case .launchFailed, .failed:
                return FooterSpec(
                    message: "Launch failed · No process was started · Run is ready for retry.",
                    color: MinkPalette.fail.color,
                    actionLabel: "Retry Run",
                    actionTint: MinkPalette.pass.color,
                    action: { buildRun.retryOperation(id: operation.id) }
                )
            }
        }
    }

    @ViewBuilder
    private var footerBar: some View {
        let spec = footerSpec()
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityHidden(true)

            if let spec {
                HStack(spacing: 10 * s) {
                    MinkCrispText(
                        spec.message,
                        size: 12 * s,
                        weight: .regular,
                        color: spec.color,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("buildRun.output.footerMessage")

                    if let actionLabel = spec.actionLabel, let action = spec.action {
                        Button(action: action) {
                            MinkCrispText(
                                actionLabel,
                                size: 12 * s,
                                weight: .medium,
                                color: spec.actionTint,
                                lineLimit: 1,
                                accessibilityHidden: true
                            )
                            .padding(.horizontal, 8 * s)
                            .frame(height: 22 * s)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(actionLabel)
                        .accessibilityIdentifier("buildRun.output.footerAction")
                    }
                }
                .padding(.horizontal, 18 * s)
            }
        }
        .frame(width: rightWidth, height: Self.footerHeight * s)
        .offset(x: sidebarWidth, y: footerTop)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.output.footer")
    }

    private static func durationLabel(ms: UInt64) -> String {
        String(format: "%.1f s", Double(ms) / 1000.0)
    }
}
