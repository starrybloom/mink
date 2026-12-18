import Foundation
import MinkFeatures

/// Confirmed stage of a workspace or document opening operation (`#805`).
public enum WorkspaceOpeningStage: String, Sendable, Equatable, Hashable {
    case checkingAccess
    case readingWorkspaceDescription
    case readingDirectory
    case loadingDocument
    case preparing
    case committing

    /// Human-readable stage label for the progress surface. The view layer may
    /// render this alongside indeterminate progress when no reliable total is
    /// known.
    public var displayName: String {
        switch self {
        case .checkingAccess:
            return "Checking access"
        case .readingWorkspaceDescription:
            return "Reading workspace description"
        case .readingDirectory:
            return "Reading project files"
        case .loadingDocument:
            return "Loading document"
        case .preparing:
            return "Preparing workspace"
        case .committing:
            return "Opening workspace"
        }
    }
}

/// A failure produced while preparing a location off the main actor (`#807`).
public enum WorkspaceOpeningError: Error, Equatable, Sendable {
    case missing
    case volumeOffline
    case permissionDenied
    /// The path exists and is accessible, but its workspace description could
    /// not be read. `detail` holds diagnostic detail kept secondary to the
    /// primary recovery message.
    case unreadable(detail: String?)
    case cancelled

    public var failureReason: DesktopShellState.WorkspaceOpenFailure.FailureReason {
        switch self {
        case .missing:
            return .missing
        case .volumeOffline:
            return .volumeOffline
        case .permissionDenied:
            return .permissionDenied
        case .unreadable:
            return .unreadable
        case .cancelled:
            return .missing
        }
    }
}

/// Lazy source for a file in a workspace tree. Contents are only read and
/// tokenized when the document is actually opened.
public struct WorkspaceDocumentSource: Sendable, Equatable {
    public let url: URL
    public let documentID: String
    public let workspaceTitle: String
    public let folderPath: [String]
    public let iconKind: WorkspaceTreeIconKind

    public init(
        url: URL,
        documentID: String,
        workspaceTitle: String,
        folderPath: [String],
        iconKind: WorkspaceTreeIconKind
    ) {
        self.url = url
        self.documentID = documentID
        self.workspaceTitle = workspaceTitle
        self.folderPath = folderPath
        self.iconKind = iconKind
    }
}

/// Fully prepared workspace metadata returned by a background loader. No
/// source file contents are tokenized eagerly; each file remains a lazy
/// `WorkspaceDocumentSource`.
public struct WorkspaceLoadPayload: Sendable, Equatable {
    public let title: String
    public let branchName: String
    public let targetName: String
    public let destinationName: String
    /// Full filesystem location of the chosen workspace boundary (the picked
    /// folder itself for folder workspaces), kept distinct from `title` so the
    /// shell can show both the name and where it lives (`#2`).
    public let locationPath: String
    public let solutionTree: [WorkspaceTreeNode]
    public let fileTree: [WorkspaceTreeNode]
    public let documentSources: [String: WorkspaceDocumentSource]
    /// Only populated when a reliable total is actually discovered. `nil`
    /// keeps progress indeterminate rather than fabricating a count (`#805`).
    public let totalProjects: Int?

    public init(
        title: String,
        branchName: String = "",
        targetName: String = "",
        destinationName: String = "",
        solutionTree: [WorkspaceTreeNode],
        fileTree: [WorkspaceTreeNode],
        documentSources: [String: WorkspaceDocumentSource] = [:],
        totalProjects: Int? = nil,
        locationPath: String = ""
    ) {
        self.title = title
        self.branchName = branchName
        self.targetName = targetName
        self.destinationName = destinationName
        self.locationPath = locationPath
        self.solutionTree = solutionTree
        self.fileTree = fileTree
        self.documentSources = documentSources
        self.totalProjects = totalProjects
    }
}

public typealias WorkspaceOpeningProgressHandler =
    @MainActor @Sendable (WorkspaceOpeningStage) -> Void

/// Injectable asynchronous I/O boundary for opening workspaces and standalone
/// documents off the main actor. Tests provide controlled implementations to
/// hold an operation open, cancel it, or fail with a chosen reason.
public protocol WorkspaceContentLoading: Sendable {
    func loadWorkspace(
        at url: URL,
        kind: RecentWorkspace.Kind?,
        progress: @escaping WorkspaceOpeningProgressHandler
    ) async throws -> WorkspaceLoadPayload

