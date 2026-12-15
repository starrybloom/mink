import Foundation

/// Identifies every icon in the Mink catalog: the 58 Lucide / Material
/// Symbols Rounded glyphs, the 7 custom toolbar/debugger paths, and the C#
/// text glyph extracted from Pencil.
public enum MinkIconName: String, CaseIterable, Sendable, Hashable {
    // Lucide icons
    case activity = "lucide:activity"
    case blocks = "lucide:blocks"
    case bookOpen = "lucide:book-open"
    case box = "lucide:box"
    case braces = "lucide:braces"
    case check = "lucide:check"
    case chevronDown = "lucide:chevron-down"
    case chevronLeft = "lucide:chevron-left"
    case chevronRight = "lucide:chevron-right"
    case chevronUp = "lucide:chevron-up"
    case chevronsUpDown = "lucide:chevrons-up-down"
    case circleCheck = "lucide:circle-check"
    case circleDot = "lucide:circle-dot"
    case circleEllipsis = "lucide:circle-ellipsis"
    case circleX = "lucide:circle-x"
    case columns2 = "lucide:columns-2"
    case cornerDownLeft = "lucide:corner-down-left"
    case ellipsis = "lucide:ellipsis"
    case fileCode = "lucide:file-code"
    case fileCog = "lucide:file-cog"
    case fileText = "lucide:file-text"
    case files = "lucide:files"
    case flaskConical = "lucide:flask-conical"
    case foldVertical = "lucide:fold-vertical"
    case folder = "lucide:folder"
    case folderCode = "lucide:folder-code"
    case folderCog = "lucide:folder-cog"
    case folderOpen = "lucide:folder-open"
    case gitBranch = "lucide:git-branch"
    case gitPullRequest = "lucide:git-pull-request"
    case github = "lucide:github"
    case hammer = "lucide:hammer"
    case history = "lucide:history"
    case laptop = "lucide:laptop"
    case layers = "lucide:layers"
    case listFilter = "lucide:list-filter"
    case network = "lucide:network"
    case package = "lucide:package"
    case pause = "lucide:pause"
    case pin = "lucide:pin"
    case plus = "lucide:plus"
    case scale = "lucide:scale"
    case search = "lucide:search"
    case settings = "lucide:settings"
    case slidersHorizontal = "lucide:sliders-horizontal"
    case trash2 = "lucide:trash-2"
    case triangleAlert = "lucide:triangle-alert"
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
