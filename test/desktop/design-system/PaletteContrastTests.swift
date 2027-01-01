import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import Testing

@Suite("MinkPalette contrast and specs")
struct PaletteContrastTests {
    private static let expectedTokens: [String: (light: String, dark: String)] = [
        // Home surfaces
        "homeWindowBackground": ("#FAFBFC", "#21242A"),
        "homeSidebarBackground": ("#E9EEF4", "#292D35"),
        "homePaneDivider": ("#CAD2DC", "#16191E"),
        "homeFooterDivider": ("#DDE2E8", "#393E48"),
        "homePrimaryActionFill": ("#266BCB", "#266BCB"),
        "homeSecondaryActionFill": ("#FFFFFFB3", "#FFFFFF0B"),
        "homeSecondaryActionBorder": ("#162A431A", "#FFFFFF13"),
        "homeSearchBackground": ("#E9EDF2", "#171A20"),
        "homeTypeSelectorFill": ("#EDF0F4", "#343941"),
        "homeTypeSelectorBorder": ("#C8CED6", "#515660"),
        "homeSelectedRow": ("#D9E9FB", "#344E6D"),
        "homePopoverFill": ("#FDFDFD", "#363A41"),
        "homePopoverBorder": ("#C8CED6", "#515660"),
        "homeMissingCardFill": ("#FFF5E3", "#37312B"),
        "homeMissingCardBorder": ("#EACD99", "#64513D"),
        "homeMissingRetryFill": ("#FFFFFF", "#484644"),
        "homeMissingRetryBorder": ("#D8CBB7", "#615B53"),
        "homeMissingLocateFill": ("#2469C8", "#2469C8"),
        "homeMissingWarn": ("#8D5207", "#F5C47C"),
        // Home text tokens
        "homeTextPrimary": ("#202832", "#E7EAF0"),
        "homeTextSecondary": ("#566475", "#ABB4C2"),
        "homeTextSubtle": ("#506074", "#ABB4C2"),
        "homeTextDescription": ("#536073", "#B2BCCB"),
        "homeTextSelectedPrimary": ("#202832", "#E7EAF0"),
        "homeTextSelectedSecondary": ("#334E6B", "#CCDBEE"),
        "homeTextLink": ("#185FA9", "#93C7FF"),
        "homeTextOnPrimary": ("#FFFFFF", "#FFFFFF"),
        "homeShortcutOnPrimary": ("#DFEEFF", "#DFEEFF"),
        "homeEmptyTitle": ("#202832", "#EBEEF4"),
        // Checkpoint surfaces (Boards 09–12)
        "popoverSurface": ("#FFFFFF", "#25272D"),
        "popoverBorder": ("#CFD4DF", "#363944"),
        "popoverTextPrimary": ("#151820", "#EBECEF"),
        "popoverTextSecondary": ("#4F5666", "#A4ABB8"),
        "popoverSeparator": ("#E0E3EB", "#2A2C33"),
        "popoverControlSurface": ("#E6E9F0", "#282A31"),
        "popoverEditorSurface": ("#FFFFFF", "#1C1D20"),
        "homeInactiveRow": ("#EAECEF", "#23252C"),
        "homeInactiveWindowTint": ("#F0F2F536", "#191C2236"),
        "homeInactiveBorder": ("#CFD4DF", "#363944"),
        "dialogScrim": ("#00000055", "#00000055"),
        "dialogDestructiveButtonFill": ("#E6E9F0", "#282A31"),
        "dialogDestructiveButtonBorder": ("#CFD4DF", "#363944"),
        "dialogDestructiveText": ("#C4212B", "#FF7A84"),
        "zoomPopoverSurface": ("#F9FAFB", "#202329"),
        "zoomControlSurface": ("#F2F4F7", "#23262D"),
        "zoomStepperFill": ("#E9EDF2", "#292D34"),
        "zoomResetText": ("#2363A0", "#8ABFF4"),
        "zoomControlDivider": ("#D8DFE6", "#393F49"),
        "checkpointSelection": ("#DCE8FD", "#1F3559"),
        "checkpointHoverFill": ("#E5E8F0", "#272930"),
        "checkpointPressedFill": ("#D9DEE9", "#30333C"),
        "checkpointInputFill": ("#ECEEF2", "#15161A"),
        "checkpointSelectedUnfocused": ("#E7EBF3", "#262932"),
        "checkpointAccent": ("#0A62D0", "#2366D9"),
        "checkpointAccentText": ("#0A58BC", "#75AEFF"),
        "checkpointMutedText": ("#575F70", "#979FAD"),
        "checkpointDisabledText": ("#788091", "#6A707E"),
        // Workbench and toolbar surfaces
        "canvas": ("#F9FAFB", "#202329"),
        "bar": ("#E9EDF2", "#292D34"),
        "rail": ("#F2F4F7", "#23262D"),
        "console": ("#F5F7F9", "#1D2026"),
        "statusBar": ("#E9EDF2", "#292D34"),
        "sidebarSurface": ("#E9EDF2", "#23272E"),
        "sidebarRule": ("#D3DAE2", "#414751"),
        "primaryFocusRing": ("#1455C8", "#66A3FF"),
        "sidebarTabFaceRest": ("#00000000", "#00000000"),
        "sidebarTabFaceHover": ("#23375312", "#FFFFFF10"),
        "sidebarTabFaceSelected": ("#00000000", "#00000000"),
        "sidebarTabFaceInactive": ("#00000000", "#00000000"),
        "sidebarTabInkRest": ("#495463", "#C1C9D4"),
        "sidebarTabInkHover": ("#172331", "#F3F6FB"),
        "sidebarTabInkSelected": ("#114F96", "#B9DBFF"),
        "sidebarTabInkInactive": ("#586371", "#C0C7D0"),
        "sidebarTabGlyphRest": ("#556578", "#ACB8CA"),
        "sidebarTabGlyphHover": ("#21364B", "#E9F0FB"),
        "sidebarTabGlyphSelected": ("#0868C6", "#82BEFF"),
        "sidebarTabGlyphInactive": ("#687889", "#BFC8D4"),
        "readyToolbarInk": ("#262C34", "#DFE3EA"),
        "readyToolbarForward": ("#86909B", "#818792"),
        "readyToolbarTitle": ("#262C34", "#DFE3EA"),
        "readyToolbarSecondary": ("#546171", "#A6AFBC"),
        "readyToolbarScheme": ("#E6E9F0", "#30343B"),
        "readyToolbarProject": ("#2866A0", "#8ABFF4"),
        "readyToolbarSegment": ("#17294214", "#171A2088"),
        "readyToolbarChosen": ("#FFFFFF", "#525963"),
        "readyToolbarDebug": ("#262C34", "#E3E6EB"),
        "readyToolbarRelease": ("#546171", "#AEB7C3"),
        "readyToolbarStop": ("#C53D3E", "#F18C86"),
        "readyToolbarPass": ("#146F59", "#92D9BC"),
        "readyToolbarHotReload": ("#92520B", "#EDAB78"),
        "readyToolbarDivider": ("#C8CFD7", "#555961"),
        "readyToolbarRunning": ("#2866A0", "#85BEFF"),
        "readyToolbarBuild": ("#262C34", "#DFE3EA"),
        "breadcrumbBar": ("#F3F5F8", "#24272E"),
        "navigatorGradientTop": ("#E8EEF5F5", "#343C48F5"),
        "navigatorGradientBottom": ("#DFE6EEF5", "#292E37F5"),
        "toolbarPillBackground": ("#E9EDF2", "#30343B"),
        "segmentedTrack": ("#17294214", "#171A2088"),
        "segmentedActive": ("#FFFFFF", "#525963"),
        "sidebarSelectedDocument": ("#C5DFD7", "#496761"),
        "hairline": ("#D8DFE6", "#15181D"),
        "line": ("#D8DFE6", "#393F49"),
        "railDivider": ("#C8CFD7", "#171A20"),
        "toolGroupDivider": ("#C8CFD7", "#41464F"),
        "activeToolTabFill": ("#E8EEF5", "#333B47"),
        "hoverHighlightFill": ("#223C570D", "#FFFFFF0C"),
        "pausedEdge": ("#D48A11", "#FFCA78"),
        "breakpointFill": ("#C53D3E", "#F47474"),
        "breakpointStroke": ("#B82D37", "#FF9F96"),
        "indentGuide": ("#DCE1E6", "#373B43"),
        "scrollThumb": ("#25344836", "#FFFFFF29"),
        // Text
        "ink": ("#262C34", "#DFE3EA"),
        "sub": ("#546171", "#A6AFBC"),
        "muted": ("#566475", "#ABB4C2"),
        "onPrimary": ("#FFFFFF", "#FFFFFF"),
        "onSelected": ("#202832", "#E7EAF0"),
        "onSelectedSecondary": ("#334E6B", "#D3DFED"),
        "code": ("#23272D", "#DCDCDC"),
        "gutter": ("#647183", "#93A2B2"),
        // Feedback
        "pass": ("#146F59", "#92D9BC"),
        "warn": ("#945408", "#FFCA78"),
        "fail": ("#A23544", "#F59A99"),
        "link": ("#2363A0", "#8ABFF4"),
        "accent": ("#266BCB", "#85BEFF"),
        // Syntax
        "keyword": ("#0000C5", "#569CD6"),
        "type": ("#197C7B", "#4EC9B0"),
        "symbol": ("#005586", "#9CDCFE"),
        "interface": ("#347951", "#B8D7A3"),
        "method": ("#795E26", "#DCDCAA"),
        "flow": ("#982784", "#C586C0"),
        "number": ("#176A4C", "#B5CEA8"),
        "string": ("#A31515", "#CE9178"),
        "comment": ("#167526", "#74A85C"),
        "codeLens": ("#2866A0", "#8ABFF4"),
        "inlineDebug": ("#486E61", "#9BB8AB"),
        // Companion syntax (VS Code Modern) & spelling
        "vscForeground": ("#000000", "#D4D4D4"),
        "vscKeyword": ("#0000FF", "#569CD6"),
        "vscControl": ("#AF00DB", "#C586C0"),
        "vscType": ("#267F99", "#4EC9B0"),
        "vscFunction": ("#795E26", "#DCDCAA"),
        "vscVariable": ("#001080", "#9CDCFE"),
        "vscConstant": ("#0070C1", "#4FC1FF"),
        "vscNumber": ("#098658", "#B5CEA8"),
        "vscString": ("#A31515", "#CE9178"),
        "vscComment": ("#008000", "#6A9955"),
        "vscTag": ("#800000", "#569CD6"),
        "vscAttribute": ("#E50000", "#9CDCFE"),
        "vscPunct": ("#800000", "#808080"),
        "vscAdded": ("#098658", "#2EA043"),
        "vscRemoved": ("#CD3131", "#F85149"),
        "vscDiffAddBg": ("#0986581F", "#2EA04326"),
        "vscDiffDelBg": ("#CD31311F", "#F8514926"),
        "spellingUnderline": ("#267F99", "#4EC9B0"),
        // Icon tints
        "iconSolution": ("#7151A1", "#C3AEF6"),
        "iconProject": ("#2866A0", "#8ABFF4"),
        "iconCSharp": ("#146F59", "#92D9BC"),
        "iconJson": ("#915906", "#E7BF7F"),
        "iconGit": ("#A4472D", "#EE987B"),
        "iconDebug": ("#247358", "#8CCDB6"),
        "iconPullRequest": ("#695895", "#B7ACDE"),
        "iconNuGet": ("#2269A2", "#85BDEA"),
        "iconOutline": ("#425E7B", "#B5C9E0"),
    ]

