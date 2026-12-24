import AppKit
import SwiftUI

/// Adaptive semantic palette extracted from the `02 System` Pencil screens
/// (Light and Dark) in `test/desktop/visual/specs/`.
public enum MinkPalette {
    // MARK: - Home

    public static let homeWindowBackground = MinkColorToken(lightHex: "#FAFBFC", darkHex: "#21242A")
    public static let homeWindowBorder = MinkColorToken(lightHex: "#ACB4BF", darkHex: "#50545B")
    public static let homeSidebarBackground = MinkColorToken(lightHex: "#E9EEF4", darkHex: "#292D35")
    public static let homePaneDivider = MinkColorToken(lightHex: "#CAD2DC", darkHex: "#16191E")
    public static let homeFooterDivider = MinkColorToken(lightHex: "#DDE2E8", darkHex: "#393E48")

    public static let homePrimaryActionFill = MinkColorToken(lightHex: "#266BCB", darkHex: "#266BCB")
    public static let homePrimaryActionBorder = MinkColorToken(lightHex: "#FFFFFF18", darkHex: "#FFFFFF18")
    public static let homeSecondaryActionFill = MinkColorToken(lightHex: "#FFFFFFB3", darkHex: "#FFFFFF0B")
    public static let homeSecondaryActionBorder = MinkColorToken(lightHex: "#162A431A", darkHex: "#FFFFFF13")

    public static let homeSearchBackground = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#171A20")
    public static let homeTypeSelectorFill = MinkColorToken(lightHex: "#EDF0F4", darkHex: "#343941")
    public static let homeTypeSelectorBorder = MinkColorToken(lightHex: "#C8CED6", darkHex: "#515660")
    public static let homeSelectedRow = MinkColorToken(lightHex: "#D9E9FB", darkHex: "#344E6D")
    public static let homePopoverFill = MinkColorToken(lightHex: "#FDFDFD", darkHex: "#363A41")
    public static let homePopoverBorder = MinkColorToken(lightHex: "#C8CED6", darkHex: "#515660")

    public static let homeMissingCardFill = MinkColorToken(lightHex: "#FFF5E3", darkHex: "#37312B")
    public static let homeMissingCardBorder = MinkColorToken(lightHex: "#EACD99", darkHex: "#64513D")
    public static let homeMissingRetryFill = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#484644")
    public static let homeMissingRetryBorder = MinkColorToken(lightHex: "#D8CBB7", darkHex: "#615B53")
    public static let homeMissingLocateFill = MinkColorToken(lightHex: "#2469C8", darkHex: "#2469C8")
    public static let homeMissingWarn = MinkColorToken(lightHex: "#8D5207", darkHex: "#F5C47C")

    // Exact home text tokens from `home-*-{light,dark}.json`.
    public static let homeTextPrimary = MinkColorToken(lightHex: "#202832", darkHex: "#E7EAF0")
    public static let homeTextSecondary = MinkColorToken(lightHex: "#566475", darkHex: "#ABB4C2")
    public static let homeTextSubtle = MinkColorToken(lightHex: "#506074", darkHex: "#ABB4C2")
    public static let homeTextDescription = MinkColorToken(lightHex: "#536073", darkHex: "#B2BCCB")
    public static let homeTextSelectedPrimary = MinkColorToken(lightHex: "#202832", darkHex: "#E7EAF0")
    public static let homeTextSelectedSecondary = MinkColorToken(lightHex: "#334E6B", darkHex: "#CCDBEE")
    public static let homeTextLink = MinkColorToken(lightHex: "#185FA9", darkHex: "#93C7FF")
    public static let homeTextOnPrimary = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#FFFFFF")
    public static let homeShortcutOnPrimary = MinkColorToken(lightHex: "#DFEEFF", darkHex: "#DFEEFF")
    public static let homeEmptyTitle = MinkColorToken(lightHex: "#202832", darkHex: "#EBEEF4")

    public static let windowControlClose = MinkColorToken(lightHex: "#FF6059", darkHex: "#FF6059")
    public static let windowControlMinimize = MinkColorToken(lightHex: "#FFBE30", darkHex: "#FFBE30")
    public static let windowControlZoom = MinkColorToken(lightHex: "#29C941", darkHex: "#29C941")

    // MARK: - Workbench & Toolbar

