import MinkDesignSystem
import SwiftUI

/// Empty editor canvas shown when no documents are open.
@MainActor
public struct WorkbenchEmptyEditorView: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: proxy.size.width, height: proxy.size.height)

                Rectangle()
                    .fill(WorkbenchColors.emptyEditorSeparator)
                    .frame(width: proxy.size.width, height: 1)
                    .offset(x: 0, y: 0)

                if let silhouette = MinkAssets.silhouette {
                    silhouette
                        .resizable()
                        .scaledToFit()
                        .frame(width: 384, height: 166.5)
                        .opacity(colorScheme == .dark ? 0.34 : 0.065)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}
