import Foundation
@testable import MinkFeatures
import Testing

private let checkoutTestSource = """
using Xunit;
namespace Harbor.Api.Tests;

public sealed class CheckoutTests
{
    [Fact]
    public void AcceptsValidPayment() { }

    [Fact]
    public void AppliesMemberDiscount() { }

    [Fact]
    public async Task DeclinesInvalidCard() { }

    [Fact]
    public void RejectsEmptyCart() { }

    [Fact(Skip = "Requires sandbox credentials")]
    public void AppliesMemberTier() { }
}

public sealed class PricingTheoryTests
{
    [Theory]
    [InlineData(100)]
    [InlineData(250)]
    public void CalculatesSalesTax(int total) { }
}
"""

@MainActor
private func makeInlineTestModel() throws -> (
    model: WorkbenchViewModel,
    document: WorkbenchDocument,
    backend: FakeTestExplorerBackend,
    tests: [String: TestCaseIdentity]
) {
    let path = "/ws/Harbor.Api.Tests/CheckoutTests.cs"
    let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
    let document = try makeWorkbenchDocument(
        id: "CheckoutTests.cs",
        fileName: "CheckoutTests.cs",
        source: checkoutTestSource,
        path: path,
        recoveryRevision: 1
    )
    let model = makeWorkbenchModel(documents: [document], active: document.id)
    let backend = FakeTestExplorerBackend()
    model.testExplorerController.bind(
        workspacePath: "/ws",
        backend: backend,
        isWorkspaceTrusted: true
    )
    let accepted = makeTestIdentity(
        id: "accepts",
        projectPath: project,
        className: "Harbor.Api.Tests.CheckoutTests",
        methodName: "AcceptsValidPayment",
        displayName: "AcceptsValidPayment",
        sourceFile: path,
        sourceLine: 7
    )
    let discount = makeTestIdentity(
        id: "discount",
        projectPath: project,
        className: "Harbor.Api.Tests.CheckoutTests",
        methodName: "AppliesMemberDiscount",
        displayName: "AppliesMemberDiscount",
        sourceFile: path,
        sourceLine: 10
    )
    let declines = makeTestIdentity(
        id: "declines",
        projectPath: project,
        className: "Harbor.Api.Tests.CheckoutTests",
        methodName: "DeclinesInvalidCard",
        displayName: "DeclinesInvalidCard",
        sourceFile: path,
        sourceLine: 13
    )
    let rejects = makeTestIdentity(
        id: "rejects",
        projectPath: project,
        className: "Harbor.Api.Tests.CheckoutTests",
        methodName: "RejectsEmptyCart",
        displayName: "RejectsEmptyCart",
        sourceFile: path,
        sourceLine: 16
    )
    let tier = makeTestIdentity(
        id: "tier",
        projectPath: project,
        className: "Harbor.Api.Tests.CheckoutTests",
        methodName: "AppliesMemberTier",
        displayName: "AppliesMemberTier",
        sourceFile: path,
        sourceLine: 21
    )
    let taxOne = makeTestIdentity(
        id: "tax-1",
        projectPath: project,
        className: "Harbor.Api.Tests.PricingTheoryTests",
        methodName: "CalculatesSalesTax",
        displayName: "CalculatesSalesTax(100, 8, 108)",
        isParameterized: true,
        sourceFile: path,
        sourceLine: 29
    )
    let taxTwo = makeTestIdentity(
        id: "tax-2",
        projectPath: project,
        className: "Harbor.Api.Tests.PricingTheoryTests",
        methodName: "CalculatesSalesTax",
        displayName: "CalculatesSalesTax(250, 5, 262.50)",
        isParameterized: true,
        sourceFile: path,
        sourceLine: 29
    )
    let tests = [accepted, discount, declines, rejects, tier, taxOne, taxTwo]
    model.testExplorerController.discoverySnapshot = makeTestDiscoverySnapshot(
        workspacePath: "/ws",
        tests: tests
    )
    model.testExplorerController.latestResultsByTestID = [
        accepted.id: makeTestResult(accepted, outcome: .passed, durationMs: 15, timestampMs: 1),
        discount.id: makeTestResult(
            discount,
            outcome: .failed,
            durationMs: 18,
            errorMessage: "Assert.Equal() Failure: Values differ",
            expected: "90.00",
            actual: "100.00",
            timestampMs: 2
        ),
        declines.id: makeTestResult(declines, outcome: .running, durationMs: 8, timestampMs: 3),
        tier.id: makeTestResult(
            tier,
            outcome: .skipped,
            skipReason: "Requires sandbox credentials",
            timestampMs: 4
        ),
        taxOne.id: makeTestResult(taxOne, outcome: .passed, durationMs: 4, timestampMs: 5),
    ]
    return (model, document, backend, [
        "accepts": accepted,
        "discount": discount,
        "declines": declines,
        "rejects": rejects,
        "tier": tier,
        "tax1": taxOne,
        "tax2": taxTwo,
    ])
}

