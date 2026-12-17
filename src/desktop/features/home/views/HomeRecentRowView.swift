import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// A single recent workspace row (484x49 at canonical width, 358x50 in compact
/// mode) with icon, name, middle-truncated path, recency (standard mode),
/// optional pin, hover/selected/focused states, and context menu.
@MainActor
public struct HomeRecentRowView: View {
    private let workspace: RecentWorkspace
    private let isSelected: Bool
    private let isFocused: Bool
    private let isHighlighted: Bool
    private let isCompact: Bool
    private let isWindowActive: Bool
    private let showsMutedSelectedText: Bool
    private let usesCenteredFocusRing: Bool
    private let onOpen: () -> Void
    private let onTogglePin: () -> Void
    private let onShowInFinder: () -> Void
    private let onCopyPath: () -> Void
    private let onRemove: () -> Void

    @Environment(\.minkTextScale) private var environmentTextScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isHovered = false

    public init(
        workspace: RecentWorkspace,
        isSelected: Bool,
        isFocused: Bool = false,
        isHighlighted: Bool = false,
        isCompact: Bool = false,
        isWindowActive: Bool = true,
        showsMutedSelectedText: Bool = false,
        usesCenteredFocusRing: Bool = false,
        onOpen: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onShowInFinder: @escaping () -> Void,
        onCopyPath: @escaping () -> Void = {},
        onRemove: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.isHighlighted = isHighlighted
        self.isCompact = isCompact
        self.isWindowActive = isWindowActive
        self.showsMutedSelectedText = showsMutedSelectedText
        self.usesCenteredFocusRing = usesCenteredFocusRing
        self.onOpen = onOpen
        self.onTogglePin = onTogglePin
        self.onShowInFinder = onShowInFinder
        self.onCopyPath = onCopyPath
        self.onRemove = onRemove
    }

    /// Layout metrics for the row content, scaled by the resolved text scale.
    /// At scale 1 the reference geometry (484x49 standard, 358x50 compact)
    /// is preserved exactly.
    public struct LayoutMetrics: Equatable {
        public let isCompact: Bool
        public let scale: CGFloat
        public let rowWidth: CGFloat
        public let rowHeight: CGFloat
        public let cornerRadius: CGFloat
        public let iconFrame: CGRect
        public let titleFrame: CGRect
        public let pathFrame: CGRect
        public let timestampFrame: CGRect?
        public let pinFrame: CGRect?
        public let titlePointSize: CGFloat
        public let pathPointSize: CGFloat
        public let timestampPointSize: CGFloat
        public let focusRingOutset: CGFloat
        public let focusRingFrame: CGRect

        /// The row bounds including clearance for its focus ring.
        public var paddedWidth: CGFloat {
            rowWidth + focusRingOutset * 2
        }

        public var paddedHeight: CGFloat {
            rowHeight + focusRingOutset * 2
        }
    }

    private struct VerticalMetrics {
        let scale: CGFloat
        let geometryScale: CGFloat
        let rowHeight: CGFloat
        let titleY: CGFloat
        let titleHeight: CGFloat
        let pathY: CGFloat
        let pathHeight: CGFloat
        let timestampY: CGFloat
        let timestampHeight: CGFloat
        let iconY: CGFloat
        let pinY: CGFloat
        let titleFont: NSFont
        let pathFont: NSFont
        let timestampFont: NSFont
    }

    /// Resolves the app-wide text scale and SwiftUI dynamic type size into one
    /// clamped multiplier. `.large` at environment scale 1 stays exactly 1.
    public static func resolvedTextScale(
        environment: CGFloat,
        dynamicTypeSize: DynamicTypeSize
    ) -> CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: nil,
            environment: environment,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    /// Scaled row font. CoreText falls back per glyph to system fonts for
    /// multilingual names and paths that the UI family does not cover.
    public static func font(
        for style: MinkTypography.Style,
        textScale: CGFloat
    ) -> NSFont {
        MinkTypography.nsFont(
            for: style,
            scale: MinkTypography.clampedTextScale(textScale)
        )
    }

