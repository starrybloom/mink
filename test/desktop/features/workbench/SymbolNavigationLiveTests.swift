import Foundation
@testable import MinkFeatures
import Testing

@MainActor
struct SymbolNavigationLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MINK_TEST_ROSLYN"] == "1"))
    func liveDefinitionHistoryImplementationTypeAndPeek() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let large = ProcessInfo.processInfo.environment["MINK_TEST_LARGE_SOLUTION"] == "1"
        let project = root.appendingPathComponent(large ? "Example.slnx" : "Example.csproj")
        let library = root.appendingPathComponent("Example.csproj")
        try """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup><TargetFramework>netstandard2.1</TargetFramework></PropertyGroup>
          <ItemGroup><Compile Remove="Clients/**/*.cs" /></ItemGroup>
        </Project>
        """.write(to: library, atomically: true, encoding: .utf8)

        let models = root.appendingPathComponent("Models", isDirectory: true)
        let repositories = root.appendingPathComponent("Repositories", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        let services = root.appendingPathComponent("Services", isDirectory: true)
        for directory in [models, repositories, data, services] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let orderFile = models.appendingPathComponent("Order.cs")
        let repositoryFile = repositories.appendingPathComponent("IOrderRepository.cs")
        let sqlRepositoryFile = data.appendingPathComponent("SqlOrderRepository.cs")
        let cachedRepositoryFile = data.appendingPathComponent("CachedOrderRepository.cs")
        let serviceFile = services.appendingPathComponent("OrderService.cs")

        let orderSource = """
        namespace Harbor.Core.Models
        {
            public class Order
            {
                public int Id { get; set; }
            }
        }
        """
        let repositorySource = """
        using System;
        using System.Threading.Tasks;
        using Harbor.Core.Models;
        namespace Harbor.Core.Repositories
        {
            public interface IOrderRepository
            {
                Task<Order?> FindAsync(Guid id);
            }
        }
        """
        let sqlRepositorySource = """
        using System;
        using System.Threading.Tasks;
        using Harbor.Core.Models;
        using Harbor.Core.Repositories;
        namespace Harbor.Data
        {
            public class SqlOrderRepository : IOrderRepository
            {
                public Task<Order?> FindAsync(Guid id) => Task.FromResult<Order?>(null);
            }
        }
        """
        let cachedRepositorySource = """
        using System;
        using System.Threading.Tasks;
        using Harbor.Core.Models;
        using Harbor.Core.Repositories;
        namespace Harbor.Api
        {
            public class CachedOrderRepository : IOrderRepository
            {
                public Task<Order?> FindAsync(Guid id) => Task.FromResult<Order?>(null);
            }
        }
        """
        let serviceSource = """
        using System;
        using System.Threading.Tasks;
        using Harbor.Core.Models;
        using Harbor.Core.Repositories;
        namespace Harbor.Api.Services
        {
            public class OrderService
            {
                private readonly IOrderRepository _repository;
                public OrderService(IOrderRepository repository) { _repository = repository; }
                public async Task<Order?> GetOrderAsync(Guid id)
                {
                    var order = await _repository.FindAsync(id);
                    return order;
                }
            }
        }
        """
        try orderSource.write(to: orderFile, atomically: true, encoding: .utf8)
        try repositorySource.write(to: repositoryFile, atomically: true, encoding: .utf8)
        try sqlRepositorySource.write(to: sqlRepositoryFile, atomically: true, encoding: .utf8)
        try cachedRepositorySource.write(to: cachedRepositoryFile, atomically: true, encoding: .utf8)
        try serviceSource.write(to: serviceFile, atomically: true, encoding: .utf8)

        if large { try writeClientProjects(in: root, solutionFile: project) }
        var start = ContinuousClock.now
        func measure(_ action: String) {
            if large { print("Large solution \(action): \(start.duration(to: .now))") }
            start = .now
        }
        let model = WorkbenchViewModel()
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: [project.path]))
        model.configureWorkspaceTools(path: root.path, selectedPath: project.path, storageDir: root.path,
                                      provider: provider, workspaceName: "Example")
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: project.path)
        let tools = try #require(model.workspaceTools)
        _ = await tools.ensureTrustLoaded()
        var document = WorkbenchDocument(id: "orderService", fileName: "OrderService.cs")
        document.fileURL = serviceFile
        document.baseline = try DocumentFile(data: Data(contentsOf: serviceFile))
        document.editableText = serviceSource
        model.presentDocument(document)
        let ready = await waitForWorkspaceToolsCondition(timeout: .seconds(large ? 120 : 30)) {
            model.languageStatus.state == "ready"
        }
        try #require(ready, "Status \(model.languageStatus), reports \(model.issues)")

        measure("ready")
        let ns = serviceSource as NSString
        let findAsyncRange = ns.range(of: "FindAsync")
        let orderRange = ns.range(of: "var order")
        let orderOffset = orderRange.location + "var ".utf16.count + 2
        let callerSelection = NSRange(location: findAsyncRange.location, length: 0)

        // #72: unique definition opens the exact declaration.
        model.updateSelection(callerSelection, for: "orderService")
        model.updateScrollOffset(40, for: "orderService")
        model.requestSymbolNavigation(.definition)
        let openedRepository = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.activeDocument?.fileName == "IOrderRepository.cs"
        }
        try #require(openedRepository, "Active \(model.activeDocument?.fileName ?? "nil"), feedback \(model.navigationFeedback?.message ?? "nil")")
        let repositoryDocument = try #require(model.activeDocument)
        let repositoryNS = (repositoryDocument.editableText ?? "") as NSString
        let expectedDeclaration = repositoryNS.range(of: "FindAsync")
        #expect(repositoryDocument.selection?.range == expectedDeclaration)
        #expect(model.canGoBack)
        #expect(model.canGoForward == false)

        measure("definition")
        let searchStart = ContinuousClock.now
        model.findReferencesFromEditor()
        let found = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            if large { return model.referencesController.rows.count == 50 }
            return model.referencesController.rows.contains { $0.path.hasSuffix("OrderService.cs") }
        }
        #expect(found, "References: \(model.referencesController.statusMessage)")
        measure("first page")
        if large {
            let references = model.referencesController
            let ids = references.rows.map(\.id)
            let complete = await waitForWorkspaceToolsCondition { references.phase == .complete }
            try #require(complete)
            #expect(references.rows.map(\.id) == ids)
            print("Large solution total search: \(searchStart.duration(to: .now))")
            start = .now
            print("Large solution references: \(references.totalRows)")
            try #require(references.totalRows == 4001)
            references.loadNextPage()
            let nextPage = await waitForWorkspaceToolsCondition { references.rows.count == 100 }
            try #require(nextPage)
            measure("next page")
        }
        model.referencesController.dismiss()
        model.codeLensController.refresh(in: model)
        let counted = await waitForWorkspaceToolsCondition(timeout: .seconds(15)) {
            model.codeLensController.annotations.contains {
                $0.name == "FindAsync" && $0.implementations.confirmedCount == nil
                    && $0.references.confirmedCount == (large ? 4001 : 1)
            }
        }
        #expect(counted, "Counts: \(model.codeLensController.annotations)")

        measure("CodeLens")
        if large {
            let previous = model.codeLensController.annotations
            let began = ContinuousClock.now
            model.codeLensController.refresh(in: model)
            let elapsed = began.duration(to: .now)
            #expect(model.codeLensController.annotations == previous)
            print("Cached CodeLens refresh: \(elapsed)")
        }

        if large, let repeats = Int(ProcessInfo.processInfo.environment["MINK_REFERENCE_REPEATS"] ?? ""), repeats > 0 {
            let references = model.referencesController
            for index in 0..<repeats {
                let began = ContinuousClock.now
                let include = index.isMultiple(of: 2)
                // Roslyn includes the interface declaration and both implementations.
                model.findReferencesFromEditor(includeDeclaration: include)
                let finished = await waitForWorkspaceToolsCondition { references.phase == .complete }
                try #require(finished)
                try #require(references.totalRows == (include ? 4004 : 4001))
                let elapsed = began.duration(to: .now)
                references.loadNextPage()
                let paged = await waitForWorkspaceToolsCondition { references.rows.count == 100 }
                try #require(paged)
                references.dismiss()
                print("Search repeat \(index + 1): \(elapsed)")
            }
            try await Task.sleep(for: .seconds(15))
        }

        // Changing a different open buffer must refresh the visible declaration automatically.
        let extraCall = serviceSource.replacingOccurrences(
            of: "return order;", with: "await _repository.FindAsync(id); return order;"
        )
        model.editDocument("orderService", text: extraCall)
        let refreshed = await waitForWorkspaceToolsCondition(timeout: .seconds(15)) {
            model.codeLensController.annotations.contains {
                $0.name == "FindAsync" && $0.references.confirmedCount == (large ? 4002 : 2)
            }
        }
        try #require(refreshed)
        model.editDocument("orderService", text: serviceSource)

        // #73: Back restores caller tab, selection and scroll; Forward retraces.
        await model.goBack()
        #expect(model.activeDocumentId == "orderService")
        #expect(model.activeDocument?.selection?.range == callerSelection)
        #expect(abs((model.activeDocument?.scrollOffset ?? 0) - 40) < 0.01)
        #expect(model.canGoForward)
        #expect(model.navigationForwardDestinationLabel?.hasPrefix("Forward to IOrderRepository.cs") == true)
        await model.goForward()
        #expect(model.activeDocument?.fileName == "IOrderRepository.cs")
        #expect(model.activeDocument?.selection?.range == expectedDeclaration)

        // #74: multiple implementations open the picker with project context.
        await model.goBack()
        model.updateSelection(callerSelection, for: "orderService")
        model.requestSymbolNavigation(.implementation)
        let pickerShown = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.navigationPicker != nil
        }
        try #require(pickerShown, "Feedback \(model.navigationFeedback?.message ?? "nil")")
        let picker = try #require(model.navigationPicker)
        #expect(picker.kind == .implementation)
        let fileNames = Set(picker.targets.map(\.fileName))
        #expect(fileNames.contains("SqlOrderRepository.cs"))
        #expect(fileNames.contains("CachedOrderRepository.cs"))
        let sqlIndex = try #require(picker.targets.firstIndex { $0.fileName == "SqlOrderRepository.cs" })
        model.selectNavigationPickerRow(sqlIndex)
        model.openNavigationPickerSelection()
        let openedImplementation = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.activeDocument?.fileName == "SqlOrderRepository.cs"
        }
        try #require(openedImplementation, "Feedback \(model.navigationFeedback?.message ?? "nil")")
        let implementationNS = (model.activeDocument?.editableText ?? "") as NSString
        #expect(model.activeDocument?.selection?.range == implementationNS.range(of: "FindAsync"))
        #expect(model.navigationPicker == nil)

        // #75: type definition on the local variable opens Order, not its declaration.
        model.activateDocument("orderService")
        model.updateSelection(NSRange(location: orderOffset, length: 0), for: "orderService")
        model.requestSymbolNavigation(.typeDefinition)
        let openedOrder = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.activeDocument?.fileName == "Order.cs"
        }
        try #require(openedOrder, "Feedback \(model.navigationFeedback?.message ?? "nil")")
        let orderNS = (model.activeDocument?.editableText ?? "") as NSString
        #expect(model.activeDocument?.selection?.range == orderNS.range(of: "Order"))

        // #77: peek inspects the destination without touching the caller.
        model.activateDocument("orderService")
        model.updateSelection(callerSelection, for: "orderService")
        model.updateScrollOffset(24, for: "orderService")
        model.peekDefinition()
        let peekShown = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.navigationPeek != nil || model.navigationFeedback != nil
        }
        try #require(peekShown)
        let peek = try #require(model.navigationPeek, "Feedback \(model.navigationFeedback?.message ?? "nil")")
        #expect(peek.target.fileName == "IOrderRepository.cs")
        #expect(peek.lines.joined(separator: "\n").contains("FindAsync"))
        #expect(model.activeDocumentId == "orderService")
        #expect(model.activeDocument?.selection?.range == callerSelection)
        #expect(abs((model.activeDocument?.scrollOffset ?? 0) - 24) < 0.01)
        model.dismissNavigationPeek()
        #expect(model.navigationPeek == nil)
        #expect(model.activeDocument?.selection?.range == callerSelection)
        #expect(abs((model.activeDocument?.scrollOffset ?? 0) - 24) < 0.01)

        model.peekDefinition()
        let peekAgain = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.navigationPeek != nil
        }
        try #require(peekAgain)
        await model.openPeekInEditor()
        let openedFromPeek = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.activeDocument?.fileName == "IOrderRepository.cs"
        }
        try #require(openedFromPeek)
        #expect(model.navigationPeek == nil)
        #expect(model.activeDocument?.selection?.range == expectedDeclaration)
        #expect(model.canGoBack)
    }

    private func writeClientProjects(in root: URL, solutionFile: URL) throws {
        var solution = "<Solution><Project Path=\"Example.csproj\" />"
        for index in 0..<40 {
            let folder = root.appendingPathComponent("Clients/C\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "C\(index).csproj"
            solution += "<Project Path=\"Clients/C\(index)/\(name)\" />"
            try """
            <Project Sdk="Microsoft.NET.Sdk">
              <PropertyGroup><TargetFramework>netstandard2.1</TargetFramework></PropertyGroup>
              <ItemGroup><ProjectReference Include="../../Example.csproj" /></ItemGroup>
            </Project>
            """.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            for file in 0..<100 {
                try """
                namespace Client\(index) {
                    class Caller\(file) {
                        public void Use(Harbor.Core.Repositories.IOrderRepository repo) {
                            _ = repo.FindAsync(System.Guid.Empty);
                        }
                    }
                }
                """.write(to: folder.appendingPathComponent("Caller\(file).cs"), atomically: true, encoding: .utf8)
            }
        }
        try (solution + "</Solution>").write(to: solutionFile, atomically: true, encoding: .utf8)
    }
}
