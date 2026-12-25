import Foundation

// Swift value models for NuGet package sources, references, browse, install,
// update, and remove surfaces (#100–#106). These types never import the
// generated UniFFI module; Wave 3 bridges them through `NuGetBackend`.

// MARK: - Credential sanitization

public enum NuGetSanitizer {
    private static let secretQueryKeys: Set<String> = [
        "api_key", "apikey", "token", "access_token", "sig", "signature",
        "password", "pwd", "key",
    ]

    /// Removes userinfo credentials and redacts secret query parameters from a
    /// displayed package source address.
    public static func sanitizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeRange = trimmed.range(of: "://") else {
            return sanitizeQuerySecrets(trimmed)
        }
        let scheme = trimmed[..<schemeRange.lowerBound]
        let rest = trimmed[schemeRange.upperBound...]
        let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
        var authority = String(rest[..<authorityEnd])
        if let at = authority.lastIndex(of: "@") {
            authority = String(authority[authority.index(after: at)...])
        }
        let suffix = String(rest[authorityEnd...])
        return "\(scheme)://\(authority)\(sanitizeQuerySecrets(suffix))"
    }

    /// Sanitizes any URLs embedded in backend error/detail text so credentials
    /// never leak into the UI or logs.
    public static func sanitizeMessage(_ raw: String) -> String {
        guard raw.contains("://") else { return raw }
        var result = raw
        var searchStart = result.startIndex
        while let range = result.range(of: "://", range: searchStart..<result.endIndex) {
            var start = range.lowerBound
            while start > result.startIndex {
                let previous = result.index(before: start)
                let character = result[previous]
                if character.isLetter || character.isNumber || character == "+" || character == "-" || character == "." {
                    start = previous
                } else {
                    break
                }
            }
            var end = range.upperBound
            while end < result.endIndex {
                let character = result[end]
                if character.isWhitespace
                    || character == ")"
                    || character == "]"
                    || character == "}"
                    || character == "\""
                    || character == "'"
                    || character == "<"
                    || character == ">"
                    || character == "," {
                    break
                }
                end = result.index(after: end)
            }
            let rawURL = String(result[start..<end])
            let sanitized = sanitizeURL(rawURL)
            if sanitized != rawURL {
                result.replaceSubrange(start..<end, with: sanitized)
                searchStart = result.index(start, offsetBy: sanitized.count)
            } else {
                searchStart = end
            }
        }
        return result
    }

    private static func sanitizeQuerySecrets(_ text: String) -> String {
        guard let queryStart = text.firstIndex(of: "?") else { return text }
        let prefix = text[..<queryStart]
        var queryAndFragment = String(text[text.index(after: queryStart)...])
        var fragment = ""
        if let hashIndex = queryAndFragment.firstIndex(of: "#") {
            fragment = String(queryAndFragment[hashIndex...])
            queryAndFragment = String(queryAndFragment[..<hashIndex])
        }
        let parts = queryAndFragment.split(separator: "&", omittingEmptySubsequences: false).map { part -> String in
            let component = String(part)
            guard let equals = component.firstIndex(of: "=") else { return component }
            let key = String(component[..<equals])
            return secretQueryKeys.contains(key.lowercased()) ? "\(key)=[redacted]" : component
        }
        return "\(prefix)?\(parts.joined(separator: "&"))\(fragment)"
    }
}

// MARK: - Navigation & sidebar

public enum NuGetSection: String, CaseIterable, Sendable, Equatable {
    case browse
    case installed
    case updates
    case consolidate
    case sources
}

public struct NuGetProjectItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String
    public let frameworks: [String]

    public init(
        id: String? = nil,
        name: String,
        path: String,
        frameworks: [String] = []
    ) {
        self.id = id ?? path
        self.name = name
        self.path = path
        self.frameworks = frameworks
    }
}

// MARK: - #100 Offline package sources

public enum NuGetSourceScope: String, Sendable, Equatable, CaseIterable {
    case user
    case workspace
}

public enum NuGetSourceStatus: String, Sendable, Equatable, CaseIterable {
    case enabled
    case disabled
    case cleared
    case overridden

    public var isEnabled: Bool { self == .enabled }
}

public struct NuGetPackageSource: Identifiable, Sendable, Equatable {
    public let id: String
    public let key: String
    public let displayURL: String
    public let isLocal: Bool
    public let priority: Int?
    public let status: NuGetSourceStatus
    public let scope: NuGetSourceScope
    public let configFileLabel: String
    public let configFilePath: String
    public let line: Int?
    public let hasCredentials: Bool
    public let statusDetail: String

