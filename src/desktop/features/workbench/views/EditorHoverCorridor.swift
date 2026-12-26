import CoreGraphics
import Foundation

/// Geometry helper that keeps floating editor popovers (DataTips, Quick Info,
/// gutter hover controls, and Run to Click) alive while the pointer travels
/// from the anchor token or gutter row toward the popover across small gaps.
public enum EditorHoverCorridor: Sendable {
    /// Returns `true` when `pointer` lies inside `anchorRect`, inside
    /// `popoverRect` (with generous padding), or inside the connecting
    /// trapezoid corridor between their facing edges.
    public static func isPointerProtected(
        pointer: CGPoint,
        anchorRect: CGRect,
        popoverRect: CGRect,
        anchorPadding: CGFloat = 4,
        popoverPadding: CGFloat = 10
    ) -> Bool {
        if !anchorRect.isEmpty,
           anchorRect.insetBy(dx: -anchorPadding, dy: -anchorPadding).contains(pointer) {
            return true
        }
        if !popoverRect.isEmpty,
           popoverRect.insetBy(dx: -popoverPadding, dy: -popoverPadding).contains(pointer) {
            return true
        }
        guard !anchorRect.isEmpty, !popoverRect.isEmpty else {
            return false
        }

        // Popover placed below anchor.
        if popoverRect.minY >= anchorRect.maxY - 2 {
            let startY = anchorRect.maxY - anchorPadding
            let endY = popoverRect.minY + popoverPadding
            if pointer.y >= startY && pointer.y <= endY {
                let denom = max(1, popoverRect.minY - anchorRect.maxY)
                let t = min(1, max(0, (pointer.y - anchorRect.maxY) / denom))
                let minX = lerp(anchorRect.minX - 6, popoverRect.minX - popoverPadding, t)
                let maxX = lerp(anchorRect.maxX + 6, popoverRect.maxX + popoverPadding, t)
                if pointer.x >= minX && pointer.x <= maxX {
                    return true
                }
            }
        }

        // Popover placed above anchor.
        if popoverRect.maxY <= anchorRect.minY + 2 {
            let startY = popoverRect.maxY - popoverPadding
            let endY = anchorRect.minY + anchorPadding
            if pointer.y >= startY && pointer.y <= endY {
                let denom = max(1, anchorRect.minY - popoverRect.maxY)
                let t = min(1, max(0, (anchorRect.minY - pointer.y) / denom))
                let minX = lerp(anchorRect.minX - 6, popoverRect.minX - popoverPadding, t)
                let maxX = lerp(anchorRect.maxX + 6, popoverRect.maxX + popoverPadding, t)
                if pointer.x >= minX && pointer.x <= maxX {
                    return true
                }
            }
        }

        // Popover placed to the right of anchor (e.g., gutter hover bar / Run to Click).
        if popoverRect.minX >= anchorRect.maxX - 2 {
            let startX = anchorRect.maxX - anchorPadding
            let endX = popoverRect.minX + popoverPadding
            if pointer.x >= startX && pointer.x <= endX {
                let denom = max(1, popoverRect.minX - anchorRect.maxX)
                let t = min(1, max(0, (pointer.x - anchorRect.maxX) / denom))
                let minY = lerp(anchorRect.minY - 6, popoverRect.minY - popoverPadding, t)
                let maxY = lerp(anchorRect.maxY + 6, popoverRect.maxY + popoverPadding, t)
                if pointer.y >= minY && pointer.y <= maxY {
                    return true
                }
            }
        }

        // Popover placed to the left of anchor.
        if popoverRect.maxX <= anchorRect.minX + 2 {
            let startX = popoverRect.maxX - popoverPadding
            let endX = anchorRect.minX + anchorPadding
            if pointer.x >= startX && pointer.x <= endX {
                let denom = max(1, anchorRect.minX - popoverRect.maxX)
                let t = min(1, max(0, (anchorRect.minX - pointer.x) / denom))
                let minY = lerp(anchorRect.minY - 6, popoverRect.minY - popoverPadding, t)
                let maxY = lerp(anchorRect.maxY + 6, popoverRect.maxY + popoverPadding, t)
                if pointer.y >= minY && pointer.y <= maxY {
                    return true
                }
            }
        }

        return false
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}