    func loadStandaloneDocument(
        at url: URL,
        id: String,
        progress: @escaping WorkspaceOpeningProgressHandler
    ) async throws -> WorkbenchDocument
}

/// Default live loader backed by the filesystem. Directory enumeration,
/// branch resolution, file reading, and standalone tokenization run in a
/// nonisolated async function so cancellation reaches the enumeration loop.
public struct FileSystemWorkspaceLoader: WorkspaceContentLoading {
    public static let maximumDirectoryEntries = 200
    public static let maximumDirectoryDepth = 3
    public static let maximumDocumentByteCount = 256 * 1024
    public static let skippedEntryNames: Set<String> = [
        ".git",
        ".build",
        "bin",
        "obj",
        "node_modules",
        ".DS_Store",
    ]
    public static let allowedDotfiles: Set<String> = [
        ".gitignore",
        ".editorconfig",
    ]

    public init() {}

    public func loadWorkspace(
        at url: URL,
        kind: RecentWorkspace.Kind?,
        progress: @escaping WorkspaceOpeningProgressHandler
    ) async throws -> WorkspaceLoadPayload {
        try Task.checkCancellation()
        await progress(.readingWorkspaceDescription)
        try Task.checkCancellation()
        await progress(.readingDirectory)
        let payload = try Self.loadWorkspaceSync(
            at: url,
            kind: kind,
            failOnUnreadableRoot: true
        )
        try Task.checkCancellation()
        await progress(.preparing)
        return payload
    }

    public func loadStandaloneDocument(
        at url: URL,
        id: String,
        progress: @escaping WorkspaceOpeningProgressHandler
    ) async throws -> WorkbenchDocument {
        try Task.checkCancellation()
        await progress(.loadingDocument)
        let document = try Self.loadDocumentSync(
            at: url,
            id: id,
            workspaceTitle: url.deletingLastPathComponent().lastPathComponent,
            folderPath: [],
            iconKind: Self.fileIconKind(for: url),
            failOnReadError: true
        )
        try Task.checkCancellation()
        await progress(.preparing)
        return document
    }

    // MARK: - Synchronous filesystem work (always invoked off the main actor
    // by the async methods above, or reused by deterministic fixtures).

    public static func loadWorkspaceSync(
        at url: URL,
        kind: RecentWorkspace.Kind?,
        failOnUnreadableRoot: Bool = false
    ) throws -> WorkspaceLoadPayload {
        var isDirectoryFlag: ObjCBool = false
        let existsOnDisk = FileManager.default.fileExists(
            atPath: url.path,
            isDirectory: &isDirectoryFlag
        )
        let isDirectory = (existsOnDisk && isDirectoryFlag.boolValue)
            || (!existsOnDisk && url.hasDirectoryPath)

        if failOnUnreadableRoot {
            guard existsOnDisk else { throw WorkspaceOpeningError.missing }
            if let kind, (kind == .folder) != isDirectory {
                throw WorkspaceOpeningError.unreadable(detail: "The location is no longer a \(kind.displayName.lowercased()).")
            }
        }

        let resolvedKind: RecentWorkspace.Kind
        if isDirectory {
            resolvedKind = .folder
        } else if let kind {
            resolvedKind = kind
        } else if let inferred = WorkspacePickerValidator.resolvedKind(for: url) {
            resolvedKind = inferred
        } else {
            resolvedKind = .folder
        }

        let title = workspaceTitle(for: url, kind: resolvedKind)
        let enumerationRoot: URL?
        if existsOnDisk {
            enumerationRoot = isDirectoryFlag.boolValue
                ? url
                : url.deletingLastPathComponent()
        } else {
            enumerationRoot = nil
        }

        let branch = enumerationRoot.map { gitBranch(startingAt: $0) } ?? ""
        let rootIconKind: WorkspaceTreeIconKind
        let rootTint: WorkspaceTreeTint
        switch resolvedKind {
        case .solution:
            rootIconKind = .solution
            rootTint = .solution
        case .project:
            rootIconKind = .project
            rootTint = .project
        case .folder:
            rootIconKind = isDirectory ? .folderOpen : .folder
            rootTint = .project
        }

        var documentSources: [String: WorkspaceDocumentSource] = [:]
        var children: [WorkspaceTreeNode] = []

        if let enumerationRoot {
            var remainingEntries = maximumDirectoryEntries
            do {
                children = try enumerateDirectory(
                    at: enumerationRoot,
                    workspaceTitle: title,
                    folderPath: [],
                    depth: 1,
                    remainingEntries: &remainingEntries,
                    documentSources: &documentSources,
                    isRoot: true,
                    failOnUnreadable: failOnUnreadableRoot
                )
            } catch let error as WorkspaceOpeningError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if failOnUnreadableRoot {
                    throw WorkspaceOpeningError.unreadable(detail: error.localizedDescription)
                }
            }
        }
        try Task.checkCancellation()

