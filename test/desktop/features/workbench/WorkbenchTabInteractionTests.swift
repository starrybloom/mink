import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import Testing

@Suite("Workbench tab interactions (#790–#793)")
@MainActor
struct WorkbenchTabInteractionTests {
    private static let orderServiceID = WorkbenchCheckpointFixtures.orderServiceDocumentID
    private static let modelsOrderID = WorkbenchCheckpointFixtures.modelsOrderDocumentID
    private static let contractsOrderID = WorkbenchCheckpointFixtures.contractsOrderDocumentID
    private static let testsProgramID = WorkbenchCheckpointFixtures.testsProgramDocumentID

    @Test("Drag targets stay inside pinned and ordinary groups and report insertion feedback (#792)")
    func dragTargetsRespectPinnedBoundary() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            pinnedOrderService: true
        )
        let layouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: vm.activeDocumentId
        )
        #expect(layouts.map(\.id) == [
            Self.orderServiceID,
            "Program.cs",
            Self.modelsOrderID,
            Self.contractsOrderID,
            Self.testsProgramID,
        ])
        #expect(layouts[0].isPinnedBoundary == true)

        // Dropping an unpinned tab before the pinned group clamps to the first
        // ordinary slot (after the pinned boundary).
        let firstUnpinnedSlot = try #require(
            WorkbenchTabReorder.target(
                pointerX: 4,
                layouts: layouts,
                draggedDocumentId: Self.modelsOrderID
            )
        )
        #expect(firstUnpinnedSlot.insertionIndex == 1)
        #expect(firstUnpinnedSlot.insertionX == layouts[1].x)
        #expect(firstUnpinnedSlot.changesOrder)
        #expect(firstUnpinnedSlot.resultingOrder == [
            Self.orderServiceID,
            Self.modelsOrderID,
            "Program.cs",
            Self.contractsOrderID,
            Self.testsProgramID,
        ])

        // Dropping a pinned tab to the right never crosses into ordinary tabs.
        let pinnedTarget = try #require(
            WorkbenchTabReorder.target(
                pointerX: 10_000,
                layouts: layouts,
                draggedDocumentId: Self.orderServiceID
            )
        )
        #expect(pinnedTarget.insertionIndex == 1)
        #expect(pinnedTarget.changesOrder == false)
        #expect(pinnedTarget.resultingOrder == layouts.map(\.id))

        // Dropping an unpinned tab between two ordinary tabs moves it there.
        let betweenContractsAndTestsX = layouts[4].x - 2
        let middleTarget = try #require(
            WorkbenchTabReorder.target(
                pointerX: betweenContractsAndTestsX,
                layouts: layouts,
                draggedDocumentId: Self.modelsOrderID
            )
        )
        #expect(middleTarget.insertionIndex == 4)
        #expect(middleTarget.changesOrder)
        #expect(middleTarget.resultingOrder == [
            Self.orderServiceID,
            "Program.cs",
            Self.contractsOrderID,
            Self.modelsOrderID,
            Self.testsProgramID,
        ])
        #expect(middleTarget.insertionX == layouts[4].x)
    }

    @Test("Drag cancellation leaves order and state untouched; commit preserves identity and pending close (#791, #792)")
    func dragCancellationAndCommitPreserveState() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            pinnedOrderService: true,
            modelsDirty: true,
            orderServiceDirty: true
        )
        let originalOrder = vm.openDocumentIds
        let activeID = try #require(vm.activeDocumentId)
        let layouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: activeID
        )

        // Start a preview drag from Models/Order.cs to the trailing edge.
        let preview = try #require(
            WorkbenchTabReorder.target(
                pointerX: layouts[4].x + layouts[4].width,
                layouts: layouts,
                draggedDocumentId: Self.modelsOrderID
            )
        )
        #expect(preview.changesOrder)

        // Cancellation (Escape) never applies the preview target.
        #expect(vm.openDocumentIds == originalOrder)
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.documents[Self.modelsOrderID]?.isDirty == true)
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)

        // A pending dirty-close decision must survive a committed reorder.
        vm.updateCursor(line: 9, column: 4, for: Self.modelsOrderID)
        vm.updateScrollOffset(120, for: Self.modelsOrderID)
        vm.requestCloseTab(Self.orderServiceID)
        let pendingTransition = try #require(vm.pendingTransition)
        #expect(vm.activeDocumentId == activeID)

        let committed = vm.reorderTab(
            documentId: Self.modelsOrderID,
            toInsertionIndex: 4,
            layouts: layouts
        )
        #expect(committed)
        #expect(vm.openDocumentIds == [
            Self.orderServiceID,
            "Program.cs",
            Self.contractsOrderID,
            Self.modelsOrderID,
            Self.testsProgramID,
        ])
        #expect(Set(vm.openDocumentIds) == Set(originalOrder))
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.pendingTransition == pendingTransition)
        #expect(vm.documents[Self.modelsOrderID]?.isDirty == true)
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)
        #expect(vm.documents[Self.modelsOrderID]?.cursorLine == 9)
        #expect(vm.documents[Self.modelsOrderID]?.cursorColumn == 4)
        #expect(vm.documents[Self.modelsOrderID]?.scrollOffset == 120)

        // Cancelling the pending close keeps the tab and its dirty contents.
        vm.cancelPendingTransition()
        #expect(vm.pendingTransition == nil)
        #expect(vm.openDocumentIds.contains(Self.orderServiceID))
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)
        #expect(vm.activeDocumentId == activeID)

        // Pinned tabs still refuse to move past the boundary.
        #expect(!vm.reorderTab(documentId: Self.orderServiceID, toInsertionIndex: 5))
        #expect(vm.openDocumentIds.first == Self.orderServiceID)
        #expect(vm.canMoveTabLeft(documentId: Self.orderServiceID) == false)
        #expect(vm.canMoveTabRight(documentId: Self.orderServiceID) == false)
    }

    @Test("Pinning a background document moves it into the leading group once and preserves active editing state (#792)")
    func pinGroupingPreservesActiveDocument() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .standard,
            pinnedOrderService: false,
            modelsDirty: true,
            orderServiceDirty: true
        )
        let activeID = try #require(vm.activeDocumentId)
        let originalOrder = vm.openDocumentIds
        vm.updateCursor(line: 11, column: 6, for: activeID)
        vm.updateScrollOffset(88, for: activeID)

        vm.togglePin(documentId: Self.orderServiceID)
        #expect(vm.openDocumentIds == [Self.orderServiceID] + originalOrder.filter { $0 != Self.orderServiceID })
        #expect(vm.openDocumentIds.filter { $0 == Self.orderServiceID }.count == 1)
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.documents[Self.orderServiceID]?.isPinned == true)
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)
        #expect(vm.documents[activeID]?.scrollOffset == 88)
        #expect(vm.documents[activeID]?.cursorLine == 11)
        #expect(vm.documents[activeID]?.cursorColumn == 6)

        let pinnedLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: activeID
        )
        #expect(pinnedLayouts.first?.id == Self.orderServiceID)
        #expect(pinnedLayouts.first?.isPinnedBoundary == true)

        vm.togglePin(documentId: Self.orderServiceID)
        #expect(Set(vm.openDocumentIds) == Set(originalOrder))
        #expect(vm.openDocumentIds.count == originalOrder.count)
        #expect(vm.activeDocumentId == activeID)
        #expect(vm.documents[Self.orderServiceID]?.isPinned == false)
        #expect(vm.documents[Self.orderServiceID]?.isDirty == true)

        // If an order arrives without pinned tabs leading, normalization moves
        // them once and preserves relative order inside each group.
        vm.togglePin(documentId: Self.orderServiceID)
        let ungrouped = [
            "Program.cs",
            Self.orderServiceID,
            Self.modelsOrderID,
            Self.contractsOrderID,
            Self.testsProgramID,
        ]
        #expect(vm.applyTabOrder(ungrouped))
        #expect(vm.groupedOpenDocumentIds == [
            Self.orderServiceID,
            "Program.cs",
            Self.modelsOrderID,
            Self.contractsOrderID,
            Self.testsProgramID,
        ])
        #expect(vm.normalizePinnedTabGrouping())
        #expect(vm.openDocumentIds == [
            Self.orderServiceID,
            "Program.cs",
            Self.modelsOrderID,
            Self.contractsOrderID,
            Self.testsProgramID,
        ])
        #expect(vm.normalizePinnedTabGrouping() == false)
        #expect(vm.activeDocumentId == activeID)
    }

    @Test("Thirty-document chooser reaches every tab once and reveals the final selection (#793)")
    func thirtyDocumentChooserReachesEveryTab() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .thirtyDocumentsFind,
            pinnedOrderService: true,
            modelsDirty: true,
            orderServiceDirty: true
        )
        #expect(vm.openDocuments.count == 30)

        let state = vm.documentChooserState
        let allIDs = state.items.map(\.id)
        #expect(allIDs.count == 30)
        #expect(Set(allIDs).count == 30)
        #expect(state.items.first?.id == Self.orderServiceID)
        #expect(state.items.first?.isPinned == true)

        // Repeated filenames receive the same parent hints as the strip.
        let layouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: vm.activeDocumentId
        )
        let chooserByID = Dictionary(uniqueKeysWithValues: state.items.map { ($0.id, $0) })
        for layout in layouts {
            if let hint = layout.parentHint {
                #expect(chooserByID[layout.id]?.contextLabel == hint)
            }
        }
        #expect(chooserByID["Program.cs"]?.contextLabel == "Api")
        #expect(chooserByID[Self.testsProgramID]?.contextLabel == "Tests")
        #expect(chooserByID[Self.modelsOrderID]?.contextLabel == "Models")
        #expect(chooserByID[Self.contractsOrderID]?.contextLabel == "Contracts")

        // Arrow navigation wraps through all 30 documents exactly once.
        let startID = try #require(allIDs.first)
        state.selectedDocumentId = startID
        var visited = Set<String>([startID])
        for _ in 1..<30 {
            state.moveSelection(delta: 1)
            let selected = try #require(state.selectedDocumentId)
            visited.insert(selected)
        }
        #expect(visited == Set(allIDs))
        #expect(visited.count == 30)
        state.moveSelection(delta: 1)
        #expect(state.selectedDocumentId == startID)

        // Selecting the final tab scrolls the window to it and activates it once.
        let finalID = try #require(allIDs.last)
        state.selectedDocumentId = allIDs[0]
        for _ in 1..<30 {
            state.moveSelection(delta: 1)
        }
        #expect(state.selectedDocumentId == finalID)
        #expect(state.windowStart(capacity: 9) == 21)
        let finalWindow = state.visibleWindow(capacity: 9)
        #expect(finalWindow.count == 9)
        #expect(finalWindow.last?.id == finalID)
        #expect(finalWindow.contains { $0.id == finalID })
        #expect(state.visibleWindow(capacity: 6).contains { $0.id == finalID })

        // Escape resets the keyboard highlight without changing active identity.
        let activeBeforeEscape = state.activeDocumentId
        state.selectedDocumentId = allIDs[0]
        state.resetSelectionToActive()
        #expect(state.selectedDocumentId == activeBeforeEscape)
        #expect(state.activeDocumentId == activeBeforeEscape)
        #expect(vm.activeDocumentId == activeBeforeEscape)

        state.selectedDocumentId = finalID
        #expect(state.commitSelection() == finalID)
        #expect(state.activeDocumentId == finalID)
    }

    @Test("Active reveal offset keeps the active tab visible in forty-plus tabs and preserves order on resize (#790, #793)")
    func activeRevealOffsetKeepsActiveVisible() throws {
        let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
            tabSet: .pinnedThirty,
            pinnedOrderService: true
        )
        let activeID = try #require(vm.activeDocumentId)
        let layouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: activeID
        )
        let totalWidth = try #require(layouts.last.map { $0.x + $0.width })
        let scrollWidth: CGFloat = 480

        // Active pinned tab is already visible at the leading edge.
        let pinnedActiveLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: vm.openDocumentIds.first
        )
        #expect(WorkbenchTabStripView.computeActiveRevealOffset(layouts: pinnedActiveLayouts, scrollWidth: scrollWidth) == 0)

        // Reveal the final tab in a narrow viewport without overscrolling.
        let finalID = try #require(layouts.last?.id)
        vm.activateDocument(finalID)
        let finalLayouts = WorkbenchTabStripView.computeEnhancedLayouts(
            documents: vm.openDocuments,
            activeDocumentId: finalID
        )
        let revealOffset = WorkbenchTabStripView.computeActiveRevealOffset(
            layouts: finalLayouts,
            scrollWidth: scrollWidth
        )
        let finalLayout = try #require(finalLayouts.last)
        #expect(abs(revealOffset - (totalWidth - scrollWidth)) < 0.001)
        #expect(revealOffset + scrollWidth >= finalLayout.x + finalLayout.width - 0.001)
        #expect(revealOffset <= finalLayout.x + 0.001)
        #expect(vm.activeDocumentId == finalID)
        #expect(vm.openDocumentIds == finalLayouts.map(\.id))

        // Resizing the viewport preserves active identity and pin order.
        for resizedWidth in [CGFloat(300), 620, 900, 1400] {
            let offset = WorkbenchTabStripView.computeActiveRevealOffset(
                layouts: finalLayouts,
                scrollWidth: resizedWidth
            )
            #expect(offset >= 0)
            #expect(offset <= max(0, totalWidth - resizedWidth) + 0.001)
            if resizedWidth >= finalLayout.width {
                #expect(offset + resizedWidth >= finalLayout.x + finalLayout.width - 0.001)
            }
        }
        #expect(vm.activeDocumentId == finalID)
        #expect(vm.openDocumentIds.first == Self.orderServiceID)
    }
}
