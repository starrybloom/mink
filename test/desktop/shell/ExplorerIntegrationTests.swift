import Foundation
import MinkFeatures
import MinkShell
import Testing

@MainActor
@Suite("Live Explorer visits")
struct ExplorerIntegrationTests {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func settle(_ model: WorkbenchViewModel) async throws {
        for _ in 0..<500 where model.isExplorerLoading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isExplorerLoading)
    }

    @Test("Only expanded directories load, with stable sibling order, links and local failures")
    func lazyBranches() async throws {
        let fm = FileManager.default
        let root = try fixture()
        defer { try? fm.removeItem(at: root) }
        let good = root.appendingPathComponent("Good")
        let gone = root.appendingPathComponent("Gone")
        for dir in [gone, good] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
        try fm.createSymbolicLink(at: good.appendingPathComponent("Back"), withDestinationURL: root)
        let state = DesktopShellState(openingMode: .asynchronous)
        #expect(await state.openWorkspaceAsync(at: root.path, kind: .folder))
        let vm = state.workbenchViewModel
        #expect(vm.solutionTree[0].children.allSatisfy { $0.children.isEmpty })
        try fm.removeItem(at: gone)
        for name in ["Z.cs", "a.cs"] { try Data().write(to: good.appendingPathComponent(name)) }
        for id in ["file.Gone", "file.Good"] { vm.setNodeExpanded(true, nodeId: id) }
        try await settle(vm)
        let children = vm.solutionTree[0].children
        #expect(children[0].badge == "Unavailable")
        #expect(children[1].children.map(\.name) == ["a.cs", "Back", "Z.cs"])
        #expect(children[1].children.first { $0.name == "Back" }?.isExpandable == false)
        vm.setNodeExpanded(false, nodeId: "file.Good")
        #expect(vm.visibleTreeNodes(for: .solutionView).count == 3)
    }

    @Test("Folder refresh preserves other view, surviving parents and open documents")
    func refresh() async throws {
        let fm = FileManager.default
        let root = try fixture()
        defer { try? fm.removeItem(at: root) }
        let sub = root.appendingPathComponent("Src")
        try fm.createDirectory(at: sub, withIntermediateDirectories: false)
        let extra = sub.appendingPathComponent("Notes.md")
        try Data().write(to: extra)
        let project = root.appendingPathComponent("App.csproj")
        try Data("<Project/>".utf8).write(to: project)
        let sln = root.appendingPathComponent("Selected.slnx")
        try Data("<Solution><Project Path=\"App.csproj\"/></Solution>".utf8).write(to: sln)
        let state = DesktopShellState(openingMode: .asynchronous)
        #expect(await state.openWorkspaceAsync(at: sln.path, kind: .solution))
        let vm = state.workbenchViewModel
        let selected = try #require(vm.solutionTree.first?.children.first)
        #expect(vm.solutionTree[0].children.count == 1)
        vm.highlightExplorerNode(selected.id)
        vm.setNodeExpanded(true, nodeId: selected.id)
        try await settle(vm)
        let before = vm.solutionTree
        vm.setExplorerMode(.fileView)
        vm.setNodeExpanded(true, nodeId: "file.Src")
        try await settle(vm)
        vm.selectNode("file.Src/Notes.md")
        await vm.pendingDocumentLoad?.value
        try fm.removeItem(at: extra)
        vm.refreshExplorer()
        try await settle(vm)
        #expect(vm.selectedNodeId(for: .fileView) == "file.Src")
        #expect(vm.isNodeExpanded("file.Src"))
        #expect(vm.activeDocument?.fileName == "Notes.md")
        vm.setExplorerMode(.solutionView)
        #expect(vm.solutionTree == before)
        #expect(vm.selectedNodeId(for: .solutionView) == selected.id)
    }

    @Test("Malformed XML exposes the document and retries without committing partial membership")
    func retrySolution() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Broken.slnx")
        try Data("<Solution><Project Path='App.csproj'/>".utf8).write(to: url)
        let state = DesktopShellState(openingMode: .asynchronous)
        #expect(await state.openWorkspaceAsync(at: url.path, kind: .solution) == false)
        #expect(state.fileAccessFailure?.diagnosticDetail?.contains("Broken.slnx") == true)
        #expect(state.workbenchViewModel.solutionTree.isEmpty)
        try Data("<Solution/>".utf8).write(to: url)
        #expect(await state.retryFileAccessFailureAsync())
        #expect(state.workbenchViewModel.solutionTree.first?.children.isEmpty == true)
    }

    @Test("Direct project stays independent of sibling projects and solutions after refresh",
          arguments: ["csproj", "fsproj", "vbproj"])
    func project(_ ext: String) async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Chosen." + ext)
        try Data("<Project><PropertyGroup><TargetFrameworks>net8.0;net9.0</TargetFrameworks></PropertyGroup></Project>".utf8).write(to: url)
        for name in ["Other.csproj", "Other.sln"] { try Data().write(to: root.appendingPathComponent(name)) }
        let state = DesktopShellState(openingMode: .asynchronous)
        #expect(await state.launchAsync(request: .workspace(path: url.path)))
        let vm = state.workbenchViewModel
        vm.refreshExplorer()
        try await settle(vm)
        #expect(vm.workspaceLocationPath == url.path)
        let project = try #require(vm.solutionTree.first)
        #expect(project.name == "Chosen")
        #expect(project.children.contains { $0.name.contains("net8.0") && $0.name.contains("net9.0") })
        #expect(!project.children.contains { $0.name.hasPrefix("Other") })
    }
}
