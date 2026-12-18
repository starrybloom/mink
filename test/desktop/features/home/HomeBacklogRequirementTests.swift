import AppKit
import Foundation
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Home start point, unavailable activation, and history management (#1, #5, #6)")
    @MainActor
    struct HomeBacklogRequirementTests {
        // MARK: - Helpers

        private func recentsWithMissingAtlas() throws -> (recents: [RecentWorkspace], atlas: RecentWorkspace) {
            var recents = RecentWorkspace.sampleHarborSet
            let index = try #require(recents.firstIndex { $0.name == "Atlas.Api.csproj" })
            recents[index].availability = .missing(reason: RecentWorkspace.defaultMissingReason)
            return (recents, recents[index])
        }

        private func accessibilityElements(
            for viewModel: HomeViewModel,
            size: CGSize = CGSize(width: 620, height: 480)
        ) -> [AccessibleElementSnapshot] {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }

            let helper = AccessibilityAuditHelper(
                rootView: HomeView(viewModel: viewModel, showsWindowChrome: false),
                size: size
            )
            let elements = helper.snapshotElements()
            helper.window.orderOut(nil)
            helper.window.close()
            AccessibilityAuditHelper.drainMainRunLoopStop()
            return elements
        }

        private func byIdentifier(
            _ elements: [AccessibleElementSnapshot]
        ) -> [String: AccessibleElementSnapshot] {
            Dictionary(
                elements.compactMap { element -> (String, AccessibleElementSnapshot)? in
                    guard let id = element.identifier else { return nil }
                    return (id, element)
                },
                uniquingKeysWith: { first, _ in first }
            )
        }

        // MARK: - #1 Fresh start window

        @Test("A fresh profile starts with empty loaded history and the primary action focused")
        func freshProfileStartsEmpty() {
            let viewModel = HomeViewModel()

            #expect(viewModel.recents.isEmpty)
            #expect(viewModel.visibleWorkspaces.isEmpty)
            #expect(viewModel.pinnedWorkspaces.isEmpty)
            #expect(viewModel.recentlyOpenedWorkspaces.isEmpty)
            #expect(viewModel.historyState == .loaded)
            #expect(viewModel.initialFocusTarget == .primaryAction)
            #expect(viewModel.hasMissingWorkspaces == false)
        }

        @Test("Waiting on the start window does not substitute sample or fabricated workspaces")
        func loadingStartWindowHasNoSampleData() {
            let loading = HomeViewModel(recents: [], historyState: .loading)
            #expect(loading.visibleWorkspaces.isEmpty)
            #expect(loading.pinnedWorkspaces.isEmpty)
            #expect(loading.initialFocusTarget == .primaryAction)

            let unavailable = HomeViewModel(recents: [], historyState: .unavailable)
            #expect(unavailable.visibleWorkspaces.isEmpty)
            #expect(unavailable.pinnedWorkspaces.isEmpty)
            #expect(unavailable.initialFocusTarget == .primaryAction)
        }

        @Test("Every launch action has a distinct accessible title and can be a focus target")
        func launchActionNamesAndFocusTargets() {
            let actions = HomeLaunchAction.allCases
            let titles = actions.map(\.title)
            #expect(Set(titles).count == actions.count)
            #expect(Set(actions.map(\.rawValue)).count == actions.count)

            let required: [HomeLaunchAction] = [
                .openProjectOrSolution,
                .openFolder,
                .openFile,
                .newFile,
            ]
            #expect(required.map(\.title) == [
                "Open Solution or Project…",
                "Open Folder…",
                "Open File…",
                "New File",
            ])

            let viewModel = HomeViewModel()
            for action in actions {
                viewModel.requestFocus(.launchAction(action))
                #expect(viewModel.focusRequest?.target == .launchAction(action))
            }
        }

        @Test("Fresh Home accessibility tree exposes the four actions with distinct names and empty recents")
        func freshHomeAccessibilityOffersActions() throws {
            let viewModel = HomeViewModel()
            viewModel.onOpenProjectPicker = {}
            viewModel.onOpenFolderPicker = {}
            viewModel.onOpenFilePicker = {}
            viewModel.onNewFile = {}

            let elements = accessibilityElements(for: viewModel)
            let byID = byIdentifier(elements)
            let expected: [(identifier: String, action: HomeLaunchAction)] = [
                ("home.openProjectOrSolution", .openProjectOrSolution),
                ("home.openFolder", .openFolder),
                ("home.action.openFile", .openFile),
                ("home.action.newFile", .newFile),
            ]
            var labels: Set<String> = []
            for entry in expected {
                let element = try #require(byID[entry.identifier], "Missing \(entry.identifier)")
                #expect(element.isEnabled)
                let label = element.label ?? element.title ?? ""
                #expect(label == entry.action.title)
                labels.insert(label)
            }
            #expect(labels.count == expected.count)
            #expect(byID["home.emptyRecents"] != nil)

            let allLabels = elements.compactMap { $0.label ?? $0.title }.joined(separator: "\n")
            #expect(!allLabels.contains("Harbor.sln"))
            #expect(!allLabels.contains("Mink.sln"))
            #expect(!allLabels.contains("Atlas.Api.csproj"))
            #expect(!allLabels.contains("Ledger.sln"))
            #expect(!allLabels.contains("Northwind.Tests.csproj"))
            #expect(!allLabels.contains("Meridian.sln"))
        }

        // MARK: - #5 Keyboard actions and unavailable retry on activation

        @Test("Arrow keys change selection without opening and Return opens the selected entry once")
        func arrowsSelectAndReturnOpensOnce() throws {
            let recents = RecentWorkspace.sampleHarborSet
            var opened: [RecentWorkspace] = []
            let viewModel = HomeViewModel(recents: recents, fileExists: { _ in false })
            viewModel.onOpenWorkspace = { opened.append($0) }
            let visible = viewModel.visibleWorkspaces

            #expect(!viewModel.handleReturnKey())
            #expect(opened.isEmpty)

            #expect(viewModel.moveSelectionDown() == visible[0].id)
            #expect(viewModel.selectedWorkspaceID == visible[0].id)
            #expect(viewModel.focusedWorkspaceID == visible[0].id)
            #expect(viewModel.moveSelectionDown() == visible[1].id)
            #expect(viewModel.moveSelectionUp() == visible[0].id)
            #expect(opened.isEmpty)

            #expect(viewModel.selectedWorkspaceID == visible[0].id)
            #expect(viewModel.handleReturnKey())
            #expect(opened.map(\.id) == [visible[0].id])
        }

        @Test("Return rechecks availability and opens a restored unavailable entry exactly once")
        func returnRechecksUnavailableEntryOnActivation() throws {
            let (recents, atlas) = try recentsWithMissingAtlas()
            var opened: [RecentWorkspace] = []
            let viewModel = HomeViewModel(recents: recents, fileExists: { path in
                path.hasSuffix("Atlas.Api.csproj")
            })
            viewModel.onOpenWorkspace = { opened.append($0) }
            viewModel.selectedWorkspaceID = atlas.id
            viewModel.focusedWorkspaceID = atlas.id
            #expect(viewModel.selectedWorkspace?.isMissing == true)

            #expect(viewModel.handleReturnKey())

            #expect(opened.count == 1)
            #expect(opened.first?.id == atlas.id)
            #expect(opened.first?.availability == .available)
            #expect(opened.first?.lastOpenedLabel == "Just now")
            let recovered = try #require(viewModel.recents.first { $0.id == atlas.id })
            #expect(recovered.availability == .available)
            #expect(recovered.lastOpenedLabel == "Just now")
            #expect(viewModel.recoveryError == nil)
            #expect(viewModel.selectedWorkspaceID == atlas.id)
        }

        @Test("Row activation also rechecks availability after a reconnected volume")
        func rowActivationRechecksUnavailableEntry() throws {
            let (recents, atlas) = try recentsWithMissingAtlas()
            var opened: [RecentWorkspace] = []
            let viewModel = HomeViewModel(recents: recents, fileExists: { path in
                path.hasSuffix("Atlas.Api.csproj")
            })
            viewModel.onOpenWorkspace = { opened.append($0) }

            viewModel.openWorkspace(id: atlas.id)

            #expect(opened.count == 1)
            #expect(opened.first?.id == atlas.id)
            #expect(opened.first?.availability == .available)
            #expect(viewModel.recoveryError == nil)
        }

        @Test("A still-unavailable entry keeps its explanation and leaves other rows usable")
        func failedRetryKeepsEntryRecoverableAndOthersUsable() throws {
            let (recents, atlas) = try recentsWithMissingAtlas()
            var opened: [RecentWorkspace] = []
            let viewModel = HomeViewModel(recents: recents, fileExists: { _ in false })
            viewModel.onOpenWorkspace = { opened.append($0) }
            viewModel.selectedWorkspaceID = atlas.id
            viewModel.focusedWorkspaceID = atlas.id

            #expect(!viewModel.handleReturnKey())

            #expect(opened.isEmpty)
            let stillMissing = try #require(viewModel.recents.first { $0.id == atlas.id })
            #expect(stillMissing.isMissing)
            #expect(!stillMissing.missingReason.isEmpty)
            #expect(viewModel.recoveryError == "Still unable to find \(atlas.name).")
            #expect(viewModel.visibleWorkspaces.contains { $0.id == atlas.id })

            // The next available row remains selectable and opens without restarting.
            let nextID = try #require(viewModel.moveSelectionDown())
            #expect(nextID != atlas.id)
            let nextWorkspace = try #require(viewModel.selectedWorkspace)
            #expect(!nextWorkspace.isMissing)
            #expect(viewModel.handleReturnKey())
            #expect(opened.map(\.id) == [nextWorkspace.id])
        }

        // MARK: - #6 Remove, clear all, and persistence notifications

        @Test("Removing the selected row moves focus to the nearest remaining row and reports the removal")
        func removalMovesFocusNearestAndNotifies() throws {
            var stored = RecentWorkspace.sampleHarborSet
            let store = InMemoryHomePinStore()
            let viewModel = HomeViewModel(recents: stored, pinStore: store)
            var opened: [RecentWorkspace] = []
            var removedBatches: [[RecentWorkspace]] = []
            var clearCount = 0
            viewModel.onOpenWorkspace = { opened.append($0) }
            viewModel.onHistoryRemoved = { removed in
                removedBatches.append(removed)
                let removedIDs = Set(removed.map(\.id))
                stored.removeAll { removedIDs.contains($0.id) }
            }
            viewModel.onClearAllHistory = { clearCount += 1 }

            let visibleBefore = viewModel.visibleWorkspaces
            let middle = visibleBefore[2]
            viewModel.selectedWorkspaceID = middle.id
            viewModel.focusedWorkspaceID = middle.id

            viewModel.removeWorkspace(id: middle.id)

            #expect(viewModel.selectedWorkspaceID == visibleBefore[3].id)
            #expect(viewModel.focusedWorkspaceID == visibleBefore[3].id)
            #expect(viewModel.focusRequest?.target == .workspace(visibleBefore[3].id))
            #expect(removedBatches.count == 1)
            #expect(removedBatches[0].map(\.id) == [middle.id])
            #expect(!viewModel.recents.contains { $0.id == middle.id })
            #expect(!stored.contains { $0.id == middle.id })
            #expect(opened.isEmpty)
            #expect(clearCount == 0)

            // Removing the last row falls back to the nearest previous row.
            let last = try #require(viewModel.visibleWorkspaces.last)
            viewModel.selectedWorkspaceID = last.id
            viewModel.focusedWorkspaceID = last.id

            viewModel.removeWorkspace(id: last.id)

            let expectedPrevious = try #require(viewModel.visibleWorkspaces.last)
            #expect(expectedPrevious.id != last.id)
            #expect(viewModel.selectedWorkspaceID == expectedPrevious.id)
            #expect(viewModel.focusedWorkspaceID == expectedPrevious.id)
            #expect(viewModel.focusRequest?.target == .workspace(expectedPrevious.id))
            #expect(removedBatches.last?.map(\.id) == [last.id])
            #expect(opened.isEmpty)

            // A relaunch from persisted history restores remaining order without removed rows.
            let relaunched = HomeViewModel(recents: stored, pinStore: store)
            #expect(relaunched.recents.map(\.id) == stored.map(\.id))
            #expect(!relaunched.recents.contains { $0.id == middle.id || $0.id == last.id })
            #expect(relaunched.visibleWorkspaces.first?.id == visibleBefore[0].id)
            #expect(clearCount == 0)
        }

        @Test("Removing a pinned row persists the removal and keeps other pins across relaunch")
        func removingPinnedRowPersistsAcrossRelaunch() throws {
            let recents = RecentWorkspace.sampleHarborSet
            let store = InMemoryHomePinStore()
            var stored = recents
            let viewModel = HomeViewModel(recents: recents, pinStore: store)
            viewModel.onHistoryRemoved = { removed in
                let removedIDs = Set(removed.map(\.id))
                stored.removeAll { removedIDs.contains($0.id) }
            }

            let harbor = try #require(viewModel.pinnedWorkspaces.first { $0.name == "Harbor.sln" })
            viewModel.selectedWorkspaceID = harbor.id
            viewModel.focusedWorkspaceID = harbor.id

            viewModel.removeWorkspace(id: harbor.id)

            #expect(!stored.contains { $0.id == harbor.id })
            #expect(!store.loadPinnedPaths().contains(harbor.fullPath))
            #expect(viewModel.pinnedWorkspaces.map(\.name) == ["Mink.sln"])
            let nextSelected = try #require(viewModel.selectedWorkspaceID)
            #expect(viewModel.focusRequest?.target == .workspace(nextSelected))

            let relaunched = HomeViewModel(recents: stored, pinStore: store)
            #expect(relaunched.recents.map(\.name) == recents.filter { $0.id != harbor.id }.map(\.name))
            #expect(relaunched.pinnedWorkspaces.map(\.name) == ["Mink.sln"])
            #expect(!relaunched.recents.contains { $0.id == harbor.id })
        }

        @Test("Removing non-selected rows leaves selection, focus, and the focus request unchanged")
        func removingNonSelectedRowLeavesFocusAlone() throws {
            let recents = RecentWorkspace.sampleHarborSet
            let viewModel = HomeViewModel(recents: recents)
            var removedBatches: [[RecentWorkspace]] = []
            viewModel.onHistoryRemoved = { removedBatches.append($0) }
            let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
            let ledger = try #require(recents.first { $0.name == "Ledger.sln" })
            viewModel.selectedWorkspaceID = harbor.id
            viewModel.focusedWorkspaceID = harbor.id
            let requestBefore = viewModel.focusRequest

            viewModel.removeWorkspace(id: ledger.id)

            #expect(viewModel.selectedWorkspaceID == harbor.id)
            #expect(viewModel.focusedWorkspaceID == harbor.id)
            #expect(viewModel.focusRequest == requestBefore)
            #expect(removedBatches.count == 1)
            #expect(removedBatches[0].map(\.id) == [ledger.id])
            #expect(!viewModel.recents.contains { $0.id == ledger.id })
        }

        @Test("Removing missing rows reports every removed entry to persistence")
        func removingMissingRowsReportsEveryRemovedEntry() throws {
            var recents = RecentWorkspace.sampleHarborSet
            let atlasIndex = try #require(recents.firstIndex { $0.name == "Atlas.Api.csproj" })
            recents[atlasIndex].availability = .missing(reason: RecentWorkspace.defaultMissingReason)
            let northwindIndex = try #require(recents.firstIndex { $0.name == "Northwind.Tests.csproj" })
            recents[northwindIndex].availability = .volumeOffline(reason: "Connect the drive, then try again.")
            let expectedIDs = Set([recents[atlasIndex].id, recents[northwindIndex].id])

            let viewModel = HomeViewModel(recents: recents)
            var removedBatches: [[RecentWorkspace]] = []
            viewModel.onHistoryRemoved = { removedBatches.append($0) }

            viewModel.removeMissingWorkspaces()

            #expect(removedBatches.count == 1)
            #expect(Set(removedBatches[0].map(\.id)) == expectedIDs)
            #expect(removedBatches[0].count == 2)
            #expect(viewModel.recents.count == 4)
            #expect(viewModel.recents.allSatisfy { !$0.isMissing })
        }

        @Test("Clear Recent History cancels intact and confirming clears all pinned and filtered rows")
        func clearHistoryConfirmationIncludingPinned() throws {
            let recents = RecentWorkspace.sampleHarborSet
            let harbor = try #require(recents.first { $0.name == "Harbor.sln" })
            let mink = try #require(recents.first { $0.name == "Mink.sln" })
            let atlas = try #require(recents.first { $0.name == "Atlas.Api.csproj" })
            let store = InMemoryHomePinStore()
            var stored = recents
            let viewModel = HomeViewModel(recents: recents, pinStore: store)
            var opened: [RecentWorkspace] = []
            var removedBatches: [[RecentWorkspace]] = []
            var clearCount = 0
            viewModel.onOpenWorkspace = { opened.append($0) }
            viewModel.onHistoryRemoved = { removed in
                removedBatches.append(removed)
                stored.removeAll { entry in removed.contains { $0.id == entry.id } }
            }
            viewModel.onClearAllHistory = {
                clearCount += 1
                stored.removeAll()
            }
            viewModel.selectedWorkspaceID = harbor.id
            viewModel.focusedWorkspaceID = harbor.id

            // Escape cancels, preserving list, selection, focus, and persistence.
            viewModel.requestClearRecentHistory()
            #expect(viewModel.isClearHistoryConfirmationOpen)
            #expect(viewModel.clearHistoryHighlightedAction == .cancel)
            #expect(viewModel.handleReturnKey())
            #expect(!viewModel.isClearHistoryConfirmationOpen)
            #expect(viewModel.recents == recents)
            #expect(viewModel.selectedWorkspaceID == harbor.id)
            #expect(viewModel.focusedWorkspaceID == harbor.id)
            #expect(removedBatches.isEmpty)
            #expect(clearCount == 0)
            #expect(opened.isEmpty)

            viewModel.requestClearRecentHistory()
            #expect(viewModel.handleEscape())
            #expect(!viewModel.isClearHistoryConfirmationOpen)
            #expect(viewModel.recents == recents)
            #expect(viewModel.selectedWorkspaceID == harbor.id)
            #expect(viewModel.focusRequest?.target == .list)
            #expect(removedBatches.isEmpty)
            #expect(clearCount == 0)

            // Arrow keys move the dialog highlight and default activation cancels.
            viewModel.requestClearRecentHistory()
            viewModel.moveClearHistoryHighlightRight()
            #expect(viewModel.clearHistoryHighlightedAction == .clearAll)
            viewModel.moveClearHistoryHighlightLeft()
            #expect(viewModel.clearHistoryHighlightedAction == .cancel)
            #expect(viewModel.activateHighlightedClearHistoryAction())
            #expect(!viewModel.isClearHistoryConfirmationOpen)
            #expect(viewModel.recents == recents)
            #expect(removedBatches.isEmpty)
            #expect(clearCount == 0)

            // Confirming with a filter active still clears every pinned and hidden row.
            viewModel.searchQuery = "Atlas"
            viewModel.selectedWorkspaceID = atlas.id
            viewModel.focusedWorkspaceID = atlas.id
            #expect(viewModel.visibleWorkspaces.map(\.id) == [atlas.id])
            viewModel.requestClearRecentHistory()
            viewModel.moveClearHistoryHighlight(to: .clearAll)
            #expect(viewModel.handleReturnKey())

            #expect(!viewModel.isClearHistoryConfirmationOpen)
            #expect(viewModel.recents.isEmpty)
            #expect(viewModel.pinnedWorkspaces.isEmpty)
            #expect(viewModel.recentlyOpenedWorkspaces.isEmpty)
            #expect(viewModel.visibleWorkspaces.isEmpty)
            #expect(viewModel.selectedWorkspaceID == nil)
            #expect(viewModel.focusedWorkspaceID == nil)
            #expect(viewModel.focusRequest?.target == .primaryAction)
            #expect(removedBatches.count == 1)
            #expect(removedBatches[0].map(\.id) == recents.map(\.id))
            #expect(removedBatches[0].filter(\.isPinned).map(\.id) == [harbor.id, mink.id])
            #expect(clearCount == 1)
            #expect(opened.isEmpty)
            #expect(store.loadPinnedPaths().isEmpty)
            #expect(stored.isEmpty)

            let relaunched = HomeViewModel(recents: stored, pinStore: store)
            #expect(relaunched.recents.isEmpty)
            #expect(relaunched.pinnedWorkspaces.isEmpty)
        }

        @Test("Clear History dialog exposes both buttons and states pinned scope and file safety")
        func clearHistoryDialogAccessibility() throws {
            let viewModel = HomeViewModel(recents: RecentWorkspace.sampleHarborSet)
            viewModel.requestClearRecentHistory()

            let elements = accessibilityElements(for: viewModel)
            let byID = byIdentifier(elements)
            let cancel = try #require(byID["home.clearHistory.cancel"])
            let clearAll = try #require(byID["home.clearHistory.clearAll"])
            #expect((cancel.label ?? cancel.title ?? "") == "Cancel")
            #expect((clearAll.label ?? clearAll.title ?? "") == "Clear All")
            #expect(byID["home.clearHistory.dialog"] != nil)

            let labels = elements.compactMap { $0.label ?? $0.title ?? $0.value }.joined(separator: "\n")
            #expect(labels.contains("Clear all recent locations?"))
            #expect(labels.contains("pinned"))
            #expect(labels.contains("open workspaces"))
            #expect(labels.contains("won’t change"))
        }
    }
}
