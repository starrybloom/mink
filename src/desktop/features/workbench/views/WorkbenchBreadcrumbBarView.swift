import MinkDesignSystem
import SwiftUI

/// 31pt symbol-path breadcrumb bar above the editor.
@MainActor
public struct WorkbenchBreadcrumbBarView: View {
    public let document: WorkbenchDocument

    public init(document: WorkbenchDocument) {
        self.document = document
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let segments = document.breadcrumbs
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(WorkbenchColors.breadcrumbBackground)
                    .frame(width: width, height: 31)

                if segments.count == 5 {
                    designedPath(segments)
                } else {
                    fallbackPath(segments)
                }
            }
            .frame(width: width, height: 31, alignment: .topLeading)
            .clipped()
        }
    }

    // Pencil's exact symbol-path geometry for the designed Harbor breadcrumb.
    private static let iconX: [CGFloat] = [15, 131, 230, 380, 514]
    private static let textX: [CGFloat] = [36, 152, 251, 401, 535]
    private static let chevronX: [CGFloat] = [110, 209, 359, 493]

    @ViewBuilder
    private func designedPath(_ segments: [BreadcrumbSegment]) -> some View {
        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
            if index < Self.iconX.count {
                breadcrumbIcon(for: segment)
                    .offset(x: Self.iconX[index], y: 9)
                WorkbenchLabel(
                    text: segment.title,
                    x: Self.textX[index],
                    y: 8,
                    font: WorkbenchFonts.ui12Regular,
                    color: segment.isCurrent ? MinkPalette.ink.color : MinkPalette.sub.color
                )
            }
            if index < Self.chevronX.count {
                WorkbenchIcon(
                    .chevronRight,
                    x: Self.chevronX[index],
                    y: 10,
                    width: 11,
                    height: 11,
                    tint: MinkPalette.sub.color
                )
            }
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

    @ViewBuilder
    private func fallbackPath(_ segments: [BreadcrumbSegment]) -> some View {
        HStack(spacing: 7) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                if index > 0 {
                    WorkbenchIcon(
                        .chevronRight,
                        x: 0,
                        y: 0,
                        width: 11,
                        height: 11,
                        tint: MinkPalette.sub.color
                    )
                }
                breadcrumbIcon(for: segment)
                Text(segment.title)
                    .font(WorkbenchFonts.ui12Regular)
                    .foregroundStyle(segment.isCurrent ? MinkPalette.ink.color : MinkPalette.sub.color)
                    .lineLimit(1)
                    .drawingGroup()
            }
        }
        .offset(x: 15, y: 8)
    }
}
