import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import SwiftUI

/// Source-count summary shown at the trailing edge of the Issues-by-source
/// panel (`FvtJX`): `2 from Roslyn   ·   1 from Build`, or severity + spelling
/// breakdown for companion/spelling diagnostics (`KLmme`/`q6JsB`, `yGZmv`/`kGBBt`).
public enum WorkbenchIssuesBySourceSummary {
    public static let companionSources: Set<String> = [
        "TypeScript", "YAML", "JSON", "HTML", "CSS", "SQL", "Spelling",
    ]

    public static func hasCompanionOrSpellingSources(in issues: [WorkbenchDiagnostic]) -> Bool {
        issues.contains { issue in
            companionSources.contains(issue.source)
                || issue.source.caseInsensitiveCompare("Spelling") == .orderedSame
                || issue.code == "SPELL"
        }
    }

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

    /// Summary of the visible rows while filters are active. Sources with no
    /// visible rows are omitted so a filtered view reads `2 from Roslyn`.
    public static func visibleText(for issues: [WorkbenchDiagnostic]) -> String {
        var sources: [String] = []
        var counts: [String: Int] = [:]
        for issue in issues {
            if counts[issue.source] == nil {
                sources.append(issue.source)
            }
            counts[issue.source, default: 0] += 1
        }
        let known = ["Roslyn", "Build", "XML", "TypeScript", "YAML", "JSON", "HTML", "CSS", "SQL", "Spelling"]
        let ordered = known.filter { (counts[$0] ?? 0) > 0 }
            + sources.filter { !known.contains($0) }
        return ordered
            .map { "\(counts[$0] ?? 0) from \($0)" }
            .joined(separator: "   ·   ")
    }

