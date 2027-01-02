import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Telemetry & Diagnostic Helpers

/// Contiguous gap interval in a diagnostic telemetry stream.
public struct DiagnosticGapInterval: Sendable, Equatable, Hashable {
    public let startMs: UInt64
    public let endMs: UInt64

    public init(startMs: UInt64, endMs: UInt64) {
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// Splits telemetry samples into contiguous non-gap runs so Canvas plots render
/// explicit visual gaps wherever `sample.isGap == true` instead of dropping to zero (#250).
public func segmentTelemetryRuns(_ samples: [DiagnosticTelemetrySample]) -> [[DiagnosticTelemetrySample]] {
    var runs: [[DiagnosticTelemetrySample]] = []
    var current: [DiagnosticTelemetrySample] = []
    for sample in samples {
        if sample.isGap {
            if !current.isEmpty {
                runs.append(current)
                current.removeAll(keepingCapacity: true)
            }
        } else {
            current.append(sample)
        }
    }
    if !current.isEmpty {
        runs.append(current)
    }
    return runs
}

/// Computes contiguous `[startMs, endMs]` intervals for gap markers in a telemetry stream.
public func telemetryGapIntervals(_ samples: [DiagnosticTelemetrySample]) -> [DiagnosticGapInterval] {
    var intervals: [DiagnosticGapInterval] = []
    var currentStart: UInt64?
    var currentEnd: UInt64 = 0

    for sample in samples {
        if sample.isGap {
            if currentStart == nil {
                currentStart = sample.relativeMs
            }
            currentEnd = sample.relativeMs
        } else if let start = currentStart {
            intervals.append(DiagnosticGapInterval(startMs: start, endMs: currentEnd))
            currentStart = nil
        }
    }
    if let start = currentStart {
        intervals.append(DiagnosticGapInterval(startMs: start, endMs: currentEnd))
    }
    return intervals
}

/// A flattened row in the CPU Usage expandable Call Tree (#251).
public struct FlattenedCpuProfileRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let node: CpuProfileNode
    public let depth: Int
    public let isExpanded: Bool

    public var hasChildren: Bool { !node.children.isEmpty }

    public init(id: String, node: CpuProfileNode, depth: Int, isExpanded: Bool) {
        self.id = id
        self.node = node
        self.depth = depth
        self.isExpanded = isExpanded
    }
}

/// Flattens a hierarchical `CpuProfileNode` tree respecting `expandedIDs`.
public func flattenCpuCallTree(
    _ roots: [CpuProfileNode],
    expandedIDs: Set<String>
) -> [FlattenedCpuProfileRow] {
    var result: [FlattenedCpuProfileRow] = []

    func walk(_ nodes: [CpuProfileNode], depth: Int) {
        for node in nodes {
            let expanded = !node.children.isEmpty && expandedIDs.contains(node.id)
            result.append(
                FlattenedCpuProfileRow(
                    id: node.id,
                    node: node,
                    depth: depth,
                    isExpanded: expanded
                )
            )
            if expanded {
                walk(node.children, depth: depth + 1)
            }
        }
    }

    walk(roots, depth: 0)
    return result
}

/// Empty-state categories shared by the Diagnostic Tools tabs (#879).
public enum DiagnosticEmptyState: Sendable, Equatable {
    case notCollecting
    case nothingCollectedYet
    case nothingInInterval
    case noFilterMatch
}

/// User-facing copy for one Diagnostic Tools empty state.
public struct DiagnosticEmptyStateCopy: Sendable, Equatable {
    public let title: String
    public let detail: String

    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }
}

/// Shared selected-row and chip text/fill colors for Diagnostic Tools (#883).
public enum DiagnosticContrastStyle {
    public static let selectedFill = MinkPalette.selection.color

    public static func primaryText(isSelected: Bool) -> Color {
        isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color
    }

    public static func secondaryText(isSelected: Bool) -> Color {
        isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color
    }

    public static func chipFill(isSelected: Bool) -> Color {
        isSelected ? MinkPalette.selection.color : MinkPalette.controlFace.color
    }

    public static func chipText(isSelected: Bool) -> Color {
        isSelected ? MinkPalette.onSelected.color : MinkPalette.sub.color
    }

    public static func chipBorder(isSelected: Bool) -> Color {
        isSelected ? MinkPalette.link.color : MinkPalette.controlBorder.color
    }

    public static func categoryText(isSelected: Bool) -> Color {
        isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color
    }
}

/// Pure formatting and range-mapping helpers for Diagnostic Tools (#248, #250–#252).
public enum DiagnosticFormatting {
    public static let allEventCategories: [DiagnosticEventCategory] = [
        .breakpoint,
        .step,
        .exception,
        .output,
        .lifecycle,
        .garbageCollection,
        .memorySnapshot,
        .hotReload,
    ]