    @Test func everyTokenMatchesLightAndDarkDefinitions() throws {
        let tokens = MinkPalette.allTokens
        #expect(!tokens.isEmpty)

        let names = tokens.map(\.name)
        #expect(Set(names).count == names.count, "Token names must be unique")

        let byName = Dictionary(uniqueKeysWithValues: tokens.map { ($0.name, $0.token) })
        for (name, expected) in Self.expectedTokens {
            let token = try #require(byName[name], "Missing token \(name)")
            #expect(token.lightHex == expected.light, "\(name) light hex")
            #expect(token.darkHex == expected.dark, "\(name) dark hex")

            let lightColor = token.nsColor(for: .aqua)
            let darkColor = token.nsColor(for: .darkAqua)
            #expect(lightColor.hexString() == expected.light, "\(name) .aqua resolution")
            #expect(darkColor.hexString() == expected.dark, "\(name) .darkAqua resolution")

            if expected.light != expected.dark {
                #expect(
                    lightColor.hexString() != darkColor.hexString(),
                    "\(name) must resolve distinctly for .aqua and .darkAqua"
                )
                // The dynamic NSColor provider must also resolve differently.
                let resolvedLight = token.dynamicNSColor.resolvedHex(for: .aqua)
                let resolvedDark = token.dynamicNSColor.resolvedHex(for: .darkAqua)
                #expect(resolvedLight == expected.light, "\(name) dynamic light resolution")
                #expect(resolvedDark == expected.dark, "\(name) dynamic dark resolution")
            }
        }

