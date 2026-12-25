import Darwin
import Foundation
@testable import MinkFeatures
import Testing

@Suite("Live Test Explorer Rust-to-Swift integration (#107–#115)")
@MainActor
struct TestExplorerLiveIntegrationTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkTestExplorerLive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let resolved = realpath(root.path, nil) else { return root }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private struct LiveHarness {
        let tools: WorkspaceToolsController
        let backend: any TestExplorerBackend
        let model: WorkbenchViewModel
    }

    private func makeHarness(
        workspace: URL,
        trusted: Bool
    ) async throws -> LiveHarness {
        let storage = workspace.appendingPathComponent(".mink-storage", isDirectory: true).path
        let provider = LiveWorkspaceToolsProvider()
        let tools = WorkspaceToolsController(
            workspacePath: workspace.path,
            workspaceName: "Harbor",
            storageDirectory: storage,
            provider: provider,
            probesAutomatically: false
        )
        let backend = try #require(tools.makeTestExplorerBackend())
        #expect(backend is LiveTestExplorerBackend)
        _ = await tools.ensureTrustLoaded()
        if trusted {
            tools.requestWorkspaceTrust()
            await tools.grantPendingTrust()
            #expect(tools.isTrusted)
        } else {
            #expect(!tools.isTrusted)
        }
        let model = WorkbenchViewModel()
        model.testExplorerController.bind(
            workspacePath: workspace.path,
            backend: backend,
            workspaceTools: tools,
            isWorkspaceTrusted: tools.isTrusted
        )
        return LiveHarness(tools: tools, backend: backend, model: model)
    }

    @Test("Restricted workspace blocks automatic discovery and loads offline cache cleanly over UniFFI")
    func restrictedWorkspaceBlocksAutomaticDiscoveryAndLoadsOfflineCache() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let projectURL = root.appendingPathComponent("Harbor.Api.Tests/Harbor.Api.Tests.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
            <IsTestProject>true</IsTestProject>
          </PropertyGroup>
        </Project>
        """, to: projectURL)

        let harness = try await makeHarness(workspace: root, trusted: false)
        defer {
            harness.model.testExplorerController.close()
            harness.tools.close()
        }

        let controller = harness.model.testExplorerController
        #expect(!controller.isWorkspaceTrusted)
        #expect(controller.discoverySnapshot.workspacePath == root.path)

        let autoStart = harness.backend.startDiscovery(
            request: TestDiscoveryRequest(
                targets: [
                    TestDiscoveryTarget(
                        targetID: projectURL.path,
                        projectPath: projectURL.path,
                        projectName: "Harbor.Api.Tests",
                        framework: "net9.0"
                    ),
                ],
                configuration: .debug,
                isAutomatic: true
            )
        )
        #expect(!autoStart.started)
        #expect(autoStart.rejectionReason != nil || autoStart.snapshot?.state == .restrictedCached || autoStart.snapshot?.state == .idle)

        // Enabling auto-discovery in an untrusted workspace must never start discovery.
        controller.setAutoDiscoveryEnabled(true)
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: projectURL.path,
                name: "Harbor.Api.Tests",
                path: projectURL.path,
                frameworks: ["net9.0"]
            ),
        ])
        #expect(!controller.isDiscovering)
    }

    @Test("Live Rust declaration resolution resolves exact match, detects duplicates across files, and reports missing source")
    func liveDeclarationResolutionAcrossFilesAndMissingSource() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let projectDir = root.appendingPathComponent("Harbor.Api.Tests", isDirectory: true)
        let projectURL = projectDir.appendingPathComponent("Harbor.Api.Tests.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
            <IsTestProject>true</IsTestProject>
          </PropertyGroup>
        </Project>
        """, to: projectURL)

        let checkoutTestsURL = projectDir.appendingPathComponent("CheckoutTests.cs")
        try write("""
        using Xunit;
        namespace Harbor.Api.Tests;

        public sealed class CheckoutTests
        {
            [Fact]
            public void AcceptsValidPayment()
            {
            }

            [Fact]
            public void TryApplyDiscount(string code)
            {
            }
        }
        """, to: checkoutTestsURL)

        let orderTestsURL = projectDir.appendingPathComponent("OrderServiceTests.cs")
        try write("""
        using Xunit;
        namespace Harbor.Api.Tests;

        public sealed class OrderServiceTests
        {
            [Fact]
            public void TryApplyDiscount(int orderId)
            {
            }
        }
        """, to: orderTestsURL)

        // Seed the Rust on-disk test cache so loadCached() populates live identities
        // and resolveDeclaration() exercises the real Rust C# source scanner.
        let cacheURL = root
            .appendingPathComponent(".mink-storage", isDirectory: true)
            .appendingPathComponent("test-explorer-cache.json")
        let exactID = "\(projectURL.path)|net9.0|Harbor.Api.Tests.CheckoutTests.AcceptsValidPayment"
        let dupID = "\(projectURL.path)|net9.0|Harbor.Api.Tests.Shared.TryApplyDiscount"
        let missingID = "\(projectURL.path)|net9.0|Harbor.Api.Tests.CheckoutTests.NonExistentMethod"

        let cacheJSON = """
        {
          "\(root.path)": {
            "timestamp_ms": 1700000000000,
            "last_succeeded_timestamp_ms": 1700000000000,
            "tests": [
              {
                "id": "\(exactID)",
                "project_path": "\(projectURL.path)",
                "project_name": "Harbor.Api.Tests",
                "framework": "net9.0",
                "runner": "xunit",
                "fully_qualified_name": "Harbor.Api.Tests.CheckoutTests.AcceptsValidPayment",
                "display_name": "AcceptsValidPayment",
                "is_parameterized": false,
                "method_name": "AcceptsValidPayment",
                "class_name": "Harbor.Api.Tests.CheckoutTests",
                "parameter_group_key": "\(projectURL.path)|net9.0|Harbor.Api.Tests.CheckoutTests|AcceptsValidPayment",
                "source_file": null,
                "source_line": null
              },
              {
                "id": "\(dupID)",
                "project_path": "\(projectURL.path)",
                "project_name": "Harbor.Api.Tests",
                "framework": "net9.0",
                "runner": "xunit",
                "fully_qualified_name": "Harbor.Api.Tests.Shared.TryApplyDiscount",
                "display_name": "TryApplyDiscount",
                "is_parameterized": false,
                "method_name": "TryApplyDiscount",
                "class_name": "Harbor.Api.Tests.Shared",
                "parameter_group_key": "\(projectURL.path)|net9.0|Harbor.Api.Tests.Shared|TryApplyDiscount",
                "source_file": null,
                "source_line": null
              },
              {
                "id": "\(missingID)",
                "project_path": "\(projectURL.path)",
                "project_name": "Harbor.Api.Tests",
                "framework": "net9.0",
                "runner": "xunit",
                "fully_qualified_name": "Harbor.Api.Tests.CheckoutTests.NonExistentMethod",
                "display_name": "NonExistentMethod",
                "is_parameterized": false,
                "method_name": "NonExistentMethod",
                "class_name": "Harbor.Api.Tests.CheckoutTests",
                "parameter_group_key": "\(projectURL.path)|net9.0|Harbor.Api.Tests.CheckoutTests|NonExistentMethod",
                "source_file": null,
                "source_line": null
              }
            ],
            "target_statuses": [],
            "results": []
          }
        }
        """
        try write(cacheJSON, to: cacheURL)

        let harness = try await makeHarness(workspace: root, trusted: true)
        defer {
            harness.model.testExplorerController.close()
            harness.tools.close()
        }

        let backend = harness.backend
        let controller = harness.model.testExplorerController

        // Cache loads offline over UniFFI and marks reopened results Unverified.
        #expect(controller.discoverySnapshot.tests.count == 3)
        #expect(controller.discoverySnapshot.isUnverifiedCache)
        #expect(controller.discoverySnapshot.cachedTimestampMs == 1700000000000)

        // Exact single-file match resolves via real Rust C# source scanner.
        let exactResolution = backend.resolveDeclaration(testID: exactID)
        #expect(exactResolution.state == .resolved)
        let candidate = try #require(exactResolution.primaryCandidate)
        #expect(candidate.filePath == checkoutTestsURL.path)
        #expect(candidate.line == 7)
        #expect(!candidate.previewLines.isEmpty)

        // Duplicate method name across two files triggers disambiguation chooser.
        let dupResolution = backend.resolveDeclaration(testID: dupID)
        #expect(dupResolution.state == .ambiguous)
        #expect(dupResolution.candidates.count == 2)
        await controller.openDeclaration(for: dupID, in: harness.model)
        #expect(controller.pendingDeclarationChooser?.candidates.count == 2)
        controller.dismissDeclarationChooser()
        #expect(controller.pendingDeclarationChooser == nil)

        // Missing source returns .missing and leaves editor/selection untouched.
        let missingResolution = backend.resolveDeclaration(testID: missingID)
        #expect(missingResolution.state == .missing)
        controller.selectedTestID = exactID
        await controller.openDeclaration(for: missingID, in: harness.model)
        #expect(controller.missingSourceNotice != nil)
        #expect(controller.selectedTestID == exactID)
        #expect(harness.model.activeDocumentId == nil)
    }
}
