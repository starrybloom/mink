import AppKit
import SwiftUI

/// Keeps the console on its newest entry until the reader scrolls up, and
/// resumes once they scroll back to the end (#986). Goes behind the content of
/// a vertical `ScrollView`.
struct ConsoleTailFollower: NSViewRepresentable {
    func makeNSView(context: Context) -> ConsoleTailFollowingView { ConsoleTailFollowingView() }

    func updateNSView(_ view: ConsoleTailFollowingView, context: Context) {}
}

final class ConsoleTailFollowingView: NSView {
    private(set) var isFollowing = true
    private weak var scrollView: NSScrollView?
    private var viewportSize = NSSize.zero

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        scrollView = window == nil ? nil : enclosingScrollView
        guard let scrollView, let content = scrollView.documentView else { return }
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        content.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewportMoved), name: NSView.boundsDidChangeNotification, object: clip
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(contentResized), name: NSView.frameDidChangeNotification, object: content
        )
        viewportSize = clip.bounds.size
        scheduleScroll()
    }

    @objc private func viewportMoved() {
        guard let clip = scrollView?.contentView else { return }
        // A resized panel is not the reader scrolling.
        if clip.bounds.size != viewportSize {
            viewportSize = clip.bounds.size
            scheduleScroll()
        } else if let tail = tailOffset() {
            isFollowing = abs(clip.bounds.origin.y - tail) <= 4
        }
    }

    @objc private func contentResized() {
        scheduleScroll()
    }

    private func tailOffset() -> CGFloat? {
        guard let scrollView, let content = scrollView.documentView else { return nil }
        let clip = scrollView.contentView
        guard content.isFlipped else { return -clip.contentInsets.bottom }
        return max(
            -clip.contentInsets.top,
            content.frame.maxY + clip.contentInsets.bottom - clip.bounds.height
        )
    }

    /// Deferred, so the scroll never lands inside the layout pass that asked for it.
    private func scheduleScroll() {
        guard isFollowing else { return }
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isFollowing, let scrollView = self.scrollView,
                      let tail = self.tailOffset() else { return }
                let clip = scrollView.contentView
                guard abs(clip.bounds.origin.y - tail) > 0.5 else { return }
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: tail))
                scrollView.reflectScrolledClipView(clip)
            }
        }
    }
}
