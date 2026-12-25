import Foundation
import MinkDesignSystem
import Observation

public extension Notification.Name {
    /// Opens Settings directly on Extensions. Posted by notification links such
    /// as the local-only language status explanation (#61).
    static let minkShowExtensions = Notification.Name("MinkShowExtensions")

    /// Requests a Roslyn language server restart from the Extensions screen.
    static let minkRestartRoslyn = Notification.Name("MinkRestartRoslyn")

    /// Opens Settings directly on Testing (#109).
    static let minkShowTestingSettings = Notification.Name("MinkShowTestingSettings")

    /// Opens Settings directly on C# & .NET.
    static let minkShowDotnetSettings = Notification.Name("MinkShowDotnetSettings")

    /// Opens Settings directly on Debugger (#116).
    static let minkShowDebuggerSettings = Notification.Name("MinkShowDebuggerSettings")
}

public enum SettingsCategoryGroup: String, CaseIterable, Sendable {
    case application = "Application"
    case development = "Development"
    case modules = "Modules"

    public var categories: [SettingsCategory] {
        SettingsCategory.allCases.filter { $0.group == self }
    }
}

/// Every category in the Settings sidebar, in Pencil order.
public enum SettingsCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case appearance
    case keyBindings
    case notifications
    case editor
    case csharpDotNet
    case buildAndRun
    case debugger
    case testing
    case versionControl
    case terminal
    case workspaceTrust
    case nuget
    case extensions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .keyBindings: return "Key Bindings"
        case .notifications: return "Notifications"
        case .editor: return "Editor"
        case .csharpDotNet: return "C# & .NET"
        case .buildAndRun: return "Build & Run"
        case .debugger: return "Debugger"
        case .testing: return "Testing"
        case .versionControl: return "Version Control"
        case .terminal: return "Terminal"
        case .workspaceTrust: return "Workspace Trust"
        case .nuget: return "NuGet"
        case .extensions: return "Extensions"
        }
    }

    public var group: SettingsCategoryGroup {
        switch self {
        case .general, .appearance, .keyBindings, .notifications:
            return .application
        case .editor, .csharpDotNet, .buildAndRun, .debugger, .testing, .versionControl, .terminal, .workspaceTrust:
            return .development
        case .nuget, .extensions:
            return .modules
        }
    }

    public var icon: MinkIconName {
        switch self {
        case .general: return .settings
        case .appearance: return .palette
        case .keyBindings: return .keyboard
        case .notifications: return .bell
        case .editor: return .squareCode
        case .csharpDotNet: return .braces
        case .buildAndRun: return .hammer
        case .debugger: return .bug
        case .testing: return .flaskConical
        case .versionControl: return .gitBranch
        case .terminal: return .terminal
        case .workspaceTrust: return .shieldCheck
        case .nuget: return .package
        case .extensions: return .blocks
        }
    }

    var footerScopeText: String {
        switch self {
        case .extensions:
            return "Extension settings apply to all Mink windows and workspaces."
        case .editor, .testing, .debugger:
            return "User settings apply to all solutions unless overridden."
        default:
            return "Settings apply to all Mink windows."
        }
    }

    var footerActionTitle: String? {
        switch self {
        case .extensions:
            return "Reset Plugin Defaults…"
        case .editor:
            return "Reset Editor Defaults…"
        case .testing:
            return "Reset Testing Defaults…"
        case .debugger:
            return "Reset Debugger Defaults…"
        default:
            return nil
        }
    }
}

/// Selection state shared between the settings window controller and the
/// SwiftUI settings shell so a `MinkShowExtensions` notification can jump to
/// Extensions even while the window is already visible.
@MainActor
@Observable
public final class SettingsNavigationModel {
    public var selectedCategory: SettingsCategory

    public init(selectedCategory: SettingsCategory = .editor) {
        self.selectedCategory = selectedCategory
    }

    public func select(_ category: SettingsCategory) {
        guard selectedCategory != category else { return }
        selectedCategory = category
    }

    public func showExtensions() {
        select(.extensions)
    }

    public func showTesting() {
        select(.testing)
    }

    public func showCSharpDotNet() {
        select(.csharpDotNet)
    }

    public func showDebugger() {
        select(.debugger)
    }
}
