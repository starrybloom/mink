import Foundation
import MinkFeatures

/// Only successful opens are durable. Availability and display labels belong to this session.
@MainActor
public final class WorkspaceHistory {
    static let key = "mink.home.workspaceHistory.v1"
    private let defaults: UserDefaults

    private struct Entry: Codable {
        let id: UUID
        let path: String
        let kind: RecentWorkspace.Kind
        let opened: Date

        var workspace: RecentWorkspace {
            let url = URL(fileURLWithPath: path, isDirectory: kind == .folder)
            let parent = kind == .folder ? path : url.deletingLastPathComponent().path
            return RecentWorkspace(
                id: id, name: url.lastPathComponent.isEmpty ? path : url.lastPathComponent,
                displayPath: (parent as NSString).abbreviatingWithTildeInPath,
                fullPath: path, kind: kind,
                lastOpenedLabel: opened.formatted(date: .numeric, time: .omitted)
            )
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func read() -> [Entry]? {
        guard defaults.object(forKey: Self.key) != nil else { return [] }
        guard let data = defaults.data(forKey: Self.key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data),
              entries.allSatisfy({ $0.path.hasPrefix("/") }),
              Set(entries.map(\.id)).count == entries.count else { return nil }
        return entries
    }

    private func save(_ entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func restore(into home: HomeViewModel) {
        guard let entries = read() else {
            home.historyState = .unavailable
            return
        }
        home.recents = entries.map(\.workspace)
        home.historyState = .loaded
    }

    func record(_ url: URL, kind: RecentWorkspace.Kind, in home: HomeViewModel) {
        let path = url.standardizedFileURL.path
        var entries = read() ?? []
        let id = home.recents.first {
            $0.kind == kind && ($0.fullPath as NSString).expandingTildeInPath == path
        }?.id ?? entries.first { $0.path == path && $0.kind == kind }?.id ?? UUID()
        let entry = Entry(id: id, path: path, kind: kind, opened: Date())
        entries.removeAll { $0.id == id || ($0.path == path && $0.kind == kind) }
        entries.insert(entry, at: 0)
        save(entries)
        var row = entry.workspace
        row.isPinned = home.recents.first { $0.id == id }?.isPinned ?? false
        row.lastOpenedLabel = "Just now"
        home.recents = [row] + home.recents.filter { $0.id != id && !($0.kind == kind && $0.fullPath == path) }
        home.historyState = .loaded
    }

    func remove(_ rows: [RecentWorkspace]) {
        let ids = Set(rows.map(\.id))
        if let entries = read() { save(entries.filter { !ids.contains($0.id) }) }
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
