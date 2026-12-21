import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem

/// Metrics and section positions for the Pencil `Editor / Method Quick Info`
/// (`rdm8z`, 382×166) and `Editor / Property Quick Info` (`piwD1`, 342×78)
/// popovers.
public struct QuickInfoPopoverLayout: Sendable, Equatable {
    public struct Section: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case parameter
            case returns
            case exceptionType
            case exceptionCondition
        }

        public let kind: Kind
        public let y: CGFloat
        public let itemIndex: Int

        public init(kind: Kind, y: CGFloat, itemIndex: Int) {
            self.kind = kind
            self.y = y
            self.itemIndex = itemIndex
        }
    }

    public static let signatureSize: CGFloat = 13
    public static let bodySize: CGFloat = 12
    public static let methodBaseWidth: CGFloat = 382
    public static let propertyBaseWidth: CGFloat = 342
    public static let maximumWidth: CGFloat = 480
    public static let cornerRadius: CGFloat = 7
    public static let sectionStartY: CGFloat = 60
    public static let rowPitch: CGFloat = 20
    public static let exceptionConditionOffset: CGFloat = 18
    public static let exceptionWithConditionPitch: CGFloat = 38

    public let width: CGFloat
    public let height: CGFloat
    let summaryY: CGFloat
    let labelWidth: CGFloat
    let fileWidth: CGFloat
    public let dividerY: CGFloat?
    public let footerY: CGFloat?
    public let goToDefinitionHintY: CGFloat?
    public let showsMethodSections: Bool
    public let sections: [Section]

    @MainActor
    public static func layout(
        for info: QuickInfo,
        availableWidth: CGFloat = maximumWidth,
        showsGoToDefinitionHint: Bool = false
    ) -> QuickInfoPopoverLayout {
        let signatureFont = MinkTypography.nsFont(size: signatureSize, weight: .medium, family: .monospaced)
        let signatureWidth = MinkTypography.measuredTextWidth(info.signature, font: signatureFont)
        let baseWidth = info.kind == .property ? propertyBaseWidth : methodBaseWidth
        let width = min(max(baseWidth, 41 + ceil(signatureWidth)), maximumWidth, max(120, availableWidth))
        let body = LspPopoverFonts.ui12Regular
        let mono = LspPopoverFonts.mono12Medium
        func extra(_ text: String?, _ font: NSFont, _ width: CGFloat) -> CGFloat {
            guard let text, !text.isEmpty else { return 0 }
            let height = WorkbenchPencilCrispText.wrappedHeight(text, font: font, width: width)
            return max(0, height - ceil(font.ascender - font.descender))
        }
        let summaryY = 30 + extra(info.signature, signatureFont, width - 41)
        let contentEnd = summaryY + extra(info.documentation, body, width - 20)
        let longest = info.parameters.map { ceil(MinkTypography.measuredTextWidth($0.name, font: mono)) }.max() ?? 0
        let labelWidth = min(max(74, longest), width * 0.4)
        let valueWidth = width - 26 - labelWidth
        let fileFont = LspPopoverFonts.ui12Medium
        let fileWidth = min(ceil(MinkTypography.measuredTextWidth(info.sourceLocation?.fileLabel ?? "", font: fileFont)), width * 0.6)

        let hasSummary = !(info.documentation ?? "").isEmpty
        let showsMethodSections = info.kind != .property && info.hasMethodSections

        var sections: [Section] = []
        var currentY = contentEnd + 30
        if showsMethodSections {
            for (index, parameter) in info.parameters.enumerated() {
                sections.append(Section(kind: .parameter, y: currentY, itemIndex: index))
                currentY += rowPitch + max(extra(parameter.name, mono, labelWidth),
                                           extra(parameter.documentation, body, valueWidth))
            }
            if info.returns != nil {
                sections.append(Section(kind: .returns, y: currentY, itemIndex: 0))
                currentY += rowPitch + extra(info.returns, body, valueWidth)
            }
            for (index, exception) in info.exceptions.enumerated() {
                sections.append(Section(kind: .exceptionType, y: currentY, itemIndex: index))
                currentY += extra(exception.type, mono, valueWidth)
                let hasCondition = !(exception.condition ?? "").isEmpty
                if hasCondition {
                    sections.append(Section(
                        kind: .exceptionCondition,
                        y: currentY + exceptionConditionOffset,
                        itemIndex: index
                    ))
                    currentY += exceptionWithConditionPitch + extra(exception.condition, body, valueWidth)
                } else {
                    currentY += rowPitch
                }
            }
        }

        let hasFooter = info.sourceLocation != nil
        let dividerY: CGFloat?
        let footerY: CGFloat?
        let height: CGFloat
        if hasFooter {
            let divider: CGFloat
            if showsMethodSections {
                divider = currentY + 2
            } else if hasSummary {
                divider = contentEnd + 22
            } else {
                divider = summaryY
            }
            let footer = divider + 6
            dividerY = divider
            footerY = footer
            height = footer + 20 + max(extra(info.sourceLocation?.fileLabel, fileFont, fileWidth),
                                       extra(info.sourceLocation?.namespace, body, width - 46 - fileWidth))
        } else {
            dividerY = nil
            footerY = nil
            if showsMethodSections {
                height = currentY + 8
            } else if hasSummary {
                height = contentEnd + 23
            } else {
                height = summaryY + 1
            }
        }

        let hintY: CGFloat?
        let finalHeight: CGFloat
        if showsGoToDefinitionHint {
            hintY = height + 2
            finalHeight = height + 2 + 17
        } else {
            hintY = nil
            finalHeight = height
        }
        return QuickInfoPopoverLayout(
            width: width,
            height: finalHeight,
            summaryY: summaryY,
            labelWidth: labelWidth,
            fileWidth: fileWidth,
            dividerY: dividerY,
            footerY: footerY,
            goToDefinitionHintY: hintY,
            showsMethodSections: showsMethodSections,
            sections: sections
        )
    }
}
