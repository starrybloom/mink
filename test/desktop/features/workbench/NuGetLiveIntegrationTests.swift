import AppKit
import CoreGraphics
import Darwin
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Live NuGet Rust-to-Swift integration (#100–#106)")
@MainActor
struct NuGetLiveIntegrationTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkNuGetLive-\(UUID().uuidString)", isDirectory: true)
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

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("pkg".utf8).write(to: url)
    }

    private struct LiveHarness {
        let tools: WorkspaceToolsController
        let backend: any NuGetBackend
        let controller: NuGetController
    }

    private func makeHarness(
        workspace: URL,
        projects: [NuGetProjectItem] = [],
        trusted: Bool = true
    ) async throws -> LiveHarness {
        let storage = workspace.appendingPathComponent("storage", isDirectory: true).path
        let provider = LiveWorkspaceToolsProvider()
        let tools = WorkspaceToolsController(
            workspacePath: workspace.path,
            workspaceName: "Harbor",
            storageDirectory: storage,
            provider: provider,
            probesAutomatically: false
        )
        let backend = try #require(tools.makeNuGetBackend())
        #expect(backend is LiveNuGetBackend)
        if trusted {
            _ = await tools.ensureTrustLoaded()
            tools.requestWorkspaceTrust()
            await tools.grantPendingTrust()
            #expect(tools.isTrusted)
        }
        let controller = NuGetController(
            workspacePath: workspace.path,
            backend: backend,
            workspaceTools: tools,
            projects: projects
        )
        return LiveHarness(tools: tools, backend: backend, controller: controller)
    }

    private func makeMinimalProject(at url: URL, references: String = "") throws {
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
            <NuGetAudit>false</NuGetAudit>
          </PropertyGroup>
          <ItemGroup>
        \(references)
          </ItemGroup>
        </Project>
        """, to: url)
    }

    // MARK: - #100

    @Test("Offline package sources resolve priority order, disabled/cleared states, malformed entries, and stripped credentials over UniFFI")
    func offlineSourcesFromRealParser() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let outer = root.appendingPathComponent("outer", isDirectory: true)
        let workspace = outer.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try write("""
        <configuration>
          <packageSources>
            <add key="legacy-user" value="https://legacy.example.com/v3/index.json" />
          </packageSources>
        </configuration>
        """, to: outer.appendingPathComponent("NuGet.Config"))
        try write("""
        <configuration>
          <packageSources>
            <clear />
            <add key="local" value="file:///Users/dev/packages" />
            <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
            <add key="private" value="https://token:hunter2@pkgs.contoso.com/nuget/v3/index.json?api_key=supersecret&amp;foo=1" />
            <add key="disabled-feed" value="https://disabled.example.com/v3/index.json" />
            <add key="broken" value="ftp://pat:badsecret@bad.example.com/feed?token=leaked&amp;foo=1" />
          </packageSources>
          <disabledPackageSources>
            <add key="disabled-feed" value="true" />
          </disabledPackageSources>
          <packageSourceCredentials>
            <private>
              <add key="Username" value="alice" />
              <add key="ClearTextPassword" value="hunter2" />
            </private>
          </packageSourceCredentials>
        </configuration>
        """, to: workspace.appendingPathComponent("NuGet.Config"))

        let harness = try await makeHarness(workspace: workspace)
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller

        let report = try #require(controller.loadSourcesOffline())
        #expect(report.workspacePath == workspace.path)
        #expect(report.configFiles.contains { $0.path == workspace.appendingPathComponent("NuGet.Config").path })
        #expect(report.configFiles.contains { $0.path == outer.appendingPathComponent("NuGet.Config").path })

        let active = report.sources
            .filter { $0.priority != nil }
            .sorted { ($0.priority ?? Int.max) < ($1.priority ?? Int.max) }
        #expect(active.map(\.key) == ["local", "nuget.org", "private", "disabled-feed"])
        #expect(active.map(\.priority) == [1, 2, 3, 4])
        #expect(controller.selectedSourceKey == "local")

        let local = try #require(active.first { $0.key == "local" })
        #expect(local.isLocal)
        #expect(local.status == .enabled)

        let disabled = try #require(active.first { $0.key == "disabled-feed" })
        #expect(disabled.status == .disabled)
        #expect(disabled.statusDetail.lowercased().contains("disabled"))

        let cleared = try #require(report.sources.first { $0.key == "legacy-user" })
        #expect(cleared.status == .cleared)
        #expect(cleared.priority == nil)
        #expect(cleared.statusDetail.contains("<clear"))

        let privateFeed = try #require(active.first { $0.key == "private" })
        #expect(privateFeed.hasCredentials)
        #expect(privateFeed.displayURL == "https://pkgs.contoso.com/nuget/v3/index.json?foo=1")
        #expect(privateFeed.scope == .workspace)
        #expect(privateFeed.configFilePath == workspace.appendingPathComponent("NuGet.Config").path)

        let malformed = try #require(report.malformedEntries.first { $0.entryName == "broken" })
        #expect(malformed.sanitizedAddress == "ftp://bad.example.com/feed?foo=1")
        #expect(malformed.configFileLabel.contains("NuGet.Config"))

        let allText = [
            report.sources.map { "\($0.key) \($0.displayURL) \($0.statusDetail)" }.joined(separator: "\n"),
            report.malformedEntries.map { "\($0.entryName) \($0.reason) \($0.sanitizedAddress ?? "")" }.joined(separator: "\n"),
            report.configFiles.map(\.summary).joined(separator: "\n"),
        ].joined(separator: "\n")
        for secret in ["hunter2", "supersecret", "badsecret", "leaked", "token:"] {
            #expect(!allText.contains(secret))
        }

        // The controller auto-selects the first enabled source and ignores offline reload churn.
        #expect(controller.selectedSourceKey == "local")
        #expect(controller.browseState == .idle)
    }

    // MARK: - #101

    @Test("Offline direct references stay independent per project with central, conditional, and unresolved provenance")
    func offlineReferencesAcrossProjects() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("""
        <configuration>
          <packageSources>
            <clear />
          </packageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))
        let centralXML = """
        <Project>
          <PropertyGroup>
            <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
          </PropertyGroup>
          <ItemGroup>
            <PackageVersion Include="Newtonsoft.Json" Version="12.0.3" />
            <PackageVersion Include="Dapper" Version="2.1.66" />
          </ItemGroup>
        </Project>
        """
        try write(centralXML, to: root.appendingPathComponent("Directory.Packages.props"))

        let apiProject = root.appendingPathComponent("Harbor.Api/Harbor.Api.csproj")
        let apiXML = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Serilog" Version="4.2.0" />
            <PackageReference Include="Newtonsoft.Json" />
            <PackageReference Include="Dapper" VersionOverride="2.2.0" />
            <PackageReference Include="FluentValidation" Version="11.11.0" Condition="'$(TargetFramework)' == 'net9.0'" />
            <PackageReference Include="Moq" />
            <PackageReference Include="Npgsql" Version="$(MissingVersion)" />
          </ItemGroup>
        </Project>
        """
        try write(apiXML, to: apiProject)

        let dataProject = root.appendingPathComponent("Harbor.Data/Harbor.Data.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Newtonsoft.Json" />
            <PackageReference Include="Dapper" />
          </ItemGroup>
        </Project>
        """, to: dataProject)

        let coreProject = root.appendingPathComponent("Harbor.Core/Harbor.Core.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Serilog" Version="4.1.0" />
          </ItemGroup>
        </Project>
        """, to: coreProject)

        let emptyProject = root.appendingPathComponent("Harbor.Empty/Harbor.Empty.csproj")
        try makeMinimalProject(at: emptyProject)

        let projects = [
            NuGetProjectItem(name: "Harbor.Api", path: apiProject.path, frameworks: ["net9.0"]),
            NuGetProjectItem(name: "Harbor.Core", path: coreProject.path, frameworks: ["net9.0"]),
            NuGetProjectItem(name: "Harbor.Empty", path: emptyProject.path, frameworks: ["net9.0"]),
        ]
        let harness = try await makeHarness(workspace: root, projects: projects, trusted: false)
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller

        let apiReport = try #require(controller.loadReferencesOffline(forProjectPath: apiProject.path))
        #expect(apiReport.error == nil)
        #expect(apiReport.projectName == "Harbor.Api")
        #expect(apiReport.targetFrameworks == ["net9.0"])
        #expect(apiReport.managesVersionsCentrally)
        #expect(apiReport.centralPackagesFile == root.appendingPathComponent("Directory.Packages.props").path)
        #expect(apiReport.directReferences.map(\.packageID) == [
            "Serilog",
            "Newtonsoft.Json",
            "Dapper",
            "FluentValidation",
            "Moq",
            "Npgsql",
        ])

        let serilog = try #require(apiReport.directReferences.first { $0.packageID == "Serilog" })
        #expect(serilog.provenance == .inline)
        #expect(serilog.declaredVersion == "4.2.0")
        #expect(serilog.resolvedVersion == "4.2.0")
        #expect(serilog.isEditableDirect)
        #expect(serilog.declaredFileName == "Harbor.Api.csproj")
        #expect(serilog.declaredFilePath == apiProject.path)
        #expect(serilog.declaredLine == 6)

        let newtonsoft = try #require(apiReport.directReferences.first { $0.packageID == "Newtonsoft.Json" })
        #expect(newtonsoft.provenance == .centralInherited)
        #expect(newtonsoft.declaredVersion == "12.0.3")
        #expect(newtonsoft.resolvedVersion == "12.0.3")
        #expect(newtonsoft.isCentrallyManaged)
        #expect(!newtonsoft.isEditableDirect)
        #expect(newtonsoft.declaredFileName == "Directory.Packages.props")
        #expect(newtonsoft.declaredLine == 6)
        #expect(newtonsoft.sharedProjectNames == ["Harbor.Data"])

        let dapper = try #require(apiReport.directReferences.first { $0.packageID == "Dapper" })
        #expect(dapper.provenance == .centralOverride)
        #expect(dapper.declaredVersion == "2.2.0")
        #expect(dapper.declaredFileName == "Harbor.Api.csproj")
        #expect(dapper.isEditableDirect)
        #expect(dapper.sharedProjectNames == ["Harbor.Data"])

        let fluent = try #require(apiReport.directReferences.first { $0.packageID == "FluentValidation" })
        #expect(fluent.provenance == .conditional)
        #expect(fluent.condition == "'$(TargetFramework)' == 'net9.0'")
        #expect(fluent.isConditionActive == true)
        #expect(fluent.resolvedVersion == "11.11.0")

        let moq = try #require(apiReport.directReferences.first { $0.packageID == "Moq" })
        #expect(moq.provenance == .unresolved)
        #expect(moq.declaredVersion == nil)
        #expect(moq.resolvedVersion == nil)
        #expect(!moq.isEditableDirect)

        let npgsql = try #require(apiReport.directReferences.first { $0.packageID == "Npgsql" })
        #expect(npgsql.provenance == .unresolved)
        #expect(npgsql.declaredVersion == "$(MissingVersion)")
        #expect(npgsql.resolvedVersion == nil)
        #expect(npgsql.provenanceDetail.contains("MissingVersion"))

        let coreReport = try #require(controller.loadReferencesOffline(forProjectPath: coreProject.path))
        #expect(coreReport.directReferences.map(\.packageID) == ["Serilog"])
        #expect(coreReport.directReferences.first?.resolvedVersion == "4.1.0")

        controller.loadReferencesOffline(forProjectPath: emptyProject.path)
        controller.selectedProjectPath = apiProject.path
        #expect(controller.directReferences.map(\.packageID).contains("Newtonsoft.Json"))
        controller.selectedProjectPath = emptyProject.path
        #expect(controller.directReferences.isEmpty)
        #expect(controller.isSelectedProjectEmpty)
        #expect(controller.referencesByProjectPath[apiProject.path]?.directReferences.count == 6)
        #expect(controller.referencesByProjectPath[coreProject.path]?.directReferences.count == 1)
    }

    // MARK: - #102

    @Test("Single-source local feed search maps results, empty query, disabled source, and source switching invalidation")
    func liveSearchLocalFeedAndSourceSwitching() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let feed = root.appendingPathComponent("feed", isDirectory: true)
        let altFeed = root.appendingPathComponent("alt-feed", isDirectory: true)
        try touch(feed.appendingPathComponent("Alpha.1.0.0.nupkg"))
        try touch(feed.appendingPathComponent("Alpha.2.0.0.nupkg"))
        try touch(feed.appendingPathComponent("Alpha.2.1.0-beta.1.nupkg"))
        try touch(feed.appendingPathComponent("Beta.1.0.0.nupkg"))
        try touch(altFeed.appendingPathComponent("Alpha.9.0.0.nupkg"))

        try write("""
        <configuration>
          <packageSources>
            <clear />
            <add key="local" value="\(feed.path)" />
            <add key="local-alt" value="\(altFeed.path)" />
            <add key="disabled" value="\(feed.path)" />
          </packageSources>
          <disabledPackageSources>
            <add key="disabled" value="true" />
          </disabledPackageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))

        let project = root.appendingPathComponent("App/App.csproj")
        try makeMinimalProject(at: project)
        let harness = try await makeHarness(
            workspace: root,
            projects: [NuGetProjectItem(name: "App", path: project.path, frameworks: ["net9.0"])]
        )
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller

        controller.loadSourcesOffline()
        #expect(controller.selectedSourceKey == "local")
        #expect(controller.browseState == .idle)

        // Empty query browses all available packages from the selected local source (Visual Studio behavior).
        controller.search(query: "   ")
        #expect(controller.activeSearchRequestID != nil)
        let browseAllArrived = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            if case .results = controller.browseState { return true }
            return false
        }
        #expect(browseAllArrived)

        // Unmatched query reports the distinct empty state.
        controller.search(query: "DoesNotExistAnywhere")
        let unmatchedEmptyArrived = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            if case .empty = controller.browseState { return true }
            return false
        }
        #expect(unmatchedEmptyArrived)

        // Search against the first local folder feed.
        controller.search(query: "Alpha")
        #expect(controller.activeSearchRequestID != nil)
        let resultsArrived = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            if case .results = controller.browseState { return true }
            return false
        }
        #expect(resultsArrived, "browseState: \(controller.browseState)")
        guard case let .results(sourceKey, query, packages, totalHits) = controller.browseState else {
            Issue.record("Expected results, got \(controller.browseState)")
            return
        }
        #expect(sourceKey == "local")
        #expect(query == "Alpha")
        #expect(totalHits == 1)
        #expect(packages.map(\.packageID) == ["Alpha"])
        let alpha = try #require(packages.first)
        #expect(alpha.sourceKey == "local")
        #expect(alpha.latestVersion == "2.0.0")
        #expect(alpha.availableVersions == ["2.0.0", "1.0.0"])

        controller.selectBrowsePackage(id: "Alpha")
        #expect(controller.selectedBrowsePackageID == "Alpha")
        #expect(controller.selectedBrowseVersion == "2.0.0")

        // Search with no matching local package reports empty and clears selection.
        controller.search(query: "zzz-no-match")
        let emptyArrived = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            if case .empty = controller.browseState { return true }
            return false
        }
        #expect(emptyArrived, "browseState: \(controller.browseState)")
        #expect(controller.browseState == .empty(sourceKey: "local", query: "zzz-no-match"))
        #expect(controller.selectedBrowsePackageID == nil)

        // Disabled source never contacts any backend and surfaces sourceUnavailable.
        controller.selectedSourceKey = "disabled"
        controller.search(query: "Alpha")
        guard case let .sourceUnavailable(sourceKeyUnavailable, reason) = controller.browseState else {
            Issue.record("Expected sourceUnavailable, got \(controller.browseState)")
            return
        }
        #expect(sourceKeyUnavailable == "disabled")
        #expect(!reason.isEmpty)
        #expect(controller.activeSearchRequestID == nil)

        // Switching source while a request is in flight cancels it and discards late results.
        controller.selectedSourceKey = "local"
        controller.search(query: "Alpha")
        controller.selectBrowsePackage(id: "Alpha")
        controller.selectedSourceKey = "local-alt"
        #expect(controller.activeSearchRequestID == nil)
        #expect(controller.selectedBrowsePackageID == nil)
        #expect(controller.selectedBrowseVersion == nil)
        guard case let .cancelled(cancelledSource, cancelledQuery) = controller.browseState else {
            Issue.record("Expected cancelled, got \(controller.browseState)")
            return
        }
        #expect(cancelledSource == "local")
        #expect(cancelledQuery == "Alpha")

        try await Task.sleep(for: .milliseconds(250))
        guard case .cancelled = controller.browseState else {
            Issue.record("Late results replaced cancelled state: \(controller.browseState)")
            return
        }

        controller.search(query: "Alpha")
        let altArrived = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            if case .results = controller.browseState { return true }
            return false
        }
        #expect(altArrived, "browseState: \(controller.browseState)")
        guard case let .results(altSource, _, altPackages, _) = controller.browseState else {
            Issue.record("Expected alt results, got \(controller.browseState)")
            return
        }
        #expect(altSource == "local-alt")
        #expect(altPackages.first?.latestVersion == "9.0.0")
        #expect(altPackages.first?.sourceKey == "local-alt")
    }

    // MARK: - #104

    @Test("Manual update check uses NuGet SemVer and prerelease ordering without modifying project files")
    func updateCheckLocalFeedKeepsProjectsUnmodified() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let feed = root.appendingPathComponent("feed", isDirectory: true)
        try touch(feed.appendingPathComponent("Alpha.1.0.0.nupkg"))
        try touch(feed.appendingPathComponent("Alpha.2.0.0.nupkg"))
        try touch(feed.appendingPathComponent("Alpha.2.1.0-beta.1.nupkg"))
        try touch(feed.appendingPathComponent("Beta.1.5.0.nupkg"))

        try write("""
        <configuration>
          <packageSources>
            <clear />
            <add key="local" value="\(feed.path)" />
          </packageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))

        let project = root.appendingPathComponent("App/App.csproj")
        try makeMinimalProject(at: project, references: """
            <PackageReference Include="Alpha" Version="1.5.0" />
            <PackageReference Include="Beta" Version="1.5.0" />
            <PackageReference Include="Gamma" Version="1.0.0" />
        """)
        let projectBefore = try String(contentsOf: project, encoding: .utf8)

        let harness = try await makeHarness(
            workspace: root,
            projects: [NuGetProjectItem(name: "App", path: project.path, frameworks: ["net9.0"])]
        )
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller
        controller.selectedProjectPath = project.path
        controller.loadSourcesOffline()
        controller.loadReferencesOffline(forProjectPath: project.path)

        controller.checkForUpdates()
        #expect(controller.isCheckingUpdates)
        let completed = await waitForWorkspaceToolsCondition(timeout: .seconds(15)) {
            !controller.isCheckingUpdates && controller.updateCheckReport != nil
        }
        #expect(completed, "updateCheckReport: \(String(describing: controller.updateCheckReport))")
        let report = try #require(controller.updateCheckReport)
        #expect(report.projectPath == project.path)
        #expect(report.includePrerelease == false)
        #expect(report.checkedFeedCount == 1)
        #expect(report.confirmedFeedNames == ["local"])
        #expect(!report.isIncomplete)

        let alpha = try #require(report.items.first { $0.packageID == "Alpha" })
        #expect(alpha.status == .updateAvailable)
        #expect(alpha.installedVersion == "1.5.0")
        #expect(alpha.latestVersion == "2.0.0")
        #expect(alpha.sourceKey == "local")
        #expect(!alpha.isPrerelease)

        let beta = try #require(report.items.first { $0.packageID == "Beta" })
        #expect(beta.status == .upToDate)
        #expect(beta.installedVersion == "1.5.0")
        #expect(beta.latestVersion == "1.5.0")

        let gamma = try #require(report.items.first { $0.packageID == "Gamma" })
        #expect(gamma.status == .unknown)
        #expect(gamma.latestVersion == nil)

        #expect(try String(contentsOf: project, encoding: .utf8) == projectBefore)

        // Including prerelease compares 2.1.0-beta.1 above 2.0.0 using NuGet SemVer ordering.
        controller.includePrerelease = true
        controller.checkForUpdates()
        let completedPre = await waitForWorkspaceToolsCondition(timeout: .seconds(15)) {
            !controller.isCheckingUpdates && controller.updateCheckReport?.includePrerelease == true
        }
        #expect(completedPre, "updateCheckReport: \(String(describing: controller.updateCheckReport))")
        let prereleaseReport = try #require(controller.updateCheckReport)
        let alphaPre = try #require(prereleaseReport.items.first { $0.packageID == "Alpha" })
        #expect(alphaPre.status == .updateAvailable)
        #expect(alphaPre.latestVersion == "2.1.0-beta.1")
        #expect(alphaPre.isPrerelease)
        let betaPre = try #require(prereleaseReport.items.first { $0.packageID == "Beta" })
        #expect(betaPre.status == .upToDate)
        #expect(try String(contentsOf: project, encoding: .utf8) == projectBefore)
    }

    // MARK: - #105

    @Test("Update preview returns exact declaration file and line plus shared central sibling projects")
    func updatePreviewSharedCentralAndInline() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("""
        <configuration>
          <packageSources>
            <clear />
            <add key="local" value="file:///Users/dev/packages" />
          </packageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))
        let propsXML = """
        <Project>
          <PropertyGroup>
            <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
          </PropertyGroup>
          <ItemGroup>
            <PackageVersion Include="Newtonsoft.Json" Version="12.0.3" />
          </ItemGroup>
        </Project>
        """
        try write(propsXML, to: root.appendingPathComponent("Directory.Packages.props"))

        let apiProject = root.appendingPathComponent("src/Api/Api.csproj")
        let apiXML = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Newtonsoft.Json" />
            <PackageReference Include="Serilog" Version="4.2.0" />
          </ItemGroup>
        </Project>
        """
        try write(apiXML, to: apiProject)
        let coreProject = root.appendingPathComponent("src/Core/Core.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Newtonsoft.Json" />
          </ItemGroup>
        </Project>
        """, to: coreProject)

        let projects = [
            NuGetProjectItem(name: "Api", path: apiProject.path, frameworks: ["net9.0"]),
            NuGetProjectItem(name: "Core", path: coreProject.path, frameworks: ["net9.0"]),
        ]
        let harness = try await makeHarness(workspace: root, projects: projects, trusted: false)
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller
        controller.loadReferencesOffline(forProjectPath: apiProject.path)

        #expect(controller.requestUpdate(
            packageID: "Newtonsoft.Json",
            projectPath: apiProject.path,
            targetVersion: "13.0.3",
            sourceKey: "local"
        ))
        let shared = try #require(controller.pendingUpdateConfirmation)
        #expect(shared.packageID == "Newtonsoft.Json")
        #expect(shared.projectPath == apiProject.path)
        #expect(shared.projectName == "Api")
        #expect(shared.currentVersion == "12.0.3")
        #expect(shared.targetVersion == "13.0.3")
        #expect(shared.sourceKey == "local")
        #expect(shared.declarationFilePath == root.appendingPathComponent("Directory.Packages.props").path)
        #expect(shared.declarationFileName == "Directory.Packages.props")
        #expect(shared.declarationLine == 6)
        #expect(shared.isSharedCentral)
        #expect(Set(shared.affectedProjectNames) == ["Api", "Core"])
        controller.cancelUpdateConfirmation()
        #expect(controller.pendingUpdateConfirmation == nil)

        #expect(controller.requestUpdate(
            packageID: "Serilog",
            projectPath: apiProject.path,
            targetVersion: "4.3.0",
            sourceKey: "local"
        ))
        let inline = try #require(controller.pendingUpdateConfirmation)
        #expect(inline.declarationFilePath == apiProject.path)
        #expect(inline.declarationFileName == "Api.csproj")
        #expect(inline.declarationLine == 7)
        #expect(!inline.isSharedCentral)
        #expect(inline.affectedProjectNames == ["Api"])

        // Missing package yields no preview and a controller error.
        #expect(!controller.requestUpdate(
            packageID: "Absent.Package",
            projectPath: apiProject.path,
            targetVersion: "1.0.0",
            sourceKey: "local"
        ))
        #expect(controller.pendingUpdateConfirmation == nil)
        #expect(controller.lastError != nil)
    }

    // MARK: - #106

    @Test("Transitive-only dependencies are rejected from removal while direct references enter the confirmation flow")
    func transitiveRejectionAndDirectRemoveConfirmation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("""
        <configuration>
          <packageSources>
            <clear />
          </packageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))
        let project = root.appendingPathComponent("App/App.csproj")
        let projectXML = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Alpha" Version="1.0.0" />
            <PackageReference Include="Beta" Version="2.0.0" />
          </ItemGroup>
        </Project>
        """
        try write(projectXML, to: project)
        try write("""
        {
          "version": 3,
          "targets": {
            "net9.0": {
              "Alpha/1.0.0": {
                "type": "package",
                "dependencies": { "Hidden.Transitive": "2.0.0" }
              },
              "Hidden.Transitive/2.0.0": { "type": "package" }
            }
          },
          "libraries": {
            "Alpha/1.0.0": { "type": "package" },
            "Hidden.Transitive/2.0.0": { "type": "package" }
          }
        }
        """, to: root.appendingPathComponent("App/obj/project.assets.json"))

        let harness = try await makeHarness(
            workspace: root,
            projects: [NuGetProjectItem(name: "App", path: project.path, frameworks: ["net9.0"])],
            trusted: false
        )
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller
        let report = try #require(controller.loadReferencesOffline(forProjectPath: project.path))
        #expect(report.directReferences.map(\.packageID) == ["Alpha", "Beta"])
        #expect(report.transitiveDependencies.map(\.packageID) == ["Hidden.Transitive"])

        // Transitive-only dependency is never offered as a direct removal.
        #expect(!controller.requestRemove(packageID: "Hidden.Transitive", projectPath: project.path))
        #expect(controller.pendingRemoveConfirmation == nil)
        #expect(controller.lastError?.contains("transitive dependency") == true)
        #expect(controller.selectedTransitivePackageID == "Hidden.Transitive")
        #expect(controller.activeRemoveOperation == nil)
        #expect(try String(contentsOf: project, encoding: .utf8) == projectXML)

        // Direct reference shows exact confirmation metadata and cancel touches nothing.
        #expect(controller.requestRemove(packageID: "Beta", projectPath: project.path))
        let confirmation = try #require(controller.pendingRemoveConfirmation)
        #expect(confirmation.packageID == "Beta")
        #expect(confirmation.projectPath == project.path)
        #expect(confirmation.projectName == "App")
        #expect(confirmation.declaredVersion == "2.0.0")
        #expect(confirmation.declarationFileName == "App.csproj")
        #expect(!confirmation.isCentrallyManaged)
        #expect(confirmation.otherProjectsUnaffected)
        #expect(controller.activeRemoveOperation == nil)
        controller.cancelRemoveConfirmation()
        #expect(controller.pendingRemoveConfirmation == nil)
        #expect(controller.activeRemoveOperation == nil)
        #expect(try String(contentsOf: project, encoding: .utf8) == projectXML)
    }

    // MARK: - Workbench shell integration

    private func makeWorkbenchWorkspace() throws -> (
        root: URL,
        solution: URL,
        appProject: URL,
        coreProject: URL,
        feed: URL
    ) {
        let root = try makeRoot()
        let feed = root.appendingPathComponent("feed", isDirectory: true)
        try touch(feed.appendingPathComponent("Alpha.1.0.0.nupkg"))
        try write("""
        <configuration>
          <packageSources>
            <clear />
            <add key="local" value="\(feed.path)" />
          </packageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))
        let solution = root.appendingPathComponent("Harbor.sln")
        try write("""
        Microsoft Visual Studio Solution File, Format Version 12.00
        Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.App", "Harbor.App/Harbor.App.csproj", "{11111111-1111-1111-1111-111111111111}"
        EndProject
        Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.Core", "Harbor.Core/Harbor.Core.csproj", "{22222222-2222-2222-2222-222222222222}"
        EndProject
        Global
        EndGlobal
        """, to: solution)
        let appProject = root.appendingPathComponent("Harbor.App/Harbor.App.csproj")
        try makeMinimalProject(at: appProject, references: """
            <PackageReference Include="Alpha" Version="1.0.0" />
        """)
        let coreProject = root.appendingPathComponent("Harbor.Core/Harbor.Core.csproj")
        try makeMinimalProject(at: coreProject)
        return (root, solution, appProject, coreProject, feed)
    }

    @Test("NuGet Manager tab activates offline sources and references, renders in the shell, preserves docs, and closes cleanly")
    func workbenchNuGetManagerTabAndTeardown() async throws {
        let workspace = try makeWorkbenchWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }

        let viewModel = SampleHarborWorkspace.makeViewModel(for: .debug)
        let openIDsBefore = viewModel.openDocumentIds
        let activeBefore = viewModel.activeDocumentId
        let documentsBefore = viewModel.documents
        viewModel.configureWorkspaceTools(
            path: workspace.root.path,
            selectedPath: workspace.solution.path,
            storageDir: workspace.root.appendingPathComponent("storage", isDirectory: true).path,
            provider: LiveWorkspaceToolsProvider(),
            workspaceName: "Harbor",
            autoRestoreOnOpen: false
        )
        defer { viewModel.closeWorkspaceTools() }
        await viewModel.waitForBuildRunTargets()

        let nuGet = try #require(viewModel.nuGet)
        #expect(viewModel.buildRun != nil)
        #expect(nuGet.workspacePath == workspace.root.path)
        #expect(nuGet.sourcesReport == nil)
        #expect(nuGet.projects.map(\.name).sorted() == ["Harbor.App", "Harbor.Core"])
        #expect(nuGet.referencesByProjectPath.isEmpty)

        // Selecting the NuGet Manager tab runs strictly offline source and reference loads.
        viewModel.selectedLeftRailTab = .nuGetManager
        #expect(viewModel.selectedLeftRailTab == .nuGetManager)
        #expect(viewModel.isSidebarVisible)
        #expect(nuGet.sourcesReport?.sources.contains { $0.key == "local" && $0.status == .enabled } == true)
        #expect(nuGet.selectedSourceKey == "local")
        #expect(nuGet.referencesByProjectPath.count == 2)
        #expect(nuGet.referencesByProjectPath[workspace.appProject.path]?.directReferences.map(\.packageID) == ["Alpha"])
        #expect(nuGet.referencesByProjectPath[workspace.coreProject.path]?.directReferences.isEmpty == true)
        #expect(nuGet.activeSearchRequestID == nil)
        #expect(!nuGet.isCheckingUpdates)

        // WorkbenchView renders NuGet Manager across the full central canvas without a redundant left sidebar.
        let nugetElements = AccessibilityAuditHelper.audit(
            WorkbenchView(viewModel: viewModel),
            size: CGSize(width: 1440, height: 900)
        )
        let nugetId = Set(nugetElements.compactMap(\.identifier))
        #expect(!nugetId.contains("nuget.sidebar"))
        #expect(nugetId.contains("nuget.manager"))
        #expect(!nugetId.contains("workbench.tab.\(activeBefore ?? "")"))

        // Switching back to Explorer restores open documents and editor chrome without loss.
        viewModel.selectedLeftRailTab = .explorer
        #expect(viewModel.openDocumentIds == openIDsBefore)
        #expect(viewModel.activeDocumentId == activeBefore)
        #expect(viewModel.documents == documentsBefore)
        let explorerElements = AccessibilityAuditHelper.audit(
            WorkbenchView(viewModel: viewModel),
            size: CGSize(width: 1440, height: 900)
        )
        let explorerIDs = Set(explorerElements.compactMap(\.identifier))
        #expect(!explorerIDs.contains("nuget.sidebar"))
        #expect(!explorerIDs.contains("nuget.manager"))
        if let activeBefore {
            #expect(explorerIDs.contains("workbench.tab.\(activeBefore)"))
        }

        // Closing the workspace tears down the NuGet controller subscription and state.
        viewModel.closeWorkspaceTools()
        #expect(viewModel.nuGet == nil)
        #expect(viewModel.buildRun == nil)
        #expect(nuGet.loadSourcesOffline() == nil)
    }

    // MARK: - Offline local-cache metadata

    @Test("Offline local-cache nuspec metadata, README, icon, dependencies, and transitive metadata bridge through UniFFI")
    func offlineLocalCacheMetadataOverUniFFI() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let feed = root.appendingPathComponent("feed", isDirectory: true)
        try FileManager.default.createDirectory(at: feed, withIntermediateDirectories: true)
        try write("""
        <configuration>
          <packageSources>
            <clear />
            <add key="local" value="\(feed.path)" />
          </packageSources>
        </configuration>
        """, to: root.appendingPathComponent("NuGet.Config"))

        let global = root.appendingPathComponent("global-packages", isDirectory: true)
        let directDir = global.appendingPathComponent("mink.live.cache.meta/1.2.3", isDirectory: true)
        try write("""
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd">
          <metadata>
            <id>Mink.Live.Cache.Meta</id>
            <version>1.2.3</version>
            <authors>Mink Team</authors>
            <owners>Mink Inc</owners>
            <description>Offline local-cache description</description>
            <license type="expression">Apache-2.0</license>
            <licenseUrl>https://example.test/license</licenseUrl>
            <projectUrl>https://example.test/project</projectUrl>
            <repository type="git" url="https://example.test/repo" />
            <icon>icon.png</icon>
            <readme>README.md</readme>
            <tags>offline cache metadata</tags>
            <dependencies>
              <group targetFramework="net9.0">
                <dependency id="Mink.Live.Cache.Transitive" version="[1.0.0, 2.0.0)" />
              </group>
            </dependencies>
          </metadata>
        </package>
        """, to: directDir.appendingPathComponent("mink.live.cache.meta.nuspec"))
        try write("icon-bytes", to: directDir.appendingPathComponent("icon.png"))
        try write("# Offline Readme\nLocal cache content", to: directDir.appendingPathComponent("README.md"))
        let transitiveDir = global.appendingPathComponent("mink.live.cache.transitive/1.0.0", isDirectory: true)
        try write("""
        <package><metadata>
          <id>Mink.Live.Cache.Transitive</id><version>1.0.0</version>
          <authors>Transitive Team</authors>
          <description>Transitive offline metadata</description>
        </metadata></package>
        """, to: transitiveDir.appendingPathComponent("mink.live.cache.transitive.nuspec"))
        let extraDir = global.appendingPathComponent("mink.live.cache.extra/2.0.0", isDirectory: true)
        try write("""
        <package><metadata>
          <id>Mink.Live.Cache.Extra</id><version>2.0.0</version>
          <authors>Extra Author</authors>
          <description>Extra package details</description>
          <readme>README.md</readme>
        </metadata></package>
        """, to: extraDir.appendingPathComponent("mink.live.cache.extra.nuspec"))
        try write("Extra README content", to: extraDir.appendingPathComponent("README.md"))

        let previous = getenv("NUGET_PACKAGES").map { String(cString: $0) }
        setenv("NUGET_PACKAGES", global.path, 1)
        defer {
            if let previous {
                setenv("NUGET_PACKAGES", previous, 1)
            } else {
                unsetenv("NUGET_PACKAGES")
            }
        }

        let project = root.appendingPathComponent("App/App.csproj")
        try makeMinimalProject(at: project, references: """
            <PackageReference Include="Mink.Live.Cache.Meta" Version="1.2.3" />
        """)
        try write("""
        {
          "version": 3,
          "targets": {
            "net9.0": {
              "Mink.Live.Cache.Meta/1.2.3": {
                "type": "package",
                "dependencies": { "Mink.Live.Cache.Transitive": "1.0.0" }
              },
              "Mink.Live.Cache.Transitive/1.0.0": { "type": "package" }
            }
          },
          "libraries": {
            "Mink.Live.Cache.Meta/1.2.3": { "type": "package" },
            "Mink.Live.Cache.Transitive/1.0.0": { "type": "package" }
          }
        }
        """, to: root.appendingPathComponent("App/obj/project.assets.json"))

        let harness = try await makeHarness(
            workspace: root,
            projects: [NuGetProjectItem(name: "App", path: project.path, frameworks: ["net9.0"])],
            trusted: true
        )
        defer { harness.controller.close(); harness.tools.close() }
        let controller = harness.controller

        let report = try #require(controller.loadReferencesOffline(forProjectPath: project.path))
        let direct = try #require(report.directReferences.first { $0.packageID == "Mink.Live.Cache.Meta" })
        #expect(direct.authors == "Mink Team")
        let metadata = try #require(direct.metadata)
        #expect(metadata.authors == "Mink Team")
        #expect(metadata.owners == "Mink Inc")
        #expect(metadata.description == "Offline local-cache description")
        #expect(metadata.licenseExpression == "Apache-2.0")
        #expect(metadata.licenseURL == "https://example.test/license")
        #expect(metadata.projectURL == "https://example.test/project")
        #expect(metadata.repositoryURL == "https://example.test/repo")
        #expect(metadata.tags == ["offline", "cache", "metadata"])
        #expect(metadata.published == nil)
        #expect(metadata.iconPath == global.appendingPathComponent("mink.live.cache.meta/1.2.3/icon.png").path)
        #expect(metadata.readmeContent == "# Offline Readme\nLocal cache content")
        #expect(metadata.dependencyGroups.count == 1)
        #expect(metadata.dependencyGroups.first?.targetFramework == "net9.0")
        #expect(metadata.dependencyGroups.first?.dependencies == [
            NuGetPackageDependency(
                packageID: "Mink.Live.Cache.Transitive",
                versionRange: "[1.0.0, 2.0.0)"
            ),
        ])

        let transitive = try #require(
            report.transitiveDependencies.first { $0.packageID == "Mink.Live.Cache.Transitive" }
        )
        #expect(transitive.authors == "Transitive Team")
        let transitiveMetadata = try #require(transitive.metadata)
        #expect(transitiveMetadata.description == "Transitive offline metadata")

        #expect(controller.resolvedMetadata(forPackageID: "mink.live.cache.meta", version: "1.2.3") == metadata)
        #expect(controller.resolvedMetadata(forPackageID: "Mink.Live.Cache.Transitive", version: nil) == transitiveMetadata)

        controller.loadPackageDetailsIfNeeded(packageID: "Mink.Live.Cache.Meta", version: "1.2.3", sourceKey: nil)
        #expect(controller.packageDetailsByKey["mink.live.cache.meta@1.2.3"] == metadata)
        #expect(controller.activeDetailsRequestID == nil)
        #expect(controller.loadingDetailsKey == nil)

        // On-demand details for another cached package flow through UniFFI events even with a local feed.
        controller.loadSourcesOffline()
        #expect(controller.selectedSourceKey == "local")
        controller.loadPackageDetailsIfNeeded(
            packageID: "Mink.Live.Cache.Extra",
            version: "2.0.0",
            sourceKey: "local"
        )
        #expect(controller.activeDetailsRequestID != nil)
        #expect(controller.loadingDetailsKey == "mink.live.cache.extra@2.0.0")
        let extraArrived = await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeDetailsRequestID == nil
                && controller.packageDetailsByKey["mink.live.cache.extra@2.0.0"] != nil
        }
        #expect(extraArrived)
        let extra = try #require(controller.packageDetailsByKey["mink.live.cache.extra@2.0.0"])
        #expect(extra.authors == "Extra Author")
        #expect(extra.description == "Extra package details")
        #expect(extra.readmeContent == "Extra README content")
        #expect(controller.resolvedMetadata(forPackageID: "Mink.Live.Cache.Extra", version: "2.0.0") == extra)
    }

}
