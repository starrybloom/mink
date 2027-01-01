import Foundation
import Testing

@testable import MinkFeatures

@Suite("Roslyn runs outside the app bundle (#1029)")
struct RoslynStagingTests {
    @Test("writes land in the copy, which is reused until the server changes")
    func stagesOncePerServerBuild() throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("mink-1029-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: temp) }
        let bundled = temp.appendingPathComponent("app/roslyn-language-server", isDirectory: true)
        let root = temp.appendingPathComponent("caches", isDirectory: true)
        try files.createDirectory(at: bundled, withIntermediateDirectories: true)
        let server = bundled.appendingPathComponent("Microsoft.CodeAnalysis.LanguageServer")
        let assembly = bundled.appendingPathComponent("Microsoft.CodeAnalysis.LanguageServer.dll")
        try Data("host".utf8).write(to: server)
        try Data("one".utf8).write(to: assembly)

        let first = try RoslynLspService.stagedRoslynDirectory(from: bundled, in: root)
        let cache = first.appendingPathComponent("cache.mef-composition")
        try Data("written by the server".utf8).write(to: cache)

        #expect(try files.contentsOfDirectory(atPath: bundled.path).count == 2)
        #expect(try RoslynLspService.stagedRoslynDirectory(from: bundled, in: root) == first)
        #expect(files.fileExists(atPath: cache.path))

        // A purged server is copied again.
        try files.removeItem(at: first.appendingPathComponent(server.lastPathComponent))
        let repaired = try RoslynLspService.stagedRoslynDirectory(from: bundled, in: root)
        #expect(files.fileExists(atPath: repaired.appendingPathComponent(server.lastPathComponent).path))

        try Data("a newer server".utf8).write(to: assembly)
        let second = try RoslynLspService.stagedRoslynDirectory(from: bundled, in: root)
        #expect(second != first)
        #expect(try files.contentsOfDirectory(atPath: root.path) == [second.lastPathComponent])
    }
}
