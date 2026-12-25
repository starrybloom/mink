import Foundation
@testable import MinkFeatures
import Testing

// MARK: - Test backend

private final class FakeNuGetSubscriptionToken {
    let id: UInt64

    init(id: UInt64) {
        self.id = id
    }
}

final class FakeNuGetBackend: NuGetBackend, @unchecked Sendable {
    struct SearchCall: Equatable {
        let sourceKey: String
        let query: String
        let includePrerelease: Bool
    }

    struct CheckUpdatesCall: Equatable {
        let projectPath: String
        let includePrerelease: Bool
        let onlySourceKey: String?
    }

    struct PreviewUpdateCall: Equatable {
        let projectPath: String
        let packageID: String
        let targetVersion: String
        let sourceKey: String
    }

    struct FetchDetailsCall: Equatable {
        let sourceKey: String
        let packageID: String
        let version: String
    }

    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (NuGetBackendEvent) -> Void] = [:]
    private var nextTokenID: UInt64 = 1
    private var nextRequestID: UInt64 = 1
    private var nextOperationID: UInt64 = 100
    private var sourcesReportStorage: NuGetSourcesReport
    private var referencesStorage: [String: NuGetProjectReferencesReport]
    private var previewsStorage: [String: NuGetUpdatePreview] = [:]

    private(set) var listSourcesCalls = 0
    private(set) var inspectReferencesCalls: [String] = []
    private(set) var previewUpdateCalls: [PreviewUpdateCall] = []
    private(set) var searchCalls: [SearchCall] = []
    private(set) var cancelledSearchIDs: [UInt64] = []
    private(set) var checkUpdatesCalls: [CheckUpdatesCall] = []
    private(set) var cancelledCheckIDs: [UInt64] = []
    private(set) var installRequests: [NuGetInstallRequest] = []
    private(set) var updateRequests: [NuGetUpdateRequest] = []
    private(set) var batchUpdateRequests: [[NuGetUpdateRequest]] = []
    private(set) var removeRequests: [NuGetRemoveRequest] = []
    private(set) var fetchDetailsCalls: [FetchDetailsCall] = []
    private(set) var cancelledDetailsIDs: [UInt64] = []
    private(set) var unsubscribedTokens: [AnyObject] = []

    init(
        sourcesReport: NuGetSourcesReport = NuGetSourcesReport(),
        referencesByProjectPath: [String: NuGetProjectReferencesReport] = [:]
    ) {
        sourcesReportStorage = sourcesReport
        referencesStorage = referencesByProjectPath
    }

    // MARK: Configuration helpers

    func setSourcesReport(_ report: NuGetSourcesReport) {
        lock.withLock { sourcesReportStorage = report }
    }

    func setReferencesReport(_ report: NuGetProjectReferencesReport) {
        lock.withLock { referencesStorage[report.projectPath] = report }
    }

    func setPreview(_ preview: NuGetUpdatePreview) {
        lock.withLock {
            previewsStorage["\(preview.projectPath)::\(preview.packageID)"] = preview
        }
    }

    func removePreview(projectPath: String, packageID: String) {
        _ = lock.withLock {
            previewsStorage.removeValue(forKey: "\(projectPath)::\(packageID)")
        }
    }

    // MARK: NuGetBackend

    func listSources() -> NuGetSourcesReport {
        lock.withLock {
            listSourcesCalls += 1
            return sourcesReportStorage
        }
    }

    func inspectReferences(projectPath: String) -> NuGetProjectReferencesReport {
        lock.withLock {
            inspectReferencesCalls.append(projectPath)
            return referencesStorage[projectPath] ?? NuGetProjectReferencesReport(
                projectPath: projectPath,
                projectName: (projectPath as NSString).lastPathComponent
                    .replacingOccurrences(of: ".csproj", with: ""),
                targetFrameworks: [],
                managesVersionsCentrally: false,
                centralPackagesFile: nil,
                directReferences: [],
                transitiveDependencies: [],
                error: nil
            )
        }
    }

    func previewUpdate(
        projectPath: String,
        packageID: String,
        targetVersion: String,
        sourceKey: String
    ) -> NuGetUpdatePreview? {
        lock.withLock {
            previewUpdateCalls.append(PreviewUpdateCall(
                projectPath: projectPath,
                packageID: packageID,
                targetVersion: targetVersion,
                sourceKey: sourceKey
            ))
            return previewsStorage["\(projectPath)::\(packageID)"]
        }
    }

    func startSearch(sourceKey: String, query: String, includePrerelease: Bool) -> UInt64 {
        lock.withLock {
            searchCalls.append(SearchCall(
                sourceKey: sourceKey,
                query: query,
                includePrerelease: includePrerelease
            ))
            return allocateRequestID()
        }
    }

    func cancelSearch(requestID: UInt64) {
        lock.withLock {
            cancelledSearchIDs.append(requestID)
        }
    }

    func startCheckUpdates(
        projectPath: String,
        includePrerelease: Bool,
        onlySourceKey: String?
    ) -> UInt64 {
        lock.withLock {
            checkUpdatesCalls.append(CheckUpdatesCall(
                projectPath: projectPath,
                includePrerelease: includePrerelease,
                onlySourceKey: onlySourceKey
            ))
            return allocateRequestID()
        }
    }

    func cancelCheckUpdates(requestID: UInt64) {
        lock.withLock {
            cancelledCheckIDs.append(requestID)
        }
    }

    func startInstall(request: NuGetInstallRequest) -> UInt64 {
        lock.withLock {
            installRequests.append(request)
            return allocateOperationID()
        }
    }

    func startUpdate(request: NuGetUpdateRequest) -> UInt64 {
        lock.withLock {
            updateRequests.append(request)
            return allocateOperationID()
        }
    }

    func startBatchUpdate(requests: [NuGetUpdateRequest]) -> UInt64 {
        lock.withLock {
            batchUpdateRequests.append(requests)
            return allocateOperationID()
        }
    }

    func startRemove(request: NuGetRemoveRequest) -> UInt64 {
        lock.withLock {
            removeRequests.append(request)
            return allocateOperationID()
        }
    }

    func fetchPackageDetails(sourceKey: String, packageID: String, version: String) -> UInt64 {
        lock.withLock {
            fetchDetailsCalls.append(FetchDetailsCall(
                sourceKey: sourceKey,
                packageID: packageID,
                version: version
            ))
            return allocateRequestID()
        }
    }

    func cancelPackageDetails(requestID: UInt64) {
        lock.withLock {
            cancelledDetailsIDs.append(requestID)
        }
    }

    func subscribeEvents(_ handler: @escaping @Sendable (NuGetBackendEvent) -> Void) -> AnyObject {
        lock.withLock {
            let id = nextTokenID
            nextTokenID += 1
            handlers[id] = handler
            return FakeNuGetSubscriptionToken(id: id)
        }
    }

    func unsubscribeEvents(_ token: AnyObject) {
        lock.withLock {
            unsubscribedTokens.append(token)
            if let token = token as? FakeNuGetSubscriptionToken {
                handlers.removeValue(forKey: token.id)
            }
        }
    }

    // MARK: Event emission helpers

    func emit(_ event: NuGetBackendEvent) {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler(event)
        }
    }

    func emitSearch(
        requestID: UInt64,
        sourceKey: String,
        query: String,
        outcome: NuGetSearchOutcome
    ) {
        emit(.searchUpdated(NuGetSearchUpdate(
            requestID: requestID,
            sourceKey: sourceKey,
            query: query,
            outcome: outcome
        )))
    }

    func emitUpdateCheck(requestID: UInt64, report: NuGetUpdateCheckReport) {
        emit(.updateCheckCompleted(requestID: requestID, report: report))
    }

    func emitMutation(_ update: NuGetMutationUpdate) {
        emit(.mutationUpdated(update))
    }

    func emitPackageDetails(
        requestID: UInt64,
        sourceKey: String = "nuget.org",
        packageID: String,
        version: String,
        metadata: NuGetPackageMetadata?,
        error: String? = nil
    ) {
        emit(.packageDetailsLoaded(
            requestID: requestID,
            sourceKey: sourceKey,
            packageID: packageID,
            version: version,
            metadata: metadata,
            error: error
        ))
    }

    private func allocateRequestID() -> UInt64 {
        let id = nextRequestID
        nextRequestID += 1
        return id
    }

    private func allocateOperationID() -> UInt64 {
        let id = nextOperationID
        nextOperationID += 1
        return id
    }
}

final class FakeNuGetToolsProvider: WorkspaceToolsProviding, @unchecked Sendable {
    private let instance: FakeWorkspaceToolsInstance

    init(
        path: String = "/work",
        storageDir: String = "/tmp/mink-nuget-tests",
        trusted: Bool = true
    ) {
        instance = FakeWorkspaceToolsInstance(
            path: path,
            storageDir: storageDir,
            trusted: trusted
        )
    }

    func makeWorkspaceTools(path: String, storageDir: String) -> any WorkspaceToolsInstance {
        instance
    }
}

// MARK: - Fixtures

private let workspacePath = "/work"
private let apiProjectPath = "/work/Harbor.Api/Harbor.Api.csproj"
private let coreProjectPath = "/work/Harbor.Core/Harbor.Core.csproj"

private func sampleProjects() -> [NuGetProjectItem] {
    [
        NuGetProjectItem(name: "Harbor.Api", path: apiProjectPath, frameworks: ["net9.0", "net8.0"]),
        NuGetProjectItem(name: "Harbor.Core", path: coreProjectPath, frameworks: ["net9.0"]),
    ]
}

private func sampleSources() -> NuGetSourcesReport {
    NuGetSourcesReport(
        workspacePath: workspacePath,
        sources: [
            NuGetPackageSource(
                key: "nuget.org",
                displayURL: "https://api.nuget.org/v3/index.json",
                isLocal: false,
                priority: 1,
                status: .enabled,
                scope: .user,
                configFileLabel: "User NuGet.config",
                configFilePath: "/Users/test/.nuget/NuGet/NuGet.Config",
                line: 4,
                hasCredentials: false,
                statusDetail: "Enabled in user NuGet.config."
            ),
            NuGetPackageSource(
                key: "internal",
                displayURL: "https://feed.example.com/v3/index.json",
                isLocal: false,
                priority: 2,
                status: .enabled,
                scope: .workspace,
                configFileLabel: "Workspace NuGet.config",
                configFilePath: "/work/NuGet.config",
                line: 5,
                hasCredentials: true,
                statusDetail: "Enabled in workspace NuGet.config."
            ),
            NuGetPackageSource(
                key: "legacy",
                displayURL: "https://user:secret@legacy.example.com/v3/index.json",
                isLocal: false,
                priority: 3,
                status: .disabled,
                scope: .user,
                configFileLabel: "User NuGet.config",
                configFilePath: "/Users/test/.nuget/NuGet/NuGet.Config",
                line: 6,
                hasCredentials: true,
                statusDetail: "Disabled in user NuGet.config."
            ),
            NuGetPackageSource(
                key: "cleared",
                displayURL: "https://cleared.example.com/v3/index.json",
                isLocal: false,
                priority: nil,
                status: .cleared,
                scope: .user,
                configFileLabel: "User NuGet.config",
                configFilePath: "/Users/test/.nuget/NuGet/NuGet.Config",
                line: 2,
                hasCredentials: false,
                statusDetail: "Cleared by workspace NuGet.config."
            ),
            NuGetPackageSource(
                key: "overridden",
                displayURL: "https://override.example.com/v3/index.json",
                isLocal: false,
                priority: nil,
                status: .overridden,
                scope: .workspace,
                configFileLabel: "Workspace NuGet.config",
                configFilePath: "/work/NuGet.config",
                line: 6,
                hasCredentials: false,
                statusDetail: "Overrides the user source."
            ),
        ],
        malformedEntries: [
            NuGetMalformedSource(
                entryName: "broken",
                reason: "Invalid address https://user:secret@bad.example.com/v3/index.json",
                sanitizedAddress: "https://user:secret@bad.example.com/v3/index.json",
                configFileLabel: "Workspace NuGet.config",
                configFilePath: "/work/NuGet.config",
                line: 9
            ),
        ],
        configFiles: [
            NuGetConfigFileRecord(
                path: "/Users/test/.nuget/NuGet/NuGet.Config",
                displayName: "User NuGet.config",
                scope: .user,
                summary: "3 sources"
            ),
            NuGetConfigFileRecord(
                path: "/work/NuGet.config",
                displayName: "Workspace NuGet.config",
                scope: .workspace,
                summary: "1 source, 1 malformed entry"
            ),
        ]
    )
}

