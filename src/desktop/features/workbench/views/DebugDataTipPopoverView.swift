import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Visual Studio Value Formatting & Color Classification (#823, #242, #124)

public enum DebugValueColorKind: Sendable, Equatable {
    case string
    case number
    case keyword
    case object
    case error
    case plain
}

public enum DebugValueFormatting {
    private static let primitiveAliases: [String: String] = [
        "System.String": "string",
        "System.Int16": "short",
        "System.Int32": "int",
        "System.Int64": "long",
        "System.UInt16": "ushort",
        "System.UInt32": "uint",
        "System.UInt64": "ulong",
        "System.Byte": "byte",
        "System.SByte": "sbyte",
        "System.Boolean": "bool",
        "System.Decimal": "decimal",
        "System.Double": "double",
        "System.Single": "float",
        "System.Char": "char",
        "System.Object": "object",
        "System.Void": "void",
    ]

    /// Simplifies fully-qualified .NET type names (including generics and
    /// `System.Nullable<T>`) while leaving the raw type available for tooltips.
    public static func conciseTypeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return simplifyTypeFragment(trimmed)
    }

    private static func simplifyTypeFragment(_ fragment: String) -> String {
        let s = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("?") {
            return simplifyTypeFragment(String(s.dropLast())) + "?"
        }
        if s.hasSuffix("[]") {
            return simplifyTypeFragment(String(s.dropLast(2))) + "[]"
        }
        if let alias = primitiveAliases[s] {
            return alias
        }
        if let ltIndex = s.firstIndex(of: "<"),
           s.hasSuffix(">") {
            let baseRaw = String(s[..<ltIndex])
            let baseShort = shortIdentifier(baseRaw)
            let innerStart = s.index(after: ltIndex)
            let innerEnd = s.index(before: s.endIndex)
            let inner = String(s[innerStart..<innerEnd])
            let args = splitGenericArguments(inner).map { simplifyTypeFragment($0) }
            if (baseRaw == "System.Nullable" || baseShort == "Nullable"), args.count == 1 {
                return "\(args[0])?"
            }
            return "\(baseShort)<\(args.joined(separator: ", "))>"
        }
        return shortIdentifier(s)
    }

    private static func shortIdentifier(_ qualified: String) -> String {
        let trimmed = qualified.trimmingCharacters(in: .whitespacesAndNewlines)
        if let alias = primitiveAliases[trimmed] {
            return alias
        }
        if let dot = trimmed.lastIndex(of: ".") {
            return String(trimmed[trimmed.index(after: dot)...])
        }
        return trimmed
    }

    private static func splitGenericArguments(_ raw: String) -> [String] {
        var result: [String] = []
        var depth = 0
        var current = ""
        for ch in raw {
            if ch == "<" {
                depth += 1
                current.append(ch)
            } else if ch == ">" {
                depth = max(0, depth - 1)
                current.append(ch)
            } else if ch == "," && depth == 0 {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    /// Simplifies `{Fully.Qualified.Type<Ns.Arg>}` display summaries while
    /// preserving scalar values, quoted strings, `{ Count = N }`, and records.
    public static func conciseDisplayValue(_ raw: String, typeName: String = "") -> String {
        _ = typeName
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "(empty)" }
        if trimmed.hasPrefix("{"), trimmed.hasSuffix("}"), trimmed.count >= 2 {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty,
               !inner.contains("="),
               !inner.contains(" "),
               inner.contains(".") {
                return "{\(simplifyTypeFragment(inner))}"
            }
        }
        return raw
    }

    /// Formats a debugger value with Visual Studio–style client-side Hexadecimal
    /// Display (`0x...`) for .NET integer types, falling back to `conciseDisplayValue`.
    public static func formatDisplayValue(
        raw: String,
        typeName: String = "",
        hexadecimal: Bool = false
    ) -> String {
        let concise = conciseDisplayValue(raw, typeName: typeName)
        guard hexadecimal else { return concise }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("\""),
              !trimmed.hasPrefix("@\""),
              !trimmed.hasPrefix("'"),
              !trimmed.hasPrefix("{") else {
            return concise
        }
        let lowerType = conciseTypeName(typeName).lowercased()
        switch lowerType {
        case "bool", "float", "double", "decimal", "string", "char", "object", "void":
            return concise
        default:
            break
        }
        var candidate = trimmed
        if candidate.hasPrefix("0x") || candidate.hasPrefix("0X") { return concise }
        while let last = candidate.last, last == "L" || last == "l" || last == "U" || last == "u" {
            candidate.removeLast()
        }
        if candidate.contains(".") || candidate.contains("e") || candidate.contains("E") {
            return concise
        }
        switch lowerType {
        case "byte":
            if let v = UInt8(candidate) { return String(format: "0x%02x", v) }
        case "sbyte":
            if let v = Int8(candidate) { return String(format: "0x%02x", UInt8(bitPattern: v)) }
        case "short":
            if let v = Int16(candidate) { return String(format: "0x%04x", UInt16(bitPattern: v)) }
        case "ushort":
            if let v = UInt16(candidate) { return String(format: "0x%04x", v) }
        case "int":
            if let v = Int32(candidate) { return String(format: "0x%08x", UInt32(bitPattern: v)) }
        case "uint":
            if let v = UInt32(candidate) { return String(format: "0x%08x", v) }
        case "long":
            if let v = Int64(candidate) { return String(format: "0x%016llx", UInt64(bitPattern: v)) }
        case "ulong":
            if let v = UInt64(candidate) { return String(format: "0x%016llx", v) }
        default:
            if lowerType.isEmpty {
                if let v = Int32(candidate) { return String(format: "0x%08x", UInt32(bitPattern: v)) }
                if let v = Int64(candidate) { return String(format: "0x%016llx", UInt64(bitPattern: v)) }
                if let v = UInt64(candidate) { return String(format: "0x%016llx", v) }
            }
        }
        return concise
    }

    /// Classifies a debugger value string for subtle Visual Studio syntax tinting.
    public static func colorKind(
        value: String,
        typeName: String,
        hasError: Bool = false
    ) -> DebugValueColorKind {
        if hasError { return .error }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .plain }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("@\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return .string
        }
        switch trimmed {
        case "null", "true", "false", "True", "False":
            return .keyword
        default:
            break
        }
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            return .object
        }
        let numericCandidate = trimmed.hasSuffix("m") || trimmed.hasSuffix("M")
            || trimmed.hasSuffix("f") || trimmed.hasSuffix("F")
            || trimmed.hasSuffix("d") || trimmed.hasSuffix("D")
            || trimmed.hasSuffix("L") || trimmed.hasSuffix("l")
            ? String(trimmed.dropLast())
            : trimmed
        if Double(numericCandidate) != nil {
            return .number
        }
        let lowerType = typeName.lowercased()
        if lowerType == "string" || lowerType == "system.string" {
            return .string
        }
        return .plain
    }

    /// Adaptive color matching `MinkPalette` for a classified debugger value.
    public static func color(for kind: DebugValueColorKind) -> Color {
        switch kind {
        case .string: return MinkPalette.string.color
        case .number: return MinkPalette.number.color
        case .keyword: return MinkPalette.keyword.color
        case .object: return MinkPalette.popoverTextPrimary.color
        case .error: return MinkPalette.fail.color
        case .plain: return MinkPalette.popoverTextPrimary.color
        }
    }
}

