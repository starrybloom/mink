import MinkDesignSystem
import SwiftUI

/// Transient navigation explanation toast matching the Pencil `Navigation
/// feedback` variants (498×54, rail surface, 1pt line border) (#72, #73, #74, #75).
@MainActor
struct NavigationFeedbackView: View {
    let model: WorkbenchViewModel
    let feedback: NavigationFeedback
    var availableWidth: CGFloat = 514

    private var panelWidth: CGFloat {
        max(240, min(498, availableWidth - 16))
    }

    var body: some View {
        HStack(spacing: 10) {
            MinkIcon(.info, size: 17, tint: MinkPalette.link.color)
                .frame(width: 17, height: 17)
            Text(feedback.message)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                model.dismissNavigationFeedback()
            } label: {
                MinkIcon(.x, size: 15, tint: MinkPalette.sub.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss navigation message")
            .accessibilityIdentifier("navigation.feedback.close")
        }
        .padding(.leading, 13)
        .padding(.trailing, 8)
        .frame(width: panelWidth, height: 54)
        .background(MinkPalette.rail.color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(feedback.message)
        .accessibilityIdentifier("navigation.feedback")
    }
}


/// Hover hint for the toolbar Forward button (`Navigation history` frame,
/// `Forward to <file> · <line>`) (#73).
@MainActor
struct NavigationForwardTooltipView: View {
    let text: String

    private static let font = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)

    var body: some View {
        let width = max(120, ceil(MinkTypography.measuredTextWidth(text, font: Self.font)) + 20)
        WorkbenchLabel(
            text: text,
            x: 10,
            y: 8,
            font: Self.font,
            color: MinkPalette.ink.color,
            width: width - 20,
            lineLimit: 1
        )
        .frame(width: width, height: 32, alignment: .topLeading)
        .background(MinkPalette.rail.color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("navigation.forwardDestination")
    }
}
