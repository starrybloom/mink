import Foundation
import MinkRuntime

/// Live bridge from the shared `MinkRuntime.WorkspaceTools` handle and the
/// Rust event bus into the app-facing `NuGetBackend` contract (#100–#106).
public final class LiveNuGetBackend: NuGetBackend, @unchecked Sendable {
    private final class SubscriptionToken: @unchecked Sendable {
        let id: UInt64

        init(id: UInt64) {
            self.id = id
        }
    }

    private let tools: MinkRuntime.WorkspaceTools
    private let workspaceRoot: String
    private let eventService: EventService
    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (NuGetBackendEvent) -> Void] = [:]
    private var nextHandlerID: UInt64 = 1
    private var subscription: EventService.Subscription?

    public init(
        tools: MinkRuntime.WorkspaceTools,
        workspaceRoot: String,
        eventService: EventService = EventService()
    ) {
        self.tools = tools
        self.workspaceRoot = workspaceRoot
        self.eventService = eventService
        self.subscription = eventService.subscribe { [weak self] event in
            self?.receive(event)
        }
    }

    deinit {
        if let subscription {
            eventService.unsubscribe(subscription)
        }
    }

    // MARK: - Offline inspection

    public func listSources() -> NuGetSourcesReport {
        Self.convert(report: tools.nugetListSources())
    }

    public func inspectReferences(projectPath: String) -> NuGetProjectReferencesReport {
        Self.convert(report: tools.nugetInspectReferences(projectPath: projectPath))
    }

    public func previewUpdate(
        projectPath: String,
        packageID: String,
        targetVersion: String,
        sourceKey: String
    ) -> NuGetUpdatePreview? {
        tools.nugetPreviewUpdate(
            projectPath: projectPath,
            packageId: packageID,
            targetVersion: targetVersion,
            sourceKey: sourceKey
        ).map(Self.convert(preview:))
    }

    // MARK: - Search & update checks

    public func startSearch(sourceKey: String, query: String, includePrerelease: Bool) -> UInt64 {
        tools.nugetStartSearch(
            sourceKey: sourceKey,
            query: query,
            includePrerelease: includePrerelease
        )
    }

    public func cancelSearch(requestID: UInt64) {
        tools.nugetCancelSearch(requestId: requestID)
    }

    public func startCheckUpdates(
        projectPath: String,
        includePrerelease: Bool,
        onlySourceKey: String?
    ) -> UInt64 {
        tools.nugetStartCheckUpdates(
            projectPath: projectPath,
            includePrerelease: includePrerelease,
            onlySourceKey: onlySourceKey
        )
    }

    public func cancelCheckUpdates(requestID: UInt64) {
        tools.nugetCancelCheckUpdates(requestId: requestID)
    }

    // MARK: - Mutations

    public func startInstall(request: NuGetInstallRequest) -> UInt64 {
        tools.nugetStartInstall(request: MinkRuntime.NugetInstallRequest(
            projectPath: request.destinationProjectPath,
            packageId: request.packageID,
            version: request.version,
            sourceKey: request.sourceKey
        ))
    }

    public func startUpdate(request: NuGetUpdateRequest) -> UInt64 {
        tools.nugetStartUpdate(request: MinkRuntime.NugetUpdateRequest(
            projectPath: request.projectPath,
            packageId: request.packageID,
            currentVersion: request.currentVersion,
            targetVersion: request.targetVersion,
            sourceKey: request.sourceKey
        ))
    }

    public func startBatchUpdate(requests: [NuGetUpdateRequest]) -> UInt64 {
        tools.nugetStartBatchUpdate(request: MinkRuntime.NugetBatchUpdateRequest(
            items: requests.map { request in
                MinkRuntime.NugetUpdateRequest(
                    projectPath: request.projectPath,
                    packageId: request.packageID,
                    currentVersion: request.currentVersion,
                    targetVersion: request.targetVersion,
                    sourceKey: request.sourceKey
                )
            }
        ))
    }

    public func startRemove(request: NuGetRemoveRequest) -> UInt64 {
        tools.nugetStartRemove(request: MinkRuntime.NugetRemoveRequest(
            projectPath: request.projectPath,
            packageId: request.packageID
        ))
    }

    // MARK: - Package details

    public func fetchPackageDetails(sourceKey: String, packageID: String, version: String) -> UInt64 {
        tools.nugetFetchPackageDetails(
            sourceKey: sourceKey,
            packageId: packageID,
            version: version
        )
    }

    public func cancelPackageDetails(requestID: UInt64) {
        tools.nugetCancelPackageDetails(requestId: requestID)
    }

    // MARK: - Events

    public func subscribeEvents(
        _ handler: @escaping @Sendable (NuGetBackendEvent) -> Void
    ) -> AnyObject {
        lock.withLock {
            let id = nextHandlerID
            nextHandlerID += 1
            handlers[id] = handler
            return SubscriptionToken(id: id)
        }
    }

    public func unsubscribeEvents(_ token: AnyObject) {
        guard let token = token as? SubscriptionToken else { return }
        _ = lock.withLock { handlers.removeValue(forKey: token.id) }
    }

    private func receive(_ event: BackendEvent) {
        switch event {
        case let .nugetSearchUpdated(payload):
            guard workspaceMatches(payload.workspacePath),
                  let update = Self.convert(search: payload) else { return }
            deliver(.searchUpdated(update))
        case let .nugetUpdateCheckUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            if payload.state == .cancelled {
                deliver(.updateCheckCancelled(requestID: payload.requestId))
                return
            }
            guard let report = Self.convert(updateCheck: payload) else { return }
            deliver(.updateCheckCompleted(requestID: payload.requestId, report: report))
        case let .nugetMutationUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.mutationUpdated(Self.convert(mutation: payload)))
        case let .nugetPackageDetailsLoaded(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.packageDetailsLoaded(
                requestID: payload.requestId,
                sourceKey: payload.sourceKey,
                packageID: payload.packageId,
                version: payload.version,
                metadata: Self.convert(metadata: payload.metadata),
                error: payload.error
            ))
        default:
            break
        }
    }

    private func deliver(_ event: NuGetBackendEvent) {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler(event)
        }
    }

    private func workspaceMatches(_ candidate: String) -> Bool {
        if candidate == workspaceRoot { return true }
        return DiagnosticTargetIdentity.canonicalPath(candidate)
            == DiagnosticTargetIdentity.canonicalPath(workspaceRoot)
    }

    // MARK: - Conversions

    private static func convert(status: MinkRuntime.NugetSourceStatus) -> NuGetSourceStatus {
        switch status {
        case .enabled: return .enabled
        case .disabled: return .disabled
        case .cleared: return .cleared
        case .overridden: return .overridden
        }
    }

    private static func convert(scope: MinkRuntime.NugetSourceScope) -> NuGetSourceScope {
        scope == .workspace ? .workspace : .user
    }

    private static func convert(provenance: MinkRuntime.NugetVersionProvenance) -> NuGetVersionProvenance {
        switch provenance {
        case .inline: return .inline
        case .centralInherited: return .centralInherited
        case .centralOverride: return .centralOverride
        case .conditional: return .conditional
        case .unresolved: return .unresolved
        }
    }

    private static func convert(report: MinkRuntime.NugetSourcesReport) -> NuGetSourcesReport {
        NuGetSourcesReport(
            workspacePath: report.workspacePath,
            sources: report.sources.map { source in
                NuGetPackageSource(
                    key: source.key,
                    displayURL: source.displayUrl,
                    isLocal: source.isLocal,
                    priority: source.priority.map(Int.init),
                    status: convert(status: source.status),
                    scope: convert(scope: source.scope),
                    configFileLabel: source.configFileLabel,
                    configFilePath: source.configFilePath,
                    line: source.line.map(Int.init),
                    hasCredentials: source.hasCredentials,
                    statusDetail: source.statusDetail
                )
            },
            malformedEntries: report.malformedEntries.map { entry in
                NuGetMalformedSource(
                    entryName: entry.entryName,
                    reason: entry.reason,
                    sanitizedAddress: entry.sanitizedAddress,
                    configFileLabel: entry.configFileLabel,
                    configFilePath: entry.configFilePath,
                    line: entry.line.map(Int.init)
                )
            },
            configFiles: report.configFiles.map { file in
                NuGetConfigFileRecord(
                    path: file.path,
                    displayName: file.displayName,
                    scope: convert(scope: file.scope),
                    summary: file.summary
                )
            }
        )
    }

    private static func convert(
        metadata: MinkRuntime.NugetPackageMetadata?
    ) -> NuGetPackageMetadata? {
        guard let metadata else { return nil }
        return NuGetPackageMetadata(
            authors: metadata.authors,
            owners: metadata.owners,
            description: metadata.description,
            licenseExpression: metadata.licenseExpression,
            licenseURL: metadata.licenseUrl,
            projectURL: metadata.projectUrl,
            repositoryURL: metadata.repositoryUrl,
            tags: metadata.tags,
            published: metadata.published,
            iconPath: metadata.iconPath,
            readmeContent: metadata.readmeContent,
            dependencyGroups: metadata.dependencyGroups.map { group in
                NuGetDependencyGroup(
                    targetFramework: group.targetFramework,
                    dependencies: group.dependencies.map { dependency in
                        NuGetPackageDependency(
                            packageID: dependency.packageId,
                            versionRange: dependency.versionRange
                        )
                    }
                )
            }
        )
    }

    private static func convert(
        report: MinkRuntime.NugetProjectReferencesReport
    ) -> NuGetProjectReferencesReport {
        NuGetProjectReferencesReport(
            projectPath: report.projectPath,
            projectName: report.projectName,
            targetFrameworks: report.targetFrameworks,
            managesVersionsCentrally: report.managesVersionsCentrally,
            centralPackagesFile: report.centralPackagesFile,
            directReferences: report.directReferences.map { reference in
                NuGetDirectPackageReference(
                    id: "\(report.projectPath)::\(reference.packageId)",
                    packageID: reference.packageId,
                    authors: nil,
                    declaredVersion: reference.declaredVersion,
                    resolvedVersion: reference.resolvedVersion,
                    provenance: convert(provenance: reference.provenance),
                    provenanceDetail: reference.provenanceDetail,
                    declaredFilePath: reference.declaredFilePath,
                    declaredFileName: reference.declaredFileName,
                    declaredLine: reference.declaredLine.map(Int.init),
                    condition: reference.condition,
                    isConditionActive: reference.isConditionActive,
                    isCentrallyManaged: reference.isCentrallyManaged,
                    sharedProjectNames: reference.sharedProjectNames,
                    isEditableDirect: reference.isEditableDirect,
                    metadata: convert(metadata: reference.metadata)
                )
            },
            transitiveDependencies: report.transitiveDependencies.map { dependency in
                NuGetTransitiveDependency(
                    id: "\(report.projectPath)::\(dependency.packageId)",
                    packageID: dependency.packageId,
                    authors: nil,
                    resolvedVersion: dependency.resolvedVersion,
                    requiredBy: dependency.requiredBy,
                    requiredByDetail: dependency.requiredByDetail,
                    resolutionChain: dependency.resolutionChain,
                    metadata: convert(metadata: dependency.metadata)
                )
            },
            error: report.error
        )
    }

    private static func convert(preview: MinkRuntime.NugetUpdatePreview) -> NuGetUpdatePreview {
        NuGetUpdatePreview(
            packageID: preview.packageId,
            projectPath: preview.projectPath,
            projectName: preview.projectName,
            currentVersion: preview.currentVersion,
            targetVersion: preview.targetVersion,
            sourceKey: preview.sourceKey,
            declarationFilePath: preview.declarationFilePath,
            declarationFileName: preview.declarationFileName,
            declarationLine: preview.declarationLine.map(Int.init),
            isSharedCentral: preview.isSharedCentral,
            affectedProjectNames: preview.affectedProjectNames
        )
    }

    private static func convert(searchPackage: MinkRuntime.NugetSearchPackage) -> NuGetSearchPackage {
        NuGetSearchPackage(
            packageID: searchPackage.packageId,
            authors: searchPackage.authors,
            description: searchPackage.description,
            latestVersion: searchPackage.latestVersion,
            availableVersions: searchPackage.availableVersions,
            sourceKey: searchPackage.sourceKey,
            projectURL: searchPackage.projectUrl,
            licenseExpression: searchPackage.licenseExpression,
            repositoryURL: searchPackage.repositoryUrl,
            totalDownloads: searchPackage.totalDownloads,
            owners: searchPackage.owners,
            iconURL: searchPackage.iconUrl,
            licenseURL: searchPackage.licenseUrl,
            tags: searchPackage.tags,
            verified: searchPackage.verified
        )
    }

    private static func convert(search payload: MinkRuntime.NugetSearchEvent) -> NuGetSearchUpdate? {
        let outcome: NuGetSearchOutcome
        switch payload.outcome {
        case .searching:
            // The controller records the in-flight state when startSearch returns.
            return nil
        case .results:
            outcome = .results(
                packages: payload.packages.map(convert(searchPackage:)),
                totalHits: payload.totalHits
            )
        case .empty:
            outcome = .empty
        case .authFailed:
            outcome = .authFailed(
                sanitizedURL: payload.sanitizedUrl ?? "",
                message: payload.message ?? "Authentication failed."
            )
        case .cancelled:
            outcome = .cancelled
        case .sourceUnavailable:
            outcome = .sourceUnavailable(
                reason: payload.message ?? "The selected package source is unavailable."
            )
        case .error:
            outcome = .failed(message: payload.message ?? "NuGet search failed.")
        }
        return NuGetSearchUpdate(
            requestID: payload.requestId,
            sourceKey: payload.sourceKey,
            query: payload.query,
            outcome: outcome
        )
    }

    private static func convert(status: MinkRuntime.NugetUpdateStatus) -> NuGetUpdateStatus {
        switch status {
        case .updateAvailable: return .updateAvailable
        case .upToDate: return .upToDate
        case .unknown: return .unknown
        }
    }

    private static func convert(
        updateCheck payload: MinkRuntime.NugetUpdateCheckEvent
    ) -> NuGetUpdateCheckReport? {
        // Running is dispatched synchronously before the request ID returns.
        if payload.state == .running { return nil }
        let items = payload.items.map { item in
            NuGetPackageUpdateItem(
                id: "\(item.projectPath)::\(item.packageId)",
                packageID: item.packageId,
                authors: nil,
                projectPath: item.projectPath,
                projectName: item.projectName,
                installedVersion: item.installedVersion,
                latestVersion: item.latestVersion,
                status: convert(status: item.status),
                statusDetail: item.statusDetail,
                sourceKey: item.sourceKey,
                isPrerelease: item.isPrerelease
            )
        }
        var failedFeeds = payload.failedFeeds.map { failure in
            NuGetFeedCheckFailure(
                sourceKey: failure.sourceKey,
                sanitizedURL: failure.sanitizedUrl,
                message: failure.message
            )
        }
        if payload.state == .failed, failedFeeds.isEmpty {
            failedFeeds = [
                NuGetFeedCheckFailure(
                    sourceKey: "",
                    sanitizedURL: "",
                    message: payload.message ?? "Update check failed."
                ),
            ]
        }
        return NuGetUpdateCheckReport(
            projectPath: payload.projectPath,
            includePrerelease: payload.includePrerelease,
            checkedFeedCount: Int(payload.checkedFeedCount),
            confirmedFeedNames: payload.confirmedFeedNames,
            items: items,
            failedFeeds: failedFeeds,
            checkedAt: Date()
        )
    }

    private static func convert(kind: MinkRuntime.NugetMutationKind) -> NuGetMutationKind {
        switch kind {
        case .install: return .install
        case .update: return .update
        case .remove: return .remove
        }
    }

    private static func convert(
        state: MinkRuntime.NugetMutationState,
        step: MinkRuntime.NugetMutationStep
    ) -> (read: NuGetOperationStepStatus, write: NuGetOperationStepStatus, restore: NuGetOperationStepStatus) {
        if state == .succeeded || step == .done {
            return (.done, .done, .done)
        }
        switch state {
        case .running:
            switch step {
            case .readConfig: return (.inProgress, .pending, .pending)
            case .writeFile: return (.done, .inProgress, .pending)
            case .restoreVerify: return (.done, .done, .inProgress)
            case .done: return (.done, .done, .done)
            }
        case .failed, .cancelled:
            switch step {
            case .readConfig: return (.failed, .pending, .pending)
            case .writeFile: return (.done, .failed, .pending)
            case .restoreVerify: return (.done, .done, .failed)
            case .done: return (.done, .done, .done)
            }
        case .succeeded:
            return (.done, .done, .done)
        }
    }

    private static func convert(mutation payload: MinkRuntime.NugetMutationEvent) -> NuGetMutationUpdate {
        let steps = convert(state: payload.state, step: payload.step)
        let outcome: NuGetMutationOutcome
        switch payload.state {
        case .running:
            outcome = .inProgress
        case .succeeded:
            outcome = .succeeded
        case .failed, .cancelled:
            outcome = .failed(
                summary: payload.summary,
                detail: payload.detail ?? "",
                fileWasWritten: payload.fileModified,
                priorVerifiedVersion: payload.priorVersion
            )
        }
        return NuGetMutationUpdate(
            operationID: payload.operationId,
            kind: convert(kind: payload.kind),
            projectPath: payload.projectPath,
            projectName: payload.projectName,
            packageID: payload.packageId,
            version: payload.targetVersion ?? payload.priorVersion,
            sourceKey: payload.sourceKey,
            readStep: steps.read,
            writeStep: steps.write,
            restoreStep: steps.restore,
            outcome: outcome
        )
    }
}
