import CoreGraphics

/// Layout metrics shared by the Mink UI, matching the exported Pencil specs.
public enum MinkMetrics {
    // MARK: - Home

    public static let homeWindowSize = CGSize(width: 866, height: 540)
    public static let homeSidebarWidth: CGFloat = 354
    public static let homeCornerRadius: CGFloat = 12
    public static let homeActionHeight: CGFloat = 38
    public static let homeActionCornerRadius: CGFloat = 7
    public static let homeSearchHeight: CGFloat = 30
    public static let homeTypeSelectorHeight: CGFloat = 30
    public static let homeRowHeight: CGFloat = 49
    public static let homeRowSpacing: CGFloat = 2
    public static let homePopoverCornerRadius: CGFloat = 9

    // MARK: - Workbench

    public static let workbenchWindowSize = CGSize(width: 1440, height: 1124)
    public static let toolRailWidth: CGFloat = 40
    public static let navigatorWidth: CGFloat = 264
    public static let toolbarHeight: CGFloat = 52
    public static let tabStripHeight: CGFloat = 36
    public static let breadcrumbHeight: CGFloat = 31
    public static let bottomPanelHeaderHeight: CGFloat = 36
    public static let statusStripHeight: CGFloat = 26
    public static let hairlineThickness: CGFloat = 1

    public static let toolbarPillHeight: CGFloat = 30
    public static let segmentedControlHeight: CGFloat = 25
    public static let segmentedActiveInset: CGFloat = 2
    public static let navigatorRowHeight: CGFloat = 26
    public static let navigatorTitleBarHeight: CGFloat = 52
    public static let consoleHeaderHeight: CGFloat = 36
    public static let consoleTabHeight: CGFloat = 23
    public static let statusBarIndicatorSize: CGFloat = 12
    public static let runToolbarHeight: CGFloat = 52
    public static let symbolPathHeight: CGFloat = 31

    // MARK: - Shared

    public static let spacingXS: CGFloat = 4
    public static let spacingSM: CGFloat = 8
    public static let spacingMD: CGFloat = 12
    public static let spacingLG: CGFloat = 16
    public static let searchFieldCornerRadius: CGFloat = 6
    public static let historyRowHeight: CGFloat = 36
    public static let conflictTreeIndent: CGFloat = 15
    public static let settingsRowHeight: CGFloat = 42
    public static let settingsRowWithHelpHeight: CGFloat = 58

    public static let controlCornerRadius: CGFloat = 7
    public static let badgeCornerRadius: CGFloat = 4
    public static let focusRingWidth: CGFloat = 2
    public static let focusRingOffset: CGFloat = 2
}
