import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Validation & Controller Helpers (#119)

public enum DebugBreakpointSettingsValidation {
    /// Validates inline breakpoint condition & hit count inputs before saving.
    public static func validate(
        condition: String,
        hitCountOperator: DebugHitCountOperator?,
        hitCountValueText: String
    ) -> String? {
        _ = condition
        let rawHitCount = hitCountValueText.trimmingCharacters(in: .whitespacesAndNewlines)
        if hitCountOperator != nil {
            guard let parsed = UInt32(rawHitCount), parsed > 0 else {
                return "Enter a whole number of 1 or greater for the hit count."
            }
        } else if !rawHitCount.isEmpty {
            return "Choose a hit count operator before entering a hit count."
        }
        return nil
    }

    /// Returns any adapter rejection or warning message attached to the currently
    /// edited breakpoint so it is displayed prominently without degrading.
    @MainActor
    public static func adapterFeedbackMessage(for controller: DebugController) -> String? {
        if let id = controller.editingBreakpointID,
           let record = controller.breakpoints.first(where: { $0.id == id }),
           let message = record.verificationMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty,
           record.verificationState == .rejected || record.verificationState == .warning || record.verificationState == .unbound {
            return message
        }
        if let warning = controller.breakpointWarningMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !warning.isEmpty {
            return warning
        }
        return nil
    }

    /// Resets condition and hit count inputs in the active peek without closing it.
    @MainActor
    public static func clearConditions(in controller: DebugController) {
        controller.editingCondition = ""
        controller.editingHitCountOperator = nil
        controller.editingHitCountValueText = ""
    }
}

// MARK: - Inline Breakpoint Settings Peek (`uTrPd` / `Zx43w`, #119)

/// Non-modal inline peek anchored directly beneath a breakpoint line so
/// surrounding source code remains visible while editing conditions or hit counts.
@MainActor
public struct DebugBreakpointSettingsPeekView: View {
    @Bindable private var controller: DebugController
    public let availableWidth: CGFloat
    public let maxHeight: CGFloat?

    @FocusState private var conditionFieldFocused: Bool
    @State private var formBodyContentHeight: CGFloat = 0

    public static let preferredWidth: CGFloat = 520
    private static let headerFooterChromeHeight: CGFloat = 32 + 42 + 2

    public init(
        controller: DebugController,
        availableWidth: CGFloat = preferredWidth,
        maxHeight: CGFloat? = nil
    ) {
        self.controller = controller
        self.availableWidth = availableWidth
        self.maxHeight = maxHeight
    }

    private var panelWidth: CGFloat {
        max(340, min(Self.preferredWidth, availableWidth - 24))
    }

    private var editedRecord: SessionBreakpoint? {
        guard let id = controller.editingBreakpointID else { return nil }
        return controller.breakpoints.first { $0.id == id }
    }

    private var glyphKind: DebugGutterGlyphKind {
        if let record = editedRecord {
            return DebugGutterOverlayHelpers.glyphKind(
                for: record,
                atLine: controller.editingBreakpointLocation?.line,
                isSessionActive: controller.hasLiveSession
            )
        }
        let hasCond = !controller.editingCondition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.editingHitCountOperator != nil
        return hasCond ? .conditionalVerified : .verified
    }

    private var isConditionalGlyph: Bool {
        if let record = editedRecord {
            return DebugGutterOverlayHelpers.hasConditionOrHitCount(record)
        }
        return !controller.editingCondition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.editingHitCountOperator != nil
    }

    private var locationCaption: String {
        guard let location = controller.editingBreakpointLocation else { return "" }
        let fileName = (location.filePath as NSString).lastPathComponent
        return "\(fileName) : Line \(location.line)"
    }

    private var hasAnyConditionInput: Bool {
        !controller.editingCondition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.editingHitCountOperator != nil
            || !controller.editingHitCountValueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedError: String? {
        if let error = controller.editingBreakpointError?.trimmingCharacters(in: .whitespacesAndNewlines),
           !error.isEmpty {
            return error
        }
        return nil
    }

    private var adapterFeedback: String? {
        DebugBreakpointSettingsValidation.adapterFeedbackMessage(for: controller)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider().overlay(MinkPalette.popoverSeparator.color)
            if let maxHeight {
                let maxBodyHeight = max(0, maxHeight - Self.headerFooterChromeHeight)
                ScrollView(.vertical) {
                    formBody
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > 0, abs(height - formBodyContentHeight) > 0.5 {
                                formBodyContentHeight = height
                            }
                        }
                }
                .frame(height: min(formBodyContentHeight > 0 ? formBodyContentHeight : maxBodyHeight, maxBodyHeight))
            } else {
                formBody
            }
            Divider().overlay(MinkPalette.popoverSeparator.color)
            footerBar
        }
        .frame(width: panelWidth, alignment: .leading)
        // As tall as its content up to maxHeight; only the body scrolls past that.
        .frame(maxHeight: maxHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .clipped()
        .background(MinkPalette.popoverSurface.color)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .shadow(color: .black.opacity(0.24), radius: 10, y: 6)
        .onAppear {
            conditionFieldFocused = true
        }
        .onKeyPress(.escape) {
            controller.dismissBreakpointSettingsPeek()
            return .handled
        }
        .onExitCommand {
            controller.dismissBreakpointSettingsPeek()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Breakpoint Settings, \(locationCaption)")
        .accessibilityIdentifier("debug.bpPeek.container")
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            DebugBreakpointGlyphView(
                kind: glyphKind,
                isConditional: isConditionalGlyph,
                isSessionActive: controller.hasLiveSession,
                size: 12
            )

            Text("Breakpoint Settings")
                .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.popoverTextPrimary.color)

            if !locationCaption.isEmpty {
                Text(locationCaption)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button {
                controller.dismissBreakpointSettingsPeek()
            } label: {
                MinkIcon(.x, size: 13, tint: MinkPalette.popoverTextSecondary.color)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            .accessibilityLabel("Close breakpoint settings")
            .accessibilityIdentifier("debug.bpPeek.close")
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(MinkPalette.bar.color)
    }

    private var formBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Conditional expression (Is true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Condition")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    Text("Is true")
                        .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(MinkPalette.popoverControlSurface.color)
                        )
                }

                TextField("e.g. order.Total > 100 && !order.IsCancelled", text: $controller.editingCondition)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.popoverEditorSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                    .focused($conditionFieldFocused)
                    .onSubmit {
                        controller.saveBreakpointSettings()
                    }
                    .accessibilityLabel("Conditional expression, Is true")
                    .accessibilityIdentifier("debug.bpPeek.conditionField")
            }

            // Hit count operator + value
            VStack(alignment: .leading, spacing: 4) {
                Text("Hit Count")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)

                HStack(spacing: 8) {
                    Picker("Hit Count Operator", selection: $controller.editingHitCountOperator) {
                        Text("None").tag(DebugHitCountOperator?.none)
                        Text("= equals").tag(Optional(DebugHitCountOperator.equal))
                        Text(">= greater than or equal").tag(Optional(DebugHitCountOperator.greaterOrEqual))
                        Text("% multiple of").tag(Optional(DebugHitCountOperator.multipleOf))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 210, alignment: .leading)
                    .accessibilityLabel("Hit Count Operator")
                    .accessibilityIdentifier("debug.bpPeek.hitCountOperator")

                    TextField("Hits (e.g. 5)", text: $controller.editingHitCountValueText)
                        .textFieldStyle(.plain)
                        .font(MinkTypography.font(size: 12.5, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(width: 110)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(MinkPalette.popoverEditorSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                        .onSubmit {
                            controller.saveBreakpointSettings()
                        }
                        .accessibilityLabel("Hit Count Value")
                        .accessibilityIdentifier("debug.bpPeek.hitCountValue")

                    Spacer(minLength: 0)
                }
            }

            // Validation error banner
            if let displayedError {
                errorBanner(message: displayedError, isRejection: true)
                    .accessibilityIdentifier("debug.bpPeek.error")
            }

            // Adapter rejection / warning banner (preserved without degrading to unconditional)
            if let adapterFeedback, adapterFeedback != displayedError {
                errorBanner(
                    message: "Adapter notice: \(adapterFeedback)",
                    isRejection: editedRecord?.verificationState == .rejected
                )
                .accessibilityIdentifier("debug.bpPeek.adapterFeedback")
            }
        }
        .padding(12)
    }

    private func errorBanner(message: String, isRejection: Bool) -> some View {
        HStack(alignment: .top, spacing: 7) {
            MinkIcon(
                .triangleAlert,
                size: 13,
                tint: isRejection ? MinkPalette.fail.color : MinkPalette.warn.color
            )
            .padding(.top, 1)

            Text(message)
                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                .foregroundStyle(isRejection ? MinkPalette.fail.color : MinkPalette.warn.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill((isRejection ? MinkPalette.fail.color : MinkPalette.warn.color).opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder((isRejection ? MinkPalette.fail.color : MinkPalette.warn.color).opacity(0.35), lineWidth: 1)
        )
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                DebugBreakpointSettingsValidation.clearConditions(in: controller)
            } label: {
                Text("Clear Conditions")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(hasAnyConditionInput ? MinkPalette.dialogDestructiveText.color : MinkPalette.checkpointDisabledText.color)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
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
            .disabled(!hasAnyConditionInput)
            .accessibilityLabel("Clear Conditions")
            .accessibilityIdentifier("debug.bpPeek.clear")

            Spacer(minLength: 8)

            Button {
                controller.dismissBreakpointSettingsPeek()
            } label: {
                Text("Close")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.dialogButtonFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("debug.bpPeek.cancel")

            Button {
                controller.saveBreakpointSettings()
            } label: {
                Text("Save")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.onPrimary.color)
                    .padding(.horizontal, 14)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.dialogPrimaryButtonFill.color)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Save Breakpoint Settings")
            .accessibilityIdentifier("debug.bpPeek.save")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(MinkPalette.rail.color)
    }
}
