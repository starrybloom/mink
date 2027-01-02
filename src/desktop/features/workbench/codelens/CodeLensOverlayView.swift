import AppKit
import MinkDesignSystem
import SwiftUI

/// Lightweight CodeLens layer rendered above the native editor. It never
/// mutates text storage, selections, scroll offset, or line numbers — the
/// annotation rows are read-only views anchored over declaration lines and
/// culled to the visible viewport.
@MainActor
public struct CodeLensOverlayView: View {
    private let model: WorkbenchViewModel
    private let document: WorkbenchDocument
    @State private var spacing = Set<Int>()

    public init(model: WorkbenchViewModel, document: WorkbenchDocument) {
        self.model = model
        self.document = document
    }

    public var body: some View {
        let controller = model.codeLensController
        // Read observable inputs so scrolling, zooming, wrapping, service
        // readiness and document revisions re-evaluate the overlay geometry.
        let _ = document.scrollOffset
        let _ = document.recoveryRevision
        let _ = model.editorZoomPercent
        let _ = model.editorSoftWrap
        let _ = model.languageStatus.state
        let _ = model.activeDocumentId
        let _ = model.testExplorerController.stateRevision
        let _ = model.testExplorerController.discoverySnapshot.discoveryID
        let _ = model.testExplorerController.latestResultsByTestID
        let _ = model.testExplorerController.activeRun?.runID
        let _ = model.testExplorerController.activeRun?.durationMs
        let activePopover = model.testExplorerController.activeCodeLensPopover

        let session = model.editorSession(for: document.id)
        let scale = max(0.5, min(3, session.scale))
        let starts = controller.currentLineStarts
        let offsets = Set(controller.annotations.compactMap { annotation -> Int? in
            guard controller.currentDocumentId == document.id, annotation.isVisible,
                  starts.indices.contains(annotation.anchorLine) else { return nil }
            return starts[annotation.anchorLine]
        })
        let geometry = CodeLensViewportGeometry.layout(
            annotations: spacing == offsets ? controller.annotations : [],
            documentId: document.id,
            snapshotDocumentId: controller.currentDocumentId,
            lineStarts: controller.currentLineStarts,
            textView: session.textView,
            scale: scale
        )
        let visibleSignature = geometry.rangeSignature
        // A reload from disk replaces the editor session, even when no
        // declaration moved (#1010).
        let editor = ObjectIdentifier(session.textView)
        let documentTaskKey = "\(document.id)|\(document.fileURL?.path ?? "")|\(model.languageStatus.state)|\(editor)"
        let matchedPopoverPlacement: CodeLensPlacement? = activePopover.flatMap { popover in
            geometry.placements.first { placement in
                placement.annotation.testLens?.id == popover.lens.id
                    || placement.annotation.id == popover.id
            }
        }

        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(geometry.placements) { placement in
                    CodeLensAnnotationRowView(
                        annotation: placement.annotation,
                        scale: scale,
                        onAction: { action in
                            controller.activate(
                                annotationId: placement.annotation.id,
                                action: action,
                                in: model
                            )
                        }
                    )
                    .offset(x: placement.x, y: placement.y)
                }

                if let popover = activePopover, let placement = matchedPopoverPlacement {
                    let origin = Self.clampedPopoverOrigin(
                        anchorX: placement.x,
                        anchorY: placement.y,
                        rowHeight: CodeLensViewportGeometry.rowHeight * scale,
                        viewportSize: proxy.size
                    )
                    TestCodeLensPopoverView(
                        popover: popover,
                        viewModel: model
                    )
                    .offset(x: origin.x, y: origin.y)
                    .zIndex(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(!geometry.placements.isEmpty || (activePopover != nil && matchedPopoverPlacement != nil))
        .onChange(of: LensSpacingTarget(editor: editor, offsets: offsets), initial: true) { _, target in
            let manager = session.textView.layoutManager as? DocumentEditorLayoutManager
            manager?.setLensSpacing(at: target.offsets, height: CodeLensViewportGeometry.rowHeight * scale)
            spacing = target.offsets
        }
        .onChange(of: scale) { _, newScale in
            let manager = session.textView.layoutManager as? DocumentEditorLayoutManager
            manager?.setLensSpacing(at: offsets, height: CodeLensViewportGeometry.rowHeight * newScale)
        }
        .onDisappear {
            (session.textView.layoutManager as? DocumentEditorLayoutManager)?.setLensSpacing(at: [], height: 0)
        }
        .task(id: documentTaskKey) {
            controller.refresh(in: model, waitForViewport: true)
        }
        .onChange(of: visibleSignature, initial: true) { _, _ in
            controller.updateVisibleLines(geometry.visibleLines, in: model)
        }
    }

    private struct LensSpacingTarget: Equatable {
        let editor: ObjectIdentifier
        let offsets: Set<Int>
    }

    static func clampedPopoverOrigin(
        anchorX: CGFloat,
        anchorY: CGFloat,
        rowHeight: CGFloat,
        viewportSize: CGSize
    ) -> CGPoint {
        let padding: CGFloat = 8
        let cardWidth = TestCodeLensPopoverView.cardWidth
        let estimatedHeight: CGFloat = 260
        let maxX = max(padding, viewportSize.width - cardWidth - padding)
        let x = min(max(padding, anchorX), maxX)

        let belowY = anchorY + rowHeight + 4
        let maxY = max(padding, viewportSize.height - estimatedHeight - padding)
        let y: CGFloat
        if belowY + estimatedHeight <= viewportSize.height - padding {
            y = max(padding, belowY)
        } else if anchorY - estimatedHeight - 4 >= padding {
            y = anchorY - estimatedHeight - 4
        } else {
            y = min(max(padding, belowY), maxY)
        }
        return CGPoint(x: x, y: y)
    }
}

/// A single CodeLens annotation row matching the `HD1YT` component: pending
/// shows a spinner + `Calculating…`; confirmed counts are separate actionable
/// segments (`2 references · 1 implementation`) with hover/focus states.
@MainActor
public struct CodeLensAnnotationRowView: View {
    public let annotation: CodeLensAnnotation
    public let scale: CGFloat
    public let onAction: (CodeLensAction) -> Void

    @State private var hoveredAction: CodeLensAction?
    @FocusState private var focusedAction: CodeLensAction?

    public init(
        annotation: CodeLensAnnotation,
        scale: CGFloat = 1,
        onAction: @escaping (CodeLensAction) -> Void = { _ in }
    ) {
        self.annotation = annotation
        self.scale = scale
        self.onAction = onAction
    }

    public var body: some View {
        let s = max(0.5, min(3, scale))
        let isPendingOnly = annotation.isCalculating && annotation.testLens == nil
        Group {
            if isPendingOnly {
                pendingRow(scale: s)
            } else {
                readyRow(scale: s)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: 21 * s, alignment: .leading)
        .accessibilityElement(children: isPendingOnly ? .combine : .contain)
        .accessibilityIdentifier(isPendingOnly
            ? "workbench.codelens.pending.\(annotation.id)"
            : "workbench.codelens.row.\(annotation.id)")
    }

    private func pendingRow(scale: CGFloat) -> some View {
        HStack(spacing: 6 * scale) {
            MinkIcon(.loaderCircle, size: 13 * scale, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)
            Text("Calculating…")
                .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: 21 * scale, alignment: .leading)
        .accessibilityLabel("Calculating…")
    }

    private func readyRow(scale: CGFloat) -> some View {
        let segments = annotation.isTestLensOnly ? [] : annotation.segments
        return HStack(spacing: 10 * scale) {
            if let lens = annotation.testLens {
                testLensStrip(lens, scale: scale)
            }
            if annotation.testLens != nil && !segments.isEmpty {
                Text("·")
                    .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .accessibilityHidden(true)
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                if index > 0 {
                    Text("·")
                        .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .accessibilityHidden(true)
                }
                countButton(segment: segment, scale: scale)
            }
        }
        .frame(height: 21 * scale, alignment: .leading)
    }

    private func testLensStrip(_ lens: InlineTestLens, scale: CGFloat) -> some View {
        let action: CodeLensAction = {
            if lens.isRunning || lens.actionTitle == "Cancel" {
                return .cancelTestRun
            }
            return lens.kind.isGroup ? .runAllTests : .runTest
        }()
        let isInspectHovered = hoveredAction == .inspectTestLens
        let isInspectFocused = focusedAction == .inspectTestLens
        let isHovered = hoveredAction == action
        let isFocused = focusedAction == action
        let actionColor: Color = (isHovered || isFocused || lens.state == .notRun)
            ? MinkPalette.link.color
            : MinkPalette.sub.color
        let iconSpec = Self.testLensIcon(for: lens.state)

        return HStack(spacing: 6 * scale) {
            Button {
                onAction(.inspectTestLens)
            } label: {
                HStack(spacing: 4 * scale) {
                    MinkIcon(iconSpec.icon, size: 12 * scale, tint: iconSpec.tint)
                        .accessibilityHidden(true)
                    Text(lens.statusText)
                        .font(MinkTypography.font(size: 11.5 * scale, weight: .regular, family: .ui))
                        .foregroundStyle(
                            (isInspectHovered || isInspectFocused)
                                ? MinkPalette.link.color
                                : MinkPalette.sub.color
                        )
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.vertical, 2 * scale)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isInspectFocused ? MinkPalette.link.color : Color.clear,
                            lineWidth: 1
                        )
                        .padding(.horizontal, -5 * scale)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focusEffectDisabled()
            .focused($focusedAction, equals: .inspectTestLens)
            .onHover { hovering in
                hoveredAction = hovering
                    ? .inspectTestLens
                    : (hoveredAction == .inspectTestLens ? nil : hoveredAction)
            }
            .accessibilityLabel("Inspect \(lens.statusText)")
            .accessibilityIdentifier("workbench.codelens.test.inspect.\(lens.id)")

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: 11 * scale)
                .accessibilityHidden(true)

            Button {
                onAction(action)
            } label: {
                Text(lens.actionTitle)
                    .font(MinkTypography.font(size: 11.5 * scale, weight: .regular, family: .ui))
                    .foregroundStyle(actionColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.vertical, 3 * scale)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                isFocused ? MinkPalette.link.color : Color.clear,
                                lineWidth: 1
                            )
                            .padding(.horizontal, -6 * scale)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focusEffectDisabled()
            .focused($focusedAction, equals: action)
            .onHover { hovering in
                hoveredAction = hovering ? action : (hoveredAction == action ? nil : hoveredAction)
            }
            .accessibilityLabel("\(lens.statusText), \(lens.actionTitle)")
            .accessibilityIdentifier("workbench.codelens.test.\(lens.id)")
        }
        .frame(height: 18 * scale, alignment: .leading)
    }

    static func testLensIcon(for state: InlineTestLensState) -> (icon: MinkIconName, tint: Color) {
        switch state {
        case .passed:
            return (.circleCheck, MinkPalette.pass.color)
        case .failed:
            return (.circleX, MinkPalette.fail.color)
        case .running, .queued:
            return (.loaderCircle, MinkPalette.link.color)
        case .skipped:
            return (.triangleAlert, MinkPalette.warn.color)
        case .notRun:
            return (.circle, MinkPalette.sub.color)
        case .mixed(let passed, let failed, let skipped, let running, _):
            if running > 0 {
                return (.loaderCircle, MinkPalette.link.color)
            }
            if failed > 0 {
                return (.circleX, MinkPalette.fail.color)
            }
            if skipped > 0 {
                return (.triangleAlert, MinkPalette.warn.color)
            }
            if passed > 0 {
                return (.circleCheck, MinkPalette.pass.color)
            }
            return (.circle, MinkPalette.sub.color)
        }
    }

    private func countButton(segment: CodeLensSegment, scale: CGFloat) -> some View {
        let action = segment.action
        let isHovered = hoveredAction == action
        let isFocused = focusedAction == action
        return Button {
            onAction(action)
        } label: {
            Text(segment.title)
                .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                .foregroundStyle(isHovered ? MinkPalette.link.color : MinkPalette.sub.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 0)
                .padding(.vertical, 3 * scale)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isFocused ? MinkPalette.link.color : Color.clear,
                            lineWidth: 1
                        )
                        .padding(.horizontal, -6 * scale)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedAction, equals: action)
        .onHover { hovering in
            hoveredAction = hovering ? action : (hoveredAction == action ? nil : hoveredAction)
        }
        .accessibilityLabel(segment.title)
        .accessibilityIdentifier(
            action == .references
                ? "workbench.codelens.references.\(annotation.id)"
                : "workbench.codelens.implementations.\(annotation.id)"
        )
    }
}

// MARK: - VS-style Test CodeLens Popover Card

@MainActor
public struct TestCodeLensPopoverView: View {
    public static let cardWidth: CGFloat = 340

