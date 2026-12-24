import AppKit
import MinkDesignSystem
import MinkLsp
import SwiftUI

/// Renders the gutter quick-action lightbulb, the Pencil `Editor / Line actions`
/// two-card quick-fix menu (`g4PKI`/`RnFA4`, `Z1SiOg`/`o5BbO`, `oGBEq`/`zrHvL`),
/// and the Pencil `Editor / Inline Rename` popup (`wTaE3`, `q2ADX`/`GGYXo`).
@MainActor
struct SourceActionsView: View {
    let model: WorkbenchViewModel
    let document: WorkbenchDocument
    let actions: SourceActions

    @State private var panelSize = CGSize.zero

    private static let liveActionSources: Set<String> = [
        "Roslyn", "HTML", "CSS", "TypeScript", "JavaScript", "SQL",
    ]

    private struct Discovery: Equatable {
        let selection: WorkbenchSelection?
        let revision: Int
        let reports: [WorkbenchDiagnostic]
    }

    var body: some View {
        let key = Discovery(
            selection: document.selection,
            revision: document.recoveryRevision,
            reports: (document.fileURL?.path).map { docPath in
                let canonical = DiagnosticTargetIdentity.canonicalPath(docPath)
                return model.issues.filter { issue in
                    Self.liveActionSources.contains(issue.source)
                        && issue.path.map(DiagnosticTargetIdentity.canonicalPath) == canonical
                }
            } ?? []
        )
        let activeRenameRange: NSRange? = {
            if case .rename = actions.panel { return actions.activeSymbolRange }
            return nil
        }()
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if actions.showsPanel {
                    let anchor = anchorRect ?? CGRect(x: 8, y: 8, width: 0, height: 0)
                    let gap: CGFloat = isRename ? 8 : 6
                    let below = anchor.maxY + gap
                    let y = below + panelSize.height <= proxy.size.height - 8
                        ? below
                        : anchor.minY - panelSize.height - gap
                    let preferredX = isMenu
                        ? max(8, gutterRightEdge + 4)
                        : (isRename ? anchor.minX - 7 : anchor.minX)
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { actions.dismiss() }
                    SourceActionsPanel(model: model, actions: actions, available: proxy.size)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
                        .offset(
                            x: max(8, min(preferredX, proxy.size.width - panelSize.width - 8)),
                            y: max(8, min(y, proxy.size.height - panelSize.height - 8))
                        )
                }

                // Pencil `Show quick actions`: Lucide lightbulb in MinkPalette.warn,
                // centered in the editor's reserved left margin lane so it never
                // collides with column-1 source code.
                if !isRename, (!actions.items.isEmpty || isMenu), let lineRect = caretRect,
                   lineRect.midY >= 0, lineRect.midY < proxy.size.height {
                    let scale = model.editorSession(for: document.id).scale
                    let iconSize = min(22, max(13, ceil(15 * scale)))
                    let laneCenter = gutterRightEdge + ceil(12 * scale)
                    Button {
                        if isMenu {
                            actions.dismiss()
                        } else {
                            model.performSourceCommand(.quickActions)
                        }
                    } label: {
                        MinkIcon(.lightbulb, size: iconSize, tint: MinkPalette.warn.color)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Quick Actions")
                    .accessibilityIdentifier("editor.quickActions.lightbulb")
                    .help("Quick Actions (⌘↩)")
                    .position(x: laneCenter, y: max(11, lineRect.midY))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .onAppear {
            model.editorSession(for: document.id).textView.setRenameHighlightRange(activeRenameRange)
        }
        .onChange(of: activeRenameRange) { _, newRange in
            model.editorSession(for: document.id).textView.setRenameHighlightRange(newRange)
        }
        .task(id: key) {
            actions.contextChanged(in: model)
            guard actions.panel == nil else { return }
            actions.dismiss()
            guard !key.reports.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            actions.discover(in: model)
        }
        .onDisappear {
            model.editorSession(for: document.id).textView.setRenameHighlightRange(nil)
            actions.dismiss()
        }
    }

    private var isMenu: Bool {
        if case .menu = actions.panel { return true }
        return false
    }

    private var isRename: Bool {
        if case .rename = actions.panel { return true }
        return false
    }

    private var gutterRightEdge: CGFloat {
        model.editorSession(for: document.id).textView.enclosingScrollView?.verticalRulerView?.ruleThickness ?? 48
    }

    private var anchorRect: CGRect? {
        if isRename, let symbolRect = symbolHighlightRect {
            return symbolRect
        }
        return caretRect
    }

    private var caretRect: CGRect? {
        let editor = model.editorSession(for: document.id).textView
        return viewportRect(for: editor.selectedRange(), in: editor)
    }

    private var symbolHighlightRect: CGRect? {
        guard let range = actions.activeSymbolRange, range.length > 0 else { return nil }
        let editor = model.editorSession(for: document.id).textView
        return viewportRect(for: range, in: editor)
    }

    private func viewportRect(for range: NSRange, in editor: NSTextView) -> CGRect? {
        guard let window = editor.window, let scroll = editor.enclosingScrollView else { return nil }
        let length = (editor.string as NSString).length
        let clamped = NSRange(
            location: min(max(0, range.location), length),
            length: min(max(0, range.length), max(0, length - min(max(0, range.location), length)))
        )
        let screen = editor.firstRect(forCharacterRange: clamped, actualRange: nil)
        let windowRect = window.convertFromScreen(screen)
        var local = scroll.convert(windowRect, from: nil)
        if !scroll.isFlipped { local.origin.y = scroll.bounds.height - local.maxY }
        return local
    }
}

// MARK: - Panel container

struct SourceActionsPanel: View {
    let model: WorkbenchViewModel
    let actions: SourceActions
    let available: CGSize

    @State private var query = ""
    @State private var selected = 0
    @State private var submenuPath: [String] = []
    @State private var renameText = ""
    @FocusState private var filterFocused: Bool

    private static let minActionsCardWidth: CGFloat = 244
    private static let maxActionsCardWidth: CGFloat = 380
    private static let minPreviewCardWidth: CGFloat = 320
    private static let maxPreviewCardWidth: CGFloat = 480
    private static let cardGap: CGFloat = 4
    private static let renameWidth: CGFloat = 312
    private static let cardCornerRadius: CGFloat = 6

    var body: some View {
        switch actions.panel {
        case .menu:
            lineActionsMenu
        case let .rename(placeholder, scope):
            inlineRenameCard(placeholder: placeholder, scope: scope)
        case .loading(let message):
            loadingCard(message)
        case .message(let message):
            messageCard(message)
        case .applying, nil:
            EmptyView()
        }
    }

    // MARK: - Pencil `Editor / Line actions` (`q6Dul`, 244 + 4 + 320) & `Quick actions` (`MyGgn`/`EC1X8`)

    private var lineActionsMenu: some View {
        let entries = SourceActions.menuEntries(from: actions.items, path: submenuPath, query: query)
        let safeIndex = entries.indices.contains(selected) ? selected : 0
        let activeEntry = entries.indices.contains(safeIndex) ? entries[safeIndex] : nil
        let previewAction: QuickAction? = {
            guard case let .action(action, _) = activeEntry, !SourceActions.isBuiltIn(action) else { return nil }
            return action
        }()
        let maxListHeight = max(26, min(220, available.height - 120))
        let contentHeight = estimatedRowsHeight(entries)
        let isScrollable = contentHeight > maxListHeight
        let desiredLeft = preferredActionsWidth(for: entries, isScrollable: isScrollable)
        let desiredRight = previewAction.map { preferredPreviewWidth(for: $0) } ?? 0
        let sideBySide = previewAction != nil
            && available.width >= desiredLeft + Self.cardGap + Self.minPreviewCardWidth + 16
        let leftWidth: CGFloat = {
            if previewAction == nil {
                return max(200, min(desiredLeft, available.width - 16))
            }
            if sideBySide {
                let maxLeft = max(Self.minActionsCardWidth, available.width - Self.cardGap - Self.minPreviewCardWidth - 16)
                return min(desiredLeft, maxLeft)
            }
            return max(200, min(desiredLeft, available.width - 16))
        }()
        let rightWidth: CGFloat = {
            guard previewAction != nil else { return 0 }
            if sideBySide {
                let remaining = max(Self.minPreviewCardWidth, available.width - leftWidth - Self.cardGap - 16)
                return min(desiredRight, remaining)
            }
            return max(200, min(desiredRight, available.width - 16))
        }()

        let layout = sideBySide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Self.cardGap))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Self.cardGap))

        return layout {
            actionsListCard(
                entries: entries,
                selectedIndex: safeIndex,
                width: leftWidth,
                maxListHeight: maxListHeight,
                contentHeight: contentHeight,
                isScrollable: isScrollable
            )
            if let previewAction {
                selectedFixPreviewCard(action: previewAction, width: rightWidth)
            }
        }
        .onChange(of: actions.items) { _, _ in
            submenuPath = []
            selected = 0
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("editor.quickActions.popover")
    }

    private func preferredActionsWidth(for entries: [SourceActions.MenuEntry], isScrollable: Bool) -> CGFloat {
        let font = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
        let widestTitle = entries.reduce(CGFloat(0)) { current, entry in
            let title: String
            switch entry {
            case .back(let text), .submenu(let text, _, _), .action(_, let text):
                title = text
            }
            return max(current, ceil(MinkTypography.measuredTextWidth(title, font: font)))
        }
        // Horizontal budget: 4+5 leading + 14 icon + 7 gap + text + 4 gap + 13 chevron + 5+4 trailing = 56 pt
        let chrome: CGFloat = 56 + (isScrollable ? 14 : 0)
        return min(Self.maxActionsCardWidth, max(Self.minActionsCardWidth, widestTitle + chrome))
    }

    private func preferredPreviewWidth(for action: QuickAction) -> CGFloat {
        let uiFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
        let monoFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .monospaced)
        var widest: CGFloat = 0
        if let issue = actions.diagnostic {
            widest = max(widest, ceil(MinkTypography.measuredTextWidth(issue.message, font: uiFont)) + 20)
        }
        if let sample = actions.sample, sample.action == action {
            if let before = sample.before {
                widest = max(widest, ceil(MinkTypography.measuredTextWidth(before, font: monoFont)) + 44)
            }
            if let after = sample.after {
                widest = max(widest, ceil(MinkTypography.measuredTextWidth(after, font: monoFont)) + 44)
            }
        }
        return min(Self.maxPreviewCardWidth, max(Self.minPreviewCardWidth, widest))
    }

    private func activateEntry(_ entry: SourceActions.MenuEntry) {
        switch entry {
        case .back:
            if !submenuPath.isEmpty {
                submenuPath.removeLast()
                selected = 0
            }
        case let .submenu(_, nextPath, _):
            submenuPath = nextPath
            selected = 1
        case let .action(action, _):
            actions.choose(action, in: model)
        }
    }

    private func actionsListCard(
        entries: [SourceActions.MenuEntry],
        selectedIndex: Int,
        width: CGFloat,
        maxListHeight: CGFloat,
        contentHeight: CGFloat,
        isScrollable: Bool
    ) -> some View {
        let listHeight = min(maxListHeight, max(26, contentHeight))

        return VStack(alignment: .leading, spacing: 0) {
            if entries.isEmpty {
                Text("No matching actions")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical, showsIndicators: isScrollable) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                                if index > 0 && startsNewGroup(previous: entries[index - 1], current: entry) {
                                    Rectangle()
                                        .fill(MinkPalette.line.color)
                                        .frame(height: 1)
                                        .padding(.horizontal, 2)
                                        .padding(.vertical, 2)
                                }
                                entryRow(entry, index: index, isSelected: index == selectedIndex)
                                    .id(index)
                            }
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, isScrollable ? 14 : 4)
                        .padding(.top, 4)
                        .padding(.bottom, 1)
                    }
                    .frame(height: listHeight + 5)
                    .onChange(of: selectedIndex) { _, idx in reader.scrollTo(idx) }
                }
            }

            // Pencil `Action group divider`: 1 pt line inset 6 pt.
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .padding(.horizontal, 6)

            // Pencil filter footer: height 27 pt, 10 pt horizontal padding, `Type to filter actions` + `⌘↩`.
            HStack(spacing: 6) {
                TextField(
                    "",
                    text: $query,
                    prompt: Text("Type to filter actions")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                )
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .focused($filterFocused)
                .onAppear { filterFocused = true }
                .onChange(of: query) { _, _ in selected = 0 }
                .onSubmit {
                    if entries.indices.contains(selectedIndex) {
                        activateEntry(entries[selectedIndex])
                    }
                }
                .onKeyPress(.downArrow) {
                    guard !entries.isEmpty else { return .handled }
                    selected = min(entries.count - 1, selectedIndex + 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard !entries.isEmpty else { return .handled }
                    selected = max(0, selectedIndex - 1)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    guard query.isEmpty,
                          entries.indices.contains(selectedIndex),
                          case .submenu = entries[selectedIndex] else {
                        return .ignored
                    }
                    activateEntry(entries[selectedIndex])
                    return .handled
                }
                .onKeyPress(.leftArrow) {
                    guard query.isEmpty, !submenuPath.isEmpty else { return .ignored }
                    submenuPath.removeLast()
                    selected = 0
                    return .handled
                }
                .onKeyPress(.escape) {
                    if !submenuPath.isEmpty {
                        submenuPath.removeLast()
                        selected = 0
                    } else {
                        actions.dismiss()
                    }
                    return .handled
                }

                Text("⌘↩")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 27)
        }
        .frame(width: width, alignment: .topLeading)
        .background(
            MinkPalette.rail.color,
            in: RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
    }

    private func entryRow(_ entry: SourceActions.MenuEntry, index: Int, isSelected: Bool) -> some View {
        let presentation = entryPresentation(entry, index: index, isSelected: isSelected)
        return Button {
            activateEntry(entry)
        } label: {
            HStack(spacing: 0) {
                MinkIcon(
                    presentation.iconName,
                    size: presentation.iconSize,
                    appliesBakedRotation: false,
                    tint: presentation.iconTint
                )
                .frame(width: 14, height: 14)
                .padding(.trailing, 7)

                Text(presentation.title)
                    .font(MinkTypography.font(size: 12, weight: presentation.weight, family: .ui))
                    .foregroundStyle(presentation.textColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if presentation.showsChevron {
                    MinkIcon(
                        .chevronRight,
                        size: 13,
                        tint: isSelected ? MinkPalette.ink.color : MinkPalette.sub.color
                    )
                    .frame(width: 13, height: 13)
                    .padding(.leading, 4)
                }
            }
            .padding(.leading, 5)
            .padding(.trailing, 5)
            .frame(height: 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? MinkPalette.selection.color : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(presentation.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            if hovering { selected = index }
        }
    }

    private struct EntryPresentation {
        let title: String
        let iconName: MinkIconName
        let iconSize: CGFloat
        let iconTint: Color
        let weight: MinkTypography.Weight
        let textColor: Color
        let showsChevron: Bool
    }

    private func entryPresentation(
        _ entry: SourceActions.MenuEntry,
        index: Int,
        isSelected: Bool
    ) -> EntryPresentation {
        switch entry {
        case .back(let title):
            return EntryPresentation(
                title: title,
                iconName: .chevronLeft,
                iconSize: 13,
                iconTint: MinkPalette.sub.color,
                weight: .medium,
                textColor: MinkPalette.sub.color,
                showsChevron: false
            )
        case let .submenu(title, _, _):
            let icon = submenuIcon(for: title)
            return EntryPresentation(
                title: title,
                iconName: icon.name,
                iconSize: icon.size,
                iconTint: icon.tint,
                weight: isSelected ? .medium : .regular,
                textColor: MinkPalette.ink.color,
                showsChevron: true
            )
        case let .action(action, displayTitle):
            let icon = actionIcon(for: action, isPrimary: index == 0 && submenuPath.isEmpty)
            let hasPreviewCard = !SourceActions.isBuiltIn(action)
            let showsChevron = (isSelected && hasPreviewCard) || Self.isSecondarySubmenuAction(action)
            return EntryPresentation(
                title: displayTitle,
                iconName: icon.name,
                iconSize: icon.size,
                iconTint: icon.tint,
                weight: isSelected ? .medium : .regular,
                textColor: MinkPalette.ink.color,
                showsChevron: showsChevron
            )
        }
    }

    private func selectedFixPreviewCard(action: QuickAction, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header: Severity icon + code + diagnostic message (or action kind)
            VStack(alignment: .leading, spacing: 4) {
                if let issue = actions.diagnostic, !Self.isSourceAction(action) {
                    let severity = WorkbenchDiagnosticSeverity(rawValue: issue.severity) ?? .info
                    HStack(spacing: 6) {
                        MinkIcon(
                            severityIcon(severity),
                            size: 14,
                            tint: severityColor(severity)
                        )
                        .frame(width: 14, height: 14)
                        Text("\(severity.displayName)  \(issue.code)")
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .foregroundStyle(severityColor(severity))
                            .lineLimit(1)
                    }
                    Text(issue.message)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 6) {
                        let icon = actionIcon(for: action, isPrimary: true)
                        MinkIcon(icon.name, size: 14, appliesBakedRotation: false, tint: icon.tint)
                            .frame(width: 14, height: 14)
                        Text(Self.actionKindLabel(action))
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                            .lineLimit(1)
                    }
                    Text(action.title)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 7)
            .frame(minHeight: 49, alignment: .topLeading)

            // Pencil `Header divider`
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)

            // Pencil `Preview surface`: cornerRadius 4, fill canvas (#202329 / #F9FAFB), minHeight 40
            VStack(alignment: .leading, spacing: 3) {
                if let sample = actions.sample, sample.action == action {
                    if let before = sample.before {
                        diffLine(symbol: "\u{2212}", text: before, color: MinkPalette.fail.color)
                    }
                    if let after = sample.after {
                        diffLine(symbol: "+", text: after, color: MinkPalette.pass.color)
                    }
                    if sample.before == nil && sample.after == nil {
                        Text("Applies workspace update")
                            .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                    }
                } else {
                    Text("Preparing preview…")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(
                MinkPalette.canvas.color,
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
            .padding(.horizontal, 5)
            .padding(.top, 2)
            .padding(.bottom, 3)

            // Pencil `Preview divider`
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)

            // Footer: direct apply link + Source location (`Order.cs:34`)
            HStack(spacing: 8) {
                Button {
                    actions.choose(action, in: model)
                } label: {
                    Text("Apply action")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                if let file = model.activeDocument {
                    Text("\(file.fileName):\(file.cursorLine)")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .frame(width: width, alignment: .topLeading)
        .background(
            MinkPalette.rail.color,
            in: RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
        .task(id: action) { await actions.inspect(action) }
    }

    private func diffLine(symbol: String, text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(symbol)
                .font(MinkTypography.font(size: 12, weight: .semibold, family: .monospaced))
                .foregroundStyle(color)
                .frame(width: 12, alignment: .leading)
            Text(text)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    // MARK: - Pencil `Editor / Inline Rename` (`wTaE3`, 312 pt)

    private func inlineRenameCard(placeholder: String, scope: String) -> some View {
        let width = max(220, min(Self.renameWidth, available.width - 16))
        let canSubmit = !renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 5) {
            // Header (`kPZZG`, height 16): pencil icon + "Rename Symbol" | scope
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    MinkIcon(.pencil, size: 13, tint: MinkPalette.link.color)
                        .frame(width: 13, height: 13)
                    Text("Rename Symbol")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(scope)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 16)

            // Input (`SyNBj`, height 29, cornerRadius 4, fill canvas, stroke link 1 pt)
            InlineRenameTextField(
                text: $renameText,
                initialText: placeholder,
                onSubmit: {
                    if !renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        actions.rename(to: renameText, in: model)
                    }
                },
                onCancel: { actions.dismiss() }
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7)
            .frame(height: 29, alignment: .center)
            .background(
                MinkPalette.canvas.color,
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(MinkPalette.link.color, lineWidth: 1)
            }

            // Hints (`L0nidY`): `Enter  Rename` | `Esc  Cancel`
            HStack {
                Button {
                    if canSubmit { actions.rename(to: renameText, in: model) }
                } label: {
                    Text("Enter  Rename")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .accessibilityLabel("Rename")

                Spacer(minLength: 8)

                Button {
                    actions.dismiss()
                } label: {
                    Text("Esc  Cancel")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
            }
        }
        .padding(8)
        .frame(width: width, alignment: .topLeading)
        .background(
            MinkPalette.rail.color,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.19), radius: 9, y: 5)
        .onAppear { renameText = placeholder }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("editor.inlineRename.popover")
    }

    // MARK: - Loading & status feedback cards (matched to NavigationFeedbackView)

    private func loadingCard(_ message: String) -> some View {
        HStack(spacing: 8) {
            MinkIcon(.loaderCircle, size: 14, tint: MinkPalette.sub.color)
                .frame(width: 14, height: 14)
            Text(message)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(
            MinkPalette.rail.color,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
    }

    private func messageCard(_ message: String) -> some View {
        let width = max(240, min(420, available.width - 16))
        return HStack(spacing: 10) {
            MinkIcon(.info, size: 16, tint: MinkPalette.link.color)
                .frame(width: 16, height: 16)
            Text(message)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                actions.dismiss()
            } label: {
                MinkIcon(.x, size: 15, tint: MinkPalette.sub.color)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.leading, 13)
        .padding(.trailing, 8)
        .padding(.vertical, 12)
        .frame(width: width, alignment: .leading)
        .background(
            MinkPalette.rail.color,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
    }

    // MARK: - Helpers

    private func entryGroup(_ entry: SourceActions.MenuEntry) -> Int {
        switch entry {
        case .back:
            return 0
        case .submenu(let title, _, _):
            let lower = title.lowercased()
            if lower.contains("suppress") || lower.contains("configure") || lower.contains("refactor") {
                return 2
            }
            return 1
        case .action(let action, _):
            if action.payload == SourceActions.BuiltInPayload.rename
                || action.payload == SourceActions.BuiltInPayload.findReferences {
                return 1
            }
            if action.payload == SourceActions.BuiltInPayload.goToDefinition {
                return 2
            }
            return Self.isSecondarySubmenuAction(action) ? 2 : 1
        }
    }

    static func isSourceAction(_ action: QuickAction) -> Bool {
        action.description == "source" || action.description.hasPrefix("source.")
    }

    static func isSecondarySubmenuAction(_ action: QuickAction) -> Bool {
        if action.description == "refactor"
            || action.description.hasPrefix("refactor.")
            || isSourceAction(action) {
            return true
        }
        let lower = action.title.lowercased()
        return lower.hasPrefix("refactor")
            || lower.hasPrefix("configure")
            || lower.hasPrefix("suppress")
            || lower.hasPrefix("show error")
            || lower.hasPrefix("show warning")
            || lower.contains("error details")
            || lower.contains("configure rule")
    }

    private func startsNewGroup(
        previous: SourceActions.MenuEntry,
        current: SourceActions.MenuEntry
    ) -> Bool {
        entryGroup(previous) != entryGroup(current)
    }

    private func estimatedRowsHeight(_ entries: [SourceActions.MenuEntry]) -> CGFloat {
        guard !entries.isEmpty else { return 26 }
        var dividers = 0
        for idx in 1..<entries.count where startsNewGroup(previous: entries[idx - 1], current: entries[idx]) {
            dividers += 1
        }
        return CGFloat(entries.count) * 22 + CGFloat(dividers) * 5
    }

    private func submenuIcon(for title: String) -> (name: MinkIconName, size: CGFloat, tint: Color) {
        let lower = title.lowercased()
        if lower.contains("refactor") || lower.contains("extract") {
            return (.wandSparkles, 14, MinkPalette.sub.color)
        }
        if lower.contains("suppress") || lower.contains("configure") || lower.contains("rule") {
            return (.search, 13, MinkPalette.sub.color)
        }
        return (.lightbulb, 14, MinkPalette.sub.color)
    }

    static func actionKindLabel(_ action: QuickAction) -> String {
        let kind = action.description
        if kind == "quickfix" || kind.hasPrefix("quickfix.") {
            return "Quick fix"
        }
        if kind == "refactor" || kind.hasPrefix("refactor.") {
            return "Refactoring"
        }
        if isSourceAction(action) {
            return "Source action"
        }
        if kind.isEmpty {
            return "Action"
        }
        return kind
    }

    private func severityIcon(_ severity: WorkbenchDiagnosticSeverity) -> MinkIconName {
        switch severity {
        case .error: return .circleX
        case .warning: return .triangleAlert
        case .info: return .info
        }
    }

    private func severityColor(_ severity: WorkbenchDiagnosticSeverity) -> Color {
        switch severity {
        case .error: return MinkPalette.fail.color
        case .warning: return MinkPalette.warn.color
        case .info: return MinkPalette.link.color
        }
    }

    private func actionIcon(for action: QuickAction, isPrimary: Bool) -> (name: MinkIconName, size: CGFloat, tint: Color) {
        switch action.payload {
        case SourceActions.BuiltInPayload.rename:
            return (.pencil, 14, MinkPalette.link.color)
        case SourceActions.BuiltInPayload.findReferences:
            return (.search, 14, MinkPalette.sub.color)
        case SourceActions.BuiltInPayload.goToDefinition:
            return (.fileCode, 14, MinkPalette.sub.color)
        default:
            break
        }
        if isPrimary && !action.description.hasPrefix("refactor") && !Self.isSourceAction(action) {
            return (.lightbulb, 14, MinkPalette.warn.color)
        }
        if Self.isSourceAction(action) {
            return (.wandSparkles, 14, isPrimary ? MinkPalette.warn.color : MinkPalette.sub.color)
        }
        let lower = action.title.lowercased()
        if action.description == "refactor" || lower.hasPrefix("refactor") || lower.hasPrefix("extract") || lower.hasPrefix("inline") {
            return (.wandSparkles, 14, MinkPalette.sub.color)
        }
        if lower.contains("null") {
            return (.shieldCheck, 14, MinkPalette.sub.color)
        }
        if lower.contains("file") || lower.contains("document") || lower.contains("solution") {
            return (.files, 14, MinkPalette.sub.color)
        }
        if lower.contains("configure") || lower.contains("suppress") || lower.contains("details") || lower.contains("rule") {
            return (.search, 13, MinkPalette.sub.color)
        }
        if lower.contains("generate") || lower.contains("create") || lower.contains("method") || lower.contains("property") {
            return (.squareFunction, 14, MinkPalette.sub.color)
        }
        return (.lightbulb, 14, MinkPalette.sub.color)
    }
}

// MARK: - Borderless select-all NSTextField for Inline Rename

private struct InlineRenameTextField: NSViewRepresentable {
    @Binding var text: String
    let initialText: String
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = MinkTypography.nsFont(size: 13, weight: .regular, family: .monospaced)
        field.textColor = MinkPalette.ink.dynamicNSColor
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.stringValue = initialText
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Rename Symbol")
        field.setAccessibilityIdentifier("editor.inlineRename.field")
        DispatchQueue.main.async {
            guard let window = field.window else { return }
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil, !text.isEmpty, field.stringValue != text {
            field.stringValue = text
        }
        field.textColor = MinkPalette.ink.dynamicNSColor
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineRenameTextField

        init(_ parent: InlineRenameTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}
