import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing
import UniformTypeIdentifiers

// MARK: - Fixtures

private let nugetTestWorkspace = "/work/Harbor"
private let nugetApiPath = "/work/Harbor/src/Harbor.Api/Harbor.Api.csproj"
private let nugetCorePath = "/work/Harbor/src/Harbor.Core/Harbor.Core.csproj"
private let nugetDataPath = "/work/Harbor/src/Harbor.Data/Harbor.Data.csproj"
private let nugetTestsPath = "/work/Harbor/tests/Harbor.Tests/Harbor.Tests.csproj"

private func nugetSampleProjects() -> [NuGetProjectItem] {
    [
        NuGetProjectItem(name: "Harbor.Api", path: nugetApiPath, frameworks: ["net9.0"]),
        NuGetProjectItem(name: "Harbor.Core", path: nugetCorePath, frameworks: ["net9.0"]),
        NuGetProjectItem(name: "Harbor.Data", path: nugetDataPath, frameworks: ["net9.0"]),
        NuGetProjectItem(name: "Harbor.Tests", path: nugetTestsPath, frameworks: ["net9.0"]),
    ]
}

private func nugetSampleSources() -> NuGetSourcesReport {
    NuGetSourcesReport(
        workspacePath: nugetTestWorkspace,
        sources: [
            NuGetPackageSource(
                key: "nuget.org",
                displayURL: "https://api.nuget.org/v3/index.json",
                isLocal: false,
                priority: 1,
                status: .enabled,
                scope: .user,
                configFileLabel: "User NuGet.config",
                configFilePath: "/Users/dev/.nuget/NuGet/NuGet.Config",
                line: 4,
                hasCredentials: false,
                statusDetail: "Primary source · credentials not required"
            ),
            NuGetPackageSource(
                key: "contoso-private",
                displayURL: "https://user:supersecret@pkgs.contoso.com/nuget/v3/index.json",
                isLocal: false,
                priority: 2,
                status: .enabled,
                scope: .workspace,
                configFileLabel: "Workspace NuGet.config",
                configFilePath: "/work/Harbor/NuGet.config",
                line: 6,
                hasCredentials: true,
                statusDetail: "Credentials configured · stripped from display"
            ),
            NuGetPackageSource(
                key: "local-feed",
                displayURL: "file:///Users/dev/.nuget/local-packages",
                isLocal: true,
                priority: 3,
                status: .disabled,
                scope: .workspace,
                configFileLabel: "Workspace NuGet.config",
                configFilePath: "/work/Harbor/NuGet.config",
                line: 9,
                hasCredentials: false,
                statusDetail: "Disabled in config · skipped for resolution"
            ),
            NuGetPackageSource(
                key: "legacy-feed",
                displayURL: "https://legacy.contoso.com/nuget/v2",
                isLocal: false,
                priority: nil,
                status: .cleared,
                scope: .user,
                configFileLabel: "User NuGet.config",
                configFilePath: "/Users/dev/.nuget/NuGet/NuGet.Config",
                line: 8,
                hasCredentials: false,
                statusDetail: "Removed by <clear /> in workspace NuGet.config"
            ),
            NuGetPackageSource(
                key: "contoso-nightly",
                displayURL: "https://pkgs.contoso.com/nuget/nightly/index.json",
                isLocal: false,
                priority: nil,
                status: .overridden,
                scope: .user,
                configFileLabel: "User NuGet.config",
                configFilePath: "/Users/dev/.nuget/NuGet/NuGet.Config",
                line: 10,
                hasCredentials: false,
                statusDetail: "Overridden by workspace source with the same key"
            ),
        ],
        malformedEntries: [
            NuGetMalformedSource(
                entryName: "internal-mirror",
                reason: "Missing required id attribute in <add> at Workspace NuGet.config · line 14. Token https://pat:secret123@nuget.internal.example/v3/index.json was ignored.",
                sanitizedAddress: "https://pat:secret123@nuget.internal.example/v3/index.json",
                configFileLabel: "Workspace NuGet.config",
                configFilePath: "/work/Harbor/NuGet.config",
                line: 14
            ),
        ],
        configFiles: [
            NuGetConfigFileRecord(
                path: "/Users/dev/.nuget/NuGet/NuGet.Config",
                displayName: "User NuGet.config",
                scope: .user,
                summary: "Priority 1–2"
            ),
            NuGetConfigFileRecord(
                path: "/work/Harbor/NuGet.config",
                displayName: "Workspace NuGet.config",
                scope: .workspace,
                summary: "Priority 1–3, overrides and malformed entry"
            ),
        ]
    )
}

private func nugetSampleApiReferences(includeSerilogDirect: Bool = true) -> NuGetProjectReferencesReport {
    var direct: [NuGetDirectPackageReference] = []
    if includeSerilogDirect {
        direct.append(
            NuGetDirectPackageReference(
                id: "\(nugetApiPath)::Serilog",
                packageID: "Serilog",
                authors: "Serilog Contributors",
                declaredVersion: "4.2.0",
                resolvedVersion: "4.2.0",
                provenance: .inline,
                provenanceDetail: "Declared inline",
                declaredFilePath: nugetApiPath,
                declaredFileName: "Harbor.Api.csproj",
                declaredLine: 18,
                isCentrallyManaged: false,
                sharedProjectNames: ["Harbor.Api"],
                isEditableDirect: true
            )
        )
    }
    direct.append(contentsOf: [
        NuGetDirectPackageReference(
            id: "\(nugetApiPath)::Microsoft.EntityFrameworkCore",
            packageID: "Microsoft.EntityFrameworkCore",
            authors: "Microsoft",
            declaredVersion: "9.0.3",
            resolvedVersion: "9.0.3",
            provenance: .centralInherited,
            provenanceDetail: "Shared central version",
            declaredFilePath: "/work/Harbor/Directory.Packages.props",
            declaredFileName: "Directory.Packages.props",
            declaredLine: 12,
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Data"],
            isEditableDirect: true
        ),
        NuGetDirectPackageReference(
            id: "\(nugetApiPath)::Dapper",
            packageID: "Dapper",
            authors: "DapperLib",
            declaredVersion: "2.1.66",
            resolvedVersion: "2.1.66",
            provenance: .centralOverride,
            provenanceDetail: "Central version overridden in project",
            declaredFilePath: nugetApiPath,
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 20,
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api"],
            isEditableDirect: true
        ),
        NuGetDirectPackageReference(
            id: "\(nugetApiPath)::FluentValidation",
            packageID: "FluentValidation",
            authors: "JeremySkinner",
            declaredVersion: "11.11.0",
            resolvedVersion: "11.11.0",
            provenance: .conditional,
            provenanceDetail: "Condition active for net9.0",
            declaredFilePath: nugetApiPath,
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 22,
            condition: "'$(TargetFramework)' == 'net9.0'",
            isConditionActive: true,
            isCentrallyManaged: false,
            sharedProjectNames: ["Harbor.Api"],
            isEditableDirect: true
        ),
        NuGetDirectPackageReference(
            id: "\(nugetApiPath)::Moq",
            packageID: "Moq",
            authors: "moq",
            declaredVersion: nil,
            resolvedVersion: nil,
            provenance: .unresolved,
            provenanceDetail: "No Version attribute · no central entry",
            declaredFilePath: nugetApiPath,
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 26,
            isCentrallyManaged: false,
            sharedProjectNames: ["Harbor.Api"],
            isEditableDirect: true
        ),
        NuGetDirectPackageReference(
            id: "\(nugetApiPath)::Serilog.Sinks.Console",
            packageID: "Serilog.Sinks.Console",
            authors: "Serilog Contributors",
            declaredVersion: "6.0.0",
            resolvedVersion: "6.0.0",
            provenance: .inline,
            provenanceDetail: "Declared inline",
            declaredFilePath: nugetApiPath,
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 29,
            isCentrallyManaged: false,
            sharedProjectNames: ["Harbor.Api"],
            isEditableDirect: true
        ),
    ])

    let transitive: [NuGetTransitiveDependency] = [
        NuGetTransitiveDependency(
            id: "\(nugetApiPath)::Serilog",
            packageID: "Serilog",
            authors: "Serilog Contributors",
            resolvedVersion: "4.2.0",
            requiredBy: "Serilog.Sinks.Console",
            requiredByDetail: "From Harbor.Data project reference",
            resolutionChain: ["Harbor.Api", "Harbor.Data", "Serilog.Sinks.Console 6.0.0", "Serilog 4.2.0"]
        ),
    ]

    return NuGetProjectReferencesReport(
        projectPath: nugetApiPath,
        projectName: "Harbor.Api",
        targetFrameworks: ["net9.0"],
        managesVersionsCentrally: true,
        centralPackagesFile: "/work/Harbor/Directory.Packages.props",
        directReferences: direct,
        transitiveDependencies: includeSerilogDirect ? [] : transitive,
        error: nil
    )
}