    /// CoreText-measured line height for the actual text, including any
    /// fallback fonts CoreText selects for multilingual glyphs.
    public static func measuredLineHeight(
        for font: NSFont,
        text: String
    ) -> CGFloat {
        guard !text.isEmpty else {
            return MinkTypography.lineHeight(for: font)
        }
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return max(1, ceil(ascent + descent))
    }

    private static func requiredLineHeight(
        baseHeight: CGFloat,
        geometryScale: CGFloat,
        font: NSFont,
        text: String
    ) -> CGFloat {
        let scaledBase = ceil(baseHeight * geometryScale)
        guard !text.isEmpty else { return scaledBase }
        // Keep the exact reference geometry for plain ASCII rows at default
        // scale; multilingual rows can grow when CoreText fallback runs are
        // taller than the base UI font.
        if geometryScale == 1 && text.unicodeScalars.allSatisfy(\.isASCII) {
            return scaledBase
        }
        return max(scaledBase, measuredLineHeight(for: font, text: text))
    }

    public static func measuredLineHeight(
        for style: MinkTypography.Style,
        textScale: CGFloat,
        text: String
    ) -> CGFloat {
        measuredLineHeight(for: font(for: style, textScale: textScale), text: text)
    }

    /// Clearance the row needs around its visual bounds so focus rings are
    /// never clipped by the row view or the surrounding scroll viewport.
    public static func focusRingOutset(usesCenteredFocusRing: Bool) -> CGFloat {
        usesCenteredFocusRing ? 1 : 2
    }

    static func rowHeight(
        isCompact: Bool,
        textScale: CGFloat,
        titleText: String,
        pathText: String,
        timestampText: String
    ) -> CGFloat {
        if textScale == 1, titleText.utf8.allSatisfy({ $0 < 128 }), pathText.utf8.allSatisfy({ $0 < 128 }) {
            return isCompact ? 50 : 49
        }
        return verticalMetrics(
            isCompact: isCompact,
            textScale: textScale,
            titleText: titleText,
            pathText: pathText,
            timestampText: timestampText
        ).rowHeight
    }

    public static func layoutMetrics(
        rowWidth: CGFloat,
        isCompact: Bool,
        isPinned: Bool,
        usesCenteredFocusRing: Bool = false,
        textScale: CGFloat = 1,
        titleText: String = "",
        pathText: String = "",
        timestampText: String = ""
    ) -> LayoutMetrics {
        let vertical = verticalMetrics(
            isCompact: isCompact,
            textScale: textScale,
            titleText: titleText,
            pathText: pathText,
            timestampText: timestampText
        )
        let textX: CGFloat = isCompact ? 39 : 43
        let textWidth: CGFloat
        if isCompact {
            let trailingReserve: CGFloat = isPinned ? 36 : 12
            textWidth = max(rowWidth - 39 - trailingReserve, 120)
        } else {
            textWidth = max(rowWidth - 204, 120)
        }
        let titleFrame = CGRect(
            x: textX,
            y: vertical.titleY,
            width: textWidth,
            height: vertical.titleHeight
        )
        let pathFrame = CGRect(
            x: textX,
            y: vertical.pathY,
            width: textWidth,
            height: vertical.pathHeight
        )
        let iconFrame: CGRect
        let timestampFrame: CGRect?
        let pinFrame: CGRect?
        if isCompact {
            iconFrame = CGRect(x: 10, y: vertical.iconY, width: 18, height: 18)
            timestampFrame = nil
            pinFrame = isPinned
                ? CGRect(x: rowWidth - 29, y: vertical.pinY, width: 14, height: 14)
                : nil
        } else {
            iconFrame = CGRect(x: 12, y: vertical.iconY, width: 19, height: 19)
            timestampFrame = CGRect(
                x: rowWidth - 149,
                y: vertical.timestampY,
                width: 107,
                height: vertical.timestampHeight
            )
            pinFrame = isPinned
                ? CGRect(x: rowWidth - 29, y: vertical.pinY, width: 14, height: 14)
                : nil
        }
        let outset = focusRingOutset(usesCenteredFocusRing: usesCenteredFocusRing)
        let focusRingFrame = CGRect(
            x: -outset,
            y: -outset,
            width: rowWidth + outset * 2,
            height: vertical.rowHeight + outset * 2
        )
        return LayoutMetrics(
            isCompact: isCompact,
            scale: vertical.scale,
            rowWidth: rowWidth,
            rowHeight: vertical.rowHeight,
            cornerRadius: isCompact ? 6 : 7,
            iconFrame: iconFrame,
            titleFrame: titleFrame,
            pathFrame: pathFrame,
            timestampFrame: timestampFrame,
            pinFrame: pinFrame,
            titlePointSize: vertical.titleFont.pointSize,
            pathPointSize: vertical.pathFont.pointSize,
            timestampPointSize: vertical.timestampFont.pointSize,
            focusRingOutset: outset,
            focusRingFrame: focusRingFrame
        )
    }

