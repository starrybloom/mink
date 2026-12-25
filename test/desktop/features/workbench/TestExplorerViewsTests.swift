import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
@testable import MinkShell
import SwiftUI
import Testing

private func makeTestViewsDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.test-explorer-views.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

extension DesktopAppKitTestSuite {
    @Suite("Test Explorer Views, Overlays, CodeLens & Testing Settings (Milestone 18)")
    @MainActor
    struct TestExplorerViewsTests {
        private let inspectorSize = CGSize(width: 444, height: 1034)
        private let overlaySize = CGSize(width: 900, height: 700)
        private let settingsSize = CGSize(width: 1080, height: 808)

        private func audit<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name = .darkAqua
        ) -> [AccessibleElementSnapshot] {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
            return AccessibilityAuditHelper.audit(
                view,
                size: size,
                appearance: appearance
            )
        }

        private func allText(in elements: [AccessibleElementSnapshot]) -> String {
            (elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value))
                .joined(separator: "\n")
        }

        private func makePopulatedModel(
            trusted: Bool = true
        ) -> (model: WorkbenchViewModel, backend: FakeTestExplorerBackend, tests: [TestCaseIdentity]) {
            let model = WorkbenchViewModel()
            model.workspaceTitle = "Harbor.sln"
            let backend = FakeTestExplorerBackend()
            model.testExplorerController.bind(
                workspacePath: "/ws",
                backend: backend,
                isWorkspaceTrusted: trusted
            )
            let projectPath = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
            let corePath = "/ws/Harbor.Core.Tests/Harbor.Core.Tests.csproj"
            let t1 = makeTestIdentity(
                id: "t1",
                projectPath: projectPath,
                projectName: "Harbor.Api.Tests",
                framework: "net9.0",
                className: "Harbor.Api.Tests.CheckoutTests",
                methodName: "AcceptsValidPayment"
            )
            let t2 = makeTestIdentity(
                id: "t2",
                projectPath: projectPath,
                projectName: "Harbor.Api.Tests",
                framework: "net9.0",
                className: "Harbor.Api.Tests.CheckoutTests",
                methodName: "AppliesMemberDiscount"
            )
            let t3 = makeTestIdentity(
                id: "t3",
                projectPath: projectPath,
                projectName: "Harbor.Api.Tests",
                framework: "net8.0",
                className: "Harbor.Api.Tests.CheckoutTests",
                methodName: "AppliesMemberDiscount"
            )
            let t4 = makeTestIdentity(
                id: "t4",
                projectPath: projectPath,
                projectName: "Harbor.Api.Tests",
                framework: "net9.0",
                className: "Harbor.Api.Tests.CheckoutTests",
                methodName: "DeclinesInvalidCard"
            )
            let t5 = makeTestIdentity(
                id: "t5",
                projectPath: corePath,
                projectName: "Harbor.Core.Tests",
                framework: "net9.0",
                className: "Harbor.Core.Tests.OrderServiceTests",
                methodName: "AppliesMemberTierDiscount"
            )
            let tests = [t1, t2, t3, t4, t5]
            model.testExplorerController.availableTargets = [
                DotnetTargetDescriptor(
                    id: projectPath,
                    name: "Harbor.Api.Tests",
                    path: projectPath,
                    frameworks: ["net8.0", "net9.0"]
                ),
                DotnetTargetDescriptor(
                    id: corePath,
                    name: "Harbor.Core.Tests",
                    path: corePath,
                    frameworks: ["net9.0"]
                ),
            ]
            model.testExplorerController.discoverySnapshot = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .ready,
                tests: tests
            )
            model.testExplorerController.latestResultsByTestID = [
                t1.id: makeTestResult(t1, outcome: .passed, durationMs: 15, timestampMs: 1),
                t2.id: makeTestResult(
                    t2,
                    outcome: .failed,
                    durationMs: 18,
                    errorMessage: "Assert.Equal() Failure: Values differ",
                    expected: "90.00",
                    actual: "100.00",
                    stdout: "Applying member discount for VIP tier",
                    stackFrames: [
                        TestStackFrame(
                            filePath: "/ws/Harbor.Api.Tests/CheckoutTests.cs",
                            fileName: "CheckoutTests.cs",
                            line: 24,
                            symbol: "CheckoutTests.AppliesMemberDiscount()"
                        ),
                    ],
                    timestampMs: 2
                ),
                t3.id: makeTestResult(t3, outcome: .passed, durationMs: 14, timestampMs: 3),
                t4.id: makeTestResult(
                    t4,
                    outcome: .skipped,
                    skipReason: "Requires sandbox credentials",
                    timestampMs: 4
                ),
                t5.id: makeTestResult(t5, outcome: .passed, durationMs: 21, timestampMs: 5),
            ]
            model.testExplorerController.selectedTestID = t2.id
            return (model, backend, tests)
        }

        // MARK: - Populated Inspector & Failure Details (`EXoCS`, `VptoG`)

        @Test("Populated multi-framework inspector renders tree, failure details, skipped row, and 444pt sizing in Dark & Light")
        func populatedInspectorAndFailureDetails() {
            let (model, _, _) = makePopulatedModel()
            model.selectedRightRailTab = .tests
            model.isInspectorVisible = true
            #expect(model.effectiveInspectorWidth(forAvailableWidth: 900) == 444)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(
                    TestExplorerInspectorView(viewModel: model),
                    size: inspectorSize,
                    appearance: appearance
                )
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("workbench.tests.inspector"))
                #expect(ids.contains("workbench.tests.title"))
                #expect(ids.contains("workbench.tests.search"))
                #expect(ids.contains("workbench.tests.runAll"))
                #expect(ids.contains("workbench.tests.rerunFailed"))
                #expect(ids.contains("workbench.tests.targetPicker"))
                #expect(ids.contains("workbench.tests.groupBy"))
                #expect(ids.contains("workbench.tests.detail"))

                #expect(text.contains("Tests"))
                #expect(text.contains("Run all"))
                #expect(text.contains("Rerun failed (1)"))
                #expect(text.contains("5 tests"))
                #expect(text.contains("3 passed"))
                #expect(text.contains("1 failed"))
                #expect(text.contains("1 skipped"))
                #expect(text.contains("Harbor.Api.Tests"))
                #expect(text.contains("CheckoutTests"))
                #expect(text.contains("Skipped · Requires sandbox credentials"))
                #expect(text.contains("Assert.Equal() Failure: Values differ"))
                #expect(text.contains("90.00"))
                #expect(text.contains("100.00"))
                #expect(text.contains("CheckoutTests.cs:24"))
                #expect(text.contains("1 of 1 failures"))
            }

            // Output & Stack trace tabs render cleanly
            model.testExplorerController.selectedFailureTab = .output
            let outputText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(outputText.contains("Applying member discount for VIP tier"))

            model.testExplorerController.selectedFailureTab = .stackTrace
            let stackText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(stackText.contains("1 clickable frame"))
            #expect(stackText.contains("CheckoutTests.cs:24"))
        }

        // MARK: - Discovery States (`i4kl9`, `yKCKg`, `h65X5e`, `ouWWv`)

        @Test("Discovery progress, no tests found, missing runtime, and failed-stale states render Pencil copy")
        func discoveryLifecycleStates() {
            let (model, _, tests) = makePopulatedModel()

            // 1. Discovering in progress (`i4kl9`)
            var discovering = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .discovering,
                tests: tests
            )
            discovering.completedTargets = 3
            discovering.totalTargets = 5
            discovering.currentProject = "Harbor.Api.Tests"
            discovering.executedCount = 0
            model.testExplorerController.discoverySnapshot = discovering
            let progText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(progText.contains("Discovering tests…"))
            #expect(progText.contains("Discovering test assemblies"))
            #expect(progText.contains("3 / 5"))
            #expect(progText.contains("Reading metadata only — test bodies are not executed."))
            #expect(progText.contains("Cancel"))

            // 2. No tests found (`yKCKg`)
            model.testExplorerController.discoverySnapshot = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .noTests,
                tests: [],
                targetStatuses: [
                    TestTargetStatus(
                        projectPath: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
                        projectName: "Harbor.Api.Tests",
                        framework: "net9.0",
                        state: .noTests,
                        testCount: 0
                    ),
                ]
            )
            let emptyElements = audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize)
            let emptyText = allText(in: emptyElements)
            #expect(emptyText.contains("0 tests"))
            #expect(emptyText.contains("Rediscover"))
            #expect(emptyText.contains("Change target"))
            #expect(emptyText.contains("No tests were executed."))

            // 3. Missing runtime (`h65X5e`)
            model.testExplorerController.discoverySnapshot = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .missingRuntime,
                tests: [],
                requiredRuntime: ".NET SDK 9.0",
                detectedRuntime: ".NET SDK 8.0.10",
                targetStatuses: [
                    TestTargetStatus(
                        projectPath: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
                        projectName: "Harbor.Api.Tests",
                        framework: "net9.0",
                        state: .missingRuntime,
                        testCount: 0
                    ),
                ]
            )
            let missingText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(missingText.contains("Test runtime not found"))
            #expect(missingText.contains("SDK missing"))
            #expect(missingText.contains("Required runtime"))
            #expect(missingText.contains(".NET SDK 9.0"))
            #expect(missingText.contains(".NET SDK 8.0.10"))
            #expect(missingText.contains("Retry discovery"))
            #expect(missingText.contains("Open .NET settings"))

            // 4. Failed with stale results (`ouWWv`)
            var stale = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .failedStale,
                tests: tests,
                isStale: true,
                errorMessage: "The xUnit adapter stopped while loading Harbor.Integration.Tests.dll (exit code 134)."
            )
            stale.lastSucceededTimestampMs = UInt64(max(0, (Date().timeIntervalSince1970 - 600) * 1000))
            model.testExplorerController.discoverySnapshot = stale
            let staleText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(staleText.contains("Discovery failed"))
            #expect(staleText.contains("Stale"))
            #expect(staleText.contains("Retry discovery"))
            #expect(staleText.contains("Showing the last successful discovery. Treat these results as stale until discovery succeeds."))
        }

        // MARK: - Filter, Restricted Workspace, Running/Cancelled & Unavailable (`nX9Ds`, `BZMiK`, `Ed7gW`, `FIdMl`, `pefLD`, `mdC1J`)

        @Test("Active filter, empty filter, restricted cached workspace, running/cancelled run, and unavailable failed test render accurately")
        func filterRestrictedRunningCancelledAndUnavailableStates() {
            let (model, _, tests) = makePopulatedModel(trusted: true)

            // Active filter (`nX9Ds`)
            model.testExplorerController.searchQuery = "member"
            let filteredText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(filteredText.contains("3 of 5 tests"))
            #expect(filteredText.contains("Filtered: member"))

            // Empty filter (`BZMiK`)
            model.testExplorerController.searchQuery = "payment timeout"
            let emptyFilterText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(emptyFilterText.contains("0 of 5 tests"))
            #expect(emptyFilterText.contains("Clear Filter"))
            #expect(emptyFilterText.contains("Your previous tree, expansion and selection are kept until you clear the filter."))
            model.testExplorerController.clearSearch()

            // Restricted workspace + unverified cached results (`Ed7gW`)
            model.testExplorerController.isWorkspaceTrusted = false
            var cached = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .restrictedCached,
                tests: tests,
                isUnverifiedCache: true,
                cachedTimestampMs: UInt64(max(0, (Date().timeIntervalSince1970 - 172_800) * 1000))
            )
            cached.isUnverifiedCache = true
            model.testExplorerController.discoverySnapshot = cached
            let restrictedText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(restrictedText.contains("Restricted workspace"))
            #expect(restrictedText.contains("Untrusted"))
            #expect(restrictedText.contains("Trust workspace…"))
            #expect(restrictedText.contains("Discover manually"))
            #expect(restrictedText.contains("Cached results · Unverified"))
            #expect(restrictedText.contains("Refresh results"))
            #expect(restrictedText.contains("Runs only when you choose it"))
            #expect(restrictedText.contains("Unverified"))

            // Group running (`FIdMl`)
            model.testExplorerController.isWorkspaceTrusted = true
            model.testExplorerController.discoverySnapshot = makeTestDiscoverySnapshot(
                workspacePath: "/ws",
                state: .ready,
                tests: tests
            )
            let activeResults = [
                makeTestResult(tests[0], outcome: .passed, runID: 7, durationMs: 15),
                makeTestResult(tests[1], outcome: .running, runID: 7, durationMs: 8),
                makeTestResult(tests[2], outcome: .queued, runID: 7),
            ]
            model.testExplorerController.activeRun = makeTestRunSnapshot(
                runID: 7,
                state: .running,
                results: activeResults,
                groupKind: .classGroup,
                scopeLabel: "CheckoutTests",
                durationMs: 42_000
            )
            let runningText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(runningText.contains("Running CheckoutTests"))
            #expect(runningText.contains("Cancel"))
            #expect(runningText.contains("Cancel stops this test, clears queued tests and keeps completed outcomes."))

            // Cancelled run (`pefLD`)
            model.testExplorerController.activeRun = nil
            model.testExplorerController.lastCompletedRun = makeTestRunSnapshot(
                runID: 7,
                state: .cancelled,
                results: [
                    makeTestResult(tests[0], outcome: .passed, runID: 7, durationMs: 15),
                    makeTestResult(tests[1], outcome: .notRun, runID: 7),
                    makeTestResult(tests[2], outcome: .notRun, runID: 7),
                ],
                groupKind: .classGroup,
                scopeLabel: "CheckoutTests",
                durationMs: 72_000
            )
            let cancelledText = allText(in: audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize))
            #expect(cancelledText.contains("Cancelled"))
            #expect(cancelledText.contains("Queued tests were cleared and marked Not run. Completed outcomes are retained."))
            #expect(cancelledText.contains("Rerun not run (2)"))
            #expect(cancelledText.contains("Unrun tests never count as passing. Rerun them to get a verified outcome."))

            // Rerun failed disabled + unavailable test (`mdC1J`)
            model.testExplorerController.lastCompletedRun = nil
            model.testExplorerController.latestResultsByTestID = Dictionary(
                uniqueKeysWithValues: tests.map { ($0.id, makeTestResult($0, outcome: .passed, durationMs: 10)) }
            )
            model.testExplorerController.unavailableFailedTests = [
                TestUnavailableItem(
                    testID: "gone-1",
                    displayName: "CheckoutTests.HandlesExpiredAuthorization"
                ),
            ]
            let unavailElements = audit(TestExplorerInspectorView(viewModel: model), size: inspectorSize)
            let unavailText = allText(in: unavailElements)
            #expect(unavailText.contains("Rerun failed (0)"))
            #expect(unavailText.contains("Unavailable test"))
            #expect(unavailText.contains("HandlesExpiredAuthorization"))
            #expect(unavailText.contains("Rerun Failed is disabled while this scope has no failed tests."))
        }

        // MARK: - Overlays (`SmQ4r`, `IiCRN`)

        @Test("TestExplorerOverlaysView renders parameterized ambiguity modal and declaration disambiguation chooser in Dark & Light")
        func overlaysRenderAmbiguityAndDeclarationChooser() {
            let (model, _, _) = makePopulatedModel()

            // 1. Ambiguous parameterized modal (`SmQ4r`)
            model.testExplorerController.pendingAmbiguity = TestRunAmbiguity(
                selectedTestID: "tax-1",
                selectedDisplayName: "CalculatesSalesTax(100, 8, 108)",
                methodName: "CalculatesSalesTax",
                runner: .xUnit,
                matchingTestIDs: ["tax-1", "tax-2"],
                matchingDisplayNames: [
                    "CalculatesSalesTax(100, 8, 108)",
                    "CalculatesSalesTax(250, 5, 262.50)",
                ],
                explanation: "xUnit applies runner filters to the test method. Running one [InlineData] case would execute all 2 cases in CalculatesSalesTax."
            )

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(
                    TestExplorerOverlaysView(viewModel: model),
                    size: overlaySize,
                    appearance: appearance
                )
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)
                #expect(ids.contains("workbench.tests.ambiguity.modal"))
                #expect(ids.contains("workbench.tests.ambiguity.cancel"))
                #expect(ids.contains("workbench.tests.ambiguity.confirm"))
                #expect(text.contains("Can't run a single data row"))
                #expect(text.contains("CalculatesSalesTax(100, 8, 108)"))
                #expect(text.contains("Available runner filter: method only · no per-row filter"))
                #expect(text.contains("Run all 2 cases"))
                #expect(text.contains("Nothing runs unless you explicitly choose Run all 2 cases."))
            }

            // 2. Declaration disambiguation chooser (`IiCRN`)
            model.testExplorerController.pendingAmbiguity = nil
            model.testExplorerController.pendingDeclarationChooser = TestDeclarationChooserState(
                testID: "try-discount",
                testDisplayName: "TryApplyDiscount",
                methodName: "TryApplyDiscount",
                candidates: [
                    TestDeclarationCandidate(
                        filePath: "/ws/Harbor.Api.Tests/CheckoutTests.cs",
                        displayLocation: "Harbor.Api.Tests / CheckoutTests.cs · 48",
                        line: 48,
                        column: 17,
                        signature: "TryApplyDiscount(string code)",
                        previewLines: [
                            "[Fact]",
                            "public void TryApplyDiscount(string code)",
                        ]
                    ),
                    TestDeclarationCandidate(
                        filePath: "/ws/Harbor.Api.Tests/OrderServiceTests.cs",
                        displayLocation: "Harbor.Api.Tests / OrderServiceTests.cs · 22",
                        line: 22,
                        column: 17,
                        signature: "TryApplyDiscount(Order order)",
                        previewLines: [
                            "[Fact]",
                            "public void TryApplyDiscount(Order order)",
                        ]
                    ),
                ]
            )

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(
                    TestExplorerOverlaysView(viewModel: model),
                    size: overlaySize,
                    appearance: appearance
                )
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)
                #expect(ids.contains("workbench.tests.declarationChooser"))
                #expect(ids.contains("workbench.tests.declarationChooser.row.0"))
                #expect(ids.contains("workbench.tests.declarationChooser.row.1"))
                #expect(text.contains("Open Declaration · TryApplyDiscount"))
                #expect(text.contains("2 matches"))
                #expect(text.contains("TryApplyDiscount(string code)"))
                #expect(text.contains("Harbor.Api.Tests / CheckoutTests.cs · 48"))
                #expect(text.contains("TryApplyDiscount(Order order)"))
                #expect(text.contains("↑↓  Navigate       Return  Open       Escape  Cancel"))
            }
        }

        // MARK: - Inline Test CodeLens (`ghVjw`, #115)

        @Test("CodeLensAnnotationRowView renders all inline test states in Dark & Light")
        func inlineTestCodeLensRowsRenderAllStates() {
            let cases: [(id: String, kind: InlineTestLensKind, state: InlineTestLensState, expectedStatus: String, expectedAction: String)] = [
                (
                    "class-agg",
                    .classGroup(className: "CheckoutTests", testIDs: ["1", "2", "3", "4", "5"]),
                    .mixed(passed: 1, failed: 1, skipped: 1, running: 0, total: 5),
                    "1 failed, 1 passed (5 tests)",
                    "Run all"
                ),
                ("passed", .singleTest(testID: "1"), .passed(durationMs: 15), "Passed (15 ms)", "Run"),
                ("failed", .singleTest(testID: "2"), .failed(durationMs: 18, message: "boom"), "Failed (18 ms)", "Run"),
                ("running", .singleTest(testID: "3"), .running(elapsedMs: 8), "Running (8 ms)", "Cancel"),
                ("not-run", .singleTest(testID: "4"), .notRun, "Not run", "Run"),
                (
                    "skipped",
                    .singleTest(testID: "5"),
                    .skipped(reason: "Requires sandbox credentials"),
                    "Skipped (Requires sandbox credentials)",
                    "Run"
                ),
            ]

            for testCase in cases {
                let lens = InlineTestLens(
                    id: testCase.id,
                    declarationLine: 10,
                    projectPath: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
                    framework: "net9.0",
                    kind: testCase.kind,
                    state: testCase.state
                )
                let annotation = CodeLensAnnotation(
                    id: testCase.id,
                    path: "/ws/Harbor.Api.Tests/CheckoutTests.cs",
                    name: "CheckoutTests",
                    kind: .method,
                    range: LspRange(
                        start: LspPosition(line: 10, character: 0),
                        end: LspPosition(line: 10, character: 10)
                    ),
                    documentVersion: 1,
                    references: .unsupported,
                    implementations: .unsupported,
                    testLens: lens,
                    isTestLensOnly: true
                )

                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    let elements = audit(
                        CodeLensAnnotationRowView(annotation: annotation),
                        size: CGSize(width: 420, height: 32),
                        appearance: appearance
                    )
                    let ids = Set(elements.compactMap(\.identifier))
                    let text = allText(in: elements)
                    #expect(ids.contains("workbench.codelens.test.\(testCase.id)"))
                    #expect(text.contains(testCase.expectedStatus))
                    #expect(text.contains(testCase.expectedAction))
                }
            }
        }

        // MARK: - Settings -> Testing (`eFHlo`, #109)

        @Test("Settings -> Testing renders Pencil Discovery tab, persists toggle, resets default, and handles notifications")
        func testingSettingsViewAndNotifications() throws {
            let (defaults, suiteName) = makeTestViewsDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let navigation = SettingsNavigationModel(selectedCategory: .testing)
            #expect(preferences.testingAutoDiscoveryEnabled == false)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = PreferencesSettingsView(
                    preferences: preferences,
                    navigation: navigation
                )
                let elements = audit(view, size: settingsSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                for section in TestingSettingsView.Section.allCases {
                    #expect(ids.contains("settings.testing.section.\(section.rawValue)"))
                }
                #expect(ids.contains("settings.testing.autoDiscovery.toggle"))
                #expect(ids.contains("settings.testing.resetDefaults"))

                #expect(text.contains("Test discovery"))
                #expect(text.contains("Choose when Mink discovers tests and whether automatic discovery runs on trusted solutions."))
                #expect(text.contains("Discover tests automatically"))
                #expect(text.contains("Discover tests when a trusted solution opens. Discovery reads test assemblies but does not execute test bodies."))
                #expect(text.contains("Trusted solutions only"))
                #expect(text.contains("Show Run Discovery on demand; nothing runs when a solution opens"))
                #expect(text.contains("Opt-in for each solution. Restricted workspaces never run discovery automatically."))
                #expect(text.contains("Discovery details"))
                #expect(text.contains("Every target framework in each test project, kept distinct"))
                #expect(text.contains("xUnit, NUnit and MSTest adapters found in the solution"))
                #expect(text.contains("Keep the last successful list marked Stale and offer Retry"))
                #expect(text.contains("Automatic discovery does not run in restricted workspaces."))
                #expect(text.contains("Reset Testing Defaults…"))

                let toggle = try #require(elements.first { $0.identifier == "settings.testing.autoDiscovery.toggle" })
                #expect(toggle.value == "0" || toggle.value == "Off")
            }

            // Persistence, live reflected toggle state, & reset
            #expect(preferences.setTestingAutoDiscoveryEnabled(true))
            let onElements = audit(
                PreferencesSettingsView(preferences: preferences, navigation: navigation),
                size: settingsSize,
                appearance: .darkAqua
            )
            let onToggle = try #require(onElements.first { $0.identifier == "settings.testing.autoDiscovery.toggle" })
            #expect(onToggle.value == "1" || onToggle.value == "On")
            let reloaded = DesktopPreferencesStore(defaults: defaults)
            #expect(reloaded.testingAutoDiscoveryEnabled == true)
            preferences.resetToDefault(.testingAutoDiscoveryEnabled)
            #expect(preferences.testingAutoDiscoveryEnabled == false)

            // Notification routing in SettingsNavigationModel & PreferencesSettingsWindowController
            let nav = SettingsNavigationModel(selectedCategory: .editor)
            nav.showTesting()
            #expect(nav.selectedCategory == .testing)
            nav.showCSharpDotNet()
            #expect(nav.selectedCategory == .csharpDotNet)
        }

        // MARK: - Accessibility Press Helper

        @discardableResult
        private func pressElement(
            withIdentifier identifier: String,
            in helper: AccessibilityAuditHelper
        ) -> Bool {
            func find(in object: NSObject, visited: inout Set<ObjectIdentifier>) -> NSObject? {
                let id = ObjectIdentifier(object)
                guard visited.insert(id).inserted else { return nil }
                if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
                   let value = object.value(forKey: "accessibilityIdentifier") as? String,
                   value == identifier {
                    return object
                }
                let children: [Any]
                if let accessible = object as? any NSAccessibilityProtocol {
                    children = accessible.accessibilityChildren()
                        ?? accessible.accessibilityChildrenInNavigationOrder()
                        ?? []
                } else if object.responds(to: NSSelectorFromString("accessibilityChildren")),
                          let found = object.value(forKey: "accessibilityChildren") as? [Any] {
                    children = found
                } else {
                    children = []
                }
                for child in children {
                    if let childObj = child as? NSObject,
                       let match = find(in: childObj, visited: &visited) {
                        return match
                    }
                }
                return nil
            }

            _ = helper.snapshotElements()
            var visited = Set<ObjectIdentifier>()
            guard let target = find(in: helper.hostingView, visited: &visited) else {
                return false
            }
            let pressSelector = NSSelectorFromString("accessibilityPerformPress")
            guard target.responds(to: pressSelector) else { return false }
            _ = target.perform(pressSelector)
            _ = helper.snapshotElements()
            return true
        }

        // MARK: - Wave 4B: Visual Studio Parity Outcome Filter Pills

        @Test("Outcome filter pills filter rows while retaining unfiltered counts and Clear Filter clears text and outcome filters in Dark & Light")
        func outcomeFilterPillsFilterRowsPreserveCountsAndClearAll() {
            let (model, _, _) = makePopulatedModel()

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                model.testExplorerController.clearAllFilters()
                let helper = AccessibilityAuditHelper(
                    rootView: TestExplorerInspectorView(viewModel: model),
                    size: inspectorSize,
                    appearance: appearance
                )
                defer {
                    helper.window.orderOut(nil)
                    helper.window.close()
                    AccessibilityAuditHelper.drainMainRunLoopStop()
                }

                let initial = helper.snapshotElements()
                let initialIDs = Set(initial.compactMap(\.identifier))
                let initialText = allText(in: initial)
                #expect(initialIDs.contains("workbench.tests.filter.passed"))
                #expect(initialIDs.contains("workbench.tests.filter.failed"))
                #expect(initialIDs.contains("workbench.tests.filter.skipped"))
                #expect(initialIDs.contains("workbench.tests.filter.notRun"))
                #expect(initialText.contains("3 passed"))
                #expect(initialText.contains("1 failed"))
                #expect(initialText.contains("1 skipped"))
                #expect(initialText.contains("0 not run"))

                // Click Failed filter pill
                #expect(pressElement(withIdentifier: "workbench.tests.filter.failed", in: helper))
                #expect(model.testExplorerController.activeOutcomeFilters == [.failed])
                #expect(model.testExplorerController.tree.visibleTests.map(\.id) == ["t2"])

                let failedElements = helper.snapshotElements()
                let failedIDs = Set(failedElements.compactMap(\.identifier))
                let failedText = allText(in: failedElements)
                #expect(failedIDs.contains("workbench.tests.filter.clear"))
                // Unfiltered scope pill counts remain intact
                #expect(failedText.contains("3 passed"))
                #expect(failedText.contains("1 failed"))
                #expect(failedText.contains("1 skipped"))
                #expect(failedText.contains("0 not run"))
                #expect(failedText.contains("1 of 5 tests"))
                #expect(failedText.contains("AppliesMemberDiscount"))
                #expect(!failedText.contains("AcceptsValidPayment"))

                // Combine search query with outcome filter -> empty filter state
                model.testExplorerController.searchQuery = "OrderService"
                let emptyElements = helper.snapshotElements()
                let emptyIDs = Set(emptyElements.compactMap(\.identifier))
                #expect(emptyIDs.contains("workbench.tests.clearFilter"))

                // Click Clear Filter -> clears BOTH search query and outcome filters
                #expect(pressElement(withIdentifier: "workbench.tests.clearFilter", in: helper))
                #expect(model.testExplorerController.searchQuery.isEmpty)
                #expect(model.testExplorerController.activeOutcomeFilters.isEmpty)
                #expect(model.testExplorerController.tree.visibleTests.count == 5)
            }
        }

        // MARK: - Wave 4B: VS Grouping, Aggregate Status/Duration, Expand/Collapse & Copy Failure

        @Test("VS namespace/trait grouping, aggregate parent icons and durations, Expand/Collapse All, and Copy failure details work in Dark & Light")
        func vsGroupingAggregateIconsDurationsExpandCollapseAndCopyFailure() {
            let (model, _, tests) = makePopulatedModel()
            model.testExplorerController.traitsByTestID = [
                tests[0].id: ["Category=Checkout"],
                tests[1].id: ["Category=Checkout"],
            ]

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                model.testExplorerController.groupingMode = .projectFrameworkNamespaceClass
                model.testExplorerController.expandAll()
                let helper = AccessibilityAuditHelper(
                    rootView: TestExplorerInspectorView(viewModel: model),
                    size: inspectorSize,
                    appearance: appearance
                )
                defer {
                    helper.window.orderOut(nil)
                    helper.window.close()
                    AccessibilityAuditHelper.drainMainRunLoopStop()
                }

                let elements = helper.snapshotElements()
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("workbench.tests.header.expandAll"))
                #expect(ids.contains("workbench.tests.header.collapseAll"))
                #expect(ids.contains("workbench.tests.runMenu"))
                #expect(ids.contains("workbench.tests.failure.copy"))

                // Namespace grouping + aggregate outcome icons + parent total durations
                #expect(ids.contains { $0.hasPrefix("workbench.tests.node.namespace|") })
                let projectOutcomeIcon = elements.first {
                    $0.identifier == "workbench.tests.node.outcome.project|/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
                }
                #expect(projectOutcomeIcon?.label == "Failed")
                let coreOutcomeIcon = elements.first {
                    $0.identifier == "workbench.tests.node.outcome.project|/ws/Harbor.Core.Tests/Harbor.Core.Tests.csproj"
                }
                #expect(coreOutcomeIcon?.label == "Passed")
                #expect(ids.contains { $0.hasPrefix("workbench.tests.node.duration.project|") })
                // Harbor.Api.Tests total duration: 15 + 18 + 14 = 47 ms; Harbor.Core.Tests: 21 ms
                #expect(text.contains("47 ms"))
                #expect(text.contains("21 ms"))

                // Collapse All & Expand All buttons
                let expandedRowCount = model.testExplorerController.tree.rows.count
                #expect(pressElement(withIdentifier: "workbench.tests.header.collapseAll", in: helper))
                #expect(model.testExplorerController.expandedNodeIDs.isEmpty)
                #expect(model.testExplorerController.tree.rows.count < expandedRowCount)

                #expect(pressElement(withIdentifier: "workbench.tests.header.expandAll", in: helper))
                #expect(model.testExplorerController.tree.rows.count == expandedRowCount)

                // Traits grouping renders trait groups
                model.testExplorerController.groupingMode = .traits
                model.testExplorerController.expandAll()
                let traitElements = helper.snapshotElements()
                let traitIDs = Set(traitElements.compactMap(\.identifier))
                let traitText = allText(in: traitElements)
                #expect(traitIDs.contains("workbench.tests.node.trait|Category=Checkout"))
                #expect(traitText.contains("Category=Checkout"))
                #expect(traitText.contains("No traits"))

                // Copy failure details writes formatted report to NSPasteboard.general
                NSPasteboard.general.clearContents()
                #expect(pressElement(withIdentifier: "workbench.tests.failure.copy", in: helper))
                let copied = NSPasteboard.general.string(forType: .string) ?? ""
                #expect(copied.contains("AppliesMemberDiscount"))
                #expect(copied.contains("Harbor.Api.Tests"))
                #expect(copied.contains("18 ms"))
                #expect(copied.contains("Assert.Equal() Failure: Values differ"))
                #expect(copied.contains("Expected: 90.00"))
                #expect(copied.contains("Actual: 100.00"))
                #expect(copied.contains("Applying member discount for VIP tier"))
                #expect(copied.contains("CheckoutTests.cs:24"))
            }
        }

        // MARK: - Wave 4B: Interactive Test CodeLens Status Button & Popover Card

        @Test("Interactive Test CodeLens status button and TestCodeLensPopoverView support cases, failure frame, Rerun failed, Reveal, and Escape in Dark & Light")
        func interactiveTestCodeLensAndPopoverInDarkAndLight() throws {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("mink-codelens-popover-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let sourceFile = tempDir.appendingPathComponent("CheckoutTests.cs")
            let sourceLines = (1...30).map { "// line \($0)" }.joined(separator: "\n")
            try sourceLines.write(to: sourceFile, atomically: true, encoding: .utf8)

            let (model, backend, tests) = makePopulatedModel()
            let t1 = tests[0]
            let t2 = tests[1]
            model.testExplorerController.latestResultsByTestID[t2.id] = makeTestResult(
                t2,
                outcome: .failed,
                durationMs: 18,
                errorMessage: "Assert.Equal() Failure: Values differ",
                expected: "90.00",
                actual: "100.00",
                stackFrames: [
                    TestStackFrame(
                        filePath: sourceFile.path,
                        fileName: "CheckoutTests.cs",
                        line: 24,
                        symbol: "CheckoutTests.AppliesMemberDiscount()"
                    ),
                ],
                timestampMs: 10
            )

            let classLens = InlineTestLens(
                id: "class-checkout",
                declarationLine: 4,
                projectPath: t1.projectPath,
                framework: "net9.0",
                kind: .classGroup(className: "CheckoutTests", testIDs: [t1.id, t2.id]),
                state: .mixed(passed: 1, failed: 1, skipped: 0, running: 0, total: 2),
                declarationName: "CheckoutTests",
                qualifiedClassName: t1.className
            )
            let annotation = CodeLensAnnotation(
                id: classLens.id,
                path: sourceFile.path,
                name: "CheckoutTests",
                kind: .type,
                range: LspRange(
                    start: LspPosition(line: 4, character: 0),
                    end: LspPosition(line: 4, character: 13)
                ),
                documentVersion: 1,
                references: .unsupported,
                implementations: .unsupported,
                testLens: classLens,
                isTestLensOnly: true
            )

            // 1. Clicking left status indicator invokes .inspectTestLens
            var receivedActions: [CodeLensAction] = []
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let rowHelper = AccessibilityAuditHelper(
                    rootView: CodeLensAnnotationRowView(
                        annotation: annotation,
                        onAction: { receivedActions.append($0) }
                    ),
                    size: CGSize(width: 420, height: 32),
                    appearance: appearance
                )
                let rowElements = rowHelper.snapshotElements()
                let rowIDs = Set(rowElements.compactMap(\.identifier))
                #expect(rowIDs.contains("workbench.codelens.test.inspect.class-checkout"))
                #expect(rowIDs.contains("workbench.codelens.test.class-checkout"))
                #expect(pressElement(withIdentifier: "workbench.codelens.test.inspect.class-checkout", in: rowHelper))
                rowHelper.window.orderOut(nil)
                rowHelper.window.close()
                AccessibilityAuditHelper.drainMainRunLoopStop()
            }
            #expect(receivedActions == [.inspectTestLens, .inspectTestLens])

            // 2. Popover renders header, actions, member cases, failure summary & frame in Dark & Light
            model.testExplorerController.openInlineTestLensPopover(classLens)
            let popover = try #require(model.testExplorerController.activeCodeLensPopover)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let popoverElements = audit(
                    TestCodeLensPopoverView(popover: popover, viewModel: model),
                    size: CGSize(width: 400, height: 460),
                    appearance: appearance
                )
                let ids = Set(popoverElements.compactMap(\.identifier))
                let text = allText(in: popoverElements)

                #expect(ids.contains("workbench.codelens.test.popover"))
                #expect(ids.contains("workbench.codelens.test.popover.primaryAction"))
                #expect(ids.contains("workbench.codelens.test.popover.rerunFailed"))
                #expect(ids.contains("workbench.codelens.test.popover.openInExplorer"))
                #expect(ids.contains("workbench.codelens.test.popover.close"))
                #expect(ids.contains("workbench.codelens.test.popover.case.\(t1.id)"))
                #expect(ids.contains("workbench.codelens.test.popover.case.\(t2.id)"))
                #expect(ids.contains("workbench.codelens.test.popover.case.run.\(t1.id)"))
                #expect(ids.contains("workbench.codelens.test.popover.frame"))

                #expect(text.contains("CheckoutTests"))
                #expect(text.contains("Run all"))
                #expect(text.contains("Rerun failed"))
                #expect(text.contains("Open in Test Explorer"))
                #expect(text.contains("AcceptsValidPayment"))
                #expect(text.contains("AppliesMemberDiscount"))
                #expect(text.contains("Assert.Equal() Failure: Values differ"))
                #expect(text.contains("90.00"))
                #expect(text.contains("100.00"))
                #expect(text.contains("CheckoutTests.cs:24"))
            }

            // 3. Interactive actions on the popover
            let popHelper = AccessibilityAuditHelper(
                rootView: TestCodeLensPopoverView(popover: popover, viewModel: model),
                size: CGSize(width: 400, height: 460),
                appearance: .darkAqua
            )
            defer {
                popHelper.window.orderOut(nil)
                popHelper.window.close()
                AccessibilityAuditHelper.drainMainRunLoopStop()
            }

            // Rerun failed runs ONLY failed cases in this class
            #expect(pressElement(withIdentifier: "workbench.codelens.test.popover.rerunFailed", in: popHelper))
            let rerunRequest = try #require(backend.rerunRequests.last)
            #expect(rerunRequest.visibleTestIDs == [t2.id])

            // Per-case Run button runs single case
            #expect(pressElement(withIdentifier: "workbench.codelens.test.popover.case.run.\(t1.id)", in: popHelper))
            #expect(backend.singleRunCalls.last?.testID == t1.id)

            // Open in Test Explorer reveals test and dismisses popover
            model.isInspectorVisible = false
            model.selectedRightRailTab = .outline
            #expect(pressElement(withIdentifier: "workbench.codelens.test.popover.openInExplorer", in: popHelper))
            #expect(model.isInspectorVisible == true)
            #expect(model.selectedRightRailTab == .tests)
            #expect(model.testExplorerController.selectedTestID == t2.id)
            #expect(model.testExplorerController.activeCodeLensPopover == nil)

            // Re-open and dismiss via Close button & Escape dismissal path
            model.testExplorerController.openInlineTestLensPopover(classLens)
            #expect(model.testExplorerController.activeCodeLensPopover != nil)
            #expect(pressElement(withIdentifier: "workbench.codelens.test.popover.close", in: popHelper))
            #expect(model.testExplorerController.activeCodeLensPopover == nil)

            // Clamping keeps popover safely inside viewport bounds
            let clamped = CodeLensOverlayView.clampedPopoverOrigin(
                anchorX: 760,
                anchorY: 580,
                rowHeight: 21,
                viewportSize: CGSize(width: 800, height: 600)
            )
            #expect(clamped.x >= 8 && clamped.x + TestCodeLensPopoverView.cardWidth <= 800)
            #expect(clamped.y >= 8 && clamped.y < 580)
        }

        // MARK: - Wave 4B: Settings -> Testing -> Execution & Reset Defaults

        @Test("Settings -> Testing -> Execution renders Run tests after build toggle, persists value, and Reset Testing Defaults resets both preferences in Dark & Light")
        func testingExecutionRunTestsAfterBuildSettingAndReset() throws {
            let (defaults, suiteName) = makeTestViewsDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let preferences = DesktopPreferencesStore(defaults: defaults)
            let navigation = SettingsNavigationModel(selectedCategory: .testing)
            #expect(preferences.testingRunTestsAfterBuild == false)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = PreferencesSettingsView(
                    preferences: preferences,
                    navigation: navigation,
                    initialTestingSection: .execution
                )
                let elements = audit(view, size: settingsSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("settings.testing.runTestsAfterBuild.toggle"))
                #expect(ids.contains("settings.testing.resetDefaults"))
                #expect(text.contains("Run tests after build"))
                #expect(text.contains("Automatically run affected tests in Test Explorer whenever a local build succeeds in a trusted solution."))
                #expect(text.contains("Applies to trusted solutions only. Restricted workspaces never execute tests automatically."))

                let toggle = try #require(elements.first { $0.identifier == "settings.testing.runTestsAfterBuild.toggle" })
                #expect(toggle.value == "0" || toggle.value == "Off")
            }

            // Persist toggle & reflect live On value
            #expect(preferences.setTestingAutoDiscoveryEnabled(true))
            #expect(preferences.setTestingRunTestsAfterBuild(true))

            let onElements = audit(
                PreferencesSettingsView(
                    preferences: preferences,
                    navigation: navigation,
                    initialTestingSection: .execution
                ),
                size: settingsSize,
                appearance: .darkAqua
            )
            let onToggle = try #require(onElements.first { $0.identifier == "settings.testing.runTestsAfterBuild.toggle" })
            #expect(onToggle.value == "1" || onToggle.value == "On")

            let reloaded = DesktopPreferencesStore(defaults: defaults)
            #expect(reloaded.testingAutoDiscoveryEnabled == true)
            #expect(reloaded.testingRunTestsAfterBuild == true)

            // Reset Editor defaults must not clobber Testing preferences
            let settingsView = PreferencesSettingsView(
                preferences: preferences,
                navigation: navigation,
                initialTestingSection: .execution
            )
            settingsView.performReset(for: .editor)
            #expect(preferences.testingAutoDiscoveryEnabled == true)
            #expect(preferences.testingRunTestsAfterBuild == true)

            // Reset Testing Defaults resets BOTH testingAutoDiscoveryEnabled and testingRunTestsAfterBuild
            settingsView.performReset(for: .testing)
            #expect(preferences.testingAutoDiscoveryEnabled == false)
            #expect(preferences.testingRunTestsAfterBuild == false)
        }
    }
}
