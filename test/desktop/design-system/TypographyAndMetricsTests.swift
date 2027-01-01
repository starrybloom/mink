import AppKit
import CoreText
import Foundation
import MinkDesignSystem
import Testing

@Suite("MinkTypography and MinkMetrics")
struct TypographyAndMetricsTests {
    private static let requiredStyles: [(MinkTypography.Style, MinkTypography.Family, CGFloat, MinkTypography.Weight)] = [
        (.homeTitle, .ui, 20, .semibold),
        (.panelTitle, .ui, 16, .semibold),
        (.groupHeading, .ui, 13, .semibold),
        (.rowTitle, .ui, 14, .medium),
        (.control, .ui, 13, .medium),
        (.body, .ui, 13, .regular),
        (.label, .ui, 12, .medium),
        (.sectionHeader, .ui, 12, .semibold),
        (.meta, .ui, 12, .regular),
        (.badge, .ui, 11, .semibold),
        (.code, .monospaced, 15, .regular),
        (.gutter, .monospaced, 13, .regular),
        (.console, .monospaced, 13, .regular),
    ]

    @Test func semanticFontSpecsMatchPencilTypography() {
        for (style, family, size, weight) in Self.requiredStyles {
            let spec = MinkTypography.spec(for: style)
            #expect(spec.family == family, "\(style) family")
            #expect(spec.size == size, "\(style) size")
            #expect(spec.weight == weight, "\(style) weight")
        }
    }

    @Test func typographyResolvesInterAndJetBrainsMonoWithSystemFallback() {
        let allowedInterFamilies: Set<String> = ["inter", "inter variable", "intervariable"]
        let allowedJetBrainsFamilies: Set<String> = [
            "jetbrains mono",
            "jetbrainsmono",
            "jetbrains mono variable",
        ]

        let uiFont = MinkTypography.nsFont(for: .body)
        #expect(uiFont.pointSize == 13)
        if MinkTypography.isInterAvailable {
            let normalized = uiFont.familyName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            #expect(allowedInterFamilies.contains(normalized))
        } else {
            #expect(uiFont.fontName == NSFont.systemFont(ofSize: 13, weight: .regular).fontName)
        }

        let monoFont = MinkTypography.nsFont(for: .code)
        #expect(monoFont.pointSize == 15)
        if MinkTypography.isJetBrainsMonoAvailable {
            let normalized = monoFont.familyName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            #expect(allowedJetBrainsFamilies.contains(normalized))
        } else {
            #expect(
                monoFont.fontName
                    == NSFont.monospacedSystemFont(ofSize: 15, weight: .regular).fontName
            )
        }

        // Every semantic style must resolve to a real font at its declared size.
        for (style, _, size, _) in Self.requiredStyles {
            let font = MinkTypography.nsFont(for: style)
            #expect(font.pointSize == size, "\(style) point size")
            #expect(!font.fontName.isEmpty)
        }

        // Force the fallback path to guarantee NSFont.systemFont /
        // NSFont.monospacedSystemFont are wired up as a safety net.
        let fallbackUI = MinkTypography.nsFont(
            size: 13,
            weight: .regular,
            family: .ui,
            preferInstalledFonts: false
        )
        #expect(fallbackUI.fontName == NSFont.systemFont(ofSize: 13, weight: .regular).fontName)
        #expect(fallbackUI.pointSize == 13)

