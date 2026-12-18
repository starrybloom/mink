import Foundation
import MinkFeatures

/// Offline inspection of declarative project metadata (#8, #14).
///
/// Reads only the project file itself: no MSBuild evaluation, no imported
/// files, and no network access. Values that depend on a condition, contain an
/// unresolved MSBuild expression, or are absent from the file are marked
/// uncertain instead of being guessed.
package enum ProjectDeclaration {
    package static let maximumProjectByteCount = 2 * 1024 * 1024

    package static func children(of url: URL, depth: Int) -> [WorkspaceTreeNode] {
        let projectURL = url.standardizedFileURL
        let projectDirectory = projectURL.deletingLastPathComponent()
        let language = languageName(for: projectURL)
        let parsed = parseProject(at: projectURL)

        var nodes: [WorkspaceTreeNode] = []

        nodes.append(
            WorkspaceTreeNode(
                id: "project.language",
                name: "Language: \(language)",
                iconKind: .fileCode,
                tint: .project,
                depth: depth
            )
        )

        let frameworks = resolveFrameworks(parsed.properties["targetframeworks"])
            ?? resolveFrameworks(parsed.properties["targetframework"])
            ?? resolveFrameworks(parsed.properties["targetframeworkversion"])
            ?? ValueResolution(
                display: "Not declared",
                isUncertain: true,
                reason: "Target frameworks is not declared in the project file"
            )
        nodes.append(
            propertyNode(
                id: "project.frameworks",
                label: "Target frameworks",
                resolution: frameworks,
                iconKind: .sliders,
                depth: depth
            )
        )

        let output = resolveOutputType(parsed.properties["outputtype"])
        nodes.append(
            propertyNode(
                id: "project.output",
                label: "Output",
                resolution: output,
                iconKind: .fileCog,
                depth: depth
            )
        )

        var uncertaintyReasons: [String] = []
        if let failure = parsed.failureReason {
            uncertaintyReasons.append(failure)
        }
        if let reason = frameworks.reason {
            uncertaintyReasons.append(reason)
        }
        if let reason = output.reason {
            uncertaintyReasons.append(reason)
        }
        if parsed.hasImports {
            uncertaintyReasons.append("Imports are not evaluated")
        }
        let uncertainty = ValueResolution(
            display: uncertaintyReasons.isEmpty
                ? "None"
                : uncertaintyReasons.joined(separator: "; "),
            isUncertain: !uncertaintyReasons.isEmpty,
            reason: uncertaintyReasons.isEmpty
                ? nil
                : uncertaintyReasons.joined(separator: "; ")
        )
        nodes.append(
            propertyNode(
                id: "project.uncertainty",
                label: "Uncertainty",
                resolution: uncertainty,
                iconKind: .scale,
                depth: depth
            )
        )

        var seenPaths = Set<String>()
        for item in parsed.explicitItems {
            let absolutePath = resolveItemPath(item.include, projectDirectory: projectDirectory)
            guard let absolutePath, seenPaths.insert(absolutePath).inserted else { continue }
            let itemURL = URL(fileURLWithPath: absolutePath)
            let icon = itemIcon(for: itemURL)
            nodes.append(
                WorkspaceTreeNode(
                    id: "project.file.\(absolutePath)",
                    name: itemURL.lastPathComponent,
                    iconKind: icon.kind,
                    tint: icon.tint,
                    depth: depth,
                    documentId: absolutePath
                )
            )
        }

        return nodes
    }

    // MARK: - Property rows

    private struct ValueResolution {
        let display: String
        let isUncertain: Bool
        let reason: String?
    }

    private struct ValueDeclaration {
        let value: String
        let isConditional: Bool
    }

    private struct ExplicitItem {
        let include: String
    }

    private struct ParsedProject {
        var properties: [String: [ValueDeclaration]] = [:]
        var explicitItems: [ExplicitItem] = []
        var hasImports = false
        var failureReason: String?
    }

    private static func propertyNode(
        id: String,
        label: String,
        resolution: ValueResolution,
        iconKind: WorkspaceTreeIconKind,
        depth: Int
    ) -> WorkspaceTreeNode {
        WorkspaceTreeNode(
            id: id,
            name: "\(label): \(resolution.display)",
            iconKind: iconKind,
            tint: .project,
            badge: resolution.isUncertain ? "Uncertain" : nil,
            depth: depth
        )
    }

    private static func resolveFrameworks(_ declarations: [ValueDeclaration]?) -> ValueResolution? {
        guard let declarations, !declarations.isEmpty else { return nil }
        var values: [String] = []
        var sawConditional = false
        var sawUnresolved = false

        for declaration in declarations {
            if declaration.isConditional { sawConditional = true }
            let parts = declaration.value
                .split(separator: ";", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.isEmpty {
                sawUnresolved = true
                continue
            }
            for part in parts {
                if containsExpression(part) { sawUnresolved = true }
                if !values.contains(part) { values.append(part) }
            }
        }

        guard !values.isEmpty else {
            return ValueResolution(
                display: "Not declared",
                isUncertain: true,
                reason: "Target frameworks is not declared in the project file"
            )
        }

        var reasons: [String] = []
        if sawConditional { reasons.append("Target frameworks depends on a condition") }
        if sawUnresolved { reasons.append("Target frameworks has an unresolved value") }
        return ValueResolution(
            display: values.joined(separator: ", "),
            isUncertain: !reasons.isEmpty,
            reason: reasons.isEmpty ? nil : reasons.joined(separator: "; ")
        )
    }

    private static func resolveOutputType(_ declarations: [ValueDeclaration]?) -> ValueResolution {
        guard let declarations, !declarations.isEmpty else {
            return ValueResolution(
                display: "Not declared",
                isUncertain: true,
                reason: "Output type is not declared in the project file"
            )
        }

        var values: [String] = []
        var sawConditional = false
        var sawUnresolved = false
        for declaration in declarations {
            if declaration.isConditional { sawConditional = true }
            let value = declaration.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                sawUnresolved = true
                continue
            }
            if containsExpression(value) { sawUnresolved = true }
            if !values.contains(value) { values.append(value) }
        }

        guard !values.isEmpty else {
            return ValueResolution(
                display: "Not declared",
                isUncertain: true,
                reason: "Output type is not declared in the project file"
            )
        }

        if values.count > 1 { sawConditional = true }
        var reasons: [String] = []
        if sawConditional { reasons.append("Output type depends on a condition") }
        if sawUnresolved { reasons.append("Output type has an unresolved value") }
        return ValueResolution(
            display: values.joined(separator: " or "),
            isUncertain: !reasons.isEmpty,
            reason: reasons.isEmpty ? nil : reasons.joined(separator: "; ")
        )
    }

    private static func containsExpression(_ value: String) -> Bool {
        value.contains("$(") || value.contains("@(") || value.contains("%(")
    }

    // MARK: - Offline XML parsing

    private static func parseProject(at url: URL) -> ParsedProject {
        var parsed = ParsedProject()
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true else {
            parsed.failureReason = "Project file could not be read"
            return parsed
        }
        guard let fileSize = info.fileSize, fileSize <= maximumProjectByteCount else {
            parsed.failureReason = "Project file is too large to inspect offline"
            return parsed
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            parsed.failureReason = "Project file could not be read"
            return parsed
        }
        guard data.count <= maximumProjectByteCount else {
            parsed.failureReason = "Project file is too large to inspect offline"
            return parsed
        }

        guard !data.filter({ $0 != 0 }).contains(Data("<!DOCTYPE".utf8)) else {
            parsed.failureReason = "Project DTDs are not supported"
            return parsed
        }
        let document: XMLDocument
        do {
            document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        } catch {
            parsed.failureReason = "Project XML could not be parsed"
            return parsed
        }
        guard let root = document.rootElement(), localName(root) == "project" else {
            parsed.failureReason = "Project XML could not be parsed"
            return parsed
        }

        collect(from: root, insideItemGroup: false, inheritedCondition: false, insideChoose: false, into: &parsed)
        return parsed
    }

    private static let propertyNames: Set<String> = [
        "targetframeworks",
        "targetframework",
        "targetframeworkversion",
        "outputtype",
    ]

    private static let fileItemNames: Set<String> = [
        "compile",
        "content",
        "none",
        "embeddedresource",
        "additionalfiles",
    ]

    private static func collect(
        from element: XMLElement,
        insideItemGroup: Bool,
        inheritedCondition: Bool,
        insideChoose: Bool,
        into parsed: inout ParsedProject
    ) {
        for case let child as XMLElement in element.children ?? [] {
            let name = localName(child)
            let condition = inheritedCondition
                || insideChoose
                || name == "otherwise"
                || hasNonEmptyCondition(child)

            if name == "import" && !insideItemGroup {
                parsed.hasImports = true
                continue
            }

            if name == "itemgroup" {
                collect(
                    from: child,
                    insideItemGroup: true,
                    inheritedCondition: condition,
                    insideChoose: orChoose(insideChoose, name),
                    into: &parsed
                )
                continue
            }

            if name == "propertygroup" {
                collect(
                    from: child,
                    insideItemGroup: false,
                    inheritedCondition: condition,
                    insideChoose: orChoose(insideChoose, name),
                    into: &parsed
                )
                continue
            }

            if insideItemGroup {
                if fileItemNames.contains(name), let include = attribute("include", of: child) {
                    let trimmed = include.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        parsed.explicitItems.append(ExplicitItem(include: trimmed))
                    }
                }
                continue
            }

            if propertyNames.contains(name), let value = child.stringValue {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                parsed.properties[name, default: []].append(
                    ValueDeclaration(value: trimmed, isConditional: condition)
                )
            }

            if name == "choose" {
                collect(
                    from: child,
                    insideItemGroup: false,
                    inheritedCondition: condition,
                    insideChoose: true,
                    into: &parsed
                )
            } else if name == "when" || name == "otherwise" {
                collect(
                    from: child,
                    insideItemGroup: false,
                    inheritedCondition: condition,
                    insideChoose: true,
                    into: &parsed
                )
            }
        }
    }

    private static func orChoose(_ insideChoose: Bool, _ name: String) -> Bool {
        insideChoose || name == "choose" || name == "when" || name == "otherwise"
    }

    private static func localName(_ element: XMLElement) -> String {
        let raw = element.name ?? ""
        if let colon = raw.lastIndex(of: ":") {
            return String(raw[raw.index(after: colon)...]).lowercased()
        }
        return raw.lowercased()
    }

    private static func hasNonEmptyCondition(_ element: XMLElement) -> Bool {
        guard let condition = attribute("condition", of: element) else { return false }
        return !condition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func attribute(_ name: String, of element: XMLElement) -> String? {
        for attribute in element.attributes ?? [] {
            let raw = attribute.name ?? ""
            let local = raw.contains(":") ? String(raw[raw.index(after: raw.lastIndex(of: ":")!)...]) : raw
            if local.lowercased() == name {
                return attribute.stringValue
            }
        }
        return nil
    }

    // MARK: - Explicit items

    private static func resolveItemPath(_ rawInclude: String, projectDirectory: URL) -> String? {
        let include = rawInclude
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !include.isEmpty else { return nil }
        // Wildcards and MSBuild expressions are not explicit declarations.
        guard !include.contains("*"), !include.contains("?"), !containsExpression(include) else {
            return nil
        }

        let expanded: String
        if include.hasPrefix("~") {
            expanded = (include as NSString).expandingTildeInPath
        } else {
            expanded = include
        }

        let resolvedURL: URL
        if expanded.hasPrefix("/") {
            resolvedURL = URL(fileURLWithPath: expanded)
        } else {
            resolvedURL = projectDirectory.appendingPathComponent(expanded)
        }
        return resolvedURL.standardizedFileURL.path
    }

    private static func itemIcon(for url: URL) -> (kind: WorkspaceTreeIconKind, tint: WorkspaceTreeTint) {
        switch url.pathExtension.lowercased() {
        case "cs":
            return (.csharp, .csharp)
        case "fs", "vb":
            return (.fileCode, .project)
        case "resx", "xml", "props", "targets":
            return (.fileCog, .config)
        case "json":
            return (.braces, .json)
        default:
            return (.fileText, .project)
        }
    }

    // MARK: - Language

    private static func languageName(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "csproj":
            return "C#"
        case "fsproj":
            return "F#"
        case "vbproj":
            return "Visual Basic"
        default:
            return "MSBuild"
        }
    }
}
