import AppKit
import SwiftUI

@MainActor
public enum MinkTheme {
    public static let accent = Color.accentColor
    public static let background = Color(nsColor: .windowBackgroundColor)
    public static let sidebar = Color(nsColor: .underPageBackgroundColor)
    public static let cornerRadius: CGFloat = 10
}