private func makeDirectReference(
    projectPath: String,
    packageID: String,
    authors: String? = "James Newton-King",
    declaredVersion: String? = "12.0.3",
    resolvedVersion: String? = "12.0.3",
    provenance: NuGetVersionProvenance = .inline,
    provenanceDetail: String = "Declared inline in Harbor.Api.csproj.",
    declaredFileName: String = "Harbor.Api.csproj",
    declaredLine: Int? = 24,
    condition: String? = nil,
    isConditionActive: Bool? = nil,
    isCentrallyManaged: Bool = false,
    sharedProjectNames: [String] = [],
    isEditableDirect: Bool = true,
    metadata: NuGetPackageMetadata? = nil
) -> NuGetDirectPackageReference {
    NuGetDirectPackageReference(
        id: "\(projectPath)::\(packageID)",
        packageID: packageID,
        authors: authors,
        declaredVersion: declaredVersion,
        resolvedVersion: resolvedVersion,
        provenance: provenance,
        provenanceDetail: provenanceDetail,
        declaredFilePath: "\(projectPath)/\(declaredFileName)",
        declaredFileName: declaredFileName,
        declaredLine: declaredLine,
        condition: condition,
        isConditionActive: isConditionActive,
        isCentrallyManaged: isCentrallyManaged,
        sharedProjectNames: sharedProjectNames,
        isEditableDirect: isEditableDirect,
        metadata: metadata
    )
}

private func makeTransitiveDependency(
    projectPath: String,
    packageID: String,
    authors: String? = "James Newton-King",
    resolvedVersion: String = "13.0.3",
    requiredBy: String = "Other.Lib",
    requiredByDetail: String? = nil,
    resolutionChain: [String] = ["Harbor.Api", "Other.Lib", "Newtonsoft.Json"],
    metadata: NuGetPackageMetadata? = nil
) -> NuGetTransitiveDependency {
    NuGetTransitiveDependency(
        id: "\(projectPath)::\(packageID)",
        packageID: packageID,
        authors: authors,
        resolvedVersion: resolvedVersion,
        requiredBy: requiredBy,
        requiredByDetail: requiredByDetail ?? "\(requiredBy) requires \(packageID) >= \(resolvedVersion).",
        resolutionChain: resolutionChain,
        metadata: metadata
    )
}

private func makeReferencesReport(
    projectPath: String = apiProjectPath,
    projectName: String = "Harbor.Api",
    direct: [NuGetDirectPackageReference] = [],
    transitive: [NuGetTransitiveDependency] = [],
    managesVersionsCentrally: Bool = false,
    centralPackagesFile: String? = nil,
    error: String? = nil
) -> NuGetProjectReferencesReport {
    NuGetProjectReferencesReport(
        projectPath: projectPath,
        projectName: projectName,
        targetFrameworks: ["net9.0"],
        managesVersionsCentrally: managesVersionsCentrally,
        centralPackagesFile: centralPackagesFile,
        directReferences: direct,
        transitiveDependencies: transitive,
        error: error
    )
}

private func makePreview(
    packageID: String = "Newtonsoft.Json",
    projectPath: String = apiProjectPath,
    projectName: String = "Harbor.Api",
    currentVersion: String = "12.0.3",
    targetVersion: String = "13.0.3",
    sourceKey: String = "nuget.org",
    declarationFileName: String = "Harbor.Api.csproj",
    declarationLine: Int? = 24,
    isSharedCentral: Bool = false,
    affectedProjectNames: [String] = ["Harbor.Api"]
) -> NuGetUpdatePreview {
    NuGetUpdatePreview(
        packageID: packageID,
        projectPath: projectPath,
        projectName: projectName,
        currentVersion: currentVersion,
        targetVersion: targetVersion,
        sourceKey: sourceKey,
        declarationFilePath: "\(projectPath)/\(declarationFileName)",
        declarationFileName: declarationFileName,
        declarationLine: declarationLine,
        isSharedCentral: isSharedCentral,
        affectedProjectNames: affectedProjectNames
    )
}

private func makeUpdateCheckReport(
    projectPath: String = apiProjectPath,
    includePrerelease: Bool = false,
    items: [NuGetPackageUpdateItem],
    failedFeeds: [NuGetFeedCheckFailure] = [],
    checkedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
) -> NuGetUpdateCheckReport {
    NuGetUpdateCheckReport(
        projectPath: projectPath,
        includePrerelease: includePrerelease,
        checkedFeedCount: 2,
        confirmedFeedNames: failedFeeds.isEmpty ? ["nuget.org", "internal"] : ["nuget.org"],
        items: items,
        failedFeeds: failedFeeds,
        checkedAt: checkedAt
    )
}

private func makeUpdateItem(
    projectPath: String = apiProjectPath,
    projectName: String = "Harbor.Api",
    packageID: String = "Newtonsoft.Json",
    installedVersion: String? = "12.0.3",
    latestVersion: String? = "13.0.3",
    status: NuGetUpdateStatus = .updateAvailable,
    statusDetail: String = "Update available",
    sourceKey: String? = "nuget.org",
    isPrerelease: Bool = false
) -> NuGetPackageUpdateItem {
    NuGetPackageUpdateItem(
        id: "\(projectPath)::\(packageID)",
        packageID: packageID,
        authors: "James Newton-King",
        projectPath: projectPath,
        projectName: projectName,
        installedVersion: installedVersion,
        latestVersion: latestVersion,
        status: status,
        statusDetail: statusDetail,
        sourceKey: sourceKey,
        isPrerelease: isPrerelease
    )
}

private func makeSearchPackage(
    packageID: String = "Newtonsoft.Json",
    sourceKey: String = "nuget.org",
    latestVersion: String = "13.0.3"
) -> NuGetSearchPackage {
    NuGetSearchPackage(
        packageID: packageID,
        authors: "James Newton-King",
        description: "Json.NET is a popular high-performance JSON framework for .NET",
        latestVersion: latestVersion,
        availableVersions: [latestVersion, "12.0.3"],
        sourceKey: sourceKey,
        projectURL: "https://www.newtonsoft.com/json",
        licenseExpression: "MIT",
        repositoryURL: "https://github.com/JamesNK/Newtonsoft.Json",
        totalDownloads: 1_000_000
    )
}

@MainActor
private func makeController(
    backend: FakeNuGetBackend,
    workspaceTools: WorkspaceToolsController? = nil,
    projects: [NuGetProjectItem] = sampleProjects()
) -> NuGetController {
    NuGetController(
        workspacePath: workspacePath,
        backend: backend,
        workspaceTools: workspaceTools,
        projects: projects
    )
}

// MARK: - Tests

@Suite("NuGet controller (#100–#106)")
@MainActor
struct NuGetControllerTests {

    // MARK: #100

