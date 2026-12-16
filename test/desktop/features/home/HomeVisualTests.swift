import AppKit
import CoreGraphics
import Foundation
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Home visual states")
    @MainActor
    struct HomeVisualTests {
        private let harness = VisualSnapshotHarness()
        private let size = CGSize(width: 866, height: 540)
        private let compactSize = CGSize(width: 620, height: 480)
        /// Compact 620x480 packs 6 launch buttons + 5 workspace rows into 63% of
        /// the standard 866x540 pixel area (~1.66x text density), so CoreText vs.
        /// Skia 1px glyph-edge AA reaches ~1.7-1.9% raw pixels even with 0px
        /// layout alignment and ~0.10% AA-aware mismatch. Matches
        /// `WorkbenchVisualTests.workbenchMaxRawMismatchPercent` (2.0%).
        private let compactMaxRawMismatchPercent = 2.0
        private let trafficLightMask = CGRect(x: 0, y: 0, width: 80, height: 44)

        private let namedPointRegions: [String: CGRect] = [
            "leftSidebar": CGRect(x: 0, y: 0, width: 354, height: 540),
            "rightHeader": CGRect(x: 354, y: 0, width: 512, height: 50),
            "searchAndFilter": CGRect(x: 354, y: 50, width: 512, height: 46),
            "pinnedSection": CGRect(x: 354, y: 100, width: 512, height: 135),
            "recentsList": CGRect(x: 354, y: 236, width: 512, height: 251),
            "footerBar": CGRect(x: 354, y: 487, width: 512, height: 53),
        ]

        private let compactNamedPointRegions: [String: CGRect] = [
            "leftSidebar": CGRect(x: 0, y: 0, width: 238, height: 480),
            "rightHeader": CGRect(x: 238, y: 0, width: 382, height: 52),
            "searchAndFilter": CGRect(x: 238, y: 52, width: 382, height: 46),
            "recentsList": CGRect(x: 238, y: 100, width: 382, height: 336),
            "footerBar": CGRect(x: 238, y: 438, width: 382, height: 42),
        ]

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

        private func loadingHistoryViewModel() -> HomeViewModel {
            HomeViewModel(recents: [], historyState: .loading)
        }

        private func historyUnavailableViewModel() -> HomeViewModel {
            HomeViewModel(recents: [], historyState: .unavailable)
        }

        private func noMatchingProjectsViewModel() -> HomeViewModel {
            HomeViewModel(recents: RecentWorkspace.sampleHarborSet, searchQuery: "shipping")
        }

        private func compactHomeViewModel() -> HomeViewModel {
            let recents: [RecentWorkspace] = [
                RecentWorkspace(
                    id: UUID(uuidString: "A0000000-0000-4000-8000-000000000001")!,
                    name: "Harbor.sln",
                    displayPath: "~/Developer/…/Commerce/Harbor",
                    fullPath: "~/Developer/Enterprise/Commerce/Harbor/Harbor.sln",
                    kind: .solution,
                    lastOpenedLabel: "2 min ago",
                    isPinned: true,
                    availability: .available
                ),
                RecentWorkspace(
                    id: UUID(uuidString: "A0000000-0000-4000-8000-000000000002")!,
                    name: "Mink.sln",
                    displayPath: "~/Developer/oss/mink-native",
                    fullPath: "~/Developer/oss/mink-native/Mink.sln",
                    kind: .solution,
                    lastOpenedLabel: "Yesterday",
                    isPinned: true,
                    availability: .available
                ),
                RecentWorkspace(
                    id: UUID(uuidString: "A0000000-0000-4000-8000-000000000003")!,
                    name: "Atlas.Api.csproj",
                    displayPath: "~/Developer/…/Platform/src/Atlas.Api",
                    fullPath: "~/Developer/Atlas/Platform/src/Atlas.Api/Atlas.Api.csproj",
                    kind: .project,
                    lastOpenedLabel: "Yesterday",
                    isPinned: false,
                    availability: .available
                ),
                RecentWorkspace(
                    id: UUID(uuidString: "A0000000-0000-4000-8000-000000000004")!,
                    name: "Ledger.sln",
                    displayPath: "~/Work/Finance/Ledger",
                    fullPath: "~/Work/Finance/Ledger/Ledger.sln",
                    kind: .solution,
                    lastOpenedLabel: "Monday",
                    isPinned: false,
                    availability: .available
                ),
                RecentWorkspace(
                    id: UUID(uuidString: "A0000000-0000-4000-8000-000000000005")!,
                    name: "Northwind.Tests.csproj",
                    displayPath: "~/Developer/Northwind/…/IntegrationTests",
                    fullPath: "~/Developer/Northwind/tests/IntegrationTests/Northwind.Tests.csproj",
                    kind: .project,
                    lastOpenedLabel: "Jun 12",
                    isPinned: false,
                    availability: .available
                ),
            ]
            let viewModel = HomeViewModel(recents: recents)
            viewModel.selectedWorkspaceID = recents[0].id
            return viewModel
        }

        private func assertHomeVisual(
            _ viewModel: HomeViewModel,
            referenceName: String,
            appearance: NSAppearance.Name,
            showsFileActions: Bool = false,
            targetSize: CGSize? = nil,
            regions: [String: CGRect]? = nil,
            maxRawMismatchPercent: Double = 1.5,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
            let renderSize = targetSize ?? size
            let pointRegions = regions ?? namedPointRegions
            let report = try harness.assertMatchesReference(
                HomeView(viewModel: viewModel, showsFileActions: showsFileActions),
                referenceName: referenceName,
                size: renderSize,
                appearance: appearance,
                maskedPointRects: [trafficLightMask],
                namedPointRegions: pointRegions,
                channelTolerance: 14,
                minSSIM: 0.994,
                maxMismatchPercent: 0.3,
                maxRawMismatchPercent: maxRawMismatchPercent,
                sourceLocation: sourceLocation
            )
            let formattedRegions = report.regionMetrics.keys.sorted().map { key in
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
                formattedRegions
            ))
        }

        // MARK: - Domain 02 Visual targets (8 original)

        @Test("Home open — Dark")
        func homeOpenDark() throws {
            try assertHomeVisual(
                openViewModel(),
                referenceName: "home-open-dark",
                appearance: .darkAqua,
                showsFileActions: false
            )
        }

        @Test("Home open — Light")
        func homeOpenLight() throws {
            try assertHomeVisual(
                openViewModel(),
                referenceName: "home-open-light",
                appearance: .aqua,
                showsFileActions: false
            )
        }

        @Test("Home project selector — Dark")
        func homeProjectSelectorDark() throws {
            try assertHomeVisual(
                projectSelectorViewModel(),
                referenceName: "home-project-selector-dark",
                appearance: .darkAqua,
                showsFileActions: false
            )
        }

        @Test("Home project selector — Light")
        func homeProjectSelectorLight() throws {
            try assertHomeVisual(
                projectSelectorViewModel(),
                referenceName: "home-project-selector-light",
                appearance: .aqua,
                showsFileActions: false
            )
        }

        @Test("Home missing project — Dark")
        func homeMissingProjectDark() throws {
            try assertHomeVisual(
                try missingProjectViewModel(),
                referenceName: "home-missing-project-dark",
                appearance: .darkAqua,
                showsFileActions: false
            )
        }

        @Test("Home missing project — Light")
        func homeMissingProjectLight() throws {
            try assertHomeVisual(
                try missingProjectViewModel(),
                referenceName: "home-missing-project-light",
                appearance: .aqua,
                showsFileActions: false
            )
        }

        @Test("Home no recents — Dark")
        func homeNoRecentsDark() throws {
            try assertHomeVisual(
                noRecentsViewModel(),
                referenceName: "home-no-recents-dark",
                appearance: .darkAqua,
                showsFileActions: false
            )
        }

        @Test("Home no recents — Light")
        func homeNoRecentsLight() throws {
            try assertHomeVisual(
                noRecentsViewModel(),
                referenceName: "home-no-recents-light",
                appearance: .aqua,
                showsFileActions: false
            )
        }

        // MARK: - Domain 11 Visual targets (8 new)

        @Test("Home loading history — Dark (#782)")
        func homeLoadingHistoryDark() throws {
            try assertHomeVisual(
                loadingHistoryViewModel(),
                referenceName: "home-loading-history-dark",
                appearance: .darkAqua,
                showsFileActions: true
            )
        }

        @Test("Home loading history — Light (#782)")
        func homeLoadingHistoryLight() throws {
            try assertHomeVisual(
                loadingHistoryViewModel(),
                referenceName: "home-loading-history-light",
                appearance: .aqua,
                showsFileActions: true
            )
        }

        @Test("Home history unavailable — Dark (#782)")
        func homeHistoryUnavailableDark() throws {
            try assertHomeVisual(
                historyUnavailableViewModel(),
                referenceName: "home-history-unavailable-dark",
                appearance: .darkAqua,
                showsFileActions: true
            )
        }

        @Test("Home history unavailable — Light (#782)")
        func homeHistoryUnavailableLight() throws {
            try assertHomeVisual(
                historyUnavailableViewModel(),
                referenceName: "home-history-unavailable-light",
                appearance: .aqua,
                showsFileActions: true
            )
        }

        @Test("Home no matching projects — Dark (#784)")
        func homeNoMatchingProjectsDark() throws {
            try assertHomeVisual(
                noMatchingProjectsViewModel(),
                referenceName: "home-no-matching-projects-dark",
                appearance: .darkAqua,
                showsFileActions: true
            )
        }

        @Test("Home no matching projects — Light (#784)")
        func homeNoMatchingProjectsLight() throws {
            try assertHomeVisual(
                noMatchingProjectsViewModel(),
                referenceName: "home-no-matching-projects-light",
                appearance: .aqua,
                showsFileActions: true
            )
        }

        @Test("Home compact — Dark (#780, #787)")
        func homeCompactDark() throws {
            try assertHomeVisual(
                compactHomeViewModel(),
                referenceName: "home-compact-dark",
                appearance: .darkAqua,
                showsFileActions: true,
                targetSize: compactSize,
                regions: compactNamedPointRegions,
                maxRawMismatchPercent: compactMaxRawMismatchPercent
            )
        }

        @Test("Home compact — Light (#780, #787)")
        func homeCompactLight() throws {
            try assertHomeVisual(
                compactHomeViewModel(),
                referenceName: "home-compact-light",
                appearance: .aqua,
                showsFileActions: true,
                targetSize: compactSize,
                regions: compactNamedPointRegions,
                maxRawMismatchPercent: compactMaxRawMismatchPercent
            )
        }

        // MARK: - Responsive, empty-filter, history, and popover interaction snapshots

        @Test("Home responsive layout renders cleanly at 1024x680 without window chrome")
        func homeResponsiveLayoutRendersAtExpandedSize() throws {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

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

            // Sample the extended left sidebar bottom (x=260pt, y=650pt, clear of
            // the Settings button at x=16..176pt) to confirm the sidebar fills the
            // full 680pt height.
            let sidebarX = 260 * Int(harness.scaleFactor)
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
            #expect(identifiers.contains("home.action.newFile"))
            #expect(identifiers.contains("home.action.openFile"))
            #expect(identifiers.contains("home.settings"))
            #expect(identifiers.contains("home.searchField"))
            #expect(identifiers.contains("home.typeSelector"))
            #expect(identifiers.contains("home.openSelected"))
            #expect(identifiers.contains("home.showInFinder"))
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        @Test("Home empty-filter state shows No matching projects, hides footer, and clears search")
        func homeEmptyFilterStateAndClearAction() throws {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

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
            #expect(identifiers.contains("home.search.clear"))
            #expect(identifiers.contains("home.searchField.clear"))
            #expect(!identifiers.contains("home.openSelected"))
            #expect(!identifiers.contains("home.showInFinder"))

            viewModel.clearSearch()
            #expect(viewModel.searchQuery.isEmpty)
            #expect(viewModel.typeFilter == .all)
            #expect(viewModel.filteredWorkspaces.count == viewModel.recents.count)
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        @Test("Home history loading and unavailable states expose VoiceOver progress and retry controls")
        func homeHistoryFeedbackAccessibility() throws {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

            let loadingVM = loadingHistoryViewModel()
            let loadingElements = AccessibilityAuditHelper.audit(
                HomeView(viewModel: loadingVM, showsWindowChrome: false),
                size: size
            )
            let loadingIDs = Set(loadingElements.compactMap(\.identifier))
            #expect(loadingIDs.contains("home.action.newFile"))
            #expect(loadingIDs.contains("home.action.openFile"))
            #expect(loadingIDs.contains("home.history.loading.progress"))

            let unavailableVM = historyUnavailableViewModel()
            let unavailableElements = AccessibilityAuditHelper.audit(
                HomeView(viewModel: unavailableVM, showsWindowChrome: false),
                size: size
            )
            let retryButton = try #require(
                unavailableElements.first { $0.identifier == "home.history.unavailable.primaryAction" }
            )
            #expect(retryButton.role == "AXButton")
            #expect(retryButton.label == "Try Again" || retryButton.title == "Try Again")
            #expect(retryButton.isEnabled)
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        @Test("Home type selector popover exposes filters when open and disappears when dismissed")
        func homeTypeSelectorPopoverDismissal() throws {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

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
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }
    }
}
