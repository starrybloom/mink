import Foundation
@testable import MinkFeatures
import Testing

/// Encoding, line-ending and safe-save coverage for `DocumentFile`
/// (`#18`, `#19`, `#21`).
@Suite("Document file encoding and safe saves (#18, #19, #21)")
struct DocumentFileTests {
    // MARK: - Encoding detection (#18)

    @Test("UTF-8 with and without BOM and both UTF-16 byte orders decode and round-trip the same sample")
    func detectsSupportedUnicodeEncodings() throws {
        let sample = "héllo 世界 😀\r\nsecond line\r\n"

        let utf8 = Data(sample.utf8)
        var utf8WithBOM = Data([0xEF, 0xBB, 0xBF])
        utf8WithBOM.append(contentsOf: sample.utf8)
        let utf16LE = utf16Data(sample, littleEndian: true)
        let utf16BE = utf16Data(sample, littleEndian: false)

        let cases: [(Data, String)] = [
            (utf8, "UTF-8"),
            (utf8WithBOM, "UTF-8 with BOM"),
            (utf16LE, "UTF-16 LE"),
            (utf16BE, "UTF-16 BE"),
        ]

        for (bytes, label) in cases {
            let document = try DocumentFile(data: bytes)
            #expect(document.text == sample)
            #expect(document.data == bytes)
            #expect(document.encodingLabel == label)
            #expect(document.lineEndingLabel == "CRLF")
            let reencoded = try document.encoded(document.text)
            #expect(reencoded == bytes)
        }
    }