private func nugetSampleDataReferences() -> NuGetProjectReferencesReport {
    NuGetProjectReferencesReport(
        projectPath: nugetDataPath,
        projectName: "Harbor.Data",
        targetFrameworks: ["net9.0"],
        managesVersionsCentrally: true,
        centralPackagesFile: "/work/Harbor/Directory.Packages.props",
        directReferences: [
            NuGetDirectPackageReference(
                id: "\(nugetDataPath)::Serilog",
                packageID: "Serilog",
                authors: "Serilog Contributors",
                declaredVersion: "4.1.0",
                resolvedVersion: "4.1.0",
                provenance: .inline,
                provenanceDetail: "Declared inline",
                declaredFilePath: nugetDataPath,
                declaredFileName: "Harbor.Data.csproj",
                declaredLine: 14,
                isCentrallyManaged: false,
                sharedProjectNames: ["Harbor.Data"],
                isEditableDirect: true
            ),
        ],
        transitiveDependencies: [],
        error: nil
    )
}

private func nugetSampleEmptyReferences() -> NuGetProjectReferencesReport {
    NuGetProjectReferencesReport(
        projectPath: nugetTestsPath,
        projectName: "Harbor.Tests",
        targetFrameworks: ["net9.0"],
        managesVersionsCentrally: false,
        centralPackagesFile: nil,
        directReferences: [],
        transitiveDependencies: [],
        error: nil
    )
}

private func nugetSampleSearchPackages(sourceKey: String = "nuget.org") -> [NuGetSearchPackage] {
    [
        NuGetSearchPackage(
            packageID: "Serilog",
            authors: "Serilog Contributors",
            description: "Structured logging for .NET applications. Capture events with named properties and send them to the console, files, or a logging service.",
            latestVersion: "4.3.0",
            availableVersions: ["4.3.0", "4.2.0", "4.0.2", "3.1.1"],
            sourceKey: sourceKey,
            projectURL: "https://serilog.net",
            licenseExpression: "Apache-2.0",
            repositoryURL: "https://github.com/serilog/serilog",
            totalDownloads: 120_000_000
        ),
        NuGetSearchPackage(
            packageID: "Newtonsoft.Json",
            authors: "James Newton-King",
            description: "Json.NET is a popular high-performance JSON framework for .NET.",
            latestVersion: "13.0.3",
            availableVersions: ["13.0.3", "13.0.2", "12.0.3"],
            sourceKey: sourceKey,
            projectURL: "https://www.newtonsoft.com/json",
            licenseExpression: "MIT",
            totalDownloads: 4_500_000_000
        ),
    ]
}

private func nugetSampleUpdateReport(incomplete: Bool = false) -> NuGetUpdateCheckReport {
    NuGetUpdateCheckReport(
        projectPath: nugetApiPath,
        includePrerelease: true,
        checkedFeedCount: 3,
        confirmedFeedNames: incomplete ? ["nuget.org", "local-feed"] : ["nuget.org", "contoso-private", "local-feed"],
        items: [
            NuGetPackageUpdateItem(
                packageID: "Serilog",
                authors: "Serilog Contributors",
                projectPath: nugetApiPath,
                projectName: "Harbor.Api",
                installedVersion: "4.2.0",
                latestVersion: "4.3.0",
                status: .updateAvailable,
                statusDetail: "Newer by NuGet SemVer",
                sourceKey: "nuget.org"
            ),
            NuGetPackageUpdateItem(
                packageID: "Microsoft.EntityFrameworkCore",
                authors: "Microsoft",
                projectPath: nugetApiPath,
                projectName: "Harbor.Api",
                installedVersion: "9.0.3",
                latestVersion: "9.0.4",
                status: .updateAvailable,
                statusDetail: "Newer patch version",
                sourceKey: "nuget.org"
            ),
            NuGetPackageUpdateItem(
                packageID: "Dapper",
                authors: "DapperLib",
                projectPath: nugetApiPath,
                projectName: "Harbor.Api",
                installedVersion: "2.1.66",
                latestVersion: "2.1.66",
                status: .upToDate,
                statusDetail: "Current — no newer version",
                sourceKey: "nuget.org"
            ),
            NuGetPackageUpdateItem(
                packageID: "Npgsql",
                authors: "npgsql",
                projectPath: nugetApiPath,
                projectName: "Harbor.Api",
                installedVersion: "9.0.3",
                latestVersion: nil,
                status: .unknown,
                statusDetail: incomplete
                    ? "contoso-private failed · not Up to date"
                    : "Feed metadata unavailable",
                sourceKey: "contoso-private"
            ),
        ],
        failedFeeds: incomplete
            ? [
                NuGetFeedCheckFailure(
                    sourceKey: "contoso-private",
                    sanitizedURL: "https://user:secret@pkgs.contoso.com/nuget/v3/index.json",
                    message: "401 Unauthorized from https://user:secret@pkgs.contoso.com/nuget/v3/index.json"
                ),
            ]
            : []
    )
}

// MARK: - Audit & interaction helpers

@MainActor
private func nugetAudit<V: View>(
    _ view: V,
    size: CGSize,
    appearance: NSAppearance.Name = .aqua
) -> [AccessibleElementSnapshot] {
    AccessibilityAuditHelper.drainMainRunLoopStop()
    defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
    return AccessibilityAuditHelper.audit(view, size: size, appearance: appearance)
}

private func nugetJoinedText(_ elements: [AccessibleElementSnapshot]) -> String {
    elements
        .flatMap { [$0.value, $0.label, $0.title].compactMap { $0 } }
        .joined(separator: "\n")
}

private func nugetIdentifiers(_ elements: [AccessibleElementSnapshot]) -> Set<String> {
    Set(elements.compactMap(\.identifier))
}

@MainActor
private func nugetFindRawElement(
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
           let match = nugetFindRawElement(in: object, identifier: identifier, visited: &visited) {
            return match
        }
    }
    return nil
}

@MainActor
@discardableResult
private func nugetPress(_ identifier: String, in helper: AccessibilityAuditHelper) -> Bool {
    var visited = Set<ObjectIdentifier>()
    guard let raw = nugetFindRawElement(in: helper.hostingView, identifier: identifier, visited: &visited)
    else { return false }
    let selector = NSSelectorFromString("accessibilityPerformPress")
    guard raw.responds(to: selector) else { return false }
    _ = raw.perform(selector)
    AccessibilityAuditHelper.drainMainRunLoopStop()
    helper.hostingView.layoutSubtreeIfNeeded()
    return true
}