@Suite("Inline test CodeLens (#115)")
@MainActor
struct TestExplorerCodeLensTests {
    @Test("#115 produces synced inline lenses for classes, single tests and theory methods")
    func inlineLensesForDeclarationsAndStates() throws {
        let (model, document, _, tests) = try makeInlineTestModel()
        let controller = model.codeLensController
        let annotations = controller.annotations
        #expect(!annotations.isEmpty)
        let testAnnotations = annotations.filter { $0.testLens != nil }
        #expect(!testAnnotations.isEmpty)
        #expect(testAnnotations.allSatisfy { $0.isVisible })
        #expect(testAnnotations.allSatisfy { $0.isTestLensOnly })
        #expect(model.activeDocument?.editableText == checkoutTestSource)
        #expect(controller.currentLineStarts == DocumentEditorText.lineStarts(in: checkoutTestSource))

        let outline = DocumentOutline.parse(checkoutTestSource, language: .csharp)
        func outlineEntry(named name: String) -> DocumentOutlineEntry? {
            func find(_ entries: [DocumentOutlineEntry]) -> DocumentOutlineEntry? {
                for entry in entries {
                    if entry.name == name { return entry }
                    if let nested = find(entry.children) { return nested }
                }
                return nil
            }
            return find(outline.entries)
        }
        let checkoutClassLine = try #require(outlineEntry(named: "CheckoutTests")?.line) - 1
        let pricingClassLine = try #require(outlineEntry(named: "PricingTheoryTests")?.line) - 1
        let discountMethodLine = try #require(outlineEntry(named: "AppliesMemberDiscount")?.line) - 1

        let checkoutClassLens = try #require(testAnnotations.compactMap(\.testLens).first {
            if case .classGroup(let className, _) = $0.kind { return className == "CheckoutTests" }
            return false
        })
        #expect(checkoutClassLens.declarationLine == checkoutClassLine)
        #expect(checkoutClassLens.statusText == "1 failed, 1 passed (5 tests)")
        #expect(checkoutClassLens.actionTitle == "Run all")
        #expect(
            checkoutClassLens.state
                == .mixed(passed: 1, failed: 1, skipped: 1, running: 1, total: 5)
        )
        if case .classGroup(let className, let testIDs) = checkoutClassLens.kind {
            #expect(className == "CheckoutTests")
            #expect(Set(testIDs) == Set([
                tests["accepts"]!.id,
                tests["discount"]!.id,
                tests["declines"]!.id,
                tests["rejects"]!.id,
                tests["tier"]!.id,
            ]))
        } else {
            Issue.record("Expected class group lens")
        }

        let pricingClassLens = try #require(testAnnotations.compactMap(\.testLens).first {
            if case .classGroup(let className, _) = $0.kind { return className == "PricingTheoryTests" }
            return false
        })
        #expect(pricingClassLens.declarationLine == pricingClassLine)
        #expect(pricingClassLens.statusText == "1 passed (2 tests)")
        #expect(pricingClassLens.actionTitle == "Run all")

        func singleLens(_ id: String) throws -> InlineTestLens {
            try #require(testAnnotations.compactMap(\.testLens).first {
                if case .singleTest(let testID) = $0.kind { return testID == id }
                return false
            })
        }

        let passedLens = try singleLens(tests["accepts"]!.id)
        #expect(passedLens.state == .passed(durationMs: 15))
        #expect(passedLens.statusText == "Passed (15 ms)")
        #expect(passedLens.actionTitle == "Run")

        let failedLens = try singleLens(tests["discount"]!.id)
        #expect(failedLens.declarationLine == discountMethodLine)
        #expect(failedLens.state == .failed(durationMs: 18, message: "Assert.Equal() Failure: Values differ"))
        #expect(failedLens.statusText == "Failed (18 ms)")
        #expect(failedLens.actionTitle == "Run")

        let runningLens = try singleLens(tests["declines"]!.id)
        #expect(runningLens.state == .running(elapsedMs: 8))
        #expect(runningLens.statusText == "Running (8 ms)")
        #expect(runningLens.actionTitle == "Cancel")

        let notRunLens = try singleLens(tests["rejects"]!.id)
        #expect(notRunLens.state == .notRun)
        #expect(notRunLens.statusText == "Not run")
        #expect(notRunLens.actionTitle == "Run")

        let skippedLens = try singleLens(tests["tier"]!.id)
        #expect(skippedLens.state == .skipped(reason: "Requires sandbox credentials"))
        #expect(skippedLens.statusText == "Skipped (Requires sandbox credentials)")
        #expect(skippedLens.actionTitle == "Run")

        let theoryLens = try #require(testAnnotations.compactMap(\.testLens).first {
            if case .theoryMethod(let methodName, _) = $0.kind {
                return methodName == "CalculatesSalesTax"
            }
            return false
        })
        if case .theoryMethod(let methodName, let testIDs) = theoryLens.kind {
            #expect(methodName == "CalculatesSalesTax")
            #expect(Set(testIDs) == Set([tests["tax1"]!.id, tests["tax2"]!.id]))
        } else {
            Issue.record("Expected theory method lens")
        }
        #expect(theoryLens.state == .mixed(passed: 1, failed: 0, skipped: 0, running: 0, total: 2))
        #expect(theoryLens.statusText == "1 passed (2 tests)")
        #expect(theoryLens.actionTitle == "Run all")
        #expect(document.id == model.activeDocumentId)
    }

    @Test("#115 activating inline lenses runs only the selected test, class or transitions and cancels while running")
    func inlineLensActivationRoutes() throws {
        let (model, _, backend, tests) = try makeInlineTestModel()
        let controller = model.codeLensController

        func annotation(for lensPredicate: (InlineTestLens) -> Bool) throws -> CodeLensAnnotation {
            try #require(controller.annotations.first { annotation in
                guard let lens = annotation.testLens else { return false }
                return lensPredicate(lens)
            })
        }

        let passedAnnotation = try annotation { lens in
            if case .singleTest(let id) = lens.kind { return id == tests["accepts"]!.id }
            return false
        }
        controller.activate(
            annotationId: passedAnnotation.id,
            action: .runTest,
            in: model
        )
        #expect(backend.singleRunCalls.count == 1)
        #expect(backend.singleRunCalls.last?.testID == tests["accepts"]!.id)
        #expect(backend.groupRunRequests.isEmpty)

        let checkoutAnnotation = try annotation { lens in
            if case .classGroup(let className, _) = lens.kind { return className == "CheckoutTests" }
            return false
        }
        controller.activate(
            annotationId: checkoutAnnotation.id,
            action: .runAllTests,
            in: model
        )
        let classRequest = try #require(backend.groupRunRequests.last)
        #expect(classRequest.kind == .classGroup)
        #expect(classRequest.className == "CheckoutTests")
        #expect(classRequest.projectPath == "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj")
        #expect(classRequest.testIDs.isEmpty)

        let theoryAnnotation = try annotation { lens in
            if case .theoryMethod(let methodName, _) = lens.kind { return methodName == "CalculatesSalesTax" }
            return false
        }
        controller.activate(
            annotationId: theoryAnnotation.id,
            action: .runAllTests,
            in: model
        )
        let theoryRequest = try #require(backend.groupRunRequests.last)
        #expect(theoryRequest.kind == .methodGroup)
        #expect(theoryRequest.methodName == "CalculatesSalesTax")
        #expect(Set(theoryRequest.testIDs) == Set([tests["tax1"]!.id, tests["tax2"]!.id]))

        // While running, activating the lens cancels the active run.
        let runningTest = tests["declines"]!
        model.testExplorerController.activeRun = makeTestRunSnapshot(
            runID: 42,
            state: .running,
            results: [
                makeTestResult(runningTest, outcome: .running, runID: 42, durationMs: 8, timestampMs: 1),
            ],
            groupKind: .explicitList,
            scopeLabel: runningTest.displayName
        )
        let runningAnnotation = try annotation { lens in
            if case .singleTest(let id) = lens.kind { return id == runningTest.id }
            return false
        }
        #expect(runningAnnotation.testLens?.actionTitle == "Cancel")
        controller.activate(
            annotationId: runningAnnotation.id,
            action: .cancelTestRun,
            in: model
        )
        #expect(backend.cancelledRunIDs == [42])

        // A single primary annotation click routes to the test action too.
        let notRunAnnotation = try annotation { lens in
            if case .singleTest(let id) = lens.kind { return id == tests["rejects"]!.id }
            return false
        }
        let singleCallsBefore = backend.singleRunCalls.count
        controller.activate(annotationId: notRunAnnotation.id, in: model)
        #expect(backend.singleRunCalls.count == singleCallsBefore + 1)
        #expect(backend.singleRunCalls.last?.testID == tests["rejects"]!.id)
    }

    @Test("#115 editing away a declaration immediately retires its lens without touching source lines")
    func editingDeclarationRetiresLensWithoutMutatingText() throws {
        let (model, document, _, tests) = try makeInlineTestModel()
        let controller = model.codeLensController
        let lineCountBefore = DocumentEditorText.lineStarts(in: checkoutTestSource).count
        let lensBefore = try #require(controller.annotations.compactMap(\.testLens).first {
            if case .singleTest(let id) = $0.kind { return id == tests["discount"]!.id }
            return false
        })

        let editedSource = checkoutTestSource.replacingOccurrences(
            of: "public void AppliesMemberDiscount() { }",
            with: "public void RetiredDiscount() { }"
        )
        #expect(editedSource != checkoutTestSource)
        model.editDocument(document.id, text: editedSource)

        #expect(model.activeDocument?.editableText == editedSource)
        let editedStarts = DocumentEditorText.lineStarts(in: editedSource)
        #expect(editedStarts.count == lineCountBefore)
        #expect(controller.currentLineStarts == editedStarts)
        #expect(!controller.annotations.contains { $0.testLens?.id == lensBefore.id })
        #expect(!controller.annotations.contains { annotation in
            if case .singleTest(let id) = annotation.testLens?.kind {
                return id == tests["discount"]!.id
            }
            return false
        })
        // Unrelated declarations keep their lenses, and the edited line's old
        // test is not attached to the renamed declaration.
        #expect(controller.annotations.contains { annotation in
            if case .singleTest(let id) = annotation.testLens?.kind {
                return id == tests["accepts"]!.id
            }
            return false
        })
        #expect(!controller.annotations.contains { $0.name == "RetiredDiscount" })
        #expect(!controller.annotations.contains { $0.name == "AppliesMemberDiscount" })
    }
}

