import Foundation
import MinkDesignSystem
import SwiftUI

/// Pure formatting and empty-state copy helpers for Autos & Locals tool windows (#124).
public enum DebugAutosLocalsSupport {
    public struct EmptyStateCopy: Sendable, Equatable {
        public let title: String
        public let detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    public static func emptyState(
        kind: String,
        stage: DebugSessionStage?,
        isHistorical: Bool
    ) -> EmptyStateCopy {
        let lowerKind = kind.lowercased()
        if isHistorical {
            return EmptyStateCopy(
                title: "No \(lowerKind) in snapshot",
                detail: "This historical snapshot captured no \(lowerKind) for the selected frame."
            )
        }
        guard let stage else {
            return EmptyStateCopy(
                title: "No active debug session",
                detail: "Start debugging to inspect \(lowerKind) when execution pauses."
            )
        }
        switch stage {
        case .paused:
            return EmptyStateCopy(
                title: "No \(lowerKind) available",
                detail: "There are no \(lowerKind) in scope for the selected stack frame."
            )
        case .running, .starting:
            return EmptyStateCopy(
                title: "Application is running",
                detail: "Pause execution or hit a breakpoint to inspect \(lowerKind)."
            )
        case .ready, .stopping, .exited, .failed:
            return EmptyStateCopy(
                title: "No active debug session",
                detail: "Start debugging to inspect \(lowerKind) when execution pauses."
            )
        }
    }

    public static func headerCountLabel(_ count: Int) -> String {
        "\(max(0, count))"
    }

    public static func filterNodes(
        _ nodes: [DebugVariableNode], query: String, expanded: [UInt64: [DebugVariableNode]] = [:], hexadecimal: Bool = false
    ) -> [DebugVariableNode] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nodes }
        let search = DebugVariableSearch(query: trimmed, hexadecimal: hexadecimal, expanded: expanded)
        return nodes.filter { search.matches($0.name, $0.value, $0.typeName, $0.errorMessage, $0.variablesReference) }
    }
}

/// Autos tool window (`btKz0` / `HAmTQ`, #124).
@MainActor
public struct DebugAutosView: View {
    @Bindable private var controller: DebugController

    public init(controller: DebugController) {
        self.controller = controller
    }

    public var body: some View {
        DebugVariablesWindowContainer(
            controller: controller,
            title: "Autos",
            nodes: controller.autos,
            accessibilityPrefix: "debug.autos"
        )
    }
}

/// Locals tool window (`btKz0` / `HAmTQ`, #124).
@MainActor
public struct DebugLocalsView: View {
    @Bindable private var controller: DebugController

    public init(controller: DebugController) {
        self.controller = controller
    }

    public var body: some View {
        DebugVariablesWindowContainer(
            controller: controller,
            title: "Locals",
            nodes: controller.locals,
            accessibilityPrefix: "debug.locals"
        )
    }
}

@MainActor
private struct DebugVariablesWindowContainer: View {
    @Bindable var controller: DebugController
    let title: String
    let nodes: [DebugVariableNode]
    let accessibilityPrefix: String
    @State private var filterQuery: String = ""

