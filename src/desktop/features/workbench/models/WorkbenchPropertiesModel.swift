import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import Observation

/// Logical section groupings in the Domain 13 Properties inspector.
public enum PropertiesInspectorGroupID: String, CaseIterable, Sendable, Hashable, Identifiable {
    case file
    case editor
    case build
    case symbol
    case sourceControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .file:
            return "File"
        case .editor:
            return "Editor"
        case .build:
            return "Build"
        case .symbol:
            return "Symbol"
        case .sourceControl:
            return "Source control"
        }
    }

    public var icon: MinkIconName {
        switch self {
        case .file:
            return .fileText
        case .editor:
            return .squareCode
        case .build:
            return .hammer
        case .symbol:
            return .braces
        case .sourceControl:
            return .gitBranch
        }
    }
}

/// Typed value representation for a row in the Properties inspector.
public enum PropertiesInspectorValueKind: Sendable, Equatable {
    case plain(String)
    case link(String)
    case monospacedLink(String)
    case statusPass(String)
    case choice(selected: String, options: [String])
    case toggle(Bool)

    /// Searchable display string for filtering and accessibility values.
    public var displayText: String {
        switch self {
        case let .plain(text),
             let .link(text),
             let .monospacedLink(text),
             let .statusPass(text):
            return text
        case let .choice(selected, _):
            return selected
        case let .toggle(enabled):
            return enabled ? "On" : "Off"
        }
    }
}

/// One property row displayed inside a `PropertiesInspectorGroup`.
public struct PropertiesInspectorEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let group: PropertiesInspectorGroupID
    public let label: String
    public var value: PropertiesInspectorValueKind
    public let helpTitle: String
    public let helpDescription: String

    public init(
        id: String,
        group: PropertiesInspectorGroupID,
        label: String,
        value: PropertiesInspectorValueKind,
        helpTitle: String? = nil,
        helpDescription: String
    ) {
        self.id = id
        self.group = group
        self.label = label
        self.value = value
        self.helpTitle = helpTitle ?? label
        self.helpDescription = helpDescription
    }
}

/// A collapsible section of related document properties.
public struct PropertiesInspectorGroup: Identifiable, Sendable, Equatable {
    public let id: PropertiesInspectorGroupID
    public let title: String
    public let icon: MinkIconName
    public var entries: [PropertiesInspectorEntry]

    public init(
        id: PropertiesInspectorGroupID,
        title: String? = nil,
        icon: MinkIconName? = nil,
        entries: [PropertiesInspectorEntry]
    ) {
        self.id = id
        self.title = title ?? id.title
        self.icon = icon ?? id.icon
        self.entries = entries
    }
}

/// Interactive resize chrome state for the inspector's leading divider.
public enum PropertiesInspectorResizeState: Sendable, Equatable {
    case idle
    case hoveringDivider
    case resizing(width: CGFloat)
}

/// Observable state for the Domain 13 Properties inspector, supporting all 20
/// document properties across File, Editor, Build, Symbol, and Source control,
/// live property filtering, copy-path feedback, editable controls, and resizing.
@Observable
@MainActor
public final class WorkbenchPropertiesModel {
    public static let minimumWidth: CGFloat = 220
    public static let defaultWidth: CGFloat = 264
    public static let expandedWidth: CGFloat = 336
    public static let maximumWidth: CGFloat = 420
    public static let keyboardResizeStep: CGFloat = 10

    public var documentFileName: String
    public var documentLocationSubtitle: String
    public var fullCopyablePath: String
    public var groups: [PropertiesInspectorGroup]
    public var collapsedGroups: Set<PropertiesInspectorGroupID> = []
    public var filterQuery: String = ""
    public var selectedEntryID: String
    public var inspectorWidth: CGFloat
    public var resizeState: PropertiesInspectorResizeState
    /// Whether keyboard focus currently sits in the properties filter field
    /// (`I8wBxH` / `LO3R6`).
    public var isFilterFocused: Bool = false
    /// Whether the leading inspector divider is being adjusted from the
    /// keyboard (`KB2IE` / `N08lD6`).
    public private(set) var isKeyboardResizing: Bool = false
    /// Inspector width captured when the keyboard resize session began, used
    /// to restore the original width when Escape cancels.
    public private(set) var keyboardResizeInitialWidth: CGFloat?
    public private(set) var lastCopiedPath: String?
    public var onDrillDownLink: ((PropertiesInspectorEntry) -> Void)?
    public var onCloseInspector: (() -> Void)?