// MARK: - Pure Helpers for DataTips & Compact Variable Tree (#823, #242)

/// Identity of an ancestor object for DataTip cycle warnings (#865).
public struct DebugVariableAncestorIdentity: Sendable, Equatable, Hashable {
    public let typeName: String
    public let value: String

    public init(typeName: String, value: String) {
        self.typeName = typeName
        self.value = value
    }
}

public enum DebugCompactVariableTreeHelpers {
    public static let maxExpansionDepth = 10

    /// Returns `true` if `reference` is already present in the ancestor chain,
    /// preventing infinite expansion on cyclic object graphs.
    public static func isCyclic(reference: UInt64, ancestors: [UInt64]) -> Bool {
        reference != 0 && ancestors.contains(reference)
    }

    /// Heuristic for DAP adapters that allocate new references on every expansion:
    /// warn when an object's concise type and value match an ancestor's.
    public static func isPossibleCycle(
        typeName: String,
        value: String,
        ancestors: [DebugVariableAncestorIdentity]
    ) -> Bool {
        let type = DebugValueFormatting.conciseTypeName(typeName).trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !type.isEmpty, !trimmedValue.isEmpty else { return false }
        return ancestors.contains { ancestor in
            let ancestorType = DebugValueFormatting.conciseTypeName(ancestor.typeName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ancestorType == type
                && ancestor.value.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedValue
        }
    }

    public static func isPossibleCycle(
        node: DebugVariableNode,
        ancestors: [DebugVariableAncestorIdentity]
    ) -> Bool {
        guard node.hasChildren || node.variablesReference != 0 else { return false }
        return isPossibleCycle(typeName: node.typeName, value: node.value, ancestors: ancestors)
    }

    public static func canExpand(
        node: DebugVariableNode,
        depth: Int,
        maxDepth: Int = maxExpansionDepth,
        ancestors: [UInt64]
    ) -> Bool {
        node.hasChildren
            && node.variablesReference != 0
            && depth < maxDepth
            && !isCyclic(reference: node.variablesReference, ancestors: ancestors)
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
        return isEditableTopLevelExpression(result.expression, locals: controller.locals)
    }

    /// Root DataTip editing is allowed only for a current top-level local or
    /// argument name; members use their parent reference (#865).
    public static func isEditableTopLevelExpression(
        _ expression: String,
        locals: [DebugVariableNode]
    ) -> Bool {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^@?[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil,
              trimmed != "this", trimmed != "base" else { return false }
        return locals.contains { $0.name == trimmed && !$0.name.hasPrefix("$") }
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
    public let ancestorIdentities: [DebugVariableAncestorIdentity]
    public let depth: Int
    public let maxDepth: Int
    public let allowInlineEdit: Bool
    public let accessibilityPrefix: String
    public let pinAnchor: (filePath: String, line: UInt32)?
    public let onCopyValue: ((String) -> Void)?
    public let onAddWatch: ((String) -> Void)?

    public init(
        controller: DebugController,
        nodes: [DebugVariableNode],
        parentReference: UInt64,
        ancestors: [UInt64] = [],
        ancestorIdentities: [DebugVariableAncestorIdentity] = [],
        depth: Int = 0,
        maxDepth: Int = DebugCompactVariableTreeHelpers.maxExpansionDepth,
        allowInlineEdit: Bool = true,
        accessibilityPrefix: String = "debug.dataTip.var",
        pinAnchor: (filePath: String, line: UInt32)? = nil,
        onCopyValue: ((String) -> Void)? = nil,
        onAddWatch: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.nodes = nodes
        self.parentReference = parentReference
        self.ancestors = ancestors
        self.ancestorIdentities = ancestorIdentities
        self.depth = depth
        self.maxDepth = maxDepth
        self.allowInlineEdit = allowInlineEdit
        self.accessibilityPrefix = accessibilityPrefix
        self.pinAnchor = pinAnchor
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
                    ancestorIdentities: ancestorIdentities,
                    depth: depth,
                    maxDepth: maxDepth,
                    allowInlineEdit: allowInlineEdit,
                    accessibilityPrefix: accessibilityPrefix,
                    pinAnchor: pinAnchor,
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
    let ancestorIdentities: [DebugVariableAncestorIdentity]
    let depth: Int
    let maxDepth: Int
    let allowInlineEdit: Bool
    let accessibilityPrefix: String
    let pinAnchor: (filePath: String, line: UInt32)?
    let onCopyValue: ((String) -> Void)?
    let onAddWatch: ((String) -> Void)?

    @State private var isEditing = false
    @State private var draftValue = ""
    @State private var isHovered = false
    @State private var hoverExpandTask: Task<Void, Never>?

    private var canExpand: Bool {
        DebugCompactVariableTreeHelpers.canExpand(
            node: node,
            depth: depth,
            maxDepth: maxDepth,
            ancestors: ancestors
        )
    }

    private var isCyclic: Bool {
        DebugCompactVariableTreeHelpers.isCyclic(reference: node.variablesReference, ancestors: ancestors)
    }

    private var isPossibleCycle: Bool {
        DebugCompactVariableTreeHelpers.isPossibleCycle(node: node, ancestors: ancestorIdentities)
    }

    private var reachedDepthLimit: Bool {
        node.hasChildren && node.variablesReference != 0 && depth >= maxDepth && !isCyclic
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
            if reachedDepthLimit {
                Text("Expansion stopped at depth \(maxDepth).")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.warn.color)
                    .padding(.leading, CGFloat(depth + 1) * 14 + 16)
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("\(accessibilityPrefix).depthLimit.\(node.name)")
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
                        ancestorIdentities: ancestorIdentities + [
                            DebugVariableAncestorIdentity(typeName: node.typeName, value: node.value)
                        ],
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        allowInlineEdit: allowInlineEdit,
                        accessibilityPrefix: accessibilityPrefix,
                        pinAnchor: pinAnchor,
                        onCopyValue: onCopyValue,
                        onAddWatch: onAddWatch
                    )
                }
            }
        }
        .onDisappear {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
        }
    }

