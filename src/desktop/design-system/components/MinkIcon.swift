import SwiftUI

/// Renders any icon from the Mink catalog, including the exact SVG geometry
/// extracted from Pencil, the C# glyph, and custom toolbar/debugger paths.
///
/// Each semantic style references `MinkIcon` through `MinkPalette` tokens via
/// `.foregroundStyle(...)`.
@MainActor
public struct MinkIcon: View {
    public let name: MinkIconName
    public let size: CGFloat?
    public let accessibilityLabel: String?
    public let appliesBakedRotation: Bool
    public let tint: Color?

    public var isDecorative: Bool {
        accessibilityLabel == nil
    }

    public init(
        _ name: MinkIconName,
        size: CGFloat? = nil,
        accessibilityLabel: String? = nil,
        appliesBakedRotation: Bool = true,
        tint: Color? = nil
    ) {
        self.name = name
        self.size = size
        self.accessibilityLabel = accessibilityLabel
        self.appliesBakedRotation = appliesBakedRotation
        self.tint = tint
    }

    public var body: some View {
        let definition = Self.definition(for: name)
        let rotation = appliesBakedRotation
            ? definition.bakedPencilRotation ?? 0
            : 0
        iconContent(for: definition)
            .rotationEffect(.degrees(Double(rotation)))
            .modifier(SizingModifier(size: size))
            .modifier(AccessibilityModifier(label: accessibilityLabel))
    }

    @ViewBuilder
    private func iconContent(for definition: MinkIconDefinition) -> some View {
        switch definition.kind {
        case .fill:
            let shape = MinkIconShape(definition: definition)
            if let tint {
                shape.fill(tint)
            } else {
                shape.fill()
            }
        case .stroke(let lineWidth):
            let shape = MinkIconShape(definition: definition)
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            if let tint {
                shape.stroke(tint, style: style)
            } else {
                shape.stroke(style: style)
            }
        case .glyph(let text):
            if let tint {
                Text(text)
                    .font(MinkTypography.font(for: .iconGlyph))
                    .foregroundStyle(tint)
                    .lineLimit(1)
            } else {
                Text(text)
                    .font(MinkTypography.font(for: .iconGlyph))
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Catalog resolution

    nonisolated public static func definition(for name: MinkIconName) -> MinkIconDefinition {
        MinkIconDefinition.catalogDefinition(for: name)
    }

    nonisolated public static func definition(forCatalogKey key: String) -> MinkIconDefinition? {
        MinkIconName(catalogKey: key).map(definition(for:))
    }

    nonisolated public static func definition(forCustomPathName name: String) -> MinkIconDefinition? {
        MinkIconName(customPathName: name).map(definition(for:))
    }

    /// The Pencil baked rotation for an icon, if any (90° or -90°).
    nonisolated public static func bakedPencilRotation(for name: MinkIconName) -> Int? {
        definition(for: name).bakedPencilRotation
    }
}

private struct MinkIconShape: Shape {
    let definition: MinkIconDefinition

    func path(in rect: CGRect) -> Path {
        definition.path(in: rect) ?? Path()
    }
}

private struct SizingModifier: ViewModifier {
    let size: CGFloat?

    func body(content: Content) -> some View {
        if let size {
            content.frame(width: size, height: size)
        } else {
            content
        }
    }
}

private struct AccessibilityModifier: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label {
            content.accessibilityLabel(Text(label))
        } else {
            content.accessibilityHidden(true)
        }
    }
}
