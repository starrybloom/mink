import AppKit
import CoreGraphics
import CoreText
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Home recent row multilingual fallback and enlarged text (#765)")
@MainActor
struct HomeRecentRowTypographyTests {
    private func workspace(
        name: String,
        path: String,
        fullPath: String? = nil,
        kind: RecentWorkspace.Kind = .solution,
        label: String = "Yesterday",
        pinned: Bool = false
    ) -> RecentWorkspace {
        RecentWorkspace(
            name: name,
            displayPath: path,
            fullPath: fullPath ?? path + "/" + name,
            kind: kind,
            lastOpenedLabel: label,
            isPinned: pinned
        )
    }

    // MARK: - Reference geometry

    @Test("Default scale preserves standard and compact reference geometry")
    func referenceGeometryAtDefault() {
        let standard = HomeRecentRowView.layoutMetrics(
            rowWidth: 484,
            isCompact: false,
            isPinned: true,
            textScale: 1,
            titleText: "Harbor.sln",
            pathText: "~/Developer/Commerce/Harbor",
            timestampText: "Yesterday"
        )
        #expect(standard.rowHeight == 49)
        #expect(standard.cornerRadius == 7)
        #expect(standard.scale == 1)
        #expect(standard.iconFrame == CGRect(x: 12, y: 15, width: 19, height: 19))
        #expect(standard.titleFrame == CGRect(x: 43, y: 6, width: 280, height: 17))
        #expect(standard.pathFrame == CGRect(x: 43, y: 26, width: 280, height: 15))
        #expect(standard.timestampFrame == CGRect(x: 335, y: 17, width: 107, height: 15))
        #expect(standard.pinFrame == CGRect(x: 455, y: 17, width: 14, height: 14))
        #expect(standard.titlePointSize == 14)
        #expect(standard.pathPointSize == 12)

        let compact = HomeRecentRowView.layoutMetrics(
            rowWidth: 358,
            isCompact: true,
            isPinned: true,
            textScale: 1,
            titleText: "Harbor.sln",
            pathText: "~/Developer/Commerce/Harbor",
            timestampText: "Yesterday"
        )
        #expect(compact.rowHeight == 50)
        #expect(compact.cornerRadius == 6)
        #expect(compact.iconFrame == CGRect(x: 10, y: 15, width: 18, height: 18))
        #expect(compact.titleFrame == CGRect(x: 39, y: 6, width: 283, height: 16))
        #expect(compact.pathFrame == CGRect(x: 39, y: 26, width: 283, height: 15))
        #expect(compact.timestampFrame == nil)
        #expect(compact.pinFrame == CGRect(x: 329, y: 15, width: 14, height: 14))
        #expect(compact.titlePointSize == 13)
    }

    // MARK: - Text scaling

    @Test("Environment text scale and dynamic type size resolve to one multiplier")
    func resolvedTextScaleHonorsEnvironmentAndDynamicType() {
        #expect(
            HomeRecentRowView.resolvedTextScale(
                environment: 1,
                dynamicTypeSize: .large
            ) == 1
        )
        #expect(
            HomeRecentRowView.resolvedTextScale(
                environment: 1.2,
                dynamicTypeSize: .large
            ) == 1.2
        )
        let combined = HomeRecentRowView.resolvedTextScale(
            environment: 1.2,
            dynamicTypeSize: .accessibility1
        )
        #expect(abs(combined - 1.8) < 0.0001)

        let scaled = HomeRecentRowView.layoutMetrics(
            rowWidth: 484,
            isCompact: false,
            isPinned: true,
            textScale: combined,
            titleText: "Harbor.sln",
            pathText: "~/Developer/Commerce/Harbor",
            timestampText: "Yesterday"
        )
        #expect(abs(scaled.scale - combined) < 0.0001)
        #expect(abs(scaled.titlePointSize - 14 * combined) < 0.0001)
        #expect(abs(scaled.pathPointSize - 12 * combined) < 0.0001)
        #expect(scaled.rowHeight > 49)
    }

    @Test("Enlarged text rows grow without clipping titles, paths, timestamps, or pins")
    func enlargedTextFitsWithinFrames() {
        for isCompact in [false, true] {
            let width: CGFloat = isCompact ? 358 : 484
            let base = HomeRecentRowView.layoutMetrics(
                rowWidth: width,
                isCompact: isCompact,
                isPinned: true,
                textScale: 1,
                titleText: "Harbor.sln",
                pathText: "~/Developer/Commerce/Harbor",
                timestampText: "Yesterday"
            )
            let large = HomeRecentRowView.layoutMetrics(
                rowWidth: width,
                isCompact: isCompact,
                isPinned: true,
                textScale: 1.5,
                titleText: "Harbor.sln",
                pathText: "~/Developer/Commerce/Harbor",
                timestampText: "Yesterday"
            )
            let style: MinkTypography.Style = isCompact ? .control : .rowTitle
            let titleLine = HomeRecentRowView.measuredLineHeight(
                for: style,
                textScale: 1.5,
                text: "Harbor.sln"
            )
            let pathLine = HomeRecentRowView.measuredLineHeight(
                for: .meta,
                textScale: 1.5,
                text: "~/Developer/Commerce/Harbor"
            )

            #expect(large.rowHeight > base.rowHeight)
            #expect(large.titleFrame.height >= titleLine)
            #expect(large.pathFrame.height >= pathLine)
            #expect(large.titleFrame.maxY <= large.pathFrame.minY)
            #expect(large.pathFrame.maxY <= large.rowHeight)
            #expect(large.iconFrame.minY >= 0)
            #expect(large.iconFrame.maxY <= large.rowHeight)
            if let pin = large.pinFrame {
                #expect(pin.minY >= 0)
                #expect(pin.maxY <= large.rowHeight)
            }
            if let timestamp = large.timestampFrame {
                #expect(timestamp.height >= HomeRecentRowView.measuredLineHeight(
                    for: .meta,
                    textScale: 1.5,
                    text: "Yesterday"
                ))
                #expect(timestamp.minY >= 0)
                #expect(timestamp.maxY <= large.rowHeight)
                #expect(timestamp.minX > large.titleFrame.maxX)
            }
        }
    }

    // MARK: - Multilingual fallback

    @Test("Arabic and CJK row text uses CoreText fallback fonts and reserves fallback line height")
    func multilingualFallbackFitsRow() {
        let baseFont = HomeRecentRowView.font(for: .rowTitle, textScale: 1)
        let samples: [(String, String, String)] = [
            ("مشروع الميناء", "~/المستندات/الميناء", "أمس"),
            ("港口项目", "~/文档/港口项目", "昨天"),
        ]

        for (title, path, timestamp) in samples {
            let fallbackTitle = CTFontCreateForString(
                baseFont as CTFont,
                title as CFString,
                CFRange(location: 0, length: (title as NSString).length)
            )
            let fallbackName = CTFontCopyPostScriptName(fallbackTitle) as String
            #expect(fallbackName != baseFont.fontName)

            let metrics = HomeRecentRowView.layoutMetrics(
                rowWidth: 484,
                isCompact: false,
                isPinned: true,
                textScale: 1,
                titleText: title,
                pathText: path,
                timestampText: timestamp
            )
            #expect(metrics.titleFrame.height >= HomeRecentRowView.measuredLineHeight(
                for: .rowTitle,
                textScale: 1,
                text: title
            ))
            #expect(metrics.pathFrame.height >= HomeRecentRowView.measuredLineHeight(
                for: .meta,
                textScale: 1,
                text: path
            ))
            #expect(metrics.titleFrame.maxY <= metrics.pathFrame.minY)
            #expect(metrics.pathFrame.maxY <= metrics.rowHeight)
            if let timestampFrame = metrics.timestampFrame {
                #expect(timestampFrame.height >= HomeRecentRowView.measuredLineHeight(
                    for: .meta,
                    textScale: 1,
                    text: timestamp
                ))
                #expect(timestampFrame.maxY <= metrics.rowHeight)
            }
        }
    }

    // MARK: - Focus bounds

    @Test("Focus ring clearance keeps outer and centered rings inside padded row bounds")
    func focusRingClearancePreventsClipping() {
        let outer = HomeRecentRowView.layoutMetrics(
            rowWidth: 484,
            isCompact: false,
            isPinned: false,
            usesCenteredFocusRing: false,
            textScale: 1.5,
            titleText: "Harbor.sln",
            pathText: "~/Developer/Commerce/Harbor",
            timestampText: "Yesterday"
        )
        #expect(outer.focusRingOutset == 2)
        #expect(outer.focusRingFrame.width == outer.rowWidth + 4)
        #expect(outer.focusRingFrame.height == outer.rowHeight + 4)
        let placedOuter = outer.focusRingFrame.offsetBy(dx: outer.focusRingOutset, dy: outer.focusRingOutset)
        #expect(placedOuter.minX >= 0)
        #expect(placedOuter.minY >= 0)
        #expect(placedOuter.maxX <= outer.paddedWidth)
        #expect(placedOuter.maxY <= outer.paddedHeight)

        let centered = HomeRecentRowView.layoutMetrics(
            rowWidth: 484,
            isCompact: false,
            isPinned: false,
            usesCenteredFocusRing: true,
            textScale: 1.5,
            titleText: "Harbor.sln",
            pathText: "~/Developer/Commerce/Harbor",
            timestampText: "Yesterday"
        )
        #expect(centered.focusRingOutset == 1)
        #expect(centered.focusRingFrame.width == centered.rowWidth + 2)
        #expect(centered.focusRingFrame.height == centered.rowHeight + 2)
        let placedCentered = centered.focusRingFrame.offsetBy(
            dx: centered.focusRingOutset,
            dy: centered.focusRingOutset
        )
        #expect(placedCentered.minX >= 0)
        #expect(placedCentered.minY >= 0)
        #expect(placedCentered.maxX <= centered.paddedWidth)
        #expect(placedCentered.maxY <= centered.paddedHeight)
    }

    // MARK: - List integration

    @Test("Recents list slots grow with text scale while preserving first-row reference positions")
    func listRowsGrowWithTextScale() {
        let pinned = workspace(name: "Harbor.sln", path: "~/Developer/Harbor", pinned: true)
        let recent = workspace(name: "Mink.sln", path: "~/Developer/oss/mink-native")

        let standard = HomeListLayout.make(
            pinned: [pinned],
            recently: [recent],
            footerDividerY: 487,
            isCompact: false,
            missingCardHeight: 132,
            textScale: 1
        )
        #expect(standard.pinnedHeaderY == 110)
        #expect(standard.slots[0].y == 132)
        #expect(standard.slots[0].height == 49)
        #expect(standard.recentHeaderY == 196)
        #expect(standard.slots[1].y == 218)

        let large = HomeListLayout.make(
            pinned: [pinned],
            recently: [recent],
            footerDividerY: 487,
            isCompact: false,
            missingCardHeight: 132,
            textScale: 1.5
        )
        let expectedPinnedHeight = HomeRecentRowView.layoutMetrics(
            rowWidth: 484,
            isCompact: false,
            isPinned: true,
            textScale: 1.5,
            titleText: pinned.name,
            pathText: pinned.displayPath,
            timestampText: pinned.lastOpenedLabel
        ).rowHeight
        #expect(large.pinnedHeaderY == 110)
        #expect(large.slots[0].y == standard.slots[0].y)
        #expect(large.slots[0].height == expectedPinnedHeight)
        #expect(large.slots[0].height > standard.slots[0].height)
        #expect((large.recentHeaderY ?? 0) > (standard.recentHeaderY ?? 0))
        #expect(large.slots[1].y > standard.slots[1].y)
        #expect(large.slots[1].y - (large.slots[0].y + large.slots[0].height) >= 2)
        #expect(large.contentBottom > standard.contentBottom)

        let compact = HomeListLayout.make(
            pinned: [pinned],
            recently: [recent],
            footerDividerY: 438,
            isCompact: true,
            missingCardHeight: 168,
            textScale: 1
        )
        #expect(compact.pinnedHeaderY == 112)
        #expect(compact.slots[0].y == 136)
        #expect(compact.slots[0].height == 50)
        #expect(compact.recentHeaderY == 198)
        #expect(compact.slots[1].y == 223)

        let compactLarge = HomeListLayout.make(
            pinned: [pinned],
            recently: [recent],
            footerDividerY: 438,
            isCompact: true,
            missingCardHeight: 168,
            textScale: 1.5
        )
        #expect(compactLarge.slots[0].y == compact.slots[0].y)
        #expect(compactLarge.slots[0].height > compact.slots[0].height)
        #expect(compactLarge.slots[1].y > compact.slots[1].y)
    }
}