    private var rowLine: some View {
        let displayValue = DebugValueFormatting.formatDisplayValue(
            raw: node.value,
            typeName: node.typeName,
            hexadecimal: controller.hexadecimalDisplay
        )
        let valueKind = DebugValueFormatting.colorKind(
            value: node.value,
            typeName: node.typeName,
            hasError: node.errorMessage != nil
        )
        let conciseType = DebugValueFormatting.conciseTypeName(node.typeName)
        let visualizerKind = DebugVisualizerSupport.kind(
            forValue: node.value,
            typeName: node.typeName,
            variablesReference: node.variablesReference,
            hasChildren: node.hasChildren
        )

        return HStack(spacing: 5) {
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
                        hoverExpandTask?.cancel()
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
                    .onHover { hovering in
                        hoverExpandTask?.cancel()
                        guard hovering, !isExpanded else { return }
                        hoverExpandTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(240))
                            guard !Task.isCancelled, !isExpanded else { return }
                            expandIfNeeded()
                        }
                    }
                    .accessibilityLabel(isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
                    .accessibilityIdentifier("\(accessibilityPrefix).toggle.\(node.name)")
                }
            } else {
                Spacer().frame(width: 14)
            }

            Text(node.name)
                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                .foregroundStyle(MinkPalette.symbol.color)
                .lineLimit(1)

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
                    .onExitCommand { isEditing = false }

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
                Rectangle()
                    .fill(MinkPalette.popoverSeparator.color)
                    .frame(width: 1, height: 11)
                    .accessibilityHidden(true)

                Text(isCyclic ? "\(displayValue) (circular)" : displayValue)
                    .font(MinkTypography.font(size: 11.5, weight: node.changed ? .semibold : .regular, family: .monospaced))
                    .foregroundStyle(node.changed ? DebugOverlayPalette.changedValueInk.color : DebugValueFormatting.color(for: valueKind))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, node.changed ? 4 : 0)
                    .padding(.vertical, node.changed ? 1 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(node.changed ? DebugOverlayPalette.changedValueFill.color : Color.clear)
                    )
                    .help(node.typeName.isEmpty ? node.value : "\(node.value)\nType: \(node.typeName)")
                    .onTapGesture(count: 2) {
                        guard canEditThisNode else { return }
                        draftValue = node.value
                        isEditing = true
                    }
            }

            Spacer(minLength: 6)

            if !conciseType.isEmpty && !isEditing {
                Text(conciseType)
                    .font(MinkTypography.font(size: 10.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.type.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(node.typeName)
            }

            if isPossibleCycle && !isEditing {
                Text("Possible cycle")
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.warn.color)
                    .lineLimit(1)
                    .accessibilityIdentifier("\(accessibilityPrefix).possibleCycle.\(node.name)")
            }

            if isHovered && !isEditing {
                HStack(spacing: 4) {
                    if let visualizerKind {
                        Button {
                            controller.openVisualizer(for: node)
                        } label: {
                            MinkIcon(.search, size: 10.5, tint: MinkPalette.popoverTextSecondary.color)
                        }
                        .buttonStyle(.plain)
                        .help(visualizerKind.actionLabel)
                        .accessibilityLabel(visualizerKind.actionLabel)
                        .accessibilityIdentifier("\(accessibilityPrefix).visualize.\(node.name)")
                    }

                    if let pinAnchor, let evalName = node.evaluateName ?? (node.name.isEmpty ? nil : node.name) {
                        Button {
                            controller.pinDataTip(
                                filePath: pinAnchor.filePath,
                                line: pinAnchor.line,
                                expression: evalName
                            )
                        } label: {
                            MinkIcon(.pin, size: 10.5, tint: MinkPalette.popoverTextSecondary.color)
                        }
                        .buttonStyle(.plain)
                        .help("Pin \(evalName) to source")
                        .accessibilityLabel("Pin \(evalName) to source")
                        .accessibilityIdentifier("\(accessibilityPrefix).pin.\(node.name)")
                    }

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
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            if let visualizerKind {
                Button(visualizerKind.actionLabel) {
                    controller.openVisualizer(for: node)
                }
                Divider()
            }
            DebugObjectIDMenuItems(
                limitation: controller.objectIDLimitation,
                variablesReference: node.variablesReference
            )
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
                if let pinAnchor {
                    Button("Pin to Source") {
                        controller.pinDataTip(
                            filePath: pinAnchor.filePath,
                            line: pinAnchor.line,
                            expression: evalName
                        )
                    }
                }
            }
            Divider()
            Button(controller.hexadecimalDisplay ? "✓ Hexadecimal Display" : "Hexadecimal Display") {
                controller.hexadecimalDisplay.toggle()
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

    private func expandIfNeeded() {
        guard canExpand, !isCyclic, !isExpanded else { return }
        controller.expandVariable(
            reference: node.variablesReference,
            ancestors: ancestors
        )
    }

    private func toggleExpansion() {
        guard canExpand, !isCyclic else { return }
        if isExpanded {
            controller.collapseVariable(reference: node.variablesReference)
        } else {
            expandIfNeeded()
        }
    }

    private func commitEdit() {
        controller.setVariableValue(
            parentReference: parentReference,
            name: node.name,
            value: draftValue
        ) {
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

/// Sizes the DataTip to its content within the limits, instead of taking all the width offered.
private nonisolated struct DebugDataTipWidthLayout: Layout {
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let fills: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = fills ? maxWidth : content.sizeThatFits(.unspecified).width
        let width = min(max(ideal.rounded(.up), minWidth), maxWidth)
        return CGSize(width: width, height: content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

// MARK: - Editor Hover DataTip Popover (`xkDDK` / `tZgLm`, #823, #242)

/// Visual Studio–style compact non-modal hover DataTip bar anchored directly
/// beneath the hovered token, with hover-to-expand disclosure, searchable
/// nested members, inline double-click editing, compact inline icon actions,
/// and `Control`-key transparency to peek at code underneath.
@MainActor
public struct DebugDataTipPopoverView: View {
    @Bindable private var controller: DebugController
    public let result: DebugEvaluateResult
    public let anchor: (filePath: String, line: UInt32)?
    public let isTransparent: Bool
    public let onCopy: ((String) -> Void)?
    public let onInteractionLockChange: ((Bool) -> Void)?

    @State private var isExpanded = false
    @State private var isEditingValue = false
    @State private var editDraftValue = ""
    @State private var searchQuery = ""
    @State private var copiedLabel: String?
    @State private var isMorePopoverOpen = false
    @State private var hoverExpandTask: Task<Void, Never>?
    @State private var hoveredAction: String?

    public static let preferredWidth: CGFloat = 390
    public static let compactMinWidth: CGFloat = 240
    public static let compactMaxWidth: CGFloat = 420
    public static let expandedMaxWidth: CGFloat = 440

    public init(
        controller: DebugController,
        result: DebugEvaluateResult,
        anchor: (filePath: String, line: UInt32)? = nil,
        isTransparent: Bool = false,
        onCopy: ((String) -> Void)? = nil,
        onInteractionLockChange: ((Bool) -> Void)? = nil
    ) {
        self.controller = controller
        self.result = result
        self.anchor = anchor
        self.isTransparent = isTransparent
        self.onCopy = onCopy
        self.onInteractionLockChange = onInteractionLockChange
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

    private var filteredChildren: [DebugVariableNode]? {
        guard let rootChildren else { return nil }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rootChildren }
        return rootChildren.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.value.localizedCaseInsensitiveContains(query)
                || $0.typeName.localizedCaseInsensitiveContains(query)
        }
    }

    private var rootExpansionError: String? {
        guard result.variablesReference != 0 else { return nil }
        return controller.variableExpansionErrors[result.variablesReference]
    }

    private var conciseValue: String {
        DebugValueFormatting.formatDisplayValue(
            raw: result.value,
            typeName: result.typeName,
            hexadecimal: controller.hexadecimalDisplay
        )
    }

    private var rootVisualizerKind: DebugVisualizerKind? {
        DebugVisualizerSupport.kind(
            forValue: result.value,
            typeName: result.typeName,
            variablesReference: result.variablesReference,
            hasChildren: result.hasChildren
        )
    }

    private var conciseType: String {
        DebugValueFormatting.conciseTypeName(result.typeName)
    }

    private var valueColor: Color {
        DebugValueFormatting.color(
            for: DebugValueFormatting.colorKind(
                value: result.value,
                typeName: result.typeName,
                hasError: result.errorMessage != nil
            )
        )
    }

    public var body: some View {
        let maxWidth = isExpanded ? Self.expandedMaxWidth : Self.compactMaxWidth
        DebugDataTipWidthLayout(minWidth: Self.compactMinWidth, maxWidth: maxWidth, fills: isExpanded) {
        VStack(alignment: .leading, spacing: 0) {
            primaryRow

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
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("debug.dataTip.error")
            }

            if isExpanded && canExpandRoot {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                expandedHeader
                if shouldShowSearchBar {
                    searchBar
                    Divider().overlay(MinkPalette.popoverSeparator.color)
                }
                expandedMembersSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(MinkPalette.popoverSurface.color)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
        .opacity(isTransparent ? 0.15 : 1.0)
        .allowsHitTesting(!isTransparent)
        .animation(.easeOut(duration: 0.12), value: isTransparent)
        .contextMenu {
            moreMenuItems
        }
        .onExitCommand {
            controller.dismissHoverDataTip()
        }
        .onChange(of: isMorePopoverOpen || isEditingValue) { _, locked in
            onInteractionLockChange?(locked)
        }
        .onChange(of: result.expression) { _, _ in
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            isExpanded = false
            isEditingValue = false
            isMorePopoverOpen = false
            searchQuery = ""
            copiedLabel = nil
            onInteractionLockChange?(false)
        }
        .onDisappear {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            onInteractionLockChange?(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("DataTip for \(result.expression)")
        .accessibilityIdentifier("debug.dataTip.popover")
    }

    private var shouldShowSearchBar: Bool {
        let count = rootChildren?.count ?? 0
        return count >= 6 || !searchQuery.isEmpty
    }

    private var primaryRow: some View {
        let valueTooltip: String = {
            if result.typeName.isEmpty { return result.value }
            return "\(result.value)\nType: \(result.typeName)"
        }()

        return HStack(alignment: .center, spacing: 6) {
            if canExpandRoot {
                Button {
                    hoverExpandTask?.cancel()
                    toggleRootExpansion()
                } label: {
                    if isRootLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 16, height: 18)
                    } else {
                        MinkIcon(
                            isExpanded ? .chevronDown : .chevronRight,
                            size: 11.5,
                            tint: MinkPalette.popoverTextSecondary.color
                        )
                        .frame(width: 16, height: 18)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoverExpandTask?.cancel()
                    guard hovering, !isExpanded else { return }
                    hoverExpandTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        guard !Task.isCancelled, !isExpanded else { return }
                        expandRoot()
                    }
                }
                .help(isExpanded ? "Collapse members" : "Expand members")
                .accessibilityLabel(isExpanded ? "Collapse members" : "Expand members")
                .accessibilityIdentifier("debug.dataTip.expand")
            }

            Text(result.expression)
                .font(MinkTypography.font(size: 12, weight: .semibold, family: .monospaced))
                .foregroundStyle(MinkPalette.symbol.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .accessibilityIdentifier("debug.dataTip.expression")

            if result.errorMessage == nil {
                Rectangle()
                    .fill(MinkPalette.popoverSeparator.color)
                    .frame(width: 1, height: 13)
                    .accessibilityHidden(true)

                Text(conciseValue)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .textSelection(.enabled)
                    .help(valueTooltip)
                    .onTapGesture(count: 2) {
                        guard canEditRoot else { return }
                        editDraftValue = result.value
                        isEditingValue = true
                    }
                    .accessibilityIdentifier("debug.dataTip.value")
            }

            if !conciseType.isEmpty {
                Text(conciseType)
                    .font(MinkTypography.font(size: 10.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.type.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(result.typeName)
                    .accessibilityIdentifier("debug.dataTip.type")
            }

            if isExpanded || isEditingValue {
                Spacer(minLength: 6)
            }

            HStack(spacing: 2) {
                if let rootVisualizerKind {
                    compactIconButton(
                        id: "visualize",
                        icon: .search,
                        helpText: rootVisualizerKind.actionLabel,
                        identifier: "debug.dataTip.visualize"
                    ) {
                        controller.openVisualizer(
                            expression: result.expression,
                            value: result.value,
                            typeName: result.typeName,
                            variablesReference: result.variablesReference,
                            hasChildren: result.hasChildren
                        )
                    }
                }

                if let anchor {
                    compactIconButton(
                        id: "pin",
                        icon: .pin,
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

                compactIconButton(
                    id: "copy",
                    icon: copiedLabel == "value" ? .check : .copy,
                    tint: copiedLabel == "value" ? MinkPalette.pass.color : MinkPalette.popoverTextSecondary.color,
                    helpText: copiedLabel == "value" ? "Copied Value" : "Copy Value",
                    identifier: "debug.dataTip.copyValue"
                ) {
                    copyText(result.value, label: "value")
                }

                if canEditRoot {
                    compactIconButton(
                        id: "edit",
                        icon: .pencil,
                        tint: isEditingValue ? MinkPalette.link.color : MinkPalette.popoverTextSecondary.color,
                        helpText: isEditingValue ? "Cancel Edit" : "Edit Value",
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

                Button {
                    isMorePopoverOpen.toggle()
                } label: {
                    MinkIcon(
                        .ellipsis,
                        size: 12,
                        tint: hoveredAction == "more" || isMorePopoverOpen
                            ? MinkPalette.popoverTextPrimary.color
                            : MinkPalette.popoverTextSecondary.color
                    )
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(hoveredAction == "more" || isMorePopoverOpen ? MinkPalette.hoverHighlightFill.color : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredAction = $0 ? "more" : (hoveredAction == "more" ? nil : hoveredAction) }
                .popover(isPresented: $isMorePopoverOpen, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let rootVisualizerKind {
                            popoverMenuButton(rootVisualizerKind.actionLabel, icon: .search, identifier: "debug.dataTip.menu.visualize") {
                                isMorePopoverOpen = false
                                controller.openVisualizer(
                                    expression: result.expression,
                                    value: result.value,
                                    typeName: result.typeName,
                                    variablesReference: result.variablesReference,
                                    hasChildren: result.hasChildren
                                )
                            }
                            Divider().padding(.vertical, 2)
                        }
                        popoverMenuButton("Add Watch", icon: .eye, identifier: "debug.dataTip.addWatch") {
                            isMorePopoverOpen = false
                            controller.addWatch(result.expression)
                        }
                        popoverMenuButton("QuickWatch…", icon: .search, identifier: "debug.dataTip.quickWatch") {
                            isMorePopoverOpen = false
                            controller.openQuickWatch(expression: result.expression)
                        }
                        popoverMenuButton(
                            "Hexadecimal Display",
                            icon: controller.hexadecimalDisplay ? .check : .squareCode,
                            identifier: "debug.dataTip.hexToggle"
                        ) {
                            isMorePopoverOpen = false
                            controller.hexadecimalDisplay.toggle()
                        }
                        Divider().padding(.vertical, 2)
                        popoverMenuButton("Copy Value", icon: .copy, identifier: "debug.dataTip.menu.copyValue") {
                            isMorePopoverOpen = false
                            copyText(result.value, label: "value")
                        }
                        popoverMenuButton("Copy Expression", icon: .squareCode, identifier: "debug.dataTip.copyExpression") {
                            isMorePopoverOpen = false
                            copyText(result.expression, label: "expr")
                        }
                        if let anchor {
                            popoverMenuButton("Pin to Source", icon: .pin, identifier: "debug.dataTip.menu.pin") {
                                isMorePopoverOpen = false
                                controller.pinDataTip(
                                    filePath: anchor.filePath,
                                    line: anchor.line,
                                    expression: result.expression
                                )
                            }
                        }
                        if canEditRoot {
                            popoverMenuButton("Set Value…", icon: .pencil, identifier: "debug.dataTip.menu.setValue") {
                                isMorePopoverOpen = false
                                editDraftValue = result.value
                                isEditingValue = true
                            }
                        }
                        Divider().padding(.vertical, 2)
                        popoverMenuButton("Close (Esc)", icon: .x, identifier: "debug.dataTip.close") {
                            isMorePopoverOpen = false
                            controller.dismissHoverDataTip()
                        }
                    }
                    .padding(6)
                    .frame(width: 176)
                }
                .help("More actions")
                .accessibilityLabel("More DataTip actions")
                .accessibilityIdentifier("debug.dataTip.more")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(MinkPalette.bar.color.opacity(0.6))
    }

    @ViewBuilder
    private var moreMenuItems: some View {
        DebugObjectIDMenuItems(
            limitation: controller.objectIDLimitation,
            variablesReference: result.variablesReference
        )
        if let rootVisualizerKind {
            Button(rootVisualizerKind.actionLabel) {
                controller.openVisualizer(
                    expression: result.expression,
                    value: result.value,
                    typeName: result.typeName,
                    variablesReference: result.variablesReference,
                    hasChildren: result.hasChildren
                )
            }
            Divider()
        }
        Button("Add Watch") { controller.addWatch(result.expression) }
        Button("QuickWatch…") { controller.openQuickWatch(expression: result.expression) }
        Button(controller.hexadecimalDisplay ? "✓ Hexadecimal Display" : "Hexadecimal Display") {
            controller.hexadecimalDisplay.toggle()
        }
        Divider()
        Button("Copy Value") { copyText(result.value, label: "value") }
        Button("Copy Expression") { copyText(result.expression, label: "expr") }
        if let anchor {
            Button("Pin to Source") {
                controller.pinDataTip(
                    filePath: anchor.filePath,
                    line: anchor.line,
                    expression: result.expression
                )
            }
        }
        if canEditRoot {
            Divider()
            Button("Set Value…") {
                editDraftValue = result.value
                isEditingValue = true
            }
        }
    }

    private var expandedHeader: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 6)
            Text("Hold ⌃ to peek")
                .font(MinkTypography.font(size: 10, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.popoverTextSecondary.color.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(MinkPalette.rail.color.opacity(0.7))
    }

    private var searchBar: some View {
        HStack(spacing: 5) {
            MinkIcon(.search, size: 11, tint: MinkPalette.popoverTextSecondary.color)
                .accessibilityHidden(true)
            TextField("Filter members…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                .accessibilityLabel("Filter DataTip members")
                .accessibilityIdentifier("debug.dataTip.search")
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    MinkIcon(.x, size: 10, tint: MinkPalette.popoverTextSecondary.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(MinkPalette.popoverEditorSurface.color)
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
                    .onExitCommand { isEditingValue = false }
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
                } else if let children = filteredChildren {
                    if children.isEmpty {
                        Text(searchQuery.isEmpty ? "No inspectable members" : "No members match \"\(searchQuery)\"")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                            .padding(8)
                    } else {
                        DebugCompactVariableRowsView(
                            controller: controller,
                            nodes: children,
                            parentReference: result.variablesReference,
                            ancestors: [result.variablesReference],
                            ancestorIdentities: [
                                DebugVariableAncestorIdentity(typeName: result.typeName, value: result.value)
                            ],
                            depth: 0,
                            allowInlineEdit: true,
                            accessibilityPrefix: "debug.dataTip.var",
                            pinAnchor: anchor,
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
        .frame(maxHeight: 240)
    }

    private func compactIconButton(
        id: String,
        icon: MinkIconName,
        tint: Color = MinkPalette.popoverTextSecondary.color,
        helpText: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkIcon(
                icon,
                size: 11.5,
                tint: hoveredAction == id ? MinkPalette.popoverTextPrimary.color : tint
            )
            .frame(width: 20, height: 20)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(hoveredAction == id ? MinkPalette.hoverHighlightFill.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredAction = $0 ? id : (hoveredAction == id ? nil : hoveredAction) }
        .help(helpText)
        .accessibilityLabel(helpText)
        .accessibilityIdentifier(identifier)
    }

    private func popoverMenuButton(
        _ title: String,
        icon: MinkIconName,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                MinkIcon(icon, size: 12, tint: MinkPalette.popoverTextSecondary.color)
                Text(title)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func expandRoot() {
        guard canExpandRoot, !isExpanded else { return }
        isExpanded = true
        controller.expandVariable(
            reference: result.variablesReference,
            ancestors: []
        )
    }

    private func toggleRootExpansion() {
        guard canExpandRoot else { return }
        if isExpanded {
            isExpanded = false
            controller.collapseVariable(reference: result.variablesReference)
        } else {
            expandRoot()
        }
    }

    private func commitRootValueEdit() {
        controller.setVariableValue(
            parentReference: 0,
            name: result.expression,
            value: editDraftValue
        ) {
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
