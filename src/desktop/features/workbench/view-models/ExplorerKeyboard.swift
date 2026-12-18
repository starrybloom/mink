import Foundation

/// Keyboard intents handled by the explorer tree (`#13`).
public enum ExplorerKeyboardCommand: Equatable, Sendable {
    case moveUp
    case moveDown
    case collapseOrParent
    case expand
    case activate
    case clearPrefix
    case typeCharacter(Character)
    case refresh
}

/// Outcome of routing an explorer keyboard command. Handled commands can carry
/// a VoiceOver announcement describing the current row and its new state.
public enum ExplorerKeyboardOutcome: Equatable, Sendable {
    case ignored
    case handled(announcement: String?)

    public var isHandled: Bool {
        if case .handled = self { return true }
        return false
    }

    public var announcement: String? {
        if case .handled(let announcement) = self { return announcement }
        return nil
    }
}

/// Pure tree-keyboard rules shared by the sidebar, the view model, and tests.
public enum ExplorerKeyboard {
    /// How long a typeahead prefix remains active without another keystroke.
    public static let prefixResetInterval: TimeInterval = 1.0

    /// Returns the printable character for typeahead selection, ignoring
    /// whitespace and control characters.
    public static func typedCharacter(from characters: String) -> Character? {
        guard let character = characters.first else { return nil }
        guard !character.isWhitespace, !character.isNewline else { return nil }
        guard character.unicodeScalars.allSatisfy({ scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }) else { return nil }
        return character
    }

    /// Depth-first search for a node by identifier.
    public static func node(withID id: String, in nodes: [WorkspaceTreeNode]) -> WorkspaceTreeNode? {
        for node in nodes {
            if node.id == id { return node }
            if let match = ExplorerKeyboard.node(withID: id, in: node.children) { return match }
        }
        return nil
    }

    /// Identifier of the parent row for `nodeID`, or nil for a root row.
    public static func parentNodeID(of nodeID: String, in nodes: [WorkspaceTreeNode]) -> String? {
        for node in nodes {
            if node.children.contains(where: { $0.id == nodeID }) { return node.id }
            if let parent = parentNodeID(of: nodeID, in: node.children) { return parent }
        }
        return nil
    }

    /// First visible row whose name begins with `prefix`, case-insensitively.
    public static func matchingNode(
        forPrefix prefix: String,
        in rows: [WorkspaceTreeNode]
    ) -> WorkspaceTreeNode? {
        let query = prefix.lowercased()
        guard !query.isEmpty else { return nil }
        return rows.first { $0.name.lowercased().hasPrefix(query) }
    }

    /// VoiceOver position text for a row: name, level (1-based), and expansion
    /// state for branches.
    public static func positionAnnouncement(for node: WorkspaceTreeNode) -> String {
        var parts = [node.name, "level \(node.depth + 1)"]
        if node.showsDisclosure {
            parts.append(node.isExpanded ? "expanded" : "collapsed")
        }
        return parts.joined(separator: ", ")
    }
}

extension WorkbenchViewModel {
    /// Routes one explorer keyboard command (`#13`).
    ///
    /// Moving or typing only highlights a row; it never opens a document until
    /// the user explicitly activates a file. `now` allows deterministic tests
    /// of the typeahead reset interval.
    @discardableResult
    public func handleExplorerKeyboard(
        _ command: ExplorerKeyboardCommand,
        now: Date = Date()
    ) -> ExplorerKeyboardOutcome {
        switch command {
        case .moveUp:
            return moveExplorerKeyboardSelection(by: -1)
        case .moveDown:
            return moveExplorerKeyboardSelection(by: 1)
        case .collapseOrParent:
            return collapseOrMoveToParentInExplorer()
        case .expand:
            return expandExplorerKeyboardSelection()
        case .activate:
            return activateExplorerKeyboardSelection()
        case .clearPrefix:
            return clearExplorerKeyboardPrefix()
        case .typeCharacter(let character):
            return appendExplorerKeyboardPrefix(character, now: now)
        case .refresh:
            guard canRefreshExplorer else { return .ignored }
            refreshExplorer()
            return .handled(announcement: nil)
        }
    }

    private func explorerKeyboardRows() -> [WorkspaceTreeNode] {
        visibleTreeNodes(for: explorerMode)
    }

