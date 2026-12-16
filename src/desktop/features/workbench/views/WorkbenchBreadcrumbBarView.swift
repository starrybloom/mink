import AppKit
import MinkDesignSystem
import SwiftUI

/// 31pt symbol-path breadcrumb bar above the editor.
@MainActor
public struct WorkbenchBreadcrumbBarView: View {
    public let document: WorkbenchDocument

    public init(document: WorkbenchDocument) {
        self.document = document
    }

    public struct SegmentLayout: Equatable, Sendable {
        public let id: String
        public let iconX: CGFloat
        public let textX: CGFloat
        public let textWidth: CGFloat
        public let chevronX: CGFloat?
    }

    /// Computes dynamic non-overlapping horizontal coordinates for any breadcrumb
    /// segment list while matching Pencil's exact spacing for Harbor's symbol path.
    public static func computeLayouts(for segments: [BreadcrumbSegment]) -> [SegmentLayout] {
        let font = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
        var cursor: CGFloat = 15
        var layouts: [SegmentLayout] = []
        layouts.reserveCapacity(segments.count)

        for (index, segment) in segments.enumerated() {
            let iconX = cursor
            let textX = iconX + 21
            let measuredWidth = ceil(
                (segment.title as NSString).size(withAttributes: [.font: font]).width
            )
            let isLast = index == segments.count - 1
            let chevronX: CGFloat?
            if isLast {
                chevronX = nil
                cursor = textX + measuredWidth
            } else {
                let trailingGap = Self.trailingGapBeforeChevron(for: segment.icon)
                let nextChevronX = textX + measuredWidth + trailingGap
                chevronX = nextChevronX
                cursor = nextChevronX + 21
            }

            layouts.append(
                SegmentLayout(
                    id: segment.id,
                    iconX: iconX,
                    textX: textX,
                    textWidth: measuredWidth,
                    chevronX: chevronX
                )
            )
        }
        return layouts
    }

    private static func trailingGapBeforeChevron(for icon: BreadcrumbSegment.Icon) -> CGFloat {
        switch icon {
        case .project:
            return 13
        case .folder:
            return 7
        case .fileCode, .symbol, .method, .braces:
            return 16
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let segments = document.breadcrumbs
            let layouts = Self.computeLayouts(for: segments)
            let contentWidth = max(
                width,
                (layouts.last.map { $0.textX + $0.textWidth + 16 }) ?? width
            )

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(WorkbenchColors.breadcrumbBackground)
                    .frame(width: width, height: 31)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            let layout = layouts[index]
                            let isLast = index == segments.count - 1
                            let trailingGap = isLast ? 0 : Self.trailingGapBeforeChevron(for: segment.icon)

                            HStack(spacing: 0) {
                                breadcrumbIcon(for: segment)
                                    .frame(width: 14, height: 14)
                                    .padding(.top, 1)

                                Color.clear.frame(width: 7, height: 1)

                                Text(segment.title)
                                    .font(WorkbenchFonts.ui12Regular)
                                    .foregroundStyle(
                                        segment.isCurrent ? MinkPalette.ink.color : MinkPalette.sub.color
                                    )
                                    .lineLimit(1)
                                    .fixedSize()
                                    .drawingGroup()
                                    .frame(width: layout.textWidth, alignment: .leading)

                                if !isLast {
                                    Color.clear.frame(width: trailingGap, height: 1)

                                    WorkbenchIcon(
                                        .chevronRight,
                                        x: 0,
                                        y: 0,
                                        width: 11,
                                        height: 11,
                                        tint: MinkPalette.sub.color
                                    )
                                    .frame(width: 11, height: 11)
                                    .padding(.top, 2)

                                    Color.clear.frame(width: 10, height: 1)
                                }
                            }
                        }
                    }
                    .padding(.leading, 15)
                    .padding(.trailing, 15)
                    .padding(.top, 8)
                    .frame(minWidth: contentWidth, minHeight: 31, maxHeight: 31, alignment: .topLeading)
                }
                .frame(width: width, height: 31, alignment: .topLeading)
            }
            .frame(width: width, height: 31, alignment: .topLeading)
            .clipped()
        }
    }

    @ViewBuilder
    private func breadcrumbIcon(for segment: BreadcrumbSegment) -> some View {
        switch segment.icon {
        case .project:
            WorkbenchIcon(
                .box,
                x: 0,
                y: 0,
                width: 14,
                height: 14,
                tint: MinkPalette.iconProject.color
            )
        case .folder:
            WorkbenchIcon(
                .folder,
                x: 0,
                y: 0,
                width: 14,
                height: 14,
                tint: MinkPalette.iconProject.color
            )
        case .fileCode:
            WorkbenchIcon(
                .fileCode,
                x: 0,
                y: 0,
                width: 14,
                height: 14,
                tint: MinkPalette.iconProject.color
            )
        case .symbol:
            WorkbenchIcon(
                .circleDot,
                x: 0,
                y: 0,
                width: 14,
                height: 14,
                tint: MinkPalette.iconCSharp.color
            )
        case .method:
            WorkbenchIcon(
                .circleDot,
                x: 0,
                y: 0,
                width: 14,
                height: 14,
                tint: MinkPalette.iconCSharp.color
            )
        case .braces:
            WorkbenchIcon(
                .braces,
                x: 0,
                y: 0,
                width: 14,
                height: 14,
                tint: WorkbenchColors.tintJson
            )
        }
    }
}