    private var filteredNodes: [DebugVariableNode] {
        DebugAutosLocalsSupport.filterNodes(nodes, query: filterQuery, expanded: controller.expandedVariableChildren, hexadecimal: controller.hexadecimalDisplay)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()

            let results = filteredNodes
            if nodes.isEmpty {
                emptyStateView
            } else if results.isEmpty {
                VStack(spacing: 6) {
                    MinkIcon(.search, size: 18, tint: MinkPalette.muted.color)
                    Text("No \(title.lowercased()) match \"\(filterQuery.trimmingCharacters(in: .whitespacesAndNewlines))\"")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                    Button("Clear Filter") {
                        filterQuery = ""
                    }
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(MinkPalette.link.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .accessibilityIdentifier("\(accessibilityPrefix).filterEmpty")
            } else {
                DebugVariablesTreeView(
                    nodes: results,
                    expandedChildren: controller.expandedVariableChildren,
                    expandingRefs: controller.expandingVariableRefs,
                    expansionErrors: controller.variableExpansionErrors,
                    setVariableError: controller.setVariableError,
                    isReadOnly: controller.isHistoricalMode,
                    accessibilityPrefix: accessibilityPrefix,
                    filterQuery: filterQuery,
                    hexadecimalDisplay: controller.hexadecimalDisplay,
                    onExpand: { reference, ancestors in
                        controller.expandVariable(reference: reference, ancestors: ancestors)
                    },
                    onCollapse: { reference in
                        controller.collapseVariable(reference: reference)
                    },
                    onSetValue: { parentRef, name, value in
                        controller.setVariableValue(
                            parentReference: parentRef,
                            name: name,
                            value: value
                        ) != nil
                    },
                    onAddWatch: { expression in
                        controller.addWatch(expression)
                    },
                    onInspectVisualizer: { node in
                        controller.openVisualizer(for: node)
                    },
                    onToggleHexadecimalDisplay: {
                        controller.hexadecimalDisplay.toggle()
                    },
                    onClearSetError: {
                        controller.setVariableError = nil
                    }
                )
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(accessibilityPrefix).view")
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)

            Text(DebugAutosLocalsSupport.headerCountLabel(nodes.count))
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(MinkPalette.controlInactiveFill.color)
                )
                .accessibilityIdentifier("\(accessibilityPrefix).count")

            if controller.isHistoricalMode {
                HStack(spacing: 4) {
                    MinkIcon(.history, size: 12, tint: MinkPalette.warn.color)
                    Text("Historical · Read-only")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.warn.color)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .fill(MinkPalette.homeMissingCardFill.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .stroke(MinkPalette.homeMissingCardBorder.color, lineWidth: 1)
                )
                .accessibilityIdentifier("\(accessibilityPrefix).historicalBadge")
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                MinkIcon(.search, size: 11, tint: MinkPalette.muted.color)
                    .accessibilityHidden(true)
                TextField("Filter \(title)…", text: $filterQuery)
                    .textFieldStyle(.plain)
                    .onExitCommand { filterQuery = "" }
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .frame(width: 120)
                    .accessibilityLabel("Filter \(title)")
                    .accessibilityIdentifier("\(accessibilityPrefix).filter")
                if !filterQuery.isEmpty {
                    Button {
                        filterQuery = ""
                    } label: {
                        MinkIcon(.x, size: 10, tint: MinkPalette.muted.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear \(title) filter")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .fill(MinkPalette.controlFace.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            Button {
                controller.hexadecimalDisplay.toggle()
            } label: {
                Text("0x")
                    .font(MinkTypography.font(size: 11, weight: controller.hexadecimalDisplay ? .semibold : .medium, family: .monospaced))
                    .foregroundStyle(controller.hexadecimalDisplay ? MinkPalette.accent.color : MinkPalette.sub.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(controller.hexadecimalDisplay ? MinkPalette.selection.color.opacity(0.35) : MinkPalette.controlInactiveFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(controller.hexadecimalDisplay ? MinkPalette.accent.color : MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Toggle Hexadecimal Display")
            .accessibilityLabel("Hexadecimal Display")
            .accessibilityValue(controller.hexadecimalDisplay ? "On" : "Off")
            .accessibilityIdentifier("\(accessibilityPrefix).hexToggle")
        }
        .padding(.horizontal, 10)
        .frame(height: MinkTypography.toolHeaderHeight)
        .background(MinkPalette.bar.color)
    }

    private var emptyStateView: some View {
        let copy = DebugAutosLocalsSupport.emptyState(
            kind: title,
            stage: controller.activeSession?.stage,
            isHistorical: controller.isHistoricalMode
        )
        return VStack(spacing: 6) {
            MinkIcon(.braces, size: 20, tint: MinkPalette.muted.color)
            Text(copy.title)
                .font(MinkTypography.font(for: .control))
                .foregroundStyle(MinkPalette.ink.color)
            Text(copy.detail)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(accessibilityPrefix).empty")
    }
}
