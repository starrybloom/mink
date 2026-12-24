import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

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
            packageID: "Serilog.Sinks.Console",
            authors: "Serilog Contributors",
            description: "A Serilog sink that writes log events to the Windows Console or an ANSI terminal.",
            latestVersion: "6.0.0",
            availableVersions: ["6.0.0", "5.0.1"],
            sourceKey: sourceKey,
            licenseExpression: "Apache-2.0"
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
    includeSerilogDirect: Bool = true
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

    // MARK: Base Sidebar (khqBD / bY68k)

    @Test("Sidebar renders sections, badges, projects, sources with disabled/malformed indicators, and settings footer in Dark & Light")
    func sidebarDarkAndLightAndInteractions() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed

        // Populate updates report so Updates badge appears.
        controller.checkForUpdates()
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport())
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport != nil })

        let size = CGSize(width: NuGetSidebarView.width, height: 820)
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

        // Pressing sections, projects, and settings updates controller state.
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

    // MARK: #100 Package sources (K9EPK / vT9oz)

    @Test("Sources view renders offline resolved sources in priority order, sanitized URLs, malformed warning, and valid alternatives in Dark & Light")
    func sourcesViewDarkAndLight() throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .sources

        let size = CGSize(width: 1096, height: 900)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSourcesView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sources"))
            #expect(ids.contains("nuget.sources.refresh"))
            #expect(ids.contains("nuget.sources.offlineBanner"))
            #expect(ids.contains("nuget.sources.row.nuget.org"))
            #expect(ids.contains("nuget.sources.row.contoso-private"))
            #expect(ids.contains("nuget.sources.row.local-feed"))
            #expect(ids.contains("nuget.sources.row.legacy-feed"))
            #expect(ids.contains("nuget.sources.row.contoso-nightly"))
            #expect(ids.contains("nuget.sources.malformed.internal-mirror"))
            #expect(ids.contains("nuget.sources.alternatives"))
            #expect(ids.contains("nuget.sources.configFiles"))
            #expect(ids.contains("nuget.sources.credentials"))

            #expect(text.contains("Package Sources"))
            #expect(text.contains("Effective sources resolved offline in priority order"))
            #expect(text.contains("Enabled"))
            #expect(text.contains("Disabled"))
            #expect(text.contains("Cleared"))
            #expect(text.contains("Overridden"))
            #expect(text.contains("Malformed"))
            #expect(text.contains("internal-mirror"))
            #expect(text.contains("Valid alternatives in priority order"))
            #expect(text.contains("Config files read"))
            #expect(text.contains("Credential handling"))
            // Credentials must NEVER appear in rendered text.
            #expect(!text.contains("supersecret"))
            #expect(!text.contains("secret123"))
        }
        try nugetAssertDistinctAppearances(NuGetSourcesView(controller: controller), size: size)

        let beforeCalls = backend.listSourcesCalls
        nugetWithHost(NuGetSourcesView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sources.refresh", in: helper))
        }
        #expect(backend.listSourcesCalls == beforeCalls + 1)
    }

    // MARK: #101 Installed provenance & empty state (WNzzt / gGjlA & AvJ96 / sgyWq)

    @Test("Installed view shows offline provenance badges, unresolved notice, direct details, and triggers remove confirmation in Dark & Light")
    func installedProvenanceViewDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .installed

        var restoreTriggered = false
        let size = CGSize(width: 1096, height: 860)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let view = NuGetInstalledView(
                controller: controller,
                onRestorePackages: { restoreTriggered = true }
            )
            let elements = nugetAudit(view, size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.installed"))
            #expect(ids.contains("nuget.installed.restore"))
            #expect(ids.contains("nuget.installed.refresh"))
            #expect(ids.contains("nuget.installed.provenanceBanner"))
            #expect(ids.contains("nuget.installed.direct.Serilog"))
            #expect(ids.contains("nuget.installed.direct.Microsoft.EntityFrameworkCore"))
            #expect(ids.contains("nuget.installed.direct.Dapper"))
            #expect(ids.contains("nuget.installed.direct.FluentValidation"))
            #expect(ids.contains("nuget.installed.direct.Moq"))
            #expect(ids.contains("nuget.installed.detail.direct"))
            #expect(ids.contains("nuget.installed.detail.removeDirect"))

            #expect(text.contains("Installed"))
            #expect(text.contains("Restore Packages"))
            #expect(text.contains("Inline"))
            #expect(text.contains("Central · inherited"))
            #expect(text.contains("Central override"))
            #expect(text.contains("Conditional"))
            #expect(text.contains("Unresolved version"))
            #expect(text.contains("Unresolved version is not a missing dependency"))
        }
        try nugetAssertDistinctAppearances(NuGetInstalledView(controller: controller), size: size)

        nugetWithHost(
            NuGetInstalledView(controller: controller, onRestorePackages: { restoreTriggered = true }),
            size: size
        ) { helper, _ in
            #expect(nugetPress("nuget.installed.restore", in: helper))
            #expect(restoreTriggered)

            #expect(nugetPress("nuget.installed.detail.removeDirect", in: helper))
            #expect(controller.pendingRemoveConfirmation?.packageID == "Serilog")
        }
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
            #expect(text.contains("No direct package references in Harbor.Tests"))
            #expect(text.contains("Offline inspection succeeded: Harbor.Tests.csproj declares no direct PackageReference entries."))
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

    // MARK: #106 Transitive-only dependency & post-removal notice (IRvGG / IvZvQ)

    @Test("Transitive-only detail pane shows post-removal banner, resolution chain, and disabled Remove Dependency button in Dark & Light")
    func transitiveOnlyRemovalUnavailableDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController(includeSerilogDirect: true)
        defer { controller.close() }
        controller.selectedSection = .installed

        // Execute a real removal that leaves Serilog transitive.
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
            #expect(ids.contains("nuget.installed.transitive.Serilog"))
            #expect(ids.contains("nuget.installed.detail.transitive"))
            #expect(ids.contains("nuget.installed.detail.removeTransitive"))
            #expect(ids.contains("nuget.installed.detail.inspectParent"))

            let removeBtn = try #require(elements.first { $0.identifier == "nuget.installed.detail.removeTransitive" })
            #expect(removeBtn.isEnabled == false)

            #expect(text.contains("Direct reference removed from Harbor.Api.csproj"))
            #expect(text.contains("Transitive only"))
            #expect(text.contains("Direct reference removed successfully"))
            #expect(text.contains("RESOLVED TRANSITIVELY THROUGH"))
            #expect(text.contains("Serilog.Sinks.Console 6.0.0"))
            #expect(text.contains("Direct removal is disabled because there is no direct PackageReference to remove."))
            #expect(text.contains("Inspect Serilog.Sinks.Console"))
        }
        try nugetAssertDistinctAppearances(NuGetInstalledView(controller: controller), size: size)

        // Pressing Inspect parent switches away from transitive detail.
        nugetWithHost(NuGetInstalledView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.installed.detail.inspectParent", in: helper))
            #expect(controller.selectedTransitivePackageID == nil)
        }
    }

    // MARK: #102 Browse states (ehFuo/ZEBDI, yCY7P/BGHEE, IvMNW/IILjw)

    @Test("Browse view renders single-source results, version choices, destination project, and triggers install confirmation in Dark & Light")
    func browseResultsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .browse
        controller.search(query: "serilog")
        let reqID = try #require(controller.activeSearchRequestID)
        backend.emitSearch(
            requestID: reqID,
            sourceKey: "nuget.org",
            query: "serilog",
            outcome: .results(packages: nugetSampleSearchPackages(), totalHits: 42)
        )
        #expect(await waitForWorkspaceToolsCondition { !controller.browsePackages.isEmpty })
        controller.selectBrowsePackage(id: "Serilog")

        let size = CGSize(width: 1096, height: 860)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.browse"))
            #expect(ids.contains("nuget.browse.sourceSelector"))
            #expect(ids.contains("nuget.browse.results"))
            #expect(ids.contains("nuget.browse.result.Serilog"))
            #expect(ids.contains("nuget.browse.detail"))
            #expect(ids.contains("nuget.browse.version.4.3.0"))
            #expect(ids.contains("nuget.browse.version.4.2.0"))
            #expect(ids.contains("nuget.browse.install"))

            #expect(text.contains("Search is scoped to nuget.org only"))
            #expect(text.contains("Results from nuget.org"))
            #expect(text.contains("Available version choices"))
            #expect(text.contains("Selected"))
            #expect(text.contains("Currently declared in Harbor.Api"))
            #expect(text.contains("Install into destination project"))
            #expect(text.contains("Harbor.Api · exact version 4.3.0 from nuget.org"))
            #expect(text.contains("Install package…"))
        }
        try nugetAssertDistinctAppearances(NuGetBrowseView(controller: controller), size: size)

        nugetWithHost(NuGetBrowseView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.browse.version.4.2.0", in: helper))
            #expect(controller.selectedBrowseVersion == "4.2.0")

            #expect(nugetPress("nuget.browse.install", in: helper))
            #expect(controller.pendingInstallConfirmation?.packageID == "Serilog")
            #expect(controller.pendingInstallConfirmation?.version == "4.2.0")
        }
    }

    @Test("Browse searching state shows in-progress indicator, empty detail notice, and Cancel button in Dark & Light")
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
            #expect(ids.contains("nuget.browse.cancelSearch"))
            #expect(text.contains("Searching nuget.org for “newtonsoft”…"))
            #expect(text.contains("Partial results are not displayed while a search is in progress."))
            #expect(text.contains("Cancel search"))
        }

        nugetWithHost(NuGetBrowseView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.browse.cancelSearch", in: helper))
        }
        #expect(!backend.cancelledSearchIDs.isEmpty)
        if case .cancelled = controller.browseState {
            // Expected
        } else {
            Issue.record("Expected cancelled browse state, got \(controller.browseState)")
        }
    }

    @Test("Browse non-result feedback states (empty, authFailed, cancelled, sourceUnavailable, error) render distinct copy & actions in Dark & Light")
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
            #expect(text.contains("No matching packages"))
            #expect(text.contains("Clear query"))
            #expect(text.contains("Search nuget.org"))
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
            #expect(text.contains("Discarded before display"))
            #expect(text.contains("Search again"))
        }

        // 4. Source unavailable
        controller.selectedSourceKey = "local-feed"
        controller.search(query: "serilog")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetBrowseView(controller: controller), size: size, appearance: appearance)
            let text = nugetJoinedText(elements)
            #expect(nugetIdentifiers(elements).contains("nuget.browse.state.sourceUnavailable"))
            #expect(text.contains("Source unavailable"))
            #expect(text.contains("Manage sources"))
            #expect(text.contains("Use nuget.org"))
        }

        // Switching to fallback enabled source via action button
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

    // MARK: #104 Updates view (b6gw20 / L1DhIw & s7ut5j / o304H)

    @Test("Updates view shows complete check results, separates Unknown from Up to date, and triggers update preview in Dark & Light")
    func updatesCompleteResultsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .updates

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

        // Idle state first
        let size = CGSize(width: 1096, height: 860)
        let idleElements = nugetAudit(NuGetUpdatesView(controller: controller), size: size)
        #expect(nugetIdentifiers(idleElements).contains("nuget.updates.idle"))
        #expect(nugetJoinedText(idleElements).contains("Check for Updates"))

        // Trigger check -> Checking state
        controller.checkForUpdates()
        let checkingElements = nugetAudit(NuGetUpdatesView(controller: controller), size: size)
        #expect(nugetIdentifiers(checkingElements).contains("nuget.updates.checking"))

        // Complete check
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport(incomplete: false))
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport != nil })

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetUpdatesView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.updates"))
            #expect(ids.contains("nuget.updates.check"))
            #expect(ids.contains("nuget.updates.confirmedTable"))
            #expect(ids.contains("nuget.updates.row.Serilog"))
            #expect(ids.contains("nuget.updates.action.Microsoft.EntityFrameworkCore"))
            #expect(ids.contains("nuget.updates.unknownSection"))
            #expect(ids.contains("nuget.updates.unknownRow.Npgsql"))

            #expect(text.contains("Updates"))
            #expect(text.contains("NuGet SemVer ordering"))
            #expect(text.contains("2 Update available"))
            #expect(text.contains("1 Up to date"))
            #expect(text.contains("1 Unknown"))
            #expect(text.contains("Update…"))
            #expect(text.contains("Up to date"))
            #expect(text.contains("Not compared · kept separate from Up to date"))
        }
        try nugetAssertDistinctAppearances(NuGetUpdatesView(controller: controller), size: size)

        nugetWithHost(NuGetUpdatesView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.updates.action.Microsoft.EntityFrameworkCore", in: helper))
        }
        #expect(controller.pendingUpdateConfirmation == preview)
    }

    @Test("Updates incomplete results show failed feed banner with sanitized URL, Recheck action, and separate Unknown section in Dark & Light")
    func updatesIncompleteResultsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        controller.selectedSection = .updates

        controller.checkForUpdates()
        let reqID = try #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(requestID: reqID, report: nugetSampleUpdateReport(incomplete: true))
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport?.isIncomplete == true })

        var openedConfig: String?
        let size = CGSize(width: 1096, height: 900)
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
            #expect(text.contains("Unknown · feed check failed"))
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

    // MARK: #103, #105, #106, #94 Modal Sheets (YYf1G, n3w5h, dfdo3, bWEoW, oZuQr, TjtoM)

    @Test("Install confirmation, progress, and failed sheets render accurately in Dark & Light and handle actions")
    func installSheetsDarkAndLight() async throws {
        let (controller, backend) = nugetMakeController()
        defer { controller.close() }
        let size = CGSize(width: 1096, height: 820)

        // 1. Install confirmation (YYf1G / nCMmZ)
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
            #expect(text.contains("Cancel"))
            #expect(text.contains("Install"))
        }
        try nugetAssertDistinctAppearances(NuGetSheetsView(controller: controller), size: size)

        // Confirm starts install -> Progress sheet (n3w5h / fgPh0)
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
            #expect(text.contains("Read project and central versions"))
            #expect(text.contains("Write PackageReference to Harbor.Api.csproj"))
            #expect(text.contains("Run restore and verify outcome"))
            #expect(text.contains("Done"))
            #expect(text.contains("In progress"))
            #expect(text.contains("Pending"))
            #expect(text.contains("Not yet installed."))
        }

        // Failed restore outcome (dfdo3 / Y19Is)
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
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.installFailed"))
            #expect(ids.contains("nuget.sheet.installFailed.close"))
            #expect(ids.contains("nuget.sheet.installFailed.retry"))
            #expect(text.contains("Install failed"))
            #expect(text.contains("Serilog 4.3.0 → Harbor.Api"))
            #expect(text.contains("Restore failed · NU1301 (exit code 1)"))
            #expect(text.contains("4.2.0"))
            #expect(!text.contains("secret"))
            #expect(text.contains("Retry Install"))
        }

        // Retry opens confirmation again
        nugetWithHost(NuGetSheetsView(controller: controller), size: size) { helper, _ in
            #expect(nugetPress("nuget.sheet.installFailed.retry", in: helper))
        }
        #expect(controller.pendingInstallConfirmation?.packageID == "Serilog")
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

        // 1. Update confirmation (bWEoW / RcYBI)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.updateConfirm"))
            #expect(ids.contains("nuget.sheet.updateConfirm.cancel"))
            #expect(ids.contains("nuget.sheet.updateConfirm.confirm"))
            #expect(text.contains("Update Microsoft.EntityFrameworkCore to 9.0.4?"))
            #expect(text.contains("Harbor.Api · 9.0.3 → 9.0.4 · from nuget.org"))
            #expect(text.contains("Shared Directory.Packages.props version"))
            #expect(text.contains("Line 12"))
            #expect(text.contains("Affects Harbor.Api and Harbor.Data"))
            #expect(text.contains("Update Package"))
        }

        // Confirm -> fail update -> Failed & refresh recovery sheet (oZuQr / WevS0)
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
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.updateFailed"))
            #expect(ids.contains("nuget.sheet.updateFailed.close"))
            #expect(ids.contains("nuget.sheet.updateFailed.refresh"))
            #expect(text.contains("Update failed"))
            #expect(text.contains("Microsoft.EntityFrameworkCore 9.0.3 → 9.0.4 · Harbor.Api"))
            #expect(text.contains("9.0.3 stays visible; 9.0.4 is unverified until Refresh."))
            #expect(text.contains("Refresh Resolved State"))
        }

        // Refresh Resolved State clears failure and re-inspects project offline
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

        // 1. Remove confirmation (TjtoM / jqUrK)
        #expect(controller.requestRemove(packageID: "Serilog", projectPath: nugetApiPath))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetSheetsView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.removeConfirm"))
            #expect(ids.contains("nuget.sheet.removeConfirm.cancel"))
            #expect(ids.contains("nuget.sheet.removeConfirm.confirm"))
            #expect(text.contains("Remove Serilog from Harbor.Api?"))
            #expect(text.contains("Direct reference 4.2.0 in Harbor.Api.csproj. Other projects are not affected."))
            #expect(text.contains("Remove"))
        }

        // 2. Trigger #94 save guard when dirty workspace files exist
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
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.sheet.saveGuard"))
            #expect(ids.contains("nuget.sheet.saveGuard.cancel"))
            #expect(ids.contains("nuget.sheet.saveGuard.confirm"))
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

    // MARK: Top-level NuGetManagerView & Consolidate

    @Test("NuGetManagerView switches cleanly across all 5 sections including multi-project Consolidate drift and modal overlays in Dark & Light")
    func managerHostAndConsolidateDarkAndLight() throws {
        let (controller, _) = nugetMakeController()
        defer { controller.close() }
        let size = CGSize(width: 1096, height: 860)

        // Consolidate shows Serilog drift (4.2.0 in Harbor.Api vs 4.1.0 in Harbor.Data)
        controller.selectedSection = .consolidate
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = nugetAudit(NuGetManagerView(controller: controller), size: size, appearance: appearance)
            let ids = nugetIdentifiers(elements)
            let text = nugetJoinedText(elements)
            #expect(ids.contains("nuget.manager"))
            #expect(ids.contains("nuget.consolidate"))
            #expect(ids.contains("nuget.consolidate.package.Serilog"))
            #expect(text.contains("Consolidate"))
            #expect(text.contains("Serilog"))
            #expect(text.contains("4.2.0"))
            #expect(text.contains("4.1.0"))
            #expect(text.contains("Harbor.Api"))
            #expect(text.contains("Harbor.Data"))
        }
        try nugetAssertDistinctAppearances(NuGetManagerView(controller: controller), size: size)

        // Modal overlay renders on top of manager view
        controller.selectedSection = .installed
        #expect(controller.requestRemove(packageID: "Serilog", projectPath: nugetApiPath))
        let overlayElements = nugetAudit(NuGetManagerView(controller: controller), size: size)
        #expect(nugetIdentifiers(overlayElements).contains("nuget.sheet.removeConfirm"))
    }
}
