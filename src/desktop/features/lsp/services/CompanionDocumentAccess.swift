import Darwin
import Foundation

enum CompanionDocumentOwnership {
    static func canonicalPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func contains(file: String, root: String) -> Bool {
        guard let file = canonicalPath(file), let root = canonicalPath(root),
              (try? URL(fileURLWithPath: file).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              (try? URL(fileURLWithPath: root).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        let parent = URL(fileURLWithPath: root).pathComponents
        let child = URL(fileURLWithPath: file).pathComponents
        return child.count > parent.count && child.starts(with: parent)
    }
}

// Every mutable authorization is lock-protected; retained services see revocation immediately.
final class CompanionDocumentAccess: @unchecked Sendable {
    private let lock = NSLock()
    private let root: String
    private let canonicalRoot: String?
    private var versions: [String: Int] = [:]

    init(root: String) {
        self.root = root
        canonicalRoot = CompanionDocumentOwnership.canonicalPath(root)
    }

    func replace(_ versions: [String: Int]) {
        lock.lock()
        defer { lock.unlock() }
        self.versions = versions
    }

    func contains(path: String) -> Bool {
        canonicalRoot != nil
            && CompanionDocumentOwnership.canonicalPath(root) == canonicalRoot
            && CompanionDocumentOwnership.contains(file: path, root: root)
    }

    func allows(path: String, version: Int? = nil) -> Bool {
        guard canonicalRoot != nil,
              CompanionDocumentOwnership.canonicalPath(root) == canonicalRoot,
              CompanionDocumentOwnership.contains(file: path, root: root),
              let canonical = CompanionDocumentOwnership.canonicalPath(path) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let current = versions[canonical] else { return false }
        return version == nil || current == version
    }
}
