# Desktop foundation walkthrough

[Issue #811](https://github.com/starrybloom/mink/issues/811) was accepted with spoken VoiceOver verification deferred to [#803](https://github.com/starrybloom/mink/issues/803). Tested build `54bdf07` on 17 December 2026 with macOS 15.7.9 (24G830), Apple silicon and Swift 6.1.2. The native smoke test uses a debug executable. Zoom, full screen, hover and inactive-window checks were performed during development. The divider and keyboard checks were repeated on this build.

## Reproduce the checks

`just test` passed 20 Rust tests and 382 Swift tests, including Light and Dark references. Swift Testing reported 88.659 seconds. `just test-native` also passed.

Run `just test-native` from a terminal with macOS Accessibility access in a logged-in session. It launches disposable Mink processes and sends keys only to those processes. The first three launches use normal startup. Only the keyboard scenario requests Harbor sample data.

| Path | Observed outcome | Evidence |
| --- | --- | --- |
| Cold launch | One Home window with empty recents | Native smoke test |
| Direct file and folder | One standalone Note.swift window or one workspace with a matching title and navigator | Native smoke test |
| Keyboard walkthrough | Opened Harbor from Home, switched to Order.cs, dismissed the chooser with Escape and recovered editor focus. Shift-F6 and two Tabs reached the divider. Right moved 264 to 274 points, Escape restored 264, and Return committed a second adjustment. Close Workspace returned to Home. | Native smoke test |
| Return to Home | Reopened Harbor directly from the restored search focus. At 720 × 480 the editor remained reachable, with no side dividers. Closing all four tabs kept the empty workspace open. Explicit Close Workspace returned to Home. Each cycle had one window and one Close Workspace menu item. | Native smoke test and additional menu audit with Light and Dark launch settings |
| System picker | Command-O opened a real system sheet. Pressing its Cancel button through Accessibility returned focus to Home search. | Native smoke test |
| Cancelled, failed and superseded opens | Preserved the originating Home selection or current workspace and dirty documents. Late completions were ignored. Retry committed once. | Async workspace and shell tests with injected failures |
| Window-owned sheets | The red window button requested review of dirty edits. Cancelling preserved the document. An Escape key event sent to the decision sheet took the safe action. Queued decisions stayed with their window and focus returned after dismissal. | AppKit sheet tests |
| Pointer and window state | Dragged each divider 48 points without moving the window. At 720 × 480 the side panels collapsed and widening restored their sizes. Zoom and full screen each returned to the original 1200 × 840 frame. | Native window and pointer checks |
| Tabs and hover | Dragging Program.cs past OrderService.cs changed their order. The tab, close button, Git rail item and tree row each showed their own hover feedback. | Native pointer checks |
| Inactive window | Switching away and back preserved OrderService.cs, the chooser query and focus in the filter. | Native accessibility query before and after activation |
| Appearance and accessibility | Light and Dark references cover compact and wide layouts. Accessibility tests exercise distinct paths for duplicate names, active tabs, adjustable dividers and hidden controls. | Snapshot and AppKit hierarchy tests |

## Divider and performance checks

Each AppKit drag delivered 24 steps of two points. Sidebar and inspector widths increased from 264 to 312 points and the bottom panel grew from 201 to 249 points. The window stayed in place. Shrinking to 720 × 480 hid the side panels. Widening restored all three dimensions. A separate regression test verifies that a blocked increase preserves the preferred width.

The earlier release run on `2589fa3` used 720 offscreen resizes at 100% and 125% zoom. Resident memory settled near 103 MiB. The last four batches had median layout times of 17–18 ms. These timings do not establish a sustained frame rate or verify sharpness across physical displays.

## Deferred verification

[Accessibility #803](https://github.com/starrybloom/mink/issues/803) needs a spoken VoiceOver pass. Repeat the keyboard path in a narrow window in both appearances. Confirm that duplicate names, pin state, the toolbar menu, sidebar toggle, active tab, divider value and focus return are understandable by ear. Check that hidden panels and decorative glyphs are skipped. VoiceOver remained off during the automated checks.
