import AppKit
import MinkDesignSystem
import MinkLsp
import SwiftUI

@MainActor
struct SourceActionsView: View {
    let model: WorkbenchViewModel
    let document: WorkbenchDocument
    let actions: SourceActions

    private struct Discovery: Equatable {
        let selection: WorkbenchSelection?
        let revision: Int
        let reports: [WorkbenchDiagnostic]
    }

    var body: some View {
        let key = Discovery(selection: document.selection, revision: document.recoveryRevision,
                            reports: model.issues.filter { $0.source == "Roslyn" && $0.path == document.fileURL?.path })
        GeometryReader { proxy in
            if !actions.items.isEmpty, let y = cuePosition, y >= 0, y < proxy.size.height {
                Button { model.performSourceCommand(.quickActions) } label: {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(MinkPalette.warn.color)
                        .frame(width: 22, height: 22)
                        .background(MinkPalette.canvas.color, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quick Actions")
                .help("Quick Actions (⌥Return)")
                .position(x: 12, y: max(11, y))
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
        .sheet(isPresented: Binding(get: { actions.panel != nil }, set: { if !$0 { actions.dismiss() } })) {
            SourceActionsPanel(model: model, actions: actions)
        }
    }

    private var cuePosition: CGFloat? {
        let editor = model.editorSession(for: document.id).textView
        guard let window = editor.window, let scroll = editor.enclosingScrollView else { return nil }
        let rect = window.convertFromScreen(editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil))
        let local = scroll.convert(rect, from: nil)
        return scroll.isFlipped ? local.midY : scroll.bounds.height - local.midY
    }
}

private struct SourceActionsPanel: View {
    let model: WorkbenchViewModel
    let actions: SourceActions
    @State private var query = ""
    @State private var selected = 0
    @State private var name = ""
    @State private var file = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch actions.panel {
            case .loading(let message):
                HStack { ProgressView().controlSize(.small); Text(message) }
            case .message(let message):
                Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            case .menu:
                menu
            case .rename(let placeholder):
                Text("Rename Symbol").font(.headline)
                TextField("New name", text: $name)
                    .focused($focused)
                    .onAppear { name = placeholder; focused = true }
            case .review(let title, let changes):
                Text(title).font(.headline).lineLimit(2)
                review(changes)
            case nil: EmptyView()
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
        .padding(20)
        .frame(minWidth: 410, idealWidth: isReview ? 820 : 440, maxWidth: isReview ? .infinity : 480)
        .foregroundStyle(MinkPalette.ink.color)
        .background(MinkPalette.popoverSurface.color)
    }

    private var isReview: Bool {
        if case .review = actions.panel { return true }
        return false
    }

    private var closeTitle: String {
        if case .message = actions.panel { return "Close" }
        return "Cancel"
    }

    private var menu: some View {
        let matches = SourceActions.filtered(actions.items, query: query)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Quick Actions").font(.headline)
            TextField("Filter actions", text: $query)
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
            if matches.isEmpty {
                Text("No matching actions").foregroundStyle(MinkPalette.sub.color)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(matches.indices, id: \.self) { index in
                                Button { actions.choose(matches[index], in: model) } label: {
                                    Text(matches[index].title)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(7).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .background(selected == index ? MinkPalette.selection.color : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .accessibilityAddTraits(selected == index ? .isSelected : [])
                            }
                        }
                    }
                    .frame(height: min(250, CGFloat(matches.count) * 36))
                    .onChange(of: selected) { reader.scrollTo(selected) }
                }
                if matches.indices.contains(selected) {
                    Text(description(of: matches[selected])).font(.callout).foregroundStyle(MinkPalette.sub.color)
                }
            }
        }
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
            .frame(minWidth: 540, idealWidth: 780, minHeight: 260, idealHeight: 400)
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