    public init(
        id: String? = nil,
        key: String,
        displayURL: String,
        isLocal: Bool = false,
        priority: Int? = nil,
        status: NuGetSourceStatus = .enabled,
        scope: NuGetSourceScope = .user,
        configFileLabel: String = "",
        configFilePath: String = "",
        line: Int? = nil,
        hasCredentials: Bool = false,
        statusDetail: String = ""
    ) {
        self.id = id ?? "\(scope.rawValue)::\(key)::\(line.map(String.init) ?? "0")"
        self.key = key
        self.displayURL = NuGetSanitizer.sanitizeURL(displayURL)
        self.isLocal = isLocal
        self.priority = priority
        self.status = status
        self.scope = scope
        self.configFileLabel = configFileLabel
        self.configFilePath = configFilePath
        self.line = line
        self.hasCredentials = hasCredentials
        self.statusDetail = NuGetSanitizer.sanitizeMessage(statusDetail)
    }
}

public struct NuGetMalformedSource: Identifiable, Sendable, Equatable {
    public let id: String
    public let entryName: String
    public let reason: String
    public let sanitizedAddress: String?
    public let configFileLabel: String
    public let configFilePath: String
    public let line: Int?

    public init(
        id: String? = nil,
        entryName: String,
        reason: String,
        sanitizedAddress: String? = nil,
        configFileLabel: String = "",
        configFilePath: String = "",
        line: Int? = nil
    ) {
        self.id = id ?? "\(configFilePath)::\(line.map(String.init) ?? "0")::\(entryName)"
        self.entryName = entryName
        self.reason = NuGetSanitizer.sanitizeMessage(reason)
        self.sanitizedAddress = sanitizedAddress.map(NuGetSanitizer.sanitizeURL)
        self.configFileLabel = configFileLabel
        self.configFilePath = configFilePath
        self.line = line
    }
}

public struct NuGetConfigFileRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String
    public let displayName: String
    public let scope: NuGetSourceScope
    public let summary: String

    public init(
        id: String? = nil,
        path: String,
        displayName: String,
        scope: NuGetSourceScope,
        summary: String
    ) {
        self.id = id ?? path
        self.path = path
        self.displayName = displayName
        self.scope = scope
        self.summary = summary
    }
}

public struct NuGetSourcesReport: Sendable, Equatable {
    public let workspacePath: String
    public let sources: [NuGetPackageSource]
    public let malformedEntries: [NuGetMalformedSource]
    public let configFiles: [NuGetConfigFileRecord]

    public init(
        workspacePath: String = "",
        sources: [NuGetPackageSource] = [],
        malformedEntries: [NuGetMalformedSource] = [],
        configFiles: [NuGetConfigFileRecord] = []
    ) {
        self.workspacePath = workspacePath
        self.sources = sources
        self.malformedEntries = malformedEntries
        self.configFiles = configFiles
    }
}

// MARK: - Package details metadata

public struct NuGetPackageDependency: Sendable, Equatable, Hashable {
    public let packageID: String
    public let versionRange: String

    public init(packageID: String, versionRange: String = "") {
        self.packageID = packageID
        self.versionRange = versionRange
    }
}

public struct NuGetDependencyGroup: Sendable, Equatable {
    public let targetFramework: String
    public let dependencies: [NuGetPackageDependency]

    public init(targetFramework: String = "", dependencies: [NuGetPackageDependency] = []) {
        self.targetFramework = targetFramework
        self.dependencies = dependencies
    }
}

public struct NuGetPackageMetadata: Sendable, Equatable {
    public let authors: String?
    public let owners: String?
    public let description: String?
    public let licenseExpression: String?
    public let licenseURL: String?
    public let projectURL: String?
    public let repositoryURL: String?
    public let tags: [String]
    public let published: String?
    public let iconPath: String?
    public let readmeContent: String?
    public let dependencyGroups: [NuGetDependencyGroup]

    public init(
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
    ) {
        self.authors = authors
        self.owners = owners
        self.description = description
        self.licenseExpression = licenseExpression
        self.licenseURL = licenseURL.map(NuGetSanitizer.sanitizeURL)
        self.projectURL = projectURL.map(NuGetSanitizer.sanitizeURL)
        self.repositoryURL = repositoryURL.map(NuGetSanitizer.sanitizeURL)
        self.tags = tags
        self.published = published
        self.iconPath = iconPath
        self.readmeContent = readmeContent
        self.dependencyGroups = dependencyGroups
    }
}

// MARK: - #101 & #106 Offline project references and transitive dependencies

public enum NuGetVersionProvenance: String, Sendable, Equatable {
    case inline
    case centralInherited
    case centralOverride
    case conditional
    case unresolved
}

