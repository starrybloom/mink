import MinkDesignSystem
import SwiftUI

/// Method and property documentation popover matching Pencil `Editor / Method
/// Quick Info` (`rdm8z`, 382×166) and `Editor / Property Quick Info` (`piwD1`,
/// 342×78).
@MainActor
public struct QuickInfoPopoverView: View {
    public let info: QuickInfo
    public let onGoToDefinition: (() -> Void)?

    let layout: QuickInfoPopoverLayout

    public init(info: QuickInfo, onGoToDefinition: (() -> Void)? = nil) {
        self.init(info: info, layout: .layout(for: info), onGoToDefinition: onGoToDefinition)
    }

    init(info: QuickInfo, layout: QuickInfoPopoverLayout, onGoToDefinition: (() -> Void)? = nil) {
        self.layout = layout
        self.info = info
        self.onGoToDefinition = onGoToDefinition
    }

    public static func size(for info: QuickInfo) -> CGSize {
        let layout = QuickInfoPopoverLayout.layout(for: info)
        return CGSize(width: layout.width, height: layout.height)
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: QuickInfoPopoverLayout.cornerRadius, style: .continuous)
                .fill(MinkPalette.rail.color)

            LspSymbolGlyph(
                quickInfoKind: info.kind,
                width: 15,
                height: 15,
                tint: LspSymbolGlyph.tint(for: info.kind)
            )
            .offset(x: 10, y: 9)

            WorkbenchLabel(
                text: info.signature,
                x: 31,
                y: 8,
                font: LspPopoverFonts.mono13Medium,
                color: MinkPalette.ink.color,
                width: layout.width - 41,
                lineLimit: nil
            )

            if let documentation = info.documentation, !documentation.isEmpty {
                WorkbenchLabel(
                    text: documentation,
                    x: 10,
                    y: layout.summaryY,
                    font: LspPopoverFonts.ui12Regular,
                    color: MinkPalette.ink.color,
                    width: layout.width - 20,
                    lineLimit: nil
                )
            }

