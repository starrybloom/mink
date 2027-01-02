import Foundation
import MinkDesignSystem
import SwiftUI

/// Pure formatting and gating helpers for the Debug Console & Immediate Window (#824).
public enum DebugConsoleSupport {
    public static let timestampColumnWidth: CGFloat = 88

    public static let allCategories: [DebugConsoleCategory] = [
        .stdout,
        .stderr,
        .debugWrite,
        .module,
        .pause,
        .exception,
        .hotReload,
        .replInput,
        .replOutput,
        .replError,
    ]

    /// Deterministic `HH:mm:ss.SSS` timestamp formatting independent of local timezone.
    public static func formatTimestamp(milliseconds: UInt64) -> String {
        let totalSeconds = milliseconds / 1_000
        let ms = milliseconds % 1_000
        let seconds = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = (totalSeconds / 3_600) % 24
        return String(
            format: "%02llu:%02llu:%02llu.%03llu",
            locale: Locale(identifier: "en_US_POSIX"),
            hours,
            minutes,
            seconds,
            ms
        )
    }

    public static func canExpandConsoleEntry(_ entry: DebugConsoleEntry) -> Bool {
        entry.category == .replOutput && entry.variablesReference > 0
    }

    public static func promptDisabledAnnotation(
        stage: DebugSessionStage?,
        isHistorical: Bool
    ) -> String? {
        if isHistorical {
            return "Historical snapshots are read-only — return to live debugging to evaluate expressions."
        }
        guard stage == .paused else {
            return "Pause execution to evaluate expressions"
        }
        return nil
    }
}

/// Live categorized Debug Console & Immediate expression prompt (`TVZjH` / `IOw6p`, #824).
@MainActor
public struct DebugConsoleImmediateView: View {
    @Bindable private var controller: DebugController
    public let legacyFallbackEntries: [ConsoleLogEntry]
    @FocusState private var isPromptFocused: Bool

    public init(
        controller: DebugController,
        legacyFallbackEntries: [ConsoleLogEntry] = []
    ) {
        self.controller = controller
        self.legacyFallbackEntries = legacyFallbackEntries
    }

