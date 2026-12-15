import MinkDesignSystem
import MinkFeatures
import MinkShared
import SwiftUI

@MainActor
public struct RootView: View {
    private let backendStatus: String

    public init(backendStatus: String) {
        self.backendStatus = backendStatus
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
