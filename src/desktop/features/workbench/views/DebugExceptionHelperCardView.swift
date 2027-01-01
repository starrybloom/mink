import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Presentation Helpers (#819, #121, #142)

public struct DebugDisplayedExceptionSummary: Sendable, Equatable {
    public let label: String
    public let typeName: String
    public let message: String
    public let detail: String?
    public let variablesReference: UInt64
    public let isInner: Bool
}

public enum DebugExceptionHelperPresentation {
    /// Returns `true` when the break status describes an unhandled exception.
    public static func isUnhandled(breakStatus: String) -> Bool {
        breakStatus.localizedCaseInsensitiveContains("unhandled")
    }

    /// Maps backend break status to the Exception Helper header title.
    public static func headerTitle(for breakStatus: String) -> String {
        isUnhandled(breakStatus: breakStatus) ? "Exception Unhandled" : "Exception Thrown"
    }

    /// Resolves the currently displayed outer or inner exception summary.
    public static func displayedException(
        helper: ExceptionHelperInfo,
        selectedInnerIndex: Int?
    ) -> DebugDisplayedExceptionSummary {
        if let idx = selectedInnerIndex, helper.innerExceptions.indices.contains(idx) {
            let inner = helper.innerExceptions[idx]
            return DebugDisplayedExceptionSummary(
                label: "Inner Exception \(idx + 1)",
                typeName: inner.exceptionType,
                message: inner.message,
                detail: inner.stackTrace,
                variablesReference: inner.variablesReference,
                isInner: true
            )
        }
        return DebugDisplayedExceptionSummary(
            label: "Outer Exception",
            typeName: helper.exceptionType,
            message: helper.message,
            detail: helper.failureDetail,
            variablesReference: helper.exceptionVariablesRef,
            isInner: false
        )
    }
}

/// As tall as its content up to `maxHeight`; a scroll view inside gets the capped height.
private nonisolated struct DebugCappedHeightLayout: Layout {
    let maxHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, maxHeight ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// MARK: - Inline Exception Helper Card (`ZrxJJ` / `NrGoF`, #819, #121, #142)

/// Non-modal floating card anchored beside the exception throwing line.
@MainActor
public struct DebugExceptionHelperCardView: View {
    @Bindable private var controller: DebugController
    public let helper: ExceptionHelperInfo
    public let onCopyDetails: ((String) -> Void)?
    public let maxHeight: CGFloat?

    @State private var isDetailsExpanded = false
    @State private var isSettingsExpanded = false
    @State private var didCopyDetails = false
    @State private var stackTraceContentHeight: CGFloat = 0
    /// Height of everything but the stack trace, measured once the card is laid out.
    @State private var chromeHeight = Self.nonStackChromeHeight

    public static let preferredWidth: CGFloat = 460
    static let copyConfirmationDuration: Duration = .seconds(2)
    private static let nonStackChromeHeight: CGFloat = 240
    /// The header row and its divider.
    private static let headerHeight: CGFloat = 35

    public init(
        controller: DebugController,
        helper: ExceptionHelperInfo,
        maxHeight: CGFloat? = nil,
        onCopyDetails: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.helper = helper
        self.maxHeight = maxHeight
        self.onCopyDetails = onCopyDetails
    }

    private var displayed: DebugDisplayedExceptionSummary {
        DebugExceptionHelperPresentation.displayedException(
            helper: helper,
            selectedInnerIndex: controller.selectedInnerExceptionIndex
        )
    }

    private var isUnhandled: Bool {
        DebugExceptionHelperPresentation.isUnhandled(breakStatus: helper.breakStatus)
    }

    private var headerTitle: String {
        DebugExceptionHelperPresentation.headerTitle(for: helper.breakStatus)
    }

    private var canNavigatePrevious: Bool {
        controller.selectedInnerExceptionIndex != nil
    }

    private var canNavigateNext: Bool {
        guard !helper.innerExceptions.isEmpty else { return false }
        guard let idx = controller.selectedInnerExceptionIndex else { return true }
        return idx + 1 < helper.innerExceptions.count
    }

    /// The stack trace takes what the other sections leave of `maxHeight`.
    private var stackViewportHeight: CGFloat? {
        maxHeight.map { max(44, $0 - chromeHeight) }
    }

    private var stackHeight: CGFloat? {
        stackViewportHeight.map {
            min(stackTraceContentHeight > 0 ? stackTraceContentHeight : min($0, 120), $0)
        }
    }

    private var hasDetail: Bool {
        !(displayed.detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
            Divider().overlay(MinkPalette.popoverSeparator.color)

            // Where even the shortest stack trace leaves too little room, the rows scroll
            // under the header so none is cut off (#868).
            DebugCappedHeightLayout(maxHeight: maxHeight.map { max(44, $0 - Self.headerHeight) }) {
                ScrollView(.vertical) {
                    detailSections
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            guard hasDetail, let stackHeight else { return }
                            let chrome = height + Self.headerHeight - stackHeight
                            if chrome > 0, abs(chrome - chromeHeight) > 0.5 {
                                chromeHeight = chrome
                            }
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(width: Self.preferredWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(MinkPalette.popoverSurface.color)
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(DebugOverlayPalette.exceptionLineEdge.color.opacity(0.65), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .shadow(color: .black.opacity(0.26), radius: 12, y: 6)
        .onExitCommand {
            controller.dismissExceptionHelper()
        }
        .task(id: didCopyDetails) {
            guard didCopyDetails else { return }
            try? await Task.sleep(for: Self.copyConfirmationDuration)
            if !Task.isCancelled { didCopyDetails = false }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(headerTitle), \(displayed.typeName)")
        .accessibilityIdentifier("debug.exceptionHelper.card")
    }

    private var detailSections: some View {
        VStack(alignment: .leading, spacing: 0) {
            messageBodySection

            if !helper.innerExceptions.isEmpty {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                innerChainSection
            }

            Divider().overlay(MinkPalette.popoverSeparator.color)
            quickActionsSection

            Divider().overlay(MinkPalette.popoverSeparator.color)
            viewDetailsSection

            Divider().overlay(MinkPalette.popoverSeparator.color)
            exceptionSettingsSection
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(DebugOverlayPalette.exceptionBadgeFill.color)
                    .frame(width: 18, height: 18)
                DebugExceptionBoltShape()
                    .fill(Color.white)
                    .frame(width: 12, height: 12)
            }
            .accessibilityHidden(true)

            Text(headerTitle)
                .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                .foregroundStyle(isUnhandled ? MinkPalette.fail.color : MinkPalette.warn.color)
                .accessibilityIdentifier("debug.exceptionHelper.status")

            if displayed.isInner {
                Text(displayed.label)
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.popoverControlSurface.color)
                    )
            }

            Spacer(minLength: 6)

            Button {
                controller.dismissExceptionHelper()
            } label: {
                MinkIcon(.x, size: 13, tint: MinkPalette.popoverTextSecondary.color)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss Exception Helper (Esc)")
            .accessibilityLabel("Dismiss Exception Helper")
            .accessibilityIdentifier("debug.exceptionHelper.close")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight - 1)
        .background(DebugOverlayPalette.exceptionHeaderFill.color)
    }

    // MARK: - Exception Type, Message & Failure Detail

    private var messageBodySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(displayed.typeName)
                .font(MinkTypography.font(size: 13, weight: .semibold, family: .monospaced))
                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                .textSelection(.enabled)
                .accessibilityIdentifier("debug.exceptionHelper.type")

            if !displayed.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(displayed.message)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("debug.exceptionHelper.message")
            }

            if let detail = displayed.detail?.trimmingCharacters(in: .whitespacesAndNewlines),
               !detail.isEmpty {
                ScrollView(.vertical) {
                    Text(detail)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > 0, abs(height - stackTraceContentHeight) > 0.5 {
                                stackTraceContentHeight = height
                            }
                        }
                        .accessibilityIdentifier("debug.exceptionHelper.failureDetail")
                }
                .frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
                .frame(height: stackHeight)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.console.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.popoverSeparator.color, lineWidth: 1)
                )
                .accessibilityIdentifier("debug.exceptionHelper.stackTrace")
            }
        }
        .padding(12)
    }

    // MARK: - Inner Exception Chain

    private var innerChainSection: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    chainChip(title: "Outer", index: nil, identifier: "debug.exceptionHelper.inner.outer")
                    ForEach(Array(helper.innerExceptions.enumerated()), id: \.offset) { index, _ in
                        chainChip(
                            title: "Inner Exception \(index + 1)",
                            index: index,
                            identifier: "debug.exceptionHelper.inner.\(index)"
                        )
                    }
                }
            }

            HStack(spacing: 2) {
                Button {
                    navigatePreviousInner()
                } label: {
                    MinkIcon(.chevronLeft, size: 12, tint: canNavigatePrevious ? MinkPalette.popoverTextPrimary.color : MinkPalette.checkpointDisabledText.color)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canNavigatePrevious)
                .help("Previous exception in chain")
                .accessibilityLabel("Previous exception")
                .accessibilityIdentifier("debug.exceptionHelper.innerPrev")

                Button {
                    navigateNextInner()
                } label: {
                    MinkIcon(.chevronRight, size: 12, tint: canNavigateNext ? MinkPalette.popoverTextPrimary.color : MinkPalette.checkpointDisabledText.color)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canNavigateNext)
                .help("Next inner exception")
                .accessibilityLabel("Next inner exception")
                .accessibilityIdentifier("debug.exceptionHelper.innerNext")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MinkPalette.rail.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.exceptionHelper.innerNav")
    }

    private func chainChip(title: String, index: Int?, identifier: String) -> some View {
        let isSelected = controller.selectedInnerExceptionIndex == index
        return Button {
            controller.selectedInnerExceptionIndex = index
            if isDetailsExpanded {
                expandActiveExceptionDetailsIfNeeded()
            }
        } label: {
            Text(title)
                .font(MinkTypography.font(size: 11, weight: isSelected ? .semibold : .medium, family: .ui))
                .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.popoverTextSecondary.color)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isSelected ? MinkPalette.selection.color : MinkPalette.popoverControlSurface.color)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Quick Actions

    private var quickActionsSection: some View {
        HStack(spacing: 8) {
            quickActionButton(
                icon: .copy,
                title: didCopyDetails ? "Copied Details" : "Copy Details",
                tint: MinkPalette.popoverTextPrimary.color,
                identifier: "debug.exceptionHelper.copyDetails"
            ) {
                let text = controller.formattedExceptionDetailsText()
                if let onCopyDetails {
                    onCopyDetails(text)
                } else {
                    DebugCompactVariableTreeHelpers.copyToPasteboard(text)
                }
                didCopyDetails = true
            }

            quickActionButton(
                icon: .eye,
                title: "Add Watch",
                tint: MinkPalette.popoverTextPrimary.color,
                identifier: "debug.exceptionHelper.addWatch"
            ) {
                controller.addWatch("$exception")
            }

            Spacer(minLength: 4)

            Button {
                controller.prepareAIContextFromException()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(.wandSparkles, size: 12, tint: MinkPalette.link.color)
                    Text("Analyze with AI")
                        .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.link.color.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.link.color.opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Review and send exception context to AI assistant")
            .accessibilityLabel("Analyze with AI")
            .accessibilityIdentifier("debug.exceptionHelper.analyzeAI")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func quickActionButton(
        icon: MinkIconName,
        title: String,
        tint: Color,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                MinkIcon(icon, size: 11.5, tint: MinkPalette.popoverTextSecondary.color)
                Text(title)
                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.popoverControlSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - View Details Object Inspector

    private var viewDetailsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isDetailsExpanded.toggle()
                if isDetailsExpanded {
                    expandActiveExceptionDetailsIfNeeded()
                }
            } label: {
                HStack(spacing: 6) {
                    MinkIcon(
                        isDetailsExpanded ? .chevronDown : .chevronRight,
                        size: 11,
                        tint: MinkPalette.popoverTextSecondary.color
                    )
                    Text("View Details")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("View Details")
            .accessibilityIdentifier("debug.exceptionHelper.viewDetails")

            if isDetailsExpanded {
                let ref = displayed.variablesReference
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        if ref == 0 {
                            Text("Exception object details are unavailable for this stop.")
                                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                                .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                                .padding(8)
                        } else if let error = controller.variableExpansionErrors[ref] {
                            Text(error)
                                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                                .foregroundStyle(MinkPalette.fail.color)
                                .padding(8)
                        } else if let children = controller.expandedVariableChildren[ref] {
                            DebugCompactVariableRowsView(
                                controller: controller,
                                nodes: children,
                                parentReference: ref,
                                ancestors: [ref],
                                depth: 0,
                                allowInlineEdit: false,
                                accessibilityPrefix: "debug.exceptionHelper.detail"
                            )
                        } else if controller.expandingVariableRefs.contains(ref) {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Loading exception members…")
                                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                                    .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                            }
                            .padding(8)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .frame(maxHeight: 190)
            }
        }
    }

    // MARK: - Exception Settings

    private var exceptionSettingsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isSettingsExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    MinkIcon(
                        isSettingsExpanded ? .chevronDown : .chevronRight,
                        size: 11,
                        tint: MinkPalette.popoverTextSecondary.color
                    )
                    Text("Exception Settings")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Exception Settings")
            .accessibilityIdentifier("debug.exceptionHelper.settingsToggle")

            if isSettingsExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: Binding(
                        get: { helper.breakWhenThrownEnabled },
                        set: { _ in controller.toggleBreakWhenActiveExceptionThrown() }
                    )) {
                        Text("Break when this exception type is thrown")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!(DebugExceptionSettingsSupport.canToggleThrown(controller.exceptionCapabilities)
                        && DebugExceptionSettingsSupport.canTogglePerType(controller.exceptionCapabilities)))
                    .accessibilityIdentifier("debug.exceptionHelper.breakWhenThrown")

                    if let caps = controller.exceptionCapabilities, caps.isKnown, !caps.supportsPerTypeFilters,
                       !caps.explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(caps.explanation)
                            .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
        .background(MinkPalette.rail.color.opacity(0.6))
    }

    // MARK: - Helpers

    private func navigatePreviousInner() {
        guard let idx = controller.selectedInnerExceptionIndex else { return }
        controller.selectedInnerExceptionIndex = idx > 0 ? idx - 1 : nil
        if isDetailsExpanded { expandActiveExceptionDetailsIfNeeded() }
    }

    private func navigateNextInner() {
        guard !helper.innerExceptions.isEmpty else { return }
        if let idx = controller.selectedInnerExceptionIndex {
            if idx + 1 < helper.innerExceptions.count {
                controller.selectedInnerExceptionIndex = idx + 1
            }
        } else {
            controller.selectedInnerExceptionIndex = 0
        }
        if isDetailsExpanded { expandActiveExceptionDetailsIfNeeded() }
    }

    private func expandActiveExceptionDetailsIfNeeded() {
        let ref = displayed.variablesReference
        guard ref != 0 else { return }
        if controller.expandedVariableChildren[ref] == nil {
            controller.expandVariable(reference: ref, ancestors: [])
        }
    }
}