    private static func verticalMetrics(
        isCompact: Bool,
        textScale: CGFloat,
        titleText: String,
        pathText: String,
        timestampText: String
    ) -> VerticalMetrics {
        let scale = MinkTypography.clampedTextScale(textScale)
        let geometryScale = max(1, scale)
        let titleStyle: MinkTypography.Style = isCompact ? .control : .rowTitle
        let titleFont = font(for: titleStyle, textScale: scale)
        let pathFont = font(for: .meta, textScale: scale)
        let timestampFont = pathFont
        let baseRowHeight: CGFloat = isCompact ? 50 : 49
        let baseTitleHeight: CGFloat = isCompact ? 16 : 17
        let baseGap: CGFloat = isCompact ? 4 : 3
        let baseBottomInset: CGFloat = isCompact ? 9 : 8

        let titleY = ceil(6 * geometryScale)
        let titleHeight = requiredLineHeight(
            baseHeight: baseTitleHeight,
            geometryScale: geometryScale,
            font: titleFont,
            text: titleText
        )
        let pathHeight = requiredLineHeight(
            baseHeight: 15,
            geometryScale: geometryScale,
            font: pathFont,
            text: pathText
        )
        let pathY = titleY + titleHeight + ceil(baseGap * geometryScale)
        let rowHeight = max(
            ceil(baseRowHeight * geometryScale),
            pathY + pathHeight + ceil(baseBottomInset * geometryScale)
        )
        let timestampHeight = requiredLineHeight(
            baseHeight: 15,
            geometryScale: geometryScale,
            font: timestampFont,
            text: timestampText
        )
        let timestampY = round((rowHeight - timestampHeight) / 2)
        let iconSize: CGFloat = isCompact ? 18 : 19
        let iconY: CGFloat
        let pinY: CGFloat
        if geometryScale == 1 {
            iconY = 15
            pinY = isCompact ? 15 : 17
        } else {
            let blockCenter = (titleY + pathY + pathHeight) / 2
            iconY = round(blockCenter - iconSize / 2)
            pinY = round(blockCenter - 14 / 2)
        }
        return VerticalMetrics(
            scale: scale,
            geometryScale: geometryScale,
            rowHeight: rowHeight,
            titleY: titleY,
            titleHeight: titleHeight,
            pathY: pathY,
            pathHeight: pathHeight,
            timestampY: timestampY,
            timestampHeight: timestampHeight,
            iconY: iconY,
            pinY: pinY,
            titleFont: titleFont,
            pathFont: pathFont,
            timestampFont: timestampFont
        )
    }

