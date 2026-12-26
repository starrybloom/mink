import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

/// A single flattened row in `DebugVariablesTreeView`.
public struct DebugVariableTreeRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let node: DebugVariableNode
    public let depth: Int
    public let parentReference: UInt64
    public let ancestors: [UInt64]
    public let isExpanded: Bool
    public let isExpanding: Bool
    public let expansionError: String?

    public var canExpand: Bool {
        node.hasChildren && node.variablesReference != 0
    }

    public init(
        id: String,
        node: DebugVariableNode,
        depth: Int,
        parentReference: UInt64,
        ancestors: [UInt64],
        isExpanded: Bool,
        isExpanding: Bool,
        expansionError: String?
    ) {
        self.id = id
        self.node = node
        self.depth = depth
        self.parentReference = parentReference
        self.ancestors = ancestors
        self.isExpanded = isExpanded
        self.isExpanding = isExpanding
        self.expansionError = expansionError
    }
}

/// Pure helpers for flattening and describing debugger variable trees (#124, #125).
public enum DebugVariableTreeSupport {
    /// Flattens root variable nodes and any expanded descendant references into
    /// a lazy-renderable list, guarding against reference cycles and preserving
    /// sibling rows when a single node records an expansion error.
    public static func flattenTree(
        roots: [DebugVariableNode],
        expandedChildren: [UInt64: [DebugVariableNode]],
        expandingRefs: Set<UInt64>,
        expansionErrors: [UInt64: String],
        rootParentReference: UInt64 = 0,
        maxDepth: Int = 32
    ) -> [DebugVariableTreeRow] {
        var result: [DebugVariableTreeRow] = []

        func appendNodes(
            _ nodes: [DebugVariableNode],
            depth: Int,
            parentRef: UInt64,
            ancestors: [UInt64],
            pathPrefix: String
        ) {
            for (index, node) in nodes.enumerated() {
                let rowID = "\(pathPrefix)/\(node.id)#\(index)"
                let ref = node.variablesReference
                let isCycle = ref != 0 && ancestors.contains(ref)
                let children = (!isCycle && ref != 0 && depth < maxDepth) ? expandedChildren[ref] : nil
                let isExpanded = children != nil
                let isExpanding = ref != 0 && expandingRefs.contains(ref)
                let expansionError = ref != 0 ? expansionErrors[ref] : nil

                result.append(
                    DebugVariableTreeRow(
                        id: rowID,
                        node: node,
                        depth: depth,
                        parentReference: parentRef,
                        ancestors: ancestors,
                        isExpanded: isExpanded,
                        isExpanding: isExpanding,
                        expansionError: expansionError
                    )
                )

                if let children, !children.isEmpty {
                    appendNodes(
                        children,
                        depth: depth + 1,
                        parentRef: ref,
                        ancestors: ancestors + [ref],
                        pathPrefix: rowID
                    )
                }
            }
        }

        appendNodes(
            roots,
            depth: 0,
            parentRef: rootParentReference,
            ancestors: rootParentReference != 0 ? [rootParentReference] : [],
            pathPrefix: "root"
        )
        return result
    }

    public static func copyableExpression(for node: DebugVariableNode) -> String {
        if let eval = node.evaluateName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !eval.isEmpty {
            return eval
        }
        return node.name
    }

    public static func accessibilityValueDescription(for node: DebugVariableNode) -> String {
        var parts: [String] = []
        if let error = node.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !error.isEmpty {
            parts.append("Error: \(error)")
        } else {
            parts.append(node.value.isEmpty ? "empty" : node.value)
        }
        if !node.typeName.isEmpty {
            parts.append(node.typeName)
        }
        if node.changed {
            parts.append("(Changed)")
        }
        return parts.joined(separator: ", ")
    }