        let fallbackMono = MinkTypography.nsFont(
            size: 13,
            weight: .regular,
            family: .monospaced,
            preferInstalledFonts: false
        )
        #expect(
            fallbackMono.fontName
                == NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName
        )
        #expect(fallbackMono.pointSize == 13)
    }

    @Test func jetBrainsMonoShipsInTheBundleWithItsLicense() {
        let names = MinkTypography.bundledFontURLs.map(\.lastPathComponent).sorted()
        #expect(names == ["JetBrainsMono-Italic[wght].ttf", "JetBrainsMono[wght].ttf"])
        MinkTypography.registerBundledFonts()
        #expect(MinkTypography.isJetBrainsMonoAvailable)
        #expect(MinkTypography.nsFont(for: .code).familyName == "JetBrains Mono")
    }

    @Test func typographyNeverResolvesSignPainterOrSubstringImpostors() {
        let allowedInterFamilies: Set<String> = ["inter", "inter variable", "intervariable"]
        let allowedJetBrainsFamilies: Set<String> = [
            "jetbrains mono",
            "jetbrainsmono",
            "jetbrains mono variable",
        ]

        // Regression test: macOS includes "SignPainter" which contains the substring "inter".
        // Family lookup must use exact normalized family matching, never substring contains.
        for style in MinkTypography.Style.allCases {
            let font = MinkTypography.nsFont(for: style)
            let family = font.familyName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let fontName = font.fontName.lowercased()
            #expect(!family.contains("signpainter"), "\(style) resolved SignPainter family: \(family)")
            #expect(!fontName.contains("signpainter"), "\(style) resolved SignPainter font: \(fontName)")

            let spec = MinkTypography.spec(for: style)
            switch spec.family {
            case .ui:
                if MinkTypography.isInterAvailable {
                    #expect(allowedInterFamilies.contains(family), "\(style) unexpected UI family: \(family)")
                } else {
                    let expected = NSFont.systemFont(ofSize: spec.size, weight: spec.weight.nsFontWeight)
                    #expect(font.fontName == expected.fontName)
                }
            case .monospaced:
                if MinkTypography.isJetBrainsMonoAvailable {
                    #expect(allowedJetBrainsFamilies.contains(family), "\(style) unexpected mono family: \(family)")
                } else {
                    let expected = NSFont.monospacedSystemFont(ofSize: spec.size, weight: spec.weight.nsFontWeight)
                    #expect(font.fontName == expected.fontName)
                }
            }
        }

        for weight in MinkTypography.Weight.allCases {
            let uiFont = MinkTypography.nsFont(size: 14, weight: weight, family: .ui)
            let monoFont = MinkTypography.nsFont(size: 14, weight: weight, family: .monospaced)
            #expect(!(uiFont.familyName?.localizedCaseInsensitiveContains("signpainter") ?? false))
            #expect(!uiFont.fontName.localizedCaseInsensitiveContains("signpainter"))
            #expect(!(monoFont.familyName?.localizedCaseInsensitiveContains("signpainter") ?? false))
            #expect(!monoFont.fontName.localizedCaseInsensitiveContains("signpainter"))
        }
    }

    @Test func fontWeightChangesResolvedFontWhenInterAvailable() {
        guard MinkTypography.isInterAvailable else { return }
        let allowedInterFamilies: Set<String> = ["inter", "inter variable", "intervariable"]
        let medium = MinkTypography.nsFont(for: .rowTitle)
        let semibold = MinkTypography.nsFont(for: .homeTitle)
        let regular = MinkTypography.nsFont(for: .body)

        #expect(medium.fontName != regular.fontName)
        #expect(semibold.fontName != regular.fontName)
        #expect(allowedInterFamilies.contains(medium.familyName?.lowercased() ?? ""))
        #expect(allowedInterFamilies.contains(semibold.familyName?.lowercased() ?? ""))
    }

    @Test func glyphCoverageAndBoundingMetricsForMultilingualText() throws {
        let samples = [
            "Café Résumé.sln",
            "~/العمل/مشروعات/Core.csproj",
            "🚀 ReleaseNotes.md",
        ]
        let styles: [MinkTypography.Style] = [.body, .label, .code, .console, .gutter]

        for style in styles {
            let font = MinkTypography.nsFont(for: style)
            for sample in samples {
                let attributed = NSAttributedString(
                    string: sample,
                    attributes: [.font: font]
                )
                let line = CTLineCreateWithAttributedString(attributed)

                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                let width = CGFloat(
                    CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                )
                #expect(width > 0, "\(style) has zero width for \(sample)")
                #expect(ascent + descent > 0, "\(style) has no vertical metrics for \(sample)")

                let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
                #expect(bounds.width > 0, "\(style) has no glyph bounds width for \(sample)")
                #expect(bounds.height > 0, "\(style) has no glyph bounds height for \(sample)")
                #expect(bounds.origin.x.isFinite && bounds.origin.y.isFinite)

                let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
                #expect(!runs.isEmpty)

                var totalGlyphs = 0
                for run in runs {
                    let count = CTRunGetGlyphCount(run)
                    totalGlyphs += count
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
                    #expect(
                        !glyphs.contains(0),
                        "Missing .notdef glyph for \(sample) in \(style)"
                    )
                }
                #expect(totalGlyphs > 0)
            }
        }
    }

    @Test func coreTextMeasurementIsNonZeroForAllStyles() {
        let sample = "OrderService.cs"
        for style in MinkTypography.Style.allCases {
            let font = MinkTypography.nsFont(for: style)
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: sample, attributes: [.font: font])
            )
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            #expect(width > 0, "\(style) width")
            #expect(ascent > 0, "\(style) ascent")
            #expect(descent >= 0, "\(style) descent")
        }
    }

    @Test func metricsMatchPencilSpecs() throws {
        #expect(MinkMetrics.homeWindowSize == CGSize(width: 866, height: 540))
        #expect(MinkMetrics.homeSidebarWidth == 354)
        #expect(MinkMetrics.workbenchWindowSize == CGSize(width: 1440, height: 1124))
        #expect(MinkMetrics.toolRailWidth == 40)
        #expect(MinkMetrics.navigatorWidth == 264)
        #expect(MinkMetrics.toolbarHeight == 52)
        #expect(MinkMetrics.tabStripHeight == 36)
        #expect(MinkMetrics.breadcrumbHeight == 31)
        #expect(MinkMetrics.bottomPanelHeaderHeight == 36)
        #expect(MinkMetrics.statusStripHeight == 26)
        #expect(MinkMetrics.hairlineThickness == 1)
        #expect(MinkMetrics.spacingXS == 4)
        #expect(MinkMetrics.spacingSM == 8)
        #expect(MinkMetrics.spacingMD == 12)
        #expect(MinkMetrics.spacingLG == 16)
        #expect(MinkMetrics.searchFieldCornerRadius == 6)
        #expect(MinkMetrics.historyRowHeight == 36)
        #expect(MinkMetrics.conflictTreeIndent == 15)
        #expect(MinkMetrics.settingsRowHeight == 42)
        #expect(MinkMetrics.settingsRowWithHelpHeight == 58)
        #expect(MinkMetrics.checkpointWorkbenchWindowSize == CGSize(width: 1440, height: 1110))
        #expect(MinkMetrics.checkpointStatusStripHeight == 24)
        #expect(MinkMetrics.clearHistoryDialogSize == CGSize(width: 400, height: 196))
        #expect(MinkMetrics.zoomPopoverSize == CGSize(width: 296, height: 94))

        let homeLight = try SpecFixture.loadSpec("home-open-light.json")
        let homeRoot = try #require(SpecFixture.entry(
            named: "Mink — Open (Light)",
            type: "frame",
            in: homeLight
        ))
        let homeRootBounds = try #require(SpecFixture.bounds(of: homeRoot))
        #expect(MinkMetrics.homeWindowSize == homeRootBounds.size)

        let launchActions = try #require(SpecFixture.entry(
            named: "Launch actions",
            type: "frame",
            in: homeLight
        ))
        #expect(MinkMetrics.homeSidebarWidth == SpecFixture.bounds(of: launchActions)?.width)

        let paneDivider = try #require(SpecFixture.entry(
            named: "Pane divider",
            type: "rectangle",
            in: homeLight
        ))
        #expect(MinkMetrics.hairlineThickness == SpecFixture.bounds(of: paneDivider)?.width)

        let workbenchLight = try SpecFixture.loadSpec("workbench-file-view-light.json")
        let workbenchRoot = try #require(workbenchLight.first { entry in
            (entry["type"] as? String) == "frame"
                && ((entry["name"] as? String)?.hasPrefix("Mink — File View") ?? false)
        })
        let workbenchRootBounds = try #require(SpecFixture.bounds(of: workbenchRoot))
        #expect(MinkMetrics.workbenchWindowSize == workbenchRootBounds.size)

        let navigatorTabs = try #require(SpecFixture.entry(
            named: "Navigator tabs",
            type: "frame",
            in: workbenchLight
        ))
        #expect(MinkMetrics.toolRailWidth == SpecFixture.bounds(of: navigatorTabs)?.width)

        let repositoryNavigator = try #require(SpecFixture.entry(
            named: "Repository navigator",
            type: "frame",
            in: workbenchLight
        ))
        #expect(MinkMetrics.navigatorWidth == SpecFixture.bounds(of: repositoryNavigator)?.width)

        let toolbar = try #require(SpecFixture.entry(
            named: "Unified toolbar",
            type: "frame",
            in: workbenchLight
        ))
        #expect(MinkMetrics.toolbarHeight == SpecFixture.bounds(of: toolbar)?.height)

        let openDocuments = try #require(SpecFixture.entry(
            named: "Open documents",
            type: "frame",
            in: workbenchLight
        ))
        #expect(MinkMetrics.tabStripHeight == SpecFixture.bounds(of: openDocuments)?.height)

        let symbolPath = try #require(SpecFixture.entry(
            named: "Symbol path",
            type: "frame",
            in: workbenchLight
        ))
        #expect(MinkMetrics.breadcrumbHeight == SpecFixture.bounds(of: symbolPath)?.height)

        let debugToolbar = try #require(SpecFixture.entry(
            named: "Debug toolbar",
            type: "rectangle",
            in: workbenchLight
        ))
        #expect(MinkMetrics.bottomPanelHeaderHeight == SpecFixture.bounds(of: debugToolbar)?.height)

        let editorStatus = try #require(SpecFixture.entry(
            named: "Editor status",
            type: "frame",
            in: workbenchLight
        ))
        #expect(MinkMetrics.statusStripHeight == SpecFixture.bounds(of: editorStatus)?.height)

        let sidebarDivider = try #require(SpecFixture.entry(
            named: "Sidebar divider",
            type: "rectangle",
            in: workbenchLight
        ))
        #expect(MinkMetrics.hairlineThickness == SpecFixture.bounds(of: sidebarDivider)?.width)
    }

    @Test func bundledAssetsLoadFromResourceBundle() throws {
        #expect(MinkAssets.silhouetteImage != nil)
        #expect(MinkAssets.markImage != nil)
        #expect(MinkAssets.silhouetteImage?.size.width ?? 0 > 0)
        #expect(MinkAssets.markImage?.size.width ?? 0 > 0)

        let appIcon = try #require(MinkAssets.appIconImage)
        #expect(MinkAssets.appIcon != nil)
        #expect(appIcon.size == NSSize(width: 512, height: 512))
        let pixelWidths = Set(appIcon.representations.map(\.pixelsWide))
        #expect(pixelWidths.contains(16))
        #expect(pixelWidths.contains(1024))
    }
}
