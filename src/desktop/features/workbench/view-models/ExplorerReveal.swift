import Foundation

/// Notification posted after `WorkbenchViewModel.revealActiveDocument()`
/// selects an explorer row. The sidebar observes it so it can scroll the exact
/// visible row into view even when the selected node identifier did not change.
public enum ExplorerRevealNotification {
    public static let didRevealNode = Notification.Name("MinkWorkbenchExplorerDidRevealNode")
    public static let nodeIDKey = "nodeID"
    public static let modeKey = "mode"
}

private struct ExplorerRevealMatch: Equatable, Sendable {
    let nodeID: String
    let ancestorIDs: [String]
}

private struct ExplorerRevealBranchCandidate {
    let nodeID: String
    let priority: Int
    let specificity: Int
    let order: Int
}

private enum ExplorerRevealPath {
    static func canonical(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    static func variants(_ path: String) -> Set<String> {
        let expanded = (path as NSString).expandingTildeInPath
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        return [standardized, canonical(standardized)]
    }

    static func isInside(_ path: String, directory: String) -> Bool {
        let file = canonical(path)
        let folder = canonical(directory)
        if file == folder { return true }
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return file.hasPrefix(prefix)
    }
}

@MainActor
private enum ExplorerRevealTaskRegistry {
    private static var entries: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] = [:]

    static func cancel(for model: WorkbenchViewModel) {
        entries.removeValue(forKey: ObjectIdentifier(model))?.task.cancel()
    }

    static func store(_ task: Task<Void, Never>, token: UUID, for model: WorkbenchViewModel) {
        entries[ObjectIdentifier(model)] = (token, task)
    }

    static func finish(key: ObjectIdentifier, token: UUID) {
        guard entries[key]?.token == token else { return }
        entries.removeValue(forKey: key)
    }
}