    public static let canvas = MinkColorToken(lightHex: "#F9FAFB", darkHex: "#202329")
    public static let bar = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#292D34")
    public static let rail = MinkColorToken(lightHex: "#F2F4F7", darkHex: "#23262D")
    public static let console = MinkColorToken(lightHex: "#F5F7F9", darkHex: "#1D2026")
    public static let statusBar = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#292D34")
    public static let sidebarSurface = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#23272E")
    public static let sidebarRule = MinkColorToken(lightHex: "#D3DAE2", darkHex: "#414751")
    public static let primaryFocusRing = MinkColorToken(lightHex: "#1455C8", darkHex: "#66A3FF")
    public static let sidebarTabFaceRest = MinkColorToken(lightHex: "#00000000", darkHex: "#00000000")
    public static let sidebarTabFaceHover = MinkColorToken(lightHex: "#23375312", darkHex: "#FFFFFF10")
    public static let sidebarTabFaceSelected = MinkColorToken(lightHex: "#00000000", darkHex: "#00000000")
    public static let sidebarTabFaceInactive = MinkColorToken(lightHex: "#00000000", darkHex: "#00000000")
    public static let sidebarTabInkRest = MinkColorToken(lightHex: "#495463", darkHex: "#C1C9D4")
    public static let sidebarTabInkHover = MinkColorToken(lightHex: "#172331", darkHex: "#F3F6FB")
    public static let sidebarTabInkSelected = MinkColorToken(lightHex: "#114F96", darkHex: "#B9DBFF")
    public static let sidebarTabInkInactive = MinkColorToken(lightHex: "#586371", darkHex: "#C0C7D0")
    public static let sidebarTabGlyphRest = MinkColorToken(lightHex: "#556578", darkHex: "#ACB8CA")
    public static let sidebarTabGlyphHover = MinkColorToken(lightHex: "#21364B", darkHex: "#E9F0FB")
    public static let sidebarTabGlyphSelected = MinkColorToken(lightHex: "#0868C6", darkHex: "#82BEFF")
    public static let sidebarTabGlyphInactive = MinkColorToken(lightHex: "#687889", darkHex: "#BFC8D4")
    public static let readyToolbarInk = MinkColorToken(lightHex: "#262C34", darkHex: "#DFE3EA")
    public static let readyToolbarForward = MinkColorToken(lightHex: "#86909B", darkHex: "#818792")
    public static let readyToolbarTitle = MinkColorToken(lightHex: "#262C34", darkHex: "#DFE3EA")
    public static let readyToolbarSecondary = MinkColorToken(lightHex: "#546171", darkHex: "#A6AFBC")
    public static let readyToolbarScheme = MinkColorToken(lightHex: "#E6E9F0", darkHex: "#30343B")
    public static let readyToolbarProject = MinkColorToken(lightHex: "#2866A0", darkHex: "#8ABFF4")
    public static let readyToolbarSegment = MinkColorToken(lightHex: "#17294214", darkHex: "#171A2088")
    public static let readyToolbarChosen = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#525963")
    public static let readyToolbarDebug = MinkColorToken(lightHex: "#262C34", darkHex: "#E3E6EB")
    public static let readyToolbarRelease = MinkColorToken(lightHex: "#546171", darkHex: "#AEB7C3")
    public static let readyToolbarStop = MinkColorToken(lightHex: "#C53D3E", darkHex: "#F18C86")
    public static let readyToolbarPass = MinkColorToken(lightHex: "#146F59", darkHex: "#92D9BC")
    public static let readyToolbarHotReload = MinkColorToken(lightHex: "#92520B", darkHex: "#EDAB78")
    public static let readyToolbarDivider = MinkColorToken(lightHex: "#C8CFD7", darkHex: "#555961")
    public static let readyToolbarRunning = MinkColorToken(lightHex: "#2866A0", darkHex: "#85BEFF")
    public static let readyToolbarBuild = MinkColorToken(lightHex: "#262C34", darkHex: "#DFE3EA")
    public static let breadcrumbBar = MinkColorToken(lightHex: "#F3F5F8", darkHex: "#24272E")
    public static let navigatorGradientTop = MinkColorToken(lightHex: "#E8EEF5F5", darkHex: "#343C48F5")
    public static let navigatorGradientBottom = MinkColorToken(lightHex: "#DFE6EEF5", darkHex: "#292E37F5")
    public static let toolbarPillBackground = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#30343B")
    public static let segmentedTrack = MinkColorToken(lightHex: "#17294214", darkHex: "#171A2088")
    public static let segmentedActive = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#525963")
    public static let sidebarSelectedDocument = MinkColorToken(lightHex: "#C5DFD7", darkHex: "#496761")
    public static let selection = MinkColorToken(lightHex: "#D9E9FB", darkHex: "#344E6C")
    public static let hairline = MinkColorToken(lightHex: "#D8DFE6", darkHex: "#15181D")
    public static let line = MinkColorToken(lightHex: "#D8DFE6", darkHex: "#393F49")
    public static let railDivider = MinkColorToken(lightHex: "#C8CFD7", darkHex: "#171A20")
    public static let toolGroupDivider = MinkColorToken(lightHex: "#C8CFD7", darkHex: "#41464F")
    public static let activeToolTabFill = MinkColorToken(lightHex: "#E8EEF5", darkHex: "#333B47")
    public static let hoverHighlightFill = MinkColorToken(lightHex: "#223C570D", darkHex: "#FFFFFF0C")
    public static let hoverHighlightBorder = MinkColorToken(lightHex: "#13264008", darkHex: "#FFFFFF06")
    public static let mediaBar = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#30343B")

