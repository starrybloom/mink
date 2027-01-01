import Foundation
@testable import MinkFeatures
import Testing

/// Deterministic, inspectable `LspService` for controller and editor tests.
///
/// When `holdsResponses` is true, requests suspend until the test resumes the
/// matching continuation. Cancellation is recorded but never resumes the
/// continuation, so tests can deliver a deliberately late response and assert
/// that the controller ignores it.
actor ControllableLspService: LspService {
    struct Request: Sendable, Equatable {
        let line: Int
        let character: Int
        let document: LspDocument
    }

    private(set) var reasons: [CompletionReason] = []
    private let completionResult: [CompletionItem]
    private let hoverResult: QuickInfo?
    private let holdsResponses: Bool

    private var pendingCompletions: [CheckedContinuation<CompletionPage, Error>] = []
    private var pendingHovers: [CheckedContinuation<QuickInfo?, Error>] = []

    private(set) var completionRequests: [Request] = []
    private(set) var hoverRequests: [Request] = []
    private(set) var cancellationCount = 0

    init(
        completionResult: [CompletionItem] = MockLspService.orderMembers,
        hoverResult: QuickInfo? = MockLspService.methodQuickInfo,
        holdsResponses: Bool = false
    ) {
        self.completionResult = completionResult
        self.hoverResult = hoverResult
        self.holdsResponses = holdsResponses
    }

    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        reasons.append(reason)
        completionRequests.append(Request(line: line, character: character, document: document))
        guard holdsResponses else { return CompletionPage(completionResult) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingCompletions.append(continuation)
            }
        } onCancel: {
            Task { await self.recordCancellation() }
        }
    }

    func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        hoverRequests.append(Request(line: line, character: character, document: document))
        guard holdsResponses else { return hoverResult }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingHovers.append(continuation)
            }
        } onCancel: {
            Task { await self.recordCancellation() }
        }
    }

    private func recordCancellation() {
        cancellationCount += 1
    }

    func waitForCompletionRequests(_ count: Int) async {
        while completionRequests.count < count {
            await Task.yield()
        }
    }

    func waitForHoverRequests(_ count: Int) async {
        while hoverRequests.count < count {
            await Task.yield()
        }
    }

    func waitForCancellations(_ count: Int) async {
        while cancellationCount < count {
            await Task.yield()
        }
    }

    func waitForPendingHovers(_ count: Int) async {
        while pendingHovers.count < count {
            await Task.yield()
        }
    }

    func pendingCompletionCount() -> Int { pendingCompletions.count }
    func pendingHoverCount() -> Int { pendingHovers.count }

    func resumeCompletion(at index: Int = 0, with items: [CompletionItem]? = nil, incomplete: Bool = false) {
        guard pendingCompletions.indices.contains(index) else { return }
        let continuation = pendingCompletions.remove(at: index)
        continuation.resume(returning: CompletionPage(items ?? completionResult, isIncomplete: incomplete))
    }

    func resumeHover(at index: Int = 0, with info: QuickInfo? = nil) {
        guard pendingHovers.indices.contains(index) else { return }
        let continuation = pendingHovers.remove(at: index)
        continuation.resume(returning: info ?? hoverResult)
    }

    func resumeAllHovers(with info: QuickInfo? = nil) {
        let continuations = pendingHovers
        pendingHovers.removeAll()
        for continuation in continuations {
            continuation.resume(returning: info ?? hoverResult)
        }
    }
}

/// A service that returns a caller-supplied list for every completion request.
struct FixedCompletionLspService: LspService {
    let items: [CompletionItem]

    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        CompletionPage(items)
    }

    func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        nil
    }
}

@MainActor
func waitUntil(
    iterations: Int = 500,
    _ condition: @MainActor () async -> Bool
) async {
    for _ in 0..<iterations {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

func makeLspDocument(
    _ text: String,
    uri: String = "file:///Order.cs",
    languageId: String = "csharp",
    version: Int = 1
) -> LspDocument {
    LspDocument(uri: uri, languageId: languageId, version: version, text: text)
}

func utf16Length(_ text: String) -> Int {
    (text as NSString).length
}

func utf16Offset(of needle: String, in text: String) -> Int {
    (text as NSString).range(of: needle).location
}

func utf16Range(of needle: String, in text: String) -> UTF16Range {
    let range = (text as NSString).range(of: needle)
    return UTF16Range(location: range.location, length: range.length)
}