public struct NuGetDirectPackageReference: Identifiable, Sendable, Equatable {
    public let id: String
    public let packageID: String
    public let authors: String?
    public let declaredVersion: String?
    public let resolvedVersion: String?
    public let provenance: NuGetVersionProvenance
    public let provenanceDetail: String
    public let declaredFilePath: String
    public let declaredFileName: String
    public let declaredLine: Int?
    public let condition: String?
    public let isConditionActive: Bool?
    public let isCentrallyManaged: Bool
    public let sharedProjectNames: [String]
    public let isEditableDirect: Bool
    public let metadata: NuGetPackageMetadata?

    public init(
        id: String,
        packageID: String,
        authors: String? = nil,
        declaredVersion: String? = nil,
        resolvedVersion: String? = nil,
        provenance: NuGetVersionProvenance = .inline,
        provenanceDetail: String = "",
        declaredFilePath: String = "",
        declaredFileName: String = "",
        declaredLine: Int? = nil,
        condition: String? = nil,
        isConditionActive: Bool? = nil,
        isCentrallyManaged: Bool = false,
        sharedProjectNames: [String] = [],
        isEditableDirect: Bool = true,
        metadata: NuGetPackageMetadata? = nil
    ) {
        self.id = id
        self.packageID = packageID
        self.authors = authors ?? metadata?.authors
        self.declaredVersion = declaredVersion
        self.resolvedVersion = resolvedVersion
        self.provenance = provenance
        self.provenanceDetail = provenanceDetail
        self.declaredFilePath = declaredFilePath
        self.declaredFileName = declaredFileName
        self.declaredLine = declaredLine
        self.condition = condition
        self.isConditionActive = isConditionActive
        self.isCentrallyManaged = isCentrallyManaged
        self.sharedProjectNames = sharedProjectNames
        self.isEditableDirect = isEditableDirect
        self.metadata = metadata
    }
}

public struct NuGetTransitiveDependency: Identifiable, Sendable, Equatable {
    public let id: String
    public let packageID: String
    public let authors: String?
    public let resolvedVersion: String
    public let requiredBy: String
    public let requiredByDetail: String
    public let resolutionChain: [String]
    public let metadata: NuGetPackageMetadata?

    public init(
        id: String,
        packageID: String,
        authors: String? = nil,
        resolvedVersion: String,
        requiredBy: String,
        requiredByDetail: String = "",
        resolutionChain: [String] = [],
        metadata: NuGetPackageMetadata? = nil
    ) {
        self.id = id
        self.packageID = packageID
        self.authors = authors ?? metadata?.authors
        self.resolvedVersion = resolvedVersion
        self.requiredBy = requiredBy
        self.requiredByDetail = requiredByDetail
        self.resolutionChain = resolutionChain
        self.metadata = metadata
    }
}

public struct NuGetInstalledProjectEntry: Identifiable, Sendable, Equatable {
    public let project: NuGetProjectItem
    public let reference: NuGetDirectPackageReference

    public var id: String { project.path }

    public init(project: NuGetProjectItem, reference: NuGetDirectPackageReference) {
        self.project = project
        self.reference = reference
    }
}

public struct NuGetInstalledPackageGroup: Identifiable, Sendable, Equatable {
    public let packageID: String
    public let authors: String?
    public let entries: [NuGetInstalledProjectEntry]

    public var id: String { packageID.lowercased() }

    public var distinctVersions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries {
            let version = entry.reference.resolvedVersion ?? entry.reference.declaredVersion ?? "Unresolved"
            if seen.insert(version).inserted {
                result.append(version)
            }
        }
        return result
    }

    public var hasMultipleVersions: Bool { distinctVersions.count > 1 }

    public var summaryVersion: String {
        if distinctVersions.count == 1 {
            return distinctVersions[0]
        }
        return "Multiple versions"
    }

    public init(
        packageID: String,
        authors: String?,
        entries: [NuGetInstalledProjectEntry]
    ) {
        self.packageID = packageID
        self.authors = authors
        self.entries = entries
    }
}

public struct NuGetProjectReferencesReport: Sendable, Equatable {
    public let projectPath: String
    public let projectName: String
    public let targetFrameworks: [String]
    public let managesVersionsCentrally: Bool
    public let centralPackagesFile: String?
    public let directReferences: [NuGetDirectPackageReference]
    public let transitiveDependencies: [NuGetTransitiveDependency]
    public let error: String?

    public init(
        projectPath: String,
        projectName: String,
        targetFrameworks: [String] = [],
        managesVersionsCentrally: Bool = false,
        centralPackagesFile: String? = nil,
        directReferences: [NuGetDirectPackageReference] = [],
        transitiveDependencies: [NuGetTransitiveDependency] = [],
        error: String? = nil
    ) {
        self.projectPath = projectPath
        self.projectName = projectName
        self.targetFrameworks = targetFrameworks
        self.managesVersionsCentrally = managesVersionsCentrally
        self.centralPackagesFile = centralPackagesFile
        self.directReferences = directReferences
        self.transitiveDependencies = transitiveDependencies
        self.error = error
    }
}

