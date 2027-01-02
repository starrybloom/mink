import Foundation

extension Bundle {
    /// A SwiftPM resource bundle where `bundle-app.sh` ships it. The generated
    /// `Bundle.module` looks beside the app and in the build folder, never in
    /// `Contents/Resources`, and traps when it finds neither (#1025), so it is
    /// only asked when the app does not carry the bundle.
    public static func minkResources(
        _ target: String,
        in resources: URL? = Bundle.main.resourceURL,
        otherwise module: @autoclosure () -> Bundle
    ) -> Bundle {
        resources.flatMap {
            Bundle(url: $0.appendingPathComponent("mink-native_\(target).bundle", isDirectory: true))
        } ?? module()
    }

    static let minkDesignSystem = minkResources("MinkDesignSystem", otherwise: .module)
}
