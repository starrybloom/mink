import AppKit
import CoreText
import SwiftUI
import os

/// Semantic typography scale using Inter for UI chrome and JetBrains Mono for
/// source, gutters, and console output, with macOS system font fallbacks.
public enum MinkTypography {
    public enum Family: String, Sendable, Hashable {
        case ui
        case monospaced
    }

    public enum Weight: Int, Sendable, Hashable, CaseIterable {
        case regular = 400
        case medium = 500
        case semibold = 600
        case bold = 700

        public var swiftUIWeight: Font.Weight {
            switch self {
            case .regular:
                return .regular
            case .medium:
                return .medium
            case .semibold:
                return .semibold
            case .bold:
                return .bold
            }
        }

        public var nsFontWeight: NSFont.Weight {
            switch self {
            case .regular:
                return .regular
            case .medium:
                return .medium
            case .semibold:
                return .semibold
            case .bold:
                return .bold
            }
        }

        /// NSFontManager uses a 0...15 weight scale where 5 is regular.
        var fontManagerWeight: Int {
            switch self {
            case .regular:
                return 5
            case .medium:
                return 6
            case .semibold:
                return 8
            case .bold:
                return 9
            }
        }
    }

    public struct StyleSpec: Sendable, Equatable {
        public let family: Family
        public let size: CGFloat
        public let weight: Weight

        public init(family: Family, size: CGFloat, weight: Weight) {
            self.family = family
            self.size = size
            self.weight = weight
        }
    }

    public enum Style: String, CaseIterable, Sendable, Hashable {
        case homeTitle
        case emptyTitle
        case panelTitle
        case groupHeading
        case rowTitle
        case control
        case body
        case label
        case sectionHeader
        case meta
        case badge
        case iconGlyph
        case code
        case codeEmphasis
        case gutter
        case console
    }

    public static let interFontFamilyNames = ["Inter", "InterVariable", "Inter Variable"]
    public static let jetBrainsMonoFontFamilyNames = [
        "JetBrains Mono",
        "JetBrainsMono",
        "JetBrains Mono Variable",
    ]

    private static let normalizedInterFamilyNames: Set<String> = [
        "inter",
        "inter variable",
        "intervariable",
    ]
    private static let normalizedJetBrainsMonoFamilyNames: Set<String> = [
        "jetbrains mono",
        "jetbrainsmono",
        "jetbrains mono variable",
    ]

    public static var isInterAvailable: Bool {
        hasAvailableFont(
            preferredNames: interFontFamilyNames,
            allowedFamilies: normalizedInterFamilyNames
        )
    }

    public static var isJetBrainsMonoAvailable: Bool {
        hasAvailableFont(
            preferredNames: jetBrainsMonoFontFamilyNames,
            allowedFamilies: normalizedJetBrainsMonoFamilyNames
        )
    }

    public static func spec(for style: Style) -> StyleSpec {
        switch style {
        case .homeTitle:
            return StyleSpec(family: .ui, size: 20, weight: .semibold)
        case .emptyTitle:
            return StyleSpec(family: .ui, size: 18, weight: .semibold)
        case .panelTitle:
            return StyleSpec(family: .ui, size: 16, weight: .semibold)
        case .groupHeading:
            return StyleSpec(family: .ui, size: 13, weight: .semibold)
        case .rowTitle:
            return StyleSpec(family: .ui, size: 14, weight: .medium)
        case .control:
            return StyleSpec(family: .ui, size: 13, weight: .medium)
        case .body:
            return StyleSpec(family: .ui, size: 13, weight: .regular)
        case .label:
            return StyleSpec(family: .ui, size: 12, weight: .medium)
        case .sectionHeader:
            return StyleSpec(family: .ui, size: 12, weight: .semibold)
        case .meta:
            return StyleSpec(family: .ui, size: 12, weight: .regular)
        case .badge:
            return StyleSpec(family: .ui, size: 11, weight: .semibold)
        case .iconGlyph:
            return StyleSpec(family: .ui, size: 12, weight: .bold)
        case .code:
            return StyleSpec(family: .monospaced, size: 15, weight: .regular)
        case .codeEmphasis:
            return StyleSpec(family: .monospaced, size: 13, weight: .semibold)
        case .gutter:
            return StyleSpec(family: .monospaced, size: 13, weight: .regular)
        case .console:
            return StyleSpec(family: .monospaced, size: 13, weight: .regular)
        }
    }

    /// SwiftUI font for a semantic style.
    public static func font(for style: Style) -> Font {
        Font(nsFont(for: style))
    }

    /// SwiftUI font for an arbitrary family, size, and weight.
    public static func font(
        size: CGFloat,
        weight: Weight,
        family: Family
    ) -> Font {
        Font(nsFont(size: size, weight: weight, family: family))
    }

    /// AppKit font for a semantic style.
    public static func nsFont(for style: Style) -> NSFont {
        let styleSpec = spec(for: style)
        return nsFont(
            size: styleSpec.size,
            weight: styleSpec.weight,
            family: styleSpec.family
        )
    }

