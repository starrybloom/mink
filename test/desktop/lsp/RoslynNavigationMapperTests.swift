import MinkLsp
import Testing
@testable import MinkFeatures

struct RoslynNavigationMapperTests {
    private func range(_ startLine: Int, _ startCharacter: Int, _ endLine: Int, _ endCharacter: Int) -> MinkLsp.LspRange {
        MinkLsp.LspRange(
            start: MinkLsp.Position(line: UInt32(startLine), character: UInt32(startCharacter)),
            end: MinkLsp.Position(line: UInt32(endLine), character: UInt32(endCharacter))
        )
    }

    private func generatedTarget(
        uri: String = "file:///ws/Harbor.Core/Models/Order.cs",
        path: String = "/ws/Harbor.Core/Models/Order.cs",
        preview: String = "public partial class Order",
        containingType: String = "Order",
        project: String = "Harbor.Core",
        projectPath: String = "/ws/Harbor.Core/Harbor.Core.csproj",
        startLine: UInt32 = 11,
        startCharacter: UInt32 = 6,
        endCharacter: UInt32 = 11
    ) -> MinkLsp.NavigationTarget {
        let selection = range(Int(startLine), Int(startCharacter), Int(startLine), Int(endCharacter))
        return MinkLsp.NavigationTarget(
            id: "\(path)|\(startLine)|\(startCharacter)",
            uri: uri,
            path: path,
            range: selection,
            selectionRange: selection,
            originSelectionRange: nil,
            preview: preview,
            containingType: containingType,
            project: project,
            projectPath: projectPath,
            documentVersion: 3,
            isOpen: true
        )
    }

    private func origin(name: String) -> MinkLsp.OriginSymbol {
        MinkLsp.OriginSymbol(
            name: name,
            path: "/ws/Harbor.Api/Services/OrderService.cs",
            uri: "file:///ws/Harbor.Api/Services/OrderService.cs",
            position: MinkLsp.Position(line: 24, character: 21),
            range: range(24, 16, 24, 25),
            documentVersion: 3
        )
    }

    @Test func mapsDefinitionTargetAndContext() {
        let generated = generatedTarget()
        let target = RoslynNavigationMapper.domainTarget(generated, kind: .definition)
        #expect(target.symbol == "partial class Order")
        #expect(target.detail == nil)
        #expect(target.project == "Harbor.Core")
        #expect(target.folder == "Models")
        #expect(target.fileName == "Order.cs")
        #expect(target.line == 11)
        #expect(target.character == 6)
        #expect(target.range == LspRange(line: 11, startCharacter: 6, endCharacter: 11))
        #expect(target.contextPath == "Harbor.Core / Models / Order.cs")
        #expect(target.locationLabel == "Harbor.Core / Models / Order.cs · 12")
    }

    @Test func mapsImplementationContainingTypeAndSignature() {
        let generated = generatedTarget(
            uri: "file:///ws/Harbor.Data/SqlOrderRepository.cs",
            path: "/ws/Harbor.Data/SqlOrderRepository.cs",
            preview: "public async Task<Order?> FindAsync(Guid id)",
            containingType: "SqlOrderRepository",
            project: "Harbor.Data",
            projectPath: "/ws/Harbor.Data/Harbor.Data.csproj",
            startLine: 41,
            startCharacter: 4,
            endCharacter: 20
        )
        let target = RoslynNavigationMapper.domainTarget(generated, kind: .implementation)
        #expect(target.symbol == "SqlOrderRepository")
        #expect(target.detail == "Task<Order?> FindAsync(Guid id)")
        #expect(target.folder == nil)
        #expect(target.contextPath == "Harbor.Data / SqlOrderRepository.cs")
        #expect(target.locationLabel == "Harbor.Data / SqlOrderRepository.cs · 42")
    }

