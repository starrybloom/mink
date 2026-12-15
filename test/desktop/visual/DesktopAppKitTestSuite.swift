import Testing

/// Serializes all suites that drive the shared `NSApplication.shared` run loop
/// (offscreen rendering and accessibility auditing) so AppKit event pumping
/// never re-enters another test's run-loop drain.
@Suite("Desktop AppKit UI", .serialized)
enum DesktopAppKitTestSuite {}
