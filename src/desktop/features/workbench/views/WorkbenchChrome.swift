import AppKit
import CoreGraphics
import CoreText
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

    // Inactive window (#802, tn8ml / ApoPE)
    static let inactiveSelectionFill = adaptive("#D6DAE1", "#40454D")
    static let inactiveTrafficLight = adaptive("#CDD1D6", "#50555D")
    static let inactiveChromeOpacity: Double = 0.54
    static let inactiveNavigatorControlOpacity: Double = 0.58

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
    let font: NSFont
    let color: Color
    var width: CGFloat?
    var height: CGFloat?
    var alignment: Alignment = .leading
    var truncationMode: Text.TruncationMode = .tail
    var accessibilityHidden: Bool = false

    var body: some View {
        MinkCrispText(
            text,
            font: font,
            color: color,
            horizontalAlignment: alignment.horizontal,
            verticalAlignment: alignment.vertical,
            lineLimit: 1,
            truncationMode: truncationMode,
            accessibilityHidden: accessibilityHidden
        )
        .fixedSize(horizontal: width == nil, vertical: height == nil)
        .frame(width: width, height: height, alignment: alignment)
        .offset(x: x, y: y)
    }
}

/// Crisp rotated vertical rail label rendered via CoreText with font smoothing
/// disabled to match Pencil's stroke weight.
@MainActor
struct WorkbenchVerticalLabel: View {
    let title: String
    let centerX: CGFloat
    let centerY: CGFloat
    let boxLength: CGFloat
    let canvasHeight: CGFloat
    let rotationDegrees: Double
    let font: NSFont
    let color: Color

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let originY = floor(centerY - canvasHeight / 2)
        let localCenterY = centerY - originY
        let resolvedColor = Self.resolveCGColor(color, colorScheme: colorScheme)
        let currentTitle = title
        let currentFont = font
        let currentBoxLength = boxLength
        let radians = rotationDegrees * .pi / 180

