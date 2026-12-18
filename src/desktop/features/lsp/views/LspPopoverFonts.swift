import AppKit
import MinkDesignSystem

/// Typography used by the editor-assistance popovers: 12 pt popover text and
/// 13 pt signatures from `pencil/DESIGN.md`.
@MainActor
enum LspPopoverFonts {
    static let mono12Regular = MinkTypography.nsFont(size: 12, weight: .regular, family: .monospaced)
    static let mono12Medium = MinkTypography.nsFont(size: 12, weight: .medium, family: .monospaced)
    static let mono12Semibold = MinkTypography.nsFont(size: 12, weight: .semibold, family: .monospaced)
    static let mono13Medium = MinkTypography.nsFont(size: 13, weight: .medium, family: .monospaced)

    static let ui12Regular = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
    static let ui12Medium = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
    static let ui12Semibold = MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui)
}
