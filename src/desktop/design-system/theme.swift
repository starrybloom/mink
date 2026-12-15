import AppKit
import SwiftUI

@MainActor
public enum MinkTheme {
    public static let accent = MinkPalette.accent.color
    public static let background = MinkPalette.canvas.color
    public static let sidebar = MinkPalette.rail.color
    public static let cornerRadius: CGFloat = 10
}
