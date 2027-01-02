import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Presentation Helpers (#242)

public enum DebugPinnedDataTipPresentation {
    /// Returns a concise status badge label when the pinned tip is unavailable
    /// (e.g., while running or when the expression is out of scope).
    public static func statusBadgeText(for record: PinnedDataTipRecord) -> String? {
        if !record.isAvailable {
            return "Unavailable"
        }
        if record.changed {
            return "Changed"
        }
        return nil
    }

    /// Returns `true` when the pinned card's value row should render in dimmed
    /// unavailable styling while preserving the pinned anchor and user note.
    public static func shouldDimValue(for record: PinnedDataTipRecord) -> Bool {
        !record.isAvailable
    }

    public static let preferredWidth: CGFloat = 292

    /// Card footprint used by both drawing and drag-offset clamping (#871).
    public static func overlaySize(collapsed: Bool) -> CGSize {
        CGSize(width: preferredWidth, height: collapsed ? 30 : 96)
    }

    /// Clamps a proposed saved offset against the viewport using the same clamp
    /// as the drawn position (#871).
    public static func clampedOffset(
        proposedOffset: CGPoint,
        baseOrigin: CGPoint,
        viewportSize: CGSize,
        collapsed: Bool,
        padding: CGFloat = 8
    ) -> CGPoint {
        DebugEditorOverlayHostLayout.clampedPinnedDataTipOffset(
            proposedOffset: proposedOffset,
            baseOrigin: baseOrigin,
            overlaySize: overlaySize(collapsed: collapsed),
            viewportSize: viewportSize,
            padding: padding
        )
    }
}

// MARK: - Pinned DataTip Card (`KPgEQ` / `l8fXG`, #242)

/// Floating pinned DataTip card beside source code, with drag-repositioning,
/// collapse/expand, changed-value highlight, lazy child expansion, persistent
/// user notes, and clearly dimmed unavailable state when running/out-of-scope.
@MainActor
public struct DebugPinnedDataTipCardView: View {
    @Bindable private var controller: DebugController
    public let record: PinnedDataTipRecord
    public let onCopy: ((String) -> Void)?
    public let viewportSize: CGSize?
    public let baseOrigin: CGPoint?
    public let overlaySize: CGSize
    /// Where the host drew the card, relative to `baseOrigin`, if it moved it.
    public let drawnOffset: CGPoint?

    @State private var liveDragOffset: CGSize = .zero
    @State private var isChildrenExpanded = false
    @State private var isEditingNote = false
    @State private var noteDraft = ""

    public static let preferredWidth: CGFloat = DebugPinnedDataTipPresentation.preferredWidth

    public init(
        controller: DebugController,
        record: PinnedDataTipRecord,
        onCopy: ((String) -> Void)? = nil,
        viewportSize: CGSize? = nil,
        baseOrigin: CGPoint? = nil,
        overlaySize: CGSize? = nil,
        drawnOffset: CGPoint? = nil
    ) {
        self.drawnOffset = drawnOffset
        self.controller = controller
        self.record = record
        self.onCopy = onCopy
        self.viewportSize = viewportSize
        self.baseOrigin = baseOrigin
        self.overlaySize = overlaySize ?? DebugPinnedDataTipPresentation.overlaySize(collapsed: record.collapsed)
    }

    private var isDimmed: Bool {
        DebugPinnedDataTipPresentation.shouldDimValue(for: record)
    }

    private var statusBadge: String? {
        DebugPinnedDataTipPresentation.statusBadgeText(for: record)
    }

    private var canExpandChildren: Bool {
        record.isAvailable && record.hasChildren && record.variablesReference != 0
    }

    private var hasNote: Bool {
        !record.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedValue: String {
        DebugValueFormatting.formatDisplayValue(
            raw: record.value,
            typeName: record.typeName,
            hexadecimal: controller.hexadecimalDisplay
        )
    }

    private var conciseTypeName: String {
        DebugValueFormatting.conciseTypeName(record.typeName)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar

            if !record.collapsed {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                valueBody

                if isChildrenExpanded && canExpandChildren {
                    Divider().overlay(MinkPalette.popoverSeparator.color)
                    childrenSection
                }

                if hasNote || isEditingNote {
                    Divider().overlay(MinkPalette.popoverSeparator.color)
                    noteSection
                }
            }
        }
        .frame(width: Self.preferredWidth, alignment: .leading)
        .background(MinkPalette.popoverSurface.color)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    record.changed && record.isAvailable
                        ? DebugOverlayPalette.changedValueInk.color.opacity(0.6)
                        : MinkPalette.popoverBorder.color.opacity(isDimmed ? 0.65 : 1),
                    lineWidth: 1
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(isDimmed ? 0.12 : 0.22), radius: 8, y: 4)
        // A press anywhere on the card stays on the card, not the source under it (#1015).
        .contentShape(Rectangle())
        .onTapGesture {}
        .offset(liveDragOffset)
        .contextMenu {
            Button("Copy Value") { copyText(record.value) }
                .disabled(!record.isAvailable)
            Button("Copy Expression") { copyText(record.expression) }
            Button("Add Watch") { controller.addWatch(record.expression) }
            DebugObjectIDMenuItems(
                limitation: controller.objectIDLimitation,
                variablesReference: record.variablesReference
            )
            Divider()
            Button(isEditingNote ? "Close Note Editor" : (hasNote ? "Edit Note" : "Add Note")) {
                toggleNoteEditor()
            }
            Button(record.collapsed ? "Expand Card" : "Collapse Card") {
                controller.togglePinnedDataTipCollapsed(id: record.id)
            }
            Button("Refresh Value") {
                controller.refreshPinnedDataTipValues()
            }
            .disabled(!controller.canRefreshPinnedDataTipValues)
            Divider()
            Button("Unpin") {
                controller.unpinDataTip(id: record.id)
            }
            Button("Clear All DataTips", role: .destructive) {
                controller.clearAllPinnedDataTips()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pinned DataTip \(record.expression) at line \(record.line)")
        .accessibilityIdentifier("debug.pinnedTip.card.\(record.id)")
        // A frame change or a stop drops the loaded rows while the card stays open (#1086).
        .onChange(of: childrenToLoad, initial: true) { _, reference in
            if let reference {
                controller.expandVariable(reference: reference, ancestors: [])
            }
        }
    }

    /// The reference whose rows an open card is still missing.
    private var childrenToLoad: UInt64? {
        let reference = record.variablesReference
        guard isChildrenExpanded, !record.collapsed, canExpandChildren,
              controller.expandedVariableChildren[reference] == nil,
              controller.variableExpansionErrors[reference] == nil,
              !controller.expandingVariableRefs.contains(reference) else { return nil }
        return reference
    }

    // MARK: - Header with Drag Handle

    private var headerBar: some View {
        HStack(spacing: 5) {
            // Drag handle
            MinkIcon(.pin, size: 11, tint: isDimmed ? MinkPalette.checkpointDisabledText.color : MinkPalette.link.color)
                .frame(width: 16, height: 18)
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .help("Drag to reposition pinned DataTip")
                .accessibilityLabel("Drag pinned DataTip")
                .accessibilityIdentifier("debug.pinnedTip.dragHandle.\(record.id)")

            // Collapse/expand chevron
            Button {
                controller.togglePinnedDataTipCollapsed(id: record.id)
            } label: {
                MinkIcon(
                    record.collapsed ? .chevronRight : .chevronDown,
                    size: 11,
                    tint: MinkPalette.popoverTextSecondary.color
                )
                .frame(width: 16, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(record.collapsed ? "Expand DataTip" : "Collapse DataTip")
            .accessibilityLabel(record.collapsed ? "Expand DataTip" : "Collapse DataTip")
            .accessibilityIdentifier("debug.pinnedTip.collapse.\(record.id)")

            // Expression & line badge
            Text(record.expression)
                .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .monospaced))
                .foregroundStyle(isDimmed ? MinkPalette.popoverTextSecondary.color : MinkPalette.symbol.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .gesture(dragGesture)

            Text("L\(record.line)")
                .font(MinkTypography.font(size: 10, weight: .medium, family: .monospaced))
                .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(MinkPalette.popoverControlSurface.color)
                )

            Spacer(minLength: 4)

            if let statusBadge {
                Text(statusBadge)
                    .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
                    .foregroundStyle(
                        record.isAvailable
                            ? DebugOverlayPalette.changedValueInk.color
                            : MinkPalette.popoverTextSecondary.color
                    )
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(
                                record.isAvailable
                                    ? DebugOverlayPalette.changedValueFill.color
                                    : MinkPalette.popoverControlSurface.color
                            )
                    )
                    .accessibilityIdentifier("debug.pinnedTip.status.\(record.id)")
            }

            if !controller.autoEvaluatePinnedValues || !record.isAvailable {
                Button {
                    controller.refreshPinnedDataTipValues()
                } label: {
                    MinkIcon(.rotateCcw, size: 11, tint: MinkPalette.popoverTextSecondary.color)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!controller.canRefreshPinnedDataTipValues)
                .help("Refresh pinned value")
                .accessibilityLabel("Refresh pinned DataTip value")
                .accessibilityIdentifier("debug.pinnedTip.refresh.\(record.id)")
            }

            // Note button
            Button {
                toggleNoteEditor()
            } label: {
                MinkIcon(
                    .lucideMessageSquare,
                    size: 11,
                    tint: hasNote ? MinkPalette.link.color : MinkPalette.popoverTextSecondary.color
                )
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(hasNote ? "Edit note" : "Add note")
            .accessibilityLabel(hasNote ? "Edit note" : "Add note")
            .accessibilityIdentifier("debug.pinnedTip.noteToggle.\(record.id)")

            // Unpin button
            Button {
                controller.unpinDataTip(id: record.id)
            } label: {
                MinkIcon(.x, size: 11, tint: MinkPalette.popoverTextSecondary.color)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Unpin DataTip")
            .accessibilityLabel("Unpin DataTip")
            .accessibilityIdentifier("debug.pinnedTip.unpin.\(record.id)")
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(MinkPalette.bar.color.opacity(isDimmed ? 0.45 : 0.75))
        // The empty part of the title bar drags too; its buttons keep their clicks (#1015).
        .contentShape(Rectangle())
        .gesture(dragGesture)
    }

    // MARK: - Live / Unavailable Value Body

    private var valueBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if canExpandChildren {
                    Button {
                        toggleChildrenExpansion()
                    } label: {
                        MinkIcon(
                            isChildrenExpanded ? .chevronDown : .chevronRight,
                            size: 10.5,
                            tint: MinkPalette.popoverTextSecondary.color
                        )
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isChildrenExpanded ? "Collapse members" : "Expand members")
                    .accessibilityIdentifier("debug.pinnedTip.expandChildren.\(record.id)")
                }

                if record.isAvailable {
                    Text(displayedValue)
                        .font(MinkTypography.font(size: 12, weight: record.changed ? .semibold : .regular, family: .monospaced))
                        .foregroundStyle(record.changed ? DebugOverlayPalette.changedValueInk.color : MinkPalette.popoverTextPrimary.color)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .help(record.typeName.isEmpty ? record.value : "\(record.value)\nType: \(record.typeName)")
                        .padding(.horizontal, record.changed ? 4 : 0)
                        .padding(.vertical, record.changed ? 1 : 0)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(record.changed ? DebugOverlayPalette.changedValueFill.color : Color.clear)
                        )
                        .accessibilityIdentifier("debug.pinnedTip.value.\(record.id)")
                } else {
                    Text(unavailableDescription)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                        .italic()
                        .lineLimit(2)
                        .accessibilityIdentifier("debug.pinnedTip.unavailable.\(record.id)")
                }

                Spacer(minLength: 4)

                if !conciseTypeName.isEmpty {
                    Text(conciseTypeName)
                        .font(MinkTypography.font(size: 10, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.type.color.opacity(isDimmed ? 0.55 : 1))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(record.typeName)
                }
            }
            .opacity(isDimmed ? 0.72 : 1.0)

            if let error = record.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !error.isEmpty {
                Text(error)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.fail.color)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
    }

    private var unavailableDescription: String {
        if !record.value.isEmpty {
            return "Unavailable (last: \(displayedValue))"
        }
        return "Unavailable while running or out of scope"
    }

    // MARK: - Expandable Children

    private var childrenSection: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                if let error = controller.variableExpansionErrors[record.variablesReference] {
                    Text(error)
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.fail.color)
                        .padding(6)
                } else if let children = controller.expandedVariableChildren[record.variablesReference] {
                    DebugCompactVariableRowsView(
                        controller: controller,
                        nodes: children,
                        parentReference: record.variablesReference,
                        ancestors: [record.variablesReference],
                        depth: 0,
                        allowInlineEdit: true,
                        accessibilityPrefix: "debug.pinnedTip.var.\(record.id)",
                        onCopyValue: onCopy
                    )
                } else if controller.expandingVariableRefs.contains(record.variablesReference) {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Loading…")
                            .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                    }
                    .padding(6)
                }
            }
            .padding(4)
        }
        .frame(maxHeight: 160)
    }

    // MARK: - Persistent User Note

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isEditingNote {
                HStack(spacing: 6) {
                    TextField("Add a note…", text: $noteDraft)
                        .textFieldStyle(.plain)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(MinkPalette.popoverEditorSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                        .onSubmit { saveNote() }
                        .accessibilityLabel("Pinned DataTip note")
                        .accessibilityIdentifier("debug.pinnedTip.noteField.\(record.id)")

                    Button("Done") { saveNote() }
                        .buttonStyle(.plain)
                        .font(MinkTypography.font(size: 11, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                        .accessibilityIdentifier("debug.pinnedTip.noteSave.\(record.id)")
                }
            } else {
                HStack(alignment: .top, spacing: 5) {
                    MinkIcon(.lucideMessageSquare, size: 10.5, tint: MinkPalette.popoverTextSecondary.color)
                        .padding(.top, 2)
                    Text(record.note)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    noteDraft = record.note
                    isEditingNote = true
                }
                .accessibilityIdentifier("debug.pinnedTip.noteText.\(record.id)")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(MinkPalette.rail.color.opacity(0.6))
    }

    // MARK: - Gestures & Actions

    private var savedOffset: CGPoint {
        CGPoint(x: record.offsetX, y: record.offsetY)
    }

    private func clampedOffset(_ proposed: CGPoint) -> CGPoint? {
        guard let viewportSize, let baseOrigin else { return nil }
        return DebugEditorOverlayHostLayout.clampedPinnedDataTipOffset(
            proposedOffset: proposed,
            baseOrigin: baseOrigin,
            overlaySize: overlaySize,
            viewportSize: viewportSize,
            padding: 8
        )
    }

    private var dragStartOffset: CGPoint {
        drawnOffset ?? clampedOffset(savedOffset) ?? savedOffset
    }

    private var dragGesture: some Gesture {
        // Global coordinates keep translation equal to pointer travel while the
        // card's own .offset moves its local coordinate space (#985).
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStartOffset
                let proposed = CGPoint(
                    x: start.x + value.translation.width,
                    y: start.y + value.translation.height
                )
                if let clamped = clampedOffset(proposed) {
                    liveDragOffset = CGSize(
                        width: clamped.x - start.x,
                        height: clamped.y - start.y
                    )
                } else {
                    liveDragOffset = value.translation
                }
            }
            .onEnded { value in
                let start = dragStartOffset
                let proposed = CGPoint(
                    x: start.x + value.translation.width,
                    y: start.y + value.translation.height
                )
                let finalOffset = clampedOffset(proposed) ?? proposed
                liveDragOffset = .zero
                controller.updatePinnedDataTipPosition(
                    id: record.id,
                    offsetX: Double(finalOffset.x),
                    offsetY: Double(finalOffset.y)
                )
            }
    }

    private func toggleNoteEditor() {
        if isEditingNote {
            saveNote()
        } else {
            noteDraft = record.note
            if record.collapsed {
                controller.togglePinnedDataTipCollapsed(id: record.id)
            }
            isEditingNote = true
        }
    }

    private func saveNote() {
        controller.updatePinnedDataTipNote(id: record.id, note: noteDraft)
        isEditingNote = false
    }

    private func toggleChildrenExpansion() {
        guard canExpandChildren else { return }
        if isChildrenExpanded {
            isChildrenExpanded = false
            controller.collapseVariable(reference: record.variablesReference)
        } else {
            isChildrenExpanded = true
        }
    }

    private func copyText(_ text: String) {
        if let onCopy {
            onCopy(text)
        } else {
            DebugCompactVariableTreeHelpers.copyToPasteboard(text)
        }
    }
}