        let root = WorkspaceTreeNode(
            id: "workspace.root",
            name: title,
            iconKind: rootIconKind,
            tint: rootTint,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: children
        )
        let tree = [root]
        return WorkspaceLoadPayload(
            title: title,
            branchName: branch,
            solutionTree: tree,
            fileTree: tree,
            documentSources: documentSources,
            totalProjects: nil,
            locationPath: url.standardizedFileURL.path
        )
    }

    private static func enumerateDirectory(
        at directoryURL: URL,
        workspaceTitle: String,
        folderPath: [String],
        depth: Int,
        remainingEntries: inout Int,
        documentSources: inout [String: WorkspaceDocumentSource],
        isRoot: Bool,
        failOnUnreadable: Bool
    ) throws -> [WorkspaceTreeNode] {
        try Task.checkCancellation()
        guard depth <= maximumDirectoryDepth, remainingEntries > 0 else { return [] }

        let entries: [DirectoryEntry]
        do {
            entries = try directoryEntriesThrowing(at: directoryURL, limit: remainingEntries)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if failOnUnreadable && isRoot {
                throw WorkspaceOpeningError.unreadable(detail: error.localizedDescription)
            }
            // An unreadable nested folder should not make the whole workspace
            // unusable; keep the folder row and skip its body.
            entries = []
        }
        guard !entries.isEmpty else { return [] }
        remainingEntries -= entries.count
        try Task.checkCancellation()

        var nodes: [WorkspaceTreeNode] = []
        nodes.reserveCapacity(entries.count)

        for entry in entries {
            try Task.checkCancellation()
            let name = entry.url.lastPathComponent
            let relativeComponents = folderPath + [name]
            let relativePath = relativeComponents.joined(separator: "/")
            let identifier = "file.\(relativePath)"

            if entry.isDirectory {
                var nestedChildren: [WorkspaceTreeNode] = []
                if !entry.isSymbolicLink && depth < maximumDirectoryDepth && remainingEntries > 0 {
                    do {
                        nestedChildren = try enumerateDirectory(
                            at: entry.url,
                            workspaceTitle: workspaceTitle,
                            folderPath: relativeComponents,
                            depth: depth + 1,
                            remainingEntries: &remainingEntries,
                            documentSources: &documentSources,
                            isRoot: false,
                            failOnUnreadable: failOnUnreadable
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        nestedChildren = []
                    }
                }
                nodes.append(
                    WorkspaceTreeNode(
                        id: identifier,
                        name: name,
                        iconKind: .folder,
                        tint: .project,
                        depth: depth,
                        children: nestedChildren
                    )
                )
            } else {
                let iconKind = fileIconKind(for: entry.url)
                let tint = fileTint(for: entry.url)
                let documentID = identifier
                documentSources[documentID] = WorkspaceDocumentSource(
                    url: entry.url,
                    documentID: documentID,
                    workspaceTitle: workspaceTitle,
                    folderPath: folderPath,
                    iconKind: iconKind
                )
                nodes.append(
                    WorkspaceTreeNode(
                        id: identifier,
                        name: name,
                        iconKind: iconKind,
                        tint: tint,
                        depth: depth,
                        documentId: documentID
                    )
                )
            }
        }

        return nodes
    }

    private struct DirectoryEntry {
        let url: URL
        let isDirectory: Bool
        let isSymbolicLink: Bool
    }

    private static func directoryEntriesThrowing(
        at url: URL,
        limit: Int
    ) throws -> [DirectoryEntry] {
        guard limit > 0 else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let rawEntries = try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: []
        )
        try Task.checkCancellation()

        let filtered: [DirectoryEntry] = rawEntries.compactMap { entryURL in
            let name = entryURL.lastPathComponent
            if skippedEntryNames.contains(name) {
                return nil
            }
            if name.hasPrefix("."), !allowedDotfiles.contains(name) {
                return nil
            }
            let values = try? entryURL.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? WorkspacePickerValidator.isDirectory(entryURL)
            let isSymbolicLink = values?.isSymbolicLink ?? false
            return DirectoryEntry(
                url: entryURL,
                isDirectory: isDirectory,
                isSymbolicLink: isSymbolicLink
            )
        }

        let sorted = filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let comparison = lhs.url.lastPathComponent.localizedCaseInsensitiveCompare(
                rhs.url.lastPathComponent
            )
            if comparison == .orderedSame {
                return lhs.url.lastPathComponent < rhs.url.lastPathComponent
            }
            return comparison == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }

    /// Builds a metadata-only document placeholder used while a standalone
    /// file is loading, avoiding an empty editor flash on launch (`#804`).
    public static func makePlaceholderDocument(
        at url: URL,
        id: String
    ) -> WorkbenchDocument {
        let iconKind = fileIconKind(for: url)
        return WorkbenchDocument(
            id: id,
            fileName: url.lastPathComponent,
            iconKind: iconKind,
            breadcrumbs: makeBreadcrumbs(
                documentID: id,
                workspaceTitle: url.deletingLastPathComponent().lastPathComponent,
                folderPath: [],
                fileName: url.lastPathComponent,
                fileURL: url
            ),
            codeLines: [],
            lineEnding: "LF",
            language: language(for: url),
            sdkLabel: sdkLabel(for: url)
        )
    }

    public static func loadDocumentSync(
        at url: URL,
        id: String,
        workspaceTitle: String,
        folderPath: [String],
        iconKind: WorkspaceTreeIconKind,
        failOnReadError: Bool = false
    ) throws -> WorkbenchDocument {
        let fileName = url.lastPathComponent
        let breadcrumbs = makeBreadcrumbs(
            documentID: id,
            workspaceTitle: workspaceTitle,
            folderPath: folderPath,
            fileName: fileName,
            fileURL: url
        )

        var codeLines: [CodeLine] = []
        var lineEnding = "LF"
        var encoding = "UTF-8"

        let resourceValues = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let isRegularFile = resourceValues?.isRegularFile ?? false
        let fileSize = resourceValues?.fileSize ?? (maximumDocumentByteCount + 1)

        if isRegularFile, fileSize <= maximumDocumentByteCount {
            var data = Data()
            do {
                data = try Data(contentsOf: url)
            } catch {
                if failOnReadError {
                    throw WorkspaceOpeningError.unreadable(detail: error.localizedDescription)
                }
            }
            if data.count <= maximumDocumentByteCount {
                let decoded = Self.decodeDocumentData(data)
                encoding = decoded.encoding
                if let text = decoded.text {
                    lineEnding = Self.detectLineEnding(in: text)
                    codeLines = SourceSyntaxTokenizer.tokenize(
                        text: text,
                        fileExtension: url.pathExtension
                    )
                }
            }
        }

        return WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: iconKind,
            breadcrumbs: breadcrumbs,
            codeLines: codeLines,
            encoding: encoding,
            lineEnding: lineEnding,
            language: language(for: url),
            sdkLabel: sdkLabel(for: url)
        )
    }

    /// Decodes document bytes without assuming a specific encoding and reports
    /// the encoding actually used so Properties and the status strip describe
    /// the real file.
    private static func decodeDocumentData(_ data: Data) -> (text: String?, encoding: String) {
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            let body = Data(data.dropFirst(3))
            if body.contains(0) { return (nil, "UTF-8 with BOM") }
            return (String(data: body, encoding: .utf8), "UTF-8 with BOM")
        }
        if bytes.starts(with: [0xFF, 0xFE]),
           let decoded = String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian) {
            return (decoded, "UTF-16")
        }
        if bytes.starts(with: [0xFE, 0xFF]),
           let decoded = String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian) {
            return (decoded, "UTF-16")
        }
        if data.contains(0) {
            return (nil, "UTF-8")
        }
        return (String(data: data, encoding: .utf8), "UTF-8")
    }

    private static func detectLineEnding(in text: String) -> String {
        if text.contains("\r\n") { return "CRLF" }
        if text.contains("\r") { return "CR" }
        return "LF"
    }

    private static func makeBreadcrumbs(
        documentID: String,
        workspaceTitle: String,
        folderPath: [String],
        fileName: String,
        fileURL: URL
    ) -> [BreadcrumbSegment] {
        var segments: [BreadcrumbSegment] = [
            BreadcrumbSegment(
                id: "\(documentID)-bc-root",
                icon: .project,
                title: workspaceTitle,
                isCurrent: false
            ),
        ]

        for (index, folder) in folderPath.enumerated() {
            segments.append(
                BreadcrumbSegment(
                    id: "\(documentID)-bc-folder-\(index)",
                    icon: .folder,
                    title: folder,
                    isCurrent: false
                )
            )
        }

        let fileIcon: BreadcrumbSegment.Icon = fileURL.pathExtension.lowercased() == "json"
            ? .braces
            : .fileCode
        segments.append(
            BreadcrumbSegment(
                id: "\(documentID)-bc-file",
                icon: fileIcon,
                title: fileName,
                isCurrent: true
            )
        )
        return segments
    }

    public static func workspaceTitle(
        for url: URL,
        kind: RecentWorkspace.Kind
    ) -> String {
        if kind == .folder {
            let name = url.lastPathComponent
            return name.isEmpty ? "Workspace" : name
        }
        let base = url.deletingPathExtension().lastPathComponent
        if !base.isEmpty {
            return base
        }
        let fallback = url.lastPathComponent
        return fallback.isEmpty ? "Workspace" : fallback
    }

    public static func gitBranch(startingAt directory: URL) -> String {
        var current = directory.standardizedFileURL
        while true {
            if let headURL = gitHeadURL(in: current),
               let data = try? Data(contentsOf: headURL),
               let contents = String(data: data, encoding: .utf8) {
                let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
                let prefix = "ref: refs/heads/"
                if trimmed.hasPrefix(prefix) {
                    return String(trimmed.dropFirst(prefix.count))
                }
                if trimmed.count >= 7 {
                    return String(trimmed.prefix(7))
                }
            }

            if current.path == "/" || current.path.isEmpty {
                break
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path {
                break
            }
            current = parent
        }
        return ""
    }

    private static func gitHeadURL(in directory: URL) -> URL? {
        let dotGitURL = directory.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGitURL.path, isDirectory: &isDirectory) else {
            return nil
        }
        if isDirectory.boolValue {
            return dotGitURL.appendingPathComponent("HEAD")
        }
        // Worktree / submodule `.git` file containing `gitdir: <path>`.
        guard let data = try? Data(contentsOf: dotGitURL),
              let content = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "gitdir:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let rawPath = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return nil }
        let gitDirURL = rawPath.hasPrefix("/")
            ? URL(fileURLWithPath: rawPath, isDirectory: true)
            : directory.appendingPathComponent(rawPath, isDirectory: true).standardizedFileURL
        return gitDirURL.appendingPathComponent("HEAD")
    }

    public static func fileIconKind(for url: URL) -> WorkspaceTreeIconKind {
        let name = url.lastPathComponent.lowercased()
        if name == ".gitignore" || name == ".gitattributes" {
            return .gitBranch
        }
        if name == ".editorconfig" {
            return .sliders
        }
        switch url.pathExtension.lowercased() {
        case "sln":
            return .solution
        case "csproj":
            return .project
        case "cs":
            return .csharp
        case "swift", "rs":
            return .fileCode
        case "json":
            return .braces
        case "md", "markdown":
            return .fileText
        case "yml", "yaml":
            return .fileCode
        case "props", "targets", "config", "xml":
            return .fileCog
        default:
            return .fileText
        }
    }

    private static func fileTint(for url: URL) -> WorkspaceTreeTint {
        let name = url.lastPathComponent.lowercased()
        if name == ".gitignore" || name == ".gitattributes" {
            return .git
        }
        if name == ".editorconfig" {
            return .config
        }
        switch url.pathExtension.lowercased() {
        case "sln", "csproj":
            return .solutionAccent
        case "cs":
            return .csharp
        case "swift":
            return .project
        case "rs":
            return .git
        case "json":
            return .json
        case "md", "markdown":
            return .readme
        case "yml", "yaml":
            return .git
        case "props", "targets", "config", "xml":
            return .config
        default:
            return .project
        }
    }

    private static func language(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        if name == ".gitignore" || name == ".gitattributes" {
            return "Git"
        }
        if name == ".editorconfig" {
            return "EditorConfig"
        }
        switch url.pathExtension.lowercased() {
        case "cs":
            return "C#"
        case "swift":
            return "Swift"
        case "rs":
            return "Rust"
        case "json":
            return "JSON"
        case "md", "markdown":
            return "Markdown"
        case "yml", "yaml":
            return "YAML"
        case "sln":
            return "Solution"
        case "csproj":
            return "MSBuild"
        case "props", "targets", "config", "xml":
            return "XML"
        default:
            return "Plain Text"
        }
    }

    private static func sdkLabel(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "cs", "sln", "csproj", "props", "targets":
            return ".NET 9.0"
        case "swift":
            return "Swift"
        case "rs":
            return "Rust"
        default:
            return ""
        }
    }
}