// MARK: - #102 Browse

public struct NuGetSearchPackage: Identifiable, Sendable, Equatable {
    public let id: String
    public let packageID: String
    public let authors: String
    public let description: String
    public let latestVersion: String
    public let availableVersions: [String]
    public let sourceKey: String
    public let projectURL: String?
    public let licenseExpression: String?
    public let repositoryURL: String?
    public let totalDownloads: UInt64?
    public let owners: String
    public let iconURL: String?
    public let licenseURL: String?
    public let tags: [String]
    public let verified: Bool

    public init(
        id: String? = nil,
        packageID: String,
        authors: String = "",
        description: String = "",
        latestVersion: String = "",
        availableVersions: [String] = [],
        sourceKey: String,
        projectURL: String? = nil,
        licenseExpression: String? = nil,
        repositoryURL: String? = nil,
        totalDownloads: UInt64? = nil,
        owners: String = "",
        iconURL: String? = nil,
        licenseURL: String? = nil,
        tags: [String] = [],
        verified: Bool = false
    ) {
        self.id = id ?? "\(sourceKey)::\(packageID)"
        self.packageID = packageID
        self.authors = authors
        self.description = description
        self.latestVersion = latestVersion
        self.availableVersions = availableVersions
        self.sourceKey = sourceKey
        self.projectURL = projectURL.map(NuGetSanitizer.sanitizeURL)
        self.licenseExpression = licenseExpression
        self.repositoryURL = repositoryURL.map(NuGetSanitizer.sanitizeURL)
        self.totalDownloads = totalDownloads
        self.owners = owners
        self.iconURL = iconURL.map(NuGetSanitizer.sanitizeURL)
        self.licenseURL = licenseURL.map(NuGetSanitizer.sanitizeURL)
        self.tags = tags
        self.verified = verified
    }
}

public enum NuGetBrowseState: Sendable, Equatable {
    case idle
    case searching(requestID: UInt64, sourceKey: String, query: String)
    case results(sourceKey: String, query: String, packages: [NuGetSearchPackage], totalHits: UInt64)
    case empty(sourceKey: String, query: String)
    case authFailed(sourceKey: String, query: String, sanitizedURL: String, message: String)
    case cancelled(sourceKey: String, query: String)
    case sourceUnavailable(sourceKey: String, reason: String)
    case error(sourceKey: String, query: String, message: String)
}

// MARK: - Operation progress & requests

public enum NuGetOperationStepStatus: String, Sendable, Equatable {
    case pending
    case inProgress
    case done
    case failed
}

public struct NuGetInstallConfirmation: Sendable, Equatable {
    public let packageID: String
    public let version: String
    public let sourceKey: String
    public let destinationProjectPath: String
    public let destinationProjectName: String
    public let destinationProjectFileName: String
    public let isCentrallyManaged: Bool

    public init(
        packageID: String,
        version: String,
        sourceKey: String,
        destinationProjectPath: String,
        destinationProjectName: String,
        destinationProjectFileName: String,
        isCentrallyManaged: Bool
    ) {
        self.packageID = packageID
        self.version = version
        self.sourceKey = sourceKey
        self.destinationProjectPath = destinationProjectPath
        self.destinationProjectName = destinationProjectName
        self.destinationProjectFileName = destinationProjectFileName
        self.isCentrallyManaged = isCentrallyManaged
    }
}

public struct NuGetInstallProgress: Sendable, Equatable {
    public let operationID: UInt64
    public let packageID: String
    public let version: String
    public let sourceKey: String
    public let destinationProjectPath: String
    public let destinationProjectName: String
    public var readStep: NuGetOperationStepStatus
    public var writeStep: NuGetOperationStepStatus
    public var restoreStep: NuGetOperationStepStatus

    public init(
        operationID: UInt64,
        packageID: String,
        version: String,
        sourceKey: String,
        destinationProjectPath: String,
        destinationProjectName: String,
        readStep: NuGetOperationStepStatus = .pending,
        writeStep: NuGetOperationStepStatus = .pending,
        restoreStep: NuGetOperationStepStatus = .pending
    ) {
        self.operationID = operationID
        self.packageID = packageID
        self.version = version
        self.sourceKey = sourceKey
        self.destinationProjectPath = destinationProjectPath
        self.destinationProjectName = destinationProjectName
        self.readStep = readStep
        self.writeStep = writeStep
        self.restoreStep = restoreStep
    }
}

public struct NuGetInstallFailure: Sendable, Equatable {
    public let packageID: String
    public let version: String
    public let sourceKey: String
    public let destinationProjectPath: String
    public let destinationProjectName: String
    public let summary: String
    public let detail: String
    public let fileWasWritten: Bool
    public let priorVerifiedVersion: String?

