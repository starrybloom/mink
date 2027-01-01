import Foundation
import MinkDesignSystem
import SwiftUI

/// Standard input of the viewed process, kept apart from expression evaluation
/// (#542, `Nl05C`/`J7pXe`).
@MainActor
struct DebugApplicationInputView: View {
    @Bindable var controller: DebugController
    /// One row for a short console. The field stays the same view in both layouts,
    /// so resizing keeps its text and focus.
    var compact = false

    var body: some View {
        if let status = controller.applicationInputStatus {
            let available = status.state == .available
            VStack(alignment: .leading, spacing: compact ? 0 : 6) {
                if !compact {
                    Text(title(status))
                        .font(MinkTypography.font(for: .groupHeading))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityAddTraits(.isHeader)
                    Text(available ? "Application Input available" : status.message)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(available ? MinkPalette.link.color : MinkPalette.warn.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("debug.console.applicationInput.status")
                }
                HStack(spacing: 8) {
                    if compact {
                        Text("Application Input")
                            .font(MinkTypography.font(for: .groupHeading))
                            .foregroundStyle(MinkPalette.ink.color)
                            .fixedSize()
                            .help(title(status))
                            .accessibilityLabel(title(status))
                            .accessibilityAddTraits(.isHeader)
                    }
                    TextField(
                        available ? "Line to send to the application" : status.message,
                        text: $controller.applicationInputDraft
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                    .frame(minWidth: 160)
                    .disabled(!available)
                    .onSubmit { controller.sendApplicationInput() }
                    .accessibilityLabel("Application input")
                    .accessibilityIdentifier("debug.console.applicationInput.field")
                    Button("Send Input") { controller.sendApplicationInput() }
                        .buttonStyle(.borderedProminent)
                        // Never squeezed: the field gives up width instead.
                        .fixedSize()
                        .disabled(!controller.canSendApplicationInput)
                        .accessibilityIdentifier("debug.console.applicationInput.send")
                    if compact, let error = controller.applicationInputError {
                        errorLabel(error)
                    }
                }
                if !compact {
                    if let error = controller.applicationInputError {
                        errorLabel(error)
                    }
                    Text(available
                        ? "Return sends one line, including blank lines. Only the selected process receives it."
                        : "Choose an available interactive session to send input; this field cannot send expressions.")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.sub.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .controlSize(compact ? .small : .regular)
            .padding(.horizontal, 10)
            .padding(.vertical, compact ? 4 : 10)
            .onChange(of: controller.applicationInputError) { _, error in
                if let error { AccessibilityNotification.Announcement(error).post() }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("debug.console.applicationInput")
        }
    }

    private func errorLabel(_ error: String) -> some View {
        HStack(spacing: 4) {
            MinkIcon(.triangleAlert, size: 11, tint: MinkPalette.fail.color)
            Text(error)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.fail.color)
                .lineLimit(compact ? 1 : nil)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help(error)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("debug.console.applicationInput.error")
    }

    private func title(_ status: ApplicationInputStatus) -> String {
        var parts = ["Application Input"]
        if let session = controller.activeSession { parts.append(session.processName) }
        if let pid = status.processId { parts.append("PID \(pid)") }
        return parts.joined(separator: " · ")
    }
}
