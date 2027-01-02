import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

/// Pure helpers for building Call Stack display rows and frame indicators (#123, #822).
public enum DebugCallStackSupport {
    public enum FrameIndicator: String, Sendable, Equatable {
        case activeExecution
        case selectedCaller
        case none

        public var accessibilityLabel: String {
            switch self {
            case .activeExecution: return "Current executing frame"
            case .selectedCaller: return "Selected caller frame"
            case .none: return ""
            }
        }
    }

    public enum CallStackDisplayItem: Identifiable, Sendable, Equatable {
        case frame(DebugStackFrame, indicator: FrameIndicator)
        case collapsedExternal(id: String, count: Int, firstFrameID: Int64)

        public var id: String {
            switch self {
            case .frame(let frame, _):
                return frame.id
            case .collapsedExternal(let id, _, _):
                return id
            }
        }
    }

    public static func indicator(
        for frame: DebugStackFrame,
        activeFrame: DebugStackFrame?,
        selectedCallerFrame: DebugStackFrame?
    ) -> FrameIndicator {
        if let activeFrame,
           frame.frameID == activeFrame.frameID,
           frame.threadID == activeFrame.threadID {
            return .activeExecution
        }
        if let selectedCallerFrame,
           frame.frameID == selectedCallerFrame.frameID,
           frame.threadID == selectedCallerFrame.threadID {
            return .selectedCaller
        }
        return .none
    }

    public static func buildDisplayItems(
        frames: [DebugStackFrame],
        activeFrame: DebugStackFrame?,
        selectedCallerFrame: DebugStackFrame?,
        showExternalCode: Bool
    ) -> [CallStackDisplayItem] {
        var result: [CallStackDisplayItem] = []
        var externalRunCount = 0
        var externalFirstFrame: DebugStackFrame?

        func flushExternalRun() {
            guard externalRunCount > 0, let first = externalFirstFrame else { return }
            result.append(
                .collapsedExternal(
                    id: "external-\(first.id)",
                    count: externalRunCount,
                    firstFrameID: first.frameID
                )
            )
            externalRunCount = 0
            externalFirstFrame = nil
        }

        for frame in frames {
            let ind = indicator(
                for: frame,
                activeFrame: activeFrame,
                selectedCallerFrame: selectedCallerFrame
            )
            // A row the backend already folded (negative ID) stays folded, even at the top of the stack.
            let shouldCollapse = frame.collapsedFrameCount > 0
                || (!showExternalCode && frame.isExternalCode && (ind == .none || frame.frameID < 0))
            if shouldCollapse {
                if externalFirstFrame == nil {
                    externalFirstFrame = frame
                }
                externalRunCount += max(1, Int(frame.collapsedFrameCount))
            } else {
                flushExternalRun()
                result.append(.frame(frame, indicator: ind))
            }
        }
        flushExternalRun()
        return result
    }

    /// Header text such as `6 frames · 20 external hidden`, from the same rows the list shows.
    public static func frameCountSummary(_ items: [CallStackDisplayItem]) -> String {
        var visible = 0
        var hidden = 0
        for item in items {
            switch item {
            case .frame: visible += 1
            case .collapsedExternal(_, let count, _): hidden += count
            }
        }
        let frames = visible == 1 ? "1 frame" : "\(visible) frames"
        return hidden > 0 ? "\(frames) · \(hidden) external hidden" : frames
    }

    public static func sourceLocationLabel(for frame: DebugStackFrame) -> String {
        guard frame.hasSource,
              let path = frame.sourceFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else {
            return "Source not available"
        }
        let fileName = (path as NSString).lastPathComponent
        if let line = frame.sourceLine {
            return "\(fileName):\(line)"
        }
        return fileName
    }

    public static func formattedCopyLine(for frame: DebugStackFrame) -> String {
        let modulePrefix = frame.moduleName.isEmpty ? "" : "\(frame.moduleName)!"
        return "\(modulePrefix)\(frame.methodSignature) (\(sourceLocationLabel(for: frame)))"
    }

    public static func formattedCopyAllFrames(
        frames: [DebugStackFrame],
        activeFrame: DebugStackFrame?,
        selectedCallerFrame: DebugStackFrame?,
        showExternalCode: Bool
    ) -> String {
        buildDisplayItems(
            frames: frames,
            activeFrame: activeFrame,
            selectedCallerFrame: selectedCallerFrame,
            showExternalCode: showExternalCode
        ).map { item in
            switch item {
            case .frame(let frame, _):
                return formattedCopyLine(for: frame)
            case .collapsedExternal:
                return "[External Code]"
            }
        }.joined(separator: "\n")
    }

