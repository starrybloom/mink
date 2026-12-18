import CoreGraphics
import Foundation
@testable import MinkFeatures
import Testing

/// Reveal active document in Explorer coverage (`#16`).
@Suite("Explorer reveal active document (#16)")
@MainActor
struct ExplorerRevealTests {
    // MARK: - Helpers

    private static func breadcrumbs(
        _ items: [(BreadcrumbSegment.Icon, String)]
    ) -> [BreadcrumbSegment] {
        items.enumerated().map { index, item in
            BreadcrumbSegment(
                id: "breadcrumb-\(index)",
                icon: item.0,
                title: item.1,
                isCurrent: index == items.count - 1
            )
        }
    }

    private static func document(
        id: String,
        fileName: String,
        path: String? = nil,
        breadcrumbs: [(BreadcrumbSegment.Icon, String)] = []
    ) -> WorkbenchDocument {
        var document = WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: fileName.hasSuffix(".json") ? .braces : .csharp,
            breadcrumbs: Self.breadcrumbs(breadcrumbs)
        )
        if let path {
            document.fileURL = URL(fileURLWithPath: path)
        }
        return document
    }

    private static func fileNode(
        id: String,
        name: String,
        documentId: String,
        depth: Int
    ) -> WorkspaceTreeNode {
        WorkspaceTreeNode(
            id: id,
            name: name,
            iconKind: .csharp,
            tint: .csharp,
            depth: depth,
            documentId: documentId
        )
    }

    private static func waitForExplorerSelection(
        _ viewModel: WorkbenchViewModel,
        expected nodeID: String
    ) async {
        for _ in 0..<1_000 {
            if viewModel.selectedNodeId(for: viewModel.explorerMode) == nodeID {
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    // MARK: - Loaded trees

    @Test("Reveal expands only necessary ancestors and selects the matching row without opening files")
    func expandsAncestorsAndSelectsWithoutOpening() async throws {
        let filePath = "/repo/src/Models/Order.cs"
        let fileNode = Self.fileNode(
            id: "src.models.order",
            name: "Order.cs",
            documentId: filePath,
            depth: 3
        )
        let models = WorkspaceTreeNode(
            id: "src.models",
            name: "Models",
            iconKind: .folder,
            depth: 2,
            isExpanded: false,
            children: [fileNode]
        )
        let src = WorkspaceTreeNode(
            id: "src",
            name: "src",
            iconKind: .folder,
            depth: 1,
            isExpanded: true,
            children: [models]
        )
        let other = WorkspaceTreeNode(
            id: "tests",
            name: "tests",
            iconKind: .folder,
            depth: 1,
            isExpanded: false
        )
        let root = WorkspaceTreeNode(
            id: "root",
            name: "Repo",
            iconKind: .folderOpen,
            depth: 0,
            isExpanded: true,
            children: [src, other]
        )

        let document = Self.document(
            id: filePath,
            fileName: "Order.cs",
            path: filePath,
            breadcrumbs: [(.project, "Repo"), (.folder, "Models"), (.fileCode, "Order.cs")]
        )
        let vm = WorkbenchViewModel()
        vm.configureWorkspace(
            solutionTree: [root],
            fileTree: [],
            documents: [filePath: document]
        )
        vm.openDocument(filePath)
        vm.highlightExplorerNode("root")
        vm.isSidebarVisible = false
        vm.fileFilter = "does-not-match"

        let revealed = await vm.revealActiveDocumentAndWait()
        #expect(revealed)
        #expect(vm.selectedNodeId(for: .solutionView) == "src.models.order")
        #expect(vm.isNodeExpanded("src.models", in: .solutionView))
        #expect(vm.isNodeExpanded("src", in: .solutionView))
        // Only ancestors on the target path are expanded; collapsed siblings stay closed.
        #expect(!vm.isNodeExpanded("tests", in: .solutionView))
        #expect(vm.fileFilter.isEmpty)
        #expect(vm.isSidebarVisible)
        #expect(vm.visibleTreeNodes(for: .solutionView).contains { $0.id == "src.models.order" })
        // Reveal never opens or duplicates documents and keeps the active tab.
        #expect(vm.openDocumentIds == [filePath])
        #expect(vm.activeDocumentId == filePath)
    }

    @Test("Two identically named files resolve by full location and outside files leave selection unchanged")
    func duplicateFileNamesResolveByFullPath() async throws {
        let alphaPath = "/repo/Alpha/Program.cs"
        let betaPath = "/repo/Beta/Program.cs"
        let outsidePath = "/repo/Outside/Program.cs"

        let alphaProject = WorkspaceTreeNode(
            id: "project.alpha",
            name: "Alpha",
            iconKind: .project,
            depth: 1,
            isExpanded: true,
            children: [
                Self.fileNode(
                    id: "alpha.program",
                    name: "Program.cs",
                    documentId: alphaPath,
                    depth: 2
                ),
            ]
        )
        let betaProject = WorkspaceTreeNode(
            id: "project.beta",
            name: "Beta",
            iconKind: .project,
            depth: 1,
            isExpanded: false,
            children: [
                Self.fileNode(
                    id: "beta.program",
                    name: "Program.cs",
                    documentId: betaPath,
                    depth: 2
                ),
            ]
        )
        let root = WorkspaceTreeNode(
            id: "root",
            name: "Repo",
            iconKind: .solution,
            depth: 0,
            isExpanded: true,
            children: [alphaProject, betaProject]
        )

        let alpha = Self.document(
            id: alphaPath,
            fileName: "Program.cs",
            path: alphaPath,
            breadcrumbs: [(.project, "Alpha"), (.fileCode, "Program.cs")]
        )
        let beta = Self.document(
            id: betaPath,
            fileName: "Program.cs",
            path: betaPath,
            breadcrumbs: [(.project, "Beta"), (.fileCode, "Program.cs")]
        )
        let outside = Self.document(
            id: outsidePath,
            fileName: "Program.cs",
            path: outsidePath,
            breadcrumbs: [(.project, "Outside"), (.fileCode, "Program.cs")]
        )

        let vm = WorkbenchViewModel()
        vm.configureWorkspace(
            solutionTree: [root],
            fileTree: [],
            documents: [alphaPath: alpha, betaPath: beta, outsidePath: outside]
        )

        vm.openDocument(betaPath)
        #expect(await vm.revealActiveDocumentAndWait())
        #expect(vm.selectedNodeId(for: .solutionView) == "beta.program")
        #expect(vm.isNodeExpanded("project.beta", in: .solutionView))

        vm.openDocument(alphaPath)
        #expect(await vm.revealActiveDocumentAndWait())
        #expect(vm.selectedNodeId(for: .solutionView) == "alpha.program")

        // An outside document cannot select either same-named row.
        vm.openDocument(outsidePath)
        let selectionBefore = vm.selectedNodeId(for: .solutionView)
        let openBefore = vm.openDocumentIds
        let revealedOutside = await vm.revealActiveDocumentAndWait()
        #expect(!revealedOutside)
        #expect(vm.selectedNodeId(for: .solutionView) == selectionBefore)
        #expect(vm.openDocumentIds == openBefore)
    }

    @Test("Duplicate rows for one shared location select the project group matching document context")
    func duplicateLogicalGroupsUseProjectContext() async throws {
        let sharedPath = "/repo/Shared/Order.cs"
        let firstFolder = WorkspaceTreeNode(
            id: "first.shared",
            name: "Shared",
            iconKind: .folder,
            depth: 2,
            isExpanded: false,
            children: [
                Self.fileNode(
                    id: "first.order",
                    name: "Order.cs",
                    documentId: sharedPath,
                    depth: 3
                ),
            ]
        )
        let firstProject = WorkspaceTreeNode(
            id: "project.first",
            name: "ProjectA",
            iconKind: .project,
            depth: 1,
            isExpanded: false,
            children: [firstFolder]
        )
        let secondFolder = WorkspaceTreeNode(
            id: "second.shared",
            name: "Shared",
            iconKind: .folder,
            depth: 2,
            isExpanded: false,
            children: [
                Self.fileNode(
                    id: "second.order",
                    name: "Order.cs",
                    documentId: sharedPath,
                    depth: 3
                ),
            ]
        )
        let secondProject = WorkspaceTreeNode(
            id: "project.second",
            name: "ProjectB",
            iconKind: .project,
            depth: 1,
            isExpanded: false,
            children: [secondFolder]
        )
        let root = WorkspaceTreeNode(
            id: "root",
            name: "Repo",
            iconKind: .solution,
            depth: 0,
            isExpanded: true,
            children: [firstProject, secondProject]
        )

        let document = Self.document(
            id: sharedPath,
            fileName: "Order.cs",
            path: sharedPath,
            breadcrumbs: [
                (.project, "ProjectB"),
                (.folder, "Shared"),
                (.fileCode, "Order.cs"),
            ]
        )
        let vm = WorkbenchViewModel()
        vm.configureWorkspace(
            solutionTree: [root],
            fileTree: [],
            documents: [sharedPath: document]
        )
        vm.openDocument(sharedPath)

        #expect(await vm.revealActiveDocumentAndWait())
        #expect(vm.selectedNodeId(for: .solutionView) == "second.order")
        #expect(vm.isNodeExpanded("project.second", in: .solutionView))
        #expect(vm.isNodeExpanded("second.shared", in: .solutionView))
        #expect(!vm.isNodeExpanded("project.first", in: .solutionView))
    }

    @Test("Legacy basename document IDs resolve by breadcrumb folder context instead of the first same-name row")
    func legacyBasenameRowsUseFolderContext() async throws {
        let modelsNode = Self.fileNode(
            id: "solution.Models.Order.cs",
            name: "Order.cs",
            documentId: "Order.cs",
            depth: 3
        )
        let contractsNode = Self.fileNode(
            id: "solution.Contracts.Order.cs",
            name: "Order.cs",
            documentId: "Order.cs",
            depth: 3
        )
        let baseProject = WorkspaceTreeNode(
            id: "solution.Harbor.Api",
            name: "Harbor.Api",
            iconKind: .project,
            depth: 1,
            isExpanded: true,
            children: [
                WorkspaceTreeNode(
                    id: "solution.Models",
                    name: "Models",
                    iconKind: .folder,
                    depth: 2,
                    children: [modelsNode]
                ),
                WorkspaceTreeNode(
                    id: "solution.Contracts",
                    name: "Contracts",
                    iconKind: .folder,
                    depth: 2,
                    children: [contractsNode]
                ),
            ]
        )
        let root = WorkspaceTreeNode(
            id: "solution.Harbor",
            name: "Harbor",
            iconKind: .solution,
            depth: 0,
            isExpanded: true,
            children: [baseProject]
        )

        let modelsDocument = Self.document(
            id: "Models/Order.cs",
            fileName: "Order.cs",
            breadcrumbs: [
                (.project, "Harbor.Api"),
                (.folder, "Models"),
                (.fileCode, "Order.cs"),
            ]
        )
        let contractsDocument = Self.document(
            id: "Contracts/Order.cs",
            fileName: "Order.cs",
            breadcrumbs: [
                (.project, "Harbor.Api"),
                (.folder, "Contracts"),
                (.fileCode, "Order.cs"),
            ]
        )
        let vm = WorkbenchViewModel()
        vm.configureWorkspace(
            solutionTree: [root],
            fileTree: [],
            documents: [
                "Models/Order.cs": modelsDocument,
                "Contracts/Order.cs": contractsDocument,
            ]
        )

        vm.openDocument("Contracts/Order.cs")
        #expect(await vm.revealActiveDocumentAndWait())
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Contracts.Order.cs")

        let selectionBefore = vm.selectedNodeId(for: .solutionView)
        vm.openDocument("Models/Order.cs")
        #expect(await vm.revealActiveDocumentAndWait())
        #expect(vm.selectedNodeId(for: .solutionView) == "solution.Models.Order.cs")
        #expect(vm.selectedNodeId(for: .solutionView) != selectionBefore)
    }

    // MARK: - Lazy loading

    @Test("Reveal expands a lazy project group asynchronously and selects its file")
    func lazyProjectGroupReveal() async throws {
        let projectPath = "/repo/Api/Api.csproj"
        let filePath = "/repo/Api/Models/Order.cs"
        let childID = "\(projectPath):project.file.\(filePath)"

        var project = WorkspaceTreeNode(
            id: projectPath,
            name: "Api",
            iconKind: .project,
            depth: 1,
            isExpanded: false
        )
        project.branchURL = URL(fileURLWithPath: projectPath, isDirectory: false)
        let root = WorkspaceTreeNode(
            id: "root",
            name: "Repo",
            iconKind: .solution,
            depth: 0,
            isExpanded: true,
            children: [project]
        )

        let document = Self.document(
            id: filePath,
            fileName: "Order.cs",
            path: filePath,
            breadcrumbs: [(.project, "Api"), (.folder, "Models"), (.fileCode, "Order.cs")]
        )
        let childNode = WorkspaceTreeNode(
            id: childID,
            name: "Order.cs",
            iconKind: .csharp,
            tint: .csharp,
            depth: 2,
            documentId: filePath
        )

        let vm = WorkbenchViewModel()
        vm.workspaceLocationPath = "/repo/Repo.sln"
        vm.configureWorkspace(
            solutionTree: [root],
            fileTree: [],
            documents: [filePath: document]
        )
        vm.openDocument(filePath)
        vm.explorerLoader = { _, parent in
            guard parent?.id == projectPath else { return ([], [:]) }
            return ([childNode], [:])
        }

        // The synchronous entry point launches a task for lazy branches.
        vm.revealActiveDocument()
        await Self.waitForExplorerSelection(vm, expected: childID)

        #expect(vm.isNodeExpanded(projectPath, in: .solutionView))
        #expect(vm.selectedNodeId(for: .solutionView) == childID)
        #expect(vm.visibleTreeNodes(for: .solutionView).contains { $0.id == childID })
        #expect(vm.openDocumentIds == [filePath])
        #expect(vm.activeDocumentId == filePath)
    }

    @Test("Reveal expands nested lazy folders, matches relative file IDs by workspace location, and clears a hiding filter")
    func nestedLazyFoldersAndFileViewIdentity() async throws {
        let rootPath = "/repo"
        let filePath = "/repo/src/Models/Order.cs"

        var srcFolder = WorkspaceTreeNode(
            id: "file.src",
            name: "src",
            iconKind: .folder,
            depth: 1
        )
        srcFolder.branchURL = URL(fileURLWithPath: "/repo/src", isDirectory: true)
        let root = WorkspaceTreeNode(
            id: "file.root",
            name: "repo",
            iconKind: .folderOpen,
            depth: 0,
            isExpanded: true,
            children: [srcFolder]
        )
        let modelsFolder = {
            var folder = WorkspaceTreeNode(
                id: "file.src/Models",
                name: "Models",
                iconKind: .folder,
                depth: 2
            )
            folder.branchURL = URL(fileURLWithPath: "/repo/src/Models", isDirectory: true)
            return folder
        }()
        let fileNode = WorkspaceTreeNode(
            id: "file.src/Models/Order.cs",
            name: "Order.cs",
            iconKind: .csharp,
            tint: .csharp,
            depth: 3,
            documentId: "file.src/Models/Order.cs"
        )

        let document = Self.document(
            id: "file.src/Models/Order.cs",
            fileName: "Order.cs",
            path: filePath,
            breadcrumbs: [
                (.project, "repo"),
                (.folder, "src"),
                (.folder, "Models"),
                (.fileCode, "Order.cs"),
            ]
        )
        let vm = WorkbenchViewModel()
        vm.workspaceLocationPath = rootPath
        vm.setExplorerMode(.fileView)
        vm.configureWorkspace(
            solutionTree: [],
            fileTree: [root],
            documents: ["file.src/Models/Order.cs": document]
        )
        vm.openDocument("file.src/Models/Order.cs")
        vm.fileFilter = "no-match"
        vm.explorerLoader = { _, parent in
            if parent?.id == "file.src" {
                return ([modelsFolder], [:])
            }
            if parent?.id == "file.src/Models" {
                return ([fileNode], [:])
            }
            return ([], [:])
        }

        #expect(await vm.revealActiveDocumentAndWait())
        #expect(vm.isNodeExpanded("file.src", in: .fileView))
        #expect(vm.isNodeExpanded("file.src/Models", in: .fileView))
        #expect(vm.selectedNodeId(for: .fileView) == "file.src/Models/Order.cs")
        #expect(vm.fileFilter.isEmpty)
        #expect(vm.visibleTreeNodes(for: .fileView).contains {
            $0.id == "file.src/Models/Order.cs"
        })
        #expect(vm.openDocumentIds == ["file.src/Models/Order.cs"])
    }

    // MARK: - Sidebar entry point

    @Test("Sidebar exposes a discoverable Reveal in Explorer button")
    func sidebarExposesRevealButton() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        let elements = AccessibilityAuditHelper.audit(
            WorkbenchNavigatorSidebarView(viewModel: vm),
            size: CGSize(width: 264, height: 760)
        )
        let revealButton = try #require(
            elements.first { $0.identifier == "workbench.sidebar.reveal" }
        )
        #expect(revealButton.label == "Reveal in Explorer")
    }
}
