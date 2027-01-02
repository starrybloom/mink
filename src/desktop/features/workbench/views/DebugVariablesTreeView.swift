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
        node.hasChildren && node.variablesReference != 0 && !ancestors.contains(node.variablesReference)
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

    @MainActor static func isTyping(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
    }

    public static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

struct DebugVariableColumns {
    let name: CGFloat
    let value: CGFloat
    let type: CGFloat

    init(width: CGFloat, nameEnd: CGFloat, valueEnd: CGFloat) {
        let minimum = min(90, width / 4)
        name = min(max(width * nameEnd, minimum), width - minimum * 2)
        value = min(max(width * valueEnd - name, minimum), width - name - minimum)
        type = width - name - value
    }
}

struct DebugVariableGrid<Rows: View>: View {
    var showsHeader = true
    let identifier: String
    let navigation: DebugVariableNavigation
    let items: [DebugVariableTreeRow]
    let expand: (UInt64, [UInt64]) -> Void
    let collapse: (UInt64) -> Void
    let edit: (DebugVariableTreeRow) -> Void
    var remove: ((DebugVariableTreeRow) -> Void)? = nil
    var quickWatch: ((DebugVariableTreeRow) -> Void)? = nil
    var onQuickWatchTargetChange: ((String?) -> Void)? = nil
    @FocusState private var focused: Bool

    private func notifyQuickWatchTarget() {
        guard focused,
              let row = items.first(where: { $0.id == navigation.selected }) else {
            onQuickWatchTargetChange?(nil)
            return
        }
        onQuickWatchTargetChange?(DebugVariableTreeSupport.copyableExpression(for: row.node))
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard focused else { return .ignored }
        // The add and edit fields sit inside the grid; while one is typing, the keys are its own.
        if DebugVariableTreeSupport.isTyping(NSApp.keyWindow?.firstResponder) { return .ignored }
        if press.key == "e", press.modifiers == .control {
            navigation.focusSearch += 1
            return .handled
        }
        if press.key == KeyEquivalent("\u{f706}"), press.modifiers.intersection([.command, .option, .control]).isEmpty {
            navigation.step += press.modifiers.contains(.shift) ? -1 : 1
            return .handled
        }
        guard !items.isEmpty else { return .ignored }
        let index = items.firstIndex { $0.id == navigation.selected }
        let i = index ?? 0
        let row = items[i]
        if press.key == "c", press.modifiers == .command, index != nil {
            DebugVariableTreeSupport.copyToPasteboard(row.node.value)
            return .handled
        }
        if press.key == KeyEquivalent("\u{f70c}"), press.modifiers == [.shift] {
            if index != nil { quickWatch?(row) }
            return .handled
        }
        guard press.modifiers.intersection([.command, .shift, .control, .option]).isEmpty else { return .ignored }
        switch press.key {
        case .upArrow: navigation.selected = items[max(0, i - 1)].id
        case .downArrow: navigation.selected = items[min(items.count - 1, (index ?? -1) + 1)].id
        case .home: navigation.selected = items.first?.id
        case .end: navigation.selected = items.last?.id
        case .rightArrow:
            navigation.selected = row.id
            if row.isExpanded {
                if i + 1 < items.count, items[i + 1].depth > row.depth { navigation.selected = items[i + 1].id }
            } else if row.canExpand { expand(row.node.variablesReference, row.ancestors) }
        case .leftArrow:
            if row.isExpanded { collapse(row.node.variablesReference) }
            else if let parent = items[..<i].last(where: { $0.depth < row.depth }) { navigation.selected = parent.id }
        case .return, KeyEquivalent("\u{f705}"):
            if index != nil { edit(row) }
        // AppKit sends DEL for the Mac Delete key. SwiftUI's .delete is backspace.
        case .delete, .deleteForward, KeyEquivalent("\u{7f}"):
            guard index != nil, let remove, row.depth == 0 else { return .ignored }
            remove(row)
        default: return .ignored
        }
        navigation.scrollTarget = navigation.selected
        return .handled
    }