    /// The row the keyboard is on: the arrowed-to row while it exists, otherwise the selected one.
    public static func focusedRowID<ID: Equatable>(explicit: ID?, selected: ID?, rows: [ID]) -> ID? {
        if let explicit, rows.contains(explicit) { return explicit }
        if let selected, rows.contains(selected) { return selected }
        return rows.first
    }

    /// Up/Down move focus only, so they never load frames or variables.
    public static func movedRowID<ID: Equatable>(from current: ID?, by offset: Int, rows: [ID]) -> ID? {
        guard let current, let index = rows.firstIndex(of: current) else { return rows.first }
        return rows[min(max(index + offset, 0), rows.count - 1)]
    }

    /// Return on a row. An external-code row expands; its frame ID is never selected.
    @MainActor
    public static func activate(_ item: CallStackDisplayItem, controller: DebugController) {
        switch item {
        case .frame(let frame, _):
            controller.selectFrame(frame.frameID, navigateToSource: true)
        case .collapsedExternal:
            controller.toggleShowExternalCode()
        }
    }

    public static func copyText(for item: CallStackDisplayItem) -> String {
        switch item {
        case .frame(let frame, _): return formattedCopyLine(for: frame)
        case .collapsedExternal: return "[External Code]"
        }
    }

    public static func formattedCopyLine(for thread: DebugThreadInfo) -> String {
        let name = thread.name.isEmpty ? "Thread \(thread.id)" : thread.name
        return "\(thread.id)\t\(name)\t\(thread.topFrameLocation ?? "[External Code]")"
    }

    @MainActor
    public static func copyAllFramesToPasteboard(
        frames: [DebugStackFrame],
        activeFrame: DebugStackFrame?,
        selectedCallerFrame: DebugStackFrame?,
        showExternalCode: Bool
    ) {
        DebugVariableTreeSupport.copyToPasteboard(
            formattedCopyAllFrames(
                frames: frames,
                activeFrame: activeFrame,
                selectedCallerFrame: selectedCallerFrame,
                showExternalCode: showExternalCode
            )
        )
    }
}

/// Visual Studio–fidelity Call Stack tool window (`HiugO` / `S86v3A`, #123, #822).
@MainActor
public struct DebugCallStackView: View {
    /// Signature 200 pt and Location 140 pt, their narrowest columns.
    static let minTableWidth: CGFloat = 341
    @Bindable private var controller: DebugController
    @State private var hoveredItemID: String?
    @State private var keyboardRowID: String?
    @FocusState private var isListFocused: Bool

    public init(controller: DebugController) {
        self.controller = controller
    }

    private var displayItems: [DebugCallStackSupport.CallStackDisplayItem] {
        DebugCallStackSupport.buildDisplayItems(
            frames: controller.callStack,
            activeFrame: controller.callStackMarkedFrame,
            selectedCallerFrame: controller.selectedCallerFrame,
            showExternalCode: controller.showExternalCode
        )
    }

    private var focusedRowID: String? {
        let items = displayItems
        let selected = items.first { item in
            if case .frame(let frame, _) = item { return frame.frameID == controller.selectedFrameID }
            return false
        }
        return DebugCallStackSupport.focusedRowID(explicit: keyboardRowID, selected: selected?.id, rows: items.map(\.id))
    }

    private func shown(_ item: DebugCallStackSupport.CallStackDisplayItem) -> DebugCallStackSupport.CallStackDisplayItem {
        guard case .frame(let frame, let indicator) = item else { return item }
        return .frame(controller.shown(frame), indicator: indicator)
    }

    private var focusedItem: DebugCallStackSupport.CallStackDisplayItem? {
        displayItems.first { $0.id == focusedRowID }
    }

    private func moveFocus(by offset: Int, scroll: ScrollViewProxy) -> KeyPress.Result {
        guard let id = DebugCallStackSupport.movedRowID(from: focusedRowID, by: offset, rows: displayItems.map(\.id))
        else { return .ignored }
        keyboardRowID = id
        scroll.scrollTo(id)
        return .handled
    }