    public let popover: InlineTestLensPopoverState
    @Bindable private var viewModel: WorkbenchViewModel
    @State private var hoveredCaseID: String?

    public init(
        popover: InlineTestLensPopoverState,
        viewModel: WorkbenchViewModel
    ) {
        self.popover = popover
        self.viewModel = viewModel
    }

    private var controller: TestExplorerController {
        viewModel.testExplorerController
    }

    private var failedCaseCount: Int {
        popover.cases.filter { $0.outcome == .failed }.count
    }

    private var showsRerunFailedButton: Bool {
        (popover.lens.kind.isGroup || popover.cases.count > 1) && failedCaseCount > 0 && !popover.lens.isRunning
    }

    private var primaryButtonTitle: String {
        if popover.lens.isRunning { return "Cancel" }
        return popover.lens.kind.isGroup ? "Run all" : "Run"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection
            actionBarSection

            if popover.cases.count > 1 {
                hairline
                memberCasesSection
            }

            if let failed = popover.failedResult {
                hairline
                failureSummarySection(failed)
            }
        }
        .padding(12)
        .frame(width: Self.cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
                .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .onExitCommand {
            controller.dismissInlineTestLensPopover()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Test CodeLens details for \(popover.title)")
        .accessibilityIdentifier("workbench.codelens.test.popover")
    }

    private var hairline: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private var headerSection: some View {
        let iconSpec = CodeLensAnnotationRowView.testLensIcon(for: popover.lens.state)
        return HStack(alignment: .top, spacing: 8) {
            MinkIcon(iconSpec.icon, size: 15, tint: iconSpec.tint)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(popover.title)
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("workbench.codelens.test.popover.title")

                Text(popover.contextLabel)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("workbench.codelens.test.popover.context")
            }

            Spacer(minLength: 4)

            Button {
                controller.dismissInlineTestLensPopover()
            } label: {
                MinkIcon(.x, size: 13, tint: MinkPalette.sub.color)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
            .accessibilityIdentifier("workbench.codelens.test.popover.close")
        }
    }

    private var actionBarSection: some View {
        HStack(spacing: 6) {
            Button {
                controller.activateInlineTestLens(popover.lens)
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(
                        popover.lens.isRunning ? .square : .play,
                        size: 11,
                        tint: MinkPalette.canvas.color
                    )
                    Text(primaryButtonTitle)
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.canvas.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.link.color)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(primaryButtonTitle)
            .accessibilityIdentifier("workbench.codelens.test.popover.primaryAction")

            if showsRerunFailedButton {
                Button {
                    controller.rerunFailedTests(for: popover.lens)
                } label: {
                    HStack(spacing: 4) {
                        MinkIcon(.rotateCcw, size: 11, tint: MinkPalette.ink.color)
                        Text("Rerun failed")
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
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
                .accessibilityLabel("Rerun failed")
                .accessibilityIdentifier("workbench.codelens.test.popover.rerunFailed")
            }

            Spacer(minLength: 4)

            Button {
                if let id = popover.primaryTestID {
                    controller.revealTest(id, in: viewModel)
                }
                controller.dismissInlineTestLensPopover()
            } label: {
                Text("Open in Test Explorer")
                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open in Test Explorer")
            .accessibilityIdentifier("workbench.codelens.test.popover.openInExplorer")
        }
    }

    private var memberCasesSection: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(popover.cases) { caseItem in
                    popoverCaseRow(caseItem)
                }
            }
        }
        .frame(maxHeight: 180)
    }

    private func popoverCaseRow(_ caseItem: InlineTestLensPopoverCase) -> some View {
        let iconSpec = outcomeIcon(for: caseItem.outcome)
        let isRowHovered = hoveredCaseID == caseItem.id
        let statusOrDuration: String = {
            if let durationMs = caseItem.durationMs {
                return TestExplorerViewSupport.formatDuration(milliseconds: durationMs)
            }
            return caseItem.outcome.displayName
        }()

        return HStack(spacing: 6) {
            MinkIcon(iconSpec.icon, size: 12, tint: iconSpec.tint)
                .accessibilityHidden(true)

            Text(caseItem.displayName)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Text(statusOrDuration)
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .monospacedDigit()
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)

            Button {
                controller.runSingleTest(caseItem.testID)
            } label: {
                MinkIcon(.play, size: 11, tint: isRowHovered ? MinkPalette.link.color : MinkPalette.sub.color)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Run \(caseItem.displayName)")
            .accessibilityLabel("Run \(caseItem.displayName)")
            .accessibilityIdentifier("workbench.codelens.test.popover.case.run.\(caseItem.testID)")
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isRowHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .onHover { hovering in
            hoveredCaseID = hovering ? caseItem.id : (hoveredCaseID == caseItem.id ? nil : hoveredCaseID)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.codelens.test.popover.case.\(caseItem.testID)")
    }

    @ViewBuilder
    private func failureSummarySection(_ failed: TestCaseResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = failed.errorMessage, !message.isEmpty {
                Text(message)
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.fail.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("workbench.codelens.test.popover.error")
            }

            if (failed.expected?.isEmpty == false) || (failed.actual?.isEmpty == false) {
                VStack(alignment: .leading, spacing: 3) {
                    if let expected = failed.expected, !expected.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Expected:")
                                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                                .foregroundStyle(MinkPalette.sub.color)
                                .frame(width: 54, alignment: .leading)
                            Text(expected)
                                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                                .foregroundStyle(MinkPalette.pass.color)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .accessibilityIdentifier("workbench.codelens.test.popover.expected")
                    }
                    if let actual = failed.actual, !actual.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Actual:")
                                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                                .foregroundStyle(MinkPalette.sub.color)
                                .frame(width: 54, alignment: .leading)
                            Text(actual)
                                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                                .foregroundStyle(MinkPalette.fail.color)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .accessibilityIdentifier("workbench.codelens.test.popover.actual")
                    }
                }
                .padding(7)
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

            if let frame = failed.stackFrames.first {
                let isClickable = !(frame.filePath?.isEmpty ?? true)
                Button {
                    guard isClickable else { return }
                    Task { await controller.openStackFrame(frame, in: viewModel) }
                    controller.dismissInlineTestLensPopover()
                } label: {
                    HStack(spacing: 6) {
                        Text(frame.displayLocation)
                            .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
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
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isClickable)
                .accessibilityLabel(frame.displayLocation)
                .accessibilityIdentifier("workbench.codelens.test.popover.frame")
            }
        }
    }

    private func outcomeIcon(for outcome: TestOutcomeKind) -> (icon: MinkIconName, tint: Color) {
        switch outcome {
        case .passed: return (.circleCheck, MinkPalette.pass.color)
        case .failed: return (.circleX, MinkPalette.fail.color)
        case .skipped: return (.triangleAlert, MinkPalette.warn.color)
        case .running, .queued: return (.loaderCircle, MinkPalette.link.color)
        case .notRun: return (.circle, MinkPalette.sub.color)
        }
    }
}

// MARK: - Geometry

struct CodeLensPlacement: Identifiable {
    let annotation: CodeLensAnnotation
    let x: CGFloat
    let y: CGFloat
    var id: String { annotation.id }
}

struct CodeLensViewportGeometry {
    static let rowHeight: CGFloat = 21
    static let overscanLines = 4

    let placements: [CodeLensPlacement]
    let visibleLines: ClosedRange<Int>?

    var rangeSignature: String {
        guard let visibleLines else { return "none" }
        return "\(visibleLines.lowerBound)...\(visibleLines.upperBound)"
    }

    @MainActor
    static func layout(
        annotations: [CodeLensAnnotation],
        documentId: String,
        snapshotDocumentId: String?,
        lineStarts: [Int],
        textView: NSTextView,
        scale: CGFloat
    ) -> CodeLensViewportGeometry {
        guard snapshotDocumentId == documentId,
              !lineStarts.isEmpty,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              let scrollView = textView.enclosingScrollView else {
            return CodeLensViewportGeometry(placements: [], visibleLines: nil)
        }
        let textLength = (textView.string as NSString).length
        let visibleRect = textView.visibleRect
        guard visibleRect.width > 0, visibleRect.height > 0 else {
            return CodeLensViewportGeometry(placements: [], visibleLines: nil)
        }
        let origin = textView.textContainerOrigin
        let containerRect = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: container)
        guard visibleGlyphs.length > 0 else {
            return CodeLensViewportGeometry(placements: [], visibleLines: nil)
        }
        let visibleCharacters = layoutManager.characterRange(
            forGlyphRange: visibleGlyphs,
            actualGlyphRange: nil
        )
        let firstChar = min(max(0, visibleCharacters.location), max(0, textLength))
        let lastChar = min(
            max(firstChar, NSMaxRange(visibleCharacters) - 1),
            max(0, textLength)
        )
        let firstLine = DocumentEditorText.lineIndex(
            forUTF16Location: firstChar,
            lineStarts: lineStarts
        )
        let lastVisibleLine = DocumentEditorText.lineIndex(
            forUTF16Location: min(lastChar, max(0, textLength)),
            lineStarts: lineStarts
        )
        let lastLineInDocument = max(0, lineStarts.count - 1)
        let expandedLower = max(0, firstLine - overscanLines)
        let expandedUpper = min(lastLineInDocument, lastVisibleLine + overscanLines)
        guard expandedLower <= expandedUpper else {
            return CodeLensViewportGeometry(placements: [], visibleLines: nil)
        }
        let visibleRange = expandedLower...expandedUpper

        let rowHeight = Self.rowHeight * max(0.5, min(3, scale))
        let viewportHeight = scrollView.contentView.bounds.height
        let ns = textView.string as NSString
        var placements: [CodeLensPlacement] = []
        var seenLines = Set<Int>()
        placements.reserveCapacity(min(annotations.count, 64))

        for annotation in annotations {
            guard annotation.isVisible, !seenLines.contains(annotation.anchorLine) else { continue }
            let line = annotation.anchorLine
            guard visibleRange.contains(line), line >= 0, line < lineStarts.count else { continue }
            let lineStart = lineStarts[line]
            let lineEnd = line + 1 < lineStarts.count ? lineStarts[line + 1] : textLength
            guard lineStart <= textLength else { continue }
            let safeLineEnd = min(max(lineStart, lineEnd), textLength)
            let lineString = ns.substring(with: NSRange(location: lineStart, length: safeLineEnd - lineStart))
            let leadingWhitespace = lineString.prefix { $0 == " " || $0 == "\t" }.utf16.count
            let anchorOffset = min(lineStart + leadingWhitespace, max(0, textLength))
            guard layoutManager.numberOfGlyphs > 0 else { continue }
            let safeGlyphOffset = min(anchorOffset, textLength)
            guard safeGlyphOffset < textLength || layoutManager.extraLineFragmentRect.height > 0 else { continue }
            let glyphIndex = safeGlyphOffset < textLength
                ? layoutManager.glyphIndexForCharacter(at: safeGlyphOffset)
                : max(0, layoutManager.numberOfGlyphs - 1)
            guard glyphIndex < layoutManager.numberOfGlyphs else { continue }
            var lineRect = layoutManager.lineFragmentRect(
                forGlyphAt: glyphIndex,
                effectiveRange: nil
            )
            if lineRect.height <= 0 {
                lineRect = layoutManager.extraLineFragmentRect
            }
            guard lineRect.height > 0 else { continue }
            let glyphBounds = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIndex, length: 1),
                in: container
            )
            let xInTextView = origin.x + (safeGlyphOffset < textLength ? glyphBounds.minX : lineRect.minX)
            let rectInTextView = CGRect(
                x: xInTextView,
                y: origin.y + lineRect.minY,
                width: 1,
                height: lineRect.height
            )
            let viewportRect = textView.convert(rectInTextView, to: scrollView)
            let y = viewportRect.minY
            let overscanHeight = CGFloat(overscanLines) * rowHeight
            guard y + rowHeight >= 0, y <= viewportHeight + overscanHeight else { continue }
            seenLines.insert(annotation.anchorLine)
            placements.append(
                CodeLensPlacement(
                    annotation: annotation,
                    x: max(CGFloat.zero, viewportRect.minX),
                    y: y
                )
            )
        }
        placements.sort { lhs, rhs in
            if lhs.annotation.anchorLine != rhs.annotation.anchorLine {
                return lhs.annotation.anchorLine < rhs.annotation.anchorLine
            }
            if lhs.annotation.range.start.character != rhs.annotation.range.start.character {
                return lhs.annotation.range.start.character < rhs.annotation.range.start.character
            }
            return lhs.annotation.id < rhs.annotation.id
        }
        return CodeLensViewportGeometry(
            placements: placements,
            visibleLines: firstLine...lastVisibleLine
        )
    }
}