extension WorkbenchViewModel {
    /// Selects the active document's row in the current explorer view without
    /// opening another copy or changing the active tab.
    ///
    /// Synchronous when the matching row is already loaded. Lazy folders and
    /// project groups are expanded in a task; use
    /// `revealActiveDocumentAndWait()` when the caller needs to await lazy
    /// branch completion.
    public func revealActiveDocument() {
        guard let document = activeDocument else { return }
        let mode = explorerMode

        if let match = explorerRevealMatch(for: document, in: mode),
           applyExplorerReveal(match, in: mode) {
            return
        }

        guard let targetPath = explorerRevealLocationPath(for: document) else { return }
        ExplorerRevealTaskRegistry.cancel(for: self)
        let key = ObjectIdentifier(self)
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            defer { ExplorerRevealTaskRegistry.finish(key: key, token: token) }
            guard let self else { return }
            _ = await self.resolveAndRevealExplorerDocument(
                document: document,
                targetPath: targetPath,
                mode: mode
            )
        }
        ExplorerRevealTaskRegistry.store(task, token: token, for: self)
    }

    /// Awaits the same resolution as `revealActiveDocument()`, including any
    /// lazy explorer branch loads.
    @discardableResult
    public func revealActiveDocumentAndWait() async -> Bool {
        guard let document = activeDocument else { return false }
        let mode = explorerMode
        ExplorerRevealTaskRegistry.cancel(for: self)

        if let match = explorerRevealMatch(for: document, in: mode),
           applyExplorerReveal(match, in: mode) {
            return true
        }

        guard let targetPath = explorerRevealLocationPath(for: document) else { return false }
        return await resolveAndRevealExplorerDocument(
            document: document,
            targetPath: targetPath,
            mode: mode
        )
    }

    // MARK: - Resolution

    private func resolveAndRevealExplorerDocument(
        document: WorkbenchDocument,
        targetPath: String,
        mode: WorkspaceExplorerMode
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if explorerMode == mode, activeDocumentId == document.id,
           let match = explorerRevealMatch(for: document, in: mode),
           applyExplorerReveal(match, in: mode) {
            return true
        }

        var attempted = Set<String>()
        while !Task.isCancelled {
            guard explorerMode == mode, activeDocumentId == document.id else { return false }
            let candidates = explorerRevealBranchCandidates(
                targetPath: targetPath,
                mode: mode,
                attempted: attempted
            )
            guard let candidate = candidates.first else { break }
            attempted.insert(candidate.nodeID)

            guard let branch = ExplorerKeyboard.node(withID: candidate.nodeID, in: tree(for: mode)) else { continue }
            await loadForReveal(branch, mode: mode)
            guard !Task.isCancelled else { return false }

            if explorerMode == mode, activeDocumentId == document.id,
               let match = explorerRevealMatch(for: document, in: mode),
               applyExplorerReveal(match, in: mode) {
                return true
            }
        }
        return false
    }

    private func explorerRevealMatch(
        for document: WorkbenchDocument,
        in mode: WorkspaceExplorerMode
    ) -> ExplorerRevealMatch? {
        let documentPath = explorerRevealLocationPath(for: document)
        let documentPathVariants: Set<String> = documentPath
            .map { ExplorerRevealPath.variants($0) } ?? []
        let contextTitles = Self.explorerRevealContextTitles(for: document)
        var bestScore = Int.min
        var bestMatch: ExplorerRevealMatch?

        func evaluate(
            _ node: WorkspaceTreeNode,
            ancestorIDs: [String],
            ancestorNames: Set<String>
        ) {
            guard let nodeDocumentID = node.documentId else { return }

            if document.fileURL != nil, node.name != document.fileName,
               !nodeDocumentID.hasSuffix("/" + document.fileName) { return }
            let rawMatch = document.fileURL == nil && nodeDocumentID == document.id
            let pathMatch: Bool = {
                guard !documentPathVariants.isEmpty,
                      let nodePath = explorerRevealLocationPath(for: node) else {
                    return false
                }
                return !documentPathVariants.isDisjoint(
                    with: ExplorerRevealPath.variants(nodePath)
                )
            }()
            let contextMatches = contextTitles.reduce(0) { count, title in
                count + (ancestorNames.contains(title) ? 1 : 0)
            }

            let score: Int
            if rawMatch || pathMatch {
                score = 1_000_000 + contextMatches * 100 + (rawMatch ? 2 : 0) + (pathMatch ? 1 : 0)
            } else {
                let isBasenameOnly = !nodeDocumentID.contains("/")
                    && !nodeDocumentID.contains("\\")
                    && !nodeDocumentID.hasPrefix("file.")
                    && !nodeDocumentID.hasPrefix("standalone.")
                guard document.fileURL == nil, isBasenameOnly,
                      node.name == document.fileName,
                      !contextTitles.isEmpty,
                      contextMatches == contextTitles.count else {
                    return
                }
                score = contextMatches * 100
            }

            if score > bestScore {
                bestScore = score
                bestMatch = ExplorerRevealMatch(
                    nodeID: node.id,
                    ancestorIDs: ancestorIDs
                )
            }
        }

        func walk(
            _ nodes: [WorkspaceTreeNode],
            ancestorIDs: [String],
            ancestorNames: Set<String>
        ) {
            for node in nodes {
                evaluate(node, ancestorIDs: ancestorIDs, ancestorNames: ancestorNames)
                guard !node.children.isEmpty else { continue }
                var childAncestorNames = ancestorNames
                childAncestorNames.insert(node.name.lowercased())
                walk(
                    node.children,
                    ancestorIDs: ancestorIDs + [node.id],
                    ancestorNames: childAncestorNames
                )
            }
        }

        walk(tree(for: mode), ancestorIDs: [], ancestorNames: [])
        return bestMatch
    }

    private static func explorerRevealContextTitles(
        for document: WorkbenchDocument
    ) -> [String] {
        var seen = Set<String>()
        var titles: [String] = []
        for segment in document.breadcrumbs
        where segment.icon == .project || segment.icon == .folder {
            let title = segment.title
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !title.isEmpty, seen.insert(title).inserted else { continue }
            titles.append(title)
        }
        return titles
    }

    // MARK: - Location identity

    private func explorerRevealLocationPath(for document: WorkbenchDocument) -> String? {
        if let fileURL = document.fileURL {
            return ExplorerRevealPath.canonical(fileURL.path)
        }
        return explorerRevealLocationPath(forIdentifier: document.id)
    }

    private func explorerRevealLocationPath(for node: WorkspaceTreeNode) -> String? {
        guard let documentID = node.documentId else { return nil }
        return explorerRevealLocationPath(forIdentifier: documentID)
    }

    private func explorerRevealLocationPath(forIdentifier raw: String) -> String? {
        if raw.hasPrefix("/") {
            return ExplorerRevealPath.canonical(raw)
        }
        if raw.hasPrefix("standalone.") {
            let path = String(raw.dropFirst("standalone.".count))
            if path.hasPrefix("/") {
                return ExplorerRevealPath.canonical(path)
            }
        }
        if let root = explorerRevealWorkspaceDirectory {
            if raw.hasPrefix("file.") {
                let relative = String(raw.dropFirst("file.".count))
                if !relative.isEmpty {
                    return ExplorerRevealPath.canonical(root + "/" + relative)
                }
            } else if !raw.hasPrefix("untitled."), raw.contains("/") {
                return ExplorerRevealPath.canonical(root + "/" + raw)
            }
        }
        return nil
    }

    private var explorerRevealWorkspaceDirectory: String? {
        let raw = workspaceLocationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let path = url.path
        guard path.hasPrefix("/") else { return nil }
        if Self.explorerRevealFileExtensions.contains(url.pathExtension.lowercased()) {
            return url.deletingLastPathComponent().path
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
           !isDirectory.boolValue {
            return url.deletingLastPathComponent().path
        }
        return path
    }

    private static let explorerRevealFileExtensions: Set<String> = [
        "sln", "slnx", "csproj", "fsproj", "vbproj", "proj",
    ]

    // MARK: - Lazy branch expansion

    private func explorerRevealBranchCandidates(
        targetPath: String,
        mode: WorkspaceExplorerMode,
        attempted: Set<String>
    ) -> [ExplorerRevealBranchCandidate] {
        guard canRefreshExplorer else { return [] }
        let workspaceDirectory = explorerRevealWorkspaceDirectory
        let insideWorkspace = workspaceDirectory.map {
            ExplorerRevealPath.isInside(targetPath, directory: $0)
        } ?? false
        let canExpandProjectFallback = workspaceDirectory == nil || insideWorkspace
        var candidates: [ExplorerRevealBranchCandidate] = []
        var order = 0

        func walk(_ nodes: [WorkspaceTreeNode]) {
            for node in nodes {
                let currentOrder = order
                order += 1
                if let branchURL = node.branchURL,
                   node.children.isEmpty,
                   !attempted.contains(node.id),
                   node.badge != "Unavailable" {
                    if Self.explorerRevealIsProjectBranch(node) {
                        let directory = branchURL.deletingLastPathComponent().path
                        if ExplorerRevealPath.isInside(targetPath, directory: directory) {
                            let specificity = ExplorerRevealPath.canonical(directory)
                                .split(separator: "/").count
                            candidates.append(ExplorerRevealBranchCandidate(
                                nodeID: node.id,
                                priority: 0,
                                specificity: specificity,
                                order: currentOrder
                            ))
                        } else if canExpandProjectFallback {
                            // Shared items can live outside the project directory;
                            // expand remaining project groups after directory
                            // ancestors if needed.
                            candidates.append(ExplorerRevealBranchCandidate(
                                nodeID: node.id,
                                priority: 1,
                                specificity: 0,
                                order: currentOrder
                            ))
                        }
                    } else if ExplorerRevealPath.isInside(targetPath, directory: branchURL.path) {
                        let specificity = ExplorerRevealPath.canonical(branchURL.path)
                            .split(separator: "/").count
                        candidates.append(ExplorerRevealBranchCandidate(
                            nodeID: node.id,
                            priority: 0,
                            specificity: specificity,
                            order: currentOrder
                        ))
                    }
                }
                if !node.children.isEmpty {
                    walk(node.children)
                }
            }
        }

        walk(tree(for: mode))
        return candidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            if lhs.specificity != rhs.specificity { return lhs.specificity > rhs.specificity }
            return lhs.order < rhs.order
        }
    }

    private static func explorerRevealIsProjectBranch(_ node: WorkspaceTreeNode) -> Bool {
        if node.iconKind == .project { return true }
        guard let ext = node.branchURL?.pathExtension.lowercased() else { return false }
        return explorerRevealFileExtensions.contains(ext)
    }

    // MARK: - Selection and visibility

    private func applyExplorerReveal(
        _ match: ExplorerRevealMatch,
        in mode: WorkspaceExplorerMode
    ) -> Bool {
        guard explorerMode == mode,
              ExplorerKeyboard.node(withID: match.nodeID, in: tree(for: mode)) != nil else {
            return false
        }

        for ancestorID in match.ancestorIDs {
            guard let ancestor = ExplorerKeyboard.node(
                withID: ancestorID,
                in: tree(for: mode)
            ) else { continue }
            if !ancestor.isExpanded {
                setNodeExpanded(true, nodeId: ancestorID, in: mode)
            }
        }

        if !fileFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let visibleIDs = Set(visibleTreeNodes(for: mode).map(\.id))
            if !visibleIDs.contains(match.nodeID) {
                fileFilter = ""
            }
        }

        highlightExplorerNode(match.nodeID)
        focusRegion(.sidebar)
        selectedLeftRailTab = .explorer
        isSidebarVisible = true

        NotificationCenter.default.post(
            name: ExplorerRevealNotification.didRevealNode,
            object: self,
            userInfo: [
                ExplorerRevealNotification.nodeIDKey: match.nodeID,
                ExplorerRevealNotification.modeKey: mode.rawValue,
            ]
        )
        return true
    }
}
