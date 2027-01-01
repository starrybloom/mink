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
            // A folded row (negative ID) stays folded even as the top of the stack.
            let shouldCollapse = !showExternalCode && frame.isExternalCode && (ind == .none || frame.frameID < 0)
            if shouldCollapse {
                if externalFirstFrame == nil {
                    externalFirstFrame = frame
                }
                externalRunCount += 1
            } else {
                flushExternalRun()
                result.append(.frame(frame, indicator: ind))
            }
        }
        flushExternalRun()
        return result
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
    @Bindable private var controller: DebugController
    @State private var hoveredItemID: String?

    public init(controller: DebugController) {
        self.controller = controller
    }

    private var displayItems: [DebugCallStackSupport.CallStackDisplayItem] {
        DebugCallStackSupport.buildDisplayItems(
            frames: controller.callStack,
            activeFrame: controller.activeExecutionFrame,
            selectedCallerFrame: controller.selectedCallerFrame,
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
                columnHeader
                MinkHairlineDivider()
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(displayItems) { item in
                            switch item {
                            case .frame(let frame, let indicator):
                                frameRow(frame, indicator: indicator)
                            case .collapsedExternal(let id, let count, _):
                                externalCollapsedRow(id: id, count: count)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("debug.callStack.list")
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.callStack.view")
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Call Stack")
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)

            Text("\(controller.callStack.count)")
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(MinkPalette.controlInactiveFill.color)
                )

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

            Spacer(minLength: 8)

            Button {
                controller.toggleShowExternalCode()
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(
                        controller.showExternalCode ? .eye : .layers,
                        size: 12,
                        tint: controller.showExternalCode ? MinkPalette.accent.color : MinkPalette.sub.color
                    )
                    Text("Show External Code")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(
                            controller.showExternalCode ? MinkPalette.accent.color : MinkPalette.sub.color
                        )
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .fill(
                            controller.showExternalCode
                                ? MinkPalette.accent.color.opacity(0.14)
                                : MinkPalette.controlFace.color
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .stroke(
                            controller.showExternalCode
                                ? MinkPalette.accent.color.opacity(0.45)
                                : MinkPalette.controlBorder.color,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("debug.callStack.showExternalCode")
        }
        .padding(.horizontal, 10)
        .frame(height: MinkTypography.toolHeaderHeight + 4)
        .background(MinkPalette.bar.color)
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
        let locationText = DebugCallStackSupport.sourceLocationLabel(for: frame)
        let hasSource = frame.hasSource && frame.sourceFile != nil

        return HStack(spacing: 0) {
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

            Text(locationText)
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: hasSource ? .monospaced : .ui))
                .italic(!hasSource)
                .foregroundStyle(
                    isSelected
                        ? MinkPalette.onSelectedSecondary.color
                        : (hasSource ? MinkPalette.sub.color : MinkPalette.checkpointDisabledText.color)
                )
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .frame(minWidth: 140, maxWidth: 220, alignment: .leading)
        }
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
        .accessibilityIdentifier("debug.callStack.frame.\(frame.frameID)")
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
            if let file = frame.sourceFile, let line = frame.sourceLine {
                controller.onOpenLocation?(file, line, frame.sourceColumn)
            }
        }
        .disabled(!canOpenSource)

        Divider()

        Button("Insert Breakpoint") {
            if let file = frame.sourceFile, let line = frame.sourceLine {
                controller.toggleSourceBreakpoint(filePath: file, line: line)
            }
        }
        .disabled(!canOpenSource || controller.isHistoricalMode)

        Button("Run to Cursor") {
            if let file = frame.sourceFile, let line = frame.sourceLine {
                controller.runToCursor(filePath: file, line: line)
            }
        }
        .disabled(!canOpenSource || controller.isHistoricalMode)

        Divider()

        Button("Ask AI about Frame") {
            controller.prepareAIContextForFrame(frame)
        }

        Button("Copy") {
            DebugVariableTreeSupport.copyToPasteboard(
                DebugCallStackSupport.formattedCopyLine(for: frame)
            )
        }

        Button("Copy All Frames") {
            DebugCallStackSupport.copyAllFramesToPasteboard(
                frames: controller.callStack,
                activeFrame: controller.activeExecutionFrame,
                selectedCallerFrame: controller.selectedCallerFrame,
                showExternalCode: controller.showExternalCode
            )
        }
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
    @Bindable private var controller: DebugController
    @State private var hoveredThreadID: Int64?

    public init(controller: DebugController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()

            if controller.threads.isEmpty {
                emptyState
            } else {
                columnHeader
                MinkHairlineDivider()
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(controller.threads) { thread in
                            threadRow(thread)
                        }
                    }
                }
                .accessibilityIdentifier("debug.threads.list")
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.threads.view")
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

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("ID")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.leading, 28)
                .padding(.trailing, 8)
                .frame(width: 84, alignment: .leading)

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

                Text("\(thread.id)")
                    .font(MinkTypography.font(
                        size: 12,
                        weight: isActiveThread ? .semibold : .regular,
                        family: .monospaced
                    ))
                    .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color)
            }
            .padding(.horizontal, 8)
            .frame(width: 84, alignment: .leading)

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
