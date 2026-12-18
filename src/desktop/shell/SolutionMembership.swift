import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import MinkFeatures

/// Errors raised while reading a solution file.
package enum SolutionMembershipError: Error, LocalizedError, Equatable, Sendable {
    case unreadable(fileName: String, detail: String)
    case malformed(fileName: String, detail: String)
    case tooLarge(fileName: String, limit: Int)

    package var errorDescription: String? {
        switch self {
        case let .unreadable(fileName, detail):
            return "\(fileName) could not be read: \(detail)"
        case let .malformed(fileName, detail):
            return "\(fileName) is malformed: \(detail)"
        case let .tooLarge(fileName, limit):
            return "\(fileName) is too large to read safely (limit \(limit) bytes)."
        }
    }
}

/// Reads project, logical folder and shared item membership from classic
/// (`.sln`) and XML (`.slnx` / `.xml`) solutions without invoking external
/// tools. Every call reads the solution fresh from disk.
package enum SolutionMembership {
    package static let unavailableBadge = "Unavailable"

    private static let maximumFileSize = 8 * 1024 * 1024
    private static let maximumEntries = 10_000
    private static let maximumFolderDepth = 128
    private static let maximumElementDepth = 64

    private static let classicFolderTypeGuids: Set<String> = [
        "2150e333-8fdc-42a3-9474-1a3956d46de8",
        "66a26720-8fb5-11d2-aa7e-00c04f688dde",
    ]

    /// Returns the root's children for the solution at `url`. Returned nodes
    /// start at depth 1; the caller supplies the depth-0 root.
    package static func children(of url: URL) throws -> [WorkspaceTreeNode] {
        let solutionURL = url.standardizedFileURL
        let fileName = solutionURL.lastPathComponent.isEmpty
            ? solutionURL.path
            : solutionURL.lastPathComponent

        let data = try readBoundedData(from: solutionURL, fileName: fileName)
        let baseDirectory = solutionURL.deletingLastPathComponent()

        let extensionName = solutionURL.pathExtension.lowercased()
        let parsed: ParsedSolution
        if extensionName == "slnx" || extensionName == "xml" {
            parsed = try parseXML(data, fileName: fileName, baseDirectory: baseDirectory)
        } else if extensionName == "sln" {
            parsed = try parseClassic(data, fileName: fileName, baseDirectory: baseDirectory)
        } else if looksLikeXML(data) {
            parsed = try parseXML(data, fileName: fileName, baseDirectory: baseDirectory)
        } else {
            parsed = try parseClassic(data, fileName: fileName, baseDirectory: baseDirectory)
        }

        return try buildTree(parsed, fileName: fileName)
    }

    // MARK: - Bounded input

    private static func readBoundedData(from url: URL, fileName: String) throws -> Data {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if let size = values.fileSize, size > maximumFileSize {
                throw SolutionMembershipError.tooLarge(fileName: fileName, limit: maximumFileSize)
            }
            if values.isRegularFile == false {
                throw SolutionMembershipError.unreadable(
                    fileName: fileName,
                    detail: "The selected path is not a file."
                )
            }
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard data.count <= maximumFileSize else {
                throw SolutionMembershipError.tooLarge(fileName: fileName, limit: maximumFileSize)
            }
            return data
        } catch let error as SolutionMembershipError {
            throw error
        } catch {
            throw SolutionMembershipError.unreadable(
                fileName: fileName,
                detail: error.localizedDescription
            )
        }
    }

    private static func decodeText(_ data: Data) -> String? {
        for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian] {
            if let text = String(data: data, encoding: encoding) {
                return text
            }
        }
        return nil
    }

    private static func looksLikeXML(_ data: Data) -> Bool {
        guard let text = decodeText(data) else { return false }
        let trimmed = text
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<")
    }

    // MARK: - Shared model

    struct RawEntry {
        enum Kind {
            case folder
            case project(url: URL, missing: Bool)
            case file(url: URL)
        }

        let key: String
        let name: String
        let kind: Kind
        let order: Int
    }

    struct ParsedSolution {
        var entries: [RawEntry]
        var parents: [String: String]
        var folderKeys: Set<String>
    }

    private static func resolveURL(relativePath rawPath: String, baseDirectory: URL) -> URL? {
        let normalized = rawPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !normalized.isEmpty else { return nil }
        if normalized.hasPrefix("/") {
            return URL(fileURLWithPath: normalized).standardizedFileURL
        }
        return baseDirectory.appendingPathComponent(normalized).standardizedFileURL
    }

    private static func lastPathComponent(of rawPath: String) -> String {
        let normalized = rawPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        let component = normalized.split(separator: "/").last.map(String.init) ?? ""
        return component
    }

    private static func normalizedGuid(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("{"), value.hasSuffix("}") {
            value = String(value.dropFirst().dropLast())
        }
        value = value.lowercased()
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        let isHex: (Substring) -> Bool = { part in
            !part.isEmpty && part.allSatisfy { $0.isHexDigit }
        }
        if parts.count == 5 {
            let lengths = [8, 4, 4, 4, 12]
            guard zip(parts, lengths).allSatisfy({ $0.0.count == $0.1 && isHex($0.0) }) else { return nil }
            return value
        }
        if parts.count == 1, value.count == 32, isHex(value[...]) {
            return value
        }
        return nil
    }

    private struct ParseIssue: Error {
        let detail: String
    }

    // MARK: - Classic (.sln)

    private struct ClassicProject {
        let typeGuid: String
        let name: String
        let rawPath: String
        let guid: String
        let order: Int
        var items: [(path: String, order: Int)] = []
        var isFolder: Bool { SolutionMembership.classicFolderTypeGuids.contains(typeGuid) }
    }

    private static func parseClassic(
        _ data: Data,
        fileName: String,
        baseDirectory: URL
    ) throws -> ParsedSolution {
        guard let rawText = decodeText(data) else {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The solution file is not valid text."
            )
        }
        let text = rawText.hasPrefix("\u{FEFF}") ? String(rawText.dropFirst()) : rawText
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var projects: [ClassicProject] = []
        var nestedMap: [String: String] = [:]
        var sawHeader = false
        var sawSolutionContent = false
        var orderCounter = 0
        var currentProject: ClassicProject?
        var inProjectSection = false
        var captureSolutionItems = false
        var inGlobalSection = false
        var captureNestedProjects = false

        for (index, rawLine) in lines.enumerated() {
            let lineNumber = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if currentProject != nil {
                if inProjectSection {
                    if line.hasPrefix("EndProjectSection") {
                        inProjectSection = false
                        captureSolutionItems = false
                        continue
                    }
                    if line.hasPrefix("EndProject") {
                        throw SolutionMembershipError.malformed(
                            fileName: fileName,
                            detail: "Line \(lineNumber): project section is not closed."
                        )
                    }
                    if captureSolutionItems {
                        guard let equals = line.firstIndex(of: "=") else {
                            throw SolutionMembershipError.malformed(
                                fileName: fileName,
                                detail: "Line \(lineNumber): solution item is missing its path separator."
                            )
                        }
                        var itemPath = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
                        if itemPath.hasPrefix("\""), itemPath.hasSuffix("\""), itemPath.count >= 2 {
                            itemPath = String(itemPath.dropFirst().dropLast())
                        }
                        guard !itemPath.isEmpty else {
                            throw SolutionMembershipError.malformed(
                                fileName: fileName,
                                detail: "Line \(lineNumber): solution item path is empty."
                            )
                        }
                        currentProject?.items.append((path: itemPath, order: orderCounter))
                        orderCounter += 1
                    }
                    continue
                }

                if let section = sectionName(in: line, keyword: "ProjectSection") {
                    inProjectSection = true
                    captureSolutionItems = section.caseInsensitiveCompare("SolutionItems") == .orderedSame
                    continue
                }
                if line.hasPrefix("EndProject") {
                    if let finished = currentProject {
                        projects.append(finished)
                    }
                    currentProject = nil
                    continue
                }
                if line.hasPrefix("Project(") {
                    throw SolutionMembershipError.malformed(
                        fileName: fileName,
                        detail: "Line \(lineNumber): nested project declaration."
                    )
                }
                // ProjectDependencies and other project-body lines are ignored.
                continue
            }

            if inGlobalSection {
                if line.hasPrefix("EndGlobalSection") {
                    inGlobalSection = false
                    captureNestedProjects = false
                    continue
                }
                if captureNestedProjects {
                    guard let equals = line.firstIndex(of: "=") else {
                        throw SolutionMembershipError.malformed(
                            fileName: fileName,
                            detail: "Line \(lineNumber): invalid NestedProjects entry."
                        )
                    }
                    let childRaw = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
                    let parentRaw = String(line[line.index(after: equals)...])
                        .trimmingCharacters(in: .whitespaces)
                    guard let child = normalizedGuid(childRaw),
                          let parent = normalizedGuid(parentRaw) else {
                        throw SolutionMembershipError.malformed(
                            fileName: fileName,
                            detail: "Line \(lineNumber): invalid NestedProjects GUID."
                        )
                    }
                    nestedMap[child] = parent
                }
                continue
            }

            if let section = sectionName(in: line, keyword: "GlobalSection") {
                inGlobalSection = true
                captureNestedProjects = section.caseInsensitiveCompare("NestedProjects") == .orderedSame
                continue
            }

            if line.hasPrefix("EndGlobalSection") {
                throw SolutionMembershipError.malformed(
                    fileName: fileName,
                    detail: "Line \(lineNumber): unexpected EndGlobalSection."
                )
            }
            if line.hasPrefix("EndGlobal") || line == "Global" {
                continue
            }
            if line.hasPrefix("EndProject") {
                throw SolutionMembershipError.malformed(
                    fileName: fileName,
                    detail: "Line \(lineNumber): unexpected EndProject."
                )
            }
            if line.hasPrefix("Microsoft Visual Studio Solution File") {
                sawHeader = true
                continue
            }
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("Project(") {
                let declaration: (typeGuid: String, name: String, path: String, guid: String)
                do {
                    declaration = try parseProjectDeclaration(line)
                } catch let issue as ParseIssue {
                    throw SolutionMembershipError.malformed(
                        fileName: fileName,
                        detail: "Line \(lineNumber): \(issue.detail)"
                    )
                }
                guard let guid = normalizedGuid(declaration.guid),
                      let typeGuid = normalizedGuid(declaration.typeGuid) else {
                    throw SolutionMembershipError.malformed(
                        fileName: fileName,
                        detail: "Line \(lineNumber): project declaration has an invalid GUID."
                    )
                }
                let name = declaration.name.trimmingCharacters(in: .whitespaces)
                let project = ClassicProject(
                    typeGuid: typeGuid,
                    name: name,
                    rawPath: declaration.path,
                    guid: guid,
                    order: orderCounter
                )
                orderCounter += 1
                currentProject = project
                sawSolutionContent = true
                continue
            }

            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "Line \(lineNumber): unrecognized solution content."
            )
        }

        if currentProject != nil {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The solution ends before its Project block is closed."
            )
        }
        if inProjectSection {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The solution ends inside a ProjectSection."
            )
        }
        if inGlobalSection {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The solution ends inside a GlobalSection."
            )
        }
        if !sawHeader && !sawSolutionContent {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The file is empty or is not a classic solution."
            )
        }

        var entries: [SolutionMembership.RawEntry] = []
        var parents: [String: String] = [:]
        var folderKeys: Set<String> = []
        var guidToKey: [String: String] = [:]
        var seenProjectPaths: Set<String> = []
        var nextKey = 0
        func makeKey() -> String {
            defer { nextKey += 1 }
            return "classic:\(nextKey)"
        }

        struct FolderRecord {
            let key: String
            let items: [(path: String, order: Int)]
        }
        var folderRecords: [FolderRecord] = []

        for project in projects {
            if guidToKey[project.guid] != nil {
                continue
            }
            if project.isFolder {
                let key = makeKey()
                guidToKey[project.guid] = key
                folderKeys.insert(key)
                let name = project.name.isEmpty ? lastPathComponent(of: project.rawPath) : project.name
                entries.append(RawEntry(key: key, name: name, kind: .folder, order: project.order))
                folderRecords.append(FolderRecord(key: key, items: project.items))
            } else {
                guard let resolved = resolveURL(relativePath: project.rawPath, baseDirectory: baseDirectory),
                      !lastPathComponent(of: project.rawPath).isEmpty else {
                    throw SolutionMembershipError.malformed(
                        fileName: fileName,
                        detail: "Project \"\(project.name)\" has an empty path."
                    )
                }
                let dedupeKey = resolved.path.lowercased()
                if seenProjectPaths.contains(dedupeKey) {
                    continue
                }
                seenProjectPaths.insert(dedupeKey)
                let key = makeKey()
                guidToKey[project.guid] = key
                let missing = !FileManager.default.fileExists(atPath: resolved.path)
                let name = project.name.isEmpty
                    ? resolved.deletingPathExtension().lastPathComponent
                    : project.name
                entries.append(
                    SolutionMembership.RawEntry(
                        key: key,
                        name: name,
                        kind: .project(url: resolved, missing: missing),
                        order: project.order
                    )
                )
            }
        }

        for (childGuid, parentGuid) in nestedMap {
            guard let childKey = guidToKey[childGuid],
                  let parentKey = guidToKey[parentGuid],
                  folderKeys.contains(parentKey) else {
                continue
            }
            parents[childKey] = parentKey
        }

        for folder in folderRecords {
            var seenItems: Set<String> = []
            for item in folder.items.sorted(by: { $0.order < $1.order }) {
                guard let resolved = resolveURL(relativePath: item.path, baseDirectory: baseDirectory) else {
                    continue
                }
                let itemName = lastPathComponent(of: item.path)
                guard !itemName.isEmpty else { continue }
                let dedupeKey = resolved.path.lowercased()
                if seenItems.contains(dedupeKey) { continue }
                seenItems.insert(dedupeKey)
                let key = makeKey()
                parents[key] = folder.key
                entries.append(
                    RawEntry(
                        key: key,
                        name: itemName,
                        kind: .file(url: resolved),
                        order: item.order
                    )
                )
            }
        }

        return ParsedSolution(entries: entries, parents: parents, folderKeys: folderKeys)
    }

    private static func sectionName(in line: String, keyword: String) -> String? {
        let prefix = keyword + "("
        guard line.hasPrefix(prefix) else { return nil }
        guard let close = line.firstIndex(of: ")") else { return nil }
        let start = line.index(line.startIndex, offsetBy: prefix.count)
        guard start <= close else { return nil }
        return String(line[start..<close]).trimmingCharacters(in: .whitespaces)
    }

    private static func parseProjectDeclaration(
        _ line: String
    ) throws -> (typeGuid: String, name: String, path: String, guid: String) {
        var index = line.index(line.startIndex, offsetBy: "Project(".count)
        func skipWhitespace() {
            while index < line.endIndex, line[index].isWhitespace {
                index = line.index(after: index)
            }
        }
        func expect(_ character: Character) throws {
            skipWhitespace()
            guard index < line.endIndex, line[index] == character else {
                throw ParseIssue(detail: "expected '\(character)' in project declaration.")
            }
            index = line.index(after: index)
        }
        func quoted() throws -> String {
            skipWhitespace()
            guard index < line.endIndex, line[index] == "\"" else {
                throw ParseIssue(detail: "expected a quoted value in project declaration.")
            }
            index = line.index(after: index)
            var result = ""
            var closed = false
            while index < line.endIndex {
                let character = line[index]
                if character == "\\" {
                    let next = line.index(after: index)
                    if next < line.endIndex, line[next] == "\"" {
                        result.append("\"")
                        index = line.index(after: next)
                        continue
                    }
                }
                if character == "\"" {
                    index = line.index(after: index)
                    closed = true
                    break
                }
                result.append(character)
                index = line.index(after: index)
            }
            guard closed else {
                throw ParseIssue(detail: "unterminated quoted value in project declaration.")
            }
            return result
        }

        let typeGuid = try quoted()
        try expect(")")
        try expect("=")
        let name = try quoted()
        try expect(",")
        let path = try quoted()
        try expect(",")
        let guid = try quoted()
        skipWhitespace()
        guard index == line.endIndex else {
            throw ParseIssue(detail: "unexpected trailing text in project declaration.")
        }
        return (typeGuid: typeGuid, name: name, path: path, guid: guid)
    }

    // MARK: - XML (.slnx / .xml)

    private static func parseXML(
        _ data: Data,
        fileName: String,
        baseDirectory: URL
    ) throws -> ParsedSolution {
        if let decoded = decodeText(data) {
            let upper = decoded.uppercased()
            if upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY") {
                throw SolutionMembershipError.malformed(
                    fileName: fileName,
                    detail: "DTD and entity declarations are not allowed."
                )
            }
        }
        guard !data.isEmpty else {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The XML solution is empty."
            )
        }

        let delegate = XMLSolutionDelegate(
            baseDirectory: baseDirectory,
            maximumEntries: maximumEntries,
            maximumFolderDepth: maximumFolderDepth,
            maximumElementDepth: maximumElementDepth
        )
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        delegate.parser = parser

        let succeeded = parser.parse()
        if let failure = delegate.failure {
            throw SolutionMembershipError.malformed(fileName: fileName, detail: failure)
        }
        if !succeeded {
            let detail = parser.parserError?.localizedDescription ?? "The XML could not be parsed."
            throw SolutionMembershipError.malformed(fileName: fileName, detail: detail)
        }
        guard delegate.sawRoot else {
            throw SolutionMembershipError.malformed(
                fileName: fileName,
                detail: "The document has no <Solution> root element."
            )
        }
        return ParsedSolution(
            entries: delegate.entries,
            parents: delegate.parents,
            folderKeys: delegate.folderKeys
        )
    }

    private final class XMLSolutionDelegate: NSObject, XMLParserDelegate {
        let baseDirectory: URL
        let maximumEntries: Int
        let maximumFolderDepth: Int
        let maximumElementDepth: Int

        weak var parser: XMLParser?
        var entries: [SolutionMembership.RawEntry] = []
        var parents: [String: String] = [:]
        var folderKeys: Set<String> = []
        var failure: String?
        var sawRoot = false

        private var currentFolderKey: String?
        private var ancestryToKey: [String: String] = [:]
        private var componentsByKey: [String: [String]] = [:]
        private var elementStack: [(name: String, isFolder: Bool, previousFolder: String?)] = []
        private var orderCounter = 0
        private var nextKey = 0
        private var seenProjectPaths: Set<String> = []
        private var seenFileKeys: Set<String> = []

        init(
            baseDirectory: URL,
            maximumEntries: Int,
            maximumFolderDepth: Int,
            maximumElementDepth: Int
        ) {
            self.baseDirectory = baseDirectory
            self.maximumEntries = maximumEntries
            self.maximumFolderDepth = maximumFolderDepth
            self.maximumElementDepth = maximumElementDepth
        }

        private func makeKey() -> String {
            defer { nextKey += 1 }
            return "xml:\(nextKey)"
        }

        private func fail(_ detail: String) {
            if failure == nil { failure = detail }
            parser?.abortParsing()
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            if failure != nil { return }

            if elementStack.isEmpty {
                if sawRoot {
                    fail("The document contains more than one root element.")
                    return
                }
                sawRoot = true
                guard elementName == "Solution" else {
                    fail("Expected a <Solution> root element, found <\(elementName)>.")
                    return
                }
            }

            if elementStack.count + 1 > maximumElementDepth {
                fail("The XML nesting exceeds the safe depth limit (\(maximumElementDepth)).")
                return
            }

            switch elementName {
            case "Folder":
                guard let components = folderComponents(for: attributeDict["Name"]) else { return }
                guard let folderKey = resolveFolderKey(for: components) else { return }
                let previous = currentFolderKey
                currentFolderKey = folderKey
                elementStack.append((elementName, true, previous))
                return
            case "Project":
                guard let rawPath = attributeDict["Path"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !rawPath.isEmpty else {
                    fail("<Project> is missing its Path attribute.")
                    return
                }
                guard let resolved = SolutionMembership.resolveURL(relativePath: rawPath, baseDirectory: baseDirectory) else {
                    fail("<Project> has an invalid Path attribute.")
                    return
                }
                let dedupeKey = resolved.path.lowercased()
                if seenProjectPaths.contains(dedupeKey) {
                    elementStack.append((elementName, false, nil))
                    return
                }
                guard entries.count < maximumEntries else {
                    fail("The solution contains more than \(maximumEntries) entries.")
                    return
                }
                seenProjectPaths.insert(dedupeKey)
                let declaredName = attributeDict["Name"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = resolved.deletingPathExtension().lastPathComponent
                let name = (declaredName?.isEmpty == false) ? declaredName! : fallback
                let missing = !FileManager.default.fileExists(atPath: resolved.path)
                let key = makeKey()
                entries.append(
                    SolutionMembership.RawEntry(
                        key: key,
                        name: name.isEmpty ? resolved.lastPathComponent : name,
                        kind: .project(url: resolved, missing: missing),
                        order: orderCounter
                    )
                )
                orderCounter += 1
                if let parent = currentFolderKey {
                    parents[key] = parent
                }
                elementStack.append((elementName, false, nil))
                return
            case "File":
                guard let rawPath = attributeDict["Path"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !rawPath.isEmpty else {
                    fail("<File> is missing its Path attribute.")
                    return
                }
                guard let resolved = SolutionMembership.resolveURL(relativePath: rawPath, baseDirectory: baseDirectory) else {
                    fail("<File> has an invalid Path attribute.")
                    return
                }
                let name = SolutionMembership.lastPathComponent(of: rawPath)
                guard !name.isEmpty else {
                    fail("<File> has an invalid Path attribute.")
                    return
                }
                let fileKey = "\(currentFolderKey ?? "root")|\(resolved.path.lowercased())"
                if !seenFileKeys.contains(fileKey) {
                    guard entries.count < maximumEntries else {
                        fail("The solution contains more than \(maximumEntries) entries.")
                        return
                    }
                    seenFileKeys.insert(fileKey)
                    let key = makeKey()
                    entries.append(
                        SolutionMembership.RawEntry(
                            key: key,
                            name: name,
                            kind: .file(url: resolved),
                            order: orderCounter
                        )
                    )
                    orderCounter += 1
                    if let parent = currentFolderKey {
                        parents[key] = parent
                    }
                }
                elementStack.append((elementName, false, nil))
                return
            default:
                elementStack.append((elementName, false, nil))
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            guard failure == nil else { return }
            guard let top = elementStack.popLast() else { return }
            if top.isFolder {
                currentFolderKey = top.previousFolder
            }
        }

        private func folderComponents(for rawName: String?) -> [String]? {
            guard let rawName = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty else {
                fail("<Folder> is missing its Name attribute.")
                return nil
            }
            let normalized = rawName.replacingOccurrences(of: "\\", with: "/")
            let components = normalized.split(separator: "/").map(String.init)
            guard !components.isEmpty else {
                fail("<Folder> has an empty Name attribute.")
                return nil
            }
            let currentComponents = currentFolderKey.flatMap { componentsByKey[$0] } ?? []
            let targetComponents: [String]
            if normalized.hasPrefix("/") {
                if currentComponents.isEmpty {
                    targetComponents = components
                } else if components.starts(with: currentComponents) {
                    targetComponents = components
                } else {
                    fail("<Folder> \"\(rawName)\" is not nested under its parent solution folder.")
                    return nil
                }
            } else {
                targetComponents = currentComponents + components
            }
            guard targetComponents.count <= maximumFolderDepth else {
                fail("Solution folder nesting exceeds the safe depth limit (\(maximumFolderDepth)).")
                return nil
            }
            return targetComponents
        }

        private func resolveFolderKey(for components: [String]) -> String? {
            var prefix: [String] = []
            var parent: String?
            for component in components {
                prefix.append(component)
                let cacheKey = prefix.joined(separator: "\u{1F}")
                if let existing = ancestryToKey[cacheKey] {
                    parent = existing
                    continue
                }
                guard entries.count < maximumEntries else {
                    fail("The solution contains more than \(maximumEntries) entries.")
                    return nil
                }
                let key = makeKey()
                ancestryToKey[cacheKey] = key
                componentsByKey[key] = prefix
                folderKeys.insert(key)
                if let parent {
                    parents[key] = parent
                }
                entries.append(SolutionMembership.RawEntry(key: key, name: component, kind: .folder, order: orderCounter))
                orderCounter += 1
                parent = key
            }
            return parent
        }
    }

    // MARK: - Tree assembly

    private static func buildTree(
        _ parsed: ParsedSolution,
        fileName: String
    ) throws -> [WorkspaceTreeNode] {
        let entries = parsed.entries.sorted { $0.order < $1.order }
        let folderKeys = parsed.folderKeys
        var resolved: [String: String] = [:]
        for (child, parent) in parsed.parents where folderKeys.contains(parent) {
            resolved[child] = parent
        }
        for key in folderKeys {
            if resolved[key] == key { resolved[key] = nil }
        }

        // Break any parent cycles so traversal is a finite forest.
        var state: [String: Int] = [:]
        for start in folderKeys {
            if state[start] == 2 { continue }
            var chain: [String] = []
            var indexInChain: [String: Int] = [:]
            var current: String? = start
            while let key = current {
                if state[key] == 2 { break }
                if indexInChain[key] != nil { break }
                indexInChain[key] = chain.count
                chain.append(key)
                if let parent = resolved[key], folderKeys.contains(parent) {
                    current = parent
                } else {
                    current = nil
                }
            }
            if let current, let loopStart = indexInChain[current] {
                // The last node in the chain closes a cycle; detach it.
                if let last = chain.last, loopStart <= chain.count - 1 {
                    resolved[last] = nil
                }
            }
            for key in chain { state[key] = 2 }
        }

        let entryByKey = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })

        // Compute ancestry components for logical folders.
        var componentsByKey: [String: [String]] = [:]
        for entry in entries where folderKeys.contains(entry.key) {
            if componentsByKey[entry.key] != nil { continue }
            var chain: [String] = []
            var visited: Set<String> = []
            var current: String? = entry.key
            while let key = current,
                  componentsByKey[key] == nil,
                  visited.insert(key).inserted,
                  entryByKey[key] != nil {
                chain.append(key)
                if let parent = resolved[key], folderKeys.contains(parent) {
                    current = parent
                } else {
                    current = nil
                }
            }
            var base = current.flatMap { componentsByKey[$0] } ?? []
            for key in chain.reversed() {
                guard let node = entryByKey[key] else { continue }
                base = base + [node.name]
                if base.count > maximumFolderDepth {
                    throw SolutionMembershipError.malformed(
                        fileName: fileName,
                        detail: "Solution folder nesting exceeds the safe depth limit (\(maximumFolderDepth))."
                    )
                }
                componentsByKey[key] = base
            }
        }

        var usedFolderIDs: Set<String> = []
        var folderIDByKey: [String: String] = [:]
        for entry in entries where folderKeys.contains(entry.key) {
            let components = componentsByKey[entry.key] ?? [entry.name]
            let encoded = components.map { component in
                component
                    .replacingOccurrences(of: "%", with: "%25")
                    .replacingOccurrences(of: "/", with: "%2F")
                    .replacingOccurrences(of: "\u{1F}", with: "%1F")
            }.joined(separator: "/")
            let base = "solution.folder.\(encoded)"
            var identifier = base
            var suffix = 2
            while usedFolderIDs.contains(identifier) {
                identifier = "\(base)#\(suffix)"
                suffix += 1
            }
            usedFolderIDs.insert(identifier)
            folderIDByKey[entry.key] = identifier
        }

        let rootKey = ""
        var childrenByParent: [String: [RawEntry]] = [:]
        for entry in entries {
            let parent = resolved[entry.key] ?? rootKey
            childrenByParent[parent, default: []].append(entry)
        }

        func makeNode(_ entry: RawEntry, depth: Int) -> WorkspaceTreeNode {
            switch entry.kind {
            case .folder:
                let childNodes = (childrenByParent[entry.key] ?? []).map {
                    makeNode($0, depth: depth + 1)
                }
                return WorkspaceTreeNode(
                    id: folderIDByKey[entry.key] ?? "solution.folder.\(entry.key)",
                    name: entry.name,
                    iconKind: .folder,
                    tint: .project,
                    depth: depth,
                    children: childNodes
                )
            case let .project(url, missing):
                let path = url.standardizedFileURL.path
                return WorkspaceTreeNode(
                    id: path,
                    name: entry.name,
                    iconKind: .project,
                    tint: .project,
                    badge: missing ? unavailableBadge : nil,
                    depth: depth
                )
            case let .file(url):
                let path = url.standardizedFileURL.path
                return WorkspaceTreeNode(
                    id: path,
                    name: entry.name,
                    iconKind: .fileText,
                    tint: .project,
                    depth: depth,
                    documentId: path
                )
            }
        }

        return (childrenByParent[rootKey] ?? []).map { makeNode($0, depth: 1) }
    }
}
