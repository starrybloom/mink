import Foundation
import Observation

/// Owns NuGet package management state for one workspace visit (#100–#106):
/// offline sources and references, single-source browse with stale-request
/// rejection, explicit install/update/remove confirmations, the #94 save guard,
/// and update-check reporting. All runtime access goes through `NuGetBackend`.
@Observable
@MainActor
public final class NuGetController {
    public let workspacePath: String

    @ObservationIgnored private let backend: any NuGetBackend
    @ObservationIgnored private let workspaceTools: WorkspaceToolsController?
    @ObservationIgnored private var eventToken: AnyObject?
    @ObservationIgnored private var isClosed = false

    // MARK: - Host hooks

    @ObservationIgnored public var dirtyDocumentsProvider: (() -> [BuildRunDirtyDocument])?
    @ObservationIgnored public var saveDocumentHandler: ((String) async -> BuildRunSaveResult)?
    @ObservationIgnored public var openFileHandler: ((String) -> Void)?

    // MARK: - Navigation & sidebar

    public var selectedSection: NuGetSection = .installed
    public var projects: [NuGetProjectItem]
    public var selectedProjectPath: String? {
        didSet {
            guard oldValue != selectedProjectPath else { return }
            selectedTransitivePackageID = nil
            postRemovalNotice = nil
            selectedUpdateItemIDs.removeAll()
            if let active = activeUpdateCheckRequestID {
                backend.cancelCheckUpdates(requestID: active)
                activeUpdateCheckRequestID = nil
                activeUpdateCheckProjectPath = nil
                activeUpdateCheckOnlySourceKey = nil
            }
        }
    }

    // MARK: - Sources (#100)

    public private(set) var sourcesReport: NuGetSourcesReport?
    public var selectedSourceKey: String? {
        didSet {
            guard oldValue != selectedSourceKey else { return }
            handleSourceSelectionChange()
        }
    }

    // MARK: - References (#101, #106)

    public private(set) var referencesByProjectPath: [String: NuGetProjectReferencesReport] = [:]
    public private(set) var selectedTransitivePackageID: String?

    // MARK: - Browse (#102)

    public var browseQuery = ""
    public var filterQuery = ""
    public var includePrerelease = false
    public private(set) var browseState: NuGetBrowseState = .idle
    public private(set) var activeSearchRequestID: UInt64?
    @ObservationIgnored private var activeSearchSourceKey: String?
    @ObservationIgnored private var activeSearchQuery: String?
    public private(set) var selectedBrowsePackageID: String?
    public private(set) var selectedBrowseVersion: String?
    public private(set) var cachedBrowsePackagesByID: [String: NuGetSearchPackage] = [:]

    // MARK: - Package details metadata

    public private(set) var packageDetailsByKey: [String: NuGetPackageMetadata] = [:]
    public private(set) var loadingDetailsKey: String?
    public private(set) var activeDetailsRequestID: UInt64?

    // MARK: - Trust gate (#27)

    public private(set) var pendingActionAfterTrust: NuGetPendingTrustAction?

    // MARK: - Save guard (#94)

    public private(set) var saveGuardState: NuGetSaveGuardState?
    @ObservationIgnored private var pendingGuardedMutation: PendingGuardedMutation?

    private enum PendingGuardedMutation {
        case install(NuGetInstallConfirmation)
        case update(NuGetUpdatePreview)
        case batchUpdate(NuGetBatchUpdatePreview)
        case remove(NuGetRemoveConfirmation)
    }

    // MARK: - Install (#103)

    public private(set) var pendingInstallConfirmation: NuGetInstallConfirmation?
    @ObservationIgnored private var pendingInstallReviewedSelection: String?
    @ObservationIgnored private var pendingInstallReviewedProject: NuGetProjectItem?
    public private(set) var activeInstallProgress: NuGetInstallProgress?
    public private(set) var installFailure: NuGetInstallFailure?

    // MARK: - Update checks (#104)

    public private(set) var updateCheckReport: NuGetUpdateCheckReport?
    public private(set) var activeUpdateCheckRequestID: UInt64?
    @ObservationIgnored private var activeUpdateCheckProjectPath: String?
    @ObservationIgnored private var activeUpdateCheckOnlySourceKey: String?

    public var isCheckingUpdates: Bool { activeUpdateCheckRequestID != nil }

    // MARK: - Update mutation (#105)

    public var selectedUpdateItemIDs: Set<String> = []
    public private(set) var pendingUpdateConfirmation: NuGetUpdatePreview?
    public private(set) var pendingBatchUpdateConfirmation: NuGetBatchUpdatePreview?
    public private(set) var activeUpdateOperation: NuGetUpdateProgress?
    public private(set) var updateFailure: NuGetUpdateFailure?

    // MARK: - Remove mutation (#106)

    public private(set) var pendingRemoveConfirmation: NuGetRemoveConfirmation?
    public private(set) var activeRemoveOperation: NuGetRemoveProgress?
    public private(set) var removeFailure: NuGetRemoveFailure?
    public private(set) var postRemovalNotice: NuGetPostRemovalNotice?

    // MARK: - Validation errors

    public private(set) var lastError: String?