    public init(
        packageID: String,
        version: String,
        sourceKey: String,
        destinationProjectPath: String,
        destinationProjectName: String,
        summary: String,
        detail: String,
        fileWasWritten: Bool,
        priorVerifiedVersion: String?
    ) {
        self.packageID = packageID
        self.version = version
        self.sourceKey = sourceKey
        self.destinationProjectPath = destinationProjectPath
        self.destinationProjectName = destinationProjectName
        self.summary = NuGetSanitizer.sanitizeMessage(summary)
        self.detail = NuGetSanitizer.sanitizeMessage(detail)
        self.fileWasWritten = fileWasWritten
        self.priorVerifiedVersion = priorVerifiedVersion
    }
}

public struct NuGetInstallRequest: Sendable, Equatable {
    public let packageID: String
    public let version: String
    public let sourceKey: String
    public let destinationProjectPath: String
    public let destinationProjectName: String
    public let destinationProjectFileName: String
    public let isCentrallyManaged: Bool

    public init(
        packageID: String,
        version: String,
        sourceKey: String,
        destinationProjectPath: String,
        destinationProjectName: String,
        destinationProjectFileName: String,
        isCentrallyManaged: Bool
    ) {
        self.packageID = packageID
        self.version = version
        self.sourceKey = sourceKey
        self.destinationProjectPath = destinationProjectPath
        self.destinationProjectName = destinationProjectName
        self.destinationProjectFileName = destinationProjectFileName
        self.isCentrallyManaged = isCentrallyManaged
    }
}

public struct NuGetUpdateProgress: Sendable, Equatable {
    public let operationID: UInt64
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let currentVersion: String
    public let targetVersion: String
    public let sourceKey: String
    public let declarationFileName: String
    public let affectedProjectPaths: [String]
    public let batchItems: [NuGetUpdatePreview]
    public var readStep: NuGetOperationStepStatus
    public var writeStep: NuGetOperationStepStatus
    public var restoreStep: NuGetOperationStepStatus

    public init(
        operationID: UInt64,
        packageID: String,
        projectPath: String,
        projectName: String,
        currentVersion: String,
        targetVersion: String,
        sourceKey: String,
        declarationFileName: String,
        affectedProjectPaths: [String] = [],
        batchItems: [NuGetUpdatePreview] = [],
        readStep: NuGetOperationStepStatus = .pending,
        writeStep: NuGetOperationStepStatus = .pending,
        restoreStep: NuGetOperationStepStatus = .pending
    ) {
        self.operationID = operationID
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.currentVersion = currentVersion
        self.targetVersion = targetVersion
        self.sourceKey = sourceKey
        self.declarationFileName = declarationFileName
        self.affectedProjectPaths = affectedProjectPaths
        self.batchItems = batchItems
        self.readStep = readStep
        self.writeStep = writeStep
        self.restoreStep = restoreStep
    }
}

public struct NuGetRemoveProgress: Sendable, Equatable {
    public let operationID: UInt64
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let declarationFileName: String
    public var readStep: NuGetOperationStepStatus
    public var writeStep: NuGetOperationStepStatus
    public var restoreStep: NuGetOperationStepStatus

    public init(
        operationID: UInt64,
        packageID: String,
        projectPath: String,
        projectName: String,
        declarationFileName: String,
        readStep: NuGetOperationStepStatus = .pending,
        writeStep: NuGetOperationStepStatus = .pending,
        restoreStep: NuGetOperationStepStatus = .pending
    ) {
        self.operationID = operationID
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.declarationFileName = declarationFileName
        self.readStep = readStep
        self.writeStep = writeStep
        self.restoreStep = restoreStep
    }
}

// MARK: - #104 Update check

public enum NuGetUpdateStatus: String, Sendable, Equatable {
    case updateAvailable
    case upToDate
    case unknown
}

public struct NuGetPackageUpdateItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let packageID: String
    public let authors: String?
    public let projectPath: String
    public let projectName: String
    public let installedVersion: String?
    public let latestVersion: String?
    public let status: NuGetUpdateStatus
    public let statusDetail: String
    public let sourceKey: String?
    public let isPrerelease: Bool

    public init(
        id: String? = nil,
        packageID: String,
        authors: String? = nil,
        projectPath: String,
        projectName: String,
        installedVersion: String? = nil,
        latestVersion: String? = nil,
        status: NuGetUpdateStatus,
        statusDetail: String = "",
        sourceKey: String? = nil,
        isPrerelease: Bool = false
    ) {
        self.id = id ?? "\(projectPath)::\(packageID)"
        self.packageID = packageID
        self.authors = authors
        self.projectPath = projectPath
        self.projectName = projectName
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.status = status
        self.statusDetail = statusDetail
        self.sourceKey = sourceKey
        self.isPrerelease = isPrerelease
    }
}