    /// Resolves a font from the installed Inter / JetBrains Mono families when
    /// possible, falling back to `NSFont.systemFont` /
    /// `NSFont.monospacedSystemFont`.
    public static func nsFont(
        size: CGFloat,
        weight: Weight,
        family: Family,
        preferInstalledFonts: Bool = true
    ) -> NSFont {
        if preferInstalledFonts,
           let installed = installedFont(family: family, size: size, weight: weight) {
            return installed
        }
        return systemFallbackNSFont(size: size, weight: weight, family: family)
    }

    /// Explicit macOS system fallback for a font family.
    public static func systemFallbackNSFont(
        size: CGFloat,
        weight: Weight,
        family: Family
    ) -> NSFont {
        switch family {
        case .ui:
            return NSFont.systemFont(ofSize: size, weight: weight.nsFontWeight)
        case .monospaced:
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight.nsFontWeight)
        }
    }

    /// Attempts to register any bundled Inter / JetBrains Mono font files from
    /// `Bundle.module` using CoreText. Returns the number of fonts registered.
    @discardableResult
    public static func registerBundledFonts() -> Int {
        let extensions = ["ttf", "otf"]
        var urls: [URL] = []
        for ext in extensions {
            let candidates = Bundle.module.urls(
                forResourcesWithExtension: ext,
                subdirectory: nil
            ) ?? []
            urls.append(contentsOf: candidates)
        }
        var registered = 0
        for url in urls {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                registered += 1
            }
        }
        if registered > 0 { familyNames.withLock { $0.removeAll() } }
        return registered
    }

    private static func normalizeFamilyName(_ familyName: String) -> String {
        familyName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func hasAvailableFont(
        preferredNames: [String],
        allowedFamilies: Set<String>
    ) -> Bool {
        preferredNames.contains { NSFont(name: $0, size: 12) != nil }
            || NSFontManager.shared.availableFontFamilies.contains {
                allowedFamilies.contains(normalizeFamilyName($0))
            }
    }

    private static func installedFont(
        family: Family,
        size: CGFloat,
        weight: Weight
    ) -> NSFont? {
        switch family {
        case .ui:
            return findFont(
                preferredNames: interFontFamilyNames,
                allowedFamilies: normalizedInterFamilyNames,
                size: size,
                weight: weight
            )
        case .monospaced:
            return findFont(
                preferredNames: jetBrainsMonoFontFamilyNames,
                allowedFamilies: normalizedJetBrainsMonoFamilyNames,
                size: size,
                weight: weight
            )
        }
    }

    private static let opticalSizeAxisTag = 1_869_640_570 // 'opsz'
    private static let weightAxisTag = 2_003_265_652 // 'wght'

    private static let familyNames = OSAllocatedUnfairLock(initialState: [Set<String>: [String]]())

    private static func findFont(
        preferredNames: [String],
        allowedFamilies: Set<String>,
        size: CGFloat,
        weight: Weight
    ) -> NSFont? {
        let manager = NSFontManager.shared
        let familyCandidates = familyNames.withLock { cache in
            if let names = cache[allowedFamilies] { return names }
            var seen: Set<String> = []
            let names = (NSFontManager.shared.availableFontFamilies.filter {
                allowedFamilies.contains(normalizeFamilyName($0))
            } + preferredNames).filter { seen.insert($0).inserted }
            cache[allowedFamilies] = names
            return names
        }

        for candidate in familyCandidates {
            if let weighted = manager.font(
                withFamily: candidate,
                traits: [],
                weight: weight.fontManagerWeight,
                size: size
            ) {
                return normalizedOpticalSizeIfNeeded(weighted, weight: weight)
            }
            if let named = NSFont(name: candidate, size: size) {
                return normalizedOpticalSizeIfNeeded(named, weight: weight)
            }
        }
        return nil
    }

    /// Pins Inter Variable's `opsz` axis to its 14pt text default at larger
    /// heading sizes so advance metrics match static Inter / Pencil specs.
    private static func normalizedOpticalSizeIfNeeded(
        _ font: NSFont,
        weight: Weight
    ) -> NSFont {
        guard font.pointSize > 14,
              let axes = CTFontCopyVariationAxes(font as CTFont) as? [[String: Any]]
        else {
            return font
        }
        let hasOpsz = axes.contains {
            ($0[kCTFontVariationAxisIdentifierKey as String] as? Int) == opticalSizeAxisTag
        }
        guard hasOpsz else { return font }

        var variations: [Int: Double] = [opticalSizeAxisTag: 14.0]
        let hasWght = axes.contains {
            ($0[kCTFontVariationAxisIdentifierKey as String] as? Int) == weightAxisTag
        }
        if hasWght {
            variations[weightAxisTag] = Double(weight.rawValue)
        }
        let descriptor = font.fontDescriptor.addingAttributes([
            NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): variations,
        ])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}
