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
            minSSIM: 0.994,
            maxMismatchPercent: 0.3,
            maxRawMismatchPercent: 1.5,
            sourceLocation: sourceLocation
        )
        let regions = report.regionMetrics.keys.sorted().map { key in
            let metric = report.regionMetrics[key]!
            return String(
                format: "%@(ssim=%.4f,mismatch=%.4f%%,raw=%.2f%%)",
                key,
                metric.ssim,
                metric.mismatchPercent,
                metric.rawMismatchPercent
            )
        }.joined(separator: " ")
        print(String(
            format: "HOME_VISUAL %@ ssim=%.4f mismatch=%.4f%% raw=%.4f%% mae=%.4f | %@",
            referenceName,
            report.ssim,
            report.mismatchPercent,
            report.rawMismatchPercent,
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

    // MARK: - Responsive, empty-filter, and popover interaction snapshots

    @Test("Home responsive layout renders cleanly at 1024x680 without window chrome")
    func homeResponsiveLayoutRendersAtExpandedSize() throws {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }

        let expandedSize = CGSize(width: 1024, height: 680)
        let viewModel = openViewModel()
        let image = try harness.renderView(
            HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: expandedSize,
            appearance: .darkAqua
        )

        #expect(image.width == Int(expandedSize.width * harness.scaleFactor))
        #expect(image.height == Int(expandedSize.height * harness.scaleFactor))

        let rgba = try RGBAImage(image: image)
        // Sample the right-most background area (x=960pt, y=340pt) to confirm
        // the recents pane expanded beyond the canonical 866pt width.
        let sampleX = 960 * Int(harness.scaleFactor)
        let sampleY = 340 * Int(harness.scaleFactor)
        let base = (sampleY * rgba.width + sampleX) * 4
        #expect(rgba.pixels[base + 3] == 255)
        #expect(abs(Int(rgba.pixels[base]) - 0x21) <= 4)
        #expect(abs(Int(rgba.pixels[base + 1]) - 0x24) <= 4)
        #expect(abs(Int(rgba.pixels[base + 2]) - 0x2A) <= 4)

        // Sample the extended left sidebar bottom (x=100pt, y=650pt) to confirm
        // the sidebar fills the full 680pt height.
        let sidebarX = 100 * Int(harness.scaleFactor)
        let sidebarY = 650 * Int(harness.scaleFactor)
        let sidebarBase = (sidebarY * rgba.width + sidebarX) * 4
        #expect(rgba.pixels[sidebarBase + 3] == 255)
        #expect(abs(Int(rgba.pixels[sidebarBase]) - 0x29) <= 4)
        #expect(abs(Int(rgba.pixels[sidebarBase + 1]) - 0x2D) <= 4)
        #expect(abs(Int(rgba.pixels[sidebarBase + 2]) - 0x35) <= 4)

        let elements = AccessibilityAuditHelper.audit(
            HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: expandedSize
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("home.settings"))
        #expect(identifiers.contains("home.searchField"))
        #expect(identifiers.contains("home.typeSelector"))
        #expect(identifiers.contains("home.openSelected"))
        #expect(identifiers.contains("home.showInFinder"))
        clearPendingMainRunLoopStop()
    }

    @Test("Home empty-filter state shows No matching projects, hides footer, and clears filter")
    func homeEmptyFilterStateAndClearAction() throws {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }

        let viewModel = openViewModel()
        viewModel.searchQuery = "nonexistent-workspace-xyz"
        #expect(!viewModel.recents.isEmpty)
        #expect(viewModel.filteredWorkspaces.isEmpty)

        let image = try harness.renderView(
            HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: size,
            appearance: .darkAqua
        )
        #expect(image.width == Int(size.width * harness.scaleFactor))
        #expect(image.height == Int(size.height * harness.scaleFactor))

        let elements = AccessibilityAuditHelper.audit(
            HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: size
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("home.clearFilter"))
        #expect(identifiers.contains("home.searchField.clear"))
        #expect(!identifiers.contains("home.openSelected"))
        #expect(!identifiers.contains("home.showInFinder"))

        viewModel.resetFilters()
        #expect(viewModel.searchQuery.isEmpty)
        #expect(viewModel.typeFilter == .all)
        #expect(viewModel.filteredWorkspaces.count == viewModel.recents.count)
        clearPendingMainRunLoopStop()
    }

    @Test("Home type selector popover exposes filters when open and disappears when dismissed")
    func homeTypeSelectorPopoverDismissal() throws {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }

        let viewModel = projectSelectorViewModel()
        #expect(viewModel.isTypeSelectorOpen)

        let openElements = AccessibilityAuditHelper.audit(
            HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: size
        )
        let openIdentifiers = Set(openElements.compactMap(\.identifier))
        #expect(openIdentifiers.contains("home.typeFilter.all"))
        #expect(openIdentifiers.contains("home.typeFilter.solutions"))
        #expect(openIdentifiers.contains("home.typeFilter.projects"))

        viewModel.dismissTypeSelector()
        #expect(!viewModel.isTypeSelectorOpen)
        #expect(viewModel.highlightedTypeFilter == nil)

        let dismissedElements = AccessibilityAuditHelper.audit(
            HomeView(viewModel: viewModel, showsWindowChrome: false),
            size: size
        )
        let dismissedIdentifiers = Set(dismissedElements.compactMap(\.identifier))
        #expect(!dismissedIdentifiers.contains("home.typeFilter.all"))
        #expect(!dismissedIdentifiers.contains("home.typeFilter.solutions"))
        #expect(!dismissedIdentifiers.contains("home.typeFilter.projects"))
        clearPendingMainRunLoopStop()
    }
    }
}