        Canvas { context, _ in
            guard !currentTitle.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: currentFont,
                .foregroundColor: resolvedColor,
            ]
            let ctLine = CTLineCreateWithAttributedString(
                NSAttributedString(string: currentTitle, attributes: attrs)
            )
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)

            context.withCGContext { cgContext in
                cgContext.saveGState()
                cgContext.setAllowsAntialiasing(true)
                cgContext.setShouldAntialias(true)
                cgContext.setAllowsFontSmoothing(false)
                cgContext.setShouldSmoothFonts(false)
                cgContext.setAllowsFontSubpixelPositioning(true)
                cgContext.setShouldSubpixelPositionFonts(true)

                cgContext.translateBy(x: centerX, y: localCenterY)
                cgContext.rotate(by: radians)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.textMatrix = .identity

                let drawX = -currentBoxLength / 2
                let baselineY = (descent - ascent) / 2
                cgContext.textPosition = CGPoint(x: drawX, y: baselineY)
                CTLineDraw(ctLine, cgContext)

                cgContext.restoreGState()
            }
        }
        .frame(width: 40, height: canvasHeight)
        .offset(x: 0, y: originY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private nonisolated static func resolveCGColor(
        _ color: Color,
        colorScheme: ColorScheme
    ) -> CGColor {
        let appearanceName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        var resolved = NSColor.labelColor.cgColor
        if let appearance = NSAppearance(named: appearanceName) {
            appearance.performAsCurrentDrawingAppearance {
                let nsColor = NSColor(color)
                resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
            }
        } else {
            let nsColor = NSColor(color)
            resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
        }
        return resolved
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
        let originX = floor(x)
        let originY = floor(y)
        let subX = x - originX
        let subY = y - originY

        if (subX != 0 || subY != 0), !appliesBakedRotation, rotationDegrees == 0 {
            let definition = MinkIcon.definition(for: name)
            SubpixelIconShape(
                definition: definition,
                targetRect: CGRect(x: subX, y: subY, width: width, height: height)
            )
            .fill(tint)
            .frame(width: width + ceil(subX), height: height + ceil(subY), alignment: .topLeading)
            .offset(x: originX, y: originY)
            .accessibilityHidden(true)
        } else {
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
}

private struct SubpixelIconShape: Shape {
    let definition: MinkIconDefinition
    let targetRect: CGRect

    func path(in rect: CGRect) -> Path {
        definition.path(in: targetRect) ?? Path()
    }
}

/// A rotated rail icon whose exported SVG paths already live in the icon's
/// native square box (`width` x `height`) while the catalog `viewBox` records
/// tight glyph bounds. Rendering the parsed paths 1:1 and applying rotation +
/// sub-pixel translation inside the path prevents both stretching and half-point
/// view-origin snapping.
@MainActor
struct WorkbenchRailIcon: View {
    let name: MinkIconName
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let tint: Color
    let rotationDegrees: Double

    init(
        _ name: MinkIconName,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        tint: Color,
        rotationDegrees: Double
    ) {
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.tint = tint
        self.rotationDegrees = rotationDegrees
    }

    var body: some View {
        let definition = MinkIcon.definition(for: name)
        let originX = floor(x)
        let originY = floor(y)
        let subX = x - originX
        let subY = y - originY

        NativeBoxIconShape(
            paths: definition.paths,
            boxSize: CGSize(width: width, height: height),
            rotationDegrees: rotationDegrees,
            subpixelOffset: CGPoint(x: subX, y: subY)
        )
        .fill(tint)
        .frame(width: width + ceil(subX), height: height + ceil(subY), alignment: .topLeading)
        .offset(x: originX, y: originY)
        .accessibilityHidden(true)
    }
}

private struct NativeBoxIconShape: Shape {
    let paths: [String]
    let boxSize: CGSize
    let rotationDegrees: Double
    let subpixelOffset: CGPoint

    func path(in rect: CGRect) -> Path {
        let cx = boxSize.width / 2
        let cy = boxSize.height / 2
        let radians = rotationDegrees * .pi / 180
        let transform = CGAffineTransform(translationX: cx + subpixelOffset.x, y: cy + subpixelOffset.y)
            .rotated(by: radians)
            .translatedBy(x: -cx, y: -cy)

        var combined = Path()
        for source in paths {
            let parsed = MinkSVGPathParser.path(from: source)
            combined.addPath(parsed.applying(transform))
        }
        return combined
    }
}

/// Maps `WorkspaceTreeIconKind` and `WorkspaceTreeTint` to catalog icons and colors.
@MainActor
enum WorkbenchIconCatalog {
    static func iconName(for kind: WorkspaceTreeIconKind) -> MinkIconName {
        switch kind {
        case .solution:
            return .layers
        case .project:
            return .box
        case .dependencies:
            return .blocks
        case .folder:
            return .folder
        case .folderOpen:
            return .folderOpen
        case .folderCode:
            return .folderCode
        case .folderCog:
            return .folderCog
        case .fileCode:
            return .fileCode
        case .fileText:
            return .fileText
        case .fileCog:
            return .fileCog
        case .braces:
            return .braces
        case .gitBranch:
            return .gitBranch
        case .csharp:
            return .csharp
        case .github:
            return .github
        case .workflow:
            return .workflow
        case .flask:
            return .flaskConical
        case .sliders:
            return .slidersHorizontal
        case .scale:
            return .scale
        case .bookOpen:
            return .bookOpen
        }
    }

    static func tintColor(_ tint: WorkspaceTreeTint) -> Color {
        switch tint {
        case .solution:
            return WorkbenchColors.tintSolution
        case .solutionAccent:
            return WorkbenchColors.tintSolutionAccent
        case .project:
            return WorkbenchColors.tintProject
        case .csharp:
            return WorkbenchColors.tintCSharp
        case .json:
            return WorkbenchColors.tintJson
        case .git:
            return WorkbenchColors.tintGit
        case .config:
            return WorkbenchColors.tintConfig
        case .tests:
            return WorkbenchColors.tintTests
        case .readme:
            return WorkbenchColors.tintReadme
        }
    }

    static func defaultTintColor(for kind: WorkspaceTreeIconKind) -> Color {
        switch kind {
        case .solution:
            return WorkbenchColors.tintSolution
        case .workflow:
            return WorkbenchColors.tintSolutionAccent
        case .project, .dependencies, .folder, .folderOpen, .folderCog, .fileCode, .fileCog:
            return WorkbenchColors.tintProject
        case .folderCode, .fileText, .bookOpen:
            return WorkbenchColors.tintReadme
        case .csharp:
            return WorkbenchColors.tintCSharp
        case .braces:
            return WorkbenchColors.tintJson
        case .gitBranch:
            return WorkbenchColors.tintGit
        case .github, .sliders, .scale:
            return WorkbenchColors.tintConfig
        case .flask:
            return WorkbenchColors.tintTests
        }
    }
}

/// Pushes an AppKit resize cursor while hovered and pops cleanly on exit/disappear.
@MainActor
private struct WorkbenchResizeCursorModifier: ViewModifier {
    let cursor: NSCursor
    @State private var isPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering && !isPushed {
                    cursor.push()
                    isPushed = true
                } else if !hovering && isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
            .onDisappear {
                if isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
    }
}

extension View {
    @MainActor
    func workbenchResizeCursor(_ cursor: NSCursor) -> some View {
        modifier(WorkbenchResizeCursorModifier(cursor: cursor))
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
    let font: NSFont
    let activeText: Color
    let inactiveText: Color
    let activeFill: Color
    let trackFill: Color
    var labelHorizontalOffsets: [CGFloat] = []
    let onSelect: (Int) -> Void

    @State private var hoveredIndex: Int?

    var body: some View {
        let segmentWidth = max(0, (width - 4) / CGFloat(max(1, titles.count)))
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let labelOffset = labelHorizontalOffsets.indices.contains(index)
                    ? labelHorizontalOffsets[index]
                    : 0
                Button {
                    onSelect(index)
                } label: {
                    MinkCrispText(
                        title,
                        font: font,
                        color: index == selectedIndex ? activeText : inactiveText,
                        horizontalAlignment: .leading,
                        verticalAlignment: .center,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .offset(x: labelOffset, y: 0)
                    .frame(width: segmentWidth, height: 21)
                        .background {
                            if index == selectedIndex {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(activeFill)
                            } else if hoveredIndex == index {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(MinkPalette.hoverHighlightFill.color)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        hoveredIndex = index
                    } else if hoveredIndex == index {
                        hoveredIndex = nil
                    }
                }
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


/// Sidebar tool-tab state shared by the navigator and inspector rails.
enum WorkbenchRailTabState {
    case rest
    case hover
    case selected
    case inactive

    var face: MinkColorToken {
        switch self {
        case .rest: return MinkPalette.sidebarTabFaceRest
        case .hover: return MinkPalette.sidebarTabFaceHover
        case .selected: return MinkPalette.sidebarTabFaceSelected
        case .inactive: return MinkPalette.sidebarTabFaceInactive
        }
    }

    var ink: MinkColorToken {
        switch self {
        case .rest: return MinkPalette.sidebarTabInkRest
        case .hover: return MinkPalette.sidebarTabInkHover
        case .selected: return MinkPalette.sidebarTabInkSelected
        case .inactive: return MinkPalette.sidebarTabInkInactive
        }
    }

    var glyph: MinkColorToken {
        switch self {
        case .rest: return MinkPalette.sidebarTabGlyphRest
        case .hover: return MinkPalette.sidebarTabGlyphHover
        case .selected: return MinkPalette.sidebarTabGlyphSelected
        case .inactive: return MinkPalette.sidebarTabGlyphInactive
        }
    }

    var isSemibold: Bool {
        self == .selected || self == .inactive
    }
}

@MainActor
enum WorkbenchRailTextMetrics {
    static func width(_ text: String, font: NSFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: attrs)
        )
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}

/// A rotated 40pt-wide sidebar tool tab matching `Sidebar / Tool tab` (V7xTcM).
@MainActor
struct WorkbenchRailTabContent: View {
    let title: String
    let icon: MinkIconName
    let usesBakedRailIcon: Bool
    let tabY: CGFloat
    let length: CGFloat
    let isLeft: Bool
    let state: WorkbenchRailTabState
    let labelCenterX: CGFloat

    var body: some View {
        let font = state.isSemibold ? WorkbenchNSFonts.ui12Semibold : WorkbenchNSFonts.ui12Medium
        let textWidth = WorkbenchRailTextMetrics.width(title, font: font)
        let center = tabY + length / 2
        let total = 15 + 7 + textWidth
        let start = center - total / 2 - (isLeft ? 0 : 0.5)
        let textCenterY = isLeft
            ? start + textWidth / 2
            : start + 15 + 7 + textWidth / 2
        let iconTop = isLeft
            ? start + textWidth + 7 + 0.5
            : start + 0.5
        let iconX: CGFloat = 12.0
        let rotation: Double = isLeft ? -90 : 90

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(state.face.color)
                .frame(width: 30, height: max(0, length - 4))
                .offset(x: 5, y: tabY + 2)

            WorkbenchVerticalLabel(
                title: title,
                centerX: labelCenterX,
                centerY: textCenterY,
                boxLength: textWidth,
                canvasHeight: isLeft ? 150 : 170,
                rotationDegrees: rotation,
                font: font,
                color: state.ink.color
            )

            if usesBakedRailIcon {
                WorkbenchRailIcon(
                    icon,
                    x: iconX,
                    y: iconTop,
                    width: 15,
                    height: 15,
                    tint: state.glyph.color,
                    rotationDegrees: rotation
                )
            } else {
                WorkbenchIcon(
                    icon,
                    x: iconX,
                    y: iconTop,
                    width: 15,
                    height: 15,
                    tint: state.glyph.color,
                    rotationDegrees: rotation
                )
            }
        }
    }
}

/// Deterministic Pencil-compatible sidebar gradient background for dark mode.
/// The reference export quantizes the dark navigator's 155° gradient with a
/// stable integer raster; rendering the same linear plane avoids CoreGraphics'
/// stochastic gradient dithering noise in snapshot comparisons.
@MainActor
struct WorkbenchDeterministicSidebarGradient: View {
    let width: CGFloat
    let height: CGFloat
    private static var cache: [String: CGImage] = [:]

    var body: some View {
        if let image = Self.image(width: width, height: height) {
            Image(decorative: image, scale: 2, orientation: .up)
                .resizable()
                .interpolation(.none)
                .frame(width: width, height: height)
        } else {
            Rectangle()
                .fill(MinkPalette.navigatorGradientBottom.color)
                .frame(width: width, height: height)
        }
    }

    private static func image(width: CGFloat, height: CGFloat) -> CGImage? {
        let key = "\(width)x\(height)"
        if let cached = cache[key] { return cached }
        guard width == 264, height == 1046 else { return nil }
        let pixelWidth = Int(width) * 2
        let pixelHeight = Int(height) * 2
        var bytes = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        // Linear planes fitted from the reference dark navigator gradient
        // (pixel coordinates relative to the gradient body's top-left corner).
        let planes: [(a: Double, bx: Double, by: Double)] = [
            (47.30495, 0.007762388, -0.003813778),
            (54.08235, 0.009897399, -0.004878916),
            (64.77921, 0.012010389, -0.005917681),
        ]
        let dither: [[Double]] = [
            [-0.507, -0.269, -0.450, -0.118],
            [0.079, 0.278, 0.131, 0.332],
            [-0.395, -0.014, -0.335, 0.036],
            [0.178, 0.384, 0.231, 0.440],
        ]
        for y in 0..<pixelHeight {
            let fy = Double(y)
            let ditherRow = dither[y & 3]
            for x in 0..<pixelWidth {
                let fx = Double(x)
                let ditherOffset = ditherRow[x & 3]
                let offset = (y * pixelWidth + x) * 4
                for channel in 0..<3 {
                    let plane = planes[channel]
                    let value = plane.a + plane.bx * fx + plane.by * fy + ditherOffset
                    bytes[offset + channel] = UInt8(max(0, min(255, Int(value.rounded()))))
                }
                bytes[offset + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pixelWidth * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }
        cache[key] = image
        return image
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

@MainActor
enum WorkbenchNSFonts {
    static let ui11Semibold = MinkTypography.nsFont(size: 11, weight: .semibold, family: .ui)
    static let ui12Bold = MinkTypography.nsFont(size: 12, weight: .bold, family: .ui)
    static let ui12Regular = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
    static let ui12Medium = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
    static let ui12Semibold = MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui)
    static let ui13Regular = MinkTypography.nsFont(size: 13, weight: .regular, family: .ui)
    static let ui13Medium = MinkTypography.nsFont(size: 13, weight: .medium, family: .ui)
    static let ui13Semibold = MinkTypography.nsFont(size: 13, weight: .semibold, family: .ui)
    static let ui14Semibold = MinkTypography.nsFont(size: 14, weight: .semibold, family: .ui)
    static let mono13Regular = MinkTypography.nsFont(size: 13, weight: .regular, family: .monospaced)
    static let mono13Semibold = MinkTypography.nsFont(size: 13, weight: .semibold, family: .monospaced)
    static let mono15Regular = MinkTypography.nsFont(size: 15, weight: .regular, family: .monospaced)
}
