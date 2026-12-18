import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Private, durable storage for recoverable unsaved edits (`#24`).
///
/// Writes are atomic, owner-only files performed on the actor's executor, away
/// from the main actor. Each draft is guarded by a monotonic `revision`: an
/// older snapshot never replaces a newer one, and discarding a revision leaves
/// a floor ("tombstone") so a delayed snapshot cannot revive discarded work.
/// Discarding a revision removes only drafts at or below that revision, so a
/// completed save for earlier text never clears a newer snapshot.
public actor DraftStore {
    public static let shared = DraftStore(directory: DraftStore.defaultDirectory())

    private let draftsDirectory: URL
    private let tombstonesDirectory: URL

    private struct Tombstone: Codable {
        let id: String
        let revision: Int
    }

    /// Creates a draft store rooted at `directory`. Tests pass an isolated
    /// temporary directory so real user drafts are never touched.
    public init(directory: URL) {
        self.draftsDirectory = directory.appendingPathComponent("drafts", isDirectory: true)
        self.tombstonesDirectory = directory.appendingPathComponent("tombstones", isDirectory: true)
    }

    /// All durable drafts, refreshed from disk. Malformed individual files are
    /// ignored so one damaged snapshot cannot hide the others.
    public func drafts() throws -> [RecoveryDraft] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: draftsDirectory.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(
            at: draftsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        var result: [RecoveryDraft] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let draft = try? JSONDecoder().decode(RecoveryDraft.self, from: data) else {
                continue
            }
            guard draft.revision > 0, draft.revision < Int.max,
                  draft.fileURL?.isFileURL != false,
                  url.lastPathComponent == draftURL(for: draft.id).lastPathComponent,
                  draft.revision > (try tombstoneFloor(for: draft.id)) else { continue }
            result.append(draft)
        }
        return result.sorted { $0.id < $1.id }
    }

    /// Stores `draft` only if it is newer than both the durable draft and any
    /// discard tombstone for the same editing lifetime.
    public func save(_ draft: RecoveryDraft) throws {
        let id = draft.id
        guard !id.isEmpty else { return }
        if draft.revision <= (try tombstoneFloor(for: id)) { return }
        if let existing = try existingDraft(for: id), existing.revision >= draft.revision {
            return
        }
        let data = try JSONEncoder().encode(draft)
        try writeAtomically(data, to: draftURL(for: id))
    }

    /// Discards the snapshot for `draft.id` up to `draft.revision` and records
    /// a tombstone so delayed snapshots for that revision cannot revive it.
    /// A newer durable draft is left untouched.
    public func discard(_ draft: RecoveryDraft) throws {
        let id = draft.id
        guard !id.isEmpty else { return }
        let currentFloor = try tombstoneFloor(for: id)
        if draft.revision > currentFloor {
            try writeTombstone(id: id, revision: draft.revision)
        }
        if let existing = try existingDraft(for: id),
           existing.id == id,
           existing.revision <= draft.revision {
            try FileManager.default.removeItem(at: draftURL(for: id))
        }
    }

    // MARK: - Disk layout

    private func key(for id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        var result = ""
        for byte in digest {
            let hex = String(byte, radix: 16)
            if hex.count == 1 { result.append("0") }
            result.append(hex)
        }
        return result
    }

    private func draftURL(for id: String) -> URL {
        draftsDirectory.appendingPathComponent("\(key(for: id)).json")
    }

    private func tombstoneURL(for id: String) -> URL {
        tombstonesDirectory.appendingPathComponent("\(key(for: id)).json")
    }

    private func existingDraft(for id: String) throws -> Tombstone? {
        let url = draftURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Only decode the identity and revision when comparing snapshots.
        return try JSONDecoder().decode(Tombstone.self, from: Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func tombstoneFloor(for id: String) throws -> Int {
        let url = tombstoneURL(for: id)
        guard let data = try? Data(contentsOf: url),
              let tombstone = try? JSONDecoder().decode(Tombstone.self, from: data),
              tombstone.id == id else {
            return 0
        }
        return tombstone.revision
    }

    private func writeTombstone(id: String, revision: Int) throws {
        let data = try JSONEncoder().encode(Tombstone(id: id, revision: revision))
        try writeAtomically(data, to: tombstoneURL(for: id))
    }

    private func ensurePrivateDirectory(_ url: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw CocoaError(.fileWriteInvalidFileName) }
        } else {
            try fileManager.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        guard chmod(url.path, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
    }

    /// Writes to a same-directory owner-only temporary file, flushes it, then
    /// atomically renames it into place.
    private func writeAtomically(_ data: Data, to target: URL) throws {
        let directory = target.deletingLastPathComponent()
        try ensurePrivateDirectory(directory)
        let temp = directory.appendingPathComponent(".mink-draft-\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        var completed = false
        var closed = false
        defer {
            if !closed { _ = close(fd) }
            if !completed { _ = unlink(temp.path) }
        }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, base.advanced(by: offset), buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw CocoaError(.fileWriteUnknown)
                }
                if written == 0 { throw CocoaError(.fileWriteUnknown) }
                offset += written
            }
        }
        guard fsync(fd) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let closeResult = close(fd)
        closed = true
        guard closeResult == 0 else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temp.path, target.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        completed = true
    }

    // MARK: - Default location

    private static func defaultDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["MINK_DRAFT_DIRECTORY"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        // Keep automated tests away from the real user's recovery directory.
        if environment["MINK_TEST_DEFAULTS_SUITE"] != nil || isTestProcess(environment: environment) {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "mink-test-drafts-\(ProcessInfo.processInfo.processIdentifier)",
                    isDirectory: true
                )
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Mink", isDirectory: true)
            .appendingPathComponent("RecoveryDrafts", isDirectory: true)
    }

    private static func isTestProcess(environment: [String: String]) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["SWIFT_TESTING_RUNNER"] != nil {
            return true
        }
        let processName = ProcessInfo.processInfo.processName.lowercased()
        let executable = (ProcessInfo.processInfo.arguments.first ?? "").lowercased()
        let bundlePath = Bundle.main.bundlePath.lowercased()
        let markers = ["testing-helper", "xctest", "packagetests"]
        return markers.contains { marker in
            processName.contains(marker)
                || executable.contains(marker)
                || bundlePath.contains(marker)
        } || bundlePath.hasSuffix("/swift/pm")
    }
}
