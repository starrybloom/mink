import MinkDesignSystem
import SwiftUI

@MainActor
public struct GitView: View {
    @StateObject private var viewModel = GitViewModel()

    public init() {}

    public var body: some View {
        Form {
            Section("Branch") {
                TextField("Branch name", text: $viewModel.branchName)
                    .onChange(of: viewModel.branchName) { _, _ in viewModel.refresh() }
                Label(
                    viewModel.branchIsValid ? "Valid branch name" : "Invalid branch name",
                    systemImage: viewModel.branchIsValid ? "checkmark.circle" : "xmark.circle"
                )
                .foregroundStyle(viewModel.branchIsValid ? .green : .red)
            }

            Section("Commit summary") {
                TextField("Commit OID", text: $viewModel.commitOID)
                    .onChange(of: viewModel.commitOID) { _, _ in viewModel.refresh() }
                TextField("Subject", text: $viewModel.commitSubject)
                    .onChange(of: viewModel.commitSubject) { _, _ in viewModel.refresh() }
                Text(viewModel.summary.isEmpty ? "—" : viewModel.summary)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }

            Section("Rust backend") {
                Text("TypeScript LSP: \(viewModel.serverCommand)")
                Text("Builtin plugins: \(GitService().builtinPluginCount())")
            }
        }
        .formStyle(.grouped)
        .cornerRadius(MinkTheme.cornerRadius)
    }
}