    @ViewBuilder let rows: (DebugVariableColumns) -> Rows
    @State private var nameEnd: CGFloat = 0.32
    @State private var valueEnd: CGFloat = 0.71
    @Namespace private var space

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let columns = DebugVariableColumns(width: width, nameEnd: nameEnd, valueEnd: valueEnd)
            VStack(spacing: 0) {
                if showsHeader {
                    HStack(spacing: 0) {
                        Text("Name").padding(.leading, 7).frame(width: columns.name, alignment: .leading)
                        Text("Value").padding(.leading, 7).frame(width: columns.value, alignment: .leading)
                        Text("Type").padding(.leading, 7).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(MinkTypography.font(for: .sectionHeader))
                    .foregroundStyle(MinkPalette.sub.color)
                    .frame(height: 21)
                    .background(MinkPalette.bar.color)
                    .overlay(alignment: .leading) {
                        divider("Name", edge: $nameEnd, position: columns.name, width: width, reset: 0.32)
                        divider("Value", edge: $valueEnd, position: columns.name + columns.value, width: width, reset: 0.71)
                    }
                    .coordinateSpace(name: space)
                    MinkHairlineDivider()
                }
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) { rows(columns) }
                    }
                    .onChange(of: navigation.scrollTarget, initial: true) { _, id in
                        if let id { reader.scrollTo(id, anchor: .center) }
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onChange(of: navigation.focusGrid) { focused = true }
                .onChange(of: focused) { _, _ in notifyQuickWatchTarget() }
                .onChange(of: navigation.selected) { _, _ in notifyQuickWatchTarget() }
                .onChange(of: items) { _, _ in notifyQuickWatchTarget() }
                .onDisappear { onQuickWatchTargetChange?(nil) }
                .onKeyPress(action: key)
                .accessibilityIdentifier(identifier)
            }
            .overlay(alignment: .leading) {
                ForEach([columns.name, columns.name + columns.value], id: \.self) { position in
                    Rectangle().fill(MinkPalette.line.color.opacity(0.65))
                        .frame(width: 1).offset(x: position).allowsHitTesting(false)
                }
            }
        }
    }

    private func divider(_ title: String, edge: Binding<CGFloat>, position: CGFloat, width: CGFloat, reset: CGFloat) -> some View {
        Color.clear.frame(width: 10, height: 21)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(space)).onChanged {
                edge.wrappedValue = min(1, max(0, $0.location.x / width))
            })
            .onTapGesture(count: 2) { edge.wrappedValue = reset }
            .help("Drag to resize \(title). Double-click to reset.")
            .accessibilityElement()
            .accessibilityLabel("\(title) column divider")
            .accessibilityAdjustableAction { direction in
                edge.wrappedValue = (position + (direction == .increment ? 12 : -12)) / width
            }
            .offset(x: position - 5)
    }
}

struct DebugVisualizerLabel: View {
    let width: CGFloat

    var body: some View {
        HStack(spacing: 3) {
            MinkIcon(.search, size: 11, tint: MinkPalette.sub.color)
            if width >= 210 {
                Text("View")
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.sub.color)
            }
        }
        .frame(minWidth: 18, minHeight: 18)
        .contentShape(Rectangle())
    }
}

struct DebugVariableIcon: View {
    let name: String
    var child = false
    var body: some View {
        let member = child && !name.hasPrefix("[") && name != "Raw View"
        MinkIcon(member ? .wrench : .box, size: 12, tint: member ? MinkPalette.sub.color : MinkPalette.link.color)
            .accessibilityHidden(true)
    }
}

struct DebugVariableSearch {
    let query: String
    let hexadecimal: Bool
    let expanded: [UInt64: [DebugVariableNode]]

    func matches(_ name: String, _ value: String, _ type: String, _ error: String?, _ reference: UInt64) -> Bool {
        func contains(_ name: String, _ value: String, _ type: String, _ error: String?) -> Bool {
            name.localizedCaseInsensitiveContains(query) || value.localizedCaseInsensitiveContains(query)
                || type.localizedCaseInsensitiveContains(query) || error?.localizedCaseInsensitiveContains(query) == true
                || DebugValueFormatting.conciseTypeName(type).localizedCaseInsensitiveContains(query)
                || (hexadecimal && DebugValueFormatting.formatDisplayValue(raw: value, typeName: type, hexadecimal: true)
                    .localizedCaseInsensitiveContains(query))
        }
        if contains(name, value, type, error) { return true }
        guard reference != 0 else { return false }
        var pending = [reference]
        var visited = Set<UInt64>()
        while let ref = pending.popLast() {
            guard ref != 0, visited.insert(ref).inserted, let children = expanded[ref] else { continue }
            for child in children {
                if contains(child.name, child.value, child.typeName, child.errorMessage) { return true }
                if child.variablesReference != 0 { pending.append(child.variablesReference) }
            }
        }
        return false
    }

    static func text(_ string: String, query: String) -> Text {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return Text(verbatim: string) }
        var result = AttributedString(string)
        var start = result.startIndex
        while let range = result[start...].range(of: term, options: .caseInsensitive) {
            guard !range.isEmpty else { break }
            result[range].backgroundColor = MinkPalette.selection.color
            result[range].foregroundColor = MinkPalette.onSelected.color
            start = range.upperBound
        }
        return Text(result)
    }
}