    public static let pausedLineStopPositions: [Double] = [0, 0.22, 0.75, 1]
    public static let pausedLineStop0 = MinkColorToken(lightHex: "#FFE39B", darkHex: "#FFBD501A")
    public static let pausedLineStop1 = MinkColorToken(lightHex: "#FFEBB8", darkHex: "#FFBD5026")
    public static let pausedLineStop2 = MinkColorToken(lightHex: "#FFF5DA", darkHex: "#FFBD500A")
    public static let pausedLineStop3 = MinkColorToken(lightHex: "#FFEEC3", darkHex: "#FFBD5014")
    public static let pausedLineStops: [MinkColorToken] = [
        pausedLineStop0,
        pausedLineStop1,
        pausedLineStop2,
        pausedLineStop3,
    ]
    public static let pausedEdge = MinkColorToken(lightHex: "#D48A11", darkHex: "#FFCA78")

    public static let breakpointFill = MinkColorToken(lightHex: "#C53D3E", darkHex: "#F47474")
    public static let breakpointStroke = MinkColorToken(lightHex: "#B82D37", darkHex: "#FF9F96")
    public static let breakpointIndicator = MinkColorToken(lightHex: "#C53D3E", darkHex: "#F4847E")
    public static let indentGuide = MinkColorToken(lightHex: "#DCE1E6", darkHex: "#373B43")
    public static let initializerGuide = MinkColorToken(lightHex: "#DCE1E6", darkHex: "#3F444D")
    public static let scrollThumb = MinkColorToken(lightHex: "#25344836", darkHex: "#FFFFFF29")
    public static let contextSeparator = MinkColorToken(lightHex: "#25344836", darkHex: "#FFFFFF33")

    public static let selectedConsole = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#434850")
    public static let filterFieldBackground = MinkColorToken(lightHex: "#FFFFFFB0", darkHex: "#161A2066")
    public static let running = MinkColorToken(lightHex: "#2866A0", darkHex: "#85BEFF")
    public static let paused = MinkColorToken(lightHex: "#905200", darkHex: "#FFCA78")
    public static let pausedBadge = MinkColorToken(lightHex: "#92520B", darkHex: "#EDC38D")
    public static let stop = MinkColorToken(lightHex: "#C53D3E", darkHex: "#F18C86")
    public static let hotReload = MinkColorToken(lightHex: "#92520B", darkHex: "#EDAB78")
    public static let insertionPoint = MinkColorToken(lightHex: "#2866A0", darkHex: "#8ABFF4")

    // MARK: - Text

    public static let ink = MinkColorToken(lightHex: "#262C34", darkHex: "#DFE3EA")
    public static let sub = MinkColorToken(lightHex: "#546171", darkHex: "#A6AFBC")
    public static let muted = MinkColorToken(lightHex: "#566475", darkHex: "#ABB4C2")
    public static let onPrimary = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#FFFFFF")
    public static let onSelected = MinkColorToken(lightHex: "#202832", darkHex: "#E7EAF0")
    public static let onSelectedSecondary = MinkColorToken(lightHex: "#334E6B", darkHex: "#D3DFED")
    public static let code = MinkColorToken(lightHex: "#23272D", darkHex: "#DCDCDC")
    public static let gutter = MinkColorToken(lightHex: "#647183", darkHex: "#93A2B2")

    // MARK: - Feedback

    public static let pass = MinkColorToken(lightHex: "#146F59", darkHex: "#92D9BC")
    public static let warn = MinkColorToken(lightHex: "#945408", darkHex: "#FFCA78")
    public static let fail = MinkColorToken(lightHex: "#A23544", darkHex: "#F59A99")
    public static let link = MinkColorToken(lightHex: "#2363A0", darkHex: "#8ABFF4")
    public static let accent = MinkColorToken(lightHex: "#266BCB", darkHex: "#85BEFF")
    public static let focusRing = MinkColorToken(lightHex: "#266BCB", darkHex: "#85BEFF")

    // MARK: - Controls & Dialogs (Boards 05 & 08)

    public static let controlBorder = MinkColorToken(lightHex: "#CBD2DC", darkHex: "#484F5B")
    public static let controlFace = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#353A43")
    public static let controlHoverFill = MinkColorToken(lightHex: "#E4EBF3", darkHex: "#393F49")
    public static let controlPressedFill = MinkColorToken(lightHex: "#C3D0DF", darkHex: "#171A20")
    public static let controlInactiveFill = MinkColorToken(lightHex: "#E0E2E6", darkHex: "#363A40")
    public static let controlFocusRing = MinkColorToken(lightHex: "#549DE9", darkHex: "#478ADB")

    public static let dialogSurface = MinkColorToken(lightHex: "#F6F7F9", darkHex: "#30343B")
    public static let dialogBorder = MinkColorToken(lightHex: "#CBD2DC", darkHex: "#484F5B")
    public static let dialogButtonFill = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#353A43")
    public static let dialogPrimaryButtonFill = MinkColorToken(lightHex: "#1968CC", darkHex: "#296CC6")

    // MARK: - Checkpoint Surfaces (Boards 09–12)

