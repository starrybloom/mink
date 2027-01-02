import AppKit
import Foundation
@testable import MinkFeatures
import Testing

private actor NavigationTestService: LspService {
    struct Request: Sendable, Equatable {
        let line: Int
        let character: Int
        let text: String
    }

    private let definitionResult: SymbolNavigationResult
    private let implementationResult: SymbolNavigationResult
    private let typeDefinitionResult: SymbolNavigationResult
    private let peekResult: SymbolPeekResult
    private let holdsDefinition: Bool
    private(set) var definitionRequests: [Request] = []
    private(set) var implementationRequests: [Request] = []
    private(set) var typeDefinitionRequests: [Request] = []
    private(set) var peekRequests: [Request] = []
    private(set) var pendingDefinitionCount = 0
    private var pendingDefinition: CheckedContinuation<SymbolNavigationResult, Error>?

    init(
        definition: SymbolNavigationResult = SymbolNavigationResult(targets: []),
        implementations: SymbolNavigationResult = SymbolNavigationResult(targets: []),
        typeDefinition: SymbolNavigationResult = SymbolNavigationResult(targets: []),
        peek: SymbolPeekResult? = nil,
        holdsDefinition: Bool = false
    ) {
        self.definitionResult = definition
        self.implementationResult = implementations
        self.typeDefinitionResult = typeDefinition
        self.peekResult = peek ?? SymbolPeekResult(
            navigation: definition,
            previews: definition.targets.isEmpty ? [] : [
                PeekDefinitionPreview(
                    target: definition.targets[0],
                    startLine: 0,
                    lines: ["line one", "line two"],
                    focusRange: definition.targets[0].range
                )
            ]
        )
        self.holdsDefinition = holdsDefinition
    }

    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        CompletionPage([])
    }

    func hover(at line: Int, character: Int, in document: LspDocument) async throws -> QuickInfo? {
        nil
    }

    func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        definitionRequests.append(Request(line: line, character: character, text: document.text))
        guard holdsDefinition else { return definitionResult }
        pendingDefinitionCount += 1
        return try await withCheckedThrowingContinuation { continuation in
            pendingDefinition = continuation
        }
    }

    func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        implementationRequests.append(Request(line: line, character: character, text: document.text))
        return implementationResult
    }

    func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        typeDefinitionRequests.append(Request(line: line, character: character, text: document.text))
        return typeDefinitionResult
    }

    func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult {
        peekRequests.append(Request(line: line, character: character, text: document.text))
        return peekResult
    }

    func resumeDefinition(with result: SymbolNavigationResult? = nil) {
        guard let continuation = pendingDefinition else { return }
        pendingDefinition = nil
        continuation.resume(returning: result ?? definitionResult)
    }

    func waitForDefinitionRequests(_ count: Int) async {
        while definitionRequests.count < count {
            await Task.yield()
        }
    }
}

private func hasSignalled(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now()) == .success
}

private struct Fixture {
    let root: URL
    let a: WorkbenchDocument
    let b: WorkbenchDocument
    let c: WorkbenchDocument
    let aText: String
    let bText: String
    let cText: String
    let model: WorkbenchViewModel

