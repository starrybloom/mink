import Foundation
@testable import MinkFeatures
import Testing

struct NavigationHistoryTests {
    private func location(_ file: String, line: Int, column: Int = 1, offset: Int = 0) -> NavigationLocation {
        NavigationLocation(
            documentID: file,
            path: "/tmp/\(file)",
            fileName: file,
            selection: WorkbenchSelection(location: offset, length: 0),
            cursorLine: line,
            cursorColumn: column,
            scrollOffset: CGFloat(line * 10)
        )
    }

    @Test func backAndForwardRetraceJumpsWithoutRecordingTheirOwnMoves() {
        var history = NavigationHistory()
        let a = location("A.cs", line: 1)
        let b = location("B.cs", line: 2)
        let c = location("C.cs", line: 3)

        history.recordJump(from: a, to: b)
        history.recordJump(from: b, to: c)
        #expect(history.entries.count == 3)
        #expect(history.currentIndex == 2)
        #expect(!history.canGoForward)

        #expect(history.stepBack() == b)
        #expect(history.stepBack() == a)
        #expect(!history.canGoBack)
        #expect(history.entries.count == 3)

        #expect(history.stepForward() == b)
        #expect(history.stepForward() == c)
        #expect(!history.canGoForward)
        #expect(history.entries.count == 3)
    }

    @Test func newJumpAfterBackClearsForwardBranch() {
        var history = NavigationHistory()
        let a = location("A.cs", line: 1)
        let b = location("B.cs", line: 2)
        let c = location("C.cs", line: 3)
        let d = location("D.cs", line: 4)

        history.recordJump(from: a, to: b)
        history.recordJump(from: b, to: c)
        _ = history.stepBack()
        _ = history.stepBack()
        #expect(history.current == a)

        history.recordJump(from: a, to: d)
        #expect(history.entries == [a, d])
        #expect(!history.canGoForward)
        #expect(history.canGoBack)
    }

    @Test func callerSnapshotIsReplacedWhenCaretMovedInSameDocument() {
        var history = NavigationHistory()
        let a = location("A.cs", line: 1)
        let b = location("B.cs", line: 2)
        let bMoved = location("B.cs", line: 2, column: 8, offset: 12)
        let c = location("C.cs", line: 3)

        history.recordJump(from: a, to: b)
        history.recordJump(from: bMoved, to: c)
        #expect(history.entries == [a, bMoved, c])
        _ = history.stepBack()
        #expect(history.current == bMoved)
    }

    @Test func identicalCallerAndDestinationDoNotAddEntries() {
        var history = NavigationHistory()
        let a = location("A.cs", line: 1)
        history.recordJump(from: a, to: a)
        #expect(history.entries.isEmpty)
        #expect(history.currentIndex == nil)
    }

    @Test func forwardDestinationLabelNamesFileAndLine() {
        let b = location("SqlOrderRepository.cs", line: 42, column: 5)
        #expect(b.forwardLabel == "Forward to SqlOrderRepository.cs · 42")
    }
}
