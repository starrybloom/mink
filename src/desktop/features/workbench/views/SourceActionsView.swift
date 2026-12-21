import AppKit
import MinkDesignSystem
import MinkLsp
import SwiftUI

@MainActor
struct SourceActionsView: View {
    let model: WorkbenchViewModel
    let document: WorkbenchDocument
    let actions: SourceActions

    @State private var panelSize = CGSize.zero

    private struct Discovery: Equatable {
        let selection: WorkbenchSelection?
        let revision: Int
        let reports: [WorkbenchDiagnostic]
    }

    var body: some View {
        let key = Discovery(selection: document.selection, revision: document.recoveryRevision,
                            reports: model.issues.filter { $0.source == "Roslyn" && $0.path == document.fileURL?.path })
        GeometryReader { proxy in
            if actions.showsPanel {
                let anchor = caret ?? CGRect(x: 8, y: 8, width: 0, height: 0)
                let below = anchor.maxY + 4
                let y = below + panelSize.height <= proxy.size.height - 8 ? below : anchor.minY - panelSize.height - 4
                Color.clear.contentShape(Rectangle()).onTapGesture { actions.dismiss() }
                SourceActionsPanel(model: model, actions: actions, available: proxy.size)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
                    .offset(x: max(8, min(anchor.minX, proxy.size.width - panelSize.width - 8)),
                            y: max(8, min(y, proxy.size.height - panelSize.height - 8)))
            } else if !actions.items.isEmpty, let y = caret?.midY, y >= 0, y < proxy.size.height {
                Button { model.performSourceCommand(.quickActions) } label: {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(MinkPalette.warn.color)
                        .frame(width: 22, height: 22)
                        .background(MinkPalette.canvas.color, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quick Actions")
                .help("Quick Actions (⌥Return)")
                .position(x: (model.editorSession(for: document.id).textView.enclosingScrollView?.verticalRulerView?.ruleThickness ?? 48) + 8, y: max(11, y))
            }
        }
        .task(id: key) {
            actions.contextChanged(in: model)
            guard actions.panel == nil else { return }
            actions.dismiss()
            guard !key.reports.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            actions.discover(in: model)
        }
        .onDisappear { actions.dismiss() }
    }

    private var caret: CGRect? {
        let editor = model.editorSession(for: document.id).textView
        guard let window = editor.window, let scroll = editor.enclosingScrollView else { return nil }
        let rect = window.convertFromScreen(editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil))
        var local = scroll.convert(rect, from: nil)
        if !scroll.isFlipped { local.origin.y = scroll.bounds.height - local.maxY }
        return local
    }
}

private struct SourceActionsPanel: View {
    let model: WorkbenchViewModel
    let actions: SourceActions
    let available: CGSize
    @State private var query = ""
    @State private var selected = 0
    @State private var name = ""
    @State private var file = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch actions.panel {
            case .loading(let message):
                HStack { ProgressView().controlSize(.small); Text(message) }
            case .message(let message):
                Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            case .menu:
                menu
            case .rename(let placeholder):
                TextField("New name", text: $name)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("Rename Symbol")
                    .focused($focused)
                    .onAppear { name = placeholder; focused = true }
            case .review(let title, let changes):
                Text(title).font(.headline).lineLimit(2)
                review(changes)
            case .formatting, nil: EmptyView()
            }
            HStack {
                if case .review = actions.panel {
                    Text("Changes stay unsaved. Undo in each file.")
                        .font(.callout).foregroundStyle(MinkPalette.sub.color)
                }
                Spacer()
                Button(closeTitle) { actions.dismiss() }.keyboardShortcut(.cancelAction)
                switch actions.panel {
                case .rename:
                    Button("Preview") { actions.rename(to: name, in: model) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                case .review:
                    Button("Apply Changes") { actions.apply(in: model) }.keyboardShortcut(.defaultAction)
                default: EmptyView()
                }
            }
        }
        .controlSize(.small)
        .padding(10)
        .frame(width: max(1, min(panelWidth, available.width - 16)))
        .foregroundStyle(MinkPalette.ink.color)
        .background(MinkPalette.popoverSurface.color, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(MinkPalette.line.color) }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }

    private var panelWidth: CGFloat {
        switch actions.panel {
        case .menu: 600
        case .review: 660
        case .rename: 270
        default: 350
        }
    }

    private var closeTitle: String {
        if case .message = actions.panel { return "Close" }
        return "Cancel"
    }