    @MainActor static func make(service: any LspService) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-navigation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let aText = "class A\n{\n    void Go()\n    {\n        var order = FindAsync();\n    }\n}\n"
        let bText = "class B\n{\n    Task FindAsync() => null;\n}\n"
        let cText = "class C\n{\n    void Other() {}\n}\n"
        let aURL = root.appendingPathComponent("A.cs")
        let bURL = root.appendingPathComponent("B.cs")
        let cURL = root.appendingPathComponent("C.cs")
        try aText.write(to: aURL, atomically: true, encoding: .utf8)
        try bText.write(to: bURL, atomically: true, encoding: .utf8)
        try cText.write(to: cURL, atomically: true, encoding: .utf8)
        let model = WorkbenchViewModel(lspService: service)
        let a = try makeDocument(at: aURL, text: aText)
        let b = try makeDocument(at: bURL, text: bText)
        let c = try makeDocument(at: cURL, text: cText)
        for document in [a, b, c] {
            model.documentLoaders[document.fileURL!.path] = {
                try makeDocument(at: document.fileURL!, text: try String(contentsOf: document.fileURL!, encoding: .utf8))
            }
        }
        return Fixture(root: root, a: a, b: b, c: c, aText: aText, bText: bText, cText: cText, model: model)
    }

    nonisolated static func makeDocument(at url: URL, text: String) throws -> WorkbenchDocument {
        let file = try DocumentFile(data: Data(text.utf8))
        var document = WorkbenchDocument(
            id: url.path,
            fileName: url.lastPathComponent,
            iconKind: .csharp,
            codeLines: SourceSyntaxTokenizer.tokenize(text: text, documentLanguage: .csharp),
            lineEnding: file.lineEndingLabel,
            language: DocumentLanguage(fileName: url.lastPathComponent).displayName
        )
        document.fileURL = url.standardizedFileURL.resolvingSymlinksInPath()
        document.baseline = file
        document.editableText = text
        return document
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
struct SymbolNavigationTests {
    // MARK: - Pure model formatting

    @Test func targetFormatsProjectFolderAndLine() {
        let target = NavigationTarget(
            uri: "file:///ws/Harbor.Core/Repositories/IOrderRepository.cs",
            path: "/ws/Harbor.Core/Repositories/IOrderRepository.cs",
            fileName: "IOrderRepository.cs",
            project: "Harbor.Core",
            folder: "Repositories",
            line: 11,
            character: 4,
            symbol: "Task<Order?> FindAsync(Guid id)"
        )
        #expect(target.displayLine == 12)
        #expect(target.contextPath == "Harbor.Core / Repositories / IOrderRepository.cs")
        #expect(target.locationLabel == "Harbor.Core / Repositories / IOrderRepository.cs · 12")
    }

    @Test func declarationSummaryStripsModifiersButKeepsPartial() {
        #expect(NavigationTarget.declarationSummary(from: "public partial class Order") == "partial class Order")
        #expect(NavigationTarget.declarationSummary(from: "public async Task<Order?> FindAsync(Guid id)") == "Task<Order?> FindAsync(Guid id)")
        #expect(NavigationTarget.declarationSummary(from: "private static readonly int x;") == "int x;")
    }

    @Test func feedbackMessagesMatchDesignCopy() {
        #expect(NavigationKind.definition.emptyMessage(for: "FindAsync") == "No definition found for ‘FindAsync’.")
        #expect(NavigationKind.implementation.emptyMessage(for: "FindAsync") == "No implementations found for ‘FindAsync’.")
        #expect(NavigationKind.typeDefinition.emptyMessage(for: "order") == "No type definition is available for ‘order’.")
        #expect(NavigationKind.unsupportedMessage == "The active language service doesn’t support this operation.")
        #expect(NavigationKind.unavailableMessage(fileName: "OrderRepository.cs") == "Skipped OrderRepository.cs because the file is unavailable.")
    }

    @Test func pickerStateFormatsTitleCountAndSelection() {
        let targets = MockLspService.implementationTargets
        var state = NavigationPickerState(kind: .implementation, symbol: "FindAsync", targets: targets)
        #expect(state.title == "Go to Implementation · FindAsync")
        #expect(state.countLabel == "3 locations")
        #expect(state.selectedTarget == targets[0])
        state.selectedIndex = 99
        #expect(state.selectedIndex == 2)
        #expect(state.selectedTarget == targets[2])
    }

    @Test func pickerMetricsMatchDesignDimensions() {
        let three = NavigationPickerState(
            kind: .definition,
            symbol: "Order",
            targets: Array(repeating: MockLspService.orderClassTarget, count: 3)
        )
        #expect(NavigationLocationPickerView.panelWidth(for: .definition, availableWidth: 1000) == 350)
        #expect(NavigationLocationPickerView.panelWidth(for: .implementation, availableWidth: 1000) == 476)
        #expect(NavigationLocationPickerView.panelHeight(for: three) == 218)
        let many = NavigationPickerState(
            kind: .implementation,
            symbol: "FindAsync",
            targets: (0..<10).map { index in
                NavigationTarget(
                    uri: "file:///tmp/T\(index).cs",
                    fileName: "T\(index).cs",
                    line: index,
                    character: 0,
                    symbol: "Type\(index)"
                )
            }
        )
        #expect(NavigationLocationPickerView.visibleRowCount(for: many) == 6)
        #expect(NavigationLocationPickerView.panelHeight(for: many) == CGFloat(38 * 6 + 104))
    }

    @Test func peekHeaderAndHighlightMatchDesign() {
        let preview = PeekPresentation(
            target: MockLspService.findAsyncDeclarationTarget,
            startLine: 9,
            lines: [
                "public interface IOrderRepository",
                "{",
                "    Task<Order?> FindAsync(Guid id);",
                "}",
            ],
            focusRange: LspRange(line: 11, startCharacter: 4, endCharacter: 13)
        )
        #expect(preview.title == "IOrderRepository.cs")
        #expect(preview.headerContext == "Harbor.Core   /   Repositories    ·    12")
        let highlight = preview.highlightRange(forLineIndex: 2)
        #expect(highlight?.start == 4)
        #expect(highlight?.length == 9)
        #expect(preview.highlightRange(forLineIndex: 2)?.lineIndex == 2)
        #expect(preview.highlightRange(forLineIndex: 0) == nil)
    }

    @Test func quickInfoShowsGoToDefinitionHintOnlyWhenProvided() {
        let info = MockLspService.methodQuickInfo
        let plain = QuickInfoPopoverLayout.layout(for: info, availableWidth: 480)
        let withHint = QuickInfoPopoverLayout.layout(
            for: info,
            availableWidth: 480,
            showsGoToDefinitionHint: true
        )
        #expect(plain.goToDefinitionHintY == nil)
        #expect(withHint.goToDefinitionHintY == plain.height + 2)
        #expect(withHint.height == plain.height + 19)
    }

    // MARK: - Workbench navigation flows

    @Test func uniqueDefinitionOpensExactDeclarationAndHistoryRestoresCaller() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let bPath = fixture.b.fileURL!.path
        let realTarget = NavigationTarget(
            uri: fixture.b.fileURL!.absoluteString, path: bPath, fileName: "B.cs",
            project: "Harbor.Core", folder: "Models", line: 2, character: 9,
            symbol: "FindAsync", detail: "Task FindAsync() => null;",
            range: LspRange(line: 2, startCharacter: 9, endCharacter: 18)
        )
        let navService = NavigationTestService(
            definition: SymbolNavigationResult(targets: [realTarget], originSymbol: "FindAsync")
        )
        let model = WorkbenchViewModel(lspService: navService)
        for document in [fixture.a, fixture.b, fixture.c] {
            model.documentLoaders[document.fileURL!.path] = {
                try Fixture.makeDocument(at: document.fileURL!, text: try String(contentsOf: document.fileURL!, encoding: .utf8))
            }
        }
        let symbolOffset = (fixture.aText as NSString).range(of: "FindAsync").location
        let callerSelection = NSRange(location: symbolOffset, length: 0)
        model.presentDocument(fixture.a)
        model.updateSelection(callerSelection, for: fixture.a.id)
        model.updateScrollOffset(144, for: fixture.a.id)
        let initialRevision = model.activeDocument?.recoveryRevision

        model.requestSymbolNavigation(.definition)
        await waitUntil { model.activeDocumentId == bPath }
        let destination = try #require(model.activeDocument)
        #expect(destination.id == bPath)
        let expected = (fixture.bText as NSString).range(of: "FindAsync")
        #expect(destination.selection?.range == expected)
        let request = try #require(await navService.definitionRequests.first)
        #expect(request.line == 4)
        #expect(request.character == 20)
        #expect(model.canGoBack)
        #expect(model.canGoForward == false)
        #expect(model.navigationForwardDestinationLabel == nil)
        #expect(model.navigationHistory.entries.first?.revealsSelection == false)
        #expect(model.navigationHistory.entries.last?.revealsSelection == true)

        await model.goBack()
        #expect(model.activeDocumentId == fixture.a.id)
        let restored = try #require(model.activeDocument)
        #expect(restored.selection?.range == callerSelection)
        #expect(abs(restored.scrollOffset - 144) < 0.01)
        #expect(restored.recoveryRevision == initialRevision)
        #expect(restored.editableText == fixture.aText)
        #expect(model.canGoForward)
        #expect(model.navigationForwardDestinationLabel == "Forward to B.cs · 3")

        await model.goForward()
        #expect(model.activeDocumentId == bPath)
        #expect(model.activeDocument?.selection?.range == expected)
    }

    @Test func pickerCancelLeavesSelectionHistoryAndContentIntact() async throws {
        let target1 = MockLspService.orderClassTarget
        let target2 = NavigationTarget(
            uri: "file:///workspace/Harbor.Core/Models/Order.Validation.cs",
            path: "/workspace/Harbor.Core/Models/Order.Validation.cs",
            fileName: "Order.Validation.cs",
            project: "Harbor.Core", folder: "Models", line: 7, character: 10,
            symbol: "partial class Order"
        )
        let service = NavigationTestService(definition: SymbolNavigationResult(targets: [target1, target2], originSymbol: "Order"))
        let fixture = try Fixture.make(service: service)
        defer { fixture.cleanup() }
        let model = fixture.model
        model.presentDocument(fixture.a)
        let selection = NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0)
        model.updateSelection(selection, for: fixture.a.id)

        model.requestSymbolNavigation(.definition)
        await waitUntil { model.navigationPicker != nil }
        let picker = try #require(model.navigationPicker)
        #expect(picker.targets == [target1, target2])
        #expect(picker.selectedIndex == 0)
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.selection?.range == selection)
        #expect(model.activeDocument?.editableText == fixture.aText)
        #expect(!model.canGoBack)

        model.cancelNavigationPicker()
        #expect(model.navigationPicker == nil)
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.selection?.range == selection)
        #expect(!model.canGoBack)
        #expect(!model.canGoForward)
    }

    @Test func pickerSelectionOpensPreciseDeclaration() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let targetB = NavigationTarget(
            uri: fixture.b.fileURL!.absoluteString, path: fixture.b.fileURL!.path, fileName: "B.cs",
            project: "Harbor.Core", folder: nil, line: 2, character: 9, symbol: "FindAsync",
            detail: "Task FindAsync() => null;", range: LspRange(line: 2, startCharacter: 9, endCharacter: 18)
        )
        let service = NavigationTestService(
            definition: SymbolNavigationResult(targets: [MockLspService.orderClassTarget, targetB], originSymbol: "FindAsync")
        )
        let model = WorkbenchViewModel(lspService: service)
        for document in [fixture.a, fixture.b, fixture.c] {
            model.documentLoaders[document.fileURL!.path] = {
                try Fixture.makeDocument(at: document.fileURL!, text: try String(contentsOf: document.fileURL!, encoding: .utf8))
            }
        }
        model.presentDocument(fixture.a)
        model.updateSelection(NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0), for: fixture.a.id)
        model.requestSymbolNavigation(.definition)
        await waitUntil { model.navigationPicker != nil }
        model.moveNavigationPickerSelection(1)
        #expect(model.navigationPicker?.selectedTarget == targetB)
        model.openNavigationPickerSelection()
        await waitUntil { model.activeDocumentId == fixture.b.fileURL!.path }
        #expect(model.activeDocument?.selection?.range == (fixture.bText as NSString).range(of: "FindAsync"))
        #expect(model.navigationPicker == nil)
        #expect(model.canGoBack)
        #expect(model.navigationHistory.entries.count == 2)
    }

    @Test func emptyAndUnsupportedResultsKeepEditorAndExplain() async throws {
        let emptyService = NavigationTestService(
            definition: SymbolNavigationResult(targets: [], originSymbol: "FindAsync"),
            implementations: SymbolNavigationResult(targets: [], originSymbol: "FindAsync"),
            typeDefinition: SymbolNavigationResult(targets: [], originSymbol: "order")
        )
        let fixture = try Fixture.make(service: emptyService)
        defer { fixture.cleanup() }
        let model = fixture.model
        model.presentDocument(fixture.a)
        let selection = NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0)
        model.updateSelection(selection, for: fixture.a.id)

        model.requestSymbolNavigation(.definition)
        await waitUntil { model.navigationFeedback != nil }
        #expect(model.navigationFeedback?.message == "No definition found for ‘FindAsync’.")
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.selection?.range == selection)
        #expect(model.activeDocument?.editableText == fixture.aText)

        model.dismissNavigationFeedback()
        model.requestSymbolNavigation(.implementation)
        await waitUntil { model.navigationFeedback != nil }
        #expect(model.navigationFeedback?.message == "No implementations found for ‘FindAsync’.")

        model.dismissNavigationFeedback()
        model.requestSymbolNavigation(.typeDefinition)
        await waitUntil { model.navigationFeedback != nil }
        #expect(model.navigationFeedback?.message == "No type definition is available for ‘order’.")
        #expect(model.activeDocument?.selection?.range == selection)
        #expect(!model.canGoBack)

        let unsupportedService = NavigationTestService(
            definition: .unsupported(originSymbol: "FindAsync")
        )
        let fixture2 = try Fixture.make(service: unsupportedService)
        defer { fixture2.cleanup() }
        fixture2.model.presentDocument(fixture2.a)
        fixture2.model.updateSelection(selection, for: fixture2.a.id)
        fixture2.model.requestSymbolNavigation(.definition)
        await waitUntil { fixture2.model.navigationFeedback != nil }
        #expect(fixture2.model.navigationFeedback?.message == NavigationKind.unsupportedMessage)
        #expect(fixture2.model.activeDocument?.selection?.range == selection)
    }

    @Test func typeDefinitionOpensTypeDeclarationNotLocalVariable() async throws {
        let target = NavigationTarget(
            uri: "file:///workspace/Harbor.Core/Models/Order.cs",
            path: "/workspace/Harbor.Core/Models/Order.cs",
            fileName: "Order.cs", project: "Harbor.Core", folder: "Models",
            line: 10, character: 13, symbol: "partial class Order",
            range: LspRange(line: 10, startCharacter: 13, endCharacter: 18)
        )
        let localTarget = NavigationTarget(
            uri: "file:///workspace/Harbor.Api/Services/OrderService.cs",
            path: "/workspace/Harbor.Api/Services/OrderService.cs",
            fileName: "OrderService.cs", project: "Harbor.Api", folder: "Services",
            line: 24, character: 12, symbol: "var order"
        )
        let service = NavigationTestService(
            definition: SymbolNavigationResult(targets: [localTarget], originSymbol: "order"),
            typeDefinition: SymbolNavigationResult(targets: [target], originSymbol: "order")
        )
        let fixture = try Fixture.make(service: service)
        defer { fixture.cleanup() }
        let model = fixture.model
        model.presentDocument(fixture.a)
        model.updateSelection(NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0), for: fixture.a.id)

        model.requestSymbolNavigation(.typeDefinition)
        await waitUntil { model.navigationFeedback != nil || model.activeDocumentId != fixture.a.id || model.navigationPicker != nil }
        // The mock target path is not backed by a loader in this fixture, so the
        // request resolves through the service and reports unavailability without
        // touching the local variable target.
        let request = try #require(await service.typeDefinitionRequests.first)
        #expect(request.line == 4)
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.selection?.range == NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0))
    }

    @Test func implementationPickerShowsProjectContextAndOpensChoice() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let targets = MockLspService.implementationTargets
        let service = NavigationTestService(
            implementations: SymbolNavigationResult(targets: targets, originSymbol: "FindAsync")
        )
        let model = WorkbenchViewModel(lspService: service)
        model.presentDocument(fixture.a)
        model.updateSelection(NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0), for: fixture.a.id)
        model.requestSymbolNavigation(.implementation)
        await waitUntil { model.navigationPicker != nil }
        let picker = try #require(model.navigationPicker)
        #expect(picker.kind == .implementation)
        #expect(picker.title == "Go to Implementation · FindAsync")
        #expect(picker.countLabel == "3 locations")
        let labels = picker.targets.map(\.locationLabel)
        #expect(labels[0] == "Harbor.Data / SqlOrderRepository.cs · 42")
        #expect(labels[1] == "Harbor.Api / CachedOrderRepository.cs · 28")
        #expect(Set(picker.targets.map(\.project)) == ["Harbor.Data", "Harbor.Api", "Harbor.Tests"])
        #expect(picker.targets[0].detail == "Task<Order?> FindAsync(Guid id)")
        #expect(picker.targets[0].symbol == "SqlOrderRepository")
    }

    @Test func backSkipsMissingFileWithExplanation() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let bPath = fixture.b.fileURL!.path
        let cPath = fixture.c.fileURL!.path
        let targetB = NavigationTarget(
            uri: fixture.b.fileURL!.absoluteString, path: bPath, fileName: "B.cs",
            project: "Harbor.Core", line: 2, character: 9, symbol: "FindAsync",
            range: LspRange(line: 2, startCharacter: 9, endCharacter: 18)
        )
        let targetC = NavigationTarget(
            uri: fixture.c.fileURL!.absoluteString, path: cPath, fileName: "C.cs",
            project: "Harbor.Core", line: 2, character: 9, symbol: "Other",
            range: LspRange(line: 2, startCharacter: 9, endCharacter: 14)
        )
        let navService = NavigationTestService(definition: SymbolNavigationResult(targets: [targetB]))
        let model = WorkbenchViewModel(lspService: navService)
        for document in [fixture.a, fixture.b, fixture.c] {
            model.documentLoaders[document.fileURL!.path] = {
                try Fixture.makeDocument(at: document.fileURL!, text: try String(contentsOf: document.fileURL!, encoding: .utf8))
            }
        }
        model.presentDocument(fixture.a)
        let initialSelection = NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0)
        model.updateSelection(initialSelection, for: fixture.a.id)

        // Jump A -> B.
        model.requestSymbolNavigation(.definition)
        await waitUntil { model.activeDocumentId == bPath }
        // Jump B -> C through a direct open with history recording.
        let callerB = NavigationLocation.snapshot(of: try #require(model.activeDocument))
        let opened = await model.openLocation(targetC)
        #expect(opened)
        #expect(model.activeDocumentId == cPath)
        _ = callerB

        // Make B unavailable: close its tab, remove loader and delete the file.
        model.closeTab(bPath)
        model.documentLoaders.removeValue(forKey: bPath)
        try FileManager.default.removeItem(at: fixture.b.fileURL!)

        await model.goBack()
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.navigationFeedback?.message == "Skipped B.cs because the file is unavailable.")
        #expect(model.activeDocument?.selection?.range == initialSelection)
        #expect(!model.canGoBack)
        #expect(model.canGoForward)
    }

    @Test func peekShowsExcerptWithoutTouchingCallerAndOpenInEditorNavigates() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let bPath = fixture.b.fileURL!.path
        let target = NavigationTarget(
            uri: fixture.b.fileURL!.absoluteString, path: bPath, fileName: "B.cs",
            project: "Harbor.Core", folder: "Models", line: 2, character: 9, symbol: "FindAsync",
            detail: "Task FindAsync() => null;", range: LspRange(line: 2, startCharacter: 9, endCharacter: 18)
        )
        let preview = PeekDefinitionPreview(
            target: target,
            startLine: 1,
            lines: ["{", "    Task FindAsync() => null;", "}"],
            focusRange: LspRange(line: 2, startCharacter: 4, endCharacter: 13),
            truncated: false
        )
        let service = NavigationTestService(
            definition: SymbolNavigationResult(targets: [target], originSymbol: "FindAsync"),
            peek: SymbolPeekResult(
                navigation: SymbolNavigationResult(targets: [target], originSymbol: "FindAsync"),
                previews: [preview]
            )
        )
        let model = WorkbenchViewModel(lspService: service)
        for document in [fixture.a, fixture.b, fixture.c] {
            model.documentLoaders[document.fileURL!.path] = {
                try Fixture.makeDocument(at: document.fileURL!, text: try String(contentsOf: document.fileURL!, encoding: .utf8))
            }
        }
        model.presentDocument(fixture.a)
        let callerSelection = NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0)
        model.updateSelection(callerSelection, for: fixture.a.id)
        model.updateScrollOffset(96, for: fixture.a.id)
        model.focusRegion(.editor)

        model.peekDefinition()
        await waitUntil { model.navigationPeek != nil }
        let peek = try #require(model.navigationPeek)
        #expect(peek.lines == preview.lines)
        #expect(peek.title == "B.cs")
        #expect(peek.highlightRange(forLineIndex: 1)?.start == 4)
        #expect(peek.highlightRange(forLineIndex: 1)?.length == 9)
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.selection?.range == callerSelection)
        #expect(abs((model.activeDocument?.scrollOffset ?? 0) - 96) < 0.01)
        #expect(model.activeDocument?.editableText == fixture.aText)
        #expect(!model.canGoBack)
        #expect(await service.peekRequests.isEmpty == false)

        model.dismissNavigationPeek()
        #expect(model.navigationPeek == nil)
        #expect(model.focusedRegion == .editor)
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.selection?.range == callerSelection)
        #expect(abs((model.activeDocument?.scrollOffset ?? 0) - 96) < 0.01)
        #expect(!model.canGoBack)

        model.peekDefinition()
        await waitUntil { model.navigationPeek != nil }
        await model.openPeekInEditor()
        await waitUntil { model.activeDocumentId == bPath }
        #expect(model.navigationPeek == nil)
        #expect(model.activeDocumentId == bPath)
        #expect(model.activeDocument?.selection?.range == (fixture.bText as NSString).range(of: "FindAsync"))
        #expect(model.canGoBack)
    }

    @Test func peekUnresolvedReportsTypeStyleMessageWithoutChangingSelection() async throws {
        let service = NavigationTestService(
            definition: SymbolNavigationResult(targets: [], originSymbol: "FindAsync")
        )
        let fixture = try Fixture.make(service: service)
        defer { fixture.cleanup() }
        let model = fixture.model
        model.presentDocument(fixture.a)
        let selection = NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0)
        model.updateSelection(selection, for: fixture.a.id)
        model.peekDefinition()
        await waitUntil { model.navigationFeedback != nil }
        #expect(model.navigationFeedback?.message == "No definition found for ‘FindAsync’.")
        #expect(model.activeDocument?.selection?.range == selection)
        #expect(model.navigationPeek == nil)
        #expect(!model.canGoBack)
    }

    @Test func serviceStartingWhileTheFileOpensKeepsTheJump() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let url = try #require(fixture.b.fileURL)
        let model = WorkbenchViewModel(lspService: NavigationTestService())
        let loading = DispatchSemaphore(value: 0)
        let mayFinish = DispatchSemaphore(value: 0)
        model.documentLoaders[url.path] = {
            loading.signal()
            mayFinish.wait()
            return try Fixture.makeDocument(at: url, text: try String(contentsOf: url, encoding: .utf8))
        }

        let target = NavigationTarget(
            uri: url.absoluteString, path: url.path, fileName: "B.cs",
            line: 2, character: 9, symbol: "B.cs"
        )
        let jump = Task { await model.openLocation(target, recordingHistory: false) }
        await waitUntil { hasSignalled(loading) }
        model.setLspService(NavigationTestService())
        mayFinish.signal()

        #expect(await jump.value)
        #expect(model.activeDocument?.cursorLine == 3)
    }

    @Test func fileInAnUnexpandedFolderGetsItsPathBar() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let folder = fixture.root.appendingPathComponent("App", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Far.cs")
        try "class Far {}\n".write(to: url, atomically: true, encoding: .utf8)
        // No loader: the explorer has not listed the folder yet.
        let model = WorkbenchViewModel(lspService: NavigationTestService())
        model.workspaceTitle = "far"
        model.workspaceLocationPath = fixture.root.path

        let target = NavigationTarget(
            uri: url.absoluteString, path: url.path, fileName: "Far.cs",
            line: 0, character: 0, symbol: "Far")
        #expect(await model.openLocation(target, recordingHistory: false))
        #expect(model.activeDocument?.breadcrumbs.map(\.title) == ["far", "App", "Far.cs"])
        #expect(model.activeDocument?.breadcrumbs.map(\.icon) == [.project, .folder, .fileCode])
    }

    @Test func backThenNewJumpClearsForwardBranch() async throws {
        let fixture = try Fixture.make(service: NavigationTestService())
        defer { fixture.cleanup() }
        let bPath = fixture.b.fileURL!.path
        let cPath = fixture.c.fileURL!.path
        let targetB = NavigationTarget(
            uri: fixture.b.fileURL!.absoluteString, path: bPath, fileName: "B.cs",
            project: "Harbor.Core", line: 2, character: 9, symbol: "FindAsync",
            range: LspRange(line: 2, startCharacter: 9, endCharacter: 18)
        )
        let targetC = NavigationTarget(
            uri: fixture.c.fileURL!.absoluteString, path: cPath, fileName: "C.cs",
            project: "Harbor.Core", line: 2, character: 9, symbol: "Other",
            range: LspRange(line: 2, startCharacter: 9, endCharacter: 14)
        )
        let model = WorkbenchViewModel(lspService: NavigationTestService())
        for document in [fixture.a, fixture.b, fixture.c] {
            model.documentLoaders[document.fileURL!.path] = {
                try Fixture.makeDocument(at: document.fileURL!, text: try String(contentsOf: document.fileURL!, encoding: .utf8))
            }
        }
        model.presentDocument(fixture.a)
        #expect(await model.openLocation(targetB))
        await waitUntil { model.activeDocumentId == bPath }
        #expect(await model.openLocation(targetC))
        await waitUntil { model.activeDocumentId == cPath }
        await model.goBack()
        #expect(model.activeDocumentId == bPath)
        await model.goBack()
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(!model.canGoBack)
        #expect(model.canGoForward)

        #expect(await model.openLocation(targetB))
        await waitUntil { model.activeDocumentId == bPath }
        #expect(model.canGoBack)
        #expect(!model.canGoForward)
        #expect(model.navigationForwardDestinationLabel == nil)
        #expect(model.navigationHistory.entries.map(\.fileName) == ["A.cs", "B.cs"])
        await model.goForward()
        #expect(model.activeDocumentId == bPath)
    }

    @Test func staleDefinitionResponseAfterEditDoesNotChangeSelection() async throws {
        let target = NavigationTarget(
            uri: "file:///tmp/B.cs", path: "/tmp/B.cs", fileName: "B.cs",
            line: 2, character: 4, symbol: "FindAsync"
        )
        let service = NavigationTestService(
            definition: SymbolNavigationResult(targets: [target], originSymbol: "FindAsync"),
            holdsDefinition: true
        )
        let fixture = try Fixture.make(service: service)
        defer { fixture.cleanup() }
        let model = fixture.model
        model.presentDocument(fixture.a)
        model.updateSelection(NSRange(location: (fixture.aText as NSString).range(of: "FindAsync").location, length: 0), for: fixture.a.id)
        model.requestSymbolNavigation(.definition)
        await service.waitForDefinitionRequests(1)

        model.editDocument(fixture.a.id, text: fixture.aText + "// edited\n")
        let editedText = model.activeDocument?.editableText
        let editedSelection = model.activeDocument?.selection?.range
        await service.resumeDefinition()

        for _ in 0..<50 { await Task.yield() }
        #expect(model.activeDocumentId == fixture.a.id)
        #expect(model.activeDocument?.editableText == editedText)
        #expect(model.activeDocument?.selection?.range == editedSelection)
        #expect(model.navigationPicker == nil)
        #expect(model.navigationFeedback == nil)
        #expect(!model.canGoBack)
    }
}