    private func selectedVisibleExplorerNode(
        in rows: [WorkspaceTreeNode]
    ) -> WorkspaceTreeNode? {
        guard let id = selectedNodeId(for: explorerMode) else { return nil }
        return rows.first { $0.id == id }
    }

    private func moveExplorerKeyboardSelection(by step: Int) -> ExplorerKeyboardOutcome {
        let rows = explorerKeyboardRows()
        guard !rows.isEmpty else { return .ignored }
        let currentIndex = rows.firstIndex { $0.id == selectedNodeId(for: explorerMode) }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + step, 0), rows.count - 1)
        } else {
            nextIndex = 0
        }
        let node = rows[nextIndex]
        focusRegion(.sidebar)
        highlightExplorerNode(node.id)
        return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: node))
    }

    private func collapseOrMoveToParentInExplorer() -> ExplorerKeyboardOutcome {
        let mode = explorerMode
        let rows = explorerKeyboardRows()
        guard let node = selectedVisibleExplorerNode(in: rows) else { return .ignored }
        focusRegion(.sidebar)

        if node.isExpanded {
            setNodeExpanded(false, nodeId: node.id, in: mode)
            let resolved = ExplorerKeyboard.node(withID: node.id, in: tree(for: mode)) ?? node
            let current = selectedVisibleExplorerNode(in: explorerKeyboardRows()) ?? resolved
            return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: current))
        }

        guard let parentID = ExplorerKeyboard.parentNodeID(of: node.id, in: tree(for: mode)) else {
            return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: node))
        }
        highlightExplorerNode(parentID)
        let parent = ExplorerKeyboard.node(withID: parentID, in: tree(for: mode))
            ?? rows.first { $0.id == parentID }
        return .handled(
            announcement: parent.map(ExplorerKeyboard.positionAnnouncement(for:))
        )
    }

    private func expandExplorerKeyboardSelection() -> ExplorerKeyboardOutcome {
        let mode = explorerMode
        let rows = explorerKeyboardRows()
        guard let node = selectedVisibleExplorerNode(in: rows) else { return .ignored }
        focusRegion(.sidebar)
        guard node.showsDisclosure, !node.isExpanded else {
            return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: node))
        }
        setNodeExpanded(true, nodeId: node.id, in: mode)
        let resolved = ExplorerKeyboard.node(withID: node.id, in: tree(for: mode)) ?? node
        return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: resolved))
    }

    private func activateExplorerKeyboardSelection() -> ExplorerKeyboardOutcome {
        let mode = explorerMode
        let rows = explorerKeyboardRows()
        guard let id = selectedNodeId(for: mode) ?? rows.first?.id,
              let node = ExplorerKeyboard.node(withID: id, in: tree(for: mode)) else {
            return .ignored
        }
        focusRegion(.sidebar)
        selectNode(id)
        if node.documentId != nil {
            returnFocusToEditor()
            return .handled(announcement: nil)
        }
        toggleNodeExpansion(id, in: mode)
        let resolved = ExplorerKeyboard.node(withID: id, in: tree(for: mode)) ?? node
        return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: resolved))
    }

    private func clearExplorerKeyboardPrefix() -> ExplorerKeyboardOutcome {
        let hadPrefix = !explorerPrefix.isEmpty
        explorerPrefix = ""
        explorerPrefixDate = .distantPast
        return hadPrefix ? .handled(announcement: nil) : .ignored
    }

    private func appendExplorerKeyboardPrefix(
        _ character: Character,
        now: Date
    ) -> ExplorerKeyboardOutcome {
        let rows = explorerKeyboardRows()
        guard !rows.isEmpty else { return .ignored }

        let expired = now.timeIntervalSince(explorerPrefixDate) > ExplorerKeyboard.prefixResetInterval
        let previous = expired ? "" : explorerPrefix
        var candidate = previous + String(character)
        var match = ExplorerKeyboard.matchingNode(forPrefix: candidate, in: rows)
        if match == nil && !previous.isEmpty {
            candidate = String(character)
            match = ExplorerKeyboard.matchingNode(forPrefix: candidate, in: rows)
        }

        explorerPrefix = candidate
        explorerPrefixDate = now

        guard let match else { return .handled(announcement: nil) }
        focusRegion(.sidebar)
        highlightExplorerNode(match.id)
        return .handled(announcement: ExplorerKeyboard.positionAnnouncement(for: match))
    }
}
