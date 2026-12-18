import Foundation
import MinkFeatures

/// One file-backed tab remembered for a workspace session (#23).
///
/// Only lightweight editor context is stored here. Unsaved document text lives
/// in the separate recoverable-draft store so ordinary session restoration is
/// never confused with an unsaved recovery decision.
public struct WorkspaceDocumentSession: Codable, Equatable, Sendable {
    public let documentID: String
    /// Standardized absolute file path used to match the tab when the workspace
    /// is opened again.
    public let path: String
    public let cursorLine: Int
    public let cursorColumn: Int
    public let selection: WorkbenchSelection?
    public let scrollOffset: Double
    public let isPinned: Bool

    public init(
        documentID: String,
        path: String,
        cursorLine: Int = 1,
        cursorColumn: Int = 1,
        selection: WorkbenchSelection? = nil,
        scrollOffset: Double = 0,
        isPinned: Bool = false
    ) {
        self.documentID = documentID
        self.path = path
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.selection = selection
        self.scrollOffset = scrollOffset
        self.isPinned = isPinned
    }
}

/// Saved editing context for one workspace: tab order, active tab and per-tab
/// caret/selection positions.
public struct WorkspaceSessionSnapshot: Codable, Equatable, Sendable {
    public let tabs: [WorkspaceDocumentSession]
    public let activeDocumentPath: String?

    public init(
        tabs: [WorkspaceDocumentSession],
        activeDocumentPath: String? = nil
    ) {
        self.tabs = tabs
        self.activeDocumentPath = activeDocumentPath
    }
}

/// Independent keys keep a change in one window from overwriting other workspaces.
@MainActor
public final class WorkspaceSessionStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(_ path: String) -> String {
        "mink.workspaceSessions.v1." + URL(fileURLWithPath: path).standardizedFileURL.path
    }

    public func snapshot(for workspacePath: String) -> WorkspaceSessionSnapshot? {
        guard let data = defaults.data(forKey: key(workspacePath)) else { return nil }
        return try? JSONDecoder().decode(WorkspaceSessionSnapshot.self, from: data)
    }

    public func save(_ snapshot: WorkspaceSessionSnapshot, for workspacePath: String) {
        let key = key(workspacePath)
        if snapshot.tabs.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(snapshot), defaults.data(forKey: key) != data {
            defaults.set(data, forKey: key)
        }
    }
}
