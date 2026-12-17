import AppKit
import MinkDesignSystem
import SwiftUI

/// Commands offered by the tab context menu (`nL75E` / `EjQu2`).
public enum WorkbenchTabContextCommand: Int, Sendable, CaseIterable {
    case togglePin
    case moveLeft
    case moveRight
    case close
    case closeOthers
    case closeToRight
}

/// Canvas-backed blurred rounded-rectangle drop shadow matching Pencil
/// popover effects (`offset: (0, 6), blur: 18, color: #00000026`).
@MainActor
struct WorkbenchInteractionPopoverShadow: View {
    let shapeSize: CGSize
    let cornerRadius: CGFloat
    let blurRadius: CGFloat
    let offsetY: CGFloat
    let padding: CGFloat

    init(
        shapeSize: CGSize,
        cornerRadius: CGFloat,
        color: Color = Color(lightHex: "#00000026", darkHex: "#00000026"),
        blurRadius: CGFloat = 9,
        offsetY: CGFloat = 6,
        padding: CGFloat = 48
    ) {
        self.shapeSize = shapeSize
        self.cornerRadius = cornerRadius
        self.blurRadius = blurRadius
        self.offsetY = offsetY
        self.padding = padding
    }

    var body: some View {
        Canvas { context, _ in
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: blurRadius))
            let rect = CGRect(
                x: padding,
                y: padding + offsetY,
                width: shapeSize.width,
                height: shapeSize.height
            )
            shadowContext.fill(
                Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous),
                with: .color(Color(lightHex: "#00000026", darkHex: "#00000026"))
            )
        }
        .frame(
            width: shapeSize.width + padding * 2,
            height: shapeSize.height + padding * 2
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shared popover surface (fill, 1pt outline, radius, shadow) matching the
/// Board 11 `Workbench` popovers.
@MainActor
struct WorkbenchCheckpointPopoverSurface<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
                .frame(width: width, height: height)

            content()
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .background(
            WorkbenchInteractionPopoverShadow(
                shapeSize: CGSize(width: width, height: height),
                cornerRadius: cornerRadius
            )
        )
    }
}

/// `Workbench / Tab commands` popover (`nL75E` / `EjQu2`, 318x202).
@MainActor
public struct WorkbenchTabCommandsPopoverView: View {
    public let document: WorkbenchDocument
    public let focusedCommandIndex: Int
    public let onSelectCommand: (WorkbenchTabContextCommand) -> Void
    public let onDismiss: (() -> Void)?
    @State private var hoveredCommand: Int?
    @State private var localFocusedCommandIndex: Int?
    @FocusState private var isKeyboardFocused: Bool

    public static let width: CGFloat = 318
    public static let height: CGFloat = 202

    private struct CommandSpec {
        let command: WorkbenchTabContextCommand
        let icon: MinkIconName
        let title: String
        let iconY: CGFloat
        let textY: CGFloat
        let pillY: CGFloat?
    }

    public init(
        document: WorkbenchDocument,
        focusedCommandIndex: Int = 0,
        onSelectCommand: @escaping (WorkbenchTabContextCommand) -> Void = { _ in },
        onDismiss: (() -> Void)? = nil
    ) {
        self.document = document
        self.focusedCommandIndex = focusedCommandIndex
        self.onSelectCommand = onSelectCommand
        self.onDismiss = onDismiss
    }

    private var specs: [CommandSpec] {
        [
            CommandSpec(
                command: .togglePin,
                icon: .pin,
                title: document.isPinned ? "Unpin Tab" : "Pin Tab",
                iconY: 15,
                textY: 15,
                pillY: 9
            ),
            CommandSpec(
                command: .moveLeft,
                icon: .arrowLeft,
                title: "Move Left",
                iconY: 44,
                textY: 44,
                pillY: 38
            ),
            CommandSpec(
                command: .moveRight,
                icon: .arrowRight,
                title: "Move Right",
                iconY: 73,
                textY: 73,
                pillY: 67
            ),
            CommandSpec(
                command: .close,
                icon: .x,
                title: "Close Tab",
                iconY: 111,
                textY: 111,
                pillY: 105
            ),
            CommandSpec(
                command: .closeOthers,
                icon: .copyX,
                title: "Close Other Tabs",
                iconY: 140,
                textY: 140,
                pillY: 134
            ),
            CommandSpec(
                command: .closeToRight,
                icon: .panelRightClose,
                title: "Close Tabs to the Right",
                iconY: 169,
                textY: 169,
                pillY: 163
            ),
        ]
    }