/// Shared variable-row context menu used by debugger grids and Console object children (#863).
struct DebugVariableRowContextMenu: View {
    let row: DebugVariableTreeRow
    let canEdit: Bool
    let allowsAddWatch: Bool
    let hexadecimalDisplay: Bool
    let onInspectVisualizer: ((DebugVariableNode) -> Void)?
    let onAddWatch: ((String) -> Void)?
    let onCopy: (String) -> Void
    let onToggleHexadecimalDisplay: (() -> Void)?
    let onSetValue: (() -> Void)?
    let onQuickWatch: ((String) -> Void)?
    var objectIDLimitation: String = ""

    @ViewBuilder
    var body: some View {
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
        if let onAddWatch, allowsAddWatch {
            Button("Add Watch") {
                onAddWatch(expression)
            }
        }
        if let onQuickWatch {
            Button("QuickWatch…") {
                onQuickWatch(expression)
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
        DebugObjectIDMenuItems(
            limitation: objectIDLimitation,
            variablesReference: row.node.variablesReference
        )
        if canEdit, let onSetValue {
            Divider()
            Button("Set Value…") {
                onSetValue()
            }
        }
    }
}

/// Shared inline variable expansion error view used by debugger grids and Console children (#863).
struct DebugVariableInlineErrorView: View {
    let message: String
    let depth: Int
    let identifier: String

    var body: some View {
        HStack(spacing: 6) {
            MinkIcon(.triangleAlert, size: 12, tint: MinkPalette.fail.color)
            Text(message)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.fail.color)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.leading, 12 + CGFloat(depth) * 14)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .background(MinkPalette.fail.color.opacity(0.10))
        .accessibilityIdentifier(identifier)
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
    public let allowsAddWatch: Bool
    public let accessibilityPrefix: String
    public let rootParentReference: UInt64
    public let filterQuery: String
    public let showsHeader: Bool
    public let hexadecimalDisplay: Bool
    public let onExpand: (UInt64, [UInt64]) -> Void
    public let onCollapse: (UInt64) -> Void
    public let onSetValue: ((UInt64, String, String, @escaping @MainActor () -> Void) -> Void)?
    public let onAddWatch: ((String) -> Void)?
    public let onQuickWatch: ((String) -> Void)?
    public let onQuickWatchTargetChange: ((String?) -> Void)?
    public let onInspectVisualizer: ((DebugVariableNode) -> Void)?
    public let onToggleHexadecimalDisplay: (() -> Void)?
    public let objectIDLimitation: String
    public let onCopy: (String) -> Void
    public let onClearSetError: (() -> Void)?

    @FocusState private var editingValue: Bool
    @Environment(DebugVariableNavigation.self) private var sharedNavigation: DebugVariableNavigation?
    @State private var localNavigation = DebugVariableNavigation()
    private var navigation: DebugVariableNavigation { sharedNavigation ?? localNavigation }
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
        allowsAddWatch: Bool? = nil,
        accessibilityPrefix: String = "debug.variables",
        rootParentReference: UInt64 = 0,
        showsHeader: Bool = true,
        filterQuery: String = "",
        hexadecimalDisplay: Bool = false,
        onExpand: @escaping (UInt64, [UInt64]) -> Void,
        onCollapse: @escaping (UInt64) -> Void,
        onSetValue: ((UInt64, String, String, @escaping @MainActor () -> Void) -> Void)? = nil,
        onAddWatch: ((String) -> Void)? = nil,
        onQuickWatch: ((String) -> Void)? = nil,
        onQuickWatchTargetChange: ((String?) -> Void)? = nil,
        onInspectVisualizer: ((DebugVariableNode) -> Void)? = nil,
        onToggleHexadecimalDisplay: (() -> Void)? = nil,
        objectIDLimitation: String = "",
        onCopy: @escaping (String) -> Void = DebugVariableTreeSupport.copyToPasteboard,
        onClearSetError: (() -> Void)? = nil
    ) {
        self.nodes = nodes
        self.expandedChildren = expandedChildren
        self.expandingRefs = expandingRefs
        self.expansionErrors = expansionErrors
        self.setVariableError = setVariableError
        self.isReadOnly = isReadOnly
        self.allowsAddWatch = allowsAddWatch ?? !isReadOnly
        self.accessibilityPrefix = accessibilityPrefix
        self.rootParentReference = rootParentReference
        self.filterQuery = filterQuery
        self.showsHeader = showsHeader
        self.hexadecimalDisplay = hexadecimalDisplay
        self.onExpand = onExpand
        self.onCollapse = onCollapse
        self.onSetValue = onSetValue
        self.onAddWatch = onAddWatch
        self.onQuickWatch = onQuickWatch
        self.onQuickWatchTargetChange = onQuickWatchTargetChange
        self.onInspectVisualizer = onInspectVisualizer
        self.onToggleHexadecimalDisplay = onToggleHexadecimalDisplay
        self.objectIDLimitation = objectIDLimitation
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
        let rows = self.rows
        DebugVariableGrid(showsHeader: showsHeader, identifier: "\(accessibilityPrefix).list",
                          navigation: navigation, items: rows, expand: onExpand, collapse: onCollapse,
                          edit: { row in
                              if !isReadOnly && row.node.canSetValue && onSetValue != nil { beginInlineEdit(for: row) }
                          },
                          quickWatch: onQuickWatch.map { handler in
                              { row in handler(DebugVariableTreeSupport.copyableExpression(for: row.node)) }
                          },
                          onQuickWatchTargetChange: onQuickWatchTargetChange) { columns in
            ForEach(rows) { row in
                rowView(for: row, columns: columns)
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(accessibilityPrefix).tree")
    }

    @ViewBuilder
    private func rowView(for row: DebugVariableTreeRow, columns: DebugVariableColumns) -> some View {
        let isSelected = navigation.selected == row.id
        let isHovered = hoveredRowID == row.id
        let isEditing = editingRowID == row.id
        let canEdit = !isReadOnly && row.node.canSetValue && onSetValue != nil

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                // Name column
                HStack(spacing: 4) {
                    disclosureControl(for: row)
                    DebugVariableIcon(name: row.node.name, child: row.depth > 0)
                    DebugVariableSearch.text(row.node.name, query: navigation.completed && row.depth >= navigation.depth ? "" : filterQuery)
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                        .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.symbol.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, min(8 + CGFloat(row.depth) * 14, max(0, columns.name - 68)))
                .padding(.trailing, 8)
                .frame(width: columns.name, alignment: .leading)

                // Value column
                valueCell(for: row, width: columns.value, isSelected: isSelected, isEditing: isEditing, canEdit: canEdit)
                    .padding(.horizontal, 8)
                    .frame(width: columns.value, alignment: .leading)

                // Type column
                DebugVariableSearch.text(DebugValueFormatting.conciseTypeName(row.node.typeName), query: navigation.completed && row.depth >= navigation.depth ? "" : filterQuery)
                    .help(row.node.typeName)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.type.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 20)
            .overlay(alignment: .bottom) { MinkHairlineDivider().opacity(0.5) }
            .background(rowBackground(isSelected: isSelected, isHovered: isHovered))
            .contentShape(Rectangle())
            .onHover { hovering in
                hoveredRowID = hovering ? row.id : (hoveredRowID == row.id ? nil : hoveredRowID)
            }
            .onTapGesture {
                navigation.selectByClick(row.id)
            }
            .contextMenu {
                DebugVariableRowContextMenu(
                    row: row,
                    canEdit: canEdit,
                    allowsAddWatch: allowsAddWatch,
                    hexadecimalDisplay: hexadecimalDisplay,
                    onInspectVisualizer: onInspectVisualizer,
                    onAddWatch: onAddWatch,
                    onCopy: onCopy,
                    onToggleHexadecimalDisplay: onToggleHexadecimalDisplay,
                    onSetValue: canEdit ? { beginInlineEdit(for: row) } : nil,
                    onQuickWatch: onQuickWatch,
                    objectIDLimitation: objectIDLimitation
                )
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
                DebugVariableInlineErrorView(
                    message: expansionError,
                    depth: row.depth + 1,
                    identifier: "\(accessibilityPrefix).expandError.\(row.node.name)"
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
                .contentShape(Rectangle())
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
        width: CGFloat,
        isSelected: Bool,
        isEditing: Bool,
        canEdit: Bool
    ) -> some View {
        if isEditing {
            HStack(spacing: 4) {
                TextField("Value", text: $editingDraftValue)
                    .focused($editingValue)
                    .onAppear { editingValue = true }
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
                DebugVariableSearch.text(error, query: navigation.completed && row.depth >= navigation.depth ? "" : filterQuery)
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
                DebugVariableSearch.text(row.node.value.isEmpty && row.node.hasChildren ? "" : formattedValue, query: navigation.completed && row.depth >= navigation.depth ? "" : filterQuery)
                    .help(row.node.value)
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

                if row.node.changed && width >= 210 {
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
                        DebugVisualizerLabel(width: width)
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
        let rowID = row.id
        onSetValue(row.parentReference, row.node.name, editingDraftValue) {
            guard editingRowID == rowID else { return }
            editingRowID = nil
            editingDraftValue = ""
            editingOriginalValue = ""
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