    public var body: some View {
        let effectiveHover = isHovered || isHighlighted
        let textScale = Self.resolvedTextScale(
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
        let rowHeight = Self.rowHeight(
            isCompact: isCompact,
            textScale: textScale,
            titleText: workspace.name,
            pathText: workspace.displayPath,
            timestampText: workspace.lastOpenedLabel
        )

        GeometryReader { proxy in
            let rowWidth = max(proxy.size.width, isCompact ? 240 : 320)
            let metrics = Self.layoutMetrics(
                rowWidth: rowWidth,
                isCompact: isCompact,
                isPinned: workspace.isPinned,
                usesCenteredFocusRing: usesCenteredFocusRing,
                textScale: textScale,
                titleText: workspace.name,
                pathText: workspace.displayPath,
                timestampText: workspace.lastOpenedLabel
            )

            Button(action: onOpen) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .circular)
                        .fill(backgroundColor(isHovering: effectiveHover))

                    if effectiveHover && !isSelected {
                        RoundedRectangle(cornerRadius: metrics.cornerRadius)
                            .strokeBorder(MinkPalette.hoverHighlightBorder.color, lineWidth: 1)
                    }

                    if isCompact {
                        compactRowContent(metrics: metrics)
                    } else {
                        standardRowContent(metrics: metrics)
                    }
                }
                .frame(width: metrics.rowWidth, height: metrics.rowHeight, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    if isFocused {
                        if usesCenteredFocusRing {
                            RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .circular)
                                .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                                .homePlaced(x: 0, y: 0, width: metrics.rowWidth, height: metrics.rowHeight)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        } else {
                            HomeOuterFocusRing(cornerRadius: metrics.cornerRadius, color: MinkPalette.primaryFocusRing.color)
                                .homePlaced(
                                    x: -2,
                                    y: -2,
                                    width: metrics.rowWidth + 4,
                                    height: metrics.rowHeight + 4
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: metrics.cornerRadius))
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .contextMenu {
                Button(workspace.isPinned ? "Unpin" : "Pin", action: onTogglePin)
                Button("Show in Finder", action: onShowInFinder)
                Button("Copy Path", action: onCopyPath)
                Divider()
                Button("Remove from Recents", role: .destructive, action: onRemove)
            }
            .accessibilityAction(named: Text(workspace.isPinned ? "Unpin" : "Pin")) {
                onTogglePin()
            }
            .accessibilityAction(named: Text("Copy Path")) {
                onCopyPath()
            }
            .accessibilityLabel(Text(workspace.accessibilityLabel))
            .accessibilityIdentifier("home.recentRow.\(workspace.id.uuidString)")
        }
        .frame(height: rowHeight)
    }

    @ViewBuilder
    private func compactRowContent(metrics: LayoutMetrics) -> some View {
        MinkIcon(iconName, size: 18)
            .foregroundStyle(MinkPalette.link.color)
            .homePlaced(
                x: metrics.iconFrame.minX,
                y: metrics.iconFrame.minY,
                width: metrics.iconFrame.width,
                height: metrics.iconFrame.height
            )

        MinkCrispText(
            workspace.name,
            font: Self.font(for: .control, textScale: metrics.scale),
            color: MinkPalette.ink.color,
            accessibilityHidden: true
        )
        .homePlaced(
            x: metrics.titleFrame.minX,
            y: metrics.titleFrame.minY,
            width: metrics.titleFrame.width,
            height: metrics.titleFrame.height,
            alignment: .leading
        )

        MinkCrispText(
            workspace.displayPath,
            font: Self.font(for: .meta, textScale: metrics.scale),
            color: MinkPalette.sub.color,
            truncationMode: .middle,
            accessibilityHidden: true
        )
        .homePlaced(
            x: metrics.pathFrame.minX,
            y: metrics.pathFrame.minY,
            width: metrics.pathFrame.width,
            height: metrics.pathFrame.height,
            alignment: .leading
        )
        .help(workspace.fullPath)

        if let pinFrame = metrics.pinFrame {
            MinkIcon(.pin, size: 14)
                .foregroundStyle(MinkPalette.link.color)
                .homePlaced(
                    x: pinFrame.minX,
                    y: pinFrame.minY,
                    width: pinFrame.width,
                    height: pinFrame.height
                )
        }
    }