public struct NuGetFeedCheckFailure: Identifiable, Sendable, Equatable {
    public let id: String
    public let sourceKey: String
    public let sanitizedURL: String
    public let message: String

    public init(
        id: String? = nil,
        sourceKey: String,
        sanitizedURL: String,
        message: String
    ) {
        self.id = id ?? sourceKey
        self.sourceKey = sourceKey
        self.sanitizedURL = NuGetSanitizer.sanitizeURL(sanitizedURL)
        self.message = NuGetSanitizer.sanitizeMessage(message)
    }
}

public struct NuGetUpdateCheckReport: Sendable, Equatable {
    public let projectPath: String
    public let includePrerelease: Bool
    public let checkedFeedCount: Int
    public let confirmedFeedNames: [String]
    public let items: [NuGetPackageUpdateItem]
    public let failedFeeds: [NuGetFeedCheckFailure]
    public let checkedAt: Date

    public init(
        projectPath: String,
        includePrerelease: Bool = false,
        checkedFeedCount: Int = 0,
        confirmedFeedNames: [String] = [],
        items: [NuGetPackageUpdateItem] = [],
        failedFeeds: [NuGetFeedCheckFailure] = [],
        checkedAt: Date = Date()
    ) {
        self.projectPath = projectPath
        self.includePrerelease = includePrerelease
        self.checkedFeedCount = checkedFeedCount
        self.confirmedFeedNames = confirmedFeedNames
        self.items = items
        self.failedFeeds = failedFeeds
        self.checkedAt = checkedAt
    }

    public var updateAvailableItems: [NuGetPackageUpdateItem] {
        items.filter { $0.status == .updateAvailable }
    }

    public var upToDateItems: [NuGetPackageUpdateItem] {
        items.filter { $0.status == .upToDate }
    }

    public var unknownItems: [NuGetPackageUpdateItem] {
        items.filter { $0.status == .unknown }
    }

    public var isIncomplete: Bool {
        !failedFeeds.isEmpty
    }
}

// MARK: - #105 Update one package reference

public struct NuGetUpdatePreview: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let currentVersion: String
    public let targetVersion: String
    public let sourceKey: String
    public let declarationFilePath: String
    public let declarationFileName: String
    public let declarationLine: Int?
    public let isSharedCentral: Bool
    public let affectedProjectNames: [String]

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        currentVersion: String,
        targetVersion: String,
        sourceKey: String,
        declarationFilePath: String,
        declarationFileName: String,
        declarationLine: Int?,
        isSharedCentral: Bool,
        affectedProjectNames: [String]
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.currentVersion = currentVersion
        self.targetVersion = targetVersion
        self.sourceKey = sourceKey
        self.declarationFilePath = declarationFilePath
        self.declarationFileName = declarationFileName
        self.declarationLine = declarationLine
        self.isSharedCentral = isSharedCentral
        self.affectedProjectNames = affectedProjectNames
    }
}

public struct NuGetBatchUpdatePreview: Sendable, Equatable {
    public let items: [NuGetUpdatePreview]
    public let affectedProjectPaths: [String]
    public let affectedProjectNames: [String]
    public let hasSharedCentralEdits: Bool
    public let declarationFileNames: [String]

    public init(
        items: [NuGetUpdatePreview],
        affectedProjectPaths: [String],
        affectedProjectNames: [String],
        hasSharedCentralEdits: Bool,
        declarationFileNames: [String]
    ) {
        self.items = items
        self.affectedProjectPaths = affectedProjectPaths
        self.affectedProjectNames = affectedProjectNames
        self.hasSharedCentralEdits = hasSharedCentralEdits
        self.declarationFileNames = declarationFileNames
    }

    public init(items: [NuGetUpdatePreview]) {
        var paths: [String] = []
        var names: [String] = []
        var files: [String] = []
        func appendUnique(_ value: String, to array: inout [String]) {
            guard !value.isEmpty else { return }
            if !array.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                array.append(value)
            }
        }
        for item in items {
            appendUnique(item.projectPath, to: &paths)
            appendUnique(item.projectName, to: &names)
            for name in item.affectedProjectNames {
                appendUnique(name, to: &names)
            }
            appendUnique(item.declarationFileName, to: &files)
        }
        self.init(
            items: items,
            affectedProjectPaths: paths,
            affectedProjectNames: names,
            hasSharedCentralEdits: items.contains(where: \.isSharedCentral),
            declarationFileNames: files
        )
    }
}

