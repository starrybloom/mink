# Mink desktop screen map

[Open issues](https://github.com/starrybloom/mink/issues) · 813 issues (#1–813), 117 milestones · [Pencil document](../pencil/mink-desktop.pen) · [Design system](../pencil/DESIGN.md)

**Checkpoint 5 — [Native macOS](#native-macos-checkpoint) visual pass.** [Home](#home-checkpoint), [Application shell](#application-shell-checkpoint) and [Workbench](#workbench-checkpoint) are linked. Next: [Workspace transitions #804–810](https://github.com/starrybloom/mink/milestone/117). Audit existing opening and failure screens, then cover launch routing, cancellation, switching, handoff and return to Home. Update the shared boards and this map together. Follow [#811](https://github.com/starrybloom/mink/issues/811) for the native walkthrough. A mockup is not an implementation pass. Keep appearances, compact sizes, Zoom and Full Screen beside the owning workflow, never on separate variant pages.

Each Pencil link points to the local file with the frame ID as its fragment. If the viewer opens only the file, use the ID or search the frame name. D / L = dark / light. A reference is a starting point, not proof of complete coverage. Planned means no dedicated reference is mapped yet. **Implemented without screen** means the desktop UI is available and still needs dark and light Pencil frames and a visual review. Issue ranges link to GitHub milestones. The scope descriptions come from those milestones; screen groupings are design proposals. Nonvisual checks belong in the nearest workflow, not an extra window.

## Page directory

| Domain | Pencil entry | Scope |
|---|---|---|
| 01 Design System | [Foundations](../pencil/mink-desktop.pen#t78YdF) | Twelve paired boards. Reuse shared components before drawing new controls. |
| 02 Workbench | [Workspace actions](../pencil/mink-desktop.pen#o2a1B6) | Tabs, workspace summary, document chooser and Properties. |
| 03 Home | [Recent work](../pencil/mink-desktop.pen#H9q5V) | Launch, filtering, pins and recovery. |
| 04 Git | [Changes](../pencil/mink-desktop.pen#N6hE4) | Changes, history, branches, stash, push and merge. |
| 05 Application shell | [Navigator](../pencil/mink-desktop.pen#M2ddTg) | Region sizing, shell actions, compact and full-screen layouts. |
| 06 NuGet | [Package manager](../pencil/mink-desktop.pen#khqBD) | Package browsing and details. |
| 07 Run & debug | [Debugger](../pencil/mink-desktop.pen#dZcUd) | Execution controls and paused workspace. |
| 08 Settings | [Editor settings](../pencil/mink-desktop.pen#W5BvR) · [Extensions](./mink-desktop.pen#LIX3u) | Open Settings from the [gear at the bottom of the left rail](./mink-desktop.pen#X15w7D). Choose Extensions to manage app-wide language plugins. |
| 09 Window transitions | [Opening](../pencil/mink-desktop.pen#jBpdt) | Open, failure, close, recovery and inactivity. |
| 10 Native macOS | [File menu](../pencil/mink-desktop.pen#BVWaZ) | Menus, focused commands, open panels, quit decisions and activation. |
| 02 Workbench · 35 | [New chat](./mink-desktop.pen#GWS1m) / [Light](./mink-desktop.pen#ZDb7o) · [Recent chats](./mink-desktop.pen#Ef65u) / [Light](./mink-desktop.pen#yT4Hk) | Start without attachments or search opt-in workspace history. |
| 02 Workbench · 35 | [Agent question](./mink-desktop.pen#J1m6t) / [Light](./mink-desktop.pen#VtacL) · [Running](./mink-desktop.pen#S1R4Ba) / [Light](./mink-desktop.pen#vSVCf) | Select the test scope, approve separately, then stop or queue another message. |
| 02 Workbench · 35 | [Stopped](./mink-desktop.pen#Y4pcuq) / [Light](./mink-desktop.pen#wAW4L) · [Connection error](./mink-desktop.pen#v2unj) / [Light](./mink-desktop.pen#y1fAwK) | Continue from partial output or retry a model request without rerunning the test. |
| 02 Workbench · 36 | [Document Outline](./mink-desktop.pen#BfHFu) · Expanded [Dark](./mink-desktop.pen#RBwue) / [Light](./mink-desktop.pen#L4eT2G) · Collapsed [Dark](./mink-desktop.pen#RCXiu) / [Light](./mink-desktop.pen#EnYNt) | Expand `Harbor.Api.Models` → `Order` to see members in source order. Select `Total(decimal discount) : decimal` to jump to line 14 and update the breadcrumb. Collapse `Order` on line 8 while [OrderPricing and OrderValidator](./mink-desktop.pen#aMfAk) stay expanded. Locks mark private properties (`TaxRate`, `HasCustomer`) and methods (`Tax`, `HasSubtotal`). |
| 02 Workbench · 37 | [Language services](./mink-desktop.pen#K582uP) · [State index](#language-services) | Active provider, local fallback, restart limits, project loading and diagnostics by source. |
| 11 Components | [Editor / Language service details](./mink-desktop.pen#f18oFB) | Click the workspace status to open provider details. |
| 11 Components | [Workbench / Issues by source](./mink-desktop.pen#FvtJX) | Shared before and after a service clears its diagnostics. |
| 11 Components | [Settings / Language plugins](./mink-desktop.pen#M33e1Z) | Shared by all eight Settings → Extensions screens. Plugin switches apply across Mink, not per solution or project. Server availability is independent of the saved preference. |
| 11 Components | [Document / Outline](./mink-desktop.pen#YE5RE) | The 336 pt inspector pairs kind icons and typed signatures with source lines. Use the toolbar to follow the caret, collapse all or filter by kind. Search by name in the footer. |
| 11 Components | [Mink / macOS app icon](./mink-desktop.pen#M95D64) | [Mink silhouette · Dock and Finder icon](./assets/macos/Mink.icns) · [1024 px PNG](./assets/macos/Mink.png) |
| 11 Components | [Status / Zoom](./mink-desktop.pen#L32jP) · [Light](./mink-desktop.pen#OkCXS) / [Dark](./mink-desktop.pen#Lb9xZ) | One percentage opens independent App and Text editor zoom controls, each with Reset. |
| 11 Components | [Document / Code](./mink-desktop.pen#i7jW2) | Shared by 206 editors: 152 regular, 12 compact, 12 paused, 12 editor assistance examples and 18 test documents. Compare [regular code](./mink-desktop.pen#f2cFq) with [test code](./mink-desktop.pen#K0ECkV). |
| 11 Components | [Shell / Desktop](./mink-desktop.pen#g2I9B) · [Sidebar tabs & tool rails](./mink-desktop.pen#MYaRt) | All 250 desktop workspace windows (125 light, 125 dark) share the panel-free shell and its [unified toolbar](./mink-desktop.pen#kBALD), including Zoom and Full Screen. Compare the centered [Ready actions](./mink-desktop.pen#Qy0Xp) with the [expanded debug actions](./mink-desktop.pen#g9E2AC). Edit the shared [tool tab](./mink-desktop.pen#V7xTcM), [navigator](./mink-desktop.pen#PQbJ4) and [inspector](./mink-desktop.pen#b6EE8k) masters. |
| 11 Components | [Debug / Unified toolbar](./mink-desktop.pen#e0QWm) | Shared 52 pt debug toolbar variants across Paused, Running, Starting, Stepping, Stopping, Attached, Unavailable and Historical states, used by all [44 · .NET debugging and breakpoints](#44--net-debugging-and-breakpoints) screens. |

## Native macOS checkpoint

Page **10 Native macOS** · [Board 12 dark](../pencil/mink-desktop.pen#dmEa2) / [light](../pencil/mink-desktop.pen#hqqDu). The menu examples use the same commands as Home and Workbench. Five states show the same [NSOpenPanel reference](../pencil/mink-desktop.pen#dpVSG); the sixth shows Home after dismissal. The 800 × 448 pt sheet was measured on macOS 15.7.9. Its contents are illustrative, not a system screenshot or fixed layout. See [WorkspacePickerService.swift](../src/desktop/shell/WorkspacePickerService.swift) for folder and project/solution configuration. The standalone Open File example is a design target.

| Screen | Pencil · D / L | Description and next state |
|---|---|---|
| 29 · Home File menu | [BVWaZ](../pencil/mink-desktop.pen#BVWaZ) / [kZQX5](../pencil/mink-desktop.pen#kZQX5) | [#797](https://github.com/starrybloom/mink/issues/797) · Open a location or create a file. No tab is available to close or save. |
| Workspace File menu | [Sktxp](../pencil/mink-desktop.pen#Sktxp) / [R15lZR](../pencil/mink-desktop.pen#R15lZR) | #797 · The active document enables Save. Close Tab and Close Window have different scopes. |
| Edit selected filter | [QPBUw](../pencil/mink-desktop.pen#QPBUw) / [gI0il](../pencil/mink-desktop.pen#gI0il) | [#798](https://github.com/starrybloom/mink/issues/798) · Select All and Copy apply to “Platform”, not the highlighted recent location. |
| Window menu | [TBlU4](../pencil/mink-desktop.pen#TBlU4) / [EqLzz](../pencil/mink-desktop.pen#EqLzz) | #797 · The check marks Harbor. Choose Order.cs to activate its own window. |
| View menu | [dttDc](../pencil/mink-desktop.pen#dttDc) / [d5K7p](../pencil/mink-desktop.pen#d5K7p) | #797 · Hide the visible navigator or show Properties, Output or Terminal. |
| Help menu | [AmwLC](../pencil/mink-desktop.pen#AmwLC) / [CzEIN](../pencil/mink-desktop.pen#CzEIN) | #797 · Search for a command without moving the editor selection. |
| Last window closed | [c0iEHp](../pencil/mink-desktop.pen#c0iEHp) / [hMeOr](../pencil/mink-desktop.pen#hMeOr) | [#801](https://github.com/starrybloom/mink/issues/801) · Mink remains active, with Close and Save disabled. Dock reactivation returns to [Home](../pencil/mink-desktop.pen#H9q5V) once. |
| 30 · Open solution | [g27YwO](../pencil/mink-desktop.pen#g27YwO) / [JS2xt](../pencil/mink-desktop.pen#JS2xt) | [#799](https://github.com/starrybloom/mink/issues/799) · Select Harbor.sln → [opening](../pencil/mink-desktop.pen#jBpdt). Cancel returns to the original Home selection. |
| Open project | [LTvyG](../pencil/mink-desktop.pen#LTvyG) / [zUmpS](../pencil/mink-desktop.pen#zUmpS) | #799 · Accept Harbor.Api.csproj through the same command with the project kind. |
| Open source file | [BBUDC](../pencil/mink-desktop.pen#BBUDC) / [vxmu5](../pencil/mink-desktop.pen#vxmu5) | #799 · Open Order.cs as a [standalone document](../pencil/mink-desktop.pen#eUEjH). |
| Choose workspace folder | [hgK5f](../pencil/mink-desktop.pen#hgK5f) / [HK4FJ](../pencil/mink-desktop.pen#HK4FJ) | #799 · “Choose a folder to open” enables directories only. Select src, then Open. |
| Incompatible selection | [m7ptO](../pencil/mink-desktop.pen#m7ptO) / [vdRRl](../pencil/mink-desktop.pen#vdRRl) | #799 · Order.cs is dimmed in the project picker. Open remains disabled. No custom warning is inserted in the sheet. |
| Volume disconnected | [HJZsS](../pencil/mink-desktop.pen#HJZsS) / [K2DgD](../pencil/mink-desktop.pen#K2DgD) | #799 · If Work disconnects after confirmation, show recovery in Home. Dismiss or open another location without losing the recent selection. |
| 31 · Quit from application menu | [lD87t](../pencil/mink-desktop.pen#lD87t) / [tdkHo](../pencil/mink-desktop.pen#tdkHo) | #801 · Quit checks every affected window before teardown. |
| Quit review · active document | [B4sFoh](../pencil/mink-desktop.pen#B4sFoh) / [fNIf6](../pencil/mink-desktop.pen#fNIf6) | [#800](https://github.com/starrybloom/mink/issues/800) · Review Models/Order.cs first. The next decision waits. |
| Quit review · next document | [iz38g](../pencil/mink-desktop.pen#iz38g) / [ujWH4](../pencil/mink-desktop.pen#ujWH4) | #800 · After saving Order.cs, ask about OrderService.cs only. Confirmed quit does not reopen Home. |
| Quit cancelled | [NsTa1](../pencil/mink-desktop.pen#NsTa1) / [h5fz1](../pencil/mink-desktop.pen#h5fz1) | #801 · Escape at the second decision leaves the first file saved and the second dirty. |
| Full Screen with Output | [hSdJz](../pencil/mink-desktop.pen#hSdJz) / [u0DFi](../pencil/mink-desktop.pen#u0DFi) | [#802](https://github.com/starrybloom/mink/issues/802) · Keep the navigator and Output visible. Exit to [windowed Output](../pencil/mink-desktop.pen#plAtg). |
| Independent window during confirmation | [p5ldQC](../pencil/mink-desktop.pen#p5ldQC) / [iunyo](../pencil/mink-desktop.pen#iunyo) | #800 · Home owns the clear-history decision. Order.cs remains editable. Compare [recovery](../pencil/mink-desktop.pen#DqopT). |
| 32 · Marked search text | [a5O2E0](../pencil/mink-desktop.pen#a5O2E0) / [MZH8a](../pencil/mink-desktop.pen#MZH8a) | #798 · Return commits the underlined input before it can activate a recent location. |
| Inactive Home filter | [qlJol](../pencil/mink-desktop.pen#qlJol) / [x7ubVJ](../pencil/mink-desktop.pen#x7ubVJ) | #802 · Deactivation retains the query and selection with inactive styling. |
| Restored Home filter | [C1Y41V](../pencil/mink-desktop.pen#C1Y41V) / [eO0jZ](../pencil/mink-desktop.pen#eO0jZ) | #802 · Restore text focus and selection without reopening a picker or triggering a command. |

**Native checks still needed — [#803](https://github.com/starrybloom/mink/issues/803):** In VoiceOver, distinguish the [two Harbor solutions](../pencil/mink-desktop.pen#BqQLZ) by parent path, kind and pin state. Cancel the picker and verify focus returns to its invoker. In [Workbench](../pencil/mink-desktop.pen#ptCuu), check the selected Models tab, Hide Navigator button and More Actions menu button. Cancel a [close sheet](../pencil/mink-desktop.pen#nv6Zw), visit [Issues](../pencil/mink-desktop.pen#MmAwX), then hide it and restore the caret. Confirm hidden panels and decorative glyphs are skipped. Repeat with keyboard only and test marked text using an input method.

## Workbench checkpoint

Page **02 Workbench** · [Board 11 dark](../pencil/mink-desktop.pen#GhcSX) / [light](../pencil/mink-desktop.pen#h6orWk). The new states use the shared shell. Sections 03 and 13 remain as earlier references. Follow each sequence in order; these links identify static frames, not a running prototype.

| Screen | Pencil · D / L | Description and next state |
|---|---|---|
| 26 · Workspace actions | [o2a1B6](../pencil/mink-desktop.pen#o2a1B6) / [luMkv](../pencil/mink-desktop.pen#luMkv) | [#788](https://github.com/starrybloom/mink/issues/788) · With Harbor.sln open and no tabs, open a file or focus the navigator. Closing the last tab returns here, not Home. |
| Models document focus | [ptCuu](../pencil/mink-desktop.pen#ptCuu) / [oNZjN](../pencil/mink-desktop.pen#oNZjN) | [#789](https://github.com/starrybloom/mink/issues/789) · Order.cs in Models owns the caret at line 8. The Contracts tab has the same file name but a different parent. |
| Find among 30 documents | [ApJOi](../pencil/mink-desktop.pen#ApJOi) / [xTY6J](../pencil/mink-desktop.pen#xTY6J) | [#793](https://github.com/starrybloom/mink/issues/793) · “Order” gives six matches. The check marks the current tab; the highlight targets the last result. Escape leaves Models active. |
| Contracts document active | [neeAl](../pencil/mink-desktop.pen#neeAl) / [fmlXu](../pencil/mink-desktop.pen#fmlXu) | [#790](https://github.com/starrybloom/mink/issues/790) · Return reveals Order.cs in Contracts. The namespace, breadcrumb and line 10 caret distinguish it from Models. |
| Models position restored | [lZ7j3](../pencil/mink-desktop.pen#lZ7j3) / [ui48L](../pencil/mink-desktop.pen#ui48L) | #789 · Switch back to Models at line 8 without moving the pinned service. |
| Navigator keyboard focus | [Wz7Qy](../pencil/mink-desktop.pen#Wz7Qy) / [i9ji8E](../pencil/mink-desktop.pen#i9ji8E) | [#796](https://github.com/starrybloom/mink/issues/796) · Move focus to the selected tree row without deactivating the editor tab. |
| 27 · Tab context actions | [nL75E](../pencil/mink-desktop.pen#nL75E) / [EjQu2](../pencil/mink-desktop.pen#EjQu2) | [#792](https://github.com/starrybloom/mink/issues/792) · Pin or move OrderService.cs without dragging. Compare [drag preview](../pencil/mink-desktop.pen#zaDNf). |
| Background tab pinned | [nccQO](../pencil/mink-desktop.pen#nccQO) / [n1K9np](../pencil/mink-desktop.pen#n1K9np) | #792 · OrderService.cs moves to the leading group once. Both dirty indicators remain visible. |
| Tab moved with keyboard | [NT0Xf](../pencil/mink-desktop.pen#NT0Xf) / [l0IJAN](../pencil/mink-desktop.pen#l0IJAN) | #792 · Move Models left inside the unpinned group. The pinned tab remains first. |
| Close dirty background tab | [bUcaP](../pencil/mink-desktop.pen#bUcaP) / [oLRLF](../pencil/mink-desktop.pen#oLRLF) | [#791](https://github.com/starrybloom/mink/issues/791) · Keyboard focus substitutes Close for the dirty dot in the same slot. |
| Pending background close | [nv6Zw](../pencil/mink-desktop.pen#nv6Zw) / [p4mw2](../pencil/mink-desktop.pen#p4mw2) | #791 · The sheet names OrderService.cs. Cancel restores the pinned tab and keeps its changes. |
| Background tab closed | [H8Bv2](../pencil/mink-desktop.pen#H8Bv2) / [Yr939](../pencil/mink-desktop.pen#Yr939) | #791 · After confirmation only the requested tab disappears. Models remains active. |
| 28 · Properties keyboard focus | [I8wBxH](../pencil/mink-desktop.pen#I8wBxH) / [LO3R6](../pencil/mink-desktop.pen#LO3R6) | [#794](https://github.com/starrybloom/mink/issues/794) · Focus the filter without changing the inspected document. |
| Resize Properties with keyboard | [KB2IE](../pencil/mink-desktop.pen#KB2IE) / [N08lD6](../pencil/mink-desktop.pen#N08lD6) | [#795](https://github.com/starrybloom/mink/issues/795) · Start at 336 pt. Arrow keys resize; Escape cancels. Compare [pointer resizing](../pencil/mink-desktop.pen#JRV0z). |
| Wider Properties | [BcItG](../pencil/mink-desktop.pen#BcItG) / [Z6OZM](../pencil/mink-desktop.pen#Z6OZM) | #795 · Apply 376 pt. The editor yields 40 pt while keeping the caret visible. |
| Issues keyboard focus | [MmAwX](../pencil/mink-desktop.pen#MmAwX) / [vlxUZ](../pencil/mink-desktop.pen#vlxUZ) | #794 · Select the first diagnostic and inspect its details. Switch to Output in the same panel. |
| Output keyboard focus | [r8y39](../pencil/mink-desktop.pen#r8y39) / [HK03k](../pencil/mink-desktop.pen#HK03k) | #794, #796 · Return to Issues to restore the selection, or close the tool to return focus to the editor. |
| Standalone search focus | [UAF8X](../pencil/mink-desktop.pen#UAF8X) / [YbCAP](../pencil/mink-desktop.pen#YbCAP) | #796 · Skip absent workspace regions and return to the [standalone editor](../pencil/mink-desktop.pen#eUEjH). |

**Native checks still needed:** verify all 30 document identities, independent scroll restoration, deferred closes, pin and drag cancellation, minimum panel widths, restoration after shrinking and the complete keyboard cycle. No native test is implied by these frames.

## Language services

| Issue and state | Dark / Light | Expected behavior |
| --- | --- | --- |
| #60 · Built-in plugins | [Dark](./mink-desktop.pen#LIX3u) / [Light](./mink-desktop.pen#J8DST) | Settings → Extensions lists C#, Razor, Markdown and TypeScript. Availability is independent of the app-wide switch. |
| #60 · After relaunch | [Dark](./mink-desktop.pen#uDEbc) / [Light](./mink-desktop.pen#bes8q) | C# remains off even though Roslyn is available. Its completion, navigation and diagnostics are removed. |
| #61 · Preferred provider (collapsed) | [Dark](./mink-desktop.pen#LIX3u) / [Light](./mink-desktop.pen#J8DST) | In Settings → Extensions → C# extension details, Automatic (recommended) selects Roslyn. The [provider dropdown](./mink-desktop.pen#gCDAN) shows the saved choice separately from the active provider and availability. |
| #61 · Preferred provider (expanded) | [Dark](./mink-desktop.pen#Dp44x) / [Light](./mink-desktop.pen#fW0ut) | Choose Automatic (recommended), an installed C# provider (Roslyn or OmniSharp in this example), or Local highlighting only. The checkmark identifies the saved choice. |
| #61 · Preferred provider unavailable | [Dark](./mink-desktop.pen#cYxzJ) / [Light](./mink-desktop.pen#Mep3k) | Keep Roslyn selected and C# enabled. Explain that the executable is missing, show local highlighting as active and offer Retry. |
| #61 · Active provider | [Dark](./mink-desktop.pen#U6Dy7x) / [Light](./mink-desktop.pen#uuJFF) | Click the bottom-left workspace status to see which provider serves the active document. |
| #61 · Local only | [Dark](./mink-desktop.pen#ZMUaC) / [Light](./mink-desktop.pen#l8esx) | Explain why only local highlighting remains and link directly to Extensions. |
| #63 · Restart pending | [Dark](./mink-desktop.pen#pGNM0) / [Light](./mink-desktop.pen#KxeaM) | Show the countdown and attempt number. Closing the workspace cancels pending restarts. |
| #63 · Limit reached | [Dark](./mink-desktop.pen#hFVgJ) / [Light](./mink-desktop.pen#OWpVo) | After three automatic restarts in 60 seconds, stop and offer manual Retry. |
| #65 · Loading | [Dark](./mink-desktop.pen#Gy31c) / [Light](./mink-desktop.pen#a12waQ) | Keep typing in Order.cs while Roslyn loads Harbor.Api.csproj. |
| #65 · Load failed | [Dark](./mink-desktop.pen#pbT6X) / [Light](./mink-desktop.pen#kAx53) | Explain the missing SDK. Retry without discarding local edits. |
| #64 · Issues by source | [Dark](./mink-desktop.pen#mOlId) / [Light](./mink-desktop.pen#y95tJD) | Show severity, code, message, source, file and one-based line:column ranges with UTF-16 columns and exclusive ends. |
| #64 · Empty Roslyn report | [Dark](./mink-desktop.pen#blUQS) / [Light](./mink-desktop.pen#KV4MB) | Remove both Roslyn entries for Program.cs. Keep the Build warning in OrderService.cs and update the count from three to one. |

## 39 · Symbol navigation and references

[Milestone 13](https://github.com/starrybloom/mink/milestone/13) · [02 Workbench](./mink-desktop.pen#D9rBM) · [11 Components](./mink-desktop.pen#IfEtO)

| Screen | Issues | Dark | Light |
| --- | --- | --- | --- |
| Go to Definition | #72 | [Dark](./mink-desktop.pen#yoJCC) | [Light](./mink-desktop.pen#u2JzuI) |
| Definition destination | #72, #73 | [Dark](./mink-desktop.pen#j0Kfq0) | [Light](./mink-desktop.pen#zqmRM) |
| Choose definition | #72 | [Dark](./mink-desktop.pen#qc9V6) | [Light](./mink-desktop.pen#lpNmp) |
| Navigation history | #73 | [Dark](./mink-desktop.pen#NDjSV) | [Light](./mink-desktop.pen#SjyEv) |
| Choose implementation | #74 | [Dark](./mink-desktop.pen#yc4Ch) | [Light](./mink-desktop.pen#USojH) |
| Type definition | #75 | [Dark](./mink-desktop.pen#b419Q) | [Light](./mink-desktop.pen#F4OrP) |
| Navigation unavailable | #72, #74, #75 | [Dark](./mink-desktop.pen#B9yZE) | [Light](./mink-desktop.pen#J0bUe) |
| References results | #76 | [Dark](./mink-desktop.pen#QIWSb) | [Light](./mink-desktop.pen#v2JFW) |
| References searching | #76 | [Dark](./mink-desktop.pen#AkdNF) | [Light](./mink-desktop.pen#iFPtv) |
| References stale results | #76 | [Dark](./mink-desktop.pen#S9ojbb) | [Light](./mink-desktop.pen#QfoLR) |
| Peek definition | #77 | [Dark](./mink-desktop.pen#WLW1E) | [Light](./mink-desktop.pen#LDCi4) |
| CodeLens counts | #78 | [Dark](./mink-desktop.pen#dYVYu) | [Light](./mink-desktop.pen#YH39T) |

From `var order = await _repository.FindAsync(id);`, Go to Type Definition on `order` opens `Order.cs`. Back restores the caller’s selection and scroll position. Escape closes Peek and restores the caret without adding a history entry.

CodeLens reference counts open References results; implementation counts open Choose implementation. Switching editor tabs keeps the original query. The [feedback variants](./mink-desktop.pen#Ffs4M) include missing destinations and empty reference results.

## 40 · Split editor

[Milestone 24](https://github.com/starrybloom/mink/milestone/24) · [02 Workbench](./mink-desktop.pen#Z44v4) · [11 Components](./mink-desktop.pen#IfEtO)

| Screen | Dark | Light |
| --- | --- | --- |
| Split editor · Side by side | [Dark](./mink-desktop.pen#M3Yq0) | [Light](./mink-desktop.pen#frXqu) |
| Split editor · Stacked | [Dark](./mink-desktop.pen#CouBQ) | [Light](./mink-desktop.pen#Ogc5q) |

Each pane owns its tabs, breadcrumbs, caret and scroll position. `Order.cs` opens as the active tab in the new group while `OrderService.cs` keeps its unsaved dot. [Workbench / Split workspace](./mink-desktop.pen#uo3dR) provides side-by-side and stacked layouts and reuses [Workbench / Split handle](./mink-desktop.pen#oehvY) for vertical and horizontal dividers. Drag states show the live width and ratio; panes resize around the divider without collapsing.

## 41 · Companion languages

[Milestone 15](https://github.com/starrybloom/mink/milestone/15) · [02 Workbench](./mink-desktop.pen#Z44v4) · [11 Components](./mink-desktop.pen#IfEtO)

| Screen | Issues | Dark | Light |
| --- | --- | --- | --- |
| Companion language editors | #84–#89 | [Dark](./mink-desktop.pen#PFnjf) | [Light](./mink-desktop.pen#ccAkP) |
| Markdown outline | #87 | [Dark](./mink-desktop.pen#m7B7V) | [Light](./mink-desktop.pen#XXpyV) |
| Markdown outline · Collapsed | #87 | [Dark](./mink-desktop.pen#REu0s) | [Light](./mink-desktop.pen#t1EQBt) |
| Companion diagnostics | #90 | [Dark](./mink-desktop.pen#KLmme) | [Light](./mink-desktop.pen#q6JsB) |
| Companion provider unavailable | #90 | [Dark](./mink-desktop.pen#HWwz2) | [Light](./mink-desktop.pen#HBbQJ) |
| Settings → Extensions · Companion languages | #90 | [Dark](./mink-desktop.pen#MZqA3) | [Light](./mink-desktop.pen#Halbt) |
| Settings → Editor · Spelling diagnostics | #91 | [Dark](./mink-desktop.pen#Fb5HB) | [Light](./mink-desktop.pen#Nig0M) |
| Spelling diagnostics | #91 | [Dark](./mink-desktop.pen#yGZmv) | [Light](./mink-desktop.pen#kGBBt) |

Syntax samples use VS Code Dark Modern and Light Modern token colors while Mink chrome, surfaces and components keep their existing styling. [Source / Markdown](./mink-desktop.pen#kILi5), [Document / Markdown Outline](./mink-desktop.pen#CiGOr) and [Source / TypeScript](./mink-desktop.pen#nSS9w) are reused across appearances. Provider-less TypeScript files keep local highlighting active while the status strip explains unavailable semantic features. Spelling appears under Editor → Diagnostics, uses teal dotted underlines alongside compiler squiggles, and reports as Code `SPELL`, Source `Spelling`.

## 42 · .NET build and run

[Milestone 16](https://github.com/starrybloom/mink/milestone/16) · [07 Run & debug](./mink-desktop.pen#U2t1Ed) · [11 Components](./mink-desktop.pen#IfEtO)

| Screen | Issues | Dark | Light |
| --- | --- | --- | --- |
| Target, configuration & framework picker | #92 | [Dark](./mink-desktop.pen#Glqau) | [Light](./mink-desktop.pen#PpeOa) |
| Framework reset notice | #92 | [Dark](./mink-desktop.pen#x5Oes0) | [Light](./mink-desktop.pen#J5s7p) |
| Output · Multi-operation transcript selector | #93 | [Dark](./mink-desktop.pen#i1CHVK) | [Light](./mink-desktop.pen#fgeCx) |
| Output · Bounded transcript & truncation notice | #93 | [Dark](./mink-desktop.pen#M4qHm) | [Light](./mink-desktop.pen#Q0tW7t) |
| Save changes before tool run | #94 | [Dark](./mink-desktop.pen#YjrDR) | [Light](./mink-desktop.pen#aO2wa) |
| Pre-launch save failed | #94 | [Dark](./mink-desktop.pen#Q6x9c) | [Light](./mink-desktop.pen#E4ePQO) |
| Explicit Restore · In progress | #95 | [Dark](./mink-desktop.pen#sASYs) | [Light](./mink-desktop.pen#WyuLm) |
| Restore failed / cancelled | #95 | [Failed dark](./mink-desktop.pen#ZTKFr) / [Light](./mink-desktop.pen#eNMrd) · [Cancelled dark](./mink-desktop.pen#J0jNEX) / [Light](./mink-desktop.pen#g8vzN) |
| Build in progress · Picker changed for next run | #96 | [Dark](./mink-desktop.pen#wEZai) | [Light](./mink-desktop.pen#VU1uw) |
| Build failed / Build cancelled | #96 | [Failed dark](./mink-desktop.pen#s8Ka6G) / [Light](./mink-desktop.pen#gMDEc) · [Cancelled dark](./mink-desktop.pen#rp0nx) / [Light](./mink-desktop.pen#aaCNf) |
| Issues · Build problems with target context | #97 | [Dark](./mink-desktop.pen#S4rFk) | [Light](./mink-desktop.pen#oyByR) |
| Issues · Obsolete build rows cleared | #97 | [Dark](./mink-desktop.pen#jr9Mc) | [Light](./mink-desktop.pen#s0NYsL) |
| Launch profile selector & settings inspector | #98 | [Dark](./mink-desktop.pen#R9zaU) | [Light](./mink-desktop.pen#Tjeel) |
| Web debugging · Waiting for listening | #825 | [Dark](./mink-desktop.pen#FYBjo) | [Light](./mink-desktop.pen#TMlrD) |
| Web debugging · Browser opened once | #825 | [Dark](./mink-desktop.pen#QQvtU) | [Light](./mink-desktop.pen#d3NbyD) |
| Web debugging · Untrusted HTTPS certificate | #825 | [Dark](./mink-desktop.pen#aM7cQ) | [Light](./mink-desktop.pen#L0voE) |
| Web debugging · Missing HTTPS certificate | #825 | [Dark](./mink-desktop.pen#rWcS0) | [Light](./mink-desktop.pen#bHHC0) |
| Web debugging · Browser launch disabled | #825 | [Dark](./mink-desktop.pen#dC52k) | [Light](./mink-desktop.pen#swg0g) |
| Web debugging · Startup failed before listening | #825 | [Dark](./mink-desktop.pen#dmnNi) | [Light](./mink-desktop.pen#Uthn4) |
| Web debugging · Short panel, folded status row | #825, #1013 | [Dark](./mink-desktop.pen#Q9BTnr) | [Light](./mink-desktop.pen#Wlqti) |
| Malformed launch profile error | #98 | [Dark](./mink-desktop.pen#YFWDV) | [Light](./mink-desktop.pen#Zmprc) |
| Run without debugger · Active session & Stop | #99 | [Dark](./mink-desktop.pen#GLzyX) | [Light](./mink-desktop.pen#HksJw) |
| Run session ended / Launch failed | #99 | [Ended dark](./mink-desktop.pen#i923B) / [Light](./mink-desktop.pen#gN4og) · [Launch failed dark](./mink-desktop.pen#m3jiYb) / [Light](./mink-desktop.pen#v1IcLY) |

[Build / Toolbar](./mink-desktop.pen#m9d3CY) mirrors the existing top bar and extends its scheme strip with project, launch profile, host, configuration, status and action states; its variants keep the captured operation target separate from the next operation’s picker. [Build / Outcome](./mink-desktop.pen#jxWG7), [Build / Output panel](./mink-desktop.pen#U5HftC), [Build / Target picker](./mink-desktop.pen#wzErn), [Run / Launch profile](./mink-desktop.pen#o15Oz) and [Build / Save guard](./mink-desktop.pen#ZMDvQ) are reused across all new screens.

## 43 · NuGet package management

[Milestone 17](https://github.com/starrybloom/mink/milestone/17) · [06 NuGet](./mink-desktop.pen#khqBD) · [11 Components](./mink-desktop.pen#IfEtO)

| Screen | Issues | Dark | Light |
| --- | --- | --- | --- |
| Package sources · Resolved offline & malformed entry | #100 | [Dark](./mink-desktop.pen#K9EPK) | [Light](./mink-desktop.pen#vT9oz) |
| Installed · Project references & version provenance | #101 | [Dark](./mink-desktop.pen#WNzzt) | [Light](./mink-desktop.pen#gGjlA) |
| Installed · Project empty state | #101 | [Dark](./mink-desktop.pen#AvJ96) | [Light](./mink-desktop.pen#sgyWq) |
| Browse · Search results for one selected source | #102 | [Dark](./mink-desktop.pen#ehFuo) | [Light](./mink-desktop.pen#ZEBDI) |
| Browse · Searching & Cancel | #102 | [Dark](./mink-desktop.pen#yCY7P) | [Light](./mink-desktop.pen#BGHEE) |
| Browse · Empty, auth failure & cancelled states | #102 | [Dark](./mink-desktop.pen#IvMNW) | [Light](./mink-desktop.pen#IILjw) |
| Install package · Confirmation review | #103 | [Dark](./mink-desktop.pen#YYf1G) | [Light](./mink-desktop.pen#nCMmZ) |
| Install package · In progress | #103 | [Dark](./mink-desktop.pen#n3w5h) | [Light](./mink-desktop.pen#fgPh0) |
| Install package · Failed restore outcome | #103 | [Dark](./mink-desktop.pen#dfdo3) | [Light](./mink-desktop.pen#Y19Is) |
| Updates · Check results (newer, current & unknown) | #104 | [Dark](./mink-desktop.pen#b6gw20) | [Light](./mink-desktop.pen#L1DhIw) |
| Updates · Incomplete results / feed check failed | #104 | [Dark](./mink-desktop.pen#s7ut5j) | [Light](./mink-desktop.pen#o304H) |
| Update package · Confirmation & declaration scope | #105 | [Dark](./mink-desktop.pen#bWEoW) | [Light](./mink-desktop.pen#RcYBI) |
| Update package · Failed & refresh recovery | #105 | [Dark](./mink-desktop.pen#oZuQr) | [Light](./mink-desktop.pen#WevS0) |
| Remove dependency · Confirmation | #106 | [Dark](./mink-desktop.pen#TjtoM) | [Light](./mink-desktop.pen#jqUrK) |
| Transitive-only dependency · Removal unavailable | #106 | [Dark](./mink-desktop.pen#IRvGG) | [Light](./mink-desktop.pen#IvZvQ) |

Package sources resolve offline in priority order from user and workspace `NuGet.config`, marking enabled, disabled, cleared/overridden and malformed entries while stripping credentials from every displayed address and error. Browse stays bound to one selected enabled source and shows explicit Cancel and source-switching cancellation behavior. Install, update and remove confirmations name the exact package, version, source and destination project before writing; updates surface declaration scope and keep Unknown separate from confirmed Up to date results. Failed installs and updates report observed outcomes without claiming an unverified installed state, and Refresh reloads actual resolved state. [#94](./mink-desktop.pen#YjrDR) provides the Save guard when unsaved files exist.

## 33 · Test Explorer and inline test runs

[Milestone 18](https://github.com/starrybloom/mink/milestone/18) · [02 Workbench](./mink-desktop.pen#QeHJo) · [11 Components](./mink-desktop.pen#IfEtO)

| Screen | Issues | Dark | Light |
| --- | --- | --- | --- |
| Test Explorer · Populated tree, selected failure & inline run (baseline) | #108, #112, #115 | [Dark](./mink-desktop.pen#K0ECkV) | [Light](./mink-desktop.pen#q1JWzv) |
| Test Discovery · In progress & multi-target | #107 | [Dark](./mink-desktop.pen#i4kl9) | [Light](./mink-desktop.pen#wwVeR) |
| Test Discovery · No tests found | #107 | [Dark](./mink-desktop.pen#yKCKg) | [Light](./mink-desktop.pen#x0fQk) |
| Test Discovery · Missing runtime | #107 | [Dark](./mink-desktop.pen#h65X5e) | [Light](./mink-desktop.pen#C7elOB) |
| Test Discovery · Failed with stale results | #107 | [Dark](./mink-desktop.pen#ouWWv) | [Light](./mink-desktop.pen#rNCc1) |
| Test Explorer · Grouping and active filter | #108 | [Dark](./mink-desktop.pen#nX9Ds) | [Light](./mink-desktop.pen#sxed6) |
| Test Explorer · No matching filter results | #108 | [Dark](./mink-desktop.pen#BZMiK) | [Light](./mink-desktop.pen#vdY7o) |
| Settings → Testing · Automatic test discovery | #109 | [Dark](./mink-desktop.pen#eFHlo) | [Light](./mink-desktop.pen#F1RdXr) |
| Test Explorer · Restricted workspace and unverified cached results | #109 | [Dark](./mink-desktop.pen#Ed7gW) | [Light](./mink-desktop.pen#A6z4sb) |
| Run single test · Ambiguous parameterized selection | #110 | [Dark](./mink-desktop.pen#SmQ4r) | [Light](./mink-desktop.pen#iBiq0) |
| Group run · In progress and Cancel | #111, #112 | [Dark](./mink-desktop.pen#FIdMl) | [Light](./mink-desktop.pen#nL4Aa) |
| Group run · Cancelled outcome | #111 | [Dark](./mink-desktop.pen#pefLD) | [Light](./mink-desktop.pen#rLzA1) |
| Live outcomes · Failure details and skipped test | #112 | [Dark](./mink-desktop.pen#VptoG) | [Light](./mink-desktop.pen#RQJng) |
| Rerun Failed · Disabled and unavailable test | #113 | [Dark](./mink-desktop.pen#mdC1J) | [Light](./mink-desktop.pen#NRQnK) |
| Open declaration · Ambiguous match and missing source | #114 | [Dark](./mink-desktop.pen#IiCRN) | [Light](./mink-desktop.pen#Te6zF) |
| Inline test actions · CodeLens states and focus | #115 | [Dark](./mink-desktop.pen#ghVjw) | [Light](./mink-desktop.pen#x68kg) |

Extends the [Tests / Explorer](./mink-desktop.pen#EXoCS) baseline across multi-targeted discovery (`net8.0` and `net9.0` kept distinct with runner identity), empty/missing-SDK recovery, failed discovery preserving stale results, `Project → Framework → Class` grouping and filtering, opt-in automatic discovery in Settings → Testing, restricted workspaces with unverified cached results, explicit refusal to silently broaden ambiguous `[Theory]`/`[InlineData]` runs, live group execution and cancellation, failure details with clickable stack frames and skipped reasons, disabled/unavailable `Rerun Failed` handling, declaration disambiguation using [Location result row](./mink-desktop.pen#gESmV) with missing-source fallback, and Visual Studio–style inline CodeLens test strips that never shift gutter line numbers.

## 44 · .NET debugging and breakpoints

[Milestone 19](https://github.com/starrybloom/mink/milestone/19) · [07 Run & debug](./mink-desktop.pen#U2t1Ed) · [08 Settings](./mink-desktop.pen#v2st3) · [11 Components](./mink-desktop.pen#IfEtO) · Section heading [19 · Milestone 19 — Managed Debugging](./mink-desktop.pen#DOQ7o)

| Screen | Issues | Dark | Light |
| --- | --- | --- | --- |
| Debug toolbar lifecycle & top-level Debug menu | #116, #122, #829 | [Dark](./mink-desktop.pen#z5LOA) | [Light](./mink-desktop.pen#bgpzU) |
| Starting · Stop Debugging and Shift+F5 enabled | #829, #116 | [Dark](./mink-desktop.pen#xZxxl) | [Light](./mink-desktop.pen#jvUAW) |
| Intel debugger setup · NETCOREDBG_PATH / PATH and Retry Check | #827, #29, #116 | [Dark](./mink-desktop.pen#QPI5Y) | [Light](./mink-desktop.pen#dyBgr) |
| Settings → Debugger · Managed debugging & Hot Reload | #116, #259 | [Dark](./mink-desktop.pen#u13EG) | [Light](./mink-desktop.pen#mRF3l) |
| Attach to Process dialog | #117 | [Dark](./mink-desktop.pen#p21zgV) | [Light](./mink-desktop.pen#TKFXZ) |
| Attached session state & attach failure | #117 | [Dark](./mink-desktop.pen#GXaTP) | [Light](./mink-desktop.pen#efIqy) |
| Editor gutter breakpoint states & hover bar | #118 | [Dark](./mink-desktop.pen#W30vSG) | [Light](./mink-desktop.pen#uXulD) |
| Inline Breakpoint Settings peek (Conditions & Hit Count) | #119 | [Dark](./mink-desktop.pen#uTrPd) | [Light](./mink-desktop.pen#Zx43w) |
| New Function Breakpoint dialog & states | #120 | [Dark](./mink-desktop.pen#ef1GK) | [Light](./mink-desktop.pen#udSMR) |
| Breakpoints tool window | #821, #118, #119, #120 | [Dark](./mink-desktop.pen#Fccdq) | [Light](./mink-desktop.pen#eiyFg) |
| Exception Settings tool window | #121 | [Dark](./mink-desktop.pen#yP6CO) | [Light](./mink-desktop.pen#UALDY) |
| Inline Exception Helper card | #819, #121, #142 | [Dark](./mink-desktop.pen#ZrxJJ) | [Light](./mink-desktop.pen#NrGoF) |
| Paused editor · Next Statement, Run to Click & PerfTip | #122, #253, #822 | [Dark](./mink-desktop.pen#NigaE) | [Light](./mink-desktop.pen#mIFFc) |
| Call Stack & Threads windows + caller highlight | #123, #822 | [Dark](./mink-desktop.pen#HiugO) | [Light](./mink-desktop.pen#S86v3A) |
| Autos & Locals windows | #124 | [Dark](./mink-desktop.pen#btKz0) | [Light](./mink-desktop.pen#HAmTQ) |
| Watch window & QuickWatch dialog | #125 | [Dark](./mink-desktop.pen#wDGZt) | [Light](./mink-desktop.pen#WxSPk) |
| Editor hover DataTip popover | #823 | [Dark](./mink-desktop.pen#xkDDK) | [Light](./mink-desktop.pen#tZgLm) |
| Pinned DataTips beside source | #242 | [Dark](./mink-desktop.pen#KPgEQ) | [Light](./mink-desktop.pen#l8fXG) |
| Debug Console & Immediate expression prompt | #824 | [Dark](./mink-desktop.pen#TVZjH) | [Light](./mink-desktop.pen#IOw6p) |
| Application Input · Running target, separate from Immediate | #542 | [Dark](./mink-desktop.pen#Nl05C) | [Light](./mink-desktop.pen#J7pXe) |
| Application Input · Closed stream, paused evaluation remains available | #542 | [Dark](./mink-desktop.pen#ikVJl) | [Light](./mink-desktop.pen#l4VfRk) |
| Application Input · Attached target without input bridge | #542 | [Dark](./mink-desktop.pen#To3I2) | [Light](./mink-desktop.pen#seyr3) |
| Application Input · Exited target, pending input discarded | #542 | [Dark](./mink-desktop.pen#Gipy9) | [Light](./mink-desktop.pen#X9rdM) |
| Web debugging · HTTPS trust and browser states (see section 42) | #825 | [Dark](./mink-desktop.pen#aM7cQ) | [Light](./mink-desktop.pen#L0voE) |
| Value inspection · Format specifiers and supported-adapter object-ID fixture | #826 | [Dark](./mink-desktop.pen#w1qOxZ) | [Light](./mink-desktop.pen#YTZ8f) |
| Value inspection · Explicit adapter limitation, isolated expression errors | #826 | [Dark](./mink-desktop.pen#T5pjdV) | [Light](./mink-desktop.pen#mDOwh) |
| Simultaneous sessions picker & Debug sidebar | #126 | [Dark](./mink-desktop.pen#O8wRb) | [Light](./mink-desktop.pen#l4T83) |
| AI debugging context preview & unconfigured state | #142 | [Dark](./mink-desktop.pen#eB6xy) | [Light](./mink-desktop.pen#enfbV) |
| Diagnostic Tools · Live CPU, Memory & Events timeline | #250, #248 | [Dark](./mink-desktop.pen#Z8Rvpp) | [Light](./mink-desktop.pen#Jui8b) |
| PerfTip destination · Exact 00:08.378–00:08.420 interval (42 ms) | #253 | [Dark](./mink-desktop.pen#Qcdyx) | [Light](./mink-desktop.pen#Riurw) |
| Diagnostic Tools · CPU Usage · Unmapped-frame feedback | #251, #833 | [Dark](./mink-desktop.pen#V2FW4x) | [Light](./mink-desktop.pen#MzZww) |
| Diagnostic Tools · Memory Usage · Blocked capture and session-clock markers | #252, #835 | [Dark](./mink-desktop.pen#i7uxoJ) | [Light](./mink-desktop.pen#fj8Kb) |
| Memory capture · Paused running guidance | #834 | [Dark](./mink-desktop.pen#A2Urk3) | [Light](./mink-desktop.pen#c5dzzJ) |
| Memory capture · Timeout with previous snapshots preserved | #835 | [Dark](./mink-desktop.pen#p8b9Hn) | [Light](./mink-desktop.pen#rie5w) |
| Hot Reload (Apply Code Changes) & Rude Edit prompt | #259 | [Dark](./mink-desktop.pen#K0rVjv) | [Light](./mink-desktop.pen#bGihi) |
| Hot Reload · Applied while paused (manual and on save) | #836, #259 | [Dark](./mink-desktop.pen#EQBp0) | [Light](./mink-desktop.pen#pjjyE) |
| Hot Reload batch · Pre-apply compilation/rude-edit failure, zero updates | #837, #824 | [Dark](./mink-desktop.pen#dhyQa) | [Light](./mink-desktop.pen#VNxPQ) |
| Hot Reload batch · Runtime partial failure, process updates disabled | #837, #824 | [Dark](./mink-desktop.pen#AAWZp) | [Light](./mink-desktop.pen#uTk7g) |
| Hot Reload batch · Lost acknowledgement, unknown outcome, restart required | #837, #824 | [Dark](./mink-desktop.pen#wtkJ9) | [Light](./mink-desktop.pen#r4WPMh) |
| Historical Snapshot mode (Step Backward / Forward) | #490 | [Dark](./mink-desktop.pen#XpNAw) | [Light](./mink-desktop.pen#B8oo3z) |
| Narrow · Historical snapshot banner and toolbar overflow (900 × 600) | #868, #490 | [Dark](./mink-desktop.pen#XMmt9) | [Light](./mink-desktop.pen#D9NZxM) |
| Narrow · Exception Helper capped, stack trace scrolls, actions pinned (900 × 600) | #868, #819 | [Dark](./mink-desktop.pen#dlKbo) | [Light](./mink-desktop.pen#QyvEZ) |
| Narrow · Breakpoint settings flips above the line (900 × 600) | #868, #119 | [Dark](./mink-desktop.pen#baDkN) | [Light](./mink-desktop.pen#rGYBp) |
| States · Evaluation pending, process scan, omitted output, ended session kept | #857, #858, #860 | [Dark](./mink-desktop.pen#ZcFZw) | [Light](./mink-desktop.pen#YpZkP) |
| Debugger unavailable · compact dialog, 720 × 480 at 200% (drawn 360 × 240) | #911, #912, #913 | [Dark](./mink-desktop.pen#mb1wi) | [Light](./mink-desktop.pen#mKbJo) |

**Narrow layout rules (#868):** the toolbar keeps Continue, Stop, stepping and the status label; Restart, Hot Reload and, where there is no room, the thread selector move to the overflow menu, and the thread selector shortens to `#12`. The historical banner uses [Debug / Historical banner · Compact](./mink-desktop.pen#VovWB). Exception Helper caps to the visible editor and scrolls only its stack trace. Breakpoint settings flips above the line when there is no room below.

**Break All while stepping (#840):** once the adapter accepts a step or Run to Cursor, the [Stepping toolbar](./mink-desktop.pen#VK9Ev) keeps Break All enabled. Pause and the step commands stay locked only while a request is pending. A pause in a frame with no source shows no current line; the [Call Stack](./mink-desktop.pen#HiugO) stays usable.

**Debugger unavailable dialog (#911–#913):** focus starts on Retry Check and stays inside the dialog (Run Without Debugger, Retry Check, Close, and any focusable content); Esc closes and returns focus to where it was. The card never exceeds the window: header and actions stay pinned, the body alone scrolls vertically and wraps. The state badge text uses primary ink; only its icon and wash use the failure color.

**Apply while paused (#836, #259):** Apply Code Changes stays enabled in the paused toolbar and menu. Manual apply and Hot Reload on File Save apply without resuming; the stop is preserved. The [notice](./mink-desktop.pen#MuxuV) under the breadcrumb (`Debug / Hot Reload notice`), the Debug Console and the status strip say that the call already running finishes the old code and the next call runs the new code. It is dismissible and does not cover code. An update that cannot be applied says why, keeps the edits and never reports success, using the [rude edit prompt](./mink-desktop.pen#K0rVjv) or the [batch failure states](./mink-desktop.pen#dhyQa). The older paused-guidance screenshots in the Wave 2 evidence are superseded.

**Web status on a short panel (#1013):** when the Debug Console is shorter than 320 pt, the web status card folds into one [status row](./mink-desktop.pen#Ilg7Q) (`Debug / Web status row`) so output stays visible at the default height. It holds the heading (warning or failure ink for problems), Check Again only when there is no command to run, and Show Details, which opens the full card with Hide Details in its header. See the [row states](./mink-desktop.pen#dpeW0). A taller panel shows the full card.

**Editor and Explorer:** C# code starts at 80 pt. Explorer headers read Reveal in Explorer, New, Collapse All.

**Historical toolbar (#851):** Continue, Step Over, Step Into and Step Out stay enabled in the [Historical toolbar](./mink-desktop.pen#e8E95); each returns to live debugging first. Step Backward needs at least two snapshots.

**Idle editor context menu (#848):** Toggle Breakpoint (F9), Breakpoint Conditions…, then a separator, Run to Cursor (⌃F10), Add Watch. Ask AI about Frame is disabled unless paused or in Historical mode.

**Exception Settings while idle or running (#846):** rules stay editable and no "adapter does not support" notice shows until an adapter has reported it. A failed Add keeps the typed name and shows the reason in one line of failure text under the field.

**Hover DataTip limits (#865):** a repeated object shows `{circular reference}` in secondary text with no disclosure triangle. Where a value cannot be assigned, Set Value is disabled.

The paired debugger screens reuse the shared [Debug / Unified toolbar](./mink-desktop.pen#e0QWm) variants component (8 states), native [Paused source](./mink-desktop.pen#uYAY7) / [Light](./mink-desktop.pen#WASd4) where paused, [macOS / Menu bar · Dark](./mink-desktop.pen#ohW8K) / [Light](./mink-desktop.pen#lJph6) where a menu is shown, and [Shell / Desktop](./mink-desktop.pen#g2I9B). Settings → Debugger lives on **08 Settings** alongside [Settings · Editor](./mink-desktop.pen#W5BvR) / [Light](./mink-desktop.pen#CJFee).

**Wave 1 design evidence:** [Starting D](https://github.com/user-attachments/assets/2b6f8645-738c-4882-a793-40114982bef8) / [L](https://github.com/user-attachments/assets/ebc17d84-d843-4830-9113-c54475f89f41), [Intel setup D](https://github.com/user-attachments/assets/04791fdb-bc7e-427b-9f85-7a80c50f8b04) / [L](https://github.com/user-attachments/assets/3d53687b-5193-4f95-9129-4a1839196b2e), [filtering disclosure D](https://github.com/user-attachments/assets/d5a00238-2979-4537-b775-0664ff7c5009) / [L](https://github.com/user-attachments/assets/3c2daa28-aaf8-426b-8e8e-ab7b936b5889), [Copy All Frames D](https://github.com/user-attachments/assets/529b06c6-ef9c-444b-82da-183771915fe5) / [L](https://github.com/user-attachments/assets/9cb55851-7268-4a63-8b31-237d77e87f8e), [PerfTip origin D](https://github.com/user-attachments/assets/b50c6680-e9be-4dc7-b4cf-b270b4782eae) / [L](https://github.com/user-attachments/assets/f1a1d4cf-8aa7-480d-a35a-f8f3aa616dbf) → [selected interval D](https://github.com/user-attachments/assets/8cab1060-fa1a-4cb2-880f-3f3600757ad1) / [L](https://github.com/user-attachments/assets/74bcfd3e-599e-41e3-9a94-d0fd0e929ab3). Settings disclose best-effort netcoredbg property/operator filtering. Copy All Frames respects Show External Code. Intel recovery reflects the official 3.2.0-1092 release's lack of a macOS x64 asset; Retry Check does not install a tool. These are approved design states, not proof of process cleanup, clipboard behavior, adapter compatibility, native keyboard/VoiceOver behavior or runtime timeline filtering.

**Wave 2 design evidence:** [blocked capture D](https://github.com/user-attachments/assets/3a598a2f-a5dd-4187-bdfe-7cb5f71cabb7) / [L](https://github.com/user-attachments/assets/f2d547bd-28e5-431e-aaa4-4ee95cda7f56), [timeout D](https://github.com/user-attachments/assets/60138161-9de2-4361-b56f-25ad03b8f924) / [L](https://github.com/user-attachments/assets/4dd9ab0c-55a0-498c-a349-a9e3fe31c24c), [paused heap capture D](https://github.com/user-attachments/assets/1072f0f9-16a6-4765-bc91-72a156e30976) / [L](https://github.com/user-attachments/assets/4057b33c-5438-4bbe-b9da-58ea140ea40f), [unmapped CPU D](https://github.com/user-attachments/assets/d1496ccb-7b86-44ab-9376-d819c69a5641) / [L](https://github.com/user-attachments/assets/12658a58-5588-40a7-82e8-c74cf699d911), [paused Hot Reload D](https://github.com/user-attachments/assets/2487d7fe-2a9b-4670-9608-cbb5dfa28c9f) / [L](https://github.com/user-attachments/assets/22694eec-3bf4-4f63-b6dc-e4c1e26bfdda), [batch validation D](https://github.com/user-attachments/assets/58eb8fc7-4365-4b47-9d57-41261b429771) / [L](https://github.com/user-attachments/assets/19ce56af-49a5-47b0-b8af-f47afbdd95b0), [partial apply D](https://github.com/user-attachments/assets/8ffa6586-8b26-4f8f-9a0a-91faf99fb951) / [L](https://github.com/user-attachments/assets/9d82fb9c-4850-4c24-b674-b16ea8e9634f), [uncertain apply D](https://github.com/user-attachments/assets/6c9c2072-6aba-4118-b807-333e281fdccd) / [L](https://github.com/user-attachments/assets/8cb9cd62-c457-4937-9213-48ab97fccb9f). Snapshot markers use the session-elapsed axis; failed attempts create no successful snapshot marker. Paused capture explains the running requirement immediately and never implies queuing or auto-resume (Hot Reload applies while paused; see the #836 note below). Batch validation shows zero updates; partial or uncertain runtime application cannot roll back and disables both manual and on-save updates for that process. The module/file/reason text matches the Debug Console in each batch state. This is design evidence; live collection, source resolution, atomic validation, runtime acknowledgements and process gating remain QA requirements.

**Wave 3 design evidence:** [Application Input · running D](https://github.com/user-attachments/assets/4a71feb0-57cb-4000-a4df-1774426da5c8) / [L](https://github.com/user-attachments/assets/a227623b-4050-4bf4-82b2-e1dd1ab0f80a), [Application Input · closed D](https://github.com/user-attachments/assets/fc35e2d5-2b03-4bab-9bbe-826574f7e537) / [L](https://github.com/user-attachments/assets/b480eabe-aa93-4b19-99ec-989685b67523), [Application Input · attached D](https://github.com/user-attachments/assets/5dcfbe80-ede7-4558-9308-02005541823d) / [L](https://github.com/user-attachments/assets/2e5b227c-5073-4b80-be57-e22bb8f90536), [Application Input · exited D](https://github.com/user-attachments/assets/78cf327a-64a6-47f9-ba24-57104b900e2f) / [L](https://github.com/user-attachments/assets/cf1e2504-a7f7-42f1-8267-2bea563a9542), [Web · waiting D](https://github.com/user-attachments/assets/1a7210cb-ed46-4dbc-93ae-94da65ad66a7) / [L](https://github.com/user-attachments/assets/d6e0b0df-761b-45e5-aebf-493f278919ee), [Web · browser opened D](https://github.com/user-attachments/assets/c72f56fc-d6db-4d38-a2de-8e6d1e5c1ffd) / [L](https://github.com/user-attachments/assets/1fc013b6-c3d7-4ae5-a8cc-8b9a43ba2b3a), [Web · untrusted certificate D](https://github.com/user-attachments/assets/02563805-9939-4e91-91fb-a65e5cfbffe2) / [L](https://github.com/user-attachments/assets/0907965d-c209-4fc7-b47a-3faa349b2da4), [Web · missing certificate D](https://github.com/user-attachments/assets/3990d53e-3a92-40ce-8b57-22ebe9af1e4b) / [L](https://github.com/user-attachments/assets/5eb0bd1f-470c-4cfb-bbba-125dbbdaeb87), [Web · browser off D](https://github.com/user-attachments/assets/a5b2dcf8-dc77-4f0e-96a4-55ad156d053d) / [L](https://github.com/user-attachments/assets/c148394d-2fe7-4a6b-8fd2-77e0e9f4aa0b), [Web · startup failed D](https://github.com/user-attachments/assets/1c258a1f-bce7-4d58-9607-3028bcbfa3f7) / [L](https://github.com/user-attachments/assets/1d5ad013-c238-43a9-bf0a-38f6fa46ea52), [Values · supported fixture D](https://github.com/user-attachments/assets/9371af13-5336-44c7-93c1-c1c9cadaf62b) / [L](https://github.com/user-attachments/assets/bd7a249f-c1be-4094-93ed-9046f81cb69b), [Values · adapter limitation D](https://github.com/user-attachments/assets/b7899203-dfe5-43f4-b6e9-686d4a000249) / [L](https://github.com/user-attachments/assets/c7cb96df-863f-4ff7-beb3-02872a2b26fc). Application Input names its process and stays separate from Immediate; closed, attached and exited states retain explicit explanations. Web recovery distinguishes missing and untrusted certificates, requires deliberate trust changes and opens the browser only after listening. Value-format and object-ID examples include a supported-adapter fixture and an explicit unsupported outcome; they do not establish netcoredbg capabilities.

**Native interaction contract:** Keep selection separate from focus: the CPU source row, Application Input and explicit evaluation examples show focus rings, while the selected session uses a selection fill and label. Disabled actions have adjacent explanations. Use native accessible names, keyboard activation, status announcements and focus restoration; retain static labels under Reduce Motion. Reference-size light/dark screenshots were inspected; compact 720 × 480 layout, 200% zoom, VoiceOver, actual keyboard routing, Increase Contrast and runtime behavior still require native QA. Reuse shell/toolbar instances and native table/menu/input patterns; no additional reusable component library was introduced.

## Application shell checkpoint

[Board 10 dark](../pencil/mink-desktop.pen#LR1a1) / [light](../pencil/mink-desktop.pen#GBIvz) shows the [shared workspace toolbar](./mink-desktop.pen#kBALD), [compact toolbar](../pencil/mink-desktop.pen#OW0Qa), [status strip](../pencil/mink-desktop.pen#ZJ0vq) and [Output](../pencil/mink-desktop.pen#vsawX). Sections 23–25 use live instances. These are visual state links, not a clickable prototype.

| Screen | Pencil · D / L | Description and next state |
|---|---|---|
| Launch routing | [Home](../pencil/mink-desktop.pen#H9q5V) / [Standalone](../pencil/mink-desktop.pen#eUEjH) | [#772](https://github.com/starrybloom/mink/issues/772) · No location → Home. File → standalone. Workspace → [opening](../pencil/mink-desktop.pen#jBpdt) → navigator. Reuse one window. |
| Navigator only | [M2ddTg](../pencil/mink-desktop.pen#M2ddTg) / [FPufs](../pencil/mink-desktop.pen#FPufs) | [#774](https://github.com/starrybloom/mink/issues/774) · Open Order.cs. Toggle navigation, Properties or Output independently. |
| Editor only | [f2cFq](../pencil/mink-desktop.pen#f2cFq) / [IqvXZ](../pencil/mink-desktop.pen#IqvXZ) | [#776](https://github.com/starrybloom/mink/issues/776) · Hide the navigator and reclaim 264 pt. Show it again to restore the previous width and selection. |
| Inspector open | [BNPGi](../pencil/mink-desktop.pen#BNPGi) / [A7AE1](../pencil/mink-desktop.pen#A7AE1) | #774 · Properties takes 336 pt from the editor width. Close to return to Navigator only. |
| Output open | [plAtg](../pencil/mink-desktop.pen#plAtg) / [joYgN](../pencil/mink-desktop.pen#joYgN) | #774 · Build output takes 190 pt from editor height, leaving the sidebar and status in place. |
| No document selected | [t5LnC](../pencil/mink-desktop.pen#t5LnC) / [c5cAp](../pencil/mink-desktop.pen#c5cAp) | [#777](https://github.com/starrybloom/mink/issues/777) · Closing the last tab clears document details. Compare [no workspace](../pencil/mink-desktop.pen#a0Di37), which has no branch or target. |
| Long workspace name | [zADe5](../pencil/mink-desktop.pen#zADe5) / [Ptz1x](../pencil/mink-desktop.pen#Ptz1x) | [#773](https://github.com/starrybloom/mink/issues/773) · Reveal the full title without moving traffic lights or Run. |
| Status detail | [aLfIy](../pencil/mink-desktop.pen#aLfIy) / [QdUWU](../pencil/mink-desktop.pen#QdUWU) | #777 · The toolbar and bottom-left status show the same workspace activity, including builds, restore, analysis and refactoring. Ready is independent of Run availability. Activity variants are implemented without dedicated screens. Click document metrics to reveal encoding and line endings above the 24 pt strip. |
| Compact navigator | [P36ZK5](../pencil/mink-desktop.pen#P36ZK5) / [S77Nd](../pencil/mink-desktop.pen#S77Nd) | #776 · At 720 × 480 move the view selector to the footer, without duplicating it in the header. |
| Compact editor | [MoeKW](../pencil/mink-desktop.pen#MoeKW) / [R5a65S](../pencil/mink-desktop.pen#R5a65S) | [#778](https://github.com/starrybloom/mink/issues/778) · Hide the navigator. Keep the primary action, search and More visible. |
| Compact actions | [X8zom](../pencil/mink-desktop.pen#X8zom) / [ALQkF](../pencil/mink-desktop.pen#ALQkF) | #778 · Open More for destination, branch, inspector and terminal. Escape returns focus to More. |
| Run unavailable | [rsDs9](../pencil/mink-desktop.pen#rsDs9) / [YNvMT](../pencil/mink-desktop.pen#YNvMT) | [#775](https://github.com/starrybloom/mink/issues/775) · Explain why Run is unavailable. Choose a runnable target to restore the ready state. |
| Full Screen · Navigator | [lkLDl](../pencil/mink-desktop.pen#lkLDl) / [OC7RP](../pencil/mink-desktop.pen#OC7RP) | #773 · Place Back and Forward after Exit Full Screen. Use the left rail to toggle the navigator. |
| Full Screen · Editor only | [egrSq](../pencil/mink-desktop.pen#egrSq) / [rVXLJ](../pencil/mink-desktop.pen#rVXLJ) | #773 · Exit Full Screen with navigation hidden → Editor only. |

**Native checks still needed:** dragging and traffic lights, persistent sidebar width, keyboard access to disabled explanations, task routing and restoration after resizing. No issue is closed by the visual pass.

## Home checkpoint

Page **03 Home** · [Home milestone](https://github.com/starrybloom/mink/milestone/114) · [Board 09 dark](../pencil/mink-desktop.pen#u4WP4) / [light](../pencil/mink-desktop.pen#Sxr3E). Start with Open or No Recents. Existing history, type filtering and empty states are in the [inventory](#screen-inventory). The following are the new pairs.

| Screen | Pencil · D / L | Description |
|---|---|---|
| Keyboard selection | [BqQLZ](../pencil/mink-desktop.pen#BqQLZ) / [K3wnD](../pencil/mink-desktop.pen#K3wnD) | #779–781, #786 · At 840 × 540, focus reveals the full path. Distinguish same-name solutions, folders and projects. Return opens the selection. |
| Filter by parent path | [uh4dv](../pencil/mink-desktop.pen#uh4dv) / [wDXf9](../pencil/mink-desktop.pen#wDXf9) | #784 · “Platform” matches three paths. Clear restores the prior selection without opening it. |
| Pinned location menu | [FzeeZ](../pencil/mink-desktop.pen#FzeeZ) / [bxFfv](../pencil/mink-desktop.pen#bxFfv) | #783, #786 · Unpin with the keyboard. Escape returns focus to the row. |
| After unpinning | [eWw4r](../pencil/mink-desktop.pen#eWw4r) / [cg9fG](../pencil/mink-desktop.pen#cg9fG) | #783 · Harbor returns to chronological order exactly once. |
| Pin recent location | [k70CH](../pencil/mink-desktop.pen#k70CH) / [JwRP5](../pencil/mink-desktop.pen#JwRP5) | #783 · Pin Harbor again without opening it. |
| Compact filtered list | [lQx8B](../pencil/mink-desktop.pen#lQx8B) / [lpNen](../pencil/mink-desktop.pen#lpNen) | #787 · At 620 × 480, keep pinned and recent matches visible, drop timestamps and preserve the parent path. |
| Volume offline | [d1Cux](../pencil/mink-desktop.pen#d1Cux) / [Z63sc](../pencil/mink-desktop.pen#Z63sc) | #785 · Reconnect the Work volume, retry, locate or remove the pinned project. |
| Permission denied | [ZP8CQ](../pencil/mink-desktop.pen#ZP8CQ) / [SIhMp](../pencil/mink-desktop.pen#SIhMp) | #785 · Request read access rather than treating an unreadable project as missing. |
| Wrong replacement type | [a3HSkh](../pencil/mink-desktop.pen#a3HSkh) / [J7o0S](../pencil/mink-desktop.pen#J7o0S) | #785 · Reject a solution chosen instead of a project. Cancel keeps the original path and pin. |
| Location restored | [jJyVE](../pencil/mink-desktop.pen#jJyVE) / [Xgs5a](../pencil/mink-desktop.pen#Xgs5a) | #785 · Retry restores the pinned project. A different location requires its own trust decision. |
| After removing a recent | [x7pGi](../pencil/mink-desktop.pen#x7pGi) / [l0U8H](../pencil/mink-desktop.pen#l0U8H) | #6, #786 · Focus moves to the next surviving row. No files change. |
| Clear recent history | [gKkhf](../pencil/mink-desktop.pen#gKkhf) / [yJY8f](../pencil/mink-desktop.pen#yJY8f) | #6 · Cancel preserves selection. Clear All leads to No Recents. |

**Native checks still needed:** keyboard order and Escape, one request per activation, VoiceOver names, scroll retention during resize, history updates without focus theft (#782), pin persistence and cancelled picker behavior. A static design cannot verify these.

## Screen inventory

Launch artwork studies (not app states): [First Light](../pencil/mink-desktop.pen#vtE0k), [Refraction](../pencil/mink-desktop.pen#J7IESv), [Night Shift](../pencil/mink-desktop.pen#oZ4Eu), [Overdrive](../pencil/mink-desktop.pen#I4CJd), [Event Horizon](../pencil/mink-desktop.pen#UBZkk), [Folded Worlds](../pencil/mink-desktop.pen#UjXC3), [Signal](../pencil/mink-desktop.pen#YFtj3).

| Screen | Pencil · D / L | Description |
|---|---|---|
| 01 Color & typography | [t78YdF](../pencil/mink-desktop.pen#t78YdF) / [kxCFf](../pencil/mink-desktop.pen#kxCFf) | Semantic surfaces, text, feedback and type scale |
| 02 Window & controls | [zJe9N](../pencil/mink-desktop.pen#zJe9N) / [i8kMQf](../pencil/mink-desktop.pen#i8kMQf) | Toolbar, breadcrumbs, Ready/Running/Paused, preferences |
| 03 C# editor & debugging | [gi2ia](../pencil/mink-desktop.pen#gi2ia) / [QGF6D](../pencil/mink-desktop.pen#QGF6D) | Syntax, CodeLens, breakpoint and execution line |
| 04 Icon library | [d7Qq7](../pencil/mink-desktop.pen#d7Qq7) / [cMEQB](../pencil/mink-desktop.pen#cMEQB) | Added five window and system glyphs |
| 05 Interaction & feedback | [y1ih4t](../pencil/mink-desktop.pen#y1ih4t) / [wTrUd](../pencil/mink-desktop.pen#wTrUd) | Six interaction states and three reusable feedback templates |
| 06 Window modes | [exaYs](../pencil/mink-desktop.pen#exaYs) / [aKRC6](../pencil/mink-desktop.pen#aKRC6) | New: scaled geometry, compact toolbar and overflow menu |
| 07 Documents & inspector | [axoUr](../pencil/mink-desktop.pen#axoUr) / [YQIDy](../pencil/mink-desktop.pen#YQIDy) | New: dirty and pinned strips, chooser, expanded Properties |
| 08 Window transitions | [e7ahvJ](../pencil/mink-desktop.pen#e7ahvJ) / [B5YrQ](../pencil/mink-desktop.pen#B5YrQ) | New: close, recovery, bounded progress and failed open |
| 09 Home & recent work | [u4WP4](../pencil/mink-desktop.pen#u4WP4) / [Sxr3E](../pencil/mink-desktop.pen#Sxr3E) | Launch actions, focused location, missing location and context menu |
| 10 Application shell | [LR1a1](../pencil/mink-desktop.pen#LR1a1) / [GBIvz](../pencil/mink-desktop.pen#GBIvz) | 52 pt unified toolbar, compact actions, global status and Output. |
| 11 Workbench interactions | [GhcSX](../pencil/mink-desktop.pen#GhcSX) / [h6orWk](../pencil/mink-desktop.pen#h6orWk) | Workspace actions, tabs, commands, chooser, resize and Issues. |
| 12 Native macOS | [dmEa2](../pencil/mink-desktop.pen#dmEa2) / [hqqDu](../pencil/mink-desktop.pen#hqqDu) | Shared menus, open panel and responder rules. |
| 02 Open | [H9q5V](../pencil/mink-desktop.pen#H9q5V) / [iZ7n6](../pencil/mink-desktop.pen#iZ7n6) | Home entry → recent, project picker or direct open |
| 02 Project Selector | [FaHEs](../pencil/mink-desktop.pen#FaHEs) / [bSY9x](../pencil/mink-desktop.pen#bSY9x) | Select a project before opening |
| 02 Missing Project | [bUKh2](../pencil/mink-desktop.pen#bUKh2) / [TuP7j](../pencil/mink-desktop.pen#TuP7j) | A single recent item is unavailable |
| 02 No Recents | [cvM8I](../pencil/mink-desktop.pen#cvM8I) / [y0Hfs](../pencil/mink-desktop.pen#y0Hfs) | History read succeeded but returned no items |
| 03 No File Open | [zsp0W](../pencil/mink-desktop.pen#zsp0W) / [N8ZUz](../pencil/mink-desktop.pen#N8ZUz) | Solution open, silhouette only  · Zoom [IbgND](../pencil/mink-desktop.pen#IbgND) / [fnqLo](../pencil/mink-desktop.pen#fnqLo) · Full Screen [E9zpeX](../pencil/mink-desktop.pen#E9zpeX) / [hh2Xq](../pencil/mink-desktop.pen#hh2Xq) |
| 03 File View | [g9E2AC](../pencil/mink-desktop.pen#g9E2AC) / [MlKjn](../pencil/mink-desktop.pen#MlKjn) | Repository navigator and editor  · Zoom [KzSqX](../pencil/mink-desktop.pen#KzSqX) / [ksW9F](../pencil/mink-desktop.pen#ksW9F) · Full Screen [naJTX](../pencil/mink-desktop.pen#naJTX) / [V22Z55](../pencil/mink-desktop.pen#V22Z55) |
| 04 Debug Workspace | [dZcUd](../pencil/mink-desktop.pen#dZcUd) / [d9RsWz](../pencil/mink-desktop.pen#d9RsWz) | Paused statement and console  · Zoom [iV8mL](../pencil/mink-desktop.pen#iV8mL) / [r4nCNq](../pencil/mink-desktop.pen#r4nCNq) · Full Screen [jFUdM](../pencil/mink-desktop.pen#jFUdM) / [NIjnh](../pencil/mink-desktop.pen#NIjnh) |
| 04 Run toolbar states | [q0xswy](../pencil/mink-desktop.pen#q0xswy) / [f4xbf](../pencil/mink-desktop.pen#f4xbf) | Ready, Running and Paused specimens |
| 05 Settings · Editor | [W5BvR](../pencil/mink-desktop.pen#W5BvR) / [CJFee](../pencil/mink-desktop.pen#CJFee) | Scope and grouped preferences |
| 05 Settings · Search | [o927X](../pencil/mink-desktop.pen#o927X) / [YeRAe](../pencil/mink-desktop.pen#YeRAe) | Cross-category results |
| 05 Settings · Extensions → Language plugins | [Dark](./mink-desktop.pen#LIX3u) / [Light](./mink-desktop.pen#J8DST) | C#, Razor and Markdown default to on, TypeScript to off. Select C# to inspect the extension ID, supported files and features or restart Roslyn. |
| 05 Settings · Extensions → Preferred provider menu | [Dark](./mink-desktop.pen#Dp44x) / [Light](./mink-desktop.pen#fW0ut) | Choose a provider for the selected language without changing its app-wide switch. |
| 05 Settings · Extensions → Roslyn unavailable | [Dark](./mink-desktop.pen#cYxzJ) / [Light](./mink-desktop.pen#Mep3k) | C# stays enabled when Roslyn is missing. Restore the executable and retry. |
| 06 NuGet Manager | [khqBD](../pencil/mink-desktop.pen#khqBD) / [bY68k](../pencil/mink-desktop.pen#bY68k) | Installed list → project version selection  · Zoom [DJzVR](../pencil/mink-desktop.pen#DJzVR) / [m0lbKI](../pencil/mink-desktop.pen#m0lbKI) · Full Screen [whEJS](../pencil/mink-desktop.pen#whEJS) / [Q8j0ob](../pencil/mink-desktop.pen#Q8j0ob) · States [43 · NuGet package management](#43--nuget-package-management) |
| 07 Git Changes | [N6hE4](../pencil/mink-desktop.pen#N6hE4) / [WS8gL](../pencil/mink-desktop.pen#WS8gL) | Staging and split diff → branch, stash or push  · Zoom [JXWcv](../pencil/mink-desktop.pen#JXWcv) / [YmDF3](../pencil/mink-desktop.pen#YmDF3) · Full Screen [A1oyW](../pencil/mink-desktop.pen#A1oyW) / [FUtfU](../pencil/mink-desktop.pen#FUtfU) |
| 07 Git History | [mRtSK](../pencil/mink-desktop.pen#mRtSK) / [f6795](../pencil/mink-desktop.pen#f6795) | Commit → checks, reviewers and file statistics  · Zoom [BuSat](../pencil/mink-desktop.pen#BuSat) / [K0VGdd](../pencil/mink-desktop.pen#K0VGdd) · Full Screen [cxHo5](../pencil/mink-desktop.pen#cxHo5) / [sKnKH](../pencil/mink-desktop.pen#sKnKH) |
| 08 Switch Branch | [U1SKqq](../pencil/mink-desktop.pen#U1SKqq) / [pNhBK](../pencil/mink-desktop.pen#pNhBK) | Branch selector anchored to sidebar  · Zoom [TLNsS](../pencil/mink-desktop.pen#TLNsS) / [d1cQy](../pencil/mink-desktop.pen#d1cQy) · Full Screen [C1kwow](../pencil/mink-desktop.pen#C1kwow) / [mpmL0](../pencil/mink-desktop.pen#mpmL0) |
| 08 Stash Changes | [rpCGF](../pencil/mink-desktop.pen#rpCGF) / [y9OzB](../pencil/mink-desktop.pen#y9OzB) | Preserve local changes before switching  · Zoom [yFa4s](../pencil/mink-desktop.pen#yFa4s) / [mIyWH](../pencil/mink-desktop.pen#mIyWH) · Full Screen [yXg88](../pencil/mink-desktop.pen#yXg88) / [DBvb8](../pencil/mink-desktop.pen#DBvb8) |
| 09 Review Push | [Ea57V](../pencil/mink-desktop.pen#Ea57V) / [VZNBB](../pencil/mink-desktop.pen#VZNBB) | Confirm outgoing commits → checks  · Zoom [zc0Lj](../pencil/mink-desktop.pen#zc0Lj) / [GypPw](../pencil/mink-desktop.pen#GypPw) · Full Screen [Kgc38](../pencil/mink-desktop.pen#Kgc38) / [cbreT](../pencil/mink-desktop.pen#cbreT) |
| 09 Pre-push Running | [rSTpg](../pencil/mink-desktop.pen#rSTpg) / [gAmDL](../pencil/mink-desktop.pen#gAmDL) | Hook execution and live log  · Zoom [r3Mwz](../pencil/mink-desktop.pen#r3Mwz) / [gYAfk](../pencil/mink-desktop.pen#gYAfk) · Full Screen [L4TKz7](../pencil/mink-desktop.pen#L4TKz7) / [H7ePq1](../pencil/mink-desktop.pen#H7ePq1) |
| 09 Pre-push Failed | [Bi5T7](../pencil/mink-desktop.pen#Bi5T7) / [sgzh3](../pencil/mink-desktop.pen#sgzh3) | Failed hook → review output and retry  · Zoom [SJo5d](../pencil/mink-desktop.pen#SJo5d) / [ARBGT](../pencil/mink-desktop.pen#ARBGT) · Full Screen [V5kJHx](../pencil/mink-desktop.pen#V5kJHx) / [qzCYA](../pencil/mink-desktop.pen#qzCYA) |
| 10 Resolve Conflict | [Ycd3C](../pencil/mink-desktop.pen#Ycd3C) / [Fu9Dn](../pencil/mink-desktop.pen#Fu9Dn) | Conflict tree → three-way merge tab  · Zoom [aKDYE](../pencil/mink-desktop.pen#aKDYE) / [EGewl](../pencil/mink-desktop.pen#EGewl) · Full Screen [j1gge](../pencil/mink-desktop.pen#j1gge) / [RVPPv](../pencil/mink-desktop.pen#RVPPv) |
| 11 Loading history | [KB0TG](../pencil/mink-desktop.pen#KB0TG) / [VUF0c](../pencil/mink-desktop.pen#VUF0c) | Open → loading → list, empty or error · #782 |
| 11 History unavailable | [cFl0T](../pencil/mink-desktop.pen#cFl0T) / [y55SIF](../pencil/mink-desktop.pen#y55SIF) | History read error → retry · #782 |
| 11 No matching projects | [L2fuJ](../pencil/mink-desktop.pen#L2fuJ) / [AmTc2](../pencil/mink-desktop.pen#AmTc2) | Filter → Clear Search · #784 |
| 11 Compact Home | [YzmgI](../pencil/mink-desktop.pen#YzmgI) / [yIynz](../pencil/mink-desktop.pen#yIynz) | Narrow Open variant with file actions · #780, #787 |
| 12 Narrow workspace | [k41uPq](../pencil/mink-desktop.pen#k41uPq) / [G16VHO](../pencil/mink-desktop.pen#G16VHO) | File View at narrow width · #778 |
| 12 Narrow toolbar actions | [yojXH](../pencil/mink-desktop.pen#yojXH) / [QLIcp](../pencil/mink-desktop.pen#QLIcp) | Narrow workspace → overflow · #775–778 |
| 12 Standalone document | [eUEjH](../pencil/mink-desktop.pen#eUEjH) / [B9z9RI](../pencil/mink-desktop.pen#B9z9RI) | Open File without a solution · #772, #777, #804  · Zoom [ACPe0](../pencil/mink-desktop.pen#ACPe0) / [iZ1JL](../pencil/mink-desktop.pen#iZ1JL) · Full Screen [bmpwL](../pencil/mink-desktop.pen#bmpwL) / [EyqEr](../pencil/mink-desktop.pen#EyqEr) |
| 12 Empty workspace | [a0Di37](../pencil/mink-desktop.pen#a0Di37) / [lSbWn](../pencil/mink-desktop.pen#lSbWn) | No build target or branch · #775–776  · Zoom [YRFME](../pencil/mink-desktop.pen#YRFME) / [BGkkZ](../pencil/mink-desktop.pen#BGkkZ) · Full Screen [j7UFp](../pencil/mink-desktop.pen#j7UFp) / [zOeCB](../pencil/mink-desktop.pen#zOeCB) |
| 13 Unsaved tabs & close hover | [j1Rzb](../pencil/mink-desktop.pen#j1Rzb) / [Qy0Xp](../pencil/mink-desktop.pen#Qy0Xp) | Duplicate names and dirty close → confirmation · #790–791  · Zoom [NXF2U](../pencil/mink-desktop.pen#NXF2U) / [Id4s0](../pencil/mink-desktop.pen#Id4s0) · Full Screen [HPKaP](../pencil/mink-desktop.pen#HPKaP) / [e7LxZZ](../pencil/mink-desktop.pen#e7LxZZ) |
| 13 Pinned tabs & reorder | [zaDNf](../pencil/mink-desktop.pen#zaDNf) / [sg88B](../pencil/mink-desktop.pen#sg88B) | Drag preview and insertion line · #792  · Zoom [KkjDz](../pencil/mink-desktop.pen#KkjDz) / [qcPQP](../pencil/mink-desktop.pen#qcPQP) · Full Screen [jWpQP](../pencil/mink-desktop.pen#jWpQP) / [GXJKo](../pencil/mink-desktop.pen#GXJKo) |
| 13 Open documents chooser | [OD5jI](../pencil/mink-desktop.pen#OD5jI) / [HcKpj](../pencil/mink-desktop.pen#HcKpj) | Tab overflow → filter and switch · #793  · Zoom [e3hvp](../pencil/mink-desktop.pen#e3hvp) / [reGcK](../pencil/mink-desktop.pen#reGcK) · Full Screen [izeQn](../pencil/mink-desktop.pen#izeQn) / [tid1Z](../pencil/mink-desktop.pen#tid1Z) |
| 13 Properties · resize hover | [c4VUEY](../pencil/mink-desktop.pen#c4VUEY) / [nKFJN](../pencil/mink-desktop.pen#nKFJN) | 264-point inspector → drag · #774, #794–795 |
| 13 Properties · resizing | [JRV0z](../pencil/mink-desktop.pen#JRV0z) / [VRP4t](../pencil/mink-desktop.pen#VRP4t) | 336-point inspector and collapsed console · #774, #794–795  · Zoom [Yb5FE](../pencil/mink-desktop.pen#Yb5FE) / [h5fXag](../pencil/mink-desktop.pen#h5fXag) · Full Screen [xqIQY](../pencil/mink-desktop.pen#xqIQY) / [W74rTC](../pencil/mink-desktop.pen#W74rTC) |
| 13 Workspace summary | [wdEtC](../pencil/mink-desktop.pen#wdEtC) / [DoYwV](../pencil/mink-desktop.pen#DoYwV) | Earlier silhouette. See [workspace actions](#workbench-checkpoint) for #788. |
| 14 Save before closing | [SYeIo](../pencil/mink-desktop.pen#SYeIo) / [q2OAZ](../pencil/mink-desktop.pen#q2OAZ) | Unsaved tab → save decision · #791, #800  · Zoom [JZOQ4](../pencil/mink-desktop.pen#JZOQ4) / [a1wzZ](../pencil/mink-desktop.pen#a1wzZ) · Full Screen [aAoX1](../pencil/mink-desktop.pen#aAoX1) / [Ux2mW](../pencil/mink-desktop.pen#Ux2mW) |
| 14 Recover unsaved edits | [DqopT](../pencil/mink-desktop.pen#DqopT) / [FkrTf](../pencil/mink-desktop.pen#FkrTf) | Interrupted edits → review copy · #800  · Zoom [LPlkd](../pencil/mink-desktop.pen#LPlkd) / [z5XYQF](../pencil/mink-desktop.pen#z5XYQF) · Full Screen [G98rw](../pencil/mink-desktop.pen#G98rw) / [UEPks](../pencil/mink-desktop.pen#UEPks) |
| 14 Inactive window | [tn8ml](../pencil/mink-desktop.pen#tn8ml) / [ApoPE](../pencil/mink-desktop.pen#ApoPE) | Window loses key status · #802  · Zoom [K0TxX](../pencil/mink-desktop.pen#K0TxX) / [p9chI](../pencil/mink-desktop.pen#p9chI) · Full Screen [eYwjj](../pencil/mink-desktop.pen#eYwjj) / [HFxLu](../pencil/mink-desktop.pen#HFxLu) |
| 14 Opening workspace | [jBpdt](../pencil/mink-desktop.pen#jBpdt) / [Nzvp7](../pencil/mink-desktop.pen#Nzvp7) | Switch → cancel, success or failure · #805–806  · Zoom [p62an](../pencil/mink-desktop.pen#p62an) / [VfkrP](../pencil/mink-desktop.pen#VfkrP) · Full Screen [Hqo3a](../pencil/mink-desktop.pen#Hqo3a) / [J7h3qk](../pencil/mink-desktop.pen#J7h3qk) |
| 14 Workspace unavailable | [zGij1](../pencil/mink-desktop.pen#zGij1) / [WFap0](../pencil/mink-desktop.pen#WFap0) | Preserve current workspace → retry or locate · #807, #809  · Zoom [NuDjn](../pencil/mink-desktop.pen#NuDjn) / [eUhmG](../pencil/mink-desktop.pen#eUhmG) · Full Screen [cdtxP](../pencil/mink-desktop.pen#cdtxP) / [XMYiY](../pencil/mink-desktop.pen#XMYiY) |

## P0 foundation

| Screen or shared state | Pencil | Description | Issues · domain |
|---|---|---|---|
| Type, color, icon, control and feedback boards | [t78YdF](../pencil/mink-desktop.pen#t78YdF) | P0 · Foundation phase 1 of 6. Establish shared typography, appearance, spacing, iconography and interaction states for the home screen and workbench. | [#765–771](https://github.com/starrybloom/mink/milestone/112) · Desktop design system |
| Window shell, navigator, toolbar and overflow | [Shell states](#application-shell-checkpoint) | P0 · Foundation phase 2 of 6. Replace the demonstration window with a native desktop frame that can host Home, standalone documents and a workspace. | [#772–778](https://github.com/starrybloom/mink/milestone/113) · Application shell |
| Home launch actions, history, filtering and recovery | [H9q5V](../pencil/mink-desktop.pen#H9q5V) | P0 · Foundation phase 3 of 6. Build the launch experience around recent and pinned work, keyboard search and explicit opening actions before connecting persistent workspace history. | [#779–787](https://github.com/starrybloom/mink/milestone/114) · Home screen |
| Editor, document strip, chooser and inspector | [Workbench states](#workbench-checkpoint) | P0 · Foundation phase 4 of 6. Provide an empty editing canvas, a reliable document strip and flexible panel boundaries before attaching full editors and developer tools. | [#788–796](https://github.com/starrybloom/mink/milestone/115) · Workbench foundation |
| Window activation, close decisions and accessibility | [Native states](#native-macos-checkpoint) | P0 · Foundation phase 5 of 6. Connect the desktop surfaces to macOS menus, shortcuts, pickers, activation, accessibility and window lifecycle behavior. | [#797–803](https://github.com/starrybloom/mink/milestone/116) · Native macOS integration |
| Workspace opening, switch, cancellation and recovery | [jBpdt](../pencil/mink-desktop.pen#jBpdt) | P0 · Foundation phase 6 of 6. Move between Home, documents and workspace shells with explicit progress, cancellation, recovery and a final release-to-backlog review. | [#804–811](https://github.com/starrybloom/mink/milestone/117) · Workspace transitions |

## Product backlog

| Screen or shared state | Pencil | Description | Issues · domain |
|---|---|---|---|
| Home, folder picker and clear history confirmation | [H9q5V](../pencil/mink-desktop.pen#H9q5V) | Open a chosen location from macOS, return to recent work, and switch sessions without mixing results. | [#1–6](https://github.com/starrybloom/mink/milestone/1) · Start window and workspace sessions |
| Solution tree, project load status and file actions | [g9E2AC](../pencil/mink-desktop.pen#g9E2AC) | Browse disk and logical solution trees, inspect project metadata and navigate without running project tools. | [#7–14](https://github.com/starrybloom/mink/milestone/2) · Solution Explorer |
| Editor tabs, Save As and disk conflict dialog | [j1Rzb](../pencil/mink-desktop.pen#j1Rzb) | Edit in tabs, preserve file formats and handle conflicting changes without losing work. | [#15–22](https://github.com/starrybloom/mink/milestone/3) · Document editing and safe saves |
| Restore session prompt and recovered document | [DqopT](../pencil/mink-desktop.pen#DqopT) | Return to the previous editing context and recover unsaved work without changing disk automatically. | [#23–25](https://github.com/starrybloom/mink/milestone/4) · Session restore and crash recovery |
| First-open workspace trust confirmation | **Implemented · Pencil design pending** | Choose Trust and Open or Open in Restricted Mode for a project or solution. Review later from the Run menu. | [#26–29](https://github.com/starrybloom/mink/milestone/5) · Workspace trust and external tools |
| Settings → Workspace Trust | **Implemented · Pencil design pending** | Search trusted folders, projects and solutions. Include empty results and a confirmation before revoking access across windows. | [#26–29](https://github.com/starrybloom/mink/milestone/5) · Workspace trust and external tools |
| Workbench layout, panel chooser and window controls | [k41uPq](../pencil/mink-desktop.pen#k41uPq) | Make commands and tool panels accessible by keyboard and retain arrangements across launches. | [#30–34](https://github.com/starrybloom/mink/milestone/6) · Workbench and window layouts |
| Settings search and key binding editor | [W5BvR](../pencil/mink-desktop.pen#W5BvR) | Combine personal and project settings predictably, with accessible themes and editable shortcuts. | [#35–39](https://github.com/starrybloom/mink/milestone/7) · Preferences and keyboard shortcuts |
| Find bar, workspace results and replacement preview | Planned | Locate matches in the editor or across a workspace and review replacements before applying them. | [#40–46](https://github.com/starrybloom/mink/milestone/8) · Find and replace |
| Editor selection, folding and line commands | [g9E2AC](../pencil/mink-desktop.pen#g9E2AC) | Make common source edits undoable and expose document structure even when language tools are unavailable. | [#47–54](https://github.com/starrybloom/mink/milestone/9) · Source editing and document structure |
| Document Outline | [36 · Expanded](./mink-desktop.pen#RBwue) / [Collapsed](./mink-desktop.pen#RCXiu) | Expand namespaces and types in the Outline inspector. Select a declaration to jump to its source line. | [#54](https://github.com/starrybloom/mink/issues/54) · Navigate a document outline |
| Error List and diagnostic details | [Issues](./mink-desktop.pen#mOlId) · [Cleared report](./mink-desktop.pen#blUQS) · [38 · Filters active](./mink-desktop.pen#tmX5W) / [Light](./mink-desktop.pen#A0jjy) · [No matching results](./mink-desktop.pen#q6UlV) / [Light](./mink-desktop.pen#K5JvTm) · [Navigate to problem](./mink-desktop.pen#jlCZh) / [Light](./mink-desktop.pen#mk3uw) · [File unavailable](./mink-desktop.pen#VsDFR) / [Light](./mink-desktop.pen#eZ3CA) · Partial | Make diagnostics from independent tools navigable, filterable and safe against outdated results. | [#55–59](https://github.com/starrybloom/mink/milestone/10) · Diagnostics and Error List |
| Language service status and plugin settings | [Language service states](#language-services) · Partial | Manage app-wide plugins, inspect the active provider, recover from crashes, retry project loads and review diagnostics. Unsaved-document synchronization and analysis responsiveness remain outside these mockups. | [#60–66](https://github.com/starrybloom/mink/milestone/11) · Language tools and plugins |
| Completion menu and Quick Info popover | [34 · Completion](./mink-desktop.pen#P5vqJa) / [Light](./mink-desktop.pen#khwFN) · [Method](./mink-desktop.pen#p1Oto) / [Light](./mink-desktop.pen#u0jpzl) · [Property](./mink-desktop.pen#U9rYu) / [Light](./mink-desktop.pen#r0lLOt) | Filter members by prefix, accept without replacing the receiver and inspect method or property documentation. | [#67–71](https://github.com/starrybloom/mink/milestone/12) · C# completion and Quick Info |
| Context-aware C# suggestions | Reuses [34 · Completion](./mink-desktop.pen#P5vqJa) / [Light](./mink-desktop.pen#khwFN) · Implemented | Use Roslyn’s context and ranking as the prefix changes, including after calls and indexers. | [#813](https://github.com/starrybloom/mink/issues/813) · Milestone 12 |
| Completion with required import | **Implemented without screen** | Show the namespace in the completion row. Accept the type and its `using` together. Add both appearances to section 34. | [#69](https://github.com/starrybloom/mink/issues/69) · Milestone 12 |
| Signature help and overloads | **Implemented without screen** | Highlight the active parameter and show the overload count. Cover cycling with ↑/↓, nested calls, returning to the outer call and Escape. Add both appearances to section 34. | [#70](https://github.com/starrybloom/mink/issues/70) · Milestone 12 |
| Go to symbol, definition and references tree | [39 · Symbol navigation and references](#39--symbol-navigation-and-references) | Find definitions and usages, peek at destinations and return to the original location. | [#72–78](https://github.com/starrybloom/mink/milestone/13) · Symbol navigation and references |
| Quick fixes, inline rename and direct formatting | [34 · Error](./mink-desktop.pen#g4PKI) / [Light](./mink-desktop.pen#RnFA4) · [Warning](./mink-desktop.pen#Z1SiOg) / [Light](./mink-desktop.pen#o5BbO) · [Info](./mink-desktop.pen#oGBEq) / [Light](./mink-desktop.pen#zrHvL) · [Quick actions](./mink-desktop.pen#MyGgn) / [Light](./mink-desktop.pen#EC1X8) · [Inline rename](./mink-desktop.pen#q2ADX) / [Light](./mink-desktop.pen#GGYXo) · Inline line actions and diagnostic previews follow the supplied Pencil screenshots. Inline rename reuses [Editor / Inline Rename](./mink-desktop.pen#wTaE3). **Implemented without screen** for inline multi-file review and formatter errors. Format Document and Format Selection (⌘K then ⌘F) apply directly with undo. Visual review pending. | Review proposed source changes, reject stale edits and keep formatting undoable. | [#79–83](https://github.com/starrybloom/mink/milestone/14) · Code actions, rename and formatting |
| Companion file editors and diagnostics | [41 · Companion languages](#41--companion-languages) | Provide local syntax support and optional language tools beyond C# without sending files to unrelated providers. | [#84–91](https://github.com/starrybloom/mink/milestone/15) · Companion languages |
| Build output, run configuration and launch status | [42 · .NET build and run](#42--net-build-and-run) | Select the intended project and framework, build explicitly and inspect each run’s output. | [#92–99](https://github.com/starrybloom/mink/milestone/16) · .NET build and run |
| NuGet browser, package details and change preview | [43 · NuGet package management](#43--nuget-package-management) | Inspect dependencies offline and make deliberate, project-scoped package changes. | [#100–106](https://github.com/starrybloom/mink/milestone/17) · NuGet package management |
| Test tree, inline run controls and results | [33 · Test Explorer and inline test runs](#33--test-explorer-and-inline-test-runs) | Discover multi-targeted tests, filter and run groups or single cases, inspect failure traces and use synced inline CodeLens actions. | [#107–115](https://github.com/starrybloom/mink/milestone/18) · Test Explorer and inline test runs |
| Debug toolbar, breakpoint editor and session picker | [44 · .NET debugging and breakpoints](#44--net-debugging-and-breakpoints) · [dZcUd](../pencil/mink-desktop.pen#dZcUd) | Launch or attach a debugger, control execution and inspect independent sessions. | [#116–126](https://github.com/starrybloom/mink/milestone/19) · .NET debugging and breakpoints |
| Changes list, staged diff and commit editor | [N6hE4](../pencil/mink-desktop.pen#N6hE4) | Identify the active repository, inspect working tree and staged changes, and review diffs without modifying files. | [#127–130](https://github.com/starrybloom/mink/milestone/20) · Git changes and diff review |
| Agent setup, chat and approval prompt | [35 · Dark](./mink-desktop.pen#XRGuS) / [Light](./mink-desktop.pen#N2oBG4) · Partial | Choose an agent explicitly, control shared context and review proposed work before it affects the project. | [#131–139](https://github.com/starrybloom/mink/milestone/21) · Optional AI agents and chat |
| Agent task panel and suggested diff | [35 · Dark](./mink-desktop.pen#O5COnE) / [Light](./mink-desktop.pen#LiObv) · Partial | Let people choose precise evidence for a question and keep proposed edits within a reviewed scope. | [#140–146](https://github.com/starrybloom/mink/milestone/22) · AI assistance for development tasks |
| Toolchain availability and installation errors | Planned | Deliver a standalone native application with predictable offline behavior and clear tool availability. | [#147–150](https://github.com/starrybloom/mink/milestone/23) · macOS distribution and bundled developer tools |
| Split editor and tab groups | [40 · Split editor](#40--split-editor) | Arrange working documents across groups and windows without duplicating unsaved work. | [#151–158](https://github.com/starrybloom/mink/milestone/24) · Split editors and workspace organization |
| Terminal tabs, shell selector and session exit | Planned | Run the macOS login shell in trusted workspaces with independent sessions and predictable cleanup. | [#159–166](https://github.com/starrybloom/mink/milestone/25) · Integrated terminal |
| Multi-cursor selections and focused editor | Planned | Edit repeated text and visual columns in a single reversible action. | [#167–174](https://github.com/starrybloom/mink/milestone/26) · Multiple selections and focused editing |
| Navigation history, bookmarks and recent locations | Planned | Move between working locations and recover individual changes without replacing newer work. | [#175–186](https://github.com/starrybloom/mink/milestone/27) · Editing history and navigation |
| Style source inspector and cleanup preview | Planned | Resolve team formatting rules per document and explain their effect before modifying text. | [#187–194](https://github.com/starrybloom/mink/milestone/28) · EditorConfig and cleanup |
| New project wizard, solution filters and build log | Planned | Create projects safely, understand evaluated build inputs and publish to an explicit destination. | [#195–207](https://github.com/starrybloom/mink/milestone/29) · Project creation and build investigation |
| Commit graph, branches, stash and push review | [mRtSK](../pencil/mink-desktop.pen#mRtSK) | Review repository changes, manage branches and synchronize with explicit remotes. | [#208–220](https://github.com/starrybloom/mink/milestone/30) · Git commits, history and collaboration |
| Test session history and coverage gutter | Planned | Investigate individual failures and compare coverage only when evidence matches the target. | [#221–228](https://github.com/starrybloom/mink/milestone/31) · Test sessions and coverage |
| Execution controls and paused source line | [dZcUd](../pencil/mink-desktop.pen#dZcUd) | Control individual stops, configure breakpoints and restore sessions deliberately. | [#229–240](https://github.com/starrybloom/mink/milestone/32) · Debugger execution controls |
| Variables, watches and value details | Planned | Inspect paused state without unwanted evaluation and retain deliberate snapshots for comparison. | [#241–249](https://github.com/starrybloom/mink/milestone/33) · Debugger values and evidence |
| Profiler timeline, hot paths and crash report | Planned | Measure real workloads and distinguish unavailable data from an observed result. | [#250–259](https://github.com/starrybloom/mink/milestone/34) · Runtime profiling and crash investigation |
| Dependency graph and external source viewer | Planned | Explore dependencies and inspect compiled artifacts without executing them. | [#260–268](https://github.com/starrybloom/mink/milestone/35) · Project architecture and external sources |
| HTTP request editor and response details | Planned | Send selected requests deliberately, inspect bounded responses and navigate supported web endpoints. | [#269–275](https://github.com/starrybloom/mink/milestone/36) · HTTP requests and service endpoints |
| Connection dialog, schema tree and migrations | Planned | Inspect a chosen development database and review database mutations before execution. | [#276–281](https://github.com/starrybloom/mink/milestone/37) · Database tools and Entity Framework |
| Resource table and missing translation indicators | Planned | Review translations, navigate fallback chains and keep keys synchronized across cultures. | [#282–287](https://github.com/starrybloom/mink/milestone/38) · Localization and resources |
| Refactor menu, generation options and changes preview | Planned | Offer transformations only where the language provider can explain their scope and preserve behavior. | [#288–311](https://github.com/starrybloom/mink/milestone/39) · Refactoring and code generation |
| Inspection results and structural replace preview | Planned | Find problems beyond a single document and preview changes against verified syntax matches. | [#312–315](https://github.com/starrybloom/mink/milestone/40) · Solution inspections and structural search |
| Extension catalog, installation and recovery | Planned | Evaluate extension compatibility and permissions before allowing external behavior. | [#316–323](https://github.com/starrybloom/mink/milestone/41) · Extension installation and recovery |
| Agent permissions, context selection and usage | Planned | Constrain tool use, data sharing and spending while preserving reviewable evidence. | [#324–332](https://github.com/starrybloom/mink/milestone/42) · Agent permissions and context control |
| Analysis progress and inspection report | Planned | Explain which documents were analyzed and provide repeatable evidence for reported findings. | [#333–338](https://github.com/starrybloom/mink/milestone/43) · Analysis status and inspection reports |
| Data flow paths and nullable diagnostics | Planned | Explain where values come from and which nullability contracts a provider understands. | [#339–344](https://github.com/starrybloom/mink/milestone/44) · Data flow and nullability |
| Generate declaration and add dependency previews | Planned | Resolve unknown symbols through reviewed declaration creation or a deliberate package change. | [#345–350](https://github.com/starrybloom/mink/milestone/45) · Missing declarations and dependency fixes |
| Transformation preview and unsafe rewrite warning | Planned | Verify that suggested rewrites preserve observable behavior before making them available. | [#351–355](https://github.com/starrybloom/mink/milestone/46) · C# transformation checks |
| Semantic editor highlighting and typing states | Planned | Keep source colors and typing assistance aligned with the latest document and language settings. | [#356–365](https://github.com/starrybloom/mink/milestone/47) · Semantic highlighting and typing assistance |
| Injected editor and regex tester | Planned | Assist with embedded text while preserving its exact meaning in the containing document. | [#366–371](https://github.com/starrybloom/mink/milestone/48) · Embedded languages and regular expressions |
| Completion details and live template editor | Planned | Offer contextual completion choices and reusable templates with predictable expansion. | [#372–381](https://github.com/starrybloom/mink/milestone/49) · Advanced completion and template authoring |
| Signature change dialog and affected call sites | Planned | Review changes to types and signatures against every known caller before applying them together. | [#382–393](https://github.com/starrybloom/mink/milestone/50) · Type contracts and signature changes |
| Style profile picker and sharing preview | Planned | Verify the effects of individual style choices and preserve local preferences when sharing them. | [#394–396](https://github.com/starrybloom/mink/milestone/51) · Shared style profiles |
| Usage groups and semantic filters | Planned | Find members producing a value and examine generic relationships beyond ordinary text search. | [#397–399](https://github.com/starrybloom/mink/milestone/52) · Semantic usage exploration |
| Disassembly, source mapping and stack trace viewer | Planned | Navigate recorded stack frames and compiled instructions with verified source identity. | [#400–405](https://github.com/starrybloom/mink/milestone/53) · Compiled instructions and stack traces |
| Test failure details and paused evaluation | Planned | Investigate a specific test run or stopped program without affecting other sessions. | [#406–411](https://github.com/starrybloom/mink/milestone/54) · Test diagnostics and paused editor tools |
| Resource refactor preview and locale checks | Planned | Move, inspect and retire resource entries without losing translations or dynamic usages. | [#412–415](https://github.com/starrybloom/mink/milestone/55) · Resource maintenance |
| Razor editor and route navigation | Planned | Qualify and expose web framework operations individually for mixed markup and C# documents. | [#416–419](https://github.com/starrybloom/mink/milestone/56) · ASP.NET and Razor assistance |
| Markup completion and build symbol preview | Planned | Edit structured markup and navigate build declarations with framework-specific context. | [#420–426](https://github.com/starrybloom/mink/milestone/57) · XML, XAML and build language assistance |
| Web editor and test runner | Planned | Make provider limitations visible and report browser tests alongside other test runs. | [#427–430](https://github.com/starrybloom/mink/milestone/58) · Companion language support and web testing |
| Provider status and unsupported feature message | Planned | Keep feature availability tied to reproducible results on supported macOS configurations. | [#431–436](https://github.com/starrybloom/mink/milestone/59) · Provider compatibility and regression checks |
| Workload checklist and device picker | Planned | Confirm what the current Mac and installed tools support before launching optional workloads. | [#437–443](https://github.com/starrybloom/mink/milestone/60) · Workload discovery and connected devices |
| Container target and remote connection status | Planned | Separate local editing from deliberate launches on another host or inside a container. | [#444–449](https://github.com/starrybloom/mink/milestone/61) · Container and remote development |
| Toolbar customization and external task editor | Planned | Customize repeatable work while keeping execution under explicit user control. | [#450–455](https://github.com/starrybloom/mink/milestone/62) · Personal workflows and external tasks |
| Indexing status and workspace exclusions | Planned | Keep large solutions interactive while bounding retained work and honoring cancellation. | [#456–464](https://github.com/starrybloom/mink/milestone/63) · Responsive workspaces and efficient indexing |
| Keyboard focus and accessibility review (shared states) | Planned | Validate complete workflows with keyboard input, VoiceOver and repeatable recovery checks. | [#465–471](https://github.com/starrybloom/mink/milestone/64) · macOS accessibility and release confidence |
| Move files and project refactor preview | Planned | Move safely through related files and review broad organizational changes in context. | [#472–477](https://github.com/starrybloom/mink/milestone/65) · Navigation and project-wide refactoring |
| EditorConfig editor and effective rules | Planned | Show which style settings are valid, supported and actually enforced. | [#478–484](https://github.com/starrybloom/mink/milestone/66) · EditorConfig authoring and consistency |
| Session attachment and value visualizers | Planned | Show process ownership, allow deliberate inspection and distinguish history from live execution. | [#485–491](https://github.com/starrybloom/mink/milestone/67) · Advanced debugger sessions and visualizers |
| Extension tool list and agent authorization | Planned | Keep optional contributions compatible with native workflows and disclose limits on externally managed work. | [#492–496](https://github.com/starrybloom/mink/milestone/68) · Extension-facing tools and agent integrations |
| Background task list and cancellation | Planned | Avoid idle processing, keep slow storage off the interaction path and reuse validated analysis state. | [#497–500](https://github.com/starrybloom/mink/milestone/69) · Background work and responsiveness |
| Sticky scope header and document switcher | [OD5jI](../pencil/mink-desktop.pen#OD5jI) | Keep developers oriented in long files and help them return to work without losing their place. | [#501–507](https://github.com/starrybloom/mink/milestone/70) · Editor orientation and fast switching |
| Selection, typing and completion popovers | Planned | Make frequent edits predictable around Unicode, composition, indentation and completion popups. | [#508–515](https://github.com/starrybloom/mink/milestone/71) · Typing, selection and completion refinement |
| Large file banner and changes viewer | Planned | Keep large documents readable and make unsaved, saved and external versions easy to compare. | [#516–522](https://github.com/starrybloom/mink/milestone/72) · Large files and change review |
| Conditional breakpoint dialog and iteration controls | Planned | Make breakpoint behavior understandable across edits, sessions and repeated runs. | [#523–529](https://github.com/starrybloom/mink/milestone/73) · Breakpoint precision and fast iteration |
| Exception details and rerun options | Planned | Preserve the evidence around a failure and compare it with another run without rerunning expressions. | [#530–536](https://github.com/starrybloom/mink/milestone/74) · Failure investigation and repeatable debugging |
| Paused debugger inspection popovers | Planned | Make values easier to explore while keeping evaluations explicit and bound to the current stop. | [#537–542](https://github.com/starrybloom/mink/milestone/75) · Interactive debugger inspection |
| Agent plan review and context diff | Planned | Let developers inspect the task, selected context and expected actions before an agent begins making changes. | [#543–550](https://github.com/starrybloom/mink/milestone/76) · Agent planning and context review |
| Worktree setup and isolated task status | Planned | Run agent work outside the active checkout and bring selected changes back through a reviewable handoff. | [#551–557](https://github.com/starrybloom/mink/milestone/77) · Isolated agent workspaces |
| Verification results and handoff diff | Planned | Connect agent proposals to reproducible evidence, focused reviews and developer-controlled follow-up. | [#558–564](https://github.com/starrybloom/mink/milestone/78) · Agent verification and handoff |
| Release checks and install failure (no packaging UI) | Planned | Distribute a verifiable macOS application and let Homebrew users install and maintain it through one supported route. | [#565–573](https://github.com/starrybloom/mink/milestone/79) · macOS release packaging and Homebrew |
| Update prompt, progress and rollback | Planned | Keep Mink current while protecting ongoing work and retaining a usable previous version after failures. | [#574–582](https://github.com/starrybloom/mink/milestone/80) · Application updates and rollback |
| Health report and maintenance actions | Planned | Help people diagnose startup problems and manage local storage without exposing project data or losing work. | [#583–587](https://github.com/starrybloom/mink/milestone/81) · Application health and maintenance |
| Explorer file menu, rename and recovery | Planned | Manage physical files and directories without losing unsaved work or confusing disk operations with logical solution changes. | [#588–594](https://github.com/starrybloom/mink/milestone/82) · File operations and recovery in Explorer |
| Root chooser and multi-root workspace tree | Planned | Open related repositories together while keeping trust, settings, search and tools scoped to the intended location. | [#595–600](https://github.com/starrybloom/mink/milestone/83) · Multiple workspace roots |
| Solution wizard and project organization | Planned | Create a complete solution, reorganize its logical contents and inspect project membership without unnecessary disk changes. | [#601–605](https://github.com/starrybloom/mink/milestone/84) · Solution creation and project organization |
| Dependency policy and vulnerability details | Planned | Review shared version changes, reproducible restores and the terms attached to resolved dependencies. | [#606–612](https://github.com/starrybloom/mink/milestone/85) · NuGet dependency governance |
| Build queue and reproducibility details | Planned | Make concurrent operations predictable and explain why a local build differs from a previous run. | [#613–618](https://github.com/starrybloom/mink/milestone/86) · Build coordination and reproducibility |
| Test rerun options and timeout results | Planned | Distinguish data-driven cases, isolate intermittent failures and retain evidence beyond a single test run. | [#619–626](https://github.com/starrybloom/mink/milestone/87) · Test investigation and repeatability |
| Clone, initialize and repository recovery | [U1SKqq](../pencil/mink-desktop.pen#U1SKqq) | Start work from an existing remote and recover individual changes without disturbing unrelated files. | [#627–634](https://github.com/starrybloom/mink/milestone/88) · Git repository setup and recovery |
| Pull request list, review threads and submit dialog | Planned | Read GitHub pull requests against a specific revision and keep draft feedback under the reviewer’s control. | [#635–641](https://github.com/starrybloom/mink/milestone/89) · Pull request review in the workbench |
| Checks panel and failed job log | Planned | Connect GitHub check results to the reviewed revision and investigate failures from the IDE. | [#642–646](https://github.com/starrybloom/mink/milestone/90) · Continuous integration feedback |
| Service dashboard and endpoint request | Planned | Bring local application hosts, dependent resources and service readiness into the workbench. | [#647–652](https://github.com/starrybloom/mink/milestone/91) · ASP.NET and Aspire service development |
| OpenAPI explorer and contract diff | Planned | Explore service descriptions locally, prepare individual requests and review contract changes. | [#653–657](https://github.com/starrybloom/mink/milestone/92) · OpenAPI exploration and contract changes |
| Schema details and query plan | Planned | Navigate relational structure and understand query behavior before deliberately running or changing anything. | [#658–663](https://github.com/starrybloom/mink/milestone/93) · Database schema and query investigation |
| Trace waterfall and request details | Planned | Inspect a distributed request from a developer-selected trace and connect slow spans to local evidence. | [#664–667](https://github.com/starrybloom/mink/milestone/94) · Local traces and request investigation |
| Markdown source and rendered preview | Planned | Write and review project documentation in the same workspace as its source without executing document content. | [#668–673](https://github.com/starrybloom/mink/milestone/95) · Documentation authoring and preview |
| Macro recorder, replay preview and undo | Planned | Turn a deliberate sequence of editor operations into a reviewable personal command with reversible results. | [#674–678](https://github.com/starrybloom/mink/milestone/96) · Keyboard macros and repeatable edits |
| Reading and input preferences | Planned | Make frequent workflows comfortable with assistive technology, varied keyboard layouts and reduced visual motion. | [#679–684](https://github.com/starrybloom/mink/milestone/97) · Accessible reading and input preferences |
| First-run assistant and setup checklist | Planned | Give new users a short path from an installed application to a working project without requiring a configured development environment. | [#685–689](https://github.com/starrybloom/mink/milestone/98) · First-run setup and guided onboarding |
| Window menu, document proxy and reopen states | Planned | Make Finder, the Dock and separate windows predictable entry points to the same editing session. | [#690–695](https://github.com/starrybloom/mink/milestone/99) · macOS window and document integration |
| External file handoff and three-way merge editor | Planned | Open precise locations from other tools and return control to the invoking application at the right moment. | [#696–701](https://github.com/starrybloom/mink/milestone/100) · Command-line and external editor workflows |
| Framework upgrade plan and compatibility diff | Planned | Plan, review and validate a framework upgrade across a solution while preserving target-specific behavior. | [#702–706](https://github.com/starrybloom/mink/milestone/101) · .NET target framework upgrades |
| Analyzer details and generated source | Planned | Explain which tools contribute build-time analysis and generated source, how their output changes and what they cost. | [#707–712](https://github.com/starrybloom/mink/milestone/102) · Analyzers and source generators |
| C# scratch editor and evaluation output | Planned | Explore small C# expressions and experiments in explicitly started sessions without modifying a project. | [#713–718](https://github.com/starrybloom/mink/milestone/103) · Interactive C# scratch sessions |
| Notebook cells, execution and outputs | Planned | Combine documentation and explicit C# experiments while keeping stored results separate from live execution. | [#719–722](https://github.com/starrybloom/mink/milestone/104) · Executable notebooks |
| History editor, rebase progress and conflict resolution | [Ycd3C](../pencil/mink-desktop.pen#Ycd3C) | Review local history changes against a known starting point and recover safely when integration stops. | [#723–730](https://github.com/starrybloom/mink/milestone/105) · Git history editing and branch integration |
| Issue detail and branch creation | Planned | Connect the task a developer is working on to a reviewed branch and draft pull request. | [#731–737](https://github.com/starrybloom/mink/milestone/106) · GitHub issues and branch handoff |
| Workflow run details and release evidence | Planned | Connect hosted failures and release artifacts to local work without publishing or rerunning anything implicitly. | [#738–742](https://github.com/starrybloom/mink/milestone/107) · Continuous integration and release investigation |
| Profile selector and settings import preview | Planned | Keep distinct personal setups for different kinds of work and transfer selected preferences without carrying private machine state. | [#743–748](https://github.com/starrybloom/mink/milestone/108) · Personal profiles and settings portability |
| Offline banner and connection preferences | Planned | Keep local development usable when connectivity is limited and make remote actions visible before they start. | [#749–753](https://github.com/starrybloom/mink/milestone/109) · Offline work and connection controls |
| Extension search and compatibility details | Planned | Discover available add-ons and evaluate their source, compatibility and update impact before installation. | [#754–759](https://github.com/starrybloom/mink/milestone/110) · Extension discovery and compatibility |
| Activity center and notification preferences | Planned | Keep developers informed about long running work while preserving focus and keeping private content out of notifications. | [#760–764](https://github.com/starrybloom/mink/milestone/111) · Application activity and notifications |