    @Test func mapsResultStatusesDistinguishEmptyFromUnsupported() {
        let empty = MinkLsp.NavigationResult(
            operation: .implementation,
            status: .notFound,
            message: "No implementations",
            origin: origin(name: "FindAsync"),
            targets: [],
            truncated: false
        )
        let domainEmpty = RoslynNavigationMapper.domainResult(empty, kind: .implementation)
        #expect(!domainEmpty.isUnsupported)
        #expect(domainEmpty.targets.isEmpty)
        #expect(domainEmpty.originSymbol == "FindAsync")

        let unsupported = MinkLsp.NavigationResult(
            operation: .implementation,
            status: .unsupported,
            message: "Supported by C# only",
            origin: origin(name: "FindAsync"),
            targets: [],
            truncated: false
        )
        let domainUnsupported = RoslynNavigationMapper.domainResult(unsupported, kind: .implementation)
        #expect(domainUnsupported.isUnsupported)
        #expect(domainUnsupported.targets.isEmpty)
        #expect(domainUnsupported.originSymbol == "FindAsync")

        let found = MinkLsp.NavigationResult(
            operation: .definition,
            status: .found,
            message: "",
            origin: origin(name: "Order"),
            targets: [generatedTarget()],
            truncated: true
        )
        let domainFound = RoslynNavigationMapper.domainResult(found, kind: .definition)
        #expect(domainFound.targets.count == 1)
        #expect(domainFound.isTruncated)
        #expect(!domainFound.isUnsupported)
    }

    @Test func mapsPeekPreviewFocusRangeAndLines() {
        let target = generatedTarget(
            uri: "file:///ws/Harbor.Core/Repositories/IOrderRepository.cs",
            path: "/ws/Harbor.Core/Repositories/IOrderRepository.cs",
            preview: "Task<Order?> FindAsync(Guid id);",
            containingType: "IOrderRepository",
            project: "Harbor.Core",
            projectPath: "/ws/Harbor.Core/Harbor.Core.csproj",
            startLine: 11,
            startCharacter: 4,
            endCharacter: 13
        )
        let navigation = MinkLsp.NavigationResult(
            operation: .definition,
            status: .found,
            message: "",
            origin: origin(name: "FindAsync"),
            targets: [target],
            truncated: false
        )
        let generatedPreview = MinkLsp.PeekPreview(
            target: target,
            documentVersion: 3,
            isSynced: true,
            startLine: 9,
            endLine: 13,
            lines: [
                "public interface IOrderRepository",
                "{",
                "    Task<Order?> FindAsync(Guid id);",
                "}",
            ],
            focusRange: range(11, 4, 11, 13),
            truncated: false
        )
        let result = MinkLsp.PeekResult(
            navigation: navigation,
            previews: [generatedPreview],
            truncated: false
        )
        let domain = RoslynNavigationMapper.domainPeek(result)
        #expect(domain.navigation.originSymbol == "FindAsync")
        #expect(domain.previews.count == 1)
        let preview = try! #require(domain.previews.first)
        #expect(preview.startLine == 9)
        #expect(preview.lines.count == 4)
        #expect(preview.focusRange == LspRange(line: 11, startCharacter: 4, endCharacter: 13))
        #expect(preview.target.folder == "Repositories")
        #expect(preview.target.fileName == "IOrderRepository.cs")
    }

    @Test func relativeFolderJoinsNestedDirectoriesAndRejectsOutsidePaths() {
        #expect(RoslynNavigationMapper.relativeFolder(
            path: "/ws/App/Services/Orders/OrderService.cs",
            projectPath: "/ws/App/App.csproj"
        ) == "Services / Orders")
        #expect(RoslynNavigationMapper.relativeFolder(
            path: "/ws/Other/File.cs",
            projectPath: "/ws/App/App.csproj"
        ) == nil)
        #expect(RoslynNavigationMapper.relativeFolder(path: "/ws/App/File.cs", projectPath: "") == nil)
    }
}
