import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

/// View and presentation coverage for the Workbench language-service UI
/// (#61 active provider / local only, #63 restart pending / limit reached,
/// #64 diagnostics by source, #65 project loading / load failed).
@Suite("Language service workbench UI (#61, #63, #64, #65)")
@MainActor
struct LanguageServiceViewsTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_000_000)

    private func clearPendingMainRunLoopStop() {
        AccessibilityAuditHelper.drainMainRunLoopStop()
    }

    private func audit<V: View>(
        _ view: V,
        size: CGSize,
        appearance: NSAppearance.Name = .aqua
    ) -> [AccessibleElementSnapshot] {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }
        return AccessibilityAuditHelper.audit(view, size: size, appearance: appearance)
    }

    private func text(of element: AccessibleElementSnapshot?) -> String {
        [element?.value, element?.label, element?.title]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    // MARK: - WorkbenchDiagnostic (#64)

    @Test("Diagnostics default source to Build and derive one-based UTF-16 ranges")
    func diagnosticDefaultsAndRange() {
        let defaulted = WorkbenchDiagnostic(
            code: "CS8602",
            message: "Dereference of a possibly null reference.",
            fileName: "OrderService.cs",
            line: 42
        )
        #expect(defaulted.source == "Build")
        #expect(defaulted.column == 1)
        #expect(defaulted.endLine == 42)
        #expect(defaulted.endColumn == 1)
        #expect(defaulted.path == nil)
        #expect(defaulted.rangeLabel == "42:1 – 42:1")
        #expect(defaulted.severity == .info)
        #expect(WorkbenchDiagnosticSeverity.error.displayName == "Error")
        #expect(WorkbenchDiagnosticSeverity.warning.displayName == "Warning")
        #expect(WorkbenchDiagnosticSeverity.info.displayName == "Info")

        let roslyn = WorkbenchDiagnostic(
            id: "roslyn-1",
            code: "CS0103",
            message: "The name ‘café’ does not exist in this context.",
            fileName: "Program.cs",
            line: 18,
            severity: .error,
            source: "Roslyn",
            column: 15,
            endLine: 18,
            endColumn: 19,
            path: "/workspace/Program.cs"
        )
        #expect(roslyn.source == "Roslyn")
        #expect(roslyn.column == 15)
        #expect(roslyn.endLine == 18)
        #expect(roslyn.endColumn == 19)
        #expect(roslyn.path == "/workspace/Program.cs")
        #expect(roslyn.rangeLabel == "18:15 – 18:19")
    }

    // MARK: - Presentation (#61, #63, #65)

    @Test("Idle status hides every language-service surface for the demo")
    func idleStateHidesUI() {
        let presentation = LanguageStatus().presentation(at: fixedNow, fileName: "Order.cs")
        #expect(!presentation.isVisible)
        #expect(presentation.action == nil)
        #expect(presentation.statusText.isEmpty)
        #expect(presentation.popoverTitle.isEmpty)
        #expect(presentation.popoverBody.isEmpty)
        #expect(presentation.contextText.isEmpty)
    }

    @Test("Ready state shows the active Roslyn provider")
    func readyStatePresentation() {
        let snapshot = LanguageStatus(
            state: "ready",
            detail: "",
            project: "Harbor.Api.csproj",
            language: "C#"
        )
        let presentation = snapshot.presentation(at: fixedNow, fileName: "Order.cs")

        #expect(presentation.isVisible)
        #expect(presentation.statusText == "C#  ·  Roslyn")
        #expect(presentation.icon == .circleCheck)
        #expect(presentation.tint == .pass)
        #expect(presentation.popoverTitle == "Roslyn is ready")
        #expect(presentation.popoverBody == "Roslyn provides completion, navigation and diagnostics for Order.cs in Harbor.Api.")
        #expect(presentation.contextText == "C# language service")
        #expect(presentation.action == WorkbenchLanguageServiceAction(
            title: "Open Extensions",
            kind: .openExtensions,
            icon: .settings
        ))

        // The backend reports the loaded project/solution location in
        // `detail`; it must not replace the human-readable explanation.
        let pathDetail = LanguageStatus(
            state: "ready",
            detail: "/workspace/Harbor/Harbor.sln",
            project: "Harbor.Api.csproj",
            language: "C#"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(pathDetail.popoverBody == "Roslyn provides completion, navigation and diagnostics for Order.cs in Harbor.Api.")
    }

    @Test("Local-only state explains why highlighting is local and links to Extensions")
    func localStatePresentation() {
        let snapshot = LanguageStatus(
            state: "local",
            detail: "The C# extension is off. Enable it in Extensions for completion, navigation and diagnostics."
        )
        let presentation = snapshot.presentation(at: fixedNow, fileName: "Order.cs")

        #expect(presentation.isVisible)
        #expect(presentation.statusText == "C#  ·  Local highlighting only")
        #expect(presentation.icon == .code)
        #expect(presentation.tint == .neutral)
        #expect(presentation.popoverTitle == "Local highlighting only")
        #expect(presentation.popoverBody == "The C# extension is off. Enable it in Extensions for completion, navigation and diagnostics.")
        #expect(presentation.contextText == "No active provider")
        #expect(presentation.action?.title == "Open Extensions")
        #expect(presentation.action?.kind == .openExtensions)

        // A provider-supplied reason (trust, saved file, disabled plugin)
        // replaces the default explanation verbatim.
        let trustedReason = LanguageStatus(
            state: "local",
            detail: "Trust this workspace to use Roslyn."
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(trustedReason.popoverBody == "Trust this workspace to use Roslyn.")
        #expect(trustedReason.contextText == "No active provider")
        #expect(trustedReason.action == WorkbenchLanguageServiceAction(
            title: "Open Extensions",
            kind: .openExtensions,
            icon: .settings
        ))

        let roslynUntrusted = LanguageStatus(
            state: "local",
            detail: "Trust this workspace to use Roslyn.",
            language: "C#",
            requiresWorkspaceTrust: true
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(roslynUntrusted.popoverBody == "Trust this workspace to use Roslyn.")
        #expect(roslynUntrusted.contextText == "Restricted workspace")
        #expect(roslynUntrusted.action == WorkbenchLanguageServiceAction(
            title: "Trust Workspace…",
            kind: .trustWorkspace,
            icon: .lockKeyhole
        ))

        let sqlUntrusted = LanguageStatus(
            state: "local",
            detail: "Trust this workspace to use PostgreSQL.",
            language: "SQL",
            requiresWorkspaceTrust: true
        ).presentation(at: fixedNow, fileName: "query.sql")
        #expect(sqlUntrusted.popoverBody == "Trust this workspace to use PostgreSQL.")
        #expect(sqlUntrusted.contextText == "Restricted workspace")
        #expect(sqlUntrusted.action == WorkbenchLanguageServiceAction(
            title: "Trust Workspace…",
            kind: .trustWorkspace,
            icon: .lockKeyhole
        ))
    }

    @Test("Loading state shows the project and keeps typing available")
    func loadingStatePresentation() {
        let snapshot = LanguageStatus(
            state: "loading",
            detail: "",
            project: "Harbor.Api.csproj"
        )
        let presentation = snapshot.presentation(at: fixedNow, fileName: "Order.cs")

        #expect(presentation.isVisible)
        #expect(presentation.statusText == "C#  ·  Loading Harbor.Api…")
        #expect(presentation.icon == .loaderCircle)
        #expect(presentation.tint == .link)
        #expect(presentation.popoverTitle == "Loading Harbor.Api.csproj…")
        #expect(presentation.contextText == "Local highlighting available")
        #expect(presentation.action == nil)

        let detailed = LanguageStatus(
            state: "loading",
            detail: "Roslyn is loading the project in Harbor.sln. You can keep typing while it loads.",
            project: "Harbor.Api.csproj"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(detailed.popoverBody == "Roslyn is loading the project in Harbor.sln. You can keep typing while it loads.")

        // The Roslyn worker sends the solution path as the detail while loading.
        let backendDetail = LanguageStatus(
            state: "loading",
            detail: "/workspace/Harbor/Harbor.sln",
            project: "Harbor.Api.csproj"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(backendDetail.popoverBody == "Roslyn is loading the project in Harbor.sln. You can keep typing while it loads.")
    }

    @Test("Restart pending shows the attempt count and countdown")
    func restartPendingPresentation() {
        let snapshot = LanguageStatus(
            state: "restarting",
            detail: "",
            attempt: 2,
            retryAt: fixedNow.addingTimeInterval(5),
            project: "Harbor.Api.csproj"
        )
        let presentation = snapshot.presentation(at: fixedNow, fileName: "Order.cs")

        #expect(presentation.isVisible)
        #expect(presentation.statusText == "C#  ·  Restarting Roslyn")
        #expect(presentation.icon == .refreshCw)
        #expect(presentation.tint == .warn)
        #expect(presentation.popoverTitle == "Roslyn stopped unexpectedly")
        #expect(presentation.popoverBody == "Restart 2 of 3 starts in 5 seconds. Closing this workspace cancels pending restarts.")
        #expect(presentation.contextText == "Local highlighting only")
        #expect(presentation.action?.title == "Retry now")
        #expect(presentation.action?.kind == .retry)
        #expect(presentation.action?.icon == .rotateCw)

        let singular = LanguageStatus(
            state: "restarting",
            attempt: 1,
            retryAt: fixedNow.addingTimeInterval(1)
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(singular.popoverBody == "Restart 1 of 3 starts in 1 second. Closing this workspace cancels pending restarts.")
    }

    @Test("Restart limit reached stops and offers manual retry")
    func restartLimitReachedPresentation() {
        let snapshot = LanguageStatus(
            state: "failed",
            detail: "",
            attempt: 3
        )
        let presentation = snapshot.presentation(at: fixedNow, fileName: "Order.cs")

        #expect(presentation.statusText == "C#  ·  Roslyn stopped")
        #expect(presentation.icon == .triangleAlert)
        #expect(presentation.tint == .fail)
        #expect(presentation.popoverTitle == "Roslyn couldn’t restart")
        #expect(presentation.popoverBody == "All 3 automatic restarts in the last minute failed. You can keep editing and retry manually.")
        #expect(presentation.contextText == "Local highlighting only")
        #expect(presentation.action?.title == "Retry")
        #expect(presentation.action?.kind == .retry)

        // A crash reason from the worker never hides the retry-limit guidance.
        let withReason = LanguageStatus(
            state: "failed",
            detail: "Roslyn language server exited (status: 1)",
            attempt: 3
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(withReason.popoverBody == "All 3 automatic restarts in the last minute failed. You can keep editing and retry manually.")
    }

    @Test("Project load failed explains the failure and keeps local edits")
    func loadFailedPresentation() {
        let snapshot = LanguageStatus(
            state: "loadFailed",
            detail: "",
            project: "Harbor.Api.csproj"
        )
        let presentation = snapshot.presentation(at: fixedNow, fileName: "Order.cs")

        #expect(presentation.statusText == "C#  ·  Project load failed")
        #expect(presentation.icon == .triangleAlert)
        #expect(presentation.tint == .warn)
        #expect(presentation.popoverTitle == "Couldn’t load Harbor.Api.csproj")
        #expect(presentation.popoverBody == "Roslyn couldn’t load Harbor.Api.csproj. Retry after fixing the issue. Your edits will be kept.")
        #expect(presentation.contextText == "Local highlighting only")
        #expect(presentation.action?.title == "Retry")
        #expect(presentation.action?.kind == .retry)

        let detailed = LanguageStatus(
            state: "loadFailed",
            detail: "Roslyn couldn’t resolve the .NET SDK for Harbor.sln. Retry after installing the SDK. Your edits will be kept.",
            project: "Harbor.Api.csproj"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(detailed.popoverBody == "Roslyn couldn’t resolve the .NET SDK for Harbor.sln. Retry after installing the SDK. Your edits will be kept.")
    }

    @Test("Non-C# companion providers show their provider name across ready, loading, restarting, failed, and loadFailed states")
    func companionProviderPresentations() {
        let readyCases: [(language: String, provider: String, file: String, project: String, expectedTarget: String)] = [
            ("HTML", "Built-in", "index.html", "Harbor.Web", "Harbor.Web"),
            ("CSS", "Biome", "styles.css", "", "this workspace"),
            ("TypeScript", "tsgo", "InvoiceForm.tsx", "Harbor.Web", "Harbor.Web"),
            ("SQL", "PostgreSQL", "schema.sql", "Harbor.Db", "Harbor.Db"),
        ]

        for entry in readyCases {
            let presentation = LanguageStatus(
                state: "ready",
                project: entry.project,
                language: entry.language,
                providerName: entry.provider
            ).presentation(at: fixedNow, fileName: entry.file)

            #expect(presentation.isVisible)
            #expect(presentation.statusText == "\(entry.language)  ·  \(entry.provider)")
            #expect(presentation.icon == .circleCheck)
            #expect(presentation.tint == .pass)
            #expect(presentation.popoverTitle == "\(entry.provider) is ready")
            #expect(
                presentation.popoverBody
                    == "\(entry.provider) provides completion, navigation and diagnostics for \(entry.file) in \(entry.expectedTarget)."
            )
            #expect(presentation.contextText == "\(entry.language) language service")
            #expect(presentation.action == WorkbenchLanguageServiceAction(
                title: "Open Extensions",
                kind: .openExtensions,
                icon: .settings
            ))
        }

        // Loading states (with project, without project, and with solution path detail).
        let tsLoading = LanguageStatus(
            state: "loading",
            project: "tsconfig.json",
            language: "TypeScript",
            providerName: "tsgo"
        ).presentation(at: fixedNow, fileName: "InvoiceForm.tsx")
        #expect(tsLoading.statusText == "TypeScript  ·  Loading tsconfig.json…")
        #expect(tsLoading.popoverTitle == "Loading tsconfig.json…")
        #expect(tsLoading.popoverBody == "tsgo is loading tsconfig.json. You can keep typing while it loads.")
        #expect(tsLoading.action == nil)

        let sqlLoadingEmptyProject = LanguageStatus(
            state: "loading",
            language: "SQL",
            providerName: "PostgreSQL"
        ).presentation(at: fixedNow, fileName: "schema.sql")
        #expect(sqlLoadingEmptyProject.statusText == "SQL  ·  Loading…")
        #expect(sqlLoadingEmptyProject.popoverTitle == "Loading project…")
        #expect(sqlLoadingEmptyProject.popoverBody == "PostgreSQL is loading the project. You can keep typing while it loads.")

        let cssLoadingSolutionPath = LanguageStatus(
            state: "loading",
            detail: "/workspace/Harbor.sln",
            project: "styles.css",
            language: "CSS",
            providerName: "Biome"
        ).presentation(at: fixedNow, fileName: "styles.css")
        #expect(cssLoadingSolutionPath.popoverBody == "Biome is loading the project in Harbor.sln. You can keep typing while it loads.")

        // Restarting state.
        let tsRestarting = LanguageStatus(
            state: "restarting",
            attempt: 2,
            retryAt: fixedNow.addingTimeInterval(4),
            project: "Harbor.Web",
            language: "TypeScript",
            providerName: "tsgo"
        ).presentation(at: fixedNow, fileName: "InvoiceForm.tsx")
        #expect(tsRestarting.statusText == "TypeScript  ·  Restarting tsgo")
        #expect(tsRestarting.icon == .refreshCw)
        #expect(tsRestarting.tint == .warn)
        #expect(tsRestarting.popoverTitle == "tsgo stopped unexpectedly")
        #expect(tsRestarting.popoverBody == "Restart 2 of 3 starts in 4 seconds. Closing this workspace cancels pending restarts.")
        #expect(tsRestarting.contextText == "Local highlighting only")
        #expect(tsRestarting.action?.title == "Retry now")
        #expect(tsRestarting.action?.kind == .retry)

        // Failed state.
        let sqlFailed = LanguageStatus(
            state: "failed",
            attempt: 3,
            language: "SQL",
            providerName: "sqls"
        ).presentation(at: fixedNow, fileName: "schema.sql")
        #expect(sqlFailed.statusText == "SQL  ·  sqls stopped")
        #expect(sqlFailed.icon == .triangleAlert)
        #expect(sqlFailed.tint == .fail)
        #expect(sqlFailed.popoverTitle == "sqls couldn’t restart")
        #expect(sqlFailed.popoverBody == "All 3 automatic restarts in the last minute failed. You can keep editing and retry manually.")
        #expect(sqlFailed.contextText == "Local highlighting only")
        #expect(sqlFailed.action?.title == "Retry")
        #expect(sqlFailed.action?.kind == .retry)

        // Load failed states (with project and without project).
        let cssLoadFailed = LanguageStatus(
            state: "loadFailed",
            project: "biome.json",
            language: "CSS",
            providerName: "Biome"
        ).presentation(at: fixedNow, fileName: "styles.css")
        #expect(cssLoadFailed.statusText == "CSS  ·  Project load failed")
        #expect(cssLoadFailed.popoverTitle == "Couldn’t load biome.json")
        #expect(cssLoadFailed.popoverBody == "Biome couldn’t load biome.json. Retry after fixing the issue. Your edits will be kept.")
        #expect(cssLoadFailed.action?.kind == .retry)

        let sqlLoadFailedNoProject = LanguageStatus(
            state: "loadFailed",
            language: "SQL",
            providerName: "SQL"
        ).presentation(at: fixedNow, fileName: "schema.sql")
        #expect(sqlLoadFailedNoProject.statusText == "SQL  ·  Project load failed")
        #expect(sqlLoadFailedNoProject.popoverTitle == "Couldn’t load project")
        #expect(sqlLoadFailedNoProject.popoverBody == "SQL couldn’t load the project. Retry after fixing the issue. Your edits will be kept.")
    }

    @Test("C# presentation stays character-for-character identical when providerName is empty or Roslyn")
    func csharpPresentationInvarianceAcrossProviderNames() {
        let states: [LanguageStatus] = [
            LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#"),
            LanguageStatus(state: "loading", project: "Harbor.Api.csproj", language: "C#"),
            LanguageStatus(state: "loading", project: "", language: "C#"),
            LanguageStatus(state: "loading", detail: "/workspace/Harbor.sln", project: "Harbor.Api.csproj", language: "C#"),
            LanguageStatus(state: "restarting", attempt: 2, retryAt: fixedNow.addingTimeInterval(5), project: "Harbor.Api.csproj", language: "C#"),
            LanguageStatus(state: "failed", attempt: 3, language: "C#"),
            LanguageStatus(state: "loadFailed", project: "Harbor.Api.csproj", language: "C#"),
            LanguageStatus(state: "loadFailed", project: "", language: "C#"),
            LanguageStatus(state: "local", language: "C#"),
        ]

        for base in states {
            var withEmpty = base
            withEmpty.providerName = ""
            var withRoslyn = base
            withRoslyn.providerName = "Roslyn"
            var withWhitespace = base
            withWhitespace.providerName = "   "

            let emptyPresentation = withEmpty.presentation(at: fixedNow, fileName: "Order.cs")
            let roslynPresentation = withRoslyn.presentation(at: fixedNow, fileName: "Order.cs")
            let whitespacePresentation = withWhitespace.presentation(at: fixedNow, fileName: "Order.cs")

            #expect(emptyPresentation == roslynPresentation)
            #expect(whitespacePresentation == roslynPresentation)
        }

        let readyRoslyn = LanguageStatus(
            state: "ready",
            project: "Harbor.Api.csproj",
            language: "C#",
            providerName: "Roslyn"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(readyRoslyn.statusText == "C#  ·  Roslyn")
        #expect(readyRoslyn.popoverTitle == "Roslyn is ready")
        #expect(readyRoslyn.popoverBody == "Roslyn provides completion, navigation and diagnostics for Order.cs in Harbor.Api.")

        let restartingRoslyn = LanguageStatus(
            state: "restarting",
            attempt: 1,
            retryAt: fixedNow.addingTimeInterval(3),
            language: "C#",
            providerName: "Roslyn"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(restartingRoslyn.statusText == "C#  ·  Restarting Roslyn")
        #expect(restartingRoslyn.popoverTitle == "Roslyn stopped unexpectedly")

        let failedRoslyn = LanguageStatus(
            state: "failed",
            attempt: 3,
            language: "C#",
            providerName: "Roslyn"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(failedRoslyn.statusText == "C#  ·  Roslyn stopped")
        #expect(failedRoslyn.popoverTitle == "Roslyn couldn’t restart")

        let loadFailedRoslyn = LanguageStatus(
            state: "loadFailed",
            project: "Harbor.Api.csproj",
            language: "C#",
            providerName: "Roslyn"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        #expect(loadFailedRoslyn.popoverBody == "Roslyn couldn’t load Harbor.Api.csproj. Retry after fixing the issue. Your edits will be kept.")
    }

    // MARK: - Layout and actions

    @Test("Popover geometry matches the Pencil reference for action and loading states")
    func popoverGeometry() {
        let ready = LanguageStatus(
            state: "ready",
            detail: "Roslyn provides completion, navigation and diagnostics for Order.cs in Harbor.Api.",
            project: "Harbor.Api.csproj"
        ).presentation(at: fixedNow, fileName: "Order.cs")
        let loading = LanguageStatus(
            state: "loading",
            detail: "Roslyn provides completion, navigation and diagnostics for Order.cs in Harbor.Api.",
            project: "Harbor.Api.csproj"
        ).presentation(at: fixedNow, fileName: "Order.cs")

        let readySize = WorkbenchLanguageServiceLayout.popoverSize(for: ready)
        let loadingSize = WorkbenchLanguageServiceLayout.popoverSize(for: loading)

        #expect(readySize.width == 396)
        #expect(loadingSize.width == 396)
        #expect(readySize.height == 187)
        #expect(loadingSize.height == 175)
        #expect(readySize.height > loadingSize.height)
        #expect(abs((readySize.height - loadingSize.height) - 12) < 0.5)
    }

    @Test("Open Extensions posts MinkShowExtensions and retry invokes the view-model command")
    func actionDispatch() {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.withLock { value = true } }
            var isSet: Bool { lock.withLock { value } }
        }

        let posted = Flag()
        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("MinkShowExtensions"),
            object: nil,
            queue: nil
        ) { _ in posted.set() }
        defer { NotificationCenter.default.removeObserver(observer) }

        WorkbenchLanguageServiceActions.perform(.openExtensions, retry: {})
        #expect(posted.isSet)
        #expect(WorkbenchLanguageServiceActions.showExtensionsNotification == Notification.Name("MinkShowExtensions"))

        let retried = Flag()
        WorkbenchLanguageServiceActions.perform(.retry, retry: { retried.set() })
        #expect(retried.isSet)

        let trusted = Flag()
        let trustRetry = Flag()
        WorkbenchLanguageServiceActions.perform(
            .trustWorkspace,
            retry: { trustRetry.set() },
            trustWorkspace: { trusted.set() }
        )
        #expect(trusted.isSet)
        #expect(!trustRetry.isSet)
    }

    @Test("Active workspace operations temporarily supersede language activity")
    func workspaceActivity() async throws {
        let path = "/tmp/MinkActivity"
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: [path]))
        let vm = WorkbenchViewModel()
        vm.configureWorkspaceTools(path: path, selectedPath: path, storageDir: path,
                                   provider: provider, workspaceName: "Example")
        defer { vm.closeWorkspaceTools() }
        let tools = try #require(vm.workspaceTools)
        let instance = try #require(provider.instance(for: path))
        instance.setNextStatus(.available)
        _ = await tools.ensureTrustLoaded()
        vm.languageStatus = LanguageStatus(state: "ready", activity: .refactoring)
        #expect(vm.workspaceActivity == .refactoring)
        await tools.perform(.build)
        let build = try #require(tools.operations.last?.id)
        #expect(vm.workspaceActivity == .building)
        instance.emit(id: build, kind: "progress", message: "  Determining projects to restore...")
        #expect(await waitForWorkspaceToolsCondition { vm.workspaceActivity == .restoring })
        instance.emit(id: build, kind: "progress", message: "  All projects are up-to-date for restore.")
        #expect(await waitForWorkspaceToolsCondition { vm.workspaceActivity == .building })
        await tools.perform(.check)
        let check = try #require(tools.operations.last?.id)
        #expect(vm.workspaceActivity == .analyzing)
        await tools.cancelOperation(id: check)
        #expect(vm.workspaceActivity == .cancelling)
        instance.emit(id: check, kind: "cancelled", message: "")
        #expect(await waitForWorkspaceToolsCondition { vm.workspaceActivity == .building })
        instance.emit(id: build, kind: "success", message: "")
        #expect(await waitForWorkspaceToolsCondition { vm.workspaceActivity == .refactoring })
        vm.languageStatus.activity = nil
        #expect(vm.workspaceActivity == .ready)
    }

    @Test("Both bars show the same language activity even without an executable")
    func sharedActivity() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.targetName = ""
        vm.isRunAvailable = false
        vm.languageStatus = LanguageStatus(state: "ready", activity: .refactoring)
        let elements = audit(
            WorkbenchView(viewModel: vm, showsWindowChrome: true, statusStripHeight: 24, usesCheckpointChrome: true),
            size: MinkMetrics.checkpointWorkbenchWindowSize
        )
        #expect(elements.first { $0.identifier == "workbench.toolbar.status" }?.label == "Run status Refactoring")
        #expect(text(of: elements.first { $0.identifier == "workbench.status.ready" }) == "Refactoring")
        #expect(elements.first { $0.identifier == "workbench.toolbar.run" }?.isEnabled == false)
        vm.languageStatus = LanguageStatus(state: "loading")
        #expect(vm.workspaceActivity == .loading)
        vm.languageStatus.state = "restarting"
        #expect(vm.workspaceActivity == .restarting)
        vm.languageStatus.state = "loadFailed"
        #expect(vm.workspaceActivity == .failed)
    }

    @Test("The status strip follows debug state without a second provider badge")
    func statusStripRunState() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.languageStatus = LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#")
        let cases: [(ToolbarRunState, String, Bool, String)] = [
            (.ready, "Api", true, "Ready"), (.running, "Api", true, "Running"),
            (.paused, "Api", true, "Paused"), (.ready, "  ", true, "Ready"),
            (.ready, "Api", false, "Ready")
        ]
        for (state, target, enabled, expected) in cases {
            vm.runState = state
            vm.targetName = target
            vm.isRunAvailable = enabled
            for style in [WorkbenchStatusStripStyle.checkpoint, .legacy] {
                let elements = audit(
                    WorkbenchStatusStripView(viewModel: vm, style: style, height: 24),
                    size: CGSize(width: 720, height: 24)
                )
                let status = try #require(elements.first { $0.identifier == "workbench.status.ready" })
                #expect(text(of: status).contains(expected))
                #expect(!elements.contains { $0.identifier == "workbench.status.languageService" })
            }
        }
    }

    // MARK: - Popover content (#61, #63, #65)

    @Test("Popover exposes provider, explanation, context, and action")
    func popoverContent() throws {
        let ready = LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#")
        let elements = audit(
            WorkbenchLanguageServicePopoverView(
                snapshot: ready,
                fileName: "Order.cs",
                now: fixedNow
            ),
            size: CGSize(width: 396, height: 260),
            appearance: .darkAqua
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.languageService.popover"))
        #expect(identifiers.contains("workbench.languageService.header"))
        #expect(identifiers.contains("workbench.languageService.dismiss"))
        #expect(identifiers.contains("workbench.languageService.title"))
        #expect(identifiers.contains("workbench.languageService.body"))
        #expect(identifiers.contains("workbench.languageService.context"))
        #expect(identifiers.contains("workbench.languageService.action"))

        #expect(text(of: elements.first { $0.identifier == "workbench.languageService.title" }) == "Roslyn is ready")
        #expect(text(of: elements.first { $0.identifier == "workbench.languageService.body" }).contains("Roslyn provides completion"))
        #expect(text(of: elements.first { $0.identifier == "workbench.languageService.context" }) == "C# language service")
        #expect(text(of: elements.first { $0.identifier == "workbench.languageService.action" }) == "Open Extensions")

        let restarting = LanguageStatus(
            state: "restarting",
            attempt: 2,
            retryAt: fixedNow.addingTimeInterval(5)
        )
        let restartElements = audit(
            WorkbenchLanguageServicePopoverView(
                snapshot: restarting,
                fileName: "Order.cs",
                now: fixedNow
            ),
            size: CGSize(width: 396, height: 260),
            appearance: .darkAqua
        )
        #expect(text(of: restartElements.first { $0.identifier == "workbench.languageService.title" }) == "Roslyn stopped unexpectedly")
        #expect(text(of: restartElements.first { $0.identifier == "workbench.languageService.body" }) == "Restart 2 of 3 starts in 5 seconds. Closing this workspace cancels pending restarts.")
        #expect(text(of: restartElements.first { $0.identifier == "workbench.languageService.action" }) == "Retry now")
    }

    @Test("Loading popover hides the action and local-only explains the fallback")
    func popoverStateVariants() throws {
        let loading = LanguageStatus(state: "loading", project: "Harbor.Api.csproj")
        let loadingElements = audit(
            WorkbenchLanguageServicePopoverView(
                snapshot: loading,
                fileName: "Order.cs",
                now: fixedNow
            ),
            size: CGSize(width: 396, height: 260)
        )
        let loadingIDs = Set(loadingElements.compactMap(\.identifier))
        #expect(loadingIDs.contains("workbench.languageService.popover"))
        #expect(!loadingIDs.contains("workbench.languageService.action"))
        #expect(text(of: loadingElements.first { $0.identifier == "workbench.languageService.title" }) == "Loading Harbor.Api.csproj…")
        #expect(text(of: loadingElements.first { $0.identifier == "workbench.languageService.context" }) == "Local highlighting available")

        let local = LanguageStatus(
            state: "local",
            detail: "The C# extension is off. Enable it in Extensions for completion, navigation and diagnostics."
        )
        let localElements = audit(
            WorkbenchLanguageServicePopoverView(
                snapshot: local,
                fileName: "Order.cs",
                now: fixedNow
            ),
            size: CGSize(width: 396, height: 260)
        )
        let localIDs = Set(localElements.compactMap(\.identifier))
        #expect(localIDs.contains("workbench.languageService.action"))
        #expect(text(of: localElements.first { $0.identifier == "workbench.languageService.title" }) == "Local highlighting only")
        #expect(text(of: localElements.first { $0.identifier == "workbench.languageService.context" }) == "No active provider")
        #expect(text(of: localElements.first { $0.identifier == "workbench.languageService.action" }) == "Open Extensions")
    }

    // MARK: - Issues by source (#64)

    private func makeIssues() -> [WorkbenchDiagnostic] {
        [
            WorkbenchDiagnostic(
                id: "roslyn-CS0103",
                code: "CS0103",
                message: "The name ‘café’ does not exist in this context.",
                fileName: "Program.cs",
                line: 18,
                detail: "Program.cs  ›  Line 18     Console.Write(café);",
                severity: .error,
                source: "Roslyn",
                column: 15,
                endLine: 18,
                endColumn: 19,
                path: "/workspace/Program.cs"
            ),
            WorkbenchDiagnostic(
                id: "build-CS8602",
                code: "CS8602",
                message: "Dereference of a possibly null reference.",
                fileName: "OrderService.cs",
                line: 42,
                detail: "OrderService.cs  ›  Line 42     Possible null reference: customer",
                severity: .warning,
                source: "Build",
                column: 13,
                endLine: 42,
                endColumn: 21
            ),
            WorkbenchDiagnostic(
                id: "roslyn-IDE0005",
                code: "IDE0005",
                message: "Remove unnecessary using directive.",
                fileName: "Program.cs",
                line: 3,
                detail: "Program.cs  ›  Line 3     using System.Text;",
                severity: .info,
                source: "Roslyn",
                column: 1,
                endLine: 3,
                endColumn: 19,
                path: "/workspace/Program.cs"
            ),
        ]
    }

    @Test("Issues summary counts by source and keeps cleared providers at zero")
    func issuesSummary() {
        let issues = makeIssues()
        #expect(WorkbenchIssuesBySourceSummary.text(for: issues) == "2 from Roslyn   ·   1 from Build")

        let cleared = [issues[1]]
        #expect(WorkbenchIssuesBySourceSummary.text(for: cleared) == "0 from Roslyn   ·   1 from Build")

        let extra = issues + [
            WorkbenchDiagnostic(
                code: "CA1000",
                message: "Analyzer finding",
                fileName: "Program.cs",
                line: 5,
                severity: .warning,
                source: "Analyzer"
            ),
        ]
        #expect(WorkbenchIssuesBySourceSummary.text(for: extra) == "2 from Roslyn   ·   1 from Build   ·   1 from Analyzer")
    }

    @Test("Issues panel shows columns, source, UTF-16 range, count, summary, and detail when active")
    func issuesBySourcePanel() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.languageStatus = LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#")
        vm.bottomPanelVisible = true
        vm.activeBottomPanelTab = .issues
        vm.issues = makeIssues()
        vm.selectedIssueId = vm.issues[0].id
        vm.focusedRegion = .editor

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248),
            appearance: .darkAqua
        )
        let identifiers = Set(elements.compactMap(\.identifier))

        // Every diagnostic is listed, including both Roslyn entries and the Build warning.
        for issue in vm.issues {
            #expect(identifiers.contains("workbench.issues.row.\(issue.id)"))
        }

        let firstRow = try #require(elements.first { $0.identifier == "workbench.issues.row.\(vm.issues[0].id)" })
        let firstRowText = text(of: firstRow)
        #expect(firstRowText.contains("Error"))
        #expect(firstRowText.contains("CS0103"))
        #expect(firstRowText.contains("The name ‘café’ does not exist in this context."))
        #expect(firstRowText.contains("Roslyn"))
        #expect(firstRowText.contains("Program.cs"))
        #expect(firstRowText.contains("18:15 – 18:19"))

        let secondRow = try #require(elements.first { $0.identifier == "workbench.issues.row.\(vm.issues[1].id)" })
        #expect(text(of: secondRow).contains("42:13 – 42:21"))
        #expect(text(of: secondRow).contains("Build"))

        #expect(text(of: elements.first { $0.identifier == "workbench.issues.summary" }) == "2 from Roslyn   ·   1 from Build")
        #expect(text(of: elements.first { $0.identifier == "workbench.issues.detail" }) == "Program.cs  ›  Line 18     Console.Write(café);")
    }

    @Test("Empty Roslyn report removes its rows, keeps Build, and updates count and summary")
    func emptyRoslynReportPanel() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.languageStatus = LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#")
        vm.bottomPanelVisible = true
        vm.activeBottomPanelTab = .issues
        let issues = makeIssues()
        vm.issues = [issues[1]]
        vm.selectedIssueId = issues[1].id
        vm.focusedRegion = .editor

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248),
            appearance: .darkAqua
        )
        let identifiers = Set(elements.compactMap(\.identifier))

        #expect(identifiers.contains("workbench.issues.row.\(issues[1].id)"))
        #expect(!identifiers.contains("workbench.issues.row.\(issues[0].id)"))
        #expect(!identifiers.contains("workbench.issues.row.\(issues[2].id)"))
        #expect(text(of: elements.first { $0.identifier == "workbench.issues.summary" }) == "0 from Roslyn   ·   1 from Build")
        #expect(text(of: elements.first { $0.identifier == "workbench.issues.detail" }) == "OrderService.cs  ›  Line 42     Possible null reference: customer")

        let issuesTab = try #require(elements.first { $0.identifier == BottomPanelTab.issues.accessibilityIdentifier })
        #expect(text(of: issuesTab).contains("Issues"))
    }

    @Test("Demo session keeps the legacy Issues layout until a language service is active")
    func issuesPanelPreservesDemoWhenIdle() {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.bottomPanelVisible = true
        vm.activeBottomPanelTab = .issues
        vm.issues = WorkbenchDiagnostic.harborSample
        vm.selectedIssueId = vm.issues.first?.id

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 200)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.issues.row.\(WorkbenchDiagnostic.harborSample[0].id)"))
        #expect(identifiers.contains("workbench.issues.detail"))
        #expect(!identifiers.contains("workbench.issues.summary"))
    }

    @Test("Live bottom panel uses the Issues-by-source layout when a language service is active")
    func liveIssuesBySourcePanel() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.languageStatus = LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#")
        vm.bottomPanelVisible = true
        vm.activeBottomPanelTab = .issues
        vm.issues = makeIssues()
        vm.selectedIssueId = vm.issues[0].id
        vm.focusedRegion = .editor

        let elements = audit(
            WorkbenchBottomPanelView(
                viewModel: vm,
                style: .checkpointOutput,
                usesLiveLayout: true
            ),
            size: CGSize(width: 1096, height: 248)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.issues.row.\(vm.issues[0].id)"))
        #expect(identifiers.contains("workbench.issues.summary"))
        #expect(text(of: elements.first { $0.identifier == "workbench.issues.summary" }) == "2 from Roslyn   ·   1 from Build")
        #expect(text(of: elements.first { $0.identifier == "workbench.issues.detail" }) == "Program.cs  ›  Line 18     Console.Write(café);")
    }

    // MARK: - Workbench integration

    @Test("Run status provides language details only for an active service")
    func workbenchViewIntegration() throws {
        let vm = WorkbenchCheckpointFixtures.makeViewModel()
        vm.languageStatus = LanguageStatus(state: "ready", project: "Harbor.Api.csproj", language: "C#")
        let activeElements = audit(
            WorkbenchView(
                viewModel: vm,
                showsWindowChrome: true,
                statusStripHeight: MinkMetrics.checkpointStatusStripHeight,
                usesCheckpointChrome: true,
                initialLanguageServicePopoverOpen: true
            ),
            size: MinkMetrics.checkpointWorkbenchWindowSize,
            appearance: .darkAqua
        )
        let activeIDs = Set(activeElements.compactMap(\.identifier))
        #expect(activeIDs.contains("workbench.status.languageDetails"))
        #expect(activeIDs.contains("workbench.languageService.popover"))
        #expect(text(of: activeElements.first { $0.identifier == "workbench.languageService.title" }) == "Roslyn is ready")

        let demo = WorkbenchCheckpointFixtures.makeViewModel()
        let demoElements = audit(
            WorkbenchView(
                viewModel: demo,
                showsWindowChrome: true,
                statusStripHeight: MinkMetrics.checkpointStatusStripHeight,
                usesCheckpointChrome: true,
                initialLanguageServicePopoverOpen: true
            ),
            size: MinkMetrics.checkpointWorkbenchWindowSize,
            appearance: .darkAqua
        )
        let demoIDs = Set(demoElements.compactMap(\.identifier))
        #expect(!demoIDs.contains("workbench.status.languageDetails"))
        #expect(!demoIDs.contains("workbench.languageService.popover"))
    }
}
