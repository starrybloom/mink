import Foundation
import MinkDesignSystem
import SwiftUI

/// Pure formatting and node conversion helpers for Watch & QuickWatch (#125).
public enum DebugWatchSupport {
    public static func rootNode(from result: DebugEvaluateResult) -> DebugVariableNode {
        DebugVariableNode(
            id: result.id,
            name: result.expression,
            value: result.value,
            typeName: result.typeName,
            evaluateName: result.expression,
            variablesReference: result.variablesReference,
            hasChildren: result.hasChildren,
            changed: false,
            errorMessage: result.errorMessage,
            canSetValue: false
        )
    }

    public static func displayValue(for entry: DebugWatchEntry, hexadecimal: Bool = false) -> String {
        if let error = entry.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !error.isEmpty {
            return error
        }
        if !entry.value.isEmpty {
            return DebugValueFormatting.formatDisplayValue(
                raw: entry.value,
                typeName: entry.typeName,
                hexadecimal: hexadecimal
            )
        }
        return entry.isStale ? "<unavailable>" : ""
    }

    public static func filterEntries(_ entries: [DebugWatchEntry], query: String) -> [DebugWatchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter { entry in
            entry.expression.localizedCaseInsensitiveContains(trimmed)
                || entry.value.localizedCaseInsensitiveContains(trimmed)
                || entry.typeName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public static func normalizedWatchExpression(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func staleStatusLabel(for entry: DebugWatchEntry) -> String? {
        entry.isStale ? "Stale" : nil
    }
}

/// Visual Studio–fidelity Watch tool window (`wDGZt` / `WxSPk`, #125).
@MainActor
public struct DebugWatchView: View {
    @Bindable private var controller: DebugController

    @State private var selectedWatchID: String?
    @State private var hoveredWatchID: String?
    @State private var editingWatchID: String?
    @State private var editingExpression: String = ""
    @State private var newWatchExpression: String = ""
    @State private var filterQuery: String = ""

    private var filteredWatches: [DebugWatchEntry] {
        DebugWatchSupport.filterEntries(controller.watches, query: filterQuery)
    }

    public init(controller: DebugController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()
            columnHeader
            MinkHairlineDivider()

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filteredWatches) { entry in
                        watchEntryBlock(entry)
                    }

                    addWatchBottomRow
                }
            }
            .accessibilityIdentifier("debug.watch.list")
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.watch.view")
    }

