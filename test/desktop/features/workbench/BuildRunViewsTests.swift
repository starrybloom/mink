import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

// MARK: - Fixtures

private let viewsApiID = "/work/Harbor.Api.csproj"
private let viewsCoreID = "/work/Harbor.Core.csproj"
private let viewsSolutionID = "/work/Harbor.sln"

private func viewsTargets() -> [BuildRunTarget] {
    [
        BuildRunTarget(
            id: viewsApiID,
            name: "Harbor.Api",
            path: viewsApiID,
            kind: .project,
            frameworks: ["net9.0", "net8.0"],
            isRunnable: true,
            outputType: "Exe",
            sdk: "Microsoft.NET.Sdk",
            assemblyName: "Harbor.Api",
            isTestProject: false,
            memberProjectPaths: [],
            unavailableReason: nil
        ),
        BuildRunTarget(
            id: viewsCoreID,
            name: "Harbor.Core",
            path: viewsCoreID,
            kind: .project,
            frameworks: ["net9.0"],
            isRunnable: false,
            outputType: "Library",
            sdk: "Microsoft.NET.Sdk",
            assemblyName: "Harbor.Core",
            isTestProject: false,
            memberProjectPaths: [],
            unavailableReason: "Library · not runnable"
        ),
        BuildRunTarget(
            id: viewsSolutionID,
            name: "Harbor.sln",
            path: viewsSolutionID,
            kind: .solution,
            frameworks: [],
            isRunnable: false,
            outputType: nil,
            sdk: nil,
            assemblyName: "Harbor",
            isTestProject: false,
            memberProjectPaths: [viewsApiID, viewsCoreID],
            unavailableReason: "Solution · Build all"
        ),
    ]
}

private func viewsLunchProfile(
    name: String,
    isDefault: Bool = false,
    args: [String],
    rawArgs: String,
    argsDisplay: String,
    detail: String,
    environment: [BuildRunEnvEntry] = [],
    maskedEnvCount: Int = 0,
    validationError: BuildRunLaunchProfileError? = nil
) -> BuildRunLaunchProfile {
    BuildRunLaunchProfile(
        name: name,
        commandName: "Project",
        isDefault: isDefault,
        detail: detail,
        workingDirectory: "/work/Harbor/src/Harbor.Api",
        workingDirectoryDisplay: "Harbor/src/Harbor.Api",
        rawCommandLineArgs: rawArgs,
        args: args,
        argsDisplay: argsDisplay,
        applicationUrl: "http://localhost:5080",
        executablePath: nil,
        environment: environment,
        maskedEnvCount: maskedEnvCount,
        validationError: validationError
    )
}

private func viewsLaunchReport(projectPath: String = viewsApiID) -> BuildRunLaunchProfilesReport {
    let brokenError = BuildRunLaunchProfileError(
        profileName: "Broken",
        fieldPath: "profiles.Broken.environmentVariables",
        invalidValue: "\"ASPNETCORE_ENVIRONMENT\": 123",
        expected: "Expected a string value, but found a number.",
        message: "Profile ‘Broken’ was not started. Fix this field before running."
    )
    let development = viewsLunchProfile(
        name: "Development",
        isDefault: true,
        args: ["--urls", "http://localhost:5080", "", "local dev"],
        rawArgs: #"--urls "http://localhost:5080" "" "local dev""#,
        argsDisplay: #"--urls  "http://localhost:5080"  ""  "local dev""#,
        detail: "Project · http://localhost:5080",
        environment: [
            BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Development", isMasked: false),
            BuildRunEnvEntry(key: "HARBOR_API_KEY", displayValue: "••••••••••••", isMasked: true),
            BuildRunEnvEntry(key: "SECRET_TOKEN", displayValue: "super-secret-value-123", isMasked: true),
        ],
        maskedEnvCount: 2
    )
    let staging = viewsLunchProfile(
        name: "Staging",
        args: ["--env", "Staging"],
        rawArgs: "--env Staging",
        argsDisplay: "--env Staging",
        detail: "Project · Environment=Staging",
        environment: [
            BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Staging", isMasked: false),
        ],
        maskedEnvCount: 0
    )
    let empty = viewsLunchProfile(
        name: "Empty",
        args: [],
        rawArgs: "",
        argsDisplay: "",
        detail: "Project",
        environment: [],
        maskedEnvCount: 0
    )
    let broken = viewsLunchProfile(
        name: "Broken",
        args: [],
        rawArgs: "",
        argsDisplay: "",
        detail: "Project",
        validationError: brokenError
    )
    return BuildRunLaunchProfilesReport(
        projectPath: projectPath,
        settingsFilePath: "/work/Harbor/src/Harbor.Api/Properties/launchSettings.json",
        settingsFileExists: true,
        profiles: [development, staging, empty, broken],
        errors: [brokenError],
        defaultProfileName: "Development"
    )
}

private func viewsOperation(
    id: UInt64,
    workspacePath: String = "/work",
    kind: BuildRunOperationKind,
    state: BuildRunOperationState = .running,
    targetName: String = "Harbor.Api",
    targetPath: String = viewsApiID,
    configuration: BuildConfiguration? = .debug,
    framework: String? = "net9.0",
    profileName: String? = nil,
    sessionTag: String? = nil,
    pid: UInt32? = nil,
    exitCode: Int32? = nil,
    elapsedMs: UInt64 = 0,
    errorCount: Int = 0,
    warningCount: Int = 0,
    summary: String = ""
) -> BuildRunOperation {
    BuildRunOperation(
        id: id,
        workspacePath: workspacePath,
        kind: kind,
        state: state,
        capturedTargetName: targetName,
        capturedTargetPath: targetPath,
        capturedConfiguration: configuration,
        capturedFramework: framework,
        capturedProfileName: profileName,
        sessionTag: sessionTag,
        pid: pid,
        exitCode: exitCode,
        elapsedMs: elapsedMs,
        errorCount: errorCount,
        warningCount: warningCount,
        summaryMessage: summary
    )
}

private func viewsDirtyDocuments() -> [BuildRunDirtyDocument] {
    [
        BuildRunDirtyDocument(
            id: "order",
            path: "/work/Harbor.Api/Models/Order.cs",
            displayName: "Order.cs",
            relativeDetail: "Harbor.Api / Models · unsaved changes",
            isUntitled: false
        ),
        BuildRunDirtyDocument(
            id: "order-service",
            path: "/work/Harbor.Api/Services/OrderService.cs",
            displayName: "OrderService.cs",
            relativeDetail: "Harbor.Api / Services · unsaved changes",
            isUntitled: false
        ),
    ]
}

// MARK: - Audit & interaction helpers

@MainActor
private func viewsAudit<V: View>(
    _ view: V,
    size: CGSize,
    appearance: NSAppearance.Name = .aqua
) -> [AccessibleElementSnapshot] {
    AccessibilityAuditHelper.drainMainRunLoopStop()
    defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
    return AccessibilityAuditHelper.audit(view, size: size, appearance: appearance)
}

private func viewsJoinedText(_ elements: [AccessibleElementSnapshot]) -> String {
    elements
        .flatMap { [$0.value, $0.label, $0.title].compactMap { $0 } }
        .joined(separator: "\n")
}

private func viewsLabels(_ elements: [AccessibleElementSnapshot]) -> [String] {
    elements.flatMap { [$0.label, $0.title].compactMap { $0 } }
}

private func viewsIdentifiers(_ elements: [AccessibleElementSnapshot]) -> Set<String> {
    Set(elements.compactMap(\.identifier))
}

@MainActor
private func viewsFindRawElement(
    in root: NSObject,
    identifier: String,
    visited: inout Set<ObjectIdentifier>
) -> NSObject? {
    let objectID = ObjectIdentifier(root)
    guard !visited.contains(objectID) else { return nil }
    visited.insert(objectID)

    if let value = root.value(forKey: "accessibilityIdentifier") as? String, value == identifier {
        return root
    }
    let children: [Any]
    if let list = root.value(forKey: "accessibilityChildren") as? [Any], !list.isEmpty {
        children = list
    } else if let list = root.value(forKey: "accessibilityChildrenInNavigationOrder") as? [Any],
              !list.isEmpty {
        children = list
    } else {
        children = []
    }
    for child in children {
        if let object = child as? NSObject,
           let match = viewsFindRawElement(in: object, identifier: identifier, visited: &visited) {
            return match
        }
    }
    return nil
}

/// Invokes the SwiftUI accessibility press action for the identified control.
@MainActor
@discardableResult
private func viewsPress(_ identifier: String, in helper: AccessibilityAuditHelper) -> Bool {
    var visited = Set<ObjectIdentifier>()
    guard let raw = viewsFindRawElement(in: helper.hostingView, identifier: identifier, visited: &visited)
    else { return false }
    let selector = NSSelectorFromString("accessibilityPerformPress")
    guard raw.responds(to: selector) else { return false }
    _ = raw.perform(selector)
    AccessibilityAuditHelper.drainMainRunLoopStop()
    helper.hostingView.layoutSubtreeIfNeeded()
    return true
}

@MainActor
private func viewsWithHost<V: View>(
    _ view: V,
    size: CGSize,
    appearance: NSAppearance.Name = .aqua,
    _ body: (AccessibilityAuditHelper, [AccessibleElementSnapshot]) throws -> Void
) rethrows {
    AccessibilityAuditHelper.drainMainRunLoopStop()
    let helper = AccessibilityAuditHelper(rootView: view, size: size, appearance: appearance)
    defer {
        helper.window.orderOut(nil)
        helper.window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()
    }
    let elements = helper.snapshotElements()
    try body(helper, elements)
}

@MainActor
private func assertRendersDistinctAppearances<V: View>(_ view: V, size: CGSize) throws {
    let harness = VisualSnapshotHarness()
    let light = try harness.renderView(view, size: size, appearance: .aqua)
    let dark = try harness.renderView(view, size: size, appearance: .darkAqua)
    let lightData = try #require(light.dataProvider?.data) as Data
    let darkData = try #require(dark.dataProvider?.data) as Data
    #expect(lightData != darkData)
}

// MARK: - Controller / ViewModel factories

@MainActor
private func viewsMakeController(
    profiles: BuildRunLaunchProfilesReport? = nil,
    defaultSelection: BuildRunTargetSelection? = nil
) async -> (BuildRunController, FakeBuildRunBackend) {
    let backend = FakeBuildRunBackend(
        workspacePath: "/work",
        targets: viewsTargets(),
        defaultSelection: defaultSelection ?? BuildRunTargetSelection(
            targetID: viewsApiID,
            configuration: .debug,
            framework: "net9.0"
        )
    )
    let report = profiles ?? viewsLaunchReport()
    backend.setProfiles(report, for: report.projectPath)
    let controller = BuildRunController(workspacePath: "/work", backend: backend)
    await controller.loadTargets()
    return (controller, backend)
}

@MainActor
private func viewsMakeViewModel(
    trusted: Bool = true
) async -> (WorkbenchViewModel, BuildRunController, FakeBuildRunBackend) {
    let backend = FakeBuildRunBackend(
        workspacePath: "/work",
        targets: viewsTargets(),
        defaultSelection: BuildRunTargetSelection(
            targetID: viewsApiID,
            configuration: .debug,
            framework: "net9.0"
        )
    )
    backend.setProfiles(viewsLaunchReport(), for: viewsApiID)
    let provider = FakeBuildRunToolsProvider(
        path: "/work",
        storageDir: "/tmp/mink-buildrun-view-tests",
        backend: backend,
        trusted: trusted
    )
    let viewModel = WorkbenchViewModel()
    viewModel.workspaceTitle = "Harbor"
    viewModel.branchName = "main"
    viewModel.targetName = "Harbor.Api"
    viewModel.destinationName = "My Mac"
    viewModel.configureWorkspace(
        solutionTree: SampleHarborWorkspace.solutionTree,
        fileTree: SampleHarborWorkspace.fileTree,
        documents: SampleHarborWorkspace.sampleDocumentMap
    )
    viewModel.configureWorkspaceTools(
        path: "/work",
        selectedPath: "/work",
        storageDir: "/tmp/mink-buildrun-view-tests",
        provider: provider,
        workspaceName: "Harbor"
    )
    _ = await viewModel.workspaceTools?.ensureTrustLoaded()
    await viewModel.waitForBuildRunTargets()
    let controller = viewModel.buildRun!
    return (viewModel, controller, backend)
}

// MARK: - Tests

@Suite("Build and run SwiftUI views (#92–#99)")
@MainActor
struct BuildRunViewsTests {

    // MARK: #92 Target picker