    public static func formatBytes(_ bytes: UInt64) -> String {
        if bytes < 1_024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1_024.0
        if kb < 1_024.0 {
            return String(format: "%.1f KB", locale: Locale(identifier: "en_US_POSIX"), kb)
        }
        let mb = kb / 1_024.0
        if mb < 1_024.0 {
            return String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), mb)
        }
        let gb = mb / 1_024.0
        return String(format: "%.2f GB", locale: Locale(identifier: "en_US_POSIX"), gb)
    }

    /// An inclusive size cut short by the traversal limit is a lower bound (#873).
    public static func formatInclusiveSize(_ bytes: UInt64, isPartial: Bool) -> String {
        isPartial ? "≥ \(formatBytes(bytes))" : formatBytes(bytes)
    }

    public static func inclusiveSizeTooltip(_ bytes: UInt64) -> String {
        "At least \(formatBytes(bytes)). Mink reached its traversal limit before counting everything."
    }

    public static func partialInclusiveSizeAccessibilityLabel(_ bytes: UInt64) -> String {
        let parts = formatBytes(bytes).split(separator: " ")
        let units = ["B": "bytes", "KB": "kilobytes", "MB": "megabytes", "GB": "gigabytes"]
        let unit = parts.last.flatMap { units[String($0)] } ?? "bytes"
        return "Inclusive size, at least \(parts.first ?? "0") \(unit), partial"
    }

    public static func removedSnapshotNotice(_ snapshotID: UInt64) -> String {
        "Removed Snapshot #\(snapshotID) to keep 10 snapshots. Snapshots in the comparison are never removed."
    }

    public static func formatSignedBytesDiff(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 B" }
        let prefix = bytes > 0 ? "+" : "-"
        return prefix + formatBytes(bytes.magnitude)
    }

    public static func formatSignedCountDiff(_ count: Int64) -> String {
        if count == 0 { return "0" }
        return count > 0 ? "+\(count)" : "\(count)"
    }

    public static func formatMilliseconds(_ ms: UInt64) -> String {
        if ms < 1_000 {
            return "\(ms) ms"
        }
        let seconds = Double(ms) / 1_000.0
        return String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), seconds)
    }

    private static let wallClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    public static func formatWallClock(_ timestampMs: UInt64) -> String {
        wallClockFormatter.string(from: Date(timeIntervalSince1970: Double(timestampMs) / 1_000))
    }

    public static func formatTimelineTime(_ ms: UInt64) -> String {
        String(format: "%02llu:%02llu.%03llu", ms / 60_000, (ms / 1_000) % 60, ms % 1_000)
    }

    public static func scopedIntervalLabel(for range: ClosedRange<UInt64>) -> String {
        "Events · CPU · Memory scoped to \(range.upperBound - range.lowerBound) ms interval"
    }

    public static func memorySnapshotOutsideIntervalNotice(
        snapshotID: UInt64,
        relativeMs: UInt64,
        range: ClosedRange<UInt64>
    ) -> String {
        "Snapshot #\(snapshotID) was captured at \(formatTimelineTime(relativeMs)), outside the selected \(formatTimelineTime(range.lowerBound))–\(formatTimelineTime(range.upperBound)) interval. Choose Show Full Session to view it."
    }

    public static func emptyStateCopy(
        tab: DebugController.DiagnosticToolsTab,
        state: DiagnosticEmptyState
    ) -> DiagnosticEmptyStateCopy {
        switch (tab, state) {
        case (.events, .notCollecting):
            return DiagnosticEmptyStateCopy(
                title: "No active debug session",
                detail: "Start debugging to record diagnostic events."
            )
        case (.events, .nothingCollectedYet):
            return DiagnosticEmptyStateCopy(
                title: "No diagnostic events collected yet",
                detail: "Breakpoints, steps, exceptions, GC cycles, and memory snapshots will appear here as they occur."
            )
        case (.events, .nothingInInterval):
            return DiagnosticEmptyStateCopy(
                title: "No diagnostic events in this interval",
                detail: "No events were recorded in the selected interval. Choose Show Full Session to view the full session."
            )
        case (_, .noFilterMatch):
            return DiagnosticEmptyStateCopy(
                title: "No events match the filter",
                detail: "Events were recorded, but none match the selected categories and search text."
            )
        case (.cpuUsage, .notCollecting):
            return DiagnosticEmptyStateCopy(
                title: "CPU Profiling is off",
                detail: "Click Record CPU Profile to collect opt-in managed CPU samples for the active session."
            )
        case (.cpuUsage, .nothingCollectedYet):
            return DiagnosticEmptyStateCopy(
                title: "No CPU samples collected yet",
                detail: "CPU profiling is recording. Samples appear after you click Stop CPU Profile."
            )
        case (.cpuUsage, .nothingInInterval):
            return DiagnosticEmptyStateCopy(
                title: "No CPU samples in this interval",
                detail: "No CPU profile samples fell inside the selected interval. Choose Show Full Session to see the full session."
            )
        case (.memoryUsage, .notCollecting):
            return DiagnosticEmptyStateCopy(
                title: "No active debug session",
                detail: "Start debugging to capture memory snapshots."
            )
        case (.memoryUsage, .nothingCollectedYet):
            return DiagnosticEmptyStateCopy(
                title: "No memory snapshots collected yet",
                detail: "Click Take Snapshot to inspect managed heap allocations, diffs, and retention paths to GC roots."
            )
        case (.memoryUsage, .nothingInInterval):
            return DiagnosticEmptyStateCopy(
                title: "No memory snapshots in this interval",
                detail: "No memory snapshots were captured in the selected interval. Choose Show Full Session to view snapshots outside this range."
            )
        }
    }

    public static func retentionNotice(
        outputRemoved: UInt64,
        outputFromMs: UInt64,
        otherRemoved: UInt64,
        otherFromMs: UInt64
    ) -> String? {
        let output = "output from \(formatTimelineTime(outputFromMs)) (\(outputRemoved) older removed)"
        let other = "other events from \(formatTimelineTime(otherFromMs)) (\(otherRemoved) older removed)"
        switch (outputRemoved > 0, otherRemoved > 0) {
        case (true, true): return "Showing \(output) · \(other)"
        case (true, false): return "Showing \(output)"
        case (false, true): return "Showing \(other)"
        case (false, false): return nil
        }
    }

    /// Keeps markers at either end of the domain inside the plot.
    public static let timelineInset: CGFloat = 5

    /// The one time-to-x mapping for all tracks, the interval band and the drag selection.
    public static func timelineX(for ms: UInt64, domain: ClosedRange<UInt64>, width: CGFloat) -> CGFloat {
        let plot = max(0, width - 2 * timelineInset)
        guard domain.upperBound > domain.lowerBound else { return timelineInset }
        let clamped = min(max(ms, domain.lowerBound), domain.upperBound)
        let ratio = Double(clamped - domain.lowerBound) / Double(domain.upperBound - domain.lowerBound)
        return timelineInset + CGFloat(ratio) * plot
    }

    /// The selected interval's band: at least 2 pt wide, centred on the interval, inside the plot.
    public static func intervalBand(
        _ range: ClosedRange<UInt64>,
        domain: ClosedRange<UInt64>,
        width: CGFloat
    ) -> (x: CGFloat, width: CGFloat) {
        let start = timelineX(for: range.lowerBound, domain: domain, width: width)
        let end = timelineX(for: range.upperBound, domain: domain, width: width)
        let bandWidth = max(2, end - start)
        let x = min(max(0, (start + end - bandWidth) / 2), max(0, width - bandWidth))
        return (x, bandWidth)
    }

    public static func timeRangeForBrush(
        startX: CGFloat,
        endX: CGFloat,
        width: CGFloat,
        domain: ClosedRange<UInt64>,
        minimumPixelWidth: CGFloat = 4
    ) -> ClosedRange<UInt64>? {
        let plot = width - 2 * timelineInset
        guard plot > 0, domain.upperBound > domain.lowerBound else { return nil }
        let lowX = min(max(0, min(startX, endX) - timelineInset), plot)
        let highX = min(max(0, max(startX, endX) - timelineInset), plot)
        guard highX - lowX >= minimumPixelWidth else { return nil }
        let span = Double(domain.upperBound - domain.lowerBound)
        let startMs = domain.lowerBound + UInt64((Double(lowX / plot) * span).rounded())
        let endMs = domain.lowerBound + UInt64((Double(highX / plot) * span).rounded())
        guard endMs > startMs else { return nil }
        return startMs...endMs
    }

    public static func telemetryTimeDomain(
        samples: [DiagnosticTelemetrySample],
        events: [DiagnosticTimelineEvent]
    ) -> ClosedRange<UInt64> {
        let allTimes = samples.map(\.relativeMs) + events.map(\.relativeMs)
        guard let minT = allTimes.min(), let maxT = allTimes.max() else {
            return 0...1_000
        }
        if maxT <= minT {
            return minT...(minT + 1_000)
        }
        return minT...maxT
    }

    public static func snapshotErrorBanner(
        snapshot: MemorySnapshotSummary?,
        comparison: MemorySnapshotComparison?
    ) -> String? {
        if let compError = comparison?.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !compError.isEmpty {
            return compError
        }
        if let snap = snapshot {
            if let snapError = snap.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !snapError.isEmpty {
                return snapError
            }
            let normalizedStatus = snap.status.lowercased()
            if normalizedStatus != "ok" && normalizedStatus != "complete" && normalizedStatus != "ready" && !normalizedStatus.isEmpty {
                return "Memory snapshot #\(snap.snapshotID) status: \(snap.status)."
            }
        }
        return nil
    }
}

// MARK: - Diagnostic Tools Main View

/// Visual Studio–fidelity Diagnostic Tools window with synchronized Canvas graphs
/// and Events / CPU Usage / Memory Usage tabs (`Z8Rvpp` / `Jui8b`, `V2FW4x` / `MzZww`,
/// `i7uxoJ` / `fj8Kb`, #248, #250, #251, #252).
/// The row an arrow key lands on: the neighbour of the selection, clamped to the list.
public func diagnosticListSelection<ID: Equatable>(from selected: ID?, in ids: [ID], step: Int) -> ID? {
    guard !ids.isEmpty else { return nil }
    guard let selected, let index = ids.firstIndex(of: selected) else { return ids.first }
    return ids[min(max(0, index + step), ids.count - 1)]
}

/// Takes the next key or click after a row click: Escape runs the action, anything else
/// ends the watch so Escape keeps its usual meaning there.
@MainActor
final class DiagnosticEscapeMonitor {
    private var monitor: Any?
    private weak var window: NSWindow?
    private var action: (() -> Bool)?

    func arm(in window: NSWindow?, action: @escaping () -> Bool) {
        disarm()
        self.window = window
        self.action = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { self?.consumes(event) ?? false }
            return consumed ? nil : event
        }
    }

    /// Whether the event was the awaited Escape and the action took it.
    func consumes(_ event: NSEvent) -> Bool {
        let isPlainEscape = event.type == .keyDown && event.keyCode == 53
            && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            && event.window === window
        let action = action
        disarm()
        return isPlainEscape && action?() == true
    }

    func disarm() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        action = nil
    }
}

extension View {
    /// Makes a list one focus stop: arrows move the selection and Return opens it (#882).
    fileprivate func diagnosticKeyboardList<ID: Equatable>(
        ids: [ID],
        selected: ID?,
        axis: Axis = .vertical,
        select: @escaping (ID) -> Void,
        activate: @escaping (ID) -> Void,
        expand: ((ID, Bool) -> Void)? = nil
    ) -> some View {
        focusable()
            .onMoveCommand { direction in
                let step: Int
                switch (axis, direction) {
                case (.vertical, .up), (.horizontal, .left): step = -1
                case (.vertical, .down), (.horizontal, .right): step = 1
                case (.vertical, .left), (.vertical, .right):
                    if let selected { expand?(selected, direction == .right) }
                    return
                default: return
                }
                if let next = diagnosticListSelection(from: selected, in: ids, step: step) { select(next) }
            }
            .onKeyPress(.return) {
                guard let selected, ids.contains(selected) else { return .ignored }
                activate(selected)
                return .handled
            }
    }
}

@MainActor
/// Selects a CPU frame row and opens it on double-click or Return (#833).
private struct CpuFrameActivation: ViewModifier {
    let rowID: String
    let isSelected: Bool
    let notice: String?
    let focus: FocusState<String?>.Binding
    let select: () -> Void
    let open: () -> Void

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content
                .background(isSelected ? MinkPalette.activeToolTabFill.color : Color.clear)
                .focusable()
                .focused(focus, equals: rowID)
                .onKeyPress(.return) {
                    open()
                    return .handled
                }
                .onTapGesture(count: 2, perform: open)
                .simultaneousGesture(TapGesture().onEnded {
                    focus.wrappedValue = rowID
                    select()
                })
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityAction(named: "Open Source", open)
            if let notice {
                Text(notice)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.warn.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 3)
                    .accessibilityIdentifier("debug.diagnostics.cpu.notice")
                    .onAppear { AccessibilityNotification.Announcement(notice).post() }
            }
        }
    }
}

