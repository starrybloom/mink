import CoreGraphics
import Foundation

/// Metrics for the Pencil `Editor / Member suggestions` popover (`ZnFJm`).
public enum CompletionPopoverLayout {
    public static let width: CGFloat = 214
    public static let cornerRadius: CGFloat = 7
    public static let popoverTextSize: CGFloat = 12
    public static let headerDividerY: CGFloat = 25
    public static let firstRowY: CGFloat = 29
    public static let rowPitch: CGFloat = 22
    public static let rowHeight: CGFloat = 22
    public static let selectedRowHeight: CGFloat = 21
    public static let bottomPadding: CGFloat = 3
    public static let maxVisibleRows: Int = 9

    /// Total height for `rowCount` rows. Seven rows reproduce the 185 pt
    /// Pencil frame; lists taller than `maxVisibleRows` scroll at that height.
    public static func height(forRowCount rowCount: Int) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        return firstRowY
            + rowPitch * CGFloat(rowCount - 1)
            + selectedRowHeight
            + bottomPadding
    }

    public static func rowY(_ index: Int) -> CGFloat {
        firstRowY + rowPitch * CGFloat(index)
    }

    public static func visibleHeight(forRowCount rowCount: Int) -> CGFloat {
        let visible = min(max(rowCount, 1), maxVisibleRows)
        return height(forRowCount: visible)
    }
}

/// Pure placement rule shared by the completion and Quick Info popovers:
/// anchor above the anchor rect with an 8 pt gap, flip below when the top of
/// the viewport would clip it, and clamp horizontally inside the viewport.
public enum EditorPopoverPlacement {
    public static let gap: CGFloat = 8

    public static func place(
        anchor: CGRect,
        size: CGSize,
        in viewport: CGSize,
        gap: CGFloat = EditorPopoverPlacement.gap
    ) -> CGPoint {
        let maxX = max(0, viewport.width - size.width)
        let x = min(max(0, anchor.minX), maxX)
        let above = anchor.minY - size.height - gap
        if above >= 0 {
            return CGPoint(x: x, y: above)
        }
        let below = anchor.maxY + gap
        let maxY = max(0, viewport.height - size.height)
        return CGPoint(x: x, y: min(max(0, below), maxY))
    }
}
