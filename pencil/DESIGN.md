# Mink desktop design system

Mink is a native macOS IDE for C#. Keep the code in view, make the current task easy to recognize, and let people work from the keyboard without losing their place.

The editable reference is [mink-desktop.pen](./mink-desktop.pen). **01 Design System** contains eight light/dark board pairs. **02 System** contains the examples organized into 20 domains. Measurements are macOS points at the reference scale. See the [screen registry](#screen-registry) for exact Pencil IDs and [coverage notes](#coverage-and-open-decisions) for differences from [#811](https://github.com/starrybloom/mink/issues/811).

## Design boards and changes

IDs are **dark / light** throughout this document. Board numbers refer to **01 Design System**; domain numbers refer to **02 System**.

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

**How the links work:** board 05’s Loading and Recoverable error components have live instances in the corresponding Home windows. The dark icon board references the light board’s theme-aware masters. The other screen-to-board mappings identify source examples, not automatic inheritance. Boards 06–08 extract ten reusable components per appearance without replacing the existing screen layers. Use a component instance for new work; check existing copies separately when changing a master.

## Window and layout

Use one unified toolbar with native window controls. Place the solution and branch near the navigation arrows, then the target, destination, configuration, and run controls. Keep search at the trailing edge. Use subtle sidebar vibrancy and thin dividers rather than floating cards or nested borders.

| Region | Reference size | Behavior |
| --- | ---: | --- |
| Unified toolbar | 52 high | Keep Build, Run, and debugging actions together. |
| Tool rails | 40 wide each | Rotate the icon and label together. Join the open tab to its panel without an accent line. |
| Navigator | 264 wide | Show the active tool's hierarchy. Let the editor reclaim the width when hidden. |
| Document strip | 36 high | Connect the active document to the editor surface. |
| Symbol path | 31 high | Show project, file, and symbol context below the tabs. |
| Editor | Flexible | Give source code the remaining space. Keep the console and Issues in the bottom panel. |
| Status bar | 26 high | Show build state, diagnostic counts, and runtime context. |

At the 1440 × 1124 reference size, the horizontal split is `40 + 264 + 1096 + 40`. The merge example uses a wider window to keep three panes and the conflict tree visible. These are examples, not minimum window sizes.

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
| `mink-bar` | `#E9EDF2` | `#292D34` | Document strip and grouped controls |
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
| Solution open, no document | Centered monochrome Mink only | Keep the navigator and toolbar available. Do not reuse the targetless workspace actions here. |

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

Each cell lists **dark / light** frame IDs in `02 System`. A dash means no separate example in that mode, not a prohibition. Use the base name to find the frame in Pencil. Zoom and Full Screen are independent copies. The 23 paired rows with both desktop modes account for 46 Zoom and 46 Full Screen frames.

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
| 13 Workspace summary | `wdEtC` / `DoYwV` | — | — | Reuses the No File Open treatment · #788 exception |
| 14 Save before closing | `SYeIo` / `q2OAZ` | `JZOQ4` / `a1wzZ` | `aAoX1` / `Ux2mW` | Unsaved tab → save decision · #791, #800 |
| 14 Recover unsaved edits | `DqopT` / `FkrTf` | `LPlkd` / `z5XYQF` | `G98rw` / `UEPks` | Interrupted edits → review copy · #800 |
| 14 Inactive window | `tn8ml` / `ApoPE` | `K0TxX` / `p9chI` | `eYwjj` / `HFxLu` | Window loses key status · #802 |
| 14 Opening workspace | `jBpdt` / `Nzvp7` | `p62an` / `VfkrP` | `Hqo3a` / `J7h3qk` | Switch → cancel, success or failure · #805–806 |
| 14 Workspace unavailable | `zGij1` / `WFap0` | `NuDjn` / `eUhmG` | `cdtxP` / `XMYiY` | Preserve current workspace → retry or locate · #807, #809 |

**01 Launch concepts** are seven independent artwork studies, not theme pairs: First Light `vtE0k`, Refraction `J7IESv`, Night Shift `oZ4Eu`, Overdrive `I4CJd`, Event Horizon `UBZkk`, Folded Worlds `UjXC3`, Signal `YFtj3`.

## Coverage and open decisions

This registry maps the supplied #811 checklist to visual examples. It is not a live GitHub audit or evidence of implemented behavior.

- **#780 — Home action parity:** the four domain 11 examples include New File and Open File. The original domain 02 examples retain the older action set. Refresh those four pairs if the expanded set is required throughout Home; no new flow is needed.
- **#788 — deliberate exception:** the approved workspace summary restores the silhouette without inline actions. If the issue requires visible keyboard actions, add a separate action-bearing summary pair or agree on an exception. Do not replace the targetless Empty workspace with this state.
- **#775–776 — toolbar parity:** domain 12 illustrates the leading toggle and trailing menu. Older toolbar examples are not all wired to that specimen. Treat them as legacy variants, not alternative behavior requirements.
- **Optional additional examples, not asserted requirements:** a revealed Full Screen menu bar and traffic lights, a completed workspace switch, and the recovered-copy editor would show outcomes beyond the current static states. Confirm scope before creating them.

## Review checklist

- Compare both appearances at the same window size and check long paths, localized labels, and enlarged text.
- Verify keyboard navigation, visible focus, VoiceOver names, and a non-color cue for every status.
- Check text contrast on normal, selected, and highlighted surfaces, including syntax inside diffs.
- Confirm that source line numbers, Git counts, file totals, and action availability match the displayed state.
- When changing a token or component, update both its design-board example and this reference.
