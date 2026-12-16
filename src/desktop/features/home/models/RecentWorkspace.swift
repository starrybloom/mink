import Foundation

/// A workspace that appears in the Home screen's recent projects list.
public struct RecentWorkspace: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case solution
        case project
        case folder

        public var displayName: String {
            switch self {
            case .solution:
                return "Solution"
            case .project:
                return "Project"
            case .folder:
                return "Folder"
            }
        }

        /// The lowercased file extension expected for workspace kinds that map
        /// to a single file type.
        public var fileExtension: String? {
            switch self {
            case .solution:
                return "sln"
            case .project:
                return "csproj"
            case .folder:
                return nil
            }
        }

        public init?(fileExtension: String) {
            switch fileExtension.lowercased() {
            case "sln":
                self = .solution
            case "csproj":
                self = .project
            default:
                return nil
            }
        }
    }

    /// Optional per-row icon accent override used by design states where a
    /// restored project keeps the solution accent while displaying its kind icon.
    public enum IconTint: String, Hashable, Sendable {
        case solution
        case project
        case folder
    }

    public enum Availability: Hashable, Sendable {
        case available
        case missing(reason: String)
        case volumeOffline(reason: String)
        case permissionDenied(reason: String)
        case wrongReplacementType(reason: String)

        public var isMissing: Bool {
            isUnavailable
        }

        public var isUnavailable: Bool {
            if case .available = self {
                return false
            }
            return true
        }

        public var badgeTitle: String {
            switch self {
            case .available:
                return ""
            case .missing:
                return "Missing"
            case .volumeOffline:
                return "Drive offline"
            case .permissionDenied:
                return "No access"
            case .wrongReplacementType:
                return "Wrong type"
            }
        }

        public var availabilityBadgeTitle: String {
            badgeTitle
        }

        public var reason: String? {
            switch self {
            case .available:
                return nil
            case let .missing(reason),
                 let .volumeOffline(reason),
                 let .permissionDenied(reason),
                 let .wrongReplacementType(reason):
                return reason
            }
        }
    }

    public static let defaultMissingReason = "The file may have moved or been renamed."

    public let id: UUID
    public var name: String
    public var displayPath: String
    public var fullPath: String
    public let kind: Kind
    public var lastOpenedLabel: String
    public var isPinned: Bool
    public var availability: Availability
    public var iconTint: IconTint?

    public init(
        id: UUID = UUID(),
        name: String,
        displayPath: String,
        fullPath: String,
        kind: Kind,
        lastOpenedLabel: String,
        isPinned: Bool = false,
        availability: Availability = .available,
        iconTint: IconTint? = nil
    ) {
        self.id = id
        self.name = name
        self.displayPath = displayPath
        self.fullPath = fullPath
        self.kind = kind
        self.lastOpenedLabel = lastOpenedLabel
        self.isPinned = isPinned
        self.availability = availability
        self.iconTint = iconTint
    }

    public var isMissing: Bool {
        availability.isMissing
    }

    public var isUnavailable: Bool {
        availability.isUnavailable
    }

    public var availabilityBadgeTitle: String {
        availability.badgeTitle
    }

    /// The explanatory message shown when the workspace cannot be found.
    public var missingReason: String {
        availability.reason ?? ""
    }

    /// Distinct accessibility label including name, kind, full distinguishing
    /// path, pin state, and availability status.
    public var accessibilityLabel: String {
        var parts: [String] = [name, kind.displayName, fullPath]
        if isPinned {
            parts.append("Pinned")
        }
        if availability.isUnavailable {
            parts.append(availabilityBadgeTitle)
        } else {
            parts.append(lastOpenedLabel)
        }
        return parts.joined(separator: ", ")
    }

    /// Matches a search query against the workspace name and path segments,
    /// case-insensitively. Multiple whitespace-separated tokens must all match.
    public func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let tokens = trimmed
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let nameLower = name.lowercased()
        let fullPathLower = fullPath.lowercased()
        let displayPathLower = displayPath.lowercased()
        let combinedPath = fullPathLower + " " + displayPathLower
        let pathSegments = combinedPath
            .split(whereSeparator: { $0 == "/" || $0.isWhitespace })
            .map(String.init)

        return tokens.allSatisfy { token in
            if token.contains("/") {
                let needle = token.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return !needle.isEmpty
                    && (combinedPath.contains(needle) || nameLower.contains(needle))
            }
            if nameLower.contains(token) {
                return true
            }
            if pathSegments.contains(where: { $0.contains(token) }) {
                return true
            }
            return combinedPath.contains(token)
        }
    }

    /// The reference dataset exported from the Pencil Home designs. Intended
    /// for tests, previews, and explicit demo mode only — production recents
    /// start empty.
    public static let sampleHarborSet: [RecentWorkspace] = [
        RecentWorkspace(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000001")!,
            name: "Harbor.sln",
            displayPath: "~/Developer/Harbor",
            fullPath: "~/Developer/Harbor/Harbor.sln",
            kind: .solution,
            lastOpenedLabel: "2 min ago",
            isPinned: true,
            availability: .available
        ),
        RecentWorkspace(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000002")!,
            name: "Mink.sln",
            displayPath: "~/Developer/oss/mink-native",
            fullPath: "~/Developer/oss/mink-native/Mink.sln",
            kind: .solution,
            lastOpenedLabel: "Yesterday",
            isPinned: true,
            availability: .available
        ),
        RecentWorkspace(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000003")!,
            name: "Atlas.Api.csproj",
            displayPath: "~/Developer/Atlas/src/Atlas.Api",
            fullPath: "~/Developer/Atlas/src/Atlas.Api/Atlas.Api.csproj",
            kind: .project,
            lastOpenedLabel: "Yesterday",
            isPinned: false,
            availability: .available
        ),
        RecentWorkspace(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000004")!,
            name: "Ledger.sln",
            displayPath: "~/Work/Finance/Ledger",
            fullPath: "~/Work/Finance/Ledger/Ledger.sln",
            kind: .solution,
            lastOpenedLabel: "Monday",
            isPinned: false,
            availability: .available
        ),
        RecentWorkspace(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000005")!,
            name: "Northwind.Tests.csproj",
            displayPath: "~/Developer/Northwind/tests",
            fullPath: "~/Developer/Northwind/tests/Northwind.Tests.csproj",
            kind: .project,
            lastOpenedLabel: "Jun 12",
            isPinned: false,
            availability: .available
        ),
        RecentWorkspace(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000006")!,
            name: "Meridian.sln",
            displayPath: "~/Work/Meridian",
            fullPath: "~/Work/Meridian/Meridian.sln",
            kind: .solution,
            lastOpenedLabel: "Jun 10",
            isPinned: false,
            availability: .available
        ),
    ]
}