/// A housekeeping notice under a tab's filter bar. Wraps rather than truncates.
struct DebugNoticeStrip: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            MinkIcon(.info, size: 12, tint: MinkPalette.sub.color)
            Text(text)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MinkPalette.bar.color)
    }
}

public struct DebugDiagnosticToolsView: View {
    @Bindable private var controller: DebugController

    @State private var brushStartX: CGFloat?
    @State private var brushCurrentX: CGFloat?
    @State private var expandedCpuNodeIDs: Set<String> = []
    @State private var expandedMemoryRootTypeNames: Set<String> = []
    @State private var cpuContentWidth: CGFloat = 0
    @State private var hoveredRowID: String?
    @State private var selectedCpuRowID: String?
    @State private var escapeAfterClick = DiagnosticEscapeMonitor()
    @FocusState private var focusedCpuRowID: String?

    public init(controller: DebugController) {
        self.controller = controller
    }

    /// The full retained session, widened if the selected interval reaches past it.
    private var timeDomain: ClosedRange<UInt64> {
        let session = DiagnosticFormatting.telemetryTimeDomain(
            samples: controller.telemetrySamples,
            events: controller.sessionTimelineEvents
        )
        guard let selected = controller.selectedTimeRangeMs else { return session }
        return min(session.lowerBound, selected.lowerBound)...max(session.upperBound, selected.upperBound)
    }

    private var selectedMemorySnapshot: MemorySnapshotSummary? {
        guard let id = controller.selectedMemorySnapshotID else {
            return controller.memorySnapshots.last
        }
        return controller.memorySnapshots.first { $0.snapshotID == id }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerToolbar
            MinkHairlineDivider()
            if let message = controller.perfTipIntervalMessage {
                perfTipBanner(message)
                MinkHairlineDivider()
            }
            synchronizedGraphsSection
            MinkHairlineDivider()
            detailTabStrip
            MinkHairlineDivider()
            detailTabContent
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.diagnostics.view")
        .showsClearedSession(controller)
    }

    // MARK: - Header Toolbar