        for entry in tokens {
            #expect(SpecFixture.isHex(entry.token.lightHex), "Invalid light hex for \(entry.name)")
            #expect(SpecFixture.isHex(entry.token.darkHex), "Invalid dark hex for \(entry.name)")
        }
    }

    @Test func pausedLineStopsMatchPencilGradientStops() {
        #expect(
            MinkPalette.pausedLineStopPositions == [0, 0.22, 0.75, 1]
        )
        #expect(MinkPalette.pausedLineStops.count == 4)
        #expect(
            MinkPalette.pausedLineStops.map { $0.hex(for: .aqua) }
                == ["#FFE39B", "#FFEBB8", "#FFF5DA", "#FFEEC3"]
        )
        #expect(
            MinkPalette.pausedLineStops.map { $0.hex(for: .darkAqua) }
                == ["#FFBD501A", "#FFBD5026", "#FFBD500A", "#FFBD5014"]
        )
    }

    @Test func paletteHexesMatchExportedPencilSpecs() throws {
        struct SpecCase {
            let files: [String]
            let appearance: NSAppearance.Name
            let tokens: [MinkColorToken]
        }

        let lightSpecs = try SpecFixture.colors(inSpecsNamed: [
            "home-open-light.json",
            "home-missing-project-light.json",
            "home-project-selector-light.json",
            "home-no-recents-light.json",
            "workbench-file-view-light.json",
            "workbench-debug-light.json",
            "workbench-no-file-light.json",
            "toolbar-ready-light.json",
            "toolbar-running-light.json",
            "toolbar-paused-light.json",
        ])
        let darkSpecs = try SpecFixture.colors(inSpecsNamed: [
            "home-open-dark.json",
            "home-missing-project-dark.json",
            "home-project-selector-dark.json",
            "home-no-recents-dark.json",
            "workbench-file-view-dark.json",
            "workbench-debug-dark.json",
            "workbench-no-file-dark.json",
            "toolbar-ready-dark.json",
            "toolbar-running-dark.json",
            "toolbar-paused-dark.json",
        ])

        let cases: [SpecCase] = [
            SpecCase(files: [], appearance: .aqua, tokens: [
                MinkPalette.homeWindowBackground,
                MinkPalette.homeSidebarBackground,
                MinkPalette.homePaneDivider,
                MinkPalette.homeFooterDivider,
                MinkPalette.homePrimaryActionFill,
                MinkPalette.homeSecondaryActionFill,
                MinkPalette.homeSecondaryActionBorder,
                MinkPalette.homeSearchBackground,
                MinkPalette.homeTypeSelectorFill,
                MinkPalette.homeTypeSelectorBorder,
                MinkPalette.homeSelectedRow,
                MinkPalette.homePopoverFill,
                MinkPalette.homePopoverBorder,
                MinkPalette.homeMissingCardFill,
                MinkPalette.homeMissingCardBorder,
                MinkPalette.homeMissingRetryFill,
                MinkPalette.homeMissingRetryBorder,
                MinkPalette.homeMissingLocateFill,
                MinkPalette.homeMissingWarn,
                MinkPalette.homeTextPrimary,
                MinkPalette.homeTextSecondary,
                MinkPalette.homeTextSubtle,
                MinkPalette.homeTextDescription,
                MinkPalette.homeTextSelectedSecondary,
                MinkPalette.homeTextLink,
                MinkPalette.homeShortcutOnPrimary,
                MinkPalette.homeEmptyTitle,
                MinkPalette.canvas,
                MinkPalette.bar,
                MinkPalette.rail,
                MinkPalette.console,
                MinkPalette.statusBar,
                MinkPalette.navigatorGradientTop,
                MinkPalette.navigatorGradientBottom,
                MinkPalette.toolbarPillBackground,
                MinkPalette.segmentedTrack,
                MinkPalette.segmentedActive,
                MinkPalette.sidebarSelectedDocument,
                MinkPalette.railDivider,
                MinkPalette.toolGroupDivider,
                MinkPalette.activeToolTabFill,
                MinkPalette.hoverHighlightFill,
                MinkPalette.pausedEdge,
                MinkPalette.breakpointFill,
                MinkPalette.breakpointStroke,
                MinkPalette.indentGuide,
                MinkPalette.scrollThumb,
                MinkPalette.ink,
                MinkPalette.sub,
                MinkPalette.muted,
                MinkPalette.code,
                MinkPalette.gutter,
                MinkPalette.pass,
                MinkPalette.accent,
                MinkPalette.keyword,
                MinkPalette.type,
                MinkPalette.symbol,
                MinkPalette.interface,
                MinkPalette.method,
                MinkPalette.flow,
                MinkPalette.number,
                MinkPalette.string,
                MinkPalette.comment,
                MinkPalette.codeLens,
                MinkPalette.inlineDebug,
                MinkPalette.iconSolution,
                MinkPalette.iconProject,
                MinkPalette.iconCSharp,
                MinkPalette.iconJson,
                MinkPalette.iconGit,
                MinkPalette.iconDebug,
                MinkPalette.iconPullRequest,
                MinkPalette.iconNuGet,
                MinkPalette.iconOutline,
            ]),
            SpecCase(files: [], appearance: .darkAqua, tokens: [
                MinkPalette.homeWindowBackground,
                MinkPalette.homeSidebarBackground,
                MinkPalette.homePaneDivider,
                MinkPalette.homeFooterDivider,
                MinkPalette.homePrimaryActionFill,
                MinkPalette.homeSecondaryActionFill,
                MinkPalette.homeSecondaryActionBorder,
                MinkPalette.homeSearchBackground,
                MinkPalette.homeTypeSelectorFill,
                MinkPalette.homeTypeSelectorBorder,
                MinkPalette.homeSelectedRow,
                MinkPalette.homePopoverFill,
                MinkPalette.homePopoverBorder,
                MinkPalette.homeMissingCardFill,
                MinkPalette.homeMissingCardBorder,
                MinkPalette.homeMissingRetryFill,
                MinkPalette.homeMissingRetryBorder,
                MinkPalette.homeMissingLocateFill,
                MinkPalette.homeMissingWarn,
                MinkPalette.homeTextPrimary,
                MinkPalette.homeTextSecondary,
                MinkPalette.homeTextDescription,
                MinkPalette.homeTextSelectedSecondary,
                MinkPalette.homeTextLink,
                MinkPalette.homeShortcutOnPrimary,
                MinkPalette.homeEmptyTitle,
                MinkPalette.canvas,
                MinkPalette.bar,
                MinkPalette.rail,
                MinkPalette.console,
                MinkPalette.statusBar,
                MinkPalette.navigatorGradientTop,
                MinkPalette.navigatorGradientBottom,
                MinkPalette.toolbarPillBackground,
                MinkPalette.segmentedTrack,
                MinkPalette.segmentedActive,
                MinkPalette.sidebarSelectedDocument,
                MinkPalette.railDivider,
                MinkPalette.toolGroupDivider,
                MinkPalette.activeToolTabFill,
                MinkPalette.hoverHighlightFill,
                MinkPalette.pausedEdge,
                MinkPalette.breakpointFill,
                MinkPalette.breakpointStroke,
                MinkPalette.indentGuide,
                MinkPalette.scrollThumb,
                MinkPalette.ink,
                MinkPalette.sub,
                MinkPalette.muted,
                MinkPalette.code,
                MinkPalette.gutter,
                MinkPalette.pass,
                MinkPalette.link,
                MinkPalette.accent,
                MinkPalette.keyword,
                MinkPalette.type,
                MinkPalette.symbol,
                MinkPalette.interface,
                MinkPalette.method,
                MinkPalette.flow,
                MinkPalette.number,
                MinkPalette.string,
                MinkPalette.comment,
                MinkPalette.codeLens,
                MinkPalette.inlineDebug,
                MinkPalette.iconSolution,
                MinkPalette.iconProject,
                MinkPalette.iconCSharp,
                MinkPalette.iconJson,
                MinkPalette.iconGit,
                MinkPalette.iconDebug,
                MinkPalette.iconPullRequest,
                MinkPalette.iconNuGet,
                MinkPalette.iconOutline,
            ]),
        ]

        for specCase in cases {
            let available = specCase.appearance == .aqua ? lightSpecs : darkSpecs
            for token in specCase.tokens {
                let hex = token.hex(for: specCase.appearance)
                #expect(
                    available.contains(hex),
                    "\(specCase.appearance.rawValue) spec is missing \(hex)"
                )
            }
        }
    }

    @Test func textContrastMeetsWCAGAAOnAllSurfaces() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for surface in MinkTextSurface.allCases {
                let backgroundHex = surface.background.hex(for: appearance)
                for role in MinkTextRole.allCases {
                    let foregroundToken = MinkPalette.textColor(for: role, on: surface)
                    let foregroundHex = foregroundToken.hex(for: appearance)
                    let ratio = wcagContrastRatio(
                        foreground: foregroundHex,
                        background: backgroundHex,
                        appearance: appearance
                    )
                    #expect(
                        ratio >= 4.5,
                        "\(role) on \(surface) (\(appearance.rawValue)) ratio \(ratio) < 4.5"
                    )
                }
            }
        }
    }

    @Test func actionAndFeedbackTextMeetsWCAGAA() {
        let checks: [(MinkColorToken, MinkColorToken, NSAppearance.Name)] = [
            (MinkPalette.onPrimary, MinkPalette.homePrimaryActionFill, .aqua),
            (MinkPalette.onPrimary, MinkPalette.homePrimaryActionFill, .darkAqua),
            (MinkPalette.onPrimary, MinkPalette.homeMissingLocateFill, .aqua),
            (MinkPalette.onPrimary, MinkPalette.homeMissingLocateFill, .darkAqua),
            (MinkPalette.onSelected, MinkPalette.homeSelectedRow, .aqua),
            (MinkPalette.onSelected, MinkPalette.homeSelectedRow, .darkAqua),
            (MinkPalette.onSelected, MinkPalette.sidebarSelectedDocument, .aqua),
            (MinkPalette.onSelected, MinkPalette.sidebarSelectedDocument, .darkAqua),
            (MinkPalette.onSelected, MinkPalette.selection, .aqua),
            (MinkPalette.onSelected, MinkPalette.selection, .darkAqua),
            (MinkPalette.onSelectedSecondary, MinkPalette.selection, .aqua),
            (MinkPalette.onSelectedSecondary, MinkPalette.selection, .darkAqua),
            (MinkPalette.canvas, MinkPalette.breakpointFill, .aqua),
            (MinkPalette.canvas, MinkPalette.breakpointFill, .darkAqua),
            (MinkPalette.type, MinkPalette.popoverSurface, .aqua),
            (MinkPalette.type, MinkPalette.popoverSurface, .darkAqua),
            (MinkPalette.dialogDestructiveText, MinkPalette.dialogDestructiveButtonFill, .aqua),
            (MinkPalette.dialogDestructiveText, MinkPalette.dialogDestructiveButtonFill, .darkAqua),
            (MinkPalette.popoverTextPrimary, MinkPalette.popoverSurface, .aqua),
            (MinkPalette.popoverTextPrimary, MinkPalette.popoverSurface, .darkAqua),
            (MinkPalette.popoverTextSecondary, MinkPalette.popoverSurface, .aqua),
            (MinkPalette.popoverTextSecondary, MinkPalette.popoverSurface, .darkAqua),
        ]
        for (foreground, background, appearance) in checks {
            let ratio = wcagContrastRatio(
                foreground: foreground.hex(for: appearance),
                background: background.hex(for: appearance),
                appearance: appearance
            )
            #expect(ratio >= 4.5, "Contrast \(ratio) < 4.5 for \(appearance.rawValue)")
        }
    }

    @Test func diagnosticSelectionAndPerfTipControlsMeetContrast() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let textChecks: [(MinkColorToken, MinkColorToken, String)] = [
                (MinkPalette.onSelected, MinkPalette.selection, "selected primary text"),
                (MinkPalette.onSelectedSecondary, MinkPalette.selection, "selected secondary text"),
                (MinkPalette.ink, MinkPalette.controlFace, "unselected chip text"),
                (MinkPalette.sub, MinkPalette.controlFace, "unselected secondary text"),
                (DebugOverlayPalette.perfTipText, DebugOverlayPalette.perfTipFill, "PerfTip text"),
            ]
            for (foreground, background, label) in textChecks {
                let ratio = wcagContrastRatio(
                    foreground: foreground.hex(for: appearance),
                    background: background.hex(for: appearance),
                    appearance: appearance
                )
                #expect(ratio >= 4.5, "\(label) contrast \(ratio) < 4.5 (\(appearance.rawValue))")
            }

            func composite(_ foreground: String, over background: String) -> String {
                func components(_ hex: String) -> (Double, Double, Double, Double) {
                    let chars = Array(hex.dropFirst())
                    func value(_ range: Range<Int>) -> Double {
                        Double(Int(String(chars[range]), radix: 16) ?? 0)
                    }
                    let red = value(0..<2)
                    let green = value(2..<4)
                    let blue = value(4..<6)
                    let alpha = chars.count >= 8 ? value(6..<8) / 255.0 : 1.0
                    return (red, green, blue, alpha)
                }
                let (fr, fg, fb, fa) = components(foreground)
                let (br, bg, bb, _) = components(background)
                let mixed = [fr * fa + br * (1 - fa), fg * fa + bg * (1 - fa), fb * fa + bb * (1 - fa)]
                return "#" + mixed.map { String(format: "%02X", Int($0.rounded())) }.joined()
            }

            let canvas = MinkPalette.canvas.hex(for: appearance)
            for stop in MinkPalette.pausedLineStops {
                let pausedLine = composite(stop.hex(for: appearance), over: canvas)
                let ratio = wcagContrastRatio(
                    foreground: DebugOverlayPalette.perfTipBorder.hex(for: appearance),
                    background: pausedLine,
                    appearance: appearance
                )
                #expect(ratio >= 3.0, "PerfTip border contrast \(ratio) < 3.0 over \(pausedLine) (\(appearance.rawValue))")
            }
        }
    }

    @Test func contrastHelperMatchesKnownWCAGValues() {
        // Black on white is 21:1; white on white is 1:1.
        #expect(
            abs(wcagContrastRatio(foreground: "#000000", background: "#FFFFFF", appearance: .aqua) - 21.0) < 0.001
        )
        #expect(
            abs(wcagContrastRatio(foreground: "#FFFFFF", background: "#FFFFFF", appearance: .aqua) - 1.0) < 0.001
        )
        // 8-digit Pencil alpha foreground composites over the background.
        let translucent = wcagContrastRatio(
            foreground: "#00000000",
            background: "#FFFFFF",
            appearance: .aqua
        )
        #expect(abs(translucent - 1.0) < 0.001)
    }
}