    private var resolvedFocusedCommandIndex: Int {
        let current = localFocusedCommandIndex ?? focusedCommandIndex
        let count = specs.count
        guard count > 0 else { return 0 }
        return min(max(current, 0), count - 1)
    }

    private func moveKeyboardFocus(delta: Int) {
        let count = specs.count
        guard count > 0 else { return }
        localFocusedCommandIndex = (resolvedFocusedCommandIndex + delta + count) % count
    }

    private func commitKeyboardFocus() {
        let commandSpecs = specs
        let index = resolvedFocusedCommandIndex
        guard commandSpecs.indices.contains(index) else { return }
        onSelectCommand(commandSpecs[index].command)
    }

    public var body: some View {
        WorkbenchCheckpointPopoverSurface(width: Self.width, height: Self.height, cornerRadius: 10) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(specs.enumerated()), id: \.offset) { index, spec in
                    let isFocused = resolvedFocusedCommandIndex == index || hoveredCommand == index
                    if isFocused, let pillY = spec.pillY {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.checkpointAccent.color)
                            .frame(width: 306, height: 28)
                            .offset(x: 6, y: pillY)
                    }

                    WorkbenchIcon(
                        spec.icon,
                        x: 16,
                        y: spec.iconY,
                        width: 16,
                        height: 16,
                        tint: isFocused ? MinkPalette.onPrimary.color : MinkPalette.popoverTextSecondary.color
                    )

                    WorkbenchLabel(
                        text: spec.title,
                        x: 45,
                        y: spec.textY,
                        font: WorkbenchNSFonts.ui13Medium,
                        color: isFocused ? MinkPalette.onPrimary.color : MinkPalette.popoverTextPrimary.color,
                        accessibilityHidden: true
                    )

                    Button {
                        onSelectCommand(spec.command)
                    } label: {
                        Color.clear
                            .frame(width: 306, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: 6, y: spec.pillY ?? spec.iconY - 6)
                    .onHover { hovering in
                        if hovering {
                            hoveredCommand = index
                        } else if hoveredCommand == index {
                            hoveredCommand = nil
                        }
                    }
                    .accessibilityLabel(spec.title)
                    .accessibilityIdentifier("workbench.tabCommand.\(spec.command.rawValue)")
                }

                Rectangle()
                    .fill(MinkPalette.popoverSeparator.color)
                    .frame(width: 290, height: 1)
                    .offset(x: 14, y: 100)
            }
        }
        .focusable()
        .focused($isKeyboardFocused)
        .focusEffectDisabled()
        .onAppear { isKeyboardFocused = true }
        .onKeyPress(.downArrow) {
            moveKeyboardFocus(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveKeyboardFocus(delta: -1)
            return .handled
        }
        .onKeyPress(.return) {
            commitKeyboardFocus()
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss?()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tabCommands.popover")
    }
}

/// `Workbench / Divider adjustment` keyboard resize popover
/// (`KB2IE` / `N08lD6`, 376x84).
@MainActor
public struct WorkbenchDividerAdjustmentPopoverView: View {
    public let width: CGFloat

    public static let size = CGSize(width: 376, height: 84)

    public init(width: CGFloat) {
        self.width = width
    }