    /// One row when it fits; a narrow panel moves the time range to its own row (#882).
    private var headerToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                headerTitle
                Spacer(minLength: 8)
                headerTimeRange
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) { headerTitle }
                headerTimeRange
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .frame(minHeight: MinkTypography.toolHeaderHeight + 4)
        .background(MinkPalette.bar.color)
    }

    @ViewBuilder
    private var headerTitle: some View {
            MinkIcon(.activity, size: 14, tint: MinkPalette.accent.color)
            Text("Diagnostic Tools")
                .font(MinkTypography.font(for: .groupHeading))
                .foregroundStyle(MinkPalette.ink.color)
                .fixedSize()

            // An ended session has no samples to record.
            let isRecording = controller.isTelemetryRecording
                && controller.activeSession?.stage.isTerminal != true
            Button {
                controller.toggleTelemetryRecording()
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(
                        isRecording ? .pause : .play,
                        size: 11,
                        tint: isRecording ? MinkPalette.warn.color : MinkPalette.pass.color
                    )
                    Text(isRecording ? "Pause Recording" : "Resume Recording")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .fill(MinkPalette.controlFace.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                        .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(controller.activeSession == nil)
            .accessibilityIdentifier("debug.diagnostics.recordingToggle")
    }

    @ViewBuilder
    private var headerTimeRange: some View {
            if let range = controller.selectedTimeRangeMs {
                HStack(spacing: 6) {
                    Text(
                        verbatim: "\(DiagnosticFormatting.formatTimelineTime(range.lowerBound))–\(DiagnosticFormatting.formatTimelineTime(range.upperBound)) · \(range.upperBound - range.lowerBound) ms"
                    )
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .monospaced))
                    .foregroundStyle(DiagnosticContrastStyle.chipText(isSelected: true))

                    Button {
                        controller.setSelectedTimeRange(nil)
                    } label: {
                        HStack(spacing: 3) {
                            MinkIcon(.x, size: 10, tint: DiagnosticContrastStyle.chipText(isSelected: true))
                            Text("Show Full Session")
                                .font(MinkTypography.font(for: .badge))
                                .foregroundStyle(DiagnosticContrastStyle.chipText(isSelected: true))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("debug.diagnostics.clearTimeRange")
                }
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(DiagnosticContrastStyle.chipFill(isSelected: true))
                )
            }
    }

    private func perfTipBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            MinkIcon(.info, size: 12, tint: MinkPalette.warn.color)
            Text(message)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(message)
                .accessibilityIdentifier("debug.diagnostics.perfTipIntervalMessage")
            Spacer(minLength: 4)
            Button {
                controller.dismissPerfTipIntervalMessage()
            } label: {
                MinkIcon(.x, size: 10, tint: MinkPalette.sub.color)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss message")
            .accessibilityIdentifier("debug.diagnostics.perfTipIntervalMessage.close")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(MinkPalette.bar.color)
    }

    // MARK: - Synchronized Multi-Track Graphs (Canvas)

    private var synchronizedGraphsSection: some View {
        let domain = timeDomain
        let runs = segmentTelemetryRuns(controller.telemetrySamples)
        let gaps = telemetryGapIntervals(controller.telemetrySamples)
        let maxMemoryMB = max(
            16.0,
            (controller.telemetrySamples.filter { !$0.isGap }.map(\.processMemoryMB).max() ?? 0) * 1.15
        )
        let latestSample = controller.telemetrySamples.last { !$0.isGap }

        return GeometryReader { geometry in
            let chartWidth = max(1, geometry.size.width)
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    // Track 1: Process Memory (MB) + GC ticks
                    trackHeader(
                        title: "Process Memory (MB)",
                        value: latestSample.map {
                            String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), $0.processMemoryMB)
                        } ?? "—",
                        tint: MinkPalette.accent.color
                    )
                    memoryCanvas(
                        runs: runs,
                        gaps: gaps,
                        domain: domain,
                        maxMemoryMB: maxMemoryMB
                    )
                    .frame(height: 54)
                    .accessibilityIdentifier("debug.diagnostics.memoryGraph")

                    MinkHairlineDivider()

                    // Track 2: CPU (% of all processors)
                    trackHeader(
                        title: "CPU (% of all processors)",
                        value: latestSample.map {
                            String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), $0.cpuPercent)
                        } ?? "—",
                        tint: MinkPalette.pass.color
                    )
                    cpuCanvas(
                        runs: runs,
                        gaps: gaps,
                        domain: domain
                    )
                    .frame(height: 46)
                    .accessibilityIdentifier("debug.diagnostics.cpuGraph")

                    MinkHairlineDivider()

                    // Track 3: Events marker strip
                    trackHeader(
                        title: "Events",
                        value: "\(controller.sessionTimelineEvents.count)",
                        tint: MinkPalette.warn.color
                    )
                    eventsStripCanvas(
                        events: controller.sessionTimelineEvents,
                        domain: domain
                    )
                    .frame(height: 22)
                    .accessibilityIdentifier("debug.diagnostics.eventsTrack")
                }

                // One band across all tracks: the drag preview, otherwise the selected interval.
                if let startX = brushStartX, let currentX = brushCurrentX {
                    let minX = max(0, min(startX, currentX))
                    let maxX = min(chartWidth, max(startX, currentX))
                    intervalBand(x: minX, width: max(2, maxX - minX), height: geometry.size.height)
                } else if let selected = controller.selectedTimeRangeMs {
                    let band = DiagnosticFormatting.intervalBand(selected, domain: domain, width: chartWidth)
                    intervalBand(x: band.x, width: band.width, height: geometry.size.height)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        brushStartX = value.startLocation.x
                        brushCurrentX = value.location.x
                    }
                    .onEnded { value in
                        if let range = DiagnosticFormatting.timeRangeForBrush(
                            startX: value.startLocation.x,
                            endX: value.location.x,
                            width: chartWidth,
                            domain: domain
                        ) {
                            controller.setSelectedTimeRange(range)
                        }
                        brushStartX = nil
                        brushCurrentX = nil
                    }
            )
        }
        .frame(height: 178)
        .background(MinkPalette.console.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.diagnostics.graphs")
    }

    private func intervalBand(x: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        Rectangle()
            .fill(MinkPalette.accent.color.opacity(0.18))
            .overlay(Rectangle().strokeBorder(MinkPalette.accent.color, lineWidth: 1))
            .frame(width: width, height: height)
            .offset(x: x)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func trackHeader(title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(title)
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(MinkPalette.sub.color)
            Spacer(minLength: 4)
            Text(value)
                .font(MinkTypography.font(size: 11, weight: .medium, family: .monospaced))
                .foregroundStyle(MinkPalette.ink.color)
        }
        .padding(.horizontal, 8)
        .frame(height: 18)
        .background(MinkPalette.rail.color)
    }

    private func memoryCanvas(
        runs: [[DiagnosticTelemetrySample]],
        gaps: [DiagnosticGapInterval],
        domain: ClosedRange<UInt64>,
        maxMemoryMB: Double
    ) -> some View {
        let lineColor = MinkPalette.accent.color
        let fillColor = MinkPalette.accent.color.opacity(0.18)
        let gcColor = MinkPalette.warn.color
        let gapColor = MinkPalette.muted.color.opacity(0.22)
        let gridColor = MinkPalette.line.color.opacity(0.55)

        return Canvas { context, size in
            drawHorizontalGrid(in: &context, size: size, color: gridColor)
            drawGapRegions(gaps, domain: domain, in: &context, size: size, color: gapColor)

            for run in runs {
                guard !run.isEmpty else { continue }
                var linePath = Path()
                var areaPath = Path()
                for (index, sample) in run.enumerated() {
                    let x = xPosition(for: sample.relativeMs, domain: domain, width: size.width)
                    let y = size.height - CGFloat(min(1.0, max(0.0, sample.processMemoryMB / maxMemoryMB))) * (size.height - 6) - 3
                    let pt = CGPoint(x: x, y: y)
                    if index == 0 {
                        linePath.move(to: pt)
                        areaPath.move(to: CGPoint(x: x, y: size.height))
                        areaPath.addLine(to: pt)
                    } else {
                        linePath.addLine(to: pt)
                        areaPath.addLine(to: pt)
                    }
                    if index == run.count - 1 {
                        areaPath.addLine(to: CGPoint(x: x, y: size.height))
                        areaPath.closeSubpath()
                    }
                }
                if run.count == 1, let only = run.first {
                    let x = xPosition(for: only.relativeMs, domain: domain, width: size.width)
                    let y = size.height - CGFloat(min(1.0, max(0.0, only.processMemoryMB / maxMemoryMB))) * (size.height - 6) - 3
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(lineColor))
                } else {
                    context.fill(areaPath, with: .color(fillColor))
                    context.stroke(linePath, with: .color(lineColor), lineWidth: 1.5)
                }

                // GC generation marker ticks
                for sample in run where sample.gcGeneration != nil {
                    let x = xPosition(for: sample.relativeMs, domain: domain, width: size.width)
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: 2))
                    tick.addLine(to: CGPoint(x: x + 3, y: 6))
                    tick.addLine(to: CGPoint(x: x, y: 10))
                    tick.addLine(to: CGPoint(x: x - 3, y: 6))
                    tick.closeSubpath()
                    context.fill(tick, with: .color(gcColor))
                }
            }
        }
    }

    private func cpuCanvas(
        runs: [[DiagnosticTelemetrySample]],
        gaps: [DiagnosticGapInterval],
        domain: ClosedRange<UInt64>
    ) -> some View {
        let lineColor = MinkPalette.pass.color
        let fillColor = MinkPalette.pass.color.opacity(0.16)
        let gapColor = MinkPalette.muted.color.opacity(0.22)
        let gridColor = MinkPalette.line.color.opacity(0.55)

        return Canvas { context, size in
            drawHorizontalGrid(in: &context, size: size, color: gridColor)
            drawGapRegions(gaps, domain: domain, in: &context, size: size, color: gapColor)

            for run in runs {
                guard !run.isEmpty else { continue }
                var linePath = Path()
                var areaPath = Path()
                for (index, sample) in run.enumerated() {
                    let x = xPosition(for: sample.relativeMs, domain: domain, width: size.width)
                    let ratio = min(1.0, max(0.0, sample.cpuPercent / 100.0))
                    let y = size.height - CGFloat(ratio) * (size.height - 6) - 3
                    let pt = CGPoint(x: x, y: y)
                    if index == 0 {
                        linePath.move(to: pt)
                        areaPath.move(to: CGPoint(x: x, y: size.height))
                        areaPath.addLine(to: pt)
                    } else {
                        linePath.addLine(to: pt)
                        areaPath.addLine(to: pt)
                    }
                    if index == run.count - 1 {
                        areaPath.addLine(to: CGPoint(x: x, y: size.height))
                        areaPath.closeSubpath()
                    }
                }
                if run.count == 1, let only = run.first {
                    let x = xPosition(for: only.relativeMs, domain: domain, width: size.width)
                    let ratio = min(1.0, max(0.0, only.cpuPercent / 100.0))
                    let y = size.height - CGFloat(ratio) * (size.height - 6) - 3
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(lineColor))
                } else {
                    context.fill(areaPath, with: .color(fillColor))
                    context.stroke(linePath, with: .color(lineColor), lineWidth: 1.5)
                }
            }
        }
    }

    private func eventsStripCanvas(
        events: [DiagnosticTimelineEvent],
        domain: ClosedRange<UInt64>
    ) -> some View {
        let bpColor = MinkPalette.breakpointFill.color
        let excColor = MinkPalette.fail.color
        let stepColor = MinkPalette.paused.color
        let gcColor = MinkPalette.warn.color
        let memColor = MinkPalette.accent.color
        let defaultColor = MinkPalette.sub.color

        return Canvas { context, size in
            let midY = size.height / 2
            // A failed capture is logged in Events but marks no snapshot.
            for event in events where event.category != .memorySnapshot || event.memorySnapshotId != nil {
                let x = xPosition(for: event.relativeMs, domain: domain, width: size.width)
                switch event.category {
                case .breakpoint:
                    // Diamond
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: midY - 4.5))
                    p.addLine(to: CGPoint(x: x + 4.5, y: midY))
                    p.addLine(to: CGPoint(x: x, y: midY + 4.5))
                    p.addLine(to: CGPoint(x: x - 4.5, y: midY))
                    p.closeSubpath()
                    context.fill(p, with: .color(bpColor))
                case .exception:
                    // Triangle
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: midY - 4.5))
                    p.addLine(to: CGPoint(x: x + 4.5, y: midY + 4))
                    p.addLine(to: CGPoint(x: x - 4.5, y: midY + 4))
                    p.closeSubpath()
                    context.fill(p, with: .color(excColor))
                case .step:
                    context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: midY - 3.5, width: 7, height: 7)), with: .color(stepColor))
                case .garbageCollection:
                    context.fill(Path(CGRect(x: x - 3, y: midY - 3, width: 6, height: 6)), with: .color(gcColor))
                case .memorySnapshot:
                    context.fill(Path(CGRect(x: x - 3.5, y: midY - 4.5, width: 7, height: 9)), with: .color(memColor))
                case .output, .lifecycle, .hotReload:
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: midY - 2.5, width: 5, height: 5)), with: .color(defaultColor))
                }
            }
        }
    }

    private func xPosition(for ms: UInt64, domain: ClosedRange<UInt64>, width: CGFloat) -> CGFloat {
        DiagnosticFormatting.timelineX(for: ms, domain: domain, width: width)
    }

    private func drawHorizontalGrid(in context: inout GraphicsContext, size: CGSize, color: Color) {
        var grid = Path()
        let midY = (size.height / 2).rounded() + 0.5
        grid.move(to: CGPoint(x: 0, y: midY))
        grid.addLine(to: CGPoint(x: size.width, y: midY))
        context.stroke(grid, with: .color(color), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
    }

    private func drawGapRegions(
        _ gaps: [DiagnosticGapInterval],
        domain: ClosedRange<UInt64>,
        in context: inout GraphicsContext,
        size: CGSize,
        color: Color
    ) {
        for gap in gaps {
            let startX = xPosition(for: gap.startMs, domain: domain, width: size.width)
            let endX = max(startX + 4, xPosition(for: gap.endMs, domain: domain, width: size.width))
            let rect = CGRect(x: startX, y: 0, width: endX - startX, height: size.height)
            context.fill(Path(rect), with: .color(color))

            // Subtle diagonal hatching to distinguish recording gap from 0 values.
            var hatch = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX {
                hatch.move(to: CGPoint(x: max(rect.minX, x), y: rect.maxY))
                hatch.addLine(to: CGPoint(x: min(rect.maxX, x + rect.height), y: rect.minY))
                x += 8
            }
            context.stroke(hatch, with: .color(color.opacity(1.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }
    }

    // MARK: - Detail Tab Strip

    private var detailTabStrip: some View {
        HStack(spacing: 4) {
            ForEach(DebugController.DiagnosticToolsTab.allCases) { tab in
                let isSelected = controller.activeDiagnosticTab == tab
                Button {
                    controller.activeDiagnosticTab = tab
                    switch tab {
                    case .events:
                        controller.refreshTimeline()
                    case .cpuUsage:
                        controller.refreshCPUProfile()
                    case .memoryUsage:
                        controller.refreshMemorySnapshots()
                    }
                } label: {
                    Text(tab.title)
                        .font(MinkTypography.font(
                            size: 12,
                            weight: isSelected ? .semibold : .medium,
                            family: .ui
                        ))
                        .foregroundStyle(isSelected ? MinkPalette.ink.color : MinkPalette.sub.color)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isSelected ? MinkPalette.activeToolTabFill.color : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("debug.diagnostics.tab.\(tab.rawValue)")
            }
            Spacer(minLength: 8)
            if let range = controller.selectedTimeRangeMs {
                let full = DiagnosticFormatting.scopedIntervalLabel(for: range)
                // A narrow panel keeps the interval and shortens the sentence (#996).
                ViewThatFits(in: .horizontal) {
                    Text(full).fixedSize()
                    Text(verbatim: "Scoped to \(range.upperBound - range.lowerBound) ms")
                }
                    .help(full)
                    .accessibilityLabel(full)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .accessibilityIdentifier("debug.diagnostics.scopeLabel")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(MinkPalette.bar.color)
    }

    @ViewBuilder
    private var detailTabContent: some View {
        switch controller.activeDiagnosticTab {
        case .events:
            eventsTabView
        case .cpuUsage:
            cpuUsageTabView
        case .memoryUsage:
            memoryUsageTabView
        }
    }

    // MARK: - Events Tab (#248)

    private var eventsTabView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Filter bar
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    MinkIcon(.search, size: 12, tint: MinkPalette.sub.color)
                    TextField("Search events", text: $controller.timelineSearchQuery)
                        .textFieldStyle(.plain)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityIdentifier("debug.diagnostics.events.search")
                    if !controller.timelineSearchQuery.isEmpty {
                        Button {
                            controller.timelineSearchQuery = ""
                        } label: {
                            MinkIcon(.x, size: 10, tint: MinkPalette.sub.color)
                                .frame(width: 14, height: 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("debug.diagnostics.events.search.clear")
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 22)
                .frame(maxWidth: 200)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                        .fill(MinkPalette.filterFieldBackground.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                        .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        eventFilterChip("All", active: controller.timelineCategoryFilters.isEmpty) {
                            controller.timelineCategoryFilters = []
                        }
                        .accessibilityIdentifier("debug.diagnostics.events.filter.all")
                        ForEach(DiagnosticFormatting.allEventCategories, id: \.self) { category in
                            let active = controller.timelineCategoryFilters.contains(category)
                            eventFilterChip(category.displayName, active: active) {
                                if active {
                                    controller.timelineCategoryFilters.remove(category)
                                } else {
                                    controller.timelineCategoryFilters.insert(category)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(MinkPalette.rail.color)

            if let notice = controller.timelineRetentionNotice {
                MinkHairlineDivider()
                DebugNoticeStrip(text: notice)
                    .accessibilityIdentifier("debug.diagnostics.events.evictionBanner")
            }

            MinkHairlineDivider()

            if controller.timelineEvents.isEmpty {
                let copy = DiagnosticFormatting.emptyStateCopy(
                    tab: .events,
                    state: controller.diagnosticEventsEmptyState
                )
                VStack(spacing: 6) {
                    MinkIcon(.activity, size: 18, tint: MinkPalette.muted.color)
                    Text(copy.title)
                        .font(MinkTypography.font(for: .control))
                        .foregroundStyle(MinkPalette.ink.color)
                    Text(copy.detail)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                        .multilineTextAlignment(.center)
                    if controller.diagnosticEventsEmptyState == .noFilterMatch {
                        Button("Show All") {
                            controller.timelineCategoryFilters = []
                            controller.timelineSearchQuery = ""
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("debug.diagnostics.events.empty.showAll")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("debug.diagnostics.events.empty")
            } else {
                // The pane stays beside the list at every width; a narrow panel shows it
                // once an event is selected and folds the Category column into a dot (#849).
                GeometryReader { geometry in
                    let paneWidth = Self.selectedEventPaneWidth(
                        panelWidth: geometry.size.width,
                        hasSelection: controller.selectedTimelineEvent != nil
                    )
                    let compact = geometry.size.width - paneWidth < Self.fullEventListMinimumWidth
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            eventColumnHeader(compact: compact)
                            MinkHairlineDivider()
                        ScrollViewReader { proxy in
                            ScrollView(.vertical) {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(controller.timelineEvents, id: \.id) { event in
                                        timelineEventRow(event, compact: compact)
                                    }
                                }
                            }
                            .diagnosticKeyboardList(
                                ids: controller.timelineEvents.map(\.id),
                                selected: controller.selectedTimelineEventID,
                                select: { id in
                                    controller.selectTimelineEvent(id: id)
                                    proxy.scrollTo(id)
                                },
                                activate: { id in
                                    if let event = controller.timelineEvents.first(where: { $0.id == id }) {
                                        activateTimelineEvent(event)
                                    }
                                }
                            )
                            .accessibilityIdentifier("debug.diagnostics.events.list")
                        }
                        }
                        if paneWidth > 0 {
                            Rectangle()
                                .fill(MinkPalette.line.color)
                                .frame(width: 1)
                            selectedEventPane
                                .frame(width: paneWidth)
                        }
                    }
                }
            }
        }
        // Covers the list, the pane and the search field.
        .onKeyPress(.escape) {
            guard controller.selectedTimelineEventID != nil else { return .ignored }
            controller.clearTimelineSelection()
            return .handled
        }
        .onExitCommand { controller.clearTimelineSelection() }
        .onDisappear { escapeAfterClick.disarm() }
    }

    static let fullEventListMinimumWidth: CGFloat = 420
    static let eventElapsedColumnWidth: CGFloat = 96

    static func selectedEventPaneWidth(panelWidth: CGFloat, hasSelection: Bool) -> CGFloat {
        if panelWidth >= 900 { return 300 }
        guard hasSelection else { return 0 }
        return min(300, max(180, (panelWidth * 0.4).rounded()))
    }

    private func eventFilterChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(MinkTypography.font(for: .badge))
                .foregroundStyle(DiagnosticContrastStyle.chipText(isSelected: active))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(DiagnosticContrastStyle.chipFill(isSelected: active))
                )
                .overlay(
                    Capsule()
                        .stroke(DiagnosticContrastStyle.chipBorder(isSelected: active), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func eventColumnHeader(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Time").frame(width: 68, alignment: .leading)
            Text("Elapsed").frame(width: Self.eventElapsedColumnWidth, alignment: .leading)
            if !compact {
                Text("Category").frame(width: 92, alignment: .leading)
            }
            Text("Event").frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(MinkTypography.font(for: .sectionHeader))
        .foregroundStyle(MinkPalette.sub.color)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(MinkPalette.bar.color)
    }

    private var selectedEventPane: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                Text("SELECTED EVENT")
                    .font(MinkTypography.font(for: .sectionHeader))
                    .foregroundStyle(MinkPalette.sub.color)
                if let event = controller.selectedTimelineEvent {
                    Text(event.title)
                        .font(MinkTypography.font(for: .label))
                        .foregroundStyle(MinkPalette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                    selectedEventField(
                        "Timestamp",
                        "\(DiagnosticFormatting.formatTimelineTime(event.relativeMs)) (\(DiagnosticFormatting.formatWallClock(event.timestampMs)))"
                    )
                    if let elapsed = event.elapsedMs {
                        selectedEventField("Elapsed", "\(DebugGutterOverlayHelpers.perfTipBoundText(elapsed)) wall-clock")
                    }
                    selectedEventField("Category", event.category.displayName)
                    if let thread = controller.selectedTimelineEventThread {
                        selectedEventField("Thread", thread)
                    }
                    if let memory = controller.selectedTimelineEventMemory {
                        selectedEventField("Memory", memory)
                    }
                    if let file = event.sourceFile {
                        let name = (file as NSString).lastPathComponent
                        selectedEventField("Location", event.sourceLine.map { "\(name):\($0)" } ?? name)
                    }
                    if !event.detail.isEmpty {
                        Text(event.detail)
                            .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                            .foregroundStyle(MinkPalette.sub.color)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Select an event to see its details.")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected Event")
        .accessibilityIdentifier("debug.diagnostics.events.selectedEvent")
    }

    private func selectedEventField(_ label: String, _ value: String) -> some View {
        let title = Text(label)
            .font(MinkTypography.font(for: .meta))
            .foregroundStyle(MinkPalette.sub.color)
        let detail = Text(value)
            .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
            .foregroundStyle(MinkPalette.ink.color)
        return VStack(alignment: .leading, spacing: 4) {
            // A narrow pane puts the value under its label.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title
                    Spacer(minLength: 8)
                    detail.lineLimit(1).fixedSize()
                }
                VStack(alignment: .leading, spacing: 1) {
                    title
                    detail.fixedSize(horizontal: false, vertical: true)
                }
            }
            MinkHairlineDivider()
        }
        .accessibilityElement(children: .combine)
    }

    private func timelineEventRow(_ event: DiagnosticTimelineEvent, compact: Bool) -> some View {
        let isSelected = controller.selectedTimelineEventID == event.id
        let isHovered = hoveredRowID == "ev-\(event.id)"

        return HStack(spacing: 8) {
            Text(DiagnosticFormatting.formatTimelineTime(event.relativeMs))
                .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                .foregroundStyle(isSelected ? DiagnosticContrastStyle.secondaryText(isSelected: true) : MinkPalette.gutter.color)
                .frame(width: 68, alignment: .leading)

            Text(verbatim: event.elapsedMs.map(DebugGutterOverlayHelpers.perfTipBoundText) ?? "—")
                .font(MinkTypography.font(size: 11, weight: .medium, family: .monospaced))
                .foregroundStyle(isSelected ? DiagnosticContrastStyle.primaryText(isSelected: true) : MinkPalette.pausedBadge.color)
                .lineLimit(1)
                .frame(width: Self.eventElapsedColumnWidth, alignment: .leading)

            if compact {
                Circle()
                    .fill(eventCategoryColor(event.category))
                    .frame(width: 6, height: 6)
                    .help(event.category.displayName)
                    .accessibilityLabel(event.category.displayName)
            } else {
            HStack(spacing: 4) {
                Circle()
                    .fill(eventCategoryColor(event.category))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(event.category.displayName)
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(DiagnosticContrastStyle.categoryText(isSelected: isSelected))
                    .lineLimit(1)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(isSelected ? Color.clear : eventCategoryColor(event.category).opacity(0.14))
            )
            .frame(width: 92, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(MinkTypography.font(for: .label))
                    .foregroundStyle(DiagnosticContrastStyle.primaryText(isSelected: isSelected))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(event.title)
                let snapshotNotice = controller.missingSnapshotNotice(for: event)
                if !event.detail.isEmpty || snapshotNotice != nil {
                    HStack(spacing: 0) {
                        Text(event.detail)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        // Keeps its width so the detail truncates first.
                        if let snapshotNotice {
                            Text(event.detail.isEmpty ? snapshotNotice : " · \(snapshotNotice)")
                                .lineLimit(1)
                                .layoutPriority(1)
                                .help(snapshotNotice)
                        }
                    }
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                    .foregroundStyle(DiagnosticContrastStyle.secondaryText(isSelected: isSelected))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            isSelected
                ? MinkPalette.selection.color
                : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredRowID = hovering ? "ev-\(event.id)" : (hoveredRowID == "ev-\(event.id)" ? nil : hoveredRowID)
        }
        .onTapGesture {
            activateTimelineEvent(event)
            armEscape()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            activateTimelineEvent(event)
            armEscape()
        }
        .accessibilityIdentifier("debug.diagnostics.events.row.\(event.id)")
    }

    /// A clicked row may leave focus on the panel or in the editor its stop opened,
    /// so the next Escape clears the selection from wherever focus is (#849).
    private func armEscape() {
        escapeAfterClick.arm(in: NSApp.keyWindow) { [controller] in
            guard controller.selectedTimelineEventID != nil else { return false }
            controller.clearTimelineSelection()
            return true
        }
    }

    private func activateTimelineEvent(_ event: DiagnosticTimelineEvent) {
        controller.selectTimelineEvent(id: event.id)
        // A stop with saved history opens it, which also shows its source (#851).
        if let snapshotID = event.snapshotId {
            controller.activateHistoricalSnapshot(snapshotID: snapshotID)
            return
        }
        if let file = event.sourceFile, let line = event.sourceLine {
            controller.onOpenLocation?(file, line, nil)
        }
    }

    private func eventCategoryColor(_ category: DiagnosticEventCategory) -> Color {
        switch category {
        case .breakpoint: return MinkPalette.breakpointFill.color
        case .step: return MinkPalette.paused.color
        case .exception: return MinkPalette.fail.color
        case .garbageCollection: return MinkPalette.warn.color
        case .memorySnapshot: return MinkPalette.accent.color
        case .hotReload: return MinkPalette.hotReload.color
        case .lifecycle: return MinkPalette.pass.color
        case .output: return MinkPalette.sub.color
        }
    }

    // MARK: - CPU Usage Tab (#251)

    private var cpuUsageTabView: some View {
        let snapshot = controller.cpuProfileSnapshot
        let flattened = flattenCpuCallTree(snapshot?.callTree ?? [], expandedIDs: expandedCpuNodeIDs)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    controller.toggleCPUProfiling()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(controller.isCPUProfilingRecording ? MinkPalette.fail.color : MinkPalette.sub.color)
                            .frame(width: 8, height: 8)
                        Text(controller.isCPUProfilingRecording ? "Stop CPU Profile" : "Record CPU Profile")
                            .font(MinkTypography.font(for: .label))
                            .foregroundStyle(MinkPalette.ink.color)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(controller.activeSession == nil)
                .accessibilityIdentifier("debug.diagnostics.cpu.recordToggle")

                Button {
                    controller.toggleCPUShowExternalCode()
                } label: {
                    Text(controller.cpuShowExternalCode ? "Showing External Code" : "Just My Code")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(controller.cpuShowExternalCode ? MinkPalette.accent.color : MinkPalette.sub.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                                .fill(
                                    controller.cpuShowExternalCode
                                        ? MinkPalette.accent.color.opacity(0.14)
                                        : MinkPalette.controlFace.color
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                                .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("debug.diagnostics.cpu.externalCodeToggle")

                Spacer(minLength: 8)

                if let totalSamples = snapshot?.totalSamples, totalSamples > 0 {
                    Text("\(totalSamples) samples")
                        .lineLimit(1)
                        .fixedSize()
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MinkPalette.rail.color)

            MinkHairlineDivider()

            if let error = controller.cpuProfilingError {
                HStack(spacing: 6) {
                    MinkIcon(.triangleAlert, size: 12, tint: MinkPalette.fail.color)
                    Text(error)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.diagnostics.cpu.startError")
                .onAppear { AccessibilityNotification.Announcement(error).post() }
                MinkHairlineDivider()
            }

            if let snapshot, (!snapshot.hotPaths.isEmpty || !flattened.isEmpty) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        if !snapshot.hotPaths.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Top Functions / Hot Path")
                                    .font(MinkTypography.font(for: .sectionHeader))
                                    .foregroundStyle(MinkPalette.sub.color)
                                    .padding(.horizontal, 10)

                                ForEach(snapshot.hotPaths) { node in
                                    HStack(spacing: 8) {
                                        MinkIcon(.localFireDepartment, size: 12, tint: MinkPalette.hotReload.color)
                                        Text(node.functionName)
                                            .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                                            .foregroundStyle(node.isUnresolved ? MinkPalette.muted.color : MinkPalette.ink.color)
                                            .italic(node.isUnresolved)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .help(node.functionName)
                                        Spacer(minLength: 4)
                                        Text(String(format: "%.1f%% (%.0f ms)", locale: Locale(identifier: "en_US_POSIX"), node.totalCpuPercent, node.totalCpuMs))
                                            .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .monospaced))
                                            .foregroundStyle(MinkPalette.hotReload.color)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 3)
                                    .contentShape(Rectangle())
                                    .modifier(cpuFrameActivation(node, rowID: "hot-\(node.id)"))
                                }
                            }
                            .padding(.top, 8)
                            .accessibilityIdentifier("debug.diagnostics.cpu.hotPaths")

                            MinkHairlineDivider()
                        }

                        // Call Tree header
                        HStack(spacing: 0) {
                            Text("Function Name")
                                .font(MinkTypography.font(for: .sectionHeader))
                                .foregroundStyle(MinkPalette.sub.color)
                                .padding(.horizontal, 10)
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                            Text("Total CPU")
                                .font(MinkTypography.font(for: .sectionHeader))
                                .foregroundStyle(MinkPalette.sub.color)
                                .padding(.horizontal, 6)
                                .frame(width: Self.cpuFigureColumnWidth, alignment: .trailing)
                            Text("Self CPU")
                                .font(MinkTypography.font(for: .sectionHeader))
                                .foregroundStyle(MinkPalette.sub.color)
                                .padding(.horizontal, 6)
                                .frame(width: Self.cpuFigureColumnWidth, alignment: .trailing)
                            Text("Module")
                                .font(MinkTypography.font(for: .sectionHeader))
                                .foregroundStyle(MinkPalette.sub.color)
                                .padding(.horizontal, 8)
                                .frame(width: Self.cpuModuleColumnWidth(contentWidth: cpuContentWidth), alignment: .leading)
                        }
                        .frame(height: 22)
                        .background(MinkPalette.bar.color)

                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(flattened) { row in
                                cpuCallTreeRow(row)
                            }
                        }
                        .accessibilityIdentifier("debug.diagnostics.cpu.callTree")
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cpuContentWidth = $0 }
            } else {
                let copy = DiagnosticFormatting.emptyStateCopy(
                    tab: .cpuUsage,
                    state: controller.cpuEmptyState
                )
                VStack(spacing: 6) {
                    MinkIcon(.activity, size: 20, tint: MinkPalette.muted.color)
                    Text(copy.title)
                        .font(MinkTypography.font(for: .control))
                        .foregroundStyle(MinkPalette.ink.color)
                    Text(copy.detail)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.diagnostics.cpu.empty")
            }
        }
    }

    /// Holds "100.0% · 45000 ms" on one line.
    static let cpuFigureColumnWidth: CGFloat = 132

    /// Module gives up width before the function names do (#1095).
    static func cpuModuleColumnWidth(contentWidth: CGFloat) -> CGFloat {
        min(130, max(70, contentWidth - 2 * cpuFigureColumnWidth - 220))
    }

    private func cpuCallTreeRow(_ row: FlattenedCpuProfileRow) -> some View {
        let isHovered = hoveredRowID == "cpu-\(row.id)"
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if row.hasChildren {
                    Button {
                        if row.isExpanded {
                            expandedCpuNodeIDs.remove(row.id)
                        } else {
                            expandedCpuNodeIDs.insert(row.id)
                        }
                    } label: {
                        MinkIcon(
                            row.isExpanded ? .chevronDown : .chevronRight,
                            size: 10,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityLabel(row.isExpanded ? "Collapse" : "Expand")
                } else {
                    Color.clear.frame(width: 14, height: 14)
                }

                Text(row.node.functionName)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .italic(row.node.isUnresolved)
                    .foregroundStyle(
                        row.node.isUnresolved || row.node.isExternalCode
                            ? MinkPalette.muted.color
                            : MinkPalette.ink.color
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.node.functionName)

                if row.node.isUnresolved {
                    Text("Unresolved")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.muted.color)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3)
                                .fill(MinkPalette.controlInactiveFill.color)
                        )
                }
            }
            .padding(.leading, 10 + CGFloat(row.depth) * 14)
            .padding(.trailing, 8)
            .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)

            Text(String(format: "%.1f%% · %.0f ms", locale: Locale(identifier: "en_US_POSIX"), row.node.totalCpuPercent, row.node.totalCpuMs))
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(width: Self.cpuFigureColumnWidth, alignment: .trailing)

            Text(String(format: "%.1f%% · %.0f ms", locale: Locale(identifier: "en_US_POSIX"), row.node.selfCpuPercent, row.node.selfCpuMs))
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(width: Self.cpuFigureColumnWidth, alignment: .trailing)

            Text(row.node.moduleName)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .frame(width: Self.cpuModuleColumnWidth(contentWidth: cpuContentWidth), alignment: .leading)
                .help(row.node.moduleName)
        }
        .frame(minHeight: 23)
        .background(
            isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredRowID = hovering ? "cpu-\(row.id)" : (hoveredRowID == "cpu-\(row.id)" ? nil : hoveredRowID)
        }
        .modifier(cpuFrameActivation(row.node, rowID: "tree-\(row.id)"))
        .accessibilityIdentifier("debug.diagnostics.cpu.row.\(row.id)")
    }

    private func cpuFrameActivation(_ node: CpuProfileNode, rowID: String) -> CpuFrameActivation {
        CpuFrameActivation(
            rowID: rowID,
            isSelected: selectedCpuRowID == rowID,
            notice: controller.cpuFrameNotice?.rowID == rowID ? controller.cpuFrameNotice?.message : nil,
            focus: $focusedCpuRowID,
            select: { selectedCpuRowID = rowID },
            open: {
                selectedCpuRowID = rowID
                controller.openCPUFrame(node, rowID: rowID)
            }
        )
    }

    // MARK: - Memory Usage Tab (#252)

    /// The failed request sits beside the history, or above it when there is no room.
    @ViewBuilder
    private var memorySnapshotRow: some View {
        if let failure = controller.memorySnapshotFailure {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(controller.memorySnapshots) { snapshot in
                        memorySnapshotCard(snapshot).fixedSize(horizontal: true, vertical: false)
                    }
                    memoryFailureCard(failure)
                        .frame(minWidth: 260, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                VStack(alignment: .leading, spacing: 0) {
                    memoryFailureCard(failure)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                    memorySnapshotCards
                }
            }
        } else {
            memorySnapshotCards
        }
    }

    private var memorySnapshotCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(controller.memorySnapshots) { memorySnapshotCard($0) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .diagnosticKeyboardList(
            ids: controller.memorySnapshots.map(\.snapshotID),
            selected: selectedMemorySnapshot?.snapshotID,
            axis: .horizontal,
            select: { compareMemorySnapshot($0) },
            activate: { compareMemorySnapshot($0) }
        )
        .accessibilityIdentifier("debug.diagnostics.memory.snapshots")
    }

    private func memoryFailureCard(_ failure: MemorySnapshotFailure) -> some View {
        let tint = failure.requiresRunningApp ? MinkPalette.warn.color : MinkPalette.fail.color
        return VStack(alignment: .leading, spacing: 3) {
            Text(failure.title)
                .font(MinkTypography.font(for: .label))
                .foregroundStyle(tint)
            Text(failure.detail)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(tint, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("debug.diagnostics.memory.captureFailure")
    }

    private var memoryUsageTabView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Controls bar
            HStack(spacing: 8) {
                Button {
                    controller.takeMemorySnapshot()
                } label: {
                    HStack(spacing: 4) {
                        MinkIcon(.plus, size: 12, tint: MinkPalette.ink.color)
                        Text("Take Snapshot")
                            .font(MinkTypography.font(for: .label))
                            .foregroundStyle(MinkPalette.ink.color)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .fill(MinkPalette.controlFace.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MinkMetrics.badgeCornerRadius)
                            .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(controller.activeSession == nil)
                .accessibilityIdentifier("debug.diagnostics.memory.takeSnapshot")

                HStack(spacing: 5) {
                    MinkIcon(.search, size: 12, tint: MinkPalette.sub.color)
                    TextField("Filter heap types", text: $controller.memorySearchQuery)
                        .textFieldStyle(.plain)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityIdentifier("debug.diagnostics.memory.search")
                }
                .padding(.horizontal, 7)
                .frame(height: 22)
                .frame(maxWidth: 200)
                .background(
                    RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                        .fill(MinkPalette.filterFieldBackground.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                        .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                )

                Toggle("Hide System Types", isOn: $controller.memoryHideSystemTypes)
                    .toggleStyle(.checkbox)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityIdentifier("debug.diagnostics.memory.hideSystemTypes")

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MinkPalette.rail.color)
            .onChange(of: controller.memorySnapshotFailure) { _, failure in
                guard let failure else { return }
                AccessibilityNotification.Announcement("\(failure.title). \(failure.detail)").post()
            }
            .onChange(of: controller.removedMemorySnapshotID) { _, removed in
                guard let removed else { return }
                AccessibilityNotification.Announcement(DiagnosticFormatting.removedSnapshotNotice(removed)).post()
            }

            if let errorBanner = DiagnosticFormatting.snapshotErrorBanner(
                snapshot: selectedMemorySnapshot,
                comparison: controller.memoryComparison
            ) {
                MinkHairlineDivider()
                HStack(spacing: 6) {
                    MinkIcon(.triangleAlert, size: 13, tint: MinkPalette.fail.color)
                    Text(errorBanner)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.fail.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(MinkPalette.fail.color.opacity(0.12))
                .accessibilityIdentifier("debug.diagnostics.memory.errorBanner")
            }

            if let notice = controller.memorySnapshotNotice {
                MinkHairlineDivider()
                HStack(spacing: 6) {
                    MinkIcon(.info, size: 13, tint: MinkPalette.accent.color)
                    Text(notice)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(MinkPalette.accent.color.opacity(0.10))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.diagnostics.memory.outsideIntervalNotice")
            }

            if let removed = controller.removedMemorySnapshotID {
                MinkHairlineDivider()
                DebugNoticeStrip(text: DiagnosticFormatting.removedSnapshotNotice(removed))
                    .accessibilityIdentifier("debug.diagnostics.memory.removedNotice")
            }

            if !controller.memorySnapshots.isEmpty || controller.memorySnapshotFailure != nil {
                MinkHairlineDivider()
                memorySnapshotRow
                    .background(MinkPalette.console.color)
            }

            MinkHairlineDivider()

            if let comparison = controller.memoryComparison, !comparison.rows.isEmpty {
                // A table wider than the panel scrolls sideways, so it cannot widen the
                // banners above it past the edge (#835).
                GeometryReader { proxy in
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            memoryHeapTableHeader
                            MinkHairlineDivider()
                            ScrollView(.vertical) {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(comparison.rows) { row in
                                        memoryHeapRowBlock(row)
                                    }
                                }
                            }
                            .accessibilityIdentifier("debug.diagnostics.memory.table")
                        }
                        .frame(width: max(proxy.size.width, Self.memoryHeapTableWidth(
                            scrollerStyle: NSScroller.preferredScrollerStyle)), height: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                }
                // Keyboard users cannot reach the tooltip.
                if comparison.rows.contains(where: \.inclusiveIsPartial) {
                    Text("≥ Lower bound: the traversal limit was reached.")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .accessibilityIdentifier("debug.diagnostics.memory.partialCaption")
                }
            } else if controller.memorySnapshots.isEmpty {
                let copy = DiagnosticFormatting.emptyStateCopy(
                    tab: .memoryUsage,
                    state: controller.memoryEmptyState
                )
                VStack(spacing: 6) {
                    MinkIcon(.layers, size: 20, tint: MinkPalette.muted.color)
                    Text(copy.title)
                        .font(MinkTypography.font(for: .control))
                        .foregroundStyle(MinkPalette.ink.color)
                    Text(copy.detail)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.diagnostics.memory.empty")
            } else {
                VStack(spacing: 6) {
                    MinkIcon(.layers, size: 20, tint: MinkPalette.muted.color)
                    Text("Select a snapshot to inspect the managed heap")
                        .font(MinkTypography.font(for: .control))
                        .foregroundStyle(MinkPalette.ink.color)
                    Text("Capture snapshots to inspect managed heap allocations, diffs, and retention paths to GC roots.")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.diagnostics.memory.selectSnapshot")
            }
        }
    }

    private func memorySnapshotCard(_ snapshot: MemorySnapshotSummary) -> some View {
        let isSelected = controller.selectedMemorySnapshotID == snapshot.snapshotID
        let baselines = controller.memorySnapshots.filter { $0.snapshotID < snapshot.snapshotID }

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Snapshot #\(snapshot.snapshotID)")
                    .font(MinkTypography.font(for: .sectionHeader))
                    .foregroundStyle(DiagnosticContrastStyle.primaryText(isSelected: isSelected))
                Spacer(minLength: 4)
                Text(DiagnosticFormatting.formatTimelineTime(snapshot.relativeMs))
                    .font(MinkTypography.font(size: 10.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(DiagnosticContrastStyle.secondaryText(isSelected: isSelected))
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Objects (Diff)")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(DiagnosticContrastStyle.secondaryText(isSelected: isSelected))
                    Text("\(snapshot.totalObjects) (\(DiagnosticFormatting.formatSignedCountDiff(snapshot.objectsDiff)))")
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                        .foregroundStyle(DiagnosticContrastStyle.primaryText(isSelected: isSelected))
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Heap Size (Diff)")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(DiagnosticContrastStyle.secondaryText(isSelected: isSelected))
                    Text("\(DiagnosticFormatting.formatBytes(snapshot.totalHeapBytes)) (\(DiagnosticFormatting.formatSignedBytesDiff(snapshot.heapBytesDiff)))")
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                        .foregroundStyle(DiagnosticContrastStyle.primaryText(isSelected: isSelected))
                }
            }

            if !baselines.isEmpty {
                Menu {
                    Button("No Baseline") {
                        controller.compareMemorySnapshots(snapshotID: snapshot.snapshotID, baselineID: nil)
                    }
                    ForEach(baselines) { base in
                        Button("Compare to Snapshot #\(base.snapshotID)") {
                            controller.compareMemorySnapshots(
                                snapshotID: snapshot.snapshotID,
                                baselineID: base.snapshotID
                            )
                        }
                    }
                } label: {
                    Text(
                        isSelected && controller.baselineMemorySnapshotID != nil
                            ? "Baseline: #\(controller.baselineMemorySnapshotID!)"
                            : "Compare Baseline…"
                    )
                    .font(MinkTypography.font(for: .badge))
                    .foregroundStyle(isSelected ? DiagnosticContrastStyle.primaryText(isSelected: true) : MinkPalette.link.color)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(8)
        .frame(minWidth: 210, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? MinkPalette.selection.color : MinkPalette.controlFace.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    isSelected ? MinkPalette.accent.color : MinkPalette.controlBorder.color,
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { compareMemorySnapshot(snapshot.snapshotID) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { compareMemorySnapshot(snapshot.snapshotID) }
        .accessibilityIdentifier("debug.diagnostics.memory.snapshot.\(snapshot.snapshotID)")
    }

    private func compareMemorySnapshot(_ id: UInt64) {
        // The same default baseline the card's menu offers.
        let baseline = controller.memorySnapshots.last { $0.snapshotID < id }?.snapshotID
        controller.compareMemorySnapshots(snapshotID: id, baselineID: baseline)
    }

    /// An always-visible scroll bar takes its width from the rows (#1011).
    static func memoryHeapScrollerInset(scrollerStyle: NSScroller.Style) -> CGFloat {
        scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    /// The type column's minimum, the five number columns and the scroll bar.
    static func memoryHeapTableWidth(scrollerStyle: NSScroller.Style) -> CGFloat {
        90 + 56 + 74 + 74 + 74 + 80 + memoryHeapScrollerInset(scrollerStyle: scrollerStyle)
    }

    private var memoryHeapTableHeader: some View {
        HStack(spacing: 0) {
            Text("Object Type")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
            Text("Count")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .frame(width: 56, alignment: .trailing)
            Text("Size")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .frame(width: 74, alignment: .trailing)
            Text("Inclusive")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .frame(width: 74, alignment: .trailing)
            Text("Count Diff")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .frame(width: 74, alignment: .trailing)
            Text("Size Diff")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 6)
                .frame(width: 80, alignment: .trailing)
        }
        // Keeps the headings over their columns when the rows give up room to the scroll bar.
        .padding(.trailing, Self.memoryHeapScrollerInset(scrollerStyle: NSScroller.preferredScrollerStyle))
        .frame(height: 24)
        .background(MinkPalette.bar.color)
    }

    @ViewBuilder
    private func inclusiveSizeCell(_ row: MemoryHeapTypeRow) -> some View {
        let cell = Text(DiagnosticFormatting.formatInclusiveSize(
            row.inclusiveSizeBytes, isPartial: row.inclusiveIsPartial
        ))
        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
        .foregroundStyle(MinkPalette.sub.color)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(width: 74, alignment: .trailing)

        if row.inclusiveIsPartial {
            cell
                .help(DiagnosticFormatting.inclusiveSizeTooltip(row.inclusiveSizeBytes))
                .accessibilityLabel(
                    DiagnosticFormatting.partialInclusiveSizeAccessibilityLabel(row.inclusiveSizeBytes)
                )
        } else {
            cell
        }
    }

    private func memoryHeapRowBlock(_ row: MemoryHeapTypeRow) -> some View {
        let hasRoots = !row.pathsToRoot.isEmpty
        let isExpanded = hasRoots && expandedMemoryRootTypeNames.contains(row.typeName)
        let isHovered = hoveredRowID == "mem-\(row.typeName)"

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    if hasRoots {
                        Button {
                            if isExpanded {
                                expandedMemoryRootTypeNames.remove(row.typeName)
                            } else {
                                expandedMemoryRootTypeNames.insert(row.typeName)
                            }
                        } label: {
                            MinkIcon(
                                isExpanded ? .chevronDown : .chevronRight,
                                size: 10,
                                tint: MinkPalette.sub.color
                            )
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isExpanded ? "Hide paths to root" : "Show paths to root")
                    } else {
                        Color.clear.frame(width: 14, height: 14)
                    }

                    // Short names as in Watch, on two lines if need be; the tooltip has the full one (#1096).
                    Text(DebugValueFormatting.conciseTypeName(row.typeName))
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                        .foregroundStyle(row.isSystemType ? MinkPalette.sub.color : MinkPalette.type.color)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(row.typeName)

                    if row.isNewType {
                        Text("New")
                            .font(MinkTypography.font(for: .badge))
                            .foregroundStyle(MinkPalette.pass.color)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(MinkPalette.pass.color.opacity(0.16))
                            )
                    }
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)

                Text("\(row.count)")
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 6)
                    .frame(width: 56, alignment: .trailing)

                Text(DiagnosticFormatting.formatBytes(row.shallowSizeBytes))
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 6)
                    .frame(width: 74, alignment: .trailing)

                inclusiveSizeCell(row)

                Text(DiagnosticFormatting.formatSignedCountDiff(row.countDiff))
                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                    .foregroundStyle(diffColor(row.countDiff))
                    .padding(.horizontal, 6)
                    .frame(width: 74, alignment: .trailing)

                Text(DiagnosticFormatting.formatSignedBytesDiff(row.sizeDiff))
                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                    .foregroundStyle(diffColor(row.sizeDiff))
                    .padding(.horizontal, 6)
                    .frame(width: 80, alignment: .trailing)
            }
            .frame(minHeight: 24)
            .background(isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
            .contentShape(Rectangle())
            .onHover { hovering in
                hoveredRowID = hovering ? "mem-\(row.typeName)" : (hoveredRowID == "mem-\(row.typeName)" ? nil : hoveredRowID)
            }
            .accessibilityIdentifier("debug.diagnostics.memory.row.\(row.typeName)")

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Paths to Root")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.sub.color)
                    ForEach(Array(row.pathsToRoot.enumerated()), id: \.offset) { _, path in
                        HStack(spacing: 5) {
                            MinkIcon(.arrowRight, size: 10, tint: MinkPalette.muted.color)
                            Text(path)
                                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                                .foregroundStyle(MinkPalette.code.color)
                                .lineLimit(2)
                        }
                    }
                }
                .padding(.leading, 30)
                .padding(.trailing, 10)
                .padding(.vertical, 6)
                .background(MinkPalette.rail.color.opacity(0.6))
            }
        }
    }

    private func diffColor(_ delta: Int64) -> Color {
        if delta > 0 { return MinkPalette.fail.color }
        if delta < 0 { return MinkPalette.pass.color }
        return MinkPalette.sub.color
    }
}
