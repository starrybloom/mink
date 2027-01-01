import Foundation
import MinkDesignSystem
import SwiftUI

/// Replaces a session-scoped view once the session it showed has been cleared (#860).
private struct DebugClearedSessionModifier: ViewModifier {
    let controller: DebugController

    func body(content: Content) -> some View {
        if let notice = controller.clearedSession {
            VStack(spacing: 6) {
                MinkIcon(.activity, size: 18, tint: MinkPalette.muted.color)
                Text(ClearedDebugSession.title)
                    .font(MinkTypography.font(for: .control))
                    .foregroundStyle(MinkPalette.ink.color)
                Text(notice.message)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.sub.color)
                    .multilineTextAlignment(.center)
                if let kept = notice.kept {
                    Button("Show \(ClearedDebugSession.name(kept))") {
                        controller.selectSession(sessionID: kept.sessionId)
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("debug.clearedSession.show")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
            .accessibilityIdentifier("debug.clearedSession")
        } else {
            content
        }
    }
}

extension View {
    func showsClearedSession(_ controller: DebugController) -> some View {
        modifier(DebugClearedSessionModifier(controller: controller))
    }
}
