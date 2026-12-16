import CoreGraphics
import Foundation
import MinkDesignSystem

/// Window geometry and chrome modes for the Mink desktop Workbench, matching
/// `pencil/DESIGN.md` ("Window modes") and Board 06 (`aKRC6` / `exaYs`).
public enum WorkbenchWindowMode: String, CaseIterable, Sendable, Hashable, Identifiable {
    case windowed
    case narrow
    case zoom
    case fullScreen
    case standalone
    case emptyWorkspace

    public var id: String { rawValue }

    /// Human-readable name for menus, diagnostics, and VoiceOver.
    public var title: String {
        switch self {
        case .windowed:
            return "Windowed Workbench"
        case .narrow:
            return "Narrow Workbench"
        case .zoom:
            return "Zoomed Workbench"
        case .fullScreen:
            return "Full Screen Workbench"
        case .standalone:
            return "Standalone Document"
        case .emptyWorkspace:
            return "Empty Workspace"
        }
    }

    /// Reference content window dimensions in macOS points from `DESIGN.md`.
    public var referenceWindowSize: CGSize {
        switch self {
        case .windowed:
            return MinkMetrics.workbenchWindowSize // 1440 x 1124
        case .narrow:
            return CGSize(width: 720, height: 480)
        case .zoom:
            return CGSize(width: 1792, height: 1124)
        case .fullScreen:
            return CGSize(width: 1792, height: 1152)
        case .standalone:
            return CGSize(width: 940, height: 660)
        case .emptyWorkspace:
            return CGSize(width: 940, height: 560)
        }
    }

    /// Reference display size when a mode accounts for the macOS menu bar.
    public var referenceDisplaySize: CGSize {
        switch self {
        case .zoom:
            return CGSize(width: 1792, height: 1152)
        default:
            return referenceWindowSize
        }
    }

    /// Reserved macOS menu bar height in points (`28pt` for Zoom, `0pt` in Full Screen at rest).
    public var menuBarHeight: CGFloat {
        switch self {
        case .zoom:
            return 28
        case .fullScreen:
            return 0
        case .windowed, .narrow, .standalone, .emptyWorkspace:
            return 28
        }
    }

    /// Reference editor center width before opening the Properties inspector.
    public var referenceCenterWidth: CGFloat {
        switch self {
        case .windowed:
            return 1096
        case .zoom, .fullScreen:
            return 1448
        case .narrow:
            return 720
        case .standalone, .emptyWorkspace:
            return 940
        }
    }

    /// Window corner radius in points (`0` in Full Screen, `12` in Domain 12 compact/document/empty shells, `13` in full Workbench).
    public var cornerRadius: CGFloat {
        switch self {
        case .fullScreen:
            return 0
        case .narrow, .standalone, .emptyWorkspace:
            return 12
        case .windowed, .zoom:
            return 13
        }
    }

    /// Unified toolbar height in points (constant `52pt` across all window modes).
    public var toolbarHeight: CGFloat {
        MinkMetrics.toolbarHeight
    }

    /// Bottom status strip height (`26pt` when visible, `0pt` for Empty Workspace).
    public var statusStripHeight: CGFloat {
        showsStatusStrip ? MinkMetrics.statusStripHeight : 0
    }

    // MARK: - Chrome & Panel Rules

    /// Whether the window renders rounded chrome and a hairline border at rest.
    public var showsWindowChrome: Bool {
        self != .fullScreen
    }

    /// Whether macOS traffic light controls are visible at rest.
    public var showsTrafficLightsAtRest: Bool {
        self != .fullScreen
    }

    /// Whether the leading Exit Full Screen (`minimize-2`) control is shown at rest.
    public var showsExitFullScreenControl: Bool {
        self == .fullScreen
    }

    /// Whether the macOS menu bar remains visible at rest.
    public var showsMenuBarAtRest: Bool {
        self != .fullScreen
    }

    /// Whether left and right 40pt vertical tool rails are displayed.
    public var showsToolRails: Bool {
        switch self {
        case .windowed, .zoom, .fullScreen:
            return true
        case .narrow, .standalone, .emptyWorkspace:
            return false
        }
    }

    /// Whether the 264pt navigator sidebar is expanded by default.
    public var showsNavigatorByDefault: Bool {
        switch self {
        case .windowed, .zoom, .fullScreen:
            return true
        case .narrow, .standalone, .emptyWorkspace:
            return false
        }
    }

    /// Whether a solution/file tree is available in this mode (false for Standalone & Empty Workspace).
    public var supportsSolutionTree: Bool {
        switch self {
        case .windowed, .narrow, .zoom, .fullScreen:
            return true
        case .standalone, .emptyWorkspace:
            return false
        }
    }

    /// Whether target, configuration, Build, and Run controls belong in the toolbar.
    public var showsBuildAndRunControls: Bool {
        switch self {
        case .windowed, .narrow, .zoom, .fullScreen:
            return true
        case .standalone, .emptyWorkspace:
            return false
        }
    }

    /// Whether the 36pt open-documents tab strip is shown below the toolbar.
    public var showsDocumentTabStrip: Bool {
        switch self {
        case .windowed, .narrow, .zoom, .fullScreen:
            return true
        case .standalone, .emptyWorkspace:
            return false
        }
    }

    /// Whether the 26pt bottom status strip is shown.
    public var showsStatusStrip: Bool {
        self != .emptyWorkspace
    }

    /// Whether the toolbar collapses destination, branch switching, and panel commands into the overflow menu.
    public var usesCompactToolbar: Bool {
        self == .narrow
    }

    /// Whether the leading sidebar toggle (`panel-left`) is shown in the toolbar.
    public var showsLeadingSidebarToggle: Bool {
        self != .standalone
    }

    /// Maximum window width at which a workspace window switches to the compact narrow layout.
    public static let narrowWidthThreshold: CGFloat = 900

    /// Selects the appropriate window mode for the current window dimensions and workspace state.
    public static func recommendedMode(
        forWidth width: CGFloat,
        hasWorkspace: Bool,
        hasActiveDocument: Bool,
        isFullScreen: Bool = false,
        isZoomed: Bool = false
    ) -> WorkbenchWindowMode {
        if !hasWorkspace {
            return hasActiveDocument ? .standalone : .emptyWorkspace
        }
        if isFullScreen {
            return .fullScreen
        }
        if isZoomed {
            return .zoom
        }
        if width <= narrowWidthThreshold {
            return .narrow
        }
        return .windowed
    }
}
