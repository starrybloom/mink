import Foundation
import MinkLsp

/// Maps generated `MinkLsp` navigation records onto the feature's domain
/// navigation models (#72, #74, #75, #77). Pure and unit-testable.
public enum RoslynNavigationMapper {
    public static func domainTarget(
        _ target: MinkLsp.NavigationTarget,
        kind: NavigationKind
    ) -> NavigationTarget {
        let fileName = (target.path as NSString).lastPathComponent
        let project = target.project.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = relativeFolder(path: target.path, projectPath: target.projectPath)
        let summary = NavigationTarget.declarationSummary(from: target.preview)
        let containingType = target.containingType.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbol: String
        let detail: String?
        switch kind {
        case .implementation:
            symbol = containingType.isEmpty ? summary : containingType
            detail = summary.isEmpty ? nil : summary
        case .definition, .typeDefinition:
            if !summary.isEmpty {
                symbol = summary
            } else if !containingType.isEmpty {
                symbol = containingType
            } else {
                symbol = fileName
            }
            detail = nil
        }
        let selection = target.selectionRange
        let domainRange = LspRange(
            start: LspPosition(
                line: Int(selection.start.line),
                character: Int(selection.start.character)
            ),
            end: LspPosition(
                line: Int(selection.end.line),
                character: Int(selection.end.character)
            )
        )
        return NavigationTarget(
            uri: target.uri,
            path: target.path.isEmpty ? nil : target.path,
            fileName: fileName,
            project: project.isEmpty ? nil : project,
            folder: folder,
            line: Int(selection.start.line),
            character: Int(selection.start.character),
            symbol: symbol,
            detail: detail,
            range: domainRange
        )
    }

    public static func domainResult(
        _ result: MinkLsp.NavigationResult,
        kind: NavigationKind
    ) -> SymbolNavigationResult {
        let origin = result.origin.name
        if result.status == .unsupported {
            return .unsupported(originSymbol: origin)
        }
        let targets = result.targets.map { domainTarget($0, kind: kind) }
        return SymbolNavigationResult(
            targets: targets,
            originSymbol: origin,
            isUnsupported: false,
            isTruncated: result.truncated
        )
    }

    public static func domainPeek(_ result: MinkLsp.PeekResult) -> SymbolPeekResult {
        let navigation = domainResult(result.navigation, kind: .definition)
        let previews = result.previews.map { preview -> PeekDefinitionPreview in
            let target = domainTarget(preview.target, kind: .definition)
            let focus = LspRange(
                start: LspPosition(
                    line: Int(preview.focusRange.start.line),
                    character: Int(preview.focusRange.start.character)
                ),
                end: LspPosition(
                    line: Int(preview.focusRange.end.line),
                    character: Int(preview.focusRange.end.character)
                )
            )
            return PeekDefinitionPreview(
                target: target,
                startLine: Int(preview.startLine),
                lines: preview.lines,
                focusRange: focus,
                truncated: preview.truncated
            )
        }
        return SymbolPeekResult(navigation: navigation, previews: previews)
    }

    /// Folder path of the target relative to its project directory.
    static func relativeFolder(path: String, projectPath: String) -> String? {
        guard !projectPath.isEmpty, !path.isEmpty else { return nil }
        let projectDirectory = (projectPath as NSString).deletingLastPathComponent
        guard !projectDirectory.isEmpty else { return nil }
        let prefix = projectDirectory.hasSuffix("/") ? projectDirectory : projectDirectory + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        let folder = (relative as NSString).deletingLastPathComponent
        guard !folder.isEmpty else { return nil }
        let components = folder.split(separator: "/").map(String.init)
        return components.isEmpty ? nil : components.joined(separator: " / ")
    }
}