public struct NuGetUpdateRequest: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let currentVersion: String
    public let targetVersion: String
    public let sourceKey: String
    public let declarationFilePath: String
    public let declarationFileName: String
    public let declarationLine: Int?
    public let isSharedCentral: Bool
    public let affectedProjectNames: [String]

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        currentVersion: String,
        targetVersion: String,
        sourceKey: String,
        declarationFilePath: String,
        declarationFileName: String,
        declarationLine: Int?,
        isSharedCentral: Bool,
        affectedProjectNames: [String]
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.currentVersion = currentVersion
        self.targetVersion = targetVersion
        self.sourceKey = sourceKey
        self.declarationFilePath = declarationFilePath
        self.declarationFileName = declarationFileName
        self.declarationLine = declarationLine
        self.isSharedCentral = isSharedCentral
        self.affectedProjectNames = affectedProjectNames
    }
}

public struct NuGetUpdateFailure: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let currentVersion: String
    public let targetVersion: String
    public let fileModified: Bool
    public let summary: String
    public let detail: String
    public let declarationFileName: String
    public let affectedProjectPaths: [String]
    public let batchItems: [NuGetUpdatePreview]

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        currentVersion: String,
        targetVersion: String,
        fileModified: Bool,
        summary: String,
        detail: String,
        declarationFileName: String,
        affectedProjectPaths: [String] = [],
        batchItems: [NuGetUpdatePreview] = []
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.currentVersion = currentVersion
        self.targetVersion = targetVersion
        self.fileModified = fileModified
        self.summary = NuGetSanitizer.sanitizeMessage(summary)
        self.detail = NuGetSanitizer.sanitizeMessage(detail)
        self.declarationFileName = declarationFileName
        self.affectedProjectPaths = affectedProjectPaths
        self.batchItems = batchItems
    }
}

// MARK: - #106 Remove a direct dependency

public struct NuGetRemoveConfirmation: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let declaredVersion: String?
    public let declarationFileName: String
    public let isCentrallyManaged: Bool
    public let otherProjectsUnaffected: Bool

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        declaredVersion: String?,
        declarationFileName: String,
        isCentrallyManaged: Bool,
        otherProjectsUnaffected: Bool
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.declaredVersion = declaredVersion
        self.declarationFileName = declarationFileName
        self.isCentrallyManaged = isCentrallyManaged
        self.otherProjectsUnaffected = otherProjectsUnaffected
    }
}

public struct NuGetRemoveRequest: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let declaredVersion: String?
    public let declarationFileName: String
    public let isCentrallyManaged: Bool

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        declaredVersion: String?,
        declarationFileName: String,
        isCentrallyManaged: Bool
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.declaredVersion = declaredVersion
        self.declarationFileName = declarationFileName
        self.isCentrallyManaged = isCentrallyManaged
    }
}

public struct NuGetRemoveFailure: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let summary: String
    public let detail: String
    public let fileWasWritten: Bool
    public let declarationFileName: String

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        summary: String,
        detail: String,
        fileWasWritten: Bool,
        declarationFileName: String
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.summary = NuGetSanitizer.sanitizeMessage(summary)
        self.detail = NuGetSanitizer.sanitizeMessage(detail)
        self.fileWasWritten = fileWasWritten
        self.declarationFileName = declarationFileName
    }
}

public struct NuGetPostRemovalNotice: Sendable, Equatable {
    public let packageID: String
    public let projectPath: String
    public let projectName: String
    public let declarationFileName: String
    public let remainedTransitive: Bool
    public let transitiveDependency: NuGetTransitiveDependency?

    public init(
        packageID: String,
        projectPath: String,
        projectName: String,
        declarationFileName: String,
        remainedTransitive: Bool,
        transitiveDependency: NuGetTransitiveDependency?
    ) {
        self.packageID = packageID
        self.projectPath = projectPath
        self.projectName = projectName
        self.declarationFileName = declarationFileName
        self.remainedTransitive = remainedTransitive
        self.transitiveDependency = transitiveDependency
    }
}

// MARK: - Save guard (#94)

public enum NuGetGuardedAction: String, Sendable, Equatable {
    case install
    case update
    case remove

    public var title: String {
        switch self {
        case .install: return "Install"
        case .update: return "Update"
        case .remove: return "Remove"
        }
    }
}

public enum NuGetSaveGuardState: Sendable, Equatable {
    case confirm(
        action: NuGetGuardedAction,
        affectedFiles: [BuildRunAffectedFile],
        summaryMessage: String,
        isSaving: Bool
    )
    case saveFailed(
        action: NuGetGuardedAction,
        failedFile: BuildRunAffectedFile,
        cause: String,
        savedFileNames: [String],
        remainingFiles: [BuildRunAffectedFile],
        isRetrying: Bool
    )
}

// MARK: - Trust & backend events

public enum NuGetPendingTrustAction: Sendable, Equatable {
    case search(sourceKey: String, query: String, includePrerelease: Bool)
    case checkUpdates(projectPath: String, includePrerelease: Bool)
    case recheckFailedFeed(sourceKey: String, projectPath: String, includePrerelease: Bool)
}