    @ViewBuilder
    private func standardRowContent(metrics: LayoutMetrics) -> some View {
        MinkIcon(iconName, size: 19)
            .foregroundStyle(iconColor)
            .homePlaced(
                x: metrics.iconFrame.minX,
                y: metrics.iconFrame.minY,
                width: metrics.iconFrame.width,
                height: metrics.iconFrame.height
            )

        MinkCrispText(
            workspace.name,
            font: Self.font(for: .rowTitle, textScale: metrics.scale),
            color: primaryTextColor,
            accessibilityHidden: true
        )
        .homePlaced(
            x: metrics.titleFrame.minX,
            y: metrics.titleFrame.minY,
            width: metrics.titleFrame.width,
            height: metrics.titleFrame.height,
            alignment: .leading
        )

        MinkCrispText(
            workspace.displayPath,
            font: Self.font(for: .meta, textScale: metrics.scale),
            color: secondaryTextColor,
            truncationMode: .middle,
            accessibilityHidden: true
        )
        .homePlaced(
            x: metrics.pathFrame.minX,
            y: metrics.pathFrame.minY,
            width: metrics.pathFrame.width,
            height: metrics.pathFrame.height,
            alignment: .leading
        )
        .help(workspace.fullPath)

        if let timestampFrame = metrics.timestampFrame {
            MinkCrispText(
                workspace.lastOpenedLabel,
                font: Self.font(for: .meta, textScale: metrics.scale),
                color: secondaryTextColor,
                horizontalAlignment: .trailing,
                accessibilityHidden: true
            )
            .homePlaced(
                x: timestampFrame.minX,
                y: timestampFrame.minY,
                width: timestampFrame.width,
                height: timestampFrame.height,
                alignment: Alignment(horizontal: .trailing, vertical: .center)
            )
        }

        if let pinFrame = metrics.pinFrame {
            MinkIcon(.pin, size: 14)
                .foregroundStyle(HomeColors.rowProjectIcon.color)
                .homePlaced(
                    x: pinFrame.minX,
                    y: pinFrame.minY,
                    width: pinFrame.width,
                    height: pinFrame.height
                )
        }
    }

    private func backgroundColor(isHovering: Bool) -> Color {
        if isSelected {
            if !isWindowActive {
                return MinkPalette.homeInactiveRow.color
            }
            return isCompact
                ? MinkPalette.selection.color
                : MinkPalette.homeSelectedRow.color
        }
        if isHovering {
            return MinkPalette.hoverHighlightFill.color
        }
        return .clear
    }

    private var iconName: MinkIconName {
        switch workspace.kind {
        case .solution:
            return .layers
        case .project:
            return .box
        case .folder:
            return .folder
        }
    }

    private var iconColor: Color {
        if let iconTint = workspace.iconTint {
            switch iconTint {
            case .solution:
                return HomeColors.rowSolutionIcon.color
            case .project, .folder:
                return HomeColors.rowProjectIcon.color
            }
        }
        switch workspace.kind {
        case .solution:
            return HomeColors.rowSolutionIcon.color
        case .project, .folder:
            return HomeColors.rowProjectIcon.color
        }
    }

    private var primaryTextColor: Color {
        isSelected
            ? MinkPalette.homeTextSelectedPrimary.color
            : MinkPalette.homeTextPrimary.color
    }

    private var secondaryTextColor: Color {
        guard isSelected else { return MinkPalette.homeTextSecondary.color }
        if showsMutedSelectedText || !isWindowActive {
            return MinkPalette.homeTextSecondary.color
        }
        return MinkPalette.homeTextSelectedSecondary.color
    }
}
