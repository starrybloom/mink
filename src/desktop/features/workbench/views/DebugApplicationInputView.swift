import Foundation
import MinkDesignSystem
import SwiftUI

/// Standard input of the viewed process, kept apart from expression evaluation
/// (#542, `Nl05C`/`J7pXe`).
@MainActor
struct DebugApplicationInputView: View {
    @Bindable var controller: DebugController

    var body: some View {
        if let status = controller.applicationInputStatus {
            let available = status.state == .available
            VStack(alignment: .leading, spacing: 6) {
                Text(title(status))
                    .font(MinkTypography.font(for: .groupHeading))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityAddTraits(.isHeader)
                Text(available ? "Application Input available" : status.message)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(available ? MinkPalette.link.color : MinkPalette.warn.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("debug.console.applicationInput.status")
                HStack(spacing: 8) {
                    TextField(
                        available ? "Line to send to the application" : status.message,
                        text: $controller.applicationInputDraft
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                    .disabled(!available)
                    .onSubmit { controller.sendApplicationInput() }
                    .accessibilityLabel("Application input")
                    .accessibilityIdentifier("debug.console.applicationInput.field")
                    Button("Send Input") { controller.sendApplicationInput() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!controller.canSendApplicationInput)
                        .accessibilityIdentifier("debug.console.applicationInput.send")
                }
                if let error = controller.applicationInputError {
                    Text(error)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.fail.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("debug.console.applicationInput.error")
                }
                Text(available
                    ? "Return sends one line, including blank lines. Only the selected process receives it."
                    : "Choose an available interactive session to send input; this field cannot send expressions.")
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("debug.console.applicationInput")
        }
    }

    private func title(_ status: ApplicationInputStatus) -> String {
        var parts = ["Application Input"]
        if let session = controller.activeSession { parts.append(session.processName) }
        if let pid = status.processId { parts.append("PID \(pid)") }
        return parts.joined(separator: " · ")
    }
}