    private var displayedLegacyEntries: [ConsoleLogEntry] {
        guard controller.consoleEntries.isEmpty, !legacyFallbackEntries.isEmpty else { return [] }
        let query = controller.consoleSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return legacyFallbackEntries }
        return legacyFallbackEntries.filter {
            $0.message.localizedCaseInsensitiveContains(query)
                || $0.categoryLabel.localizedCaseInsensitiveContains(query)
        }
    }

    private var displayedEntryCount: Int {
        controller.consoleEntries.isEmpty && !legacyFallbackEntries.isEmpty
            ? displayedLegacyEntries.count
            : controller.filteredConsoleEntries.count
    }

    private var promptDisabledText: String? {
        DebugConsoleSupport.promptDisabledAnnotation(
            stage: controller.activeSession?.stage,
            isHistorical: controller.isHistoricalMode
        )
    }

    /// Below this height the Application Input block folds into one row, so output
    /// and the Immediate prompt stay on screen at the default panel height (#542).
    nonisolated static let compactInputHeight: CGFloat = 320

    @State private var isShort = false
    @State private var showsWebDetails = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            MinkHairlineDivider()
            categoryFilterBar
            MinkHairlineDivider()
            if controller.webLaunch != nil {
                // Scrolls on a short panel so the toolbar and input stay in view.
                if isShort, !showsWebDetails {
                    // One row, sized to itself, so output keeps the room.
                    webLaunchCard.fixedSize(horizontal: false, vertical: true)
                } else {
                    ViewThatFits(in: .vertical) {
                        webLaunchCard
                        ScrollView { webLaunchCard }
                            .frame(minHeight: 60)
                    }
                }
                MinkHairlineDivider()
            }
            outputStream
                // Gives up its height first when the panel is short.
                .frame(minHeight: 0, maxHeight: .infinity)
                .clipped()
            MinkHairlineDivider()
            if controller.applicationInputStatus != nil {
                DebugApplicationInputView(controller: controller, compact: isShort)
                MinkHairlineDivider()
            }
            immediatePromptSection
        }
        .background(MinkPalette.console.color)
        .onGeometryChange(for: Bool.self) { $0.size.height < Self.compactInputHeight } action: { isShort = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.console.view")
        .showsClearedSession(controller)
    }

    private var webLaunchCard: some View {
        DebugWebLaunchView(controller: controller, compact: isShort, isExpanded: $showsWebDetails)
    }

    // MARK: - Toolbar & category chips

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Debug Console")
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)

            HStack(spacing: 5) {
                MinkIcon(.search, size: 12, tint: MinkPalette.sub.color)
                TextField("Filter console output", text: $controller.consoleSearchQuery)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityIdentifier("debug.console.search")

                if !controller.consoleSearchQuery.isEmpty {
                    Button {
                        controller.consoleSearchQuery = ""
                    } label: {
                        MinkIcon(.x, size: 11, tint: MinkPalette.sub.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear console search")
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .frame(maxWidth: 240)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .fill(MinkPalette.filterFieldBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            Spacer(minLength: 4)

            Text("\(displayedEntryCount)")
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(MinkPalette.controlInactiveFill.color)
                )

            Button {
                controller.clearConsole()
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(.trash2, size: 12, tint: MinkPalette.sub.color)
                    Text("Clear")
                        .font(MinkTypography.font(for: .label))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                .padding(.horizontal, 6)
                .frame(height: 22)
            }
            .buttonStyle(.plain)
            .help("Clear Debug Console output")
            .accessibilityIdentifier("debug.console.clear")
        }
        .padding(.horizontal, 10)
        .frame(height: MinkTypography.toolHeaderHeight + 4)
        .background(MinkPalette.bar.color)
    }

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                filterChip(
                    title: "All",
                    isActive: controller.consoleCategoryFilters.isEmpty,
                    tint: MinkPalette.accent.color,
                    identifier: "debug.console.filter.all"
                ) {
                    controller.consoleCategoryFilters.removeAll()
                }

                ForEach(DebugConsoleSupport.allCategories, id: \.self) { category in
                    let isSelected = controller.consoleCategoryFilters.contains(category)
                    filterChip(
                        title: category.label,
                        isActive: isSelected,
                        tint: categoryColor(category),
                        identifier: "debug.console.filter.\(category.label)"
                    ) {
                        if isSelected {
                            controller.consoleCategoryFilters.remove(category)
                        } else {
                            controller.consoleCategoryFilters.insert(category)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .background(MinkPalette.rail.color)
    }

    private func filterChip(
        title: String,
        isActive: Bool,
        tint: Color,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(isActive ? tint : MinkPalette.sub.color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(isActive ? tint.opacity(0.16) : MinkPalette.controlFace.color)
                )
                .overlay(
                    Capsule()
                        .stroke(isActive ? tint.opacity(0.55) : MinkPalette.controlBorder.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Output Stream

    @ViewBuilder
    private var outputStream: some View {
        if !displayedLegacyEntries.isEmpty {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: ceil(2 * MinkTypography.clampedTextScale(1))) {
                    ForEach(displayedLegacyEntries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(entry.timestamp)
                                .font(MinkTypography.font(for: .meta))
                                .foregroundStyle(MinkPalette.sub.color)
                            Text(entry.categoryLabel)
                                .font(MinkTypography.font(for: .meta))
                                .foregroundStyle(legacyCategoryColor(entry.category))
                            Text(entry.message)
                                .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                                .foregroundStyle(
                                    entry.isEmphasized ? MinkPalette.iconCSharp.color : MinkPalette.ink.color
                                )
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                    }
                }
                .padding(.vertical, 4)
                .background(ConsoleTailFollower())
            }
            .accessibilityIdentifier("debug.console.stream")
        } else if controller.filteredConsoleEntries.isEmpty {
            VStack(spacing: 6) {
                MinkIcon(.terminal, size: 20, tint: MinkPalette.muted.color)
                Text(controller.consoleEntries.isEmpty ? "No console output yet" : "No matching console entries")
                    .font(MinkTypography.font(for: .control))
                    .foregroundStyle(MinkPalette.ink.color)
                Text("Standard output, diagnostic events, and Immediate evaluations will appear here.")
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.sub.color)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(controller.filteredConsoleEntries, id: \.seq) { entry in
                        consoleEntryBlock(entry)
                    }
                }
                .padding(.vertical, 4)
                .background(ConsoleTailFollower())
            }
            .accessibilityIdentifier("debug.console.stream")
        }
    }

    @ViewBuilder
    private func consoleEntryBlock(_ entry: DebugConsoleEntry) -> some View {
        let canExpand = DebugConsoleSupport.canExpandConsoleEntry(entry)
        let isExpanded = canExpand && controller.expandedVariableChildren[entry.variablesReference] != nil
        let isExpanding = canExpand && controller.expandingVariableRefs.contains(entry.variablesReference)
        let expansionError = canExpand ? controller.variableExpansionErrors[entry.variablesReference] : nil
        let tint = categoryColor(entry.category)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if isExpanding {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                } else if canExpand {
                    Button {
                        if isExpanded {
                            controller.collapseVariable(reference: entry.variablesReference)
                        } else {
                            controller.expandVariable(reference: entry.variablesReference, ancestors: [])
                        }
                    } label: {
                        MinkIcon(
                            isExpanded ? .chevronDown : .chevronRight,
                            size: 11,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "Collapse result" : "Expand result")
                    .accessibilityIdentifier("debug.console.expand.\(entry.seq)")
                } else {
                    Color.clear
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }

                Text(DebugConsoleSupport.formatTimestamp(milliseconds: entry.timestampMs))
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(MinkPalette.gutter.color)
                    .frame(width: DebugConsoleSupport.timestampColumnWidth, alignment: .leading)
                    .accessibilityIdentifier("debug.console.entry.\(entry.seq).timestamp")

                Text(entry.categoryLabel)
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(tint.opacity(0.14))
                    )
                    .frame(minWidth: 56, alignment: .center)

                Text(entry.message)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(entryTextColor(entry.category))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let typeName = entry.typeName, !typeName.isEmpty {
                    Text(typeName)
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.type.color)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .contextMenu {
                Button("Copy Message") {
                    DebugVariableTreeSupport.copyToPasteboard(entry.message)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("debug.console.entry.\(entry.seq)")

            if let expansionError, !expansionError.isEmpty {
                HStack(spacing: 6) {
                    MinkIcon(.triangleAlert, size: 11, tint: MinkPalette.fail.color)
                    Text(expansionError)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.fail.color)
                }
                .padding(.leading, 32)
                .padding(.vertical, 3)
            }

            if isExpanded, let children = controller.expandedVariableChildren[entry.variablesReference] {
                let flattened = DebugVariableTreeSupport.flattenTree(
                    roots: children,
                    expandedChildren: controller.expandedVariableChildren,
                    expandingRefs: controller.expandingVariableRefs,
                    expansionErrors: controller.variableExpansionErrors,
                    rootParentReference: entry.variablesReference
                )
                ForEach(flattened) { row in
                    inlineObjectChildRow(row)
                }
            }
        }
    }

    private func inlineObjectChildRow(_ row: DebugVariableTreeRow) -> some View {
        let formattedValue = DebugValueFormatting.formatDisplayValue(
            raw: row.node.value,
            typeName: row.node.typeName,
            hexadecimal: controller.hexadecimalDisplay
        )
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if row.isExpanding {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                } else if row.canExpand {
                    Button {
                        if row.isExpanded {
                            controller.collapseVariable(reference: row.node.variablesReference)
                        } else {
                            controller.expandVariable(reference: row.node.variablesReference, ancestors: row.ancestors)
                        }
                    } label: {
                        MinkIcon(
                            row.isExpanded ? .chevronDown : .chevronRight,
                            size: 10,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 12, height: 12)
                }

                Text(row.node.name)
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                    .foregroundStyle(MinkPalette.symbol.color)
                Text("=")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.muted.color)
                Text(formattedValue)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.code.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !row.node.typeName.isEmpty {
                    Text("(\(row.node.typeName))")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.type.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.leading, 36 + CGFloat(row.depth) * 14)
            .padding(.trailing, 10)
            .padding(.vertical, 2)
            .contextMenu {
                DebugVariableRowContextMenu(
                    row: row,
                    canEdit: false,
                    allowsAddWatch: !controller.isHistoricalMode,
                    hexadecimalDisplay: controller.hexadecimalDisplay,
                    onInspectVisualizer: { controller.openVisualizer(for: $0) },
                    onAddWatch: { controller.addWatch($0) },
                    onCopy: DebugVariableTreeSupport.copyToPasteboard,
                    onToggleHexadecimalDisplay: { controller.hexadecimalDisplay.toggle() },
                    onSetValue: nil,
                    onQuickWatch: { controller.openQuickWatch(expression: $0) },
                    objectIDLimitation: controller.objectIDLimitation
                )
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(row.node.name), \(DebugVariableTreeSupport.accessibilityValueDescription(for: row.node))")
            .accessibilityIdentifier("debug.console.child.\(row.id)")

            if let expansionError = row.expansionError, !expansionError.isEmpty {
                DebugVariableInlineErrorView(
                    message: expansionError,
                    depth: row.depth + 1,
                    identifier: "debug.console.childExpandError.\(row.node.name)"
                )
            }
        }
    }

    // MARK: - Immediate Prompt

    private var immediatePromptSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = controller.immediatePromptError, !error.isEmpty {
                HStack(spacing: 6) {
                    MinkIcon(.triangleAlert, size: 12, tint: MinkPalette.fail.color)
                    Text(error)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.fail.color)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(MinkPalette.fail.color.opacity(0.12))
                .accessibilityIdentifier("debug.console.promptError")
                MinkHairlineDivider()
            }

            // A short panel keeps the reason in the prompt itself, so output keeps this row (#1013).
            if let disabledHint = promptDisabledText, !isShort {
                HStack(spacing: 6) {
                    MinkIcon(.info, size: 12, tint: MinkPalette.muted.color)
                    Text(disabledHint)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(MinkPalette.rail.color)
                .accessibilityIdentifier("debug.console.promptDisabledHint")
                MinkHairlineDivider()
            }

            HStack(spacing: 6) {
                Text(">")
                    .font(MinkTypography.font(size: 13, weight: .bold, family: .monospaced))
                    .foregroundStyle(
                        controller.isImmediatePromptAvailable
                            ? MinkPalette.accent.color
                            : MinkPalette.checkpointDisabledText.color
                    )

                TextField(
                    controller.isImmediatePromptAvailable
                        ? "Evaluate C# expression or ? expr"
                        : promptDisabledText ?? "Pause execution to evaluate expressions",
                    text: $controller.immediateInput
                )
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                .foregroundStyle(
                    controller.isImmediatePromptAvailable
                        ? MinkPalette.ink.color
                        : MinkPalette.checkpointDisabledText.color
                )
                .focused($isPromptFocused)
                .disabled(!controller.isImmediatePromptAvailable)
                .onSubmit {
                    controller.submitImmediateExpression()
                }
                .onKeyPress(.upArrow) {
                    guard controller.isImmediatePromptAvailable else { return .ignored }
                    controller.recallPreviousImmediateCommand()
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    guard controller.isImmediatePromptAvailable else { return .ignored }
                    controller.recallNextImmediateCommand()
                    return .handled
                }
                .accessibilityIdentifier("debug.console.promptInput")

                if controller.isImmediateEvaluationPending {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                        .accessibilityLabel("Evaluating")
                        .accessibilityIdentifier("debug.console.evaluating")
                }

                HStack(spacing: 2) {
                    Button {
                        controller.recallPreviousImmediateCommand()
                    } label: {
                        MinkIcon(.chevronUp, size: 11, tint: MinkPalette.sub.color)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .disabled(!controller.isImmediatePromptAvailable || controller.immediateHistory.isEmpty)
                    .help("Previous command (Up Arrow)")
                    .accessibilityLabel("Previous command")

                    Button {
                        controller.recallNextImmediateCommand()
                    } label: {
                        MinkIcon(.chevronDown, size: 11, tint: MinkPalette.sub.color)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .disabled(!controller.isImmediatePromptAvailable || controller.immediateHistoryIndex == nil)
                    .help("Next command (Down Arrow)")
                    .accessibilityLabel("Next command")
                }

                Button("Evaluate") {
                    controller.submitImmediateExpression()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(
                    !controller.isImmediatePromptEnabled
                        || controller.immediateInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(MinkPalette.canvas.color)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.console.prompt")
    }

    // MARK: - Category colors

    private func legacyCategoryColor(_ category: ConsoleLogCategory) -> Color {
        switch category {
        case .build: return MinkPalette.iconCSharp.color
        case .debug: return MinkPalette.link.color
        case .info: return MinkPalette.iconProject.color
        case .pause: return MinkPalette.pausedBadge.color
        }
    }

    private func categoryColor(_ category: DebugConsoleCategory) -> Color {
        switch category {
        case .stdout: return MinkPalette.sub.color
        case .stderr, .exception, .replError: return MinkPalette.fail.color
        case .debugWrite: return MinkPalette.type.color
        case .module: return MinkPalette.muted.color
        case .pause: return MinkPalette.paused.color
        case .hotReload: return MinkPalette.hotReload.color
        case .replInput: return MinkPalette.accent.color
        case .replOutput: return MinkPalette.pass.color
        }
    }

    private func entryTextColor(_ category: DebugConsoleCategory) -> Color {
        switch category {
        case .stderr, .exception, .replError:
            return MinkPalette.fail.color
        case .replInput:
            return MinkPalette.accent.color
        case .module:
            return MinkPalette.sub.color
        default:
            return MinkPalette.code.color
        }
    }
}
