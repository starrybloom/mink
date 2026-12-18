import Foundation
import MinkFeatures
@testable import MinkShell
import Testing

@MainActor
@Suite("Persistent workspace sessions")
struct WorkspaceHistoryTests {
    private func session(_ defaults: UserDefaults) -> DesktopShellState {
        DesktopShellState(
            homeViewModel: HomeViewModel(pinStore: UserDefaultsHomePinStore(defaults: defaults)),
            openingMode: .asynchronous, history: WorkspaceHistory(defaults: defaults),
            preferences: DesktopPreferencesStore(defaults: defaults)
        )
    }

    @Test("Only successful visits update history, and remove and clear survive relaunch")
    func historyAcrossLaunches() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let a = root.appendingPathComponent("first/Notes")
        let b = root.appendingPathComponent("second/Notes")
        for folder in [a, b] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let state = session(defaults)
        #expect(await state.openWorkspaceAsync(at: a.path, kind: .folder))
        let first = try #require(state.homeViewModel.recents.first)
        state.homeViewModel.togglePin(for: first.id)
        #expect(await state.openWorkspaceAsync(at: b.path, kind: .folder))
        #expect(await state.openWorkspaceAsync(at: a.path + "/../Notes/", kind: .folder))
        #expect(state.homeViewModel.recents.first?.isPinned == true)
        let reopened = session(defaults)
        let home = reopened.homeViewModel
        #expect(home.recents.map(\.fullPath) == [a.path, b.path])
        #expect(home.recents.first?.id == first.id)
        #expect(Set(home.recents.map(\.displayPath)).count == 2)
        #expect(await reopened.openWorkspaceAsync(at: root.path + "/Missing", kind: .folder) == false)
        #expect(home.recents.map(\.fullPath) == [a.path, b.path])
        reopened.dismissFileAccessFailure()
        home.selectedWorkspaceID = first.id
        home.removeWorkspace(id: first.id)
        #expect(home.selectedWorkspaceID == home.recents.first?.id)
        #expect(session(defaults).homeViewModel.recents.map(\.fullPath) == [b.path])
        home.requestClearRecentHistory()
        home.cancelClearRecentHistory()
        #expect(session(defaults).homeViewModel.recents.count == 1)
        home.requestClearRecentHistory()
        home.confirmClearRecentHistory()
        #expect(session(defaults).homeViewModel.recents.isEmpty)
        #expect(state.surface == .workbench)
        #expect(FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
    }

    @Test("Return retries a restored location without browsing its parent when the folder becomes a file")
    func reconnectedFolder() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = session(defaults)
        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        state.closeWorkspace()
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder) == false)
        #expect(state.surface == .home)
        let home = state.homeViewModel
        let row = try #require(home.recents.first)
        #expect(row.isUnavailable)
        state.dismissFileAccessFailure()
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        home.selectedWorkspaceID = row.id
        #expect(home.openSelectedWorkspace())
        for _ in 0..<200 where state.workspaceOpeningSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceLocationPath == folder.path)
        #expect(home.recents.count == 1)
        #expect(home.recents.first?.isUnavailable == false)
    }

    @Test("A damaged history recovers on success and keeps projects distinct from folders")
    func corruptHistory() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = folder.appendingPathComponent("Example.csproj")
        try Data("<Project/>".utf8).write(to: project)
        defaults.set(Data([0xff]), forKey: WorkspaceHistory.key)
        let state = session(defaults)
        #expect(state.homeViewModel.historyState.isUnavailable)
        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        #expect(state.homeViewModel.historyState.isLoaded)
        state.workbenchViewModel.stepEditorZoom(delta: 10)
        #expect(await state.openWorkspaceAsync(at: project.path, kind: .project))
        #expect(state.workbenchViewModel.editorZoomPercent == 110)
        let next = session(defaults)
        #expect(next.homeViewModel.recents.map(\.kind) == [.project, .folder])
        #expect(next.workbenchViewModel.editorZoomPercent == 110)
    }
}