    @Test("Target picker shows only runnable applications with adaptive width and hides libraries and test projects")
    func targetPickerDarkAndLight() async throws {
        let testTarget = BuildRunTarget(
            id: "/work/Harbor.Tests.csproj",
            name: "Harbor.Tests",
            path: "/work/Harbor.Tests.csproj",
            kind: .project,
            frameworks: ["net9.0"],
            isRunnable: false,
            outputType: "Exe",
            sdk: "MSTest.Sdk",
            assemblyName: "Harbor.Tests",
            isTestProject: true,
            memberProjectPaths: [],
            unavailableReason: "Test project · run from Test Explorer"
        )
        let backend = FakeBuildRunBackend(
            workspacePath: "/work",
            targets: viewsTargets() + [testTarget],
            defaultSelection: BuildRunTargetSelection(
                targetID: viewsApiID,
                configuration: .debug,
                framework: "net9.0"
            )
        )
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        await controller.loadTargets()
        defer { controller.close() }
        let size = CGSize(width: 480, height: 320)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunTargetPickerView(buildRun: controller),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.targetPicker"))
            #expect(ids.contains("buildRun.targetPicker.target.Harbor.Api"))
            #expect(!ids.contains("buildRun.targetPicker.target.Harbor.sln"))
            #expect(!ids.contains("buildRun.targetPicker.target.Harbor.Core"))
            #expect(!ids.contains("buildRun.targetPicker.target.Harbor.Tests"))
            #expect(ids.contains("buildRun.targetPicker.framework.net9.0"))
            #expect(ids.contains("buildRun.targetPicker.framework.net8.0"))
            #expect(ids.contains("buildRun.targetPicker.restore"))
            #expect(ids.contains("buildRun.targetPicker.summary"))
            #expect(text.contains("Harbor.Api"))
            #expect(text.contains("Runnable"))
            #expect(!text.contains("Library · not runnable"))
            #expect(!text.contains("Test project"))
            #expect(text.contains("Restore Harbor.Api"))
            #expect(text.contains("Run Harbor.Api · net9.0 · Debug"))
            #expect(text.contains("F5"))
        }
        #expect(BuildRunTargetPickerView.preferredWidth(for: controller) >= 332)

        // Framework click selects the framework; Restore starts an explicit restore and dismisses the picker.
        controller.toggleTargetPicker()
        viewsWithHost(BuildRunTargetPickerView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.targetPicker.framework.net8.0", in: helper))
        }
        #expect(controller.selection?.framework == "net8.0")

