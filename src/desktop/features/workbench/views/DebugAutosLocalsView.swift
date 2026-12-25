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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            MinkHairlineDivider()

            if nodes.isEmpty {
                emptyStateView
            } else {
                DebugVariablesTreeView(
                    nodes: nodes,
                    expandedChildren: controller.expandedVariableChildren,
                    expandingRefs: controller.expandingVariableRefs,
                    expansionErrors: controller.variableExpansionErrors,
                    setVariableError: controller.setVariableError,
                    isReadOnly: controller.isHistoricalMode,
                    accessibilityPrefix: accessibilityPrefix,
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
