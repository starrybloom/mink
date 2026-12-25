import Foundation
import Observation

/// Owns Test Explorer discovery, grouping/filtering, group and single runs,
/// live outcome ingestion, rerun-failed selection, declaration resolution, and
/// inline test CodeLens projections for one workspace visit (#107–#115).
@Observable
@MainActor
public final class TestExplorerController {
    // MARK: - State

    public private(set) var stateRevision: UInt64 = 0

    public var discoverySnapshot: TestDiscoverySnapshot = TestDiscoverySnapshot() {
        didSet {
            guard !suppressStateUpdates, oldValue != discoverySnapshot else { return }
            discoverySnapshotDidChange(from: oldValue)
        }
    }

    public var latestResultsByTestID: [String: TestCaseResult] = [:] {
        didSet {
            if oldValue != latestResultsByTestID, activeCodeLensPopover != nil {
                refreshActiveCodeLensPopover()
            }
            guard !suppressStateUpdates, oldValue != latestResultsByTestID else { return }
            reconcileUnavailableFailedTests()
            invalidateTree()
            notifyStateChange()
        }
    }

    public var activeRun: TestRunSnapshot? {
        didSet {
            if oldValue != activeRun, !suppressStateUpdates, !isClosed, let snapshot = activeRun {
                reconcileDirectActiveRunResults(snapshot)
            }
            if oldValue != activeRun, activeCodeLensPopover != nil {
                refreshActiveCodeLensPopover()
            }
            guard !suppressStateUpdates, oldValue != activeRun else { return }
            invalidateTree()
            notifyStateChange()
        }
    }

    public var lastCompletedRun: TestRunSnapshot? {
        didSet {
            guard !suppressStateUpdates, oldValue != lastCompletedRun else { return }
            invalidateTree()
            notifyStateChange()
        }
    }

    public var isWorkspaceTrusted: Bool = false {
        didSet {
            guard oldValue != isWorkspaceTrusted else { return }
            if isWorkspaceTrusted {
                scheduleAutomaticDiscoveryIfNeeded()
            }
        }
    }

    public var autoDiscoverEnabled: Bool = false {
        didSet {
            guard oldValue != autoDiscoverEnabled else { return }
            if autoDiscoverEnabled {
                scheduleAutomaticDiscoveryIfNeeded()
            }
        }
    }

    public var availableTargets: [DotnetTargetDescriptor] = [] {
        didSet {
            guard oldValue != availableTargets else { return }
            if let selectedTargetID,
               !availableTargets.contains(where: { $0.id == selectedTargetID }) {
                self.selectedTargetID = nil
            }
            invalidateTree()
        }
    }

    public var selectedTargetID: String? {
        didSet {
            guard oldValue != selectedTargetID else { return }
            invalidateTree()
        }
    }

    public var groupingMode: TestGroupingMode = .projectFrameworkClass {
        didSet {
            guard oldValue != groupingMode else { return }
            synchronizeExpansion(with: effectiveTests, resetKnown: true)
            invalidateTree()
        }
    }

    public var searchQuery: String = "" {
        didSet {
            guard !suppressStateUpdates, oldValue != searchQuery else { return }
            handleSearchQueryChange(from: oldValue)
        }
    }

    public var activeOutcomeFilters: Set<TestOutcomeFilter> = [] {
        didSet {
            guard !suppressStateUpdates, oldValue != activeOutcomeFilters else { return }
            handleOutcomeFiltersChange(from: oldValue)
        }
    }

    public var traitsByTestID: [String: [String]] = [:] {
        didSet {
            guard !suppressStateUpdates, oldValue != traitsByTestID else { return }
            invalidateTree()
        }
    }

    public var activeCodeLensPopover: InlineTestLensPopoverState? {
        didSet {
            guard oldValue != activeCodeLensPopover else { return }
            stateRevision &+= 1
        }
    }

    public var runTestsAfterBuild: Bool = false

    public private(set) var lastRunAction: TestExplorerLastRunAction?

    public var expandedNodeIDs: Set<String> = [] {
        didSet {
            guard !suppressStateUpdates, oldValue != expandedNodeIDs else { return }
            invalidateTree()
        }
    }

    public var selectedTestID: String?

    public var selectedFailureTab: TestFailureDetailTab = .failure

    public var pendingAmbiguity: TestRunAmbiguity?

    public var unavailableFailedTests: [TestUnavailableItem] = []

    public var pendingDeclarationChooser: TestDeclarationChooserState?

    public var missingSourceNotice: TestMissingSourceNotice?

    public var statusNotice: String?

    public var buildConfiguration: BuildConfiguration = .debug

    public var treeBuilder: TestExplorerTreeBuilder = TestExplorerTreeBuilder() {
        didSet {
            guard oldValue != treeBuilder else { return }
            invalidateTree()
        }
    }

    // MARK: - Host hooks & backend

    @ObservationIgnored public var onStateChange: (() -> Void)?

    @ObservationIgnored private var backend: (any TestExplorerBackend)?
    @ObservationIgnored private var workspaceTools: WorkspaceToolsController?
    @ObservationIgnored private var subscriptionToken: AnyObject?
    @ObservationIgnored private var bindingGeneration: UInt64 = 0
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var workspacePath: String = ""

    @ObservationIgnored private var suppressStateUpdates = false
    @ObservationIgnored private var cachedTree: TestExplorerTree?
    @ObservationIgnored private var activeDiscoveryID: UInt64 = 0

    @ObservationIgnored private var knownGroupNodeIDs: Set<String> = []
    @ObservationIgnored private var extraTestBatchesByNodeID: [String: Int] = [:]
    @ObservationIgnored private var extraClassBatchesByNodeID: [String: Int] = [:]
    @ObservationIgnored private var savedSearchState: (expanded: Set<String>, selected: String?)?

    @ObservationIgnored private var lastAutomaticDiscoverySignature: String?
    @ObservationIgnored private var pendingActionAfterTrust: (() -> Void)?
    @ObservationIgnored private var pendingPostBuildRunProjectPaths: [String]?
    @ObservationIgnored private var inlineOutlineCache: [String: InlineOutlineCacheEntry] = [:]
    @ObservationIgnored private var inlineOutlineCacheOrder: [String] = []
    @ObservationIgnored private var liveSourceFiles: [String: LiveSourceTestFile] = [:]
    @ObservationIgnored private var sourceScanTask: Task<Void, Never>?
    @ObservationIgnored private var retiredSourceTestKeys: Set<String> = []

    private struct LiveSourceTestFile: Sendable, Equatable {
        let canonicalPath: String
        let projectPath: String
        let projectName: String
        let frameworks: [String]
        let detectedMethods: [SourceDetectedTestMethod]
        let tests: [TestCaseIdentity]
        let detectedMethodKeys: Set<String>
        let isLiveBuffer: Bool
    }

    private struct ResolvedDocumentProject: Sendable, Equatable {
        let projectPath: String
        let projectName: String
        let frameworks: [String]
    }

    private struct InlineOutlineCacheEntry {
        let version: Int
        let textCount: Int
        let textHash: Int
        let outline: DocumentOutline
        let detectedTests: [SourceDetectedTestMethod]
    }

    public init() {}

    // MARK: - Binding / teardown

    /// Binds a workspace backend, subscribes to typed events, and immediately
    /// populates the snapshot from the on-disk cache without launching any tool.
    public func bind(
        workspacePath: String,
        backend: any TestExplorerBackend,
        workspaceTools: WorkspaceToolsController? = nil,
        isWorkspaceTrusted: Bool = false
    ) {
        bindingGeneration &+= 1
        let generation = bindingGeneration
        isClosed = false
        self.backend = backend
        self.workspaceTools = workspaceTools
        self.workspacePath = workspacePath
        lastAutomaticDiscoverySignature = nil
        activeDiscoveryID = 0
        sourceScanTask?.cancel()
        sourceScanTask = nil
        liveSourceFiles.removeAll(keepingCapacity: true)
        retiredSourceTestKeys.removeAll(keepingCapacity: true)
        inlineOutlineCache.removeAll(keepingCapacity: true)
        inlineOutlineCacheOrder.removeAll(keepingCapacity: true)

        let trust = workspaceTools?.isTrusted ?? isWorkspaceTrusted
        suppressStateUpdates = true
        let resetSnapshot = TestDiscoverySnapshot(workspacePath: workspacePath)
        discoverySnapshot = resetSnapshot
        latestResultsByTestID = [:]
        activeRun = nil
        lastCompletedRun = nil
        pendingAmbiguity = nil
        unavailableFailedTests = []
        pendingDeclarationChooser = nil
        missingSourceNotice = nil
        statusNotice = nil
        selectedTestID = nil
        selectedFailureTab = .failure
        searchQuery = ""
        activeOutcomeFilters = []
        traitsByTestID = [:]
        activeCodeLensPopover = nil
        lastRunAction = nil
        pendingPostBuildRunProjectPaths = nil
        savedSearchState = nil
        expandedNodeIDs = []
        knownGroupNodeIDs = []
        extraTestBatchesByNodeID = [:]
        extraClassBatchesByNodeID = [:]
        groupingMode = .projectFrameworkClass
        selectedTargetID = nil
        availableTargets = []
        self.isWorkspaceTrusted = trust
        suppressStateUpdates = false
        cachedTree = nil

        subscriptionToken = backend.subscribe { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, !self.isClosed, self.bindingGeneration == generation else { return }
                self.handleBackendEvent(event)
            }
        }

