import MinkDesignSystem
import SwiftUI

/// Exact Pencil-extracted colors used by the Workbench chrome. Most semantic
/// colors live in `MinkPalette`; the tokens here cover Workbench-only accents
/// that are not part of the shared design-system palette.
@MainActor
enum WorkbenchColors {
    static func adaptive(_ light: String, _ dark: String) -> Color {
        Color(lightHex: light, darkHex: dark)
    }

    // Root
    static let rootBorder = adaptive("#A7AFBA", "#626872")
    static let emptyEditorSeparator = adaptive("#D8DDE4", "#31353D")

    // Dividers / hairlines
    static let tabDivider = adaptive("#C8CFD7", "#15181D")
    static let railSeparator = adaptive("#C8CFD7", "#171A20")
    static let breadcrumbBackground = adaptive("#F2F4F7", "#24272E")

    // Segmented controls
    static let segmentTrack = adaptive("#17294214", "#171A2088")
    static let segmentActiveFill = adaptive("#FFFFFF", "#525963")
    static let segmentActiveText = adaptive("#262C34", "#E3E6EB")
    static let segmentInactiveText = adaptive("#546171", "#AEB7C3")

    // Toolbar
    static let chevronDisabled = adaptive("#86909B", "#818792")
    static let stepFill = adaptive("#3D5168", "#D5E4F6")
    static let runDivider = adaptive("#C8CFD7", "#555961")

    // Sidebar / tree
    static let sidebarHeaderText = adaptive("#546171", "#A6AFBC")
    static let sidebarText = adaptive("#262C34", "#DFE3EA")
    static let sidebarSelectedText = adaptive("#143E34", "#FFFFFF")
    static let propertiesIdleText = adaptive("#455264", "#B7C0CD")

    // Tree icon tints
    static let tintSolution = adaptive("#7751A5", "#C3ABF5")
    static let tintSolutionAccent = adaptive("#7151A1", "#C3AEF6")
    static let tintProject = adaptive("#2866A0", "#8ABFF4")
    static let tintCSharp = adaptive("#146F59", "#92D9BC")
    static let tintJson = adaptive("#92520B", "#EDC38D")
    static let tintGit = adaptive("#A4472D", "#EE987B")
    static let tintConfig = adaptive("#3A4B61", "#D3DFED")
    static let tintTests = adaptive("#167255", "#86CEAE")
    static let tintReadme = adaptive("#2566A4", "#8BBFF5")

    // Tool rails
    static let railLabel = adaptive("#435164", "#C3CBD7")
    static let railLabelHover = adaptive("#253748", "#EDF2FA")
    static let railLabelActive = adaptive("#183455", "#F2F6FB")
    static let railIconActive = adaptive("#1466AE", "#8FC7FF")
    static let railIconHover = adaptive("#344963", "#DCE6F0")
    static let railIconPurple = adaptive("#695895", "#B7ACDE")
    static let railIconBlue = adaptive("#2269A2", "#85BDEA")
    static let railIconGreen = adaptive("#247358", "#8CCDB6")
    static let railIconOutline = adaptive("#425E7B", "#B5C9E0")
    static let railIconSettings = adaptive("#546171", "#AEB7C3")

    // Editor / console accents
    static let activeKeyword = adaptive("#0000C5", "#85C4F6")
    static let codeLensMuted = adaptive("#546171", "#A0AAB8")
    static let codeLensRefs = adaptive("#546171", "#AAB5C4")
    static let codeLensPass = adaptive("#146F59", "#8CD4A9")
    static let codeLensTestsIcon = adaptive("#146F59", "#78C99B")
    static let codeLensActions = adaptive("#2866A0", "#9EBDE1")
    static let pausedThreadText = adaptive("#92520B", "#FFCA78")
    static let breakpointLabel = adaptive("#92520B", "#EBC58F")
    static let consoleTimestamp = adaptive("#647183", "#939EAE")
    static let consoleDebug = adaptive("#7751A5", "#C3AAF8")
}