    // MARK: - Header & Columns

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Watch")
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)

            Text("\(controller.watches.count)")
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

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                MinkIcon(.search, size: 11, tint: MinkPalette.muted.color)
                    .accessibilityHidden(true)
                TextField("Filter Watch…", text: $filterQuery)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .frame(width: 110)
                    .accessibilityLabel("Filter Watch")
                    .accessibilityIdentifier("debug.watch.filter")
                if !filterQuery.isEmpty {
                    Button {
                        filterQuery = ""
                    } label: {
                        MinkIcon(.x, size: 10, tint: MinkPalette.muted.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Watch filter")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .fill(MinkPalette.controlFace.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            Button {
                controller.hexadecimalDisplay.toggle()
            } label: {
                Text("0x")
                    .font(MinkTypography.font(size: 11, weight: controller.hexadecimalDisplay ? .semibold : .medium, family: .monospaced))
                    .foregroundStyle(controller.hexadecimalDisplay ? MinkPalette.accent.color : MinkPalette.sub.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(controller.hexadecimalDisplay ? MinkPalette.selection.color.opacity(0.35) : MinkPalette.controlInactiveFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(controller.hexadecimalDisplay ? MinkPalette.accent.color : MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Toggle Hexadecimal Display")
            .accessibilityLabel("Hexadecimal Display")
            .accessibilityValue(controller.hexadecimalDisplay ? "On" : "Off")
            .accessibilityIdentifier("debug.watch.hexToggle")

            Button {
                controller.clearWatches()
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(
                        .trash2,
                        size: 12,
                        tint: controller.watches.isEmpty
                            ? MinkPalette.checkpointDisabledText.color
                            : MinkPalette.sub.color
                    )
                    Text("Clear All")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(
                            controller.watches.isEmpty
                                ? MinkPalette.checkpointDisabledText.color
                                : MinkPalette.sub.color
                        )
                }
            }
            .buttonStyle(.plain)
            .disabled(controller.watches.isEmpty)
            .accessibilityIdentifier("debug.watch.clearAll")
        }
        .padding(.horizontal, 10)
        .frame(height: MinkTypography.toolHeaderHeight)
        .background(MinkPalette.bar.color)
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            headerCell("Name")
                .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
            headerDivider
            headerCell("Value")
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            headerDivider
            headerCell("Type")
                .frame(minWidth: 120, maxWidth: 180, alignment: .leading)
            // Actions column space
            Color.clear
                .frame(width: 52)
                .accessibilityHidden(true)
        }
        .frame(height: 24)
        .background(MinkPalette.bar.color)
    }

    private func headerCell(_ title: String) -> some View {
        Text(title)
            .font(MinkTypography.font(for: .sectionHeader))
            .foregroundStyle(MinkPalette.sub.color)
            .padding(.horizontal, 8)
            .lineLimit(1)
    }

    private var headerDivider: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: 1, height: 14)
            .accessibilityHidden(true)
    }

    // MARK: - Watch rows

    @ViewBuilder
    private func watchEntryBlock(_ entry: DebugWatchEntry) -> some View {
        let isSelected = selectedWatchID == entry.id
        let isHovered = hoveredWatchID == entry.id
        let isEditing = editingWatchID == entry.id
        let canExpand = entry.hasChildren && entry.variablesReference != 0 && !entry.isStale
        let isExpanded = canExpand && controller.expandedVariableChildren[entry.variablesReference] != nil
        let isExpanding = canExpand && controller.expandingVariableRefs.contains(entry.variablesReference)
        let hasError = !(entry.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let expansionError = entry.variablesReference != 0
            ? controller.variableExpansionErrors[entry.variablesReference]
            : nil

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                // Name / Expression column
                HStack(spacing: 4) {
                    if isExpanding {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 14, height: 14)
                    } else if canExpand {
                        Button {
                            if isExpanded {
                                controller.collapseVariable(reference: entry.variablesReference)
                            } else {
                                controller.expandVariable(reference: entry.variablesReference, ancestors: [])
                            }
                        } label: {
                            MinkIcon(
                                isExpanded ? .chevronDown : .chevronRight,
                                size: 11,
                                tint: MinkPalette.sub.color
                            )
                            .frame(width: 14, height: 14)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isExpanded ? "Collapse \(entry.expression)" : "Expand \(entry.expression)")
                    } else {
                        Color.clear
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    }

                    if isEditing {
                        TextField("Expression", text: $editingExpression)
                            .textFieldStyle(.plain)
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(MinkPalette.controlFace.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(MinkPalette.controlFocusRing.color, lineWidth: 1)
                            )
                            .onSubmit {
                                commitEditExpression(for: entry)
                            }
                            .onExitCommand {
                                editingWatchID = nil
                                editingExpression = ""
                            }
                    } else {
                        Text(entry.expression)
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                            .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.symbol.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .onTapGesture(count: 2) {
                                beginEditExpression(for: entry)
                            }
                    }
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)

                // Value / Error column
                HStack(spacing: 4) {
                    let visualizerKind = DebugVisualizerSupport.kind(
                        forValue: entry.value,
                        typeName: entry.typeName,
                        variablesReference: entry.variablesReference,
                        hasChildren: entry.hasChildren
                    )
                    if hasError {
                        MinkIcon(.triangleAlert, size: 11, tint: MinkPalette.fail.color)
                        Text(DebugWatchSupport.displayValue(for: entry, hexadecimal: controller.hexadecimalDisplay))
                            .font(MinkTypography.font(for: .meta))
                            .foregroundStyle(MinkPalette.fail.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text(DebugWatchSupport.displayValue(for: entry, hexadecimal: controller.hexadecimalDisplay))
                            .font(MinkTypography.font(
                                size: 12,
                                weight: entry.changed ? .semibold : .regular,
                                family: .monospaced
                            ))
                            .foregroundStyle(
                                entry.changed
                                    ? MinkPalette.fail.color
                                    : (isSelected ? MinkPalette.onSelected.color : MinkPalette.code.color)
                            )
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if entry.changed {
                            Text("Changed")
                                .font(MinkTypography.font(for: .badge))
                                .foregroundStyle(MinkPalette.fail.color)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(MinkPalette.fail.color.opacity(0.14))
                                )
                        }

                        if let stale = DebugWatchSupport.staleStatusLabel(for: entry) {
                            Text(stale)
                                .font(MinkTypography.font(for: .badge))
                                .foregroundStyle(MinkPalette.muted.color)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(MinkPalette.controlInactiveFill.color)
                                )
                        }

                        Spacer(minLength: 2)

                        if let visualizerKind, !entry.isStale {
                            Button {
                                controller.openVisualizer(
                                    expression: entry.expression,
                                    value: entry.value,
                                    typeName: entry.typeName,
                                    variablesReference: entry.variablesReference,
                                    hasChildren: entry.hasChildren
                                )
                            } label: {
                                MinkIcon(.search, size: 11, tint: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color)
                                    .frame(width: 18, height: 18)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(visualizerKind.actionLabel)
                            .accessibilityLabel(visualizerKind.actionLabel)
                            .accessibilityIdentifier("debug.watch.visualize.\(entry.id)")
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                // Type column
                Text(entry.typeName)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.type.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 120, maxWidth: 180, alignment: .leading)

                // Per-row Refresh & Delete actions
                HStack(spacing: 4) {
                    Button {
                        controller.refreshWatch(id: entry.id)
                    } label: {
                        MinkIcon(.refreshCw, size: 11, tint: MinkPalette.sub.color)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.isHistoricalMode)
                    .help("Re-evaluate watch expression")
                    .accessibilityLabel("Refresh watch \(entry.expression)")
                    .accessibilityIdentifier("debug.watch.refresh.\(entry.id)")

                    Button {
                        controller.removeWatch(id: entry.id)
                    } label: {
                        MinkIcon(.x, size: 11, tint: MinkPalette.sub.color)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("Remove watch expression")
                    .accessibilityLabel("Delete watch \(entry.expression)")
                    .accessibilityIdentifier("debug.watch.delete.\(entry.id)")
                }
                .frame(width: 52, alignment: .trailing)
                .padding(.trailing, 6)
            }
            .frame(minHeight: 24)
            .opacity(entry.isStale ? 0.62 : 1.0)
            .background(
                isSelected
                    ? MinkPalette.selection.color
                    : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                hoveredWatchID = hovering ? entry.id : (hoveredWatchID == entry.id ? nil : hoveredWatchID)
            }
            .onTapGesture {
                selectedWatchID = entry.id
            }
            .contextMenu {
                watchContextMenu(for: entry)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("debug.watch.row.\(entry.id)")

            if let expansionError, !expansionError.isEmpty {
                HStack(spacing: 6) {
                    MinkIcon(.triangleAlert, size: 11, tint: MinkPalette.fail.color)
                    Text(expansionError)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.fail.color)
                }
                .padding(.leading, 26)
                .padding(.vertical, 3)
            }

            if isExpanded, let children = controller.expandedVariableChildren[entry.variablesReference] {
                let flattened = DebugVariableTreeSupport.flattenTree(
                    roots: children,
                    expandedChildren: controller.expandedVariableChildren,
                    expandingRefs: controller.expandingVariableRefs,
                    expansionErrors: controller.variableExpansionErrors,
                    rootParentReference: entry.variablesReference
                )
                ForEach(flattened) { childRow in
                    watchChildRow(childRow, baseDepth: 1)
                }
            }
        }
    }

    private func watchChildRow(_ row: DebugVariableTreeRow, baseDepth: Int) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                if row.isExpanding {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                } else if row.canExpand {
                    Button {
                        if row.isExpanded {
                            controller.collapseVariable(reference: row.node.variablesReference)
                        } else {
                            controller.expandVariable(reference: row.node.variablesReference, ancestors: row.ancestors)
                        }
                    } label: {
                        MinkIcon(
                            row.isExpanded ? .chevronDown : .chevronRight,
                            size: 11,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }

                Text(row.node.name)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.symbol.color)
                    .lineLimit(1)
            }
            .padding(.leading, 8 + CGFloat(row.depth + baseDepth) * 14)
            .padding(.trailing, 8)
            .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Text(
                    DebugValueFormatting.formatDisplayValue(
                        raw: row.node.value,
                        typeName: row.node.typeName,
                        hexadecimal: controller.hexadecimalDisplay
                    )
                )
                .font(MinkTypography.font(size: 12, weight: row.node.changed ? .semibold : .regular, family: .monospaced))
                .foregroundStyle(row.node.changed ? MinkPalette.fail.color : MinkPalette.code.color)
                .lineLimit(1)
                .truncationMode(.tail)

                Spacer(minLength: 2)

                if let kind = DebugVisualizerSupport.kind(
                    forValue: row.node.value,
                    typeName: row.node.typeName,
                    variablesReference: row.node.variablesReference,
                    hasChildren: row.node.hasChildren
                ) {
                    Button {
                        controller.openVisualizer(for: row.node)
                    } label: {
                        MinkIcon(.search, size: 10.5, tint: MinkPalette.sub.color)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help(kind.actionLabel)
                    .accessibilityLabel(kind.actionLabel)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            Text(row.node.typeName)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.type.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .frame(minWidth: 120, maxWidth: 180, alignment: .leading)

            Color.clear.frame(width: 52)
        }
        .frame(minHeight: 22)
    }

    private var addWatchBottomRow: some View {
        HStack(spacing: 6) {
            MinkIcon(.plus, size: 11, tint: MinkPalette.muted.color)
                .frame(width: 14, height: 14)

            TextField("Add item to watch", text: $newWatchExpression)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.ink.color)
                .disabled(controller.isHistoricalMode)
                .onSubmit {
                    if let normalized = DebugWatchSupport.normalizedWatchExpression(newWatchExpression) {
                        controller.addWatch(normalized)
                        newWatchExpression = ""
                    }
                }
                .accessibilityIdentifier("debug.watch.addInput")
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(MinkPalette.rail.color.opacity(0.45))
    }

    @ViewBuilder
    private func watchContextMenu(for entry: DebugWatchEntry) -> some View {
        if !entry.isStale,
           let kind = DebugVisualizerSupport.kind(
               forValue: entry.value,
               typeName: entry.typeName,
               variablesReference: entry.variablesReference,
               hasChildren: entry.hasChildren
           ) {
            Button(kind.actionLabel) {
                controller.openVisualizer(
                    expression: entry.expression,
                    value: entry.value,
                    typeName: entry.typeName,
                    variablesReference: entry.variablesReference,
                    hasChildren: entry.hasChildren
                )
            }
            Divider()
        }

        Button("Edit Expression") {
            beginEditExpression(for: entry)
        }
        .disabled(controller.isHistoricalMode)

        Button("Refresh") {
            controller.refreshWatch(id: entry.id)
        }
        .disabled(controller.isHistoricalMode)

        Button("QuickWatch…") {
            controller.openQuickWatch(expression: entry.expression)
        }

        Button(controller.hexadecimalDisplay ? "✓ Hexadecimal Display" : "Hexadecimal Display") {
            controller.hexadecimalDisplay.toggle()
        }

        Divider()

        Button("Copy Value") {
            DebugVariableTreeSupport.copyToPasteboard(
                DebugWatchSupport.displayValue(for: entry, hexadecimal: controller.hexadecimalDisplay)
            )
        }

        Button("Copy Expression") {
            DebugVariableTreeSupport.copyToPasteboard(entry.expression)
        }

        Divider()

        Button("Delete Watch", role: .destructive) {
            controller.removeWatch(id: entry.id)
        }
    }

    private func beginEditExpression(for entry: DebugWatchEntry) {
        guard !controller.isHistoricalMode else { return }
        editingWatchID = entry.id
        editingExpression = entry.expression
    }

    private func commitEditExpression(for entry: DebugWatchEntry) {
        if let normalized = DebugWatchSupport.normalizedWatchExpression(editingExpression) {
            controller.updateWatch(id: entry.id, expression: normalized)
        }
        editingWatchID = nil
        editingExpression = ""
    }
}