public enum NuGetSearchOutcome: Sendable, Equatable {
    case results(packages: [NuGetSearchPackage], totalHits: UInt64)
    case empty
    case authFailed(sanitizedURL: String, message: String)
    case cancelled
    case sourceUnavailable(reason: String)
    case failed(message: String)
}

public struct NuGetSearchUpdate: Sendable, Equatable {
    public let requestID: UInt64
    public let sourceKey: String
    public let query: String
    public let outcome: NuGetSearchOutcome

    public init(
        requestID: UInt64,
        sourceKey: String,
        query: String,
        outcome: NuGetSearchOutcome
    ) {
        self.requestID = requestID
        self.sourceKey = sourceKey
        self.query = query
        self.outcome = outcome
    }
}

public enum NuGetMutationKind: String, Sendable, Equatable {
    case install
    case update
    case remove
}

public enum NuGetMutationOutcome: Sendable, Equatable {
    case inProgress
    case succeeded
    case failed(
        summary: String,
        detail: String,
        fileWasWritten: Bool,
        priorVerifiedVersion: String?
    )
}

public struct NuGetMutationUpdate: Sendable, Equatable {
    public let operationID: UInt64
    public let kind: NuGetMutationKind
    public let projectPath: String
    public let projectName: String
    public let packageID: String
    public let version: String?
    public let sourceKey: String?
    public let readStep: NuGetOperationStepStatus
    public let writeStep: NuGetOperationStepStatus
    public let restoreStep: NuGetOperationStepStatus
    public let outcome: NuGetMutationOutcome

    public init(
        operationID: UInt64,
        kind: NuGetMutationKind,
        projectPath: String = "",
        projectName: String = "",
        packageID: String = "",
        version: String? = nil,
        sourceKey: String? = nil,
        readStep: NuGetOperationStepStatus = .pending,
        writeStep: NuGetOperationStepStatus = .pending,
        restoreStep: NuGetOperationStepStatus = .pending,
        outcome: NuGetMutationOutcome = .inProgress
    ) {
        self.operationID = operationID
        self.kind = kind
        self.projectPath = projectPath
        self.projectName = projectName
        self.packageID = packageID
        self.version = version
        self.sourceKey = sourceKey
        self.readStep = readStep
        self.writeStep = writeStep
        self.restoreStep = restoreStep
        self.outcome = outcome
    }
}

public enum NuGetBackendEvent: Sendable, Equatable {
    case searchUpdated(NuGetSearchUpdate)
    case updateCheckCompleted(requestID: UInt64, report: NuGetUpdateCheckReport)
    case updateCheckCancelled(requestID: UInt64)
    case mutationUpdated(NuGetMutationUpdate)
    case packageDetailsLoaded(
        requestID: UInt64,
        sourceKey: String,
        packageID: String,
        version: String,
        metadata: NuGetPackageMetadata?,
        error: String?
    )
}

// MARK: - Backend protocol

public protocol NuGetBackend: AnyObject, Sendable {
    func listSources() -> NuGetSourcesReport
    func inspectReferences(projectPath: String) -> NuGetProjectReferencesReport
    func previewUpdate(
        projectPath: String,
        packageID: String,
        targetVersion: String,
        sourceKey: String
    ) -> NuGetUpdatePreview?
    func startSearch(sourceKey: String, query: String, includePrerelease: Bool) -> UInt64
    func cancelSearch(requestID: UInt64)
    func startCheckUpdates(
        projectPath: String,
        includePrerelease: Bool,
        onlySourceKey: String?
    ) -> UInt64
    func cancelCheckUpdates(requestID: UInt64)
    func startInstall(request: NuGetInstallRequest) -> UInt64
    func startUpdate(request: NuGetUpdateRequest) -> UInt64
    func startBatchUpdate(requests: [NuGetUpdateRequest]) -> UInt64
    func startRemove(request: NuGetRemoveRequest) -> UInt64
    func fetchPackageDetails(sourceKey: String, packageID: String, version: String) -> UInt64
    func cancelPackageDetails(requestID: UInt64)
    func subscribeEvents(_ handler: @escaping @Sendable (NuGetBackendEvent) -> Void) -> AnyObject
    func unsubscribeEvents(_ token: AnyObject)
}

public extension NuGetBackend {
    func fetchPackageDetails(sourceKey: String, packageID: String, version: String) -> UInt64 { 0 }
    func cancelPackageDetails(requestID: UInt64) {}
    func startBatchUpdate(requests: [NuGetUpdateRequest]) -> UInt64 {
        guard requests.count == 1 else { return 0 }
        return startUpdate(request: requests[0])
    }
}
