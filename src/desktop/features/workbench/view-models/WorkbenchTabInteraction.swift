import CoreGraphics
import Foundation

/// Pure geometry and ordering rules for live Domain 13 tab drag reordering.
/// Pinned and ordinary tabs form separate segments, so a drag target can never
/// cross the pinned boundary (`#792`).
public enum WorkbenchTabReorder {
    /// The resolved drop slot for a drag operation. `insertionIndex` is a slot
    /// in the pre-drag canonical tab order (`0...layouts.count`).
    public struct Target: Sendable, Equatable {
        public let insertionIndex: Int
        public let insertionX: CGFloat
        public let resultingOrder: [String]
        public let changesOrder: Bool

        public init(
            insertionIndex: Int,
            insertionX: CGFloat,
            resultingOrder: [String],
            changesOrder: Bool
        ) {
            self.insertionIndex = insertionIndex
            self.insertionX = insertionX
            self.resultingOrder = resultingOrder
            self.changesOrder = changesOrder
        }
    }

    /// Resolves the nearest tab boundary for `pointerX`, clamped to the dragged
    /// tab's pinned/unpinned segment.
    public static func insertionIndex(
        forPointerX pointerX: CGFloat,
        layouts: [EnhancedTabLayout],
        draggedDocumentId: String
    ) -> Int? {
        guard let draggedIndex = layouts.firstIndex(where: { $0.id == draggedDocumentId }) else {
            return nil
        }
        let draggedIsPinned = layouts[draggedIndex].document.isPinned
        let segmentIndices = layouts.indices.filter {
            layouts[$0].document.isPinned == draggedIsPinned
        }
        guard let segmentStart = segmentIndices.first,
              let segmentEnd = segmentIndices.last.map({ $0 + 1 }) else {
            return nil
        }

        var rawInsertionIndex = layouts.count
        for (index, layout) in layouts.enumerated() {
            if pointerX < layout.x + layout.width / 2 {
                rawInsertionIndex = index
                break
            }
        }
        return min(max(rawInsertionIndex, segmentStart), segmentEnd)
    }

    /// Resolves a live pointer position into an insertion target.
    public static func target(
        pointerX: CGFloat,
        layouts: [EnhancedTabLayout],
        draggedDocumentId: String
    ) -> Target? {
        guard let index = insertionIndex(
            forPointerX: pointerX,
            layouts: layouts,
            draggedDocumentId: draggedDocumentId
        ) else {
            return nil
        }
        return target(
            insertionIndex: index,
            layouts: layouts,
            draggedDocumentId: draggedDocumentId
        )
    }

    /// Resolves a candidate slot into the resulting order and insertion line x.
    public static func target(
        insertionIndex: Int,
        layouts: [EnhancedTabLayout],
        draggedDocumentId: String
    ) -> Target? {
        guard let draggedIndex = layouts.firstIndex(where: { $0.id == draggedDocumentId }) else {
            return nil
        }
        let draggedIsPinned = layouts[draggedIndex].document.isPinned
        let segmentIndices = layouts.indices.filter {
            layouts[$0].document.isPinned == draggedIsPinned
        }
        guard let segmentStart = segmentIndices.first,
              let segmentEnd = segmentIndices.last.map({ $0 + 1 }) else {
            return nil
        }

        let clampedInsertionIndex = min(max(insertionIndex, segmentStart), segmentEnd)
        let currentOrder = layouts.map(\.id)
        var resultingOrder = currentOrder
        resultingOrder.remove(at: draggedIndex)
        let adjustedIndex = clampedInsertionIndex > draggedIndex
            ? clampedInsertionIndex - 1
            : clampedInsertionIndex
        let destination = min(max(adjustedIndex, 0), resultingOrder.count)
        resultingOrder.insert(draggedDocumentId, at: destination)

        return Target(
            insertionIndex: clampedInsertionIndex,
            insertionX: insertionX(forInsertionIndex: clampedInsertionIndex, layouts: layouts),
            resultingOrder: resultingOrder,
            changesOrder: resultingOrder != currentOrder
        )
    }

    /// Horizontal position of a slot boundary in strip content coordinates.
    public static func insertionX(
        forInsertionIndex index: Int,
        layouts: [EnhancedTabLayout]
    ) -> CGFloat {
        guard let first = layouts.first else { return 0 }
        if index <= 0 { return first.x }
        if index >= layouts.count {
            let last = layouts[layouts.count - 1]
            return last.x + last.width
        }
        return layouts[index].x
    }
}

extension WorkbenchViewModel {
    /// Open document IDs in canonical strip presentation order: pinned
    /// documents first, with each group preserving its relative order.
    public var groupedOpenDocumentIds: [String] {
        let pinned = openDocumentIds.filter { documents[$0]?.isPinned == true }
        let unpinned = openDocumentIds.filter { documents[$0]?.isPinned != true }
        return pinned + unpinned
    }

    /// Moves any pinned documents into the leading group once while preserving
    /// relative order inside both groups (`#792`).
    @discardableResult
    public func normalizePinnedTabGrouping() -> Bool {
        let canonical = groupedOpenDocumentIds
        guard canonical != openDocumentIds else { return false }
        return applyTabOrder(canonical)
    }

    /// Reorders a tab to a slot in the enhanced strip's pinned-aware layout.
    @discardableResult
    public func reorderTab(
        documentId: String,
        toInsertionIndex insertionIndex: Int,
        layouts: [EnhancedTabLayout]? = nil
    ) -> Bool {
        let resolvedLayouts = layouts ?? WorkbenchTabStripView.computeEnhancedLayouts(
            documents: openDocuments,
            activeDocumentId: activeDocumentId
        )
        guard let target = WorkbenchTabReorder.target(
            insertionIndex: insertionIndex,
            layouts: resolvedLayouts,
            draggedDocumentId: documentId
        ), target.changesOrder else {
            return false
        }
        return applyTabOrder(target.resultingOrder)
    }

    /// Reorders a tab using a pointer x coordinate in canonical strip content
    /// coordinates.
    @discardableResult
    public func reorderTab(
        documentId: String,
        pointerX: CGFloat,
        layouts: [EnhancedTabLayout]? = nil
    ) -> Bool {
        let resolvedLayouts = layouts ?? WorkbenchTabStripView.computeEnhancedLayouts(
            documents: openDocuments,
            activeDocumentId: activeDocumentId
        )
        guard let target = WorkbenchTabReorder.target(
            pointerX: pointerX,
            layouts: resolvedLayouts,
            draggedDocumentId: documentId
        ), target.changesOrder else {
            return false
        }
        return applyTabOrder(target.resultingOrder)
    }

    /// Whether `documentId` can move one slot toward the leading edge without
    /// crossing the pinned boundary.
    public func canMoveTabLeft(documentId: String) -> Bool {
        guard let index = openDocumentIds.firstIndex(of: documentId), index > 0 else {
            return false
        }
        let isPinned = documents[documentId]?.isPinned == true
        let neighborPinned = documents[openDocumentIds[index - 1]]?.isPinned == true
        return isPinned == neighborPinned
    }

    /// Whether `documentId` can move one slot toward the trailing edge without
    /// crossing the pinned boundary.
    public func canMoveTabRight(documentId: String) -> Bool {
        guard let index = openDocumentIds.firstIndex(of: documentId),
              index + 1 < openDocumentIds.count else {
            return false
        }
        let isPinned = documents[documentId]?.isPinned == true
        let neighborPinned = documents[openDocumentIds[index + 1]]?.isPinned == true
        return isPinned == neighborPinned
    }
}
