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
    public let dividerY: CGFloat?
    public let footerY: CGFloat?
    public let showsMethodSections: Bool
    public let sections: [Section]

    public static func layout(for info: QuickInfo) -> QuickInfoPopoverLayout {
        let signatureFont = MinkTypography.nsFont(size: signatureSize, weight: .medium, family: .monospaced)
        let signatureWidth = MinkTypography.measuredTextWidth(info.signature, font: signatureFont)
        let baseWidth = info.kind == .property ? propertyBaseWidth : methodBaseWidth
        let width = min(max(baseWidth, 31 + signatureWidth + 10), maximumWidth)

        let hasSummary = !(info.documentation ?? "").isEmpty
        let showsMethodSections = info.kind != .property && info.hasMethodSections

        var sections: [Section] = []
        var currentY = sectionStartY
        if showsMethodSections {
            for (index, _) in info.parameters.enumerated() {
                sections.append(Section(kind: .parameter, y: currentY, itemIndex: index))
                currentY += rowPitch
            }
            if info.returns != nil {
                sections.append(Section(kind: .returns, y: currentY, itemIndex: 0))
                currentY += rowPitch
            }
            for (index, exception) in info.exceptions.enumerated() {
                sections.append(Section(kind: .exceptionType, y: currentY, itemIndex: index))
                let hasCondition = !(exception.condition ?? "").isEmpty
                if hasCondition {
                    sections.append(Section(
                        kind: .exceptionCondition,
                        y: currentY + exceptionConditionOffset,
                        itemIndex: index
                    ))
                    currentY += exceptionWithConditionPitch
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
                divider = 52
            } else {
                divider = 30
            }
            let footer = divider + 6
            dividerY = divider
            footerY = footer
            height = footer + 20
        } else {
            dividerY = nil
            footerY = nil
            if showsMethodSections {
                height = currentY + 8
            } else if hasSummary {
                height = 53
            } else {
                height = 31
            }
        }

        return QuickInfoPopoverLayout(
            width: width,
            height: height,
            dividerY: dividerY,
            footerY: footerY,
            showsMethodSections: showsMethodSections,
            sections: sections
        )
    }
}
