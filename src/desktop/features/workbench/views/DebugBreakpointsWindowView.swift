import Foundation
import MinkDesignSystem
import AppKit
import SwiftUI

/// Pure formatting and glyph-state helpers for the Breakpoints tool window (#821, #118–#120).
public enum DebugBreakpointsWindowSupport {
    public enum BreakpointGlyphState: String, Sendable, Equatable {
        case verified
        case disabled
        case warning
        case rejected
        case unbound
        case pending

        public var accessibilityLabel: String {
            switch self {
            case .verified: return "Verified breakpoint"
            case .disabled: return "Disabled breakpoint"
            case .warning: return "Breakpoint warning"
            case .rejected: return "Rejected breakpoint"
            case .unbound: return "Unbound breakpoint"
            case .pending: return "Pending breakpoint"
            }
        }
    }

    public static func glyphState(for record: SessionBreakpoint, isSessionActive: Bool = true) -> BreakpointGlyphState {
        if !record.enabled || record.verificationState == .disabled {
            return .disabled
        }
        switch record.verificationState {
        case .verified: return .verified
        case .warning: return .warning
        case .rejected: return .rejected
        case .unbound: return .unbound
        case .pending: return isSessionActive ? .pending : .verified
        case .disabled: return .disabled
        }
    }

    public static func hasConditionOrHitCount(_ record: SessionBreakpoint) -> Bool {
        let hasCondition = !(record.condition?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasHitCount = record.hitCountOperator != nil && record.hitCountValue != nil
        return hasCondition || hasHitCount
    }

    public static func locationDisplay(for record: SessionBreakpoint) -> String {
        switch record.kind {
        case .function:
            let name = record.functionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? "(Function breakpoint)" : name
        case .source:
            let fileName: String
            if let path = record.canonicalPath, !path.isEmpty {
                fileName = (path as NSString).lastPathComponent
            } else {
                fileName = "(Unknown file)"
            }
            if let line = record.boundLine ?? record.requestedLine {
                return "\(fileName), line \(line)"
            }
            return fileName
        }
    }

    /// Resolved source location for a function breakpoint binding (#854).
    public static func resolvedLocationDisplay(for record: SessionBreakpoint, isSessionActive: Bool = true) -> String {
        guard record.kind == .function else { return locationDisplay(for: record) }
        let path = record.resolvedSourcePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !path.isEmpty, let line = record.boundLine, line > 0 {
            return "\((path as NSString).lastPathComponent):\(line)"
        }
        // The debugger can accept a function before it knows the source (#1100).
        switch record.verificationState {
        case .verified where isSessionActive: return "Bound"
        case .pending where isSessionActive: return "Pending"
        default: return "Not resolved"
        }
    }

    public static func conditionSummary(for record: SessionBreakpoint) -> String? {
        var parts: [String] = []
        if let condition = record.condition?.trimmingCharacters(in: .whitespacesAndNewlines),
           !condition.isEmpty {
            parts.append("Condition: \(condition)")
        }
        if let op = record.hitCountOperator, let value = record.hitCountValue {
            let symbol: String
            switch op {
            case .equal: symbol = "="
            case .greaterOrEqual: symbol = ">="
            case .multipleOf: symbol = "%"
            }
            parts.append("Hit Count: \(symbol) \(value)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public static func tooltipText(for record: SessionBreakpoint, isSessionActive: Bool = true) -> String {
        var lines: [String] = []
        switch record.kind {
        case .source:
            if let path = record.canonicalPath, !path.isEmpty {
                if let bound = record.boundLine, let req = record.requestedLine, bound != req {
                    lines.append("\(path) (requested line \(req), bound at line \(bound))")
                } else if let line = record.boundLine ?? record.requestedLine {
                    lines.append("\(path):\(line)")
                } else {
                    lines.append(path)
                }
            }
        case .function:
            lines.append("Function: \(record.functionName ?? "")")
            lines.append("Location: \(resolvedLocationDisplay(for: record, isSessionActive: isSessionActive))")
        }
        lines.append("Status: \(glyphState(for: record).accessibilityLabel)")
        if let cond = conditionSummary(for: record) {
            lines.append(cond)
        }
        if let message = record.verificationMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            lines.append(message)
        }
        return lines.joined(separator: "\n")
    }

    public static func areAllEnabled(_ records: [SessionBreakpoint]) -> Bool {
        !records.isEmpty && records.allSatisfy(\.enabled)
    }

    public static func canEnableAll(_ records: [SessionBreakpoint]) -> Bool {
        records.contains { !$0.enabled }
    }

    public static func canDisableAll(_ records: [SessionBreakpoint]) -> Bool {
        records.contains { $0.enabled }
    }
}

/// Visual Studio–fidelity Breakpoints tool window (`Fccdq` / `eiyFg`, #821, #118–#120).
@MainActor
public struct DebugBreakpointsWindowView: View {
    @Bindable private var controller: DebugController
    @State private var selectedBreakpointID: String?
    @State private var hoveredBreakpointID: String?
    @FocusState private var newFunctionNameFocused: Bool
    @FocusState private var isListFocused: Bool

    public init(controller: DebugController) {
        self.controller = controller
    }

    private var hasSelection: Bool {
        guard let selectedBreakpointID else { return false }
        return controller.breakpoints.contains { $0.id == selectedBreakpointID }
    }

    private func deleteSelected() -> KeyPress.Result {
        guard hasSelection, let id = selectedBreakpointID else { return .ignored }
        controller.deleteBreakpoint(id: id)
        selectedBreakpointID = nil
        return .handled
    }

    /// Selects a row, goes to its line and keeps the keyboard in the list.
    private func select(_ record: SessionBreakpoint) {
        selectedBreakpointID = record.id
        // Take the keyboard from the editor now, not on SwiftUI's next update,
        // so that no key pressed after the click can edit source text.
        (NSApp.currentEvent?.window ?? NSApp.keyWindow)?.makeFirstResponder(nil)
        isListFocused = true
        Task {
            await controller.showBreakpoint(record)
            // The workbench gives the bottom panel focus on its next update;
            // take the keyboard back from the panel once that has happened.
            try? await Task.sleep(for: .milliseconds(50))
            guard selectedBreakpointID == record.id else { return }
            isListFocused = true
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            MinkHairlineDivider()

            if controller.isNewFunctionBreakpointOpen {
                newFunctionBreakpointBar
                MinkHairlineDivider()
            }

            if let warning = controller.breakpointWarningMessage,
               !warning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                warningBanner(warning)
                MinkHairlineDivider()
            }

            if controller.filteredBreakpoints.isEmpty {
                emptyState
            } else {
                columnHeader
                MinkHairlineDivider()
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(controller.filteredBreakpoints, id: \.id) { record in
                            breakpointRow(record)
                        }
                    }
                }
                .focusable()
                .focused($isListFocused)
                .focusEffectDisabled()
                // The Mac Delete key sends U+007F, which is not `.delete`.
                .onKeyPress(keys: [.delete, .deleteForward, "\u{7F}"]) { _ in deleteSelected() }
                .accessibilityIdentifier("debug.breakpoints.list")
            }
        }
        .background(MinkPalette.canvas.color)
        .onAppear {
            if controller.isNewFunctionBreakpointOpen { newFunctionNameFocused = true }
        }
        .onChange(of: controller.newFunctionBreakpointFocusRequest) { _, _ in
            if controller.isNewFunctionBreakpointOpen { newFunctionNameFocused = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.breakpoints.view")
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            toolbarIconButton(
                icon: .plus,
                label: "New Function Breakpoint",
                tooltip: "New Function Breakpoint",
                identifier: "debug.breakpoints.newFunction",
                isDisabled: false
            ) {
                controller.openNewFunctionBreakpointSheet()
            }

            toolbarIconButton(
                icon: .trash2,
                label: "Delete Breakpoint",
                tooltip: "Delete Selected Breakpoint",
                identifier: "debug.breakpoints.delete",
                isDisabled: !hasSelection
            ) {
                _ = deleteSelected()
            }

            toolbarIconButton(
                icon: .copyX,
                label: "Delete All Breakpoints",
                tooltip: "Delete All Breakpoints",
                identifier: "debug.breakpoints.deleteAll",
                isDisabled: controller.breakpoints.isEmpty
            ) {
                controller.deleteAllBreakpoints()
                selectedBreakpointID = nil
            }

            toolbarIconButton(
                icon: .circleCheck,
                label: "Enable All Breakpoints",
                tooltip: "Enable All Breakpoints",
                identifier: "debug.breakpoints.enableAll",
                isDisabled: !DebugBreakpointsWindowSupport.canEnableAll(controller.breakpoints)
            ) {
                controller.setAllBreakpointsEnabled(true)
            }

            toolbarIconButton(
                icon: .circleMinus,
                label: "Disable All Breakpoints",
                tooltip: "Disable All Breakpoints",
                identifier: "debug.breakpoints.disableAll",
                isDisabled: !DebugBreakpointsWindowSupport.canDisableAll(controller.breakpoints)
            ) {
                controller.setAllBreakpointsEnabled(false)
            }

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)
                .accessibilityHidden(true)

            HStack(spacing: 5) {
                MinkIcon(.search, size: 12, tint: MinkPalette.sub.color)
                TextField("Search breakpoints", text: $controller.breakpointsSearchQuery)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityIdentifier("debug.breakpoints.search")

                if !controller.breakpointsSearchQuery.isEmpty {
                    Button {
                        controller.breakpointsSearchQuery = ""
                    } label: {
                        MinkIcon(.x, size: 11, tint: MinkPalette.sub.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .frame(maxWidth: 240)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .fill(MinkPalette.filterFieldBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            Spacer(minLength: 4)

            Text("\(controller.filteredBreakpoints.count)")
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(MinkPalette.controlInactiveFill.color)
                )
        }
        .padding(.horizontal, 8)
        .frame(height: MinkTypography.toolHeaderHeight + 4)
        .background(MinkPalette.bar.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.breakpoints.toolbar")
    }

    private func toolbarIconButton(
        icon: MinkIconName,
        label: String,
        tooltip: String,
        identifier: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkIcon(
                icon,
                size: 13,
                tint: isDisabled ? MinkPalette.checkpointDisabledText.color : MinkPalette.ink.color
            )
            .frame(width: 24, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(tooltip)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - New Function Breakpoint Inline Bar

    private var newFunctionBreakpointBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                MinkIcon(.squareFunction, size: 14, tint: MinkPalette.accent.color)
                TextField("Function name (e.g. Namespace.Type.Method)", text: $controller.newFunctionBreakpointName)
                    .textFieldStyle(.plain)
                    .focused($newFunctionNameFocused)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                    .onSubmit {
                        controller.submitNewFunctionBreakpoint()
                    }
                    .accessibilityIdentifier("debug.breakpoints.newFunction.name")

                TextField("Condition (optional)", text: $controller.newFunctionBreakpointCondition)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .frame(maxWidth: 180)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                    .onSubmit {
                        controller.submitNewFunctionBreakpoint()
                    }
                    .accessibilityIdentifier("debug.breakpoints.newFunction.condition")

                Button(controller.editingFunctionBreakpointID == nil ? "Add" : "Save") {
                    controller.submitNewFunctionBreakpoint()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("debug.breakpoints.newFunction.submit")

                Button("Cancel") {
                    controller.dismissNewFunctionBreakpointSheet()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("debug.breakpoints.newFunction.cancel")
            }

            if let error = controller.newFunctionBreakpointError, !error.isEmpty {
                Text(error)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.fail.color)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(MinkPalette.rail.color)
    }

    private func warningBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            MinkIcon(.triangleAlert, size: 13, tint: MinkPalette.warn.color)
            Text(message)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MinkPalette.homeMissingCardFill.color)
        .accessibilityIdentifier("debug.breakpoints.warningBanner")
    }

    // MARK: - Table

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("Name")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: 14)
                .accessibilityHidden(true)

            Text("Conditions / Hit Count")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 160, maxWidth: 260, alignment: .leading)
        }
        .frame(height: 24)
        .background(MinkPalette.bar.color)
    }

