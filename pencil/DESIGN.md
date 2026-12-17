# Mink desktop design system

Mink is a native macOS IDE for C#. Keep the code in view, make the current task easy to recognize, and let people work from the keyboard without losing their place.

The editable reference is [mink-desktop.pen](./mink-desktop.pen). **01 Design System** contains twelve light/dark board pairs. Workflow pages: **02 Workbench**, **03 Home**, **04 Git**, **05 Application shell**, **06 NuGet**, **07 Run & debug**, **08 Settings**, **09 Window transitions** and **10 Native macOS**. See the [issue and screen map](../design/screens.md). Measurements are macOS points at the reference scale. See the [screen registry](#screen-registry) for exact Pencil IDs and [coverage notes](#coverage-and-open-decisions) for differences from [#811](https://github.com/starrybloom/mink/issues/811).

## Design boards and changes

IDs are **dark / light** throughout this document. Board numbers refer to **01 Design System**; domain numbers identify sections across the workflow pages, not page numbers.

| Board | Pencil IDs | What to use it for | Related screens / issues |
| --- | --- | --- | --- |
| 01 Color & typography | `t78YdF` / `kxCFf` | Semantic surfaces, text, feedback and type scale | All screens · #765–771 |
| 02 Window & controls | `zJe9N` / `i8kMQf` | Toolbar, breadcrumbs, Ready/Running/Paused, preferences | 03–05, 12 · #772–778 |
| 03 C# editor & debugging | `gi2ia` / `QGF6D` | Syntax, CodeLens, breakpoint and execution line | 03–04, 10, 13 |
| 04 Icon library | `d7Qq7` / `cMEQB` | Added five window and system glyphs | 12, 15–20 |
| 05 Interaction & feedback | `y1ih4t` / `wTrUd` | Six interaction states and three reusable feedback templates | 02, 11, 13–14 · #769, #771, #782, #802 |
| 06 Window modes | `exaYs` / `aKRC6` | New: scaled geometry, compact toolbar and overflow menu | 11–12, 15–20 · #772, #775–778, #787, #804 |
| 07 Documents & inspector | `axoUr` / `YQIDy` | New: dirty and pinned strips, chooser, expanded Properties | 03, 13, 15–16, 18–19 · #774, #788–796 |
| 08 Window transitions | `e7ahvJ` / `B5YrQ` | New: close, recovery, bounded progress and failed open | 14, 16, 19 · #791, #800, #802, #805–807, #809 |
| 09 Home & recent work | `u4WP4` / `Sxr3E` | Launch actions, focused location, missing location and context menu | 02, 11, 21–22 · #779–787, #6 |
| 10 Application shell | `LR1a1` / `GBIvz` | Shared 52 pt unified toolbar, compact actions, global status and Output | 23–25 · #772–778 |
| 11 Workbench interactions | `GhcSX` / `h6orWk` | Workspace actions, tab group and commands, filtered chooser, divider adjustment and Issues | 26–28 · #788–796 |
| 12 Native macOS | `dmEa2` / `hqqDu` | Menu bar, application and window commands, focused text, filters and open panels | 29–32 · #797–803 |

**How the links work:** Board 10 owns the workspace and compact toolbars, global status and Output panel for sections 23–25. The [shell checkpoint](../design/screens.md#application-shell-checkpoint) links each state to both appearances and its next action. Board 11 adds six components per appearance for the [workbench checkpoint](../design/screens.md#workbench-checkpoint). Board 05’s Loading and Recoverable error components have live instances in the corresponding Home windows. The dark icon board references the light board’s theme-aware masters. The other screen-to-board mappings identify source examples, not automatic inheritance. Boards 06–08 extract ten reusable components per appearance without replacing the existing screen layers. Use a component instance for new work; check existing copies separately when changing a master.

### macOS app icon

[Mink / macOS app icon](./mink-desktop.pen#M95D64) uses the full [Mink silhouette](./assets/mink-silhouette.png) leaping across a vermilion sun. Keep the ivory ground, sun and ink silhouette as separate editable layers. Before the silhouette overlaps it, the centered sun occupies 61.8% of the rounded tile area. Split the silhouette frame’s horizontal clearance 38.2% left and 61.8% right. Export the transparent [1024 px master](./assets/macos/Mink.png) as a [multi-size ICNS](./assets/macos/Mink.icns). Keep the full-body Mink mark for in-app branding.

### Code documents

[Document / Code](./mink-desktop.pen#i7jW2) owns the editor surface, clipping and active line. Swap its source instance for [regular C#](./mink-desktop.pen#NXTAm), [compact C#](./mink-desktop.pen#D09uU), [tests](./mink-desktop.pen#wfQvQ) or paused code. Keep the source fill transparent over the active line and match the highlight width to the editor. Paused code supplies its own execution highlight. Tabs and breadcrumbs stay outside the document. [Code / Test outcome](./mink-desktop.pen#LyaEz) pairs a green circled check or red circled X with the test count and outcome so color is never the only signal.

### Editor assistance

[Section 34](./mink-desktop.pen#S8eo1) uses the same [Order.cs example](./mink-desktop.pen#dnAlJ) across six states in both appearances. Mark errors, warnings and suggestions with distinct gutter icons and underline the affected range. [Line actions](./mink-desktop.pen#q6Dul) open below the gutter lightbulb. Put fixes first in a 244 pt filterable list, followed by inspection and refactoring actions. Show severity, diagnostic ID, source location and the selected change in a separate 320 pt preview to the right. Browsing does not edit the document.

Use 12 pt popover text, 13 pt signatures and 22–23 pt list rows. Keep source text at its existing size. Anchor [member suggestions](./mink-desktop.pen#ZnFJm) at the caret after the receiver. Keep the active line visible. The selected member and hover use the same [method Quick Info](./mink-desktop.pen#rdm8z), with XML summary, parameters, return value, exceptions and source location. [Property Quick Info](./mink-desktop.pen#piwD1) shows accessors and the summary without empty method sections.

### Agent workspace

[Section 35](./mink-desktop.pen#C9aUqE) opens [Agent / Workspace chat](./mink-desktop.pen#P7ILA) from the right rail. The 444 pt inspector keeps the source visible and pins [Agent / Composer](./mink-desktop.pen#roOtC) below the conversation. Show attached lines, model, execution environment and approval mode before sending. Show the command and working directory before one-time approval. Keep the failed test result separate from the proposed diff: applying changes requires a second decision and does not imply the fix passed verification.

New chats start without attached files. Recent chats are searchable only when history is enabled. Answering a scope question does not authorize execution. While a command runs, keep Stop above the composer. After cancellation retain partial output and offer Continue. If the model disconnects after a command finishes, retry the model request with the existing result rather than running the command again.

### Test Explorer

[Section 33](./mink-desktop.pen#WWdxu) pairs the 444 pt [Tests / Explorer](./mink-desktop.pen#EXoCS) inspector with [Tests / Checkout source](./mink-desktop.pen#wfQvQ). Group by project and class, show aggregate failures on collapsed branches, and reveal long lists in batches. Keep search, target selection and rerun actions above the tree. The selected failure stays below the tree with expected and actual values and a link to the highlighted assertion.

### Desktop shell and sidebar components

Use [Shell / Desktop](./mink-desktop.pen#g2I9B) on **11 Components** as the first layer of a standard desktop window. The master links both rails, the workspace toolbar and global status. It starts with no selected tool, open panel or document details. Place document and panel content above the instance, inside the central area. Override the active tool, title, status details and native window controls on the instance. Center the action group on the full window, independent of open panels. Expand it from 576 pt to 712 pt during debugging, adding 68 pt on each side. Use the same toolbar for [Ready](./mink-desktop.pen#Qy0Xp) and [Paused](./mink-desktop.pen#g9E2AC). Show merge progress instead of build diagnostics during conflict resolution. See [Editor only](./mink-desktop.pen#f2cFq) and [Properties open](./mink-desktop.pen#BNPGi).

On **11 Components**, edit [Sidebar / Tool tab](./mink-desktop.pen#V7xTcM) for shared geometry and typography. Edit [Navigator rail](./mink-desktop.pen#PQbJ4) or [Inspector rail](./mink-desktop.pen#b6EE8k) for tool order, names and icons. Both rails use the same tab. `sidebarState` selects `rest`, `hover`, `selected` or `inactive`; `mode` selects the palette. Keep screen instances linked. Full-screen examples offset the lower tools by 28 pt.

## Window and layout

Use one unified toolbar with native window controls. Place the solution and branch near the navigation arrows, then the target, destination, configuration, and run controls. Keep search at the trailing edge. Use subtle sidebar vibrancy and thin dividers rather than floating cards or nested borders.

| Region | Reference size | Behavior |
| --- | ---: | --- |
| Unified toolbar | 52 high | Place Back and Forward beside the window controls, then stack the project above its Git branch. Use the rails instead of sidebar toggles. The 40 pt compact toolbar retains its toggle at 720 pt where rails are absent. |
| Tool rails | 40 wide each | Rotate the icon and label together. Keep the selected tab transparent. An accented icon and semibold label identify the open tool. Hover uses a translucent inset. Inactive windows retain the semibold label in a muted color. |
| Navigator | 264 wide | Show the active tool's hierarchy. Let the editor reclaim the width when hidden. |
| Document strip | 36 high | Connect the active document to the editor surface. |
| Symbol path | 31 high | Show project, file, and symbol context below the tabs. |
| Editor | Flexible | Give source code the remaining space. Keep the console and Issues in the bottom panel. |
| Status bar | 24 high | Show readiness and tools on the left. The 84 pt [zoom control](./mink-desktop.pen#L32jP) shows editor zoom for source files and app zoom otherwise. Its [popover](./mink-desktop.pen#C8n7U7) adjusts each independently; Reset restores only that row to 100%. Hide document details on the right when the last tab closes. Older examples use 26 pt. |

The 1440 × 1110 shell reserves 52 pt for the [unified toolbar](./mink-desktop.pen#kBALD), 24 pt for status and 40 pt on each side for tool rails. The 1360 × 1034 center starts at (40, 52). Opening the 264 pt navigator, 336 pt inspector or 190 pt Output panel reduces the available document area. At 720 × 480 move the view selector to the navigator footer. Restore the prior width and selection after toggling.

At the older 1440 × 1124 reference size, the horizontal split is `40 + 264 + 1096 + 40`. The merge example uses a wider window to keep three panes and the conflict tree visible. These are examples, not minimum window sizes.

### Window modes

| Mode / example | Size | What changes |
| --- | --- | --- |
| Windowed workbench | 1440 × 1124 | Rounded window, traffic lights, 1096-point center before opening the inspector. |
| Windowed merge | 1704 × 1124 | 1360-point center for Current, Result, Incoming and the two action gutters. |
| Zoom | 1792 × 1152 display | Menu bar takes 28 points; the 1792 × 1124 window retains traffic lights. Center width is 1448 with both rails and the navigator. |
| Full Screen | 1792 × 1152 content | Hide the menu bar and traffic lights at rest. Place Exit Full Screen at the leading edge. Return the 28 points to content and keep the status strip at the bottom. |
| Narrow workbench | 720 × 480 | Collapse side panels. Retain the target, configuration, Build, Run, search and overflow. Move destination, branch and panel commands to the menu. |
| Standalone document | 940 × 660 | Show file name and document status without a solution tree, branch, runtime or run target. |
| Empty workspace | 940 × 560 | No active solution. Offer Open Project, Open File and New File without inactive build controls. |
| Compact Home | 620 × 480 | Keep the launch actions, reduce the list width, shorten paths in the middle and keep the file name readable. |

Zoom and Full Screen are distinct reference states, not fixed display requirements. Do not scale typography or controls with the window. Keep panes, document selection, pending edits and task state intact. Anchor the inspector and chooser to the trailing edge. Recenter window-owned dialogs and keep branch menus anchored to their trigger.

Use **4, 8, 12, and 16** for gaps and insets. Use 1-point separators, a 6-point search-field radius, 36-point history rows, and 15 points per folder level in the conflict tree. Settings rows are 42 points high, or 58 with help text. Allow rows to grow when text wraps.

## Color and appearance

Use the `mink-*` variables from the design boards. Switch the `mode` theme between `light` and `dark`; preserve meaning, geometry, and reading order. The hex values below are reference values, not separate per-screen palettes.

| Token | Light | Dark | Use |
| --- | --- | --- | --- |
| `mink-canvas` | `#F9FAFB` | `#202329` | Window and editor |
| `mink-bar` | `#E9EDF2` | `#292D34` | Title bar, document strip and grouped controls. Light workspace rails and open sidebars use the same solid fill. |
| `mink-rail` | `#F2F4F7` | `#23262D` | Tool rails |
| `mink-console` | `#F5F7F9` | `#1D2026` | Console background |
| `mink-line` | `#D8DFE6` | `#393F49` | Dividers |
| `mink-selection` | `#D9E9FB` | `#344E6C` | Selected list or table row |
| `mink-ink` | `#252C34` | `#DFE3EA` | Primary interface text |
| `mink-sub` | `#546171` | `#A6AFBC` | Metadata and secondary labels |
| `mink-link` | `#2363A0` | `#8ABFF4` | Links and Running |
| `mink-pass` | `#146F59` | `#92D9BC` | Ready, success, additions |
| `mink-warn` | `#945408` | `#FFCA78` | Paused, warnings, unresolved conflicts |
| `mink-fail` | `#A23544` | `#F59A99` | Errors, failed checks, deletions |

Selection identifies the current item. Keyboard focus identifies where the next command acts. Use the native focus ring independently of the selection fill. Hover should be quieter than selection. Never use color alone to convey a state.

## Typography

| Role | Typeface | Size / weight | Example |
| --- | --- | --- | --- |
| Panel title | Inter | 16 / 600 | Git History |
| Group heading | Inter | 13 / 600 | Local Branches |
| Interface | Inter | 13 / 400 | Show indentation guides |
| Metadata | Inter | 12 / 400 | Timestamp, shortcut, status |
| Source | JetBrains Mono | 15 / 400 | Main editor, 20-point line interval |
| Compact source | JetBrains Mono | 13 / 400 | Merge panes, diffs, commit hashes |

Use weight and alignment before adding color. Keep code, line numbers, and hashes monospaced. Preserve indentation and give file names priority over secondary paths when space is tight.

## C# editor

The reference editor starts code 80 points from the left edge, leaving space for line numbers, folding, breakpoints, and execution markers. At the default size, four spaces span 36 points. Derive indentation from the actual font when users change the size.

| Token | Light | Dark | C# example |
| --- | --- | --- | --- |
| `mink-code` | `#23272D` | `#DCDCDC` | Punctuation and plain source |
| `mink-keyword` | `#0000C5` | `#569CD6` | `public`, `class`, `var` |
| `mink-type` | `#197C7B` | `#4EC9B0` | `OrderService` |
| `mink-symbol` | `#005586` | `#9CDCFE` | `db`, `ct` |
| `mink-interface` | `#347951` | `#B8D7A3` | `IOrderService` |
| `mink-method` | `#795E26` | `#DCDCAA` | `SaveChangesAsync` |
| `mink-flow` | `#982784` | `#C586C0` | `return` |
| `mink-number` | `#176A4C` | `#B5CEA8` | `0` |
| `mink-string` | `#A31515` | `#CE9178` | `"Order is empty."` |
| `mink-comment` | `#167526` | `#74A85C` | XML documentation and comments |
| `mink-gutter` | `#647183` | `#93A2B2` | Line numbers |

Keep multiline XML documentation and attributes intact. Place reference counts and test lenses above their declaration without consuming source line numbers. Align inline debugger values with their statement. For the paused line, use a subtle amber wash, a 3-point execution edge, and a gutter pointer. Preserve syntax colors underneath.

## Controls and states

Use the `Mink / … / Light` and `Mink / … / Dark` components for Toolbar, Document tabs, Breadcrumbs, Ready, Running, Paused, Editor preferences, and Debug editor.

| Run state | Visible cue | Toolbar actions |
| --- | --- | --- |
| Ready | Green check and “Ready” | Build, Run |
| Running | Blue “Running” status | Pause, Stop, Hot Reload when available |
| Paused | Amber pause icon and “Paused” | Continue, Stop, Step Over, Step Into, Hot Reload when available |

Keep action buttons icon-only and retain the state label. Keep Run, Pause, and Continue in the same position. Use native segmented controls for mutually exclusive choices, switches for booleans, menus for named choices, and steppers for bounded numeric values.

## Icons

The **Icon library** contains 106 reusable `Mink / Icon / <name>` components: 97 Lucide glyphs and 9 Material Symbols Rounded glyphs. `panel-left` toggles the navigator, `panel-right` toggles the inspector, and `minimize-2` represents Exit Full Screen. `battery-full` and `wifi` belong to the simulated macOS menu bar, not the IDE toolbar. The dark board references the same masters. Use the library's custom debugger artwork for Continue, Stop, Step Over, and Step Into.

| Context | Glyph size | Examples |
| --- | ---: | --- |
| Disclosure and metadata | 12–14 | `chevron-down`, `chevron-right`, `copy` |
| Files and packages | 16 | `folder-open`, `file-code`, `package` |
| Source control | 16 | `git-branch`, `git-merge`, `git-pull-request`, `history` |
| Diagnostics | 16 | `circle-check`, `triangle-alert`, `circle-x` |
| Toolbar actions | 18–20 | `hammer`, `search`, `pause` |

Glyph dimensions are not hit-target dimensions. Give each icon-only command an accessible name and a tooltip with its shortcut when available. Use the original [NuGet package artwork](./assets/nuget/) for package identities and the [monochrome Mink silhouette](./assets/mink-silhouette.png) for empty editors and welcome surfaces.

## Interaction and feedback

Board 05 compares buttons, segmented controls, search fields, navigator rows and document tabs. Hover reveals actions without moving the label. Keyboard focus adds a ring. Pressed is temporary. Selected persists. Inactive windows retain a neutral selection. Disabled controls stay legible but do not respond. Keep keyboard focus distinct from selection.

| Situation | Presentation | Next step |
| --- | --- | --- |
| No recent history | Empty template or No Recents | Open a project directly. |
| Reading history | Loading template, indeterminate progress | Keep launch actions available; replace the loading view when the read finishes. |
| History unreadable | Recoverable error template | Retry the history read or open a project directly. Do not imply the list is empty. |
| Search has no matches | Preserve search query and type filter | Clear Search restores the list. |
| Solution open, no document | Mink mark, solution name, Open File and Focus Navigator | Collapse the tab strip. Keep the navigator selection and toolbar. Do not reuse targetless workspace actions here. |

### Documents and Properties

- Use a 36-point document strip. Show the dirty dot on active and inactive tabs. Exchange the dot for the close affordance on hover without changing the label width. A dirty close enters the save decision below.
- Keep pinned files before the divider. Show the dragged item and a separate insertion line. Add the parent folder to duplicate names, e.g. `Order.cs · Models` and `Order.cs · Contracts`.
- The trailing chooser lists open files, context, current selection and unsaved state. Filtering the chooser must not close documents.
- The Properties inspector shows a hover grip at 264 points and an active divider with a 336-point readout while resizing. Its width comes out of the editor. The collapsed bottom panel retains a 32-point command strip above the status bar.
- Follow the selected file. Provide property filtering, a copy-path command and contextual help for the selected value. Use menus for choices, a switch for code analysis and links for drill-downs. The `Order.cs` example has 20 entries:

| Group | Fields |
| --- | --- |
| File | Project, location, size, modified time |
| Editor | Language, encoding, line endings, indentation |
| Build | Framework, build action, copy to output, code analysis |
| Symbol | Declaration, accessibility, references, tests |
| Source control | Branch, status, last commit, author |

### Native menus and open panels

Use board 12 for [command availability and routing](../design/screens.md#native-macos-checkpoint). Native controls remain system-owned; the mockups describe their state rather than a replacement for NSOpenPanel or NSMenu. File, toolbar and Home entry points share one command decision. Keep ⌘O for Open Solution or Project, ⇧⌘O for Open Folder and ⌘N for New Project as displayed on Home. Do not assign a second action to a shortcut.

Resolve text editing against the first responder. Return commits marked text before it can activate a selection. Escape dismisses the active sheet first. Closing the final window leaves Mink running; confirmed Quit does not reopen Home. Keep a single active decision per owner without blocking independent windows.

Section 30 uses `dpVSG` as an illustrative NSOpenPanel reference in both appearances, not a custom file browser. The observed sheet was 800 × 448 pt on macOS 15.7.9; let AppKit control geometry, view mode and sidebar. Follow [WorkspacePickerService.swift](../src/desktop/shell/WorkspacePickerService.swift): “Choose a project or solution” accepts supported files; “Choose a folder to open” accepts one directory. Both use Open. Locate uses Locate. Dim incompatible choices without injecting custom picker controls. Revalidate after dismissal and present any failure in the owner, preserving its selection.

### Window-owned transitions

Center a 388 × 146 confirmation or recovery dialog in the **owning window**, not at the top of the desktop. Use the 368 × 96 progress panel for a switch with a known total. These are reference sizes; grow for localized text. Inactive chrome is not a modal scrim.

| Trigger | Controls and outcome |
| --- | --- |
| Close modified `Order.cs` | Save writes this file, Don’t Save discards its pending edits, Cancel leaves it open. Separate the destructive choice from Save. |
| Recover interrupted edits | Review Copy opens a separate copy. Not Now defers recovery. Discard Edits is destructive. |
| Open `Atlas.sln` from `Harbor.sln` | Show completed projects and total, e.g. 3 of 8. Cancel leaves Harbor open. Replace the workspace only after success. |
| Atlas unavailable | Preserve Harbor and pending edits. Offer Stay in Harbor, Locate… and Try Again. |
| Window loses focus | Dim titlebar, toolbar, tab and row selection without obscuring source or changing the selected item. |

## Workflow patterns

- **Settings:** Keep User and solution scope visible. Show the category and inherited value in search results so people know what they are changing.
- **NuGet:** Keep installed and target versions distinct. Show affected projects before applying a multi-project update.
- **Git History:** Align graph nodes with commit rows. Keep file count, CI state, author, short hash, and date scan-friendly. Show parents, review, verification, checks, and file statistics for the selected commit below the list.
- **Merge:** Open a closable editor tab, not another window. Keep a searchable conflict tree grouped by Unresolved and Resolved. Lock Current and Incoming, edit Result in the middle, and distinguish file progress from conflict position. Mark a file resolved only on explicit confirmation.
- **Sheets:** Keep branch, stash, and push decisions compact. When a hook fails, preserve its log and offer a retry without discarding the user's changes.

## Screen registry

Each cell lists **dark / light** frame IDs on the owning workflow page. A dash means no separate example in that mode, not a prohibition. Use the base name to find the frame in Pencil. Zoom and Full Screen are independent copies. The 23 paired rows with both desktop modes account for 46 Zoom and 46 Full Screen frames.

- **15 / 18** — editor and shell: six scenarios per appearance.
- **16 / 19** — documents and transitions: eight scenarios per appearance.
- **17 / 20** — Git and packages: nine scenarios per appearance.

| Base domain · state | Windowed / source | Zoom | Full Screen | Connection |
| --- | --- | --- | --- | --- |
| 02 Open | `H9q5V` / `iZ7n6` | — | — | Home entry → recent, project picker or direct open |
| 02 Project Selector | `FaHEs` / `bSY9x` | — | — | Select a project before opening |
| 02 Missing Project | `bUKh2` / `TuP7j` | — | — | A single recent item is unavailable |
| 02 No Recents | `cvM8I` / `y0Hfs` | — | — | History read succeeded but returned no items |
| 03 No File Open | `zsp0W` / `N8ZUz` | `IbgND` / `fnqLo` | `E9zpeX` / `hh2Xq` | Solution open, silhouette only |
| 03 File View | `g9E2AC` / `MlKjn` | `KzSqX` / `ksW9F` | `naJTX` / `V22Z55` | Repository navigator and editor |
| 04 Debug Workspace | `dZcUd` / `d9RsWz` | `iV8mL` / `r4nCNq` | `jFUdM` / `NIjnh` | Paused statement and console |
| 04 Run toolbar states | `q0xswy` / `f4xbf` | — | — | Ready, Running and Paused specimens |
| 05 Settings · Editor | `W5BvR` / `CJFee` | — | — | Scope and grouped preferences |
| 05 Settings · Search | `o927X` / `YeRAe` | — | — | Cross-category results |
| 06 NuGet Manager | `khqBD` / `bY68k` | `DJzVR` / `m0lbKI` | `whEJS` / `Q8j0ob` | Installed list → project version selection |
| 07 Git Changes | `N6hE4` / `WS8gL` | `JXWcv` / `YmDF3` | `A1oyW` / `FUtfU` | Staging and split diff → branch, stash or push |
| 07 Git History | `mRtSK` / `f6795` | `BuSat` / `K0VGdd` | `cxHo5` / `sKnKH` | Commit → checks, reviewers and file statistics |
| 08 Switch Branch | `U1SKqq` / `pNhBK` | `TLNsS` / `d1cQy` | `C1kwow` / `mpmL0` | Branch selector anchored to sidebar |
| 08 Stash Changes | `rpCGF` / `y9OzB` | `yFa4s` / `mIyWH` | `yXg88` / `DBvb8` | Preserve local changes before switching |
| 09 Review Push | `Ea57V` / `VZNBB` | `zc0Lj` / `GypPw` | `Kgc38` / `cbreT` | Confirm outgoing commits → checks |
| 09 Pre-push Running | `rSTpg` / `gAmDL` | `r3Mwz` / `gYAfk` | `L4TKz7` / `H7ePq1` | Hook execution and live log |
| 09 Pre-push Failed | `Bi5T7` / `sgzh3` | `SJo5d` / `ARBGT` | `V5kJHx` / `qzCYA` | Failed hook → review output and retry |
| 10 Resolve Conflict | `Ycd3C` / `Fu9Dn` | `aKDYE` / `EGewl` | `j1gge` / `RVPPv` | Conflict tree → three-way merge tab |
| 11 Loading history | `KB0TG` / `VUF0c` | — | — | Open → loading → list, empty or error · #782 |
| 11 History unavailable | `cFl0T` / `y55SIF` | — | — | History read error → retry · #782 |
| 11 No matching projects | `L2fuJ` / `AmTc2` | — | — | Filter → Clear Search · #784 |
| 11 Compact Home | `YzmgI` / `yIynz` | — | — | Narrow Open variant with file actions · #780, #787 |
| 12 Narrow workspace | `k41uPq` / `G16VHO` | — | — | File View at narrow width · #778 |
| 12 Narrow toolbar actions | `yojXH` / `QLIcp` | — | — | Narrow workspace → overflow · #775–778 |
| 12 Standalone document | `eUEjH` / `B9z9RI` | `ACPe0` / `iZ1JL` | `bmpwL` / `EyqEr` | Open File without a solution · #772, #777, #804 |
| 12 Empty workspace | `a0Di37` / `lSbWn` | `YRFME` / `BGkkZ` | `j7UFp` / `zOeCB` | No build target or branch · #775–776 |
| 13 Unsaved tabs & close hover | `j1Rzb` / `Qy0Xp` | `NXF2U` / `Id4s0` | `HPKaP` / `e7LxZZ` | Duplicate names and dirty close → confirmation · #790–791 |
| 13 Pinned tabs & reorder | `zaDNf` / `sg88B` | `KkjDz` / `qcPQP` | `jWpQP` / `GXJKo` | Drag preview and insertion line · #792 |
| 13 Open documents chooser | `OD5jI` / `HcKpj` | `e3hvp` / `reGcK` | `izeQn` / `tid1Z` | Tab overflow → filter and switch · #793 |
| 13 Properties · resize hover | `c4VUEY` / `nKFJN` | — | — | 264-point inspector → drag · #774, #794–795 |
| 13 Properties · resizing | `JRV0z` / `VRP4t` | `Yb5FE` / `h5fXag` | `xqIQY` / `W74rTC` | 336-point inspector and collapsed console · #774, #794–795 |
| 13 Workspace summary | `wdEtC` / `DoYwV` | — | — | Original silhouette study. Use section 26 for #788. |
| 14 Save before closing | `SYeIo` / `q2OAZ` | `JZOQ4` / `a1wzZ` | `aAoX1` / `Ux2mW` | Unsaved tab → save decision · #791, #800 |
| 14 Recover unsaved edits | `DqopT` / `FkrTf` | `LPlkd` / `z5XYQF` | `G98rw` / `UEPks` | Interrupted edits → review copy · #800 |
| 14 Inactive window | `tn8ml` / `ApoPE` | `K0TxX` / `p9chI` | `eYwjj` / `HFxLu` | Window loses key status · #802 |
| 14 Opening workspace | `jBpdt` / `Nzvp7` | `p62an` / `VfkrP` | `Hqo3a` / `J7h3qk` | Switch → cancel, success or failure · #805–806 |
| 14 Workspace unavailable | `zGij1` / `WFap0` | `NuDjn` / `eUhmG` | `cdtxP` / `XMYiY` | Preserve current workspace → retry or locate · #807, #809 |

**10 Native macOS** sections 29–32 add 22 paired [menu, open panel, window lifecycle and focus examples](../design/screens.md#native-macos-checkpoint). The VoiceOver route is an acceptance checklist, not a test result.

**02 Workbench** sections 26–28 add eighteen dark/light pairs for [document and tool interactions](../design/screens.md#workbench-checkpoint). Use the same tab identity across pin, move, close and chooser operations. Tab selection survives a change of keyboard focus. After dismissing a tool, restore the active document’s caret and scroll position or focus the workspace actions if no documents remain.

**03 Home** sections 21–22 add twelve dark/light pairs for keyboard selection, filtering, pinning, removal and recovery. Their [frame links and acceptance notes](../design/screens.md#home-checkpoint) are maintained in the screen map.

**01 Launch concepts** are seven independent artwork studies, not theme pairs: First Light `vtE0k`, Refraction `J7IESv`, Night Shift `oZ4Eu`, Overdrive `I4CJd`, Event Horizon `UBZkk`, Folded Worlds `UjXC3`, Signal `YFtj3`.

## Coverage and open decisions

This registry maps the supplied #811 checklist to visual examples. It is not a live GitHub audit or evidence of implemented behavior.

- **#779–787 — Home:** use board 09’s shared launch rail at standard size. Compact Home keeps the same order with narrower controls. Focus the list when populated and Open Solution or Project when empty. Escape dismisses the menu before clearing search. Removing a location moves focus to the nearest survivor. Retry and Locate preserve the original pin and path until validation succeeds. Never transfer trust. Verify focus restoration, persistence and VoiceOver in the native build.
- **#788 — action-bearing summary:** `o2a1B6` / `luMkv` is the reference for an open solution without tabs. Sections 03 and 13 retain the original silhouette for comparison. Empty workspace still represents a window with no target.
- **#772–778 — shell:** sections 23–25 supersede the older toolbar geometry in section 12. Verify native dragging, window buttons, accessible toggle names, restoration and keyboard routing in the running app.
- **Optional additional examples, not asserted requirements:** a revealed Full Screen menu bar and traffic lights, a completed workspace switch, and the recovered-copy editor would show outcomes beyond the current static states. Confirm scope before creating them.

## Review checklist

- Compare both appearances at the same window size and check long paths, localized labels, and enlarged text.
- Verify keyboard navigation, visible focus, VoiceOver names, and a non-color cue for every status.
- Check text contrast on normal, selected, and highlighted surfaces, including syntax inside diffs.
- Confirm that source line numbers, Git counts, file totals, and action availability match the displayed state.
- When changing a token or component, update both its design-board example and this reference.
