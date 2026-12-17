import MinkDesignSystem
import SwiftUI

/// Distinct window-owned recovery surface shown on Home when a picker
/// selection or launch target fails post-dismissal revalidation (`#799`).
@MainActor
public struct FileAccessRecoveryOverlay: View {
    public let failure: FileAccessFailure
    public let onTryAgain: () -> Void
    public let onLocate: () -> Void
    public let onDismiss: () -> Void

    public init(
        failure: FileAccessFailure,
        onTryAgain: @escaping () -> Void,
        onLocate: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.failure = failure
        self.onTryAgain = onTryAgain
        self.onLocate = onLocate
        self.onDismiss = onDismiss
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.black.opacity(0.16))
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    MinkIcon(.triangleAlert, size: 18, tint: MinkPalette.warn.color)
                        .accessibilityHidden(true)
                    Text(failure.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(MinkPalette.homeTextPrimary.color)
                        .accessibilityIdentifier("home.fileAccessRecovery.title")
                }

                Text(failure.message)
                    .font(.system(size: 13))
                    .foregroundStyle(MinkPalette.homeTextSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("home.fileAccessRecovery.message")
                    .accessibilityHint(failure.diagnosticDetail ?? "")

                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel", action: onDismiss)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("home.fileAccessRecovery.cancel")
                    Button(failure.locationActionTitle, action: onLocate)
                        .accessibilityIdentifier("home.fileAccessRecovery.locate")
                    Button("Try Again", action: onTryAgain)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("home.fileAccessRecovery.tryAgain")
                }
            }
            .padding(20)
            .frame(width: failure.status == .permissionDenied ? 480 : 388)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(MinkPalette.homeWindowBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(failure.title). \(failure.message)")
            .accessibilityIdentifier("home.fileAccessRecovery")
        }
    }
}