    public static let popoverSurface = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#25272D")
    public static let popoverBorder = MinkColorToken(lightHex: "#CFD4DF", darkHex: "#363944")
    public static let popoverTextPrimary = MinkColorToken(lightHex: "#151820", darkHex: "#EBECEF")
    public static let popoverTextSecondary = MinkColorToken(lightHex: "#4F5666", darkHex: "#A4ABB8")
    public static let popoverSeparator = MinkColorToken(lightHex: "#E0E3EB", darkHex: "#2A2C33")
    public static let popoverControlSurface = MinkColorToken(lightHex: "#E6E9F0", darkHex: "#282A31")
    public static let popoverEditorSurface = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#1C1D20")

    public static let homeInactiveRow = MinkColorToken(lightHex: "#EAECEF", darkHex: "#23252C")
    public static let homeInactiveWindowTint = MinkColorToken(lightHex: "#F0F2F536", darkHex: "#191C2236")
    public static let homeInactiveBorder = MinkColorToken(lightHex: "#CFD4DF", darkHex: "#363944")

    public static let dialogScrim = MinkColorToken(lightHex: "#00000055", darkHex: "#00000055")
    public static let dialogDestructiveButtonFill = MinkColorToken(lightHex: "#E6E9F0", darkHex: "#282A31")
    public static let dialogDestructiveButtonBorder = MinkColorToken(lightHex: "#CFD4DF", darkHex: "#363944")
    public static let dialogDestructiveText = MinkColorToken(lightHex: "#C4212B", darkHex: "#FF7A84")

    public static let zoomPopoverSurface = MinkColorToken(lightHex: "#F9FAFB", darkHex: "#202329")
    public static let zoomControlSurface = MinkColorToken(lightHex: "#F2F4F7", darkHex: "#23262D")
    public static let zoomStepperFill = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#292D34")
    public static let zoomResetText = MinkColorToken(lightHex: "#2363A0", darkHex: "#8ABFF4")
    public static let zoomControlDivider = MinkColorToken(lightHex: "#D8DFE6", darkHex: "#393F49")

    public static let checkpointSelection = MinkColorToken(lightHex: "#DCE8FD", darkHex: "#1F3559")
    public static let checkpointHoverFill = MinkColorToken(lightHex: "#E5E8F0", darkHex: "#272930")
    public static let checkpointPressedFill = MinkColorToken(lightHex: "#D9DEE9", darkHex: "#30333C")
    public static let checkpointInputFill = MinkColorToken(lightHex: "#ECEEF2", darkHex: "#15161A")
    public static let checkpointSelectedUnfocused = MinkColorToken(lightHex: "#E7EBF3", darkHex: "#262932")
    public static let checkpointAccent = MinkColorToken(lightHex: "#0A62D0", darkHex: "#2366D9")
    public static let checkpointAccentText = MinkColorToken(lightHex: "#0A58BC", darkHex: "#75AEFF")
    public static let checkpointMutedText = MinkColorToken(lightHex: "#575F70", darkHex: "#979FAD")
    public static let checkpointDisabledText = MinkColorToken(lightHex: "#788091", darkHex: "#6A707E")

    // MARK: - Syntax

    public static let keyword = MinkColorToken(lightHex: "#0000C5", darkHex: "#569CD6")
    public static let type = MinkColorToken(lightHex: "#197C7B", darkHex: "#4EC9B0")
    public static let symbol = MinkColorToken(lightHex: "#005586", darkHex: "#9CDCFE")
    public static let interface = MinkColorToken(lightHex: "#347951", darkHex: "#B8D7A3")
    public static let method = MinkColorToken(lightHex: "#795E26", darkHex: "#DCDCAA")
    public static let flow = MinkColorToken(lightHex: "#982784", darkHex: "#C586C0")
    public static let number = MinkColorToken(lightHex: "#176A4C", darkHex: "#B5CEA8")
    public static let string = MinkColorToken(lightHex: "#A31515", darkHex: "#CE9178")
    public static let comment = MinkColorToken(lightHex: "#167526", darkHex: "#74A85C")
    public static let codeLens = MinkColorToken(lightHex: "#2866A0", darkHex: "#8ABFF4")
    public static let inlineDebug = MinkColorToken(lightHex: "#486E61", darkHex: "#9BB8AB")

    // MARK: - Companion Syntax (VS Code Modern, Pencil PFnjf/ccAkP, yGZmv/kGBBt)

