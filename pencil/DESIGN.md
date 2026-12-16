# Mink desktop design system

Mink is a native macOS IDE for C#. Keep the code in view, make the current task easy to recognize, and let people work from the keyboard without losing their place.

The editable reference is [mink-desktop.pen](./mink-desktop.pen). Open **01 Design System** for the paired light and dark boards: Color & typography, Window & controls, C# editor & debugging, and Icon library. Use **02 System** to see how those parts fit together. Measurements below are in macOS points at the reference scale.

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

The **Icon library** contains 101 reusable `Mink / Icon / <name>` components: 92 Lucide glyphs and 9 Material Symbols Rounded glyphs. The dark board references the same masters. Use the library's custom debugger artwork for Continue, Stop, Step Over, and Step Into.

| Context | Glyph size | Examples |
| --- | ---: | --- |
| Disclosure and metadata | 12–14 | `chevron-down`, `chevron-right`, `copy` |
| Files and packages | 16 | `folder-open`, `file-code`, `package` |
| Source control | 16 | `git-branch`, `git-merge`, `git-pull-request`, `history` |
| Diagnostics | 16 | `circle-check`, `triangle-alert`, `circle-x` |
| Toolbar actions | 18–20 | `hammer`, `search`, `pause` |

Glyph dimensions are not hit-target dimensions. Give each icon-only command an accessible name and a tooltip with its shortcut when available. Use the original [NuGet package artwork](./assets/nuget/) for package identities and the [monochrome Mink silhouette](./assets/mink-silhouette.png) for empty editors and welcome surfaces.

## Workflow patterns

- **Settings:** Keep User and solution scope visible. Show the category and inherited value in search results so people know what they are changing.
- **NuGet:** Keep installed and target versions distinct. Show affected projects before applying a multi-project update.
- **Git History:** Align graph nodes with commit rows. Keep file count, CI state, author, short hash, and date scan-friendly. Show parents, review, verification, checks, and file statistics for the selected commit below the list.
- **Merge:** Open a closable editor tab, not another window. Keep a searchable conflict tree grouped by Unresolved and Resolved. Lock Current and Incoming, edit Result in the middle, and distinguish file progress from conflict position. Mark a file resolved only on explicit confirmation.
- **Sheets:** Keep branch, stash, and push decisions compact. When a hook fails, preserve its log and offer a retry without discarding the user's changes.

## Review checklist

- Compare both appearances at the same window size and check long paths, localized labels, and enlarged text.
- Verify keyboard navigation, visible focus, VoiceOver names, and a non-color cue for every status.
- Check text contrast on normal, selected, and highlighted surfaces, including syntax inside diffs.
- Confirm that source line numbers, Git counts, file totals, and action availability match the displayed state.
- When changing a token or component, update both its design-board example and this reference.
