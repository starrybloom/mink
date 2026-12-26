import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Visualizer Models & Pure Helpers (Visual Studio Text/JSON/XML & IEnumerable Visualizers)

public enum DebugVisualizerKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case textJsonXml
    case collectionTable

    public var title: String {
        switch self {
        case .textJsonXml: return "Text Visualizer"
        case .collectionTable: return "IEnumerable Visualizer"
        }
    }

    public var actionLabel: String {
        switch self {
        case .textJsonXml: return "View Text / JSON…"
        case .collectionTable: return "Inspect Collection…"
        }
    }
}

public struct DebugVisualizerRequest: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: DebugVisualizerKind
    public let expression: String
    public let value: String
    public let typeName: String
    public let variablesReference: UInt64
    public let hasChildren: Bool

    public init(
        id: String = UUID().uuidString,
        kind: DebugVisualizerKind,
        expression: String,
        value: String,
        typeName: String,
        variablesReference: UInt64 = 0,
        hasChildren: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.expression = expression
        self.value = value
        self.typeName = typeName
        self.variablesReference = variablesReference
        self.hasChildren = hasChildren
    }
}

public enum DebugTextVisualizerMode: String, Sendable, Equatable, CaseIterable, Identifiable {
    case text
    case json
    case xml

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .text: return "Text"
        case .json: return "JSON"
        case .xml: return "XML"
        }
    }
}

public struct DebugCollectionTableRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let index: Int
    public let cells: [String: String]
    public let rawValue: String
    public let typeName: String
    public let variablesReference: UInt64

    public init(
        id: String,
        index: Int,
        cells: [String: String],
        rawValue: String,
        typeName: String,
        variablesReference: UInt64
    ) {
        self.id = id
        self.index = index
        self.cells = cells
        self.rawValue = rawValue
        self.typeName = typeName
        self.variablesReference = variablesReference
    }
}

public struct DebugCollectionTableModel: Sendable, Equatable {
    public let columns: [String]
    public let rows: [DebugCollectionTableRow]

    public init(columns: [String], rows: [DebugCollectionTableRow]) {
        self.columns = columns
        self.rows = rows
    }

    public func filteredAndSorted(
        query: String,
        sortColumn: String?,
        ascending: Bool
    ) -> [DebugCollectionTableRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = trimmed.isEmpty
            ? rows
            : rows.filter { row in
                row.rawValue.localizedCaseInsensitiveContains(trimmed)
                    || row.cells.values.contains { $0.localizedCaseInsensitiveContains(trimmed) }
            }
        guard let sortColumn else { return result }
        result.sort { lhs, rhs in
            if sortColumn == "#" {
                return ascending ? lhs.index < rhs.index : lhs.index > rhs.index
            }
            let a = lhs.cells[sortColumn] ?? ""
            let b = rhs.cells[sortColumn] ?? ""
            if let numA = Double(a), let numB = Double(b), numA != numB {
                return ascending ? numA < numB : numA > numB
            }
            let cmp = a.localizedStandardCompare(b)
            if cmp == .orderedSame {
                return lhs.index < rhs.index
            }
            return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
        }
        return result
    }

    public func exportCSV(rows overrideRows: [DebugCollectionTableRow]? = nil) -> String {
        let targetRows = overrideRows ?? rows
        func escape(_ cell: String) -> String {
            if cell.contains(",") || cell.contains("\"") || cell.contains("\n") || cell.contains("\r") {
                return "\"\(cell.replacingOccurrences(of: "\"", with: "\"\""))\""
            }
            return cell
        }
        var lines: [String] = [columns.map(escape).joined(separator: ",")]
        for row in targetRows {
            let line = columns.map { col in
                col == "#" ? String(row.index) : (row.cells[col] ?? "")
            }.map(escape).joined(separator: ",")
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    public func exportJSON(rows overrideRows: [DebugCollectionTableRow]? = nil) -> String {
        let targetRows = overrideRows ?? rows
        let objects: [[String: String]] = targetRows.map { row in
            var dict: [String: String] = ["#": String(row.index)]
            for col in columns where col != "#" {
                dict[col] = row.cells[col] ?? ""
            }
            return dict
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: objects,
            options: [.prettyPrinted, .sortedKeys]
        ),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return string
    }
}

