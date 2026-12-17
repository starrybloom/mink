import AppKit
import CoreGraphics
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

/// Live navigator text scaling and divider coverage (`#765`, `#767`).
@Suite("Workbench navigator text scale and dividers")
@MainActor
struct WorkbenchNavigatorTextScaleTests {
    @Test("Reference and live scale-1 rows keep their exported heights")
    func referenceHeightsUnchanged() {
        #expect(
            WorkbenchTreeRowView.resolvedRowHeight(
                baseHeight: WorkbenchTreeRowView.referenceRowHeight,
                text: "OrderService.cs",
                isBold: false,
                textScale: 1
            ) == WorkbenchTreeRowView.referenceRowHeight
        )
        #expect(
            WorkbenchTreeRowView.resolvedRowHeight(
                baseHeight: WorkbenchTreeRowView.liveRowHeight,
                text: "OrderService.cs",
                isBold: false,
                textScale: 1
            ) == WorkbenchTreeRowView.liveRowHeight
        )

        let reference = WorkbenchTreeRowView.RowGeometry(
            mode: .solutionView,
            depth: 0,
            rowWidth: 248,
            rowHeight: 26
        )
        #expect(reference.iconY == 5)
        #expect(reference.labelY == 5)
        #expect(reference.selectionHeight == 26)
        #expect(reference.focusRingHeight == 26)

        let live = WorkbenchTreeRowView.RowGeometry(
            mode: .fileView,
            depth: 0,
            rowWidth: 248,
            rowHeight: 24
        )
        #expect(live.iconY == 4)
        #expect(live.labelY == 4)
        #expect(live.selectionHeight == 24)
        #expect(live.focusRingHeight == 24)
    }

    @Test("Large-scale live rows grow naturally for Arabic and emoji labels")
    func naturalHeightForFallbackScripts() {
        let scale: CGFloat = 2
        let font = WorkbenchTreeRowView.labelFont(isBold: false, textScale: scale)
        #expect(font.pointSize > WorkbenchNSFonts.ui13Regular.pointSize)

        for name in ["ملف الطلب.cs", "🚀 Ship.cs", "ملف 🚀.cs"] {
            let lineHeight = WorkbenchTreeRowView.measuredLineHeight(for: name, font: font)
            #expect(lineHeight >= MinkTypography.lineHeight(for: font))
            let height = WorkbenchTreeRowView.resolvedRowHeight(
                baseHeight: WorkbenchTreeRowView.liveRowHeight,
                text: name,
                isBold: false,
                textScale: scale
            )
            #expect(height > WorkbenchTreeRowView.liveRowHeight)
            #expect(height >= lineHeight)

            let geometry = WorkbenchTreeRowView.RowGeometry(
                mode: .solutionView,
                depth: 0,
                rowWidth: 248,
                rowHeight: height,
                labelLineHeight: lineHeight,
                textScale: scale
            )
            #expect(abs((geometry.iconY + 8) - height / 2) < 0.001)
            #expect(abs((geometry.labelY + lineHeight / 2) - height / 2) < 0.001)
            #expect(geometry.iconY + 16 <= height)
            #expect(geometry.selectionHeight == height)
            #expect(geometry.focusRingHeight == height)
        }
    }

    @Test("Large-scale rows keep C# glyph and badge inside the row")
    func largeScaleGlyphAndBadgeGeometry() {
        let height = WorkbenchTreeRowView.resolvedRowHeight(
            baseHeight: WorkbenchTreeRowView.liveRowHeight,
            text: "OrderService.cs",
            isBold: false,
            textScale: 2
        )
        let geometry = WorkbenchTreeRowView.RowGeometry(
            mode: .solutionView,
            depth: 0,
            rowWidth: 248,
            rowHeight: height,
            textScale: 2,
            reservesScaledGlyph: true
        )
        #expect(geometry.csharpY >= 0)
        #expect(geometry.csharpY + geometry.csharpHeight <= height)
        #expect(geometry.textX >= geometry.iconX + geometry.csharpWidth)
        #expect(geometry.badgeX + geometry.badgeWidth <= 248)
        #expect(geometry.badgeY + ceil(15 * 2) <= height)
    }

    @Test("Sidebar chrome moves the tree below scaled headers while scale 1 stays fixed")
    func sidebarChromeTextScale() {
        let reference = WorkbenchNavigatorSidebarView.chromeOffsets(
            toolbarHeight: 40,
            isCompact: false,
            height: 1_000
        )
        #expect(reference.headerY == 88)
        #expect(reference.treeTop == 112)

        let large = WorkbenchNavigatorSidebarView.chromeOffsets(
            toolbarHeight: 40,
            isCompact: false,
            height: 1_000,
            textScale: 2
        )
        #expect(large.headerY >= large.segmentY + 42 + 4)
        #expect(large.treeTop > reference.treeTop)
        let headerLineHeight = MinkTypography.lineHeight(
            for: MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui, scale: 2)
        )
        #expect(large.treeTop >= large.headerY + headerLineHeight)

        let compactLarge = WorkbenchNavigatorSidebarView.chromeOffsets(
            toolbarHeight: 40,
            isCompact: true,
            height: 416,
            textScale: 2
        )
        #expect(compactLarge.treeTop > 30)
        #expect(compactLarge.segmentY > compactLarge.treeTop)
    }

    @Test("Sidebar draws one pixel-aligned hairline at standard and Retina scales")
    func singleDividedHairlineAtBothScales() {
        for scale in [CGFloat(1), CGFloat(2)] {
            let frame = WorkbenchNavigatorSidebarView.dividerFrame(
                containerWidth: 264,
                height: 760,
                scale: scale
            )
            #expect(frame.width == MinkMetrics.hairlineThickness)
            #expect(frame.minX == 263)
            #expect(frame.maxX == 264)
            #expect(frame.height == 760)
            #expect((frame.minX * scale).rounded() == frame.minX * scale)
            #expect(
                frame.minX == WorkbenchNavigatorSidebarView.pixelAlignedDividerX(
                    containerWidth: 264,
                    scale: scale
                )
            )
        }

        let fractional = WorkbenchNavigatorSidebarView.dividerFrame(
            containerWidth: 264.3,
            height: 760,
            scale: 2
        )
        #expect(fractional.width == MinkMetrics.hairlineThickness)
        #expect(fractional.minX == 263)
        #expect(fractional.maxX == 264)
        #expect((fractional.maxX * 2).rounded() == fractional.maxX * 2)
        #expect(fractional.maxX <= 264.3)
    }

    @Test("Sidebar opts into text scale without changing defaults")
    func sidebarTextScaleDefault() {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        let reference = WorkbenchNavigatorSidebarView(viewModel: vm)
        #expect(reference.textScale == nil)

        let scaled = WorkbenchNavigatorSidebarView(viewModel: vm, textScale: 2)
        #expect(scaled.textScale == 2)
    }
}
