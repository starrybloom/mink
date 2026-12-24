import Foundation

/// Identifies every icon in the Mink catalog: the 122 Lucide / Material
/// Symbols Rounded glyphs, the 7 custom toolbar/debugger paths, and the C#
/// text glyph extracted from Pencil.
public enum MinkIconName: String, CaseIterable, Sendable, Hashable {
    // Lucide icons
    case locateFixed = "lucide:locate-fixed"
    case chevronsDownUp = "lucide:chevrons-down-up"
    case eye = "lucide:eye"
    case shapes = "lucide:shapes"
    case wrench = "lucide:wrench"
    case activity = "lucide:activity"
    case archive = "lucide:archive"
    case arrowDownToLine = "lucide:arrow-down-to-line"
    case arrowLeft = "lucide:arrow-left"
    case arrowRight = "lucide:arrow-right"
    case arrowUp = "lucide:arrow-up"
    case arrowUpFromLine = "lucide:arrow-up-from-line"
    case arrowUpRight = "lucide:arrow-up-right"
    case batteryFull = "lucide:battery-full"
    case bell = "lucide:bell"
    case blocks = "lucide:blocks"
    case bookOpen = "lucide:book-open"
    case lucideBookmark = "lucide:bookmark"
    case lucideListTree = "lucide:list-tree"
    case lucideMessageSquare = "lucide:message-square"
    case lucideMonitor = "lucide:monitor"
    case lucidePanelBottom = "lucide:panel-bottom"
    case lucideType = "lucide:type"
    case box = "lucide:box"
    case boxes = "lucide:boxes"
    case braces = "lucide:braces"
    case bug = "lucide:bug"
    case calendar = "lucide:calendar"
    case check = "lucide:check"
    case chevronDown = "lucide:chevron-down"
    case chevronLeft = "lucide:chevron-left"
    case chevronRight = "lucide:chevron-right"
    case chevronUp = "lucide:chevron-up"
    case chevronsLeft = "lucide:chevrons-left"
    case chevronsRight = "lucide:chevrons-right"
    case chevronsUpDown = "lucide:chevrons-up-down"
    case circle = "lucide:circle"
    case circleArrowUp = "lucide:circle-arrow-up"
    case circleCheck = "lucide:circle-check"
    case circleDot = "lucide:circle-dot"
    case circleEllipsis = "lucide:circle-ellipsis"
    case circleMinus = "lucide:circle-minus"
    case circleX = "lucide:circle-x"
    case cloud = "lucide:cloud"
    case columns2 = "lucide:columns-2"
    case copy = "lucide:copy"
    case copyX = "lucide:copy-x"
    case cornerDownLeft = "lucide:corner-down-left"
    case ellipsis = "lucide:ellipsis"
    case expand = "lucide:expand"
    case externalLink = "lucide:external-link"
    case fileCode = "lucide:file-code"
    case fileCog = "lucide:file-cog"
    case fileDiff = "lucide:file-diff"
    case filePenLine = "lucide:file-pen-line"
    case fileText = "lucide:file-text"
    case files = "lucide:files"
    case flaskConical = "lucide:flask-conical"
    case foldVertical = "lucide:fold-vertical"
    case folder = "lucide:folder"
    case folderCode = "lucide:folder-code"
    case folderCog = "lucide:folder-cog"
    case folderOpen = "lucide:folder-open"
    case gitBranch = "lucide:git-branch"
    case gitCommitHorizontal = "lucide:git-commit-horizontal"
    case gitFork = "lucide:git-fork"
    case gitMerge = "lucide:git-merge"
    case gitPullRequest = "lucide:git-pull-request"
    case github = "lucide:github"
    case globe = "lucide:globe"
    case hammer = "lucide:hammer"
    case history = "lucide:history"
    case info = "lucide:info"
    case keyboard = "lucide:keyboard"
    case laptop = "lucide:laptop"
    case layers = "lucide:layers"
    case lightbulb = "lucide:lightbulb"
    case link = "lucide:link"
    case listFilter = "lucide:list-filter"
    case loader = "lucide:loader"
    case loaderCircle = "lucide:loader-circle"
    case lockKeyhole = "lucide:lock-keyhole"
    case minimize2 = "lucide:minimize-2"
    case minus = "lucide:minus"
    case network = "lucide:network"
    case package = "lucide:package"
    case packageCheck = "lucide:package-check"
    case palette = "lucide:palette"
    case panelLeft = "lucide:panel-left"
    case panelRight = "lucide:panel-right"
    case panelRightClose = "lucide:panel-right-close"
    case pause = "lucide:pause"
    case pencil = "lucide:pencil"
    case pin = "lucide:pin"
    case play = "lucide:play"
    case plus = "lucide:plus"
    case refreshCcw = "lucide:refresh-ccw"
    case refreshCw = "lucide:refresh-cw"
    case rocket = "lucide:rocket"
    case rotateCcw = "lucide:rotate-ccw"
    case scale = "lucide:scale"
    case search = "lucide:search"
    case settings = "lucide:settings"
    case settings2 = "lucide:settings-2"
    case shieldAlert = "lucide:shield-alert"
    case shieldCheck = "lucide:shield-check"
    case slidersHorizontal = "lucide:sliders-horizontal"
    case square = "lucide:square"
    case squareCode = "lucide:square-code"
    case squareFunction = "lucide:square-function"
    case squarePen = "lucide:square-pen"
    case tag = "lucide:tag"
    case terminal = "lucide:terminal"
    case trash2 = "lucide:trash-2"
    case triangleAlert = "lucide:triangle-alert"
    case undo2 = "lucide:undo-2"
    case unfoldVertical = "lucide:unfold-vertical"
    case user = "lucide:user"
    case wandSparkles = "lucide:wand-sparkles"
    case wifi = "lucide:wifi"
    case workflow = "lucide:workflow"
    case x = "lucide:x"

