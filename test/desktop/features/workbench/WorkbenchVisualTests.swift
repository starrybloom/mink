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
    private static let minSSIM = 0.94
    private static let maxMismatchPercent = 6.0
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
            minSSIM: Self.minSSIM,
            maxMismatchPercent: Self.maxMismatchPercent
        )
        print(
            String(
                format: "[visual] %@ ssim=%.4f mae=%.4f mismatch=%.2f%%",
                referenceName,
                report.ssim,
                report.meanAbsoluteError,
                report.mismatchPercent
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
        let report = try harness.assertMatchesReference(
            view,
            referenceName: referenceName,
            size: MinkMetrics.workbenchWindowSize,
            appearance: appearance,
            maskedPointRects: Self.workbenchMask,
            namedPointRegions: Self.workbenchRegions,
            minSSIM: Self.minSSIM,
            maxMismatchPercent: Self.maxMismatchPercent
        )
        print(
            String(
                format: "[visual] %@ ssim=%.4f mae=%.4f mismatch=%.2f%%",
                referenceName,
                report.ssim,
                report.meanAbsoluteError,
                report.mismatchPercent
            )
        )
    }
    }
}
