import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import SwiftUI

/// Source-count summary shown at the trailing edge of the Issues-by-source
/// panel (`FvtJX`): `2 from Roslyn   ·   1 from Build`. Providers that are
/// known to the workbench stay listed at zero after their report is cleared.
public enum WorkbenchIssuesBySourceSummary {
    public static func text(for issues: [WorkbenchDiagnostic]) -> String {
        var sources = ["Roslyn", "Build"]
        for issue in issues where !sources.contains(issue.source) {
            sources.append(issue.source)
        }
        var counts: [String: Int] = [:]
        for issue in issues {
            counts[issue.source, default: 0] += 1
        }
        return sources
            .map { "\(counts[$0] ?? 0) from \($0)" }
            .joined(separator: "   ·   ")
    }
}

private extension WorkbenchDiagnosticSeverity {
    var iconName: MinkIconName {
        switch self {
        case .error:
            return .circleX
        case .warning:
            return .triangleAlert
        case .info:
            return .info
        }
    }

    @MainActor
    var tintColor: Color {
        switch self {
        case .error:
            return MinkPalette.fail.color
        case .warning:
            return MinkPalette.warn.color
        case .info:
            return MinkPalette.link.color
        }
    }
}

/// Body of the Pencil `Workbench / Issues by source` panel (`FvtJX`,
/// `mOlId` / `y95tJD`, `blUQS` / `KV4MB`). Used by the checkpoint issues body
/// and its live adaptive counterpart so both share one column layout and one
/// selection/detail/summary model (#64).
@MainActor
public struct WorkbenchIssuesBySourceBodyView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let width: CGFloat
    public let height: CGFloat
    public let topInset: CGFloat
    public let scale: CGFloat

    public init(
        viewModel: WorkbenchViewModel,
        width: CGFloat,
        height: CGFloat,
        topInset: CGFloat,
        scale: CGFloat = 1
    ) {
        self.viewModel = viewModel
        self.width = width
        self.height = height
        self.topInset = topInset
        self.scale = scale
    }

    public var body: some View {
        let w = max(0, width)
        let h = max(0, height)
        let s = max(0.5, scale)
        let issues = viewModel.issues
        let selectedId = viewModel.selectedIssueId
        let isPanelFocused = viewModel.focusedRegion == .bottomPanel

        let rowX = 8 * s
        let rowWidth = max(0, w - 2 * rowX)
        let rowHeight = 36 * s
        let rowPitch = 38 * s
        let columnSum = (136 + 92 + 124 + 192 + 182) * s
        let messageColumn = max(0, rowWidth - columnSum)
        let severityTextX = 34 * s
        let codeX = 136 * s
        let messageX = 228 * s
        let sourceX = messageX + messageColumn
        let fileX = sourceX + 124 * s
        let rangeX = fileX + 192 * s

        let headingY = topInset + 10 * s
        let rowsTop = topInset + 35 * s
        let rowFont = MinkTypography.nsFont(size: 13 * s, weight: .medium, family: .ui)
        let rowLineHeight = MinkTypography.lineHeight(for: rowFont)
        let separatorY = max(rowsTop + rowHeight, h - 51 * s)
        let detailY = separatorY + 16 * s

        let headingFont = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let rowTextY = round((rowHeight - rowLineHeight) / 2)
        let iconSize = 15 * s
        let iconY = floor((rowHeight - iconSize) / 2)
        let textGap = 8 * s

        let detailText = viewModel.selectedIssueDetail
            ?? "Select a diagnostic to inspect its details."
        let summaryText = WorkbenchIssuesBySourceSummary.text(for: issues)
        let summaryX = max(20 * s, w - 219 * s)
        let summaryWidth = max(0, w - summaryX - 16 * s)
        let detailX = 20 * s
        let detailWidth = max(0, summaryX - detailX - 16 * s)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.console.color)
                .frame(width: w, height: max(0, h - topInset))
                .offset(x: 0, y: topInset)

            // Column headings
            WorkbenchLabel(
                text: "Severity",
                x: rowX + 12 * s,
                y: headingY,
                font: headingFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Code",
                x: rowX + codeX,
                y: headingY,
                font: headingFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Message",
                x: rowX + messageX,
                y: headingY,
                font: headingFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Source",
                x: rowX + sourceX,
                y: headingY,
                font: headingFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "File",
                x: rowX + fileX,
                y: headingY,
                font: headingFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: "Range (UTF-16)",
                x: rowX + rangeX,
                y: headingY,
                font: headingFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )

            // Diagnostic rows
            ScrollView(.vertical) {
                LazyVStack(spacing: rowPitch - rowHeight) {
                    ForEach(issues) { issue in
                        let isSelected = selectedId == issue.id
                        let tint = issue.severity.tintColor
                        let rangeWidth = max(0, rowWidth - rangeX - 12 * s)
                        let severityWidth = max(0, codeX - severityTextX - 4 * s)
                        let codeWidth = max(0, messageX - codeX - textGap)
                        let messageWidth = max(0, messageColumn - textGap)
                        let sourceWidth = max(0, 124 * s - textGap)
                        let fileWidth = max(0, 192 * s - textGap)

                        ZStack(alignment: .topLeading) {
                            if isSelected {
                                let shape = RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                                shape
                                    .fill(MinkPalette.selection.color)
                                    .frame(width: rowWidth, height: rowHeight)
                                if isPanelFocused {
                                    shape
                                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 1)
                                        .frame(width: rowWidth, height: rowHeight)
                                }
                            }

                            WorkbenchIcon(
                                issue.severity.iconName,
                                x: 12 * s,
                                y: iconY,
                                width: iconSize,
                                height: iconSize,
                                tint: tint
                            )

                            WorkbenchLabel(
                                text: issue.severity.displayName,
                                x: severityTextX,
                                y: rowTextY,
                                font: rowFont,
                                color: tint,
                                width: severityWidth,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                            WorkbenchLabel(
                                text: issue.code,
                                x: codeX,
                                y: rowTextY,
                                font: rowFont,
                                color: MinkPalette.sub.color,
                                width: codeWidth,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                            WorkbenchLabel(
                                text: issue.message,
                                x: messageX,
                                y: rowTextY,
                                font: rowFont,
                                color: MinkPalette.ink.color,
                                width: messageWidth,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                            WorkbenchLabel(
                                text: issue.source,
                                x: sourceX,
                                y: rowTextY,
                                font: rowFont,
                                color: MinkPalette.sub.color,
                                width: sourceWidth,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                            WorkbenchLabel(
                                text: issue.fileName,
                                x: fileX,
                                y: rowTextY,
                                font: rowFont,
                                color: MinkPalette.sub.color,
                                width: fileWidth,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                            WorkbenchLabel(
                                text: issue.rangeLabel,
                                x: rangeX,
                                y: rowTextY,
                                font: rowFont,
                                color: MinkPalette.sub.color,
                                width: rangeWidth,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )

                            Button {
                                viewModel.selectIssue(issue.id)
                            } label: {
                                Color.clear
                                    .frame(width: rowWidth, height: rowHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                "\(issue.severity.displayName), \(issue.code), \(issue.message), \(issue.source), \(issue.fileName), \(issue.rangeLabel)"
                            )
                            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                            .accessibilityIdentifier("workbench.issues.row.\(issue.id)")
                        }
                        .frame(width: rowWidth, height: rowHeight, alignment: .topLeading)
                        .padding(.horizontal, rowX)
                    }
                }
            }
            .frame(width: w, height: separatorY - rowsTop)
            .offset(y: rowsTop)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: max(0, w - 32 * s), height: 1)
                .offset(x: 16 * s, y: separatorY)
                .accessibilityHidden(true)

            WorkbenchLabel(
                text: detailText,
                x: detailX,
                y: detailY,
                font: rowFont,
                color: MinkPalette.ink.color,
                width: detailWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detailText)
            .accessibilityIdentifier("workbench.issues.detail")

            WorkbenchLabel(
                text: summaryText,
                x: summaryX,
                y: detailY,
                font: headingFont,
                color: MinkPalette.sub.color,
                width: summaryWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summaryText)
            .accessibilityIdentifier("workbench.issues.summary")
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }
}