    public init(
        workspacePath: String,
        backend: any NuGetBackend,
        workspaceTools: WorkspaceToolsController? = nil,
        projects: [NuGetProjectItem] = []
    ) {
        self.workspacePath = workspacePath
        self.backend = backend
        self.workspaceTools = workspaceTools
        self.projects = projects
        self.eventToken = backend.subscribeEvents { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleBackendEvent(event)
            }
        }
    }

    // MARK: - Derived state

    public var selectedProject: NuGetProjectItem? {
        guard let selectedProjectPath else { return nil }
        return projects.first { $0.path == selectedProjectPath }
    }

    public var selectedReferencesReport: NuGetProjectReferencesReport? {
        guard let selectedProjectPath else { return nil }
        return referencesByProjectPath[selectedProjectPath]
    }

    public var directReferences: [NuGetDirectPackageReference] {
        if let selectedProjectPath {
            return referencesByProjectPath[selectedProjectPath]?.directReferences ?? []
        }
        return projects.flatMap { referencesByProjectPath[$0.path]?.directReferences ?? [] }
    }

    /// Groups installed direct references by Package ID across the selected
    /// project or all workspace projects (deduplicating solution-level lists
    /// like Visual Studio's Manage NuGet Packages for Solution).
    public var installedPackageGroups: [NuGetInstalledPackageGroup] {
        let scopedProjects: [NuGetProjectItem] = {
            if let selectedProjectPath,
               let match = projects.first(where: { $0.path == selectedProjectPath }) {
                return [match]
            }
            return projects
        }()
        var order: [String] = []
        var buckets: [String: (packageID: String, authors: String?, entries: [NuGetInstalledProjectEntry])] = [:]
        for project in scopedProjects {
            guard let report = referencesByProjectPath[project.path] else { continue }
            for ref in report.directReferences {
                let key = ref.packageID.lowercased()
                if var bucket = buckets[key] {
                    if bucket.authors == nil { bucket.authors = ref.authors }
                    bucket.entries.append(NuGetInstalledProjectEntry(project: project, reference: ref))
                    buckets[key] = bucket
                } else {
                    order.append(key)
                    buckets[key] = (
                        packageID: ref.packageID,
                        authors: ref.authors,
                        entries: [NuGetInstalledProjectEntry(project: project, reference: ref)]
                    )
                }
            }
        }
        return order.compactMap { key in
            guard let bucket = buckets[key] else { return nil }
            let cachedAuthors = cachedBrowsePackagesByID[key]?.authors
            let authors = (bucket.authors?.isEmpty == false ? bucket.authors : nil)
                ?? (cachedAuthors?.isEmpty == false ? cachedAuthors : nil)
            return NuGetInstalledPackageGroup(
                packageID: bucket.packageID,
                authors: authors,
                entries: bucket.entries
            )
        }
    }

    public var transitiveDependencies: [NuGetTransitiveDependency] {
        if let selectedProjectPath {
            return referencesByProjectPath[selectedProjectPath]?.transitiveDependencies ?? []
        }
        return projects.flatMap { referencesByProjectPath[$0.path]?.transitiveDependencies ?? [] }
    }

    public var isSelectedProjectEmpty: Bool {
        guard let selectedProjectPath else { return false }
        guard let report = referencesByProjectPath[selectedProjectPath] else { return false }
        return report.directReferences.isEmpty
    }

    public var selectedTransitiveDependency: NuGetTransitiveDependency? {
        guard let selectedTransitivePackageID else { return nil }
        return transitiveDependencies.first { $0.packageID == selectedTransitivePackageID }
    }

    public func selectTransitivePackage(_ packageID: String?) {
        selectedTransitivePackageID = packageID
    }

    /// Replaces the workspace project list while keeping a still-present
    /// selection and clearing one that no longer exists.
    public func setProjects(_ newProjects: [NuGetProjectItem]) {
        guard !isClosed else { return }
        projects = newProjects
        if let selectedProjectPath,
           !newProjects.contains(where: { $0.path == selectedProjectPath }) {
            self.selectedProjectPath = nil
        }
    }

    /// Loads sources and missing project references strictly offline.
    public func loadOfflineWorkspace() {
        guard !isClosed else { return }
        loadSourcesOffline()
        for project in projects where referencesByProjectPath[project.path] == nil {
            loadReferencesOffline(forProjectPath: project.path)
        }
    }

    public var selectedSource: NuGetPackageSource? {
        guard let selectedSourceKey, let report = sourcesReport else { return nil }
        return report.sources.first { $0.key == selectedSourceKey }
    }

    public var browsePackages: [NuGetSearchPackage] {
        if case let .results(_, _, packages, _) = browseState {
            return packages
        }
        return []
    }

    public var selectedBrowsePackage: NuGetSearchPackage? {
        guard let selectedBrowsePackageID else { return nil }
        return browsePackages.first {
            $0.packageID == selectedBrowsePackageID || $0.id == selectedBrowsePackageID
        }
    }

    // MARK: - Offline loading (#100, #101)

    @discardableResult
    public func loadSourcesOffline() -> NuGetSourcesReport? {
        guard !isClosed else { return nil }
        let report = backend.listSources()
        sourcesReport = report
        if let selected = selectedSourceKey,
           report.sources.contains(where: { $0.key == selected && $0.status == .enabled }) {
            return report
        }
        selectedSourceKey = report.sources.first(where: { $0.status == .enabled })?.key
        return report
    }

    @discardableResult
    public func loadReferencesOffline(forProjectPath projectPath: String) -> NuGetProjectReferencesReport? {
        guard !isClosed else { return nil }
        let report = backend.inspectReferences(projectPath: projectPath)
        referencesByProjectPath[projectPath] = report
        return report
    }

    // MARK: - Package details metadata

    private static func detailsKey(packageID: String, version: String) -> String {
        "\(packageID.lowercased())@\(version.lowercased())"
    }

    private func offlineMetadata(forPackageID packageID: String, version: String?) -> NuGetPackageMetadata? {
        let idLower = packageID.lowercased()
        let versionLower = version?.lowercased()
        for report in referencesByProjectPath.values {
            for reference in report.directReferences where reference.packageID.lowercased() == idLower {
                let referenceVersion = reference.resolvedVersion ?? reference.declaredVersion
                if let versionLower, referenceVersion?.lowercased() != versionLower {
                    continue
                }
                if let metadata = reference.metadata {
                    return metadata
                }
            }
            for dependency in report.transitiveDependencies where dependency.packageID.lowercased() == idLower {
                if let versionLower, dependency.resolvedVersion.lowercased() != versionLower {
                    continue
                }
                if let metadata = dependency.metadata {
                    return metadata
                }
            }
        }
        return nil
    }

    /// Returns cached online details or offline local-cache metadata for a package.
    public func resolvedMetadata(forPackageID packageID: String, version: String?) -> NuGetPackageMetadata? {
        let trimmedID = packageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }
        let trimmedVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedVersion, !trimmedVersion.isEmpty {
            let key = Self.detailsKey(packageID: trimmedID, version: trimmedVersion)
            if let cached = packageDetailsByKey[key] {
                return cached
            }
            return offlineMetadata(forPackageID: trimmedID, version: trimmedVersion)
        }
        if let cachedKey = packageDetailsByKey.keys.first(where: {
            $0.hasPrefix("\(trimmedID.lowercased())@")
        }), let cached = packageDetailsByKey[cachedKey] {
            return cached
        }
        return offlineMetadata(forPackageID: trimmedID, version: nil)
    }

    /// Loads metadata on demand unless it is already cached or available offline.
    public func loadPackageDetailsIfNeeded(packageID: String, version: String, sourceKey: String? = nil) {
        guard !isClosed else { return }
        let trimmedID = packageID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedVersion.isEmpty else { return }
        let key = Self.detailsKey(packageID: trimmedID, version: trimmedVersion)
        if packageDetailsByKey[key] != nil {
            return
        }
        if let offline = offlineMetadata(forPackageID: trimmedID, version: trimmedVersion) {
            packageDetailsByKey[key] = offline
            return
        }
        if activeDetailsRequestID != nil, loadingDetailsKey == key {
            return
        }
        let effectiveSourceKey = sourceKey
            ?? selectedSourceKey
            ?? cachedBrowsePackagesByID[trimmedID.lowercased()]?.sourceKey
        guard let effectiveSourceKey, !effectiveSourceKey.isEmpty,
              enabledSource(forKey: effectiveSourceKey) != nil else { return }
        if let tools = workspaceTools {
            guard !tools.isClosed, tools.hasLoadedTrust, tools.isTrusted else { return }
        }
        if let active = activeDetailsRequestID {
            backend.cancelPackageDetails(requestID: active)
            activeDetailsRequestID = nil
            loadingDetailsKey = nil
        }
        let requestID = backend.fetchPackageDetails(
            sourceKey: effectiveSourceKey,
            packageID: trimmedID,
            version: trimmedVersion
        )
        if requestID == 0 {
            activeDetailsRequestID = nil
            loadingDetailsKey = nil
        } else {
            activeDetailsRequestID = requestID
            loadingDetailsKey = key
        }
    }

    private func handlePackageDetailsLoaded(
        requestID: UInt64,
        sourceKey: String,
        packageID: String,
        version: String,
        metadata: NuGetPackageMetadata?,
        error: String?
    ) {
        guard let active = activeDetailsRequestID, requestID == active else { return }
        activeDetailsRequestID = nil
        loadingDetailsKey = nil
        if let metadata {
            packageDetailsByKey[Self.detailsKey(packageID: packageID, version: version)] = metadata
        }
    }

    // MARK: - Browse (#102)

    public func selectBrowsePackage(id: String) {
        selectedBrowsePackageID = id
        if let package = browsePackages.first(where: { $0.packageID == id || $0.id == id }) {
            selectedBrowseVersion = package.latestVersion
        } else {
            selectedBrowseVersion = nil
        }
    }

    public func selectBrowseVersion(_ version: String?) {
        selectedBrowseVersion = version
    }

    public func search(query: String) {
        guard !isClosed else { return }
        lastError = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        browseQuery = query

        guard let sourceKey = selectedSourceKey, enabledSource(forKey: sourceKey) != nil else {
            cancelActiveSearch()
            selectedBrowsePackageID = nil
            selectedBrowseVersion = nil
            browseState = .sourceUnavailable(
                sourceKey: selectedSourceKey ?? "",
                reason: "No enabled package source is selected."
            )
            return
        }

        let action = NuGetPendingTrustAction.search(
            sourceKey: sourceKey,
            query: trimmed,
            includePrerelease: includePrerelease
        )
        guard shouldStartNow(for: action) else {
            cancelActiveSearch()
            selectedBrowsePackageID = nil
            selectedBrowseVersion = nil
            browseState = .idle
            return
        }
        startSearchNow(sourceKey: sourceKey, query: trimmed, includePrerelease: includePrerelease)
    }

    /// Auto-loads packages from the selected enabled source when Browse opens
    /// without prompting for trust unexpectedly on an untrusted workspace.
    public func browseSelectedSourceIfTrusted(query: String? = nil) {
        guard !isClosed else { return }
        let targetQuery = (query ?? browseQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sourceKey = selectedSourceKey, enabledSource(forKey: sourceKey) != nil else {
            browseState = .sourceUnavailable(
                sourceKey: selectedSourceKey ?? "",
                reason: "No enabled package source is selected."
            )
            return
        }
        if let tools = workspaceTools {
            guard tools.hasLoadedTrust && tools.isTrusted && !tools.isClosed else {
                return
            }
        }
        startSearchNow(sourceKey: sourceKey, query: targetQuery, includePrerelease: includePrerelease)
    }

    public var isWorkspaceRestrictedForOnlineFeeds: Bool {
        guard let tools = workspaceTools else { return false }
        return tools.hasLoadedTrust && !tools.isTrusted
    }

    public func requestWorkspaceTrustForOnlineFeeds() {
        workspaceTools?.requestWorkspaceTrust()
    }

    public func knownVersions(forPackageID packageID: String) -> [String] {
        var versions: [String] = []
        func appendUnique(_ value: String?) {
            guard let value, !value.isEmpty else { return }
            if !versions.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                versions.append(value)
            }
        }
        if let cached = cachedBrowsePackagesByID[packageID.lowercased()] {
            for v in cached.availableVersions { appendUnique(v) }
            appendUnique(cached.latestVersion)
        }
        if let report = updateCheckReport {
            for item in report.items where item.packageID.caseInsensitiveCompare(packageID) == .orderedSame {
                appendUnique(item.latestVersion)
                appendUnique(item.installedVersion)
            }
        }
        for report in referencesByProjectPath.values {
            for ref in report.directReferences where ref.packageID.caseInsensitiveCompare(packageID) == .orderedSame {
                appendUnique(ref.resolvedVersion)
                appendUnique(ref.declaredVersion)
            }
        }
        return versions
    }

    public func cachedMetadata(forPackageID packageID: String) -> NuGetSearchPackage? {
        cachedBrowsePackagesByID[packageID.lowercased()]
    }

    public func dismissPostRemovalNotice() {
        postRemovalNotice = nil
    }

    public func dismissInstallFailure() {
        installFailure = nil
    }

    public func dismissUpdateFailure() {
        updateFailure = nil
    }

    public func dismissRemoveFailure() {
        removeFailure = nil
    }

    public func cancelSearch() {
        guard !isClosed else { return }
        let context: (sourceKey: String, query: String)?
        if let requestID = activeSearchRequestID {
            context = (activeSearchSourceKey ?? selectedSourceKey ?? "", activeSearchQuery ?? "")
            backend.cancelSearch(requestID: requestID)
            invalidateActiveSearch()
        } else {
            context = browseContext(from: browseState)
        }
        selectedBrowsePackageID = nil
        selectedBrowseVersion = nil
        guard let context else { return }
        browseState = .cancelled(sourceKey: context.sourceKey, query: context.query)
    }

    private func enabledSource(forKey key: String) -> NuGetPackageSource? {
        sourcesReport?.sources.first { $0.key == key && $0.status == .enabled }
    }

    private func handleSourceSelectionChange() {
        if let requestID = activeSearchRequestID {
            let sourceKey = activeSearchSourceKey ?? selectedSourceKey ?? ""
            let query = activeSearchQuery ?? ""
            backend.cancelSearch(requestID: requestID)
            invalidateActiveSearch()
            browseState = .cancelled(sourceKey: sourceKey, query: query)
        } else {
            switch browseState {
            case .idle, .sourceUnavailable:
                break
            default:
                browseState = .idle
            }
        }
        selectedBrowsePackageID = nil
        selectedBrowseVersion = nil
    }

    private func startSearchNow(sourceKey: String, query: String, includePrerelease: Bool) {
        guard !isClosed else { return }
        if let active = activeSearchRequestID {
            backend.cancelSearch(requestID: active)
        }
        invalidateActiveSearch()
        selectedBrowsePackageID = nil
        selectedBrowseVersion = nil
        let requestID = backend.startSearch(
            sourceKey: sourceKey,
            query: query,
            includePrerelease: includePrerelease
        )
        activeSearchRequestID = requestID
        activeSearchSourceKey = sourceKey
        activeSearchQuery = query
        browseState = .searching(requestID: requestID, sourceKey: sourceKey, query: query)
    }

    private func cancelActiveSearch() {
        if let requestID = activeSearchRequestID {
            backend.cancelSearch(requestID: requestID)
        }
        invalidateActiveSearch()
    }

    private func invalidateActiveSearch() {
        activeSearchRequestID = nil
        activeSearchSourceKey = nil
        activeSearchQuery = nil
    }

    private func browseContext(from state: NuGetBrowseState) -> (sourceKey: String, query: String)? {
        switch state {
        case .idle, .sourceUnavailable:
            return nil
        case let .searching(_, sourceKey, query):
            return (sourceKey, query)
        case let .results(sourceKey, query, _, _):
            return (sourceKey, query)
        case let .empty(sourceKey, query):
            return (sourceKey, query)
        case let .authFailed(sourceKey, query, _, _):
            return (sourceKey, query)
        case let .cancelled(sourceKey, query):
            return (sourceKey, query)
        case let .error(sourceKey, query, _):
            return (sourceKey, query)
        }
    }

    private func handleSearchUpdate(_ update: NuGetSearchUpdate) {
        guard let activeID = activeSearchRequestID,
              update.requestID == activeID,
              update.sourceKey == activeSearchSourceKey,
              update.query == activeSearchQuery,
              update.sourceKey == selectedSourceKey else { return }
        invalidateActiveSearch()
        switch update.outcome {
        case let .results(packages, totalHits):
            for pkg in packages {
                cachedBrowsePackagesByID[pkg.packageID.lowercased()] = pkg
            }
            browseState = .results(
                sourceKey: update.sourceKey,
                query: update.query,
                packages: packages,
                totalHits: totalHits
            )
            if selectedBrowsePackageID == nil, let first = packages.first {
                selectedBrowsePackageID = first.packageID
                selectedBrowseVersion = first.latestVersion
            }
        case .empty:
            browseState = .empty(sourceKey: update.sourceKey, query: update.query)
        case let .authFailed(sanitizedURL, message):
            browseState = .authFailed(
                sourceKey: update.sourceKey,
                query: update.query,
                sanitizedURL: NuGetSanitizer.sanitizeURL(sanitizedURL),
                message: NuGetSanitizer.sanitizeMessage(message)
            )
        case .cancelled:
            selectedBrowsePackageID = nil
            selectedBrowseVersion = nil
            browseState = .cancelled(sourceKey: update.sourceKey, query: update.query)
        case let .sourceUnavailable(reason):
            selectedBrowsePackageID = nil
            selectedBrowseVersion = nil
            browseState = .sourceUnavailable(
                sourceKey: update.sourceKey,
                reason: NuGetSanitizer.sanitizeMessage(reason)
            )
        case let .failed(message):
            browseState = .error(
                sourceKey: update.sourceKey,
                query: update.query,
                message: NuGetSanitizer.sanitizeMessage(message)
            )
        }
    }

    // MARK: - Trust gate (#27)

    private func shouldStartNow(for action: NuGetPendingTrustAction) -> Bool {
        guard let tools = workspaceTools else {
            pendingActionAfterTrust = nil
            return true
        }
        if tools.isClosed {
            pendingActionAfterTrust = nil
            return false
        }
        if !tools.hasLoadedTrust {
            pendingActionAfterTrust = action
            Task { [weak self] in
                await tools.ensureTrustLoaded()
                guard let self, !self.isClosed, self.pendingActionAfterTrust == action else { return }
                self.resumeTrustDependentAction(action)
            }
            return false
        }
        if tools.isTrusted {
            pendingActionAfterTrust = nil
            return true
        }
        pendingActionAfterTrust = action
        tools.requestWorkspaceTrust()
        return false
    }

    private func resumeTrustDependentAction(_ action: NuGetPendingTrustAction) {
        guard !isClosed else { return }
        guard let tools = workspaceTools else {
            pendingActionAfterTrust = nil
            executeTrustResumedAction(action)
            return
        }
        guard !tools.isClosed else {
            pendingActionAfterTrust = nil
            return
        }
        if tools.isTrusted {
            pendingActionAfterTrust = nil
            executeTrustResumedAction(action)
        } else {
            pendingActionAfterTrust = action
            tools.requestWorkspaceTrust()
        }
    }

    private func executeTrustResumedAction(_ action: NuGetPendingTrustAction) {
        switch action {
        case let .search(sourceKey, query, includePrerelease):
            guard selectedSourceKey == sourceKey, enabledSource(forKey: sourceKey) != nil else {
                browseState = .sourceUnavailable(
                    sourceKey: sourceKey,
                    reason: "The selected package source is unavailable."
                )
                return
            }
            startSearchNow(sourceKey: sourceKey, query: query, includePrerelease: includePrerelease)
        case let .checkUpdates(projectPath, includePrerelease):
            guard (selectedProjectPath ?? workspacePath) == projectPath else { return }
            startUpdateCheckNow(
                projectPath: projectPath,
                includePrerelease: includePrerelease,
                onlySourceKey: nil
            )
        case let .recheckFailedFeed(sourceKey, projectPath, includePrerelease):
            guard (selectedProjectPath ?? workspacePath) == projectPath else { return }
            startUpdateCheckNow(
                projectPath: projectPath,
                includePrerelease: includePrerelease,
                onlySourceKey: sourceKey
            )
        }
    }

    public func workspaceTrustDidChange() {
        guard !isClosed else { return }
        guard let tools = workspaceTools, tools.isTrusted else {
            pendingActionAfterTrust = nil
            return
        }
        guard let action = pendingActionAfterTrust else { return }
        pendingActionAfterTrust = nil
        executeTrustResumedAction(action)
    }

    public func cancelPendingActionAfterTrust() {
        pendingActionAfterTrust = nil
    }

    // MARK: - Update checks (#104)

    public func checkForUpdates() {
        guard !isClosed else { return }
        lastError = nil
        let projectPath = selectedProjectPath ?? workspacePath
        let prerelease = includePrerelease
        let action = NuGetPendingTrustAction.checkUpdates(
            projectPath: projectPath,
            includePrerelease: prerelease
        )
        guard shouldStartNow(for: action) else { return }
        startUpdateCheckNow(projectPath: projectPath, includePrerelease: prerelease, onlySourceKey: nil)
    }

    public func recheckFailedFeed(sourceKey: String) {
        guard !isClosed else { return }
        lastError = nil
        let projectPath = selectedProjectPath ?? updateCheckReport?.projectPath ?? workspacePath
        let prerelease = includePrerelease
        let action = NuGetPendingTrustAction.recheckFailedFeed(
            sourceKey: sourceKey,
            projectPath: projectPath,
            includePrerelease: prerelease
        )
        guard shouldStartNow(for: action) else { return }
        startUpdateCheckNow(
            projectPath: projectPath,
            includePrerelease: prerelease,
            onlySourceKey: sourceKey
        )
    }

    private func startUpdateCheckNow(
        projectPath: String,
        includePrerelease: Bool,
        onlySourceKey: String?
    ) {
        guard !isClosed else { return }
        if let active = activeUpdateCheckRequestID {
            backend.cancelCheckUpdates(requestID: active)
            activeUpdateCheckRequestID = nil
            activeUpdateCheckProjectPath = nil
            activeUpdateCheckOnlySourceKey = nil
        }
        pendingActionAfterTrust = nil
        let requestID = backend.startCheckUpdates(
            projectPath: projectPath,
            includePrerelease: includePrerelease,
            onlySourceKey: onlySourceKey
        )
        activeUpdateCheckRequestID = requestID
        activeUpdateCheckProjectPath = projectPath
        activeUpdateCheckOnlySourceKey = onlySourceKey
    }

    private func handleUpdateCheckCompleted(requestID: UInt64, report: NuGetUpdateCheckReport) {
        guard let activeID = activeUpdateCheckRequestID,
              requestID == activeID,
              let projectPath = activeUpdateCheckProjectPath,
              report.projectPath == projectPath,
              (selectedProjectPath ?? workspacePath) == projectPath else { return }
        let recheckedSourceKey = activeUpdateCheckOnlySourceKey
        activeUpdateCheckRequestID = nil
        activeUpdateCheckProjectPath = nil
        activeUpdateCheckOnlySourceKey = nil
        if let recheckedSourceKey,
           let existing = updateCheckReport,
           existing.projectPath == report.projectPath,
           existing.includePrerelease == report.includePrerelease {
            updateCheckReport = Self.mergeRecheckedUpdateReport(
                existing: existing,
                recheck: report,
                recheckedSourceKey: recheckedSourceKey
            )
        } else {
            selectedUpdateItemIDs.removeAll()
            updateCheckReport = report
        }
        pruneStaleUpdateSelection()
    }

    private func pruneStaleUpdateSelection() {
        guard let report = updateCheckReport else {
            selectedUpdateItemIDs.removeAll()
            return
        }
        let activeIDs = Set(report.items.filter { $0.status == .updateAvailable }.map(\.id))
        selectedUpdateItemIDs.formIntersection(activeIDs)
    }

    private func handleUpdateCheckCancelled(requestID: UInt64) {
        guard activeUpdateCheckRequestID == requestID else { return }
        activeUpdateCheckRequestID = nil
        activeUpdateCheckProjectPath = nil
        activeUpdateCheckOnlySourceKey = nil
    }

    private static func mergeRecheckedUpdateReport(
        existing: NuGetUpdateCheckReport,
        recheck: NuGetUpdateCheckReport,
        recheckedSourceKey: String
    ) -> NuGetUpdateCheckReport {
        var confirmed = existing.confirmedFeedNames
        for name in recheck.confirmedFeedNames {
            if !confirmed.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                confirmed.append(name)
            }
        }
        var failed = existing.failedFeeds.filter {
            $0.sourceKey.caseInsensitiveCompare(recheckedSourceKey) != .orderedSame
        }
        for failure in recheck.failedFeeds {
            if !failed.contains(where: { $0.sourceKey.caseInsensitiveCompare(failure.sourceKey) == .orderedSame }) {
                failed.append(failure)
            }
        }
        let recheckByKey = Dictionary(
            recheck.items.map { ("\($0.projectPath)::\($0.packageID.lowercased())", $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        var seenKeys: Set<String> = []
        var mergedItems: [NuGetPackageUpdateItem] = existing.items.map { oldItem in
            let key = "\(oldItem.projectPath)::\(oldItem.packageID.lowercased())"
            seenKeys.insert(key)
            guard let newItem = recheckByKey[key] else {
                return oldItem
            }
            switch (oldItem.status, newItem.status) {
            case (_, .updateAvailable):
                return newItem
            case (.updateAvailable, _):
                return oldItem
            case (.unknown, .upToDate):
                return failed.isEmpty ? newItem : oldItem
            case (.upToDate, _):
                return failed.isEmpty ? oldItem : newItem
            case (.unknown, .unknown):
                return newItem.latestVersion != nil ? newItem : oldItem
            }
        }
        for newItem in recheck.items {
            let key = "\(newItem.projectPath)::\(newItem.packageID.lowercased())"
            if !seenKeys.contains(key) {
                mergedItems.append(newItem)
            }
        }
        return NuGetUpdateCheckReport(
            projectPath: existing.projectPath,
            includePrerelease: existing.includePrerelease,
            checkedFeedCount: max(confirmed.count + failed.count, existing.checkedFeedCount),
            confirmedFeedNames: confirmed,
            items: mergedItems,
            failedFeeds: failed,
            checkedAt: recheck.checkedAt
        )
    }

    // MARK: - Install (#103)

    @discardableResult
    public func requestInstall(
        packageID: String,
        version: String,
        destinationProjectPath: String
    ) -> Bool {
        guard !isClosed else { return false }
        installFailure = nil
        lastError = nil
        guard let project = projects.first(where: { $0.path == destinationProjectPath }) else {
            pendingInstallConfirmation = nil
            pendingInstallReviewedSelection = nil
            pendingInstallReviewedProject = nil
            lastError = "The destination project is no longer available."
            return false
        }
        guard let sourceKey = selectedSourceKey ?? selectedBrowsePackage?.sourceKey,
              !sourceKey.isEmpty else {
            pendingInstallConfirmation = nil
            pendingInstallReviewedSelection = nil
            pendingInstallReviewedProject = nil
            lastError = "Select a package source before installing \(packageID)."
            return false
        }
        let report = referencesByProjectPath[destinationProjectPath]
        let isCentrallyManaged = report?.managesVersionsCentrally == true
            || report?.directReferences.first(where: { $0.packageID == packageID })?.isCentrallyManaged == true
        pendingInstallConfirmation = NuGetInstallConfirmation(
            packageID: packageID,
            version: version,
            sourceKey: sourceKey,
            destinationProjectPath: project.path,
            destinationProjectName: project.name,
            destinationProjectFileName: Self.fileName(forProjectPath: project.path),
            isCentrallyManaged: isCentrallyManaged
        )
        pendingInstallReviewedSelection = selectedProjectPath
        pendingInstallReviewedProject = project
        return true
    }

    public func cancelInstallConfirmation() {
        guard !isClosed else { return }
        pendingInstallConfirmation = nil
        pendingInstallReviewedSelection = nil
        pendingInstallReviewedProject = nil
        if case .install = pendingGuardedMutation {
            pendingGuardedMutation = nil
            saveGuardState = nil
        }
    }

    public func confirmInstall() {
        guard !isClosed, let confirmation = pendingInstallConfirmation else { return }
        lastError = nil
        guard destinationProjectMatches(confirmation) else {
            let message = "The destination project changed before install. Nothing was modified."
            let prior = verifiedInstalledVersion(
                projectPath: confirmation.destinationProjectPath,
                packageID: confirmation.packageID
            )
            pendingInstallConfirmation = nil
            pendingInstallReviewedSelection = nil
            pendingInstallReviewedProject = nil
            installFailure = NuGetInstallFailure(
                packageID: confirmation.packageID,
                version: confirmation.version,
                sourceKey: confirmation.sourceKey,
                destinationProjectPath: confirmation.destinationProjectPath,
                destinationProjectName: confirmation.destinationProjectName,
                summary: message,
                detail: "The project no longer matches the reviewed confirmation.",
                fileWasWritten: false,
                priorVerifiedVersion: prior
            )
            lastError = message
            return
        }
        if installSaveGuardIfNeeded(
            action: .install,
            pending: .install(confirmation),
            relevantProjectPath: confirmation.destinationProjectPath
        ) {
            return
        }
        beginInstall(confirmation)
    }

    private func destinationProjectMatches(_ confirmation: NuGetInstallConfirmation) -> Bool {
        guard selectedProjectPath == pendingInstallReviewedSelection else { return false }
        guard let reviewed = pendingInstallReviewedProject,
              let project = projects.first(where: { $0.path == confirmation.destinationProjectPath }),
              project == reviewed else { return false }
        return project.name == confirmation.destinationProjectName
            && Self.fileName(forProjectPath: project.path) == confirmation.destinationProjectFileName
    }

    private func beginInstall(_ confirmation: NuGetInstallConfirmation) {
        guard !isClosed else { return }
        let request = NuGetInstallRequest(
            packageID: confirmation.packageID,
            version: confirmation.version,
            sourceKey: confirmation.sourceKey,
            destinationProjectPath: confirmation.destinationProjectPath,
            destinationProjectName: confirmation.destinationProjectName,
            destinationProjectFileName: confirmation.destinationProjectFileName,
            isCentrallyManaged: confirmation.isCentrallyManaged
        )
        let operationID = backend.startInstall(request: request)
        activeInstallProgress = NuGetInstallProgress(
            operationID: operationID,
            packageID: confirmation.packageID,
            version: confirmation.version,
            sourceKey: confirmation.sourceKey,
            destinationProjectPath: confirmation.destinationProjectPath,
            destinationProjectName: confirmation.destinationProjectName
        )
        pendingInstallConfirmation = nil
        pendingInstallReviewedSelection = nil
        pendingInstallReviewedProject = nil
        installFailure = nil
    }

    private func handleInstallUpdate(_ update: NuGetMutationUpdate) {
        guard let progress = activeInstallProgress,
              update.operationID == progress.operationID,
              update.kind == .install else { return }
        switch update.outcome {
        case .inProgress:
            activeInstallProgress = NuGetInstallProgress(
                operationID: progress.operationID,
                packageID: progress.packageID,
                version: progress.version,
                sourceKey: progress.sourceKey,
                destinationProjectPath: progress.destinationProjectPath,
                destinationProjectName: progress.destinationProjectName,
                readStep: update.readStep,
                writeStep: update.writeStep,
                restoreStep: update.restoreStep
            )
        case .succeeded:
            activeInstallProgress = nil
            installFailure = nil
            loadReferencesOffline(forProjectPath: progress.destinationProjectPath)
        case let .failed(summary, detail, fileWasWritten, priorVerifiedVersion):
            activeInstallProgress = nil
            installFailure = NuGetInstallFailure(
                packageID: progress.packageID,
                version: progress.version,
                sourceKey: progress.sourceKey,
                destinationProjectPath: progress.destinationProjectPath,
                destinationProjectName: progress.destinationProjectName,
                summary: summary,
                detail: detail,
                fileWasWritten: fileWasWritten,
                priorVerifiedVersion: priorVerifiedVersion ?? verifiedInstalledVersion(
                    projectPath: progress.destinationProjectPath,
                    packageID: progress.packageID
                )
            )
        }
    }

    // MARK: - Update mutation (#105)

    @discardableResult
    public func requestUpdate(
        packageID: String,
        projectPath: String,
        targetVersion: String,
        sourceKey: String
    ) -> Bool {
        guard !isClosed else { return false }
        updateFailure = nil
        lastError = nil
        guard let preview = backend.previewUpdate(
            projectPath: projectPath,
            packageID: packageID,
            targetVersion: targetVersion,
            sourceKey: sourceKey
        ) else {
            pendingUpdateConfirmation = nil
            lastError = "Unable to preview the update for \(packageID) to \(targetVersion)."
            return false
        }
        pendingUpdateConfirmation = preview
        return true
    }

    public func cancelUpdateConfirmation() {
        guard !isClosed else { return }
        pendingUpdateConfirmation = nil
        if case .update = pendingGuardedMutation {
            pendingGuardedMutation = nil
            saveGuardState = nil
        }
    }

    public func confirmUpdate() {
        guard !isClosed, let preview = pendingUpdateConfirmation else { return }
        lastError = nil
        if installSaveGuardIfNeeded(
            action: .update,
            pending: .update(preview),
            relevantProjectPath: preview.projectPath
        ) {
            return
        }
        beginUpdate(preview)
    }

    public func toggleUpdateSelection(itemID: String) {
        guard !isClosed else { return }
        if selectedUpdateItemIDs.contains(itemID) {
            selectedUpdateItemIDs.remove(itemID)
        } else {
            selectedUpdateItemIDs.insert(itemID)
        }
    }

    public func selectAllUpdates(in items: [NuGetPackageUpdateItem]) {
        guard !isClosed else { return }
        selectedUpdateItemIDs = Set(
            items.filter { $0.status == .updateAvailable }.map(\.id)
        )
    }

    public func deselectAllUpdates() {
        guard !isClosed else { return }
        selectedUpdateItemIDs.removeAll()
    }

    public func setAllUpdatesSelected(_ selected: Bool, in items: [NuGetPackageUpdateItem]) {
        guard !isClosed else { return }
        if selected {
            selectAllUpdates(in: items)
        } else {
            deselectAllUpdates()
        }
    }

    public func selectedUpdatableItems(
        in items: [NuGetPackageUpdateItem]
    ) -> [NuGetPackageUpdateItem] {
        items.filter { $0.status == .updateAvailable && selectedUpdateItemIDs.contains($0.id) }
    }

    @discardableResult
    public func requestBatchUpdate(items: [NuGetPackageUpdateItem]) -> Bool {
        guard !isClosed else { return false }
        updateFailure = nil
        lastError = nil
        pendingBatchUpdateConfirmation = nil
        let updatable = items.filter { item in
            guard item.status == .updateAvailable,
                  let latest = item.latestVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !latest.isEmpty else { return false }
            return true
        }
        guard !updatable.isEmpty else { return false }
        if updatable.count == 1 {
            let item = updatable[0]
            let targetVersion = item.latestVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return requestUpdate(
                packageID: item.packageID,
                projectPath: item.projectPath,
                targetVersion: targetVersion,
                sourceKey: effectiveSourceKey(for: item)
            )
        }
        let previews = updatable.map { item -> NuGetUpdatePreview in
            let targetVersion = item.latestVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sourceKey = effectiveSourceKey(for: item)
            if let preview = backend.previewUpdate(
                projectPath: item.projectPath,
                packageID: item.packageID,
                targetVersion: targetVersion,
                sourceKey: sourceKey
            ) {
                return preview
            }
            return fallbackUpdatePreview(
                for: item,
                targetVersion: targetVersion,
                sourceKey: sourceKey
            )
        }
        pendingUpdateConfirmation = nil
        pendingBatchUpdateConfirmation = NuGetBatchUpdatePreview(items: previews)
        return true
    }

    public func cancelBatchUpdateConfirmation() {
        guard !isClosed else { return }
        pendingBatchUpdateConfirmation = nil
        if case .batchUpdate = pendingGuardedMutation {
            pendingGuardedMutation = nil
            saveGuardState = nil
        }
    }

    public func confirmBatchUpdate() {
        guard !isClosed, let batch = pendingBatchUpdateConfirmation else { return }
        lastError = nil
        if installBatchSaveGuardIfNeeded(
            action: .update,
            pending: .batchUpdate(batch),
            relevantProjectPaths: batch.affectedProjectPaths
        ) {
            return
        }
        beginBatchUpdate(batch)
    }

    private func effectiveSourceKey(for item: NuGetPackageUpdateItem) -> String {
        if let sourceKey = item.sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceKey.isEmpty {
            return sourceKey
        }
        return selectedSourceKey ?? ""
    }

    private func fallbackUpdatePreview(
        for item: NuGetPackageUpdateItem,
        targetVersion: String,
        sourceKey: String
    ) -> NuGetUpdatePreview {
        let packageID = item.packageID.trimmingCharacters(in: .whitespacesAndNewlines)
        let reference = referencesByProjectPath[item.projectPath]?.directReferences.first {
            $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
        }
        var affectedProjectNames = [item.projectName]
        if let reference {
            for name in reference.sharedProjectNames
            where !affectedProjectNames.contains(where: {
                $0.caseInsensitiveCompare(name) == .orderedSame
            }) {
                affectedProjectNames.append(name)
            }
        }
        let isSharedCentral = reference.map {
            $0.isCentrallyManaged && !$0.sharedProjectNames.isEmpty
        } ?? false
        return NuGetUpdatePreview(
            packageID: packageID,
            projectPath: item.projectPath,
            projectName: item.projectName,
            currentVersion: item.installedVersion
                ?? reference?.resolvedVersion
                ?? reference?.declaredVersion
                ?? "",
            targetVersion: targetVersion,
            sourceKey: sourceKey,
            declarationFilePath: reference?.declaredFilePath ?? item.projectPath,
            declarationFileName: reference?.declaredFileName
                ?? Self.fileName(forProjectPath: item.projectPath),
            declarationLine: reference?.declaredLine,
            isSharedCentral: isSharedCentral,
            affectedProjectNames: affectedProjectNames
        )
    }

    private func beginUpdate(_ preview: NuGetUpdatePreview) {
        guard !isClosed else { return }
        let request = NuGetUpdateRequest(
            packageID: preview.packageID,
            projectPath: preview.projectPath,
            projectName: preview.projectName,
            currentVersion: preview.currentVersion,
            targetVersion: preview.targetVersion,
            sourceKey: preview.sourceKey,
            declarationFilePath: preview.declarationFilePath,
            declarationFileName: preview.declarationFileName,
            declarationLine: preview.declarationLine,
            isSharedCentral: preview.isSharedCentral,
            affectedProjectNames: preview.affectedProjectNames
        )
        let operationID = backend.startUpdate(request: request)
        activeUpdateOperation = NuGetUpdateProgress(
            operationID: operationID,
            packageID: preview.packageID,
            projectPath: preview.projectPath,
            projectName: preview.projectName,
            currentVersion: preview.currentVersion,
            targetVersion: preview.targetVersion,
            sourceKey: preview.sourceKey,
            declarationFileName: preview.declarationFileName,
            affectedProjectPaths: [preview.projectPath]
        )
        pendingUpdateConfirmation = nil
        updateFailure = nil
    }

    private func beginBatchUpdate(_ batch: NuGetBatchUpdatePreview) {
        guard !isClosed, let first = batch.items.first else { return }
        let requests = batch.items.map { preview in
            NuGetUpdateRequest(
                packageID: preview.packageID,
                projectPath: preview.projectPath,
                projectName: preview.projectName,
                currentVersion: preview.currentVersion,
                targetVersion: preview.targetVersion,
                sourceKey: preview.sourceKey,
                declarationFilePath: preview.declarationFilePath,
                declarationFileName: preview.declarationFileName,
                declarationLine: preview.declarationLine,
                isSharedCentral: preview.isSharedCentral,
                affectedProjectNames: preview.affectedProjectNames
            )
        }
        let operationID = backend.startBatchUpdate(requests: requests)
        activeUpdateOperation = NuGetUpdateProgress(
            operationID: operationID,
            packageID: first.packageID,
            projectPath: first.projectPath,
            projectName: first.projectName,
            currentVersion: first.currentVersion,
            targetVersion: first.targetVersion,
            sourceKey: first.sourceKey,
            declarationFileName: batch.declarationFileNames.first
                ?? first.declarationFileName,
            affectedProjectPaths: batch.affectedProjectPaths,
            batchItems: batch.items
        )
        pendingBatchUpdateConfirmation = nil
        updateFailure = nil
    }

    private func handleUpdateUpdate(_ update: NuGetMutationUpdate) {
        guard let active = activeUpdateOperation,
              update.operationID == active.operationID,
              update.kind == .update else { return }
        switch update.outcome {
        case .inProgress:
            activeUpdateOperation = NuGetUpdateProgress(
                operationID: active.operationID,
                packageID: active.packageID,
                projectPath: active.projectPath,
                projectName: active.projectName,
                currentVersion: active.currentVersion,
                targetVersion: active.targetVersion,
                sourceKey: active.sourceKey,
                declarationFileName: active.declarationFileName,
                affectedProjectPaths: active.affectedProjectPaths,
                batchItems: active.batchItems,
                readStep: update.readStep,
                writeStep: update.writeStep,
                restoreStep: update.restoreStep
            )
        case .succeeded:
            activeUpdateOperation = nil
            updateFailure = nil
            let affectedPaths = Self.uniquePaths(
                active.affectedProjectPaths.isEmpty
                    ? [active.projectPath]
                    : active.affectedProjectPaths
            )
            for projectPath in affectedPaths {
                loadReferencesOffline(forProjectPath: projectPath)
            }
            if active.batchItems.isEmpty {
                let installed = verifiedInstalledVersion(
                    projectPath: active.projectPath,
                    packageID: active.packageID
                ) ?? active.targetVersion
                updateUpdateCheckItem(
                    projectPath: active.projectPath,
                    packageID: active.packageID,
                    installedVersion: installed
                )
                removeUpdateSelection(
                    projectPath: active.projectPath,
                    packageID: active.packageID
                )
            } else {
                for preview in active.batchItems {
                    let installed = verifiedInstalledVersion(
                        projectPath: preview.projectPath,
                        packageID: preview.packageID
                    ) ?? preview.targetVersion
                    updateUpdateCheckItem(
                        projectPath: preview.projectPath,
                        packageID: preview.packageID,
                        installedVersion: installed
                    )
                    removeUpdateSelection(
                        projectPath: preview.projectPath,
                        packageID: preview.packageID
                    )
                }
            }
        case let .failed(summary, detail, fileWasWritten, _):
            activeUpdateOperation = nil
            updateFailure = NuGetUpdateFailure(
                packageID: active.packageID,
                projectPath: active.projectPath,
                projectName: active.projectName,
                currentVersion: active.currentVersion,
                targetVersion: active.targetVersion,
                fileModified: fileWasWritten,
                summary: summary,
                detail: detail,
                declarationFileName: active.declarationFileName,
                affectedProjectPaths: active.affectedProjectPaths,
                batchItems: active.batchItems
            )
        }
    }

    private static func uniquePaths(_ paths: [String]) -> [String] {
        var result: [String] = []
        for path in paths where !path.isEmpty {
            if !result.contains(path) {
                result.append(path)
            }
        }
        return result
    }

    private func removeUpdateSelection(projectPath: String, packageID: String) {
        selectedUpdateItemIDs.remove("\(projectPath)::\(packageID)")
        guard let report = updateCheckReport else { return }
        for item in report.items where item.projectPath == projectPath
            && item.packageID.caseInsensitiveCompare(packageID) == .orderedSame {
            selectedUpdateItemIDs.remove(item.id)
        }
    }

    public func refreshResolvedStateAfterFailure() {
        guard !isClosed else { return }
        let failure = updateFailure
        let projectPaths: [String]
        if let failure {
            projectPaths = Self.uniquePaths(
                failure.affectedProjectPaths.isEmpty
                    ? [failure.projectPath]
                    : failure.affectedProjectPaths
            )
        } else if let selectedProjectPath {
            projectPaths = [selectedProjectPath]
        } else {
            return
        }
        let packages: [(projectPath: String, packageID: String)]
        if let failure {
            if failure.batchItems.isEmpty {
                packages = [(failure.projectPath, failure.packageID)]
            } else {
                packages = failure.batchItems.map { ($0.projectPath, $0.packageID) }
            }
        } else {
            packages = []
        }
        for projectPath in projectPaths {
            loadReferencesOffline(forProjectPath: projectPath)
        }
        updateFailure = nil
        for package in packages {
            if let installed = verifiedInstalledVersion(
                projectPath: package.projectPath,
                packageID: package.packageID
            ) {
                updateUpdateCheckItem(
                    projectPath: package.projectPath,
                    packageID: package.packageID,
                    installedVersion: installed
                )
            }
        }
    }

    private func verifiedInstalledVersion(projectPath: String, packageID: String) -> String? {
        guard let reference = referencesByProjectPath[projectPath]?.directReferences
            .first(where: { $0.packageID == packageID }) else { return nil }
        return reference.resolvedVersion ?? reference.declaredVersion
    }

    private func updateUpdateCheckItem(
        projectPath: String,
        packageID: String,
        installedVersion: String
    ) {
        guard let report = updateCheckReport,
              let index = report.items.firstIndex(where: {
                  $0.projectPath == projectPath && $0.packageID == packageID
              }) else { return }
        let item = report.items[index]
        let status: NuGetUpdateStatus
        let detail: String
        if let latest = item.latestVersion {
            if latest == installedVersion {
                status = .upToDate
                detail = "Up to date"
            } else {
                status = .updateAvailable
                detail = "Update \(installedVersion) → \(latest) available"
            }
        } else {
            status = .unknown
            detail = item.statusDetail.isEmpty ? "Latest version unknown" : item.statusDetail
        }
        var items = report.items
        items[index] = NuGetPackageUpdateItem(
            id: item.id,
            packageID: item.packageID,
            authors: item.authors,
            projectPath: item.projectPath,
            projectName: item.projectName,
            installedVersion: installedVersion,
            latestVersion: item.latestVersion,
            status: status,
            statusDetail: detail,
            sourceKey: item.sourceKey,
            isPrerelease: item.isPrerelease
        )
        updateCheckReport = NuGetUpdateCheckReport(
            projectPath: report.projectPath,
            includePrerelease: report.includePrerelease,
            checkedFeedCount: report.checkedFeedCount,
            confirmedFeedNames: report.confirmedFeedNames,
            items: items,
            failedFeeds: report.failedFeeds,
            checkedAt: report.checkedAt
        )
    }

    // MARK: - Remove (#106)

    @discardableResult
    public func requestRemove(packageID: String, projectPath: String) -> Bool {
        guard !isClosed else { return false }
        lastError = nil
        removeFailure = nil
        postRemovalNotice = nil
        let report: NuGetProjectReferencesReport?
        if let cached = referencesByProjectPath[projectPath] {
            report = cached
        } else {
            report = loadReferencesOffline(forProjectPath: projectPath)
        }
        guard let report else {
            pendingRemoveConfirmation = nil
            lastError = "Unable to inspect \(projectPath)."
            return false
        }
        let direct = report.directReferences.first { $0.packageID == packageID }
        if let direct, direct.isEditableDirect {
            let otherProjects = direct.sharedProjectNames.filter {
                !$0.isEmpty && $0 != report.projectName
            }
            pendingRemoveConfirmation = NuGetRemoveConfirmation(
                packageID: packageID,
                projectPath: projectPath,
                projectName: report.projectName,
                declaredVersion: direct.declaredVersion ?? direct.resolvedVersion,
                declarationFileName: direct.declaredFileName,
                isCentrallyManaged: direct.isCentrallyManaged,
                otherProjectsUnaffected: otherProjects.isEmpty
            )
            selectedTransitivePackageID = nil
            return true
        }
        pendingRemoveConfirmation = nil
        selectedTransitivePackageID = packageID
        if direct != nil {
            lastError = "\(packageID) is declared in a file that cannot be edited directly."
        } else if report.transitiveDependencies.contains(where: { $0.packageID == packageID }) {
            lastError = "\(packageID) is a transitive dependency of \(report.projectName) and cannot be removed directly."
        } else {
            lastError = "\(packageID) is not a direct package reference in \(report.projectName)."
        }
        return false
    }

    public func cancelRemoveConfirmation() {
        guard !isClosed else { return }
        pendingRemoveConfirmation = nil
        if case .remove = pendingGuardedMutation {
            pendingGuardedMutation = nil
            saveGuardState = nil
        }
    }

    public func confirmRemove() {
        guard !isClosed, let confirmation = pendingRemoveConfirmation else { return }
        lastError = nil
        if installSaveGuardIfNeeded(
            action: .remove,
            pending: .remove(confirmation),
            relevantProjectPath: confirmation.projectPath
        ) {
            return
        }
        beginRemove(confirmation)
    }

    private func beginRemove(_ confirmation: NuGetRemoveConfirmation) {
        guard !isClosed else { return }
        let request = NuGetRemoveRequest(
            packageID: confirmation.packageID,
            projectPath: confirmation.projectPath,
            projectName: confirmation.projectName,
            declaredVersion: confirmation.declaredVersion,
            declarationFileName: confirmation.declarationFileName,
            isCentrallyManaged: confirmation.isCentrallyManaged
        )
        let operationID = backend.startRemove(request: request)
        activeRemoveOperation = NuGetRemoveProgress(
            operationID: operationID,
            packageID: confirmation.packageID,
            projectPath: confirmation.projectPath,
            projectName: confirmation.projectName,
            declarationFileName: confirmation.declarationFileName
        )
        pendingRemoveConfirmation = nil
        removeFailure = nil
        postRemovalNotice = nil
    }

    private func handleRemoveUpdate(_ update: NuGetMutationUpdate) {
        guard let active = activeRemoveOperation,
              update.operationID == active.operationID,
              update.kind == .remove else { return }
        switch update.outcome {
        case .inProgress:
            activeRemoveOperation = NuGetRemoveProgress(
                operationID: active.operationID,
                packageID: active.packageID,
                projectPath: active.projectPath,
                projectName: active.projectName,
                declarationFileName: active.declarationFileName,
                readStep: update.readStep,
                writeStep: update.writeStep,
                restoreStep: update.restoreStep
            )
        case .succeeded:
            activeRemoveOperation = nil
            removeFailure = nil
            let report = loadReferencesOffline(forProjectPath: active.projectPath)
                ?? referencesByProjectPath[active.projectPath]
            let transitive = report?.transitiveDependencies.first { $0.packageID == active.packageID }
            let remainedTransitive = transitive != nil
            postRemovalNotice = NuGetPostRemovalNotice(
                packageID: active.packageID,
                projectPath: active.projectPath,
                projectName: active.projectName,
                declarationFileName: active.declarationFileName,
                remainedTransitive: remainedTransitive,
                transitiveDependency: transitive
            )
            if remainedTransitive {
                selectedTransitivePackageID = active.packageID
            } else if selectedTransitivePackageID == active.packageID {
                selectedTransitivePackageID = nil
            }
        case let .failed(summary, detail, fileWasWritten, _):
            activeRemoveOperation = nil
            removeFailure = NuGetRemoveFailure(
                packageID: active.packageID,
                projectPath: active.projectPath,
                projectName: active.projectName,
                summary: summary,
                detail: detail,
                fileWasWritten: fileWasWritten,
                declarationFileName: active.declarationFileName
            )
        }
    }

    // MARK: - Save guard (#94)

    private func installSaveGuardIfNeeded(
        action: NuGetGuardedAction,
        pending: PendingGuardedMutation,
        relevantProjectPath: String
    ) -> Bool {
        installBatchSaveGuardIfNeeded(
            action: action,
            pending: pending,
            relevantProjectPaths: [relevantProjectPath]
        )
    }

    private func installBatchSaveGuardIfNeeded(
        action: NuGetGuardedAction,
        pending: PendingGuardedMutation,
        relevantProjectPaths: [String]
    ) -> Bool {
        let affected = affectedDirtyFiles(relevantProjectPaths: relevantProjectPaths)
        guard !affected.isEmpty else { return false }
        pendingGuardedMutation = pending
        let summary: String
        if affected.count == 1 {
            summary = "Saving this workspace file before modifying package references."
        } else {
            summary = "Saving these \(affected.count) workspace files before modifying package references."
        }
        saveGuardState = .confirm(
            action: action,
            affectedFiles: affected,
            summaryMessage: summary,
            isSaving: false
        )
        return true
    }

    private func affectedDirtyFiles(relevantProjectPath: String?) -> [BuildRunAffectedFile] {
        affectedDirtyFiles(relevantProjectPaths: relevantProjectPath.map { [$0] } ?? [])
    }

    private func affectedDirtyFiles(relevantProjectPaths: [String]) -> [BuildRunAffectedFile] {
        let documents = dirtyDocumentsProvider?() ?? []
        return documents.compactMap { document in
            guard !document.isUntitled, let path = document.path, !path.isEmpty else { return nil }
            let isInWorkspace = workspaceContains(path)
            let isRelevantProject = relevantProjectPaths.contains {
                DiagnosticTargetIdentity.pathsMatch(path, $0)
            }
            guard isInWorkspace || isRelevantProject else { return nil }
            return BuildRunAffectedFile(
                id: document.id,
                path: path,
                displayName: document.displayName,
                relativeDetail: document.relativeDetail
            )
        }
    }

    private func workspaceContains(_ path: String) -> Bool {
        if workspacePath.isEmpty { return true }
        let candidate = DiagnosticTargetIdentity.canonicalPath(path)
        let root = DiagnosticTargetIdentity.canonicalPath(workspacePath)
        if candidate == root { return true }
        return candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    public func confirmSaveAffectedAndContinue() async {
        guard case let .confirm(action, files, summary, isSaving) = saveGuardState,
              !isSaving else { return }
        saveGuardState = .confirm(
            action: action,
            affectedFiles: files,
            summaryMessage: summary,
            isSaving: true
        )
        await saveFiles(files, action: action, savedFileNames: [])
    }

    public func retryFailedSaves() async {
        guard case let .saveFailed(
            action,
            failedFile,
            cause,
            savedFileNames,
            remainingFiles,
            isRetrying
        ) = saveGuardState, !isRetrying else { return }
        saveGuardState = .saveFailed(
            action: action,
            failedFile: failedFile,
            cause: cause,
            savedFileNames: savedFileNames,
            remainingFiles: remainingFiles,
            isRetrying: true
        )
        await saveFiles(remainingFiles, action: action, savedFileNames: savedFileNames)
    }

    public func cancelSaveGuard() {
        saveGuardState = nil
        pendingGuardedMutation = nil
        pendingInstallConfirmation = nil
        pendingInstallReviewedSelection = nil
        pendingInstallReviewedProject = nil
        pendingUpdateConfirmation = nil
        pendingBatchUpdateConfirmation = nil
        pendingRemoveConfirmation = nil
        selectedUpdateItemIDs.removeAll()
    }

    private func saveFiles(
        _ files: [BuildRunAffectedFile],
        action: NuGetGuardedAction,
        savedFileNames: [String]
    ) async {
        var saved = savedFileNames
        for (index, file) in files.enumerated() {
            guard !isClosed else { return }
            let result: BuildRunSaveResult
            if let handler = saveDocumentHandler {
                result = await handler(file.path)
            } else {
                result = .saved
            }
            guard !isClosed else { return }
            switch result {
            case .saved:
                saved.append(file.displayName)
            case let .failed(reason):
                saveGuardState = .saveFailed(
                    action: action,
                    failedFile: file,
                    cause: reason,
                    savedFileNames: saved,
                    remainingFiles: Array(files[index...]),
                    isRetrying: false
                )
                return
            }
        }
        saveGuardState = nil
        resumePendingGuardedMutation()
    }

    private func resumePendingGuardedMutation() {
        guard !isClosed, let pending = pendingGuardedMutation else { return }
        pendingGuardedMutation = nil
        switch pending {
        case let .install(confirmation):
            guard pendingInstallConfirmation == confirmation else { return }
            beginInstall(confirmation)
        case let .update(preview):
            guard pendingUpdateConfirmation == preview else { return }
            beginUpdate(preview)
        case let .batchUpdate(batch):
            guard pendingBatchUpdateConfirmation == batch else { return }
            beginBatchUpdate(batch)
        case let .remove(confirmation):
            guard pendingRemoveConfirmation == confirmation else { return }
            beginRemove(confirmation)
        }
    }

    // MARK: - Event handling

    private func handleBackendEvent(_ event: NuGetBackendEvent) {
        guard !isClosed else { return }
        switch event {
        case let .searchUpdated(update):
            handleSearchUpdate(update)
        case let .updateCheckCompleted(requestID, report):
            handleUpdateCheckCompleted(requestID: requestID, report: report)
        case let .updateCheckCancelled(requestID):
            handleUpdateCheckCancelled(requestID: requestID)
        case let .mutationUpdated(update):
            switch update.kind {
            case .install:
                handleInstallUpdate(update)
            case .update:
                handleUpdateUpdate(update)
            case .remove:
                handleRemoveUpdate(update)
            }
        case let .packageDetailsLoaded(requestID, sourceKey, packageID, version, metadata, error):
            handlePackageDetailsLoaded(
                requestID: requestID,
                sourceKey: sourceKey,
                packageID: packageID,
                version: version,
                metadata: metadata,
                error: error
            )
        }
    }

    private static func fileName(forProjectPath path: String) -> String {
        (path as NSString).lastPathComponent
    }

    // MARK: - Teardown

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        if let activeSearchRequestID {
            backend.cancelSearch(requestID: activeSearchRequestID)
        }
        invalidateActiveSearch()
        if let activeUpdateCheckRequestID {
            backend.cancelCheckUpdates(requestID: activeUpdateCheckRequestID)
        }
        activeUpdateCheckRequestID = nil
        activeUpdateCheckProjectPath = nil
        activeUpdateCheckOnlySourceKey = nil
        if let activeDetailsRequestID {
            backend.cancelPackageDetails(requestID: activeDetailsRequestID)
        }
        activeDetailsRequestID = nil
        loadingDetailsKey = nil
        if let eventToken {
            backend.unsubscribeEvents(eventToken)
            self.eventToken = nil
        }
        pendingActionAfterTrust = nil
        saveGuardState = nil
        pendingGuardedMutation = nil
        pendingInstallConfirmation = nil
        pendingInstallReviewedSelection = nil
        pendingInstallReviewedProject = nil
        pendingUpdateConfirmation = nil
        pendingBatchUpdateConfirmation = nil
        pendingRemoveConfirmation = nil
        selectedUpdateItemIDs.removeAll()
        activeInstallProgress = nil
        activeUpdateOperation = nil
        activeRemoveOperation = nil
    }
}