@Suite("Real-time Test CodeLens and popover parity")
@MainActor
struct TestExplorerCodeLensParityTests {
    @Test("#115 real-time syntax lens appears before discovery, runs method directly, and retires on edit")
    func syntaxLensBeforeDiscoveryRunsAndRetires() async throws {
        let path = "/ws/Harbor.Api.Tests/LiveTests.cs"
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let source = """
        using Xunit;
        namespace Harbor.Api.Tests;
        public class LiveTests
        {
            [Fact]
            public void RunsImmediately() { }
        }
        """
        let document = try makeWorkbenchDocument(
            id: "LiveTests.cs",
            fileName: "LiveTests.cs",
            source: source,
            path: path,
            recoveryRevision: 1
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let backend = FakeTestExplorerBackend()
        model.testExplorerController.bind(
            workspacePath: "/ws",
            backend: backend,
            isWorkspaceTrusted: true
        )
        model.testExplorerController.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: "harbor",
                name: "Harbor.Api.Tests",
                path: project,
                frameworks: ["net9.0"]
            ),
        ])
        model.testExplorerController.discoverySnapshot = makeTestDiscoverySnapshot(
            workspacePath: "/ws",
            state: .ready,
            tests: []
        )

        let lenses = model.testExplorerController.inlineTestLenses(
            for: path,
            text: source,
            version: 1
        )
        let methodLens = try #require(lenses.first {
            $0.declarationName == "RunsImmediately" && !$0.kind.isGroup
        })
        #expect(methodLens.state == .notRun)
        #expect(methodLens.statusText == "Not run")
        #expect(methodLens.actionTitle == "Run")
        #expect(methodLens.projectPath == project)
        #expect(methodLens.framework == "net9.0")
        let classLens = try #require(lenses.first { $0.kind.className == "LiveTests" })
        #expect(classLens.testIDs.contains(where: methodLens.testIDs.contains))

        model.codeLensController.refresh(in: model)
        let annotation = try #require(model.codeLensController.annotations.first {
            $0.testLens?.declarationName == "RunsImmediately"
        })
        model.codeLensController.activate(
            annotationId: annotation.id,
            action: .runTest,
            in: model
        )
        let request = try #require(backend.groupRunRequests.last)
        #expect(request.kind == .methodGroup)
        #expect(request.methodName == "RunsImmediately")
        #expect(request.className == "Harbor.Api.Tests.LiveTests")
        #expect(request.projectPath == project)
        #expect(request.framework == "net9.0")
        #expect(request.testIDs.isEmpty)

        // Removing the test attribute immediately retires the lens and keeps line mapping intact.
        let edited = source.replacingOccurrences(of: "[Fact]", with: "//   ")
        #expect(edited != source)
        model.editDocument(document.id, text: edited)
        #expect(model.activeDocument?.editableText == edited)
        #expect(model.codeLensController.currentLineStarts == DocumentEditorText.lineStarts(in: edited))
        #expect(!model.codeLensController.annotations.contains {
            $0.testLens?.declarationName == "RunsImmediately"
        })
        let refreshed = model.testExplorerController.inlineTestLenses(
            for: path,
            text: edited,
            version: 2
        )
        #expect(!refreshed.contains { $0.declarationName == "RunsImmediately" })
    }

    @Test("#115 popover exposes context, live cases, failure and inspect action updates")
    func popoverLiveUpdates() async throws {
        let (model, _, backend, tests) = try makeInlineTestModel()
        let controller = model.testExplorerController
        let lenses = controller.inlineTestLenses(
            for: "/ws/Harbor.Api.Tests/CheckoutTests.cs",
            text: checkoutTestSource,
            version: 1
        )
        let classLens = try #require(lenses.first {
            if case .classGroup(let className, _) = $0.kind { return className == "CheckoutTests" }
            return false
        })
        controller.openInlineTestLensPopover(classLens)
        let initial = try #require(controller.activeCodeLensPopover)
        #expect(initial.id == classLens.id)
        #expect(initial.title == "CheckoutTests")
        #expect(initial.contextLabel == "Harbor.Api.Tests · net9.0 · xUnit")
        #expect(initial.cases.count == 5)
        #expect(initial.failedResult?.testID == tests["discount"]!.id)
        #expect(initial.primaryTestID == tests["discount"]!.id)

        backend.emitCase(
            makeTestResult(
                tests["discount"]!,
                outcome: .passed,
                runID: 99,
                durationMs: 5,
                timestampMs: 500
            )
        )
        await waitUntil {
            controller.latestResultsByTestID[tests["discount"]!.id]?.outcome == .passed
        }
        let afterPass = try #require(controller.activeCodeLensPopover)
        #expect(afterPass.cases.first { $0.testID == tests["discount"]!.id }?.outcome == .passed)
        #expect(afterPass.cases.first { $0.testID == tests["discount"]!.id }?.durationMs == 5)
        #expect(afterPass.failedResult == nil)
        #expect(afterPass.primaryTestID == classLens.testIDs.first)

        backend.emitRun(
            makeTestRunSnapshot(
                runID: 100,
                state: .running,
                results: [
                    makeTestResult(
                        tests["rejects"]!,
                        outcome: .failed,
                        runID: 100,
                        durationMs: 7,
                        errorMessage: "boom",
                        timestampMs: 600
                    ),
                ]
            )
        )
        await waitUntil { controller.activeRun?.runID == 100 }
        let afterFailure = try #require(controller.activeCodeLensPopover)
        #expect(afterFailure.cases.first { $0.testID == tests["rejects"]!.id }?.outcome == .failed)
        #expect(afterFailure.failedResult?.testID == tests["rejects"]!.id)
        #expect(afterFailure.primaryTestID == tests["rejects"]!.id)

        controller.dismissInlineTestLensPopover()
        #expect(controller.activeCodeLensPopover == nil)
        model.codeLensController.refresh(in: model)
        let classAnnotation = try #require(model.codeLensController.annotations.first {
            if case .classGroup(let className, _) = $0.testLens?.kind { return className == "CheckoutTests" }
            return false
        })
        model.codeLensController.activate(
            annotationId: classAnnotation.id,
            action: .inspectTestLens,
            in: model
        )
        #expect(controller.activeCodeLensPopover?.lens.id != nil)
    }

    @Test("#115 removing a test attribute retires a discovered lens immediately")
    func removingAttributeRetiresDiscoveredLens() throws {
        let (model, document, _, tests) = try makeInlineTestModel()
        let controller = model.codeLensController
        let discount = try #require(tests["discount"])
        #expect(controller.annotations.contains { annotation in
            if case .singleTest(let id) = annotation.testLens?.kind { return id == discount.id }
            return false
        })
        let edited = checkoutTestSource.replacingOccurrences(
            of: "    [Fact]\n    public void AppliesMemberDiscount() { }",
            with: "    // removed\n    public void AppliesMemberDiscount() { }"
        )
        #expect(edited != checkoutTestSource)
        model.editDocument(document.id, text: edited)
        #expect(controller.currentLineStarts == DocumentEditorText.lineStarts(in: edited))
        #expect(!controller.annotations.contains { annotation in
            if case .singleTest(let id) = annotation.testLens?.kind { return id == discount.id }
            return false
        })
        #expect(controller.annotations.contains { annotation in
            if case .singleTest(let id) = annotation.testLens?.kind {
                return id == tests["accepts"]?.id
            }
            return false
        })
    }
}