public enum DebugVisualizerSupport {
    private static let collectionTokens = [
        "List<", "Dictionary<", "HashSet<", "SortedSet<", "SortedDictionary<",
        "Queue<", "Stack<", "LinkedList<", "ReadOnlyCollection<",
        "ObservableCollection<", "ConcurrentDictionary<", "ConcurrentBag<",
        "ImmutableList<", "ImmutableArray<", "IEnumerable<", "ICollection<",
        "IList<", "IReadOnlyList<", "IReadOnlyCollection<",
    ]

    /// Classifies whether a variable supports Visual Studio's Text/JSON/XML or
    /// tabular `IEnumerable` Collection Visualizer.
    public static func kind(
        forValue value: String,
        typeName: String,
        variablesReference: UInt64,
        hasChildren: Bool
    ) -> DebugVisualizerKind? {
        let trimmedType = typeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedType == "string" || trimmedType == "System.String" {
            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedValue != "null" && !trimmedValue.isEmpty {
                return .textJsonXml
            }
            return nil
        }
        guard variablesReference != 0 && hasChildren else { return nil }
        if trimmedType.hasSuffix("[]") {
            return .collectionTable
        }
        if collectionTokens.contains(where: { trimmedType.contains($0) }) {
            return .collectionTable
        }
        return nil
    }