    public static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// Reusable, lazy 3-column (`Name`, `Value`, `Type`) debugger variable tree grid
/// shared by Autos, Locals, Watch children, QuickWatch, and Console object results (#124, #125).
@MainActor
public struct DebugVariablesTreeView: View {
    public let nodes: [DebugVariableNode]
    public let expandedChildren: [UInt64: [DebugVariableNode]]
    public let expandingRefs: Set<UInt64>
    public let expansionErrors: [UInt64: String]
    public let setVariableError: String?
    public let isReadOnly: Bool
    public let accessibilityPrefix: String
    public let rootParentReference: UInt64
    public let showsHeader: Bool
    public let hexadecimalDisplay: Bool
    public let onExpand: (UInt64, [UInt64]) -> Void
    public let onCollapse: (UInt64) -> Void
    public let onSetValue: ((UInt64, String, String) -> Bool)?
    public let onAddWatch: ((String) -> Void)?
    public let onInspectVisualizer: ((DebugVariableNode) -> Void)?
    public let onToggleHexadecimalDisplay: (() -> Void)?
    public let onCopy: (String) -> Void
    public let onClearSetError: (() -> Void)?

    @State private var selectedRowID: String?
    @State private var editingRowID: String?
    @State private var editingDraftValue: String = ""
    @State private var editingOriginalValue: String = ""
    @State private var hoveredRowID: String?

    public init(
        nodes: [DebugVariableNode],
        expandedChildren: [UInt64: [DebugVariableNode]],
        expandingRefs: Set<UInt64>,
        expansionErrors: [UInt64: String],
        setVariableError: String? = nil,
        isReadOnly: Bool = false,
        accessibilityPrefix: String = "debug.variables",
        rootParentReference: UInt64 = 0,
        showsHeader: Bool = true,
        hexadecimalDisplay: Bool = false,
        onExpand: @escaping (UInt64, [UInt64]) -> Void,
        onCollapse: @escaping (UInt64) -> Void,
        onSetValue: ((UInt64, String, String) -> Bool)? = nil,
        onAddWatch: ((String) -> Void)? = nil,
        onInspectVisualizer: ((DebugVariableNode) -> Void)? = nil,
        onToggleHexadecimalDisplay: (() -> Void)? = nil,
        onCopy: @escaping (String) -> Void = DebugVariableTreeSupport.copyToPasteboard,
        onClearSetError: (() -> Void)? = nil
    ) {
        self.nodes = nodes
        self.expandedChildren = expandedChildren
        self.expandingRefs = expandingRefs
        self.expansionErrors = expansionErrors
        self.setVariableError = setVariableError
        self.isReadOnly = isReadOnly
        self.accessibilityPrefix = accessibilityPrefix
        self.rootParentReference = rootParentReference
        self.showsHeader = showsHeader
        self.hexadecimalDisplay = hexadecimalDisplay
        self.onExpand = onExpand
        self.onCollapse = onCollapse
        self.onSetValue = onSetValue
        self.onAddWatch = onAddWatch
        self.onInspectVisualizer = onInspectVisualizer
        self.onToggleHexadecimalDisplay = onToggleHexadecimalDisplay
        self.onCopy = onCopy
        self.onClearSetError = onClearSetError
    }

