import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Helpers for DataTips & Compact Variable Tree (#823, #242)

public enum DebugCompactVariableTreeHelpers {
    /// Returns `true` if `reference` is already present in the ancestor chain,
    /// preventing infinite expansion on cyclic object graphs.
    public static func isCyclic(reference: UInt64, ancestors: [UInt64]) -> Bool {
        reference != 0 && ancestors.contains(reference)
    }

    /// Copies plain text to the macOS general pasteboard.
    @MainActor
    public static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

public enum DebugDataTipHelpers {
    /// Returns `true` when inline value editing is allowed for a hover DataTip.
    @MainActor
    public static func canEditValue(
        controller: DebugController,
        result: DebugEvaluateResult
    ) -> Bool {
        guard !controller.isHistoricalMode else { return false }
        guard let session = controller.activeSession, session.stage == .paused else { return false }
        guard session.setVariableSupported else { return false }
        guard result.errorMessage == nil else { return false }
        return !result.expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Self-Contained Compact Expandable Variable Rows

/// Self-contained lazy expandable variable tree used inside hover DataTips,
/// pinned DataTips, and the Exception Helper (`View Details`) so editor
/// overlays have zero compile dependency on tool-window variable trees.
@MainActor
public struct DebugCompactVariableRowsView: View {
    @Bindable private var controller: DebugController
    public let nodes: [DebugVariableNode]
    public let parentReference: UInt64
    public let ancestors: [UInt64]
    public let depth: Int
    public let maxDepth: Int
    public let allowInlineEdit: Bool
    public let accessibilityPrefix: String
    public let onCopyValue: ((String) -> Void)?
    public let onAddWatch: ((String) -> Void)?

    public init(
        controller: DebugController,
        nodes: [DebugVariableNode],
        parentReference: UInt64,
        ancestors: [UInt64] = [],
        depth: Int = 0,
        maxDepth: Int = 6,
        allowInlineEdit: Bool = true,
        accessibilityPrefix: String = "debug.dataTip.var",
        onCopyValue: ((String) -> Void)? = nil,
        onAddWatch: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.nodes = nodes
        self.parentReference = parentReference
        self.ancestors = ancestors
        self.depth = depth
        self.maxDepth = maxDepth
        self.allowInlineEdit = allowInlineEdit
        self.accessibilityPrefix = accessibilityPrefix
        self.onCopyValue = onCopyValue
        self.onAddWatch = onAddWatch
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(nodes) { node in
                DebugCompactVariableRowItemView(
                    controller: controller,
                    node: node,
                    parentReference: parentReference,
                    ancestors: ancestors,
                    depth: depth,
                    maxDepth: maxDepth,
                    allowInlineEdit: allowInlineEdit,
                    accessibilityPrefix: accessibilityPrefix,
                    onCopyValue: onCopyValue,
                    onAddWatch: onAddWatch
                )
            }
        }
    }
}

@MainActor
private struct DebugCompactVariableRowItemView: View {
    @Bindable var controller: DebugController
    let node: DebugVariableNode
    let parentReference: UInt64
    let ancestors: [UInt64]
    let depth: Int
    let maxDepth: Int
    let allowInlineEdit: Bool
    let accessibilityPrefix: String
    let onCopyValue: ((String) -> Void)?
    let onAddWatch: ((String) -> Void)?

    @State private var isEditing = false
    @State private var draftValue = ""
    @State private var isHovered = false

    private var canExpand: Bool {
        node.hasChildren && node.variablesReference != 0 && depth < maxDepth
    }

    private var isCyclic: Bool {
        DebugCompactVariableTreeHelpers.isCyclic(reference: node.variablesReference, ancestors: ancestors)
    }

    private var isExpanded: Bool {
        node.variablesReference != 0 && controller.expandedVariableChildren[node.variablesReference] != nil
    }

    private var isLoading: Bool {
        node.variablesReference != 0 && controller.expandingVariableRefs.contains(node.variablesReference)
    }

    private var expansionError: String? {
        if let rowError = node.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rowError.isEmpty {
            return rowError
        }
        if node.variablesReference != 0,
           let refError = controller.variableExpansionErrors[node.variablesReference]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !refError.isEmpty {
            return refError
        }
        return nil
    }

    private var canEditThisNode: Bool {
        allowInlineEdit
            && node.canSetValue
            && !controller.isHistoricalMode
            && controller.activeSession?.stage == .paused
            && (controller.activeSession?.setVariableSupported ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            rowLine
            if let expansionError {
                Text(expansionError)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.fail.color)
                    .padding(.leading, CGFloat(depth + 1) * 14 + 16)
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("\(accessibilityPrefix).error.\(node.name)")
            }
            if isExpanded, let children = controller.expandedVariableChildren[node.variablesReference] {
                if children.isEmpty {
                    Text("No members")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                        .padding(.leading, CGFloat(depth + 1) * 14 + 16)
                        .padding(.vertical, 2)
                } else {
                    DebugCompactVariableRowsView(
                        controller: controller,
                        nodes: children,
                        parentReference: node.variablesReference,
                        ancestors: ancestors + [node.variablesReference],
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        allowInlineEdit: allowInlineEdit,
                        accessibilityPrefix: accessibilityPrefix,
                        onCopyValue: onCopyValue,
                        onAddWatch: onAddWatch
                    )
                }
            }
        }
    }

    private var rowLine: some View {
        HStack(spacing: 5) {
            // Disclosure / loading / cycle indicator
            if canExpand {
                if isCyclic {
                    MinkIcon(.rotateCcw, size: 10, tint: MinkPalette.warn.color)
                        .frame(width: 14, height: 14)
                        .help("Circular reference detected")
                } else if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                } else {
                    Button {
                        toggleExpansion()
                    } label: {
                        MinkIcon(
                            isExpanded ? .chevronDown : .chevronRight,
                            size: 11,
                            tint: MinkPalette.popoverTextSecondary.color
                        )
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
                    .accessibilityIdentifier("\(accessibilityPrefix).toggle.\(node.name)")
                }
            } else {
                Spacer().frame(width: 14)
            }

            // Variable name
            Text(node.name)
                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                .foregroundStyle(MinkPalette.symbol.color)
                .lineLimit(1)

            // Value or inline edit field
            if isEditing {
                TextField("Value", text: $draftValue)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.popoverEditorSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(MinkPalette.focusRing.color, lineWidth: 1)
                    )
                    .onSubmit { commitEdit() }

                Button("Set") { commitEdit() }
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)

                Button {
                    isEditing = false
                } label: {
                    MinkIcon(.x, size: 10, tint: MinkPalette.popoverTextSecondary.color)
                }
                .buttonStyle(.plain)
            } else {
                Text("=")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.popoverTextSecondary.color)

                Text(isCyclic ? "\(node.value) (circular)" : node.value)
                    .font(MinkTypography.font(size: 11.5, weight: node.changed ? .semibold : .regular, family: .monospaced))
                    .foregroundStyle(node.changed ? DebugOverlayPalette.changedValueInk.color : MinkPalette.popoverTextPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, node.changed ? 4 : 0)
                    .padding(.vertical, node.changed ? 1 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(node.changed ? DebugOverlayPalette.changedValueFill.color : Color.clear)
                    )
            }

            Spacer(minLength: 6)

            if !node.typeName.isEmpty && !isEditing {
                Text(node.typeName)
                    .font(MinkTypography.font(size: 10.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.type.color.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if isHovered && !isEditing {
                HStack(spacing: 4) {
                    if canEditThisNode {
                        Button {
                            draftValue = node.value
                            isEditing = true
                        } label: {
                            MinkIcon(.pencil, size: 10.5, tint: MinkPalette.popoverTextSecondary.color)
                        }
                        .buttonStyle(.plain)
                        .help("Set Value")
                    }

                    Button {
                        copyValue()
                    } label: {
                        MinkIcon(.copy, size: 10.5, tint: MinkPalette.popoverTextSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .help("Copy Value")
                }
            }
        }
        .padding(.leading, CGFloat(depth) * 14 + 4)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Copy Value") { copyValue() }
            if let evalName = node.evaluateName ?? (node.name.isEmpty ? nil : node.name) {
                Button("Copy Expression") { DebugCompactVariableTreeHelpers.copyToPasteboard(evalName) }
                Button("Add Watch") {
                    if let onAddWatch {
                        onAddWatch(evalName)
                    } else {
                        controller.addWatch(evalName)
                    }
                }
            }
            if canEditThisNode {
                Divider()
                Button("Set Value…") {
                    draftValue = node.value
                    isEditing = true
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(accessibilityPrefix).row.\(node.name)")
    }

    private func toggleExpansion() {
        guard canExpand, !isCyclic else { return }
        if isExpanded {
            controller.collapseVariable(reference: node.variablesReference)
        } else {
            controller.expandVariable(
                reference: node.variablesReference,
                ancestors: ancestors + [node.variablesReference]
            )
        }
    }

    private func commitEdit() {
        let updated = controller.setVariableValue(
            parentReference: parentReference,
            name: node.name,
            value: draftValue
        )
        if updated != nil {
            isEditing = false
        }
    }

    private func copyValue() {
        if let onCopyValue {
            onCopyValue(node.value)
        } else {
            DebugCompactVariableTreeHelpers.copyToPasteboard(node.value)
        }
    }
}

// MARK: - Editor Hover DataTip Popover (`xkDDK` / `tZgLm`, #823, #242)

/// Compact non-modal hover popover anchored beside an inspected expression in
/// the source editor, supporting lazy multi-level inspection, pinning, watch
/// promotion, copy actions, and inline value editing.
@MainActor
public struct DebugDataTipPopoverView: View {
    @Bindable private var controller: DebugController
    public let result: DebugEvaluateResult
    public let anchor: (filePath: String, line: UInt32)?
    public let onCopy: ((String) -> Void)?

    @State private var isExpanded = false
    @State private var isEditingValue = false
    @State private var editDraftValue = ""
    @State private var copiedLabel: String?

    public static let preferredWidth: CGFloat = 390

    public init(
        controller: DebugController,
        result: DebugEvaluateResult,
        anchor: (filePath: String, line: UInt32)? = nil,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.result = result
        self.anchor = anchor
        self.onCopy = onCopy
    }

    private var canExpandRoot: Bool {
        result.hasChildren && result.variablesReference != 0
    }

    private var canEditRoot: Bool {
        DebugDataTipHelpers.canEditValue(controller: controller, result: result)
    }

    private var isRootLoading: Bool {
        result.variablesReference != 0 && controller.expandingVariableRefs.contains(result.variablesReference)
    }

    private var rootChildren: [DebugVariableNode]? {
        result.variablesReference != 0 ? controller.expandedVariableChildren[result.variablesReference] : nil
    }

    private var rootExpansionError: String? {
        guard result.variablesReference != 0 else { return nil }
        return controller.variableExpansionErrors[result.variablesReference]
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summaryHeader
            Divider().overlay(MinkPalette.popoverSeparator.color)
            actionBar

            if isEditingValue {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                inlineEditBar
            }

            if let errorMessage = result.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !errorMessage.isEmpty {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                Text(errorMessage)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.fail.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .accessibilityIdentifier("debug.dataTip.error")
            }

            if isExpanded && canExpandRoot {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                expandedMembersSection
            }
        }
        .frame(width: Self.preferredWidth, alignment: .leading)
        .background(MinkPalette.popoverSurface.color)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(0.24), radius: 10, y: 5)
        .onExitCommand {
            controller.dismissHoverDataTip()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("DataTip for \(result.expression)")
        .accessibilityIdentifier("debug.dataTip.popover")
    }

    private var summaryHeader: some View {
        HStack(alignment: .top, spacing: 6) {
            if canExpandRoot {
                Button {
                    toggleRootExpansion()
                } label: {
                    if isRootLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 16, height: 16)
                    } else {
                        MinkIcon(
                            isExpanded ? .chevronDown : .chevronRight,
                            size: 12,
                            tint: MinkPalette.popoverTextSecondary.color
                        )
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 1)
                .accessibilityLabel(isExpanded ? "Collapse members" : "Expand members")
                .accessibilityIdentifier("debug.dataTip.expand")
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(result.expression)
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .monospaced))
                        .foregroundStyle(MinkPalette.symbol.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("debug.dataTip.expression")

                    if !result.typeName.isEmpty {
                        Text(result.typeName)
                            .font(MinkTypography.font(size: 10.5, weight: .medium, family: .monospaced))
                            .foregroundStyle(MinkPalette.type.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.popoverControlSurface.color)
                            )
                            .accessibilityIdentifier("debug.dataTip.type")
                    }
                }

                if result.errorMessage == nil {
                    Text(result.value.isEmpty ? "(empty)" : result.value)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("debug.dataTip.value")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                controller.dismissHoverDataTip()
            } label: {
                MinkIcon(.x, size: 12, tint: MinkPalette.popoverTextSecondary.color)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss DataTip (Esc)")
            .accessibilityLabel("Dismiss DataTip")
            .accessibilityIdentifier("debug.dataTip.close")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(MinkPalette.bar.color.opacity(0.65))
    }

    private var actionBar: some View {
        HStack(spacing: 6) {
            if let anchor {
                actionButton(
                    icon: .pin,
                    title: "Pin",
                    helpText: "Pin DataTip to source",
                    identifier: "debug.dataTip.pin"
                ) {
                    controller.pinDataTip(
                        filePath: anchor.filePath,
                        line: anchor.line,
                        expression: result.expression
                    )
                }
            }

            actionButton(
                icon: .eye,
                title: "Watch",
                helpText: "Add to Watch window",
                identifier: "debug.dataTip.addWatch"
            ) {
                controller.addWatch(result.expression)
            }

            actionButton(
                icon: .copy,
                title: copiedLabel == "value" ? "Copied" : "Value",
                helpText: "Copy Value",
                identifier: "debug.dataTip.copyValue"
            ) {
                copyText(result.value, label: "value")
            }

            actionButton(
                icon: .squareCode,
                title: copiedLabel == "expr" ? "Copied" : "Expr",
                helpText: "Copy Expression",
                identifier: "debug.dataTip.copyExpression"
            ) {
                copyText(result.expression, label: "expr")
            }

            Spacer(minLength: 4)

            if canEditRoot {
                actionButton(
                    icon: .pencil,
                    title: isEditingValue ? "Cancel" : "Set Value",
                    helpText: "Edit variable value",
                    identifier: "debug.dataTip.editToggle"
                ) {
                    if isEditingValue {
                        isEditingValue = false
                    } else {
                        editDraftValue = result.value
                        isEditingValue = true
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(MinkPalette.rail.color)
    }

    private var inlineEditBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                TextField("New value", text: $editDraftValue)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.popoverEditorSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(MinkPalette.focusRing.color, lineWidth: 1)
                    )
                    .onSubmit { commitRootValueEdit() }
                    .accessibilityLabel("Set variable value")
                    .accessibilityIdentifier("debug.dataTip.editField")

                Button("Apply") {
                    commitRootValueEdit()
                }
                .buttonStyle(.plain)
                .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.onPrimary.color)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.dialogPrimaryButtonFill.color)
                )
                .accessibilityIdentifier("debug.dataTip.editApply")
            }

            if let editError = controller.setVariableError?.trimmingCharacters(in: .whitespacesAndNewlines),
               !editError.isEmpty {
                Text(editError)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.fail.color)
                    .accessibilityIdentifier("debug.dataTip.editError")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var expandedMembersSection: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                if let rootExpansionError {
                    Text(rootExpansionError)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.fail.color)
                        .padding(8)
                        .accessibilityIdentifier("debug.dataTip.expandError")
                } else if let children = rootChildren {
                    if children.isEmpty {
                        Text("No inspectable members")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                            .padding(8)
                    } else {
                        DebugCompactVariableRowsView(
                            controller: controller,
                            nodes: children,
                            parentReference: result.variablesReference,
                            ancestors: [result.variablesReference],
                            depth: 0,
                            allowInlineEdit: true,
                            accessibilityPrefix: "debug.dataTip.var",
                            onCopyValue: onCopy
                        )
                    }
                } else if isRootLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Loading members…")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                    }
                    .padding(8)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
        }
        .frame(maxHeight: 220)
    }

    private func actionButton(
        icon: MinkIconName,
        title: String,
        helpText: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                MinkIcon(icon, size: 11, tint: MinkPalette.popoverTextSecondary.color)
                Text(title)
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.popoverControlSurface.color)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .accessibilityIdentifier(identifier)
    }

    private func toggleRootExpansion() {
        guard canExpandRoot else { return }
        if isExpanded {
            isExpanded = false
            controller.collapseVariable(reference: result.variablesReference)
        } else {
            isExpanded = true
            controller.expandVariable(
                reference: result.variablesReference,
                ancestors: [result.variablesReference]
            )
        }
    }

    private func commitRootValueEdit() {
        let updated = controller.setVariableValue(
            parentReference: 0,
            name: result.expression,
            value: editDraftValue
        )
        if updated != nil {
            isEditingValue = false
        }
    }

    private func copyText(_ text: String, label: String) {
        if let onCopy {
            onCopy(text)
        } else {
            DebugCompactVariableTreeHelpers.copyToPasteboard(text)
        }
        copiedLabel = label
    }
}