        viewsWithHost(BuildRunTargetPickerView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.targetPicker.restore", in: helper))
        }
        #expect(backend.restoreCalls.count == 1)
        #expect(backend.buildCalls.isEmpty)
        #expect(controller.isTargetPickerOpen == false)
    }

    @Test("Target picker falls back to solutions when no runnable applications exist and widens for long names")
    func targetPickerFallbackAndAdaptiveWidth() async throws {
        let longApp = BuildRunTarget(
            id: "/work/VeryLongApplicationServiceHost.csproj",
            name: "VeryLongApplicationServiceHost",
            path: "/work/VeryLongApplicationServiceHost.csproj",
            kind: .project,
            frameworks: ["net11.0"],
            isRunnable: true,
            outputType: "Exe",
            sdk: "Microsoft.NET.Sdk.Web",
            assemblyName: "VeryLongApplicationServiceHost"
        )
        let longBackend = FakeBuildRunBackend(
            workspacePath: "/work",
            targets: [longApp],
            defaultSelection: BuildRunTargetSelection(
                targetID: longApp.id,
                configuration: .release,
                framework: "net11.0"
            )
        )
        let longController = BuildRunController(workspacePath: "/work", backend: longBackend)
        await longController.loadTargets()
        defer { longController.close() }
        #expect(BuildRunTargetPickerView.preferredWidth(for: longController) > 320)

        let solutionOnly = [viewsTargets()[1], viewsTargets()[2]]
        let fallbackBackend = FakeBuildRunBackend(
            workspacePath: "/work",
            targets: solutionOnly,
            defaultSelection: BuildRunTargetSelection(
                targetID: viewsSolutionID,
                configuration: .debug,
                framework: nil
            )
        )
        let fallbackController = BuildRunController(workspacePath: "/work", backend: fallbackBackend)
        await fallbackController.loadTargets()
        defer { fallbackController.close() }
        let elements = viewsAudit(
            BuildRunTargetPickerView(buildRun: fallbackController),
            size: CGSize(width: 480, height: 320)
        )
        let ids = viewsIdentifiers(elements)
        #expect(ids.contains("buildRun.targetPicker.target.Harbor.sln"))
        #expect(!ids.contains("buildRun.targetPicker.target.Harbor.Core"))
    }

    // MARK: #92 Framework reset notice

    @Test("Framework reset banner shows the exact notice and dismisses in both appearances")
    func frameworkResetBannerDarkAndLight() async {
        let (controller, _) = await viewsMakeController()
        defer { controller.close() }
        controller.selectFramework("net8.0")
        controller.selectTarget(id: viewsCoreID)
        let notice = "Framework reset to net9.0 — Harbor.Core does not target net8.0. Configuration remains Debug."
        #expect(controller.frameworkResetNotice == notice)

        let size = CGSize(width: 1096, height: 31)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                FrameworkResetNoticeBanner(buildRun: controller),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.frameworkResetBanner"))
            #expect(ids.contains("buildRun.frameworkResetBanner.dismiss"))
            #expect(text.contains(notice))
        }

        viewsWithHost(FrameworkResetNoticeBanner(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.frameworkResetBanner.dismiss", in: helper))
        }
        #expect(controller.frameworkResetNotice == nil)
    }

    // MARK: #94 Save guard

    @Test("Save guard confirm dialog lists affected files, disk inputs copy, and saves before launching")
    func saveGuardConfirmDarkAndLight() async throws {
        let (controller, backend) = await viewsMakeController()
        defer { controller.close() }
        controller.dirtyDocumentsProvider = { viewsDirtyDocuments() }
        controller.requestBuild()
        #expect(controller.saveGuardState != nil)

        let size = CGSize(width: 1440, height: 900)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.saveGuard"))
            #expect(ids.contains("buildRun.saveGuard.cancel"))
            #expect(ids.contains("buildRun.saveGuard.confirm"))
            #expect(ids.contains("buildRun.saveGuard.file.Order.cs"))
            #expect(ids.contains("buildRun.saveGuard.file.OrderService.cs"))
            #expect(text.contains("Save workspace changes before running tools?"))
            #expect(text.contains("Restore, Build and Run read files from disk. Save your latest edits first."))
            #expect(text.contains("AFFECTED WORKSPACE FILES · 2"))
            #expect(text.contains("The tool will read the saved versions of these 2 workspace files from disk."))
            #expect(text.contains("Untitled and out-of-workspace files stay untouched and are not listed."))
            #expect(text.contains("Save Affected & Continue"))
            #expect(text.contains("Cancel"))
            #expect(text.contains("Harbor.Api / Models · unsaved changes"))
            #expect(text.contains("Harbor.Api / Services · unsaved changes"))
            let dialog = try #require(elements.first { $0.identifier == "buildRun.saveGuard.confirmDialog" })
            #expect(abs(dialog.frame.width - 460) <= 1)
        }

        // Cancel closes without launching.
        viewsWithHost(
            BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.saveGuard.cancel", in: helper))
        }
        #expect(controller.saveGuardState == nil)
        #expect(backend.buildCalls.isEmpty)

        // Confirm saves and launches exactly once.
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }
        controller.requestBuild()
        viewsWithHost(
            BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.saveGuard.confirm", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.saveGuardState == nil && backend.buildCalls.count == 1
        })
        #expect(savedPaths == [
            "/work/Harbor.Api/Models/Order.cs",
            "/work/Harbor.Api/Services/OrderService.cs",
        ])
    }

    @Test("Save failed dialog shows the failed file, prevented launch notice, and retries to launch")
    func saveGuardFailedDarkAndLight() async throws {
        let (controller, backend) = await viewsMakeController()
        defer { controller.close() }
        controller.dirtyDocumentsProvider = { viewsDirtyDocuments() }
        var failing = true
        controller.saveDocumentHandler = { path in
            if failing, path.hasSuffix("OrderService.cs") {
                return .failed(reason: "Write failed · Permission denied (read-only file)")
            }
            return .saved
        }
        controller.requestBuild()
        await controller.confirmSaveAffectedAndContinue()
        #expect(backend.buildCalls.isEmpty)
        guard case let .saveFailed(action, failedFile, cause, savedFileNames, _, _)? = controller.saveGuardState
        else {
            Issue.record("Expected saveFailed state")
            return
        }
        #expect(action == .build)
        #expect(failedFile.displayName == "OrderService.cs")
        #expect(cause == "Write failed · Permission denied (read-only file)")
        #expect(savedFileNames == ["Order.cs"])

        let size = CGSize(width: 1440, height: 900)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.saveGuard"))
            #expect(ids.contains("buildRun.saveGuard.failed"))
            #expect(ids.contains("buildRun.saveGuard.retry"))
            #expect(ids.contains("buildRun.saveGuard.cancel"))
            #expect(ids.contains("buildRun.saveGuard.preventedNotice"))
            #expect(text.contains("Couldn’t save OrderService.cs"))
            #expect(text.contains("Harbor.Api / Services · unsaved changes"))
            #expect(text.contains("Write failed · Permission denied (read-only file)"))
            #expect(text.contains("Not saved"))
            #expect(text.contains("OrderService.cs could not be saved: Write failed · Permission denied (read-only file)"))
            #expect(text.contains("Resolve the disk error or permission issue, then retry saving."))
            #expect(text.contains("Tool launch was prevented"))
            #expect(text.contains("Build did not start and no disk inputs were read."))
            #expect(text.contains("Order.cs saved; OrderService.cs remains unsaved."))
            #expect(text.contains("Retry Save"))
            #expect(text.contains("Cancel"))
        }

        failing = false
        viewsWithHost(
            BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.saveGuard.retry", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.saveGuardState == nil && backend.buildCalls.count == 1
        })
        #expect(backend.buildCalls.count == 1)
    }

    @Test("Save failed dialog reports a single unsaved file when nothing was saved")
    func saveGuardFailedSingleFile() async {
        let (controller, backend) = await viewsMakeController()
        defer { controller.close() }
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "only",
                    path: "/work/Harbor.Api/Services/OrderService.cs",
                    displayName: "OrderService.cs",
                    relativeDetail: "Harbor.Api / Services · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        controller.saveDocumentHandler = { _ in .failed(reason: "Disk full") }
        controller.requestBuild()
        await controller.confirmSaveAffectedAndContinue()
        #expect(backend.buildCalls.isEmpty)
        let text = viewsJoinedText(
            viewsAudit(
                BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
                size: CGSize(width: 1440, height: 900)
            )
        )
        #expect(text.contains("OrderService.cs remains unsaved."))
        #expect(!text.contains("saved;"))
    }

    // MARK: #98 Launch profile

    @Test("Launch profile picker shows profile choices, args, masked secrets, and effective settings in both appearances")
    func launchProfilePickerDarkAndLight() async throws {
        let (controller, backend) = await viewsMakeController()
        defer { controller.close() }
        let size = CGSize(width: 440, height: 520)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunLaunchProfileView(buildRun: controller),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.launchProfile"))
            #expect(ids.contains("buildRun.launchProfile.row.Development"))
            #expect(ids.contains("buildRun.launchProfile.row.Staging"))
            #expect(ids.contains("buildRun.launchProfile.row.Broken"))
            #expect(ids.contains("buildRun.launchProfile.workingDir"))
            #expect(ids.contains("buildRun.launchProfile.args"))
            #expect(ids.contains("buildRun.launchProfile.env.ASPNETCORE_ENVIRONMENT"))
            #expect(ids.contains("buildRun.launchProfile.env.HARBOR_API_KEY"))
            #expect(ids.contains("buildRun.launchProfile.openSettings"))
            #expect(ids.contains("buildRun.launchProfile.run"))
            #expect(ids.contains("buildRun.launchProfile.cancel"))
            #expect(text.contains("Launch profile"))
            #expect(text.contains("Harbor.Api · net9.0 · Debug"))
            #expect(text.contains("LAUNCH PROFILES"))
            #expect(text.contains("Development"))
            #expect(text.contains("Default"))
            #expect(text.contains("EFFECTIVE CONFIGURATION"))
            #expect(text.contains("Working directory"))
            #expect(text.contains("Harbor/src/Harbor.Api"))
            #expect(text.contains("Arguments"))
            #expect(text.contains("quotes & empty args kept"))
            #expect(text.contains(#""http://localhost:5080"  ""  "local dev""#))
            #expect(text.contains("ENVIRONMENT VARIABLES"))
            #expect(text.contains("2 masked"))
            #expect(text.contains("ASPNETCORE_ENVIRONMENT"))
            #expect(text.contains("HARBOR_API_KEY"))
            #expect(text.contains("••••••••••••"))
            #expect(text.contains("Masked"))
            #expect(text.contains("Open launchSettings.json"))
            #expect(text.contains("Run"))
            #expect(text.contains("Cancel"))
            // Masked values must never leak raw secrets.
            #expect(!text.contains("super-secret-value-123"))
            let picker = try #require(elements.first { $0.identifier == "buildRun.launchProfile" })
            #expect(abs(picker.frame.width - 440) <= 1)
        }

        // Staging has no masked env values and a distinct args string.
        controller.selectLaunchProfile("Staging")
        let stagingText = viewsJoinedText(
            viewsAudit(BuildRunLaunchProfileView(buildRun: controller), size: size)
        )
        #expect(stagingText.contains("EFFECTIVE CONFIGURATION"))
        #expect(stagingText.contains("--env Staging"))
        #expect(stagingText.contains("ENVIRONMENT VARIABLES"))
        #expect(!stagingText.contains("masked"))

        // Empty args and environment show explicit empties.
        controller.selectLaunchProfile("Empty")
        let emptyText = viewsJoinedText(
            viewsAudit(BuildRunLaunchProfileView(buildRun: controller), size: size)
        )
        #expect(emptyText.contains("No arguments"))
        #expect(emptyText.contains("ENVIRONMENT VARIABLES"))

        // Row selection, settings link, cancel, and run actions.
        controller.selectLaunchProfile("Development")
        controller.toggleLaunchProfilePopover()
        viewsWithHost(BuildRunLaunchProfileView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.launchProfile.row.Staging", in: helper))
        }
        #expect(controller.selectedProfileName == "Staging")
        controller.selectLaunchProfile("Development")

        var opened: [String] = []
        controller.openFileHandler = { opened.append($0) }
        viewsWithHost(BuildRunLaunchProfileView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.launchProfile.openSettings", in: helper))
        }
        #expect(opened == ["/work/Harbor/src/Harbor.Api/Properties/launchSettings.json"])

        viewsWithHost(BuildRunLaunchProfileView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.launchProfile.cancel", in: helper))
        }
        #expect(controller.isLaunchProfilePopoverOpen == false)

        controller.toggleLaunchProfilePopover()
        viewsWithHost(BuildRunLaunchProfileView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.launchProfile.run", in: helper))
        }
        try await completeViewsRunPrerequisites(in: controller, backend: backend)
        #expect(backend.runCalls.count == 1)
        #expect(controller.isLaunchProfilePopoverOpen == false)
    }

    @Test("Malformed launch profile shows invalid field details and disables Run in both appearances")
    func launchProfileMalformedDarkAndLight() async throws {
        let (controller, backend) = await viewsMakeController()
        defer { controller.close() }
        controller.selectLaunchProfile("Broken")
        #expect(controller.malformedProfileError != nil)

        let size = CGSize(width: 500, height: 420)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunLaunchProfileView(buildRun: controller),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.launchProfile"))
            #expect(ids.contains("buildRun.launchProfile.malformed"))
            #expect(ids.contains("buildRun.launchProfile.malformed.field"))
            #expect(ids.contains("buildRun.launchProfile.malformed.value"))
            #expect(ids.contains("buildRun.launchProfile.malformed.expected"))
            #expect(ids.contains("buildRun.launchProfile.openSettings"))
            #expect(ids.contains("buildRun.launchProfile.cancel"))
            #expect(!ids.contains("buildRun.launchProfile.run"))
            #expect(text.contains("Launch profile is invalid"))
            #expect(text.contains("Harbor.Api · net9.0 · Debug"))
            #expect(text.contains("Broken"))
            #expect(text.contains("Not started"))
            #expect(text.contains("INVALID FIELD"))
            #expect(text.contains("profiles.Broken.environmentVariables"))
            #expect(text.contains("\"ASPNETCORE_ENVIRONMENT\": 123"))
            #expect(text.contains("Expected a string value, but found a number."))
            #expect(text.contains("Profile ‘Broken’ was not started. Fix this field before running."))
            #expect(text.contains("No process was started. Run stays disabled until the profile is valid."))
            #expect(text.contains("Open launchSettings.json"))
            #expect(text.contains("Cancel"))
            let dialog = try #require(elements.first { $0.identifier == "buildRun.launchProfile.malformed" })
            #expect(abs(dialog.frame.width - 440) <= 1)
        }

        // Opening launchSettings.json still works and no run was attempted.
        var opened: [String] = []
        controller.openFileHandler = { opened.append($0) }
        viewsWithHost(BuildRunLaunchProfileView(buildRun: controller), size: size) { helper, _ in
            #expect(viewsPress("buildRun.launchProfile.openSettings", in: helper))
        }
        #expect(opened.count == 1)
        #expect(backend.runCalls.isEmpty)

        controller.requestRun()
        #expect(backend.runCalls.isEmpty)
        #expect(controller.malformedProfileError != nil)
    }

    @Test("Root launchSettings errors also render the malformed profile variant")
    func launchProfileRootErrorMalformed() async throws {
        let rootError = BuildRunLaunchProfileError(
            profileName: nil,
            fieldPath: "launchSettings.json",
            invalidValue: "{",
            expected: "Expected valid JSON.",
            message: "Launch profiles could not be loaded. Fix launchSettings.json before running."
        )
        let report = BuildRunLaunchProfilesReport(
            projectPath: viewsApiID,
            settingsFilePath: "/work/Harbor.Api/Properties/launchSettings.json",
            settingsFileExists: true,
            profiles: [],
            errors: [rootError],
            defaultProfileName: nil
        )
        let (controller, _) = await viewsMakeController(profiles: report)
        defer { controller.close() }
        #expect(controller.malformedProfileError == rootError)
        let elements = viewsAudit(
            BuildRunLaunchProfileView(buildRun: controller),
            size: CGSize(width: 500, height: 400)
        )
        let ids = viewsIdentifiers(elements)
        let text = viewsJoinedText(elements)
        #expect(ids.contains("buildRun.launchProfile.malformed"))
        #expect(text.contains("Launch profile is invalid"))
        #expect(text.contains("launchSettings.json"))
        #expect(text.contains("{"))
        #expect(text.contains("Expected valid JSON."))
    }

    // MARK: #93 / #95 / #96 / #99 Output panel

    @Test("Output panel multi-operation selector keeps concurrent and recent transcripts isolated in both appearances")
    func outputPanelMultiOperationSelectorDarkAndLight() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = true
        viewModel.activeBottomPanelTab = .build

        // Recent restore succeeds first.
        controller.requestRestore()
        let restoreID = try #require(controller.activeRestoreOperation?.id)
        backend.emitOperationChanged(viewsOperation(
            id: restoreID,
            kind: .restore,
            state: .succeeded,
            configuration: nil,
            elapsedMs: 2400,
            summary: "Restore succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRestoreOperation == nil
        })

        // Concurrent build and run: start run (completing prerequisite build),
        // then start an overlapping build while the run session is active.
        let runOperation = viewsOperation(
            id: 7,
            kind: .run,
            state: .running,
            targetName: "Harbor.Api",
            targetPath: viewsApiID,
            configuration: .debug,
            framework: "net9.0",
            profileName: "Development",
            sessionTag: "7F3A",
            pid: 4821,
            summary: "Session 7F3A running."
        )
        backend.enqueueStartResult(
            BuildRunStartResult(
                started: true,
                operationID: 7,
                operation: runOperation,
                rejectionReason: nil,
                profileError: nil
            ),
            for: .run
        )
        controller.requestRun()
        try await completeViewsRunPrerequisites(in: controller, backend: backend)
        let runID = try #require(controller.activeRunOperation?.id)
        #expect(runID == 7)
        controller.requestBuild()
        let buildID = try #require(controller.activeBuildOperation?.id)
        controller.selectTranscript(id: runID)

        backend.emitOutput(operationID: buildID, seq: 1, text: "Build started 6/10/2025 10:42:16 AM.")
        backend.emitOutput(operationID: runID, seq: 1, text: "info: Microsoft.Hosting.Lifetime[14]")
        backend.emitOutput(
            operationID: runID,
            seq: 2,
            stream: .stderr,
            text: "warn: Harbor.Api.Webhooks[0] Retry scheduled"
        )
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.transcriptsByOperationID[buildID]?.lines.count == 1
                && controller.transcriptsByOperationID[runID]?.lines.count == 2
        })

        let size = CGSize(width: 1096, height: 248)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunOutputPanelView(
                    viewModel: viewModel,
                    buildRun: controller,
                    width: 1096,
                    height: 248,
                    topInset: 38
                ),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.output"))
            #expect(ids.contains("buildRun.output.sidebar"))
            #expect(ids.contains("buildRun.output.op.\(restoreID)"))
            #expect(ids.contains("buildRun.output.op.\(buildID)"))
            #expect(ids.contains("buildRun.output.op.\(runID)"))
            #expect(ids.contains("buildRun.output.transcript"))
            #expect(ids.contains("buildRun.output.outcome"))
            #expect(ids.contains("buildRun.output.footer"))
            #expect(ids.contains("buildRun.output.footerAction"))
            #expect(text.contains("CONCURRENT"))
            #expect(text.contains("RECENT"))
            #expect(text.contains("Run · Development"))
            #expect(text.contains("Harbor.Api · Session 7F3A"))
            #expect(text.contains("Build · Harbor.Api"))
            #expect(text.contains("Debug · net9.0"))
            #expect(text.contains("Restore · Harbor.Api"))
            #expect(text.contains("Run · Harbor.Api · net9.0 · Development · Session 7F3A"))
            #expect(text.contains("info: Microsoft.Hosting.Lifetime[14]"))
            #expect(!text.contains("Build started 6/10/2025 10:42:16 AM."))
            #expect(text.contains("Running"))
            #expect(text.contains("Session 7F3A · PID 4821 · stdout/stderr streaming without debugger"))
            #expect(text.contains("Stop"))
        }

        // Selecting the build operation swaps transcripts without discarding the run transcript.
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel,
                buildRun: controller,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.op.\(buildID)", in: helper))
        }
        #expect(controller.selectedTranscriptOperationID == buildID)
        let buildElements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel,
                buildRun: controller,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: size
        )
        let buildText = viewsJoinedText(buildElements)
        #expect(buildText.contains("Build · Harbor.Api · Debug · net9.0"))
        #expect(buildText.contains("Build started 6/10/2025 10:42:16 AM."))
        #expect(!buildText.contains("info: Microsoft.Hosting.Lifetime[14]"))
        #expect(buildText.contains("Building…"))
        #expect(buildText.contains("Cancel Build"))
        #expect(controller.transcriptsByOperationID[runID]?.lines.map(\.text) == [
            "info: Microsoft.Hosting.Lifetime[14]",
            "warn: Harbor.Api.Webhooks[0] Retry scheduled",
        ])

        // Stop action stops the selected active run.
        controller.selectTranscript(id: runID)
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel,
                buildRun: controller,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.stoppedIds.contains(runID)
        })
    }

    @Test("Output panel bounded transcript shows truncation banner, colored line semantics, and capped footer")
    func outputPanelTruncatedTranscriptDarkAndLight() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = true
        viewModel.activeBottomPanelTab = .build

        controller.requestBuild()
        let buildID = try #require(controller.activeBuildOperation?.id)
        let notice = "Earlier output omitted — transcript exceeded the 4,096-line cap. Recent output and final outcome are kept."
        backend.emitOutput(operationID: buildID, seq: 1, text: "Harbor.Core -> bin/Debug/net9.0/Harbor.Core.dll")
        backend.emitOutput(
            operationID: buildID,
            seq: 2,
            stream: .stderr,
            text: "Services/OrderService.cs(18,9): warning CS8602: Dereference of a possibly null reference."
        )
        backend.emitOutput(
            operationID: buildID,
            seq: 3,
            text: "Build succeeded.  1 warning, 0 errors."
        )
        backend.emitOutput(
            operationID: buildID,
            seq: 4,
            text: "Elapsed  00:00:03.87",
            isTruncated: true,
            omittedLines: 4096,
            truncationNotice: notice
        )
        backend.emitOperationChanged(viewsOperation(
            id: buildID,
            kind: .build,
            state: .succeeded,
            configuration: .debug,
            framework: "net9.0",
            summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
                && controller.selectedTranscript?.isTruncated == true
                && controller.selectedTranscript?.lines.count == 4
        })

        let size = CGSize(width: 1096, height: 248)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunOutputPanelView(
                    viewModel: viewModel,
                    buildRun: controller,
                    width: 1096,
                    height: 248,
                    topInset: 38
                ),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.output.truncationBanner"))
            #expect(ids.contains("buildRun.output.transcript"))
            #expect(ids.contains("buildRun.output.outcome"))
            #expect(text.contains(notice))
            #expect(text.contains("Build succeeded.  1 warning, 0 errors."))
            #expect(text.contains("Services/OrderService.cs(18,9): warning CS8602"))
            #expect(text.contains("out"))
            #expect(text.contains("err"))
            #expect(text.contains("Build succeeded"))
            #expect(text.contains("Transcript capped at 4,096 lines · recent output kept"))
        }
    }

    @Test("Output panel restore states distinguish running, failed, cancelled, and success without starting a build")
    func outputPanelRestoreStates() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = true
        viewModel.activeBottomPanelTab = .build
        let size = CGSize(width: 1096, height: 248)

        // Running
        controller.requestRestore()
        let runningID = try #require(controller.activeRestoreOperation?.id)
        backend.emitOutput(operationID: runningID, seq: 1, text: "Determining projects to restore...")
        backend.emitOutput(operationID: runningID, seq: 2, text: "  Restoring packages for Harbor.Api.csproj...")
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.selectedTranscript?.lines.count == 2
        })
        var elements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        )
        let ids = viewsIdentifiers(elements)
        var text = viewsJoinedText(elements)
        #expect(ids.contains("buildRun.output.outcome"))
        #expect(ids.contains("buildRun.output.footerAction"))
        #expect(text.contains("Restore · Harbor.Api · net9.0"))
        #expect(text.contains("Restoring…"))
        #expect(text.contains("Restoring Harbor.Api…"))
        #expect(text.contains("Cancel Restore"))
        #expect(backend.buildCalls.isEmpty)

        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.cancelledIds.contains(runningID)
        })

        // Failed
        backend.emitOperationChanged(viewsOperation(
            id: runningID,
            kind: .restore,
            state: .failed,
            configuration: nil,
            summary: "Restore failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRestoreOperation == nil
        })
        elements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        )
        text = viewsJoinedText(elements)
        #expect(text.contains("Restore failed"))
        #expect(text.contains("Restore failed · No build was started."))
        #expect(text.contains("Retry Restore"))
        #expect(backend.buildCalls.isEmpty)

        // Cancelled
        controller.requestRestore()
        let cancelledID = try #require(controller.activeRestoreOperation?.id)
        backend.emitOperationChanged(viewsOperation(
            id: cancelledID,
            kind: .restore,
            state: .cancelled,
            configuration: nil,
            summary: "Restore cancelled."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRestoreOperation == nil
        })
        elements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        )
        text = viewsJoinedText(elements)
        #expect(text.contains("Restore cancelled"))
        #expect(text.contains("Restore cancelled · No build was started."))
        #expect(text.contains("Retry Restore"))
        #expect(backend.buildCalls.isEmpty)

        // Retry Restore starts restore again, never a build.
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        #expect(backend.restoreCalls.count == 3)
        #expect(backend.buildCalls.isEmpty)
    }

    @Test("Output panel build states keep captured target, report picker changes, and route failed builds to Issues")
    func outputPanelBuildStates() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = true
        viewModel.activeBottomPanelTab = .build
        let size = CGSize(width: 1096, height: 248)

        // Building with picker changed mid-build.
        controller.requestBuild()
        let buildID = try #require(controller.activeBuildOperation?.id)
        controller.selectConfiguration(.release)
        controller.selectFramework("net8.0")
        controller.selectTarget(id: viewsCoreID)
        #expect(controller.pickerChangedDuringActiveBuild)
        let buildingElements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        )
        let buildingText = viewsJoinedText(buildingElements)
        let buildingIDs = viewsIdentifiers(buildingElements)
        #expect(buildingText.contains("Build · Harbor.Api · Debug · net9.0"))
        #expect(buildingText.contains("Building…"))
        #expect(buildingText.contains("Building Harbor.Api · Debug · net9.0 · target captured for this build"))
        #expect(buildingText.contains("Picker changed for next build"))
        #expect(buildingText.contains("Cancel Build"))
        #expect(buildingIDs.contains("buildRun.output.footerAction"))

        // Failed build with counts routes to Issues.
        backend.emitOperationChanged(viewsOperation(
            id: buildID,
            kind: .build,
            state: .failed,
            configuration: .debug,
            framework: "net9.0",
            errorCount: 1,
            warningCount: 1,
            summary: "Build failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })
        let failedElements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        )
        let failedText = viewsJoinedText(failedElements)
        #expect(failedText.contains("Build failed"))
        #expect(failedText.contains("Build failed · 1 error · 1 warning"))
        #expect(failedText.contains("View Issues"))
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        #expect(viewModel.activeBottomPanelTab == .issues)

        viewModel.selectBottomPanelTab(.build)
        // Cancelled build offers Build Again without writing output.
        controller.selectTarget(id: viewsApiID)
        controller.selectConfiguration(.debug)
        controller.selectFramework("net9.0")
        controller.requestBuild()
        let cancelledID = try #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(viewsOperation(
            id: cancelledID,
            kind: .build,
            state: .cancelled,
            configuration: .debug,
            framework: "net9.0",
            summary: "Build cancelled."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })
        let cancelledText = viewsJoinedText(
            viewsAudit(
                BuildRunOutputPanelView(
                    viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
                ),
                size: size
            )
        )
        #expect(cancelledText.contains("Build cancelled"))
        #expect(cancelledText.contains("Build cancelled · No new Harbor.Api output was written."))
        #expect(cancelledText.contains("Build Again"))
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        #expect(backend.buildCalls.count == 3)
    }

    @Test("Output panel run states show no-debugger streaming, ended, and launch-failure recovery")
    func outputPanelRunStates() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = true
        viewModel.activeBottomPanelTab = .build
        let size = CGSize(width: 1096, height: 248)

        let activeOperation = viewsOperation(
            id: 7,
            kind: .run,
            state: .running,
            profileName: "Development",
            sessionTag: "7F3A",
            pid: 4821,
            summary: "Session 7F3A running."
        )
        backend.enqueueStartResult(
            BuildRunStartResult(
                started: true,
                operationID: 7,
                operation: activeOperation,
                rejectionReason: nil,
                profileError: nil
            ),
            for: .run
        )
        controller.requestRun()
        try await completeViewsRunPrerequisites(in: controller, backend: backend)
        backend.emitOutput(operationID: 7, seq: 1, text: "info: Microsoft.Hosting.Lifetime[14]")
        backend.emitOutput(operationID: 7, seq: 2, text: "      Now listening on: http://localhost:5080")
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.transcriptsByOperationID[7]?.lines.count == 2
        })

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                BuildRunOutputPanelView(
                    viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
                ),
                size: size,
                appearance: appearance
            )
            let text = viewsJoinedText(elements)
            let ids = viewsIdentifiers(elements)
            #expect(ids.contains("buildRun.output.footerAction"))
            #expect(text.contains("Run · Harbor.Api · net9.0 · Development · Session 7F3A"))
            #expect(text.contains("Running"))
            #expect(text.contains("Session 7F3A · PID 4821 · stdout/stderr streaming without debugger"))
            #expect(text.contains("Stop"))
            #expect(!text.contains("Pause"))
            #expect(!text.contains("Step Over"))
            #expect(!text.contains("Hot Reload"))
        }

        // Stopping and exiting settles once and offers Run Again.
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.stoppedIds.contains(7)
        })
        backend.emitOperationChanged(viewsOperation(
            id: 7,
            kind: .run,
            state: .exited,
            profileName: "Development",
            sessionTag: "7F3A",
            exitCode: 0,
            elapsedMs: 18400,
            summary: "Process exited with code 0."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRunOperation == nil
        })
        let endedElements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        )
        let endedText = viewsJoinedText(endedElements)
        #expect(endedText.contains("Run ended"))
        #expect(endedText.contains("Run session 7F3A ended · exit code 0 · Run is ready again."))
        #expect(endedText.contains("Run Again"))
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        try await completeViewsRunPrerequisites(in: controller, backend: backend)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.runCalls.count == 2
        })

        // Launch failed variant.
        let (failedViewModel, failedController, failedBackend) = await viewsMakeViewModel()
        defer { failedViewModel.closeWorkspaceTools() }
        failedViewModel.bottomPanelVisible = true
        failedViewModel.activeBottomPanelTab = .build
        let failureOperation = viewsOperation(
            id: 9,
            kind: .run,
            state: .launchFailed,
            profileName: "Development",
            sessionTag: nil,
            summary: "Launch failed"
        )
        failedBackend.enqueueStartResult(
            BuildRunStartResult(
                started: false,
                operationID: 9,
                operation: failureOperation,
                rejectionReason: "Failed to launch 'Harbor.Api'.",
                profileError: nil
            ),
            for: .run
        )
        failedController.requestRun()
        try await completeViewsRunPrerequisites(in: failedController, backend: failedBackend)
        let failedElements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: failedViewModel,
                buildRun: failedController,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: size
        )
        let failedText = viewsJoinedText(failedElements)
        #expect(failedText.contains("Run · Harbor.Api · net9.0 · Development"))
        #expect(failedText.contains("Launch failed"))
        #expect(failedText.contains("Launch failed · No process was started · Run is ready for retry."))
        #expect(failedText.contains("Retry Run"))
        #expect(failedBackend.runCalls.count == 1)
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: failedViewModel,
                buildRun: failedController,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: size
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.footerAction", in: helper))
        }
        try await completeViewsRunPrerequisites(in: failedController, backend: failedBackend)
        #expect(failedBackend.runCalls.count == 2)
    }

    @Test("Output panel empty state guides to Restore Dependencies and Build")
    func outputPanelEmptyState() async {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        let elements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: CGSize(width: 1096, height: 248)
        )
        let ids = viewsIdentifiers(elements)
        let text = viewsJoinedText(elements)
        #expect(ids.contains("buildRun.output"))
        #expect(ids.contains("buildRun.output.sidebar"))
        #expect(ids.contains("buildRun.output.empty.restore"))
        #expect(ids.contains("buildRun.output.empty.build"))
        #expect(text.contains("No build or run output yet"))
        #expect(text.contains("Restore Dependencies"))
        #expect(text.contains("Build"))
        viewsWithHost(
            BuildRunOutputPanelView(
                viewModel: viewModel, buildRun: controller, width: 1096, height: 248, topInset: 38
            ),
            size: CGSize(width: 1096, height: 248)
        ) { helper, _ in
            #expect(viewsPress("buildRun.output.empty.build", in: helper))
        }
        #expect(backend.buildCalls.count == 1)
    }

    // MARK: #92 / #95 / #96 / #99 Toolbar

    private struct ToolbarExpectation {
        let name: String
        let status: BuildRunToolbarStatus
        let targetLabel: String
        let frameworkLabel: String
        let stopLabel: String?
    }

    @Test("Build toolbar renders all 12 Section 42 states in both appearances without debug controls")
    func toolbarAllStatesDarkAndLight() async throws {
        let size = CGSize(width: 1440, height: 52)
        var seen: [String: [String]] = [:]

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            // Ready
            do {
                let (viewModel, controller, _) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .ready,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                let text = viewsJoinedText(elements)
                #expect(text.contains("Harbor.Api"))
                #expect(text.contains("Development"))
                #expect(text.contains("net9.0"))
                #expect(text.contains("Ready"))
                #expect(!viewsIdentifiers(elements).contains("workbench.toolbar.framework.laptop"))
                seen["ready-\(appearance.rawValue)"] = viewsLabels(elements)
            }
            // Library
            do {
                let (viewModel, controller, _) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.selectTarget(id: viewsCoreID)
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .library,
                    targetLabel: "Target Harbor.Core",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Library"))
                let run = try #require(elements.first { $0.identifier == "workbench.toolbar.run" })
                #expect(run.isEnabled == false)
                let profile = try #require(elements.first { $0.identifier == "workbench.toolbar.profile" })
                #expect(profile.isEnabled == false)
            }
            // Solution shows destination instead of framework.
            do {
                let (viewModel, controller, _) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.selectTarget(id: viewsSolutionID)
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                #expect(viewsIdentifiers(elements).contains("workbench.toolbar.framework"))
                #expect(viewsJoinedText(elements).contains("My Mac"))
                #expect(viewsIdentifiers(elements).contains("workbench.toolbar.profile"))
                let run = try #require(elements.first { $0.identifier == "workbench.toolbar.run" })
                #expect(run.isEnabled == false)
            }
            // Restoring
            do {
                let (viewModel, controller, _) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestRestore()
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .restoring,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: "Cancel Restore"
                )
                #expect(viewsJoinedText(elements).contains("Restoring"))
            }
            // Restore failed
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestRestore()
                let id = try #require(controller.activeRestoreOperation?.id)
                backend.emitOperationChanged(viewsOperation(
                    id: id, kind: .restore, state: .failed, configuration: nil, summary: "Restore failed."
                ))
                #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
                    controller.activeRestoreOperation == nil
                })
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .restoreFailed,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Restore failed"))
            }
            // Restore cancelled
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestRestore()
                let id = try #require(controller.activeRestoreOperation?.id)
                backend.emitOperationChanged(viewsOperation(
                    id: id, kind: .restore, state: .cancelled, configuration: nil, summary: "Restore cancelled."
                ))
                #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
                    controller.activeRestoreOperation == nil
                })
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .restoreCancelled,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Cancelled"))
            }
            // Building
            do {
                let (viewModel, controller, _) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestBuild()
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .building,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: "Cancel Build"
                )
                #expect(viewsJoinedText(elements).contains("Building"))
            }
            // Building changed picker
            do {
                let (viewModel, controller, _) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestBuild()
                controller.selectConfiguration(.release)
                controller.selectTarget(id: viewsCoreID)
                controller.selectFramework("net9.0")
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .building,
                    targetLabel: "Target Harbor.Core",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: "Cancel Build"
                )
                #expect(viewsJoinedText(elements).contains("Release"))
            }
            // Build failed
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestBuild()
                let id = try #require(controller.activeBuildOperation?.id)
                backend.emitOperationChanged(viewsOperation(
                    id: id, kind: .build, state: .failed, summary: "Build failed."
                ))
                #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
                    controller.activeBuildOperation == nil
                })
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .buildFailed,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Build failed"))
            }
            // Build cancelled
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                controller.requestBuild()
                let id = try #require(controller.activeBuildOperation?.id)
                backend.emitOperationChanged(viewsOperation(
                    id: id, kind: .build, state: .cancelled, summary: "Build cancelled."
                ))
                #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
                    controller.activeBuildOperation == nil
                })
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .buildCancelled,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Cancelled"))
            }
            // Running
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                backend.enqueueStartResult(
                    BuildRunStartResult(
                        started: true,
                        operationID: 7,
                        operation: viewsOperation(
                            id: 7,
                            kind: .run,
                            state: .running,
                            profileName: "Development",
                            sessionTag: "7F3A",
                            pid: 4821,
                            summary: "Session 7F3A running."
                        ),
                        rejectionReason: nil,
                        profileError: nil
                    ),
                    for: .run
                )
                controller.requestRun()
                try await completeViewsRunPrerequisites(in: controller, backend: backend)
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .running,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: "Stop"
                )
                #expect(viewsJoinedText(elements).contains("Running"))
            }
            // Run ended
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                backend.enqueueStartResult(
                    BuildRunStartResult(
                        started: true,
                        operationID: 7,
                        operation: viewsOperation(
                            id: 7,
                            kind: .run,
                            state: .running,
                            profileName: "Development",
                            sessionTag: "7F3A",
                            pid: 4821,
                            summary: "Session 7F3A running."
                        ),
                        rejectionReason: nil,
                        profileError: nil
                    ),
                    for: .run
                )
                controller.requestRun()
                try await completeViewsRunPrerequisites(in: controller, backend: backend)
                backend.emitOperationChanged(viewsOperation(
                    id: 7,
                    kind: .run,
                    state: .exited,
                    profileName: "Development",
                    sessionTag: "7F3A",
                    exitCode: 0,
                    elapsedMs: 18400,
                    summary: "Process exited with code 0."
                ))
                #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
                    controller.activeRunOperation == nil
                })
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .runEnded,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Run ended"))
            }
            // Launch failed
            do {
                let (viewModel, controller, backend) = await viewsMakeViewModel()
                defer { viewModel.closeWorkspaceTools() }
                backend.enqueueStartResult(
                    BuildRunStartResult(
                        started: false,
                        operationID: 9,
                        operation: viewsOperation(
                            id: 9,
                            kind: .run,
                            state: .launchFailed,
                            profileName: "Development",
                            sessionTag: nil,
                            summary: "Launch failed"
                        ),
                        rejectionReason: "Failed to launch 'Harbor.Api'.",
                        profileError: nil
                    ),
                    for: .run
                )
                controller.requestRun()
                try await completeViewsRunPrerequisites(in: controller, backend: backend)
                let elements = viewsAudit(
                    WorkbenchToolbarView(viewModel: viewModel),
                    size: size,
                    appearance: appearance
                )
                try assertToolbarElements(
                    elements,
                    in: viewModel,
                    controller: controller,
                    status: .launchFailed,
                    targetLabel: "Target Harbor.Api",
                    frameworkLabel: "Framework net9.0",
                    stopLabel: nil
                )
                #expect(viewsJoinedText(elements).contains("Launch failed"))
            }
        }
        #expect(seen.isEmpty == false)
    }

    @MainActor
    private func assertToolbarElements(
        _ elements: [AccessibleElementSnapshot],
        in viewModel: WorkbenchViewModel,
        controller: BuildRunController,
        status: BuildRunToolbarStatus,
        targetLabel: String,
        frameworkLabel: String,
        stopLabel: String?
    ) throws {
        let ids = viewsIdentifiers(elements)
        #expect(ids.contains("workbench.toolbar.back"))
        #expect(ids.contains("workbench.toolbar.forward"))
        #expect(ids.contains("workbench.toolbar.branch"))
        #expect(ids.contains("workbench.toolbar.search"))
        #expect(ids.contains("workbench.toolbar.overflow"))
        #expect(ids.contains("workbench.toolbar.target"))
        #expect(ids.contains("workbench.toolbar.profile"))
        #expect(ids.contains("workbench.toolbar.framework"))
        #expect(ids.contains("workbench.toolbar.config.debug"))
        #expect(ids.contains("workbench.toolbar.config.release"))
        #expect(ids.contains("workbench.toolbar.status"))
        #expect(ids.contains("workbench.toolbar.build"))
        #expect(!ids.contains("workbench.toolbar.stepOver"))
        #expect(!ids.contains("workbench.toolbar.stepInto"))
        #expect(!ids.contains("workbench.toolbar.hotReload"))
        #expect(!ids.contains("workbench.toolbar.destination"))

        let target = try #require(elements.first { $0.identifier == "workbench.toolbar.target" })
        #expect((target.label ?? "").contains(targetLabel))
        let framework = try #require(elements.first { $0.identifier == "workbench.toolbar.framework" })
        #expect((framework.label ?? "").contains(frameworkLabel))
        let statusElement = try #require(elements.first { $0.identifier == "workbench.toolbar.status" })
        let statusText = [statusElement.label, statusElement.value, statusElement.title]
            .compactMap { $0 }.joined(separator: " ")
        #expect(statusText.contains(status.label))
        if let stopLabel {
            #expect(ids.contains("workbench.toolbar.stop"))
            #expect(!ids.contains("workbench.toolbar.run"))
            let stop = try #require(elements.first { $0.identifier == "workbench.toolbar.stop" })
            #expect(stop.isEnabled)
            #expect((stop.label ?? stop.value ?? "").contains(stopLabel))
        } else {
            #expect(ids.contains("workbench.toolbar.run"))
            #expect(!ids.contains("workbench.toolbar.stop"))
        }
        // Run controls stay clear of search and overflow.
        let search = try #require(elements.first { $0.identifier == "workbench.toolbar.search" })
        let primaryID = stopLabel == nil ? "workbench.toolbar.run" : "workbench.toolbar.stop"
        let primary = try #require(elements.first { $0.identifier == primaryID })
        #expect(primary.frame.maxX < search.frame.minX)
    }

    @Test("Toolbar controls trigger target picker, launch profile, configuration, build, run, and stop")
    func toolbarActions() async {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        let size = CGSize(width: 1440, height: 52)

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.target", in: helper))
        }
        #expect(controller.isTargetPickerOpen)
        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.target", in: helper))
        }
        #expect(!controller.isTargetPickerOpen)

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.framework", in: helper))
        }
        #expect(controller.isTargetPickerOpen)
        controller.dismissTargetPicker()

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.profile", in: helper))
        }
        #expect(controller.isLaunchProfilePopoverOpen)
        controller.dismissLaunchProfilePopover()

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.config.release", in: helper))
        }
        #expect(controller.selection?.configuration == .release)
        #expect(viewModel.buildConfiguration == .release)

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.build", in: helper))
        }
        #expect(backend.buildCalls.count == 1)
        #expect(backend.buildCalls.first?.configuration == .release)

        // Cancel build via primary stop action.
        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.stop", in: helper))
        }
        let buildID = controller.activeBuildOperation?.id
        #expect(buildID != nil)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            guard let buildID else { return false }
            return backend.cancelledIds.contains(buildID)
        })
        // Finish the cancelled build so Run becomes available.
        if let buildID {
            backend.emitOperationChanged(viewsOperation(
                id: buildID, kind: .build, state: .cancelled, configuration: .release,
                summary: "Build cancelled."
            ))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.run", in: helper))
        }
        try! await completeViewsRunPrerequisites(in: controller, backend: backend)
        #expect(backend.runCalls.count == 1)
        #expect(controller.activeRunOperation != nil)

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.stop", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            if let runID = controller.activeRunOperation?.id {
                return backend.stoppedIds.contains(runID)
            }
            return !backend.stoppedIds.isEmpty
        })
    }

    @Test("Malformed launch profile disables Run with an explanation and keeps Run enabled after selecting a valid profile")
    func toolbarMalformedProfileDisablesRun() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        controller.selectLaunchProfile("Broken")
        let size = CGSize(width: 1440, height: 52)
        let elements = viewsAudit(WorkbenchToolbarView(viewModel: viewModel), size: size)
        let run = try #require(elements.first { $0.identifier == "workbench.toolbar.run" })
        #expect(run.isEnabled == false)
        let explanation = [run.value, run.label, run.title].compactMap { $0 }.joined(separator: " ")
        #expect(explanation.contains("Launch profile is invalid"))

        viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, _ in
            #expect(viewsPress("workbench.toolbar.run", in: helper))
        }
        #expect(backend.runCalls.isEmpty)

        controller.selectLaunchProfile("Development")
        let enabledElements = viewsAudit(WorkbenchToolbarView(viewModel: viewModel), size: size)
        let enabledRun = try #require(enabledElements.first { $0.identifier == "workbench.toolbar.run" })
        #expect(enabledRun.isEnabled)
    }

    @Test("Toolbar compacts below 1080pt without clipping or overlapping search")
    func toolbarCompactsBelow1080() async throws {
        let (viewModel, _, _) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        for width in [CGFloat(1079), 1000, 900] as [CGFloat] {
            let size = CGSize(width: width, height: 52)
            try viewsWithHost(WorkbenchToolbarView(viewModel: viewModel), size: size) { helper, elements in
                let windowFrame = helper.window.frame
                let search = try #require(elements.first { $0.identifier == "workbench.toolbar.search" })
                let run = try #require(elements.first { $0.identifier == "workbench.toolbar.run" })
                let target = try #require(elements.first { $0.identifier == "workbench.toolbar.target" })
                #expect(run.frame.maxX < search.frame.minX + 1)
                #expect(target.frame.maxX <= windowFrame.maxX + 2)
                #expect(run.frame.minX >= windowFrame.minX - 2)
                #expect(search.frame.maxX <= windowFrame.maxX + 2)
                for element in elements where element.frame.width > 0 {
                    #expect(
                        element.frame.maxX <= windowFrame.maxX + 4,
                        "\(element.identifier ?? "?") overflows at \(width)"
                    )
                }
            }
        }
    }

    // MARK: #97 Issues by source target context

    @Test("Issues panel adds the Target column, prefixes detail context, and shows cleared build rows notices in both appearances")
    func issuesTargetContextDarkAndLight() async throws {
        let (viewModel, _, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }

        let buildError = WorkbenchDiagnostic(
            id: "build-CS0103",
            code: "CS0103",
            message: "The name ‘customer’ does not exist in this context.",
            fileName: "OrderService.cs",
            line: 42,
            detail: "Services/OrderService.cs  ›  Line 42, Column 21",
            severity: .error,
            source: "Build",
            column: 21,
            endLine: 42,
            endColumn: 29,
            path: "/work/Services/OrderService.cs",
            target: viewsApiID,
            framework: "net9.0"
        )
        let buildWarning = WorkbenchDiagnostic(
            id: "build-CS8602",
            code: "CS8602",
            message: "Dereference of a possibly null reference.",
            fileName: "OrderService.cs",
            line: 18,
            severity: .warning,
            source: "Build",
            column: 9,
            endLine: 18,
            endColumn: 15,
            path: "/work/Services/OrderService.cs",
            target: viewsApiID,
            framework: "net9.0"
        )
        let coreWarning = WorkbenchDiagnostic(
            id: "build-NU1903",
            code: "NU1903",
            message: "Package ‘Serilog’ 3.1.1 has a known vulnerability.",
            fileName: "Harbor.Core.csproj",
            line: 0,
            severity: .warning,
            source: "Build",
            column: 0,
            endLine: 0,
            endColumn: 0,
            path: "/work/Harbor.Core/Harbor.Core.csproj",
            target: viewsCoreID,
            framework: "net9.0"
        )
        let roslyn = WorkbenchDiagnostic(
            id: "roslyn-CS8602",
            code: "CS8602",
            message: "Same warning from Roslyn.",
            fileName: "OrderService.cs",
            line: 17,
            severity: .warning,
            source: "Roslyn",
            column: 13,
            endLine: 17,
            endColumn: 19,
            path: "/work/Services/OrderService.cs"
        )
        viewModel.issues = [buildError, buildWarning, coreWarning, roslyn]
        viewModel.selectedIssueId = buildError.id

        let size = CGSize(width: 1096, height: 248)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                WorkbenchIssuesBySourceBodyView(
                    viewModel: viewModel,
                    width: 1096,
                    height: 248,
                    topInset: 38
                ),
                size: size,
                appearance: appearance
            )
            let detail = try #require(elements.first { $0.identifier == "workbench.issues.detail" })
            let detailText = [detail.label, detail.value, detail.title]
                .compactMap { $0 }.joined(separator: " ")
            #expect(detailText.contains("Harbor.Api · net9.0  ›  Services/OrderService.cs  ›  Line 42, Column 21"))

            let buildRow = try #require(elements.first { $0.identifier == "workbench.issues.row.build-CS0103" })
            #expect((buildRow.label ?? "").contains("Harbor.Api · net9.0"))
            let coreRow = try #require(elements.first { $0.identifier == "workbench.issues.row.build-NU1903" })
            #expect((coreRow.label ?? "").contains("Harbor.Core · net9.0"))
            let roslynRow = try #require(elements.first { $0.identifier == "workbench.issues.row.roslyn-CS8602" })
            #expect((roslynRow.label ?? "").contains("—"))
        }

        // Clean rebuild clearing rows sets the notice detail when no row is selected.
        viewModel.selectedIssueId = nil
        backend.emit(.buildProblemsUpdated(BuildRunProblemsUpdate(
            workspacePath: "/work",
            operationID: 5,
            targetPath: viewsApiID,
            targetDisplay: "Harbor.Api · net9.0",
            framework: "net9.0",
            isFinal: true,
            clearedPreviousCount: 2,
            diagnostics: []
        )))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            viewModel.lastClearedBuildRowsNotice != nil
        })
        let clearedElements = viewsAudit(
            WorkbenchIssuesBySourceBodyView(
                viewModel: viewModel,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: size
        )
        let clearedDetail = try #require(clearedElements.first { $0.identifier == "workbench.issues.detail" })
        let clearedText = [clearedDetail.label, clearedDetail.value, clearedDetail.title]
            .compactMap { $0 }.joined(separator: " ")
        #expect(clearedText.contains("Clean rebuild of Harbor.Api · net9.0 cleared 2 obsolete Build rows."))
    }

    // MARK: Status strip & Workbench integration

    @Test("Status strip reuses the single leading status slot and shifts Output clear of long outcomes")
    func statusStripBuildOutcomeCue() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = false
        viewModel.activeBottomPanelTab = .debugConsole

        let (vmReady, controllerReady, _) = await viewsMakeViewModel()
        defer { vmReady.closeWorkspaceTools() }
        let readyElements = viewsAudit(
            WorkbenchStatusStripView(
                viewModel: vmReady,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: CGSize(width: 960, height: MinkMetrics.checkpointStatusStripHeight)
        )
        let readyIds = viewsIdentifiers(readyElements)
        #expect(readyIds.contains("workbench.status.ready"))
        #expect(!readyIds.contains("workbench.status.buildRun"))
        #expect(!readyIds.contains("workbench.status.build"))
        _ = controllerReady

        // Build failed outcome reuses workbench.status.ready, shifts Output, and opens Issues.
        controller.requestBuild()
        let buildID = try #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(viewsOperation(
            id: buildID, kind: .build, state: .failed, errorCount: 2, warningCount: 295, summary: "Build failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = viewsAudit(
                WorkbenchStatusStripView(
                    viewModel: viewModel,
                    style: .checkpoint,
                    height: MinkMetrics.checkpointStatusStripHeight
                ),
                size: CGSize(width: 1200, height: MinkMetrics.checkpointStatusStripHeight),
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            #expect(ids.contains("workbench.status.ready"))
            #expect(!ids.contains("workbench.status.buildRun"))
            #expect(!ids.contains("workbench.status.build"))
            let statusEl = try #require(elements.first { $0.identifier == "workbench.status.ready" })
            #expect((statusEl.label ?? statusEl.value ?? "").contains("Build failed · 2 errors, 295 warnings"))
            let outputEl = try #require(elements.first { $0.identifier == "workbench.status.output" })
            #expect(outputEl.frame.minX >= statusEl.frame.maxX - 1)
        }
        viewsWithHost(
            WorkbenchStatusStripView(
                viewModel: viewModel,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: CGSize(width: 1200, height: MinkMetrics.checkpointStatusStripHeight)
        ) { helper, _ in
            #expect(viewsPress("workbench.status.ready", in: helper))
        }
        #expect(viewModel.bottomPanelVisible)
        #expect(viewModel.activeBottomPanelTab == .issues)

        // Running outcome opens Output via the same single leading status control.
        viewModel.bottomPanelVisible = false
        viewModel.activeBottomPanelTab = .debugConsole
        let (runViewModel, runController, runBackend) = await viewsMakeViewModel()
        defer { runViewModel.closeWorkspaceTools() }
        runBackend.enqueueStartResult(
            BuildRunStartResult(
                started: true,
                operationID: 7,
                operation: viewsOperation(
                    id: 7,
                    kind: .run,
                    state: .running,
                    profileName: "Development",
                    sessionTag: "7F3A",
                    pid: 4821,
                    summary: "Session 7F3A running."
                ),
                rejectionReason: nil,
                profileError: nil
            ),
            for: .run
        )
        runController.requestRun()
        try await completeViewsRunPrerequisites(in: runController, backend: runBackend)
        viewsWithHost(
            WorkbenchStatusStripView(
                viewModel: runViewModel,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: CGSize(width: 1200, height: MinkMetrics.checkpointStatusStripHeight)
        ) { helper, _ in
            #expect(viewsPress("workbench.status.ready", in: helper))
        }
        #expect(runViewModel.bottomPanelVisible)
        #expect(runViewModel.activeBottomPanelTab == .build)
    }

    @Test("WorkbenchView wires build-run banner, overlays, output panel, toolbar, and status in both appearances")
    func workbenchIntegrationDarkAndLight() async throws {
        let size = CGSize(width: 1440, height: 1110)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let (viewModel, controller, _) = await viewsMakeViewModel()
            defer { viewModel.closeWorkspaceTools() }
            viewModel.configureWorkspace(
                solutionTree: SampleHarborWorkspace.solutionTree,
                fileTree: SampleHarborWorkspace.fileTree,
                documents: SampleHarborWorkspace.sampleDocumentMap
            )
            viewModel.openDocument("OrderService.cs")
            viewModel.bottomPanelVisible = true
            viewModel.bottomPanelHeight = 248
            viewModel.activeBottomPanelTab = .build
            controller.requestBuild()

            // Trigger the framework reset notice banner.
            controller.selectFramework("net8.0")
            controller.selectTarget(id: viewsCoreID)
            #expect(controller.frameworkResetNotice != nil)

            let elements = viewsAudit(
                WorkbenchView(viewModel: viewModel),
                size: size,
                appearance: appearance
            )
            let ids = viewsIdentifiers(elements)
            let text = viewsJoinedText(elements)
            #expect(ids.contains("buildRun.frameworkResetBanner"))
            #expect(ids.contains("buildRun.frameworkResetBanner.dismiss"))
            #expect(ids.contains("workbench.toolbar.target"))
            #expect(ids.contains("workbench.toolbar.profile"))
            #expect(ids.contains("workbench.toolbar.framework"))
            #expect(ids.contains("workbench.toolbar.build"))
            #expect(ids.contains("buildRun.output"))
            #expect(ids.contains("buildRun.output.sidebar"))
            #expect(ids.contains("buildRun.output.transcript"))
            #expect(ids.contains("workbench.status.ready"))
            #expect(!ids.contains("workbench.status.buildRun"))
            #expect(text.contains("Framework reset to net9.0 — Harbor.Core does not target net8.0. Configuration remains Debug."))
            #expect(text.contains("Build · Harbor.Api · Debug · net9.0"))

            // Target picker overlay
            controller.toggleTargetPicker()
            let pickerElements = viewsAudit(
                WorkbenchView(viewModel: viewModel),
                size: size,
                appearance: appearance
            )
            #expect(viewsIdentifiers(pickerElements).contains("buildRun.targetPicker"))
            controller.dismissTargetPicker()

            // Launch profile overlay
            controller.toggleLaunchProfilePopover()
            let profileElements = viewsAudit(
                WorkbenchView(viewModel: viewModel),
                size: size,
                appearance: appearance
            )
            #expect(viewsIdentifiers(profileElements).contains("buildRun.launchProfile"))
            controller.dismissLaunchProfilePopover()

            // Save guard overlay
            controller.dirtyDocumentsProvider = { viewsDirtyDocuments() }
            controller.requestRestore()
            #expect(controller.saveGuardState != nil)
            let guardElements = viewsAudit(
                WorkbenchView(viewModel: viewModel),
                size: size,
                appearance: appearance
            )
            let guardIds = viewsIdentifiers(guardElements)
            #expect(guardIds.contains("buildRun.saveGuard"))
            #expect(guardIds.contains("buildRun.saveGuard.confirm"))
        }
    }

    @Test("Escape dismisses build-run overlays in order before the trust prompt")
    func overlayEscapeOrder() async throws {
        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        controller.dirtyDocumentsProvider = { viewsDirtyDocuments() }
        controller.requestBuild()
        #expect(controller.saveGuardState != nil)
        controller.isLaunchProfilePopoverOpen = true
        controller.isTargetPickerOpen = true

        #expect(viewModel.dismissBuildRunOverlaysIfNeeded())
        #expect(controller.saveGuardState == nil)
        #expect(controller.isLaunchProfilePopoverOpen)
        #expect(controller.isTargetPickerOpen)
        #expect(backend.buildCalls.isEmpty)

        #expect(viewModel.dismissBuildRunOverlaysIfNeeded())
        #expect(!controller.isLaunchProfilePopoverOpen)
        #expect(controller.isTargetPickerOpen)

        #expect(viewModel.dismissBuildRunOverlaysIfNeeded())
        #expect(!controller.isTargetPickerOpen)
        #expect(!viewModel.dismissBuildRunOverlaysIfNeeded())

        // The trust prompt is dismissed only after all build-run overlays are gone.
        let (untrustedModel, _, _) = await viewsMakeViewModel(trusted: false)
        defer { untrustedModel.closeWorkspaceTools() }
        _ = await untrustedModel.workspaceTools?.ensureTrustLoaded()
        untrustedModel.workspaceTools?.requestWorkspaceTrust()
        #expect(untrustedModel.workspaceTools?.pendingTrustRequest != nil)
        #expect(!untrustedModel.dismissBuildRunOverlaysIfNeeded())
        #expect(untrustedModel.dismissWorkspaceTrustPromptIfNeeded())
        #expect(untrustedModel.workspaceTools?.pendingTrustRequest == nil)
    }

    @Test("Existing views keep their legacy buildRun == nil layouts")
    func legacyViewsUnregressed() throws {
        let vm = SampleHarborWorkspace.makeToolbarViewModel(runState: .ready, buildConfiguration: .debug)
        let toolbar = viewsAudit(
            WorkbenchToolbarView(viewModel: vm),
            size: CGSize(width: 1136, height: 52)
        )
        let toolbarIDs = viewsIdentifiers(toolbar)
        #expect(toolbarIDs.contains("workbench.toolbar.destination"))
        #expect(toolbarIDs.contains("workbench.toolbar.run"))
        #expect(!toolbarIDs.contains("workbench.toolbar.framework"))
        #expect(!toolbarIDs.contains("workbench.toolbar.profile"))

        let issueVM = WorkbenchViewModel()
        issueVM.issues = [WorkbenchDiagnostic.harborSample[0]]
        let issues = viewsAudit(
            WorkbenchIssuesBySourceBodyView(
                viewModel: issueVM,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: CGSize(width: 1096, height: 248)
        )
        let detail = try #require(issues.first { $0.identifier == "workbench.issues.detail" })
        #expect((detail.label ?? detail.value ?? "") == "Select a diagnostic to inspect its details.")
        let row = try #require(issues.first { $0.identifier == "workbench.issues.row.IDE0005-Program.cs-3" })
        #expect(!(row.label ?? "").contains("Harbor"))

        let statusVM = WorkbenchViewModel()
        let status = viewsAudit(
            WorkbenchStatusStripView(
                viewModel: statusVM,
                style: .legacy,
                height: MinkMetrics.statusStripHeight
            ),
            size: CGSize(width: 720, height: MinkMetrics.statusStripHeight)
        )
        #expect(!viewsIdentifiers(status).contains("workbench.status.buildRun"))
        #expect(!viewsIdentifiers(status).contains("workbench.status.build"))
    }

    @Test("Section 42 components adapt their pixels between Light and Dark appearances")
    func section42AppearanceAdaptation() async throws {
        let (controller, _) = await viewsMakeController()
        defer { controller.close() }
        controller.selectFramework("net8.0")
        controller.selectTarget(id: viewsCoreID)
        controller.dirtyDocumentsProvider = { viewsDirtyDocuments() }
        controller.requestBuild()
        try assertRendersDistinctAppearances(
            BuildRunTargetPickerView(buildRun: controller),
            size: CGSize(width: 320, height: 320)
        )
        try assertRendersDistinctAppearances(
            FrameworkResetNoticeBanner(buildRun: controller),
            size: CGSize(width: 1096, height: 31)
        )
        try assertRendersDistinctAppearances(
            BuildRunSaveGuardView(buildRun: controller, workspaceName: "Harbor"),
            size: CGSize(width: 900, height: 600)
        )
        controller.cancelSaveGuard()
        controller.selectTarget(id: viewsApiID)
        try assertRendersDistinctAppearances(
            BuildRunLaunchProfileView(buildRun: controller),
            size: CGSize(width: 420, height: 520)
        )
        let (viewModel, outputController, _) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        outputController.requestBuild()
        try assertRendersDistinctAppearances(
            BuildRunOutputPanelView(
                viewModel: viewModel,
                buildRun: outputController,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: CGSize(width: 1096, height: 248)
        )
    }

    @Test("Output panel uses short out/err tags and neutral styling for zero-count MSBuild summaries")
    func outputPanelTagsAndZeroCountSemantics() async throws {
        #expect(BuildRunOutputPanelView.lineKind(for: "        0 Warning(s)", stream: .stdout, isRunning: false) == .normal)
        #expect(BuildRunOutputPanelView.lineKind(for: "        0 Error(s)", stream: .stdout, isRunning: false) == .normal)
        #expect(BuildRunOutputPanelView.lineKind(for: "        2 Warning(s)", stream: .stdout, isRunning: false) == .warn)
        #expect(BuildRunOutputPanelView.lineKind(for: "        1 Error(s)", stream: .stdout, isRunning: false) == .fail)
        #expect(BuildRunOutputPanelView.lineKind(for: "Build FAILED.  1 Error(s), 1 Warning(s)", stream: .stderr, isRunning: false) == .fail)
        #expect(BuildRunOutputPanelView.lineKind(for: "Build succeeded.  1 warning, 0 errors.", stream: .stdout, isRunning: false) == .pass)
        #expect(BuildRunOutputPanelView.lineKind(for: "Services/OrderService.cs(18,9): warning CS8602: Dereference", stream: .stderr, isRunning: false) == .warn)
        #expect(BuildRunOutputPanelView.lineKind(for: "Services/OrderService.cs(42,21): error CS0103: Missing", stream: .stderr, isRunning: false) == .fail)

        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        controller.requestBuild()
        let buildID = try #require(controller.activeBuildOperation?.id)
        backend.emitOutput(operationID: buildID, seq: 1, stream: .stdout, text: "        0 Warning(s)")
        backend.emitOutput(operationID: buildID, seq: 2, stream: .stderr, text: "        0 Error(s)")
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.selectedTranscript?.lines.count == 2
        })
        let elements = viewsAudit(
            BuildRunOutputPanelView(
                viewModel: viewModel,
                buildRun: controller,
                width: 1096,
                height: 248,
                topInset: 38
            ),
            size: CGSize(width: 1096, height: 248)
        )
        let transcriptText = try #require(elements.first { $0.identifier == "buildRun.output.transcript.text" })
        let transcriptLines = (transcriptText.value ?? "").components(separatedBy: "\n")
        #expect(transcriptLines.count == 2)
        #expect(transcriptLines[0].hasPrefix("out\t"))
        #expect(transcriptLines[0].contains("0 Warning(s)"))
        #expect(!transcriptLines[0].hasPrefix("stdout"))
        #expect(transcriptLines[1].hasPrefix("err\t"))
        #expect(transcriptLines[1].contains("0 Error(s)"))
        #expect(!transcriptLines[1].hasPrefix("stderr"))
    }

    @Test("Window toolbar hides duplicate shell toggles and computes dynamic pill origin")
    func windowToolbarHidesShellTogglesAndComputesPillX() async throws {
        let (viewModel, _, _) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        let elements = viewsAudit(
            WorkbenchToolbarView(
                viewModel: viewModel,
                showsShellToggles: true,
                isWindowToolbar: true,
                showsTrafficLights: true
            ),
            size: CGSize(width: 1440, height: 52)
        )
        let ids = viewsIdentifiers(elements)
        #expect(!ids.contains("workbench.toolbar.toggleSidebar"))
        #expect(!ids.contains("workbench.toolbar.toggleInspector"))
        #expect(WorkbenchToolbarView.buildRunPillOriginX(width: 1440) == 380)
        #expect(WorkbenchToolbarView.buildRunPillOriginX(width: 1920) == 620)
    }

    @Test("Target picker bounds height for large solutions while keeping summary pinned")
    func targetPickerBoundsHeightForLargeSolutions() async throws {
        let targets = (0..<30).map { idx in
            BuildRunTarget(
                id: "/work/Proj\(idx).csproj",
                name: "Proj\(idx)",
                path: "/work/Proj\(idx).csproj",
                kind: .project,
                frameworks: ["net9.0"],
                isRunnable: idx < 20,
                outputType: idx < 20 ? "Exe" : "Library",
                sdk: "Microsoft.NET.Sdk",
                assemblyName: "Proj\(idx)",
                unavailableReason: idx < 20 ? nil : "Library · not runnable"
            )
        }
        let backend = FakeBuildRunBackend(
            workspacePath: "/work",
            targets: targets,
            defaultSelection: BuildRunTargetSelection(targetID: targets[0].id, configuration: .debug, framework: "net9.0")
        )
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        await controller.loadTargets()
        defer { controller.close() }

        try viewsWithHost(
            BuildRunTargetPickerView(buildRun: controller, maxHeight: 360),
            size: CGSize(width: 400, height: 900)
        ) { _, elements in
            let picker = try #require(elements.first { $0.identifier == "buildRun.targetPicker" })
            #expect(picker.frame.height <= 362)
            #expect(viewsIdentifiers(elements).contains("buildRun.targetPicker.restore"))
            #expect(viewsIdentifiers(elements).contains("buildRun.targetPicker.summary"))
        }
    }

    @Test("Launch profile popover bounds height inside a tall window while keeping footer pinned")
    func launchProfileBoundsHeightInsideTallWindow() async throws {
        let envEntries = (0..<12).map { idx in
            BuildRunEnvEntry(key: "VAR_\(idx)", displayValue: "value_\(idx)", isMasked: false)
        }
        let profiles = (0..<12).map { idx in
            viewsLunchProfile(
                name: "Profile\(idx)",
                isDefault: idx == 0,
                args: ["--port", "\(5000 + idx)"],
                rawArgs: "--port \(5000 + idx)",
                argsDisplay: "--port \(5000 + idx)",
                detail: "Project · http://localhost:\(5000 + idx)",
                environment: envEntries,
                maskedEnvCount: 0
            )
        }
        let report = BuildRunLaunchProfilesReport(
            projectPath: viewsApiID,
            settingsFilePath: "/work/Harbor/src/Harbor.Api/Properties/launchSettings.json",
            settingsFileExists: true,
            profiles: profiles,
            errors: [],
            defaultProfileName: "Profile0"
        )
        let (controller, _) = await viewsMakeController(profiles: report)
        defer { controller.close() }

        try viewsWithHost(
            BuildRunLaunchProfileView(buildRun: controller, maxHeight: 360),
            size: CGSize(width: 500, height: 900)
        ) { _, elements in
            let profile = try #require(elements.first { $0.identifier == "buildRun.launchProfile" })
            #expect(profile.frame.height <= 362)
            let ids = viewsIdentifiers(elements)
            #expect(ids.contains("buildRun.launchProfile.run"))
            #expect(ids.contains("buildRun.launchProfile.cancel"))
        }
    }

    @Test("Live build-run bottom panel preserves Terminal and Debug Console tab content")
    func workbenchLiveCheckpointOutputPreservesDebugConsoleAndTerminalTabs() async throws {
        let (viewModel, _, _) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.consoleLogs = SampleHarborWorkspace.consoleLogs
        let expectedConsoleMessage = try #require(viewModel.consoleLogs.first?.message)
        viewModel.bottomPanelVisible = true
        viewModel.bottomPanelHeight = 248

        viewModel.activeBottomPanelTab = .terminal
        let terminalText = viewsJoinedText(viewsAudit(
            WorkbenchView(viewModel: viewModel, usesLiveResponsiveLayout: true, usesCheckpointChrome: false),
            size: CGSize(width: 1440, height: 900)
        ))
        #expect(terminalText.contains("Terminal ready"))

        viewModel.activeBottomPanelTab = .debugConsole
        let consoleText = viewsJoinedText(viewsAudit(
            WorkbenchView(viewModel: viewModel, usesLiveResponsiveLayout: true, usesCheckpointChrome: false),
            size: CGSize(width: 1440, height: 900)
        ))
        #expect(consoleText.contains(expectedConsoleMessage))
    }

    @Test("WorkbenchView uses Output tab style for live build-run workspaces")
    func workbenchUsesOutputTabStyleForLiveBuildRun() async throws {
        let (viewModel, controller, _) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }
        viewModel.bottomPanelVisible = true
        viewModel.bottomPanelHeight = 248
        viewModel.activeBottomPanelTab = .build
        controller.requestBuild()
        let elements = viewsAudit(
            WorkbenchView(viewModel: viewModel, usesLiveResponsiveLayout: true, usesCheckpointChrome: false),
            size: CGSize(width: 1440, height: 900)
        )
        let text = viewsJoinedText(elements)
        #expect(text.contains("Output"))
        #expect(viewsIdentifiers(elements).contains("buildRun.output"))
    }

    @Test("Adaptive toolbar expands for long project, profile, framework, and status labels without overlapping Search")
    func toolbarAdaptsToLongLabels() async throws {
        let longTarget = BuildRunTarget(
            id: "/work/Harbor.Commerce.Checkout.Api.csproj",
            name: "Harbor.Commerce.Checkout.Api",
            path: "/work/Harbor.Commerce.Checkout.Api.csproj",
            kind: .project,
            frameworks: ["net11.0"],
            isRunnable: true,
            outputType: "Exe",
            sdk: "Microsoft.NET.Sdk.Web",
            assemblyName: "Harbor.Commerce.Checkout.Api"
        )
        let backend = FakeBuildRunBackend(
            workspacePath: "/work",
            targets: [longTarget],
            defaultSelection: BuildRunTargetSelection(
                targetID: longTarget.id,
                configuration: .release,
                framework: "net11.0"
            )
        )
        let profile = viewsLunchProfile(
            name: "ContainerHttps",
            isDefault: true,
            args: [],
            rawArgs: "",
            argsDisplay: "",
            detail: "Project"
        )
        backend.setProfiles(
            BuildRunLaunchProfilesReport(
                projectPath: longTarget.id,
                settingsFilePath: "/work/launchSettings.json",
                settingsFileExists: true,
                profiles: [profile],
                errors: [],
                defaultProfileName: "ContainerHttps"
            ),
            for: longTarget.id
        )
        let provider = FakeBuildRunToolsProvider(path: "/work", storageDir: "/tmp/mink-long-toolbar", backend: backend)
        let viewModel = WorkbenchViewModel()
        viewModel.workspaceTitle = "CommercePlatform"
        viewModel.branchName = "feature/checkout"
        viewModel.configureWorkspaceTools(
            path: "/work",
            selectedPath: "/work",
            storageDir: "/tmp/mink-long-toolbar",
            provider: provider,
            workspaceName: "CommercePlatform"
        )
        defer { viewModel.closeWorkspaceTools() }
        await viewModel.waitForBuildRunTargets()
        let controller = try #require(viewModel.buildRun)

        try viewsWithHost(
            WorkbenchToolbarView(viewModel: viewModel, isWindowToolbar: true, showsTrafficLights: true),
            size: CGSize(width: 1680, height: 52)
        ) { _, elements in
            let target = try #require(elements.first { $0.identifier == "workbench.toolbar.target" })
            let profileEl = try #require(elements.first { $0.identifier == "workbench.toolbar.profile" })
            let run = try #require(elements.first { $0.identifier == "workbench.toolbar.run" })
            let search = try #require(elements.first { $0.identifier == "workbench.toolbar.search" })
            #expect(target.frame.width > 120)
            #expect(target.frame.maxX <= profileEl.frame.minX + 1)
            #expect(run.frame.maxX < search.frame.minX)

            let anchors = WorkbenchToolbarView.buildRunPopoverAnchors(
                width: 1680,
                buildRun: controller,
                workspaceTitle: viewModel.workspaceTitle,
                branchName: viewModel.branchName
            )
            #expect(anchors.profileX > anchors.pillX + 120)
        }
    }

    @Test("Target picker shrink-wraps a small runnable list inside a tall window")
    func targetPickerShrinkWrapsSmallListInTallWindow() async throws {
        let singleApp = BuildRunTarget(
            id: "/work/Single.Api.csproj",
            name: "Single.Api",
            path: "/work/Single.Api.csproj",
            kind: .project,
            frameworks: [],
            isRunnable: true,
            outputType: "Exe",
            sdk: "Microsoft.NET.Sdk.Web",
            assemblyName: "Single.Api"
        )
        let backend = FakeBuildRunBackend(
            workspacePath: "/work",
            targets: [singleApp],
            defaultSelection: BuildRunTargetSelection(targetID: singleApp.id, configuration: .debug, framework: nil)
        )
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        await controller.loadTargets()
        defer { controller.close() }

        try viewsWithHost(
            BuildRunTargetPickerView(buildRun: controller, maxHeight: 440),
            size: CGSize(width: 480, height: 900)
        ) { _, elements in
            let picker = try #require(elements.first { $0.identifier == "buildRun.targetPicker" })
            #expect(picker.frame.height < 160, "expected tight shrink-wrap, got \(picker.frame.height)")
        }
    }

    @Test("Launch profile popover shrink-wraps a small profile list inside a tall window")
    func launchProfileShrinkWrapsSmallListInTallWindow() async throws {
        let http = viewsLunchProfile(
            name: "http",
            isDefault: true,
            args: [],
            rawArgs: "",
            argsDisplay: "",
            detail: "Project · http://localhost:5236",
            environment: [
                BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Development", isMasked: false),
            ],
            maskedEnvCount: 0
        )
        let https = viewsLunchProfile(
            name: "https",
            args: [],
            rawArgs: "",
            argsDisplay: "",
            detail: "Project · https://localhost:7236;http://localhost:5236",
            environment: [
                BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Development", isMasked: false),
            ],
            maskedEnvCount: 0
        )
        let report = BuildRunLaunchProfilesReport(
            projectPath: viewsApiID,
            settingsFilePath: "/work/launchSettings.json",
            settingsFileExists: true,
            profiles: [http, https],
            errors: [],
            defaultProfileName: "http"
        )
        let (controller, _) = await viewsMakeController(profiles: report)
        defer { controller.close() }

        try viewsWithHost(
            BuildRunLaunchProfileView(buildRun: controller, maxHeight: 520),
            size: CGSize(width: 500, height: 900)
        ) { _, elements in
            let profile = try #require(elements.first { $0.identifier == "buildRun.launchProfile" })
            #expect(profile.frame.height < 420, "expected tight shrink-wrap, got \(profile.frame.height)")
        }
    }

    // MARK: Interactive Output Transcript (#93, #99)

    @Test("Transcript link detection parses web URLs, local source files, and directories while skipping binaries")
    func transcriptLinkDetectionParsesWebURLsFilePathsAndDirectories() throws {
        let existingFiles: Set<String> = [
            "/work/src/Basket.API/Basket.API.csproj",
            "/work/Services/OrderService.cs",
            "/work/src/Program.cs",
            "/work/artifacts/bin/Basket.API/release/Basket.API.dll",
        ]
        let existingDirs: Set<String> = [
            "/work/src/eShop.AppHost",
        ]
        let fileStatus: (String) -> BuildRunTranscriptPathStatus = { path in
            if existingFiles.contains(path) { return .file }
            if existingDirs.contains(path) { return .directory }
            return .missing
        }
        let detect: (String) -> [BuildRunTranscriptLink] = { text in
            BuildRunTranscriptFormatting.detectLinks(
                in: text,
                workspacePath: "/work",
                fileStatus: fileStatus
            )
        }

        // Plain localhost HTTPS URL
        let listening = "Now listening on: https://localhost:19888"
        let listeningLinks = detect(listening)
        #expect(listeningLinks.count == 1)
        #expect(listeningLinks[0].target == .webURL(try #require(URL(string: "https://localhost:19888"))))
        #expect((listening as NSString).substring(with: listeningLinks[0].range) == "https://localhost:19888")

        // URL with query token
        let login = "Login to the dashboard at https://localhost:19888/login?t=b231d0072bb9ccc509872c445771e3a1"
        let loginLinks = detect(login)
        #expect(loginLinks.count == 1)
        #expect(
            loginLinks[0].target == .webURL(
                try #require(URL(string: "https://localhost:19888/login?t=b231d0072bb9ccc509872c445771e3a1"))
            )
        )

        // Indented OTLP/gRPC endpoint
        let otlp = "      - OTLP/gRPC:  https://localhost:18076"
        let otlpLinks = detect(otlp)
        #expect(otlpLinks.count == 1)
        #expect(otlpLinks[0].target == .webURL(try #require(URL(string: "https://localhost:18076"))))

        // Semicolon-separated URLs
        let multi = "Project · https://localhost:7236;http://localhost:5236"
        let multiLinks = detect(multi)
        #expect(multiLinks.count == 2)
        #expect(multiLinks[0].target == .webURL(try #require(URL(string: "https://localhost:7236"))))
        #expect(multiLinks[1].target == .webURL(try #require(URL(string: "http://localhost:5236"))))

        // Balanced parentheses kept, outer trailing punctuation trimmed
        let parens = "See (https://example.com/docs/foo_(bar)). and https://example.com/x,"
        let parensLinks = detect(parens)
        #expect(parensLinks.count == 2)
        #expect(parensLinks[0].target == .webURL(try #require(URL(string: "https://example.com/docs/foo_(bar)"))))
        #expect(parensLinks[1].target == .webURL(try #require(URL(string: "https://example.com/x"))))

        // Absolute .csproj path
        let restored = "Restored /work/src/Basket.API/Basket.API.csproj (in 1.85 sec)."
        let restoredLinks = detect(restored)
        #expect(restoredLinks.count == 1)
        #expect(
            restoredLinks[0].target == .localFile(
                path: "/work/src/Basket.API/Basket.API.csproj",
                line: nil,
                column: nil
            )
        )

        // Relative MSBuild diagnostic path(line,col)
        let diag = "Services/OrderService.cs(18,9): warning CS8602: Dereference"
        let diagLinks = detect(diag)
        #expect(diagLinks.count == 1)
        #expect(
            diagLinks[0].target == .localFile(
                path: "/work/Services/OrderService.cs",
                line: 18,
                column: 9
            )
        )

        // Relative path:line:col
        let colon = "src/Program.cs:42:5"
        let colonLinks = detect(colon)
        #expect(colonLinks.count == 1)
        #expect(
            colonLinks[0].target == .localFile(
                path: "/work/src/Program.cs",
                line: 42,
                column: 5
            )
        )

        // Existing absolute directory
        let dirLine = "Application host directory is: /work/src/eShop.AppHost"
        let dirLinks = detect(dirLine)
        #expect(dirLinks.count == 1)
        #expect(dirLinks[0].target == .localDirectory(path: "/work/src/eShop.AppHost"))

        // Compiled binary .dll ignored even when file exists
        #expect(detect("Basket.API -> /work/artifacts/bin/Basket.API/release/Basket.API.dll").isEmpty)

        // Log prefix without URL or path
        #expect(detect("info: Aspire.Hosting.DistributedApplication[0]").isEmpty)

        // Non-existent paths ignored
        #expect(detect("Missing /work/src/DoesNotExist.cs and /work/no/such/dir").isEmpty)
    }

    @Test("Transcript copy cleaner strips leading out/err gutter prefixes without altering payload text")
    func transcriptCopyCleanerStripsGutterPrefixesCleanly() {
        let multi = "out\tline 1\nerr\tline 2\nout\tline 3"
        let multiAll = NSRange(location: 0, length: (multi as NSString).length)
        #expect(BuildRunTranscriptFormatting.cleanedSelection(in: multi, ranges: [multiAll]) == "line 1\nline 2\nline 3")

        let urlLine = "out\tLogin at https://localhost:19888/login?t=b231d0072bb9ccc509872c445771e3a1"
        let tokenRange = (urlLine as NSString).range(of: "b231d0072bb9ccc509872c445771e3a1")
        #expect(
            BuildRunTranscriptFormatting.cleanedSelection(in: urlLine, ranges: [tokenRange])
                == "b231d0072bb9ccc509872c445771e3a1"
        )

        let gutterLine = "out\thello"
        let midStart1 = NSRange(location: 1, length: (gutterLine as NSString).length - 1)
        let midStart2 = NSRange(location: 2, length: (gutterLine as NSString).length - 2)
        #expect(BuildRunTranscriptFormatting.cleanedSelection(in: gutterLine, ranges: [midStart1]) == "hello")
        #expect(BuildRunTranscriptFormatting.cleanedSelection(in: gutterLine, ranges: [midStart2]) == "hello")

        let innerOut = "out\tvalue is out\there"
        let innerAll = NSRange(location: 0, length: (innerOut as NSString).length)
        #expect(BuildRunTranscriptFormatting.cleanedSelection(in: innerOut, ranges: [innerAll]) == "value is out\there")
    }

    @Test("Output panel transcript is selectable, copies cleanly without gutter tags, follows links, and preserves selection on stream append")
    func outputPanelTranscriptIsSelectableCopiesCleanlyAndFollowsLinks() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-transcript-test-\(UUID().uuidString)", isDirectory: true)
        let appHostDir = tempDir.appendingPathComponent("AppHost", isDirectory: true)
        let programURL = tempDir.appendingPathComponent("Program.cs", isDirectory: false)
        try FileManager.default.createDirectory(at: appHostDir, withIntermediateDirectories: true)
        try "Console.WriteLine(\"hi\");\n".write(to: programURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (viewModel, controller, backend) = await viewsMakeViewModel()
        defer { viewModel.closeWorkspaceTools() }

        var openedURLs: [URL] = []
        var openedFiles: [String] = []
        controller.openFileHandler = { openedFiles.append($0) }

        controller.requestBuild()
        let opID = try #require(controller.activeBuildOperation?.id)
        let loginURLString = "https://localhost:19888/login?t=b231d0072bb9ccc509872c445771e3a1"
        backend.emitOutput(operationID: opID, seq: 1, stream: .stdout, text: "Application host directory is: \(appHostDir.path)")
        backend.emitOutput(operationID: opID, seq: 2, stream: .stdout, text: "Login to the dashboard at \(loginURLString)")
        backend.emitOutput(operationID: opID, seq: 3, stream: .stderr, text: "\(programURL.path)(12,4): warning CS8602: Dereference")
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.selectedTranscript?.lines.count == 3
        })

        let panelView = BuildRunOutputPanelView(
            viewModel: viewModel,
            buildRun: controller,
            width: 1096,
            height: 248,
            topInset: 38,
            onOpenURL: { openedURLs.append($0) }
        )

        let pasteboardName = NSPasteboard.Name("mink.test.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: pasteboardName)
        defer { pasteboard.releaseGlobally() }

        try await { @MainActor in
            AccessibilityAuditHelper.drainMainRunLoopStop()
            let helper = AccessibilityAuditHelper(rootView: panelView, size: CGSize(width: 1096, height: 248))
            defer {
                helper.window.orderOut(nil)
                helper.window.close()
                AccessibilityAuditHelper.drainMainRunLoopStop()
            }
            _ = helper.snapshotElements()

            let textView = try #require(viewsFindSubview(in: helper.hostingView, as: BuildRunTranscriptNSTextView.self))
            #expect(textView.isSelectable)
            #expect(!textView.isEditable)

            // Select all and copy to a private pasteboard; gutter prefixes must be stripped.
            textView.selectAll(nil)
            pasteboard.clearContents()
            #expect(textView.writeSelection(to: pasteboard, type: .string))
            let copiedAll = try #require(pasteboard.string(forType: .string))
            #expect(copiedAll.contains("Application host directory is: \(appHostDir.path)"))
            #expect(copiedAll.contains("Login to the dashboard at \(loginURLString)"))
            #expect(copiedAll.contains("\(programURL.path)(12,4): warning CS8602: Dereference"))
            #expect(!copiedAll.hasPrefix("out\t"))
            #expect(!copiedAll.contains("\nout\t"))
            #expect(!copiedAll.contains("\nerr\t"))

            // Partial selection copies exact token unchanged.
            let fullNS = textView.string as NSString
            let tokenRange = fullNS.range(of: "b231d0072bb9ccc509872c445771e3a1")
            #expect(tokenRange.location != NSNotFound)
            textView.setSelectedRange(tokenRange)
            pasteboard.clearContents()
            #expect(textView.writeSelection(to: pasteboard, type: .string))
            #expect(pasteboard.string(forType: .string) == "b231d0072bb9ccc509872c445771e3a1")

            // Click each detected link via the delegate.
            let storage = try #require(textView.textStorage)
            let urlLoc = fullNS.range(of: loginURLString).location
            let urlLink = try #require(storage.attribute(.link, at: urlLoc, effectiveRange: nil))
            #expect(textView.delegate?.textView?(textView, clickedOnLink: urlLink, at: urlLoc) == true)

            let fileLoc = fullNS.range(of: programURL.path).location
            let fileLink = try #require(storage.attribute(.link, at: fileLoc, effectiveRange: nil))
            #expect(textView.delegate?.textView?(textView, clickedOnLink: fileLink, at: fileLoc) == true)

            let dirLoc = fullNS.range(of: appHostDir.path).location
            let dirLink = try #require(storage.attribute(.link, at: dirLoc, effectiveRange: nil))
            #expect(textView.delegate?.textView?(textView, clickedOnLink: dirLink, at: dirLoc) == true)

            let expectedWebURL = try #require(URL(string: loginURLString))
            let expectedDirURL = URL(fileURLWithPath: appHostDir.standardizedFileURL.path, isDirectory: true)
            #expect(openedURLs == [expectedWebURL, expectedDirURL])
            #expect(openedFiles == [programURL.standardizedFileURL.path])

            // Preserve active selection across incremental stream append.
            let savedSelection = fullNS.range(of: "Application host directory")
            #expect(savedSelection.location != NSNotFound)
            textView.setSelectedRange(savedSelection)
            backend.emitOutput(operationID: opID, seq: 4, stream: .stdout, text: "Appended streaming line")
            #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
                controller.selectedTranscript?.lines.count == 4
            })
            _ = helper.snapshotElements()
            #expect(textView.string.contains("Appended streaming line"))
            #expect(textView.selectedRange() == savedSelection)
        }()
    }
}

@MainActor
private func viewsFindSubview<T: NSView>(in view: NSView, as type: T.Type) -> T? {
    if let match = view as? T { return match }
    for subview in view.subviews {
        if let match = viewsFindSubview(in: subview, as: type) {
            return match
        }
    }
    return nil
}

@MainActor
private func completeViewsRunPrerequisites(
    in controller: BuildRunController,
    backend: FakeBuildRunBackend
) async throws {
    if let restore = controller.activeRestoreOperation {
        backend.emitOperationChanged(viewsOperation(
            id: restore.id,
            kind: .restore,
            state: .succeeded,
            targetName: restore.capturedTargetName,
            targetPath: restore.capturedTargetPath,
            configuration: nil,
            framework: restore.capturedFramework,
            summary: "Restore succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRestoreOperation == nil
        })
    }
    if let build = controller.activeBuildOperation {
        backend.emitOperationChanged(viewsOperation(
            id: build.id,
            kind: .build,
            state: .succeeded,
            targetName: build.capturedTargetName,
            targetPath: build.capturedTargetPath,
            configuration: build.capturedConfiguration,
            framework: build.capturedFramework,
            summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })
    }
}
