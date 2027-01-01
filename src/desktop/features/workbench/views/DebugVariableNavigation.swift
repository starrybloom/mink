import AppKit
import MinkDesignSystem
import SwiftUI

@MainActor @Observable
final class DebugVariableNavigation {
    var query = "" { didSet { if query != oldValue { reset() } } }
    var depth = 3 { didSet { if depth != oldValue { reset() } } }
    var selected: String?
    var scrollTarget: String?

    func selectByClick(_ id: String) {
        scrollTarget = nil
        selected = id
        focusGrid += 1
    }

    var matches: [String] = []
    var searching = false
    var completed = false
    var limitMessage: String?
    var focusSearch = 0
    var focusGrid = 0
    var step = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func reset() {
        task?.cancel()
        task = nil
        matches = []
        scrollTarget = nil
        selected = nil
        searching = false
        completed = false
        limitMessage = nil
    }

    func cancelSearch() {
        task?.cancel()
        task = nil
        matches = []
        scrollTarget = nil
        selected = nil
        searching = false
        completed = false
        limitMessage = nil
    }

    func expansionsChanged(from old: [UInt64: [DebugVariableNode]], to new: [UInt64: [DebugVariableNode]]) {
        guard completed || searching else { return }
        if old.contains(where: { new[$0.key] != $0.value }) { reset() }
    }

    func submit(roots: [DebugVariableNode], controller: DebugController, backwards: Bool = false) {
        guard !searching, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if completed {
            advance(backwards: backwards)
            return
        }
        searching = true
        limitMessage = nil
        task = Task { await find(roots: roots, controller: controller, backwards: backwards) }
    }

    func find(roots: [DebugVariableNode], controller: DebugController, backwards: Bool) async {
        limitMessage = nil
        let outcome = await controller.searchVariablesWithOutcome(
            roots,
            query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            depth: depth
        )
        guard !Task.isCancelled else { return }
        searching = false
        guard let outcome else { return }
        matches = outcome.matches
        limitMessage = outcome.limitMessage
        completed = true
        selected = backwards ? matches.last : matches.first
        scrollTarget = selected
    }

    func advance(backwards: Bool) {
        guard !matches.isEmpty else { return }
        let current = matches.firstIndex(of: selected ?? "") ?? (backwards ? 0 : -1)
        selected = matches[(current + (backwards ? -1 : 1) + matches.count) % matches.count]
        scrollTarget = selected
    }
}

struct DebugVariableSearchBar: View {
    @Bindable var navigation: DebugVariableNavigation
    let controller: DebugController
    let roots: [DebugVariableNode]
    let prefix: String
    let title: String
    @FocusState private var focused: Bool
    @State private var keyMonitor: Any?

    private func monitorKeys(_ active: Bool) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        guard active else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window = NSApp.keyWindow, weak navigation] event in
            guard let navigation, event.window?.isKeyWindow == true, window == nil || window === event.window,
                  event.keyCode == 99,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            navigation.step += event.modifierFlags.contains(.shift) ? -1 : 1
            return nil
        }
    }

    private func submit(_ backwards: Bool) {
        navigation.submit(roots: roots, controller: controller, backwards: backwards)
    }

    private var field: some View {
        HStack(spacing: 3) {
            MinkIcon(.search, size: 11, tint: MinkPalette.muted.color).accessibilityHidden(true)
            TextField("Search \(title)…", text: $navigation.query)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.ink.color)
                .focused($focused)
                .onSubmit { submit(NSEvent.modifierFlags.contains(.shift)) }
                .onExitCommand { navigation.query = "" }
                .frame(minWidth: 48, idealWidth: 124, maxWidth: 200)
                .accessibilityIdentifier("\(prefix).filter")
            if navigation.searching {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MinkPalette.accent.color)
                Button("Cancel") { navigation.cancelSearch() }
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.link.color)
                    .accessibilityLabel("Cancel search")
                    .accessibilityIdentifier("\(prefix).searchCancel")
            } else if navigation.completed {
                let index = navigation.matches.firstIndex(of: navigation.selected ?? "")
                Text("\(index.map { $0 + 1 } ?? 0)/\(navigation.matches.count)")
                    .monospacedDigit()
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize()
            }
            if !navigation.query.isEmpty {
                Button { navigation.query = "" } label: {
                    MinkIcon(.x, size: 10, tint: MinkPalette.sub.color)
                }
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("\(prefix).searchClear")
            }
        }
        .padding(.horizontal, 5).frame(height: 20)
        .background(MinkPalette.controlFace.color, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(focused ? MinkPalette.accent.color : MinkPalette.controlBorder.color))
    }

    private var arrows: some View {
        ForEach([true, false], id: \.self) { backwards in
            Button { submit(backwards) } label: {
                MinkIcon(backwards ? .chevronUp : .chevronDown, size: 11, tint: MinkPalette.sub.color)
                    .frame(width: 16, height: 20)
            }
            .disabled(navigation.query.isEmpty || navigation.searching)
            .help(backwards ? "Previous match (Shift+F3)" : "Next match (F3)")
            .accessibilityLabel(backwards ? "Previous match" : "Next match")
        }
    }

    private var depthMenu: some View {
        Menu {
            Picker("Search depth", selection: $navigation.depth) {
                ForEach(1...10, id: \.self) { Text("\($0)").tag($0) }
            }.pickerStyle(.inline)
        } label: {
            Text("Depth \(navigation.depth)")
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize()
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Search depth (1 searches top-level variables only)")
    }

    private var controls: some View {
        HStack(spacing: 4) {
            field
            arrows
            depthMenu
            if let limitMessage = navigation.limitMessage {
                Text(limitMessage)
                    .font(MinkTypography.font(size: 10.5, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.warn.color)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("\(prefix).searchLimit")
            }
        }
        .font(.system(size: 11)).buttonStyle(.plain)
        .onChange(of: navigation.focusSearch) { _, _ in focused = true }
        .onChange(of: navigation.step) { old, new in submit(new < old) }
    }

    private var contextualControls: some View {
        controls
        .onChange(of: roots) { _, _ in navigation.reset() }
        .onChange(of: controller.activeSessionID) { _, _ in navigation.reset() }
        .onChange(of: controller.activeSession?.stopGeneration) { _, _ in navigation.reset() }
        .onChange(of: controller.activeSession?.stage) { _, _ in navigation.reset() }
    }

    var body: some View {
        contextualControls
        .onChange(of: controller.selectedFrameID) { _, _ in navigation.reset() }
        .onChange(of: controller.expandedVariableChildren) { old, new in navigation.expansionsChanged(from: old, to: new) }
        .onChange(of: controller.isHistoricalMode) { _, _ in navigation.reset() }
        .onChange(of: controller.hexadecimalDisplay) { _, _ in navigation.reset() }
        .onChange(of: focused) { _, active in monitorKeys(active) }
        .onDisappear {
            monitorKeys(false)
            navigation.reset()
        }
    }
}
