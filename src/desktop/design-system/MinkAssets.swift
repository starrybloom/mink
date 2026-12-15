import AppKit
import SwiftUI

/// Brand assets bundled in the design-system resource bundle.
public enum MinkAssets {
    public static let silhouetteName = "mink-silhouette"
    public static let markName = "mink-mark"

    public static var silhouetteImage: NSImage? {
        image(named: silhouetteName)
    }

    public static var markImage: NSImage? {
        image(named: markName)
    }

    public static var silhouette: Image? {
        silhouetteImage.map { Image(nsImage: $0) }
    }

    public static var mark: Image? {
        markImage.map { Image(nsImage: $0) }
    }

    private static func image(named name: String) -> NSImage? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url)
        else {
            return nil
        }
        return image
    }
}
