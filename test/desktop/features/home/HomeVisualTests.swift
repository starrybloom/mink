import AppKit
import CoreFoundation
import CoreGraphics
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Home visual states")
    @MainActor
    struct HomeVisualTests {
    private let harness = VisualSnapshotHarness()
    private let size = CGSize(width: 866, height: 540)
    private let trafficLightMask = CGRect(x: 0, y: 0, width: 80, height: 44)

    private let namedPointRegions: [String: CGRect] = [
        "leftSidebar": CGRect(x: 0, y: 0, width: 354, height: 540),
        "rightHeader": CGRect(x: 354, y: 0, width: 512, height: 50),
        "searchAndFilter": CGRect(x: 354, y: 50, width: 512, height: 46),
        "pinnedSection": CGRect(x: 354, y: 100, width: 512, height: 135),
        "recentsList": CGRect(x: 354, y: 236, width: 512, height: 251),
        "footerBar": CGRect(x: 354, y: 487, width: 512, height: 53),
    ]

    /// Swift Testing's async entry point drives tests from a main run-loop
    /// drain. `AccessibilityAuditHelper` (shared visual harness suite) calls
    /// `NSApp.nextEvent`, which stops that outer run loop; a later long test
    /// then lets the process exit before Swift Testing reports results.
    /// Running the stopped mode once clears the pending stop flag so the
    /// process stays alive until the test runner exits with its own status.
    private func clearPendingMainRunLoopStop() {
        _ = CFRunLoopRunInMode(.defaultMode, 0.001, false)
    }

    // MARK: - View model fixtures

    private func openViewModel() -> HomeViewModel {
        let recents = RecentWorkspace.sampleHarborSet
        let viewModel = HomeViewModel(recents: recents)
        viewModel.selectedWorkspaceID = recents[0].id
        return viewModel
    }

    private func projectSelectorViewModel() -> HomeViewModel {
        let viewModel = openViewModel()
        viewModel.isTypeSelectorOpen = true
        viewModel.highlightedTypeFilter = .projects
        return viewModel
    }

    private func missingProjectViewModel() throws -> HomeViewModel {
        var recents = RecentWorkspace.sampleHarborSet
        let atlasIndex = try #require(recents.firstIndex { $0.name == "Atlas.Api.csproj" })
        recents[atlasIndex].availability = .missing(
            reason: "The file may have moved or been renamed."
        )
        let viewModel = HomeViewModel(recents: recents)
        viewModel.selectedWorkspaceID = nil
        return viewModel
    }

    private func noRecentsViewModel() -> HomeViewModel {
        HomeViewModel(recents: [])
    }

    private func assertHomeVisual(
        _ viewModel: HomeViewModel,
        referenceName: String,
        appearance: NSAppearance.Name,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }
        let report = try harness.assertMatchesReference(
            HomeView(viewModel: viewModel),
            referenceName: referenceName,
            size: size,
            appearance: appearance,
            maskedPointRects: [trafficLightMask],
            namedPointRegions: namedPointRegions,
            channelTolerance: 14,
            minSSIM: 0.95,
            maxMismatchPercent: 5.0,
            sourceLocation: sourceLocation
        )
        let regions = report.regionMetrics.keys.sorted().map { key in
            let metric = report.regionMetrics[key]!
            return String(format: "%@(ssim=%.4f,mismatch=%.2f%%)", key, metric.ssim, metric.mismatchPercent)
        }.joined(separator: " ")
        print(String(
            format: "HOME_VISUAL %@ ssim=%.4f mismatch=%.4f%% mae=%.4f | %@",
            referenceName,
            report.ssim,
            report.mismatchPercent,
            report.meanAbsoluteError,
            regions
        ))
    }

    // MARK: - Visual targets

    @Test("Home open — Dark")
    func homeOpenDark() throws {
        try assertHomeVisual(
            openViewModel(),
            referenceName: "home-open-dark",
            appearance: .darkAqua
        )
    }

    @Test("Home open — Light")
    func homeOpenLight() throws {
        try assertHomeVisual(
            openViewModel(),
            referenceName: "home-open-light",
            appearance: .aqua
        )
    }

    @Test("Home project selector — Dark")
    func homeProjectSelectorDark() throws {
        try assertHomeVisual(
            projectSelectorViewModel(),
            referenceName: "home-project-selector-dark",
            appearance: .darkAqua
        )
    }

    @Test("Home project selector — Light")
    func homeProjectSelectorLight() throws {
        try assertHomeVisual(
            projectSelectorViewModel(),
            referenceName: "home-project-selector-light",
            appearance: .aqua
        )
    }

    @Test("Home missing project — Dark")
    func homeMissingProjectDark() throws {
        try assertHomeVisual(
            try missingProjectViewModel(),
            referenceName: "home-missing-project-dark",
            appearance: .darkAqua
        )
    }

    @Test("Home missing project — Light")
    func homeMissingProjectLight() throws {
        try assertHomeVisual(
            try missingProjectViewModel(),
            referenceName: "home-missing-project-light",
            appearance: .aqua
        )
    }

    @Test("Home no recents — Dark")
    func homeNoRecentsDark() throws {
        try assertHomeVisual(
            noRecentsViewModel(),
            referenceName: "home-no-recents-dark",
            appearance: .darkAqua
        )
    }

    @Test("Home no recents — Light")
    func homeNoRecentsLight() throws {
        try assertHomeVisual(
            noRecentsViewModel(),
            referenceName: "home-no-recents-light",
            appearance: .aqua
        )
    }
    }
}