        var cached = backend.loadCached()
        if cached.workspacePath.isEmpty { cached.workspacePath = workspacePath }
        if !trust, !cached.tests.isEmpty, cached.state == .ready {
            cached.state = .restrictedCached
        }
        if !cached.tests.isEmpty || cached.cachedTimestampMs != nil || cached.state == .restrictedCached {
            cached.isUnverifiedCache = true
        }
        var results: [String: TestCaseResult] = [:]
        results.reserveCapacity(cached.cachedResults.count)
        for result in cached.cachedResults {
            if TestExplorerController.shouldAccept(result, existing: results[result.testID]) {
                results[result.testID] = result
            }
        }
        for result in backend.getLatestResults() {
            if TestExplorerController.shouldAccept(result, existing: results[result.testID]) {
                results[result.testID] = result
            }
        }
        suppressStateUpdates = true
        discoverySnapshot = cached
        latestResultsByTestID = results
        suppressStateUpdates = false
        discoverySnapshotDidChange(from: resetSnapshot)
    }

    /// Stops event ingestion and drops the workspace backend reference.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        bindingGeneration &+= 1
        if let token = subscriptionToken,
           let live = backend as? LiveTestExplorerBackend {
            live.unsubscribe(token)
        }
        subscriptionToken = nil
        backend = nil
        workspaceTools = nil
        activeDiscoveryID = 0
        sourceScanTask?.cancel()
        sourceScanTask = nil
        liveSourceFiles.removeAll()
        retiredSourceTestKeys.removeAll()
        pendingAmbiguity = nil
        pendingDeclarationChooser = nil
        missingSourceNotice = nil
        unavailableFailedTests = []
        inlineOutlineCache.removeAll()
        inlineOutlineCacheOrder.removeAll()
        suppressStateUpdates = true
        discoverySnapshot = TestDiscoverySnapshot(workspacePath: workspacePath)
        latestResultsByTestID = [:]
        activeRun = nil
        lastCompletedRun = nil
        statusNotice = nil
        selectedTestID = nil
        selectedFailureTab = .failure
        searchQuery = ""
        activeOutcomeFilters = []
        traitsByTestID = [:]
        activeCodeLensPopover = nil
        lastRunAction = nil
        pendingPostBuildRunProjectPaths = nil
        savedSearchState = nil
        expandedNodeIDs = []
        knownGroupNodeIDs = []
        extraTestBatchesByNodeID = [:]
        extraClassBatchesByNodeID = [:]
        selectedTargetID = nil
        availableTargets = []
        isWorkspaceTrusted = false
        lastAutomaticDiscoverySignature = nil
        pendingActionAfterTrust = nil
        suppressStateUpdates = false
        cachedTree = nil
        notifyStateChange()
    }

    public func unbind() {
        close()
    }

    public func updateWorkspaceTrust(isTrusted: Bool) {
        let wasTrusted = isWorkspaceTrusted
        isWorkspaceTrusted = isTrusted
        if isTrusted {
            if let pending = pendingActionAfterTrust {
                pendingActionAfterTrust = nil
                pending()
            } else if wasTrusted {
                scheduleAutomaticDiscoveryIfNeeded()
            }
        } else {
            pendingActionAfterTrust = nil
        }
    }

    public func cancelPendingActionAfterTrust() {
        pendingActionAfterTrust = nil
    }

    private func ensureTrustOrDefer(_ action: @escaping () -> Void) -> Bool {
        if !isWorkspaceTrusted, let workspaceTools {
            pendingActionAfterTrust = action
            workspaceTools.requestWorkspaceTrust()
            return false
        }
        return true
    }

    public func setAutoDiscoveryEnabled(_ isEnabled: Bool) {
        autoDiscoverEnabled = isEnabled
    }

    public func setRunTestsAfterBuild(_ enabled: Bool) {
        runTestsAfterBuild = enabled
        if !enabled {
            pendingPostBuildRunProjectPaths = nil
        }
    }

    // MARK: - Derived state

    public var effectiveTests: [TestCaseIdentity] {
        let state = discoverySnapshot.state
        let liveEntries = liveSourceFiles.values.sorted { $0.canonicalPath < $1.canonicalPath }
        let hasLiveBufferTests = liveEntries.contains { $0.isLiveBuffer && !$0.tests.isEmpty }
        if state == .missingRuntime || state == .restrictedCached {
            return discoverySnapshot.tests
        }
        if state == .noTests && !hasLiveBufferTests {
            return []
        }
        let liveBufferEntries = liveEntries.filter(\.isLiveBuffer)
        var result: [TestCaseIdentity] = []
        result.reserveCapacity(
            discoverySnapshot.tests.count + liveEntries.reduce(0) { $0 + $1.tests.count }
        )
        var retiredByFilteredDiscovery: Set<String> = []
        var retiredDiscoveredLines: [String: Set<Int>] = [:]
        for test in discoverySnapshot.tests {
            if let entry = liveBufferEntry(for: test, in: liveBufferEntries),
               !entry.detectedMethodKeys.contains("\(test.simpleClassName)|\(test.methodName)") {
                retiredByFilteredDiscovery.insert(Self.retirementKey(for: test))
                if let sourcePath = sourceFileCanonicalPath(for: test),
                   let sourceLine = test.sourceLine {
                    retiredDiscoveredLines[sourcePath, default: []].insert(sourceLine)
                }
                continue
            }
            result.append(test)
        }
        for entry in liveEntries {
            let sortedTests = entry.tests.sorted { lhs, rhs in
                let leftLine = lhs.sourceLine ?? 0
                let rightLine = rhs.sourceLine ?? 0
                if leftLine != rightLine { return leftLine < rightLine }
                if lhs.framework != rhs.framework { return lhs.framework < rhs.framework }
                return lhs.id < rhs.id
            }
            for test in sortedTests {
                // A renamed declaration on the same line as a stale discovered
                // test stays retired until discovery refreshes (#115).
                if let sourcePath = test.sourceFile,
                   let sourceLine = test.sourceLine,
                   retiredDiscoveredLines[sourcePath]?.contains(sourceLine) == true {
                    continue
                }
                if !Self.containsEquivalentTest(result, test) {
                    result.append(test)
                }
            }
        }
        let retiredKeys = retiredByFilteredDiscovery.union(retiredSourceTestKeys)
        var promoted: [TestCaseResult] = []
        if let activeResults = activeRun?.results {
            promoted.append(contentsOf: activeResults)
        }
        promoted.append(contentsOf: latestResultsByTestID.values.sorted { $0.testID < $1.testID })
        for candidate in promoted {
            guard !candidate.className.isEmpty, !candidate.methodName.isEmpty else { continue }
            if retiredKeys.contains(Self.retirementKey(for: candidate)) { continue }
            if result.contains(where: { $0.id == candidate.testID }) { continue }
            let simple = Self.simpleClassName(candidate.className)
            if Self.containsEquivalentTest(
                result,
                projectPath: candidate.projectPath,
                framework: candidate.framework,
                simpleClassName: simple,
                methodName: candidate.methodName
            ) {
                continue
            }
            result.append(promotedIdentity(from: candidate))
        }
        return result
    }

    public var tree: TestExplorerTree {
        if let cachedTree { return cachedTree }
        let built = treeBuilder.build(
            tests: effectiveTests,
            resultsByTestID: latestResultsByTestID,
            groupingMode: groupingMode,
            selectedTargetID: selectedTargetID,
            targets: availableTargets,
            searchQuery: searchQuery,
            expandedNodeIDs: expandedNodeIDs,
            extraTestBatchesByNodeID: extraTestBatchesByNodeID,
            extraClassBatchesByNodeID: extraClassBatchesByNodeID,
            outcomeFilters: activeOutcomeFilters,
            traitsByTestID: traitsByTestID
        )
        cachedTree = built
        return built
    }

    public var visibleSummary: TestExplorerSummary {
        tree.summary
    }

    public var selectedTest: TestCaseIdentity? {
        guard let selectedTestID else { return nil }
        return effectiveTests.first { $0.id == selectedTestID }
    }

    public var selectedResult: TestCaseResult? {
        guard let selectedTestID else { return nil }
        return effectiveResult(for: selectedTestID)
    }

    public var failedTestsInScope: [TestCaseIdentity] {
        tree.visibleTests.filter {
            effectiveResult(for: $0.id)?.outcome == .failed
        }
    }

    public var canRerunFailed: Bool {
        !failedTestsInScope.isEmpty
    }

    public var isDiscovering: Bool {
        discoverySnapshot.state == .discovering
    }

    public var isRunning: Bool {
        guard let activeRun else { return false }
        return !activeRun.state.isTerminal
    }

    public var notRunCountFromLastCancelledRun: Int {
        guard let run = lastCompletedRun, run.state == .cancelled else { return 0 }
        let counted = run.results.filter { $0.outcome == .notRun }.count
        return counted > 0 ? counted : run.notRunCount
    }

    public var targetSignature: String {
        availableTargets
            .filter { $0.isTestProject && $0.kind == .project }
            .map { target in
                let path = DiagnosticTargetIdentity.canonicalPath(target.path)
                let frameworks = target.frameworks.map { $0.lowercased() }.sorted().joined(separator: ",")
                return "\(path)|\(frameworks)|\(target.framework?.lowercased() ?? "")"
            }
            .sorted()
            .joined(separator: ";")
    }

    public var failureNavigationLabel: String? {
        let failures = failedTestsInScope
        guard !failures.isEmpty else { return nil }
        if let selectedTestID,
           let index = failures.firstIndex(where: { $0.id == selectedTestID }) {
            return "\(index + 1) of \(failures.count) failures"
        }
        return "\(failures.count) failures"
    }

    public var selectedFailureIndex: Int? {
        guard let selectedTestID else { return nil }
        return failedTestsInScope.firstIndex { $0.id == selectedTestID }
    }

    // MARK: - Discovery (#107, #109)

    public func discoverTests(isAutomatic: Bool = false) {
        guard !isClosed, backend != nil else { return }
        if !isAutomatic {
            guard ensureTrustOrDefer({ [weak self] in
                self?.discoverTests(isAutomatic: false)
            }) else { return }
        }
        let targets = discoveryTargetsForRequest()
        startDiscoveryRequest(isAutomatic: isAutomatic, targets: targets)
    }

    @discardableResult
    private func startDiscoveryRequest(
        isAutomatic: Bool,
        targets: [TestDiscoveryTarget]
    ) -> TestDiscoveryStartResult? {
        guard !isClosed, let backend else { return nil }
        let request = TestDiscoveryRequest(
            targets: targets,
            configuration: buildConfiguration,
            isAutomatic: isAutomatic
        )
        statusNotice = nil
        let result = backend.startDiscovery(request: request)
        if let snapshot = result.snapshot {
            applyDiscoverySnapshot(snapshot)
        }
        if result.started {
            activeDiscoveryID = result.discoveryID
        } else if let reason = result.rejectionReason {
            statusNotice = reason
        }
        return result
    }

    /// Refreshes discovery after a build succeeds. In trusted workspaces this
    /// automatically picks up newly compiled tests; when Run tests after build
    /// is enabled it then runs the affected test project(s).
    public func notifyBuildSucceeded(targetPath: String, framework: String?) {
        guard !isClosed, isWorkspaceTrusted, backend != nil else { return }
        let trimmed = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let matched = matchingTestTargets(for: trimmed, framework: framework)
        guard !matched.isEmpty else { return }
        let targets = matched.map { target in
            TestDiscoveryTarget(
                targetID: target.id,
                projectPath: target.path,
                projectName: target.name,
                framework: framework ?? target.framework
            )
        }
        if runTestsAfterBuild {
            pendingPostBuildRunProjectPaths = matched.map(\.path)
        } else {
            pendingPostBuildRunProjectPaths = nil
        }
        startDiscoveryRequest(isAutomatic: true, targets: targets)
        maybeRunAfterPostBuildDiscovery()
    }

    private func matchingTestTargets(
        for targetPath: String,
        framework: String?
    ) -> [DotnetTargetDescriptor] {
        let canonicalTarget = DiagnosticTargetIdentity.canonicalPath(targetPath)
        let targetURL = URL(fileURLWithPath: canonicalTarget)
        let ext = targetURL.pathExtension.lowercased()
        let isSolution = ext == "sln" || ext == "slnx"
        let solutionDirectory = targetURL.deletingLastPathComponent().path
        let solutionPrefix = solutionDirectory.hasSuffix("/")
            ? solutionDirectory
            : solutionDirectory + "/"
        let frameworkFilter = framework?.trimmingCharacters(in: .whitespacesAndNewlines)

        return availableTargets.filter { target in
            guard target.isTestProject, target.kind == .project else { return false }
            let canonicalPath = DiagnosticTargetIdentity.canonicalPath(target.path)
            let exactMatch = target.path == targetPath
                || canonicalPath == canonicalTarget
                || DiagnosticTargetIdentity.pathsMatch(target.path, targetPath)
            let inSolution = isSolution && canonicalPath.hasPrefix(solutionPrefix)
            guard exactMatch || inSolution else { return false }
            if let frameworkFilter, !frameworkFilter.isEmpty {
                if let descriptorFramework = target.framework,
                   !descriptorFramework.isEmpty,
                   descriptorFramework != frameworkFilter {
                    return false
                }
                if target.framework == nil,
                   !target.frameworks.isEmpty,
                   !target.frameworks.contains(frameworkFilter) {
                    return false
                }
            }
            return true
        }
    }

    private func maybeRunAfterPostBuildDiscovery() {
        guard let projectPaths = pendingPostBuildRunProjectPaths else { return }
        guard discoverySnapshot.state != .discovering,
              discoverySnapshot.state != .idle else { return }
        pendingPostBuildRunProjectPaths = nil
        guard !isClosed, isWorkspaceTrusted, runTestsAfterBuild, backend != nil else { return }
        if projectPaths.count == 1 {
            runProject(projectPaths[0])
        } else if projectPaths.count > 1 {
            runAllTests()
        }
    }

    public func cancelDiscovery() {
        guard !isClosed, let backend else { return }
        let id = discoverySnapshot.state == .discovering && discoverySnapshot.discoveryID != 0
            ? discoverySnapshot.discoveryID
            : activeDiscoveryID
        guard id != 0 else { return }
        backend.cancelDiscovery(discoveryID: id)
        activeDiscoveryID = 0
    }

    public func retryDiscovery() {
        statusNotice = nil
        discoverTests(isAutomatic: false)
    }

    public func notifyWorkspaceTargetsReady(_ targets: [DotnetTargetDescriptor]) {
        let testTargets = targets.filter { $0.isTestProject && $0.kind == .project }
        if availableTargets != testTargets {
            availableTargets = testTargets
        }
        if refreshLiveBufferProjects() {
            notifyStateChange()
        }
        guard !testTargets.isEmpty else { return }
        startOfflineSourceScan(for: testTargets)
        scheduleAutomaticDiscoveryIfNeeded()
    }

    private func startOfflineSourceScan(for targets: [DotnetTargetDescriptor]) {
        sourceScanTask?.cancel()
        sourceScanTask = nil
        let fileManager = FileManager.default
        let scannable = targets.filter { target in
            var isDirectory: ObjCBool = false
            let directory = Self.projectDirectoryPath(for: target.path)
            return Self.directoryExists(directory, isDirectory: &isDirectory, fileManager: fileManager)
        }
        guard !scannable.isEmpty else { return }
        let generation = bindingGeneration
        sourceScanTask = Task { @MainActor [weak self] in
            let scanned = await Task.detached(priority: .utility) {
                TestExplorerController.scanProjectSources(scannable)
            }.value
            guard let self, !Task.isCancelled, !self.isClosed,
                  self.bindingGeneration == generation else { return }
            self.commitScannedSourceFiles(scanned, generation: generation)
        }
    }

    public func notifyWorkspaceTargetsReady(_ targets: [BuildRunTarget]) {
        notifyWorkspaceTargetsReady(
            targets
                .filter { $0.kind == .project && $0.isTestProject }
                .map { target in
                    DotnetTargetDescriptor(
                        id: target.id,
                        name: target.name,
                        path: target.path,
                        kind: .project,
                        frameworks: target.frameworks,
                        isTestProject: true
                    )
                }
        )
    }

    private func scheduleAutomaticDiscoveryIfNeeded() {
        guard !isClosed, self.backend != nil else { return }
        guard isWorkspaceTrusted, autoDiscoverEnabled else { return }
        let testTargets = availableTargets.filter { $0.isTestProject && $0.kind == .project }
        guard !testTargets.isEmpty else { return }
        let signature = targetSignature
        guard !signature.isEmpty, signature != lastAutomaticDiscoverySignature else { return }
        // A verified manual discovery already covers these targets.
        if !discoverySnapshot.isUnverifiedCache,
           !discoverySnapshot.isAutomatic,
           discoverySnapshot.workspacePath == workspacePath,
           (discoverySnapshot.state == .ready || discoverySnapshot.state == .noTests),
           !discoverySnapshot.tests.isEmpty || discoverySnapshot.state == .noTests {
            lastAutomaticDiscoverySignature = signature
            return
        }
        lastAutomaticDiscoverySignature = signature
        discoverTests(isAutomatic: true)
    }

    private func discoveryTargetsForRequest() -> [TestDiscoveryTarget] {
        if let selectedTargetID {
            if let descriptor = availableTargets.first(where: { $0.id == selectedTargetID }) {
                return [
                    TestDiscoveryTarget(
                        targetID: descriptor.id,
                        projectPath: descriptor.path,
                        projectName: descriptor.name,
                        framework: descriptor.framework
                    ),
                ]
            }
            if selectedTargetID.contains("/") || selectedTargetID.hasSuffix(".csproj") {
                let file = (selectedTargetID as NSString).lastPathComponent
                let stem = (file as NSString).deletingPathExtension
                return [
                    TestDiscoveryTarget(
                        targetID: selectedTargetID,
                        projectPath: selectedTargetID,
                        projectName: stem.isEmpty ? file : stem
                    ),
                ]
            }
            return []
        }
        let testTargets = availableTargets.filter { $0.isTestProject && $0.kind == .project }
        guard !testTargets.isEmpty else { return [] }
        return testTargets.map { target in
            TestDiscoveryTarget(
                targetID: target.id,
                projectPath: target.path,
                projectName: target.name,
                framework: target.framework
            )
        }
    }

    private func applyDiscoverySnapshot(_ snapshot: TestDiscoverySnapshot) {
        guard snapshot != discoverySnapshot else { return }
        discoverySnapshot = snapshot
    }

    private func discoverySnapshotDidChange(from oldValue: TestDiscoverySnapshot) {
        var snapshot = discoverySnapshot
        if TestExplorerController.preservesStaleTests(snapshot.state),
           snapshot.tests.isEmpty,
           !oldValue.tests.isEmpty {
            snapshot.tests = oldValue.tests
            snapshot.isStale = true
            suppressStateUpdates = true
            discoverySnapshot = snapshot
            suppressStateUpdates = false
        }
        if snapshot.workspacePath.isEmpty, !workspacePath.isEmpty {
            snapshot.workspacePath = workspacePath
            suppressStateUpdates = true
            discoverySnapshot = snapshot
            suppressStateUpdates = false
        }
        _ = refreshLiveBufferProjects()
        let effective = effectiveTests
        synchronizeExpansion(with: effective, resetKnown: false)
        if let selected = selectedTestID,
           snapshot.state != .discovering,
           !effective.contains(where: { $0.id == selected }) {
            selectedTestID = nil
        }
        reconcileUnavailableFailedTests()
        if activeCodeLensPopover != nil {
            refreshActiveCodeLensPopover()
        }
        invalidateTree()
        notifyStateChange()
        maybeRunAfterPostBuildDiscovery()
    }

    private func reconcileUnavailableFailedTests() {
        let state = discoverySnapshot.state
        guard state != .idle, state != .discovering else { return }
        let discoveredIDs = Set(effectiveTests.map(\.id))
        var items = unavailableFailedTests.filter { !discoveredIDs.contains($0.testID) }
        var knownUnavailableIDs = Set(items.map(\.testID))
        for result in latestResultsByTestID.values
            where result.outcome == .failed && !discoveredIDs.contains(result.testID) {
            if knownUnavailableIDs.insert(result.testID).inserted {
                items.append(
                    TestUnavailableItem(
                        testID: result.testID,
                        displayName: result.displayName
                    )
                )
            }
        }
        if items != unavailableFailedTests {
            unavailableFailedTests = items
        }
    }

    private static func preservesStaleTests(_ state: TestDiscoveryState) -> Bool {
        switch state {
        case .failedStale, .missingRuntime, .discovering, .cancelled:
            return true
        case .idle, .ready, .noTests, .restrictedCached:
            return false
        }
    }

    private func synchronizeExpansion(
        with tests: [TestCaseIdentity],
        resetKnown: Bool
    ) {
        let current = TestExplorerTreeBuilder.groupNodeIDs(
            tests: tests,
            groupingMode: groupingMode,
            traitsByTestID: traitsByTestID
        )
        let newIDs = current.subtracting(knownGroupNodeIDs)
        if resetKnown {
            knownGroupNodeIDs = current
        } else {
            knownGroupNodeIDs.formUnion(current)
        }
        guard !newIDs.isEmpty else { return }
        suppressStateUpdates = true
        expandedNodeIDs.formUnion(newIDs)
        suppressStateUpdates = false
    }

    // MARK: - Grouping, filtering, pagination (#108)

    public func clearSearch() {
        guard !searchQuery.isEmpty || savedSearchState != nil else { return }
        suppressStateUpdates = true
        searchQuery = ""
        let hasOutcomeFilters = !activeOutcomeFilters.isEmpty
        suppressStateUpdates = false
        if !hasOutcomeFilters {
            restoreSavedSearchState()
        }
        invalidateTree()
        clearHiddenSelection()
    }

    public func toggleOutcomeFilter(_ filter: TestOutcomeFilter) {
        if activeOutcomeFilters.contains(filter) {
            activeOutcomeFilters.remove(filter)
        } else {
            activeOutcomeFilters.insert(filter)
        }
    }

    public func clearOutcomeFilters() {
        guard !activeOutcomeFilters.isEmpty else { return }
        activeOutcomeFilters = []
    }

    public func clearAllFilters() {
        guard !searchQuery.isEmpty || !activeOutcomeFilters.isEmpty || savedSearchState != nil else {
            return
        }
        suppressStateUpdates = true
        searchQuery = ""
        activeOutcomeFilters = []
        suppressStateUpdates = false
        restoreSavedSearchState()
        invalidateTree()
    }

    private var isAnyFilterActive: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !activeOutcomeFilters.isEmpty
    }

    private func handleSearchQueryChange(from oldValue: String) {
        let wasActive = !oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !activeOutcomeFilters.isEmpty
        handleFilterStateTransition(wasActive: wasActive)
    }

    private func handleOutcomeFiltersChange(from oldValue: Set<TestOutcomeFilter>) {
        let wasActive = !oldValue.isEmpty
            || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        handleFilterStateTransition(wasActive: wasActive)
    }

    private func handleFilterStateTransition(wasActive: Bool) {
        let isActive = isAnyFilterActive
        if !wasActive && isActive {
            savedSearchState = (expandedNodeIDs, selectedTestID)
            invalidateTree()
            clearHiddenSelection()
        } else if wasActive && !isActive {
            restoreSavedSearchState()
            invalidateTree()
        } else {
            invalidateTree()
            clearHiddenSelection()
        }
    }

    private func clearHiddenSelection() {
        if let selected = selectedTestID,
           !tree.visibleTests.contains(where: { $0.id == selected }) {
            selectedTestID = nil
        }
    }

    private func restoreSavedSearchState() {
        guard let saved = savedSearchState else { return }
        savedSearchState = nil
        suppressStateUpdates = true
        expandedNodeIDs = saved.expanded
        if let selected = saved.selected,
           effectiveTests.contains(where: { $0.id == selected }) {
            selectedTestID = selected
        } else {
            selectedTestID = nil
        }
        suppressStateUpdates = false
    }

    public func revealMoreTests(in nodeID: String) {
        let parent = Self.parentNodeID(from: nodeID)
        let allBatches = max(1, Int.max / max(1, treeBuilder.testBatchSize) - 1)
        extraTestBatchesByNodeID[parent] = max(
            extraTestBatchesByNodeID[parent, default: 0] + 1,
            allBatches
        )
        invalidateTree()
    }

    public func revealMoreClasses(in nodeID: String) {
        let parent = Self.parentNodeID(from: nodeID)
        let allBatches = max(1, Int.max / max(1, treeBuilder.classBatchSize) - 1)
        extraClassBatchesByNodeID[parent] = max(
            extraClassBatchesByNodeID[parent, default: 0] + 1,
            allBatches
        )
        invalidateTree()
    }

    public func revealMoreTests(in node: TestExplorerNode) {
        revealMoreTests(in: node.id)
    }

    public func revealMoreClasses(in node: TestExplorerNode) {
        revealMoreClasses(in: node.id)
    }

    private static func parentNodeID(from nodeID: String) -> String {
        for prefix in ["showMoreTests|", "showMoreClasses|"] where nodeID.hasPrefix(prefix) {
            return String(nodeID.dropFirst(prefix.count))
        }
        return nodeID
    }

    public func toggleExpanded(_ nodeID: String) {
        if expandedNodeIDs.contains(nodeID) {
            expandedNodeIDs.remove(nodeID)
        } else {
            expandedNodeIDs.insert(nodeID)
        }
    }

    public func setExpanded(_ nodeID: String, isExpanded: Bool) {
        if isExpanded {
            expandedNodeIDs.insert(nodeID)
        } else {
            expandedNodeIDs.remove(nodeID)
        }
    }

    public func selectTest(_ testID: String?) {
        selectedTestID = testID
    }

    public func expandAll() {
        var ids = Set<String>()
        func collect(_ nodes: [TestExplorerNode]) {
            for node in nodes where !node.children.isEmpty {
                ids.insert(node.id)
                collect(node.children)
            }
        }
        collect(tree.roots)
        if expandedNodeIDs != ids {
            expandedNodeIDs = ids
        }
    }

    public func collapseAll() {
        if !expandedNodeIDs.isEmpty {
            expandedNodeIDs = []
        }
    }

    /// Opens Test Explorer on the right inspector, clears blocking filters,
    /// expands the test's ancestors, and selects it.
    public func revealTest(_ testID: String, in workbench: WorkbenchViewModel) {
        workbench.selectedRightRailTab = .tests
        workbench.isInspectorVisible = true
        guard effectiveTests.contains(where: { $0.id == testID }) else {
            selectedTestID = testID
            return
        }
        if !tree.visibleTests.contains(where: { $0.id == testID }) {
            suppressStateUpdates = true
            searchQuery = ""
            activeOutcomeFilters = []
            savedSearchState = nil
            suppressStateUpdates = false
            invalidateTree()
            if !tree.visibleTests.contains(where: { $0.id == testID }) {
                selectedTargetID = nil
                invalidateTree()
            }
        }
        if let ancestors = Self.ancestorNodeIDs(containing: testID, in: tree.roots) {
            expandedNodeIDs.formUnion(ancestors)
        }
        selectedTestID = testID
        invalidateTree()
    }

    private static func ancestorNodeIDs(
        containing testID: String,
        in nodes: [TestExplorerNode]
    ) -> [String]? {
        for node in nodes {
            if node.testID == testID { return [] }
            if let nested = ancestorNodeIDs(containing: testID, in: node.children) {
                return [node.id] + nested
            }
        }
        return nil
    }

    // MARK: - Single test runs (#110)

    public func runSingleTest(
        _ testID: String,
        allowBroadenedParameterizedRun: Bool = false
    ) {
        guard !isClosed, let backend else { return }
        guard ensureTrustOrDefer({ [weak self] in
            self?.runSingleTest(
                testID,
                allowBroadenedParameterizedRun: allowBroadenedParameterizedRun
            )
        }) else { return }
        pendingAmbiguity = nil
        statusNotice = nil
        if discoverySnapshot.tests.contains(where: { $0.id == testID }) {
            let result = backend.startSingleRun(
                testID: testID,
                configuration: buildConfiguration,
                allowBroadenedParameterizedRun: allowBroadenedParameterizedRun
            )
            if applyRunStartResult(result) {
                lastRunAction = .single(
                    testID: testID,
                    allowBroadenedParameterizedRun: allowBroadenedParameterizedRun
                )
            }
            return
        }
        guard let identity = effectiveTests.first(where: { $0.id == testID }) else { return }
        runMethod(
            projectPath: identity.projectPath,
            framework: identity.framework.isEmpty ? nil : identity.framework,
            className: identity.className,
            methodName: identity.methodName,
            testIDs: []
        )
    }

    public func confirmBroadenedParameterizedRun() {
        guard let ambiguity = pendingAmbiguity else { return }
        pendingAmbiguity = nil
        runSingleTest(
            ambiguity.selectedTestID,
            allowBroadenedParameterizedRun: true
        )
    }

    public func dismissAmbiguity() {
        pendingAmbiguity = nil
    }

    // MARK: - Group runs (#111)

    public func runAllTests() {
        let scope = selectedTargetScope()
        runGroup(
            TestRunGroupRequest(
                kind: .allTargets,
                projectPath: scope.projectPath,
                framework: scope.framework,
                className: nil,
                methodName: nil,
                testIDs: [],
                configuration: buildConfiguration
            )
        )
    }

    public func runProject(_ projectPath: String) {
        runGroup(
            TestRunGroupRequest(
                kind: .projectGroup,
                projectPath: projectPath,
                framework: nil,
                className: nil,
                methodName: nil,
                testIDs: [],
                configuration: buildConfiguration
            )
        )
    }

    public func runFramework(projectPath: String, framework: String) {
        runGroup(
            TestRunGroupRequest(
                kind: .projectGroup,
                projectPath: projectPath,
                framework: framework,
                className: nil,
                methodName: nil,
                testIDs: [],
                configuration: buildConfiguration
            )
        )
    }

    public func runClass(
        projectPath: String,
        framework: String?,
        className: String
    ) {
        runGroup(
            TestRunGroupRequest(
                kind: .classGroup,
                projectPath: projectPath,
                framework: framework,
                className: className,
                methodName: nil,
                testIDs: [],
                configuration: buildConfiguration
            )
        )
    }

    public func runMethod(
        projectPath: String,
        framework: String?,
        className: String?,
        methodName: String,
        testIDs: [String] = []
    ) {
        runGroup(
            TestRunGroupRequest(
                kind: .methodGroup,
                projectPath: projectPath,
                framework: framework,
                className: className,
                methodName: methodName,
                testIDs: testIDs,
                configuration: buildConfiguration
            )
        )
    }

    public func runExplicitTests(
        _ testIDs: [String],
        projectPath: String? = nil,
        framework: String? = nil
    ) {
        let uniqueIDs = Array(NSOrderedSet(array: testIDs).compactMap { $0 as? String })
        guard !uniqueIDs.isEmpty else { return }
        runGroup(
            TestRunGroupRequest(
                kind: .explicitList,
                projectPath: projectPath,
                framework: framework,
                className: nil,
                methodName: nil,
                testIDs: uniqueIDs,
                configuration: buildConfiguration
            )
        )
    }

    public func rerunNotRunTests() {
        guard !isClosed, let backend else { return }
        guard ensureTrustOrDefer({ [weak self] in
            self?.rerunNotRunTests()
        }) else { return }
        let notRunIDs = tree.visibleTests.compactMap { test -> String? in
            guard let result = effectiveResult(for: test.id) else { return test.id }
            return result.outcome == .notRun ? test.id : nil
        }
        guard !notRunIDs.isEmpty else { return }
        let scope = selectedTargetScope()
        pendingAmbiguity = nil
        statusNotice = nil
        let request = TestRunGroupRequest(
            kind: .explicitList,
            projectPath: scope.projectPath,
            framework: scope.framework,
            className: nil,
            methodName: nil,
            testIDs: notRunIDs,
            configuration: buildConfiguration
        )
        if applyRunStartResult(backend.startGroupRun(request: request)) {
            lastRunAction = .group(request)
        }
    }

    public func cancelActiveRun() {
        guard !isClosed, let backend, let activeRun else { return }
        let runID = activeRun.runID
        backend.cancelRun(runID: runID)
        // If the backend doesn't publish a cancelled snapshot, apply a local
        // cancelled view on the next main-actor turn. A backend event queued
        // by `cancelRun` runs first and makes this a no-op.
        Task { @MainActor [weak self] in
            guard let self, !self.isClosed,
                  let current = self.activeRun, current.runID == runID else { return }
            var cancelled = current
            cancelled.state = .cancelled
            cancelled.message = "Test run was cancelled."
            cancelled.finishedAtMs = cancelled.finishedAtMs ?? cancelled.startedAtMs
            self.applyRunSnapshot(cancelled)
        }
    }

    private func runGroup(_ request: TestRunGroupRequest) {
        guard !isClosed, let backend else { return }
        guard ensureTrustOrDefer({ [weak self] in
            self?.runGroup(request)
        }) else { return }
        pendingAmbiguity = nil
        statusNotice = nil
        let result = backend.startGroupRun(request: request)
        if applyRunStartResult(result) {
            lastRunAction = .group(request)
        }
    }

    public var canRepeatLastRun: Bool {
        !isClosed && backend != nil && lastRunAction != nil
    }

    public func repeatLastRun() {
        guard !isClosed, let action = lastRunAction, let backend else { return }
        guard ensureTrustOrDefer({ [weak self] in self?.repeatLastRun() }) else { return }
        pendingAmbiguity = nil
        statusNotice = nil
        switch action {
        case .single(let testID, let allowBroadened):
            let result = backend.startSingleRun(
                testID: testID,
                configuration: buildConfiguration,
                allowBroadenedParameterizedRun: allowBroadened
            )
            _ = applyRunStartResult(result)
        case .group(let request):
            let result = backend.startGroupRun(request: request)
            _ = applyRunStartResult(result)
        case .rerunFailed(let request):
            let result = backend.rerunFailed(request: request)
            applyUnavailableItems(from: result)
            _ = applyRunStartResult(result)
        }
    }

    public func activateInlineTestLens(_ lens: InlineTestLens) {
        if isLensActive(kind: lens.kind, state: lens.state) {
            cancelActiveRun()
            return
        }
        let framework = lens.framework.isEmpty ? nil : lens.framework
        switch lens.kind {
        case .singleTest(let testID):
            runSingleTest(testID)
        case .classGroup(let className, _):
            runClass(
                projectPath: lens.projectPath,
                framework: framework,
                className: className
            )
        case .theoryMethod(let methodName, let testIDs):
            let discoveredIDs = Set(discoverySnapshot.tests.map(\.id))
            let hasDiscoveredTest = testIDs.contains { discoveredIDs.contains($0) }
            if testIDs.isEmpty || !hasDiscoveredTest {
                let identity = testIDs.compactMap { id in
                    effectiveTests.first { $0.id == id }
                }.first
                guard let identity else { return }
                runMethod(
                    projectPath: lens.projectPath.isEmpty ? identity.projectPath : lens.projectPath,
                    framework: framework ?? (identity.framework.isEmpty ? nil : identity.framework),
                    className: lens.qualifiedClassName ?? identity.className,
                    methodName: identity.methodName,
                    testIDs: []
                )
                return
            }
            runMethod(
                projectPath: lens.projectPath,
                framework: framework,
                className: lens.qualifiedClassName,
                methodName: methodName,
                testIDs: testIDs
            )
        }
    }

    // MARK: - Rerun failed (#113)

    public func rerunFailedTests() {
        guard !isClosed, canRerunFailed, let backend else { return }
        guard ensureTrustOrDefer({ [weak self] in
            self?.rerunFailedTests()
        }) else { return }
        let scope = selectedTargetScope()
        let scopeTests = tree.visibleTests
        var visibleIDs = Set(scopeTests.map(\.id))
        let tokens = searchTokens()
        for result in latestResultsByTestID.values where result.outcome == .failed {
            if resultMatchesScope(result, scope: scope, tokens: tokens) {
                visibleIDs.insert(result.testID)
            }
        }
        let request = TestRerunFailedRequest(
            projectPath: scope.projectPath,
            framework: scope.framework,
            className: nil,
            visibleTestIDs: visibleIDs.sorted(),
            configuration: buildConfiguration
        )
        pendingAmbiguity = nil
        statusNotice = nil
        let result = backend.rerunFailed(request: request)
        applyUnavailableItems(from: result)
        if applyRunStartResult(result) {
            lastRunAction = .rerunFailed(request)
        }
    }

    /// Reruns only the failed test cases belonging to a specific inline Test
    /// CodeLens class or theory group.
    public func rerunFailedTests(for lens: InlineTestLens) {
        let failedIDs = lens.testIDs.filter { effectiveResult(for: $0)?.outcome == .failed }
        guard !isClosed, !failedIDs.isEmpty, let backend else { return }
        guard ensureTrustOrDefer({ [weak self] in
            self?.rerunFailedTests(for: lens)
        }) else { return }
        let request = TestRerunFailedRequest(
            projectPath: lens.projectPath.isEmpty ? nil : lens.projectPath,
            framework: lens.framework.isEmpty ? nil : lens.framework,
            className: lens.qualifiedClassName ?? lens.className,
            visibleTestIDs: failedIDs.sorted(),
            configuration: buildConfiguration
        )
        pendingAmbiguity = nil
        statusNotice = nil
        let result = backend.rerunFailed(request: request)
        applyUnavailableItems(from: result)
        if applyRunStartResult(result) {
            lastRunAction = .rerunFailed(request)
        }
    }

    private func applyUnavailableItems(from result: TestRunStartResult) {
        let unavailableItems = result.unavailableTestIDs.enumerated().map { index, testID in
            TestUnavailableItem(
                testID: testID,
                displayName: result.unavailableDisplayNames.indices.contains(index)
                    ? result.unavailableDisplayNames[index]
                    : testID
            )
        }
        if result.started || !unavailableItems.isEmpty {
            unavailableFailedTests = unavailableItems
        }
    }

    // MARK: - Failure navigation (#112)

    public func selectNextFailure() {
        let failures = failedTestsInScope
        guard !failures.isEmpty else { return }
        if let selected = selectedTestID,
           let index = failures.firstIndex(where: { $0.id == selected }) {
            selectedTestID = failures[(index + 1) % failures.count].id
        } else {
            selectedTestID = failures.first?.id
        }
    }

    public func selectPreviousFailure() {
        let failures = failedTestsInScope
        guard !failures.isEmpty else { return }
        if let selected = selectedTestID,
           let index = failures.firstIndex(where: { $0.id == selected }) {
            selectedTestID = failures[(index - 1 + failures.count) % failures.count].id
        } else {
            selectedTestID = failures.last?.id
        }
    }

    public func selectFailure(at index: Int) {
        let failures = failedTestsInScope
        guard failures.indices.contains(index) else { return }
        selectedTestID = failures[index].id
    }

    // MARK: - Declaration navigation (#114)

    public func openDeclaration(
        for testID: String,
        in workbench: WorkbenchViewModel
    ) async {
        let discoveredIdentity = discoverySnapshot.tests.first { $0.id == testID }
        let identity = discoveredIdentity ?? effectiveTests.first { $0.id == testID }
        let displayName = identity?.displayName ?? testID
        let methodName = identity?.methodName ?? displayName
        if discoveredIdentity == nil,
           let identity,
           let rawSource = identity.sourceFile?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawSource.isEmpty {
            let expanded = (rawSource as NSString).expandingTildeInPath
            let resolved: String
            if expanded.hasPrefix("/") {
                resolved = expanded
            } else {
                resolved = (projectDirectory(for: identity.projectPath) as NSString)
                    .appendingPathComponent(expanded)
            }
            let url = URL(fileURLWithPath: resolved).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                let target = NavigationTarget(
                    uri: url.absoluteString,
                    path: url.path,
                    fileName: url.lastPathComponent,
                    project: nil,
                    folder: nil,
                    line: max(0, (identity.sourceLine ?? 1) - 1),
                    character: 0,
                    symbol: methodName,
                    detail: nil,
                    range: nil
                )
                if await workbench.openLocation(target) {
                    pendingDeclarationChooser = nil
                    missingSourceNotice = nil
                    return
                }
            }
        }
        guard let backend else {
            pendingDeclarationChooser = nil
            missingSourceNotice = makeMissingSourceNotice(
                testID: testID,
                displayName: displayName,
                reason: "The workspace test backend is unavailable."
            )
            return
        }
        let resolution = backend.resolveDeclaration(testID: testID)
        switch resolution.state {
        case .resolved:
            pendingDeclarationChooser = nil
            missingSourceNotice = nil
            guard let candidate = resolution.primaryCandidate else {
                missingSourceNotice = makeMissingSourceNotice(
                    testID: testID,
                    displayName: displayName,
                    reason: resolution.reason
                )
                return
            }
            let opened = await open(candidate: candidate, symbol: methodName, in: workbench)
            if !opened {
                missingSourceNotice = makeMissingSourceNotice(
                    testID: testID,
                    displayName: displayName,
                    reason: resolution.reason
                )
            }
        case .ambiguous:
            missingSourceNotice = nil
            pendingDeclarationChooser = TestDeclarationChooserState(
                testID: testID,
                testDisplayName: displayName,
                methodName: methodName,
                candidates: resolution.candidates,
                reason: resolution.reason
            )
        case .missing:
            pendingDeclarationChooser = nil
            missingSourceNotice = makeMissingSourceNotice(
                testID: testID,
                displayName: displayName,
                reason: resolution.reason
            )
        }
    }

    public func selectDeclarationCandidate(
        _ candidate: TestDeclarationCandidate,
        in workbench: WorkbenchViewModel
    ) async {
        let symbol = pendingDeclarationChooser?.methodName ?? candidate.signature
        pendingDeclarationChooser = nil
        missingSourceNotice = nil
        _ = await open(candidate: candidate, symbol: symbol, in: workbench)
    }

    public func dismissDeclarationChooser() {
        pendingDeclarationChooser = nil
    }

    public func dismissMissingSourceNotice() {
        missingSourceNotice = nil
    }

    public func dismissStatusNotice() {
        statusNotice = nil
    }

    public func openStackFrame(
        _ frame: TestStackFrame,
        in workbench: WorkbenchViewModel
    ) async {
        guard let rawPath = frame.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else { return }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let target = NavigationTarget(
            uri: url.absoluteString,
            path: url.path,
            fileName: frame.fileName ?? url.lastPathComponent,
            project: nil,
            folder: nil,
            line: max(0, (frame.line ?? 1) - 1),
            character: 0,
            symbol: frame.symbol,
            detail: nil,
            range: nil
        )
        _ = await workbench.openLocation(target)
    }

    private func makeMissingSourceNotice(
        testID: String,
        displayName: String,
        reason: String?
    ) -> TestMissingSourceNotice {
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explanation: String
        if trimmed.isEmpty {
            explanation = "No source declaration was found for \(displayName)."
        } else if trimmed.localizedCaseInsensitiveContains(displayName) || trimmed.contains(testID) {
            explanation = trimmed
        } else {
            explanation = "No source declaration was found for \(displayName). \(trimmed)"
        }
        return TestMissingSourceNotice(
            testID: testID,
            testDisplayName: displayName,
            explanation: explanation
        )
    }

    @discardableResult
    private func open(
        candidate: TestDeclarationCandidate,
        symbol: String,
        in workbench: WorkbenchViewModel
    ) async -> Bool {
        let expanded = (candidate.filePath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let target = NavigationTarget(
            uri: url.absoluteString,
            path: url.path,
            fileName: url.lastPathComponent,
            project: nil,
            folder: nil,
            line: max(0, candidate.line - 1),
            character: max(0, candidate.column - 1),
            symbol: symbol,
            detail: candidate.signature,
            range: nil
        )
        return await workbench.openLocation(target)
    }

    // MARK: - Inline test CodeLens (#115)

    public func documentDidOpen(path: String?, text: String, version: Int) {
        _ = syncLiveBuffer(path: path, text: text, version: version, notify: true)
    }

    public func documentDidChange(path: String?, text: String, version: Int) {
        _ = syncLiveBuffer(path: path, text: text, version: version, notify: true)
    }

    @discardableResult
    private func syncLiveBuffer(
        path: String?,
        text: String,
        version: Int,
        notify: Bool
    ) -> Bool {
        guard !isClosed, let path else { return false }
        let expanded = (path as NSString).expandingTildeInPath
        let canonicalPath = DiagnosticTargetIdentity.canonicalPath(expanded)
        guard (canonicalPath as NSString).pathExtension.lowercased() == "cs" else {
            return false
        }
        let parsed = cachedSourceParse(for: canonicalPath, text: text, version: version)
        let detected = parsed.detectedTests
        let existing = liveSourceFiles[canonicalPath]
        let hasDiscovered = discoverySnapshot.tests.contains {
            testMatchesDocument($0, canonicalDocumentPath: canonicalPath)
        }
        let belongsKnown = documentBelongsToKnownTestProject(canonicalPath)
        let shouldTrack = !detected.isEmpty || existing != nil || hasDiscovered || belongsKnown
        guard shouldTrack else { return false }
        let resolved = resolveDocumentProject(for: canonicalPath)
        let entry = Self.makeLiveSourceFile(
            canonicalPath: canonicalPath,
            detected: detected,
            project: resolved,
            isLiveBuffer: true
        )
        let changed = existing != entry
        if changed {
            let oldTests = existing?.tests ?? []
            liveSourceFiles[canonicalPath] = entry
            updateRetiredKeys(oldTests: oldTests, newTests: entry.tests)
        }
        let traitsChanged = refreshTraitsForLiveFiles()
        if changed || traitsChanged {
            let effective = effectiveTests
            synchronizeExpansion(with: effective, resetKnown: false)
            if let selected = selectedTestID,
               !effective.contains(where: { $0.id == selected }) {
                selectedTestID = nil
            }
            invalidateTree()
            if activeCodeLensPopover != nil {
                refreshActiveCodeLensPopover()
            }
        }
        if notify {
            invalidateTree()
            notifyStateChange()
        }
        return changed || traitsChanged
    }

    public func inlineTestLenses(
        for documentPath: String?,
        text: String,
        version: Int
    ) -> [InlineTestLens] {
        guard let documentPath else { return [] }
        let expandedPath = (documentPath as NSString).expandingTildeInPath
        let canonicalDocumentPath = DiagnosticTargetIdentity.canonicalPath(expandedPath)
        _ = syncLiveBuffer(
            path: expandedPath,
            text: text,
            version: version,
            notify: false
        )
        let parsed = cachedSourceParse(
            for: canonicalDocumentPath,
            text: text,
            version: version
        )
        let outline = parsed.outline
        let detectedTests = parsed.detectedTests
        guard !outline.isEmpty || !detectedTests.isEmpty else { return [] }

        var classes: [(entry: DocumentOutlineEntry, methods: [DocumentOutlineEntry])] = []
        func collectClasses(_ entries: [DocumentOutlineEntry]) {
            for entry in entries {
                switch entry.kind {
                case .namespace, .module:
                    collectClasses(entry.children)
                case .type, .interface:
                    let methods = entry.children.filter {
                        $0.kind == .method || $0.kind == .constructor
                    }
                    if !methods.isEmpty {
                        classes.append((entry, methods))
                    }
                    for child in entry.children where child.kind == .type || child.kind == .interface {
                        collectClasses([child])
                    }
                default:
                    break
                }
            }
        }
        collectClasses(outline.entries)

        let effective = effectiveTests
        var testsByClassMethod: [String: [TestCaseIdentity]] = [:]
        for test in effective {
            guard testMatchesDocument(
                test,
                canonicalDocumentPath: canonicalDocumentPath
            ) else { continue }
            let simple = test.simpleClassName
            guard !simple.isEmpty, !test.methodName.isEmpty else { continue }
            testsByClassMethod["\(simple)|\(test.methodName)", default: []].append(test)
        }

        var syntaxByClassMethod: [String: SourceDetectedTestMethod] = [:]
        for detected in detectedTests {
            let key = "\(detected.className)|\(detected.methodName)"
            if syntaxByClassMethod[key] == nil {
                syntaxByClassMethod[key] = detected
            }
        }

        func makeMethodLens(
            matched: [TestCaseIdentity],
            className: String,
            methodName: String,
            line: Int
        ) -> InlineTestLens? {
            guard !matched.isEmpty else { return nil }
            var sorted = matched
            sorted.sort { lhs, rhs in
                if lhs.framework != rhs.framework { return lhs.framework < rhs.framework }
                if lhs.displayName != rhs.displayName {
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }
                return lhs.id < rhs.id
            }
            let testIDs = sorted.map(\.id)
            let first = sorted[0]
            let kind: InlineTestLensKind
            let state: InlineTestLensState
            if testIDs.count == 1 {
                kind = .singleTest(testID: testIDs[0])
                state = singleLensState(for: effectiveResult(for: testIDs[0]))
            } else {
                kind = .theoryMethod(methodName: methodName, testIDs: testIDs)
                state = groupLensState(testIDs: testIDs)
            }
            let lensID = "testlens|\(kind.isGroup ? "method" : "test")|\(first.projectPath)|\(first.framework)|\(className)|\(methodName)|\(line)"
            return InlineTestLens(
                id: lensID,
                declarationLine: line,
                projectPath: first.projectPath,
                framework: first.framework,
                kind: kind,
                state: state,
                declarationName: methodName,
                qualifiedClassName: first.className
            )
        }

        var lenses: [InlineTestLens] = []
        var emittedMethodKeys = Set<String>()
        var emittedClassNames = Set<String>()

        for classEntry in classes {
            let className = classEntry.entry.name
            var classTestIDs: [String] = []
            var classProject: (path: String, framework: String)?
            var methodLenses: [InlineTestLens] = []
            for methodEntry in classEntry.methods {
                let key = "\(className)|\(methodEntry.name)"
                guard syntaxByClassMethod[key] != nil,
                      let matched = testsByClassMethod[key],
                      let lens = makeMethodLens(
                          matched: matched,
                          className: className,
                          methodName: methodEntry.name,
                          line: max(0, methodEntry.line - 1)
                      ) else { continue }
                classTestIDs.append(contentsOf: lens.testIDs)
                if classProject == nil {
                    classProject = (lens.projectPath, lens.framework)
                }
                methodLenses.append(lens)
                emittedMethodKeys.insert(key)
            }
            guard !classTestIDs.isEmpty, let project = classProject else { continue }
            emittedClassNames.insert(className)
            var seenClassTestIDs = Set<String>()
            let sortedClassTestIDs = classTestIDs.filter {
                seenClassTestIDs.insert($0).inserted
            }
            let classLine = max(0, classEntry.entry.line - 1)
            let classState = groupLensState(testIDs: sortedClassTestIDs)
            let classKind = InlineTestLensKind.classGroup(
                className: className,
                testIDs: sortedClassTestIDs
            )
            let classActionTitle = isLensActive(kind: classKind, state: classState)
                ? "Cancel"
                : "Run all"
            let classLensID = "testlens|class|\(project.path)|\(project.framework)|\(className)|\(classLine)"
            let qualifiedClass = syntaxByClassMethod.values.first {
                $0.className == className
            }?.qualifiedClassName
            lenses.append(
                InlineTestLens(
                    id: classLensID,
                    declarationLine: classLine,
                    projectPath: project.path,
                    framework: project.framework,
                    kind: classKind,
                    state: classState,
                    actionTitle: classActionTitle,
                    declarationName: className,
                    qualifiedClassName: qualifiedClass
                )
            )
            lenses.append(contentsOf: methodLenses)
        }

        // Scanner-only declarations (for example when the outline cannot parse
        // an unusual declaration) still receive real-time lenses.
        for detected in detectedTests {
            let key = "\(detected.className)|\(detected.methodName)"
            guard !emittedMethodKeys.contains(key),
                  let matched = testsByClassMethod[key],
                  let lens = makeMethodLens(
                      matched: matched,
                      className: detected.className,
                      methodName: detected.methodName,
                      line: max(0, detected.methodLine - 1)
                  ) else { continue }
            if !emittedClassNames.contains(detected.className) {
                emittedClassNames.insert(detected.className)
                let classLine = max(0, detected.classLine - 1)
                var seenIDs = Set<String>()
                let sortedIDs = lens.testIDs.filter { seenIDs.insert($0).inserted }
                let classKind = InlineTestLensKind.classGroup(
                    className: detected.className,
                    testIDs: sortedIDs
                )
                let classState = groupLensState(testIDs: sortedIDs)
                let classLensID = "testlens|class|\(lens.projectPath)|\(lens.framework)|\(detected.className)|\(classLine)"
                lenses.append(
                    InlineTestLens(
                        id: classLensID,
                        declarationLine: classLine,
                        projectPath: lens.projectPath,
                        framework: lens.framework,
                        kind: classKind,
                        state: classState,
                        actionTitle: isLensActive(kind: classKind, state: classState) ? "Cancel" : "Run all",
                        declarationName: detected.className,
                        qualifiedClassName: detected.qualifiedClassName
                    )
                )
            }
            lenses.append(lens)
            emittedMethodKeys.insert(key)
        }

        lenses.sort { lhs, rhs in
            if lhs.declarationLine != rhs.declarationLine {
                return lhs.declarationLine < rhs.declarationLine
            }
            if lhs.kind.isGroup != rhs.kind.isGroup {
                return lhs.kind.isGroup
            }
            return lhs.id < rhs.id
        }
        return lenses
    }

    private func cachedSourceParse(
        for canonicalPath: String,
        text: String,
        version: Int
    ) -> InlineOutlineCacheEntry {
        let count = text.utf8.count
        let hash = text.hashValue
        if let cached = inlineOutlineCache[canonicalPath],
           cached.version == version,
           cached.textCount == count,
           cached.textHash == hash {
            return cached
        }
        let outline = DocumentOutline.parse(text, language: .csharp)
        let detected = CSharpSourceTestScanner.scan(text)
        let entry = InlineOutlineCacheEntry(
            version: version,
            textCount: count,
            textHash: hash,
            outline: outline,
            detectedTests: detected
        )
        inlineOutlineCache[canonicalPath] = entry
        inlineOutlineCacheOrder.removeAll { $0 == canonicalPath }
        inlineOutlineCacheOrder.append(canonicalPath)
        while inlineOutlineCacheOrder.count > 4 {
            let evicted = inlineOutlineCacheOrder.removeFirst()
            inlineOutlineCache.removeValue(forKey: evicted)
        }
        return entry
    }

    // MARK: - Real-time source scan & reconciliation

    @discardableResult
    private func refreshLiveBufferProjects() -> Bool {
        var changed = false
        for path in Array(liveSourceFiles.keys) {
            guard let entry = liveSourceFiles[path], entry.isLiveBuffer else { continue }
            let resolved = resolveDocumentProject(for: path)
            let rebuilt = Self.makeLiveSourceFile(
                canonicalPath: path,
                detected: entry.detectedMethods,
                project: resolved,
                isLiveBuffer: true
            )
            if rebuilt != entry {
                updateRetiredKeys(oldTests: entry.tests, newTests: rebuilt.tests)
                liveSourceFiles[path] = rebuilt
                changed = true
            }
        }
        if changed {
            _ = refreshTraitsForLiveFiles()
            let effective = effectiveTests
            synchronizeExpansion(with: effective, resetKnown: false)
            if let selected = selectedTestID,
               !effective.contains(where: { $0.id == selected }) {
                selectedTestID = nil
            }
            invalidateTree()
            if activeCodeLensPopover != nil {
                refreshActiveCodeLensPopover()
            }
        }
        return changed
    }

    @discardableResult
    private func refreshTraitsForLiveFiles() -> Bool {
        var merged = traitsByTestID
        var changed = false
        for entry in liveSourceFiles.values {
            for test in entry.tests {
                if test.traits.isEmpty {
                    if merged.removeValue(forKey: test.id) != nil {
                        changed = true
                    }
                } else if merged[test.id] != test.traits {
                    merged[test.id] = test.traits
                    changed = true
                }
            }
            for test in discoverySnapshot.tests where testMatchesDocument(
                test,
                canonicalDocumentPath: entry.canonicalPath
            ) {
                let simple = test.simpleClassName
                guard let match = entry.detectedMethods.first(where: {
                    $0.className == simple && $0.methodName == test.methodName
                }), !match.traits.isEmpty else { continue }
                if merged[test.id] != match.traits {
                    merged[test.id] = match.traits
                    changed = true
                }
            }
        }
        if changed {
            suppressStateUpdates = true
            traitsByTestID = merged
            suppressStateUpdates = false
            invalidateTree()
        }
        return changed
    }

    private func commitScannedSourceFiles(
        _ scanned: [LiveSourceTestFile],
        generation: UInt64
    ) {
        guard !isClosed, !Task.isCancelled, bindingGeneration == generation else { return }
        var changed = false
        let scannedByPath = Dictionary(
            scanned.map { ($0.canonicalPath, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for path in Array(liveSourceFiles.keys) {
            guard let entry = liveSourceFiles[path], !entry.isLiveBuffer else { continue }
            if scannedByPath[path] == nil {
                updateRetiredKeys(oldTests: entry.tests, newTests: [])
                liveSourceFiles.removeValue(forKey: path)
                changed = true
            }
        }
        for entry in scanned {
            if liveSourceFiles[entry.canonicalPath]?.isLiveBuffer == true { continue }
            if let existing = liveSourceFiles[entry.canonicalPath], existing != entry {
                updateRetiredKeys(oldTests: existing.tests, newTests: entry.tests)
                liveSourceFiles[entry.canonicalPath] = entry
                changed = true
            } else if liveSourceFiles[entry.canonicalPath] == nil {
                liveSourceFiles[entry.canonicalPath] = entry
                changed = true
            }
        }
        if changed {
            _ = refreshTraitsForLiveFiles()
            let effective = effectiveTests
            synchronizeExpansion(with: effective, resetKnown: false)
            if let selected = selectedTestID,
               !effective.contains(where: { $0.id == selected }) {
                selectedTestID = nil
            }
            invalidateTree()
            if activeCodeLensPopover != nil {
                refreshActiveCodeLensPopover()
            }
            notifyStateChange()
        }
    }

    private func updateRetiredKeys(
        oldTests: [TestCaseIdentity],
        newTests: [TestCaseIdentity]
    ) {
        let oldKeys = Set(oldTests.map { Self.retirementKey(for: $0) })
        let newKeys = Set(newTests.map { Self.retirementKey(for: $0) })
        retiredSourceTestKeys.formUnion(oldKeys.subtracting(newKeys))
        retiredSourceTestKeys.subtract(newKeys)
    }

    private func liveBufferEntry(
        for test: TestCaseIdentity,
        in entries: [LiveSourceTestFile]
    ) -> LiveSourceTestFile? {
        if let sourcePath = sourceFileCanonicalPath(for: test) {
            return entries.first { $0.canonicalPath == sourcePath }
        }
        let simple = test.simpleClassName
        return entries.first { entry in
            guard DiagnosticTargetIdentity.pathsMatch(test.projectPath, entry.projectPath) else {
                return false
            }
            return entry.detectedMethods.contains { $0.className == simple }
                || entry.tests.contains { $0.simpleClassName == simple }
        }
    }

    private func documentBelongsToKnownTestProject(_ canonicalPath: String) -> Bool {
        for target in availableTargets where target.isTestProject && target.kind == .project {
            let directory = DiagnosticTargetIdentity.canonicalPath(
                Self.projectDirectoryPath(for: target.path)
            )
            if Self.path(canonicalPath, isInside: directory) { return true }
        }
        for test in discoverySnapshot.tests {
            let directory = DiagnosticTargetIdentity.canonicalPath(
                projectDirectory(for: test.projectPath)
            )
            if Self.path(canonicalPath, isInside: directory) { return true }
        }
        return false
    }

    private func resolveDocumentProject(for canonicalPath: String) -> ResolvedDocumentProject {
        let matchingTargets = availableTargets
            .filter { $0.isTestProject && $0.kind == .project }
            .filter { target in
                let directory = DiagnosticTargetIdentity.canonicalPath(
                    Self.projectDirectoryPath(for: target.path)
                )
                return Self.path(canonicalPath, isInside: directory)
            }
            .sorted { lhs, rhs in
                Self.projectDirectoryPath(for: lhs.path).count
                    > Self.projectDirectoryPath(for: rhs.path).count
            }
        if let target = matchingTargets.first {
            return ResolvedDocumentProject(
                projectPath: target.path,
                projectName: Self.resolvedProjectName(for: target),
                frameworks: Self.normalizedFrameworks(for: target)
            )
        }
        let exactSourceTests = discoverySnapshot.tests.filter {
            sourceFileCanonicalPath(for: $0) == canonicalPath
        }
        let projectDirectoryTests = discoverySnapshot.tests.filter {
            testMatchesDocument($0, canonicalDocumentPath: canonicalPath)
        }
        let preferredTests = exactSourceTests.isEmpty ? projectDirectoryTests : exactSourceTests
        if let test = preferredTests.sorted(by: { lhs, rhs in
            let leftDir = projectDirectory(for: lhs.projectPath)
            let rightDir = projectDirectory(for: rhs.projectPath)
            if leftDir.count != rightDir.count { return leftDir.count > rightDir.count }
            return lhs.id < rhs.id
        }).first {
            let sameProject = discoverySnapshot.tests.filter {
                DiagnosticTargetIdentity.pathsMatch($0.projectPath, test.projectPath)
            }
            var frameworks: [String] = []
            var seen = Set<String>()
            for candidate in sameProject {
                let trimmed = candidate.framework.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if seen.insert(trimmed.lowercased()).inserted {
                    frameworks.append(trimmed)
                }
            }
            if frameworks.isEmpty {
                let trimmed = test.framework.trimmingCharacters(in: .whitespacesAndNewlines)
                frameworks = trimmed.isEmpty ? [""] : [trimmed]
            }
            let name = test.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            return ResolvedDocumentProject(
                projectPath: test.projectPath,
                projectName: name.isEmpty
                    ? Self.derivedProjectName(forProjectPath: test.projectPath)
                    : name,
                frameworks: frameworks
            )
        }
        if let projectPath = Self.findProjectFile(alongsideDocument: canonicalPath) {
            let frameworks = Self.parseFrameworks(fromProjectFile: projectPath)
            let file = (projectPath as NSString).lastPathComponent
            let stem = (file as NSString).deletingPathExtension
            let directoryName = ((projectPath as NSString).deletingLastPathComponent as NSString)
                .lastPathComponent
            let name = stem.isEmpty ? directoryName : stem
            return ResolvedDocumentProject(
                projectPath: projectPath,
                projectName: name,
                frameworks: frameworks.isEmpty ? [""] : frameworks
            )
        }
        if let target = availableTargets.first(where: { $0.isTestProject && $0.kind == .project }) {
            return ResolvedDocumentProject(
                projectPath: target.path,
                projectName: Self.resolvedProjectName(for: target),
                frameworks: Self.normalizedFrameworks(for: target)
            )
        }
        let documentURL = URL(fileURLWithPath: canonicalPath)
        let directory = documentURL.deletingLastPathComponent()
        let directoryName = directory.lastPathComponent
        let inferredName = directoryName.isEmpty
            ? documentURL.deletingPathExtension().lastPathComponent
            : directoryName
        let inferredProject = directory
            .appendingPathComponent("\(inferredName).csproj")
            .path
        return ResolvedDocumentProject(
            projectPath: inferredProject,
            projectName: inferredName,
            frameworks: [""]
        )
    }

    nonisolated private static func projectDirectoryPath(for projectPath: String) -> String {
        let expanded = (projectPath as NSString).expandingTildeInPath
        let ext = (expanded as NSString).pathExtension.lowercased()
        if ["csproj", "fsproj", "vbproj"].contains(ext) {
            return (expanded as NSString).deletingLastPathComponent
        }
        return expanded
    }

    private static func directoryExists(
        _ path: String,
        isDirectory: inout ObjCBool,
        fileManager: FileManager
    ) -> Bool {
        let canonical = DiagnosticTargetIdentity.canonicalPath(path)
        return fileManager.fileExists(atPath: canonical, isDirectory: &isDirectory)
    }

    nonisolated private static func path(_ path: String, isInside directory: String) -> Bool {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return path.hasPrefix(prefix)
    }

    nonisolated private static func normalizedFrameworks(
        for target: DotnetTargetDescriptor
    ) -> [String] {
        let raw: [String]
        if target.frameworks.isEmpty {
            if let framework = target.framework, !framework.isEmpty {
                raw = [framework]
            } else {
                raw = []
            }
        } else {
            raw = target.frameworks
        }
        var result: [String] = []
        var seen = Set<String>()
        for value in raw {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result.isEmpty ? [""] : result
    }

    nonisolated private static func resolvedProjectName(
        for target: DotnetTargetDescriptor
    ) -> String {
        let name = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return derivedProjectName(forProjectPath: target.path)
    }

    nonisolated private static func derivedProjectName(forProjectPath path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let file = (expanded as NSString).lastPathComponent
        let stem = (file as NSString).deletingPathExtension
        if !stem.isEmpty { return stem }
        return ((expanded as NSString).deletingLastPathComponent as NSString).lastPathComponent
    }

    nonisolated private static func findProjectFile(alongsideDocument canonicalPath: String) -> String? {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: canonicalPath).deletingLastPathComponent()
        var depth = 0
        while depth < 32 {
            if let names = try? fileManager.contentsOfDirectory(atPath: directory.path),
               let project = names.filter({ $0.lowercased().hasSuffix(".csproj") }).sorted().first {
                return directory.appendingPathComponent(project).path
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path || directory.path == "/" { break }
            directory = parent
            depth += 1
        }
        return nil
    }

    nonisolated private static func parseFrameworks(fromProjectFile path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        for tag in ["TargetFrameworks", "TargetFramework"] {
            let open = "<\(tag)>"
            let close = "</\(tag)>"
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let openRange = text.range(of: open, range: searchStart..<text.endIndex),
                  let closeRange = text.range(of: close, range: openRange.upperBound..<text.endIndex) {
                let raw = String(text[openRange.upperBound..<closeRange.lowerBound])
                for piece in raw.split(separator: ";") {
                    let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if seen.insert(trimmed.lowercased()).inserted {
                        result.append(trimmed)
                    }
                }
                searchStart = closeRange.upperBound
            }
        }
        return result
    }

    nonisolated private static func makeLiveSourceFile(
        canonicalPath: String,
        detected: [SourceDetectedTestMethod],
        project: ResolvedDocumentProject,
        isLiveBuffer: Bool
    ) -> LiveSourceTestFile {
        let frameworks = project.frameworks.isEmpty ? [""] : project.frameworks
        var tests: [TestCaseIdentity] = []
        tests.reserveCapacity(detected.count * frameworks.count)
        for method in detected {
            let fqn = "\(method.qualifiedClassName).\(method.methodName)"
            for framework in frameworks {
                let id = "\(project.projectPath)|\(framework)|\(method.inferredRunner.rawValue)|\(fqn)|\(fqn)"
                tests.append(
                    TestCaseIdentity(
                        id: id,
                        projectPath: project.projectPath,
                        projectName: project.projectName,
                        framework: framework,
                        runner: method.inferredRunner,
                        fullyQualifiedName: fqn,
                        displayName: fqn,
                        isParameterized: method.isParameterized,
                        methodName: method.methodName,
                        className: method.qualifiedClassName,
                        sourceFile: canonicalPath,
                        sourceLine: method.methodLine,
                        traits: method.traits
                    )
                )
            }
        }
        tests.sort { lhs, rhs in
            let leftLine = lhs.sourceLine ?? 0
            let rightLine = rhs.sourceLine ?? 0
            if leftLine != rightLine { return leftLine < rightLine }
            if lhs.framework != rhs.framework { return lhs.framework < rhs.framework }
            return lhs.id < rhs.id
        }
        return LiveSourceTestFile(
            canonicalPath: canonicalPath,
            projectPath: project.projectPath,
            projectName: project.projectName,
            frameworks: frameworks,
            detectedMethods: detected,
            tests: tests,
            detectedMethodKeys: Set(detected.map { "\($0.className)|\($0.methodName)" }),
            isLiveBuffer: isLiveBuffer
        )
    }

    nonisolated private static func scanProjectSources(
        _ targets: [DotnetTargetDescriptor]
    ) -> [LiveSourceTestFile] {
        let skippedDirectories: Set<String> = ["bin", "obj", ".git", ".build", "node_modules"]
        let maxBytes = 1_000_000
        let fileManager = FileManager.default
        var byPath: [String: LiveSourceTestFile] = [:]
        for target in targets.sorted(by: { $0.path < $1.path })
            where target.isTestProject && target.kind == .project {
            let directory = DiagnosticTargetIdentity.canonicalPath(
                projectDirectoryPath(for: target.path)
            )
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directory, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let frameworks = normalizedFrameworks(for: target)
            let name = resolvedProjectName(for: target)
            guard let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: directory, isDirectory: true),
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey],
                options: []
            ) else { continue }
            var files: [(path: String, detected: [SourceDetectedTestMethod])] = []
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(
                    forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
                )
                if values?.isDirectory == true {
                    if skippedDirectories.contains(url.lastPathComponent) {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard url.pathExtension.lowercased() == "cs" else { continue }
                guard values?.isRegularFile != false else { continue }
                if let size = values?.fileSize, size > maxBytes { continue }
                guard let data = try? Data(contentsOf: url), data.count <= maxBytes else {
                    continue
                }
                guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .utf16) else { continue }
                let detected = CSharpSourceTestScanner.scan(text)
                guard !detected.isEmpty else { continue }
                let canonicalFile = DiagnosticTargetIdentity.canonicalPath(url.path)
                files.append((canonicalFile, detected))
            }
            files.sort { $0.path < $1.path }
            let project = ResolvedDocumentProject(
                projectPath: target.path,
                projectName: name,
                frameworks: frameworks
            )
            for file in files {
                byPath[file.path] = makeLiveSourceFile(
                    canonicalPath: file.path,
                    detected: file.detected,
                    project: project,
                    isLiveBuffer: false
                )
            }
        }
        return byPath.values.sorted { $0.canonicalPath < $1.canonicalPath }
    }

    private func effectiveResult(for testID: String) -> TestCaseResult? {
        let latest = latestResultsByTestID[testID]
        let active = activeRun?.results.first { $0.testID == testID }
        if let latest, let active {
            return TestExplorerController.shouldAccept(active, existing: latest)
                ? active
                : latest
        }
        return latest ?? active
    }

    private func promotedIdentity(from result: TestCaseResult) -> TestCaseIdentity {
        let simple = Self.simpleClassName(result.className)
        let matchingEntry = liveSourceFiles.values.first { entry in
            DiagnosticTargetIdentity.pathsMatch(entry.projectPath, result.projectPath)
                && entry.detectedMethods.contains {
                    $0.className == simple && $0.methodName == result.methodName
                }
        }
        let detected = matchingEntry?.detectedMethods.first {
            $0.className == simple && $0.methodName == result.methodName
        }
        let fullyQualified = result.fullyQualifiedName.isEmpty
            ? "\(result.className).\(result.methodName)"
            : result.fullyQualifiedName
        let display = result.displayName.isEmpty ? result.methodName : result.displayName
        return TestCaseIdentity(
            id: result.testID,
            projectPath: result.projectPath,
            projectName: result.projectName,
            framework: result.framework,
            runner: result.runner,
            fullyQualifiedName: fullyQualified,
            displayName: display,
            isParameterized: result.displayName.contains("("),
            methodName: result.methodName,
            className: result.className,
            sourceFile: matchingEntry?.canonicalPath,
            sourceLine: detected?.methodLine,
            traits: detected?.traits ?? []
        )
    }

    private func resultMatchesIdentity(
        _ result: TestCaseResult,
        _ identity: TestCaseIdentity
    ) -> Bool {
        guard !result.methodName.isEmpty, !identity.methodName.isEmpty,
              result.methodName == identity.methodName else { return false }
        let resultSimple = Self.simpleClassName(result.className)
        guard !resultSimple.isEmpty, resultSimple == identity.simpleClassName else {
            return false
        }
        guard DiagnosticTargetIdentity.pathsMatch(result.projectPath, identity.projectPath) else {
            return false
        }
        return Self.frameworksCompatible(result.framework, identity.framework)
    }

    private func mirrorTargets(
        for result: TestCaseResult,
        in tests: [TestCaseIdentity]
    ) -> [TestCaseIdentity] {
        tests.filter { $0.id != result.testID && resultMatchesIdentity(result, $0) }
    }

    @discardableResult
    private func applyResultToDictionary(
        _ result: TestCaseResult,
        into results: inout [String: TestCaseResult],
        cancellationClear: Bool,
        mirrorTargets: [TestCaseIdentity],
        includePrimary: Bool = true
    ) -> Bool {
        var changed = false
        func accepts(_ incoming: TestCaseResult) -> Bool {
            let existing = results[incoming.testID]
            if cancellationClear, incoming.outcome == .notRun,
               let existing,
               (existing.outcome == .queued || existing.outcome == .running),
               existing.runID == incoming.runID {
                return true
            }
            return TestExplorerController.shouldAccept(incoming, existing: existing)
        }
        if includePrimary {
            let existing = results[result.testID]
            if !accepts(result) { return false }
            if existing != result {
                results[result.testID] = result
                changed = true
            }
        }
        for target in mirrorTargets {
            var copy = result
            copy.testID = target.id
            guard accepts(copy) else { continue }
            if results[target.id] != copy {
                results[target.id] = copy
                changed = true
            }
        }
        return changed
    }

    private func reconcileDirectActiveRunResults(_ snapshot: TestRunSnapshot) {
        guard !snapshot.results.isEmpty else { return }
        let tests = effectiveTests
        var updated = latestResultsByTestID
        var changed = false
        for result in snapshot.results {
            let targets = mirrorTargets(for: result, in: tests)
            if applyResultToDictionary(
                result,
                into: &updated,
                cancellationClear: snapshot.state == .cancelled,
                mirrorTargets: targets
            ) {
                changed = true
            }
        }
        if changed {
            suppressStateUpdates = true
            latestResultsByTestID = updated
            suppressStateUpdates = false
        }
    }

    private func sourceFileCanonicalPath(for test: TestCaseIdentity) -> String? {
        guard let raw = test.sourceFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        let resolved: String
        if expanded.hasPrefix("/") {
            resolved = expanded
        } else {
            resolved = (projectDirectory(for: test.projectPath) as NSString)
                .appendingPathComponent(expanded)
        }
        return DiagnosticTargetIdentity.canonicalPath(resolved)
    }

    nonisolated private static func simpleClassName(_ className: String) -> String {
        className.split(separator: ".").last.map(String.init) ?? className
    }

    nonisolated private static func canonicalProjectPath(_ path: String) -> String {
        if path.isEmpty { return "" }
        return DiagnosticTargetIdentity.canonicalPath(path)
    }

    nonisolated private static func frameworksCompatible(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return left.isEmpty || right.isEmpty || left == right
    }

    nonisolated private static func retirementKey(for test: TestCaseIdentity) -> String {
        retirementKey(
            projectPath: test.projectPath,
            className: test.className,
            methodName: test.methodName
        )
    }

    nonisolated private static func retirementKey(for result: TestCaseResult) -> String {
        retirementKey(
            projectPath: result.projectPath,
            className: result.className,
            methodName: result.methodName
        )
    }

    nonisolated private static func retirementKey(
        projectPath: String,
        className: String,
        methodName: String
    ) -> String {
        "\(canonicalProjectPath(projectPath))|\(simpleClassName(className))|\(methodName)"
    }

    private static func containsEquivalentTest(
        _ tests: [TestCaseIdentity],
        _ candidate: TestCaseIdentity
    ) -> Bool {
        containsEquivalentTest(
            tests,
            projectPath: candidate.projectPath,
            framework: candidate.framework,
            simpleClassName: candidate.simpleClassName,
            methodName: candidate.methodName
        )
    }

    private static func containsEquivalentTest(
        _ tests: [TestCaseIdentity],
        projectPath: String,
        framework: String,
        simpleClassName: String,
        methodName: String
    ) -> Bool {
        let canonical = canonicalProjectPath(projectPath)
        return tests.contains { test in
            canonicalProjectPath(test.projectPath) == canonical
                && test.simpleClassName == simpleClassName
                && test.methodName == methodName
                && frameworksCompatible(test.framework, framework)
        }
    }

    // MARK: - Inline CodeLens popover

    public func openInlineTestLensPopover(_ lens: InlineTestLens) {
        activeCodeLensPopover = makeInlineTestLensPopoverState(for: lens)
    }

    public func dismissInlineTestLensPopover() {
        activeCodeLensPopover = nil
    }

    private func refreshActiveCodeLensPopover() {
        guard let current = activeCodeLensPopover else { return }
        let rebuilt = makeInlineTestLensPopoverState(for: current.lens)
        if rebuilt != current {
            activeCodeLensPopover = rebuilt
        }
    }

    private func makeInlineTestLensPopoverState(
        for lens: InlineTestLens
    ) -> InlineTestLensPopoverState {
        let identitiesByID = Dictionary(
            effectiveTests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let testIDs = lens.testIDs
        var cases: [InlineTestLensPopoverCase] = []
        cases.reserveCapacity(testIDs.count)
        for id in testIDs {
            let identity = identitiesByID[id]
            let result = effectiveResult(for: id)
            let displayName = identity?.displayName
                ?? result?.displayName
                ?? lens.declarationName
            cases.append(
                InlineTestLensPopoverCase(
                    id: id,
                    testID: id,
                    displayName: displayName,
                    outcome: result?.outcome ?? .notRun,
                    durationMs: result?.durationMs,
                    errorMessage: result?.errorMessage,
                    skipReason: result?.skipReason
                )
            )
        }
        let failedResult = testIDs.compactMap { effectiveResult(for: $0) }.first {
            $0.outcome == .failed
        }
        let title: String
        if case .classGroup(let className, _) = lens.kind {
            title = className
        } else {
            title = lens.declarationName
        }
        let sampleIdentity = testIDs.compactMap { identitiesByID[$0] }.first
        let sampleResult = testIDs.compactMap { effectiveResult(for: $0) }.first
        let projectName = sampleIdentity?.projectName
            ?? sampleResult?.projectName
            ?? ((lens.projectPath as NSString).lastPathComponent as NSString)
                .deletingPathExtension
        let framework = sampleIdentity?.framework
            ?? sampleResult?.framework
            ?? lens.framework
        let runner = sampleIdentity?.runner ?? sampleResult?.runner
        var contextParts: [String] = []
        if !projectName.isEmpty { contextParts.append(projectName) }
        let trimmedFramework = framework.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFramework.isEmpty { contextParts.append(trimmedFramework) }
        if let runner, runner != .unknown { contextParts.append(runner.displayName) }
        let contextLabel = contextParts.isEmpty ? lens.projectPath : contextParts.joined(separator: " · ")
        return InlineTestLensPopoverState(
            id: lens.id,
            lens: lens,
            title: title,
            contextLabel: contextLabel,
            cases: cases,
            failedResult: failedResult,
            primaryTestID: failedResult?.testID ?? testIDs.first
        )
    }

    private func testMatchesDocument(
        _ test: TestCaseIdentity,
        canonicalDocumentPath: String
    ) -> Bool {
        if let sourcePath = sourceFileCanonicalPath(for: test),
           sourcePath == canonicalDocumentPath {
            return true
        }
        let projectDir = DiagnosticTargetIdentity.canonicalPath(
            projectDirectory(for: test.projectPath)
        )
        let prefix = projectDir.hasSuffix("/") ? projectDir : projectDir + "/"
        return canonicalDocumentPath.hasPrefix(prefix)
    }

    private func projectDirectory(for projectPath: String) -> String {
        Self.projectDirectoryPath(for: projectPath)
    }

    private func isLensActive(
        kind: InlineTestLensKind,
        state: InlineTestLensState
    ) -> Bool {
        switch kind {
        case .singleTest, .theoryMethod:
            return state.isActive
        case .classGroup(_, let testIDs):
            guard let active = activeRun, !active.state.isTerminal else { return false }
            let activeIDs = Set(active.results.map(\.testID))
            if !activeIDs.isEmpty {
                return activeIDs == Set(testIDs)
            }
            return active.groupKind == .classGroup
        }
    }

    private func singleLensState(for result: TestCaseResult?) -> InlineTestLensState {
        guard let result else { return .notRun }
        switch result.outcome {
        case .notRun:
            return .notRun
        case .queued:
            return .queued
        case .running:
            let elapsed = result.durationMs
                ?? activeRun
                    .flatMap { $0.runID == result.runID && $0.durationMs > 0 ? $0.durationMs : nil }
            return .running(elapsedMs: elapsed)
        case .passed:
            return .passed(durationMs: result.durationMs)
        case .failed:
            return .failed(durationMs: result.durationMs, message: result.errorMessage)
        case .skipped:
            return .skipped(reason: result.skipReason)
        }
    }

    private func groupLensState(testIDs: [String]) -> InlineTestLensState {
        guard testIDs.count > 1 else {
            return singleLensState(for: testIDs.first.flatMap { effectiveResult(for: $0) })
        }
        var passed = 0
        var failed = 0
        var skipped = 0
        var running = 0
        var notRun = 0
        for testID in testIDs {
            switch effectiveResult(for: testID)?.outcome ?? .notRun {
            case .notRun: notRun += 1
            case .queued: running += 1
            case .running: running += 1
            case .passed: passed += 1
            case .failed: failed += 1
            case .skipped: skipped += 1
            }
        }
        if passed == 0 && failed == 0 && skipped == 0 && running == 0 && notRun > 0 {
            return .notRun
        }
        return .mixed(
            passed: passed,
            failed: failed,
            skipped: skipped,
            running: running,
            total: testIDs.count
        )
    }

    // MARK: - Event ingestion (#112)

    private func handleBackendEvent(_ event: TestExplorerBackendEvent) {
        guard !isClosed else { return }
        switch event {
        case .discoveryUpdated(let snapshot):
            applyDiscoverySnapshot(snapshot)
        case .runUpdated(let snapshot):
            applyRunSnapshot(snapshot)
        case .caseUpdated(let result):
            applyCaseResult(result)
        }
    }

    private func applyCaseResult(_ result: TestCaseResult) {
        let existing = latestResultsByTestID[result.testID]
        guard TestExplorerController.shouldAccept(result, existing: existing) else { return }
        let targets = mirrorTargets(for: result, in: effectiveTests)
        var updated = latestResultsByTestID
        let changed = applyResultToDictionary(
            result,
            into: &updated,
            cancellationClear: false,
            mirrorTargets: targets
        )
        guard changed else { return }
        suppressStateUpdates = true
        latestResultsByTestID = updated
        suppressStateUpdates = false
        invalidateTree()
        notifyStateChange()
    }

    private func applyRunSnapshot(_ rawSnapshot: TestRunSnapshot) {
        let snapshot = normalizedRunSnapshot(rawSnapshot)
        if let active = activeRun, snapshot.runID < active.runID { return }
        if activeRun == nil, let last = lastCompletedRun, snapshot.runID < last.runID { return }

        let priorActive = activeRun
        let priorCompleted = lastCompletedRun
        let tests = effectiveTests
        var results = latestResultsByTestID
        var resultsChanged = false
        let cancellationClear = snapshot.state == .cancelled
        for result in snapshot.results {
            let targets = mirrorTargets(for: result, in: tests)
            if applyResultToDictionary(
                result,
                into: &results,
                cancellationClear: cancellationClear,
                mirrorTargets: targets
            ) {
                resultsChanged = true
            }
        }
        suppressStateUpdates = true
        if resultsChanged {
            latestResultsByTestID = results
        }
        if snapshot.state.isTerminal {
            if activeRun == nil || activeRun!.runID <= snapshot.runID {
                if lastCompletedRun == nil || lastCompletedRun!.runID <= snapshot.runID {
                    lastCompletedRun = snapshot
                }
                activeRun = nil
            }
        } else if activeRun == nil || activeRun!.runID <= snapshot.runID {
            activeRun = snapshot
        }
        suppressStateUpdates = false
        invalidateTree()
        if resultsChanged || activeRun != priorActive || lastCompletedRun != priorCompleted {
            notifyStateChange()
        }
    }

    private func normalizedRunSnapshot(_ snapshot: TestRunSnapshot) -> TestRunSnapshot {
        guard snapshot.state == .cancelled else { return snapshot }
        var normalized = snapshot
        var passed = 0
        var failed = 0
        var skipped = 0
        var notRun = 0
        normalized.results = snapshot.results.map { result in
            var copy = result
            if result.outcome == .queued || result.outcome == .running {
                copy.outcome = .notRun
                copy.durationMs = nil
                copy.errorMessage = nil
                copy.expected = nil
                copy.actual = nil
                copy.stdout = nil
                copy.stderr = nil
                copy.skipReason = nil
                copy.stackFrames = []
            }
            switch copy.outcome {
            case .passed: passed += 1
            case .failed: failed += 1
            case .skipped: skipped += 1
            case .notRun: notRun += 1
            case .queued, .running: break
            }
            return copy
        }
        normalized.passedCount = passed
        normalized.failedCount = failed
        normalized.skippedCount = skipped
        normalized.runningCount = 0
        normalized.queuedCount = 0
        normalized.notRunCount = notRun
        return normalized
    }

    private static func shouldAccept(
        _ incoming: TestCaseResult,
        existing: TestCaseResult?
    ) -> Bool {
        guard let existing else { return true }
        if existing.runID > incoming.runID { return false }
        if existing.runID == incoming.runID {
            if incoming.timestampMs < existing.timestampMs { return false }
            if existing.isTerminalOutcome,
               !incoming.isTerminalOutcome,
               incoming.timestampMs <= existing.timestampMs {
                return false
            }
        }
        return true
    }

    @discardableResult
    private func applyRunStartResult(_ result: TestRunStartResult) -> Bool {
        if let ambiguity = result.ambiguity {
            pendingAmbiguity = ambiguity
            return false
        }
        if let snapshot = result.snapshot {
            applyRunSnapshot(snapshot)
        } else if result.started {
            let fallback = TestRunSnapshot(
                workspacePath: workspacePath,
                runID: result.runID,
                state: .running,
                groupKind: .explicitList,
                scopeLabel: "",
                results: [],
                startedAtMs: 0,
                finishedAtMs: nil,
                durationMs: 0,
                message: nil
            )
            applyRunSnapshot(fallback)
        }
        if result.started {
            statusNotice = nil
        } else if let reason = result.rejectionReason {
            statusNotice = reason
        }
        return result.started
    }

    // MARK: - Scope helpers

    private func selectedTargetDescriptor() -> DotnetTargetDescriptor? {
        guard let selectedTargetID else { return nil }
        return availableTargets.first { $0.id == selectedTargetID }
    }

    private func selectedTargetScope() -> (projectPath: String?, framework: String?) {
        guard let selectedTargetID else { return (nil, nil) }
        if let descriptor = selectedTargetDescriptor() {
            return (descriptor.path, descriptor.framework)
        }
        if selectedTargetID.contains("/") || selectedTargetID.hasSuffix(".csproj") {
            return (selectedTargetID, nil)
        }
        return (nil, nil)
    }

    private func searchTokens() -> [String] {
        searchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    private func resultMatchesScope(
        _ result: TestCaseResult,
        scope: (projectPath: String?, framework: String?),
        tokens: [String]
    ) -> Bool {
        if let projectPath = scope.projectPath,
           !DiagnosticTargetIdentity.pathsMatch(result.projectPath, projectPath) {
            return false
        }
        if let framework = scope.framework, !framework.isEmpty,
           result.framework != framework {
            return false
        }
        guard !tokens.isEmpty else { return true }
        let searchable = [
            result.displayName,
            result.methodName,
            result.className,
            result.projectName,
            result.framework,
            result.runner.displayName,
            result.fullyQualifiedName,
        ].joined(separator: " ").lowercased()
        return tokens.allSatisfy { searchable.contains($0) }
    }

    // MARK: - Notifications

    private func invalidateTree() {
        cachedTree = nil
    }

    private func notifyStateChange() {
        invalidateTree()
        stateRevision &+= 1
        onStateChange?()
    }
}
