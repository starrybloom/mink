import MinkDesignSystem
import MinkFeatures
import MinkShared
import SwiftUI

@MainActor
public struct RootView: View {
    private let backendStatus: String
    private let eventMessage: String?

    public init(backendStatus: String, eventMessage: String? = nil) {
        self.backendStatus = backendStatus
        self.eventMessage = eventMessage
    }

    public var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Text(MinkAppInfo.name)
                    .font(.largeTitle.bold())
                Text(MinkAppInfo.tagline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Label(backendStatus, systemImage: "cpu")
                    .font(.footnote)
                    .textSelection(.enabled)
                if let eventMessage {
                    Label(eventMessage, systemImage: "bell")
                        .font(.footnote)
                        .textSelection(.enabled)
                        .transition(.opacity)
                }
                Spacer()
            }
            .padding()
            .background(MinkTheme.sidebar)
        } detail: {
            GitView()
                .padding()
        }
        .frame(minWidth: 720, minHeight: 480)
    }
}