/// A text run positioned from the top-leading corner of a 1440x1124 Workbench
/// canvas, matching the exact bounds exported from Pencil.
@MainActor
struct WorkbenchLabel: View {
    let text: String
    let x: CGFloat
    let y: CGFloat
    let font: Font
    let color: Color
    var width: CGFloat?
    var height: CGFloat?
    var alignment: Alignment = .leading

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: width == nil, vertical: height == nil)
            .drawingGroup()
            .frame(width: width, height: height, alignment: alignment)
            .offset(x: x, y: y)
    }
}

/// A positioned vector icon from the design-system catalog.
@MainActor
struct WorkbenchIcon: View {
    let name: MinkIconName
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let tint: Color
    let appliesBakedRotation: Bool
    let rotationDegrees: Double

    init(
        _ name: MinkIconName,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        tint: Color,
        appliesBakedRotation: Bool = false,
        rotationDegrees: Double = 0
    ) {
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.tint = tint
        self.appliesBakedRotation = appliesBakedRotation
        self.rotationDegrees = rotationDegrees
    }

    var body: some View {
        MinkIcon(
            name,
            accessibilityLabel: nil,
            appliesBakedRotation: appliesBakedRotation,
            tint: tint
        )
        .frame(width: width, height: height)
        .rotationEffect(.degrees(rotationDegrees))
        .offset(x: x, y: y)
    }
}

/// Two-or-more option segmented pill with exact Workbench track/segment
/// geometry (2pt inner padding, 5pt active radius, 6pt track radius).
@MainActor
struct WorkbenchSegmentedControl: View {
    let titles: [String]
    let selectedIndex: Int
    let width: CGFloat
    let identifiers: [String]
    let font: Font
    let activeText: Color
    let inactiveText: Color
    let activeFill: Color
    let trackFill: Color
    let onSelect: (Int) -> Void

    var body: some View {
        let segmentWidth = (width - 4) / CGFloat(max(1, titles.count))
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button {
                    onSelect(index)
                } label: {
                    Text(title)
                        .font(font)
                        .foregroundStyle(index == selectedIndex ? activeText : inactiveText)
                        .lineLimit(1)
                        .drawingGroup()
                        .frame(width: segmentWidth, height: 21)
                        .background {
                            if index == selectedIndex {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(activeFill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                .accessibilityIdentifier(
                    identifiers.indices.contains(index) ? identifiers[index] : ""
                )
            }
        }
        .padding(2)
        .frame(width: width, height: 25, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(trackFill)
        )
    }
}

@MainActor
enum WorkbenchFonts {
    static let ui11Semibold = MinkTypography.font(size: 11, weight: .semibold, family: .ui)
    static let ui12Bold = MinkTypography.font(size: 12, weight: .bold, family: .ui)
    static let ui12Regular = MinkTypography.font(size: 12, weight: .regular, family: .ui)
    static let ui12Medium = MinkTypography.font(size: 12, weight: .medium, family: .ui)
    static let ui12Semibold = MinkTypography.font(size: 12, weight: .semibold, family: .ui)
    static let ui13Regular = MinkTypography.font(size: 13, weight: .regular, family: .ui)
    static let ui13Medium = MinkTypography.font(size: 13, weight: .medium, family: .ui)
    static let ui13Semibold = MinkTypography.font(size: 13, weight: .semibold, family: .ui)
    static let ui14Semibold = MinkTypography.font(size: 14, weight: .semibold, family: .ui)
    static let mono13Regular = MinkTypography.font(size: 13, weight: .regular, family: .monospaced)
    static let mono13Semibold = MinkTypography.font(size: 13, weight: .semibold, family: .monospaced)
    static let mono15Regular = MinkTypography.font(size: 15, weight: .regular, family: .monospaced)
}