    private func copyAllFrames() {
        DebugCallStackSupport.copyAllFramesToPasteboard(
            frames: controller.callStack.map { controller.shown($0) },
            activeFrame: controller.callStackMarkedFrame.map { controller.shown($0) },
            selectedCallerFrame: controller.shownCallerFrame,
            showExternalCode: controller.showExternalCode
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()

            if controller.callStack.isEmpty {
                emptyState
            } else {
                NarrowScrollingTable(minWidth: DebugCallStackView.minTableWidth) {
                    columnHeader
                    MinkHairlineDivider()
                    ScrollViewReader { scroll in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(displayItems) { item in
                                    Group {
                                        switch item {
                                        case .frame(let frame, let indicator):
                                            frameRow(frame, indicator: indicator)
                                        case .collapsedExternal(let id, let count, _):
                                            externalCollapsedRow(id: id, count: count)
                                        }
                                    }
                                    .debugRowFocusRing(isListFocused && focusedRowID == item.id)
                                }
                            }
                        }
                        .focusable()
                        .focused($isListFocused)
                        .focusEffectDisabled()
                        .onKeyPress(.upArrow) { moveFocus(by: -1, scroll: scroll) }
                        .onKeyPress(.downArrow) { moveFocus(by: 1, scroll: scroll) }
                        .onKeyPress(.return) {
                            guard let focusedItem else { return .ignored }
                            DebugCallStackSupport.activate(focusedItem, controller: controller)
                            return .handled
                        }
                        .onCopyCommand {
                            guard let focusedItem else { return [] }
                            return [NSItemProvider(object: DebugCallStackSupport.copyText(for: shown(focusedItem)) as NSString)]
                        }
                    }
                    // Frame IDs last for one stop, so focus returns to the selection when the list changes.
                    .onChange(of: displayItems.map(\.id)) { keyboardRowID = nil }
                    .onChange(of: controller.selectedThreadID) { keyboardRowID = nil }
                    .accessibilityIdentifier("debug.callStack.list")
                }
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.callStack.view")
        .showsClearedSession(controller)
    }

