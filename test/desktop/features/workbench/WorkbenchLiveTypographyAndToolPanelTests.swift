import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Live editor typography and tool panels (#765, #767, #794)")
@MainActor
struct WorkbenchLiveTypographyAndToolPanelTests {
    // MARK: - Editor

    @Test
    func bottomPanelRestoresSelectionAndDraft() {
        let model = WorkbenchViewModel()
        model.bottomPanelVisible = true
        model.selectBottomPanelTab(.terminal)
        model.consoleDraft = "order.Id"
        model.focusRegion(.bottomPanel)
        model.toggleBottomPanel()
        #expect(model.focusedRegion == .editor)
        #expect(!model.visibleFocusRegions.contains(.bottomPanel))
        model.toggleBottomPanel()
        #expect(model.activeBottomPanelTab == .terminal)
        #expect(model.consoleDraft == "order.Id")
    }

    @Test("Live editor defaults to 14pt source while reference geometry stays at 15pt")
    func editorMetricsLiveAndReference() {
        let reference = WorkbenchCodeEditorView.metrics(
            usesLiveTypography: false,
            textScale: 1
        )
        #expect(reference.codePointSize == 15)
        #expect(reference.lineHeight == 20)
        #expect(reference.characterAdvance == 9)
        #expect(reference.codeLeading == 80)
        #expect(reference.caretHeight == 18)

        let live = WorkbenchCodeEditorView.metrics(
            usesLiveTypography: true,
            textScale: 1
        )
        #expect(live.codePointSize == 14)
        #expect(live.lineHeight == 20)
        #expect(abs(live.characterAdvance - 8.4) < 0.0001)
        #expect(live.codeLeading == 80)
        #expect(live.caretHeight <= live.lineHeight)
    }

    @Test("Editor rows, gutters, carets, and lenses grow with text size")
    func editorMetricsGrowWithText() {
        let base = WorkbenchCodeEditorView.metrics(usesLiveTypography: true, textScale: 1)
        let large = WorkbenchCodeEditorView.metrics(usesLiveTypography: true, textScale: 1.5)
        let font = MinkTypography.nsFont(for: .source, scale: 1.5)
        let naturalHeight = CTFontGetAscent(font) + CTFontGetDescent(font)

        #expect(large.codePointSize == 21)
        #expect(large.gutterPointSize > base.gutterPointSize)
        #expect(large.codeLensPointSize > base.codeLensPointSize)
        #expect(large.lineHeight > base.lineHeight)
        #expect(large.codeLensSpacing > base.codeLensSpacing)
        #expect(large.characterAdvance > base.characterAdvance)
        #expect(large.codeLeading > base.codeLeading)
        #expect(large.topInset > base.topInset)
        #expect(large.caretHeight > base.caretHeight)

        // Rows must be tall enough for the scaled glyph bounds so enlarged
        // text never overlaps the neighboring row.
        #expect(CGFloat(large.lineHeight) >= naturalHeight)
        #expect(large.caretHeight <= large.lineHeight)
        #expect(large.nextStatementX <= large.codeLeading)
    }

    @Test("Editor layout cache reuses geometry and invalidates when text scale changes")
    func editorLayoutCacheRespectsScale() throws {
        let cache = WorkbenchCodeEditorView.LayoutCache()
        let base = WorkbenchCodeEditorView.metrics(usesLiveTypography: true, textScale: 1)
        let large = WorkbenchCodeEditorView.metrics(usesLiveTypography: true, textScale: 1.5)
        var document = WorkbenchDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("Console.WriteLine();", .plain)]),
                CodeLine(number: 2, tokens: [SyntaxToken("return;", .plain)]),
            ]
        )

        let first = cache.layout(for: document, metrics: base)
        document.cursorColumn = 4
        document.scrollOffset = 18
        #expect(cache.layout(for: document, metrics: base) === first)

        let scaled = cache.layout(for: document, metrics: large)
        #expect(scaled !== first)
        let firstSecondTop = try #require(first.tops[2])
        let scaledSecondTop = try #require(scaled.tops[2])
        #expect(scaledSecondTop > firstSecondTop)
    }

    @Test("Editor view exposes opt-in live typography without changing existing call sites")
    func editorViewDefaults() {
        let document = WorkbenchDocument(id: "Program.cs", fileName: "Program.cs")
        let reference = WorkbenchCodeEditorView(document: document)
        #expect(reference.usesLiveTypography == false)
        #expect(reference.textScale == nil)

        let live = WorkbenchCodeEditorView(
            document: document,
            usesLiveTypography: true,
            textScale: 1.25
        )
        #expect(live.usesLiveTypography)
        #expect(live.textScale == 1.25)
    }

    // MARK: - Bottom panel

    @Test("Bottom panel live header is 28pt and grows with text")
    func bottomPanelMetrics() {
        let reference = WorkbenchBottomPanelView.layoutMetrics(
            usesLiveLayout: false,
            textScale: 1
        )
        #expect(reference.headerHeight == 36)
        #expect(reference.headerControlHeight == 23)
        #expect(reference.rowHeight == 22)

        let live = WorkbenchBottomPanelView.layoutMetrics(
            usesLiveLayout: true,
            textScale: 1
        )
        #expect(live.headerHeight == 28)
        #expect(live.headerHeight == MinkTypography.toolHeaderHeight(forTextScale: 1))
        #expect(live.headerControlHeight <= live.headerHeight)
        #expect(live.rowHeight >= 22)

        let large = WorkbenchBottomPanelView.layoutMetrics(
            usesLiveLayout: true,
            textScale: 1.5
        )
        #expect(large.headerHeight > live.headerHeight)
        #expect(large.headerControlHeight > live.headerControlHeight)
        #expect(large.rowHeight > live.rowHeight)
        #expect(large.headerControlHeight <= large.headerHeight)

        #expect(WorkbenchBottomPanelView.collapsedStripHeight == 32)
        #expect(WorkbenchBottomPanelView.collapsedStripHeight(forTextScale: 1) == 32)
        #expect(WorkbenchBottomPanelView.collapsedStripHeight(forTextScale: 1.5) > 32)
    }

    @Test("Bottom panel view defaults keep reference geometry and opt into live layout")
    func bottomPanelViewDefaults() {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        let reference = WorkbenchBottomPanelView(viewModel: vm)
        #expect(reference.usesLiveLayout == false)
        #expect(reference.textScale == nil)

        let live = WorkbenchBottomPanelView(
            viewModel: vm,
            style: .checkpointOutput,
            usesLiveLayout: true,
            textScale: 1.25
        )
        #expect(live.usesLiveLayout)
        #expect(live.textScale == 1.25)
    }

    @Test("Switching bottom panel tools renders the active surface once without duplicate headers")
    func bottomPanelActiveToolSurfaceAndNoDuplicates() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.bottomPanelVisible = true
        vm.activeBottomPanelTab = .issues
        vm.issues = WorkbenchDiagnostic.harborSample
        let selectedIssueID = try #require(vm.issues.first?.id)
        vm.selectedIssueId = selectedIssueID

        let issuesElements = AccessibilityAuditHelper.audit(
            WorkbenchBottomPanelView(
                viewModel: vm,
                style: .checkpointOutput,
                usesLiveLayout: true
            ),
            size: CGSize(width: 1096, height: 200)
        )
        let issuesIDs = issuesElements.compactMap(\.identifier)
        #expect(issuesIDs.filter { $0 == "workbench.bottomPanel.tab.build" }.count == 1)
        #expect(issuesIDs.filter { $0 == "workbench.bottomPanel.tab.issues" }.count == 1)
        #expect(issuesIDs.filter { $0 == "workbench.bottomPanel.tab.terminal" }.count == 1)
        #expect(issuesIDs.filter { $0 == "workbench.bottomPanel.tab.debugConsole" }.count == 1)
        #expect(issuesIDs.filter { $0 == "workbench.bottomPanel.close" }.count == 1)
        #expect(issuesIDs.contains("workbench.issues.detail"))
        #expect(issuesIDs.contains("workbench.issues.row.\(selectedIssueID)"))

        // Switching to Output removes the Issues body from the hierarchy
        // (hidden controls are unreachable) while preserving selection.
        vm.activeBottomPanelTab = .build
        vm.outputLines = WorkbenchCheckpointFixtures.outputLines
        #expect(vm.selectedIssueId == selectedIssueID)

        let outputElements = AccessibilityAuditHelper.audit(
            WorkbenchBottomPanelView(
                viewModel: vm,
                style: .checkpointOutput,
                usesLiveLayout: true
            ),
            size: CGSize(width: 1096, height: 200)
        )
        let outputIDs = outputElements.compactMap(\.identifier)
        #expect(outputIDs.filter { $0 == "workbench.bottomPanel.tab.build" }.count == 1)
        #expect(outputIDs.filter { $0 == "workbench.bottomPanel.tab.issues" }.count == 1)
        #expect(outputIDs.filter { $0 == "workbench.bottomPanel.close" }.count == 1)
        #expect(!outputIDs.contains("workbench.issues.detail"))
        #expect(!outputIDs.contains("workbench.issues.row.\(selectedIssueID)"))
        #expect(vm.selectedIssueId == selectedIssueID)
    }

    // MARK: - Properties inspector

    @Test("Properties live header is 28pt and rows, groups, and help footer grow with text")
    func propertiesMetrics() {
        let reference = WorkbenchPropertiesInspectorView.Metrics(
            width: 336,
            isCompact: false
        )
        #expect(reference.headerHeight == 36)
        #expect(reference.groupHeaderHeight == 42)
        #expect(reference.rowHeight == 29)
        #expect(reference.helpFooterHeight == 103)

        let live = WorkbenchPropertiesInspectorView.Metrics.layoutMetrics(
            width: 336,
            usesLiveLayout: true,
            textScale: 1
        )
        #expect(live.headerHeight == 28)
        #expect(live.headerHeight == MinkTypography.toolHeaderHeight(forTextScale: 1))
        #expect(live.bodyTop > live.filterBarY + live.filterBarHeight)
        #expect(live.documentSubtitleY > live.documentNameY)
        #expect(live.rowHeight >= MinkTypography.lineHeight(for: live.valueFont))
        #expect(live.helpFooterHeight >= 103)

        let large = WorkbenchPropertiesInspectorView.Metrics.layoutMetrics(
            width: 336,
            usesLiveLayout: true,
            textScale: 1.5
        )
        #expect(large.headerHeight > live.headerHeight)
        #expect(large.groupHeaderHeight > live.groupHeaderHeight)
        #expect(large.rowHeight > live.rowHeight)
        #expect(large.helpFooterHeight > live.helpFooterHeight)
        #expect(large.rowHeight >= MinkTypography.lineHeight(for: large.valueFont))
        #expect(large.filterBarHeight > live.filterBarHeight)
        #expect(large.bodyTop > live.bodyTop)
        #expect(large.documentTextWidth > 0)
        #expect(large.labelWidth != nil && large.valuePlainWidth != nil)
    }

    @Test("Properties view defaults preserve reference geometry and opt into live layout")
    func propertiesViewDefaults() {
        let model = WorkbenchPropertiesModel.makeOrderModel(width: 336)
        let reference = WorkbenchPropertiesInspectorView(model: model)
        #expect(reference.usesLiveLayout == false)
        #expect(reference.textScale == nil)

        let live = WorkbenchPropertiesInspectorView(
            model: model,
            usesLiveLayout: true,
            textScale: 1.25
        )
        #expect(live.usesLiveLayout)
        #expect(live.textScale == 1.25)
    }

    @Test("Properties inspector exposes one header and action set while keeping selection")
    func propertiesLiveAccessibilityAndFocusTargets() {
        let model = WorkbenchPropertiesModel.makeOrderModel(width: 336)
        model.selectEntry("symbol.references")

        let elements = AccessibilityAuditHelper.audit(
            WorkbenchPropertiesInspectorView(
                model: model,
                usesLiveLayout: true,
                textScale: 1
            ),
            size: CGSize(width: 336, height: 1046)
        )
        let identifiers = elements.compactMap(\.identifier)

        for identifier in [
            "workbench.properties.title",
            "workbench.properties.more",
            "workbench.properties.close",
            "workbench.properties.filter",
            "workbench.properties.filterOptions",
            "workbench.properties.copyPath",
            "workbench.properties.documentName",
            "workbench.properties.documentPath",
            "workbench.properties.choice.build.action",
            "workbench.properties.toggle.build.codeAnalysis",
        ] {
            #expect(identifiers.filter { $0 == identifier }.count == 1, "\(identifier)")
        }
        #expect(model.selectedEntryID == "symbol.references")
        #expect(model.selectedEntry?.helpTitle == "References")
    }
}
