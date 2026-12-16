import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Workbench visual snapshots")
    @MainActor
    struct WorkbenchVisualTests {
    private let harness = VisualSnapshotHarness()
    private static let toolbarMinSSIM = 0.995
    private static let toolbarMaxMismatchPercent = 0.3
    private static let toolbarMaxRawMismatchPercent = 1.5
    private static let workbenchNoFileMinSSIM = 0.996
    private static let workbenchNoFileMaxMismatchPercent = 0.3
    private static let workbenchNoFileMaxRawMismatchPercent = 0.6
    private static let workbenchMinSSIM = 0.994
    private static let workbenchMaxMismatchPercent = 0.3
    private static let workbenchMaxRawMismatchPercent = 2.0
    private static let toolbarSize = CGSize(width: 1136, height: 52)
    private static let workbenchMask = [CGRect(x: 0, y: 0, width: 80, height: 44)]
    private static let workbenchRegions: [String: CGRect] = [
        "leftRail": CGRect(x: 0, y: 52, width: 40, height: 1072),
        "sidebar": CGRect(x: 40, y: 0, width: 264, height: 1124),
        "toolbar": CGRect(x: 304, y: 0, width: 1136, height: 52),
        "tabStrip": CGRect(x: 304, y: 52, width: 1096, height: 36),
        "breadcrumbs": CGRect(x: 304, y: 88, width: 1096, height: 31),
        "editor": CGRect(x: 304, y: 119, width: 1096, height: 778),
        "bottomPanel": CGRect(x: 304, y: 897, width: 1096, height: 201),
        "statusStrip": CGRect(x: 304, y: 1098, width: 1096, height: 26),
        "rightRail": CGRect(x: 1400, y: 52, width: 40, height: 1072),
    ]

    // MARK: - Toolbar targets

    @Test("Toolbar ready dark matches reference")
    func toolbarReadyDark() throws {
        try assertToolbar(.ready, appearanceName: "dark", appearance: .darkAqua)
    }

    @Test("Toolbar ready light matches reference")
    func toolbarReadyLight() throws {
        try assertToolbar(.ready, appearanceName: "light", appearance: .aqua)
    }

    @Test("Toolbar running dark matches reference")
    func toolbarRunningDark() throws {
        try assertToolbar(.running, appearanceName: "dark", appearance: .darkAqua)
    }

    @Test("Toolbar running light matches reference")
    func toolbarRunningLight() throws {
        try assertToolbar(.running, appearanceName: "light", appearance: .aqua)
    }

    @Test("Toolbar paused dark matches reference")
    func toolbarPausedDark() throws {
        try assertToolbar(.paused, appearanceName: "dark", appearance: .darkAqua)
    }

    @Test("Toolbar paused light matches reference")
    func toolbarPausedLight() throws {
        try assertToolbar(.paused, appearanceName: "light", appearance: .aqua)
    }

    // MARK: - Workbench targets

    @Test("Workbench no-file dark matches reference")
    func workbenchNoFileDark() throws {
        try assertWorkbench(.noFile, referenceState: "no-file", appearanceName: "dark", appearance: .darkAqua)
    }

    @Test("Workbench no-file light matches reference")
    func workbenchNoFileLight() throws {
        try assertWorkbench(.noFile, referenceState: "no-file", appearanceName: "light", appearance: .aqua)
    }

    @Test("Workbench debug dark matches reference")
    func workbenchDebugDark() throws {
        try assertWorkbench(.debug, referenceState: "debug", appearanceName: "dark", appearance: .darkAqua)
    }

    @Test("Workbench debug light matches reference")
    func workbenchDebugLight() throws {
        try assertWorkbench(.debug, referenceState: "debug", appearanceName: "light", appearance: .aqua)
    }

    @Test("Workbench file-view dark matches reference")
    func workbenchFileViewDark() throws {
        try assertWorkbench(.fileView, referenceState: "file-view", appearanceName: "dark", appearance: .darkAqua)
    }

    @Test("Workbench file-view light matches reference")
    func workbenchFileViewLight() throws {
        try assertWorkbench(.fileView, referenceState: "file-view", appearanceName: "light", appearance: .aqua)
    }

    // MARK: - Accessibility

    @Test("Workbench exposes accessible labels for primary controls (#803)")
    func workbenchAccessibilityLabels() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let elements = AccessibilityAuditHelper.audit(
            WorkbenchView(viewModel: vm),
            size: MinkMetrics.workbenchWindowSize
        )

        #expect(elements.isEmpty == false)

        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.tab.OrderService.cs"))
        #expect(identifiers.contains("workbench.sidebar.filter"))
        #expect(identifiers.contains("workbench.sidebar.toggle"))
        #expect(identifiers.contains("workbench.rail.explorer"))
        #expect(identifiers.contains("workbench.toolbar.run"))
        #expect(identifiers.contains("workbench.toolbar.search"))
        #expect(identifiers.contains("workbench.bottomPanel.tab.debugConsole"))
        #expect(identifiers.contains("workbench.status.build"))

        let labels = elements.compactMap(\.label)
        #expect(labels.contains { $0.contains("OrderService.cs") })
        #expect(labels.contains { $0.contains("Explorer") })
    }

    // MARK: - Responsive layout & chrome tests

    @Test("Workbench without window chrome fits cleanly at 1280x800 and clears traffic lights when sidebar is collapsed")
    func workbenchResponsiveLayoutAt1280x800() throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
        let size = CGSize(width: 1280, height: 800)
        let helper = AccessibilityAuditHelper(
            rootView: WorkbenchView(viewModel: vm, showsWindowChrome: false),
            size: size
        )
        let windowFrame = helper.window.frame
        let elements = helper.snapshotElements()
        helper.window.orderOut(nil)
        helper.window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()

        let byID = Dictionary(
            elements.compactMap { elem in elem.identifier.map { ($0, elem) } },
            uniquingKeysWith: { first, _ in first }
        )

        let expectedIDs = [
            "workbench.rail.explorer",
            "workbench.rail.debug",
            "workbench.rail.settings",
            "workbench.rail.properties",
            "workbench.rail.tests",
            "workbench.rail.extensions",
            "workbench.rail.dockToRight",
            "workbench.sidebar.filter",
            "workbench.toolbar.back",
            "workbench.toolbar.run",
            "workbench.toolbar.search",
            "workbench.tab.OrderService.cs",
            "workbench.bottomPanel.evaluate",
            "workbench.status.build",
            "workbench.status.metrics",
        ]

        for id in expectedIDs {
            let elem = try #require(byID[id], "Missing element \(id) at 1280x800")
            #expect(elem.frame.width > 0 && elem.frame.height > 0, "Zero-sized element \(id)")
            #expect(elem.frame.minX >= windowFrame.minX - 2, "\(id) overflows leading edge")
            #expect(elem.frame.maxX <= windowFrame.maxX + 2, "\(id) overflows trailing edge")
            #expect(elem.frame.minY >= windowFrame.minY - 2, "\(id) overflows bottom edge")
            #expect(elem.frame.maxY <= windowFrame.maxY + 2, "\(id) overflows top edge")
        }

        // Right rail Tests & Extensions stay cleanly above Dock-to-Right (AppKit Y increases upward)
        let testsElem = try #require(byID["workbench.rail.tests"])
        let extElem = try #require(byID["workbench.rail.extensions"])
        let dockElem = try #require(byID["workbench.rail.dockToRight"])
        #expect(testsElem.frame.minY >= extElem.frame.maxY - 2)
        #expect(extElem.frame.minY >= dockElem.frame.maxY - 2)

        // Left rail Debug stays cleanly above Settings
        let debugElem = try #require(byID["workbench.rail.debug"])
        let settingsElem = try #require(byID["workbench.rail.settings"])
        #expect(debugElem.frame.minY >= settingsElem.frame.maxY - 2)

        // Toolbar pill/controls never overlap Search
        let runElem = try #require(byID["workbench.toolbar.run"])
        let searchElem = try #require(byID["workbench.toolbar.search"])
        #expect(runElem.frame.maxX < searchElem.frame.minX)

        // When sidebar is collapsed without window chrome, toolbar leading controls clear macOS traffic lights (x >= 80pt)
        vm.toggleSidebar()
        #expect(!vm.isSidebarVisible)
        let collapsedHelper = AccessibilityAuditHelper(
            rootView: WorkbenchView(viewModel: vm, showsWindowChrome: false),
            size: size
        )
        let collapsedWindowFrame = collapsedHelper.window.frame
        let collapsedElements = collapsedHelper.snapshotElements()
        collapsedHelper.window.orderOut(nil)
        collapsedHelper.window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()

        let backButton = try #require(
            collapsedElements.first { $0.identifier == "workbench.toolbar.back" }
        )
        let backWindowX = backButton.frame.minX - collapsedWindowFrame.minX
        #expect(backWindowX >= 80, "Back chevron at \(backWindowX)pt overlaps traffic lights (<80pt)")
    }

    @Test("Empty toolbar metadata hides branch and target/destination placeholders cleanly")
    func emptyToolbarMetadataHidesPlaceholders() throws {
        let vm = WorkbenchViewModel()
        vm.workspaceTitle = "Scratch"
        vm.branchName = ""
        vm.targetName = ""
        vm.destinationName = ""

        let elements = AccessibilityAuditHelper.audit(
            WorkbenchToolbarView(viewModel: vm),
            size: Self.toolbarSize
        )
        let identifiers = Set(elements.compactMap(\.identifier))

        #expect(!identifiers.contains("workbench.toolbar.branch"))
        #expect(!identifiers.contains("workbench.toolbar.target"))
        #expect(!identifiers.contains("workbench.toolbar.destination"))
        #expect(identifiers.contains("workbench.toolbar.config.debug"))
        #expect(identifiers.contains("workbench.toolbar.config.release"))
        #expect(identifiers.contains("workbench.toolbar.run"))
        #expect(identifiers.contains("workbench.toolbar.search"))
    }

    @Test("Non-C# tabs resolve semantic file icons and render cleanly")
    func nonCSharpTabIconsRenderCleanly() throws {
        #expect(WorkbenchTabStripView.iconName(for: .braces) == .braces)
        #expect(WorkbenchTabStripView.iconName(for: .fileText) == .fileText)
        #expect(WorkbenchTabStripView.iconName(for: .fileCode) == .fileCode)
        #expect(WorkbenchTabStripView.iconName(for: .project) == .box)
        #expect(WorkbenchTabStripView.iconName(for: .solution) == .layers)
        #expect(WorkbenchTabStripView.iconName(for: .flask) == .flaskConical)

        let vm = WorkbenchViewModel()
        let jsonDoc = WorkbenchDocument(
            id: "appsettings.json",
            fileName: "appsettings.json",
            iconKind: .braces,
            language: "JSON"
        )
        let readmeDoc = WorkbenchDocument(
            id: "README.md",
            fileName: "README.md",
            iconKind: .fileText,
            language: "Markdown"
        )
        vm.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [
                jsonDoc.id: jsonDoc,
                readmeDoc.id: readmeDoc,
            ]
        )
        vm.openDocument(jsonDoc.id)
        vm.openDocument(readmeDoc.id)

        let elements = AccessibilityAuditHelper.audit(
            WorkbenchTabStripView(viewModel: vm),
            size: CGSize(width: 800, height: 36)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.tab.appsettings.json"))
        #expect(identifiers.contains("workbench.tab.README.md"))
    }

    @Test("Breadcrumb bar computes dynamic non-overlapping layouts for varied segment counts and lengths")
    func breadcrumbDynamicLayoutHandlesVariedSegments() throws {
        // Empty path
        #expect(WorkbenchBreadcrumbBarView.computeLayouts(for: []).isEmpty)

        // Single segment
        let single = [BreadcrumbSegment(id: "only", icon: .fileCode, title: "Program.cs", isCurrent: true)]
        let singleLayout = WorkbenchBreadcrumbBarView.computeLayouts(for: single)
        #expect(singleLayout.count == 1)
        #expect(singleLayout[0].iconX == 15)
        #expect(singleLayout[0].chevronX == nil)

        // Varied long 7-segment path: every segment is strictly monotonic with non-overlapping chevrons
        let varied: [BreadcrumbSegment] = [
            BreadcrumbSegment(id: "0", icon: .project, title: "Contoso.Enterprise.Payments.Api"),
            BreadcrumbSegment(id: "1", icon: .folder, title: "Infrastructure"),
            BreadcrumbSegment(id: "2", icon: .folder, title: "Serialization"),
            BreadcrumbSegment(id: "3", icon: .fileCode, title: "CheckoutTransactionProcessor.cs"),
            BreadcrumbSegment(id: "4", icon: .symbol, title: "CheckoutTransactionProcessor"),
            BreadcrumbSegment(id: "5", icon: .method, title: "ProcessBatchAsync"),
            BreadcrumbSegment(id: "6", icon: .braces, title: "ValidateLineItems", isCurrent: true),
        ]
        let variedLayouts = WorkbenchBreadcrumbBarView.computeLayouts(for: varied)
        #expect(variedLayouts.count == varied.count)
        for index in 0..<(variedLayouts.count - 1) {
            let current = variedLayouts[index]
            let next = variedLayouts[index + 1]
            let chevronX = try #require(current.chevronX)
            #expect(chevronX > current.textX + current.textWidth)
            #expect(next.iconX > chevronX + 11)
        }
        #expect(variedLayouts.last?.chevronX == nil)

        // Harbor 5-segment path matches Pencil's exact X coordinates
        let harborDoc = try #require(SampleHarborWorkspace.makeViewModel(for: .debug).activeDocument)
        let harborLayouts = WorkbenchBreadcrumbBarView.computeLayouts(for: harborDoc.breadcrumbs)
        #expect(harborLayouts.map(\.iconX) == [15, 131, 230, 380, 514])

        // Breadcrumb icons match Pencil's Mink / Breadcrumbs spec (.method renders .braces, not .circleDot)
        #expect(WorkbenchBreadcrumbBarView.iconName(for: .project) == .box)
        #expect(WorkbenchBreadcrumbBarView.iconName(for: .folder) == .folder)
        #expect(WorkbenchBreadcrumbBarView.iconName(for: .fileCode) == .fileCode)
        #expect(WorkbenchBreadcrumbBarView.iconName(for: .symbol) == .circleDot)
        #expect(WorkbenchBreadcrumbBarView.iconName(for: .method) == .braces)
        #expect(WorkbenchBreadcrumbBarView.iconName(for: .braces) == .braces)
    }

    // MARK: - Helpers

    private func assertToolbar(
        _ state: ToolbarRunState,
        appearanceName: String,
        appearance: NSAppearance.Name
    ) throws {
        let vm = SampleHarborWorkspace.makeToolbarViewModel(runState: state, buildConfiguration: .debug)
        let view = WorkbenchToolbarView(viewModel: vm)
        let referenceName = "toolbar-\(state.rawValue)-\(appearanceName)"
        let report = try harness.assertMatchesReference(
            view,
            referenceName: referenceName,
            size: Self.toolbarSize,
            appearance: appearance,
            minSSIM: Self.toolbarMinSSIM,
            maxMismatchPercent: Self.toolbarMaxMismatchPercent,
            maxRawMismatchPercent: Self.toolbarMaxRawMismatchPercent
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

    private func assertWorkbench(
        _ state: SampleHarborWorkspace.State,
        referenceState: String,
        appearanceName: String,
        appearance: NSAppearance.Name
    ) throws {
        let vm = SampleHarborWorkspace.makeViewModel(for: state)
        let view = WorkbenchView(viewModel: vm)
        let referenceName = "workbench-\(referenceState)-\(appearanceName)"
        let minSSIM = state == .noFile ? Self.workbenchNoFileMinSSIM : Self.workbenchMinSSIM
        let maxMismatchPercent = state == .noFile
            ? Self.workbenchNoFileMaxMismatchPercent
            : Self.workbenchMaxMismatchPercent
        let maxRawMismatchPercent = state == .noFile
            ? Self.workbenchNoFileMaxRawMismatchPercent
            : Self.workbenchMaxRawMismatchPercent
        let report = try harness.assertMatchesReference(
            view,
            referenceName: referenceName,
            size: MinkMetrics.workbenchWindowSize,
            appearance: appearance,
            maskedPointRects: Self.workbenchMask,
            namedPointRegions: Self.workbenchRegions,
            minSSIM: minSSIM,
            maxMismatchPercent: maxMismatchPercent,
            maxRawMismatchPercent: maxRawMismatchPercent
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
