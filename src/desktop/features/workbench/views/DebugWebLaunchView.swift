import Foundation
import MinkDesignSystem
import SwiftUI

/// Browser launch and HTTPS certificate recovery for a web launch (#825,
/// `FYBjo`, `QQvtU`, `aM7cQ`, `rWcS0`, `dC52k`, `dmnNi`).
@MainActor
struct DebugWebLaunchView: View {
    let controller: DebugController
    /// On a short panel the card folds into one row so output stays visible (#1013).
    var compact = false
    var isExpanded: Binding<Bool> = .constant(false)

    var body: some View {
        if compact, !isExpanded.wrappedValue, let state = controller.webLaunch {
            summaryRow(state)
        } else if let state = controller.webLaunch {
            let tint = tint(state.phase)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(MinkTypography.font(for: .groupHeading))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text(phaseLabel(state.phase))
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(tint ?? MinkPalette.sub.color)
                    if compact { disclosureButton }
                }
                if let facts = facts(state) {
                    Text(facts)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.sub.color)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(heading(state))
                    .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                    .foregroundStyle(tint ?? MinkPalette.ink.color)
                Text(state.message)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let command = state.recoveryCommand {
                    recovery(command)
                } else if Self.offersCheckAgain(state) {
                    checkAgainButton
                }
            }
            .padding(10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("debug.console.webLaunch")
            .onChange(of: state.phase) { _, _ in
                AccessibilityNotification.Announcement("\(heading(state)). \(state.message)").post()
            }
        }
    }

    private func summaryRow(_ state: DebugWebLaunchSnapshot) -> some View {
        HStack(spacing: 8) {
            Text(heading(state))
                .font(MinkTypography.font(for: .label))
                .foregroundStyle(tint(state.phase) ?? MinkPalette.ink.color)
                .lineLimit(1)
                .help(state.message)
            Spacer(minLength: 8)
            if state.recoveryCommand == nil, Self.offersCheckAgain(state) { checkAgainButton }
            disclosureButton
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.console.webLaunch")
        .onChange(of: state.phase) { _, _ in
            AccessibilityNotification.Announcement("\(heading(state)). \(state.message)").post()
        }
    }

    private var disclosureButton: some View {
        Button(isExpanded.wrappedValue ? "Hide Details" : "Show Details") {
            isExpanded.wrappedValue.toggle()
        }
        .buttonStyle(.link)
        .font(MinkTypography.font(for: .meta))
        .accessibilityIdentifier("debug.console.webLaunch.disclosure")
    }

    /// A certificate check that could not finish has no command to run, only a retry (#1014).
    static func offersCheckAgain(_ state: DebugWebLaunchSnapshot) -> Bool {
        guard state.phase == .failed, !state.message.contains("ended before") else { return false }
        return state.message.localizedCaseInsensitiveContains("certificate")
            || state.message.contains("dev-certs")
    }

    private var checkAgainButton: some View {
        Button("Check Again") { controller.recheckWebLaunchCertificate() }
            .buttonStyle(.borderedProminent)
            .disabled(controller.isRecheckingWebCertificate)
            .accessibilityIdentifier("debug.console.webLaunch.checkAgain")
    }

    @ViewBuilder
    private func recovery(_ command: String) -> some View {
        Text(command)
            .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(MinkPalette.canvas.color))
        Text("Run this command deliberately; macOS may ask you to confirm trust. "
            + "Mink does not change certificate trust automatically.")
            .font(MinkTypography.font(for: .meta))
            .foregroundStyle(MinkPalette.sub.color)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Button("Copy Command") { DebugVariableTreeSupport.copyToPasteboard(command) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("debug.console.webLaunch.copy")
            checkAgainButton
        }
    }

    private var title: String {
        var parts = ["Web debugging"]
        if let session = controller.activeSession { parts.append(session.projectName) }
        if let profile = controller.webLaunchRequest?.profileName { parts.append(profile) }
        return parts.joined(separator: " · ")
    }

    private func facts(_ state: DebugWebLaunchSnapshot) -> String? {
        var lines: [String] = []
        if let request = controller.webLaunchRequest {
            var profile: [String] = []
            if let url = request.applicationUrl { profile.append("applicationUrl  \(url)") }
            if let url = request.launchUrl { profile.append("launchUrl  \(url)") }
            profile.append("launchBrowser  \(request.launchBrowser)")
            lines.append(profile.joined(separator: "     "))
        }
        if let url = state.url { lines.append("Resolved destination  \(url)") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func phaseLabel(_ phase: DebugWebLaunchPhase) -> String {
        switch phase {
        case .waiting: "waiting"
        case .opened: "opened"
        case .disabled: "disabled"
        case .failed: "failed"
        case .untrustedCertificate: "untrusted"
        case .missingCertificate: "missing"
        }
    }

    private func heading(_ state: DebugWebLaunchSnapshot) -> String {
        switch state.phase {
        case .waiting: "Waiting for the web app to listen"
        case .opened: "Browser opened"
        case .disabled: "Automatic browser launch is off"
        case .untrustedCertificate: "HTTPS development certificate is not trusted"
        case .missingCertificate: "HTTPS development certificate is missing"
        // Failure covers more than startup, so the message decides the heading.
        case .failed:
            state.message.contains("ended before") ? "The web app did not start" : "Browser launch failed"
        }
    }

    private func tint(_ phase: DebugWebLaunchPhase) -> Color? {
        switch phase {
        case .failed: MinkPalette.fail.color
        case .untrustedCertificate, .missingCertificate: MinkPalette.warn.color
        case .waiting, .opened, .disabled: nil
        }
    }
}