    /// One line when it fits; otherwise the controls move under the title.
    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                headerTitle
                Spacer(minLength: 8)
                headerControls
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) { headerTitle }
                HStack(spacing: 8) { headerControls }
            }
            .padding(.vertical, 4)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: MinkTypography.toolHeaderHeight + 4, alignment: .leading)
        .background(MinkPalette.bar.color)
    }

    @ViewBuilder private var headerTitle: some View {
            Text("Call Stack")
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)

            Text(DebugCallStackSupport.frameCountSummary(displayItems))
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("debug.callStack.frameCount")

            if controller.isHistoricalMode {
                HStack(spacing: 4) {
                    MinkIcon(.history, size: 12, tint: MinkPalette.warn.color)
                    Text("Historical · Read-only")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.warn.color)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .fill(MinkPalette.homeMissingCardFill.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .stroke(MinkPalette.homeMissingCardBorder.color, lineWidth: 1)
                )
                .accessibilityIdentifier("debug.callStack.historicalBadge")
            }

    }

    @ViewBuilder private var headerControls: some View {

            Button {
                controller.toggleShowExternalCode()
            } label: {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(MinkPalette.sub.color, lineWidth: 1)
                        .frame(width: 12, height: 12)
                        .overlay {
                            if controller.showExternalCode {
                                MinkIcon(.check, size: 10, tint: MinkPalette.ink.color)
                            }
                        }
                        .accessibilityHidden(true)
                    Text("Show External Code")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .fill(MinkPalette.controlFace.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityValue(controller.showExternalCode ? "On" : "Off")
            .accessibilityAddTraits(controller.showExternalCode ? .isSelected : [])
            .accessibilityIdentifier("debug.callStack.showExternalCode")

            Button {
                copyAllFrames()
            } label: {
                MinkIcon(.copy, size: 12, tint: MinkPalette.sub.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(controller.callStack.isEmpty)
            .help("Copy All Frames")
            .accessibilityLabel("Copy All Frames")
            .accessibilityIdentifier("debug.callStack.copyAllFrames")
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("Frame")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.leading, 28)
                .padding(.trailing, 8)
                .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: 14)
                .accessibilityHidden(true)

            Text("Location")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 140, maxWidth: 220, alignment: .leading)
        }
        .frame(height: 24)
        .background(MinkPalette.bar.color)
    }

    private func frameRow(
        _ frame: DebugStackFrame,
        indicator: DebugCallStackSupport.FrameIndicator
    ) -> some View {
        let isSelected = controller.selectedFrameID == frame.frameID
        let isHovered = hoveredItemID == frame.id
        let locationText = DebugCallStackSupport.sourceLocationLabel(for: controller.shown(frame))
        let hasSource = frame.hasSource && frame.sourceFile != nil

        return frameCells(frame, indicator: indicator, isSelected: isSelected, locationText: locationText, hasSource: hasSource)
        .padding(.vertical, 4)
        .frame(minHeight: 28)
        .background(
            isSelected
                ? MinkPalette.selection.color
                : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredItemID = hovering ? frame.id : (hoveredItemID == frame.id ? nil : hoveredItemID)
        }
        .onTapGesture {
            isListFocused = true
            keyboardRowID = nil
            controller.selectFrame(frame.frameID, navigateToSource: true)
        }
        .contextMenu {
            frameContextMenu(for: frame)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [indicator.accessibilityLabel, frame.methodSignature, frame.moduleName, locationText]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            controller.selectFrame(frame.frameID, navigateToSource: true)
        }
        .accessibilityAction(named: "Copy Frame") {
            DebugVariableTreeSupport.copyToPasteboard(DebugCallStackSupport.formattedCopyLine(for: controller.shown(frame)))
        }
        .accessibilityAction(named: "Copy All Frames") { copyAllFrames() }
        .accessibilityIdentifier("debug.callStack.frame.\(frame.frameID)")
    }

    private func frameCells(
        _ frame: DebugStackFrame,
        indicator: DebugCallStackSupport.FrameIndicator,
        isSelected: Bool,
        locationText: String,
        hasSource: Bool
    ) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                indicatorGlyph(indicator)

                VStack(alignment: .leading, spacing: 1) {
                    Text(frame.methodSignature)
                        .font(MinkTypography.font(
                            size: 12,
                            weight: indicator != .none ? .semibold : .regular,
                            family: .monospaced
                        ))
                        .foregroundStyle(
                            isSelected
                                ? MinkPalette.onSelected.color
                                : (frame.isExternalCode ? MinkPalette.muted.color : MinkPalette.ink.color)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !frame.moduleName.isEmpty {
                        Text(frame.moduleName)
                            .font(MinkTypography.font(for: .badge))
                            .foregroundStyle(
                                isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color
                            )
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                if !hasSource {
                    MinkIcon(
                        .triangleAlert, size: 11,
                        tint: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.warn.color
                    )
                    .accessibilityHidden(true)
                }
                Text(locationText)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: hasSource ? .monospaced : .ui))
                    .foregroundStyle(
                        isSelected
                            ? MinkPalette.onSelectedSecondary.color
                            : (hasSource ? MinkPalette.sub.color : MinkPalette.warn.color)
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
                .padding(.horizontal, 8)
                .frame(minWidth: 140, maxWidth: 220, alignment: .leading)
        }
    }

    @ViewBuilder
    private func indicatorGlyph(_ indicator: DebugCallStackSupport.FrameIndicator) -> some View {
        switch indicator {
        case .activeExecution:
            MinkIcon(
                .nextStatementPointer,
                size: 13,
                accessibilityLabel: indicator.accessibilityLabel,
                tint: MinkPalette.paused.color
            )
            .frame(width: 16, height: 16)
        case .selectedCaller:
            // Curved green arrow matching Visual Studio's caller frame marker.
            MinkIcon(
                .cornerDownLeft,
                size: 13,
                accessibilityLabel: indicator.accessibilityLabel,
                tint: MinkPalette.pass.color
            )
            .scaleEffect(x: -1, y: 1)
            .frame(width: 16, height: 16)
        case .none:
            Color.clear
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        }
    }

    private func externalCollapsedRow(id: String, count: Int) -> some View {
        let isHovered = hoveredItemID == id
        let label = count > 1 ? "[External Code] (\(count) frames)" : "[External Code]"

        return Button {
            controller.toggleShowExternalCode()
        } label: {
            HStack(spacing: 6) {
                Color.clear.frame(width: 16, height: 16)
                Text(label)
                    .font(MinkTypography.font(for: .meta))
                    .italic()
                    .foregroundStyle(MinkPalette.muted.color)
                Spacer(minLength: 8)
                Text("Expand")
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.link.color)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(isHovered ? MinkPalette.hoverHighlightFill.color : MinkPalette.rail.color.opacity(0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering in
            hoveredItemID = hovering ? id : (hoveredItemID == id ? nil : hoveredItemID)
        }
        .accessibilityIdentifier("debug.callStack.external.\(id)")
    }

    @ViewBuilder
    private func frameContextMenu(for frame: DebugStackFrame) -> some View {
        let canOpenSource = frame.hasSource && frame.sourceFile != nil && frame.sourceLine != nil

        Button("Switch to Frame") {
            controller.selectFrame(frame.frameID, navigateToSource: true)
        }

        Button("Go to Source Code") {
            controller.openSource(of: frame)
        }
        .disabled(!canOpenSource)

        Divider()

        Button("Insert Breakpoint") {
            if let file = frame.sourceFile, let line = frame.sourceLine {
                controller.toggleSourceBreakpoint(filePath: file, line: line, isEditorLine: false)
            }
        }
        // Hints only: the app menu owns F9 and Control-F10.
        .keyboardShortcut(KeyEquivalent("\u{F70C}"), modifiers: [])
        .disabled(!canOpenSource || controller.isHistoricalMode)

        Button("Run to Cursor") {
            controller.runToCursor(frame: frame)
        }
        .keyboardShortcut(KeyEquivalent("\u{F70D}"), modifiers: .control)
        .disabled(!canOpenSource || controller.isHistoricalMode)

        Divider()

        Button("Ask AI about Frame") {
            controller.prepareAIContextForFrame(frame)
        }

        Button("Copy") {
            DebugVariableTreeSupport.copyToPasteboard(
                DebugCallStackSupport.formattedCopyLine(for: controller.shown(frame))
            )
        }
        .keyboardShortcut("c", modifiers: .command)

        Button("Copy All Frames") { copyAllFrames() }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            MinkIcon(.layers, size: 20, tint: MinkPalette.muted.color)
            Text(controller.activeSession?.stage == .running ? "Application is running" : "No call stack available")
                .font(MinkTypography.font(for: .control))
                .foregroundStyle(MinkPalette.ink.color)
            Text("Pause execution or hit a breakpoint to inspect stack frames.")
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

/// Visual Studio–fidelity Threads tool window (`HiugO` / `S86v3A`, #123).
@MainActor
public struct DebugThreadsView: View {
    /// ID 84 pt, Name 120 pt, Location 160 pt and two dividers.
    static let minTableWidth: CGFloat = 366
    @Bindable private var controller: DebugController
    @State private var hoveredThreadID: Int64?
    @State private var keyboardThreadID: Int64?
    @FocusState private var isListFocused: Bool

    public init(controller: DebugController) {
        self.controller = controller
    }

    private var focusedThreadID: Int64? {
        DebugCallStackSupport.focusedRowID(
            explicit: keyboardThreadID,
            selected: controller.selectedThreadID,
            rows: controller.threads.map(\.id)
        )
    }

    private func moveFocus(by offset: Int, scroll: ScrollViewProxy) -> KeyPress.Result {
        guard let id = DebugCallStackSupport.movedRowID(
            from: focusedThreadID, by: offset, rows: controller.threads.map(\.id)
        ) else { return .ignored }
        keyboardThreadID = id
        scroll.scrollTo(id)
        return .handled
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()

            if controller.threads.isEmpty {
                emptyState
            } else {
                NarrowScrollingTable(minWidth: DebugThreadsView.minTableWidth) {
                    columnHeader
                    MinkHairlineDivider()
                    ScrollViewReader { scroll in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(controller.threads) { thread in
                                    threadRow(thread)
                                        .debugRowFocusRing(isListFocused && focusedThreadID == thread.id)
                                }
                            }
                        }
                        .focusable()
                        .focused($isListFocused)
                        .focusEffectDisabled()
                        .onKeyPress(.upArrow) { moveFocus(by: -1, scroll: scroll) }
                        .onKeyPress(.downArrow) { moveFocus(by: 1, scroll: scroll) }
                        .onKeyPress(.return) {
                            guard let id = focusedThreadID else { return .ignored }
                            controller.selectThread(id)
                            return .handled
                        }
                        .onCopyCommand {
                            guard let thread = controller.threads.first(where: { $0.id == focusedThreadID }) else { return [] }
                            return [NSItemProvider(object: DebugCallStackSupport.formattedCopyLine(for: thread) as NSString)]
                        }
                    }
                    .onChange(of: controller.threads.map(\.id)) { keyboardThreadID = nil }
                    .onChange(of: controller.selectedThreadID) { keyboardThreadID = nil }
                    .accessibilityIdentifier("debug.threads.list")
                }
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.threads.view")
        .showsClearedSession(controller)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Threads")
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)

            Text("\(controller.threads.count)")
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(MinkPalette.controlInactiveFill.color)
                )

            if controller.isHistoricalMode {
                Text("Historical · Read-only")
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.warn.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .fill(MinkPalette.homeMissingCardFill.color)
                    )
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .frame(height: MinkTypography.toolHeaderHeight)
        .background(MinkPalette.bar.color)
    }

    /// Holds the marker and a ten-digit thread ID on one line (#966).
    static let threadIDColumnWidth: CGFloat = 116

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("ID")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.leading, 28)
                .padding(.trailing, 8)
                .frame(width: Self.threadIDColumnWidth, alignment: .leading)

            headerDivider

            Text("Name")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 120, maxWidth: 180, alignment: .leading)

            headerDivider

            Text("Location")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 24)
        .background(MinkPalette.bar.color)
    }

    private var headerDivider: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: 1, height: 14)
            .accessibilityHidden(true)
    }

    private func threadRow(_ thread: DebugThreadInfo) -> some View {
        let isSelected = controller.selectedThreadID == thread.id
        let isHovered = hoveredThreadID == thread.id
        let isActiveThread = thread.isActive || controller.activeSession?.activeThreadId == thread.id

        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                if isActiveThread {
                    MinkIcon(
                        .nextStatementPointer,
                        size: 12,
                        accessibilityLabel: "Active thread",
                        tint: MinkPalette.paused.color
                    )
                    .frame(width: 14, height: 14)
                } else {
                    Color.clear
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }

                Text(verbatim: String(thread.id))
                    .lineLimit(1)
                    .font(MinkTypography.font(
                        size: 12,
                        weight: isActiveThread ? .semibold : .regular,
                        family: .monospaced
                    ))
                    .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color)
            }
            .padding(.horizontal, 8)
            .frame(width: Self.threadIDColumnWidth, alignment: .leading)

            Text(thread.name.isEmpty ? "Thread \(thread.id)" : thread.name)
                .font(MinkTypography.font(
                    size: 12,
                    weight: isActiveThread ? .semibold : .regular,
                    family: .ui
                ))
                .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .frame(minWidth: 120, maxWidth: 180, alignment: .leading)

            Text(thread.topFrameLocation ?? "[External Code]")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                .foregroundStyle(
                    isSelected
                        ? MinkPalette.onSelectedSecondary.color
                        : (thread.topFrameLocation != nil ? MinkPalette.sub.color : MinkPalette.muted.color)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 25)
        .background(
            isSelected
                ? MinkPalette.selection.color
                : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredThreadID = hovering ? thread.id : (hoveredThreadID == thread.id ? nil : hoveredThreadID)
        }
        .onTapGesture {
            isListFocused = true
            keyboardThreadID = nil
            guard !controller.isHistoricalMode else { return }
            controller.selectThread(thread.id)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [
                isActiveThread ? "Active thread" : nil,
                "Thread \(thread.id)",
                thread.name,
                thread.topFrameLocation ?? "External Code",
            ]
            .compactMap { $0 }
            .joined(separator: ", ")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { controller.selectThread(thread.id) }
        .accessibilityIdentifier("debug.threads.row.\(thread.id)")
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            MinkIcon(.workflow, size: 20, tint: MinkPalette.muted.color)
            Text("No threads available")
                .font(MinkTypography.font(for: .control))
                .foregroundStyle(MinkPalette.ink.color)
            Text("Pause execution to inspect active managed threads.")
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

/// Fills the pane, and below `minWidth` scrolls header and rows sideways together.
private struct NarrowScrollingTable<Content: View>: View {
    let minWidth: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .frame(width: max(geometry.size.width, minWidth), height: geometry.size.height, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}

private extension View {
    /// Keyboard focus ring, drawn inside the row so it stays distinct from the selection fill.
    func debugRowFocusRing(_ visible: Bool) -> some View {
        overlay {
            if visible {
                RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}
