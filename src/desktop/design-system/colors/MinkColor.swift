import AppKit
import SwiftUI

/// A pair of light/dark hex colors that resolves to an adaptive `Color` or
/// `NSColor`.
///
/// Pencil exports 8-digit colors in `#RRGGBBAA` order (for example
/// `#FFFFFF0B`, `#162A431A`, `#171A2088`, `#343C48F5`).
public struct MinkColorToken: Hashable, Sendable {
    public let lightHex: String
    public let darkHex: String

    public init(lightHex: String, darkHex: String) {
        self.lightHex = Self.normalize(lightHex)
        self.darkHex = Self.normalize(darkHex)
    }

    public var color: Color {
        Color(lightHex: lightHex, darkHex: darkHex)
    }

    public func color(for appearance: NSAppearance.Name) -> Color {
        Color(nsColor: nsColor(for: appearance))
    }

    public func nsColor(for appearance: NSAppearance.Name) -> NSColor {
        let hex = isDark(appearance) ? darkHex : lightHex
        return MinkRGBA(hex: hex)?.nsColor ?? .black
    }

    public func hex(for appearance: NSAppearance.Name) -> String {
        isDark(appearance) ? darkHex : lightHex
    }

    public var dynamicNSColor: NSColor {
        NSColor.dynamic(lightHex: lightHex, darkHex: darkHex)
    }

    public func isDark(_ appearance: NSAppearance.Name) -> Bool {
        switch appearance {
        case .darkAqua,
             .vibrantDark,
             .accessibilityHighContrastDarkAqua,
             .accessibilityHighContrastVibrantDark:
            return true
        default:
            return false
        }
    }

    private static func normalize(_ hex: String) -> String {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixed = trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
        return prefixed.uppercased()
    }
}

public extension Color {
    /// Creates an adaptive color from Pencil light/dark hex strings.
    /// Supports `#RRGGBB` and `#RRGGBBAA` (`#RRGGBBAA` is alpha last).
    init(lightHex: String, darkHex: String) {
        self.init(nsColor: NSColor.dynamic(lightHex: lightHex, darkHex: darkHex))
    }

    /// Creates a color from a literal `#RRGGBB` or `#RRGGBBAA` string.
    init(hex: String) {
        self.init(nsColor: MinkRGBA(hex: hex)?.nsColor ?? .black)
    }
}

public extension NSColor {
    /// Returns an `NSColor` whose light/dark components are resolved by the
    /// current appearance.
    static func dynamic(lightHex: String, darkHex: String) -> NSColor {
        let light = MinkRGBA(hex: lightHex) ?? .black
        let dark = MinkRGBA(hex: darkHex) ?? .black
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (isDark ? dark : light).nsColor
        }
    }

    /// Resolves this color under a specific appearance name, regardless of the
    /// process's current appearance.
    func resolvedColor(for appearance: NSAppearance.Name) -> NSColor {
        guard let nsAppearance = NSAppearance(named: appearance) else { return self }
        var resolved = self
        nsAppearance.performAsCurrentDrawingAppearance {
            resolved = self.usingColorSpace(.sRGB) ?? self
        }
        return resolved
    }

    func resolvedHex(for appearance: NSAppearance.Name) -> String {
        MinkRGBA(color: resolvedColor(for: appearance))?.hexString ?? "#000000"
    }

    func hexString() -> String {
        MinkRGBA(color: self)?.hexString ?? "#000000"
    }
}

/// WCAG 2.1 contrast ratio between two hex colors under a given appearance.
///
/// Foreground colors with alpha are composited over the background before the
/// luminance calculation. Semi-transparent backgrounds are composited over
/// white in light appearance and black in dark appearance.
public func wcagContrastRatio(
    foreground: String,
    background: String,
    appearance: NSAppearance.Name
) -> Double {
    guard let foregroundRGBA = MinkRGBA(hex: foreground),
          let backgroundRGBA = MinkRGBA(hex: background)
    else {
        return 1
    }

    let isDarkAppearance = MinkColorToken(lightHex: "#000000", darkHex: "#000000").isDark(appearance)
    let base = isDarkAppearance ? MinkRGBA.black : MinkRGBA.white
    let opaqueBackground = backgroundRGBA.alpha < 1
        ? backgroundRGBA.composited(over: base)
        : backgroundRGBA
    let opaqueForeground = foregroundRGBA.alpha < 1
        ? foregroundRGBA.composited(over: opaqueBackground)
        : foregroundRGBA

    let light = opaqueForeground.relativeLuminance
    let dark = opaqueBackground.relativeLuminance
    let lighter = max(light, dark)
    let darker = min(light, dark)
    return (lighter + 0.05) / (darker + 0.05)
}

public extension MinkColorToken {
    func contrastRatio(on background: MinkColorToken, appearance: NSAppearance.Name) -> Double {
        wcagContrastRatio(
            foreground: hex(for: appearance),
            background: background.hex(for: appearance),
            appearance: appearance
        )
    }
}

struct MinkRGBA: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    static let black = MinkRGBA(red: 0, green: 0, blue: 0, alpha: 1)
    static let white = MinkRGBA(red: 1, green: 1, blue: 1, alpha: 1)

    init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        guard value.count == 6 || value.count == 8,
              value.allSatisfy({ $0.isHexDigit }),
              let raw = UInt32(value, radix: 16)
        else {
            return nil
        }

        if value.count == 6 {
            self.init(
                red: Double((raw >> 16) & 0xFF) / 255,
                green: Double((raw >> 8) & 0xFF) / 255,
                blue: Double(raw & 0xFF) / 255,
                alpha: 1
            )
        } else {
            self.init(
                red: Double((raw >> 24) & 0xFF) / 255,
                green: Double((raw >> 16) & 0xFF) / 255,
                blue: Double((raw >> 8) & 0xFF) / 255,
                alpha: Double(raw & 0xFF) / 255
            )
        }
    }

    init?(color: NSColor) {
        guard let converted = color.usingColorSpace(.sRGB) else { return nil }
        self.init(
            red: converted.redComponent,
            green: converted.greenComponent,
            blue: converted.blueComponent,
            alpha: converted.alphaComponent
        )
    }

    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(alpha)
        )
    }

    var hexString: String {
        func byte(_ component: Double) -> Int {
            max(0, min(255, Int((component * 255).rounded())))
        }
        let rgb = String(
            format: "#%02X%02X%02X",
            byte(red),
            byte(green),
            byte(blue)
        )
        if byte(alpha) == 255 {
            return rgb
        }
        return rgb + String(format: "%02X", byte(alpha))
    }

    func composited(over background: MinkRGBA) -> MinkRGBA {
        MinkRGBA(
            red: red * alpha + background.red * (1 - alpha),
            green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha),
            alpha: 1
        )
    }

    var relativeLuminance: Double {
        func linear(_ component: Double) -> Double {
            if component <= 0.04045 {
                return component / 12.92
            }
            return pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