    public init(
        documentFileName: String,
        documentLocationSubtitle: String,
        fullCopyablePath: String,
        groups: [PropertiesInspectorGroup],
        selectedEntryID: String = "build.action",
        inspectorWidth: CGFloat = WorkbenchPropertiesModel.defaultWidth,
        resizeState: PropertiesInspectorResizeState = .idle
    ) {
        self.documentFileName = documentFileName
        self.documentLocationSubtitle = documentLocationSubtitle
        self.fullCopyablePath = fullCopyablePath
        self.groups = groups
        self.selectedEntryID = selectedEntryID
        self.inspectorWidth = Self.clampWidth(inspectorWidth)
        self.resizeState = resizeState
    }

    /// Total number of properties across all groups (unfiltered).
    public var totalPropertyCount: Int {
        groups.reduce(0) { $0 + $1.entries.count }
    }

    /// Groups narrowed by `filterQuery` without mutating the underlying properties.
    public var filteredGroups: [PropertiesInspectorGroup] {
        let query = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return groups }

        return groups.compactMap { group in
            if group.title.lowercased().contains(query) {
                return group
            }
            let matchingEntries = group.entries.filter { entry in
                entry.label.lowercased().contains(query)
                    || entry.value.displayText.lowercased().contains(query)
                    || entry.helpDescription.lowercased().contains(query)
            }
            guard !matchingEntries.isEmpty else { return nil }
            return PropertiesInspectorGroup(
                id: group.id,
                title: group.title,
                icon: group.icon,
                entries: matchingEntries
            )
        }
    }

    /// Total number of visible properties matching the active filter.
    public var filteredPropertyCount: Int {
        filteredGroups.reduce(0) { $0 + $1.entries.count }
    }

    /// Currently selected entry driving the contextual help footer.
    public var selectedEntry: PropertiesInspectorEntry? {
        for group in groups {
            if let entry = group.entries.first(where: { $0.id == selectedEntryID }) {
                return entry
            }
        }
        return groups.first?.entries.first
    }

    public func entry(id: String) -> PropertiesInspectorEntry? {
        for group in groups {
            if let entry = group.entries.first(where: { $0.id == id }) {
                return entry
            }
        }
        return nil
    }

    public func selectEntry(_ id: String) {
        guard entry(id: id) != nil else { return }
        selectedEntryID = id
    }

    public func isGroupCollapsed(_ id: PropertiesInspectorGroupID) -> Bool {
        collapsedGroups.contains(id)
    }

    public func toggleGroup(_ id: PropertiesInspectorGroupID) {
        if collapsedGroups.contains(id) {
            collapsedGroups.remove(id)
        } else {
            collapsedGroups.insert(id)
        }
    }

    public func updateChoice(entryID: String, value newValue: String) {
        updateEntry(id: entryID) { entry in
            guard case let .choice(_, options) = entry.value else { return }
            let resolvedOptions = options.contains(newValue) ? options : options + [newValue]
            entry.value = .choice(selected: newValue, options: resolvedOptions)
        }
    }

    public func cycleChoice(entryID: String) {
        guard let current = entry(id: entryID),
              case let .choice(selected, options) = current.value,
              !options.isEmpty else {
            return
        }
        let nextIndex = ((options.firstIndex(of: selected) ?? -1) + 1) % options.count
        updateChoice(entryID: entryID, value: options[nextIndex])
    }

    public func setToggle(entryID: String, isEnabled: Bool) {
        updateEntry(id: entryID) { entry in
            guard case .toggle = entry.value else { return }
            entry.value = .toggle(isEnabled)
        }
    }

    public func toggleBoolean(entryID: String) {
        updateEntry(id: entryID) { entry in
            guard case let .toggle(current) = entry.value else { return }
            entry.value = .toggle(!current)
        }
    }

    public func setInspectorWidth(_ proposed: CGFloat) {
        inspectorWidth = Self.clampWidth(proposed)
    }

    // MARK: - Keyboard divider resizing

    /// Begins a keyboard resize session at the current inspector width.
    public func beginKeyboardResize() {
        guard !isKeyboardResizing else { return }
        keyboardResizeInitialWidth = inspectorWidth
        isKeyboardResizing = true
        resizeState = .idle
    }

    /// Adjusts the inspector width by `delta` points within the supported
    /// width range while a keyboard resize session is active.
    public func adjustKeyboardResize(delta: CGFloat) {
        guard isKeyboardResizing else { return }
        setInspectorWidth(inspectorWidth + delta)
    }

    /// Commits the adjusted width and ends the keyboard resize session.
    public func commitKeyboardResize() {
        guard isKeyboardResizing else { return }
        isKeyboardResizing = false
        keyboardResizeInitialWidth = nil
        resizeState = .idle
    }

    /// Cancels the keyboard resize session and restores the original width.
    public func cancelKeyboardResize() {
        guard isKeyboardResizing else { return }
        if let initial = keyboardResizeInitialWidth {
            setInspectorWidth(initial)
        }
        isKeyboardResizing = false
        keyboardResizeInitialWidth = nil
        resizeState = .idle
    }

    public func copyPath(writeToPasteboard: Bool = true) {
        lastCopiedPath = fullCopyablePath
        if writeToPasteboard {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(fullCopyablePath, forType: .string)
        }
    }

    public func activateLink(entryID: String) {
        guard let target = entry(id: entryID) else { return }
        selectedEntryID = entryID
        onDrillDownLink?(target)
    }

    private func updateEntry(id: String, mutate: (inout PropertiesInspectorEntry) -> Void) {
        for groupIndex in groups.indices {
            if let entryIndex = groups[groupIndex].entries.firstIndex(where: { $0.id == id }) {
                var updatedGroups = groups
                mutate(&updatedGroups[groupIndex].entries[entryIndex])
                groups = updatedGroups
                return
            }
        }
    }

    private static func clampWidth(_ width: CGFloat) -> CGFloat {
        min(maximumWidth, max(minimumWidth, round(width)))
    }

    // MARK: - Empty and production models

    /// Creates an empty Properties inspector model for ordinary sessions.
    /// Unlike `makeOrderModel()`, it carries no sample fixture values.
    public static func makeEmptyModel(
        documentFileName: String = "No Document",
        documentLocationSubtitle: String = "No file selected",
        fullCopyablePath: String = "",
        width: CGFloat = WorkbenchPropertiesModel.defaultWidth,
        resizeState: PropertiesInspectorResizeState = .idle
    ) -> WorkbenchPropertiesModel {
        WorkbenchPropertiesModel(
            documentFileName: documentFileName,
            documentLocationSubtitle: documentLocationSubtitle,
            fullCopyablePath: fullCopyablePath,
            groups: [],
            selectedEntryID: "",
            inspectorWidth: width,
            resizeState: resizeState
        )
    }

    // MARK: - Order.cs 20-entry fixture

    /// Explicit sample fixture creating the canonical 20-property `Order.cs`
    /// inspector model matching Board 07 (`VyIHn`) and Domain 13
    /// (`c4VUEY`/`nKFJN` & `JRV0z`/`VRP4t`). Reference data in this fixture is
    /// intentionally preserved for tests, previews, and reference snapshots;
    /// ordinary sessions never call this factory.
    public static func makeOrderModel(
        width: CGFloat = WorkbenchPropertiesModel.defaultWidth,
        resizeState: PropertiesInspectorResizeState = .idle
    ) -> WorkbenchPropertiesModel {
        let fileGroup = PropertiesInspectorGroup(
            id: .file,
            entries: [
                PropertiesInspectorEntry(
                    id: "file.project",
                    group: .file,
                    label: "Project",
                    value: .link("Harbor.Api"),
                    helpDescription: "The project that owns Order.cs in the current solution."
                ),
                PropertiesInspectorEntry(
                    id: "file.location",
                    group: .file,
                    label: "Location",
                    value: .link("Models/Order.cs"),
                    helpDescription: "Relative path to Order.cs inside Harbor.Api."
                ),
                PropertiesInspectorEntry(
                    id: "file.size",
                    group: .file,
                    label: "Size",
                    value: .plain("22 lines · 524 B"),
                    helpDescription: "Total line count and encoded byte size on disk."
                ),
                PropertiesInspectorEntry(
                    id: "file.modified",
                    group: .file,
                    label: "Modified",
                    value: .plain("12 min ago"),
                    helpDescription: "Last saved modification timestamp for Order.cs."
                ),
            ]
        )

        let editorGroup = PropertiesInspectorGroup(
            id: .editor,
            entries: [
                PropertiesInspectorEntry(
                    id: "editor.language",
                    group: .editor,
                    label: "Language",
                    value: .choice(selected: "C# 13.0", options: ["C# 13.0", "C# 12.0", "C# 11.0"]),
                    helpDescription: "Language version used for syntax highlighting and Roslyn analysis."
                ),
                PropertiesInspectorEntry(
                    id: "editor.encoding",
                    group: .editor,
                    label: "Encoding",
                    value: .choice(selected: "UTF-8", options: ["UTF-8", "UTF-8 with BOM", "UTF-16", "ASCII"]),
                    helpDescription: "Character encoding used when reading and saving Order.cs."
                ),
                PropertiesInspectorEntry(
                    id: "editor.lineEndings",
                    group: .editor,
                    label: "Line endings",
                    value: .choice(selected: "LF", options: ["LF", "CRLF"]),
                    helpDescription: "Line separator written when saving changes to disk."
                ),
                PropertiesInspectorEntry(
                    id: "editor.indentation",
                    group: .editor,
                    label: "Indentation",
                    value: .choice(selected: "4 spaces", options: ["2 spaces", "4 spaces", "Tabs"]),
                    helpDescription: "Indentation style applied when formatting Order.cs."
                ),
            ]
        )

        let buildGroup = PropertiesInspectorGroup(
            id: .build,
            entries: [
                PropertiesInspectorEntry(
                    id: "build.framework",
                    group: .build,
                    label: "Framework",
                    value: .plain(".NET 9.0"),
                    helpDescription: "Target framework moniker configured by Harbor.Api."
                ),
                PropertiesInspectorEntry(
                    id: "build.action",
                    group: .build,
                    label: "Build action",
                    value: .choice(
                        selected: "Compile",
                        options: ["Compile", "Content", "EmbeddedResource", "None"]
                    ),
                    helpDescription: "The C# compiler includes Order.cs\nwhen you build Harbor.Api."
                ),
                PropertiesInspectorEntry(
                    id: "build.copyToOutput",
                    group: .build,
                    label: "Copy to output",
                    value: .choice(selected: "Never", options: ["Never", "PreserveNewest", "Always"]),
                    helpDescription: "Controls whether Order.cs is copied into the build output directory."
                ),
                PropertiesInspectorEntry(
                    id: "build.codeAnalysis",
                    group: .build,
                    label: "Code analysis",
                    value: .toggle(true),
                    helpDescription: "Runs Roslyn analyzers and compiler warnings on Order.cs."
                ),
            ]
        )

        let symbolGroup = PropertiesInspectorGroup(
            id: .symbol,
            entries: [
                PropertiesInspectorEntry(
                    id: "symbol.declaration",
                    group: .symbol,
                    label: "Declaration",
                    value: .plain("sealed record"),
                    helpDescription: "Primary C# symbol declaration at the active caret."
                ),
                PropertiesInspectorEntry(
                    id: "symbol.accessibility",
                    group: .symbol,
                    label: "Accessibility",
                    value: .plain("public"),
                    helpDescription: "Visibility modifier for the Order symbol."
                ),
                PropertiesInspectorEntry(
                    id: "symbol.references",
                    group: .symbol,
                    label: "References",
                    value: .link("12 usages"),
                    helpDescription: "Opens all references to Order across the solution."
                ),
                PropertiesInspectorEntry(
                    id: "symbol.tests",
                    group: .symbol,
                    label: "Tests",
                    value: .statusPass("4 passed"),
                    helpDescription: "Latest unit test results covering Order."
                ),
            ]
        )

        let sourceControlGroup = PropertiesInspectorGroup(
            id: .sourceControl,
            entries: [
                PropertiesInspectorEntry(
                    id: "sourceControl.branch",
                    group: .sourceControl,
                    label: "Branch",
                    value: .link("main"),
                    helpDescription: "Current Git branch checked out for Harbor."
                ),
                PropertiesInspectorEntry(
                    id: "sourceControl.status",
                    group: .sourceControl,
                    label: "Status",
                    value: .statusPass("Unchanged"),
                    helpDescription: "Working tree status for Models/Order.cs."
                ),
                PropertiesInspectorEntry(
                    id: "sourceControl.lastCommit",
                    group: .sourceControl,
                    label: "Last commit",
                    value: .monospacedLink("ab7e581"),
                    helpDescription: "Most recent commit that touched Models/Order.cs."
                ),
                PropertiesInspectorEntry(
                    id: "sourceControl.author",
                    group: .sourceControl,
                    label: "Author",
                    value: .plain("Sam Rivera"),
                    helpDescription: "Author of the most recent commit touching Models/Order.cs."
                ),
            ]
        )

        return WorkbenchPropertiesModel(
            documentFileName: "Order.cs",
            documentLocationSubtitle: "Harbor.Api / Models",
            fullCopyablePath: "Harbor.Api/Models/Order.cs",
            groups: [fileGroup, editorGroup, buildGroup, symbolGroup, sourceControlGroup],
            selectedEntryID: "build.action",
            inspectorWidth: width,
            resizeState: resizeState
        )
    }

    /// Synchronizes an existing properties model to reflect the currently active
    /// `WorkbenchDocument` while preserving inspector width and group collapse
    /// state. Values are derived from real workspace/document metadata only;
    /// optional source-control and symbol data is shown only when a caller
    /// supplies it. With no document selected, previous file details are
    /// cleared (`#772`, `#777`).
    public func sync(
        to document: WorkbenchDocument?,
        workspaceTitle: String,
        branchName: String,
        lastCommit: String? = nil,
        author: String? = nil,
        referenceCount: Int? = nil,
        passingTestCount: Int? = nil
    ) {
        guard let document else {
            documentFileName = workspaceTitle.isEmpty ? "No Document" : workspaceTitle
            documentLocationSubtitle = "No file selected"
            fullCopyablePath = workspaceTitle
            groups = []
            selectedEntryID = ""
            return
        }

        let projectName = document.breadcrumbs.first(where: { $0.icon == .project })?.title
            ?? (workspaceTitle.isEmpty ? "Workspace" : workspaceTitle)
        let folderSegments = document.breadcrumbs
            .filter { $0.icon == .folder }
            .map(\.title)
        let locationComponents = folderSegments + [document.fileName]
        let relativeLocation = locationComponents.joined(separator: "/")
        let subtitleParts = [projectName] + folderSegments

        documentFileName = document.fileName
        documentLocationSubtitle = subtitleParts.joined(separator: " / ")
        fullCopyablePath = document.fileURL?.path ?? "\(projectName)/\(relativeLocation)"

        let lineCount = document.baseline?.lineCount ?? document.codeLines.count
        let byteCount = document.baseline?.data.count ?? document.codeLines.reduce(0) { $0 + $1.text.utf8.count + 1 }
        let symbolTitle = document.breadcrumbs.last(where: { $0.icon == .symbol })?.title
            ?? (document.fileName as NSString).deletingPathExtension
        let trimmedBranch = branchName.trimmingCharacters(in: .whitespacesAndNewlines)

        let fileGroup = PropertiesInspectorGroup(
            id: .file,
            entries: [
                PropertiesInspectorEntry(
                    id: "file.project",
                    group: .file,
                    label: "Project",
                    value: .link(projectName),
                    helpDescription: "The project that owns \(document.fileName) in the current solution."
                ),
                PropertiesInspectorEntry(
                    id: "file.location",
                    group: .file,
                    label: "Location",
                    value: .link(relativeLocation),
                    helpDescription: "Relative path to \(document.fileName) inside \(projectName)."
                ),
                PropertiesInspectorEntry(
                    id: "file.size",
                    group: .file,
                    label: "Size",
                    value: .plain("\(lineCount) lines · \(byteCount) B"),
                    helpDescription: "Total line count and encoded byte size on disk."
                ),
                PropertiesInspectorEntry(
                    id: "file.modified",
                    group: .file,
                    label: "Modified",
                    value: .plain(document.isDirty ? "Unsaved edits" : "Saved"),
                    helpDescription: "Modification status for \(document.fileName)."
                ),
            ]
        )

        let selectedLanguage = document.language.isEmpty ? "Plain Text" : document.language
        var languageOptions = ["C#", "C# 13.0", "JSON", "Markdown", "Swift"]
        if !languageOptions.contains(selectedLanguage) {
            languageOptions.append(selectedLanguage)
        }
        let selectedEncoding = document.encoding.isEmpty ? "UTF-8" : document.encoding
        var encodingOptions = ["UTF-8", "UTF-8 with BOM", "UTF-16", "ASCII"]
        if !encodingOptions.contains(selectedEncoding) {
            encodingOptions.append(selectedEncoding)
        }
        let selectedLineEnding = document.lineEnding.isEmpty ? "LF" : document.lineEnding
        var lineEndingOptions = ["LF", "CRLF", "CR"]
        if !lineEndingOptions.contains(selectedLineEnding) {
            lineEndingOptions.append(selectedLineEnding)
        }
        let selectedIndentation = document.indentationStyle ?? "Not detected"
        var indentationOptions = ["2 spaces", "4 spaces", "Tabs"]
        if !indentationOptions.contains(selectedIndentation) {
            indentationOptions.append(selectedIndentation)
        }

        let editorGroup = PropertiesInspectorGroup(
            id: .editor,
            entries: [
                PropertiesInspectorEntry(
                    id: "editor.language",
                    group: .editor,
                    label: "Language",
                    value: .choice(selected: selectedLanguage, options: languageOptions),
                    helpDescription: "Language mode used for syntax highlighting and analysis."
                ),
                PropertiesInspectorEntry(
                    id: "editor.encoding",
                    group: .editor,
                    label: "Encoding",
                    value: .choice(selected: selectedEncoding, options: encodingOptions),
                    helpDescription: "Character encoding used when reading and saving \(document.fileName)."
                ),
                PropertiesInspectorEntry(
                    id: "editor.lineEndings",
                    group: .editor,
                    label: "Line endings",
                    value: .choice(selected: selectedLineEnding, options: lineEndingOptions),
                    helpDescription: "Line separator written when saving changes to disk."
                ),
                PropertiesInspectorEntry(
                    id: "editor.indentation",
                    group: .editor,
                    label: "Indentation",
                    value: .choice(selected: selectedIndentation, options: indentationOptions),
                    helpDescription: "Indentation style detected in \(document.fileName)."
                ),
            ]
        )

        var buildEntries: [PropertiesInspectorEntry] = []
        if !document.sdkLabel.isEmpty {
            buildEntries.append(
                PropertiesInspectorEntry(
                    id: "build.framework",
                    group: .build,
                    label: "Framework",
                    value: .plain(document.sdkLabel),
                    helpDescription: "Target framework reported for \(document.fileName)."
                )
            )
        }
        let inferredBuildAction = document.inferredBuildAction
        var buildActionOptions = ["Compile", "Content", "EmbeddedResource", "None"]
        if !buildActionOptions.contains(inferredBuildAction) {
            buildActionOptions.append(inferredBuildAction)
        }
        buildEntries.append(
            PropertiesInspectorEntry(
                id: "build.action",
                group: .build,
                label: "Build action",
                value: .choice(selected: inferredBuildAction, options: buildActionOptions),
                helpDescription: "Build action associated with \(document.fileName)."
            )
        )
        buildEntries.append(
            PropertiesInspectorEntry(
                id: "build.copyToOutput",
                group: .build,
                label: "Copy to output",
                value: .choice(selected: "Never", options: ["Never", "PreserveNewest", "Always"]),
                helpDescription: "Controls whether \(document.fileName) is copied into the build output directory."
            )
        )
        buildEntries.append(
            PropertiesInspectorEntry(
                id: "build.codeAnalysis",
                group: .build,
                label: "Code analysis",
                value: .toggle(true),
                helpDescription: "Runs diagnostics and compiler warnings on \(document.fileName)."
            )
        )
        let buildGroup = PropertiesInspectorGroup(id: .build, entries: buildEntries)

        var symbolEntries: [PropertiesInspectorEntry] = [
            PropertiesInspectorEntry(
                id: "symbol.declaration",
                group: .symbol,
                label: "Declaration",
                value: .plain(symbolTitle),
                helpDescription: "Primary symbol declaration at the active caret."
            ),
        ]
        if let accessibility = document.symbolAccessibility {
            symbolEntries.append(
                PropertiesInspectorEntry(
                    id: "symbol.accessibility",
                    group: .symbol,
                    label: "Accessibility",
                    value: .plain(accessibility),
                    helpDescription: "Visibility modifier for \(symbolTitle)."
                )
            )
        }
        if let referenceCount {
            let usageLabel = referenceCount == 1 ? "1 usage" : "\(referenceCount) usages"
            symbolEntries.append(
                PropertiesInspectorEntry(
                    id: "symbol.references",
                    group: .symbol,
                    label: "References",
                    value: .link(usageLabel),
                    helpDescription: "Opens all references to \(symbolTitle) across the solution."
                )
            )
        }
        if let passingTestCount {
            symbolEntries.append(
                PropertiesInspectorEntry(
                    id: "symbol.tests",
                    group: .symbol,
                    label: "Tests",
                    value: .statusPass("\(passingTestCount) passed"),
                    helpDescription: "Latest unit test results covering \(symbolTitle)."
                )
            )
        }
        let symbolGroup = PropertiesInspectorGroup(id: .symbol, entries: symbolEntries)

        var sourceControlEntries: [PropertiesInspectorEntry] = []
        if !trimmedBranch.isEmpty {
            sourceControlEntries.append(
                PropertiesInspectorEntry(
                    id: "sourceControl.branch",
                    group: .sourceControl,
                    label: "Branch",
                    value: .link(trimmedBranch),
                    helpDescription: "Current Git branch checked out for \(projectName)."
                )
            )
        }
        sourceControlEntries.append(
            PropertiesInspectorEntry(
                id: "sourceControl.status",
                group: .sourceControl,
                label: "Status",
                value: .statusPass(document.isDirty ? "Modified" : "Unchanged"),
                helpDescription: "Working tree status for \(relativeLocation)."
            )
        )
        if let lastCommit = lastCommit?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lastCommit.isEmpty {
            sourceControlEntries.append(
                PropertiesInspectorEntry(
                    id: "sourceControl.lastCommit",
                    group: .sourceControl,
                    label: "Last commit",
                    value: .monospacedLink(lastCommit),
                    helpDescription: "Most recent commit that touched \(relativeLocation)."
                )
            )
        }
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            sourceControlEntries.append(
                PropertiesInspectorEntry(
                    id: "sourceControl.author",
                    group: .sourceControl,
                    label: "Author",
                    value: .plain(author),
                    helpDescription: "Author of the most recent commit touching \(relativeLocation)."
                )
            )
        }
        let sourceControlGroup = PropertiesInspectorGroup(
            id: .sourceControl,
            entries: sourceControlEntries
        )

        groups = [fileGroup, editorGroup, buildGroup, symbolGroup, sourceControlGroup]
        if !groups.contains(where: { $0.entries.contains(where: { $0.id == selectedEntryID }) }) {
            selectedEntryID = groups.flatMap(\.entries).first?.id ?? ""
        }
    }
}