    /// Strips outer C# quotes (`"..."` or `@"..."`) and decodes standard escape sequences.
    public static func unescapeCSharpString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@\""), trimmed.hasSuffix("\""), trimmed.count >= 3 {
            let inner = String(trimmed.dropFirst(2).dropLast())
            return inner.replacingOccurrences(of: "\"\"", with: "\"")
        }
        guard trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 else {
            return raw
        }
        let inner = Array(trimmed.dropFirst().dropLast())
        var out = String()
        out.reserveCapacity(inner.count)
        var i = 0
        while i < inner.count {
            let ch = inner[i]
            if ch == "\\" && i + 1 < inner.count {
                let next = inner[i + 1]
                switch next {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "0": out.append("\0")
                case "'": out.append("'")
                case "u" where i + 5 < inner.count:
                    let hex = String(inner[(i + 2)...(i + 5)])
                    if let scalarVal = UInt32(hex, radix: 16), let scalar = UnicodeScalar(scalarVal) {
                        out.unicodeScalars.append(scalar)
                        i += 6
                        continue
                    } else {
                        out.append(ch)
                        out.append(next)
                    }
                default:
                    out.append(ch)
                    out.append(next)
                }
                i += 2
            } else {
                out.append(ch)
                i += 1
            }
        }
        return out
    }

    /// Returns pretty-printed JSON if `text` is a valid JSON object or array.
    public static func prettyPrintJSON(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) else {
            return nil
        }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys]
              ),
              let output = String(data: pretty, encoding: .utf8) else {
            return nil
        }
        return output
    }

    /// Indents simple XML strings cleanly when `text` starts with `<` and ends with `>`.
    public static func prettyPrintXML(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<"), trimmed.hasSuffix(">") else { return nil }
        guard let doc = try? XMLDocument(xmlString: trimmed, options: [.nodePreserveWhitespace]) else {
            // Fallback lightweight tokenizer indentation for fragments
            return fallbackIndentXML(trimmed)
        }
        let data = doc.xmlData(options: [.nodePrettyPrint])
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fallbackIndentXML(_ trimmed: String) -> String? {
        guard trimmed.contains("</") || trimmed.contains("/>") else { return nil }
        var lines: [String] = []
        var depth = 0
        var cursor = trimmed.startIndex
        while cursor < trimmed.endIndex {
            if let open = trimmed[cursor...].firstIndex(of: "<"),
               let close = trimmed[open...].firstIndex(of: ">") {
                if open > cursor {
                    let textChunk = trimmed[cursor..<open].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !textChunk.isEmpty {
                        lines.append(String(repeating: "  ", count: depth) + textChunk)
                    }
                }
                let tag = String(trimmed[open...close])
                if tag.hasPrefix("</") {
                    depth = max(0, depth - 1)
                    lines.append(String(repeating: "  ", count: depth) + tag)
                } else if tag.hasSuffix("/>") || tag.hasPrefix("<?") || tag.hasPrefix("<!") {
                    lines.append(String(repeating: "  ", count: depth) + tag)
                } else {
                    lines.append(String(repeating: "  ", count: depth) + tag)
                    depth += 1
                }
                cursor = trimmed.index(after: close)
            } else {
                let tail = trimmed[cursor...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    lines.append(String(repeating: "  ", count: depth) + tail)
                }
                break
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    public static func defaultTextMode(for unescapedText: String) -> DebugTextVisualizerMode {
        if prettyPrintJSON(unescapedText) != nil { return .json }
        if prettyPrintXML(unescapedText) != nil { return .xml }
        return .text
    }

    /// Infers table columns and rows for Visual Studio's `IEnumerable` Visualizer
    /// across objects, dictionary entries (`Key` / `Value`), and scalar arrays.
    public static func collectionPages(
        root: UInt64, children: [UInt64: [DebugVariableNode]]
    ) -> (rows: [DebugVariableNode], next: UInt64?, total: Int) {
        var rows: [DebugVariableNode] = []
        var visited = Set<UInt64>()
        var reference = root
        while visited.insert(reference).inserted, let page = children[reference] {
            rows.append(contentsOf: page.filter { $0.name != "Raw View" && !$0.id.hasPrefix("more:") })
            guard let more = page.first(where: { $0.id.hasPrefix("more:") }) else { break }
            reference = more.variablesReference
            if children[reference] == nil {
                let total = more.id.split(separator: ":").last.flatMap { Int($0) }
                return (rows, reference, total ?? rows.count)
            }
        }
        return (rows, nil, rows.count)
    }

    public static func buildCollectionTable(
        elements: [DebugVariableNode],
        childPropertiesByRef: [UInt64: [DebugVariableNode]]
    ) -> DebugCollectionTableModel {
        let filtered = elements.filter { node in
            node.name != "Raw View" && !node.name.hasPrefix("… (")
        }
        var columnOrder: [String] = []
        var seenColumns = Set<String>()
        var rows: [DebugCollectionTableRow] = []

        func registerColumn(_ name: String) {
            if seenColumns.insert(name).inserted {
                columnOrder.append(name)
            }
        }

        for (fallbackIndex, node) in filtered.enumerated() {
            let parsedIndex: Int = {
                if node.name.hasPrefix("["), node.name.hasSuffix("]"),
                   let value = Int(node.name.dropFirst().dropLast()) {
                    return value
                }
                return fallbackIndex
            }()
            var cells: [String: String] = [:]
            if node.variablesReference != 0,
               let props = childPropertiesByRef[node.variablesReference]?.filter({
                   $0.name != "Non-Public members" && $0.name != "Static members" && $0.name != "Raw View"
               }),
               !props.isEmpty {
                for prop in props {
                    registerColumn(prop.name)
                    cells[prop.name] = DebugValueFormatting.conciseDisplayValue(prop.value, typeName: prop.typeName)
                }
            } else {
                registerColumn("Value")
                cells["Value"] = DebugValueFormatting.conciseDisplayValue(node.value, typeName: node.typeName)
                if !node.typeName.isEmpty {
                    registerColumn("Type")
                    cells["Type"] = DebugValueFormatting.conciseTypeName(node.typeName)
                }
            }
            rows.append(
                DebugCollectionTableRow(
                    id: "\(parsedIndex):\(node.id)",
                    index: parsedIndex,
                    cells: cells,
                    rawValue: node.value,
                    typeName: node.typeName,
                    variablesReference: node.variablesReference
                )
            )
        }

        let columns = ["#"] + columnOrder
        return DebugCollectionTableModel(columns: columns, rows: rows)
    }

    public static func countOccurrences(of query: String, in text: String) -> Int {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return 0 }
        var count = 0
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: trimmed, options: .caseInsensitive, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<text.endIndex
        }
        return count
    }
}

// MARK: - Visualizer Sheet View

/// Visual Studio–style modal sheet supporting Text/JSON/XML inspection and
/// sortable, filterable tabular `IEnumerable` collection exploration.
@MainActor
public struct DebugValueVisualizerSheetView: View {
    @Bindable private var controller: DebugController
    public let request: DebugVisualizerRequest

    @State private var textMode: DebugTextVisualizerMode = .text
    @State private var searchQuery = ""
    @State private var wrapText = true
    @State private var copiedLabel: String?
    @State private var sortColumn: String? = "#"
    @State private var sortAscending = true
    @State private var selectedRowID: String?
    @State private var didRequestInitialLoad = false

    public init(controller: DebugController, request: DebugVisualizerRequest) {
        self.controller = controller
        self.request = request
        let unescaped = DebugVisualizerSupport.unescapeCSharpString(request.value)
        _textMode = State(initialValue: DebugVisualizerSupport.defaultTextMode(for: unescaped))
    }

    private var unescapedText: String {
        DebugVisualizerSupport.unescapeCSharpString(request.value)
    }

    private var displayedText: String {
        switch textMode {
        case .text:
            return unescapedText
        case .json:
            return DebugVisualizerSupport.prettyPrintJSON(unescapedText) ?? unescapedText
        case .xml:
            return DebugVisualizerSupport.prettyPrintXML(unescapedText) ?? unescapedText
        }
    }

    private var pages: (rows: [DebugVariableNode], next: UInt64?, total: Int) {
        DebugVisualizerSupport.collectionPages(root: request.variablesReference, children: controller.expandedVariableChildren)
    }

    private var pendingProperties: [UInt64] {
        pages.rows.compactMap { node in
            let ref = node.variablesReference
            return ref != 0 && ref != request.variablesReference && controller.expandedVariableChildren[ref] == nil
                && controller.variableExpansionErrors[ref] == nil ? ref : nil
        }
    }

    private var partial: Bool {
        pages.next != nil || !searchQuery.isEmpty || !pendingProperties.isEmpty
            || pages.rows.contains { controller.variableExpansionErrors[$0.variablesReference] != nil }
    }

    private var tableModel: DebugCollectionTableModel {
        DebugVisualizerSupport.buildCollectionTable(
            elements: pages.rows,
            childPropertiesByRef: controller.expandedVariableChildren
        )
    }

    private var visibleTableRows: [DebugCollectionTableRow] {
        tableModel.filteredAndSorted(
            query: searchQuery,
            sortColumn: sortColumn,
            ascending: sortAscending
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()
            switch request.kind {
            case .textJsonXml:
                textVisualizerBody
            case .collectionTable:
                collectionVisualizerBody
            }
            MinkHairlineDivider()
            footerBar
        }
        .frame(minWidth: 660, idealWidth: 760, minHeight: 420, idealHeight: 500)
        .background(MinkPalette.dialogSurface.color)
        .clipShape(RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
        .onAppear {
            loadCollectionElementsIfNeeded()
        }
        .onChange(of: [controller.expandedVariableChildren.count, controller.variableExpansionErrors.count]) { _, _ in
            loadElementPropertiesIfNeeded()
        }
        .onExitCommand {
            controller.dismissVisualizer()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(request.kind.title) for \(request.expression)")
        .accessibilityIdentifier("debug.visualizer.sheet")
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            MinkIcon(.search, size: 14, tint: MinkPalette.accent.color)
                .accessibilityHidden(true)

            Text(request.kind.title)
                .font(MinkTypography.font(for: .panelTitle))
                .foregroundStyle(MinkPalette.ink.color)

            Text(request.expression)
                .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .monospaced))
                .foregroundStyle(MinkPalette.symbol.color)
                .lineLimit(1)
                .truncationMode(.tail)

            if !request.typeName.isEmpty {
                Text(DebugValueFormatting.conciseTypeName(request.typeName))
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.type.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.controlInactiveFill.color)
                    )
                    .help(request.typeName)
            }

            Spacer(minLength: 8)

            Button {
                controller.dismissVisualizer()
            } label: {
                MinkIcon(.x, size: 14, tint: MinkPalette.sub.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Visualizer (Esc)")
            .accessibilityLabel("Close Visualizer")
            .accessibilityIdentifier("debug.visualizer.close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MinkPalette.bar.color)
    }

    // MARK: - Text / JSON / XML Mode

    private var textVisualizerBody: some View {
        let text = displayedText
        let matches = DebugVisualizerSupport.countOccurrences(of: searchQuery, in: text)
        let lineCount = max(1, text.components(separatedBy: .newlines).count)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Picker("Format", selection: $textMode) {
                    ForEach(DebugTextVisualizerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                .accessibilityIdentifier("debug.visualizer.textMode")

                Toggle("Word Wrap", isOn: $wrapText)
                    .toggleStyle(.checkbox)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)

                Spacer(minLength: 8)

                searchField(placeholder: "Find in value…", badge: searchQuery.isEmpty ? nil : "\(matches) match\(matches == 1 ? "" : "es")")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MinkPalette.rail.color.opacity(0.6))

            MinkHairlineDivider()

            ScrollView(wrapText ? [.vertical] : [.horizontal, .vertical]) {
                Text(text.isEmpty ? "(empty)" : text)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.code.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: wrapText ? .infinity : nil, alignment: .topLeading)
                    .padding(12)
                    .accessibilityIdentifier("debug.visualizer.textContent")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MinkPalette.console.color)

            HStack(spacing: 12) {
                Text("\(text.count) characters · \(lineCount) line\(lineCount == 1 ? "" : "s")")
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.sub.color)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(MinkPalette.rail.color.opacity(0.4))
        }
    }

    // MARK: - Collection Table Mode

    private var collectionVisualizerBody: some View {
        let model = tableModel
        let rows = model.filteredAndSorted(query: searchQuery, sortColumn: sortColumn, ascending: sortAscending)
        let page = pages
        let isLoading = request.variablesReference != 0
            && controller.expandingVariableRefs.contains(request.variablesReference)
            && page.rows.isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(rows.count) of \(page.total) item\(page.total == 1 ? "" : "s")")
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.sub.color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(MinkPalette.controlInactiveFill.color)
                    )
                    .accessibilityIdentifier("debug.visualizer.count")

                if let next = page.next {
                    Button(controller.variableExpansionErrors[next] == nil ? "Load more" : "Retry loading") {
                        controller.expandVariable(reference: next, ancestors: [request.variablesReference])
                    }
                    .controlSize(.small)
                    .disabled(controller.expandingVariableRefs.contains(next))
                    .accessibilityIdentifier("debug.visualizer.more")
                }
                if !pendingProperties.isEmpty {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading properties")
                }

                Spacer(minLength: 8)

                searchField(placeholder: "Filter items…", badge: nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MinkPalette.rail.color.opacity(0.6))

            MinkHairlineDivider()

            if isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading collection items…")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.rows.isEmpty {
                VStack(spacing: 6) {
                    MinkIcon(.layers, size: 20, tint: MinkPalette.muted.color)
                    Text(controller.variableExpansionErrors[request.variablesReference] ?? "Collection is empty")
                        .font(MinkTypography.font(for: .control))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Sortable header row
                        HStack(spacing: 0) {
                            ForEach(model.columns, id: \.self) { column in
                                let isSorted = sortColumn == column
                                Button {
                                    if isSorted {
                                        sortAscending.toggle()
                                    } else {
                                        sortColumn = column
                                        sortAscending = true
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(column)
                                            .font(MinkTypography.font(for: .sectionHeader))
                                            .foregroundStyle(isSorted ? MinkPalette.link.color : MinkPalette.sub.color)
                                            .lineLimit(1)
                                        if isSorted {
                                            MinkIcon(
                                                sortAscending ? .chevronUp : .chevronDown,
                                                size: 9.5,
                                                tint: MinkPalette.link.color
                                            )
                                        }
                                        Spacer(minLength: 2)
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(width: column == "#" ? 52 : 168, height: 26, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .overlay(alignment: .trailing) {
                                    Rectangle()
                                        .fill(MinkPalette.line.color)
                                        .frame(width: 1, height: 14)
                                }
                            }
                        }
                        .background(MinkPalette.bar.color)

                        MinkHairlineDivider()

                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                let isSelected = selectedRowID == row.id
                                HStack(spacing: 0) {
                                    ForEach(model.columns, id: \.self) { column in
                                        let cellText = column == "#" ? String(row.index) : (row.cells[column] ?? "")
                                        Text(cellText)
                                            .font(MinkTypography.font(size: 12, weight: column == "#" ? .medium : .regular, family: .monospaced))
                                            .foregroundStyle(
                                                isSelected
                                                    ? MinkPalette.onSelected.color
                                                    : (column == "#" ? MinkPalette.sub.color : MinkPalette.code.color)
                                            )
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .padding(.horizontal, 8)
                                            .frame(width: column == "#" ? 52 : 168, height: 25, alignment: .leading)
                                            .help(cellText)
                                    }
                                }
                                .background(
                                    isSelected
                                        ? MinkPalette.selection.color
                                        : (row.index.isMultiple(of: 2) ? Color.clear : MinkPalette.rail.color.opacity(0.32))
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedRowID = row.id
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(MinkPalette.canvas.color)
                .accessibilityIdentifier("debug.visualizer.table")

                if let selected = rows.first(where: { $0.id == selectedRowID }) {
                    MinkHairlineDivider()
                    HStack(spacing: 8) {
                        Text("[\(selected.index)]")
                            .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .monospaced))
                            .foregroundStyle(MinkPalette.symbol.color)
                        Text(selected.rawValue)
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                            .foregroundStyle(MinkPalette.code.color)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(MinkPalette.bar.color.opacity(0.8))
                }
            }
        }
    }

    private func searchField(placeholder: String, badge: String?) -> some View {
        HStack(spacing: 5) {
            MinkIcon(.search, size: 11.5, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)
            TextField(placeholder, text: $searchQuery)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.ink.color)
                .accessibilityIdentifier("debug.visualizer.search")
            if let badge {
                Text(badge)
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.sub.color)
            }
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    MinkIcon(.x, size: 10, tint: MinkPalette.sub.color)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .frame(width: 240, height: 24)
        .background(
            RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                .fill(MinkPalette.filterFieldBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
        )
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            switch request.kind {
            case .textJsonXml:
                Button(copiedLabel == "raw" ? "Copied Raw" : "Copy Raw") {
                    DebugCompactVariableTreeHelpers.copyToPasteboard(unescapedText)
                    copiedLabel = "raw"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(copiedLabel == "fmt" ? "Copied Formatted" : "Copy Formatted") {
                    DebugCompactVariableTreeHelpers.copyToPasteboard(displayedText)
                    copiedLabel = "fmt"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .collectionTable:
                let subset = partial
                let empty = pages.rows.isEmpty
                Button(copiedLabel == "csv" ? "Copied CSV" : (subset ? "Copy visible CSV" : "Copy CSV")) {
                    DebugCompactVariableTreeHelpers.copyToPasteboard(tableModel.exportCSV(rows: visibleTableRows))
                    copiedLabel = "csv"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(empty)

                Button(copiedLabel == "json" ? "Copied JSON" : (subset ? "Copy visible JSON" : "Copy JSON")) {
                    DebugCompactVariableTreeHelpers.copyToPasteboard(tableModel.exportJSON(rows: visibleTableRows))
                    copiedLabel = "json"
                }
                .disabled(empty)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Spacer(minLength: 8)

            Button("Close") {
                controller.dismissVisualizer()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("debug.visualizer.closeButton")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MinkPalette.bar.color)
    }

    private func loadCollectionElementsIfNeeded() {
        guard request.kind == .collectionTable,
              request.variablesReference != 0,
              !didRequestInitialLoad else { return }
        didRequestInitialLoad = true
        if controller.expandedVariableChildren[request.variablesReference] == nil {
            controller.expandVariable(
                reference: request.variablesReference,
                ancestors: []
            )
        } else {
            loadElementPropertiesIfNeeded()
        }
    }

    private func loadElementPropertiesIfNeeded() {
        guard request.kind == .collectionTable else { return }
        // Keep only a small batch in flight even when a page has many complex objects.
        let pending = pendingProperties
        let available = 4 - pending.filter { controller.expandingVariableRefs.contains($0) }.count
        guard available > 0 else { return }
        for ref in pending.lazy.filter({ !controller.expandingVariableRefs.contains($0) }).prefix(available) {
            controller.expandVariable(reference: ref, ancestors: [request.variablesReference])
        }
    }
}