    // Material Symbols Rounded icons
    case bookmark = "Material Symbols Rounded:bookmark"
    case bugReport = "Material Symbols Rounded:bug_report"
    case dockToRight = "Material Symbols Rounded:dock_to_right"
    case extensionIcon = "Material Symbols Rounded:extension"
    case formatListBulleted = "Material Symbols Rounded:format_list_bulleted"
    case localFireDepartment = "Material Symbols Rounded:local_fire_department"
    case science = "Material Symbols Rounded:science"
    case materialSettings = "Material Symbols Rounded:settings"
    case tune = "Material Symbols Rounded:tune"

    // Custom Pencil paths
    case run = "Run"
    case runContinue = "Run — Continue"
    case continueExecution = "Continue"
    case runPause = "Run — Pause"
    case stepDirection = "Step direction"
    case nextStatementPointer = "Next statement pointer"
    case openTabContinuousSurface = "Open tab • continuous explorer surface"

    // Text glyph
    case csharp = "csharp"

    public var catalogKey: String? {
        switch self {
        case .run,
             .runContinue,
             .continueExecution,
             .runPause,
             .stepDirection,
             .nextStatementPointer,
             .openTabContinuousSurface,
             .csharp:
            return nil
        default:
            return rawValue
        }
    }

    public var customPathName: String? {
        switch self {
        case .run:
            return "Run"
        case .runContinue:
            return "Run — Continue"
        case .continueExecution:
            return "Continue"
        case .runPause:
            return "Run — Pause"
        case .stepDirection:
            return "Step direction"
        case .nextStatementPointer:
            return "Next statement pointer"
        case .openTabContinuousSurface:
            return "Open tab • continuous explorer surface"
        default:
            return nil
        }
    }

    public init?(catalogKey: String) {
        guard let match = Self.allCases.first(where: { $0.catalogKey == catalogKey }) else {
            return nil
        }
        self = match
    }

    public init?(customPathName: String) {
        guard let match = Self.allCases.first(where: { $0.customPathName == customPathName }) else {
            return nil
        }
        self = match
    }

    public static var allCatalogIcons: [MinkIconName] {
        allCases.filter { $0.catalogKey != nil }
    }

    public static var allCustomPathIcons: [MinkIconName] {
        allCases.filter { $0.customPathName != nil }
    }
}
