import Foundation
import MinkDesignSystem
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

    public static func glyphState(for record: SessionBreakpoint) -> BreakpointGlyphState {
        if !record.enabled || record.verificationState == .disabled {
            return .disabled
        }
        switch record.verificationState {
        case .verified: return .verified
        case .warning: return .warning
        case .rejected: return .rejected
        case .unbound: return .unbound
        case .pending: return .pending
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
    public static func resolvedLocationDisplay(for record: SessionBreakpoint) -> String {
        guard record.kind == .function else { return locationDisplay(for: record) }
        let path = record.resolvedSourcePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !path.isEmpty, let line = record.boundLine, line > 0 else { return "Not resolved" }
        return "\((path as NSString).lastPathComponent):\(line)"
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

    public static func tooltipText(for record: SessionBreakpoint) -> String {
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
            lines.append("Location: \(resolvedLocationDisplay(for: record))")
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
}

/// Visual Studio–fidelity Breakpoints tool window (`Fccdq` / `eiyFg`, #821, #118–#120).
@MainActor
public struct DebugBreakpointsWindowView: View {
    @Bindable private var controller: DebugController
    @State private var selectedBreakpointID: String?
    @State private var hoveredBreakpointID: String?
    @FocusState private var newFunctionNameFocused: Bool

    public init(controller: DebugController) {
        self.controller = controller
    }

    private var allEnabled: Bool {
        DebugBreakpointsWindowSupport.areAllEnabled(controller.breakpoints)
    }

    private var hasSelection: Bool {
        guard let selectedBreakpointID else { return false }
        return controller.breakpoints.contains { $0.id == selectedBreakpointID }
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
                if let id = selectedBreakpointID {
                    controller.deleteBreakpoint(id: id)
                    selectedBreakpointID = nil
                }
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
                icon: allEnabled ? .circleMinus : .circleCheck,
                label: allEnabled ? "Disable All Breakpoints" : "Enable All Breakpoints",
                tooltip: allEnabled ? "Disable All Breakpoints" : "Enable All Breakpoints",
                identifier: "debug.breakpoints.toggleAll",
                isDisabled: controller.breakpoints.isEmpty
            ) {
                controller.setAllBreakpointsEnabled(!allEnabled)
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
        let glyphState = DebugBreakpointsWindowSupport.glyphState(for: record)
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

                breakpointGlyph(
                    state: glyphState,
                    isConditional: DebugBreakpointsWindowSupport.hasConditionOrHitCount(record)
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
                        let resolved = DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: record)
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
            .padding(.horizontal, 8)
            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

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
        }
        .padding(.vertical, 4)
        .frame(minHeight: 26)
        .background(
            isSelected
                ? MinkPalette.selection.color
                : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .contentShape(Rectangle())
        .help(DebugBreakpointsWindowSupport.tooltipText(for: record))
        .onHover { hovering in
            hoveredBreakpointID = hovering ? record.id : (hoveredBreakpointID == record.id ? nil : hoveredBreakpointID)
        }
        .onTapGesture {
            selectedBreakpointID = record.id
            controller.navigateToBreakpoint(record)
        }
        .onTapGesture(count: 2) {
            selectedBreakpointID = record.id
            controller.navigateToBreakpoint(record)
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

    @ViewBuilder
    private func breakpointGlyph(
        state: DebugBreakpointsWindowSupport.BreakpointGlyphState,
        isConditional: Bool
    ) -> some View {
        ZStack {
            switch state {
            case .verified:
                Circle()
                    .fill(MinkPalette.breakpointFill.color)
                    .frame(width: 11, height: 11)
            case .disabled:
                Circle()
                    .stroke(MinkPalette.breakpointStroke.color, lineWidth: 1.5)
                    .frame(width: 11, height: 11)
            case .warning:
                MinkIcon(.triangleAlert, size: 12, tint: MinkPalette.warn.color)
            case .rejected:
                MinkIcon(.circleX, size: 12, tint: MinkPalette.fail.color)
            case .unbound, .pending:
                Circle()
                    .strokeBorder(MinkPalette.breakpointStroke.color, style: StrokeStyle(lineWidth: 1.5, dash: [2, 1.5]))
                    .frame(width: 11, height: 11)
            }

            if isConditional && (state == .verified || state == .disabled || state == .pending || state == .unbound) {
                Text("+")
                    .font(MinkTypography.font(size: 8, weight: .bold, family: .ui))
                    .foregroundStyle(state == .verified ? MinkPalette.onPrimary.color : MinkPalette.breakpointFill.color)
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityLabel(state.accessibilityLabel)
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
