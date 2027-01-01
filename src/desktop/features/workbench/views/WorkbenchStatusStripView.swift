import AppKit
import MinkDesignSystem
import SwiftUI

/// Selects the legacy 26pt Domain 03/04 status strip or the interactive
/// checkpoint status strip (`ZJ0vq`, 24pt default with Output/Properties/Zoom
/// controls and status-detail trigger).
public enum WorkbenchStatusStripStyle: Sendable, Equatable {
    case legacy
    case checkpoint
}

/// Full-width global status bar. Legacy mode matches the 26pt `Shell / Status`
/// component (`ZJ0vq` / `I1REy2`); checkpoint mode matches the 24pt Board 10
/// strip with live Output, Properties, Zoom, and status-detail controls.
@MainActor
public struct WorkbenchStatusStripView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let style: WorkbenchStatusStripStyle
    public let height: CGFloat
    public let metricsText: String?
    public let metricsX: CGFloat?
    public let isZoomHighlighted: Bool
    /// Drives the document language-service popover rendered by the hosting
    /// Workbench shell when the user clicks the run status.
    public let languageServicePopoverPresented: Binding<Bool>?
    /// Optional handler invoked when the user switches the active document's
    /// language mode from the status strip (`#84–#89`).
    public let onSelectLanguage: ((DocumentLanguage) -> Void)?

    public init(
        viewModel: WorkbenchViewModel,
        style: WorkbenchStatusStripStyle = .legacy,
        height: CGFloat = MinkMetrics.statusStripHeight,
        metricsText: String? = nil,
        metricsX: CGFloat? = nil,
        isZoomHighlighted: Bool = false,
        languageServicePopoverPresented: Binding<Bool>? = nil,
        onSelectLanguage: ((DocumentLanguage) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.style = style
        self.height = height
        self.metricsText = metricsText
        self.metricsX = metricsX
        self.isZoomHighlighted = isZoomHighlighted
        self.languageServicePopoverPresented = languageServicePopoverPresented
        self.onSelectLanguage = onSelectLanguage
    }

    public var body: some View {
        switch style {
        case .legacy:
            legacyBody
        case .checkpoint:
            checkpointBody
        }
    }

    private var runStatus: some View {
        WorkspaceActivityLabel(activity: viewModel.workspaceActivity, width: 86, strip: true)
            .offset(x: 7, y: -1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(viewModel.workspaceActivity.rawValue)
            .accessibilityIdentifier("workbench.status.ready")
    }

    /// Returns the horizontal shift applied to Output/Properties/Zoom when a
    /// live build/run outcome replaces the leading status slot.
    public static func leadingStatusShift(
        for buildRun: BuildRunController?,
        availableWidth: CGFloat? = nil
    ) -> CGFloat {
        guard let buildRun, let cue = buildRunCuePresentation(for: buildRun) else {
            return 0
        }
        let maxShift: CGFloat
        if let availableWidth {
            maxShift = max(0, availableWidth - 385 - 260)
        } else {
            maxShift = cue.width
        }
        return min(maxShift, max(0, cue.width - 86))
    }

    // MARK: - Legacy 26pt status strip

    private var legacyBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height: CGFloat = self.height
            let document = viewModel.activeDocument
            let buildRun = viewModel.buildRun
            let buildRunCue = buildRun.flatMap(Self.buildRunCuePresentation(for:))
            let shift = Self.leadingStatusShift(for: buildRun, availableWidth: width)
            let buildStatus = buildRun == nil ? legacyBuildStatus : nil
            let hasDocument = document != nil
            let zoomIcon: MinkIconName = hasDocument ? .lucideType : .lucideMonitor

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.statusBar.color)
                    .frame(width: width, height: height)

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 0)

                if let buildRunCue {
                    buildRunStatusCue(cue: buildRunCue, width: 86 + shift, height: height)
                } else {
                    runStatus
                }

                // Output toggle
                WorkbenchIcon(
                    .lucidePanelBottom,
                    x: 98 + shift,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Output",
                    x: 120 + shift,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )

                // Properties toggle
                WorkbenchIcon(
                    .panelRight,
                    x: 186 + shift,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Properties",
                    x: 208 + shift,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )

                // 84pt zoom control
                Rectangle()
                    .fill(MinkPalette.statusBar.color)
                    .frame(width: 84, height: 24)
                    .offset(x: 289 + shift, y: 0)
                WorkbenchIcon(
                    zoomIcon,
                    x: 295 + shift,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "\(viewModel.displayedZoomPercent)%",
                    x: 315 + shift,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .chevronUp,
                    x: 354 + shift,
                    y: 6,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                Button {} label: {
                    Color.clear.frame(width: 84, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: 289 + shift, y: 0)
                .accessibilityLabel("Zoom \(viewModel.displayedZoomPercent)%")
                .accessibilityIdentifier("workbench.status.zoom")

                // Build result and diagnostics (only when a real build outcome exists)
                if let buildStatus {
                    WorkbenchIcon(
                        buildStatus.succeeded ? .circleCheck : .circleX,
                        x: 398,
                        y: 5,
                        width: 14,
                        height: 14,
                        tint: buildStatus.succeeded ? MinkPalette.pass.color : MinkPalette.fail.color
                    )
                    WorkbenchLabel(
                        text: buildStatus.label,
                        x: 419,
                        y: 4,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color
                    )
                    .accessibilityLabel(buildStatus.label)
                    .accessibilityIdentifier("workbench.status.build")

                    WorkbenchIcon(
                        .circleX,
                        x: 537,
                        y: 5,
                        width: 15,
                        height: 15,
                        tint: MinkPalette.sub.color
                    )
                    WorkbenchLabel(
                        text: "\(buildStatus.errors)",
                        x: 557,
                        y: 4,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color
                    )
                    .accessibilityLabel("\(buildStatus.errors) errors")
                    .accessibilityIdentifier("workbench.status.errors")

                    WorkbenchIcon(
                        .triangleAlert,
                        x: 580,
                        y: 5,
                        width: 15,
                        height: 15,
                        tint: MinkPalette.sub.color
                    )
                    WorkbenchLabel(
                        text: "\(buildStatus.warnings)",
                        x: 601,
                        y: 4,
                        font: WorkbenchNSFonts.ui12Regular,
                        color: MinkPalette.sub.color
                    )
                    .accessibilityLabel("\(buildStatus.warnings) warnings")
                    .accessibilityIdentifier("workbench.status.warnings")
                }

                // Active-document details are derived from the live document and
                // hidden entirely when no document is selected (#777).
                if let document {
                    let fullMetrics = document.statusMetricsText
                    let text = document.statusDocumentMetrics.joined(separator: String(repeating: " ", count: 7))
                    let metricsFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
                    let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let minMetricsX = 289 + shift + 84 + 16
                    let metricsX: CGFloat = buildRunCue != nil
                        ? max(minMetricsX, width - measuredWidth - 12)
                        : (buildStatus == nil
                            ? max(385, width - measuredWidth - 12)
                            : max(385, width - 405))
                    let availableWidth = max(0, width - metricsX - 12)

                    WorkbenchLabel(
                        text: text,
                        x: metricsX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: MinkPalette.sub.color,
                        width: availableWidth < measuredWidth ? availableWidth : nil,
                        alignment: .leading,
                        truncationMode: .head
                    )
                    .help(fullMetrics)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(fullMetrics)
                    .accessibilityValue(fullMetrics)
                    .accessibilityIdentifier("workbench.status.metrics")
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    // MARK: - Checkpoint 24pt status strip

    private var checkpointBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = self.height
            let hasDocument = viewModel.activeDocument != nil
            let buildRun = viewModel.buildRun
            let zoomIcon: MinkIconName = hasDocument ? .lucideType : .lucideMonitor
            let zoomHighlighted = isZoomHighlighted || viewModel.isZoomPopoverOpen
            let outputActive = viewModel.bottomPanelVisible
            let inspectorActive = viewModel.isInspectorVisible && viewModel.selectedRightRailTab == .properties
            let languagePresentation = viewModel.languageStatus.presentation()
            let resolvedAnchorX = Self.resolvedMetricsX(
                width: width,
                metricsX: metricsX,
                document: viewModel.activeDocument
            )
            let debugCue = Self.debugStatusCuePresentation(for: viewModel.debugController)
            let buildRunCue = debugCue == nil ? buildRun.flatMap(Self.buildRunCuePresentation(for:)) : nil
            // The trailing metrics keep their full width while there is room (#990).
            let metricsWidth: CGFloat = viewModel.activeDocument.map { document in
                let font = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
                let text = resolvedMetricsText(document: document, override: metricsText)
                return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
            } ?? 0
            let shift: CGFloat = {
                if let debugCue {
                    let maxShift = max(0, width - 385 - max(260, metricsWidth + 12))
                    return min(maxShift, max(0, debugCue.width - 86))
                }
                return Self.leadingStatusShift(for: buildRun, availableWidth: width)
            }()
            let leftBound = (buildRunCue != nil || debugCue != nil) ? 289 + shift + 84 + 16 : 380
            let metricsAnchorX = metricsX
                ?? max(leftBound, min(resolvedAnchorX, width - 12 - metricsWidth))
            let barFillColor: Color = {
                if let debugCue {
                    return debugCue.isPausedOrHistorical
                        ? MinkPalette.warn.color.opacity(0.18)
                        : MinkPalette.link.color.opacity(0.10)
                }
                return MinkPalette.bar.color
            }()
            let topLineColor: Color = {
                if let debugCue {
                    return debugCue.isPausedOrHistorical
                        ? MinkPalette.warn.color.opacity(0.65)
                        : MinkPalette.link.color.opacity(0.45)
                }
                return MinkPalette.line.color
            }()

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(barFillColor)
                    .frame(width: width, height: height)

                Rectangle()
                    .fill(topLineColor)
                    .frame(width: width, height: debugCue?.isPausedOrHistorical == true ? 1.5 : 1)
                    .offset(x: 0, y: 0)

                if let debugCue {
                    debugStatusCue(cue: debugCue, width: 86 + shift, height: height)
                } else if let buildRunCue {
                    buildRunStatusCue(cue: buildRunCue, width: 86 + shift, height: height)
                } else {
                    runStatus
                }

                // Output toggle
                WorkbenchIcon(
                    .lucidePanelBottom,
                    x: 98 + shift,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: outputActive ? MinkPalette.link.color : MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Output",
                    x: 120 + shift,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                checkpointButton(
                    x: 94 + shift,
                    y: 0,
                    width: 68,
                    height: height,
                    label: "Output",
                    identifier: "workbench.status.output"
                ) {
                    viewModel.toggleOutputPanel()
                }

                // Properties toggle
                WorkbenchIcon(
                    .panelRight,
                    x: 186 + shift,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: inspectorActive ? MinkPalette.link.color : MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "Properties",
                    x: 208 + shift,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                checkpointButton(
                    x: 182 + shift,
                    y: 0,
                    width: 106,
                    height: height,
                    label: "Properties",
                    identifier: "workbench.status.properties"
                ) {
                    viewModel.selectInspector(.properties)
                }

                // 84pt zoom control (Status / Zoom · L32jP)
                if zoomHighlighted {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.selection.color)
                        .frame(width: 84, height: 24)
                        .offset(x: 289 + shift, y: 0)
                }
                WorkbenchIcon(
                    zoomIcon,
                    x: 295 + shift,
                    y: 5,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: "\(viewModel.displayedZoomPercent)%",
                    x: 315 + shift,
                    y: 5,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                WorkbenchIcon(
                    zoomHighlighted ? .chevronDown : .chevronUp,
                    x: 354 + shift,
                    y: 6,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                checkpointButton(
                    x: 289 + shift,
                    y: 0,
                    width: 84,
                    height: 24,
                    label: "Zoom \(viewModel.displayedZoomPercent)%",
                    identifier: "workbench.status.zoom"
                ) {
                    viewModel.toggleZoomPopover()
                }
                .accessibilityValue(zoomHighlighted ? "Expanded" : "Collapsed")

                // Document metrics derived from the active document and hidden
                // when no document is selected (#777).
                if let document = viewModel.activeDocument {
                    let text = resolvedMetricsText(document: document, override: metricsText)
                    let fullMetrics = document.statusMetricsText
                    let detailText = document.statusDetailText
                    let metricsFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
                    let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: metricsFont]).width)
                    let resolvedX = metricsAnchorX
                    let availableWidth = max(0, width - resolvedX - 12)
                    let labelWidth: CGFloat? = availableWidth < measuredWidth ? availableWidth : nil

                    WorkbenchLabel(
                        text: text,
                        x: resolvedX,
                        y: 5,
                        font: WorkbenchNSFonts.ui12Medium,
                        color: MinkPalette.sub.color,
                        width: labelWidth
                    )
                    .help(fullMetrics)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(fullMetrics)
                    .accessibilityValue(fullMetrics)
                    .accessibilityIdentifier("workbench.status.metrics")

                    let activeLanguage = document.documentLanguage
                    let languageWidth = ceil(
                        (activeLanguage.displayName as NSString)
                            .size(withAttributes: [.font: metricsFont]).width
                    )
                    let totalMetricsHitWidth = min(
                        max(min(measuredWidth, availableWidth), 40),
                        max(40, width - resolvedX)
                    )
                    let languageHitWidth = min(max(languageWidth + 12, 36), totalMetricsHitWidth)
                    let detailsHitWidth = max(40, totalMetricsHitWidth - languageHitWidth)
                    let languageHitX = resolvedX + max(0, totalMetricsHitWidth - languageHitWidth)

                    Button {
                        viewModel.toggleStatusDetail()
                    } label: {
                        Color.clear
                            .frame(
                                width: detailsHitWidth,
                                height: height
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: resolvedX, y: 0)
                    .help(detailText)
                    .accessibilityLabel("Document status details")
                    .accessibilityValue(viewModel.isStatusDetailOpen ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("workbench.status.details")

                    languageModeMenu(
                        activeLanguage: activeLanguage,
                        x: languageHitX,
                        width: languageHitWidth,
                        height: height
                    )
                }

                if debugCue == nil, buildRunCue == nil, languagePresentation.isVisible, let languageServicePopoverPresented {
                    checkpointButton(
                        x: 0, y: 0, width: 92, height: height,
                        label: "Language service details", identifier: "workbench.status.languageDetails"
                    ) {
                        languageServicePopoverPresented.wrappedValue.toggle()
                    }
                    .accessibilityValue(languagePresentation.statusText)
                    .help(languagePresentation.statusText)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    static func resolvedMetricsX(
        width: CGFloat,
        metricsX: CGFloat?,
        document: WorkbenchDocument?
    ) -> CGFloat {
        let cursorLabel = document?.cursorLabel ?? ""
        let extraCursorCharacters = max(0, cursorLabel.count - "Ln 8, Col 1".count)
        return metricsX ?? max(380, width - 350 - CGFloat(extraCursorCharacters) * 8)
    }

    // MARK: - Derived status helpers (#777)

    private struct LegacyBuildStatus {
        let succeeded: Bool
        let errors: Int
        let warnings: Int

        var label: String { succeeded ? "Build succeeded" : "Build failed" }
    }

    /// Resolves trailing metrics from the active document. A caller-supplied
    /// override is only honored when it matches one of the active document's
    /// derived renderings, so stale metrics from a previous file are dropped.
    private func resolvedMetricsText(document: WorkbenchDocument, override: String?) -> String {
        if let override, !override.isEmpty {
            if override == document.statusMetricsText { return override }
            if override == document.compactStatusMetricsText { return override }
            if override == viewModel.compactStatusMetricsText {
                return document.compactStatusMetricsText
            }
        }
        return document.statusMetricsText
    }

    /// Derives build outcome labels from real build output or console logs.
    /// Ordinary sessions without a build keep task outcomes out of the global
    /// status strip.
    private var legacyBuildStatus: LegacyBuildStatus? {
        func isResult(_ line: String) -> Bool {
            line.contains("Build succeeded") || line.contains("Build failed")
        }
        guard let message = viewModel.outputLines.last(where: isResult)
            ?? viewModel.consoleLogs.last(where: { isResult($0.message) })?.message else {
            return nil
        }
        let fallbackErrors = viewModel.issues.filter { $0.severity == .error }.count
        let fallbackWarnings = viewModel.issues.filter { $0.severity == .warning }.count
        return LegacyBuildStatus(
            succeeded: message.contains("Build succeeded"),
            errors: Self.leadingCount(before: "error", in: message) ?? fallbackErrors,
            warnings: Self.leadingCount(before: "warning", in: message) ?? fallbackWarnings
        )
    }

    /// Parses counts such as `0 warnings, 0 errors` from a build message.
    private static func leadingCount(before noun: String, in message: String) -> Int? {
        let words = message
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        for (index, word) in words.enumerated() {
            let matchesNoun = word == noun || word == noun + "s"
            guard matchesNoun, index > 0, let value = Int(words[index - 1]) else { continue }
            return value
        }
        return nil
    }

    private static let selectableLanguages: [DocumentLanguage] = [
        .csharp, .razor, .xml, .msbuild,
        .html, .css, .javascript, .jsx, .typescript, .tsx,
        .json, .jsonc, .yaml, .toml,
        .markdown, .sql, .graphql, .protobuf,
        .shell, .dockerfile, .patch, .plainText,
    ]

    private func languageModeMenu(
        activeLanguage: DocumentLanguage,
        x: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Menu {
            ForEach(Self.selectableLanguages, id: \.self) { language in
                Button {
                    onSelectLanguage?(language)
                } label: {
                    if language == activeLanguage {
                        Label(language.displayName, systemImage: "checkmark")
                    } else {
                        Text(language.displayName)
                    }
                }
            }
        } label: {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: width, height: height, alignment: .topLeading)
        .offset(x: x, y: 0)
        .help("Select language mode (\(activeLanguage.displayName))")
        .accessibilityLabel("Language mode \(activeLanguage.displayName)")
        .accessibilityValue(activeLanguage.displayName)
        .accessibilityIdentifier("workbench.status.languageMode")
    }

    // MARK: - Build / Outcome cue (#92–#99)

    private struct DebugStatusCuePresentation {
        let label: String
        let icon: MinkIconName
        let tint: Color
        let isPausedOrHistorical: Bool
        let width: CGFloat
    }

    @MainActor
    private static func debugStatusCuePresentation(for controller: DebugController) -> DebugStatusCuePresentation? {
        guard controller.hasLiveSession else { return nil }
        let label: String
        let icon: MinkIconName
        let tint: Color
        let isPausedOrHistorical: Bool

        if let notice = controller.statusNotice {
            label = notice
            icon = .info
            tint = MinkPalette.warn.color
            isPausedOrHistorical = controller.activeSession?.stage == .paused
        } else if controller.isHistoricalMode {
            let nav = controller.historicalNavigationState
            let current = nav?.activeSnapshotIndex.map { Int($0) + 1 } ?? 0
            let total = Int(nav?.totalSnapshots ?? 0)
            label = total > 0 ? "Historical · Snapshot \(current)/\(total)" : "Historical"
            icon = .history
            tint = MinkPalette.warn.color
            isPausedOrHistorical = true
        } else if let session = controller.activeSession, session.stage == .paused {
            let file = (controller.activeExecutionFrame?.sourceFile ?? session.currentFile)
                .map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            let line = controller.activeExecutionFrame?.sourceLine ?? session.currentLine
            if !file.isEmpty, let line {
                label = "Paused · \(file):\(line)"
            } else if !file.isEmpty {
                label = "Paused · \(file)"
            } else {
                label = "Paused · \(session.projectName)"
            }
            icon = .pause
            tint = MinkPalette.warn.color
            isPausedOrHistorical = true
        } else {
            let projectName: String
            if let name = controller.activeSession?.projectName, !name.isEmpty {
                projectName = name
            } else if let path = controller.defaultLaunchRequest?.programPath, !path.isEmpty {
                projectName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            } else {
                projectName = "Debugger"
            }
            label = "Debugging · \(projectName)"
            icon = .bug
            tint = MinkPalette.link.color
            isPausedOrHistorical = false
        }

        return DebugStatusCuePresentation(
            label: label,
            icon: icon,
            tint: tint,
            isPausedOrHistorical: isPausedOrHistorical,
            // Notices are sentences; the strip still caps the shift on narrow windows.
            width: debugStatusCueWidth(for: label)
        )
    }

    /// Room for the icon, spacing and padding around the label, so that the label
    /// is not cut while the strip has space (#990).
    static func debugStatusCueWidth(for label: String) -> CGFloat {
        let font = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
        let measured = ceil((label as NSString).size(withAttributes: [.font: font]).width)
        return min(520, max(86, measured + 40))
    }

    static func debugStatusCueContent(label: String, icon: MinkIconName, iconTint: Color, textColor: Color) -> some View {
        HStack(spacing: 5) {
            MinkIcon(icon, size: 12.5, tint: iconTint)
            Text(label)
                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
    }

    private func debugStatusCue(cue: DebugStatusCuePresentation, width: CGFloat, height: CGFloat) -> some View {
        Button {
            viewModel.debugController.showNextStatement()
        } label: {
            Self.debugStatusCueContent(
                label: cue.label,
                icon: cue.icon,
                iconTint: cue.tint,
                textColor: cue.isPausedOrHistorical ? MinkPalette.ink.color : cue.tint
            )
            .frame(width: width, height: height, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show Next Statement")
        .accessibilityLabel(cue.label)
        .accessibilityIdentifier("workbench.status.debug")
    }

    private struct BuildRunCuePresentation {
        let label: String
        let icon: MinkIconName
        let tint: Color
        let opensIssues: Bool
        let width: CGFloat
    }

    private static func buildRunCuePresentation(for buildRun: BuildRunController) -> BuildRunCuePresentation? {
        guard !buildRun.operations.isEmpty else { return nil }
        let label: String
        let icon: MinkIconName
        let tint: Color
        var opensIssues = false

        if let op = buildRun.activeRestoreOperation {
            label = "Restoring · \(op.capturedTargetName)"
            icon = .loaderCircle
            tint = MinkPalette.link.color
        } else if let op = buildRun.activeBuildOperation {
            label = "Building · \(op.capturedTargetName)"
            icon = .loaderCircle
            tint = MinkPalette.link.color
        } else if let op = buildRun.activeRunOperation {
            if let tag = op.sessionTag, !tag.isEmpty {
                label = "Running · \(op.capturedTargetName) · Session \(tag)"
            } else {
                label = "Running · \(op.capturedTargetName)"
            }
            icon = .play
            tint = MinkPalette.link.color
        } else if let latest = buildRun.recentOperations.first {
            let errorText = latest.errorCount == 1 ? "1 error" : "\(latest.errorCount) errors"
            let warningText = latest.warningCount == 1 ? "1 warning" : "\(latest.warningCount) warnings"
            let isTruncated = buildRun.transcriptsByOperationID[latest.id]?.isTruncated == true
            switch (latest.kind, latest.state) {
            case (.build, .failed):
                label = latest.errorCount > 0 || latest.warningCount > 0
                    ? "Build failed · \(errorText), \(warningText)"
                    : "Build failed · \(latest.capturedTargetName)"
                icon = .circleX
                tint = MinkPalette.fail.color
                opensIssues = true
            case (.build, .cancelled):
                label = "Build cancelled · \(latest.capturedTargetName)"
                icon = .triangleAlert
                tint = MinkPalette.warn.color
            case (.build, .succeeded):
                if isTruncated {
                    label = latest.warningCount > 0
                        ? "Build succeeded · \(warningText) · transcript capped"
                        : "Build succeeded · transcript capped"
                } else if latest.warningCount > 0 {
                    label = "Build succeeded · \(warningText)"
                } else {
                    label = "Build succeeded · \(latest.capturedTargetName)"
                }
                icon = .circleCheck
                tint = MinkPalette.pass.color
            case (.restore, .failed):
                label = "Restore failed · \(latest.capturedTargetName)"
                icon = .circleX
                tint = MinkPalette.fail.color
            case (.restore, .cancelled):
                label = "Restore cancelled · \(latest.capturedTargetName)"
                icon = .triangleAlert
                tint = MinkPalette.warn.color
            case (.restore, .succeeded):
                label = "Restore succeeded · \(latest.capturedTargetName)"
                icon = .circleCheck
                tint = MinkPalette.pass.color
            case (.run, .launchFailed), (.run, .failed):
                label = "Launch failed · \(latest.capturedTargetName)"
                icon = .circleX
                tint = MinkPalette.fail.color
            case (.run, _):
                label = "Run ended · \(latest.capturedTargetName)"
                icon = .circleCheck
                tint = MinkPalette.pass.color
            default:
                label = "\(latest.kind.title) · \(latest.capturedTargetName)"
                icon = .info
                tint = MinkPalette.sub.color
            }
        } else {
            return nil
        }

        let labelFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
        let labelWidth = ceil(MinkTypography.measuredTextWidth(label, font: labelFont))
        let width = 14 + 21 + labelWidth + 10
        return BuildRunCuePresentation(
            label: label,
            icon: icon,
            tint: tint,
            opensIssues: opensIssues,
            width: width
        )
    }

    private func buildRunStatusCue(
        cue: BuildRunCuePresentation,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let labelFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
        let labelWidth = max(0, width - 45)
        let iconY = max(0, (height - 14) / 2)
        let labelY = max(0, (height - 14) / 2 - 1)

        return ZStack(alignment: .topLeading) {
            WorkbenchIcon(
                cue.icon,
                x: 14,
                y: iconY,
                width: 14,
                height: 14,
                tint: cue.tint
            )
            WorkbenchLabel(
                text: cue.label,
                x: 35,
                y: labelY,
                font: labelFont,
                color: MinkPalette.ink.color,
                width: labelWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            checkpointButton(
                x: 0,
                y: 0,
                width: width,
                height: height,
                label: cue.label,
                identifier: "workbench.status.ready"
            ) {
                viewModel.bottomPanelVisible = true
                if cue.opensIssues {
                    viewModel.selectBottomPanelTab(.issues)
                } else {
                    viewModel.selectBottomPanelTab(.build)
                }
                viewModel.focusRegion(.bottomPanel)
            }
            .accessibilityValue("Build outcome")
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .offset(x: 0, y: 0)
    }

    private func checkpointButton(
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
        .help(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Keep the full label readable in the fixed space before Build or Output.
struct WorkspaceActivityLabel: View {
    let activity: WorkspaceActivity
    let width: CGFloat
    var strip = false

    private var icon: MinkIconName {
        switch activity {
        case .ready: .circleCheck
        case .paused: .pause
        case .building: .hammer
        case .restoring, .restarting: .refreshCw
        case .failed: .triangleAlert
        case .local: .fileCode
        default: .activity
        }
    }

    private var tint: Color {
        switch activity {
        case .ready: MinkPalette.pass.color
        case .paused: MinkPalette.paused.color
        case .failed: WorkbenchColors.checkpointWarning
        case .local: MinkPalette.sub.color
        default: MinkPalette.running.color
        }
    }

    var body: some View {
        let inset: CGFloat = strip && activity == .ready ? 7 : 0
        let textX = inset + (strip ? 21 : 20)
        let font = WorkbenchNSFonts.ui12Medium
        let labelWidth = (activity.rawValue as NSString).size(withAttributes: [.font: font]).width
        let scale = min(1, max(0.8, (width - textX) / labelWidth))
        ZStack(alignment: .topLeading) {
            WorkbenchIcon(icon, x: inset, y: 6, width: 14, height: 14, tint: tint)
            WorkbenchLabel(
                text: activity.rawValue,
                x: textX, y: strip ? 6 : 5,
                font: scale == 1 ? font : MinkTypography.nsFont(size: 12 * scale, weight: .medium, family: .ui),
                color: strip ? MinkPalette.sub.color : tint,
                width: width - textX
            )
        }
        .frame(width: width, height: 26, alignment: .topLeading)
        .accessibilityHidden(!strip)
    }
}