    public static let vscForeground = MinkColorToken(lightHex: "#000000", darkHex: "#D4D4D4")
    public static let vscKeyword = MinkColorToken(lightHex: "#0000FF", darkHex: "#569CD6")
    public static let vscControl = MinkColorToken(lightHex: "#AF00DB", darkHex: "#C586C0")
    public static let vscType = MinkColorToken(lightHex: "#267F99", darkHex: "#4EC9B0")
    public static let vscFunction = MinkColorToken(lightHex: "#795E26", darkHex: "#DCDCAA")
    public static let vscVariable = MinkColorToken(lightHex: "#001080", darkHex: "#9CDCFE")
    public static let vscConstant = MinkColorToken(lightHex: "#0070C1", darkHex: "#4FC1FF")
    public static let vscNumber = MinkColorToken(lightHex: "#098658", darkHex: "#B5CEA8")
    public static let vscString = MinkColorToken(lightHex: "#A31515", darkHex: "#CE9178")
    public static let vscComment = MinkColorToken(lightHex: "#008000", darkHex: "#6A9955")
    public static let vscTag = MinkColorToken(lightHex: "#800000", darkHex: "#569CD6")
    public static let vscAttribute = MinkColorToken(lightHex: "#E50000", darkHex: "#9CDCFE")
    public static let vscPunct = MinkColorToken(lightHex: "#800000", darkHex: "#808080")
    public static let vscAdded = MinkColorToken(lightHex: "#098658", darkHex: "#2EA043")
    public static let vscRemoved = MinkColorToken(lightHex: "#CD3131", darkHex: "#F85149")
    public static let vscDiffAddBg = MinkColorToken(lightHex: "#0986581F", darkHex: "#2EA04326")
    public static let vscDiffDelBg = MinkColorToken(lightHex: "#CD31311F", darkHex: "#F8514926")
    public static let spellingUnderline = MinkColorToken(lightHex: "#267F99", darkHex: "#4EC9B0")

    // MARK: - Icon tints

    public static let iconSolution = MinkColorToken(lightHex: "#7151A1", darkHex: "#C3AEF6")
    public static let iconProject = MinkColorToken(lightHex: "#2866A0", darkHex: "#8ABFF4")
    public static let iconCSharp = MinkColorToken(lightHex: "#146F59", darkHex: "#92D9BC")
    public static let iconJson = MinkColorToken(lightHex: "#915906", darkHex: "#E7BF7F")
    public static let iconGit = MinkColorToken(lightHex: "#A4472D", darkHex: "#EE987B")
    public static let iconDebug = MinkColorToken(lightHex: "#247358", darkHex: "#8CCDB6")
    public static let iconPullRequest = MinkColorToken(lightHex: "#695895", darkHex: "#B7ACDE")
    public static let iconNuGet = MinkColorToken(lightHex: "#2269A2", darkHex: "#85BDEA")
    public static let iconOutline = MinkColorToken(lightHex: "#425E7B", darkHex: "#B5C9E0")
    public static let iconConfig = MinkColorToken(lightHex: "#3A4B61", darkHex: "#D3DFED")
    public static let iconTests = MinkColorToken(lightHex: "#167255", darkHex: "#86CEAE")
    public static let iconReadme = MinkColorToken(lightHex: "#2566A4", darkHex: "#8BBFF5")

    // MARK: - Resolution helpers

    /// Resolves a text role for a specific surface. Selected surfaces switch to
    /// the selected-row text tokens so contrast stays above WCAG AA.
    public static func textColor(
        for role: MinkTextRole,
        on surface: MinkTextSurface
    ) -> MinkColorToken {
        if surface.isSelected {
            switch role {
            case .primary:
                return onSelected
            case .secondary, .muted:
                return onSelectedSecondary
            }
        }
        switch role {
        case .primary:
            return ink
        case .secondary:
            return sub
        case .muted:
            return muted
        }
    }