    /// Companion & spelling summary matching Pencil `KLmme`
    /// (`4 diagnostics   ·   2 errors   ·   1 warning   ·   1 info`) and `yGZmv`
    /// (`4 diagnostics   ·   1 error   ·   1 warning   ·   2 spelling`).
    public static func spellingAwareSummaryText(for issues: [WorkbenchDiagnostic]) -> String {
        let total = issues.count
        var parts = ["\(total) \(total == 1 ? "diagnostic" : "diagnostics")"]
        var errors = 0
        var warnings = 0
        var info = 0
        var spelling = 0
        for issue in issues {
            if issue.source.caseInsensitiveCompare("Spelling") == .orderedSame || issue.code == "SPELL" {
                spelling += 1
            } else {
                switch issue.severity {
                case .error: errors += 1
                case .warning: warnings += 1
                case .info: info += 1
                }
            }
        }
        if errors > 0 { parts.append("\(errors) \(errors == 1 ? "error" : "errors")") }
        if warnings > 0 { parts.append("\(warnings) \(warnings == 1 ? "warning" : "warnings")") }
        if info > 0 { parts.append("\(info) info") }
        if spelling > 0 { parts.append("\(spelling) spelling") }
        return parts.joined(separator: "   ·   ")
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
/// `mOlId` / `y95tJD`, `blUQS` / `KV4MB`, Section 38 filter states).
/// Shared by the reference checkpoint issues body and its live adaptive
/// counterpart so both use one layout and one filter/selection model.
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
        let allIssues = viewModel.issues
        let issues = viewModel.filteredIssues
        let selectedId = viewModel.selectedIssueId
        let isPanelFocused = viewModel.focusedRegion == .bottomPanel
        let showsFilterBar = viewModel.isIssuesFilterBarVisible
        let filterBarHeight = 40 * s
        let contentTop = topInset + (showsFilterBar ? filterBarHeight : 0)
        let showsEmptyState = !allIssues.isEmpty && issues.isEmpty

        let rowX = 8 * s
        let rowWidth = max(0, w - 2 * rowX)
        let showsTargetColumn = allIssues.contains { $0.target != nil || $0.framework != nil }
            || viewModel.lastClearedBuildRowsNotice != nil
        let targetColumnWidth = 148 * s
        let columnSum = (136 + 92 + 124 + 192 + 182) * s
            + (showsTargetColumn ? targetColumnWidth : 0)
        let messageColumn = max(0, rowWidth - columnSum)
        let severityTextX = 34 * s
        let codeX = 136 * s
        let messageX = 228 * s
        let sourceX = messageX + messageColumn
        let targetX = sourceX + 124 * s
        let fileX = showsTargetColumn ? targetX + targetColumnWidth : sourceX + 124 * s
        let rangeX = fileX + 192 * s

        let headingY = contentTop + (showsFilterBar ? 8 : 10) * s
        let rowsTop = headingY + 25 * s
        let rowFont = MinkTypography.nsFont(size: 13 * s, weight: .medium, family: .ui)
        let targetFont = MinkTypography.nsFont(size: 11 * s, weight: .regular, family: .ui)
        let rowLineHeight = MinkTypography.lineHeight(for: rowFont)
        let rowMetrics = Self.rowMetrics(
            height: h,
            scale: s,
            rowsTop: rowsTop,
            issueCount: issues.count,
            showsEmptyState: showsEmptyState,
            rowLineHeight: rowLineHeight
        )
        let rowHeight = rowMetrics.rowHeight
        let rowPitch = rowMetrics.rowPitch
        let separatorY = rowMetrics.separatorY
        let detailY = separatorY + 16 * s
        let rowsHeight = rowMetrics.rowsHeight

        let headingFont = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let rowTextY = round((rowHeight - rowLineHeight) / 2)
        let iconSize = 15 * s
        let iconY = floor((rowHeight - iconSize) / 2)
        let textGap = 8 * s

        let selectedIssue = viewModel.selectedIssue
        let selectedDetailText: String? = {
            guard let baseDetail = viewModel.selectedIssueDetail else { return nil }
            if let label = selectedIssue?.targetDisplayLabel,
               !label.isEmpty,
               !baseDetail.hasPrefix(label) {
                return "\(label)  ›  \(baseDetail)"
            }
            return baseDetail
        }()
        let clearedNotice = viewModel.selectedIssue == nil
            ? viewModel.lastClearedBuildRowsNotice
            : nil
        let detailText = selectedDetailText
            ?? clearedNotice?.message
            ?? "Select a diagnostic to inspect its details."
        let summaryText: String = {
            if WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: allIssues) {
                return WorkbenchIssuesBySourceSummary.spellingAwareSummaryText(
                    for: viewModel.issuesFilter.isActive ? issues : allIssues
                )
            }
            return viewModel.issuesFilter.isActive
                ? WorkbenchIssuesBySourceSummary.visibleText(for: issues)
                : WorkbenchIssuesBySourceSummary.text(for: allIssues)
        }()
        let measuredSummaryWidth = ceil(MinkTypography.measuredTextWidth(summaryText, font: headingFont))
        let summaryWidth = min(max(203 * s, measuredSummaryWidth + 4 * s), max(0, w - 36 * s))
        let summaryX = max(20 * s, w - summaryWidth - 16 * s)
        let detailX = (clearedNotice != nil ? 44 : 20) * s
        let notice = viewModel.issueNavigationNotice.flatMap { notice in
            notice.issueId == selectedId ? notice : nil
        }
        let emptyTop = contentTop + 31 * s

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.console.color)
                .frame(width: w, height: max(0, h - topInset))
                .offset(x: 0, y: topInset)

            if showsFilterBar {
                ScrollView(.horizontal, showsIndicators: false) {
                    IssueFilterBarView(viewModel: viewModel, width: max(w, 860 * s), scale: s)
                }
                .frame(width: w, height: filterBarHeight, alignment: .topLeading)
                .offset(x: 0, y: topInset)
            }

            if showsEmptyState {
                issueFilteredEmptyState(
                    width: w,
                    emptyTop: emptyTop,
                    scale: s
                )
            } else {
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
                if showsTargetColumn {
                    WorkbenchLabel(
                        text: "Target",
                        x: rowX + targetX,
                        y: headingY,
                        font: headingFont,
                        color: MinkPalette.sub.color,
                        accessibilityHidden: true
                    )
                }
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

                // Diagnostic rows (already filtered once in the view model).
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: max(0, rowPitch - rowHeight)) {
                            ForEach(issues) { issue in
                                let isSelected = selectedId == issue.id
                                let tint = issue.severity.tintColor
                                let rangeWidth = max(0, rowWidth - rangeX - 12 * s)
                                let severityWidth = max(0, codeX - severityTextX - 4 * s)
                                let codeWidth = max(0, messageX - codeX - textGap)
                                let messageWidth = max(0, messageColumn - textGap)
                                let sourceWidth = max(0, 124 * s - textGap)
                                let targetWidth = max(0, targetColumnWidth - textGap)
                                let fileWidth = max(0, 192 * s - textGap)
                                let targetLabel = issue.targetDisplayLabel ?? "—"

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
                                    if showsTargetColumn {
                                        WorkbenchLabel(
                                            text: targetLabel,
                                            x: targetX,
                                            y: rowTextY,
                                            font: targetFont,
                                            color: MinkPalette.sub.color,
                                            width: targetWidth,
                                            truncationMode: .tail,
                                            accessibilityHidden: true
                                        )
                                    }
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
                                        showsTargetColumn
                                            ? "\(issue.severity.displayName), \(issue.code), \(issue.message), \(issue.source), \(targetLabel), \(issue.fileName), \(issue.rangeLabel)"
                                            : "\(issue.severity.displayName), \(issue.code), \(issue.message), \(issue.source), \(issue.fileName), \(issue.rangeLabel)"
                                    )
                                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                                    .accessibilityIdentifier("workbench.issues.row.\(issue.id)")
                                }
                                .frame(width: rowWidth, height: rowHeight, alignment: .topLeading)
                                .padding(.horizontal, rowX)
                            }
                        }
                    }
                    .onChange(of: selectedId) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
                .frame(width: w, height: rowsHeight)
                .offset(y: rowsTop)

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: max(0, w - 32 * s), height: 1)
                    .offset(x: 16 * s, y: separatorY)
                    .accessibilityHidden(true)

                let noticeWidth: CGFloat = {
                    guard let notice else { return 0 }
                    let noticeFont = MinkTypography.nsFont(size: 13 * s, weight: .medium, family: .ui)
                    let intrinsic = 12 * s + 14 * s + 9 * s
                        + MinkTypography.measuredTextWidth(notice.title, font: noticeFont)
                        + 9 * s
                        + MinkTypography.measuredTextWidth(notice.message, font: noticeFont)
                        + 12 * s
                    return min(max(intrinsic, 501 * s), max(0, w - 36 * s))
                }()
                let noticeX = w - 18 * s - noticeWidth
                let detailWidth = notice != nil
                    ? max(0, noticeX - detailX - 16 * s)
                    : max(0, summaryX - detailX - 16 * s)

                if clearedNotice != nil {
                    WorkbenchIcon(
                        .circleCheck,
                        x: 20 * s,
                        y: separatorY + 11 * s,
                        width: 15 * s,
                        height: 15 * s,
                        tint: MinkPalette.pass.color
                    )
                }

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

                if let notice {
                    issueNavigationNoticeView(
                        notice,
                        x: noticeX,
                        y: separatorY + 8 * s,
                        width: noticeWidth,
                        height: 34 * s,
                        scale: s
                    )
                } else {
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
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }

    private static func rowMetrics(
        height h: CGFloat,
        scale s: CGFloat,
        rowsTop: CGFloat,
        issueCount: Int,
        showsEmptyState: Bool,
        rowLineHeight: CGFloat
    ) -> (rowHeight: CGFloat, rowPitch: CGFloat, separatorY: CGFloat, rowsHeight: CGFloat) {
        let separatorCandidate = h - 51 * s
        let preferredRowHeight = 36 * s
        let preferredRowPitch = 38 * s
        let minimumRowHeight = max(ceil(24 * s), rowLineHeight + ceil(8 * s))
        var rowHeight = preferredRowHeight
        var rowPitch = preferredRowPitch
        if !showsEmptyState, issueCount > 0 {
            let availableRowsHeight = max(0, separatorCandidate - rowsTop)
            let requiredHeight = CGFloat(issueCount) * preferredRowPitch
                - (preferredRowPitch - preferredRowHeight)
            if requiredHeight > availableRowsHeight, separatorCandidate > rowsTop {
                let fitted = floor(availableRowsHeight / CGFloat(issueCount))
                rowHeight = max(minimumRowHeight, min(preferredRowHeight, fitted))
                rowPitch = rowHeight
            }
        }
        let separatorY = max(rowsTop + rowHeight, separatorCandidate)
        return (
            rowHeight: rowHeight,
            rowPitch: rowPitch,
            separatorY: separatorY,
            rowsHeight: max(0, separatorY - rowsTop)
        )
    }

    @ViewBuilder
    private func issueFilteredEmptyState(
        width: CGFloat,
        emptyTop: CGFloat,
        scale s: CGFloat
    ) -> some View {
        let iconSize = 14 * s
        let title = "No matching issues"
        let message = "Try changing or clearing your filters."
        let titleFont = MinkTypography.nsFont(size: 14 * s, weight: .semibold, family: .ui)
        let messageFont = MinkTypography.nsFont(size: 13 * s, weight: .regular, family: .ui)
        let titleWidth = ceil(MinkTypography.measuredTextWidth(title, font: titleFont))
        let messageWidth = ceil(MinkTypography.measuredTextWidth(message, font: messageFont))

        WorkbenchIcon(
            .search,
            x: round((width - iconSize) / 2),
            y: emptyTop + 21 * s,
            width: iconSize,
            height: iconSize,
            tint: MinkPalette.sub.color
        )

        WorkbenchLabel(
            text: title,
            x: round((width - titleWidth) / 2),
            y: emptyTop + 43 * s,
            font: titleFont,
            color: MinkPalette.ink.color,
            width: titleWidth,
            alignment: .leading,
            accessibilityHidden: true
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityIdentifier("workbench.issues.empty.title")

        WorkbenchLabel(
            text: message,
            x: round((width - messageWidth) / 2),
            y: emptyTop + 68 * s,
            font: messageFont,
            color: MinkPalette.sub.color,
            width: messageWidth,
            alignment: .leading,
            accessibilityHidden: true
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
        .accessibilityIdentifier("workbench.issues.empty.message")

        IssueClearFiltersButton(
            label: "Clear Filters",
            filled: true,
            enabled: viewModel.issuesFilter.isActive,
            scale: s,
            identifier: "workbench.issues.empty.clear"
        ) {
            viewModel.clearIssueFilters()
        }
        .frame(
            width: ceil(MinkTypography.measuredTextWidth(
                "Clear Filters",
                font: MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
            ) + 18 * s),
            height: 26 * s
        )
        .offset(
            x: round((width - ceil(MinkTypography.measuredTextWidth(
                "Clear Filters",
                font: MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
            ) + 18 * s)) / 2),
            y: emptyTop + 92 * s
        )
    }

    @ViewBuilder
    private func issueNavigationNoticeView(
        _ notice: IssueNavigationNotice,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        scale s: CGFloat
    ) -> some View {
        let font = MinkTypography.nsFont(size: 13 * s, weight: .medium, family: .ui)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let iconSize = 14 * s
        let textY = round((height - lineHeight) / 2)
        let iconY = round((height - iconSize) / 2)
        let titleX = 35 * s
        let titleWidth = ceil(MinkTypography.measuredTextWidth(notice.title, font: font))
        let messageX = titleX + titleWidth + 9 * s
        let messageWidth = max(0, width - messageX - 12 * s)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: height)

            WorkbenchIcon(
                .triangleAlert,
                x: 12 * s,
                y: iconY,
                width: iconSize,
                height: iconSize,
                tint: MinkPalette.warn.color
            )
            WorkbenchLabel(
                text: notice.title,
                x: titleX,
                y: textY,
                font: font,
                color: MinkPalette.warn.color,
                width: titleWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: notice.message,
                x: messageX,
                y: textY,
                font: font,
                color: MinkPalette.ink.color,
                width: messageWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .offset(x: x, y: y)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(notice.title), \(notice.message)")
        .accessibilityIdentifier("workbench.issues.notice")
    }
}

// MARK: - Filter bar (`gyp1Y` / `uEjtU` / `BlxnZ`)

@MainActor
private struct IssueFilterBarView: View {
    @Bindable var viewModel: WorkbenchViewModel
    let width: CGFloat
    let scale: CGFloat
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let s = max(0.5, scale)
        let w = max(0, width)
        let font = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let barHeight = 40 * s
        let chipHeight = 26 * s
        let chipY = 7 * s
        let horizontalPadding = 20 * s
        let gap = 8 * s
        let filter = viewModel.issuesFilter

        let errorsWidth = IssueSeverityChip.width(for: .error, count: viewModel.issueCount(for: .error), isSelected: filter.severities.contains(.error), scale: s, font: font)
        let warningsWidth = IssueSeverityChip.width(for: .warning, count: viewModel.issueCount(for: .warning), isSelected: filter.severities.contains(.warning), scale: s, font: font)
        let infoWidth = IssueSeverityChip.width(for: .info, count: viewModel.issueCount(for: .info), isSelected: filter.severities.contains(.info), scale: s, font: font)
        let sourceWidth = 128 * s
        let errorsX = horizontalPadding
        let warningsX = errorsX + errorsWidth + gap
        let infoX = warningsX + warningsWidth + gap
        let sourceX = infoX + infoWidth + gap
        let searchX = sourceX + sourceWidth + gap

        let statusText = viewModel.issueCountText
        let statusWidth = max(ceil(MinkTypography.measuredTextWidth(statusText, font: font)), 1)
        let statusX = max(searchX, w - horizontalPadding - statusWidth)

        let clearLabel = "Clear Filters"
        let clearTextWidth = MinkTypography.measuredTextWidth(clearLabel, font: font)
        let clearWidth = ceil(clearTextWidth + 18 * s)
        let clearX = statusX - gap - clearWidth
        let searchWidth = max(0, clearX - gap - searchX)
        let searchTextWidth = max(0, searchWidth - 29 * s - (filter.text.isEmpty ? 9 * s : 25 * s))
        let textY = round((chipHeight - lineHeight) / 2)
        let iconY = round((chipHeight - 14 * s) / 2)
        let searchActive = isSearchFocused || !filter.text.isEmpty
        let hasCompanionSources = WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: viewModel.issues)
        let allSourcesLabel = hasCompanionSources
            ? "Sources: All (\(viewModel.availableIssueSources.count))"
            : "All Sources"
        let sourceLabel = filter.source ?? allSourcesLabel
        let sourceActive = filter.source != nil

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.console.color)
                .frame(width: w, height: barHeight)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: w, height: 1)
                .offset(y: barHeight - 1)
                .accessibilityHidden(true)

            IssueSeverityChip(
                severity: .error,
                count: viewModel.issueCount(for: .error),
                isSelected: filter.severities.contains(.error),
                scale: s
            ) {
                viewModel.toggleIssueSeverityFilter(.error)
            }
            .frame(width: errorsWidth, height: chipHeight)
            .offset(x: errorsX, y: chipY)

            IssueSeverityChip(
                severity: .warning,
                count: viewModel.issueCount(for: .warning),
                isSelected: filter.severities.contains(.warning),
                scale: s
            ) {
                viewModel.toggleIssueSeverityFilter(.warning)
            }
            .frame(width: warningsWidth, height: chipHeight)
            .offset(x: warningsX, y: chipY)

            IssueSeverityChip(
                severity: .info,
                count: viewModel.issueCount(for: .info),
                isSelected: filter.severities.contains(.info),
                scale: s
            ) {
                viewModel.toggleIssueSeverityFilter(.info)
            }
            .frame(width: infoWidth, height: chipHeight)
            .offset(x: infoX, y: chipY)

            Menu {
                Button("All Sources") {
                    viewModel.setIssueSourceFilter(nil)
                }
                ForEach(viewModel.availableIssueSources, id: \.self) { source in
                    Button {
                        viewModel.setIssueSourceFilter(source)
                    } label: {
                        if source == filter.source {
                            Label(source, systemImage: "checkmark")
                        } else {
                            Text(source)
                        }
                    }
                }
            } label: {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                        .fill(MinkPalette.bar.color)
                        .frame(width: sourceWidth, height: chipHeight)
                    RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                        .strokeBorder(
                            sourceActive ? MinkPalette.link.color : MinkPalette.line.color,
                            lineWidth: 1
                        )
                        .frame(width: sourceWidth, height: chipHeight)
                    WorkbenchLabel(
                        text: sourceLabel,
                        x: 9 * s,
                        y: textY,
                        font: font,
                        color: MinkPalette.ink.color,
                        width: max(0, sourceWidth - 18 * s - 20 * s),
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                    WorkbenchIcon(
                        .chevronDown,
                        x: sourceWidth - 9 * s - 14 * s,
                        y: iconY,
                        width: 14 * s,
                        height: 14 * s,
                        tint: MinkPalette.sub.color
                    )
                }
                .frame(width: sourceWidth, height: chipHeight, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: sourceWidth, height: chipHeight, alignment: .topLeading)
            .offset(x: sourceX, y: chipY)
            .accessibilityLabel(sourceLabel)
            .accessibilityIdentifier("workbench.issues.filter.source")

            // Search field
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(MinkPalette.canvas.color)
                    .frame(width: searchWidth, height: chipHeight)
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .strokeBorder(
                        searchActive ? MinkPalette.link.color : MinkPalette.line.color,
                        lineWidth: 1
                    )
                    .frame(width: searchWidth, height: chipHeight)
                WorkbenchIcon(
                    .search,
                    x: 9 * s,
                    y: iconY,
                    width: 14 * s,
                    height: 14 * s,
                    tint: MinkPalette.sub.color
                )
                if filter.text.isEmpty {
                    WorkbenchLabel(
                        text: "Filter issues",
                        x: 29 * s,
                        y: textY,
                        font: font,
                        color: MinkPalette.sub.color,
                        width: max(0, searchTextWidth),
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                    .allowsHitTesting(false)
                }
                TextField(
                    "",
                    text: Binding(
                        get: { viewModel.issuesFilter.text },
                        set: { viewModel.setIssueFilterText($0) }
                    )
                )
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 12 * s, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .focused($isSearchFocused)
                .frame(width: searchTextWidth, height: chipHeight)
                .offset(x: 29 * s, y: 0)
                .accessibilityLabel("Filter issues")
                .accessibilityIdentifier("workbench.issues.filter.search")

                if !filter.text.isEmpty {
                    Button {
                        viewModel.setIssueFilterText("")
                    } label: {
                        ZStack(alignment: .topLeading) {
                            Color.clear.frame(width: 22 * s, height: 22 * s)
                            WorkbenchIcon(
                                .circleX,
                                x: 4 * s,
                                y: 4 * s,
                                width: 14 * s,
                                height: 14 * s,
                                tint: MinkPalette.sub.color
                            )
                        }
                        .frame(width: 22 * s, height: 22 * s)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(
                        x: max(0, searchWidth - 27 * s),
                        y: round((chipHeight - 22 * s) / 2)
                    )
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier("workbench.issues.filter.search.clear")
                }
            }
            .frame(width: searchWidth, height: chipHeight, alignment: .topLeading)
            .offset(x: searchX, y: chipY)

            IssueClearFiltersButton(
                label: clearLabel,
                filled: false,
                enabled: filter.isActive,
                scale: s,
                identifier: "workbench.issues.filter.clear"
            ) {
                viewModel.clearIssueFilters()
            }
            .frame(width: clearWidth, height: chipHeight)
            .offset(x: clearX, y: chipY)

            WorkbenchLabel(
                text: statusText,
                x: statusX,
                y: 13 * s,
                font: font,
                color: MinkPalette.sub.color,
                width: statusWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(statusText)
            .accessibilityIdentifier("workbench.issues.filter.status")
        }
        .frame(width: w, height: barHeight, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.issues.filter.bar")
    }
}

@MainActor
private struct IssueSeverityChip: View {
    let severity: WorkbenchDiagnosticSeverity
    let count: Int
    let isSelected: Bool
    let scale: CGFloat
    let action: () -> Void

    static func label(for severity: WorkbenchDiagnosticSeverity, count: Int) -> String {
        "\(severity.filterTitle)  \(count)"
    }

    static func width(
        for severity: WorkbenchDiagnosticSeverity,
        count: Int,
        isSelected: Bool,
        scale s: CGFloat,
        font: NSFont
    ) -> CGFloat {
        let textWidth = ceil(MinkTypography.measuredTextWidth(
            label(for: severity, count: count),
            font: font
        ))
        return 9 * s + 14 * s + 6 * s + textWidth
            + (isSelected ? 6 * s + 14 * s : 0) + 9 * s
    }

    var body: some View {
        let s = max(0.5, scale)
        let font = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let text = Self.label(for: severity, count: count)
        let width = Self.width(for: severity, count: count, isSelected: isSelected, scale: s, font: font)
        let height = 26 * s
        let textY = round((height - lineHeight) / 2)
        let iconY = round((height - 14 * s) / 2)
        let textWidth = max(0, width - 29 * s - (isSelected ? 29 * s : 9 * s))
        let tint = severity.tintColor

        Button(action: action) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(isSelected ? MinkPalette.selection.color : MinkPalette.bar.color)
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .strokeBorder(
                        isSelected ? MinkPalette.link.color : MinkPalette.line.color,
                        lineWidth: 1
                    )
                WorkbenchIcon(
                    severity.iconName,
                    x: 9 * s,
                    y: iconY,
                    width: 14 * s,
                    height: 14 * s,
                    tint: tint
                )
                WorkbenchLabel(
                    text: text,
                    x: 29 * s,
                    y: textY,
                    font: font,
                    color: isSelected ? MinkPalette.ink.color : MinkPalette.sub.color,
                    width: textWidth,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                if isSelected {
                    WorkbenchIcon(
                        .check,
                        x: width - 9 * s - 14 * s,
                        y: iconY,
                        width: 14 * s,
                        height: 14 * s,
                        tint: MinkPalette.link.color
                    )
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("workbench.issues.filter.severity.\(severity.rawValue)")
    }
}

@MainActor
private struct IssueClearFiltersButton: View {
    let label: String
    let filled: Bool
    let enabled: Bool
    let scale: CGFloat
    let identifier: String
    let action: () -> Void

    var body: some View {
        let s = max(0.5, scale)
        let font = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let height = 26 * s
        let textWidth = ceil(MinkTypography.measuredTextWidth(label, font: font))
        let width = textWidth + 18 * s

        Button(action: action) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(filled ? MinkPalette.bar.color : Color.clear)
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                WorkbenchLabel(
                    text: label,
                    x: 9 * s,
                    y: round((height - lineHeight) / 2),
                    font: font,
                    color: MinkPalette.link.color,
                    width: textWidth,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Header navigation controls (`kYPiD` / `a1sOK`)

/// `Previous Issue  ·  2 of 5  ·  Next Issue` controls shown in the Issues
/// header (`jlCZh` / `VsDFR`).
@MainActor
struct WorkbenchIssueNavigationControls: View {
    @Bindable var viewModel: WorkbenchViewModel
    let scale: CGFloat

    var body: some View {
        let s = max(0.5, scale)
        let positionText = viewModel.issueNavigationPositionText

        HStack(spacing: 12 * s) {
            IssueNavigationButton(
                title: "Previous Issue",
                icon: .chevronUp,
                scale: s,
                identifier: "workbench.issues.navigation.previous"
            ) {
                viewModel.selectPreviousIssue()
            }
            Text(positionText)
                .font(MinkTypography.font(size: 12 * s, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("workbench.issues.navigation.position")
            IssueNavigationButton(
                title: "Next Issue",
                icon: .chevronDown,
                scale: s,
                identifier: "workbench.issues.navigation.next"
            ) {
                viewModel.selectNextIssue()
            }
        }
        .frame(height: 25 * s, alignment: .leading)
    }
}

@MainActor
private struct IssueNavigationButton: View {
    let title: String
    let icon: MinkIconName
    let scale: CGFloat
    let identifier: String
    let action: () -> Void

    var body: some View {
        let s = max(0.5, scale)
        let font = MinkTypography.nsFont(size: 12 * s, weight: .medium, family: .ui)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let height = 25 * s
        let textWidth = ceil(MinkTypography.measuredTextWidth(title, font: font))
        let width = 8 * s + 14 * s + 5 * s + textWidth + 8 * s
        let iconY = round((height - 14 * s) / 2)
        let textY = round((height - lineHeight) / 2)

        Button(action: action) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(MinkPalette.rail.color)
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                WorkbenchIcon(
                    icon,
                    x: 8 * s,
                    y: iconY,
                    width: 14 * s,
                    height: 14 * s,
                    tint: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: title,
                    x: 27 * s,
                    y: textY,
                    font: font,
                    color: MinkPalette.ink.color,
                    width: textWidth,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
