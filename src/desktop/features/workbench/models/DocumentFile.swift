import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func minkPOSIXRead(
    _ fd: Int32,
    _ buffer: UnsafeMutableRawPointer!,
    _ count: Int
) -> Int {
    read(fd, buffer, count)
}

private func minkPOSIXWrite(
    _ fd: Int32,
    _ buffer: UnsafeRawPointer!,
    _ count: Int
) -> Int {
    write(fd, buffer, count)
}

/// Errors raised while detecting, decoding or safely writing text documents.
public enum DocumentFileError: Error, LocalizedError, Equatable, Sendable {
    /// The file contents look like a binary file rather than text.
    case binary
    /// The bytes are not valid UTF-8, and the caller has not explicitly
    /// chosen another interpretation such as Windows-1252.
    case ambiguousEncoding
    /// The bytes declared by the byte order mark or selected encoding are
    /// malformed. Invalid input is never replaced with substitute characters.
    case invalidEncoding
    /// The text contains characters that cannot be represented in the
    /// document's retained encoding.
    case unrepresentable
    /// The on-disk contents no longer match the expected baseline, or the
    /// target already exists when absence was required.
    case changed
    /// The file does not exist.
    case missing
    /// The path is not a regular file (for example a directory, symlink or
    /// special device).
    case notRegularFile
    /// The file could not be read.
    case readFailed
    /// The file could not be written.
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .binary:
            return "The file contains binary data and cannot be opened as text."
        case .ambiguousEncoding:
            return "The text encoding could not be determined. Choose Windows-1252 to interpret non-UTF-8 text."
        case .invalidEncoding:
            return "The file contains bytes that are not valid for its encoding."
        case .unrepresentable:
            return "The text contains characters that cannot be saved in the document's encoding."
        case .changed:
            return "The file has changed since it was last read."
        case .missing:
            return "The file no longer exists."
        case .notRegularFile:
            return "Only regular files can be opened or saved."
        case .readFailed:
            return "The file could not be read."
        case .writeFailed:
            return "The file could not be saved."
        }
    }
}

/// A text document snapshot that remembers the exact encoding, byte order
/// mark and line-ending information needed to write it back faithfully
/// (`#18`, `#19`, `#21`).
public struct DocumentFile: Sendable, Equatable {
    /// Decoded text with line endings preserved exactly as decoded.
    public let text: String
    /// The exact bytes read from disk, including any byte order mark.
    public let data: Data
    /// Human-readable encoding label, for example `UTF-8 with BOM`,
    /// `UTF-16 LE`, `UTF-16 BE` or `Windows-1252`.
    public let encodingLabel: String
    /// Human-readable line-ending label. A missing final newline is called
    /// out explicitly, for example `LF (no final newline)`.
    public let lineEndingLabel: String
    public let lineCount: Int

    private let encoding: StorageEncoding

    private enum StorageEncoding: Sendable, Equatable {
        case utf8(bom: Bool)
        case utf16LittleEndian
        case utf16BigEndian
        case windows1252

        var label: String {
            switch self {
            case let .utf8(bom):
                return bom ? "UTF-8 with BOM" : "UTF-8"
            case .utf16LittleEndian:
                return "UTF-16 LE"
            case .utf16BigEndian:
                return "UTF-16 BE"
            case .windows1252:
                return "Windows-1252"
            }
        }
    }

    // MARK: - Windows-1252 tables

    private static let windows1252Decode: [UInt8: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E,
        0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6,
        0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152,
        0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C,
        0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
        0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A,
        0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
    ]

    private static let windows1252Encode: [UInt32: UInt8] = [
        0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84,
        0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88,
        0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C,
        0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93,
        0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97,
        0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B,
        0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F,
    ]

    // MARK: - Creation

    /// Decodes `data` using strict encoding rules. A byte order mark, when
    /// present, is authoritative. Without a BOM, valid UTF-8 is selected;
    /// otherwise `windows1252` must be explicitly requested, preventing
    /// silent substitution or guesswork.
    public init(data: Data, windows1252: Bool = false) throws {
        let decoded = try Self.decode(data, windows1252: windows1252)
        self.text = decoded.text
        self.data = data
        self.encoding = decoded.encoding
        self.encodingLabel = decoded.encoding.label
        (self.lineEndingLabel, self.lineCount) = Self.lineMetrics(for: decoded.text)
    }