    /// All semantic color tokens exposed by the palette, for auditing and tests.
    public static let allTokens: [MinkNamedColorToken] = [
        MinkNamedColorToken(name: "homeWindowBackground", token: homeWindowBackground),
        MinkNamedColorToken(name: "homeWindowBorder", token: homeWindowBorder),
        MinkNamedColorToken(name: "homeSidebarBackground", token: homeSidebarBackground),
        MinkNamedColorToken(name: "homePaneDivider", token: homePaneDivider),
        MinkNamedColorToken(name: "homeFooterDivider", token: homeFooterDivider),
        MinkNamedColorToken(name: "homePrimaryActionFill", token: homePrimaryActionFill),
        MinkNamedColorToken(name: "homePrimaryActionBorder", token: homePrimaryActionBorder),
        MinkNamedColorToken(name: "homeSecondaryActionFill", token: homeSecondaryActionFill),
        MinkNamedColorToken(name: "homeSecondaryActionBorder", token: homeSecondaryActionBorder),
        MinkNamedColorToken(name: "homeSearchBackground", token: homeSearchBackground),
        MinkNamedColorToken(name: "homeTypeSelectorFill", token: homeTypeSelectorFill),
        MinkNamedColorToken(name: "homeTypeSelectorBorder", token: homeTypeSelectorBorder),
        MinkNamedColorToken(name: "homeSelectedRow", token: homeSelectedRow),
        MinkNamedColorToken(name: "homePopoverFill", token: homePopoverFill),
        MinkNamedColorToken(name: "homePopoverBorder", token: homePopoverBorder),
        MinkNamedColorToken(name: "homeMissingCardFill", token: homeMissingCardFill),
        MinkNamedColorToken(name: "homeMissingCardBorder", token: homeMissingCardBorder),
        MinkNamedColorToken(name: "homeMissingRetryFill", token: homeMissingRetryFill),
        MinkNamedColorToken(name: "homeMissingRetryBorder", token: homeMissingRetryBorder),
        MinkNamedColorToken(name: "homeMissingLocateFill", token: homeMissingLocateFill),
        MinkNamedColorToken(name: "homeMissingWarn", token: homeMissingWarn),
        MinkNamedColorToken(name: "homeTextPrimary", token: homeTextPrimary),
        MinkNamedColorToken(name: "homeTextSecondary", token: homeTextSecondary),
        MinkNamedColorToken(name: "homeTextSubtle", token: homeTextSubtle),
        MinkNamedColorToken(name: "homeTextDescription", token: homeTextDescription),
        MinkNamedColorToken(name: "homeTextSelectedPrimary", token: homeTextSelectedPrimary),
        MinkNamedColorToken(name: "homeTextSelectedSecondary", token: homeTextSelectedSecondary),
        MinkNamedColorToken(name: "homeTextLink", token: homeTextLink),
        MinkNamedColorToken(name: "homeTextOnPrimary", token: homeTextOnPrimary),
        MinkNamedColorToken(name: "homeShortcutOnPrimary", token: homeShortcutOnPrimary),
        MinkNamedColorToken(name: "homeEmptyTitle", token: homeEmptyTitle),
        MinkNamedColorToken(name: "windowControlClose", token: windowControlClose),
        MinkNamedColorToken(name: "windowControlMinimize", token: windowControlMinimize),
        MinkNamedColorToken(name: "windowControlZoom", token: windowControlZoom),
        MinkNamedColorToken(name: "canvas", token: canvas),
        MinkNamedColorToken(name: "bar", token: bar),
        MinkNamedColorToken(name: "rail", token: rail),
        MinkNamedColorToken(name: "console", token: console),
        MinkNamedColorToken(name: "statusBar", token: statusBar),
        MinkNamedColorToken(name: "breadcrumbBar", token: breadcrumbBar),
        MinkNamedColorToken(name: "navigatorGradientTop", token: navigatorGradientTop),
        MinkNamedColorToken(name: "navigatorGradientBottom", token: navigatorGradientBottom),
        MinkNamedColorToken(name: "toolbarPillBackground", token: toolbarPillBackground),
        MinkNamedColorToken(name: "segmentedTrack", token: segmentedTrack),
        MinkNamedColorToken(name: "segmentedActive", token: segmentedActive),
        MinkNamedColorToken(name: "sidebarSelectedDocument", token: sidebarSelectedDocument),
        MinkNamedColorToken(name: "selection", token: selection),
        MinkNamedColorToken(name: "hairline", token: hairline),
        MinkNamedColorToken(name: "line", token: line),
        MinkNamedColorToken(name: "railDivider", token: railDivider),
        MinkNamedColorToken(name: "toolGroupDivider", token: toolGroupDivider),
        MinkNamedColorToken(name: "activeToolTabFill", token: activeToolTabFill),
        MinkNamedColorToken(name: "hoverHighlightFill", token: hoverHighlightFill),
        MinkNamedColorToken(name: "hoverHighlightBorder", token: hoverHighlightBorder),
        MinkNamedColorToken(name: "mediaBar", token: mediaBar),
        MinkNamedColorToken(name: "pausedLineStop0", token: pausedLineStop0),
        MinkNamedColorToken(name: "pausedLineStop1", token: pausedLineStop1),
        MinkNamedColorToken(name: "pausedLineStop2", token: pausedLineStop2),
        MinkNamedColorToken(name: "pausedLineStop3", token: pausedLineStop3),
        MinkNamedColorToken(name: "pausedEdge", token: pausedEdge),
        MinkNamedColorToken(name: "breakpointFill", token: breakpointFill),
        MinkNamedColorToken(name: "breakpointStroke", token: breakpointStroke),
        MinkNamedColorToken(name: "breakpointIndicator", token: breakpointIndicator),
        MinkNamedColorToken(name: "indentGuide", token: indentGuide),
        MinkNamedColorToken(name: "initializerGuide", token: initializerGuide),
        MinkNamedColorToken(name: "scrollThumb", token: scrollThumb),
        MinkNamedColorToken(name: "contextSeparator", token: contextSeparator),
        MinkNamedColorToken(name: "selectedConsole", token: selectedConsole),
        MinkNamedColorToken(name: "filterFieldBackground", token: filterFieldBackground),
        MinkNamedColorToken(name: "running", token: running),
        MinkNamedColorToken(name: "paused", token: paused),
        MinkNamedColorToken(name: "pausedBadge", token: pausedBadge),
        MinkNamedColorToken(name: "stop", token: stop),
        MinkNamedColorToken(name: "hotReload", token: hotReload),
        MinkNamedColorToken(name: "insertionPoint", token: insertionPoint),
        MinkNamedColorToken(name: "ink", token: ink),
        MinkNamedColorToken(name: "sub", token: sub),
        MinkNamedColorToken(name: "muted", token: muted),
        MinkNamedColorToken(name: "onPrimary", token: onPrimary),
        MinkNamedColorToken(name: "onSelected", token: onSelected),
        MinkNamedColorToken(name: "onSelectedSecondary", token: onSelectedSecondary),
        MinkNamedColorToken(name: "code", token: code),
        MinkNamedColorToken(name: "gutter", token: gutter),
        MinkNamedColorToken(name: "pass", token: pass),
        MinkNamedColorToken(name: "warn", token: warn),
        MinkNamedColorToken(name: "fail", token: fail),
        MinkNamedColorToken(name: "link", token: link),
        MinkNamedColorToken(name: "accent", token: accent),
        MinkNamedColorToken(name: "focusRing", token: focusRing),
        MinkNamedColorToken(name: "controlBorder", token: controlBorder),
        MinkNamedColorToken(name: "controlFace", token: controlFace),
        MinkNamedColorToken(name: "controlHoverFill", token: controlHoverFill),
        MinkNamedColorToken(name: "controlPressedFill", token: controlPressedFill),
        MinkNamedColorToken(name: "controlInactiveFill", token: controlInactiveFill),
        MinkNamedColorToken(name: "controlFocusRing", token: controlFocusRing),
        MinkNamedColorToken(name: "dialogSurface", token: dialogSurface),
        MinkNamedColorToken(name: "dialogBorder", token: dialogBorder),
        MinkNamedColorToken(name: "dialogButtonFill", token: dialogButtonFill),
        MinkNamedColorToken(name: "dialogPrimaryButtonFill", token: dialogPrimaryButtonFill),
        MinkNamedColorToken(name: "popoverSurface", token: popoverSurface),
        MinkNamedColorToken(name: "popoverBorder", token: popoverBorder),
        MinkNamedColorToken(name: "popoverTextPrimary", token: popoverTextPrimary),
        MinkNamedColorToken(name: "popoverTextSecondary", token: popoverTextSecondary),
        MinkNamedColorToken(name: "popoverSeparator", token: popoverSeparator),
        MinkNamedColorToken(name: "popoverControlSurface", token: popoverControlSurface),
        MinkNamedColorToken(name: "popoverEditorSurface", token: popoverEditorSurface),
        MinkNamedColorToken(name: "homeInactiveRow", token: homeInactiveRow),
        MinkNamedColorToken(name: "homeInactiveWindowTint", token: homeInactiveWindowTint),
        MinkNamedColorToken(name: "homeInactiveBorder", token: homeInactiveBorder),
        MinkNamedColorToken(name: "dialogScrim", token: dialogScrim),
        MinkNamedColorToken(name: "dialogDestructiveButtonFill", token: dialogDestructiveButtonFill),
        MinkNamedColorToken(name: "dialogDestructiveButtonBorder", token: dialogDestructiveButtonBorder),
        MinkNamedColorToken(name: "dialogDestructiveText", token: dialogDestructiveText),
        MinkNamedColorToken(name: "zoomPopoverSurface", token: zoomPopoverSurface),
        MinkNamedColorToken(name: "zoomControlSurface", token: zoomControlSurface),
        MinkNamedColorToken(name: "zoomStepperFill", token: zoomStepperFill),
        MinkNamedColorToken(name: "zoomResetText", token: zoomResetText),
        MinkNamedColorToken(name: "zoomControlDivider", token: zoomControlDivider),
        MinkNamedColorToken(name: "checkpointSelection", token: checkpointSelection),
        MinkNamedColorToken(name: "checkpointHoverFill", token: checkpointHoverFill),
        MinkNamedColorToken(name: "checkpointPressedFill", token: checkpointPressedFill),
        MinkNamedColorToken(name: "checkpointInputFill", token: checkpointInputFill),
        MinkNamedColorToken(name: "checkpointSelectedUnfocused", token: checkpointSelectedUnfocused),
        MinkNamedColorToken(name: "checkpointAccent", token: checkpointAccent),
        MinkNamedColorToken(name: "checkpointAccentText", token: checkpointAccentText),
        MinkNamedColorToken(name: "checkpointMutedText", token: checkpointMutedText),
        MinkNamedColorToken(name: "checkpointDisabledText", token: checkpointDisabledText),
        MinkNamedColorToken(name: "keyword", token: keyword),
        MinkNamedColorToken(name: "type", token: type),
        MinkNamedColorToken(name: "symbol", token: symbol),
        MinkNamedColorToken(name: "interface", token: interface),
        MinkNamedColorToken(name: "method", token: method),
        MinkNamedColorToken(name: "flow", token: flow),
        MinkNamedColorToken(name: "number", token: number),
        MinkNamedColorToken(name: "string", token: string),
        MinkNamedColorToken(name: "comment", token: comment),
        MinkNamedColorToken(name: "codeLens", token: codeLens),
        MinkNamedColorToken(name: "inlineDebug", token: inlineDebug),
        MinkNamedColorToken(name: "vscForeground", token: vscForeground),
        MinkNamedColorToken(name: "vscKeyword", token: vscKeyword),
        MinkNamedColorToken(name: "vscControl", token: vscControl),
        MinkNamedColorToken(name: "vscType", token: vscType),
        MinkNamedColorToken(name: "vscFunction", token: vscFunction),
        MinkNamedColorToken(name: "vscVariable", token: vscVariable),
        MinkNamedColorToken(name: "vscConstant", token: vscConstant),
        MinkNamedColorToken(name: "vscNumber", token: vscNumber),
        MinkNamedColorToken(name: "vscString", token: vscString),
        MinkNamedColorToken(name: "vscComment", token: vscComment),
        MinkNamedColorToken(name: "vscTag", token: vscTag),
        MinkNamedColorToken(name: "vscAttribute", token: vscAttribute),
        MinkNamedColorToken(name: "vscPunct", token: vscPunct),
        MinkNamedColorToken(name: "vscAdded", token: vscAdded),
        MinkNamedColorToken(name: "vscRemoved", token: vscRemoved),
        MinkNamedColorToken(name: "vscDiffAddBg", token: vscDiffAddBg),
        MinkNamedColorToken(name: "vscDiffDelBg", token: vscDiffDelBg),
        MinkNamedColorToken(name: "spellingUnderline", token: spellingUnderline),
        MinkNamedColorToken(name: "iconSolution", token: iconSolution),
        MinkNamedColorToken(name: "iconProject", token: iconProject),
        MinkNamedColorToken(name: "iconCSharp", token: iconCSharp),
        MinkNamedColorToken(name: "iconJson", token: iconJson),
        MinkNamedColorToken(name: "iconGit", token: iconGit),
        MinkNamedColorToken(name: "iconDebug", token: iconDebug),
        MinkNamedColorToken(name: "iconPullRequest", token: iconPullRequest),
        MinkNamedColorToken(name: "iconNuGet", token: iconNuGet),
        MinkNamedColorToken(name: "iconOutline", token: iconOutline),
        MinkNamedColorToken(name: "iconConfig", token: iconConfig),
        MinkNamedColorToken(name: "iconTests", token: iconTests),
        MinkNamedColorToken(name: "iconReadme", token: iconReadme),
        MinkNamedColorToken(name: "sidebarSurface", token: sidebarSurface),
        MinkNamedColorToken(name: "sidebarRule", token: sidebarRule),
        MinkNamedColorToken(name: "primaryFocusRing", token: primaryFocusRing),
        MinkNamedColorToken(name: "sidebarTabFaceRest", token: sidebarTabFaceRest),
        MinkNamedColorToken(name: "sidebarTabFaceHover", token: sidebarTabFaceHover),
        MinkNamedColorToken(name: "sidebarTabFaceSelected", token: sidebarTabFaceSelected),
        MinkNamedColorToken(name: "sidebarTabFaceInactive", token: sidebarTabFaceInactive),
        MinkNamedColorToken(name: "sidebarTabInkRest", token: sidebarTabInkRest),
        MinkNamedColorToken(name: "sidebarTabInkHover", token: sidebarTabInkHover),
        MinkNamedColorToken(name: "sidebarTabInkSelected", token: sidebarTabInkSelected),
        MinkNamedColorToken(name: "sidebarTabInkInactive", token: sidebarTabInkInactive),
        MinkNamedColorToken(name: "sidebarTabGlyphRest", token: sidebarTabGlyphRest),
        MinkNamedColorToken(name: "sidebarTabGlyphHover", token: sidebarTabGlyphHover),
        MinkNamedColorToken(name: "sidebarTabGlyphSelected", token: sidebarTabGlyphSelected),
        MinkNamedColorToken(name: "sidebarTabGlyphInactive", token: sidebarTabGlyphInactive),
        MinkNamedColorToken(name: "readyToolbarInk", token: readyToolbarInk),
        MinkNamedColorToken(name: "readyToolbarForward", token: readyToolbarForward),
        MinkNamedColorToken(name: "readyToolbarTitle", token: readyToolbarTitle),
        MinkNamedColorToken(name: "readyToolbarSecondary", token: readyToolbarSecondary),
        MinkNamedColorToken(name: "readyToolbarScheme", token: readyToolbarScheme),
        MinkNamedColorToken(name: "readyToolbarProject", token: readyToolbarProject),
        MinkNamedColorToken(name: "readyToolbarSegment", token: readyToolbarSegment),
        MinkNamedColorToken(name: "readyToolbarChosen", token: readyToolbarChosen),
        MinkNamedColorToken(name: "readyToolbarDebug", token: readyToolbarDebug),
        MinkNamedColorToken(name: "readyToolbarRelease", token: readyToolbarRelease),
        MinkNamedColorToken(name: "readyToolbarStop", token: readyToolbarStop),
        MinkNamedColorToken(name: "readyToolbarPass", token: readyToolbarPass),
        MinkNamedColorToken(name: "readyToolbarHotReload", token: readyToolbarHotReload),
        MinkNamedColorToken(name: "readyToolbarDivider", token: readyToolbarDivider),
        MinkNamedColorToken(name: "readyToolbarRunning", token: readyToolbarRunning),
        MinkNamedColorToken(name: "readyToolbarBuild", token: readyToolbarBuild),
    ]
}
