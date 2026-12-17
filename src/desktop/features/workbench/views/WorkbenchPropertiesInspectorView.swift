import AppKit
import MinkDesignSystem
import SwiftUI

/// Resize boundary, drag grip, and live point-width readout rendered along the
/// leading edge of `WorkbenchPropertiesInspectorView` (`c4VUEY`/`nKFJN` &
/// `JRV0z`/`VRP4t`).
@MainActor
public struct WorkbenchPropertiesResizeOverlayView: View {
    public let resizeState: PropertiesInspectorResizeState
    public let boundaryX: CGFloat
    public let topY: CGFloat
    public let height: CGFloat
    /// When non-nil, renders the keyboard divider boundary and
    /// `Properties width` adjustment popover (`KB2IE` / `N08lD6`).
    public let keyboardResizeWidth: CGFloat?

    public init(
        resizeState: PropertiesInspectorResizeState,
        boundaryX: CGFloat,
        topY: CGFloat = 52,
        height: CGFloat = 1046,
        keyboardResizeWidth: CGFloat? = nil
    ) {
        self.resizeState = resizeState
        self.boundaryX = boundaryX
        self.topY = topY
        self.height = height
        self.keyboardResizeWidth = keyboardResizeWidth
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            switch resizeState {
            case .idle:
                EmptyView()
            case .hoveringDivider:
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.line.color)
                        .frame(width: 2, height: height)
                        .offset(x: boundaryX - 2, y: topY)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.sub.color)
                        .frame(width: 8, height: 56)
                        .offset(x: boundaryX - 4, y: topY + 454)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            case let .resizing(width):
                let readoutText = "\(Int(round(width))) pt"
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.link.color)
                        .frame(width: 4, height: height)
                        .offset(x: boundaryX - 2, y: topY)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.dialogPrimaryButtonFill.color)
                        .frame(width: 8, height: 56)
                        .offset(x: boundaryX - 4, y: topY + 454)

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.controlFace.color)
                            .frame(width: 74, height: 28)

                        WorkbenchLabel(
                            text: readoutText,
                            x: 15,
                            y: 6,
                            font: WorkbenchNSFonts.ui13Regular,
                            color: MinkPalette.ink.color,
                            accessibilityHidden: true
                        )
                    }
                    .frame(width: 74, height: 28, alignment: .topLeading)
                    .offset(x: boundaryX - 90, y: topY + 463)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Properties inspector width \(readoutText)")
                    .accessibilityIdentifier("workbench.properties.widthReadout")
                }
                .allowsHitTesting(false)
            }

            if let keyboardResizeWidth {
                Rectangle()
                    .fill(MinkPalette.primaryFocusRing.color)
                    .frame(width: 4, height: height)
                    .offset(x: boundaryX - 2, y: topY)
                    .accessibilityHidden(true)

                WorkbenchDividerAdjustmentPopoverView(width: keyboardResizeWidth)
                    .offset(x: boundaryX - 396, y: topY + 463)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Resizable Domain 13 Properties inspector supporting compact (`264pt`) and
/// expanded (`336pt`) layouts, all 20 properties across 5 collapsible groups,
/// live property filtering, copy-path command, choice controls, boolean switch,
/// drill-down links, and a contextual help footer.
@MainActor
public struct WorkbenchPropertiesInspectorView: View {
    @Bindable private var model: WorkbenchPropertiesModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale
    @State private var hoveredAction: String?
    @FocusState private var isFilterFocused: Bool
    public let usesLiveLayout: Bool
    public let textScale: CGFloat?

    private static let ui15Semibold = MinkTypography.nsFont(size: 15, weight: .semibold, family: .ui)
    private static let ui16Semibold = MinkTypography.nsFont(size: 16, weight: .semibold, family: .ui)
    private static let mono12Regular = MinkTypography.nsFont(size: 12, weight: .regular, family: .monospaced)
    private static let helpFooterHeight: CGFloat = 103

    public init(
        model: WorkbenchPropertiesModel,
        usesLiveLayout: Bool = false,
        textScale: CGFloat? = nil
    ) {
        self.model = model
        self.usesLiveLayout = usesLiveLayout
        self.textScale = textScale
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    private var isReferenceGeometry: Bool {
        !usesLiveLayout && resolvedTextScale == 1
    }

    public var body: some View {
        Group {
            if isReferenceGeometry {
                referenceBody
            } else {
                adaptiveBody
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Properties inspector")
        .accessibilityIdentifier("workbench.properties.inspector")
    }

    private var referenceBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let isCompact = width <= 290
            let layout = Metrics(width: width, isCompact: isCompact)
            let footerY = max(200, height - Self.helpFooterHeight)

            ZStack(alignment: .topLeading) {
                // Panel surface
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                // Header
                WorkbenchLabel(
                    text: "Properties",
                    x: 16,
                    y: 15,
                    font: Self.ui16Semibold,
                    color: MinkPalette.ink.color
                )
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("workbench.properties.title")

                headerIconButton(
                    id: "more",
                    icon: .ellipsis,
                    iconX: width - 66,
                    iconY: 16,
                    iconSize: 17,
                    label: "Properties options",
                    identifier: "workbench.properties.more"
                ) {}

                headerIconButton(
                    id: "close",
                    icon: .x,
                    iconX: width - 32,
                    iconY: 17,
                    iconSize: 15,
                    label: "Close Properties inspector",
                    identifier: "workbench.properties.close"
                ) {
                    model.onCloseInspector?()
                }

                // Filter bar
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.canvas.color)
                    .frame(width: max(40, width - 60), height: 28)
                    .offset(x: 14, y: 49)

                if model.isFilterFocused {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: max(44, width - 56), height: 32)
                        .offset(x: 12, y: 47)
                        .accessibilityHidden(true)
                }

                WorkbenchIcon(
                    .search,
                    x: 23,
                    y: 56,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )

                if model.filterQuery.isEmpty {
                    WorkbenchLabel(
                        text: "Filter properties",
                        x: 45,
                        y: 55,
                        font: WorkbenchNSFonts.ui13Regular,
                        color: MinkPalette.sub.color,
                        accessibilityHidden: true
                    )
                    .allowsHitTesting(false)
                }

                TextField("", text: $model.filterQuery)
                    .textFieldStyle(.plain)
                    .font(WorkbenchFonts.ui13Regular)
                    .foregroundStyle(MinkPalette.ink.color)
                    .frame(width: max(20, width - 100), height: 18)
                    .offset(x: 45, y: 54)
                    .accessibilityLabel("Filter properties")
                    .accessibilityIdentifier("workbench.properties.filter")

                headerIconButton(
                    id: "filterOptions",
                    icon: .listFilter,
                    iconX: width - 34,
                    iconY: 54,
                    iconSize: 18,
                    label: "Property filter options",
                    identifier: "workbench.properties.filterOptions"
                ) {}

                // Active file header + copy-path command
                WorkbenchIcon(
                    .fileCode,
                    x: 16,
                    y: 99,
                    width: 26,
                    height: 26,
                    tint: MinkPalette.pass.color
                )

                WorkbenchLabel(
                    text: model.documentFileName,
                    x: 53,
                    y: 92,
                    font: Self.ui15Semibold,
                    color: MinkPalette.ink.color,
                    width: max(40, width - 98),
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityIdentifier("workbench.properties.documentName")

                WorkbenchLabel(
                    text: model.documentLocationSubtitle,
                    x: 53,
                    y: 114,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color,
                    width: max(40, width - 98),
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityIdentifier("workbench.properties.documentPath")

                headerIconButton(
                    id: "copyPath",
                    icon: .copy,
                    iconX: width - 35,
                    iconY: 102,
                    iconSize: 15,
                    label: "Copy path for \(model.documentFileName)",
                    identifier: "workbench.properties.copyPath"
                ) {
                    model.copyPath()
                }

                // Property groups
                propertyGroupsBody(layout: layout, maxBottomY: footerY)

                // Contextual help footer pinned to the bottom edge
                contextHelpFooter(width: width, y: footerY)

                if width > 0 {
                    WorkbenchPanelDivider.inspector(model, width: width)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    // MARK: - Live / scaled adaptive layout (#765, #767, #794)

    private var adaptiveBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let layout = Metrics(
                width: width,
                isCompact: width <= 290,
                isReferenceGeometry: false,
                usesLiveLayout: usesLiveLayout,
                scale: resolvedTextScale
            )
            let footerY = max(layout.minimumFooterY, height - layout.helpFooterHeight)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                adaptiveHeader(width: width, layout: layout)
                adaptiveFilterBar(width: width, layout: layout)
                adaptiveDocumentHeader(width: width, layout: layout)
                propertyGroupsBody(
                    layout: layout,
                    maxBottomY: footerY,
                    bodyTop: layout.bodyTop
                )
                adaptiveContextHelpFooter(width: width, y: footerY, layout: layout)

                if width > 0 {
                    WorkbenchPanelDivider.inspector(model, width: width)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
    }

    @ViewBuilder
    private func adaptiveHeader(width: CGFloat, layout: Metrics) -> some View {
        WorkbenchLabel(
            text: "Properties",
            x: layout.titleX,
            y: layout.titleY,
            font: layout.titleFont,
            color: MinkPalette.ink.color
        )
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("workbench.properties.title")

        headerIconButton(
            id: "more",
            icon: .ellipsis,
            iconX: layout.moreIconX,
            iconY: layout.moreIconY,
            iconSize: layout.moreIconSize,
            label: "Properties options",
            identifier: "workbench.properties.more",
            buttonSize: layout.headerButtonSize,
            iconInset: layout.headerButtonInset
        ) {}

        headerIconButton(
            id: "close",
            icon: .x,
            iconX: layout.closeIconX,
            iconY: layout.closeIconY,
            iconSize: layout.closeIconSize,
            label: "Close Properties inspector",
            identifier: "workbench.properties.close",
            buttonSize: layout.headerButtonSize,
            iconInset: layout.headerButtonInset
        ) {
            model.onCloseInspector?()
        }
    }

    @ViewBuilder
    private func adaptiveFilterBar(width: CGFloat, layout: Metrics) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(MinkPalette.canvas.color)
            .frame(width: layout.filterBarWidth, height: layout.filterBarHeight)
            .offset(x: layout.filterBarX, y: layout.filterBarY)

        if model.isFilterFocused {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                .frame(width: layout.filterFocusWidth, height: layout.filterFocusHeight)
                .offset(x: layout.filterFocusX, y: layout.filterFocusY)
                .accessibilityHidden(true)
        }

        WorkbenchIcon(
            .search,
            x: layout.searchIconX,
            y: layout.searchIconY,
            width: layout.searchIconSize,
            height: layout.searchIconSize,
            tint: MinkPalette.sub.color
        )

        if model.filterQuery.isEmpty {
            WorkbenchLabel(
                text: "Filter properties",
                x: layout.filterTextX,
                y: layout.filterPlaceholderY,
                font: layout.filterFont,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)
        }

        TextField("", text: $model.filterQuery)
            .textFieldStyle(.plain)
            .font(layout.filterSwiftUIFont)
            .foregroundStyle(MinkPalette.ink.color)
            .focused($isFilterFocused)
            .onChange(of: isFilterFocused) { _, focused in
                if model.isFilterFocused != focused {
                    model.isFilterFocused = focused
                }
            }
            .onChange(of: model.isFilterFocused, initial: true) { _, focused in
                if isFilterFocused != focused {
                    isFilterFocused = focused
                }
            }
            .frame(width: layout.filterFieldWidth, height: layout.filterFieldHeight)
            .offset(x: layout.filterFieldX, y: layout.filterFieldY)
            .accessibilityLabel("Filter properties")
            .accessibilityIdentifier("workbench.properties.filter")

        headerIconButton(
            id: "filterOptions",
            icon: .listFilter,
            iconX: layout.filterOptionsIconX,
            iconY: layout.filterOptionsIconY,
            iconSize: layout.filterOptionsIconSize,
            label: "Property filter options",
            identifier: "workbench.properties.filterOptions",
            buttonSize: layout.filterOptionsButtonSize,
            iconInset: layout.filterOptionsButtonInset
        ) {}
    }

    @ViewBuilder
    private func adaptiveDocumentHeader(width: CGFloat, layout: Metrics) -> some View {
        WorkbenchIcon(
            .fileCode,
            x: layout.documentIconX,
            y: layout.documentIconY,
            width: layout.documentIconSize,
            height: layout.documentIconSize,
            tint: MinkPalette.pass.color
        )

        WorkbenchLabel(
            text: model.documentFileName,
            x: layout.documentNameX,
            y: layout.documentNameY,
            font: layout.documentNameFont,
            color: MinkPalette.ink.color,
            width: layout.documentTextWidth,
            alignment: .leading,
            truncationMode: .tail
        )
        .accessibilityIdentifier("workbench.properties.documentName")

        WorkbenchLabel(
            text: model.documentLocationSubtitle,
            x: layout.documentNameX,
            y: layout.documentSubtitleY,
            font: layout.subtitleFont,
            color: MinkPalette.sub.color,
            width: layout.documentTextWidth,
            alignment: .leading,
            truncationMode: .tail
        )
        .accessibilityIdentifier("workbench.properties.documentPath")

        headerIconButton(
            id: "copyPath",
            icon: .copy,
            iconX: layout.copyIconX,
            iconY: layout.copyIconY,
            iconSize: layout.copyIconSize,
            label: "Copy path for \(model.documentFileName)",
            identifier: "workbench.properties.copyPath",
            buttonSize: layout.copyButtonSize,
            iconInset: layout.headerButtonInset
        ) {
            model.copyPath()
        }
    }

    @ViewBuilder
    private func adaptiveContextHelpFooter(width: CGFloat, y: CGFloat, layout: Metrics) -> some View {
        let entry = model.selectedEntry
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.rail.color)
                .frame(width: width, height: layout.helpFooterHeight)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)
                .accessibilityHidden(true)

            WorkbenchIcon(
                .info,
                x: layout.helpIconX,
                y: layout.helpIconY,
                width: layout.helpIconSize,
                height: layout.helpIconSize,
                tint: MinkPalette.link.color
            )

            WorkbenchLabel(
                text: entry?.helpTitle ?? "Properties",
                x: layout.helpTitleX,
                y: layout.helpTitleY,
                font: layout.helpTitleFont,
                color: MinkPalette.ink.color
            )
            .accessibilityIdentifier("workbench.properties.helpTitle")

            MinkCrispText(
                entry?.helpDescription ?? "Select a property to inspect its effect.",
                font: layout.helpBodyFont,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                verticalAlignment: .top,
                lineLimit: 3,
                truncationMode: .tail,
                lineSpacing: layout.helpLineSpacing
            )
            .frame(width: max(0, width - 2 * layout.helpBodyX), alignment: .topLeading)
            .offset(x: layout.helpBodyX, y: layout.helpBodyY)
            .accessibilityIdentifier("workbench.properties.helpBody")
        }
        .frame(width: width, height: layout.helpFooterHeight, alignment: .topLeading)
        .offset(x: 0, y: y)
    }

    // MARK: - Layout metrics

    @MainActor
    struct Metrics {
        let width: CGFloat
        let isCompact: Bool
        let isReferenceGeometry: Bool
        let usesLiveLayout: Bool
        let scale: CGFloat

        init(
            width: CGFloat,
            isCompact: Bool,
            isReferenceGeometry: Bool = true,
            usesLiveLayout: Bool = false,
            scale: CGFloat = 1
        ) {
            self.width = width
            self.isCompact = isCompact
            self.isReferenceGeometry = isReferenceGeometry
            self.usesLiveLayout = usesLiveLayout
            self.scale = MinkTypography.clampedTextScale(scale)
        }

        static func layoutMetrics(
            width: CGFloat,
            usesLiveLayout: Bool,
            textScale: CGFloat = 1
        ) -> Metrics {
            Metrics(
                width: width,
                isCompact: width <= 290,
                isReferenceGeometry: false,
                usesLiveLayout: usesLiveLayout,
                scale: textScale
            )
        }

        private func font(
            _ baseSize: CGFloat,
            weight: MinkTypography.Weight,
            family: MinkTypography.Family = .ui,
            reference: @autoclosure () -> NSFont
        ) -> NSFont {
            if isReferenceGeometry { return reference() }
            return MinkTypography.nsFont(
                size: baseSize * scale,
                weight: weight,
                family: family
            )
        }

        var titleFont: NSFont {
            font(16, weight: .semibold, reference: WorkbenchPropertiesInspectorView.ui16Semibold)
        }

        var documentNameFont: NSFont {
            font(15, weight: .semibold, reference: WorkbenchPropertiesInspectorView.ui15Semibold)
        }

        var subtitleFont: NSFont {
            font(12, weight: .regular, reference: WorkbenchNSFonts.ui12Regular)
        }

        var filterFont: NSFont {
            font(13, weight: .regular, reference: WorkbenchNSFonts.ui13Regular)
        }

        var filterSwiftUIFont: Font {
            MinkTypography.font(size: 13 * scale, weight: .regular, family: .ui)
        }

        var groupFont: NSFont {
            font(13, weight: .semibold, reference: WorkbenchNSFonts.ui13Semibold)
        }

        var valueFont: NSFont {
            isCompact
                ? font(12, weight: .regular, reference: WorkbenchNSFonts.ui12Regular)
                : font(13, weight: .regular, reference: WorkbenchNSFonts.ui13Regular)
        }

        var selectedLabelFont: NSFont {
            isCompact
                ? font(12, weight: .medium, reference: WorkbenchNSFonts.ui12Medium)
                : font(13, weight: .medium, reference: WorkbenchNSFonts.ui13Medium)
        }

        var monoFont: NSFont {
            isCompact
                ? font(12, weight: .regular, family: .monospaced, reference: WorkbenchPropertiesInspectorView.mono12Regular)
                : font(13, weight: .regular, family: .monospaced, reference: WorkbenchNSFonts.mono13Regular)
        }

        var helpTitleFont: NSFont {
            font(13, weight: .semibold, reference: WorkbenchNSFonts.ui13Semibold)
        }

        var helpBodyFont: NSFont {
            font(13, weight: .regular, reference: WorkbenchNSFonts.ui13Regular)
        }

        // MARK: Header

        var headerHeight: CGFloat {
            usesLiveLayout
                ? MinkTypography.toolHeaderHeight(forTextScale: scale)
                : ceil(36 * scale)
        }

        var headerButtonSize: CGFloat {
            isReferenceGeometry ? 24 : ceil(24 * scale)
        }

        var headerButtonInset: CGFloat {
            isReferenceGeometry ? 4 : ceil(4 * scale)
        }

        var titleX: CGFloat {
            isReferenceGeometry ? 16 : ceil(16 * scale)
        }

        var titleY: CGFloat {
            if isReferenceGeometry { return 15 }
            let lineHeight = MinkTypography.lineHeight(for: titleFont)
            return max(0, round((headerHeight - lineHeight) / 2))
        }

        var moreIconSize: CGFloat {
            isReferenceGeometry ? 17 : ceil(17 * scale)
        }

        var moreIconX: CGFloat {
            if isReferenceGeometry { return width - 66 }
            let closeButtonX = width - ceil(12 * scale) - headerButtonSize
            let moreButtonX = closeButtonX - ceil(10 * scale) - headerButtonSize
            return moreButtonX + round((headerButtonSize - moreIconSize) / 2)
        }

        var moreIconY: CGFloat {
            if isReferenceGeometry { return 16 }
            let buttonY = round((headerHeight - headerButtonSize) / 2)
            return buttonY + round((headerButtonSize - moreIconSize) / 2)
        }

        var closeIconSize: CGFloat {
            isReferenceGeometry ? 15 : ceil(15 * scale)
        }

        var closeIconX: CGFloat {
            if isReferenceGeometry { return width - 32 }
            let closeButtonX = width - ceil(12 * scale) - headerButtonSize
            return closeButtonX + round((headerButtonSize - closeIconSize) / 2)
        }

        var closeIconY: CGFloat {
            if isReferenceGeometry { return 17 }
            let buttonY = round((headerHeight - headerButtonSize) / 2)
            return buttonY + round((headerButtonSize - closeIconSize) / 2)
        }

        var copyIconSize: CGFloat {
            isReferenceGeometry ? 15 : ceil(15 * scale)
        }

        var copyButtonSize: CGFloat {
            isReferenceGeometry ? 24 : max(ceil(24 * scale), ceil(MinkTypography.lineHeight(for: subtitleFont) + 6 * scale))
        }

        // MARK: Filter bar

        var filterBarX: CGFloat { isReferenceGeometry ? 14 : ceil(14 * scale) }

        var filterBarY: CGFloat {
            isReferenceGeometry ? 49 : headerHeight + ceil(8 * scale)
        }

        var filterBarWidth: CGFloat {
            if isReferenceGeometry { return max(40, width - 60) }
            return max(1, width - filterBarX - ceil(46 * scale))
        }

        var filterBarHeight: CGFloat {
            if isReferenceGeometry { return 28 }
            return max(ceil(28 * scale), MinkTypography.lineHeight(for: filterFont) + ceil(8 * scale))
        }

        var filterFocusX: CGFloat { isReferenceGeometry ? 12 : filterBarX - ceil(2 * scale) }
        var filterFocusY: CGFloat { isReferenceGeometry ? 47 : filterBarY - ceil(2 * scale) }
        var filterFocusWidth: CGFloat {
            isReferenceGeometry ? max(44, width - 56) : filterBarWidth + ceil(4 * scale)
        }
        var filterFocusHeight: CGFloat {
            isReferenceGeometry ? 32 : filterBarHeight + ceil(4 * scale)
        }

        var searchIconSize: CGFloat { isReferenceGeometry ? 14 : ceil(14 * scale) }
        var searchIconX: CGFloat { isReferenceGeometry ? 23 : filterBarX + ceil(9 * scale) }
        var searchIconY: CGFloat {
            isReferenceGeometry ? 56 : round(filterBarY + (filterBarHeight - searchIconSize) / 2)
        }

        var filterTextX: CGFloat { isReferenceGeometry ? 45 : filterBarX + ceil(31 * scale) }
        var filterPlaceholderY: CGFloat {
            if isReferenceGeometry { return 55 }
            let lineHeight = MinkTypography.lineHeight(for: filterFont)
            return round(filterBarY + (filterBarHeight - lineHeight) / 2)
        }

        var filterFieldX: CGFloat { filterTextX }
        var filterFieldHeight: CGFloat {
            if isReferenceGeometry { return 18 }
            return max(ceil(18 * scale), MinkTypography.lineHeight(for: filterFont))
        }
        var filterFieldY: CGFloat {
            if isReferenceGeometry { return 54 }
            return round(filterBarY + (filterBarHeight - filterFieldHeight) / 2)
        }
        var filterFieldWidth: CGFloat {
            if isReferenceGeometry { return max(20, width - 100) }
            return max(ceil(20 * scale), filterBarWidth - ceil(31 * scale) - ceil(9 * scale))
        }

        var filterOptionsIconSize: CGFloat { isReferenceGeometry ? 18 : ceil(18 * scale) }
        var filterOptionsIconX: CGFloat {
            isReferenceGeometry ? width - 34 : width - ceil(34 * scale)
        }
        var filterOptionsIconY: CGFloat {
            if isReferenceGeometry { return 54 }
            return round(filterBarY + (filterBarHeight - filterOptionsIconSize) / 2)
        }
        var filterOptionsButtonSize: CGFloat {
            isReferenceGeometry ? 24 : max(ceil(24 * scale), filterOptionsIconSize + ceil(8 * scale))
        }
        var filterOptionsButtonInset: CGFloat {
            isReferenceGeometry ? 4 : ceil(4 * scale)
        }

        // MARK: Document header

        var documentIconSize: CGFloat { isReferenceGeometry ? 26 : ceil(26 * scale) }
        var documentIconX: CGFloat { isReferenceGeometry ? 16 : ceil(16 * scale) }
        var documentIconY: CGFloat {
            if isReferenceGeometry { return 99 }
            return documentBlockTop + max(0, round((documentBlockBottom - documentBlockTop - documentIconSize) / 2))
        }
        var documentNameX: CGFloat {
            isReferenceGeometry ? 53 : documentIconX + documentIconSize + ceil(11 * scale)
        }
        var documentNameY: CGFloat {
            isReferenceGeometry ? 92 : documentBlockTop
        }
        var documentSubtitleY: CGFloat {
            if isReferenceGeometry { return 114 }
            return documentNameY + MinkTypography.lineHeight(for: documentNameFont) + ceil(4 * scale)
        }
        var documentTextWidth: CGFloat {
            if isReferenceGeometry { return max(40, width - 98) }
            return max(0, copyButtonX - documentNameX - ceil(8 * scale))
        }
        var copyIconX: CGFloat {
            if isReferenceGeometry { return width - 35 }
            return copyButtonX + round((copyButtonSize - copyIconSize) / 2)
        }
        var copyIconY: CGFloat {
            if isReferenceGeometry { return 102 }
            return copyButtonY + round((copyButtonSize - copyIconSize) / 2)
        }
        private var copyButtonX: CGFloat {
            width - ceil(15 * scale) - copyButtonSize
        }
        private var copyButtonY: CGFloat {
            documentBlockTop + round((documentBlockBottom - documentBlockTop - copyButtonSize) / 2)
        }
        private var documentBlockTop: CGFloat {
            filterBarY + filterBarHeight + ceil(14 * scale)
        }
        private var documentBlockBottom: CGFloat {
            documentSubtitleY + MinkTypography.lineHeight(for: subtitleFont)
        }

        var bodyTop: CGFloat {
            isReferenceGeometry
                ? 148
                : documentBlockBottom + ceil(12 * scale)
        }

        // MARK: Group and row geometry

        var groupHeaderHeight: CGFloat {
            if isReferenceGeometry { return 42 }
            return max(ceil(42 * scale), MinkTypography.lineHeight(for: groupFont) + ceil(16 * scale))
        }

        var rowHeight: CGFloat {
            if isReferenceGeometry { return 29 }
            return max(ceil(29 * scale), MinkTypography.lineHeight(for: valueFont) + ceil(12 * scale))
        }

        var rowTextInset: CGFloat {
            if isReferenceGeometry { return 0 }
            return round((rowHeight - MinkTypography.lineHeight(for: valueFont)) / 2)
        }

        var groupBreathing: CGFloat { ceil(1 * scale) }

        var dividerX: CGFloat { isReferenceGeometry ? 15 : ceil(15 * scale) }
        var dividerWidth: CGFloat { max(0, width - 2 * dividerX) }
        var selectionX: CGFloat { isReferenceGeometry ? 9 : ceil(9 * scale) }
        var selectionWidth: CGFloat { max(0, width - 2 * selectionX) }
        var labelX: CGFloat { isReferenceGeometry ? 19 : ceil(19 * scale) }
        var valueX: CGFloat { isCompact ? 127 : 151 }
        var controlX: CGFloat { isCompact ? 120 : 144 }
        var controlWidth: CGFloat {
            min(ceil(176 * scale), max(ceil(48 * scale), width - controlX - ceil(16 * scale)))
        }
        var chevronX: CGFloat {
            isReferenceGeometry ? width - 36 : controlX + controlWidth - ceil(20 * scale)
        }
        var switchX: CGFloat {
            isReferenceGeometry ? width - 51 : width - ceil(18 * scale) - ceil(33 * scale)
        }
        var labelWidth: CGFloat? {
            isReferenceGeometry ? nil : max(0, valueX - labelX - ceil(8 * scale))
        }
        var valuePlainWidth: CGFloat? {
            isReferenceGeometry ? nil : max(0, width - valueX - ceil(16 * scale))
        }
        var controlHeight: CGFloat {
            if isReferenceGeometry { return 23 }
            return max(ceil(23 * scale), MinkTypography.lineHeight(for: valueFont) + ceil(6 * scale))
        }
        var choiceControlYOffset: CGFloat {
            if isReferenceGeometry { return -3 }
            return round((MinkTypography.lineHeight(for: valueFont) - controlHeight) / 2)
        }
        var choiceTextWidth: CGFloat {
            isReferenceGeometry
                ? 0
                : max(0, chevronX - valueX - ceil(8 * scale))
        }
        var trackWidth: CGFloat { isReferenceGeometry ? 33 : ceil(33 * scale) }
        var trackHeight: CGFloat { isReferenceGeometry ? 19 : ceil(19 * scale) }
        var thumbSize: CGFloat { isReferenceGeometry ? 15 : ceil(15 * scale) }
        var thumbOffOffset: CGFloat { isReferenceGeometry ? 2 : ceil(2 * scale) }
        var thumbOnOffset: CGFloat { isReferenceGeometry ? 15 : trackWidth - ceil(18 * scale) }
        var toggleTrackYOffset: CGFloat {
            if isReferenceGeometry { return -1 }
            return round((MinkTypography.lineHeight(for: valueFont) - trackHeight) / 2)
        }
        var toggleThumbYOffset: CGFloat {
            if isReferenceGeometry { return 1 }
            return round((MinkTypography.lineHeight(for: valueFont) - thumbSize) / 2)
        }
        var toggleHitWidth: CGFloat { isReferenceGeometry ? 37 : trackWidth + ceil(4 * scale) }
        var toggleHitHeight: CGFloat {
            isReferenceGeometry ? 23 : max(controlHeight, trackHeight + ceil(4 * scale))
        }
        var toggleHitXOffset: CGFloat { isReferenceGeometry ? -2 : -ceil(2 * scale) }
        var toggleHitYOffset: CGFloat {
            if isReferenceGeometry { return -3 }
            return round((MinkTypography.lineHeight(for: valueFont) - toggleHitHeight) / 2)
        }
        var statusIconSize: CGFloat { isReferenceGeometry ? 14 : ceil(14 * scale) }
        var statusTextGap: CGFloat { isReferenceGeometry ? 20 : ceil(20 * scale) }

        // MARK: Help footer

        var helpTitleY: CGFloat { isReferenceGeometry ? 15 : ceil(15 * scale) }
        var helpTitleX: CGFloat { isReferenceGeometry ? 39 : ceil(16 * scale) + helpIconSize + ceil(8 * scale) }
        var helpIconSize: CGFloat { isReferenceGeometry ? 15 : ceil(15 * scale) }
        var helpIconX: CGFloat { isReferenceGeometry ? 16 : ceil(16 * scale) }
        var helpIconY: CGFloat { isReferenceGeometry ? 16 : ceil(15 * scale) }
        var helpBodyY: CGFloat {
            if isReferenceGeometry { return 41 }
            return helpTitleY + MinkTypography.lineHeight(for: helpTitleFont) + ceil(10 * scale)
        }
        var helpBodyX: CGFloat { isReferenceGeometry ? 17 : ceil(17 * scale) }
        var helpLineSpacing: CGFloat { ceil(3 * scale) }
        var helpFooterHeight: CGFloat {
            if isReferenceGeometry { return WorkbenchPropertiesInspectorView.helpFooterHeight }
            let contentHeight = helpBodyY
                + 3 * MinkTypography.lineHeight(for: helpBodyFont)
                + 2 * helpLineSpacing
                + ceil(8 * scale)
            return max(ceil(WorkbenchPropertiesInspectorView.helpFooterHeight * scale), contentHeight)
        }
        var minimumFooterY: CGFloat { isReferenceGeometry ? 200 : max(200, bodyTop + 40) }
    }

    // MARK: - Groups and rows

    private struct GroupPlacement: Identifiable {
        let group: PropertiesInspectorGroup
        let dividerY: CGFloat
        let isCollapsed: Bool
        var id: PropertiesInspectorGroupID { group.id }
    }

    private func computePlacements(layout: Metrics) -> [GroupPlacement] {
        var result: [GroupPlacement] = []
        var cursorY: CGFloat = layout.bodyTop
        let isFiltering = !model.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        for group in model.filteredGroups {
            let collapsed = !isFiltering && model.isGroupCollapsed(group.id)
            result.append(GroupPlacement(group: group, dividerY: cursorY, isCollapsed: collapsed))
            if collapsed {
                cursorY += layout.groupHeaderHeight
            } else {
                // Reference: 159pt pitch for a 4-row group (42 + 4 * 29 + 1).
                cursorY += layout.groupHeaderHeight
                    + CGFloat(group.entries.count) * layout.rowHeight
                    + layout.groupBreathing
            }
        }
        return result
    }

    @ViewBuilder
    private func propertyGroupsBody(
        layout: Metrics,
        maxBottomY: CGFloat,
        bodyTop explicitBodyTop: CGFloat? = nil
    ) -> some View {
        let placements = computePlacements(layout: layout)
        let bodyTop: CGFloat = explicitBodyTop ?? layout.bodyTop
        let bodyHeight = max(0, maxBottomY - bodyTop)
        let contentHeight: CGFloat = {
            guard let last = placements.last else { return bodyHeight }
            let lastBottom = last.isCollapsed
                ? last.dividerY + layout.groupHeaderHeight
                : last.dividerY + layout.groupHeaderHeight
                    + CGFloat(last.group.entries.count) * layout.rowHeight
            return max(bodyHeight, lastBottom - bodyTop + 12 * layout.scale)
        }()
        let emptyInset: CGFloat = layout.isReferenceGeometry ? 16 : ceil(16 * layout.scale)
        let emptyFont: NSFont = layout.isReferenceGeometry
            ? WorkbenchNSFonts.ui13Regular
            : MinkTypography.nsFont(size: 13 * layout.scale, weight: .regular, family: .ui)

        if placements.isEmpty {
            WorkbenchLabel(
                text: "No matching properties",
                x: emptyInset,
                y: layout.isReferenceGeometry ? 172 : bodyTop + ceil(24 * layout.scale),
                font: emptyFont,
                color: MinkPalette.sub.color,
                width: max(0, layout.width - 2 * emptyInset),
                alignment: .center
            )
            .accessibilityIdentifier("workbench.properties.empty")
        } else {
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ForEach(placements) { placement in
                        let localDivY = placement.dividerY - bodyTop
                        groupSection(
                            placement.group,
                            dividerY: localDivY,
                            isCollapsed: placement.isCollapsed,
                            layout: layout
                        )
                    }
                }
                .frame(width: layout.width, height: contentHeight, alignment: .topLeading)
            }
            .scrollIndicators(contentHeight > bodyHeight ? .automatic : .never)
            .frame(width: layout.width, height: bodyHeight, alignment: .topLeading)
            .offset(x: 0, y: bodyTop)
        }
    }

    @ViewBuilder
    private func groupSection(
        _ group: PropertiesInspectorGroup,
        dividerY: CGFloat,
        isCollapsed: Bool,
        layout: Metrics
    ) -> some View {
        let scale = layout.scale
        let chevronSize: CGFloat = layout.isReferenceGeometry ? 14 : ceil(14 * scale)
        let groupIconSize: CGFloat = layout.isReferenceGeometry ? 16 : ceil(16 * scale)
        let chevronX: CGFloat = layout.isReferenceGeometry ? 13 : ceil(13 * scale)
        let groupIconX: CGFloat = layout.isReferenceGeometry ? 33 : ceil(33 * scale)
        let groupTitleX: CGFloat = layout.isReferenceGeometry ? 57 : ceil(57 * scale)
        let groupTitleLineHeight = MinkTypography.lineHeight(for: layout.groupFont)
        let chevronY: CGFloat = layout.isReferenceGeometry
            ? dividerY + 11
            : dividerY + round((layout.groupHeaderHeight - chevronSize) / 2)
        let groupIconY: CGFloat = layout.isReferenceGeometry
            ? dividerY + 10
            : dividerY + round((layout.groupHeaderHeight - groupIconSize) / 2)
        let groupTitleY: CGFloat = layout.isReferenceGeometry
            ? dividerY + 9
            : dividerY + round((layout.groupHeaderHeight - groupTitleLineHeight) / 2)
        let hitX: CGFloat = layout.isReferenceGeometry ? 10 : ceil(10 * scale)
        let hitY: CGFloat = layout.isReferenceGeometry ? dividerY + 4 : dividerY
        let hitWidth: CGFloat = layout.isReferenceGeometry
            ? max(0, layout.width - 24)
            : max(0, layout.width - hitX - ceil(14 * scale))
        let hitHeight: CGFloat = layout.isReferenceGeometry ? 26 : layout.groupHeaderHeight

        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: layout.dividerWidth, height: 1)
            .offset(x: layout.dividerX, y: dividerY)
            .accessibilityHidden(true)

        WorkbenchIcon(
            isCollapsed ? .chevronRight : .chevronDown,
            x: chevronX,
            y: chevronY,
            width: chevronSize,
            height: chevronSize,
            tint: MinkPalette.sub.color
        )

        WorkbenchIcon(
            group.icon,
            x: groupIconX,
            y: groupIconY,
            width: groupIconSize,
            height: groupIconSize,
            tint: MinkPalette.sub.color
        )

        WorkbenchLabel(
            text: group.title,
            x: groupTitleX,
            y: groupTitleY,
            font: layout.groupFont,
            color: MinkPalette.ink.color,
            accessibilityHidden: true
        )

        Button {
            model.toggleGroup(group.id)
        } label: {
            Color.clear
                .frame(width: hitWidth, height: hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: hitX, y: hitY)
        .accessibilityLabel("\(group.title) properties group")
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityIdentifier("workbench.properties.group.\(group.id.rawValue)")

        if !isCollapsed {
            ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                let rowY = layout.isReferenceGeometry
                    ? dividerY + 42 + CGFloat(index) * 29
                    : dividerY + layout.groupHeaderHeight + CGFloat(index) * layout.rowHeight
                propertyRow(entry, rowY: rowY, layout: layout)
            }
        }
    }

    @ViewBuilder
    private func propertyRow(
        _ entry: PropertiesInspectorEntry,
        rowY: CGFloat,
        layout: Metrics
    ) -> some View {
        let isSelected = model.selectedEntryID == entry.id
        let selectionHeight = layout.isReferenceGeometry ? 29 : layout.rowHeight
        let selectionY = layout.isReferenceGeometry ? rowY - 6 : rowY
        let contentY = layout.isReferenceGeometry ? rowY : rowY + layout.rowTextInset

        ZStack(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.selection.color)
                    .frame(width: layout.selectionWidth, height: selectionHeight)
                    .offset(x: layout.selectionX, y: selectionY)
            }

            // Row selection hit target
            Button {
                model.selectEntry(entry.id)
            } label: {
                Color.clear
                    .frame(width: layout.selectionWidth, height: selectionHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: layout.selectionX, y: selectionY)
            .accessibilityLabel("\(entry.label): \(entry.value.displayText)")
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.properties.row.\(entry.id)")

            // Label
            WorkbenchLabel(
                text: entry.label,
                x: layout.labelX,
                y: contentY,
                font: isSelected ? layout.selectedLabelFont : layout.valueFont,
                color: isSelected ? MinkPalette.ink.color : MinkPalette.sub.color,
                width: layout.labelWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

            // Value control
            propertyValueView(entry, rowY: contentY, isSelected: isSelected, layout: layout)
        }
    }

    @ViewBuilder
    private func propertyValueView(
        _ entry: PropertiesInspectorEntry,
        rowY: CGFloat,
        isSelected: Bool,
        layout: Metrics
    ) -> some View {
        switch entry.value {
        case let .plain(text):
            WorkbenchLabel(
                text: text,
                x: layout.valueX,
                y: rowY,
                font: layout.valueFont,
                color: MinkPalette.ink.color,
                width: layout.valuePlainWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

        case let .link(text):
            Button {
                model.activateLink(entryID: entry.id)
            } label: {
                WorkbenchLabel(
                    text: text,
                    x: 0,
                    y: 0,
                    font: layout.valueFont,
                    color: MinkPalette.link.color,
                    width: layout.valuePlainWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
            .buttonStyle(.plain)
            .offset(x: layout.valueX, y: rowY)
            .accessibilityLabel("\(entry.label) \(text)")
            .accessibilityAddTraits(.isLink)
            .accessibilityIdentifier("workbench.properties.link.\(entry.id)")

        case let .monospacedLink(text):
            Button {
                model.activateLink(entryID: entry.id)
            } label: {
                WorkbenchLabel(
                    text: text,
                    x: 0,
                    y: 0,
                    font: layout.monoFont,
                    color: MinkPalette.link.color,
                    width: layout.valuePlainWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
            .buttonStyle(.plain)
            .offset(
                x: layout.valueX,
                y: layout.isReferenceGeometry
                    ? rowY - (layout.isCompact ? 0.5 : 1.0)
                    : rowY
            )
            .accessibilityLabel("\(entry.label) \(text)")
            .accessibilityAddTraits(.isLink)
            .accessibilityIdentifier("workbench.properties.link.\(entry.id)")

        case let .statusPass(text):
            let statusValueWidth: CGFloat? = layout.isReferenceGeometry
                ? nil
                : max(0, (layout.valuePlainWidth ?? 0) - layout.statusTextGap)
            WorkbenchIcon(
                .circleCheck,
                x: layout.valueX,
                y: layout.isReferenceGeometry
                    ? rowY + 1
                    : rowY + round(
                        (MinkTypography.lineHeight(for: layout.valueFont) - layout.statusIconSize) / 2
                    ),
                width: layout.statusIconSize,
                height: layout.statusIconSize,
                tint: MinkPalette.pass.color
            )
            WorkbenchLabel(
                text: text,
                x: layout.valueX + layout.statusTextGap,
                y: rowY,
                font: layout.valueFont,
                color: MinkPalette.pass.color,
                width: statusValueWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

        case let .choice(selected, _):
            let chevronSize: CGFloat = layout.isReferenceGeometry ? 13 : ceil(13 * layout.scale)
            let chevronY: CGFloat = layout.isReferenceGeometry
                ? rowY + 2
                : rowY + layout.choiceControlYOffset
                    + round((layout.controlHeight - chevronSize) / 2)
            let choiceLabelWidth: CGFloat? = layout.isReferenceGeometry
                ? nil
                : layout.choiceTextWidth
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? MinkPalette.canvas.color : MinkPalette.controlFace.color)
                    .frame(width: layout.controlWidth, height: layout.controlHeight)
                    .offset(x: layout.controlX, y: rowY + layout.choiceControlYOffset)

                WorkbenchLabel(
                    text: selected,
                    x: layout.valueX,
                    y: rowY,
                    font: layout.valueFont,
                    color: MinkPalette.ink.color,
                    width: choiceLabelWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                .allowsHitTesting(false)

                WorkbenchIcon(
                    .chevronsUpDown,
                    x: layout.chevronX,
                    y: chevronY,
                    width: chevronSize,
                    height: chevronSize,
                    tint: MinkPalette.sub.color
                )

                Button {
                    model.selectEntry(entry.id)
                    model.cycleChoice(entryID: entry.id)
                } label: {
                    Color.clear
                        .frame(width: layout.controlWidth, height: layout.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: layout.controlX, y: rowY + layout.choiceControlYOffset)
                .accessibilityLabel(entry.label)
                .accessibilityValue(selected)
                .accessibilityIdentifier("workbench.properties.choice.\(entry.id)")
            }

        case let .toggle(isEnabled):
            let trackX = layout.switchX
            let thumbX = isEnabled
                ? trackX + layout.thumbOnOffset
                : trackX + layout.thumbOffOffset
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isEnabled ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.line.color)
                    .frame(width: layout.trackWidth, height: layout.trackHeight)
                    .offset(x: trackX, y: rowY + layout.toggleTrackYOffset)

                Circle()
                    .fill(Color.white)
                    .frame(width: layout.thumbSize, height: layout.thumbSize)
                    .offset(x: thumbX, y: rowY + layout.toggleThumbYOffset)

                Button {
                    model.selectEntry(entry.id)
                    model.toggleBoolean(entryID: entry.id)
                } label: {
                    Color.clear
                        .frame(width: layout.toggleHitWidth, height: layout.toggleHitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(
                    x: trackX + layout.toggleHitXOffset,
                    y: rowY + layout.toggleHitYOffset
                )
                .accessibilityLabel(entry.label)
                .accessibilityValue(isEnabled ? "On" : "Off")
                .accessibilityIdentifier("workbench.properties.toggle.\(entry.id)")
            }
        }
    }

    // MARK: - Context help footer

    @ViewBuilder
    private func contextHelpFooter(width: CGFloat, y: CGFloat) -> some View {
        let entry = model.selectedEntry
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.rail.color)
                .frame(width: width, height: Self.helpFooterHeight)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)

            WorkbenchIcon(
                .info,
                x: 16,
                y: 16,
                width: 15,
                height: 15,
                tint: MinkPalette.link.color
            )

            WorkbenchLabel(
                text: entry?.helpTitle ?? "Properties",
                x: 39,
                y: 15,
                font: WorkbenchNSFonts.ui13Semibold,
                color: MinkPalette.ink.color
            )
            .accessibilityIdentifier("workbench.properties.helpTitle")

            MinkCrispText(
                entry?.helpDescription ?? "Select a property to inspect its effect.",
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                verticalAlignment: .top,
                lineLimit: 3,
                truncationMode: .tail,
                lineSpacing: 3
            )
            .frame(width: max(0, width - 34), alignment: .topLeading)
            .offset(x: 17, y: 41)
            .accessibilityIdentifier("workbench.properties.helpBody")
        }
        .frame(width: width, height: Self.helpFooterHeight, alignment: .topLeading)
        .offset(x: 0, y: y)
    }

    // MARK: - Header icon helper

    @ViewBuilder
    private func headerIconButton(
        id: String,
        icon: MinkIconName,
        iconX: CGFloat,
        iconY: CGFloat,
        iconSize: CGFloat,
        label: String,
        identifier: String,
        buttonSize: CGFloat = 24,
        iconInset: CGFloat = 4,
        action: @escaping () -> Void
    ) -> some View {
        if hoveredAction == id {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: buttonSize, height: buttonSize)
                .offset(x: iconX - iconInset, y: iconY - iconInset)
        }

        WorkbenchIcon(
            icon,
            x: iconX,
            y: iconY,
            width: iconSize,
            height: iconSize,
            tint: MinkPalette.sub.color
        )

        Button(action: action) {
            Color.clear
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: iconX - iconInset, y: iconY - iconInset)
        .onHover { hovering in
            if hovering {
                hoveredAction = id
            } else if hoveredAction == id {
                hoveredAction = nil
            }
        }
        .accessibilityLabel(label)
        .help(label)
        .accessibilityIdentifier(identifier)
    }
}