    private var menu: some View {
        let matches = SourceActions.filtered(actions.items, query: query)
        let action = matches.indices.contains(selected) ? matches[selected] : nil
        let layout = available.width >= 560 ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 6))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                if matches.isEmpty {
                    Text("No matching actions").foregroundStyle(MinkPalette.sub.color)
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(matches.indices, id: \.self) { index in
                                    Button { actions.choose(matches[index], in: model) } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: matches[index].description == "refactor" ? "wand.and.stars" : "lightbulb")
                                            Text(matches[index].title).lineLimit(1)
                                            Spacer(minLength: 0)
                                            if selected == index { Image(systemName: "chevron.right") }
                                        }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(5).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(description(of: matches[index]))
                                    .accessibilityHint(description(of: matches[index]))
                                    .onHover { if $0 { selected = index } }
                                    .background(selected == index ? MinkPalette.selection.color : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .accessibilityAddTraits(selected == index ? .isSelected : [])
                                }
                            }
                        }
                        .frame(height: max(36, min(220, available.height - 170, CGFloat(matches.count) * 28)))
                        .onChange(of: selected) { reader.scrollTo(selected) }
                    }
                }
                Divider()
                TextField("Type to filter actions", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onChange(of: query) { selected = 0 }
                    .onSubmit {
                        if matches.indices.contains(selected) { actions.choose(matches[selected], in: model) }
                    }
                    .onKeyPress(.downArrow) {
                        selected = max(0, min(matches.count - 1, selected + 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
            }
            if let action {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if let issue = actions.diagnostic {
                        let severity = WorkbenchDiagnosticSeverity(rawValue: issue.severity) ?? .info
                        Text("\(severity.displayName)  \(issue.code)").bold()
                            .foregroundStyle(Color(nsColor: severity.markerUnderlineColor))
                        Text(issue.message).lineLimit(3)
                    } else {
                        Text(description(of: action)).lineLimit(2)
                    }
                    if let sample = actions.sample, sample.action == action {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("−  " + sample.before).foregroundStyle(MinkPalette.fail.color)
                            Text("+  " + sample.after).foregroundStyle(MinkPalette.pass.color)
                        }
                        .lineLimit(1).font(.system(.callout, design: .monospaced))
                        .padding(5).frame(maxWidth: .infinity, alignment: .leading)
                        .background(MinkPalette.canvas.color, in: RoundedRectangle(cornerRadius: 4))
                    }
                    HStack {
                        Button("Preview changes…") { actions.choose(action, in: model) }.buttonStyle(.link)
                        Spacer()
                        if let file = model.activeDocument {
                            Text("\(file.fileName):\(file.cursorLine)").lineLimit(1).foregroundStyle(MinkPalette.sub.color)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: action) { await actions.inspect(action) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func description(of action: QuickAction) -> String {
        switch action.description {
        case "quickfix": "Quick fix · Review the proposed changes before applying."
        case "refactor": "Refactoring · Review the affected symbols and files."
        case "": action.title
        default: action.description
        }
    }

    private func review(_ changes: [ReviewChange]) -> some View {
        let change = changes[file]
        return VStack(alignment: .leading, spacing: 10) {
            Picker("File (\(changes.count))", selection: $file) {
                ForEach(changes.indices, id: \.self) { index in
                    Text(URL(string: changes[index].uri)?.path ?? changes[index].uri).tag(index)
                }
            }
            HStack(spacing: 1) {
                ReviewSource(title: "Before", text: change.before, other: change.after, tint: MinkPalette.fail.dynamicNSColor)
                ReviewSource(title: "After", text: change.after, other: change.before, tint: MinkPalette.pass.dynamicNSColor)
            }
            .id(change.uri)
            .frame(height: max(60, min(260, available.height - 150)))
            .background(MinkPalette.line.color)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

private struct ReviewSource: View {
    let title: String
    let text: String
    let other: String
    let tint: NSColor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.subheadline.bold()).padding(8)
            ReviewText(text: text, other: other, tint: tint)
                .accessibilityLabel(title)
        }
        .background(MinkPalette.canvas.color)
    }
}

private struct ReviewText: NSViewRepresentable {
    let text: String
    let other: String
    let tint: NSColor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isEditable = false
        editor.font = MinkTypography.nsFont(for: .source)
        editor.textColor = MinkPalette.ink.dynamicNSColor
        editor.backgroundColor = MinkPalette.canvas.dynamicNSColor
        editor.textContainerInset = NSSize(width: 6, height: 8)
        editor.string = text
        if let range = DocumentEditorText.reviewReplacement(from: text, to: other)?.range {
            if range.length > 0 {
                editor.layoutManager?.addTemporaryAttribute(.backgroundColor, value: tint.withAlphaComponent(0.18),
                                                             forCharacterRange: range)
            }
            editor.scrollRangeToVisible(NSRange(location: range.location, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
