import SwiftUI

/// Shared two-or-more-way segmented control styled with the Mink segmented
/// track/active tokens.
@MainActor
public struct MinkSegmentedControl<Value: Hashable & Sendable>: View {
    private let options: [MinkSegmentedOption<Value>]
    @Binding private var selection: Value
    private let isEnabled: Bool
    private let state: MinkInteractionState
    private let onSelect: ((Value) -> Void)?

    public init(
        options: [MinkSegmentedOption<Value>],
        selection: Binding<Value>,
        isEnabled: Bool = true,
        state: MinkInteractionState = .ordinary,
        onSelect: ((Value) -> Void)? = nil
    ) {
        self.options = options
        self._selection = selection
        self.isEnabled = isEnabled
        self.state = isEnabled ? state : .disabled
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: MinkMetrics.segmentedActiveInset) {
            ForEach(options) { option in
                segmentButton(for: option)
            }
        }
        .padding(MinkMetrics.segmentedActiveInset)
        .background(
            RoundedRectangle(cornerRadius: MinkMetrics.controlCornerRadius, style: .continuous)
                .fill(MinkPalette.segmentedTrack.color)
        )
        .frame(height: MinkMetrics.segmentedControlHeight)
        .opacity(state.appearance.contentOpacity)
        .accessibilityElement(children: .contain)
    }

    private func segmentButton(for option: MinkSegmentedOption<Value>) -> some View {
        let isSelected = option.value == selection
        let action = MinkControlAction(
            isEnabled: isEnabled && state.allowsActivation
        ) {
            selection = option.value
            onSelect?(option.value)
        }
        return Button {
            action.perform()
        } label: {
            HStack(spacing: 4) {
                if let systemIcon = option.systemIcon {
                    MinkIcon(systemIcon, accessibilityLabel: nil)
                        .frame(width: 13, height: 13)
                }
                Text(option.title)
                    .font(MinkTypography.font(for: .label))
                    .lineLimit(1)
            }
            .foregroundStyle(
                isSelected
                    ? MinkPalette.homeTextPrimary.color
                    : MinkPalette.sub.color
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isSelected {
                    RoundedRectangle(
                        cornerRadius: MinkMetrics.controlCornerRadius - 2,
                        style: .continuous
                    )
                    .fill(MinkPalette.segmentedActive.color)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || !state.allowsActivation)
        .minkFocusRing(
            isFocused: state.showsFocusRing && isSelected,
            isEnabled: isEnabled
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
