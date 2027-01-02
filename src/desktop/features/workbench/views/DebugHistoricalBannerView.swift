import Foundation
import MinkDesignSystem
import SwiftUI

/// Vertical layout of the debug banners that sit between the breadcrumb and the
/// editor, shrinking the editor instead of covering its first lines (#855).
public struct WorkbenchEditorBannerLayout: Equatable, Sendable {
    public static let historicalHeight: CGFloat = 46
    public static let attachedNoticeHeight: CGFloat = 32

    public let showsHistoricalBanner: Bool
    public let showsAttachedNotice: Bool
    public static let hotReloadNoticeHeight: CGFloat = 32

    public let showsHotReloadNotice: Bool

    public init(showsHistoricalBanner: Bool, showsAttachedNotice: Bool, showsHotReloadNotice: Bool = false) {
        self.showsHistoricalBanner = showsHistoricalBanner
        self.showsAttachedNotice = showsAttachedNotice
        self.showsHotReloadNotice = showsHotReloadNotice
    }

    public var totalHeight: CGFloat {
        (showsHistoricalBanner ? Self.historicalHeight : 0)
            + (showsAttachedNotice ? Self.attachedNoticeHeight : 0)
            + (showsHotReloadNotice ? Self.hotReloadNoticeHeight : 0)
    }

    public var historicalOffsetY: CGFloat? {
        showsHistoricalBanner ? 0 : nil
    }

    public var attachedNoticeOffsetY: CGFloat? {
        guard showsAttachedNotice else { return nil }
        return showsHistoricalBanner ? Self.historicalHeight : 0
    }

    public var hotReloadNoticeOffsetY: CGFloat? {
        showsHotReloadNotice ? totalHeight - Self.hotReloadNoticeHeight : nil
    }
}

/// Unmistakable read-only banner shown while inspecting a historical debug stop
/// snapshot (#490, matching Pencil `XpNAw`/`B8oo3z`).
@MainActor
public struct DebugHistoricalBannerView: View {
    // The full banner needs about 1250 pt for its label and actions; below that
    // compact layout keeps Return to Live Debugging intact with details in help.
    public static let compactWidthThreshold: CGFloat = 1260

    @Bindable private var controller: DebugController
    public let onOpenSourceLocation: ((String, UInt32) -> Void)?
    @State private var availableWidth: CGFloat = .infinity