    private var rows: [DebugVariableTreeRow] {
        DebugVariableTreeSupport.flattenTree(
            roots: nodes,
            expandedChildren: expandedChildren,
            expandingRefs: expandingRefs,
            expansionErrors: expansionErrors,
            rootParentReference: rootParentReference
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                columnHeader
                MinkHairlineDivider()
            }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        rowView(for: row)
                    }
                }
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(accessibilityPrefix).tree")
    }

    private var columnHeader: some View {
        HStack(spacing: 0) {
            headerCell("Name")
                .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
            headerDivider
            headerCell("Value")
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            headerDivider
            headerCell("Type")
                .frame(minWidth: 120, maxWidth: 200, alignment: .leading)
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

    @ViewBuilder
    private func rowView(for row: DebugVariableTreeRow) -> some View {
        let isSelected = selectedRowID == row.id
        let isHovered = hoveredRowID == row.id
        let isEditing = editingRowID == row.id
        let canEdit = !isReadOnly && row.node.canSetValue && onSetValue != nil

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                // Name column
                HStack(spacing: 4) {
                    disclosureControl(for: row)
                    Text(row.node.name)
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                        .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.symbol.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, 8 + CGFloat(row.depth) * 14)
                .padding(.trailing, 8)
                .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)

                // Value column
                valueCell(for: row, isSelected: isSelected, isEditing: isEditing, canEdit: canEdit)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                // Type column
                Text(row.node.typeName)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.type.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 120, maxWidth: 200, alignment: .leading)
            }
            .frame(minHeight: 23)
            .background(rowBackground(isSelected: isSelected, isHovered: isHovered))
            .contentShape(Rectangle())
            .onHover { hovering in
                hoveredRowID = hovering ? row.id : (hoveredRowID == row.id ? nil : hoveredRowID)
            }
            .onTapGesture {
                selectedRowID = row.id
            }
            .contextMenu {
                contextMenuItems(for: row, canEdit: canEdit)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(row.node.name), \(DebugVariableTreeSupport.accessibilityValueDescription(for: row.node))")
            .accessibilityIdentifier("\(accessibilityPrefix).row.\(row.node.name)")

            if isEditing, let error = setVariableError, !error.isEmpty {
                inlineErrorRow(
                    message: error,
                    depth: row.depth + 1,
                    identifier: "\(accessibilityPrefix).setError",
                    dismissTitle: "Revert",
                    onDismiss: {
                        cancelInlineEdit()
                    }
                )
            }

            if let expansionError = row.expansionError, !expansionError.isEmpty {
                inlineErrorRow(
                    message: expansionError,
                    depth: row.depth + 1,
                    identifier: "\(accessibilityPrefix).expandError.\(row.node.name)",
                    dismissTitle: nil,
                    onDismiss: nil
                )
            }
        }
    }

    @ViewBuilder
    private func disclosureControl(for row: DebugVariableTreeRow) -> some View {
        if row.isExpanding {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
        } else if row.canExpand {
            Button {
                if row.isExpanded {
                    onCollapse(row.node.variablesReference)
                } else {
                    onExpand(row.node.variablesReference, row.ancestors)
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
            .accessibilityLabel(row.isExpanded ? "Collapse \(row.node.name)" : "Expand \(row.node.name)")
            .accessibilityIdentifier("\(accessibilityPrefix).expand.\(row.node.name)")
        } else {
            Color.clear
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func valueCell(
        for row: DebugVariableTreeRow,
        isSelected: Bool,
        isEditing: Bool,
        canEdit: Bool
    ) -> some View {
        if isEditing {
            HStack(spacing: 4) {
                TextField("Value", text: $editingDraftValue)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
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
                        commitInlineEdit(for: row)
                    }
                    .onExitCommand {
                        cancelInlineEdit()
                    }
                    .accessibilityIdentifier("\(accessibilityPrefix).setValueField")

                Button("Save") {
                    commitInlineEdit(for: row)
                }
                .buttonStyle(.plain)
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.accent.color)

                Button("Cancel") {
                    cancelInlineEdit()
                }
                .buttonStyle(.plain)
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
            }
        } else if let error = row.node.errorMessage, !error.isEmpty {
            HStack(spacing: 4) {
                MinkIcon(.triangleAlert, size: 11, tint: MinkPalette.fail.color)
                Text(error)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.fail.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            let formattedValue = DebugValueFormatting.formatDisplayValue(
                raw: row.node.value,
                typeName: row.node.typeName,
                hexadecimal: hexadecimalDisplay
            )
            let visualizerKind = DebugVisualizerSupport.kind(
                forValue: row.node.value,
                typeName: row.node.typeName,
                variablesReference: row.node.variablesReference,
                hasChildren: row.node.hasChildren
            )
            HStack(spacing: 4) {
                Text(formattedValue)
                    .font(MinkTypography.font(
                        size: 12,
                        weight: row.node.changed ? .semibold : .regular,
                        family: .monospaced
                    ))
                    .foregroundStyle(
                        row.node.changed
                            ? MinkPalette.fail.color
                            : (isSelected ? MinkPalette.onSelected.color : MinkPalette.code.color)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)

                if row.node.changed {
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

                Spacer(minLength: 2)

                if let visualizerKind, let onInspectVisualizer {
                    Button {
                        onInspectVisualizer(row.node)
                    } label: {
                        MinkIcon(
                            .search,
                            size: 11,
                            tint: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color
                        )
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(visualizerKind.actionLabel)
                    .accessibilityLabel(visualizerKind.actionLabel)
                    .accessibilityIdentifier("\(accessibilityPrefix).visualize.\(row.node.name)")
                }
            }
            .onTapGesture(count: 2) {
                if canEdit {
                    beginInlineEdit(for: row)
                }
            }
        }
    }

    private func inlineErrorRow(
        message: String,
        depth: Int,
        identifier: String,
        dismissTitle: String?,
        onDismiss: (() -> Void)?
    ) -> some View {
        HStack(spacing: 6) {
            MinkIcon(.triangleAlert, size: 12, tint: MinkPalette.fail.color)
            Text(message)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.fail.color)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let dismissTitle, let onDismiss {
                Button(dismissTitle, action: onDismiss)
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.link.color)
            }
        }
        .padding(.leading, 12 + CGFloat(depth) * 14)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .background(MinkPalette.fail.color.opacity(0.10))
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func contextMenuItems(for row: DebugVariableTreeRow, canEdit: Bool) -> some View {
        let expression = DebugVariableTreeSupport.copyableExpression(for: row.node)
        if let onInspectVisualizer,
           let kind = DebugVisualizerSupport.kind(
               forValue: row.node.value,
               typeName: row.node.typeName,
               variablesReference: row.node.variablesReference,
               hasChildren: row.node.hasChildren
           ) {
            Button(kind.actionLabel) {
                onInspectVisualizer(row.node)
            }
            Divider()
        }
        if let onAddWatch, !isReadOnly {
            Button("Add Watch") {
                onAddWatch(expression)
            }
        }
        Button("Copy Value") {
            onCopy(row.node.value)
        }
        Button("Copy Expression") {
            onCopy(expression)
        }
        if let onToggleHexadecimalDisplay {
            Divider()
            Button(hexadecimalDisplay ? "✓ Hexadecimal Display" : "Hexadecimal Display") {
                onToggleHexadecimalDisplay()
            }
        }
        if canEdit {
            Divider()
            Button("Set Value…") {
                beginInlineEdit(for: row)
            }
        }
    }

    private func beginInlineEdit(for row: DebugVariableTreeRow) {
        onClearSetError?()
        editingRowID = row.id
        editingOriginalValue = row.node.value
        editingDraftValue = row.node.value
    }

    private func commitInlineEdit(for row: DebugVariableTreeRow) {
        guard let onSetValue else {
            cancelInlineEdit()
            return
        }
        let succeeded = onSetValue(row.parentReference, row.node.name, editingDraftValue)
        if succeeded {
            editingRowID = nil
            editingDraftValue = ""
            editingOriginalValue = ""
        } else {
            // Roll back value preview on failure while keeping error visible.
            editingDraftValue = editingOriginalValue
        }
    }

    private func cancelInlineEdit() {
        editingRowID = nil
        editingDraftValue = ""
        editingOriginalValue = ""
        onClearSetError?()
    }

    private func rowBackground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected { return MinkPalette.selection.color }
        if isHovered { return MinkPalette.hoverHighlightFill.color }
        return .clear
    }
}
