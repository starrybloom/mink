import MinkDesignSystem
import SwiftUI

/// The symbol glyphs from the Pencil editor-assistance popovers. Lucide
/// `square-function` marks methods and `wrench` marks properties/fields.
struct LspSymbolGlyph: View {
    enum Style: Sendable, Equatable {
        case method
        case property
        case generic(MinkIconName)
    }

    let style: Style
    let width: CGFloat
    let height: CGFloat
    let tint: Color

    init(completionKind: CompletionItem.Kind, width: CGFloat, height: CGFloat, tint: Color) {
        self.style = Self.style(for: completionKind)
        self.width = width
        self.height = height
        self.tint = tint
    }

    init(quickInfoKind: QuickInfo.SymbolKind, width: CGFloat, height: CGFloat, tint: Color) {
        switch quickInfoKind {
        case .method:
            self.style = .method
        case .property, .field:
            self.style = .property
        case .type:
            self.style = .generic(.squareCode)
        case .other:
            self.style = .generic(.squareCode)
        }
        self.width = width
        self.height = height
        self.tint = tint
    }

    init(style: Style, width: CGFloat, height: CGFloat, tint: Color) {
        self.style = style
        self.width = width
        self.height = height
        self.tint = tint
    }

    static func style(for kind: CompletionItem.Kind) -> Style {
        switch kind {
        case .method:
            return .method
        case .property, .field, .event:
            return .property
        case .type, .constant, .namespace, .variable, .keyword, .other:
            return .generic(.squareCode)
        }
    }

    static func tint(for kind: CompletionItem.Kind) -> Color {
        switch kind {
        case .method:
            return MinkPalette.method.color
        case .property, .field, .event:
            return MinkPalette.link.color
        case .type:
            return MinkPalette.type.color
        case .keyword:
            return MinkPalette.keyword.color
        case .variable, .namespace, .constant, .other:
            return MinkPalette.sub.color
        }
    }

    static func tint(for kind: QuickInfo.SymbolKind) -> Color {
        switch kind {
        case .method:
            return MinkPalette.method.color
        case .property, .field:
            return MinkPalette.link.color
        case .type:
            return MinkPalette.type.color
        case .other:
            return MinkPalette.sub.color
        }
    }

    var body: some View {
        Group {
            switch style {
            case .method:
                ScaledStrokeIconShape(paths: Self.squareFunctionPaths, viewBox: 24)
                    .stroke(
                        tint,
                        style: StrokeStyle(
                            lineWidth: 2 * min(width, height) / 24,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
            case .property:
                ScaledStrokeIconShape(paths: Self.wrenchPaths, viewBox: 24)
                    .stroke(
                        tint,
                        style: StrokeStyle(
                            lineWidth: 2 * min(width, height) / 24,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
            case .generic(let name):
                MinkIcon(name, accessibilityLabel: nil, appliesBakedRotation: false, tint: tint)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    private static let squareFunctionPaths: [String] = [
        "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z",
        "M9 17c2 0 2.8-1 2.8-2.8V10c0-2 1-3.7 3.2-4",
        "M9 11.2h5.7",
    ]

    private static let wrenchPaths: [String] = [
        "M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z",
    ]
}

private struct ScaledStrokeIconShape: Shape {
    let paths: [String]
    let viewBox: CGFloat

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / viewBox
        guard scale > 0 else { return Path() }
        let offsetX = rect.minX + (rect.width - viewBox * scale) / 2
        let offsetY = rect.minY + (rect.height - viewBox * scale) / 2
        let transform = CGAffineTransform(translationX: offsetX, y: offsetY)
            .scaledBy(x: scale, y: scale)
        var combined = Path()
        for source in paths {
            combined.addPath(MinkSVGPathParser.path(from: source).applying(transform))
        }
        return combined
    }
}
