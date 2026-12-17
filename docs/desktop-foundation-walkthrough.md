# Desktop foundation walkthrough

[Issue #811](https://github.com/starrybloom/mink/issues/811) remains open pending accessibility and interaction review. Tested local build `1c19a11` on 17 December 2026 with macOS 15.7.9 (24G830), Apple silicon and Swift 6.1.2. The native smoke test uses a debug executable. Pointer and window checks below were performed during development of this build.

## Reproduce the checks

Run `just test-native` from a terminal with macOS Accessibility access in a logged-in session. It launches disposable Mink processes and sends keys only to those processes. The first three launches use normal startup. Only the keyboard scenario requests Harbor sample data.

| Path | Observed outcome | Evidence |
| --- | --- | --- |
| Cold launch | One Home window with empty recents | Native smoke test |
| Direct file and folder | One standalone Note.swift window or one workspace with a matching title and navigator | Native smoke test |
| Keyboard walkthrough | Opened Harbor from Home, switched to Order.cs, dismissed the chooser with Escape and recovered editor focus. Shift-F6 and two Tabs reached the divider. Right moved 264 to 274 points, Escape restored 264, and Return committed a second adjustment. Close Workspace returned to Home. | Native smoke test |
| Cancelled, failed and superseded opens | Preserved the originating Home selection or current workspace and dirty documents. Late completions were ignored. Retry committed once. | Async workspace and shell tests with injected failures |
| Window-owned sheets | Escape took the safe action. Queued decisions stayed with their window and focus returned after dismissal. | AppKit sheet tests |
| Pointer and window state | Dragged each divider 48 points without moving the window. At 720 × 480 the side panels collapsed and widening restored their sizes. Zoom and full screen each returned to the original 1200 × 840 frame. | Native window and pointer checks |
| Tabs and hover | Dragging Program.cs past OrderService.cs changed their order. The tab, close button, Git rail item and tree row each showed their own hover feedback. | Native pointer checks |
| Inactive window | Switching away and back preserved OrderService.cs, the chooser query and focus in the filter. | Native accessibility query before and after activation |
| Appearance and accessibility | Light and Dark references cover compact and wide layouts. Accessibility tests exercise distinct paths for duplicate names, active tabs, adjustable dividers and hidden controls. | Snapshot and AppKit hierarchy tests |

## Automated results

Both commands passed. Swift Testing reported 193 tests in 11.210 seconds for `just test-fast` and 378 tests in 89.965 seconds for `just test`. Both ran 20 Rust tests as well. Times exclude compilation and Rust execution. The fast command skips visual suites. The full command uses whole-point reference layout and 2× rasterization to keep snapshots independent of the attached display.

## Remaining sign-off

- [Accessibility #803](https://github.com/starrybloom/mink/issues/803) needs a spoken VoiceOver pass. Repeat the keyboard path in a narrow window in both appearances. Confirm that duplicate names, pin state, active tab, divider value and focus return are understandable by ear. Verify cancellation in the live system picker. Automated picker checks used a test service.
- [Panel resizing #795](https://github.com/starrybloom/mink/issues/795) needs a smoothness check on the final build. An earlier release trace with synthetic input every 8 ms showed median event intervals of 24 ms for the navigator, 25 ms for Properties and 13 ms for the bottom panel. These measure input delivery. Use Instruments to check frame timing during sustained drags.
