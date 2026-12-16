import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Workbench documents and inspector visual snapshots")
    @MainActor
    struct WorkbenchDocumentsInspectorVisualTests {
        private let harness = VisualSnapshotHarness()
        private static let minSSIM = 0.994
        private static let maxMismatchPercent = 0.3
        private static let maxRawMismatchPercent = 2.0
        private static let workbenchMask = [CGRect(x: 0, y: 0, width: 80, height: 44)]
        private static let domain13Regions: [String: CGRect] = [
            "leftRail": CGRect(x: 0, y: 52, width: 40, height: 1072),
            "sidebar": CGRect(x: 40, y: 0, width: 264, height: 1124),
            "toolbar": CGRect(x: 304, y: 0, width: 1136, height: 52),
            "tabStrip": CGRect(x: 304, y: 52, width: 1096, height: 36),
            "breadcrumbs": CGRect(x: 304, y: 88, width: 1096, height: 31),
            "editor": CGRect(x: 304, y: 119, width: 760, height: 947),
            "inspector": CGRect(x: 1064, y: 52, width: 336, height: 1046),
            "bottomStrip": CGRect(x: 304, y: 1066, width: 1096, height: 32),
            "statusStrip": CGRect(x: 304, y: 1098, width: 1096, height: 26),
            "rightRail": CGRect(x: 1400, y: 52, width: 40, height: 1072),
        ]

        // MARK: - Behavioral unit tests

        @Test("Enhanced tab strip orders pinned tabs first, disambiguates duplicate names, and preserves tab width across dirty states")
        func enhancedTabStripOrderingHintsAndStableWidths() throws {
            let cleanOrderModels = WorkbenchDocument(
                id: "Models/Order.cs",
                fileName: "Order.cs",
                iconKind: .csharp,
                breadcrumbs: [
                    BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Api"),
                    BreadcrumbSegment(id: "f", icon: .folder, title: "Models"),
                    BreadcrumbSegment(id: "d", icon: .fileCode, title: "Order.cs", isCurrent: true),
                ],
                isDirty: false
            )
            let dirtyOrderModels = WorkbenchDocument(
                id: "Models/Order.cs",
                fileName: "Order.cs",
                iconKind: .csharp,
                breadcrumbs: cleanOrderModels.breadcrumbs,
                isDirty: true
            )
            let orderContracts = WorkbenchDocument(
                id: "Contracts/Order.cs",
                fileName: "Order.cs",
                iconKind: .csharp,
                breadcrumbs: [
                    BreadcrumbSegment(id: "p", icon: .project, title: "Harbor.Api"),
                    BreadcrumbSegment(id: "f", icon: .folder, title: "Contracts"),
                    BreadcrumbSegment(id: "d", icon: .fileCode, title: "Order.cs", isCurrent: true),
                ]
            )
            let pinnedProgram = WorkbenchDocument(
                id: "Program.cs",
                fileName: "Program.cs",
                iconKind: .csharp,
                isPinned: true
            )
            let unpinnedService = WorkbenchDocument(
                id: "OrderService.cs",
                fileName: "OrderService.cs",
                iconKind: .csharp,
                isDirty: true
            )

            // Even if the pinned document is later in the array, pinned tabs sort first.
            let cleanLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
                documents: [cleanOrderModels, orderContracts, pinnedProgram, unpinnedService],
                activeDocumentId: "Models/Order.cs"
            )
            let dirtyLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
                documents: [dirtyOrderModels, orderContracts, pinnedProgram, unpinnedService],
                activeDocumentId: "Models/Order.cs"
            )

            #expect(cleanLayouts.map(\.id) == ["Program.cs", "Models/Order.cs", "Contracts/Order.cs", "OrderService.cs"])
            #expect(cleanLayouts[0].isPinnedBoundary == true)
            #expect(cleanLayouts[1].isPinnedBoundary == false)
            #expect(cleanLayouts[1].parentHint == "Models")
            #expect(cleanLayouts[2].parentHint == "Contracts")
            #expect(cleanLayouts[3].parentHint == nil)

            // Dirty/clean state never shifts tab width or horizontal placement.
            #expect(cleanLayouts.map(\.width) == dirtyLayouts.map(\.width))
            #expect(cleanLayouts.map(\.x) == dirtyLayouts.map(\.x))
        }

        @Test("Open Documents chooser filters by name and context without closing open documents")
        func documentChooserFiltersWithoutClosingDocuments() throws {
            let state = WorkbenchDocumentChooserState.makeHarborSampleState()
            let originalCount = state.items.count
            #expect(originalCount == 9)
            #expect(state.activeDocumentId == "Models/Order.cs")
            #expect(state.selectedDocumentId == "Models/Order.cs")

            // Filter by folder context
            state.filterQuery = "Tests"
            #expect(state.filteredItems.map(\.id) == ["Tests/Program.cs", "OrderTests.cs"])
            #expect(state.items.count == originalCount)

            // Move selection within filtered subset and commit
            state.moveSelection(delta: 1)
            #expect(state.selectedDocumentId == "Tests/Program.cs")
            state.moveSelection(delta: 1)
            #expect(state.selectedDocumentId == "OrderTests.cs")
            #expect(state.commitSelection() == "OrderTests.cs")
            #expect(state.activeDocumentId == "OrderTests.cs")

            // Non-matching filter returns empty visible results without mutating open documents
            state.filterQuery = "nonexistent-file"
            #expect(state.filteredItems.isEmpty)
            #expect(state.commitSelection() == nil)
            #expect(state.items.count == originalCount)

            // Clearing filter restores all 9 open documents
            state.filterQuery = ""
            #expect(state.filteredItems.count == originalCount)
        }

        @Test("Properties inspector exposes all 20 properties with filtering, selection, choice/toggle editing, and copy path")
        func propertiesInspectorBehavioralContract() throws {
            let model = WorkbenchPropertiesModel.makeOrderModel()
            #expect(model.groups.count == 5)
            #expect(model.totalPropertyCount == 20)
            #expect(model.filteredPropertyCount == 20)
            #expect(model.selectedEntry?.id == "build.action")

            // Filtering narrows visible entries without mutating underlying groups
            model.filterQuery = "UTF-8"
            #expect(model.filteredPropertyCount == 1)
            #expect(model.filteredGroups.first?.entries.first?.id == "editor.encoding")
            #expect(model.totalPropertyCount == 20)

            model.filterQuery = "Source control"
            #expect(model.filteredGroups.map(\.id) == [.sourceControl])
            #expect(model.filteredPropertyCount == 4)

            model.filterQuery = ""
            #expect(model.filteredPropertyCount == 20)

            // Selection updates help footer entry
            model.selectEntry("symbol.references")
            #expect(model.selectedEntry?.helpTitle == "References")
            #expect(model.selectedEntry?.helpDescription.contains("references") == true)

            // Choice cycling & explicit update
            model.cycleChoice(entryID: "build.action")
            #expect(model.entry(id: "build.action")?.value.displayText == "Content")
            model.updateChoice(entryID: "editor.lineEndings", value: "CRLF")
            #expect(model.entry(id: "editor.lineEndings")?.value.displayText == "CRLF")

            // Boolean switch
            #expect(model.entry(id: "build.codeAnalysis")?.value == .toggle(true))
            model.toggleBoolean(entryID: "build.codeAnalysis")
            #expect(model.entry(id: "build.codeAnalysis")?.value == .toggle(false))
            model.setToggle(entryID: "build.codeAnalysis", isEnabled: true)
            #expect(model.entry(id: "build.codeAnalysis")?.value == .toggle(true))

            // Group collapse/expand
            #expect(!model.isGroupCollapsed(.build))
            model.toggleGroup(.build)
            #expect(model.isGroupCollapsed(.build))
            model.toggleGroup(.build)
            #expect(!model.isGroupCollapsed(.build))

            // Width clamping
            model.setInspectorWidth(100)
            #expect(model.inspectorWidth == WorkbenchPropertiesModel.minimumWidth)
            model.setInspectorWidth(900)
            #expect(model.inspectorWidth == WorkbenchPropertiesModel.maximumWidth)
            model.setInspectorWidth(336)
            #expect(model.inspectorWidth == 336)

            // Copy path and drill-down link callback
            model.copyPath(writeToPasteboard: false)
            #expect(model.lastCopiedPath == "Harbor.Api/Models/Order.cs")

            var drilledEntryID: String?
            model.onDrillDownLink = { entry in
                drilledEntryID = entry.id
            }
            model.activateLink(entryID: "file.location")
            #expect(drilledEntryID == "file.location")
            #expect(model.selectedEntryID == "file.location")
        }

        @Test("Domain 13 host exposes accessible identifiers for tabs, chooser, inspector, and collapsed bottom strip")
        func domain13AccessibilityAudit() throws {
            let chooserElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeScenarioView(.openDocumentsChooser),
                size: MinkMetrics.workbenchWindowSize
            )
            let chooserIDs = Set(chooserElements.compactMap(\.identifier))
            #expect(chooserIDs.contains("workbench.tab.Models/Order.cs"))
            #expect(chooserIDs.contains("workbench.tab.chooser"))
            #expect(chooserIDs.contains("workbench.chooser.title"))
            #expect(chooserIDs.contains("workbench.chooser.filter"))
            #expect(chooserIDs.contains("workbench.chooser.item.Models/Order.cs"))
            #expect(chooserIDs.contains("workbench.bottomPanel.expand"))
            AccessibilityAuditHelper.drainMainRunLoopStop()

            let inspectorElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeScenarioView(.propertiesResizing),
                size: MinkMetrics.workbenchWindowSize
            )
            let inspectorIDs = Set(inspectorElements.compactMap(\.identifier))
            #expect(inspectorIDs.contains("workbench.properties.title"))
            #expect(inspectorIDs.contains("workbench.properties.filter"))
            #expect(inspectorIDs.contains("workbench.properties.copyPath"))
            #expect(inspectorIDs.contains("workbench.properties.choice.build.action"))
            #expect(inspectorIDs.contains("workbench.properties.toggle.build.codeAnalysis"))
            #expect(inspectorIDs.contains("workbench.properties.widthReadout"))
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Domain 13 visual snapshots (12 targets)

        @Test("Workbench unsaved tabs dark matches reference")
        func workbenchUnsavedTabsDark() throws {
            try assertDomain13(.unsavedTabs, referenceName: "workbench-unsaved-tabs-dark", appearance: .darkAqua)
        }

        @Test("Workbench unsaved tabs light matches reference")
        func workbenchUnsavedTabsLight() throws {
            try assertDomain13(.unsavedTabs, referenceName: "workbench-unsaved-tabs-light", appearance: .aqua)
        }

        @Test("Workbench pinned tabs dark matches reference")
        func workbenchPinnedTabsDark() throws {
            try assertDomain13(.pinnedTabs, referenceName: "workbench-pinned-tabs-dark", appearance: .darkAqua)
        }

        @Test("Workbench pinned tabs light matches reference")
        func workbenchPinnedTabsLight() throws {
            try assertDomain13(.pinnedTabs, referenceName: "workbench-pinned-tabs-light", appearance: .aqua)
        }

        @Test("Workbench open documents chooser dark matches reference")
        func workbenchOpenDocumentsChooserDark() throws {
            try assertDomain13(
                .openDocumentsChooser,
                referenceName: "workbench-open-documents-chooser-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench open documents chooser light matches reference")
        func workbenchOpenDocumentsChooserLight() throws {
            try assertDomain13(
                .openDocumentsChooser,
                referenceName: "workbench-open-documents-chooser-light",
                appearance: .aqua
            )
        }

        @Test("Workbench properties hover dark matches reference")
        func workbenchPropertiesHoverDark() throws {
            try assertDomain13(
                .propertiesHover,
                referenceName: "workbench-properties-hover-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench properties hover light matches reference")
        func workbenchPropertiesHoverLight() throws {
            try assertDomain13(
                .propertiesHover,
                referenceName: "workbench-properties-hover-light",
                appearance: .aqua
            )
        }

        @Test("Workbench properties resizing dark matches reference")
        func workbenchPropertiesResizingDark() throws {
            try assertDomain13(
                .propertiesResizing,
                referenceName: "workbench-properties-resizing-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench properties resizing light matches reference")
        func workbenchPropertiesResizingLight() throws {
            try assertDomain13(
                .propertiesResizing,
                referenceName: "workbench-properties-resizing-light",
                appearance: .aqua
            )
        }

        @Test("Workbench workspace summary dark matches reference")
        func workbenchWorkspaceSummaryDark() throws {
            try assertDomain13(
                .workspaceSummary,
                referenceName: "workbench-workspace-summary-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench workspace summary light matches reference")
        func workbenchWorkspaceSummaryLight() throws {
            try assertDomain13(
                .workspaceSummary,
                referenceName: "workbench-workspace-summary-light",
                appearance: .aqua
            )
        }

        // MARK: - Helpers

        private func assertDomain13(
            _ scenario: Domain13WorkbenchScenario,
            referenceName: String,
            appearance: NSAppearance.Name,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let view = WorkbenchDocumentsInspectorHostView.makeScenarioView(scenario)
            let report = try harness.assertMatchesReference(
                view,
                referenceName: referenceName,
                size: MinkMetrics.workbenchWindowSize,
                appearance: appearance,
                maskedPointRects: Self.workbenchMask,
                namedPointRegions: Self.domain13Regions,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                maxRawMismatchPercent: Self.maxRawMismatchPercent,
                sourceLocation: sourceLocation
            )
            print(
                String(
                    format: "[visual] %@ ssim=%.4f mae=%.4f mismatch=%.4f%% raw=%.4f%%",
                    referenceName,
                    report.ssim,
                    report.meanAbsoluteError,
                    report.mismatchPercent,
                    report.rawMismatchPercent
                )
            )
        }
    }
}