    public var body: some View {
        WorkbenchCheckpointPopoverSurface(
            width: Self.size.width,
            height: Self.size.height,
            cornerRadius: 10
        ) {
            ZStack(alignment: .topLeading) {
                WorkbenchLabel(
                    text: "Properties width",
                    x: 16,
                    y: 14,
                    font: WorkbenchNSFonts.ui14Semibold,
                    color: MinkPalette.popoverTextPrimary.color,
                    accessibilityHidden: true
                )

                WorkbenchLabel(
                    text: "\(Int(round(width))) pt",
                    x: 302,
                    y: 14,
                    font: WorkbenchNSFonts.ui14Semibold,
                    color: MinkPalette.link.color,
                    accessibilityHidden: true
                )

                WorkbenchLabel(
                    text: "← →  Resize           Return  Apply           Esc  Cancel",
                    x: 16,
                    y: 49,
                    font: WorkbenchNSFonts.ui13Medium,
                    color: MinkPalette.popoverTextSecondary.color,
                    accessibilityHidden: true
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Properties width \(Int(round(width))) points")
        .accessibilityIdentifier("workbench.properties.dividerAdjustment")
    }
}

/// `Workbench / Filtered documents` Open Documents chooser (`ApJOi` / `xTY6J`,
/// compact 330x220 checkpoint layout anchored to the trailing edge).
@MainActor
public struct WorkbenchFilteredDocumentsChooserView: View {
    @Bindable private var state: WorkbenchDocumentChooserState
    public let showsSearchFocus: Bool
    public let onSelectDocument: ((String) -> Void)?
    public let onDismiss: (() -> Void)?
    @FocusState private var isSearchFocused: Bool

    public static let width: CGFloat = 330
    public static let height: CGFloat = 220

    public init(
        state: WorkbenchDocumentChooserState,
        showsSearchFocus: Bool = true,
        onSelectDocument: ((String) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.state = state
        self.showsSearchFocus = showsSearchFocus
        self.onSelectDocument = onSelectDocument
        self.onDismiss = onDismiss
    }

    private static let maximumVisibleRows = 6

    public var body: some View {
        let visibleItems = state.filteredItems
        let usesWindowedRows = visibleItems.count > Self.maximumVisibleRows

        WorkbenchCheckpointPopoverSurface(width: Self.width, height: Self.height, cornerRadius: 10) {
            ZStack(alignment: .topLeading) {
                // Search field with focus ring
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.checkpointInputFill.color)
                    .frame(width: 316, height: 29)
                    .offset(x: 7, y: 7)

                if showsSearchFocus || isSearchFocused {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: 316, height: 29)
                        .offset(x: 7, y: 7)
                        .accessibilityHidden(true)
                }

                WorkbenchIcon(
                    .search,
                    x: 15,
                    y: 14,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.sub.color
                )

                if state.filterQuery.isEmpty {
                    WorkbenchLabel(
                        text: "Filter open files",
                        x: 36,
                        y: 13,
                        font: WorkbenchNSFonts.ui13Medium,
                        color: MinkPalette.sub.color,
                        accessibilityHidden: true
                    )
                    .allowsHitTesting(false)
                } else {
                    WorkbenchLabel(
                        text: state.filterQuery,
                        x: 36,
                        y: 13,
                        font: WorkbenchNSFonts.ui13Medium,
                        color: MinkPalette.popoverTextPrimary.color,
                        accessibilityHidden: true
                    )
                    .allowsHitTesting(false)
                }

                WorkbenchLabel(
                    text: "\(visibleItems.count) of \(state.items.count)",
                    x: 245,
                    y: 14,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.popoverTextSecondary.color
                )
                .accessibilityLabel("\(visibleItems.count) of \(state.items.count) open documents")
                .accessibilityIdentifier("workbench.chooser.count")

                if !state.filterQuery.isEmpty {
                    Button {
                        state.filterQuery = ""
                        state.moveSelection(delta: 0)
                    } label: {
                        WorkbenchIcon(
                            .circleX,
                            x: 0,
                            y: 0,
                            width: 15,
                            height: 15,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 15, height: 15)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: 300, y: 14)
                    .accessibilityLabel("Clear filter")
                    .accessibilityIdentifier("workbench.chooser.clear")
                }

                TextField("", text: $state.filterQuery)
                    .textFieldStyle(.plain)
                    .font(WorkbenchFonts.ui13Medium)
                    .foregroundStyle(Color.clear)
                    .tint(Color.clear)
                    .focused($isSearchFocused)
                    .onAppear {
                        if showsSearchFocus {
                            isSearchFocused = true
                        }
                    }
                    .onSubmit {
                        if let selectedId = state.commitSelection() {
                            onSelectDocument?(selectedId)
                        }
                    }
                    .onKeyPress(.downArrow) {
                        state.moveSelection(delta: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        state.moveSelection(delta: -1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        dismissChooser()
                        return .handled
                    }
                    .frame(width: 250, height: 18)
                    .offset(x: 36, y: 12)
                    .accessibilityLabel("Filter open files")
                    .accessibilityIdentifier("workbench.chooser.filter")

                if visibleItems.isEmpty {
                    WorkbenchLabel(
                        text: "No matching open documents",
                        x: 12,
                        y: 104,
                        font: WorkbenchNSFonts.ui13Medium,
                        color: MinkPalette.popoverTextSecondary.color,
                        width: Self.width - 24,
                        alignment: .center
                    )
                    .accessibilityIdentifier("workbench.chooser.empty")
                } else if usesWindowedRows {
                    let windowStart = state.windowStart(capacity: Self.maximumVisibleRows)
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                            chooserRow(
                                item: item,
                                rowTop: CGFloat(index - windowStart) * 24
                            )
                        }
                    }
                    .frame(
                        width: Self.width,
                        height: CGFloat(Self.maximumVisibleRows) * 24,
                        alignment: .topLeading
                    )
                    .clipped()
                    .offset(y: 41)
                } else {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        chooserRow(
                            item: item,
                            rowTop: 41 + CGFloat(index) * 24
                        )
                    }
                }

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: 314, height: 1)
                    .offset(x: 8, y: 190)

                WorkbenchLabel(
                    text: "↩  Open selected",
                    x: 12,
                    y: 196,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.popoverTextSecondary.color,
                    accessibilityHidden: true
                )

                WorkbenchLabel(
                    text: "Esc  Cancel",
                    x: 251.5,
                    y: 196,
                    font: WorkbenchNSFonts.ui12Medium,
                    color: MinkPalette.popoverTextSecondary.color,
                    accessibilityHidden: true
                )
            }
        }
        .onDisappear {
            state.resetSelectionToActive()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Documents chooser")
        .accessibilityIdentifier("workbench.chooser.popover")
    }

    @ViewBuilder
    private func chooserRow(item: DocumentChooserItem, rowTop: CGFloat) -> some View {
        let isSelected = state.selectedDocumentId == item.id

        ZStack(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.checkpointSelection.color)
                    .frame(width: 320, height: 24)
                    .offset(x: 5, y: rowTop)
            }

            if item.isPinned {
                WorkbenchIcon(
                    .pin,
                    x: 11,
                    y: rowTop + 4,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.link.color
                )
                if state.activeDocumentId == item.id {
                    WorkbenchIcon(
                        .check,
                        x: 290,
                        y: rowTop + 4,
                        width: 14,
                        height: 14,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)
                }
            } else if state.activeDocumentId == item.id {
                WorkbenchIcon(
                    .check,
                    x: 11,
                    y: rowTop + 4,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.link.color
                )
            }

            WorkbenchLabel(
                text: item.leadingBadgeText,
                x: 33,
                y: rowTop + 4,
                font: WorkbenchNSFonts.ui12Medium,
                color: MinkPalette.pass.color,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: item.fileName,
                x: 58,
                y: rowTop + 3,
                font: WorkbenchNSFonts.ui13Medium,
                color: MinkPalette.popoverTextPrimary.color,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: item.contextLabel,
                x: 211,
                y: rowTop + 4,
                font: WorkbenchNSFonts.ui12Medium,
                color: MinkPalette.popoverTextSecondary.color,
                accessibilityHidden: true
            )

            if item.isDirty {
                Circle()
                    .fill(MinkPalette.sub.color)
                    .frame(width: 8, height: 8)
                    .offset(x: 309, y: rowTop + 8)
                    .accessibilityHidden(true)
            }

            Button {
                state.selectedDocumentId = item.id
                state.activeDocumentId = item.id
                onSelectDocument?(item.id)
            } label: {
                Color.clear
                    .frame(width: 320, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: rowTop)
            .accessibilityLabel(rowAccessibilityLabel(for: item, isSelected: isSelected))
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.chooser.item.\(item.id)")
        }
    }

    private func rowAccessibilityLabel(for item: DocumentChooserItem, isSelected: Bool) -> String {
        var parts = [item.fileName, item.contextLabel]
        if item.isPinned { parts.append("pinned") }
        if item.isDirty { parts.append("unsaved changes") }
        if state.activeDocumentId == item.id { parts.append("active") }
        if isSelected { parts.append("selected") }
        return parts.joined(separator: ", ")
    }

    private func dismissChooser() {
        state.resetSelectionToActive()
        isSearchFocused = false
        onDismiss?()
    }
}
