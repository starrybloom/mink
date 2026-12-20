import Foundation
import MinkLsp
import Observation

@MainActor @Observable
final class SignatureHelpController {
    private(set) var signatures: [CallSignature] = []
    private(set) var selected = 0
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var lastCaret: Int?
    @ObservationIgnored private var chosenOverload: String?
    @ObservationIgnored private var uri: String?

    var isActive: Bool { request != nil || !signatures.isEmpty }

    func update(_ document: LspDocument, caret: Int, service: any LspService, delay: Duration) {
        if uri != document.uri { dismiss() }
        let text = document.text as NSString
        let previous = lastCaret
        lastCaret = caret
        uri = document.uri
        guard caret > 0 else { dismiss(); return }
        let unit = text.character(at: caret - 1)
        let opening = unit == 40
        let closing = unit == 41
        // Roslyn resolves nested calls, generic arguments, strings and comments.
        guard opening || isActive else { return }
        if !opening && !closing && unit != 44, let previous, caret == previous + 1,
           request == nil { return }
        request?.cancel()
        if opening || closing {
            chosenOverload = nil
            signatures = []
        }
        request = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let position = LspTextIndex.position(forUTF16Offset: caret, in: document.text)
            let help = try? await service.signatureHelp(at: position.line, character: position.character, in: document)
            guard !Task.isCancelled, let self else { return }
            request = nil
            signatures = help?.signatures ?? []
            selected = chosenOverload.flatMap { label in signatures.firstIndex { $0.label == label } } ?? Int(help?.selected ?? 0)
            if !signatures.indices.contains(selected) { selected = 0 }
        }
    }

    @discardableResult
    func cycle(_ delta: Int) -> Bool {
        guard signatures.count > 1 else { return false }
        selected = (selected + signatures.count + delta) % signatures.count
        chosenOverload = signatures[selected].label
        return true
    }

    func dismiss() {
        request?.cancel()
        request = nil
        lastCaret = nil
        chosenOverload = nil
        uri = nil
        signatures = []
        selected = 0
    }
}

extension CallSignature {
    var label: String { before + parameter + after }
}