/// Visual Studio–fidelity QuickWatch modal dialog (`Shift+F9`, `wDGZt` / `WxSPk`, #125).
@MainActor
public struct DebugQuickWatchDialogView: View {
    @Bindable private var controller: DebugController

    public init(controller: DebugController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                MinkIcon(.eye, size: 15, tint: MinkPalette.accent.color)
                Text("QuickWatch")
                    .font(MinkTypography.font(for: .panelTitle))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 8)
                Button {
                    controller.dismissQuickWatch()
                } label: {
                    MinkIcon(.x, size: 14, tint: MinkPalette.sub.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close QuickWatch")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(MinkPalette.bar.color)

            MinkHairlineDivider()

            // Expression bar
            VStack(alignment: .leading, spacing: 6) {
                Text("Expression:")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.sub.color)

                HStack(spacing: 8) {
                    TextField("Enter C# expression to evaluate", text: $controller.quickWatchExpression)
                        .textFieldStyle(.plain)
                        .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                                .fill(MinkPalette.controlFace.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                                .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                        .onSubmit {
                            controller.reevaluateQuickWatch()
                        }
                        .accessibilityIdentifier("debug.quickWatch.expression")

                    Button("Reevaluate") {
                        controller.reevaluateQuickWatch()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(controller.quickWatchExpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("debug.quickWatch.reevaluate")
                }
            }
            .padding(12)

            MinkHairlineDivider()

            // Current value tree
            VStack(alignment: .leading, spacing: 6) {
                Text("Current value:")
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(MinkPalette.sub.color)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                if let result = controller.quickWatchResult {
                    if let error = result.errorMessage,
                       !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        HStack(spacing: 6) {
                            MinkIcon(.triangleAlert, size: 13, tint: MinkPalette.fail.color)
                            Text(error)
                                .font(MinkTypography.font(for: .meta))
                                .foregroundStyle(MinkPalette.fail.color)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                        }
                        .padding(10)
                        .background(MinkPalette.fail.color.opacity(0.10))
                        .padding(.horizontal, 12)
                        .accessibilityIdentifier("debug.quickWatch.error")
                        Spacer(minLength: 16)
                    } else {
                        DebugVariablesTreeView(
                            nodes: [DebugWatchSupport.rootNode(from: result)],
                            expandedChildren: controller.expandedVariableChildren,
                            expandingRefs: controller.expandingVariableRefs,
                            expansionErrors: controller.variableExpansionErrors,
                            isReadOnly: true,
                            accessibilityPrefix: "debug.quickWatch",
                            hexadecimalDisplay: controller.hexadecimalDisplay,
                            onExpand: { ref, ancestors in
                                controller.expandVariable(reference: ref, ancestors: ancestors)
                            },
                            onCollapse: { ref in
                                controller.collapseVariable(reference: ref)
                            },
                            onAddWatch: { expr in
                                controller.addWatch(expr)
                            },
                            onInspectVisualizer: { node in
                                controller.openVisualizer(for: node)
                            },
                            onToggleHexadecimalDisplay: {
                                controller.hexadecimalDisplay.toggle()
                            }
                        )
                        .frame(minHeight: 160)
                    }
                } else {
                    VStack(spacing: 4) {
                        Text("Enter an expression and press Return or Reevaluate.")
                            .font(MinkTypography.font(for: .meta))
                            .foregroundStyle(MinkPalette.sub.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                }
            }

            MinkHairlineDivider()

            // Footer actions
            HStack(spacing: 8) {
                Button {
                    controller.promoteQuickWatchToWatch()
                } label: {
                    HStack(spacing: 4) {
                        MinkIcon(.plus, size: 12, tint: MinkPalette.ink.color)
                        Text("Add Watch")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(
                    controller.quickWatchExpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || controller.isHistoricalMode
                )
                .accessibilityIdentifier("debug.quickWatch.addWatch")

                Spacer(minLength: 8)

                Button("Close") {
                    controller.dismissQuickWatch()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("debug.quickWatch.close")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(MinkPalette.bar.color)
        }
        .frame(minWidth: 520, idealWidth: 580, minHeight: 340, idealHeight: 400)
        .background(MinkPalette.dialogSurface.color)
        .clipShape(RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius)
                .stroke(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.quickWatch.dialog")
    }
}