@MainActor
private func nugetWithHost<V: View>(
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
private func nugetAssertDistinctAppearances<V: View>(_ view: V, size: CGSize) throws {
    let harness = VisualSnapshotHarness()
    let light = try harness.renderView(view, size: size, appearance: .aqua)
    let dark = try harness.renderView(view, size: size, appearance: .darkAqua)
    let lightData = try #require(light.dataProvider?.data) as Data
    let darkData = try #require(dark.dataProvider?.data) as Data
    #expect(lightData != darkData)
}

@MainActor
private func nugetMakeController(
    includeSerilogDirect: Bool = true,
    workspaceTools: WorkspaceToolsController? = nil
) -> (NuGetController, FakeNuGetBackend) {
    let backend = FakeNuGetBackend(
        sourcesReport: nugetSampleSources(),
        referencesByProjectPath: [
            nugetApiPath: nugetSampleApiReferences(includeSerilogDirect: includeSerilogDirect),
            nugetDataPath: nugetSampleDataReferences(),
            nugetTestsPath: nugetSampleEmptyReferences(),
        ]
    )
    let controller = NuGetController(
        workspacePath: nugetTestWorkspace,
        backend: backend,
        workspaceTools: workspaceTools,
        projects: nugetSampleProjects()
    )
    controller.loadSourcesOffline()
    controller.loadReferencesOffline(forProjectPath: nugetApiPath)
    controller.loadReferencesOffline(forProjectPath: nugetDataPath)
    controller.loadReferencesOffline(forProjectPath: nugetTestsPath)
    controller.selectedProjectPath = nugetApiPath
    return (controller, backend)
}

// MARK: - Tests

@Suite("NuGet SwiftUI views (#100–#106)")
@MainActor
struct NuGetViewsTests {

    // MARK: Responsive Sidebar

    @Test("Sidebar renders sections, badges, projects, sources with disabled/malformed indicators, and settings footer in Dark & Light at flexible widths")
    func sidebarDarkAndLightAndInteractions() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed

        // Populate updates report so Updates badge appears.
        controller.checkForUpdates()
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport())
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport != nil })

        let size = CGSize(width: 220, height: 820)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSidebarView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sidebar"))
            #expect(ids.contains("nuget.sidebar.section.browse"))
            #expect(ids.contains("nuget.sidebar.section.installed"))
            #expect(ids.contains("nuget.sidebar.section.updates"))
            #expect(ids.contains("nuget.sidebar.section.consolidate"))
            #expect(ids.contains("nuget.sidebar.project.all"))
            #expect(ids.contains("nuget.sidebar.project.Harbor.Api"))
            #expect(ids.contains("nuget.sidebar.project.Harbor.Tests"))
            #expect(ids.contains("nuget.sidebar.source.nuget.org"))
            #expect(ids.contains("nuget.sidebar.source.local-feed"))
            #expect(ids.contains("nuget.sidebar.settings"))
            #expect(text.contains("NuGet Manager"))
            #expect(text.contains("Packages"))
            #expect(text.contains("Projects"))
            #expect(text.contains("Package Sources"))
            #expect(text.contains("All Projects"))
            #expect(text.contains("off"))
            #expect(text.contains("NuGet Settings…"))
        }
        try nugetAssertDistinctAppearances(NuGetSidebarView(controller: controller), size: size)

        nugetWithHost(NuGetSidebarView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sidebar.section.updates", in: helper))
            #expect(controller.selectedSection == .updates)

            #expect(nugetPress("nuget.sidebar.project.Harbor.Tests", in: helper))
            #expect(controller.selectedProjectPath == nugetTestsPath)

            #expect(nugetPress("nuget.sidebar.project.all", in: helper))
            #expect(controller.selectedProjectPath == nil)

            #expect(nugetPress("nuget.sidebar.settings", in: helper))
            #expect(controller.selectedSection == .sources)
        }
    }

    // MARK: Unified Visual Studio Top Chrome in NuGetManagerView

    @Test("NuGetManagerView renders Visual Studio top chrome (tabs, project scope, source selector, gear, search bar) without boilerplate banners in Dark & Light")
    func managerUnifiedVisualStudioChromeDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed

        var restoreTriggered = false
        let size = CGSize(width: 1120, height: 820)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let view = NuGetManagerView(
                controller: controller,
                onRestorePackages: { restoreTriggered = true }
            )
            let elements = nugetAudit(view, size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)

            #expect(ids.contains("nuget.manager"))
            #expect(ids.contains("nuget.tab.browse"))
            #expect(ids.contains("nuget.tab.installed"))
            #expect(ids.contains("nuget.tab.updates"))
            #expect(ids.contains("nuget.tab.consolidate"))
            #expect(ids.contains("nuget.header.projectSelector"))
            #expect(ids.contains("nuget.header.sourceSelector"))
            #expect(ids.contains("nuget.header.sourcesGear"))
            #expect(ids.contains("nuget.searchField"))
            #expect(ids.contains("nuget.header.includePrerelease"))
            #expect(ids.contains("nuget.installed.restore"))
            #expect(ids.contains("nuget.installed.refresh"))

            // Boilerplate lecture banners must be eliminated
            #expect(!text.contains("Offline project inspection ·"))
            #expect(!text.contains("Search is scoped to nuget.org only"))
            #expect(!text.contains("States are separate: Unknown is not treated as current"))
        }
        try nugetAssertDistinctAppearances(NuGetManagerView(controller: controller), size: size)

        // Pressing tabs, restore, and gear toggles sections cleanly
        nugetWithHost(
            NuGetManagerView(controller: controller, onRestorePackages: { restoreTriggered = true }),
            size: size
        ) { helper, _ in
            #expect(nugetPress("nuget.installed.restore", in: helper))
            #expect(restoreTriggered)

            #expect(nugetPress("nuget.tab.updates", in: helper))
            #expect(controller.selectedSection == .updates)

            #expect(nugetPress("nuget.tab.consolidate", in: helper))
            #expect(controller.selectedSection == .consolidate)

            #expect(nugetPress("nuget.header.sourcesGear", in: helper))
            #expect(controller.selectedSection == .sources)

            // Pressing gear again returns from sources to prior tab
            #expect(nugetPress("nuget.header.sourcesGear", in: helper))
            #expect(controller.selectedSection == .consolidate)
        }
    }

    // MARK: #100 Package sources

    @Test("Sources view renders compact table in priority order, sanitized URLs, malformed warning with valid alternatives, and Done/Refresh in Dark & Light")
    func sourcesViewDarkAndLight() throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .sources

        let size = CGSize(width: 1096, height: 860)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSourcesView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sources"))
            #expect(ids.contains("nuget.sources.refresh"))
            #expect(ids.contains("nuget.sources.done"))
            #expect(ids.contains("nuget.sources.row.nuget.org"))
            #expect(ids.contains("nuget.sources.row.contoso-private"))
            #expect(ids.contains("nuget.sources.row.local-feed"))
            #expect(ids.contains("nuget.sources.row.legacy-feed"))
            #expect(ids.contains("nuget.sources.row.contoso-nightly"))
            #expect(ids.contains("nuget.sources.malformed.internal-mirror"))
            #expect(ids.contains("nuget.sources.alternatives"))
            #expect(ids.contains("nuget.sources.configFiles"))

            #expect(text.contains("Package Sources"))
            #expect(text.contains("Enabled"))
            #expect(text.contains("Disabled"))
            #expect(text.contains("Cleared"))
            #expect(text.contains("Overridden"))
            #expect(text.contains("Malformed"))
            #expect(text.contains("internal-mirror"))
            #expect(text.contains("Valid alternatives"))
            #expect(text.contains("Credentials stripped"))
            #expect(!text.contains("supersecret"))
            #expect(!text.contains("secret123"))
        }
        try nugetAssertDistinctAppearances(NuGetSourcesView(controller: controller), size: size)

        let beforeCalls = backend.listSourcesCalls
        nugetWithHost(NuGetSourcesView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sources.refresh", in: helper))
            #expect(nugetPress("nuget.sources.done", in: helper))
        }
        #expect(backend.listSourcesCalls == beforeCalls + 1)
        #expect(controller.selectedSection == .installed)
    }

    // MARK: #101 Installed (Single-project & Solution-level & Empty)

    @Test("Installed single-project view shows split list, non-standard provenance pills, version dropdown, Uninstall, and declaration link in Dark & Light")
    func installedSingleProjectViewDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed

        var openedFile: String?
        let size = CGSize(width: 1096, height: 840)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let view = NuGetInstalledView(
                controller: controller,
                onOpenFile: { openedFile = $0 }
            )
            let elements = nugetAudit(view, size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.installed"))
            #expect(ids.contains("nuget.installed.direct.Serilog"))
            #expect(ids.contains("nuget.installed.direct.Microsoft.EntityFrameworkCore"))
            #expect(ids.contains("nuget.installed.direct.Dapper"))
            #expect(ids.contains("nuget.installed.direct.FluentValidation"))
            #expect(ids.contains("nuget.installed.direct.Moq"))
            #expect(ids.contains("nuget.installed.detail.direct"))
            #expect(ids.contains("nuget.detail.versionPicker"))
            #expect(ids.contains("nuget.installed.detail.removeDirect"))
            #expect(ids.contains("nuget.detail.openDeclaration"))

            #expect(text.contains("Central"))
            #expect(text.contains("Conditional"))
            #expect(text.contains("Unresolved"))
            #expect(text.contains("Uninstall"))
            #expect(text.contains("<PackageReference Include=\"Serilog\" Version=\"4.2.0\" />"))
        }
        try nugetAssertDistinctAppearances(NuGetInstalledView(controller: controller), size: size)

        nugetWithHost(
            NuGetInstalledView(controller: controller, onOpenFile: { openedFile = $0 }),
            size: size
        ) { helper, _ in
            #expect(nugetPress("nuget.detail.openDeclaration", in: helper))
            #expect(openedFile == nugetApiPath)

            #expect(nugetPress("nuget.installed.detail.removeDirect", in: helper))
            #expect(controller.pendingRemoveConfirmation?.packageID == "Serilog")
        }
    }

    @Test("Installed solution mode (All Projects) deduplicates packages and renders VS Project Table with version picker in Dark & Light")
    func installedSolutionProjectTableDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed
        controller.selectedProjectPath = nil // All Projects (Solution-level)

        let size = CGSize(width: 1120, height: 840)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetInstalledView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)

            // Deduplicated: Serilog appears once in left list
            let serilogRows = elements.filter { $0.identifier == "nuget.installed.direct.Serilog" }
            #expect(serilogRows.count == 1)

            // Solution project table in right detail pane
            #expect(ids.contains("nuget.detail.projectTable"))
            #expect(ids.contains("nuget.detail.projectRow.Harbor.Api"))
            #expect(ids.contains("nuget.detail.projectRow.Harbor.Data"))
            #expect(ids.contains("nuget.detail.projectRow.Harbor.Tests"))
            #expect(ids.contains("nuget.detail.versionPicker"))
            #expect(text.contains("Multiple"))
            #expect(text.contains("Harbor.Api"))
            #expect(text.contains("Harbor.Data"))
            #expect(text.contains("net9.0"))
        }
        try nugetAssertDistinctAppearances(NuGetInstalledView(controller: controller), size: size)
    }

    @Test("Installed empty state displays project-specific copy and routes Browse Packages and Open .csproj in Dark & Light")
    func installedEmptyStateDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed
        controller.selectedProjectPath = nugetTestsPath

        var openedFile: String?
        let size = CGSize(width: 1096, height: 760)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(
                NuGetInstalledView(controller: controller, onOpenFile: { openedFile = $0 }),
                size: size,
                appearance: appearance
            )
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.installed.empty"))
            #expect(ids.contains("nuget.installed.empty.browse"))
            #expect(ids.contains("nuget.installed.empty.openProject"))
            #expect(text.contains("No packages installed in Harbor.Tests"))
            #expect(text.contains("Harbor.Tests.csproj"))
            #expect(text.contains("Browse Packages"))
            #expect(text.contains("Open Harbor.Tests.csproj"))
        }

        nugetWithHost(
            NuGetInstalledView(controller: controller, onOpenFile: { openedFile = $0 }),
            size: size
        ) { helper, _ in
            #expect(nugetPress("nuget.installed.empty.openProject", in: helper))
            #expect(openedFile == nugetTestsPath)

            #expect(nugetPress("nuget.installed.empty.browse", in: helper))
            #expect(controller.selectedSection == .browse)
        }
    }

    // MARK: #106 Transitive-only dependency & post-removal notice

    @Test("Transitive-only detail pane shows dismissible post-removal notice, resolution chain, and disabled Uninstall button in Dark & Light")
    func transitiveOnlyRemovalUnavailableDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController(includeSerilogDirect: true)
        defer { controller.close() }
        controller.selectedSection = .installed

        #expect(controller.requestRemove(packageID: "Serilog", projectPath: nugetApiPath))
        controller.confirmRemove()
        backend.setReferencesReport(nugetSampleApiReferences(includeSerilogDirect: false))
        let opID = try #require(controller.activeRemoveOperation?.operationID)
        backend.emitMutation(NuGetMutationUpdate(
            operationID: opID,
            kind: .remove,
            projectPath: nugetApiPath,
            projectName: "Harbor.Api",
            packageID: "Serilog",
            readStep: .done,
            writeStep: .done,
            restoreStep: .done,
            outcome: .succeeded
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.postRemovalNotice != nil })
        #expect(controller.selectedTransitivePackageID == "Serilog")

        let size = CGSize(width: 1096, height: 860)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetInstalledView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.installed.postRemovalBanner"))
            #expect(ids.contains("nuget.installed.transitiveToggle"))
            #expect(ids.contains("nuget.installed.transitive.Serilog"))
            #expect(ids.contains("nuget.installed.detail.transitive"))
            #expect(ids.contains("nuget.installed.detail.removeTransitive"))
            #expect(ids.contains("nuget.installed.detail.inspectParent"))

            let removeBtn = try #require(elements.first { $0.identifier == "nuget.installed.detail.removeTransitive" })
            #expect(removeBtn.isEnabled == false)

            #expect(text.contains("Direct reference removed from Harbor.Api.csproj"))
            #expect(text.contains("Transitive only"))
            #expect(text.contains("RESOLVED TRANSITIVELY THROUGH"))
            #expect(text.contains("Serilog.Sinks.Console 6.0.0"))
            #expect(text.contains("Direct removal is disabled because there is no direct PackageReference to remove."))
            #expect(text.contains("Inspect Serilog.Sinks.Console"))
        }
        try nugetAssertDistinctAppearances(NuGetInstalledView(controller: controller), size: size)

        nugetWithHost(NuGetInstalledView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.installed.postRemovalDismiss", in: helper))
            #expect(controller.postRemovalNotice == nil)

            #expect(nugetPress("nuget.installed.detail.inspectParent", in: helper))
            #expect(controller.selectedTransitivePackageID == nil)
        }
    }

    // MARK: #102 Browse (auto-load, untrusted, compact version dropdown, solution table, non-result states)

    @Test("Browse view renders VS split results with downloads, installed glyphs, compact version picker, and Install/Update actions in Dark & Light")
    func browseResultsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .browse
        controller.search(query: "json")
        let reqID = try #require(controller.activeSearchRequestID)
        backend.emitSearch(
            requestID: reqID,
            sourceKey: "nuget.org",
            query: "json",
            outcome: .results(packages: nugetSampleSearchPackages(), totalHits: 42)
        )
        #expect(await waitForWorkspaceToolsCondition { !controller.browsePackages.isEmpty })
        // Select Newtonsoft.Json (not installed -> Install button)
        controller.selectBrowsePackage(id: "Newtonsoft.Json")

        let size = CGSize(width: 1120, height: 840)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.browse"))
            #expect(ids.contains("nuget.browse.results"))
            #expect(ids.contains("nuget.browse.result.Serilog"))
            #expect(ids.contains("nuget.browse.result.Newtonsoft.Json"))
            #expect(ids.contains("nuget.browse.detail"))
            #expect(ids.contains("nuget.detail.versionPicker"))
            #expect(ids.contains("nuget.browse.install"))

            #expect(text.contains("120M"))
            #expect(text.contains("4.5B"))
            #expect(text.contains("Newtonsoft.Json"))
            #expect(text.contains("13.0.3"))
            #expect(text.contains("Install"))
        }
        try nugetAssertDistinctAppearances(NuGetBrowseView(controller: controller), size: size)

        nugetWithHost(NuGetBrowseView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.browse.install", in: helper))
            #expect(controller.pendingInstallConfirmation?.packageID == "Newtonsoft.Json")
            #expect(controller.pendingInstallConfirmation?.version == "13.0.3")
        }
        controller.cancelInstallConfirmation()

        // Switch to All Projects (Solution mode) -> shows project table
        controller.selectedProjectPath = nil
        let solutionElements = nugetAudit(NuGetBrowseView(controller: controller), size: size)
        #expect(nugetIdentifiers(solutionElements).contains("nuget.detail.projectTable"))
    }

    @Test("Browse untrusted workspace shows trust prompt instead of auto-loading")
    func browseUntrustedWorkspaceState() async throws {
        let provider = FakeNuGetToolsProvider(trusted: false)
        let tools = WorkspaceToolsController(
            workspacePath: nugetTestWorkspace,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-nuget-views-untrusted",
            provider: provider,
            probesAutomatically: false
        )
        defer { tools.close() }
        await tools.ensureTrustLoaded()

        let (controller, backend) = nugetMakeController(workspaceTools: tools)
        defer { controller.close() }
        controller.selectedSection = .browse

        let size = CGSize(width: 1096, height: 760)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.browse.state.idle"))
            #expect(ids.contains("nuget.browse.trustWorkspace"))
            #expect(text.contains("Trust this workspace to browse nuget.org"))
            #expect(text.contains("Trust Workspace"))
        }
        #expect(backend.searchCalls.isEmpty)
    }

    @Test("Browse searching state shows skeleton rows and Cancel button in Dark & Light")
    func browseSearchingDarkAndLight() throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .browse
        controller.search(query: "newtonsoft")

        let size = CGSize(width: 1096, height: 820)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.browse.searching"))
            #expect(ids.contains("nuget.browse.searching.cancel"))
            #expect(text.contains("Searching nuget.org"))
            #expect(text.contains("Cancel"))
        }

        nugetWithHost(NuGetBrowseView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.browse.searching.cancel", in: helper))
        }
        #expect(!backend.cancelledSearchIDs.isEmpty)
        if case .cancelled = controller.browseState {
            // Expected
        } else {
            Issue.record("Expected cancelled browse state, got \(controller.browseState)")
        }
    }

    @Test("Browse non-result feedback states (empty, authFailed, cancelled, sourceUnavailable, error) render compact actionable states in Dark & Light")
    func browseNonResultStatesDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .browse
        let size = CGSize(width: 1096, height: 760)

        // 1. Empty
        controller.search(query: "skylark")
        var reqID = try #require(controller.activeSearchRequestID)
        backend.emitSearch(requestID: reqID, sourceKey: "nuget.org", query: "skylark", outcome: .empty)
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.browse.state.empty"))
            #expect(text.contains("No packages found"))
            #expect(text.contains("Clear Search"))
        }

        // 2. Auth failed (sanitized)
        controller.selectedSourceKey = "contoso-private"
        controller.search(query: "skylark")
        reqID = try #require(controller.activeSearchRequestID)
        backend.emitSearch(
            requestID: reqID,
            sourceKey: "contoso-private",
            query: "skylark",
            outcome: .authFailed(
                sanitizedURL: "https://user:topsecret@pkgs.contoso.com/nuget/v3/index.json",
                message: "401 Unauthorized"
            )
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.browse.state.authFailed"))
            #expect(text.contains("Authentication failed"))
            #expect(text.contains("401 Unauthorized"))
            #expect(text.contains("https://pkgs.contoso.com/nuget/v3/index.json"))
            #expect(!text.contains("topsecret"))
            #expect(text.contains("Open NuGet.config"))
            #expect(text.contains("Retry"))
        }

        // 3. Cancelled
        controller.search(query: "serilog")
        controller.cancelSearch()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.browse.state.cancelled"))
            #expect(text.contains("Search cancelled"))
            #expect(text.contains("Search Again"))
            #expect(text.contains("Clear Search"))
        }

        // 4. Source unavailable
        controller.selectedSourceKey = "local-feed"
        controller.search(query: "serilog")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.browse.state.sourceUnavailable"))
            #expect(text.contains("local-feed"))
            #expect(text.contains("Package Sources"))
            #expect(text.contains("Switch to nuget.org"))
        }

        nugetWithHost(NuGetBrowseView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.browse.action.useFallbackSource", in: helper))
        }
        #expect(controller.selectedSourceKey == "nuget.org")

        // 5. Generic error
        controller.search(query: "broken")
        reqID = try #require(controller.activeSearchRequestID)
        backend.emitSearch(
            requestID: reqID,
            sourceKey: "nuget.org",
            query: "broken",
            outcome: .failed(message: "Connection reset by peer")
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        let errorElements = nugetAudit(NuGetBrowseView(controller: controller), size: size)
        #expect(nugetIdentifiers(errorElements).contains("nuget.browse.state.error"))
        #expect(nugetJoinedText(errorElements).contains("Connection reset by peer"))
    }

    // MARK: #104 Updates view (VS Split + Separate Unknown + Incomplete Banner)

    @Test("Updates view renders VS split with UPDATES AVAILABLE, UP TO DATE, separate UNKNOWN, version picker, and Update button in Dark & Light")
    func updatesCompleteResultsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .updates

        let preview = NuGetUpdatePreview(
            packageID: "Serilog",
            projectPath: nugetApiPath,
            projectName: "Harbor.Api",
            currentVersion: "4.2.0",
            targetVersion: "4.3.0",
            sourceKey: "nuget.org",
            declarationFilePath: nugetApiPath,
            declarationFileName: "Harbor.Api.csproj",
            declarationLine: 18,
            isSharedCentral: false,
            affectedProjectNames: ["Harbor.Api"]
        )
        backend.setPreview(preview)

        let size = CGSize(width: 1120, height: 860)
        // Idle state
        let idleElements = nugetAudit(NuGetUpdatesView(controller: controller), size: size)
        #expect(nugetIdentifiers(idleElements).contains("nuget.updates.idle"))
        #expect(nugetJoinedText(idleElements).contains("Check for Updates"))

        // Checking state
        controller.checkForUpdates()
        let checkingElements = nugetAudit(NuGetUpdatesView(controller: controller), size: size)
        #expect(nugetIdentifiers(checkingElements).contains("nuget.updates.checking"))

        // Completed report
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport(incomplete: false))
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport != nil })

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetUpdatesView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.updates"))
            #expect(ids.contains("nuget.updates.section.available"))
            #expect(ids.contains("nuget.updates.section.upToDate"))
            #expect(ids.contains("nuget.updates.unknownSection"))
            #expect(ids.contains("nuget.updates.row.Serilog"))
            #expect(ids.contains("nuget.updates.row.Dapper"))
            #expect(ids.contains("nuget.updates.unknownRow.Npgsql"))
            #expect(ids.contains("nuget.updates.detail"))
            #expect(ids.contains("nuget.detail.versionPicker"))
            #expect(ids.contains("nuget.updates.action.Serilog"))

            #expect(text.contains("UPDATES AVAILABLE (2)"))
            #expect(text.contains("UP TO DATE (1)"))
            #expect(text.contains("UNKNOWN (1)"))
        }
        try nugetAssertDistinctAppearances(NuGetUpdatesView(controller: controller), size: size)

        nugetWithHost(NuGetUpdatesView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.updates.action.Serilog", in: helper))
        }
        #expect(controller.pendingUpdateConfirmation == preview)
    }

    @Test("Updates incomplete results show compact amber banner with sanitized URL, Recheck action, and separate UNKNOWN group in Dark & Light")
    func updatesIncompleteResultsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .updates

        controller.checkForUpdates()
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport(incomplete: true))
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport?.isIncomplete == true })

        var openedConfig: String?
        let size = CGSize(width: 1120, height: 860)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(
                NuGetUpdatesView(controller: controller, onOpenFile: { openedConfig = $0 }),
                size: size,
                appearance: appearance
            )
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.updates.incompleteBanner"))
            #expect(ids.contains("nuget.updates.recheckFailedFeed.contoso-private"))
            #expect(ids.contains("nuget.updates.openConfig"))
            #expect(ids.contains("nuget.updates.unknownSection"))

            #expect(text.contains("Check incomplete — contoso-private failed"))
            #expect(text.contains("https://pkgs.contoso.com/nuget/v3/index.json"))
            #expect(!text.contains("secret"))
            #expect(text.contains("Recheck failed feed"))
            #expect(text.contains("Open NuGet.config"))
            #expect(text.contains("UNKNOWN (1)"))
        }

        let beforeChecks = backend.checkUpdatesCalls.count
        nugetWithHost(
            NuGetUpdatesView(controller: controller, onOpenFile: { openedConfig = $0 }),
            size: size
        ) { helper, _ in
            #expect(nugetPress("nuget.updates.openConfig", in: helper))
            #expect(openedConfig == "/work/Harbor/NuGet.config")

            #expect(nugetPress("nuget.updates.recheckFailedFeed.contoso-private", in: helper))
        }
        #expect(backend.checkUpdatesCalls.count == beforeChecks + 1)
        #expect(backend.checkUpdatesCalls.last?.onlySourceKey == "contoso-private")
    }

    @Test("Updates tab supports Select all packages, per-row checkboxes, and batch update confirmation sheet in Dark & Light")
    func updatesSelectAllAndBatchConfirmDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .updates

        controller.checkForUpdates()
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport(incomplete: false))
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport != nil })

        let size = CGSize(width: 1120, height: 860)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetUpdatesView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.updates.selectAllBar"))
            #expect(ids.contains("nuget.updates.selectAll"))
            #expect(ids.contains("nuget.updates.batchUpdate"))
            #expect(ids.contains("nuget.updates.checkbox.Serilog"))
            #expect(ids.contains("nuget.updates.checkbox.Microsoft.EntityFrameworkCore"))
            #expect(text.contains("Select all packages"))
        }

        // Toggle Select All and trigger batch update confirmation sheet.
        nugetWithHost(NuGetUpdatesView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.updates.selectAll", in: helper))
        }
        #expect(controller.selectedUpdateItemIDs.count == 2)

        nugetWithHost(NuGetUpdatesView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.updates.batchUpdate", in: helper))
        }
        #expect(controller.pendingBatchUpdateConfirmation?.items.count == 2)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.batchUpdateConfirm"))
            #expect(ids.contains("nuget.sheet.batchUpdateConfirm.cancel"))
            #expect(ids.contains("nuget.sheet.batchUpdateConfirm.confirm"))
            #expect(text.contains("Update 2 packages?"))
            #expect(text.contains("Serilog"))
            #expect(text.contains("Microsoft.EntityFrameworkCore"))
        }

        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.batchUpdateConfirm.cancel", in: helper))
        }
        #expect(controller.pendingBatchUpdateConfirmation == nil)
    }

    // MARK: #103, #105, #106, #94 Modal Sheets

    @Test("Install confirmation, progress, and failed sheets render accurately in Dark & Light and dismiss directly on controller")
    func installSheetsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        let size = CGSize(width: 1096, height: 820)

        #expect(controller.requestInstall(packageID: "Serilog", version: "4.3.0", destinationProjectPath: nugetApiPath))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.installConfirm"))
            #expect(ids.contains("nuget.sheet.installConfirm.cancel"))
            #expect(ids.contains("nuget.sheet.installConfirm.confirm"))
            #expect(text.contains("Install Serilog 4.3.0?"))
            #expect(text.contains("From nuget.org into Harbor.Api.csproj. Adds a direct PackageReference."))
        }
        try nugetAssertDistinctAppearances(NuGetSheetsView(controller: controller), size: size)

        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.installConfirm.confirm", in: helper))
        }
        let opID = try #require(controller.activeInstallProgress?.operationID)
        backend.emitMutation(NuGetMutationUpdate(
            operationID: opID,
            kind: .install,
            projectPath: nugetApiPath,
            projectName: "Harbor.Api",
            packageID: "Serilog",
            version: "4.3.0",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .inProgress,
            restoreStep: .pending,
            outcome: .inProgress
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeInstallProgress?.writeStep == .inProgress })

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.sheet.installProgress"))
            #expect(text.contains("Installing Serilog 4.3.0…"))
            #expect(text.contains("Not yet installed."))
        }

        backend.emitMutation(NuGetMutationUpdate(
            operationID: opID,
            kind: .install,
            projectPath: nugetApiPath,
            projectName: "Harbor.Api",
            packageID: "Serilog",
            version: "4.3.0",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .failed,
            outcome: .failed(
                summary: "Restore failed · NU1301 (exit code 1)",
                detail: "Harbor.Api.csproj was written, but https://user:secret@api.nuget.org timed out.",
                fileWasWritten: true,
                priorVerifiedVersion: "4.2.0"
            )
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.installFailure != nil })

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.sheet.installFailed"))
            #expect(text.contains("Install failed"))
            #expect(!text.contains("secret"))
        }

        // Close dismisses failure directly on controller
        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.installFailed.close", in: helper))
        }
        #expect(controller.installFailure == nil)
    }

    @Test("Update confirmation (shared central scope) and Update failed refresh recovery sheets render accurately in Dark & Light")
    func updateSheetsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        let size = CGSize(width: 1096, height: 820)

        let preview = NuGetUpdatePreview(
            packageID: "Microsoft.EntityFrameworkCore",
            projectPath: nugetApiPath,
            projectName: "Harbor.Api",
            currentVersion: "9.0.3",
            targetVersion: "9.0.4",
            sourceKey: "nuget.org",
            declarationFilePath: "/work/Harbor/Directory.Packages.props",
            declarationFileName: "Directory.Packages.props",
            declarationLine: 12,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Api", "Harbor.Data"]
        )
        backend.setPreview(preview)
        #expect(controller.requestUpdate(
            packageID: "Microsoft.EntityFrameworkCore",
            projectPath: nugetApiPath,
            targetVersion: "9.0.4",
            sourceKey: "nuget.org"
        ))

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.sheet.updateConfirm"))
            #expect(text.contains("Update Microsoft.EntityFrameworkCore to 9.0.4?"))
            #expect(text.contains("Shared Directory.Packages.props version"))
            #expect(text.contains("Affects Harbor.Api and Harbor.Data"))
        }

        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.updateConfirm.confirm", in: helper))
        }
        let opID = try #require(controller.activeUpdateOperation?.operationID)
        backend.emitMutation(NuGetMutationUpdate(
            operationID: opID,
            kind: .update,
            projectPath: nugetApiPath,
            projectName: "Harbor.Api",
            packageID: "Microsoft.EntityFrameworkCore",
            version: "9.0.4",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .failed,
            outcome: .failed(
                summary: "Restore failed after writing Directory.Packages.props",
                detail: "NU1301: api.nuget.org timed out during restore.",
                fileWasWritten: true,
                priorVerifiedVersion: "9.0.3"
            )
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.updateFailure != nil })

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.sheet.updateFailed"))
            #expect(text.contains("Refresh Resolved State"))
        }

        let beforeInspect = backend.inspectReferencesCalls.count
        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.updateFailed.refresh", in: helper))
        }
        #expect(controller.updateFailure == nil)
        #expect(backend.inspectReferencesCalls.count == beforeInspect + 1)
    }

    @Test("Remove confirmation sheet and #94 Save guard sheet render accurately in Dark & Light")
    func removeAndSaveGuardSheetsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        let size = CGSize(width: 1096, height: 820)

        #expect(controller.requestRemove(packageID: "Serilog", projectPath: nugetApiPath))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.sheet.removeConfirm"))
            #expect(text.contains("Remove Serilog from Harbor.Api?"))
            #expect(text.contains("Direct reference 4.2.0 in Harbor.Api.csproj. Other projects are not affected."))
        }

        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "api-csproj",
                    path: nugetApiPath,
                    displayName: "Harbor.Api.csproj",
                    relativeDetail: "src / Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }

        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.removeConfirm.confirm", in: helper))
        }
        #expect(controller.saveGuardState != nil)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.sheet.saveGuard"))
            #expect(text.contains("Harbor.Api.csproj"))
            #expect(text.contains("Save Affected & Continue"))
        }

        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.saveGuard.confirm", in: helper))
        }
        #expect(await waitForWorkspaceToolsCondition {
            controller.saveGuardState == nil && backend.removeRequests.count == 1
        })
        #expect(savedPaths == [nugetApiPath])
    }

    // MARK: Consolidate split view & modal overlay

    @Test("Consolidate split view renders multi-project version drift and modal overlay renders above NuGetManagerView in Dark & Light")
    func managerHostAndConsolidateDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        let size = CGSize(width: 1120, height: 840)

        controller.selectedSection = .consolidate
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetManagerView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.manager"))
            #expect(ids.contains("nuget.consolidate"))
            #expect(ids.contains("nuget.consolidate.package.Serilog"))
            #expect(ids.contains("nuget.consolidate.detail"))
            #expect(text.contains("Consolidate"))
            #expect(text.contains("Serilog"))
            #expect(text.contains("4.2.0"))
            #expect(text.contains("4.1.0"))
            #expect(text.contains("Harbor.Api"))
            #expect(text.contains("Harbor.Data"))
        }
        try nugetAssertDistinctAppearances(NuGetManagerView(controller: controller), size: size)

        controller.selectedSection = .installed
        #expect(controller.requestRemove(packageID: "Serilog", projectPath: nugetApiPath))
        let overlayElements = nugetAudit(NuGetManagerView(controller: controller), size: size)
        #expect(nugetIdentifiers(overlayElements).contains("nuget.sheet.removeConfirm"))
    }

    // MARK: Visual Studio Detail Tabs (README + Package Details + Dependencies + Options)

    @Test("Detail pane renders Visual Studio README tab, Package Details metadata, Dependencies tree, and Options disclosure in Dark & Light")
    func detailTabsReadmeDependenciesAndOptions() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .browse
        controller.search(query: "Newtonsoft.Json")
        let searchReq = try #require(controller.activeSearchRequestID)
        backend.emitSearch(
            requestID: searchReq,
            sourceKey: "nuget.org",
            query: "Newtonsoft.Json",
            outcome: .results(
                packages: [
                    NuGetSearchPackage(
                        packageID: "Newtonsoft.Json",
                        authors: "James Newton-King",
                        description: "Json.NET is a popular high-performance JSON framework for .NET",
                        latestVersion: "13.0.4",
                        availableVersions: ["13.0.4", "13.0.3", "13.0.2"],
                        sourceKey: "nuget.org",
                        projectURL: "https://www.newtonsoft.com/json",
                        licenseExpression: "MIT",
                        repositoryURL: "https://github.com/JamesNK/Newtonsoft.Json",
                        totalDownloads: 7_977_207_044,
                        owners: "dotnetfoundation, jamesnk, newtonsoft",
                        licenseURL: "https://licenses.nuget.org/MIT",
                        tags: ["json"],
                        verified: true
                    ),
                ],
                totalHits: 1
            )
        )
        #expect(await waitForWorkspaceToolsCondition { !controller.browsePackages.isEmpty })

        // Pre-populate full metadata with README & dependency groups
        controller.loadPackageDetailsIfNeeded(packageID: "Newtonsoft.Json", version: "13.0.4", sourceKey: "nuget.org")
        let detailsReq = try #require(controller.activeDetailsRequestID)
        backend.emitPackageDetails(
            requestID: detailsReq,
            sourceKey: "nuget.org",
            packageID: "Newtonsoft.Json",
            version: "13.0.4",
            metadata: NuGetPackageMetadata(
                authors: "James Newton-King",
                owners: "dotnetfoundation, jamesnk, newtonsoft",
                description: "Json.NET is a popular high-performance JSON framework for .NET",
                licenseExpression: "MIT",
                licenseURL: "https://licenses.nuget.org/MIT",
                projectURL: "https://www.newtonsoft.com/json",
                repositoryURL: "https://github.com/JamesNK/Newtonsoft.Json",
                tags: ["json"],
                published: "Tuesday, September 16, 2025 (9/16/2025)",
                readmeContent: """
                # Json.NET

                Json.NET is a popular high-performance JSON framework for .NET.

                ## Serialize JSON

                ```csharp
                Product product = new Product();
                product.Name = "Apple";
                string json = JsonConvert.SerializeObject(product);
                ```
                """,
                dependencyGroups: [
                    NuGetDependencyGroup(targetFramework: ".NET 9.0", dependencies: []),
                    NuGetDependencyGroup(
                        targetFramework: ".NETStandard 2.0",
                        dependencies: [
                            NuGetPackageDependency(packageID: "Microsoft.CSharp", versionRange: ">= 4.3.0"),
                        ]
                    ),
                ]
            )
        )
        #expect(await waitForWorkspaceToolsCondition {
            controller.resolvedMetadata(forPackageID: "Newtonsoft.Json", version: "13.0.4") != nil
        })

        let size = CGSize(width: 1280, height: 800)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetManagerView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)

            #expect(ids.contains("nuget.detail.tab.readme"))
            #expect(ids.contains("nuget.detail.tab.details"))
            #expect(ids.contains("nuget.detail.optionsToggle"))
            #expect(ids.contains("nuget.detail.dependencies"))
            #expect(text.contains("NuGet Package Manager: Harbor.Api"))
            #expect(text.contains("7,977,207,044"))
            #expect(text.contains("dotnetfoundation, jamesnk, newtonsoft"))
            #expect(text.contains(".NET 9.0"))
            #expect(text.contains(".NETStandard 2.0"))
            #expect(text.contains("Microsoft.CSharp (>= 4.3.0)"))
            #expect(text.contains("View Readme"))
        }

        // Switching to README tab displays rendered markdown
        let readmeElements = nugetAudit(
            NuGetManagerView(controller: controller, initialDetailTab: .readme),
            size: size,
            appearance: .darkAqua
        )
        let readmeIDs = nugetIdentifiers(readmeElements)
        let readmeText = nugetJoinedText(readmeElements)
        #expect(readmeIDs.contains("nuget.detail.readmeContent"))
        #expect(readmeText.contains("Serialize JSON"))
        #expect(readmeText.contains("JsonConvert.SerializeObject(product)"))
    }

    // MARK: Visual Studio Fidelity Screenshot Dumper (opt-in via MINK_DUMP_NUGET_SHOTS=1)

    @Test("Render Visual Studio NuGet fidelity screenshots when MINK_DUMP_NUGET_SHOTS=1")
    func dumpVisualStudioFidelityScreenshotsIfRequested() async throws {
        guard ProcessInfo.processInfo.environment["MINK_DUMP_NUGET_SHOTS"] == "1" else {
            return
        }

        let outDir = URL(
            fileURLWithPath: "/Users/islam/Library/Application Support/orca/agy-sessions/51a48115097c88dd7463dd4e5cfaeac7/brain/94bd2c57-58fb-479b-8e73-f5d568c381f1/scratch/rendered-nuget",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func writePNG(_ image: CGImage, name: String) throws {
            let url = outDir.appendingPathComponent(name)
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw VisualSnapshotError.pngEncodingFailed(url)
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw VisualSnapshotError.pngEncodingFailed(url)
            }
        }

        let harness = VisualSnapshotHarness()
        let size = CGSize(width: 1280, height: 800)

        let richSearchPackages: [NuGetSearchPackage] = [
            NuGetSearchPackage(
                packageID: "Newtonsoft.Json",
                authors: "James Newton-King",
                description: "Json.NET is a popular high-performance JSON framework for .NET",
                latestVersion: "13.0.4",
                availableVersions: ["13.0.4", "13.0.3", "13.0.2", "12.0.3"],
                sourceKey: "nuget.org",
                projectURL: "https://www.newtonsoft.com/json",
                licenseExpression: "MIT",
                repositoryURL: "https://github.com/JamesNK/Newtonsoft.Json",
                totalDownloads: 7_977_207_044,
                owners: "dotnetfoundation, jamesnk, newtonsoft",
                licenseURL: "https://licenses.nuget.org/MIT",
                tags: ["json", "serialization"],
                verified: true
            ),
            NuGetSearchPackage(
                packageID: "Newtonsoft.Json.Bson",
                authors: "James Newton-King",
                description: "Json.NET BSON adds support for reading and writing BSON",
                latestVersion: "1.0.3",
                availableVersions: ["1.0.3", "1.0.2"],
                sourceKey: "nuget.org",
                licenseExpression: "MIT",
                totalDownloads: 1_230_000_000,
                owners: "dotnetfoundation, jamesnk, newtonsoft",
                verified: true
            ),
            NuGetSearchPackage(
                packageID: "Microsoft.AspNetCore.Mvc.NewtonsoftJson",
                authors: "Microsoft",
                description: "ASP.NET Core MVC features that use Newtonsoft.Json. Includes input and output formatters for JSON and JSON PATCH.",
                latestVersion: "10.0.5",
                availableVersions: ["10.0.5", "9.0.4"],
                sourceKey: "nuget.org",
                licenseExpression: "MIT",
                totalDownloads: 726_000_000,
                owners: "aspnet, dotnetframework, Microsoft",
                verified: true
            ),
            NuGetSearchPackage(
                packageID: "Serilog",
                authors: "Serilog Contributors",
                description: "Simple .NET logging with fully-structured events and named properties.",
                latestVersion: "4.3.0",
                availableVersions: ["4.3.0", "4.2.0", "4.1.0"],
                sourceKey: "nuget.org",
                projectURL: "https://serilog.net",
                licenseExpression: "Apache-2.0",
                totalDownloads: 2_410_000_000,
                owners: "serilog",
                verified: true
            ),
            NuGetSearchPackage(
                packageID: "System.Text.Json",
                authors: "Microsoft",
                description: "Provides high-performance and low-allocating types that serialize objects to JavaScript Object Notation (JSON) text.",
                latestVersion: "10.0.5",
                availableVersions: ["10.0.5", "9.0.4"],
                sourceKey: "nuget.org",
                licenseExpression: "MIT",
                totalDownloads: 5_480_000_000,
                owners: "dotnetframework, Microsoft",
                verified: true
            ),
            NuGetSearchPackage(
                packageID: "Microsoft.Extensions.Logging",
                authors: "Microsoft",
                description: "Logging infrastructure default implementation for Microsoft.Extensions.Logging.",
                latestVersion: "10.0.5",
                availableVersions: ["10.0.5", "9.0.4"],
                sourceKey: "nuget.org",
                licenseExpression: "MIT",
                totalDownloads: 3_120_000_000,
                owners: "aspnet, dotnetframework, Microsoft",
                verified: true
            ),
        ]

        let newtonsoftMeta = NuGetPackageMetadata(
            authors: "James Newton-King",
            owners: "dotnetfoundation, jamesnk, newtonsoft",
            description: "Json.NET is a popular high-performance JSON framework for .NET",
            licenseExpression: "MIT",
            licenseURL: "https://licenses.nuget.org/MIT",
            projectURL: "https://www.newtonsoft.com/json",
            repositoryURL: "https://github.com/JamesNK/Newtonsoft.Json",
            tags: ["json", "serialization"],
            published: "Tuesday, September 16, 2025 (9/16/2025)",
            readmeContent: """
            # Json.NET

            Json.NET is a popular high-performance JSON framework for .NET.

            ## Serialize JSON

            ```csharp
            Product product = new Product();
            product.Name = "Apple";
            product.Expiry = new DateTime(2008, 12, 28);
            product.Sizes = new string[] { "Small" };

            string json = JsonConvert.SerializeObject(product);
            // {
            //   "Name": "Apple",
            //   "Expiry": "2008-12-28T00:00:00",
            //   "Sizes": [
            //     "Small"
            //   ]
            // }
            ```

            ## Key Features

            - Flexible JSON serializer for converting between .NET objects and JSON
            - LINQ to JSON for manually reading and writing JSON
            - High performance: faster than .NET's built-in serializers
            """,
            dependencyGroups: [
                NuGetDependencyGroup(targetFramework: ".NET 9.0", dependencies: []),
                NuGetDependencyGroup(targetFramework: ".NETStandard 2.0", dependencies: [
                    NuGetPackageDependency(packageID: "Microsoft.CSharp", versionRange: ">= 4.3.0"),
                ]),
                NuGetDependencyGroup(targetFramework: ".NETFramework,Version=v4.5", dependencies: []),
            ]
        )

        // 1. browse-details-light.png & 2. browse-readme-dark.png
        let (browseCtrl, browseBackend) = nugetMakeController()
        defer { browseCtrl.close() }
        browseCtrl.selectedSection = .browse
        browseCtrl.selectedProjectPath = nugetApiPath
        browseCtrl.browseQuery = "Newtonsoft.Json"
        browseCtrl.search(query: "Newtonsoft.Json")
        let sReq = try #require(browseCtrl.activeSearchRequestID)
        browseBackend.emitSearch(
            requestID: sReq,
            sourceKey: "nuget.org",
            query: "Newtonsoft.Json",
            outcome: .results(packages: richSearchPackages, totalHits: 42)
        )
        #expect(await waitForWorkspaceToolsCondition { !browseCtrl.browsePackages.isEmpty })

        // Seed update count badge (6)
        browseCtrl.checkForUpdates()
        let uReq = try #require(browseCtrl.activeUpdateCheckRequestID)
        browseBackend.emitUpdateCheck(requestID: uReq, report: nugetSampleUpdateReport(incomplete: false))
        #expect(await waitForWorkspaceToolsCondition { browseCtrl.updateCheckReport != nil })

        browseCtrl.loadPackageDetailsIfNeeded(packageID: "Newtonsoft.Json", version: "13.0.4", sourceKey: "nuget.org")
        let dReq = try #require(browseCtrl.activeDetailsRequestID)
        browseBackend.emitPackageDetails(
            requestID: dReq,
            sourceKey: "nuget.org",
            packageID: "Newtonsoft.Json",
            version: "13.0.4",
            metadata: newtonsoftMeta
        )
        #expect(await waitForWorkspaceToolsCondition {
            browseCtrl.resolvedMetadata(forPackageID: "Newtonsoft.Json", version: "13.0.4") != nil
        })

        let shot1 = try harness.renderView(
            NuGetManagerView(controller: browseCtrl, initialDetailTab: .details),
            size: size,
            appearance: .aqua
        )
        try writePNG(shot1, name: "browse-details-light.png")

        let shot2 = try harness.renderView(
            NuGetManagerView(controller: browseCtrl, initialDetailTab: .readme),
            size: size,
            appearance: .darkAqua
        )
        try writePNG(shot2, name: "browse-readme-dark.png")

        // 3. solution-installed-dark.png
        let (solCtrl, solBackend) = nugetMakeController()
        defer { solCtrl.close() }
        solCtrl.selectedSection = .installed
        solCtrl.selectedProjectPath = nil
        solCtrl.checkForUpdates()
        let suReq = try #require(solCtrl.activeUpdateCheckRequestID)
        let solutionUpdateReport = NuGetUpdateCheckReport(
            projectPath: nugetTestWorkspace,
            includePrerelease: false,
            checkedFeedCount: 2,
            confirmedFeedNames: ["nuget.org", "contoso-private"],
            items: nugetSampleUpdateReport(incomplete: false).items,
            failedFeeds: []
        )
        solBackend.emitUpdateCheck(requestID: suReq, report: solutionUpdateReport)
        #expect(await waitForWorkspaceToolsCondition { solCtrl.updateCheckReport != nil })
        solCtrl.loadPackageDetailsIfNeeded(packageID: "Serilog", version: "4.3.0", sourceKey: "nuget.org")
        if let sdReq = solCtrl.activeDetailsRequestID {
            solBackend.emitPackageDetails(
                requestID: sdReq,
                sourceKey: "nuget.org",
                packageID: "Serilog",
                version: "4.3.0",
                metadata: NuGetPackageMetadata(
                    authors: "Serilog Contributors",
                    owners: "serilog",
                    description: "Simple .NET logging with fully-structured events and named properties.",
                    licenseExpression: "Apache-2.0",
                    projectURL: "https://serilog.net",
                    repositoryURL: "https://github.com/serilog/serilog",
                    tags: ["serilog", "logging", "structured"],
                    published: "Friday, October 3, 2025 (10/3/2025)",
                    dependencyGroups: [
                        NuGetDependencyGroup(targetFramework: ".NET 9.0", dependencies: []),
                    ]
                )
            )
            _ = await waitForWorkspaceToolsCondition {
                solCtrl.resolvedMetadata(forPackageID: "Serilog", version: "4.3.0") != nil
            }
        }
        let shot3 = try harness.renderView(
            NuGetManagerView(controller: solCtrl),
            size: size,
            appearance: .darkAqua
        )
        try writePNG(shot3, name: "solution-installed-dark.png")

        // 4. updates-light.png
        let (updCtrl, updBackend) = nugetMakeController()
        defer { updCtrl.close() }
        updCtrl.selectedSection = .updates
        updCtrl.selectedProjectPath = nugetApiPath
        updCtrl.checkForUpdates()
        let uuReq = try #require(updCtrl.activeUpdateCheckRequestID)
        updBackend.emitUpdateCheck(requestID: uuReq, report: nugetSampleUpdateReport(incomplete: true))
        #expect(await waitForWorkspaceToolsCondition { updCtrl.updateCheckReport?.isIncomplete == true })
        updCtrl.loadPackageDetailsIfNeeded(packageID: "Serilog", version: "4.3.0", sourceKey: "nuget.org")
        if let udReq = updCtrl.activeDetailsRequestID {
            updBackend.emitPackageDetails(
                requestID: udReq,
                sourceKey: "nuget.org",
                packageID: "Serilog",
                version: "4.3.0",
                metadata: NuGetPackageMetadata(
                    authors: "Serilog Contributors",
                    owners: "serilog",
                    description: "Simple .NET logging with fully-structured events and named properties.",
                    licenseExpression: "Apache-2.0",
                    projectURL: "https://serilog.net",
                    repositoryURL: "https://github.com/serilog/serilog",
                    tags: ["serilog", "logging"],
                    published: "Friday, October 3, 2025 (10/3/2025)",
                    dependencyGroups: [
                        NuGetDependencyGroup(targetFramework: ".NET 9.0", dependencies: []),
                        NuGetDependencyGroup(targetFramework: ".NETStandard 2.0", dependencies: [
                            NuGetPackageDependency(packageID: "System.Diagnostics.DiagnosticSource", versionRange: ">= 8.0.0"),
                        ]),
                    ]
                )
            )
            _ = await waitForWorkspaceToolsCondition {
                updCtrl.resolvedMetadata(forPackageID: "Serilog", version: "4.3.0") != nil
            }
        }
        let shot4 = try harness.renderView(
            NuGetManagerView(controller: updCtrl),
            size: size,
            appearance: .aqua
        )
        try writePNG(shot4, name: "updates-light.png")
    }
}
