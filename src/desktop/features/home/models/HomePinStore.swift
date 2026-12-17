import Foundation

/// Persistence boundary for Home workspace pins keyed by full workspace path.
public protocol HomePinStore: Sendable {
    var savedPinnedPaths: Set<String>? { get }
    func savePinnedPaths(_ paths: Set<String>)
}

public extension HomePinStore {
    func loadPinnedPaths() -> Set<String> { savedPinnedPaths ?? [] }
}

/// UserDefaults-backed pin store suitable for the running app.
public final class UserDefaultsHomePinStore: HomePinStore, @unchecked Sendable {
    public static let defaultKey = "mink.home.pinnedWorkspacePaths"

    private let defaults: UserDefaults
    private let key: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = UserDefaultsHomePinStore.defaultKey
    ) {
        self.defaults = defaults
        self.key = key
    }

    public var savedPinnedPaths: Set<String>? {
        defaults.stringArray(forKey: key).map(Set.init)
    }

    public func savePinnedPaths(_ paths: Set<String>) {
        defaults.set(Array(paths).sorted(), forKey: key)
    }
}

/// Deterministic in-memory pin store for tests and previews.
public final class InMemoryHomePinStore: HomePinStore, @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String>?

    public init(pinnedPaths: Set<String>? = nil) {
        self.paths = pinnedPaths
    }

    public var pinnedPaths: Set<String> { loadPinnedPaths() }

    public var savedPinnedPaths: Set<String>? {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    public func savePinnedPaths(_ paths: Set<String>) {
        lock.lock()
        self.paths = paths
        lock.unlock()
    }
}
