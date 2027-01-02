import AppKit
import SwiftUI

/// Brand assets bundled in the design-system resource bundle.
public enum MinkAssets {
    public static let appIconName = "mink-app-icon"
    public static let silhouetteName = "mink-silhouette"
    public static let markName = "mink-mark"

    public static var appIconImage: NSImage? {
        image(named: appIconName, withExtension: "icns")
    }

    public static var silhouetteImage: NSImage? {
        image(named: silhouetteName, withExtension: "png")
    }

    public static var markImage: NSImage? {
        image(named: markName, withExtension: "png")
    }

    public static var appIcon: Image? {
        appIconImage.map { Image(nsImage: $0) }
    }

    public static var silhouette: Image? {
        silhouetteImage.map { Image(nsImage: $0) }
    }

    public static var mark: Image? {
        markImage.map { Image(nsImage: $0) }
    }

    private static func image(named name: String, withExtension fileExtension: String) -> NSImage? {
        guard let url = Bundle.minkDesignSystem.url(forResource: name, withExtension: fileExtension),
              let image = NSImage(contentsOf: url)
        else {
            return nil
        }
        return image
    }
}
