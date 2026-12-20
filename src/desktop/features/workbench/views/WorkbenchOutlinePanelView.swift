import AppKit
import MinkDesignSystem
import SwiftUI

/// Document Outline inspector (Pencil YE5RE, board 36).
@MainActor
public struct WorkbenchOutlinePanelView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let isWindowActive: Bool
    public let usesLiveLayout: Bool
    public let style: WorkbenchTreeRowStyle
    public let rowHeight: CGFloat
    /// Optional text scale override; nil resolves the app environment scale
    /// plus SwiftUI's dynamic type size.
    public let textScale: CGFloat?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale
    @Environment(\.workbenchFocus) private var keyboardRegion
    @State private var collapsedIDs: Set<String> = []
    @State private var followsCaret = true
    @State private var pinnedID: String?
    @State private var query = ""
    @State private var hiddenKinds: Set<DocumentOutlineEntry.Kind> = []

    public init(
        viewModel: WorkbenchViewModel,
        isWindowActive: Bool = true,
        usesLiveLayout: Bool = false,
        style: WorkbenchTreeRowStyle = .legacy,
        rowHeight: CGFloat = 25,
        textScale: CGFloat? = nil,
        collapsedIDs: Set<String> = []
    ) {
        self.viewModel = viewModel
        self.isWindowActive = isWindowActive
        self.usesLiveLayout = usesLiveLayout
        self.style = style
        self.rowHeight = rowHeight
        self.textScale = textScale
        _collapsedIDs = State(initialValue: collapsedIDs)
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    public var body: some View {
        let scale = resolvedTextScale
        let document = viewModel.activeDocument
        let effectiveLanguage = document.map { viewModel.effectiveLanguage(for: $0) }
        let outline = viewModel.outline()
        let path = outline.path(at: document?.cursorLine ?? 0, column: document?.cursorColumn ?? 0)
        let selected = followsCaret ? path.last?.id : pinnedID
        let rows = outline.visibleRows(collapsedIDs: collapsedIDs, query: query, hiddenKinds: hiddenKinds)

        VStack(spacing: 0) {
            header(outline: outline, selected: selected, scale: scale)
            MinkPalette.line.color.frame(height: 1)
            if let message = Self.emptyMessage(
                for: document,
                outline: outline,
                effectiveLanguage: effectiveLanguage
            ) {
                emptyState(message: message).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                emptyState(message: "No matching symbols.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                WorkbenchOutlineRowView(
                                    row: row, isSelected: selected == row.id,
                                    isWindowActive: isWindowActive, scale: scale,
                                    onSelect: { select(row.entry) },
                                    onToggle: {
                                        if collapsedIDs.remove(row.id) == nil {
                                            collapsedIDs.insert(row.id)
                                            if path.contains(where: { $0.id == row.id }) {
                                                select(row.entry)
                                            }
                                        }
                                    }
                                )
                                .frame(height: ceil(rowHeight * scale))
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selected, initial: true) { _, id in
                        guard followsCaret, let id else { return }
                        collapsedIDs.subtract(path.dropLast().map(\.id))
                        reader.scrollTo(id)
                    }
                }
            }
            filter(fileName: document?.fileName, scale: scale)
        }
        .background(MinkPalette.bar.color)
        .onChange(of: viewModel.activeDocumentId) {
            collapsedIDs.removeAll()
            pinnedID = nil
            query = ""
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Document Outline")
        .accessibilityIdentifier("workbench.outline.panel")
    }

    private func select(_ entry: DocumentOutlineEntry) {
        pinnedID = entry.id
        keyboardRegion?.wrappedValue = .editor
        viewModel.selectOutlineEntry(entry)
    }

    private func header(outline: DocumentOutline, selected: String?, scale: CGFloat) -> some View {
        HStack(spacing: 0) {
            WorkbenchPencilCrispText(
                "Document Outline",
                font: MinkTypography.nsFont(size: 14 * scale, weight: .semibold, family: .ui),
                color: MinkPalette.ink.color
            )
                .fixedSize(horizontal: false, vertical: true)
                .offset(y: -1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("workbench.outline.title")
            Spacer(minLength: 0)
            Button {
                pinnedID = selected
                followsCaret.toggle()
            } label: {
                tool(.locateFixed, active: followsCaret)
            }
            .accessibilityLabel("Follow caret")
            .accessibilityValue(followsCaret ? "On" : "Off")
            .help("Follow caret")
            .accessibilityIdentifier("workbench.outline.follow")

            Button {
                collapsedIDs = Set(outline.visibleRows().filter(\.hasChildren).map(\.id))
            } label: {
                tool(.chevronsDownUp)
            }
            .accessibilityLabel("Collapse all")
            .help("Collapse all")
            .accessibilityIdentifier("workbench.outline.collapse")

            Menu {
                ForEach(DocumentOutlineEntry.Kind.allCases, id: \.self) { kind in
                    Toggle(kind == .enumType ? "Enum" : kind.rawValue.capitalized, isOn: Binding(
                        get: { !hiddenKinds.contains(kind) },
                        set: { visible in
                            if visible { hiddenKinds.remove(kind) } else { hiddenKinds.insert(kind) }
                            collapsedIDs.removeAll()
                        }
                    ))
                }
            } label: {
                Color.clear
            }
            .frame(width: 31, height: 28)
            .overlay { tool(.eye, active: !hiddenKinds.isEmpty).allowsHitTesting(false) }
            .clipped()
            .accessibilityLabel("Filter symbol kinds")
            .help("Filter symbol kinds")
            .accessibilityIdentifier("workbench.outline.kinds")

            Menu {
                Button("Expand all") { collapsedIDs.removeAll() }
                Button("Clear filters") {
                    hiddenKinds.removeAll()
                    query = ""
                }
            } label: {
                Color.clear
            }
            .frame(width: 31, height: 28)
            .overlay { tool(.ellipsis, size: 17).allowsHitTesting(false) }
            .clipped()
            .accessibilityLabel("More options")
            .help("More options")
            .accessibilityIdentifier("workbench.outline.more")

            Button { viewModel.toggleInspector() } label: { tool(.x, size: 15) }
                .accessibilityLabel("Hide Outline")
                .help("Hide Outline")
                .accessibilityIdentifier("workbench.outline.close")
        }
        .buttonStyle(.plain)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: ceil(38 * scale))
    }

    private func tool(_ icon: MinkIconName, size: CGFloat = 16, active: Bool = false) -> some View {
        MinkIcon(icon, size: size, appliesBakedRotation: false, tint: active ? MinkPalette.link.color : MinkPalette.sub.color)
            .offset(x: size == 16 ? -1 : 0)
            .frame(width: 31, height: 28)
            .contentShape(Rectangle())
    }

    private func filter(fileName: String?, scale: CGFloat) -> some View {
        let prompt = fileName.map { "Filter symbols in " + $0 } ?? "Filter symbols"
        return HStack(spacing: 8) {
            MinkIcon(.search, size: 14, tint: MinkPalette.sub.color)
            TextField("", text: $query)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .overlay(alignment: .leading) {
                    if query.isEmpty {
                        WorkbenchPencilCrispText(prompt,
                            font: MinkTypography.nsFont(size: 12 * scale, weight: .regular, family: .ui),
                            color: MinkPalette.sub.color, accessibilityHidden: true)
                            .offset(y: -1)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(Text(prompt))
                .accessibilityIdentifier("workbench.outline.filter")
                .onChange(of: query) { collapsedIDs.removeAll() }
        }
        .padding(.horizontal, 9)
        .frame(height: ceil(28 * scale))
        .background(MinkPalette.canvas.color, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 11)
    }

    private func emptyState(message: String) -> some View {
        VStack(spacing: 8) {
            MinkIcon(
                .lucideListTree,
                size: 22,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.sub.color
            )
            Text(message)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(message))
        .accessibilityIdentifier("workbench.outline.empty")
    }

    private static func emptyMessage(
        for document: WorkbenchDocument?,
        outline: DocumentOutline,
        effectiveLanguage: DocumentLanguage? = nil
    ) -> String? {
        guard let document else {
            return "Open a document to see its outline."
        }
        let language = effectiveLanguage ?? document.documentLanguage
        if language == .plainText,
           let plugin = document.documentLanguage.languagePlugin,
           plugin.ownsLocalSyntaxFeatures {
            return "Outline is unavailable while the \(plugin.displayName) plugin is off. Enable it in Extensions."
        }
        guard DocumentOutline.supports(language) else {
            return "Outline isn’t available for \(language.displayName) documents."
        }
        if outline.isEmpty {
            return "No symbols found in this document."
        }
        return nil
    }
}

private struct WorkbenchOutlineRowView: View {
    let row: DocumentOutlineRow
    let isSelected: Bool
    let isWindowActive: Bool
    let scale: CGFloat
    let onSelect: () -> Void
    let onToggle: () -> Void
    @State private var hovered = false

    private var entry: DocumentOutlineEntry { row.entry }

    private var icon: MinkIcon {
        switch entry.kind {
        case .namespace, .module:
            MinkIcon(.braces, size: 15, tint: MinkPalette.method.color)
        case .type where entry.signature.isRecord:
            MinkIcon(.boxes, size: 16, tint: MinkPalette.type.color)
        case .type, .interface, .enumType:
            MinkIcon(.shapes, size: 16, tint: MinkPalette.method.color)
        case .method, .constructor:
            MinkIcon(.box, size: 14, tint: MinkPalette.flow.color)
        default:
            MinkIcon(.wrench, size: 14, tint: MinkPalette.link.color)
        }
    }

    private func label(_ text: String, size: CGFloat = 12, weight: MinkTypography.Weight = .regular,
                       color: Color = MinkPalette.ink.color, mono: Bool = false) -> some View {
        WorkbenchPencilCrispText(
            text, font: MinkTypography.nsFont(size: size * scale, weight: weight, family: mono ? .monospaced : .ui),
            color: color, horizontalAlignment: mono ? .trailing : .leading, accessibilityHidden: true
        )
        .fixedSize(horizontal: true, vertical: true)
    }

    private var signature: some View {
        let bold = isSelected || entry.kind.isContainer
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                label(entry.name, size: 13, weight: bold ? .semibold : .medium)
                if let parameters = entry.signature.parameters {
                    if parameters.isEmpty {
                        label("()")
                    } else {
                        label("(")
                        ForEach(parameters.indices, id: \.self) { index in
                            let parameter = parameters[index]
                            label(parameter.type, color: MinkPalette.link.color)
                            label(" " + parameter.name + (index == parameters.count - 1 ? ")" : ", "))
                        }
                    }
                }
                if let type = entry.signature.type {
                    label(": " + type, color: MinkPalette.sub.color).padding(.leading, 4)
                }
            }
            WorkbenchPencilCrispText(
                entry.breadcrumbTitle,
                font: MinkTypography.nsFont(size: 13 * scale, weight: bold ? .semibold : .medium, family: .ui),
                color: MinkPalette.ink.color, accessibilityHidden: true
            )
        }
    }

    var body: some View {
        let indent = CGFloat(row.depth) * 16
        HStack(spacing: 0) {
            if row.hasChildren {
                Button(action: onToggle) {
                    MinkIcon(row.isExpanded ? .chevronDown : .chevronRight, size: 12, tint: MinkPalette.sub.color)
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel((row.isExpanded ? "Collapse " : "Expand ") + entry.name)
                .accessibilityIdentifier("workbench.outline.toggle.\(entry.id)")
            } else {
                Color.clear.frame(width: 20)
            }
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    icon
                    signature
                    Spacer(minLength: 0)
                    label(String(entry.line), size: 11, color: MinkPalette.sub.color, mono: true)
                        .offset(y: -0.5)
                        .layoutPriority(2)
                }
                .font(MinkTypography.font(size: 12 * scale, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(entry.signature.isPrivate ? "Private " : "")\(entry.kind.rawValue) \(entry.breadcrumbTitle), line \(entry.line), level \(row.depth + 1)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("workbench.outline.row.\(entry.id)")
        }
        .buttonStyle(.plain)
        // The 25 pt row centers even-sized glyphs on half points.
        .environment(\.displayScale, 2)
        .padding(.leading, indent)
        .padding(.trailing, 9)
        .background(alignment: .leading) {
            if row.depth > 0 && !isSelected {
                MinkPalette.line.color.frame(width: 1)
                    .padding(.bottom, row.endsBranch || entry.kind.isContainer ? 12 : 0).offset(x: indent - 6)
            }
        }
        .overlay(alignment: .leading) {
            if entry.signature.isPrivate && !row.hasChildren {
                MinkIcon(.lockKeyhole, size: 11, tint: MinkPalette.method.color).offset(x: indent + 5)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected
                    ? (isWindowActive ? MinkPalette.selection.color : WorkbenchColors.inactiveSelectionFill)
                    : (hovered ? MinkPalette.hoverHighlightFill.color : .clear))
        }
        .onHover { hovered = $0 }
        .clipped()
    }
}