    public init(
        controller: DebugController,
        onOpenSourceLocation: ((String, UInt32) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenSourceLocation = onOpenSourceLocation
    }

    private var navigationState: HistoricalNavigationState {
        controller.historicalNavigationState ?? HistoricalNavigationState(
            activeSnapshotIndex: 0,
            totalSnapshots: controller.activeHistoricalSnapshot != nil ? 1 : 0,
            evictedCount: 0,
            liveReverseExecutionSupported: false,
            liveReverseExplanation: ""
        )
    }

    private var currentPositionOneBased: Int {
        Int(navigationState.activeSnapshotIndex ?? 0) + 1
    }

    private var totalSnapshots: Int {
        max(Int(navigationState.totalSnapshots), currentPositionOneBased)
    }

    private var canStepBackward: Bool {
        if let activeIndex = navigationState.activeSnapshotIndex {
            return activeIndex > 0
        }
        return false
    }

    private var liveReverseExplanationText: String {
        let trimmed = navigationState.liveReverseExplanation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return "True reverse execution is disabled unless verified by the debug adapter. Historical mode replays captured stop snapshots read-only."
    }

    public var body: some View {
        Group {
            if controller.isHistoricalMode, let snapshot = controller.activeHistoricalSnapshot {
                if availableWidth < Self.compactWidthThreshold {
                    compactBannerContent(snapshot)
                } else {
                    bannerContent(snapshot)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0, abs(width - availableWidth) > 0.5 {
                availableWidth = width
            }
        }
    }

    /// Narrow historical banner (#868): title/position, help tag, step controls and return-to-live.
    private func compactBannerContent(_ snapshot: DebugHistoricalSnapshot) -> some View {
        HStack(spacing: 8) {
            MinkIcon(.history, size: 14, appliesBakedRotation: false, tint: MinkPalette.pausedBadge.color)
                .accessibilityHidden(true)

            Text("Snapshot \(currentPositionOneBased) / \(totalSnapshots) · read-only")
                .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .monospacedDigit()
                .lineLimit(1)
                .accessibilityIdentifier("debug.historical.position")

            MinkIcon(.info, size: 12, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                .help(compactHelpText(snapshot))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(compactHelpText(snapshot))
                .accessibilityIdentifier("debug.historical.liveReverseInfo")

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                compactStepButton(
                    icon: .chevronLeft,
                    label: "Step Backward",
                    help: "Step Backward (⌥[)",
                    identifier: "debug.historical.stepBackward",
                    isEnabled: canStepBackward
                ) {
                    controller.stepBackward()
                }

                compactStepButton(
                    icon: .chevronRight,
                    label: "Step Forward",
                    help: "Step Forward (⌥])",
                    identifier: "debug.historical.stepForward",
                    isEnabled: true
                ) {
                    controller.stepForward()
                }

                Button {
                    controller.returnToLiveDebugging()
                } label: {
                    Text("Return to Live Debugging")
                        .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.onPrimary.color)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(MinkPalette.dialogPrimaryButtonFill.color)
                        )
                }
                .buttonStyle(.plain)
                .help("Exit read-only historical mode and return to the live debug session")
                .accessibilityLabel("Return to Live Debugging")
                .accessibilityIdentifier("debug.historical.returnToLive")
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 44, alignment: .leading)
        .background(MinkPalette.homeMissingCardFill.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MinkPalette.homeMissingCardBorder.color)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Historical Snapshot mode, read-only, snapshot \(currentPositionOneBased) of \(totalSnapshots)")
        .accessibilityIdentifier("debug.historical.banner")
    }

    private func compactStepButton(
        icon: MinkIconName,
        label: String,
        help: String,
        identifier: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkIcon(
                icon,
                size: 12,
                appliesBakedRotation: false,
                tint: isEnabled ? MinkPalette.ink.color : MinkPalette.sub.color
            )
            .frame(width: 26, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.controlFace.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func compactHelpText(_ snapshot: DebugHistoricalSnapshot) -> String {
        var parts: [String] = [snapshot.reason.displayName]
        if let file = snapshot.sourceFile, let line = snapshot.sourceLine {
            parts.append("\((file as NSString).lastPathComponent):\(String(line))")
        }
        if let elapsedMs = snapshot.elapsedMs {
            parts.append("\(elapsedMs) ms")
        }
        if navigationState.evictedCount > 0 {
            parts.append("\(navigationState.evictedCount) older evicted")
        }
        parts.append(liveReverseExplanationText)
        return parts.joined(separator: " · ")
    }

    private func bannerContent(_ snapshot: DebugHistoricalSnapshot) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                MinkIcon(.history, size: 14, appliesBakedRotation: false, tint: MinkPalette.pausedBadge.color)
                    .accessibilityHidden(true)

                Text("Historical Snapshot")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)

                Text("Read-only")
                    .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.pausedBadge.color)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(
                        Capsule(style: .continuous)
                            .fill(MinkPalette.paused.color.opacity(0.18))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(MinkPalette.paused.color.opacity(0.35), lineWidth: 1)
                    )
            }

            Text("Snapshot \(currentPositionOneBased) / \(totalSnapshots)")
                .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .monospaced))
                .foregroundStyle(MinkPalette.ink.color)
                .monospacedDigit()
                .lineLimit(1)
                .accessibilityIdentifier("debug.historical.position")

            Text("· \(snapshot.reason.displayName)")
                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)

            if let file = snapshot.sourceFile, let line = snapshot.sourceLine {
                let locationLabel = "\((file as NSString).lastPathComponent):\(String(line))"
                Button {
                    if let onOpenSourceLocation {
                        onOpenSourceLocation(file, line)
                    } else {
                        controller.showNextStatement()
                    }
                } label: {
                    Text(verbatim: locationLabel)
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                        .foregroundStyle(MinkPalette.link.color)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Open \(file) at line \(String(line))")
                .accessibilityLabel(Text(verbatim: "Source location \(locationLabel)"))
                .accessibilityIdentifier("debug.historical.location")
            }

            if let elapsedMs = snapshot.elapsedMs {
                Text(verbatim: "\(elapsedMs) ms")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.sub.color)
                    .monospacedDigit()
                    .lineLimit(1)
                    .accessibilityIdentifier("debug.historical.elapsed")
            }

            if navigationState.evictedCount > 0 {
                Text("\(navigationState.evictedCount) older evicted")
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.warn.color)
                    .lineLimit(1)
                    .accessibilityIdentifier("debug.historical.evictedNotice")
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                MinkIcon(.info, size: 12, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)
                Text(navigationState.liveReverseExecutionSupported ? "Reverse supported" : "Snapshot replay only")
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
            }
            .help(liveReverseExplanationText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(liveReverseExplanationText)
            .accessibilityIdentifier("debug.historical.liveReverseInfo")

            HStack(spacing: 4) {
                Button {
                    controller.stepBackward()
                } label: {
                    HStack(spacing: 3) {
                        MinkIcon(
                            .chevronLeft,
                            size: 11,
                            appliesBakedRotation: false,
                            tint: canStepBackward ? MinkPalette.ink.color : MinkPalette.sub.color
                        )
                        .accessibilityHidden(true)
                        Text("Step Backward")
                            .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                            .foregroundStyle(canStepBackward ? MinkPalette.ink.color : MinkPalette.sub.color)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canStepBackward)
                .opacity(canStepBackward ? 1 : 0.45)
                .help("Step Backward (⌥[)")
                .accessibilityLabel("Step Backward")
                .accessibilityIdentifier("debug.historical.stepBackward")

                Button {
                    controller.stepForward()
                } label: {
                    HStack(spacing: 3) {
                        Text("Step Forward")
                            .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                        MinkIcon(.chevronRight, size: 11, appliesBakedRotation: false, tint: MinkPalette.ink.color)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Step Forward (⌥])")
                .accessibilityLabel("Step Forward")
                .accessibilityIdentifier("debug.historical.stepForward")

                Button {
                    controller.returnToLiveDebugging()
                } label: {
                    Text("Return to Live Debugging")
                        .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.onPrimary.color)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(MinkPalette.dialogPrimaryButtonFill.color)
                        )
                }
                .buttonStyle(.plain)
                .help("Exit read-only historical mode and return to the live debug session")
                .accessibilityLabel("Return to Live Debugging")
                .accessibilityIdentifier("debug.historical.returnToLive")
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 44, alignment: .leading)
        .background(MinkPalette.homeMissingCardFill.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MinkPalette.homeMissingCardBorder.color)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Historical Snapshot mode, read-only, snapshot \(currentPositionOneBased) of \(totalSnapshots)")
        .accessibilityIdentifier("debug.historical.banner")
    }
}
