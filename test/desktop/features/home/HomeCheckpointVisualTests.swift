import AppKit
import CoreGraphics
import Foundation
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Home checkpoint visual states")
    @MainActor
    struct HomeCheckpointVisualTests {
        private let harness = VisualSnapshotHarness()
        private let standardSize = CGSize(width: 866, height: 540)
        private let keyboardSize = CGSize(width: 840, height: 540)
        private let compactSize = CGSize(width: 620, height: 480)
        private let trafficLightMask = CGRect(x: 0, y: 0, width: 80, height: 44)

        // MARK: - Dataset helpers

        private func ws(
            _ id: Int,
            name: String,
            path: String,
            fullPath: String? = nil,
            kind: RecentWorkspace.Kind,
            time: String,
            pinned: Bool = false,
            availability: RecentWorkspace.Availability = .available,
            iconTint: RecentWorkspace.IconTint? = nil
        ) -> RecentWorkspace {
            let uuidString = String(format: "B0000000-0000-4000-8000-%012d", id)
            return RecentWorkspace(
                id: UUID(uuidString: uuidString)!,
                name: name,
                displayPath: path,
                fullPath: fullPath ?? "~/" + name,
                kind: kind,
                lastOpenedLabel: time,
                isPinned: pinned,
                availability: availability,
                iconTint: iconTint
            )
        }

        private func fullHarborSet(harborPinned: Bool) -> [RecentWorkspace] {
            [
                ws(
                    1,
                    name: "Harbor.sln",
                    path: "~/Developer/…/Commerce/Harbor",
                    fullPath: "/Users/alex/Developer/Services/Commerce/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "Solution",
                    pinned: harborPinned
                ),
                ws(
                    2,
                    name: "Mink.sln",
                    path: "~/Developer/oss/mink-native",
                    fullPath: "~/Developer/oss/mink-native/Mink.sln",
                    kind: .solution,
                    time: "Yesterday",
                    pinned: true
                ),
                ws(
                    3,
                    name: "Atlas.Api",
                    path: "~/Developer/…/Platform/src/Atlas.Api",
                    fullPath: "~/Developer/Atlas/Platform/src/Atlas.Api/Atlas.Api.csproj",
                    kind: .project,
                    time: "Project"
                ),
                ws(
                    4,
                    name: "Harbor.sln",
                    path: "~/Developer/…/Platform/Harbor",
                    fullPath: "~/Developer/Atlas/Platform/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "Solution"
                ),
                ws(
                    5,
                    name: "Atlas.Api",
                    path: "~/Developer/…/Platform/docs/Atlas.Api",
                    fullPath: "~/Developer/Atlas/Platform/docs/Atlas.Api",
                    kind: .folder,
                    time: "Folder"
                ),
                ws(
                    6,
                    name: "Meridian.sln",
                    path: "~/Work/Meridian",
                    fullPath: "~/Work/Meridian/Meridian.sln",
                    kind: .solution,
                    time: "Jun 10"
                ),
            ]
        }

        private func platformMatches() -> [RecentWorkspace] {
            [
                ws(
                    3,
                    name: "Atlas.Api",
                    path: "~/Developer/…/Platform/src/Atlas.Api",
                    fullPath: "~/Developer/Atlas/Platform/src/Atlas.Api/Atlas.Api.csproj",
                    kind: .project,
                    time: "Project"
                ),
                ws(
                    4,
                    name: "Harbor.sln",
                    path: "~/Developer/…/Platform/Harbor",
                    fullPath: "~/Developer/Atlas/Platform/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "Solution"
                ),
                ws(
                    5,
                    name: "Atlas.Api",
                    path: "~/Developer/…/Platform/docs/Atlas.Api",
                    fullPath: "~/Developer/Atlas/Platform/docs/Atlas.Api",
                    kind: .folder,
                    time: "Folder"
                ),
            ]
        }

        private func keyboardSelectionViewModel() -> HomeViewModel {
            let recents = fullHarborSet(harborPinned: true)
            let viewModel = HomeViewModel(recents: recents)
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.focusedWorkspaceID = recents[0].id
            viewModel.showsFullPathTooltip = true
            return viewModel
        }

        private func filterByParentPathViewModel() -> HomeViewModel {
            let recents = platformMatches()
            let viewModel = HomeViewModel(recents: recents)
            viewModel.searchQuery = "Platform"
            viewModel.isSearchFocused = true
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.usesMutedSelectedRowText = true
            return viewModel
        }

        private func pinnedLocationMenuViewModel() -> HomeViewModel {
            let recents = fullHarborSet(harborPinned: true)
            let viewModel = HomeViewModel(recents: recents)
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.openContextMenu(for: recents[0].id)
            viewModel.contextMenuOrigin = CGPoint(x: 570, y: 173)
            viewModel.contextMenuHighlightedAction = .togglePin
            return viewModel
        }

        private func afterUnpinningViewModel() -> HomeViewModel {
            let recents = fullHarborSet(harborPinned: false)
            let viewModel = HomeViewModel(recents: recents)
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.focusedWorkspaceID = recents[0].id
            return viewModel
        }

        private func pinRecentLocationViewModel() -> HomeViewModel {
            let recents = fullHarborSet(harborPinned: false)
            let viewModel = HomeViewModel(recents: recents)
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.focusedWorkspaceID = recents[0].id
            viewModel.openContextMenu(for: recents[0].id)
            viewModel.contextMenuOrigin = CGPoint(x: 570, y: 265)
            viewModel.contextMenuHighlightedAction = .togglePin
            return viewModel
        }

        private func compactFilteredViewModel() -> HomeViewModel {
            let recents: [RecentWorkspace] = [
                ws(
                    21,
                    name: "Harbor.sln",
                    path: "~/Developer/…/Commerce/Harbor",
                    fullPath: "~/Developer/Commerce/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "2 min ago",
                    pinned: true
                ),
                ws(
                    22,
                    name: "Harbor.sln",
                    path: "~/Developer/…/Platform/Harbor",
                    fullPath: "~/Developer/Atlas/Platform/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "Yesterday"
                ),
                ws(
                    23,
                    name: "Harbor.sln",
                    path: "~/Work/…/Finance/Harbor",
                    fullPath: "~/Work/Finance/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "Monday"
                ),
            ]
            let viewModel = HomeViewModel(recents: recents)
            viewModel.searchQuery = "Harbor"
            viewModel.isSearchFocused = true
            viewModel.selectedWorkspaceID = recents[0].id
            return viewModel
        }

        private func unavailableViewModel(
            _ availability: RecentWorkspace.Availability
        ) -> HomeViewModel {
            let recents: [RecentWorkspace] = [
                ws(
                    31,
                    name: "Atlas.Api.csproj",
                    path: "~/Developer/Atlas/src/Atlas.Api",
                    fullPath: "/Volumes/Work/Atlas/src/Atlas.Api/Atlas.Api.csproj",
                    kind: .project,
                    time: "Yesterday",
                    pinned: true,
                    availability: availability
                ),
                ws(
                    32,
                    name: "Harbor.sln",
                    path: "~/Developer/Harbor",
                    fullPath: "~/Developer/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "2 min ago",
                    pinned: true
                ),
                ws(
                    33,
                    name: "Ledger.sln",
                    path: "~/Work/Finance/Ledger",
                    fullPath: "~/Work/Finance/Ledger/Ledger.sln",
                    kind: .solution,
                    time: "Monday"
                ),
                ws(
                    34,
                    name: "Northwind.Tests.csproj",
                    path: "~/Developer/Northwind/tests",
                    fullPath: "~/Developer/Northwind/tests/Northwind.Tests.csproj",
                    kind: .project,
                    time: "Jun 12"
                ),
            ]
            return HomeViewModel(recents: recents)
        }

        private func volumeOfflineViewModel() -> HomeViewModel {
            unavailableViewModel(.volumeOffline(reason: "Connect the Work drive, then try again."))
        }

        private func permissionDeniedViewModel() -> HomeViewModel {
            unavailableViewModel(.permissionDenied(reason: "Allow Mink to read this project, then try again."))
        }

        private func wrongReplacementViewModel() -> HomeViewModel {
            unavailableViewModel(.wrongReplacementType(reason: "Choose a .csproj file for Atlas.Api, not a solution."))
        }

        private func locationRestoredViewModel() -> HomeViewModel {
            let recents: [RecentWorkspace] = [
                ws(
                    41,
                    name: "Atlas.Api.csproj",
                    path: "/Volumes/Work/Atlas/src/Atlas.Api",
                    fullPath: "/Volumes/Work/Atlas/src/Atlas.Api/Atlas.Api.csproj",
                    kind: .project,
                    time: "Project",
                    pinned: true,
                    iconTint: .solution
                ),
                ws(
                    42,
                    name: "Harbor.sln",
                    path: "~/Developer/Harbor",
                    fullPath: "~/Developer/Harbor/Harbor.sln",
                    kind: .solution,
                    time: "Yesterday",
                    pinned: true
                ),
                ws(
                    43,
                    name: "Mink.sln",
                    path: "~/Developer/oss/mink-native",
                    fullPath: "~/Developer/oss/mink-native/Mink.sln",
                    kind: .solution,
                    time: "Yesterday"
                ),
                ws(
                    44,
                    name: "Ledger.sln",
                    path: "~/Work/Finance/Ledger",
                    fullPath: "~/Work/Finance/Ledger/Ledger.sln",
                    kind: .solution,
                    time: "Monday"
                ),
                ws(
                    45,
                    name: "Northwind.Tests.csproj",
                    path: "~/Developer/Northwind/tests",
                    fullPath: "~/Developer/Northwind/tests/Northwind.Tests.csproj",
                    kind: .project,
                    time: "Jun 12"
                ),
                ws(
                    46,
                    name: "Meridian.sln",
                    path: "~/Work/Meridian",
                    fullPath: "~/Work/Meridian/Meridian.sln",
                    kind: .solution,
                    time: "Jun 10"
                ),
            ]
            let viewModel = HomeViewModel(recents: recents)
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.focusedWorkspaceID = recents[0].id
            viewModel.usesCenteredRowFocusRing = true
            return viewModel
        }

        private func afterRemovingRecentViewModel() -> HomeViewModel {
            let all = fullHarborSet(harborPinned: false)
            let recents = all.filter { $0.id.uuidString != "B0000000-0000-4000-8000-000000000001" }
            let viewModel = HomeViewModel(recents: recents)
            let atlas = recents.first { $0.name == "Atlas.Api" && $0.kind == .project }
            viewModel.selectedWorkspaceID = atlas?.id
            viewModel.focusedWorkspaceID = atlas?.id
            viewModel.usesMutedSelectedRowText = true
            viewModel.usesCenteredRowFocusRing = true
            return viewModel
        }

        private func clearRecentHistoryViewModel() -> HomeViewModel {
            let viewModel = afterRemovingRecentViewModel()
            viewModel.isClearHistoryConfirmationOpen = true
            return viewModel
        }

        private func markedSearchViewModel() -> HomeViewModel {
            let recents = platformMatches()
            let viewModel = HomeViewModel(recents: recents)
            viewModel.searchQuery = "Platform"
            viewModel.isSearchFocused = true
            viewModel.hasMarkedSearchText = true
            viewModel.markedSearchRange = 0..<8
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.usesMutedSelectedRowText = true
            return viewModel
        }

        private func restoredFilterViewModel() -> HomeViewModel {
            let recents = platformMatches()
            let viewModel = HomeViewModel(recents: recents)
            viewModel.searchQuery = "Platform"
            viewModel.isSearchFocused = true
            viewModel.selectedSearchText = "Platform"
            viewModel.selectedWorkspaceID = recents[0].id
            viewModel.usesMutedSelectedRowText = true
            return viewModel
        }

        private func inactiveFilterViewModel() -> HomeViewModel {
            inactiveFilterBase()
        }

        private func inactiveFilterBase() -> HomeViewModel {
            restoredFilterViewModel()
        }

        // MARK: - Assertion helper

        private func assertCheckpointVisual(
            _ viewModel: HomeViewModel,
            referenceName: String,
            appearance: NSAppearance.Name,
            size: CGSize? = nil,
            isWindowActive: Bool = true,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
            let renderSize = size ?? standardSize
            let report = try harness.assertMatchesReference(
                HomeView(
                    viewModel: viewModel,
                    showsFileActions: false,
                    isWindowActive: isWindowActive
                ),
                referenceName: referenceName,
                size: renderSize,
                appearance: appearance,
                maskedPointRects: [trafficLightMask],
                channelTolerance: 14,
                minSSIM: 0.994,
                maxMismatchPercent: 0.3,
                isActiveWindow: isWindowActive,
                sourceLocation: sourceLocation
            )
            print(String(
                format: "CHECKPOINT_VISUAL %@ ssim=%.4f mismatch=%.4f%% raw=%.4f%% mae=%.4f",
                referenceName,
                report.ssim,
                report.mismatchPercent,
                report.rawMismatchPercent,
                report.meanAbsoluteError
            ))
        }

        // MARK: - 30 Checkpoint reference snapshots

        @Test("Checkpoint keyboard selection — Dark")
        func keyboardSelectionDark() throws {
            try assertCheckpointVisual(
                keyboardSelectionViewModel(),
                referenceName: "home-keyboard-selection-dark",
                appearance: .darkAqua,
                size: keyboardSize
            )
        }

        @Test("Checkpoint keyboard selection — Light")
        func keyboardSelectionLight() throws {
            try assertCheckpointVisual(
                keyboardSelectionViewModel(),
                referenceName: "home-keyboard-selection-light",
                appearance: .aqua,
                size: keyboardSize
            )
        }

        @Test("Checkpoint filter by parent path — Dark")
        func filterByParentPathDark() throws {
            try assertCheckpointVisual(
                filterByParentPathViewModel(),
                referenceName: "home-filter-by-parent-path-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint filter by parent path — Light")
        func filterByParentPathLight() throws {
            try assertCheckpointVisual(
                filterByParentPathViewModel(),
                referenceName: "home-filter-by-parent-path-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint pinned location menu — Dark")
        func pinnedLocationMenuDark() throws {
            try assertCheckpointVisual(
                pinnedLocationMenuViewModel(),
                referenceName: "home-pinned-location-menu-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint pinned location menu — Light")
        func pinnedLocationMenuLight() throws {
            try assertCheckpointVisual(
                pinnedLocationMenuViewModel(),
                referenceName: "home-pinned-location-menu-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint after unpinning — Dark")
        func afterUnpinningDark() throws {
            try assertCheckpointVisual(
                afterUnpinningViewModel(),
                referenceName: "home-after-unpinning-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint after unpinning — Light")
        func afterUnpinningLight() throws {
            try assertCheckpointVisual(
                afterUnpinningViewModel(),
                referenceName: "home-after-unpinning-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint pin recent location — Dark")
        func pinRecentLocationDark() throws {
            try assertCheckpointVisual(
                pinRecentLocationViewModel(),
                referenceName: "home-pin-recent-location-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint pin recent location — Light")
        func pinRecentLocationLight() throws {
            try assertCheckpointVisual(
                pinRecentLocationViewModel(),
                referenceName: "home-pin-recent-location-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint compact filtered list — Dark")
        func compactFilteredListDark() throws {
            try assertCheckpointVisual(
                compactFilteredViewModel(),
                referenceName: "home-compact-filtered-list-dark",
                appearance: .darkAqua,
                size: compactSize
            )
        }

        @Test("Checkpoint compact filtered list — Light")
        func compactFilteredListLight() throws {
            try assertCheckpointVisual(
                compactFilteredViewModel(),
                referenceName: "home-compact-filtered-list-light",
                appearance: .aqua,
                size: compactSize
            )
        }

        @Test("Checkpoint volume offline — Dark")
        func volumeOfflineDark() throws {
            try assertCheckpointVisual(
                volumeOfflineViewModel(),
                referenceName: "home-volume-offline-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint volume offline — Light")
        func volumeOfflineLight() throws {
            try assertCheckpointVisual(
                volumeOfflineViewModel(),
                referenceName: "home-volume-offline-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint permission denied — Dark")
        func permissionDeniedDark() throws {
            try assertCheckpointVisual(
                permissionDeniedViewModel(),
                referenceName: "home-permission-denied-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint permission denied — Light")
        func permissionDeniedLight() throws {
            try assertCheckpointVisual(
                permissionDeniedViewModel(),
                referenceName: "home-permission-denied-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint wrong replacement type — Dark")
        func wrongReplacementTypeDark() throws {
            try assertCheckpointVisual(
                wrongReplacementViewModel(),
                referenceName: "home-wrong-replacement-type-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint wrong replacement type — Light")
        func wrongReplacementTypeLight() throws {
            try assertCheckpointVisual(
                wrongReplacementViewModel(),
                referenceName: "home-wrong-replacement-type-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint location restored — Dark")
        func locationRestoredDark() throws {
            try assertCheckpointVisual(
                locationRestoredViewModel(),
                referenceName: "home-location-restored-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint location restored — Light")
        func locationRestoredLight() throws {
            try assertCheckpointVisual(
                locationRestoredViewModel(),
                referenceName: "home-location-restored-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint after removing recent — Dark")
        func afterRemovingRecentDark() throws {
            try assertCheckpointVisual(
                afterRemovingRecentViewModel(),
                referenceName: "home-after-removing-recent-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint after removing recent — Light")
        func afterRemovingRecentLight() throws {
            try assertCheckpointVisual(
                afterRemovingRecentViewModel(),
                referenceName: "home-after-removing-recent-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint clear recent history — Dark")
        func clearRecentHistoryDark() throws {
            try assertCheckpointVisual(
                clearRecentHistoryViewModel(),
                referenceName: "home-clear-recent-history-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint clear recent history — Light")
        func clearRecentHistoryLight() throws {
            try assertCheckpointVisual(
                clearRecentHistoryViewModel(),
                referenceName: "home-clear-recent-history-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint marked search text — Dark")
        func markedSearchTextDark() throws {
            try assertCheckpointVisual(
                markedSearchViewModel(),
                referenceName: "home-marked-search-text-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint marked search text — Light")
        func markedSearchTextLight() throws {
            try assertCheckpointVisual(
                markedSearchViewModel(),
                referenceName: "home-marked-search-text-light",
                appearance: .aqua
            )
        }

        @Test("Checkpoint inactive filter — Dark")
        func inactiveFilterDark() throws {
            try assertCheckpointVisual(
                inactiveFilterViewModel(),
                referenceName: "home-inactive-filter-dark",
                appearance: .darkAqua,
                isWindowActive: false
            )
        }

        @Test("Checkpoint inactive filter — Light")
        func inactiveFilterLight() throws {
            try assertCheckpointVisual(
                inactiveFilterViewModel(),
                referenceName: "home-inactive-filter-light",
                appearance: .aqua,
                isWindowActive: false
            )
        }

        @Test("Checkpoint restored filter — Dark")
        func restoredFilterDark() throws {
            try assertCheckpointVisual(
                restoredFilterViewModel(),
                referenceName: "home-restored-filter-dark",
                appearance: .darkAqua
            )
        }

        @Test("Checkpoint restored filter — Light")
        func restoredFilterLight() throws {
            try assertCheckpointVisual(
                restoredFilterViewModel(),
                referenceName: "home-restored-filter-light",
                appearance: .aqua
            )
        }
    }
}
