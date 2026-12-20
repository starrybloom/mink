import MinkDesignSystem
import MinkFeatures
import MinkRuntime
import SwiftUI

struct WorkspaceTrustSettingsView: View {
    @State private var entries: [TrustedWorkspace]?
    @State private var search = ""
    @State private var selection: TrustedWorkspace?
    @State private var revoking = false
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Trusted workspaces")
                .font(.title2.weight(.semibold))
            Text("Mink can load language services and run build tools in these projects, solutions and folders. Only trust code from sources you know.")
                .foregroundStyle(SettingsTheme.sub.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                MinkIcon(.search, size: 15, tint: SettingsTheme.sub.color)
                TextField("Search by name or path", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("settings.trust.search")
            }
            .padding(9)
            .background(SettingsTheme.cardSurface.color, in: RoundedRectangle(cornerRadius: 6))
            Group {
                if let entries {
                    let matches = entries.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }
                    if matches.isEmpty {
                        VStack(spacing: 10) {
                            MinkIcon(entries.isEmpty ? .shieldCheck : .search, size: 30, tint: SettingsTheme.sub.color)
                            Text(entries.isEmpty ? "No trusted workspaces" : "No matching workspaces")
                                .font(.headline)
                            Text(entries.isEmpty ? "Projects you trust when opening them will appear here." : "Try another name or path.")
                                .foregroundStyle(SettingsTheme.sub.color)
                        }
                        .accessibilityIdentifier("settings.trust.empty")
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(matches, id: \.self) { entry in
                                    row(entry)
                                    Divider()
                                }
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsTheme.cardSurface.color)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsTheme.line.color))
        }
        .padding(26)
        .foregroundStyle(SettingsTheme.ink.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.trust")
        .task(id: revision) {
            let grants = await Task.detached {
                trustedWorkspaces(storageDir: WorkspaceToolsEnvironment.defaultStorageDirectory)
            }.value
            if !Task.isCancelled { entries = grants }
        }
        .onReceive(NotificationCenter.default.publisher(for: WorkspaceToolsController.trustChanged)) { _ in
            revision += 1
        }
        .alert("Revoke workspace trust?", isPresented: Binding(
            get: { selection != nil }, set: { if !$0 { selection = nil } }
        ), presenting: selection) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Revoke Trust", role: .destructive) { revoke(entry) }
        } message: { entry in
            Text("Mink will stop language services and running builds and checks in all windows for this workspace. Open files and unsaved changes will stay intact.\n\n\(entry.path)")
        }
        .alert("Couldn’t save the restriction", isPresented: $failed) {
            Button("OK") {}
        } message: {
            Text("Tools stopped, but trust may return when you reopen the workspace. Check storage permissions and try again.")
        }
    }

    private func row(_ entry: TrustedWorkspace) -> some View {
        let path = entry.path as NSString
        let solution = ["sln", "slnx"].contains(path.pathExtension.lowercased())
        return HStack(spacing: 12) {
            MinkIcon(entry.isProject ? (solution ? .boxes : .fileCode) : .folder,
                     size: 20, tint: SettingsTheme.sidebarIcon.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(path.lastPathComponent).fontWeight(.medium)
                Text(entry.path).font(.caption).foregroundStyle(SettingsTheme.sub.color)
                    .textSelection(.enabled).help(entry.path)
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Revoke Trust…") { selection = entry }
                .disabled(revoking)
                .accessibilityLabel("Revoke trust for \(entry.path)")
        }
        .padding(14)
    }

    private func revoke(_ entry: TrustedWorkspace) {
        revoking = true
        Task {
            let saved = await Task.detached {
                revokeWorkspaceTrust(storageDir: WorkspaceToolsEnvironment.defaultStorageDirectory, entry: entry)
            }.value
            revoking = false
            failed = !saved
            NotificationCenter.default.post(name: WorkspaceToolsController.trustChanged, object: nil)
        }
    }
}
