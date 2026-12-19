import Foundation
import MinkLsp

final class LanguageEvents: LanguageListener, Sendable {
    @MainActor private weak var workspace: LanguageWorkspace?

    @MainActor init(workspace: LanguageWorkspace) {
        self.workspace = workspace
    }

    func status(state: String, detail: String, attempt: UInt32, delaySeconds: UInt32) {
        DispatchQueue.main.async { [self] in
            workspace?.receive(self, state: state, detail: detail, attempt: attempt, delay: delaySeconds)
        }
    }

    func diagnostics(path: String, version: Int64, items: [LanguageDiagnostic]) {
        DispatchQueue.main.async { [self] in
            workspace?.receive(self, path: path, version: version, items: items)
        }
    }
}