    @Test("Strict BOM decoding rejects malformed bytes without substituting characters")
    func strictBOMRejectsMalformedInput() throws {
        // UTF-8 BOM followed by an invalid byte.
        #expect(throws: DocumentFileError.invalidEncoding) {
            try DocumentFile(data: Data([0xEF, 0xBB, 0xBF, 0xFF]))
        }
        // UTF-16 BOM with an odd byte count.
        #expect(throws: DocumentFileError.invalidEncoding) {
            try DocumentFile(data: Data([0xFF, 0xFE, 0x41]))
        }
        // UTF-16 little-endian BOM followed by an unpaired high surrogate.
        #expect(throws: DocumentFileError.invalidEncoding) {
            try DocumentFile(data: Data([0xFF, 0xFE, 0x00, 0xD8, 0x41, 0x00]))
        }
        // UTF-16 big-endian BOM followed by an unpaired low surrogate.
        #expect(throws: DocumentFileError.invalidEncoding) {
            try DocumentFile(data: Data([0xFE, 0xFF, 0xDC, 0x00, 0x00, 0x41]))
        }
    }

    @Test("Windows-1252 must be chosen explicitly and decodes smart quotes strictly")
    func windows1252RequiresExplicitChoice() throws {
        let smartQuotes = Data([0x93, 0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x94])

        #expect(throws: DocumentFileError.ambiguousEncoding) {
            try DocumentFile(data: smartQuotes)
        }

        let document = try DocumentFile(data: smartQuotes, windows1252: true)
        #expect(document.text == "\u{201C}Hello\u{201D}")
        #expect(document.encodingLabel == "Windows-1252")
        let reencoded = try document.encoded(document.text)
        #expect(reencoded == smartQuotes)

        // Undefined Windows-1252 bytes are invalid rather than silently replaced.
        #expect(throws: DocumentFileError.invalidEncoding) {
            try DocumentFile(data: Data([0x81]), windows1252: true)
        }

        // Characters outside Windows-1252 cannot be saved with that encoding.
        #expect(throws: DocumentFileError.unrepresentable) {
            _ = try document.encoded("\u{201C}Hello 😀\u{201D}")
        }
    }

    @Test("Binary input is rejected before text interpretation")
    func rejectsBinaryInput() throws {
        #expect(throws: DocumentFileError.binary) {
            try DocumentFile(data: Data([0x00, 0x01, 0x02]))
        }
        #expect(throws: DocumentFileError.binary) {
            try DocumentFile(data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        }
        #expect(throws: DocumentFileError.binary) {
            try DocumentFile(data: Data([0xFF, 0xD8, 0xFF, 0xE0]), windows1252: true)
        }
    }

    @Test("LF, CRLF, CR and a missing final newline remain distinguishable")
    func distinguishesLineEndingsAndFinalNewline() throws {
        let lf = try DocumentFile(data: Data("a\nb\n".utf8))
        let crlf = try DocumentFile(data: Data("a\r\nb\r\n".utf8))
        let cr = try DocumentFile(data: Data("a\rb\r".utf8))
        let noFinalLF = try DocumentFile(data: Data("a\nb".utf8))
        let noFinalCRLF = try DocumentFile(data: Data("a\r\nb".utf8))

        #expect(lf.lineEndingLabel == "LF")
        #expect(crlf.lineEndingLabel == "CRLF")
        #expect(cr.lineEndingLabel == "CR")
        #expect(noFinalLF.lineEndingLabel == "LF (no final newline)")
        #expect(noFinalCRLF.lineEndingLabel == "CRLF (no final newline)")

        let lfBytes = try lf.encoded(lf.text)
        #expect(lfBytes == Data("a\nb\n".utf8))
        let crlfBytes = try crlf.encoded(crlf.text)
        #expect(crlfBytes == Data("a\r\nb\r\n".utf8))
        let noFinalBytes = try noFinalLF.encoded(noFinalLF.text)
        #expect(noFinalBytes == Data("a\nb".utf8))
    }

    @Test("An empty file opens as empty UTF-8 text")
    func emptyFileOpensNormally() throws {
        let document = try DocumentFile(data: Data())
        #expect(document.text.isEmpty)
        #expect(document.encodingLabel == "UTF-8")
        #expect(document.lineEndingLabel == "LF")
        let encoded = try document.encoded("")
        #expect(encoded == Data())
    }

    // MARK: - Format-preserving saves (#19)

    @Test("Editing one word preserves encoding, BOM, line endings and missing final newline")
    func editingOneWordPreservesFormat() throws {
        let original = "line one\r\nline two"
        let edited = "line one\r\nline 2"

        // UTF-8 with BOM, CRLF, missing final newline.
        var utf8BOM = Data([0xEF, 0xBB, 0xBF])
        utf8BOM.append(contentsOf: original.utf8)
        var expectedUTF8 = Data([0xEF, 0xBB, 0xBF])
        expectedUTF8.append(contentsOf: edited.utf8)
        let utf8Document = try DocumentFile(data: utf8BOM)
        #expect(utf8Document.lineEndingLabel == "CRLF (no final newline)")
        let utf8Edited = try utf8Document.encoded(edited)
        #expect(utf8Edited == expectedUTF8)

        // UTF-16 little-endian and big-endian.
        let utf16LEDocument = try DocumentFile(
            data: utf16Data(original, littleEndian: true)
        )
        let utf16LEEdited = try utf16LEDocument.encoded(edited)
        #expect(utf16LEEdited == utf16Data(edited, littleEndian: true))

        let utf16BEDocument = try DocumentFile(
            data: utf16Data(original, littleEndian: false)
        )
        let utf16BEEdited = try utf16BEDocument.encoded(edited)
        #expect(utf16BEEdited == utf16Data(edited, littleEndian: false))

        // Windows-1252 with smart quotes, CRLF and no final newline.
        var windows1252 = Data([0x93])
        windows1252.append(contentsOf: Data("Hello\r\nworld".utf8))
        windows1252.append(0x94)
        var expectedWindows1252 = Data([0x93])
        expectedWindows1252.append(contentsOf: Data("Hallo\r\nworld".utf8))
        expectedWindows1252.append(0x94)
        let windowsDocument = try DocumentFile(data: windows1252, windows1252: true)
        let windowsEdited = try windowsDocument.encoded("\u{201C}Hallo\r\nworld\u{201D}")
        #expect(windowsEdited == expectedWindows1252)
    }

    @Test("Saving a revision only succeeds when the disk baseline still matches")
    func saveChecksDiskBaseline() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("note.txt")

        let first = Data("first\n".utf8)
        try DocumentFile.write(first, to: url, expecting: nil)
        let diskFirst = try Data(contentsOf: url)
        #expect(diskFirst == first)
        let loaded = try DocumentFile.read(url)
        #expect(loaded.text == "first\n")

        // A matching baseline replaces the file atomically.
        let second = Data("second\n".utf8)
        try DocumentFile.write(second, to: url, expecting: first)
        let diskSecond = try Data(contentsOf: url)
        #expect(diskSecond == second)
        let reloaded = try DocumentFile.read(url)
        #expect(reloaded.text == "second\n")

        // A newer external disk version must not be overwritten silently.
        let external = Data("external\n".utf8)
        try external.write(to: url)
        #expect(throws: DocumentFileError.changed) {
            try DocumentFile.write(Data("mine\n".utf8), to: url, expecting: second)
        }
        let diskAfterRejectedSave = try Data(contentsOf: url)
        #expect(diskAfterRejectedSave == external)
    }

    @Test("Typing during a save leaves the newer revision unsaved")
    func newerRevisionIsNotMarkedSavedByOldSave() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("typing.txt")

        let baseline = Data("line one\n".utf8)
        try DocumentFile.write(baseline, to: url, expecting: nil)
        let loaded = try DocumentFile.read(url)

        let savedText = "line 1\n"
        let savedRevision = try loaded.encoded(savedText)
        try DocumentFile.write(savedRevision, to: url, expecting: loaded.data)

        // The editor continues typing while the older revision's baseline is
        // still in hand; saving it again must fail instead of overwriting.
        let newerText = "line 2\n"
        let newerRevision = try loaded.encoded(newerText)
        #expect(throws: DocumentFileError.changed) {
            try DocumentFile.write(newerRevision, to: url, expecting: loaded.data)
        }
        let disk = try Data(contentsOf: url)
        #expect(disk == savedRevision)
    }

    @Test("Creating a new file refuses to overwrite an existing one")
    func createRequiresAbsentTarget() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("existing.txt")
        let existing = Data("keep me\n".utf8)
        try existing.write(to: url)

        #expect(throws: DocumentFileError.changed) {
            try DocumentFile.write(Data("replace\n".utf8), to: url, expecting: nil)
        }
        let disk = try Data(contentsOf: url)
        #expect(disk == existing)
    }

    @Test("Deleted files require an explicit recreation decision")
    func deletedFileRequiresExplicitRecreation() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("deleted.txt")

        let old = Data("old content\n".utf8)
        try DocumentFile.write(old, to: url, expecting: nil)
        try FileManager.default.removeItem(at: url)

        #expect(throws: DocumentFileError.missing) {
            try DocumentFile.read(url)
        }
        #expect(throws: DocumentFileError.changed) {
            try DocumentFile.write(Data("racy\n".utf8), to: url, expecting: old)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // An explicit choice to recreate passes nil for absence.
        let recreated = Data("recreated\n".utf8)
        try DocumentFile.write(recreated, to: url, expecting: nil)
        let disk = try Data(contentsOf: url)
        #expect(disk == recreated)
    }

    @Test("Failed writes leave the disk untouched and clean up")
    func failedWritesLeaveDiskIntact() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let missingParent = directory
            .appendingPathComponent("missing", isDirectory: true)
            .appendingPathComponent("file.txt")
        #expect(throws: DocumentFileError.writeFailed) {
            try DocumentFile.write(Data("x".utf8), to: missingParent, expecting: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: missingParent.path))

        // No temporary files remain beside the target after a failed save.
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(entries.isEmpty)
    }

    // MARK: - File access and external change checks (#21)

    @Test("Reading only accepts regular files")
    func readingRejectsDirectoriesAndSymlinks() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(throws: DocumentFileError.notRegularFile) {
            try DocumentFile.read(directory)
        }

        let target = directory.appendingPathComponent("target.txt")
        try Data("target\n".utf8).write(to: target)
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: target.path
        )
        #expect(throws: DocumentFileError.notRegularFile) {
            try DocumentFile.read(link)
        }
        #expect(throws: DocumentFileError.notRegularFile) {
            try DocumentFile.write(Data("x\n".utf8), to: link, expecting: Data("target\n".utf8))
        }
        let targetDisk = try Data(contentsOf: target)
        #expect(targetDisk == Data("target\n".utf8))

        #expect(throws: DocumentFileError.missing) {
            try DocumentFile.read(directory.appendingPathComponent("absent.txt"))
        }
    }

    @Test("Reading from disk supports an explicit Windows-1252 interpretation")
    func readFromDiskSupportsWindows1252() throws {
        let directory = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.txt")
        let bytes = Data([0x93, 0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x94])
        try bytes.write(to: url)

        #expect(throws: DocumentFileError.ambiguousEncoding) {
            try DocumentFile.read(url)
        }
        let document = try DocumentFile.read(url, windows1252: true)
        #expect(document.text == "\u{201C}Hello\u{201D}")
        #expect(document.encodingLabel == "Windows-1252")
        #expect(document.data == bytes)
    }

    // MARK: - Helpers

    private func makeScratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "MinkDocumentFileTests-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
        )
        return url
    }

    private func utf16Data(_ text: String, littleEndian: Bool) -> Data {
        let encoding: String.Encoding = littleEndian
            ? .utf16LittleEndian
            : .utf16BigEndian
        var data = littleEndian
            ? Data([0xFF, 0xFE])
            : Data([0xFE, 0xFF])
        if let encoded = text.data(using: encoding) {
            data.append(encoded)
        }
        return data
    }
}
