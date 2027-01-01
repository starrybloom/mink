import Foundation
import MinkDesignSystem
import Testing

@Suite("Packaged resource bundles (#1025)")
struct ResourceBundleTests {
    @Test("a bundle inside the app is used without asking SwiftPM's accessor")
    func prefersTheAppsResources() throws {
        let resources = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-resources-\(UUID().uuidString)", isDirectory: true)
        let packaged = resources.appendingPathComponent("mink-native_MinkFeatures.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: packaged, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }

        var askedModule = false
        func module() -> Bundle { askedModule = true; return .main }
        let found = Bundle.minkResources("MinkFeatures", in: resources, otherwise: module())

        #expect(found.bundleURL.lastPathComponent == "mink-native_MinkFeatures.bundle")
        #expect(!askedModule)
        #expect(Bundle.minkResources("Absent", in: resources, otherwise: module()) == .main)
        #expect(askedModule)
    }
}