    @Test("Offline sources resolve from user and workspace config, sanitize credentials, and auto-select the first enabled source")
    func loadSourcesOfflineResolvesAndSanitizesWithoutNetwork() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }

        #expect(controller.selectedSection == .installed)
        #expect(NuGetSection.allCases == [.browse, .installed, .updates, .consolidate, .sources])
        #expect(controller.selectedProjectPath == nil)
        #expect(controller.sourcesReport == nil)

        controller.loadSourcesOffline()

        #expect(backend.listSourcesCalls == 1)
        #expect(backend.searchCalls.isEmpty)
        #expect(backend.checkUpdatesCalls.isEmpty)
        #expect(controller.selectedSourceKey == "nuget.org")
        #expect(controller.selectedSource?.status == .enabled)

        let report = controller.sourcesReport
        #expect(report?.workspacePath == workspacePath)
        #expect(report?.sources.count == 5)
        #expect(report?.configFiles.count == 2)
        #expect(report?.malformedEntries.count == 1)
        #expect(report?.sources.map(\.status) == [.enabled, .enabled, .disabled, .cleared, .overridden])

        let legacy = report?.sources.first { $0.key == "legacy" }
        #expect(legacy?.displayURL == "https://legacy.example.com/v3/index.json")
        #expect(legacy?.displayURL.contains("secret") == false)
        #expect(legacy?.hasCredentials == true)

        let malformed = report?.malformedEntries.first
        #expect(malformed?.sanitizedAddress == "https://bad.example.com/v3/index.json")
        #expect(malformed?.sanitizedAddress?.contains("secret") == false)
        #expect(malformed?.reason.contains("secret") == false)

        // A valid enabled selection survives an offline reload.
        controller.selectedSourceKey = "internal"
        controller.loadSourcesOffline()
        #expect(controller.selectedSourceKey == "internal")

        // An invalid or disabled selection is replaced by the first enabled source.
        controller.selectedSourceKey = "cleared"
        controller.loadSourcesOffline()
        #expect(controller.selectedSourceKey == "nuget.org")
        #expect(backend.listSourcesCalls == 3)
        #expect(backend.searchCalls.isEmpty)
    }

    // MARK: #101

    @Test("Offline references stay independent per project and expose the empty state for projects with no direct references")
    func loadReferencesOfflineKeepsProjectsIndependent() async {
        let apiDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            provenance: .centralInherited,
            provenanceDetail: "Version comes from Directory.Packages.props.",
            declaredFileName: "Directory.Packages.props",
            declaredLine: 12,
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let apiTransitive = makeTransitiveDependency(
            projectPath: apiProjectPath,
            packageID: "System.Text.Json",
            resolvedVersion: "8.0.4",
            requiredBy: "Other.Lib",
            resolutionChain: ["Harbor.Api", "Other.Lib", "System.Text.Json"]
        )
        let coreDirect = makeDirectReference(
            projectPath: coreProjectPath,
            packageID: "Serilog",
            authors: "Serilog Contributors",
            declaredVersion: "4.0.0",
            resolvedVersion: "4.0.0",
            provenance: .conditional,
            provenanceDetail: "Conditional on net9.0.",
            declaredFileName: "Harbor.Core.csproj",
            declaredLine: 18,
            condition: "'$(TargetFramework)' == 'net9.0'",
            isConditionActive: true
        )
        let backend = FakeNuGetBackend(referencesByProjectPath: [
            apiProjectPath: makeReferencesReport(
                projectPath: apiProjectPath,
                projectName: "Harbor.Api",
                direct: [apiDirect],
                transitive: [apiTransitive],
                managesVersionsCentrally: true,
                centralPackagesFile: "/work/Directory.Packages.props"
            ),
            coreProjectPath: makeReferencesReport(
                projectPath: coreProjectPath,
                projectName: "Harbor.Core",
                direct: [coreDirect],
                transitive: []
            ),
            "/work/Harbor.Empty/Harbor.Empty.csproj": makeReferencesReport(
                projectPath: "/work/Harbor.Empty/Harbor.Empty.csproj",
                projectName: "Harbor.Empty",
                direct: [],
                transitive: []
            ),
        ])
        let controller = makeController(backend: backend)
        defer { controller.close() }

        controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        controller.selectedProjectPath = apiProjectPath
        #expect(backend.searchCalls.isEmpty)
        #expect(backend.checkUpdatesCalls.isEmpty)
        #expect(controller.directReferences.map(\.packageID) == ["Newtonsoft.Json"])
        #expect(controller.transitiveDependencies.map(\.packageID) == ["System.Text.Json"])
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first == apiDirect)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.transitiveDependencies.first == apiTransitive)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.managesVersionsCentrally == true)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.centralPackagesFile == "/work/Directory.Packages.props")
        #expect(controller.isSelectedProjectEmpty == false)

        controller.loadReferencesOffline(forProjectPath: coreProjectPath)
        controller.selectedProjectPath = coreProjectPath
        #expect(controller.directReferences.map(\.packageID) == ["Serilog"])
        #expect(controller.directReferences.first?.provenance == .conditional)
        #expect(controller.directReferences.first?.isConditionActive == true)
        #expect(controller.isSelectedProjectEmpty == false)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.map(\.packageID) == ["Newtonsoft.Json"])

        controller.selectedProjectPath = "/work/Harbor.Empty/Harbor.Empty.csproj"
        controller.loadReferencesOffline(forProjectPath: "/work/Harbor.Empty/Harbor.Empty.csproj")
        #expect(controller.directReferences.isEmpty)
        #expect(controller.isSelectedProjectEmpty == true)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.count == 1)
    }

    // MARK: #102

    @Test("Search contacts only the selected enabled source and maps results with selection")
    func searchContactsOnlySelectedSource() async throws {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }

        controller.loadSourcesOffline()
        controller.selectedSourceKey = "internal"
        controller.search(query: "newtonsoft")

        #expect(backend.searchCalls == [FakeNuGetBackend.SearchCall(
            sourceKey: "internal",
            query: "newtonsoft",
            includePrerelease: false
        )])
        let requestID = try #require(controller.activeSearchRequestID)
        #expect(controller.browseState == .searching(
            requestID: requestID,
            sourceKey: "internal",
            query: "newtonsoft"
        ))

        let package = makeSearchPackage(sourceKey: "internal")
        backend.emitSearch(
            requestID: requestID,
            sourceKey: "internal",
            query: "newtonsoft",
            outcome: .results(packages: [package], totalHits: 7)
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        #expect(controller.browseState == .results(
            sourceKey: "internal",
            query: "newtonsoft",
            packages: [package],
            totalHits: 7
        ))
        #expect(controller.browsePackages == [package])

        controller.selectBrowsePackage(id: "Newtonsoft.Json")
        #expect(controller.selectedBrowsePackageID == "Newtonsoft.Json")
        #expect(controller.selectedBrowseVersion == "13.0.3")
        controller.selectBrowseVersion("12.0.3")
        #expect(controller.selectedBrowseVersion == "12.0.3")
    }

    @Test("Empty, auth failure, error, cancelled, and disabled-source search states stay distinct")
    func searchStatesRemainDistinct() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()

        // Empty
        controller.search(query: "zzzz-no-match")
        let emptyID = controller.activeSearchRequestID!
        backend.emitSearch(
            requestID: emptyID,
            sourceKey: "nuget.org",
            query: "zzzz-no-match",
            outcome: .empty
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        #expect(controller.browseState == .empty(sourceKey: "nuget.org", query: "zzzz-no-match"))

        // Auth failure (sanitized)
        controller.search(query: "private")
        let authID = controller.activeSearchRequestID!
        backend.emitSearch(
            requestID: authID,
            sourceKey: "nuget.org",
            query: "private",
            outcome: .authFailed(
                sanitizedURL: "https://user:secret@private.example.com/v3/index.json?api_key=abc123",
                message: "401 for https://user:secret@private.example.com/v3/index.json?api_key=abc123"
            )
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        guard case let .authFailed(sourceKey, query, sanitizedURL, message) = controller.browseState else {
            Issue.record("Expected authFailed state, got \(controller.browseState)")
            return
        }
        #expect(sourceKey == "nuget.org")
        #expect(query == "private")
        #expect(sanitizedURL == "https://private.example.com/v3/index.json?api_key=[redacted]")
        #expect(sanitizedURL.contains("secret") == false)
        #expect(sanitizedURL.contains("abc123") == false)
        #expect(message.contains("secret") == false)
        #expect(message.contains("abc123") == false)

        // Error
        controller.search(query: "timeout")
        let errorID = controller.activeSearchRequestID!
        backend.emitSearch(
            requestID: errorID,
            sourceKey: "nuget.org",
            query: "timeout",
            outcome: .failed(message: "The operation timed out for https://user:secret@feed.example.com/v3/index.json")
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        guard case let .error(sourceKey2, query2, message2) = controller.browseState else {
            Issue.record("Expected error state, got \(controller.browseState)")
            return
        }
        #expect(sourceKey2 == "nuget.org")
        #expect(query2 == "timeout")
        #expect(message2.contains("secret") == false)

        // Explicit cancel
        controller.search(query: "cancel-me")
        let cancelID = controller.activeSearchRequestID!
        controller.selectBrowsePackage(id: "Newtonsoft.Json")
        controller.cancelSearch()
        #expect(backend.cancelledSearchIDs.contains(cancelID))
        #expect(controller.activeSearchRequestID == nil)
        #expect(controller.selectedBrowsePackageID == nil)
        #expect(controller.selectedBrowseVersion == nil)
        #expect(controller.browseState == .cancelled(sourceKey: "nuget.org", query: "cancel-me"))

        // Late results after cancel are discarded.
        backend.emitSearch(
            requestID: cancelID,
            sourceKey: "nuget.org",
            query: "cancel-me",
            outcome: .results(packages: [makeSearchPackage()], totalHits: 1)
        )
        #expect(controller.browseState == .cancelled(sourceKey: "nuget.org", query: "cancel-me"))

        // Disabled source transitions directly to sourceUnavailable without backend search.
        let callsBefore = backend.searchCalls.count
        controller.selectedSourceKey = "legacy"
        controller.search(query: "anything")
        #expect(backend.searchCalls.count == callsBefore)
        guard case let .sourceUnavailable(sourceKey, reason) = controller.browseState else {
            Issue.record("Expected sourceUnavailable state, got \(controller.browseState)")
            return
        }
        #expect(sourceKey == "legacy")
        #expect(!reason.isEmpty)
    }

    @Test("Switching source or query cancels the active search and discards late results from older request IDs")
    func staleSearchResultsAreDiscarded() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()

        controller.search(query: "newtonsoft")
        let firstID = controller.activeSearchRequestID!
        let firstPackage = makeSearchPackage(sourceKey: "nuget.org", latestVersion: "13.0.3")
        backend.emitSearch(
            requestID: firstID,
            sourceKey: "nuget.org",
            query: "newtonsoft",
            outcome: .results(packages: [firstPackage], totalHits: 1)
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        controller.selectBrowsePackage(id: "Newtonsoft.Json")
        #expect(controller.selectedBrowsePackageID == "Newtonsoft.Json")

        // Starting a new query clears the previous selection and starts a new request.
        controller.search(query: "serilog")
        let secondID = controller.activeSearchRequestID!
        #expect(secondID != firstID)
        #expect(controller.selectedBrowsePackageID == nil)
        #expect(controller.selectedBrowseVersion == nil)

        // A late result from the older request is discarded.
        backend.emitSearch(
            requestID: firstID,
            sourceKey: "nuget.org",
            query: "newtonsoft",
            outcome: .results(packages: [firstPackage], totalHits: 1)
        )
        #expect(controller.browseState == .searching(
            requestID: secondID,
            sourceKey: "nuget.org",
            query: "serilog"
        ))

        // Changing the query while a request is in flight cancels it.
        controller.search(query: "polly")
        let thirdID = controller.activeSearchRequestID!
        #expect(thirdID != secondID)
        #expect(backend.cancelledSearchIDs.contains(secondID))
        #expect(controller.browseState == .searching(
            requestID: thirdID,
            sourceKey: "nuget.org",
            query: "polly"
        ))
        backend.emitSearch(
            requestID: secondID,
            sourceKey: "nuget.org",
            query: "serilog",
            outcome: .results(packages: [firstPackage], totalHits: 1)
        )
        #expect(controller.browseState == .searching(
            requestID: thirdID,
            sourceKey: "nuget.org",
            query: "polly"
        ))

        // Switching source cancels the active request and clears selection.
        controller.selectBrowsePackage(id: "Newtonsoft.Json")
        controller.selectBrowseVersion("12.0.3")
        controller.selectedSourceKey = "internal"
        #expect(backend.cancelledSearchIDs.contains(thirdID))
        #expect(controller.activeSearchRequestID == nil)
        #expect(controller.selectedBrowsePackageID == nil)
        #expect(controller.selectedBrowseVersion == nil)
        #expect(controller.browseState == .cancelled(sourceKey: "nuget.org", query: "polly"))

        // Late events for the old source/query are discarded.
        backend.emitSearch(
            requestID: thirdID,
            sourceKey: "nuget.org",
            query: "polly",
            outcome: .results(packages: [firstPackage], totalHits: 1)
        )
        #expect(controller.browseState == .cancelled(sourceKey: "nuget.org", query: "polly"))

        // A fresh search on the new source works, and still ignores old request IDs.
        controller.search(query: "newtonsoft")
        let fourthID = controller.activeSearchRequestID!
        #expect(backend.searchCalls.last == FakeNuGetBackend.SearchCall(
            sourceKey: "internal",
            query: "newtonsoft",
            includePrerelease: false
        ))
        backend.emitSearch(
            requestID: thirdID,
            sourceKey: "nuget.org",
            query: "polly",
            outcome: .results(packages: [firstPackage], totalHits: 1)
        )
        #expect(controller.browseState == .searching(
            requestID: fourthID,
            sourceKey: "internal",
            query: "newtonsoft"
        ))
        let internalPackage = makeSearchPackage(sourceKey: "internal", latestVersion: "14.0.0")
        backend.emitSearch(
            requestID: fourthID,
            sourceKey: "internal",
            query: "newtonsoft",
            outcome: .results(packages: [internalPackage], totalHits: 1)
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        #expect(controller.browseState == .results(
            sourceKey: "internal",
            query: "newtonsoft",
            packages: [internalPackage],
            totalHits: 1
        ))
    }

    @Test("Search waits for workspace trust and resumes once trust is granted")
    func searchRespectsWorkspaceTrust() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let provider = FakeNuGetToolsProvider(trusted: false)
        let tools = WorkspaceToolsController(
            workspacePath: workspacePath,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-nuget-trust-search",
            provider: provider,
            probesAutomatically: false
        )
        defer { tools.close() }
        await tools.ensureTrustLoaded()
        #expect(!tools.isTrusted)

        let controller = makeController(backend: backend, workspaceTools: tools)
        defer { controller.close() }
        tools.onTrustChange = { [weak controller] in
            controller?.workspaceTrustDidChange()
        }
        controller.loadSourcesOffline()

        controller.search(query: "newtonsoft")
        #expect(backend.searchCalls.isEmpty)
        #expect(controller.pendingActionAfterTrust == .search(
            sourceKey: "nuget.org",
            query: "newtonsoft",
            includePrerelease: false
        ))
        #expect(tools.isTrustPromptPresented)

        await tools.grantPendingTrust()
        #expect(backend.searchCalls.count == 1)
        #expect(controller.pendingActionAfterTrust == nil)
        #expect(controller.activeSearchRequestID != nil)
    }

    // MARK: #103

    @Test("Install confirmation names the package, version, source, and destination, and cancel touches nothing")
    func installConfirmationAndCancel() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        let opened = controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        )
        #expect(opened)
        #expect(controller.pendingInstallConfirmation == NuGetInstallConfirmation(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            destinationProjectPath: apiProjectPath,
            destinationProjectName: "Harbor.Api",
            destinationProjectFileName: "Harbor.Api.csproj",
            isCentrallyManaged: false
        ))
        #expect(backend.installRequests.isEmpty)
        #expect(controller.activeInstallProgress == nil)

        controller.cancelInstallConfirmation()
        #expect(controller.pendingInstallConfirmation == nil)
        #expect(backend.installRequests.isEmpty)
        #expect(controller.activeInstallProgress == nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.isEmpty == true)
    }

    @Test("Confirm install aborts without mutation if the destination project changed or disappeared")
    func confirmInstallValidatesDestinationProject() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.selectedProjectPath = coreProjectPath
        controller.confirmInstall()

        #expect(backend.installRequests.isEmpty)
        #expect(controller.pendingInstallConfirmation == nil)
        #expect(controller.activeInstallProgress == nil)
        #expect(controller.installFailure?.summary.contains("changed") == true)
        #expect(controller.installFailure?.fileWasWritten == false)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.isEmpty == true)

        // Destination project no longer exists in the project list.
        controller.selectedProjectPath = nil
        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.projects = [NuGetProjectItem(name: "Harbor.Core", path: coreProjectPath, frameworks: ["net9.0"])]
        controller.confirmInstall()

        #expect(backend.installRequests.isEmpty)
        #expect(controller.pendingInstallConfirmation == nil)
        #expect(controller.installFailure != nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.isEmpty == true)

        // Destination project metadata changed after confirmation review.
        controller.projects = sampleProjects()
        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.projects = [
            NuGetProjectItem(name: "Harbor.Api", path: apiProjectPath, frameworks: ["net8.0"]),
            NuGetProjectItem(name: "Harbor.Core", path: coreProjectPath, frameworks: ["net9.0"]),
        ]
        controller.confirmInstall()
        #expect(backend.installRequests.isEmpty)
        #expect(controller.pendingInstallConfirmation == nil)
        #expect(controller.installFailure != nil)
    }

    @Test("Install save guard blocks mutation until dirty workspace files are saved or the guard is cancelled")
    func installSaveGuardBlocksUntilSaved() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "untitled",
                    path: nil,
                    displayName: "Untitled.cs",
                    relativeDetail: "unsaved changes",
                    isUntitled: true
                ),
                BuildRunDirtyDocument(
                    id: "external",
                    path: "/other/External.cs",
                    displayName: "External.cs",
                    relativeDetail: "unsaved changes",
                    isUntitled: false
                ),
                BuildRunDirtyDocument(
                    id: "workspace",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
            ]
        }

        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.confirmInstall()

        let guardState = try! #require(controller.saveGuardState)
        guard case let .confirm(action, affectedFiles, summary, isSaving) = guardState else {
            Issue.record("Expected confirm save guard, got \(guardState)")
            return
        }
        #expect(action == .install)
        #expect(affectedFiles.map(\.displayName) == ["Order.cs"])
        #expect(!summary.isEmpty)
        #expect(isSaving == false)
        #expect(backend.installRequests.isEmpty)
        #expect(controller.activeInstallProgress == nil)

        // Cancel leaves the project untouched.
        controller.cancelSaveGuard()
        #expect(controller.saveGuardState == nil)
        #expect(controller.pendingInstallConfirmation == nil)
        #expect(backend.installRequests.isEmpty)

        // Confirm again, then save & continue starts the install.
        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.confirmInstall()
        #expect(controller.saveGuardState != nil)
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }
        await controller.confirmSaveAffectedAndContinue()

        #expect(savedPaths == ["/work/Harbor.Api/Order.cs"])
        #expect(controller.saveGuardState == nil)
        #expect(backend.installRequests.count == 1)
        #expect(backend.installRequests[0] == NuGetInstallRequest(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            destinationProjectPath: apiProjectPath,
            destinationProjectName: "Harbor.Api",
            destinationProjectFileName: "Harbor.Api.csproj",
            isCentrallyManaged: false
        ))
        #expect(controller.activeInstallProgress?.packageID == "Newtonsoft.Json")
        #expect(controller.activeInstallProgress?.version == "13.0.3")
        #expect(controller.activeInstallProgress?.readStep == .pending)
        #expect(controller.activeInstallProgress?.writeStep == .pending)
        #expect(controller.activeInstallProgress?.restoreStep == .pending)
    }

    @Test("A failed save keeps install blocked and retry starts it once saving succeeds")
    func failedInstallSaveCanBeRetried() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "one",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
                BuildRunDirtyDocument(
                    id: "two",
                    path: "/work/Harbor.Api/OrderService.cs",
                    displayName: "OrderService.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        var failing = true
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            if failing && path.hasSuffix("OrderService.cs") {
                return .failed(reason: "Write failed · Permission denied")
            }
            return .saved
        }

        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.confirmInstall()
        await controller.confirmSaveAffectedAndContinue()

        guard case let .saveFailed(action, failedFile, cause, savedFileNames, remainingFiles, isRetrying) = controller.saveGuardState else {
            Issue.record("Expected saveFailed state, got \(String(describing: controller.saveGuardState))")
            return
        }
        #expect(action == .install)
        #expect(failedFile.displayName == "OrderService.cs")
        #expect(cause == "Write failed · Permission denied")
        #expect(savedFileNames == ["Order.cs"])
        #expect(remainingFiles.map(\.displayName) == ["OrderService.cs"])
        #expect(isRetrying == false)
        #expect(backend.installRequests.isEmpty)

        failing = false
        await controller.retryFailedSaves()
        #expect(controller.saveGuardState == nil)
        #expect(backend.installRequests.count == 1)
        #expect(savedPaths == [
            "/work/Harbor.Api/Order.cs",
            "/work/Harbor.Api/OrderService.cs",
            "/work/Harbor.Api/OrderService.cs",
        ])
    }

    @Test("Install progress failure reports observed outcome without faking an installed reference")
    func installFailureDoesNotFakeInstalledState() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let existingReference = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3"
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [existingReference]
        ))
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.confirmInstall()
        let operationID = try! #require(controller.activeInstallProgress?.operationID)

        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .install,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .inProgress,
            restoreStep: .pending,
            outcome: .inProgress
        ))
        #expect(await waitForWorkspaceToolsCondition {
            controller.activeInstallProgress?.readStep == .done
        })
        #expect(controller.activeInstallProgress?.writeStep == .inProgress)
        #expect(controller.activeInstallProgress?.restoreStep == .pending)

        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .install,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .failed,
            outcome: .failed(
                summary: "Restore failed for https://user:secret@feed.example.com/v3/index.json?api_key=abc123",
                detail: "401 Unauthorized from https://user:secret@feed.example.com/v3/index.json?api_key=abc123",
                fileWasWritten: true,
                priorVerifiedVersion: "12.0.3"
            )
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeInstallProgress == nil })

        #expect(controller.installFailure?.packageID == "Newtonsoft.Json")
        #expect(controller.installFailure?.version == "13.0.3")
        #expect(controller.installFailure?.sourceKey == "nuget.org")
        #expect(controller.installFailure?.destinationProjectPath == apiProjectPath)
        #expect(controller.installFailure?.destinationProjectName == "Harbor.Api")
        #expect(controller.installFailure?.fileWasWritten == true)
        #expect(controller.installFailure?.priorVerifiedVersion == "12.0.3")
        #expect(controller.installFailure?.summary.contains("secret") == false)
        #expect(controller.installFailure?.summary.contains("abc123") == false)
        #expect(controller.installFailure?.detail.contains("secret") == false)
        #expect(controller.installFailure?.detail.contains("abc123") == false)

        // No unverified version was added to the project references.
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.count == 1)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "12.0.3")
    }

    @Test("Verified install success clears progress and refreshes references from disk")
    func installSuccessRefreshesReferences() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: []
        ))
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        #expect(controller.requestInstall(
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            destinationProjectPath: apiProjectPath
        ))
        controller.confirmInstall()
        let operationID = try! #require(controller.activeInstallProgress?.operationID)
        let inspectCountBefore = backend.inspectReferencesCalls.count

        let installed = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3"
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [installed]
        ))
        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .install,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .done,
            outcome: .succeeded
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeInstallProgress == nil })

        #expect(controller.installFailure == nil)
        #expect(backend.inspectReferencesCalls.count == inspectCountBefore + 1)
        #expect(backend.inspectReferencesCalls.last == apiProjectPath)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.map(\.packageID) == ["Newtonsoft.Json"])
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        #expect(controller.directReferences.map(\.packageID) == ["Newtonsoft.Json"])
    }

    // MARK: #104

    @Test("Manual update checks respect includePrerelease, keep statuses separate, report partial feed failures, and never mutate projects")
    func checkForUpdatesKeepsStatusesSeparate() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [
                makeDirectReference(projectPath: apiProjectPath, packageID: "Newtonsoft.Json"),
                makeDirectReference(projectPath: apiProjectPath, packageID: "Serilog", declaredVersion: "4.0.0", resolvedVersion: "4.0.0"),
                makeDirectReference(projectPath: apiProjectPath, packageID: "Mystery.Lib", declaredVersion: "1.0.0", resolvedVersion: "1.0.0"),
            ]
        ))
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        controller.includePrerelease = true

        controller.checkForUpdates()
        #expect(backend.checkUpdatesCalls.count == 1)
        #expect(backend.checkUpdatesCalls[0] == FakeNuGetBackend.CheckUpdatesCall(
            projectPath: apiProjectPath,
            includePrerelease: true,
            onlySourceKey: nil
        ))
        let requestID = try! #require(controller.activeUpdateCheckRequestID)
        #expect(controller.isCheckingUpdates)

        let updateItem = makeUpdateItem(
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3",
            status: .updateAvailable,
            statusDetail: "13.0.3 is available",
            isPrerelease: false
        )
        let currentItem = makeUpdateItem(
            packageID: "Serilog",
            installedVersion: "4.0.0",
            latestVersion: "4.0.0",
            status: .upToDate,
            statusDetail: "Up to date"
        )
        let unknownItem = makeUpdateItem(
            packageID: "Mystery.Lib",
            installedVersion: "1.0.0",
            latestVersion: nil,
            status: .unknown,
            statusDetail: "No stable source reported this package",
            sourceKey: "internal"
        )
        let failure = NuGetFeedCheckFailure(
            sourceKey: "internal",
            sanitizedURL: "https://user:secret@feed.example.com/v3/index.json",
            message: "403 Forbidden for https://user:secret@feed.example.com/v3/index.json"
        )
        let report = makeUpdateCheckReport(
            projectPath: apiProjectPath,
            includePrerelease: true,
            items: [updateItem, currentItem, unknownItem],
            failedFeeds: [failure]
        )
        backend.emitUpdateCheck(requestID: requestID, report: report)
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        #expect(!controller.isCheckingUpdates)

        #expect(controller.updateCheckReport?.projectPath == apiProjectPath)
        #expect(controller.updateCheckReport?.includePrerelease == true)
        #expect(controller.updateCheckReport?.checkedFeedCount == 2)
        #expect(controller.updateCheckReport?.confirmedFeedNames == ["nuget.org"])
        #expect(controller.updateCheckReport?.updateAvailableItems.map(\.packageID) == ["Newtonsoft.Json"])
        #expect(controller.updateCheckReport?.upToDateItems.map(\.packageID) == ["Serilog"])
        #expect(controller.updateCheckReport?.unknownItems.map(\.packageID) == ["Mystery.Lib"])
        #expect(controller.updateCheckReport?.isIncomplete == true)
        #expect(controller.updateCheckReport?.failedFeeds.count == 1)
        #expect(controller.updateCheckReport?.failedFeeds.first?.sanitizedURL == "https://feed.example.com/v3/index.json")
        #expect(controller.updateCheckReport?.failedFeeds.first?.message.contains("secret") == false)

        // Checking for updates never mutates any project.
        #expect(backend.installRequests.isEmpty)
        #expect(backend.updateRequests.isEmpty)
        #expect(backend.removeRequests.isEmpty)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.count == 3)
    }

    @Test("Rechecking one failed feed calls the backend with onlySourceKey and respects trust")
    func recheckFailedFeedAndTrustGate() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let provider = FakeNuGetToolsProvider(trusted: false)
        let tools = WorkspaceToolsController(
            workspacePath: workspacePath,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-nuget-trust-updates",
            provider: provider,
            probesAutomatically: false
        )
        defer { tools.close() }
        await tools.ensureTrustLoaded()

        let controller = makeController(backend: backend, workspaceTools: tools)
        defer { controller.close() }
        tools.onTrustChange = { [weak controller] in
            controller?.workspaceTrustDidChange()
        }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.includePrerelease = true

        controller.checkForUpdates()
        #expect(backend.checkUpdatesCalls.isEmpty)
        #expect(controller.pendingActionAfterTrust == .checkUpdates(
            projectPath: apiProjectPath,
            includePrerelease: true
        ))
        #expect(tools.isTrustPromptPresented)
        controller.cancelPendingActionAfterTrust()
        #expect(controller.pendingActionAfterTrust == nil)

        // Rechecking a failed feed is also trust-gated while the workspace is untrusted.
        controller.recheckFailedFeed(sourceKey: "internal")
        #expect(backend.checkUpdatesCalls.isEmpty)
        #expect(controller.pendingActionAfterTrust == .recheckFailedFeed(
            sourceKey: "internal",
            projectPath: apiProjectPath,
            includePrerelease: true
        ))

        // Granting trust resumes the queued recheck with onlySourceKey.
        await tools.grantPendingTrust()
        #expect(backend.checkUpdatesCalls == [FakeNuGetBackend.CheckUpdatesCall(
            projectPath: apiProjectPath,
            includePrerelease: true,
            onlySourceKey: "internal"
        )])
        let requestID = try! #require(controller.activeUpdateCheckRequestID)

        let item = makeUpdateItem(
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3",
            status: .updateAvailable,
            statusDetail: "13.0.3 is available"
        )
        let report = makeUpdateCheckReport(
            projectPath: apiProjectPath,
            includePrerelease: true,
            items: [item],
            failedFeeds: []
        )
        backend.emitUpdateCheck(requestID: requestID, report: report)
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        #expect(controller.updateCheckReport?.isIncomplete == false)
        #expect(controller.updateCheckReport?.updateAvailableItems.count == 1)
    }

    @Test("Stale update check completions from older request IDs or other projects are discarded")
    func staleUpdateCheckEventsAreDiscarded() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath

        controller.checkForUpdates()
        let firstID = try! #require(controller.activeUpdateCheckRequestID)

        controller.selectedProjectPath = coreProjectPath
        #expect(backend.cancelledCheckIDs.contains(firstID))
        #expect(controller.activeUpdateCheckRequestID == nil)
        controller.checkForUpdates()
        let secondID = try! #require(controller.activeUpdateCheckRequestID)
        #expect(secondID != firstID)
        #expect(backend.cancelledCheckIDs.contains(firstID))

        let apiReport = makeUpdateCheckReport(
            projectPath: apiProjectPath,
            items: [makeUpdateItem(projectPath: apiProjectPath)]
        )
        backend.emitUpdateCheck(requestID: firstID, report: apiReport)
        #expect(controller.activeUpdateCheckRequestID == secondID)
        #expect(controller.updateCheckReport == nil)

        // Matching request ID but a different project is stale too.
        backend.emitUpdateCheck(requestID: secondID, report: apiReport)
        #expect(controller.activeUpdateCheckRequestID == secondID)
        #expect(controller.updateCheckReport == nil)

        let coreItem = makeUpdateItem(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            packageID: "Serilog",
            installedVersion: "3.1.1",
            latestVersion: "4.0.0",
            status: .updateAvailable
        )
        let coreReport = makeUpdateCheckReport(
            projectPath: coreProjectPath,
            items: [coreItem]
        )
        backend.emitUpdateCheck(requestID: secondID, report: coreReport)
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        #expect(controller.updateCheckReport == coreReport)
    }

    // MARK: #105

    @Test("Update confirmation previews exact declaration scope and cancel mutates nothing")
    func updateConfirmationPreviewAndCancel() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let preview = makePreview(
            declarationFileName: "Directory.Packages.props",
            declarationLine: 42,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        backend.setPreview(preview)
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        let opened = controller.requestUpdate(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            targetVersion: "13.0.3",
            sourceKey: "nuget.org"
        )
        #expect(opened)
        #expect(backend.previewUpdateCalls == [FakeNuGetBackend.PreviewUpdateCall(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            targetVersion: "13.0.3",
            sourceKey: "nuget.org"
        )])
        #expect(controller.pendingUpdateConfirmation == preview)
        #expect(controller.pendingUpdateConfirmation?.isSharedCentral == true)
        #expect(controller.pendingUpdateConfirmation?.affectedProjectNames == ["Harbor.Api", "Harbor.Core"])
        #expect(controller.pendingUpdateConfirmation?.declarationLine == 42)
        #expect(backend.updateRequests.isEmpty)

        controller.cancelUpdateConfirmation()
        #expect(controller.pendingUpdateConfirmation == nil)
        #expect(backend.updateRequests.isEmpty)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.isEmpty == true)

        // Missing preview opens no confirmation.
        backend.removePreview(projectPath: apiProjectPath, packageID: "Newtonsoft.Json")
        let unavailable = controller.requestUpdate(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            targetVersion: "13.0.3",
            sourceKey: "nuget.org"
        )
        #expect(!unavailable)
        #expect(controller.pendingUpdateConfirmation == nil)
        #expect(backend.updateRequests.isEmpty)
    }

    @Test("Confirm update runs the save guard and updates references plus the update check list on verified success")
    func updateSuccessRefreshesReferencesAndUpdateList() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let oldReference = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3"
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [oldReference]
        ))
        let preview = makePreview()
        backend.setPreview(preview)

        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        controller.checkForUpdates()
        let checkID = try! #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(
            requestID: checkID,
            report: makeUpdateCheckReport(
                projectPath: apiProjectPath,
                items: [makeUpdateItem(
                    installedVersion: "12.0.3",
                    latestVersion: "13.0.3",
                    status: .updateAvailable,
                    statusDetail: "13.0.3 is available"
                )]
            )
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        #expect(controller.updateCheckReport?.updateAvailableItems.count == 1)

        #expect(controller.requestUpdate(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            targetVersion: "13.0.3",
            sourceKey: "nuget.org"
        ))
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "props",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        controller.confirmUpdate()
        #expect(backend.updateRequests.isEmpty)
        guard case let .confirm(action, _, _, _) = controller.saveGuardState else {
            Issue.record("Expected update save guard, got \(String(describing: controller.saveGuardState))")
            return
        }
        #expect(action == .update)

        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }
        await controller.confirmSaveAffectedAndContinue()

        #expect(savedPaths == ["/work/Harbor.Api/Order.cs"])
        #expect(controller.saveGuardState == nil)
        #expect(backend.updateRequests.count == 1)
        #expect(backend.updateRequests[0] == NuGetUpdateRequest(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            currentVersion: "12.0.3",
            targetVersion: "13.0.3",
            sourceKey: "nuget.org",
            declarationFilePath: "\(apiProjectPath)/Harbor.Api.csproj",
            declarationFileName: "Harbor.Api.csproj",
            declarationLine: 24,
            isSharedCentral: false,
            affectedProjectNames: ["Harbor.Api"]
        ))
        let operationID = try! #require(controller.activeUpdateOperation?.operationID)

        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .update,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .inProgress,
            restoreStep: .pending,
            outcome: .inProgress
        ))
        #expect(await waitForWorkspaceToolsCondition {
            controller.activeUpdateOperation?.writeStep == .inProgress
        })
        #expect(controller.activeUpdateOperation?.readStep == .done)

        let newReference = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3"
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [newReference]
        ))
        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .update,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .done,
            outcome: .succeeded
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateOperation == nil })

        #expect(controller.updateFailure == nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        let item = controller.updateCheckReport?.items.first
        #expect(item?.installedVersion == "13.0.3")
        #expect(item?.status == .upToDate)
        #expect(controller.updateCheckReport?.upToDateItems.count == 1)
        #expect(controller.updateCheckReport?.updateAvailableItems.isEmpty == true)
    }

    @Test("Update failure preserves prior verified versions until an explicit refresh reloads disk state")
    func updateFailurePreservesPriorVersionUntilRefresh() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let oldReference = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3"
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [oldReference]
        ))
        let preview = makePreview()
        backend.setPreview(preview)

        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        controller.checkForUpdates()
        let checkID = try! #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(
            requestID: checkID,
            report: makeUpdateCheckReport(
                projectPath: apiProjectPath,
                items: [makeUpdateItem(
                    installedVersion: "12.0.3",
                    latestVersion: "13.0.3",
                    status: .updateAvailable,
                    statusDetail: "13.0.3 is available"
                )]
            )
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })

        #expect(controller.requestUpdate(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            targetVersion: "13.0.3",
            sourceKey: "nuget.org"
        ))
        controller.confirmUpdate()
        let operationID = try! #require(controller.activeUpdateOperation?.operationID)

        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .update,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .failed,
            restoreStep: .pending,
            outcome: .failed(
                summary: "Update failed while writing https://user:secret@feed.example.com/v3/index.json?api_key=abc123",
                detail: "The file was modified but restore did not verify https://user:secret@feed.example.com/v3/index.json",
                fileWasWritten: true,
                priorVerifiedVersion: "12.0.3"
            )
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateOperation == nil })

        #expect(controller.updateFailure?.packageID == "Newtonsoft.Json")
        #expect(controller.updateFailure?.projectPath == apiProjectPath)
        #expect(controller.updateFailure?.currentVersion == "12.0.3")
        #expect(controller.updateFailure?.targetVersion == "13.0.3")
        #expect(controller.updateFailure?.fileModified == true)
        #expect(controller.updateFailure?.declarationFileName == "Harbor.Api.csproj")
        #expect(controller.updateFailure?.summary.contains("secret") == false)
        #expect(controller.updateFailure?.summary.contains("abc123") == false)
        #expect(controller.updateFailure?.detail.contains("secret") == false)

        // Prior verified versions remain visible until the user refreshes.
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "12.0.3")
        #expect(controller.updateCheckReport?.items.first?.installedVersion == "12.0.3")
        #expect(controller.updateCheckReport?.items.first?.status == .updateAvailable)

        // Refresh explicitly inspects actual disk state (here the write actually landed).
        let diskReference = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3"
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [diskReference]
        ))
        let inspectCountBefore = backend.inspectReferencesCalls.count
        controller.refreshResolvedStateAfterFailure()

        #expect(backend.inspectReferencesCalls.count == inspectCountBefore + 1)
        #expect(backend.inspectReferencesCalls.last == apiProjectPath)
        #expect(controller.updateFailure == nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        #expect(controller.updateCheckReport?.items.first?.installedVersion == "13.0.3")
        #expect(controller.updateCheckReport?.items.first?.status == .upToDate)
    }

    @Test("Update selection toggles items, selects only updatable items, and clears on project change or new report")
    func updateSelectionState() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        let alpha = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Alpha",
            installedVersion: "1.0.0",
            latestVersion: "1.1.0",
            status: .updateAvailable
        )
        let beta = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Beta",
            installedVersion: "2.0.0",
            latestVersion: "2.1.0",
            status: .updateAvailable
        )
        let current = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Serilog",
            installedVersion: "4.0.0",
            latestVersion: "4.0.0",
            status: .upToDate
        )
        let items = [alpha, beta, current]
        #expect(controller.selectedUpdateItemIDs.isEmpty)

        controller.toggleUpdateSelection(itemID: alpha.id)
        #expect(controller.selectedUpdateItemIDs == Set([alpha.id]))
        #expect(controller.selectedUpdatableItems(in: items).map(\.id) == [alpha.id])
        controller.toggleUpdateSelection(itemID: alpha.id)
        #expect(controller.selectedUpdateItemIDs.isEmpty)

        controller.selectAllUpdates(in: items)
        #expect(controller.selectedUpdatableItems(in: items).map(\.id) == [alpha.id, beta.id])
        controller.deselectAllUpdates()
        #expect(controller.selectedUpdateItemIDs.isEmpty)

        controller.setAllUpdatesSelected(true, in: items)
        #expect(controller.selectedUpdatableItems(in: items).count == 2)
        controller.setAllUpdatesSelected(false, in: items)
        #expect(controller.selectedUpdateItemIDs.isEmpty)

        controller.selectAllUpdates(in: items)
        #expect(controller.selectedUpdateItemIDs.count == 2)
        controller.selectedProjectPath = coreProjectPath
        #expect(controller.selectedUpdateItemIDs.isEmpty)
        controller.selectedProjectPath = apiProjectPath

        controller.selectAllUpdates(in: items)
        #expect(controller.selectedUpdateItemIDs.count == 2)
        controller.checkForUpdates()
        let checkID = try! #require(controller.activeUpdateCheckRequestID)
        backend.emitUpdateCheck(
            requestID: checkID,
            report: makeUpdateCheckReport(projectPath: apiProjectPath, items: items)
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        #expect(controller.selectedUpdateItemIDs.isEmpty)
    }

    @Test("Batch update delegates single-item confirmations, previews multi-item batches with shared central scope, and cancel touches nothing")
    func batchConfirmationPreviewAndCancel() async throws {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let centralPreview = makePreview(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declarationFileName: "Directory.Packages.props",
            declarationLine: 12,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        backend.setPreview(centralPreview)
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath

        let centralApi = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3",
            status: .updateAvailable,
            sourceKey: "nuget.org"
        )
        let coreSerilog = makeUpdateItem(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            packageID: "Serilog",
            installedVersion: "3.1.1",
            latestVersion: "4.0.0",
            status: .updateAvailable,
            sourceKey: "internal"
        )
        let upToDate = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Polly",
            installedVersion: "8.0.0",
            latestVersion: "8.0.0",
            status: .upToDate
        )
        let unknownLatest = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Mystery.Lib",
            installedVersion: "1.0.0",
            latestVersion: nil,
            status: .updateAvailable
        )

        // Empty or non-updatable selection returns false without opening anything.
        #expect(!controller.requestBatchUpdate(items: [upToDate, unknownLatest]))
        #expect(controller.pendingBatchUpdateConfirmation == nil)
        #expect(controller.pendingUpdateConfirmation == nil)
        #expect(backend.batchUpdateRequests.isEmpty)

        // Exactly one item preserves the single-package confirmation flow.
        #expect(controller.requestBatchUpdate(items: [centralApi]))
        #expect(controller.pendingUpdateConfirmation == centralPreview)
        #expect(controller.pendingBatchUpdateConfirmation == nil)
        controller.cancelUpdateConfirmation()

        let previewCallsBeforeMulti = backend.previewUpdateCalls.count
        #expect(controller.requestBatchUpdate(items: [centralApi, coreSerilog, upToDate, unknownLatest]))
        let batch = try! #require(controller.pendingBatchUpdateConfirmation)
        #expect(controller.pendingUpdateConfirmation == nil)
        #expect(batch.items.count == 2)
        #expect(batch.items[0] == centralPreview)
        let fallback = batch.items[1]
        #expect(fallback.packageID == "Serilog")
        #expect(fallback.projectPath == coreProjectPath)
        #expect(fallback.projectName == "Harbor.Core")
        #expect(fallback.currentVersion == "3.1.1")
        #expect(fallback.targetVersion == "4.0.0")
        #expect(fallback.sourceKey == "internal")
        #expect(fallback.declarationFileName == "Harbor.Core.csproj")
        #expect(fallback.isSharedCentral == false)
        #expect(fallback.affectedProjectNames == ["Harbor.Core"])
        #expect(batch.affectedProjectPaths == [apiProjectPath, coreProjectPath])
        #expect(batch.affectedProjectNames == ["Harbor.Api", "Harbor.Core"])
        #expect(batch.hasSharedCentralEdits == true)
        #expect(batch.declarationFileNames == ["Directory.Packages.props", "Harbor.Core.csproj"])
        #expect(Array(backend.previewUpdateCalls.suffix(2)) == [
            FakeNuGetBackend.PreviewUpdateCall(
                projectPath: apiProjectPath,
                packageID: "Newtonsoft.Json",
                targetVersion: "13.0.3",
                sourceKey: "nuget.org"
            ),
            FakeNuGetBackend.PreviewUpdateCall(
                projectPath: coreProjectPath,
                packageID: "Serilog",
                targetVersion: "4.0.0",
                sourceKey: "internal"
            ),
        ])
        #expect(backend.previewUpdateCalls.count == previewCallsBeforeMulti + 2)
        #expect(backend.batchUpdateRequests.isEmpty)
        #expect(backend.updateRequests.isEmpty)
        #expect(controller.updateFailure == nil)

        controller.cancelBatchUpdateConfirmation()
        #expect(controller.pendingBatchUpdateConfirmation == nil)
        #expect(backend.batchUpdateRequests.isEmpty)
        #expect(controller.updateFailure == nil)
    }

    @Test("Batch update save guard covers every affected project, starts one batch, and refreshes all projects plus selection on verified success")
    func batchUpdateSaveGuardAndVerifiedSuccess() async throws {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let oldApi = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let oldCore = makeDirectReference(
            projectPath: coreProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [oldApi]
        ))
        backend.setReferencesReport(makeReferencesReport(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            direct: [oldCore]
        ))
        let apiPreview = makePreview(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declarationFileName: "Directory.Packages.props",
            declarationLine: 12,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let corePreview = makePreview(
            packageID: "Newtonsoft.Json",
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            declarationFileName: "Directory.Packages.props",
            declarationLine: 12,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Core", "Harbor.Api"]
        )
        backend.setPreview(apiPreview)
        backend.setPreview(corePreview)

        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        controller.loadReferencesOffline(forProjectPath: coreProjectPath)

        controller.checkForUpdates()
        let checkID = try! #require(controller.activeUpdateCheckRequestID)
        let apiItem = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3"
        )
        let coreItem = makeUpdateItem(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3"
        )
        backend.emitUpdateCheck(
            requestID: checkID,
            report: makeUpdateCheckReport(
                projectPath: workspacePath,
                items: [apiItem, coreItem]
            )
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        let reportItems = try! #require(controller.updateCheckReport?.items)
        controller.selectAllUpdates(in: reportItems)
        #expect(controller.selectedUpdateItemIDs.count == 2)
        #expect(controller.requestBatchUpdate(items: controller.selectedUpdatableItems(in: reportItems)))
        let batch = try! #require(controller.pendingBatchUpdateConfirmation)
        #expect(batch.affectedProjectPaths == [apiProjectPath, coreProjectPath])
        #expect(batch.declarationFileNames == ["Directory.Packages.props"])

        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "core-program",
                    path: "/work/Harbor.Core/Program.cs",
                    displayName: "Program.cs",
                    relativeDetail: "Harbor.Core · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        controller.confirmBatchUpdate()
        #expect(backend.batchUpdateRequests.isEmpty)
        guard case let .confirm(action, affectedFiles, _, _) = controller.saveGuardState else {
            Issue.record("Expected batch update save guard, got \(String(describing: controller.saveGuardState))")
            return
        }
        #expect(action == .update)
        #expect(affectedFiles.map(\.path) == ["/work/Harbor.Core/Program.cs"])

        // Cancelling the batch confirmation also clears a pending save guard.
        controller.cancelBatchUpdateConfirmation()
        #expect(controller.pendingBatchUpdateConfirmation == nil)
        #expect(controller.saveGuardState == nil)
        #expect(backend.batchUpdateRequests.isEmpty)

        #expect(controller.requestBatchUpdate(items: controller.selectedUpdatableItems(in: reportItems)))
        #expect(controller.pendingBatchUpdateConfirmation != nil)
        controller.confirmBatchUpdate()
        guard case .confirm(.update, _, _, _) = controller.saveGuardState else {
            Issue.record("Expected batch update save guard again, got \(String(describing: controller.saveGuardState))")
            return
        }
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }
        await controller.confirmSaveAffectedAndContinue()
        #expect(savedPaths == ["/work/Harbor.Core/Program.cs"])
        #expect(controller.saveGuardState == nil)
        #expect(backend.batchUpdateRequests.count == 1)
        let requests = backend.batchUpdateRequests[0]
        #expect(requests.map(\.projectPath) == [apiProjectPath, coreProjectPath])
        #expect(requests.map(\.packageID) == ["Newtonsoft.Json", "Newtonsoft.Json"])
        #expect(requests.map(\.targetVersion) == ["13.0.3", "13.0.3"])
        #expect(requests.map(\.sourceKey) == ["nuget.org", "nuget.org"])
        #expect(controller.pendingBatchUpdateConfirmation == nil)
        let active = try! #require(controller.activeUpdateOperation)
        #expect(active.affectedProjectPaths == [apiProjectPath, coreProjectPath])
        #expect(active.batchItems == batch.items)
        let operationID = active.operationID

        let newApi = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let newCore = makeDirectReference(
            projectPath: coreProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [newApi]
        ))
        backend.setReferencesReport(makeReferencesReport(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            direct: [newCore]
        ))
        let inspectBeforeSuccess = backend.inspectReferencesCalls.count
        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .update,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .done,
            outcome: .succeeded
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateOperation == nil })
        #expect(backend.inspectReferencesCalls.count == inspectBeforeSuccess + 2)
        #expect(Set(backend.inspectReferencesCalls.suffix(2)) == Set([apiProjectPath, coreProjectPath]))
        #expect(controller.updateFailure == nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        #expect(controller.referencesByProjectPath[coreProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        #expect(controller.updateCheckReport?.updateAvailableItems.isEmpty == true)
        #expect(controller.updateCheckReport?.upToDateItems.count == 2)
        #expect(controller.updateCheckReport?.items.allSatisfy {
            $0.installedVersion == "13.0.3" && $0.status == .upToDate
        } == true)
        #expect(controller.selectedUpdateItemIDs.isEmpty)
    }

    @Test("Batch update failure preserves prior verified versions across projects until refresh reloads every affected project")
    func batchUpdateFailurePreservesAndRefreshesAllProjects() async throws {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let oldApi = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let oldCore = makeDirectReference(
            projectPath: coreProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [oldApi]
        ))
        backend.setReferencesReport(makeReferencesReport(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            direct: [oldCore]
        ))
        let apiPreview = makePreview(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declarationFileName: "Directory.Packages.props",
            declarationLine: 12,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let corePreview = makePreview(
            packageID: "Newtonsoft.Json",
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            declarationFileName: "Directory.Packages.props",
            declarationLine: 12,
            isSharedCentral: true,
            affectedProjectNames: ["Harbor.Core", "Harbor.Api"]
        )
        backend.setPreview(apiPreview)
        backend.setPreview(corePreview)

        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        controller.loadReferencesOffline(forProjectPath: coreProjectPath)

        controller.checkForUpdates()
        let checkID = try! #require(controller.activeUpdateCheckRequestID)
        let apiItem = makeUpdateItem(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3"
        )
        let coreItem = makeUpdateItem(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            packageID: "Newtonsoft.Json",
            installedVersion: "12.0.3",
            latestVersion: "13.0.3"
        )
        backend.emitUpdateCheck(
            requestID: checkID,
            report: makeUpdateCheckReport(
                projectPath: workspacePath,
                items: [apiItem, coreItem]
            )
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        let reportItems = try! #require(controller.updateCheckReport?.items)
        #expect(controller.requestBatchUpdate(items: reportItems))
        let batch = try! #require(controller.pendingBatchUpdateConfirmation)
        controller.confirmBatchUpdate()
        #expect(backend.batchUpdateRequests.count == 1)
        let operationID = try! #require(controller.activeUpdateOperation?.operationID)

        backend.emitMutation(NuGetMutationUpdate(
            operationID: operationID,
            kind: .update,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "13.0.3",
            sourceKey: "nuget.org",
            readStep: .done,
            writeStep: .done,
            restoreStep: .failed,
            outcome: .failed(
                summary: "Update failed while writing https://user:secret@feed.example.com/v3/index.json?api_key=abc123",
                detail: "Restore did not verify https://user:secret@feed.example.com/v3/index.json",
                fileWasWritten: true,
                priorVerifiedVersion: "12.0.3"
            )
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateOperation == nil })

        let failure = try! #require(controller.updateFailure)
        #expect(failure.packageID == "Newtonsoft.Json")
        #expect(failure.projectPath == apiProjectPath)
        #expect(failure.affectedProjectPaths == [apiProjectPath, coreProjectPath])
        #expect(failure.batchItems == batch.items)
        #expect(failure.fileModified == true)
        #expect(failure.summary.contains("secret") == false)
        #expect(failure.summary.contains("abc123") == false)
        #expect(failure.detail.contains("secret") == false)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "12.0.3")
        #expect(controller.referencesByProjectPath[coreProjectPath]?.directReferences.first?.resolvedVersion == "12.0.3")
        #expect(controller.updateCheckReport?.items.allSatisfy {
            $0.installedVersion == "12.0.3" && $0.status == .updateAvailable
        } == true)

        let newApi = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let newCore = makeDirectReference(
            projectPath: coreProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "13.0.3",
            resolvedVersion: "13.0.3",
            provenance: .centralInherited,
            declaredFileName: "Directory.Packages.props",
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [newApi]
        ))
        backend.setReferencesReport(makeReferencesReport(
            projectPath: coreProjectPath,
            projectName: "Harbor.Core",
            direct: [newCore]
        ))
        let inspectBeforeRefresh = backend.inspectReferencesCalls.count
        controller.refreshResolvedStateAfterFailure()
        #expect(backend.inspectReferencesCalls.count == inspectBeforeRefresh + 2)
        #expect(Set(backend.inspectReferencesCalls.suffix(2)) == Set([apiProjectPath, coreProjectPath]))
        #expect(controller.updateFailure == nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        #expect(controller.referencesByProjectPath[coreProjectPath]?.directReferences.first?.resolvedVersion == "13.0.3")
        #expect(controller.updateCheckReport?.items.allSatisfy {
            $0.installedVersion == "13.0.3" && $0.status == .upToDate
        } == true)
    }

    // MARK: #106

    @Test("Remove requires an editable direct reference and rejects transitive-only or non-editable entries")
    func removeRejectsNonEditableAndTransitiveOnly() async {
        let editableDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Polly",
            authors: "App-vNext",
            declaredVersion: "8.2.0",
            resolvedVersion: "8.2.0",
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 30
        )
        let centralDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            declaredFileName: "Directory.Packages.props",
            declaredLine: 12,
            isCentrallyManaged: true,
            sharedProjectNames: ["Harbor.Api", "Harbor.Core"]
        )
        let nonEditableDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Legacy.Widget",
            declaredVersion: "1.0.0",
            resolvedVersion: "1.0.0",
            provenance: .unresolved,
            isEditableDirect: false
        )
        let transitiveOnly = makeTransitiveDependency(
            projectPath: apiProjectPath,
            packageID: "Serilog.Sinks.Console",
            resolvedVersion: "5.0.0",
            requiredBy: "Serilog",
            resolutionChain: ["Harbor.Api", "Serilog", "Serilog.Sinks.Console"]
        )
        let backend = FakeNuGetBackend(referencesByProjectPath: [
            apiProjectPath: makeReferencesReport(
                projectPath: apiProjectPath,
                projectName: "Harbor.Api",
                direct: [editableDirect, centralDirect, nonEditableDirect],
                transitive: [transitiveOnly]
            )
        ])
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        // Transitive-only dependency is rejected and selected as transitive.
        let transitiveResult = controller.requestRemove(
            packageID: "Serilog.Sinks.Console",
            projectPath: apiProjectPath
        )
        #expect(!transitiveResult)
        #expect(controller.pendingRemoveConfirmation == nil)
        #expect(controller.selectedTransitivePackageID == "Serilog.Sinks.Console")
        #expect(controller.selectedTransitiveDependency?.packageID == "Serilog.Sinks.Console")
        #expect(backend.removeRequests.isEmpty)

        // Non-editable direct reference is rejected.
        let nonEditableResult = controller.requestRemove(
            packageID: "Legacy.Widget",
            projectPath: apiProjectPath
        )
        #expect(!nonEditableResult)
        #expect(controller.pendingRemoveConfirmation == nil)
        #expect(backend.removeRequests.isEmpty)

        // Editable direct reference opens confirmation with exact declaration context.
        let directResult = controller.requestRemove(
            packageID: "Polly",
            projectPath: apiProjectPath
        )
        #expect(directResult)
        #expect(controller.pendingRemoveConfirmation == NuGetRemoveConfirmation(
            packageID: "Polly",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declaredVersion: "8.2.0",
            declarationFileName: "Harbor.Api.csproj",
            isCentrallyManaged: false,
            otherProjectsUnaffected: true
        ))
        controller.cancelRemoveConfirmation()
        #expect(controller.pendingRemoveConfirmation == nil)
        #expect(backend.removeRequests.isEmpty)

        // Centrally managed shared declaration reports affected projects.
        let centralResult = controller.requestRemove(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath
        )
        #expect(centralResult)
        #expect(controller.pendingRemoveConfirmation?.isCentrallyManaged == true)
        #expect(controller.pendingRemoveConfirmation?.otherProjectsUnaffected == false)
        #expect(controller.pendingRemoveConfirmation?.declarationFileName == "Directory.Packages.props")
        controller.cancelRemoveConfirmation()
    }

    @Test("Confirm remove runs the save guard, refreshes references, and notices when a package remains transitive")
    func removeSuccessSurfacesTransitiveNotice() async {
        let pollyDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Polly",
            authors: "App-vNext",
            declaredVersion: "8.2.0",
            resolvedVersion: "8.2.0",
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 30
        )
        let newtonsoftDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            declaredVersion: "12.0.3",
            resolvedVersion: "12.0.3",
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 24
        )
        let backend = FakeNuGetBackend(referencesByProjectPath: [
            apiProjectPath: makeReferencesReport(
                projectPath: apiProjectPath,
                projectName: "Harbor.Api",
                direct: [newtonsoftDirect, pollyDirect]
            )
        ])
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        #expect(controller.requestRemove(packageID: "Newtonsoft.Json", projectPath: apiProjectPath))
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "order",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        controller.confirmRemove()
        guard case let .confirm(action, affectedFiles, _, isSaving) = controller.saveGuardState else {
            Issue.record("Expected remove save guard, got \(String(describing: controller.saveGuardState))")
            return
        }
        #expect(action == .remove)
        #expect(affectedFiles.map(\.displayName) == ["Order.cs"])
        #expect(isSaving == false)
        #expect(backend.removeRequests.isEmpty)

        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }
        await controller.confirmSaveAffectedAndContinue()
        #expect(savedPaths == ["/work/Harbor.Api/Order.cs"])
        #expect(backend.removeRequests == [NuGetRemoveRequest(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declaredVersion: "12.0.3",
            declarationFileName: "Harbor.Api.csproj",
            isCentrallyManaged: false
        )])
        let removeID = try! #require(controller.activeRemoveOperation?.operationID)

        let remainingTransitive = makeTransitiveDependency(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            resolvedVersion: "12.0.3",
            requiredBy: "Other.Lib",
            requiredByDetail: "Other.Lib 1.2.0 requires Newtonsoft.Json >= 12.0.3.",
            resolutionChain: ["Harbor.Api", "Other.Lib", "Newtonsoft.Json"]
        )
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [pollyDirect],
            transitive: [remainingTransitive]
        ))
        backend.emitMutation(NuGetMutationUpdate(
            operationID: removeID,
            kind: .remove,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Newtonsoft.Json",
            version: "12.0.3",
            sourceKey: nil,
            readStep: .done,
            writeStep: .done,
            restoreStep: .pending,
            outcome: .succeeded
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeRemoveOperation == nil })

        #expect(controller.removeFailure == nil)
        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.map(\.packageID) == ["Polly"])
        #expect(controller.referencesByProjectPath[apiProjectPath]?.transitiveDependencies == [remainingTransitive])
        #expect(controller.postRemovalNotice == NuGetPostRemovalNotice(
            packageID: "Newtonsoft.Json",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declarationFileName: "Harbor.Api.csproj",
            remainedTransitive: true,
            transitiveDependency: remainingTransitive
        ))
        #expect(controller.selectedTransitivePackageID == "Newtonsoft.Json")
        #expect(controller.selectedTransitiveDependency == remainingTransitive)
    }

    @Test("Removing a direct dependency with no remaining transitive entry clears transitive selection and reports the outcome")
    func removeSuccessWithoutTransitiveRemainder() async {
        let pollyDirect = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Polly",
            authors: "App-vNext",
            declaredVersion: "8.2.0",
            resolvedVersion: "8.2.0",
            declaredFileName: "Harbor.Api.csproj",
            declaredLine: 30
        )
        let backend = FakeNuGetBackend(referencesByProjectPath: [
            apiProjectPath: makeReferencesReport(
                projectPath: apiProjectPath,
                projectName: "Harbor.Api",
                direct: [pollyDirect]
            )
        ])
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.selectedProjectPath = apiProjectPath
        controller.loadReferencesOffline(forProjectPath: apiProjectPath)

        #expect(controller.requestRemove(packageID: "Polly", projectPath: apiProjectPath))
        controller.confirmRemove()
        let removeID = try! #require(controller.activeRemoveOperation?.operationID)
        backend.setReferencesReport(makeReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            direct: [],
            transitive: []
        ))
        backend.emitMutation(NuGetMutationUpdate(
            operationID: removeID,
            kind: .remove,
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            packageID: "Polly",
            version: "8.2.0",
            readStep: .done,
            writeStep: .done,
            restoreStep: .done,
            outcome: .succeeded
        ))
        #expect(await waitForWorkspaceToolsCondition { controller.activeRemoveOperation == nil })

        #expect(controller.referencesByProjectPath[apiProjectPath]?.directReferences.isEmpty == true)
        #expect(controller.isSelectedProjectEmpty == true)
        #expect(controller.postRemovalNotice == NuGetPostRemovalNotice(
            packageID: "Polly",
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            declarationFileName: "Harbor.Api.csproj",
            remainedTransitive: false,
            transitiveDependency: nil
        ))
        #expect(controller.selectedTransitivePackageID == nil)
    }

    // MARK: Teardown

    @Test("Close cancels active backend work, unsubscribes once, and ignores late events")
    func closeTearsDownCleanly() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath

        controller.search(query: "newtonsoft")
        let searchID = try! #require(controller.activeSearchRequestID)
        controller.checkForUpdates()
        let checkID = try! #require(controller.activeUpdateCheckRequestID)

        controller.close()
        controller.close()

        #expect(backend.cancelledSearchIDs == [searchID])
        #expect(backend.cancelledCheckIDs == [checkID])
        #expect(backend.unsubscribedTokens.count == 1)
        #expect(controller.activeSearchRequestID == nil)
        #expect(controller.activeUpdateCheckRequestID == nil)

        // Late events after close never mutate controller state.
        backend.emitSearch(
            requestID: searchID,
            sourceKey: "nuget.org",
            query: "newtonsoft",
            outcome: .results(packages: [makeSearchPackage()], totalHits: 1)
        )
        let report = makeUpdateCheckReport(
            projectPath: apiProjectPath,
            items: [makeUpdateItem()]
        )
        backend.emitUpdateCheck(requestID: checkID, report: report)
        #expect(controller.updateCheckReport == nil)
        #expect(controller.browseState == .searching(
            requestID: searchID,
            sourceKey: "nuget.org",
            query: "newtonsoft"
        ))
    }

    @Test("Backend sourceUnavailable outcome transitions browseState to sourceUnavailable")
    func backendSourceUnavailableOutcomeIsPreserved() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()

        controller.search(query: "serilog")
        let requestID = try! #require(controller.activeSearchRequestID)
        backend.emitSearch(
            requestID: requestID,
            sourceKey: "nuget.org",
            query: "serilog",
            outcome: .sourceUnavailable(reason: "Source was disabled on disk.")
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeSearchRequestID == nil })
        #expect(controller.browseState == .sourceUnavailable(
            sourceKey: "nuget.org",
            reason: "Source was disabled on disk."
        ))
    }

    @Test("Rechecking one failed feed merges into prior confirmed results without wiping healthy feeds")
    func recheckFailedFeedMergesConfirmedResults() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        controller.selectedProjectPath = apiProjectPath

        controller.checkForUpdates()
        let firstID = try! #require(controller.activeUpdateCheckRequestID)
        let initialReport = NuGetUpdateCheckReport(
            projectPath: apiProjectPath,
            includePrerelease: false,
            checkedFeedCount: 2,
            confirmedFeedNames: ["nuget.org"],
            items: [
                makeUpdateItem(
                    packageID: "Serilog",
                    installedVersion: "4.2.0",
                    latestVersion: "4.3.0",
                    status: .updateAvailable,
                    statusDetail: "Update 4.2.0 → 4.3.0 available"
                ),
                makeUpdateItem(
                    packageID: "Npgsql",
                    installedVersion: "9.0.3",
                    latestVersion: nil,
                    status: .unknown,
                    statusDetail: "Feed failed"
                ),
            ],
            failedFeeds: [
                NuGetFeedCheckFailure(
                    sourceKey: "contoso-private",
                    sanitizedURL: "https://pkgs.contoso.com/v3/index.json",
                    message: "401 Unauthorized"
                ),
            ]
        )
        backend.emitUpdateCheck(requestID: firstID, report: initialReport)
        #expect(await waitForWorkspaceToolsCondition { controller.updateCheckReport != nil })
        #expect(controller.updateCheckReport?.isIncomplete == true)

        controller.recheckFailedFeed(sourceKey: "contoso-private")
        let recheckID = try! #require(controller.activeUpdateCheckRequestID)
        let recheckReport = NuGetUpdateCheckReport(
            projectPath: apiProjectPath,
            includePrerelease: false,
            checkedFeedCount: 1,
            confirmedFeedNames: ["contoso-private"],
            items: [
                makeUpdateItem(
                    packageID: "Serilog",
                    installedVersion: "4.2.0",
                    latestVersion: nil,
                    status: .unknown,
                    statusDetail: "Not found on contoso-private"
                ),
                makeUpdateItem(
                    packageID: "Npgsql",
                    installedVersion: "9.0.3",
                    latestVersion: "9.0.3",
                    status: .upToDate,
                    statusDetail: "Up to date"
                ),
            ],
            failedFeeds: []
        )
        backend.emitUpdateCheck(requestID: recheckID, report: recheckReport)
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })

        let merged = try! #require(controller.updateCheckReport)
        #expect(merged.isIncomplete == false)
        #expect(merged.confirmedFeedNames == ["nuget.org", "contoso-private"])
        #expect(merged.failedFeeds.isEmpty)
        #expect(merged.updateAvailableItems.map(\.packageID) == ["Serilog"])
        #expect(merged.upToDateItems.map(\.packageID) == ["Npgsql"])
        #expect(merged.unknownItems.isEmpty)

        // Cancelled update check clears active request ID without wiping prior valid report.
        controller.checkForUpdates()
        let cancelID = try! #require(controller.activeUpdateCheckRequestID)
        backend.emit(.updateCheckCancelled(requestID: cancelID))
        #expect(await waitForWorkspaceToolsCondition { controller.activeUpdateCheckRequestID == nil })
        #expect(controller.updateCheckReport?.confirmedFeedNames == ["nuget.org", "contoso-private"])
    }

    // MARK: - Rich metadata & on-demand package details

    @Test("resolvedMetadata returns cached online details or offline local-cache metadata and auto-populates authors")
    func resolvedMetadataCachedOnlineAndOffline() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let offlineDirect = makePackageMetadata(
            authors: "Offline Author",
            owners: "Offline Owner",
            description: "Offline local-cache description",
            tags: ["offline", "cache"]
        )
        let offlineTransitive = makePackageMetadata(
            authors: "Transitive Author",
            description: "Transitive local-cache description"
        )
        let report = NuGetProjectReferencesReport(
            projectPath: apiProjectPath,
            projectName: "Harbor.Api",
            directReferences: [
                makeDirectReference(
                    projectPath: apiProjectPath,
                    packageID: "Newtonsoft.Json",
                    authors: nil,
                    declaredVersion: "12.0.3",
                    resolvedVersion: "12.0.3",
                    metadata: offlineDirect
                ),
            ],
            transitiveDependencies: [
                makeTransitiveDependency(
                    projectPath: apiProjectPath,
                    packageID: "Transitive.Lib",
                    authors: nil,
                    resolvedVersion: "13.0.3",
                    metadata: offlineTransitive
                ),
            ]
        )
        backend.setReferencesReport(report)
        let controller = makeController(backend: backend)
        defer { controller.close() }
        controller.loadSourcesOffline()
        let loaded = controller.loadReferencesOffline(forProjectPath: apiProjectPath)
        let direct = try! #require(loaded?.directReferences.first)
        #expect(direct.authors == "Offline Author")
        #expect(direct.metadata == offlineDirect)
        let transitive = try! #require(loaded?.transitiveDependencies.first)
        #expect(transitive.authors == "Transitive Author")
        #expect(transitive.metadata == offlineTransitive)

        #expect(controller.resolvedMetadata(forPackageID: "Newtonsoft.Json", version: "12.0.3") == offlineDirect)
        #expect(controller.resolvedMetadata(forPackageID: "newtonsoft.json", version: "12.0.3") == offlineDirect)
        #expect(controller.resolvedMetadata(forPackageID: "NEWTONSOFT.JSON", version: nil) == offlineDirect)
        #expect(controller.resolvedMetadata(forPackageID: "Transitive.Lib", version: "13.0.3") == offlineTransitive)
        #expect(controller.resolvedMetadata(forPackageID: "Transitive.Lib", version: nil) == offlineTransitive)
        #expect(controller.resolvedMetadata(forPackageID: "Newtonsoft.Json", version: "99.0.0") == nil)

        // Offline metadata satisfies loadPackageDetailsIfNeeded without touching the backend.
        controller.loadPackageDetailsIfNeeded(
            packageID: "Newtonsoft.Json",
            version: "12.0.3",
            sourceKey: "nuget.org"
        )
        #expect(backend.fetchDetailsCalls.isEmpty)
        #expect(controller.packageDetailsByKey["newtonsoft.json@12.0.3"] == offlineDirect)
        #expect(controller.activeDetailsRequestID == nil)

        // Online details are fetched on demand and take precedence for that version.
        let online = makePackageMetadata(
            authors: "Online Author",
            description: "Online details",
            readmeContent: "# Polly\nOnline README",
            dependencyGroups: [
                NuGetDependencyGroup(
                    targetFramework: "net9.0",
                    dependencies: [NuGetPackageDependency(packageID: "System.Text.Json", versionRange: "8.0.0")]
                ),
            ]
        )
        controller.loadPackageDetailsIfNeeded(
            packageID: "Polly",
            version: "8.4.0",
            sourceKey: "nuget.org"
        )
        #expect(backend.fetchDetailsCalls == [FakeNuGetBackend.FetchDetailsCall(
            sourceKey: "nuget.org",
            packageID: "Polly",
            version: "8.4.0"
        )])
        let requestID = try! #require(controller.activeDetailsRequestID)
        #expect(controller.loadingDetailsKey == "polly@8.4.0")
        backend.emitPackageDetails(
            requestID: requestID,
            sourceKey: "nuget.org",
            packageID: "Polly",
            version: "8.4.0",
            metadata: online
        )
        #expect(await waitForWorkspaceToolsCondition { controller.activeDetailsRequestID == nil })
        #expect(controller.loadingDetailsKey == nil)
        #expect(controller.packageDetailsByKey["polly@8.4.0"] == online)
        #expect(controller.resolvedMetadata(forPackageID: "Polly", version: "8.4.0") == online)
        #expect(controller.resolvedMetadata(forPackageID: "polly", version: nil) == online)
        #expect(controller.resolvedMetadata(forPackageID: "Newtonsoft.Json", version: "12.0.3") == offlineDirect)
    }

    @Test("loadPackageDetailsIfNeeded honors cache, enabled source, trust, cancellation, stale events, and close")
    func loadPackageDetailsIfNeededLifecycle() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let controller = makeController(backend: backend)
        controller.loadSourcesOffline()

        controller.loadPackageDetailsIfNeeded(packageID: "Alpha", version: "1.0.0", sourceKey: "nuget.org")
        #expect(backend.fetchDetailsCalls.count == 1)
        let firstID = try! #require(controller.activeDetailsRequestID)
        #expect(controller.loadingDetailsKey == "alpha@1.0.0")

        // Same in-flight key is not requested twice or cancelled.
        controller.loadPackageDetailsIfNeeded(packageID: "alpha", version: "1.0.0", sourceKey: "nuget.org")
        #expect(backend.fetchDetailsCalls.count == 1)
        #expect(backend.cancelledDetailsIDs.isEmpty)
        #expect(controller.activeDetailsRequestID == firstID)

        // Selecting another package cancels the previous in-flight request.
        controller.loadPackageDetailsIfNeeded(packageID: "Beta", version: "2.0.0", sourceKey: "nuget.org")
        #expect(backend.fetchDetailsCalls.count == 2)
        #expect(backend.cancelledDetailsIDs == [firstID])
        let secondID = try! #require(controller.activeDetailsRequestID)
        #expect(controller.loadingDetailsKey == "beta@2.0.0")

        // Stale details for the cancelled request are ignored.
        let stale = makePackageMetadata(authors: "Stale Author")
        backend.emitPackageDetails(requestID: firstID, packageID: "Alpha", version: "1.0.0", metadata: stale)
        await Task.yield()
        #expect(controller.packageDetailsByKey["alpha@1.0.0"] == nil)
        #expect(controller.activeDetailsRequestID == secondID)

        let betaMetadata = makePackageMetadata(authors: "Beta Author")
        backend.emitPackageDetails(requestID: secondID, packageID: "Beta", version: "2.0.0", metadata: betaMetadata)
        #expect(await waitForWorkspaceToolsCondition { controller.activeDetailsRequestID == nil })
        #expect(controller.packageDetailsByKey["beta@2.0.0"] == betaMetadata)
        #expect(controller.loadingDetailsKey == nil)

        // Cached key does not fetch again.
        controller.loadPackageDetailsIfNeeded(packageID: "Beta", version: "2.0.0", sourceKey: "nuget.org")
        #expect(backend.fetchDetailsCalls.count == 2)

        // Disabled source never requests details.
        controller.loadPackageDetailsIfNeeded(packageID: "Gamma", version: "3.0.0", sourceKey: "legacy")
        #expect(backend.fetchDetailsCalls.count == 2)
        #expect(controller.activeDetailsRequestID == nil)

        // Closing cancels an active details request and clears loading state.
        controller.loadPackageDetailsIfNeeded(packageID: "Delta", version: "4.0.0", sourceKey: "nuget.org")
        let closeID = try! #require(controller.activeDetailsRequestID)
        controller.close()
        #expect(backend.cancelledDetailsIDs.contains(closeID))
        #expect(controller.activeDetailsRequestID == nil)
        #expect(controller.loadingDetailsKey == nil)
    }

    @Test("loadPackageDetailsIfNeeded waits for workspace trust before calling the backend")
    func loadPackageDetailsIfNeededRespectsTrust() async {
        let backend = FakeNuGetBackend(sourcesReport: sampleSources())
        let provider = FakeNuGetToolsProvider(trusted: false)
        let tools = WorkspaceToolsController(
            workspacePath: workspacePath,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-nuget-trust-details",
            provider: provider,
            probesAutomatically: false
        )
        defer { tools.close() }
        await tools.ensureTrustLoaded()
        #expect(!tools.isTrusted)

        let controller = makeController(backend: backend, workspaceTools: tools)
        defer { controller.close() }
        controller.loadSourcesOffline()

        controller.loadPackageDetailsIfNeeded(packageID: "Polly", version: "8.4.0", sourceKey: "nuget.org")
        #expect(backend.fetchDetailsCalls.isEmpty)
        #expect(controller.activeDetailsRequestID == nil)

        tools.requestWorkspaceTrust()
        await tools.grantPendingTrust()
        #expect(tools.isTrusted)
        controller.loadPackageDetailsIfNeeded(packageID: "Polly", version: "8.4.0", sourceKey: "nuget.org")
        #expect(backend.fetchDetailsCalls.count == 1)
        #expect(controller.activeDetailsRequestID != nil)
        #expect(controller.loadingDetailsKey == "polly@8.4.0")
    }

    @Test("search package and models carry rich metadata with clean defaults")
    func richMetadataModelDefaults() {
        let minimal = NuGetSearchPackage(packageID: "Minimal", sourceKey: "nuget.org")
        #expect(minimal.owners == "")
        #expect(minimal.iconURL == nil)
        #expect(minimal.licenseURL == nil)
        #expect(minimal.tags.isEmpty)
        #expect(!minimal.verified)

        let rich = NuGetSearchPackage(
            packageID: "Rich",
            authors: "Ada",
            sourceKey: "nuget.org",
            owners: "Ada, Grace",
            iconURL: "https://user:pass@example.test/icon.png?token=secret&v=1",
            licenseURL: "https://example.test/license?api_key=secret",
            tags: ["json", "serializer"],
            verified: true
        )
        #expect(rich.owners == "Ada, Grace")
        #expect(rich.iconURL == "https://example.test/icon.png?token=[redacted]&v=1")
        #expect(rich.iconURL?.contains("secret") == false)
        #expect(rich.licenseURL == "https://example.test/license?api_key=[redacted]")
        #expect(rich.licenseURL?.contains("secret") == false)
        #expect(rich.tags == ["json", "serializer"])
        #expect(rich.verified)

        let metadata = makePackageMetadata(
            authors: "Meta Author",
            licenseURL: "https://user:pass@example.test/license?token=secret",
            projectURL: "https://example.test/project?token=secret&tab=readme",
            repositoryURL: "https://github.com/example/repo"
        )
        #expect(metadata.licenseURL == "https://example.test/license?token=[redacted]")
        #expect(metadata.projectURL == "https://example.test/project?token=[redacted]&tab=readme")
        #expect(metadata.repositoryURL == "https://github.com/example/repo")

        let reference = makeDirectReference(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            authors: nil,
            metadata: metadata
        )
        #expect(reference.authors == "Meta Author")
        let transitive = makeTransitiveDependency(
            projectPath: apiProjectPath,
            packageID: "Newtonsoft.Json",
            authors: nil,
            metadata: metadata
        )
        #expect(transitive.authors == "Meta Author")
    }
}

private func makePackageMetadata(
    authors: String? = nil,
    owners: String? = nil,
    description: String? = nil,
    licenseExpression: String? = nil,
    licenseURL: String? = nil,
    projectURL: String? = nil,
    repositoryURL: String? = nil,
    tags: [String] = [],
    published: String? = nil,
    iconPath: String? = nil,
    readmeContent: String? = nil,
    dependencyGroups: [NuGetDependencyGroup] = []
) -> NuGetPackageMetadata {
    NuGetPackageMetadata(
        authors: authors,
        owners: owners,
        description: description,
        licenseExpression: licenseExpression,
        licenseURL: licenseURL,
        projectURL: projectURL,
        repositoryURL: repositoryURL,
        tags: tags,
        published: published,
        iconPath: iconPath,
        readmeContent: readmeContent,
        dependencyGroups: dependencyGroups
    )
}