            if let dividerY = layout.dividerY {
                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: layout.width - 2, height: 1)
                    .offset(x: 1, y: dividerY)
            }

            if layout.showsMethodSections {
                ForEach(Array(layout.sections.enumerated()), id: \.offset) { _, section in
                    sectionView(section, width: layout.width)
                }
            }

            if let footerY = layout.footerY, let source = info.sourceLocation {
                footer(source, y: footerY, width: layout.width)
            }

            if let hintY = layout.goToDefinitionHintY, let onGoToDefinition {
                Button(action: onGoToDefinition) {
                    Text("⌘ Click to Go to Definition")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .offset(x: 10, y: hintY)
                .accessibilityLabel("Go to Definition")
                .accessibilityIdentifier("editor.quickinfo.goToDefinition")
            }

            RoundedRectangle(cornerRadius: QuickInfoPopoverLayout.cornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .frame(width: layout.width, height: layout.height, alignment: .topLeading)
        .clipShape(
            RoundedRectangle(cornerRadius: QuickInfoPopoverLayout.cornerRadius, style: .continuous)
        )
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("editor.quickinfo.popover")
    }

    @ViewBuilder
    private func sectionView(_ section: QuickInfoPopoverLayout.Section, width: CGFloat) -> some View {
        switch section.kind {
        case .parameter:
            if info.parameters.indices.contains(section.itemIndex) {
                let parameter = info.parameters[section.itemIndex]
                WorkbenchLabel(
                    text: parameter.name,
                    x: 10,
                    y: section.y,
                    font: LspPopoverFonts.mono12Medium,
                    color: MinkPalette.link.color,
                    width: layout.labelWidth,
                    lineLimit: nil
                )
                if let description = parameter.documentation, !description.isEmpty {
                    WorkbenchLabel(
                        text: description,
                        x: 16 + layout.labelWidth,
                        y: section.y,
                        font: LspPopoverFonts.ui12Regular,
                        color: MinkPalette.ink.color,
                        width: width - 26 - layout.labelWidth,
                        lineLimit: nil
                    )
                }
            }
        case .returns:
            if let returns = info.returns, !returns.isEmpty {
                WorkbenchLabel(
                    text: "Returns",
                    x: 10,
                    y: section.y,
                    font: LspPopoverFonts.ui12Semibold,
                    color: MinkPalette.sub.color
                )
                WorkbenchLabel(
                    text: returns,
                    x: 16 + layout.labelWidth,
                    y: section.y,
                    font: LspPopoverFonts.ui12Regular,
                    color: MinkPalette.ink.color,
                    width: width - 26 - layout.labelWidth,
                    lineLimit: nil
                )
            }
        case .exceptionType:
            if info.exceptions.indices.contains(section.itemIndex) {
                let exception = info.exceptions[section.itemIndex]
                if section.itemIndex == 0 {
                    WorkbenchLabel(
                        text: "Exceptions",
                        x: 10,
                        y: section.y,
                        font: LspPopoverFonts.ui12Semibold,
                        color: MinkPalette.sub.color
                    )
                }
                WorkbenchLabel(
                    text: exception.type,
                    x: 16 + layout.labelWidth,
                    y: section.y,
                    font: LspPopoverFonts.mono12Medium,
                    color: MinkPalette.link.color,
                    width: width - 26 - layout.labelWidth,
                    lineLimit: nil
                )
            }
        case .exceptionCondition:
            if info.exceptions.indices.contains(section.itemIndex),
               let condition = info.exceptions[section.itemIndex].condition,
               !condition.isEmpty {
                WorkbenchLabel(
                    text: condition,
                    x: 16 + layout.labelWidth,
                    y: section.y,
                    font: LspPopoverFonts.ui12Regular,
                    color: MinkPalette.ink.color,
                    width: width - 26 - layout.labelWidth,
                    lineLimit: nil
                )
            }
        }
    }

    @ViewBuilder
    private func footer(
        _ source: QuickInfo.SourceLocation,
        y: CGFloat,
        width: CGFloat
    ) -> some View {
        let linkFont = LspPopoverFonts.ui12Medium
        let linkLabel = source.fileLabel
        let linkWidth = layout.fileWidth
        let iconX = width - 22
        let linkX = max(10, iconX - 6 - linkWidth)
        let namespaceWidth = max(0, linkX - 18)

        WorkbenchLabel(
            text: source.namespace,
            x: 10,
            y: y,
            font: LspPopoverFonts.ui12Regular,
            color: MinkPalette.sub.color,
            width: namespaceWidth,
            lineLimit: nil
        )
        WorkbenchLabel(
            text: linkLabel,
            x: linkX,
            y: y,
            font: linkFont,
            color: MinkPalette.link.color,
            width: linkWidth,
            lineLimit: nil
        )
        WorkbenchIcon(
            .arrowUpRight,
            x: iconX,
            y: y + 1,
            width: 12,
            height: 12,
            tint: MinkPalette.link.color
        )

        if let onGoToDefinition {
            Button(action: onGoToDefinition) {
                Color.clear
                    .frame(width: linkWidth + 22, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: linkX - 4, y: y - 2)
            .accessibilityLabel("Go to definition: \(linkLabel)")
            .accessibilityIdentifier("editor.quickinfo.source")
        }
    }

    private var accessibilitySummary: String {
        var parts: [String] = [info.signature]
        if let documentation = info.documentation, !documentation.isEmpty {
            parts.append(documentation)
        }
        if let footer = info.sourceFooterText {
            parts.append(footer)
        }
        return parts.joined(separator: ". ")
    }
}

/// Compact ⌘+Hover Go to Definition card matching Pencil `Mink — Go to Definition`
/// (`yoJCC` Dark / `u2JzuI` Light, `TElb2`/`BAJ7t`: cornerRadius 5, padding 6×9, gap 3).
@MainActor
public struct DefinitionHoverPopoverView: View {
    public let signature: String
    public let destination: String?
    public let onGoToDefinition: (() -> Void)?

    public init(
        signature: String,
        destination: String?,
        onGoToDefinition: (() -> Void)? = nil
    ) {
        self.signature = signature
        self.destination = destination
        self.onGoToDefinition = onGoToDefinition
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(signature)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.code.color)
                .lineLimit(1)
                .truncationMode(.tail)

            if let destination, !destination.isEmpty {
                Text(destination)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Button {
                onGoToDefinition?()
            } label: {
                Text("⌘ Click to Go to Definition")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Go to Definition")
            .accessibilityIdentifier("editor.quickinfo.goToDefinition")
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 9)
        .frame(maxWidth: 480, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            MinkPalette.rail.color,
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("editor.quickinfo.definitionHover")
    }
}