    /// Reads a regular file and decodes it without modifying it.
    public static func read(_ url: URL, windows1252: Bool = false) throws -> DocumentFile {
        let fd = try openRegularFileForRead(at: url.path)
        defer { _ = close(fd) }
        let data = try readAll(fd: fd)
        return try DocumentFile(data: data, windows1252: windows1252)
    }

    // MARK: - Encoding

    /// Encodes `text` with the retained encoding and byte order mark. The
    /// supplied text is encoded verbatim, including its exact line endings.
    public func encoded(_ text: String) throws -> Data {
        switch encoding {
        case let .utf8(bom):
            var result = Data()
            if bom {
                result.append(contentsOf: [0xEF, 0xBB, 0xBF] as [UInt8])
            }
            result.append(contentsOf: text.utf8)
            return result

        case .utf16LittleEndian, .utf16BigEndian:
            let littleEndian: Bool
            if case .utf16LittleEndian = encoding {
                littleEndian = true
            } else {
                littleEndian = false
            }
            var result = Data()
            result.append(contentsOf: (littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]) as [UInt8])
            for unit in text.utf16 {
                if littleEndian {
                    result.append(UInt8(unit & 0xFF))
                    result.append(UInt8(unit >> 8))
                } else {
                    result.append(UInt8(unit >> 8))
                    result.append(UInt8(unit & 0xFF))
                }
            }
            return result

        case .windows1252:
            return try Self.encodeWindows1252(text)
        }
    }

    // MARK: - Safe atomic writes

    /// Writes `data` to `url` only when the disk baseline matches.
    ///
    /// When `expecting` is non-nil the target must still exist as a regular
    /// file with exactly those bytes. When `expecting` is `nil` the target
    /// must be absent. The replacement is written to a temporary file in the
    /// same directory and atomically moved into place, avoiding partial
    /// contents and silent overwrites.
    public static func write(_ data: Data, to url: URL, expecting: Data?) throws {
        let targetPath = url.path
        let tempName = ".mink-write-\(UUID().uuidString).tmp"
        let tempPath = url.deletingLastPathComponent()
            .appendingPathComponent(tempName)
            .path

        if let expecting {
            let baseline = try Self.verifyBaseline(at: targetPath, expecting: expecting)
            try Self.writeTemporaryFile(
                at: tempPath,
                data: data,
                permissions: baseline.permissions
            )
            do {
                let latest = try Self.verifyBaseline(at: targetPath, expecting: expecting)
                var finalInfo = stat()
                guard lstat(targetPath, &finalInfo) == 0,
                    finalInfo.st_dev == latest.device,
                    finalInfo.st_ino == latest.inode,
                    (finalInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
                    throw DocumentFileError.changed
                }
                let result = tempPath.withCString { from in
                    targetPath.withCString { to in
                        rename(from, to)
                    }
                }
                if result != 0 {
                    let code = errno
                    if code == EISDIR || code == ENOTEMPTY || code == ENOENT {
                        throw DocumentFileError.changed
                    }
                    throw DocumentFileError.writeFailed
                }
            } catch {
                _ = unlink(tempPath)
                throw error
            }
        } else {
            if Self.pathExists(targetPath) {
                throw DocumentFileError.changed
            }
            try Self.writeTemporaryFile(at: tempPath, data: data, permissions: nil)
            let result = tempPath.withCString { from in
                targetPath.withCString { to in
                    link(from, to)
                }
            }
            if result != 0 {
                let code = errno
                _ = unlink(tempPath)
                if code == EEXIST {
                    throw DocumentFileError.changed
                }
                throw DocumentFileError.writeFailed
            }
            _ = unlink(tempPath)
        }
    }

    // MARK: - Decoding

    private static func decode(
        _ data: Data,
        windows1252: Bool
    ) throws -> (text: String, encoding: StorageEncoding) {
        let bytes = Array(data)

        // A byte order mark is authoritative and decoded strictly.
        if bytes.count >= 3,
            bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            let body = bytes.dropFirst(3)
            if isBinary(body) {
                throw DocumentFileError.binary
            }
            let text = try decodeUTF8(body)
            return (text, .utf8(bom: true))
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            let text = try decodeUTF16(bytes.dropFirst(2), littleEndian: true)
            if containsBinaryScalars(text) {
                throw DocumentFileError.binary
            }
            return (text, .utf16LittleEndian)
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            let text = try decodeUTF16(bytes.dropFirst(2), littleEndian: false)
            if containsBinaryScalars(text) {
                throw DocumentFileError.binary
            }
            return (text, .utf16BigEndian)
        }

        let body = bytes[...]
        if isBinary(body) {
            throw DocumentFileError.binary
        }
        if windows1252 {
            let text = try decodeWindows1252(body)
            return (text, .windows1252)
        }
        do {
            let text = try decodeUTF8(body)
            return (text, .utf8(bom: false))
        } catch {
            throw DocumentFileError.ambiguousEncoding
        }
    }

    /// Rejects NUL bytes, control bytes and common binary signatures before
    /// any text interpretation is attempted.
    private static func isBinary(_ bytes: ArraySlice<UInt8>) -> Bool {
        let array = Array(bytes)
        if array.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return true
        }
        if array.starts(with: [0xFF, 0xD8, 0xFF]) {
            return true
        }
        if array.starts(with: [0x7F, 0x45, 0x4C, 0x46]) {
            return true
        }
        if array.starts(with: [0x25, 0x50, 0x44, 0x46, 0x2D]) {
            return true
        }
        if array.starts(with: [0xFE, 0xED, 0xFA, 0xCE])
            || array.starts(with: [0xFE, 0xED, 0xFA, 0xCF])
            || array.starts(with: [0xCE, 0xFA, 0xED, 0xFE])
            || array.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) {
            return true
        }
        for byte in array {
            if byte == 0x00 || byte == 0x7F {
                return true
            }
            if byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D {
                return true
            }
        }
        return false
    }

    private static func containsBinaryScalars(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value == 0 || value == 0x7F {
                return true
            }
            if value < 0x20 && value != 0x09 && value != 0x0A && value != 0x0D {
                return true
            }
        }
        return false
    }

    private static func decodeUTF8(_ bytes: ArraySlice<UInt8>) throws -> String {
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            throw DocumentFileError.invalidEncoding
        }
        return text
    }

    private static func decodeUTF16(_ bytes: ArraySlice<UInt8>, littleEndian: Bool) throws -> String {
        guard bytes.count.isMultiple(of: 2) else { throw DocumentFileError.invalidEncoding }
        let units = stride(from: bytes.startIndex, to: bytes.endIndex, by: 2).map { i in
            let a = UInt16(bytes[i]), b = UInt16(bytes[i + 1])
            return littleEndian ? a | (b << 8) : (a << 8) | b
        }
        let text = String(decoding: units, as: UTF16.self)
        guard text.utf16.elementsEqual(units) else {
            throw DocumentFileError.invalidEncoding
        }
        return text
    }

    private static func decodeWindows1252(_ bytes: ArraySlice<UInt8>) throws -> String {
        var scalars = String.UnicodeScalarView()
        for byte in bytes {
            let value: UInt32
            if byte < 0x80 {
                value = UInt32(byte)
            } else if byte >= 0xA0 {
                value = UInt32(byte)
            } else {
                guard let mapped = windows1252Decode[byte] else {
                    throw DocumentFileError.invalidEncoding
                }
                value = mapped
            }
            guard let scalar = UnicodeScalar(value) else {
                throw DocumentFileError.invalidEncoding
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func encodeWindows1252(_ text: String) throws -> Data {
        var bytes: [UInt8] = []
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value < 0x80 || (value >= 0xA0 && value <= 0xFF) {
                bytes.append(UInt8(value))
            } else if let byte = windows1252Encode[value] {
                bytes.append(byte)
            } else {
                throw DocumentFileError.unrepresentable
            }
        }
        return Data(bytes)
    }

    // MARK: - Line endings

    private static func lineMetrics(for text: String) -> (String, Int) {
        var lines = 1
        var cr = false, lf = false, crlf = false, pendingCR = false
        for byte in text.utf8 {
            if pendingCR {
                if byte == 10 { crlf = true; pendingCR = false; continue }
                cr = true
            }
            if byte == 13 || byte == 10 { lines += 1 }
            pendingCR = byte == 13
            if byte == 10 { lf = true }
        }
        cr = cr || pendingCR
        let mixed = (cr && lf) || (crlf && (cr || lf))
        let base = mixed ? "Mixed" : crlf ? "CRLF" : cr ? "CR" : "LF"
        guard let last = text.utf8.last, last != 10, last != 13 else { return (base, lines) }
        return (base + " (no final newline)", lines)
    }

    // MARK: - POSIX file access

    private struct FileIdentity {
        let permissions: mode_t
        let device: dev_t
        let inode: ino_t
    }

    private static func isRegularFile(_ info: stat) -> Bool {
        (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }

    private static func openRegularFileForRead(at path: String) throws -> Int32 {
        var info = stat()
        if lstat(path, &info) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                throw DocumentFileError.missing
            }
            throw DocumentFileError.readFailed
        }
        guard isRegularFile(info) else {
            throw DocumentFileError.notRegularFile
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                throw DocumentFileError.missing
            }
            if code == ELOOP {
                throw DocumentFileError.notRegularFile
            }
            throw DocumentFileError.readFailed
        }

        var opened = stat()
        guard fstat(fd, &opened) == 0 else {
            _ = close(fd)
            throw DocumentFileError.readFailed
        }
        guard isRegularFile(opened) else {
            _ = close(fd)
            throw DocumentFileError.notRegularFile
        }
        return fd
    }

    private static func verifyBaseline(
        at path: String,
        expecting: Data
    ) throws -> FileIdentity {
        var info = stat()
        if lstat(path, &info) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                throw DocumentFileError.changed
            }
            throw DocumentFileError.readFailed
        }
        guard isRegularFile(info) else {
            throw DocumentFileError.notRegularFile
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                throw DocumentFileError.changed
            }
            if code == ELOOP {
                throw DocumentFileError.notRegularFile
            }
            throw DocumentFileError.readFailed
        }
        defer { _ = close(fd) }

        var opened = stat()
        guard fstat(fd, &opened) == 0 else {
            throw DocumentFileError.readFailed
        }
        guard isRegularFile(opened) else {
            throw DocumentFileError.notRegularFile
        }

        let current = try readAll(fd: fd)
        guard current == expecting else {
            throw DocumentFileError.changed
        }
        return FileIdentity(
            permissions: opened.st_mode & mode_t(0o7777),
            device: opened.st_dev,
            inode: opened.st_ino
        )
    }

    private static func readAll(fd: Int32) throws -> Data {
        var result = Data()
        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return minkPOSIXRead(fd, base, raw.count)
            }
            if count > 0 {
                result.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw DocumentFileError.readFailed
            }
        }
        return result
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = minkPOSIXWrite(fd, base + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw DocumentFileError.writeFailed
                }
                if written == 0 {
                    throw DocumentFileError.writeFailed
                }
                offset += written
            }
        }
    }

    private static func writeTemporaryFile(
        at path: String,
        data: Data,
        permissions: mode_t?
    ) throws {
        let fd = open(
            path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            mode_t(0o666)
        )
        guard fd >= 0 else {
            throw DocumentFileError.writeFailed
        }

        if let permissions, fchmod(fd, permissions) != 0 {
            _ = close(fd)
            _ = unlink(path)
            throw DocumentFileError.writeFailed
        }

        do {
            try writeAll(fd: fd, data: data)
        } catch {
            _ = close(fd)
            _ = unlink(path)
            throw error
        }

        if fsync(fd) != 0 {
            _ = close(fd)
            _ = unlink(path)
            throw DocumentFileError.writeFailed
        }
        if close(fd) != 0 {
            _ = unlink(path)
            throw DocumentFileError.writeFailed
        }
    }

    private static func pathExists(_ path: String) -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 {
            return true
        }
        let code = errno
        return code != ENOENT && code != ENOTDIR
    }
}
