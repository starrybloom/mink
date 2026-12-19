import MinkDesignSystem
import SwiftUI

/// Adaptive colors and layout metrics for the settings window, extracted from
/// the Pencil Settings frames (`W5BvR`/`CJFee`, `LIX3u`/`J8DST`, `uDEbc`/`bes8q`).
enum SettingsTheme {
    // Window chrome
    static let windowBackground = MinkColorToken(lightHex: "#F5F6F8", darkHex: "#22252B")
    static let windowBorder = MinkColorToken(lightHex: "#ACB4BF", darkHex: "#555961")
    static let titleBarBackground = MinkColorToken(lightHex: "#E9EDF2", darkHex: "#292D34")
    static let sidebarBackground = MinkColorToken(lightHex: "#E6EBF2F5", darkHex: "#2C313AF5")
    static let sidebarEdge = MinkColorToken(lightHex: "#C6CED7", darkHex: "#16191F")
    static let titleSeparator = MinkColorToken(lightHex: "#D8DDE4", darkHex: "#393E46")
    static let footerDivider = MinkColorToken(lightHex: "#D8DDE4", darkHex: "#393E46")
    static let utilityDivider = MinkColorToken(lightHex: "#CCD3DD", darkHex: "#434951")

    // Sidebar
    static let searchFieldBackground = MinkColorToken(lightHex: "#FFFFFFB3", darkHex: "#1D2128")
    static let sidebarSelection = MinkColorToken(lightHex: "#C9DDF5", darkHex: "#3A526E")
    static let sidebarIcon = MinkColorToken(lightHex: "#165FA9", darkHex: "#89BEFA")
    static let sidebarIconSelected = MinkColorToken(lightHex: "#165FA9", darkHex: "#BCDCFF")
    static let sidebarIconPurple = MinkColorToken(lightHex: "#75569F", darkHex: "#C3B1EE")
    static let sidebarPrimaryText = MinkColorToken(lightHex: "#232C36", darkHex: "#E6E9EE")
    static let sidebarSecondaryText = MinkColorToken(lightHex: "#536171", darkHex: "#ACB5C2")

    // Title bar and footer chrome
    static let chromePrimaryText = MinkColorToken(lightHex: "#232C36", darkHex: "#E6E9EE")
    static let chromeSecondaryText = MinkColorToken(lightHex: "#536171", darkHex: "#ACB5C2")
    static let chromeIcon = MinkColorToken(lightHex: "#536171", darkHex: "#ACB5C2")
    static let chromeIconDisabled = MinkColorToken(lightHex: "#929DAA", darkHex: "#747E8B")
    static let footerText = MinkColorToken(lightHex: "#536171", darkHex: "#ACB5C2")
    static let footerAction = MinkColorToken(lightHex: "#165FA9", darkHex: "#89BEFA")

    // Settings content
    static let ink = MinkColorToken(lightHex: "#252C34", darkHex: "#DFE3EA")
    static let sub = MinkColorToken(lightHex: "#546171", darkHex: "#A6AFBC")
    static let cardSurface = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#25272D")
    static let line = MinkColorToken(lightHex: "#D8DFE6", darkHex: "#393F49")
    static let selection = MinkColorToken(lightHex: "#D9E9FB", darkHex: "#344E6C")
    static let pass = MinkColorToken(lightHex: "#146F59", darkHex: "#92D9BC")
    static let warn = MinkColorToken(lightHex: "#945408", darkHex: "#FFCA78")
    static let link = MinkColorToken(lightHex: "#2363A0", darkHex: "#8ABFF4")
    static let switchOn = MinkColorToken(lightHex: "#237BE6", darkHex: "#237BE6")
    static let switchOff = MinkColorToken(lightHex: "#606670", darkHex: "#606670")
    static let switchThumb = MinkColorToken(lightHex: "#FFFFFF", darkHex: "#FFFFFF")
}

enum SettingsMetrics {
    static let windowSize = CGSize(width: 1080, height: 808)
    static let windowCornerRadius: CGFloat = 13
    static let sidebarWidth: CGFloat = 248
    static let titleBarHeight: CGFloat = 54
    static let contentTop: CGFloat = 55
    static let contentWidth: CGFloat = 832
    static let contentHeight: CGFloat = 701
    static let footerDividerY: CGFloat = 756
    static let footerHeight: CGFloat = 52

    static let sidebarHeaderBaselineY: CGFloat = 16
    static let sidebarSearchY: CGFloat = 56
    static let sidebarRowHeight: CGFloat = 31
    static let sidebarRowWidth: CGFloat = 228
    static let sidebarRowInset: CGFloat = 10
    static let sidebarRowStep: CGFloat = 33

    static let pluginRowHeight: CGFloat = 72
    static let pluginCardWidth: CGFloat = 776
    static let pluginCardHeight: CGFloat = 288
    static let detailsCardHeight: CGFloat = 224
}

extension View {
    /// Places a fixed-size view in a top-leading coordinate canvas matching
    /// the Pencil frame geometry.
    func settingsPlaced(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        alignment: Alignment = .topLeading
    ) -> some View {
        frame(width: width, height: height, alignment: alignment)
            .offset(x: x, y: y)
    }
}
