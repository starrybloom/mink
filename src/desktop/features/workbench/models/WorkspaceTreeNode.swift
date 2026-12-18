import Foundation

/// The glyph rendered beside a workspace tree node.
public enum WorkspaceTreeIconKind: String, Sendable, Hashable {
    case solution
    case project
    case dependencies
    case folder
    case folderOpen
    case folderCode
    case folderCog
    case fileCode
    case fileText
    case fileCog
    case braces
    case gitBranch
    case csharp
    case github
    case workflow
    case flask
    case sliders
    case scale
    case bookOpen
}

/// Semantic icon color role for a workspace tree node.
public enum WorkspaceTreeTint: String, Sendable, Hashable {
    case solution
    case solutionAccent
    case project
    case csharp
    case json
    case git
    case config
    case tests
    case readme
}

/// A single row in the Solution Explorer or File Explorer tree.
public struct WorkspaceTreeNode: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public var name: String
    public var iconKind: WorkspaceTreeIconKind
    public var tint: WorkspaceTreeTint
    public var badge: String?
    public var depth: Int
    public var isExpanded: Bool
    public var children: [WorkspaceTreeNode]
    public var documentId: String?
    public var isBold: Bool

    public init(
        id: String,
        name: String,
        iconKind: WorkspaceTreeIconKind,
        tint: WorkspaceTreeTint = .project,
        badge: String? = nil,
        depth: Int = 0,
        isExpanded: Bool = false,
        isBold: Bool = false,
        children: [WorkspaceTreeNode] = [],
        documentId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.iconKind = iconKind
        self.tint = tint
        self.badge = badge
        self.depth = depth
        self.isExpanded = isExpanded
        self.children = children
        self.documentId = documentId
        self.isBold = isBold
    }

    public var branchURL: URL?
    public var isExpandable: Bool { branchURL != nil || !children.isEmpty }

    /// Whether the row shows a disclosure chevron. Collapsed folders can show
    /// a chevron before their children have been lazily loaded.
    public var showsDisclosure: Bool {
        if isExpandable { return true }
        if documentId != nil || badge == "Unavailable" { return false }
        switch iconKind {
        case .solution, .project, .dependencies, .folder, .folderOpen,
             .folderCode, .folderCog, .flask, .github, .workflow:
            return true
        case .fileCode, .fileText, .fileCog, .braces, .gitBranch, .csharp,
             .sliders, .scale, .bookOpen:
            return false
        }
    }

    /// Returns a copy of the tree with updated expansion state for `nodeId`.
    public func updatingExpansion(nodeId: String, isExpanded: Bool) -> WorkspaceTreeNode {
        var copy = self
        if copy.id == nodeId {
            copy.isExpanded = isExpanded
            return copy
        }
        copy.children = copy.children.map {
            $0.updatingExpansion(nodeId: nodeId, isExpanded: isExpanded)
        }
        return copy
    }

    /// Returns a copy of the tree with the `isExpanded` flags normalized from `depth`.
    public func normalizedDepth(_ depth: Int = 0) -> WorkspaceTreeNode {
        var copy = self
        copy.depth = depth
        copy.children = copy.children.map { $0.normalizedDepth(depth + 1) }
        return copy
    }
}