    private func breakpointRow(_ record: SessionBreakpoint) -> some View {
        let isSelected = selectedBreakpointID == record.id
        let isHovered = hoveredBreakpointID == record.id
        let glyphState = DebugBreakpointsWindowSupport.glyphState(
            for: record,
            isSessionActive: controller.hasLiveSession
        )
        let glyphKind = DebugGutterOverlayHelpers.glyphKind(
            for: record,
            atLine: record.boundLine ?? record.requestedLine,
            isSessionActive: controller.hasLiveSession
        )
        let location = DebugBreakpointsWindowSupport.locationDisplay(for: record)
        let conditionText = DebugBreakpointsWindowSupport.conditionSummary(for: record)

        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Toggle(
                    isOn: Binding(
                        get: { record.enabled },
                        set: { controller.setBreakpointEnabled(id: record.id, enabled: $0) }
                    )
                ) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Enable breakpoint \(location)")
                .accessibilityIdentifier("debug.breakpoints.toggle.\(record.id)")

                Button { select(record) } label: {
                    HStack(spacing: 6) {
                        DebugBreakpointGlyphView(
                            kind: glyphKind,
                            isConditional: DebugBreakpointsWindowSupport.hasConditionOrHitCount(record),
                            isSessionActive: controller.hasLiveSession,
                            size: 12
                        )

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(location)
                                    .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                                    .foregroundStyle(
                                        isSelected
                                            ? MinkPalette.onSelected.color
                                            : (record.enabled ? MinkPalette.ink.color : MinkPalette.muted.color)
                                    )
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if record.kind == .function {
                                    Text("Function")
                                        .font(MinkTypography.font(for: .badge))
                                        .foregroundStyle(MinkPalette.sub.color)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(MinkPalette.controlInactiveFill.color)
                                        )
                                }
                            }

                            if let warning = record.verificationMessage, !warning.isEmpty {
                                Text(warning)
                                    .font(MinkTypography.font(for: .badge))
                                    .foregroundStyle(
                                        glyphState == .rejected ? MinkPalette.fail.color : MinkPalette.warn.color
                                    )
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            if record.kind == .function {
                                let resolved = DebugBreakpointsWindowSupport.resolvedLocationDisplay(
                                    for: record, isSessionActive: controller.hasLiveSession
                                )
                                Text(resolved)
                                    .font(MinkTypography.font(for: .badge))
                                    .foregroundStyle(
                                        isSelected
                                            ? MinkPalette.onSelectedSecondary.color
                                            : (resolved == "Not resolved" ? MinkPalette.muted.color : MinkPalette.sub.color)
                                    )
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .accessibilityIdentifier("debug.breakpoints.resolvedLocation.\(record.id)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            Button { select(record) } label: {
                Text(conditionText ?? "—")
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(
                        isSelected
                            ? MinkPalette.onSelectedSecondary.color
                            : (conditionText != nil ? MinkPalette.ink.color : MinkPalette.muted.color)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 160, maxWidth: 260, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
        .padding(.vertical, 4)
        .frame(minHeight: 26)
        .background(
            isSelected
                ? MinkPalette.selection.color
                : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .contentShape(Rectangle())
        .help(DebugBreakpointsWindowSupport.tooltipText(for: record, isSessionActive: controller.hasLiveSession))
        .onHover { hovering in
            hoveredBreakpointID = hovering ? record.id : (hoveredBreakpointID == record.id ? nil : hoveredBreakpointID)
        }
        .contextMenu {
            Button("Go to Source Code") {
                controller.navigateToBreakpoint(record)
            }
            .disabled(!controller.canNavigateToBreakpoint(record))

            Button("Conditions…") {
                if record.kind == .function {
                    controller.editFunctionBreakpoint(id: record.id)
                } else {
                    controller.openBreakpointSettingsPeek(breakpointID: record.id)
                }
            }

            Divider()

            Button(record.enabled ? "Disable" : "Enable") {
                controller.setBreakpointEnabled(id: record.id, enabled: !record.enabled)
            }

            Button("Delete", role: .destructive) {
                controller.deleteBreakpoint(id: record.id)
                if selectedBreakpointID == record.id {
                    selectedBreakpointID = nil
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.breakpoints.row.\(record.id)")
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            MinkIcon(.circleDot, size: 20, tint: MinkPalette.muted.color)
            Text(controller.breakpointsSearchQuery.isEmpty ? "No breakpoints set" : "No matching breakpoints")
                .font(MinkTypography.font(for: .control))
                .foregroundStyle(MinkPalette.ink.color)
            Text(
                controller.breakpointsSearchQuery.isEmpty
                    ? "Click in the editor gutter or add a function breakpoint above."
                    : "Try clearing the search query to see all breakpoints."
            )
            .font(MinkTypography.font(for: .meta))
            .foregroundStyle(MinkPalette.sub.color)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
