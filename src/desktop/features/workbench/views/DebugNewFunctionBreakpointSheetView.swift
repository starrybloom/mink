import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Validation & Capability Helpers (#120)

public enum DebugFunctionBreakpointValidation {
    /// Validates a function breakpoint signature (`Namespace.Type.Method`,
    /// `Type.Method`, or `Method`).
    public static func validate(functionName: String) -> String? {
        let trimmed = functionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Enter a function name (e.g. Namespace.Type.Method, Type.Method, or Method)."
        }
        return nil
    }

    /// Returns `true` when an active debug session explicitly reports that its
    /// adapter does not support function breakpoints.
    @MainActor
    public static func isUnsupportedByActiveSession(_ controller: DebugController) -> Bool {
        guard let session = controller.activeSession else { return false }
        return !session.functionBreakpointsSupported
    }
}

// MARK: - New Function Breakpoint Sheet (`ef1GK` / `udSMR`, #120)

/// Modal dialog for adding a function breakpoint (`⌃⌘B` or Breakpoints `+`).
@MainActor
public struct DebugNewFunctionBreakpointSheetView: View {
    @Bindable private var controller: DebugController
    public let presentsBackdrop: Bool

    @FocusState private var functionNameFocused: Bool

    public init(controller: DebugController, presentsBackdrop: Bool = true) {
        self.controller = controller
        self.presentsBackdrop = presentsBackdrop
    }

    private var isUnsupportedByAdapter: Bool {
        DebugFunctionBreakpointValidation.isUnsupportedByActiveSession(controller)
    }

    private var trimmedFunctionName: String {
        controller.newFunctionBreakpointName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        if controller.isNewFunctionBreakpointOpen {
            Group {
                if presentsBackdrop {
                    ZStack {
                        Rectangle()
                            .fill(MinkPalette.dialogScrim.color)
                            .ignoresSafeArea()
                            .onTapGesture {
                                controller.dismissNewFunctionBreakpointSheet()
                            }
                            .accessibilityHidden(true)

                        dialogCard
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    dialogCard
                }
            }
            .onExitCommand {
                controller.dismissNewFunctionBreakpointSheet()
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("debug.funcBp.sheet")
        }
    }

    private var dialogCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(.squareFunction, size: 18, tint: MinkPalette.breakpointFill.color)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text("New Function Breakpoint")
                        .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityIdentifier("debug.funcBp.title")

                    Text("Break whenever a matching .NET method is invoked.")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                }

                Spacer(minLength: 8)

                Button {
                    controller.dismissNewFunctionBreakpointSheet()
                } label: {
                    MinkIcon(.x, size: 14, tint: MinkPalette.sub.color)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("debug.funcBp.close")
            }

            // Unsupported adapter warning banner
            if isUnsupportedByAdapter {
                HStack(alignment: .top, spacing: 8) {
                    MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.warn.color)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Function breakpoints are not supported by the active adapter")
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .foregroundStyle(MinkPalette.warn.color)
                        Text("You can still save this breakpoint; it will remain pending until a supporting debug adapter attaches.")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.warn.color.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.warn.color.opacity(0.35), lineWidth: 1)
                )
                .accessibilityIdentifier("debug.funcBp.unsupportedNotice")
            }

            // Function name field
            VStack(alignment: .leading, spacing: 5) {
                Text("Function Name")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)

                TextField("Namespace.Type.Method", text: $controller.newFunctionBreakpointName)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.popoverEditorSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                    .focused($functionNameFocused)
                    .onSubmit {
                        controller.submitNewFunctionBreakpoint()
                    }
                    .accessibilityLabel("Function Name")
                    .accessibilityIdentifier("debug.funcBp.nameField")

                Text("Accepts Namespace.Type.Method, Type.Method, or Method.")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            }

            // Optional condition field
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Condition")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                    Text("Optional")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                }

                TextField("e.g. amount > 0", text: $controller.newFunctionBreakpointCondition)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.popoverEditorSurface.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                    .onSubmit {
                        controller.submitNewFunctionBreakpoint()
                    }
                    .accessibilityLabel("Optional Condition")
                    .accessibilityIdentifier("debug.funcBp.conditionField")
            }

            // Validation error
            if let error = controller.newFunctionBreakpointError?.trimmingCharacters(in: .whitespacesAndNewlines),
               !error.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    MinkIcon(.triangleAlert, size: 13, tint: MinkPalette.fail.color)
                        .padding(.top, 1)
                    Text(error)
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.fail.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.fail.color.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.fail.color.opacity(0.35), lineWidth: 1)
                )
                .accessibilityIdentifier("debug.funcBp.error")
            }

            // Action footer
            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button {
                    controller.dismissNewFunctionBreakpointSheet()
                } label: {
                    Text("Cancel")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.dialogButtonFill.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("debug.funcBp.cancel")

                Button {
                    controller.submitNewFunctionBreakpoint()
                } label: {
                    Text("Add Breakpoint")
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.onPrimary.color)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.dialogPrimaryButtonFill.color.opacity(trimmedFunctionName.isEmpty ? 0.55 : 1))
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Add Breakpoint")
                .accessibilityIdentifier("debug.funcBp.submit")
            }
        }
        .padding(18)
        .frame(width: 440)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
                .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .onAppear {
            functionNameFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.funcBp.card")
    }
}
