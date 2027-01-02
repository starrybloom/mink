# Mink issue domains

This index groups the [original backlog](https://github.com/starrybloom/mink/issues) by domain and GitHub milestone. Follow the blockers on GitHub for implementation order. Complete the six P0 desktop milestones and their final walkthrough before starting the product backlog.

[backend](https://github.com/starrybloom/mink/labels/backend) covers Rust services, data processing and tooling. [desktop](https://github.com/starrybloom/mink/labels/desktop) covers native macOS interactions, presentation and app integration. Issues that need both layers carry both labels.

| Domain | Features | Backend only | Desktop only | Both | Issues |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Desktop foundation](#desktop-foundation) | 6 | 0 | 47 | 0 | 47 |
| [Workspaces and files](#workspaces-and-files) | 8 | 7 | 4 | 33 | 44 |
| [Workbench and preferences](#workbench-and-preferences) | 11 | 1 | 48 | 17 | 66 |
| [Editing and search](#editing-and-search) | 10 | 6 | 43 | 27 | 76 |
| [Language services and navigation](#language-services-and-navigation) | 13 | 21 | 10 | 51 | 82 |
| [Analysis and refactoring](#analysis-and-refactoring) | 13 | 17 | 8 | 73 | 98 |
| [Projects and builds](#projects-and-builds) | 9 | 10 | 0 | 58 | 68 |
| [Testing](#testing) | 4 | 2 | 9 | 20 | 31 |
| [Debugging and profiling](#debugging-and-profiling) | 9 | 4 | 8 | 68 | 80 |
| [Git and GitHub](#git-and-github) | 8 | 0 | 1 | 56 | 57 |
| [AI agents](#ai-agents) | 6 | 1 | 7 | 38 | 46 |
| [Extensions](#extensions) | 3 | 4 | 0 | 15 | 19 |
| [Services and databases](#services-and-databases) | 6 | 2 | 0 | 32 | 34 |
| [Localization](#localization) | 2 | 2 | 0 | 8 | 10 |
| [Scratch sessions and notebooks](#scratch-sessions-and-notebooks) | 2 | 0 | 1 | 9 | 10 |
| [Performance and release quality](#performance-and-release-quality) | 7 | 7 | 27 | 13 | 47 |
| **Total** | 117 | 84 | 213 | 518 | 815 |

## Desktop foundation

### [Desktop design system](https://github.com/starrybloom/mink/milestone/112)

| Issue | Area |
| --- | --- |
| [#765](https://github.com/starrybloom/mink/issues/765) Establish the desktop text hierarchy and font fallback | desktop |
| [#766](https://github.com/starrybloom/mink/issues/766) Define light and dark colors for desktop surfaces and text | desktop |
| [#767](https://github.com/starrybloom/mink/issues/767) Align spacing and dividers across desktop regions | desktop |
| [#768](https://github.com/starrybloom/mink/issues/768) Create a coherent set of workspace and command icons | desktop |
| [#769](https://github.com/starrybloom/mink/issues/769) Differentiate focus, hover, selection and unavailable actions | desktop |
| [#770](https://github.com/starrybloom/mink/issues/770) Standardize the controls shared by Home and the workbench | desktop |
| [#771](https://github.com/starrybloom/mink/issues/771) Define common empty, loading and recoverable error presentations | desktop |

### [Application shell](https://github.com/starrybloom/mink/milestone/113)

| Issue | Area |
| --- | --- |
| [#772](https://github.com/starrybloom/mink/issues/772) Replace the demonstration window with the main desktop shell | desktop |
| [#773](https://github.com/starrybloom/mink/issues/773) Integrate the macOS title bar with the window content | desktop |
| [#774](https://github.com/starrybloom/mink/issues/774) Allocate the main workspace regions around the editor | desktop |
| [#775](https://github.com/starrybloom/mink/issues/775) Compose the main toolbar around the active task | desktop |
| [#776](https://github.com/starrybloom/mink/issues/776) Provide a persistent navigation sidebar with a visible toggle | desktop |
| [#777](https://github.com/starrybloom/mink/issues/777) Reserve one global status strip for workspace and document information | desktop |
| [#778](https://github.com/starrybloom/mink/issues/778) Keep primary shell actions usable in a narrow window | desktop |

### [Home screen](https://github.com/starrybloom/mink/milestone/114)

| Issue | Area |
| --- | --- |
| [#779](https://github.com/starrybloom/mink/issues/779) Compose a compact home screen around recent work | desktop |
| [#780](https://github.com/starrybloom/mink/issues/780) Offer direct actions for opening and creating work from Home | desktop |
| [#781](https://github.com/starrybloom/mink/issues/781) Make recent items recognizable by name, kind and location | desktop |
| [#782](https://github.com/starrybloom/mink/issues/782) Distinguish a fresh home screen from loading or unavailable history | desktop |
| [#783](https://github.com/starrybloom/mink/issues/783) Keep favorite workspaces in a pinned section on Home | desktop |
| [#784](https://github.com/starrybloom/mink/issues/784) Filter pinned and recent workspaces by name or path | desktop |
| [#785](https://github.com/starrybloom/mink/issues/785) Help people locate a missing workspace from Home | desktop |
| [#786](https://github.com/starrybloom/mink/issues/786) Make Home fully usable without a mouse | desktop |
| [#787](https://github.com/starrybloom/mink/issues/787) Adapt Home to small windows and long workspace paths | desktop |

### [Workbench foundation](https://github.com/starrybloom/mink/milestone/115)

| Issue | Area |
| --- | --- |
| [#788](https://github.com/starrybloom/mink/issues/788) Show a purposeful empty editor inside an open workspace | desktop |
| [#789](https://github.com/starrybloom/mink/issues/789) Give each active document a stable editor surface | desktop |
| [#790](https://github.com/starrybloom/mink/issues/790) Show and activate documents in a compact tab strip | desktop |
| [#791](https://github.com/starrybloom/mink/issues/791) Show unsaved state and handle tab close requests safely | desktop |
| [#792](https://github.com/starrybloom/mink/issues/792) Reorder and pin tabs within a document group | desktop |
| [#793](https://github.com/starrybloom/mink/issues/793) Keep open documents accessible when the tab strip fills | desktop |
| [#794](https://github.com/starrybloom/mink/issues/794) Provide a common frame for sidebar, inspector and bottom tools | desktop |
| [#795](https://github.com/starrybloom/mink/issues/795) Resize workbench regions without losing the editor | desktop |
| [#796](https://github.com/starrybloom/mink/issues/796) Move keyboard focus between workbench regions and back | desktop |

### [Native macOS integration](https://github.com/starrybloom/mink/milestone/116)

| Issue | Area |
| --- | --- |
| [#797](https://github.com/starrybloom/mink/issues/797) Provide native menus that follow the active window | desktop |
| [#798](https://github.com/starrybloom/mink/issues/798) Route standard shortcuts to the focused control | desktop |
| [#799](https://github.com/starrybloom/mink/issues/799) Open native file, project and folder pickers from the active window | desktop |
| [#800](https://github.com/starrybloom/mink/issues/800) Present window-owned confirmation and recovery sheets | desktop |
| [#801](https://github.com/starrybloom/mink/issues/801) Distinguish closing a tab, closing a window and quitting Mink | desktop |
| [#802](https://github.com/starrybloom/mink/issues/802) Keep inactive windows and full-screen changes predictable | desktop |
| [#803](https://github.com/starrybloom/mink/issues/803) Verify the native accessibility hierarchy from Home to the editor | desktop |

### [Workspace transitions](https://github.com/starrybloom/mink/milestone/117)

| Issue | Area |
| --- | --- |
| [#804](https://github.com/starrybloom/mink/issues/804) Choose the correct first surface for each launch request | desktop |
| [#805](https://github.com/starrybloom/mink/issues/805) Show bounded workspace-opening progress without replacing usable content | desktop |
| [#806](https://github.com/starrybloom/mink/issues/806) Cancel or supersede an opening request safely | desktop |
| [#807](https://github.com/starrybloom/mink/issues/807) Recover from an unavailable or failed workspace open | desktop |
| [#808](https://github.com/starrybloom/mink/issues/808) Hand off a successful opening to the workbench in one step | desktop |
| [#809](https://github.com/starrybloom/mink/issues/809) Protect the current window while switching workspaces | desktop |
| [#810](https://github.com/starrybloom/mink/issues/810) Return to Home without quitting the application | desktop |
| [#811](https://github.com/starrybloom/mink/issues/811) Start here — verify the desktop foundation before the product backlog | desktop |

## Workspaces and files

### [Start window and workspace sessions](https://github.com/starrybloom/mink/milestone/1)

| Issue | Area |
| --- | --- |
| [#1](https://github.com/starrybloom/mink/issues/1) Show the start window on an empty launch | desktop |
| [#2](https://github.com/starrybloom/mink/issues/2) Open a folder in a workspace window | backend · desktop |
| [#3](https://github.com/starrybloom/mink/issues/3) Ignore results from a previous workspace | backend |
| [#4](https://github.com/starrybloom/mink/issues/4) Remember recently opened workspaces | backend · desktop |
| [#5](https://github.com/starrybloom/mink/issues/5) Reopen a recent location from the keyboard | desktop |
| [#6](https://github.com/starrybloom/mink/issues/6) Remove one recent entry or clear the list | backend · desktop |

### [Solution Explorer](https://github.com/starrybloom/mink/milestone/2)

| Issue | Area |
| --- | --- |
| [#7](https://github.com/starrybloom/mink/issues/7) Browse folders on demand | backend · desktop |
| [#8](https://github.com/starrybloom/mink/issues/8) Open a .NET project directly | backend · desktop |
| [#9](https://github.com/starrybloom/mink/issues/9) Read classic solution membership | backend |
| [#10](https://github.com/starrybloom/mink/issues/10) Read XML solution membership | backend |
| [#11](https://github.com/starrybloom/mink/issues/11) Show logical solution folders and shared items | backend · desktop |
| [#12](https://github.com/starrybloom/mink/issues/12) Switch between Solution and Folders views | desktop |
| [#13](https://github.com/starrybloom/mink/issues/13) Navigate Explorer with the keyboard | desktop |
| [#14](https://github.com/starrybloom/mink/issues/14) Inspect declared project properties offline | backend · desktop |

### [Session restore and crash recovery](https://github.com/starrybloom/mink/milestone/4)

| Issue | Area |
| --- | --- |
| [#23](https://github.com/starrybloom/mink/issues/23) Restore tabs and caret positions per workspace | backend · desktop |
| [#24](https://github.com/starrybloom/mink/issues/24) Keep recoverable copies of unsaved edits | backend |
| [#25](https://github.com/starrybloom/mink/issues/25) Review recovered drafts before restoring | backend · desktop |

### [Workspace trust and external tools](https://github.com/starrybloom/mink/milestone/5)

| Issue | Area |
| --- | --- |
| [#26](https://github.com/starrybloom/mink/issues/26) Open every unfamiliar workspace in restricted mode | backend · desktop |
| [#27](https://github.com/starrybloom/mink/issues/27) Track external work by workspace and operation | backend |
| [#28](https://github.com/starrybloom/mink/issues/28) Revoke trust during active work | backend · desktop |
| [#29](https://github.com/starrybloom/mink/issues/29) Explain unavailable developer tools | backend · desktop |

### [File operations and recovery in Explorer](https://github.com/starrybloom/mink/milestone/82)

| Issue | Area |
| --- | --- |
| [#588](https://github.com/starrybloom/mink/issues/588) Create a folder beside the selected workspace item | backend · desktop |
| [#589](https://github.com/starrybloom/mink/issues/589) Rename a file without losing its open editor | backend · desktop |
| [#590](https://github.com/starrybloom/mink/issues/590) Move a folder with open descendants in Explorer | backend · desktop |
| [#591](https://github.com/starrybloom/mink/issues/591) Duplicate a file with an explicit choice of contents | backend · desktop |
| [#592](https://github.com/starrybloom/mink/issues/592) Move selected workspace items to the macOS Trash | backend · desktop |
| [#593](https://github.com/starrybloom/mink/issues/593) Undo the last successful Explorer removal | backend · desktop |
| [#594](https://github.com/starrybloom/mink/issues/594) Reconcile an external move with a dirty editor | backend · desktop |

### [Multiple workspace roots](https://github.com/starrybloom/mink/milestone/83)

| Issue | Area |
| --- | --- |
| [#595](https://github.com/starrybloom/mink/issues/595) Add a second folder to an open workspace | backend · desktop |
| [#596](https://github.com/starrybloom/mink/issues/596) Resolve trust and project preferences independently for each root | backend |
| [#597](https://github.com/starrybloom/mink/issues/597) Choose workspace roots for search and replacement previews | backend · desktop |
| [#598](https://github.com/starrybloom/mink/issues/598) Choose the owning root for a workspace task | backend · desktop |
| [#599](https://github.com/starrybloom/mink/issues/599) Save and reopen a named group of workspace folders | backend · desktop |
| [#600](https://github.com/starrybloom/mink/issues/600) Remove a workspace root without deleting its files | backend · desktop |

### [Solution creation and project organization](https://github.com/starrybloom/mink/milestone/84)

| Issue | Area |
| --- | --- |
| [#601](https://github.com/starrybloom/mink/issues/601) Create an empty .NET solution in a chosen format | backend · desktop |
| [#602](https://github.com/starrybloom/mink/issues/602) Create and add a project to the current solution | backend · desktop |
| [#603](https://github.com/starrybloom/mink/issues/603) Reorganize logical solution folders independently of disk | backend · desktop |
| [#604](https://github.com/starrybloom/mink/issues/604) Explain why a file belongs to a project | backend · desktop |
| [#605](https://github.com/starrybloom/mink/issues/605) Exclude a file from a project while retaining it on disk | backend · desktop |

### [Offline work and connection controls](https://github.com/starrybloom/mink/milestone/109)

| Issue | Area |
| --- | --- |
| [#749](https://github.com/starrybloom/mink/issues/749) Offer an explicit offline mode for Mink-managed network activity | backend · desktop |
| [#750](https://github.com/starrybloom/mink/issues/750) Explain which integrations are waiting for network access | backend · desktop |
| [#751](https://github.com/starrybloom/mink/issues/751) Preview whether a project can restore from local packages | backend · desktop |
| [#752](https://github.com/starrybloom/mink/issues/752) Keep verified external source available offline | backend |
| [#753](https://github.com/starrybloom/mink/issues/753) Review interrupted remote actions after reconnecting | backend · desktop |

## Workbench and preferences

### [Workbench and window layouts](https://github.com/starrybloom/mink/milestone/6)

| Issue | Area |
| --- | --- |
| [#30](https://github.com/starrybloom/mink/issues/30) Find and run commands by name | desktop |
| [#31](https://github.com/starrybloom/mink/issues/31) Show and hide docked tool panels | desktop |
| [#32](https://github.com/starrybloom/mink/issues/32) Move tools between dock positions | desktop |
| [#33](https://github.com/starrybloom/mink/issues/33) Detach and return a tool window | desktop |
| [#34](https://github.com/starrybloom/mink/issues/34) Save and restore named layouts | desktop |

### [Preferences and keyboard shortcuts](https://github.com/starrybloom/mink/milestone/7)

| Issue | Area |
| --- | --- |
| [#35](https://github.com/starrybloom/mink/issues/35) Retain personal preferences across launches | desktop |
| [#36](https://github.com/starrybloom/mink/issues/36) Apply project overrides only to shared settings | backend · desktop |
| [#37](https://github.com/starrybloom/mink/issues/37) Show the source of each setting and reset it | desktop |
| [#38](https://github.com/starrybloom/mink/issues/38) Switch editor palettes and macOS appearance | desktop |
| [#39](https://github.com/starrybloom/mink/issues/39) Customize keyboard shortcuts and detect conflicts | desktop |

### [Split editors and workspace organization](https://github.com/starrybloom/mink/milestone/24)

| Issue | Area |
| --- | --- |
| [#151](https://github.com/starrybloom/mink/issues/151) Split a document into two synchronized views | desktop |
| [#152](https://github.com/starrybloom/mink/issues/152) Move tabs between editor groups | desktop |
| [#153](https://github.com/starrybloom/mink/issues/153) Detach a document into a separate window | desktop |
| [#154](https://github.com/starrybloom/mink/issues/154) Reuse one preview tab while browsing | desktop |
| [#155](https://github.com/starrybloom/mink/issues/155) Group tools into reorderable tabs | desktop |
| [#156](https://github.com/starrybloom/mink/issues/156) Auto-hide a tool along a window edge | desktop |
| [#157](https://github.com/starrybloom/mink/issues/157) Switch layouts for the duration of debugging | desktop |
| [#158](https://github.com/starrybloom/mink/issues/158) Follow the active file in Explorer on request | desktop |

### [Integrated terminal](https://github.com/starrybloom/mink/milestone/25)

| Issue | Area |
| --- | --- |
| [#159](https://github.com/starrybloom/mink/issues/159) Verify interactive terminal behavior on macOS | backend · desktop |
| [#160](https://github.com/starrybloom/mink/issues/160) Start the user’s default shell in the selected workspace | backend · desktop |
| [#161](https://github.com/starrybloom/mink/issues/161) Show a persistent docked terminal | desktop |
| [#162](https://github.com/starrybloom/mink/issues/162) Route terminal input and clipboard shortcuts | desktop |
| [#163](https://github.com/starrybloom/mink/issues/163) Manage separate terminal tabs | desktop |
| [#164](https://github.com/starrybloom/mink/issues/164) Search bounded terminal scrollback | desktop |
| [#165](https://github.com/starrybloom/mink/issues/165) Open source locations from terminal output | desktop |
| [#166](https://github.com/starrybloom/mink/issues/166) Close terminal sessions without leaving child processes | backend |

### [Personal workflows and external tasks](https://github.com/starrybloom/mink/milestone/62)

| Issue | Area |
| --- | --- |
| [#450](https://github.com/starrybloom/mink/issues/450) Switch shortcut presets without losing personal overrides | desktop |
| [#451](https://github.com/starrybloom/mink/issues/451) Customize toolbar actions and ordering | desktop |
| [#452](https://github.com/starrybloom/mink/issues/452) Adjust text size per editor view | desktop |
| [#453](https://github.com/starrybloom/mink/issues/453) Show document format and caret details | desktop |
| [#454](https://github.com/starrybloom/mink/issues/454) Run a reviewed external task | backend · desktop |
| [#455](https://github.com/starrybloom/mink/issues/455) Chain tasks with stop-on-failure behavior | backend · desktop |

### [Accessible reading and input preferences](https://github.com/starrybloom/mink/milestone/97)

| Issue | Area |
| --- | --- |
| [#679](https://github.com/starrybloom/mink/issues/679) Respect the macOS Reduce Motion setting across workbench transitions | desktop |
| [#680](https://github.com/starrybloom/mink/issues/680) Provide non-color cues for diagnostics and source changes | desktop |
| [#681](https://github.com/starrybloom/mink/issues/681) Customize caret visibility independently of the editor palette | desktop |
| [#682](https://github.com/starrybloom/mink/issues/682) Read the problem at the caret without moving editor focus | desktop |
| [#683](https://github.com/starrybloom/mink/issues/683) Explain shortcut conflicts after a keyboard layout change | desktop |
| [#684](https://github.com/starrybloom/mink/issues/684) Announce background task outcomes without disrupting typing | desktop |

### [First-run setup and guided onboarding](https://github.com/starrybloom/mink/milestone/98)

| Issue | Area |
| --- | --- |
| [#685](https://github.com/starrybloom/mink/issues/685) Offer a skippable first-run setup | desktop |
| [#686](https://github.com/starrybloom/mink/issues/686) Show a first-run .NET readiness report | backend · desktop |
| [#687](https://github.com/starrybloom/mink/issues/687) Create a disposable learning workspace | backend · desktop |
| [#688](https://github.com/starrybloom/mink/issues/688) Guide a new user through a first build and test | backend · desktop |
| [#689](https://github.com/starrybloom/mink/issues/689) Preview keyboard shortcuts imported from another editor | desktop |

### [macOS window and document integration](https://github.com/starrybloom/mink/milestone/99)

| Issue | Area |
| --- | --- |
| [#690](https://github.com/starrybloom/mink/issues/690) Open a workspace in a separate main window | desktop |
| [#691](https://github.com/starrybloom/mink/issues/691) Open a Finder selection as one group of editor tabs | desktop |
| [#692](https://github.com/starrybloom/mink/issues/692) Drop files into a chosen editor group | desktop |
| [#693](https://github.com/starrybloom/mink/issues/693) Open recent workspaces from the Dock | desktop |
| [#694](https://github.com/starrybloom/mink/issues/694) Reveal the active document in Finder | desktop |
| [#695](https://github.com/starrybloom/mink/issues/695) Restore multiple main windows on relaunch | desktop |

### [Command-line and external editor workflows](https://github.com/starrybloom/mink/milestone/100)

| Issue | Area |
| --- | --- |
| [#696](https://github.com/starrybloom/mink/issues/696) Offer a command-line launcher for the installed application | desktop |
| [#697](https://github.com/starrybloom/mink/issues/697) Open a file, folder or solution from the terminal | desktop |
| [#698](https://github.com/starrybloom/mink/issues/698) Open a source location supplied by an external tool | desktop |
| [#699](https://github.com/starrybloom/mink/issues/699) Keep an external editor request open until its document closes | desktop |
| [#700](https://github.com/starrybloom/mink/issues/700) Open a read-only comparison from a terminal tool | backend · desktop |
| [#701](https://github.com/starrybloom/mink/issues/701) Act as an external three-way merge editor | backend · desktop |

### [Personal profiles and settings portability](https://github.com/starrybloom/mink/milestone/108)

| Issue | Area |
| --- | --- |
| [#743](https://github.com/starrybloom/mink/issues/743) Create and switch between named personal profiles | backend · desktop |
| [#744](https://github.com/starrybloom/mink/issues/744) Copy and compare personal profiles | desktop |
| [#745](https://github.com/starrybloom/mink/issues/745) Remember which personal profile to use for a workspace | desktop |
| [#746](https://github.com/starrybloom/mink/issues/746) Export a portable selection of personal settings | backend · desktop |
| [#747](https://github.com/starrybloom/mink/issues/747) Preview and import a portable profile | backend · desktop |
| [#748](https://github.com/starrybloom/mink/issues/748) Restore a previous configuration after a settings mistake | backend · desktop |

### [Application activity and notifications](https://github.com/starrybloom/mink/milestone/111)

| Issue | Area |
| --- | --- |
| [#760](https://github.com/starrybloom/mink/issues/760) Show ongoing operations across workspaces in one activity view | backend · desktop |
| [#761](https://github.com/starrybloom/mink/issues/761) Choose completion notifications by task type | desktop |
| [#762](https://github.com/starrybloom/mink/issues/762) Open the exact task result from a notification | backend · desktop |
| [#763](https://github.com/starrybloom/mink/issues/763) Pause nonessential alerts during focused work | desktop |
| [#764](https://github.com/starrybloom/mink/issues/764) Control retention of completed operation summaries | backend · desktop |

## Editing and search

### [Document editing and safe saves](https://github.com/starrybloom/mink/milestone/3)

| Issue | Area |
| --- | --- |
| [#15](https://github.com/starrybloom/mink/issues/15) Open a text file in an editor tab | backend · desktop |
| [#16](https://github.com/starrybloom/mink/issues/16) Open an Explorer selection and reveal the active file | desktop |
| [#17](https://github.com/starrybloom/mink/issues/17) Edit text and undo changes per document | desktop |
| [#18](https://github.com/starrybloom/mink/issues/18) Recognize text encoding and line endings | backend |
| [#19](https://github.com/starrybloom/mink/issues/19) Save a document without changing its format | backend |
| [#20](https://github.com/starrybloom/mink/issues/20) Create an untitled document and save it under a new name | backend · desktop |
| [#21](https://github.com/starrybloom/mink/issues/21) Resolve a file changed outside Mink | backend · desktop |
| [#22](https://github.com/starrybloom/mink/issues/22) Protect unsaved tabs during close, switch and quit | desktop |

### [Find and replace](https://github.com/starrybloom/mink/milestone/8)

| Issue | Area |
| --- | --- |
| [#40](https://github.com/starrybloom/mink/issues/40) Find text in the active document | desktop |
| [#41](https://github.com/starrybloom/mink/issues/41) Replace one or all matches in a document | desktop |
| [#42](https://github.com/starrybloom/mink/issues/42) Search workspace text and group results by file | backend · desktop |
| [#43](https://github.com/starrybloom/mink/issues/43) Filter workspace matches by pattern and scope | backend · desktop |
| [#44](https://github.com/starrybloom/mink/issues/44) Navigate directly to a search match | desktop |
| [#45](https://github.com/starrybloom/mink/issues/45) Preview replacements across files | backend · desktop |
| [#46](https://github.com/starrybloom/mink/issues/46) Apply reviewed replacements to unchanged documents | backend · desktop |

### [Source editing and document structure](https://github.com/starrybloom/mink/milestone/9)

| Issue | Area |
| --- | --- |
| [#47](https://github.com/starrybloom/mink/issues/47) Choose a language when a document opens or changes name | backend |
| [#48](https://github.com/starrybloom/mink/issues/48) Highlight C# source while typing | backend · desktop |
| [#49](https://github.com/starrybloom/mink/issues/49) Highlight the matching bracket at the caret | desktop |
| [#50](https://github.com/starrybloom/mink/issues/50) Toggle line comments on a selection | desktop |
| [#51](https://github.com/starrybloom/mink/issues/51) Move selected lines up or down | desktop |
| [#52](https://github.com/starrybloom/mink/issues/52) Duplicate the current line or selected block | desktop |
| [#53](https://github.com/starrybloom/mink/issues/53) Toggle soft wrapping and visible whitespace | desktop |
| [#54](https://github.com/starrybloom/mink/issues/54) Navigate a document outline | backend · desktop |

### [Multiple selections and focused editing](https://github.com/starrybloom/mink/milestone/26)

| Issue | Area |
| --- | --- |
| [#167](https://github.com/starrybloom/mink/issues/167) Highlight literal occurrences of selected text | desktop |
| [#168](https://github.com/starrybloom/mink/issues/168) Add and remove independent carets | desktop |
| [#169](https://github.com/starrybloom/mink/issues/169) Select the next matching occurrence or skip it | desktop |
| [#170](https://github.com/starrybloom/mink/issues/170) Apply one edit at every selection | desktop |
| [#171](https://github.com/starrybloom/mink/issues/171) Select a rectangular block across lines | desktop |
| [#172](https://github.com/starrybloom/mink/issues/172) Distribute pasted lines across multiple carets | desktop |
| [#173](https://github.com/starrybloom/mink/issues/173) Handle composed input with multiple carets | desktop |
| [#174](https://github.com/starrybloom/mink/issues/174) Limit find and replace to a selection | desktop |

### [Editing history and navigation](https://github.com/starrybloom/mink/milestone/27)

| Issue | Area |
| --- | --- |
| [#175](https://github.com/starrybloom/mink/issues/175) Fold nested document regions | backend · desktop |
| [#176](https://github.com/starrybloom/mink/issues/176) Bookmark source locations by workspace | desktop |
| [#177](https://github.com/starrybloom/mink/issues/177) Revert one unsaved change from the gutter | desktop |
| [#178](https://github.com/starrybloom/mink/issues/178) Keep bounded local file history | backend |
| [#179](https://github.com/starrybloom/mink/issues/179) Restore selected lines from local history | backend · desktop |
| [#180](https://github.com/starrybloom/mink/issues/180) Offer private clipboard history on request | desktop |
| [#181](https://github.com/starrybloom/mink/issues/181) Search files, commands and preferences together | backend · desktop |
| [#182](https://github.com/starrybloom/mink/issues/182) Find symbols across the solution | backend · desktop |
| [#183](https://github.com/starrybloom/mink/issues/183) Explore incoming and outgoing calls | backend · desktop |
| [#184](https://github.com/starrybloom/mink/issues/184) Browse base and derived types | backend · desktop |
| [#185](https://github.com/starrybloom/mink/issues/185) Filter usages by access kind | backend · desktop |
| [#186](https://github.com/starrybloom/mink/issues/186) Keep separate reference searches open | desktop |

### [Editor orientation and fast switching](https://github.com/starrybloom/mink/milestone/70)

| Issue | Area |
| --- | --- |
| [#501](https://github.com/starrybloom/mink/issues/501) Keep enclosing declarations visible while scrolling | desktop |
| [#502](https://github.com/starrybloom/mink/issues/502) Jump to sibling declarations from editor breadcrumbs | desktop |
| [#503](https://github.com/starrybloom/mink/issues/503) Switch open editors by most recent use | desktop |
| [#504](https://github.com/starrybloom/mink/issues/504) Reopen a recently closed editor at its last position | desktop |
| [#505](https://github.com/starrybloom/mink/issues/505) Preview a line and column before jumping | desktop |
| [#506](https://github.com/starrybloom/mink/issues/506) Enter and leave a distraction-free editing layout | desktop |
| [#507](https://github.com/starrybloom/mink/issues/507) Follow matching lines across two views on demand | desktop |

### [Typing, selection and completion refinement](https://github.com/starrybloom/mink/milestone/71)

| Issue | Area |
| --- | --- |
| [#508](https://github.com/starrybloom/mink/issues/508) Move and delete by visible character | desktop |
| [#509](https://github.com/starrybloom/mink/issues/509) Move and select by parts of an identifier | desktop |
| [#510](https://github.com/starrybloom/mink/issues/510) Adapt pasted blocks to the destination indentation | desktop |
| [#511](https://github.com/starrybloom/mink/issues/511) Join lines while respecting comments and indentation | backend · desktop |
| [#512](https://github.com/starrybloom/mink/issues/512) Wrap selected text in a matching pair | desktop |
| [#513](https://github.com/starrybloom/mink/issues/513) Choose how Return and Tab accept suggestions | desktop |
| [#514](https://github.com/starrybloom/mink/issues/514) Rank useful in-scope completions before speculative imports | backend |
| [#515](https://github.com/starrybloom/mink/issues/515) Keep completion out of the way of macOS text composition | desktop |

### [Large files and change review](https://github.com/starrybloom/mink/milestone/72)

| Issue | Area |
| --- | --- |
| [#516](https://github.com/starrybloom/mink/issues/516) Open very large text files in a lightweight reading mode | backend · desktop |
| [#517](https://github.com/starrybloom/mink/issues/517) Search a large file incrementally across read boundaries | backend |
| [#518](https://github.com/starrybloom/mink/issues/518) Follow appended log output without stealing the reader’s place | backend · desktop |
| [#519](https://github.com/starrybloom/mink/issues/519) Compare the working buffer with its saved version | backend · desktop |
| [#520](https://github.com/starrybloom/mink/issues/520) Compare any two open documents side by side | desktop |
| [#521](https://github.com/starrybloom/mink/issues/521) Highlight word-level differences within changed lines | backend · desktop |
| [#522](https://github.com/starrybloom/mink/issues/522) Merge non-overlapping disk changes into a dirty buffer | backend · desktop |

### [Documentation authoring and preview](https://github.com/starrybloom/mink/milestone/95)

| Issue | Area |
| --- | --- |
| [#668](https://github.com/starrybloom/mink/issues/668) Preview Markdown beside the unsaved document | backend · desktop |
| [#669](https://github.com/starrybloom/mink/issues/669) Follow the current Markdown section in both panes | desktop |
| [#670](https://github.com/starrybloom/mink/issues/670) Check local documentation links and heading anchors | backend · desktop |
| [#671](https://github.com/starrybloom/mink/issues/671) Preview documentation link updates after moving a file | backend · desktop |
| [#672](https://github.com/starrybloom/mink/issues/672) Generate documentation comments from a public declaration | backend · desktop |
| [#673](https://github.com/starrybloom/mink/issues/673) Flag documentation that no longer matches a signature | backend · desktop |

### [Keyboard macros and repeatable edits](https://github.com/starrybloom/mink/milestone/96)

| Issue | Area |
| --- | --- |
| [#674](https://github.com/starrybloom/mink/issues/674) Repeat the last eligible editing command at a new selection | desktop |
| [#675](https://github.com/starrybloom/mink/issues/675) Record a local editing macro from deliberate actions | desktop |
| [#676](https://github.com/starrybloom/mink/issues/676) Preview and replay a macro as one undoable edit | desktop |
| [#677](https://github.com/starrybloom/mink/issues/677) Replay a macro once per selected line | desktop |
| [#678](https://github.com/starrybloom/mink/issues/678) Save personal macros and assign shortcuts | desktop |

## Language services and navigation

### [Diagnostics and Error List](https://github.com/starrybloom/mink/milestone/10)

| Issue | Area |
| --- | --- |
| [#55](https://github.com/starrybloom/mink/issues/55) Collect problems from independent sources | backend |
| [#56](https://github.com/starrybloom/mink/issues/56) Filter problems and remember personal choices | desktop |
| [#57](https://github.com/starrybloom/mink/issues/57) Jump to the next or previous problem | desktop |
| [#58](https://github.com/starrybloom/mink/issues/58) Mark current problems inside the editor | desktop |
| [#59](https://github.com/starrybloom/mink/issues/59) Check project XML as it is edited | backend · desktop |

### [Language tools and plugins](https://github.com/starrybloom/mink/milestone/11)

| Issue | Area |
| --- | --- |
| [#60](https://github.com/starrybloom/mink/issues/60) Enable or disable built-in language plugins | backend · desktop |
| [#61](https://github.com/starrybloom/mink/issues/61) Select a language service for the active document | backend |
| [#62](https://github.com/starrybloom/mink/issues/62) Keep language tools aligned with unsaved edits | backend |
| [#63](https://github.com/starrybloom/mink/issues/63) Recover from a language service crash | backend · desktop |
| [#64](https://github.com/starrybloom/mink/issues/64) Display diagnostics from active language services | backend · desktop |
| [#65](https://github.com/starrybloom/mink/issues/65) Load the chosen C# project for language assistance | backend |
| [#66](https://github.com/starrybloom/mink/issues/66) Keep interactive requests responsive during analysis | backend |

### [C# completion and Quick Info](https://github.com/starrybloom/mink/milestone/12)

| Issue | Area |
| --- | --- |
| [#67](https://github.com/starrybloom/mink/issues/67) Suggest members at the caret | backend · desktop |
| [#68](https://github.com/starrybloom/mink/issues/68) Accept a completion without overwriting its receiver | backend · desktop |
| [#69](https://github.com/starrybloom/mink/issues/69) Include required imports in one completion edit | backend · desktop |
| [#70](https://github.com/starrybloom/mink/issues/70) Show overloads and the current argument | backend · desktop |
| [#71](https://github.com/starrybloom/mink/issues/71) Inspect symbol information at the pointer or caret | backend · desktop |

### [Symbol navigation and references](https://github.com/starrybloom/mink/milestone/13)

| Issue | Area |
| --- | --- |
| [#72](https://github.com/starrybloom/mink/issues/72) Go to a symbol definition | backend · desktop |
| [#73](https://github.com/starrybloom/mink/issues/73) Go back and forward through source locations | desktop |
| [#74](https://github.com/starrybloom/mink/issues/74) Find implementations of an interface member | backend · desktop |
| [#75](https://github.com/starrybloom/mink/issues/75) Navigate to the declared type of a value | backend · desktop |
| [#76](https://github.com/starrybloom/mink/issues/76) Group symbol references by document | backend · desktop |
| [#77](https://github.com/starrybloom/mink/issues/77) Peek at a definition in place | desktop |
| [#78](https://github.com/starrybloom/mink/issues/78) Show reference and implementation counts above declarations | backend · desktop |

### [Companion languages](https://github.com/starrybloom/mink/milestone/15)

| Issue | Area |
| --- | --- |
| [#84](https://github.com/starrybloom/mink/issues/84) Highlight XML and Razor documents locally | backend · desktop |
| [#85](https://github.com/starrybloom/mink/issues/85) Highlight structured configuration files | backend · desktop |
| [#86](https://github.com/starrybloom/mink/issues/86) Highlight web source and styles | backend · desktop |
| [#87](https://github.com/starrybloom/mink/issues/87) Highlight Markdown and navigate its headings | backend · desktop |
| [#88](https://github.com/starrybloom/mink/issues/88) Highlight database and schema documents | backend · desktop |
| [#89](https://github.com/starrybloom/mink/issues/89) Highlight shell, container and patch files | backend · desktop |
| [#90](https://github.com/starrybloom/mink/issues/90) Route web and configuration diagnostics to companion tools | backend |
| [#91](https://github.com/starrybloom/mink/issues/91) Offer optional spelling diagnostics | backend · desktop |

### [Semantic highlighting and typing assistance](https://github.com/starrybloom/mink/milestone/47)

| Issue | Area |
| --- | --- |
| [#356](https://github.com/starrybloom/mink/issues/356) Map semantic classifications to exact source ranges | backend |
| [#357](https://github.com/starrybloom/mink/issues/357) Customize semantic colors by symbol category | desktop |
| [#358](https://github.com/starrybloom/mink/issues/358) Keep semantic colors current while typing and switching targets | backend · desktop |
| [#359](https://github.com/starrybloom/mink/issues/359) Complete the current statement on demand | backend · desktop |
| [#360](https://github.com/starrybloom/mink/issues/360) Split a string literal without changing its value | backend · desktop |
| [#361](https://github.com/starrybloom/mink/issues/361) Configure automatic syntax corrections | desktop |
| [#362](https://github.com/starrybloom/mink/issues/362) Preview an offscreen matching delimiter | desktop |
| [#363](https://github.com/starrybloom/mink/issues/363) Generate delegating members for a selected receiver | backend · desktop |
| [#364](https://github.com/starrybloom/mink/issues/364) Generate an overload that forwards selected arguments | backend · desktop |
| [#365](https://github.com/starrybloom/mink/issues/365) Generate a string representation from chosen members | backend · desktop |

### [Embedded languages and regular expressions](https://github.com/starrybloom/mink/milestone/48)

| Issue | Area |
| --- | --- |
| [#366](https://github.com/starrybloom/mink/issues/366) Map embedded language regions inside string literals | backend |
| [#367](https://github.com/starrybloom/mink/issues/367) Show embedded language suggestions and errors at host positions | backend · desktop |
| [#368](https://github.com/starrybloom/mink/issues/368) Apply embedded edits without corrupting escaping or interpolation | backend · desktop |
| [#369](https://github.com/starrybloom/mink/issues/369) Identify the regular expression dialect and supported options | backend |
| [#370](https://github.com/starrybloom/mink/issues/370) Inspect regular expression matches and named captures | backend · desktop |
| [#371](https://github.com/starrybloom/mink/issues/371) Limit regular expression evaluation time and sample size | backend |

### [Advanced completion and template authoring](https://github.com/starrybloom/mink/milestone/49)

| Issue | Area |
| --- | --- |
| [#372](https://github.com/starrybloom/mink/issues/372) Suggest values that match the expected type | backend · desktop |
| [#373](https://github.com/starrybloom/mink/issues/373) Complete declarations and generated members | backend · desktop |
| [#374](https://github.com/starrybloom/mink/issues/374) Filter suggestions by symbol kind and broaden results on request | desktop |
| [#375](https://github.com/starrybloom/mink/issues/375) Review new dependencies required by a completion | backend · desktop |
| [#376](https://github.com/starrybloom/mink/issues/376) Validate and exchange live templates | backend · desktop |
| [#377](https://github.com/starrybloom/mink/issues/377) Fill template fields from the current editing context | backend · desktop |
| [#378](https://github.com/starrybloom/mink/issues/378) Preview related files created by one template | backend · desktop |
| [#379](https://github.com/starrybloom/mink/issues/379) Move between structural parts of a document by keyboard | backend · desktop |
| [#380](https://github.com/starrybloom/mink/issues/380) Open related files and act on outline entries | backend · desktop |
| [#381](https://github.com/starrybloom/mink/issues/381) Find task comments and unimplemented members separately | backend · desktop |

### [Semantic usage exploration](https://github.com/starrybloom/mink/milestone/52)

| Issue | Area |
| --- | --- |
| [#397](https://github.com/starrybloom/mink/issues/397) Find members that produce a selected type | backend · desktop |
| [#398](https://github.com/starrybloom/mink/issues/398) Find concrete generic substitutions and related usages | backend · desktop |
| [#399](https://github.com/starrybloom/mink/issues/399) Promote a compact usage search to a persistent results view | desktop |

### [ASP.NET and Razor assistance](https://github.com/starrybloom/mink/milestone/56)

| Issue | Area |
| --- | --- |
| [#416](https://github.com/starrybloom/mink/issues/416) Identify supported Razor and ASP.NET language operations | backend |
| [#417](https://github.com/starrybloom/mink/issues/417) Map Razor completions and diagnostics across language boundaries | backend |
| [#418](https://github.com/starrybloom/mink/issues/418) Navigate between views, controllers and handlers | backend · desktop |
| [#419](https://github.com/starrybloom/mink/issues/419) Review generated handlers and renames across markup and C# | backend · desktop |

### [XML, XAML and build language assistance](https://github.com/starrybloom/mink/milestone/57)

| Issue | Area |
| --- | --- |
| [#420](https://github.com/starrybloom/mink/issues/420) Keep XML elements balanced during structural edits | backend · desktop |
| [#421](https://github.com/starrybloom/mink/issues/421) Identify supported XAML dialects and binding semantics | backend |
| [#422](https://github.com/starrybloom/mink/issues/422) Offer XAML resource navigation and value previews | backend · desktop |
| [#423](https://github.com/starrybloom/mink/issues/423) Review XAML style and resource transformations | backend · desktop |
| [#424](https://github.com/starrybloom/mink/issues/424) Verify build symbol information for a selected framework | backend |
| [#425](https://github.com/starrybloom/mink/issues/425) Complete and navigate build properties, items and targets | backend · desktop |
| [#426](https://github.com/starrybloom/mink/issues/426) Preview build symbol renames across imported files | backend · desktop |

### [Companion language support and web testing](https://github.com/starrybloom/mink/milestone/58)

| Issue | Area |
| --- | --- |
| [#427](https://github.com/starrybloom/mink/issues/427) Measure editing support separately for each companion language | backend |
| [#428](https://github.com/starrybloom/mink/issues/428) Explain missing companion tools without interrupting editing | backend · desktop |
| [#429](https://github.com/starrybloom/mink/issues/429) Verify discovery and cancellation for a web test runner | backend |
| [#430](https://github.com/starrybloom/mink/issues/430) Integrate web test outcomes into Test Explorer | backend · desktop |

### [Provider compatibility and regression checks](https://github.com/starrybloom/mink/milestone/59)

| Issue | Area |
| --- | --- |
| [#431](https://github.com/starrybloom/mink/issues/431) Record reproducible language operation examples | backend |
| [#432](https://github.com/starrybloom/mink/issues/432) Exercise delayed, cancelled and malformed tool replies | backend |
| [#433](https://github.com/starrybloom/mink/issues/433) Verify language operations against real provider versions | backend |
| [#434](https://github.com/starrybloom/mink/issues/434) Track availability separately for each provider operation | backend |
| [#435](https://github.com/starrybloom/mink/issues/435) Document unsupported workloads and compatibility limits | backend |
| [#436](https://github.com/starrybloom/mink/issues/436) Show actionable tool requirements and verification results | backend · desktop |

## Analysis and refactoring

### [Code actions, rename and formatting](https://github.com/starrybloom/mink/milestone/14)

| Issue | Area |
| --- | --- |
| [#79](https://github.com/starrybloom/mink/issues/79) Review proposed edits across documents | desktop |
| [#80](https://github.com/starrybloom/mink/issues/80) Discover quick actions at the caret | backend · desktop |
| [#81](https://github.com/starrybloom/mink/issues/81) Preview and apply a selected quick fix | backend · desktop |
| [#82](https://github.com/starrybloom/mink/issues/82) Rename a symbol across a solution | backend · desktop |
| [#83](https://github.com/starrybloom/mink/issues/83) Format the current C# document on demand | backend · desktop |

### [EditorConfig and cleanup](https://github.com/starrybloom/mink/milestone/28)

| Issue | Area |
| --- | --- |
| [#187](https://github.com/starrybloom/mink/issues/187) Resolve EditorConfig rules per document | backend |
| [#188](https://github.com/starrybloom/mink/issues/188) Explain the effective rule for a document | backend · desktop |
| [#189](https://github.com/starrybloom/mink/issues/189) Apply indentation choices to new text | desktop |
| [#190](https://github.com/starrybloom/mink/issues/190) Review whitespace and encoding changes on save | backend · desktop |
| [#191](https://github.com/starrybloom/mink/issues/191) Resolve analyzer severity overrides | backend |
| [#192](https://github.com/starrybloom/mink/issues/192) Preview a named cleanup profile | backend · desktop |
| [#193](https://github.com/starrybloom/mink/issues/193) Remove unused imports and sort remaining groups | backend · desktop |
| [#194](https://github.com/starrybloom/mink/issues/194) Limit automatic cleanup to changed lines | backend · desktop |

### [Refactoring and code generation](https://github.com/starrybloom/mink/milestone/39)

| Issue | Area |
| --- | --- |
| [#288](https://github.com/starrybloom/mink/issues/288) Show applicable refactorings for the current selection | backend · desktop |
| [#289](https://github.com/starrybloom/mink/issues/289) Undo a reviewed change across documents | backend · desktop |
| [#290](https://github.com/starrybloom/mink/issues/290) Reorder method parameters across callers | backend · desktop |
| [#291](https://github.com/starrybloom/mink/issues/291) Extract selected statements into a method | backend · desktop |
| [#292](https://github.com/starrybloom/mink/issues/292) Introduce a local variable for a chosen expression | backend · desktop |
| [#293](https://github.com/starrybloom/mink/issues/293) Inline a local variable at eligible uses | backend · desktop |
| [#294](https://github.com/starrybloom/mink/issues/294) Move a type and update namespace references | backend · desktop |
| [#295](https://github.com/starrybloom/mink/issues/295) Check usages before removing a declaration | backend · desktop |
| [#296](https://github.com/starrybloom/mink/issues/296) Encapsulate a field behind a property | backend · desktop |
| [#297](https://github.com/starrybloom/mink/issues/297) Introduce a parameter from an expression | backend · desktop |
| [#298](https://github.com/starrybloom/mink/issues/298) Extract selected members into a new class | backend · desktop |
| [#299](https://github.com/starrybloom/mink/issues/299) Group related parameters into one object | backend · desktop |
| [#300](https://github.com/starrybloom/mink/issues/300) Convert a property to a method | backend · desktop |
| [#301](https://github.com/starrybloom/mink/issues/301) Convert a static method to an extension method | backend · desktop |
| [#302](https://github.com/starrybloom/mink/issues/302) Replace constructor calls with a factory method | backend · desktop |
| [#303](https://github.com/starrybloom/mink/issues/303) Invert a Boolean and update its uses | backend · desktop |
| [#304](https://github.com/starrybloom/mink/issues/304) Offer coordinated rename after editing a declaration | backend · desktop |
| [#305](https://github.com/starrybloom/mink/issues/305) Generate a constructor from selected members | backend · desktop |
| [#306](https://github.com/starrybloom/mink/issues/306) Generate missing interface members | backend · desktop |
| [#307](https://github.com/starrybloom/mink/issues/307) Generate selected member overrides | backend · desktop |
| [#308](https://github.com/starrybloom/mink/issues/308) Generate matching equality and hash behavior | backend · desktop |
| [#309](https://github.com/starrybloom/mink/issues/309) Expand templates with linked placeholders | desktop |
| [#310](https://github.com/starrybloom/mink/issues/310) Wrap an expression in a selected guard | backend · desktop |
| [#311](https://github.com/starrybloom/mink/issues/311) Show optional parameter and inferred type hints | backend · desktop |

### [Solution inspections and structural search](https://github.com/starrybloom/mink/milestone/40)

| Issue | Area |
| --- | --- |
| [#312](https://github.com/starrybloom/mink/issues/312) Report analysis completeness by project | backend · desktop |
| [#313](https://github.com/starrybloom/mink/issues/313) Preview one diagnostic fix across a chosen scope | backend · desktop |
| [#314](https://github.com/starrybloom/mink/issues/314) Find structural matches with constrained placeholders | backend · desktop |
| [#315](https://github.com/starrybloom/mink/issues/315) Preview structural replacements | backend · desktop |

### [Analysis status and inspection reports](https://github.com/starrybloom/mink/milestone/43)

| Issue | Area |
| --- | --- |
| [#333](https://github.com/starrybloom/mink/issues/333) Distinguish incomplete analysis from a clean document | backend · desktop |
| [#334](https://github.com/starrybloom/mink/issues/334) Show problem locations along the editor scrollbar | desktop |
| [#335](https://github.com/starrybloom/mink/issues/335) Navigate problems by severity inside folded documents | desktop |
| [#336](https://github.com/starrybloom/mink/issues/336) Verify which unused and redundant declarations can be detected | backend |
| [#337](https://github.com/starrybloom/mink/issues/337) Browse inspection results by rule and project | backend · desktop |
| [#338](https://github.com/starrybloom/mink/issues/338) Export inspection findings with their analysis scope | backend · desktop |

### [Data flow and nullability](https://github.com/starrybloom/mink/milestone/44)

| Issue | Area |
| --- | --- |
| [#339](https://github.com/starrybloom/mink/issues/339) Verify value origins and destinations across assignments | backend |
| [#340](https://github.com/starrybloom/mink/issues/340) Expand a value flow one step at a time | backend · desktop |
| [#341](https://github.com/starrybloom/mink/issues/341) Offer contextual inspection actions for the selected symbol | backend · desktop |
| [#342](https://github.com/starrybloom/mink/issues/342) Verify how nullable annotations affect diagnostics | backend |
| [#343](https://github.com/starrybloom/mink/issues/343) Check support for vendor and external annotations | backend |
| [#344](https://github.com/starrybloom/mink/issues/344) Explain the source and limits of a nullability contract | backend · desktop |

### [Missing declarations and dependency fixes](https://github.com/starrybloom/mink/milestone/45)

| Issue | Area |
| --- | --- |
| [#345](https://github.com/starrybloom/mink/issues/345) Identify which missing declarations can be created from usage | backend |
| [#346](https://github.com/starrybloom/mink/issues/346) Review the inferred signature and destination of a new declaration | backend · desktop |
| [#347](https://github.com/starrybloom/mink/issues/347) Create a declaration from usage without losing pending edits | backend · desktop |
| [#348](https://github.com/starrybloom/mink/issues/348) Find packages that provide an unresolved type | backend |
| [#349](https://github.com/starrybloom/mink/issues/349) Review the package and import changes for a missing type | backend · desktop |
| [#350](https://github.com/starrybloom/mink/issues/350) Resolve a missing type and report partial installation failures | backend · desktop |

### [C# transformation checks](https://github.com/starrybloom/mink/milestone/46)

| Issue | Area |
| --- | --- |
| [#351](https://github.com/starrybloom/mink/issues/351) Verify branch and null guard rewrites against side effects | backend |
| [#352](https://github.com/starrybloom/mink/issues/352) Check iteration behavior when converting loops and queries | backend |
| [#353](https://github.com/starrybloom/mink/issues/353) Check captured variables in declaration and delegate rewrites | backend |
| [#354](https://github.com/starrybloom/mink/issues/354) Check overload resolution when removing redundant expressions | backend |
| [#355](https://github.com/starrybloom/mink/issues/355) Browse supported transformations by scope | backend · desktop |

### [Type contracts and signature changes](https://github.com/starrybloom/mink/milestone/50)

| Issue | Area |
| --- | --- |
| [#382](https://github.com/starrybloom/mink/issues/382) Check method renames together with parameter and return type changes | backend |
| [#383](https://github.com/starrybloom/mink/issues/383) Resolve conversion conflicts for individual callers | backend · desktop |
| [#384](https://github.com/starrybloom/mink/issues/384) Apply a signature change as one reversible operation | backend · desktop |
| [#385](https://github.com/starrybloom/mink/issues/385) Convert an interface to an abstract class | backend · desktop |
| [#386](https://github.com/starrybloom/mink/issues/386) Convert an abstract class to an interface | backend · desktop |
| [#387](https://github.com/starrybloom/mink/issues/387) Generalize selected type references to a base contract | backend · desktop |
| [#388](https://github.com/starrybloom/mink/issues/388) Copy a type across its partial declarations | backend · desktop |
| [#389](https://github.com/starrybloom/mink/issues/389) Give an anonymous type a name while preserving equality | backend · desktop |
| [#390](https://github.com/starrybloom/mink/issues/390) Move a nested type out of its containing type | backend · desktop |
| [#391](https://github.com/starrybloom/mink/issues/391) Inline a field without repeating initialization | backend · desktop |
| [#392](https://github.com/starrybloom/mink/issues/392) Inline a parameter shared by all eligible callers | backend · desktop |
| [#393](https://github.com/starrybloom/mink/issues/393) Extract part of a string into a variable | backend · desktop |

### [Shared style profiles](https://github.com/starrybloom/mink/milestone/51)

| Issue | Area |
| --- | --- |
| [#394](https://github.com/starrybloom/mink/issues/394) Compare syntax preferences against actual formatting results | backend |
| [#395](https://github.com/starrybloom/mink/issues/395) Verify member ordering and scoped cleanup rules | backend |
| [#396](https://github.com/starrybloom/mink/issues/396) Share a style profile with explicit override precedence | backend · desktop |

### [Navigation and project-wide refactoring](https://github.com/starrybloom/mink/milestone/65)

| Issue | Area |
| --- | --- |
| [#472](https://github.com/starrybloom/mink/issues/472) Jump to recent edits across documents | desktop |
| [#473](https://github.com/starrybloom/mink/issues/473) Find related declarations and tests | backend · desktop |
| [#474](https://github.com/starrybloom/mink/issues/474) Grow and shrink a semantic selection | backend · desktop |
| [#475](https://github.com/starrybloom/mink/issues/475) Align namespaces with selected project folders | backend · desktop |
| [#476](https://github.com/starrybloom/mink/issues/476) Move declarations into matching files | backend · desktop |
| [#477](https://github.com/starrybloom/mink/issues/477) Review potentially unused project references | backend · desktop |

### [EditorConfig authoring and consistency](https://github.com/starrybloom/mink/milestone/66)

| Issue | Area |
| --- | --- |
| [#478](https://github.com/starrybloom/mink/issues/478) Verify formatter behavior against effective team rules | backend |
| [#479](https://github.com/starrybloom/mink/issues/479) Apply naming rules to generated identifiers | backend |
| [#480](https://github.com/starrybloom/mink/issues/480) Suggest supported EditorConfig keys and values | backend · desktop |
| [#481](https://github.com/starrybloom/mink/issues/481) Export selected style settings without replacing local rules | backend · desktop |
| [#482](https://github.com/starrybloom/mink/issues/482) Show indentation guides for nested blocks | desktop |
| [#483](https://github.com/starrybloom/mink/issues/483) Insert and remove matching delimiters together | desktop |
| [#484](https://github.com/starrybloom/mink/issues/484) Format supported companion documents on request | backend · desktop |

### [Analyzers and source generators](https://github.com/starrybloom/mink/milestone/102)

| Issue | Area |
| --- | --- |
| [#707](https://github.com/starrybloom/mink/issues/707) Identify the analyzers and generators active for a target | backend · desktop |
| [#708](https://github.com/starrybloom/mink/issues/708) Explain a diagnostic rule beside its finding | backend · desktop |
| [#709](https://github.com/starrybloom/mink/issues/709) Review the scope of a diagnostic suppression | backend · desktop |
| [#710](https://github.com/starrybloom/mink/issues/710) Navigate from generated code to its contributing inputs | backend · desktop |
| [#711](https://github.com/starrybloom/mink/issues/711) Compare generated output across two builds | backend · desktop |
| [#712](https://github.com/starrybloom/mink/issues/712) Break down build time by analyzer and generator | backend · desktop |

## Projects and builds

### [.NET build and run](https://github.com/starrybloom/mink/milestone/16)

| Issue | Area |
| --- | --- |
| [#92](https://github.com/starrybloom/mink/issues/92) Choose a project, configuration and framework | backend · desktop |
| [#93](https://github.com/starrybloom/mink/issues/93) Stream output separately for each operation | backend · desktop |
| [#94](https://github.com/starrybloom/mink/issues/94) Resolve unsaved changes before running disk-based tools | backend · desktop |
| [#95](https://github.com/starrybloom/mink/issues/95) Restore dependencies explicitly | backend · desktop |
| [#96](https://github.com/starrybloom/mink/issues/96) Build the selected project or solution | backend · desktop |
| [#97](https://github.com/starrybloom/mink/issues/97) Turn build messages into navigable problems | backend · desktop |
| [#98](https://github.com/starrybloom/mink/issues/98) Select a project launch profile | backend · desktop |
| [#99](https://github.com/starrybloom/mink/issues/99) Run and stop a .NET application | backend · desktop |

### [NuGet package management](https://github.com/starrybloom/mink/milestone/17)

| Issue | Area |
| --- | --- |
| [#100](https://github.com/starrybloom/mink/issues/100) List configured package sources offline | backend · desktop |
| [#101](https://github.com/starrybloom/mink/issues/101) Inspect direct package references | backend · desktop |
| [#102](https://github.com/starrybloom/mink/issues/102) Search one selected package source | backend · desktop |
| [#103](https://github.com/starrybloom/mink/issues/103) Install a selected package version | backend · desktop |
| [#104](https://github.com/starrybloom/mink/issues/104) Check for available package updates | backend · desktop |
| [#105](https://github.com/starrybloom/mink/issues/105) Update one package reference | backend · desktop |
| [#106](https://github.com/starrybloom/mink/issues/106) Remove a direct dependency with confirmation | backend · desktop |

### [Project creation and build investigation](https://github.com/starrybloom/mink/milestone/29)

| Issue | Area |
| --- | --- |
| [#195](https://github.com/starrybloom/mink/issues/195) Explain SDK and workload selection | backend · desktop |
| [#196](https://github.com/starrybloom/mink/issues/196) Browse installed project templates | backend · desktop |
| [#197](https://github.com/starrybloom/mink/issues/197) Create a project from a reviewed template | backend · desktop |
| [#198](https://github.com/starrybloom/mink/issues/198) Create a project item from a template | backend · desktop |
| [#199](https://github.com/starrybloom/mink/issues/199) Add or remove solution projects | backend · desktop |
| [#200](https://github.com/starrybloom/mink/issues/200) Add a project reference with cycle detection | backend · desktop |
| [#201](https://github.com/starrybloom/mink/issues/201) Open a filtered subset of a solution | backend · desktop |
| [#202](https://github.com/starrybloom/mink/issues/202) Inspect evaluated project properties | backend · desktop |
| [#203](https://github.com/starrybloom/mink/issues/203) Map solution configurations to project targets | backend |
| [#204](https://github.com/starrybloom/mink/issues/204) Clean and rebuild the selected target | backend · desktop |
| [#205](https://github.com/starrybloom/mink/issues/205) Explain skipped and repeated build steps | backend · desktop |
| [#206](https://github.com/starrybloom/mink/issues/206) Trace transitive package conflicts | backend · desktop |
| [#207](https://github.com/starrybloom/mink/issues/207) Publish to a reviewed local folder | backend · desktop |

### [Project architecture and external sources](https://github.com/starrybloom/mink/milestone/35)

| Issue | Area |
| --- | --- |
| [#260](https://github.com/starrybloom/mink/issues/260) Explore project dependencies by framework | backend · desktop |
| [#261](https://github.com/starrybloom/mink/issues/261) Check forbidden dependencies between layers | backend · desktop |
| [#262](https://github.com/starrybloom/mink/issues/262) Export dependency findings for automation | backend |
| [#263](https://github.com/starrybloom/mink/issues/263) Browse assembly metadata without loading application code | backend · desktop |
| [#264](https://github.com/starrybloom/mink/issues/264) Compare the public surface of two assemblies | backend · desktop |
| [#265](https://github.com/starrybloom/mink/issues/265) Open a reconstructed external declaration read-only | backend · desktop |
| [#266](https://github.com/starrybloom/mink/issues/266) Resolve verified external source on request | backend · desktop |
| [#267](https://github.com/starrybloom/mink/issues/267) Browse generated documents by producing tool | backend · desktop |
| [#268](https://github.com/starrybloom/mink/issues/268) Explain why a debugger frame cannot find source | backend · desktop |

### [Workload discovery and connected devices](https://github.com/starrybloom/mink/milestone/60)

| Issue | Area |
| --- | --- |
| [#437](https://github.com/starrybloom/mink/issues/437) Explain workload readiness by operation | backend · desktop |
| [#438](https://github.com/starrybloom/mink/issues/438) Inspect a supported desktop control hierarchy | backend · desktop |
| [#439](https://github.com/starrybloom/mink/issues/439) Preview one visual property change | backend · desktop |
| [#440](https://github.com/starrybloom/mink/issues/440) Refresh supported XAML changes live | backend · desktop |
| [#441](https://github.com/starrybloom/mink/issues/441) Choose a connected device or simulator | backend · desktop |
| [#442](https://github.com/starrybloom/mink/issues/442) Deploy a selected build to a simulator | backend · desktop |
| [#443](https://github.com/starrybloom/mink/issues/443) Recognize projects generated by an external engine | backend |

### [Container and remote development](https://github.com/starrybloom/mink/milestone/61)

| Issue | Area |
| --- | --- |
| [#444](https://github.com/starrybloom/mink/issues/444) Verify Dockerfile language support offline | backend |
| [#445](https://github.com/starrybloom/mink/issues/445) Distinguish Compose projects from ordinary YAML | backend |
| [#446](https://github.com/starrybloom/mink/issues/446) Launch a selected container profile | backend · desktop |
| [#447](https://github.com/starrybloom/mink/issues/447) Start a debug session on a configured remote target | backend · desktop |
| [#448](https://github.com/starrybloom/mink/issues/448) Launch a named set of startup projects | backend · desktop |
| [#449](https://github.com/starrybloom/mink/issues/449) Wait for service readiness before debugging dependents | backend |

### [NuGet dependency governance](https://github.com/starrybloom/mink/milestone/85)

| Issue | Area |
| --- | --- |
| [#606](https://github.com/starrybloom/mink/issues/606) Locate the version owner for a centrally managed package | backend · desktop |
| [#607](https://github.com/starrybloom/mink/issues/607) Preview a shared package upgrade across consuming projects | backend · desktop |
| [#608](https://github.com/starrybloom/mink/issues/608) Check whether a restore matches the committed dependency lock | backend · desktop |
| [#609](https://github.com/starrybloom/mink/issues/609) Explain which feeds are eligible for a package | backend · desktop |
| [#610](https://github.com/starrybloom/mink/issues/610) Inventory licenses for resolved packages | backend · desktop |
| [#611](https://github.com/starrybloom/mink/issues/611) Compare dependency graphs before and after a restore | backend · desktop |
| [#612](https://github.com/starrybloom/mink/issues/612) Create and inspect a local NuGet package | backend · desktop |

### [Build coordination and reproducibility](https://github.com/starrybloom/mink/milestone/86)

| Issue | Area |
| --- | --- |
| [#613](https://github.com/starrybloom/mink/issues/613) Queue builds that would write to the same outputs | backend |
| [#614](https://github.com/starrybloom/mink/issues/614) Capture the effective environment of a build | backend · desktop |
| [#615](https://github.com/starrybloom/mink/issues/615) Compare two builds to explain a regression | backend · desktop |
| [#616](https://github.com/starrybloom/mink/issues/616) Show the dependency chain that determined build duration | backend · desktop |
| [#617](https://github.com/starrybloom/mink/issues/617) Open artifacts produced by a particular build | backend · desktop |
| [#618](https://github.com/starrybloom/mink/issues/618) Run a previously built application without rebuilding | backend · desktop |

### [.NET target framework upgrades](https://github.com/starrybloom/mink/milestone/101)

| Issue | Area |
| --- | --- |
| [#702](https://github.com/starrybloom/mink/issues/702) Inventory target frameworks across a solution | backend |
| [#703](https://github.com/starrybloom/mink/issues/703) Check project and package compatibility for a proposed target | backend |
| [#704](https://github.com/starrybloom/mink/issues/704) Order a framework upgrade by project dependency | backend |
| [#705](https://github.com/starrybloom/mink/issues/705) Preview adding or replacing a target framework | backend · desktop |
| [#706](https://github.com/starrybloom/mink/issues/706) Compare build and test outcomes before and after retargeting | backend · desktop |

## Testing

### [Test Explorer and inline test runs](https://github.com/starrybloom/mink/milestone/18)

| Issue | Area |
| --- | --- |
| [#107](https://github.com/starrybloom/mink/issues/107) Discover tests for a selected target | backend |
| [#108](https://github.com/starrybloom/mink/issues/108) Group and filter the test list | desktop |
| [#109](https://github.com/starrybloom/mink/issues/109) Control automatic test discovery | backend · desktop |
| [#110](https://github.com/starrybloom/mink/issues/110) Run exactly one selected test | backend · desktop |
| [#111](https://github.com/starrybloom/mink/issues/111) Run a class or project test group | backend · desktop |
| [#112](https://github.com/starrybloom/mink/issues/112) Show live outcomes and failure details | backend · desktop |
| [#113](https://github.com/starrybloom/mink/issues/113) Rerun failed tests only | backend · desktop |
| [#114](https://github.com/starrybloom/mink/issues/114) Open a test at its declaration | desktop |
| [#115](https://github.com/starrybloom/mink/issues/115) Run a test above its declaration | backend · desktop |

### [Test sessions and coverage](https://github.com/starrybloom/mink/milestone/31)

| Issue | Area |
| --- | --- |
| [#221](https://github.com/starrybloom/mink/issues/221) Save named test selections and filters | desktop |
| [#222](https://github.com/starrybloom/mink/issues/222) Compare outcomes from two test runs | backend · desktop |
| [#223](https://github.com/starrybloom/mink/issues/223) Debug a single test from Test Explorer | backend · desktop |
| [#224](https://github.com/starrybloom/mink/issues/224) Collect coverage for a selected test run | backend · desktop |
| [#225](https://github.com/starrybloom/mink/issues/225) Display coverage beside source lines | desktop |
| [#226](https://github.com/starrybloom/mink/issues/226) Identify tests that exercised a changed line | backend · desktop |
| [#227](https://github.com/starrybloom/mink/issues/227) Schedule opt-in test reruns after saving | backend · desktop |
| [#228](https://github.com/starrybloom/mink/issues/228) Compare coverage against a chosen baseline | backend · desktop |

### [Test diagnostics and paused editor tools](https://github.com/starrybloom/mink/milestone/54)

| Issue | Area |
| --- | --- |
| [#406](https://github.com/starrybloom/mink/issues/406) Run two independent test selections concurrently | backend · desktop |
| [#407](https://github.com/starrybloom/mink/issues/407) Profile only the selected test cases | backend · desktop |
| [#408](https://github.com/starrybloom/mink/issues/408) Verify memory assertions for supported test runtimes | backend |
| [#409](https://github.com/starrybloom/mink/issues/409) Show captured values beside paused source lines | desktop |
| [#410](https://github.com/starrybloom/mink/issues/410) Search the loaded contents of a debugger tooltip | desktop |
| [#411](https://github.com/starrybloom/mink/issues/411) Create breakpoints from selected search results | backend · desktop |

### [Test investigation and repeatability](https://github.com/starrybloom/mink/milestone/87)

| Issue | Area |
| --- | --- |
| [#619](https://github.com/starrybloom/mink/issues/619) Run one row of a parameterized test | backend · desktop |
| [#620](https://github.com/starrybloom/mink/issues/620) Filter test selections by traits and categories | desktop |
| [#621](https://github.com/starrybloom/mink/issues/621) Repeat one test with a bounded attempt count | backend · desktop |
| [#622](https://github.com/starrybloom/mink/issues/622) Summarize intermittent results for the same test and target | backend · desktop |
| [#623](https://github.com/starrybloom/mink/issues/623) Inspect captured output for an individual test case | desktop |
| [#624](https://github.com/starrybloom/mink/issues/624) Compare expected and actual failure values | desktop |
| [#625](https://github.com/starrybloom/mink/issues/625) Open a saved test report without executing tests | backend · desktop |
| [#626](https://github.com/starrybloom/mink/issues/626) Stop a stalled test run at a chosen deadline | backend · desktop |

## Debugging and profiling

### [.NET debugging and breakpoints](https://github.com/starrybloom/mink/milestone/19)

| Issue | Area |
| --- | --- |
| [#116](https://github.com/starrybloom/mink/issues/116) Start, restart and end a debugging session | backend · desktop |
| [#117](https://github.com/starrybloom/mink/issues/117) Attach to a running .NET process | backend · desktop |
| [#118](https://github.com/starrybloom/mink/issues/118) Toggle a source breakpoint in the gutter | backend · desktop |
| [#119](https://github.com/starrybloom/mink/issues/119) Configure conditional and hit-count breakpoints inline | backend · desktop |
| [#120](https://github.com/starrybloom/mink/issues/120) Break when a named function is entered | backend · desktop |
| [#121](https://github.com/starrybloom/mink/issues/121) Configure exception break rules in Exception Settings | backend · desktop |
| [#122](https://github.com/starrybloom/mink/issues/122) Pause, continue and step through execution | backend · desktop |
| [#123](https://github.com/starrybloom/mink/issues/123) Inspect threads and navigate the Call Stack | backend · desktop |
| [#124](https://github.com/starrybloom/mink/issues/124) Inspect variables in the Autos and Locals windows | backend · desktop |
| [#125](https://github.com/starrybloom/mink/issues/125) Monitor expressions in the Watch and QuickWatch windows | backend · desktop |
| [#126](https://github.com/starrybloom/mink/issues/126) Keep simultaneous debugging sessions separate | backend · desktop |
| [#142](https://github.com/starrybloom/mink/issues/142) Analyze exceptions and paused frames with AI debugging assistance | desktop |
| [#242](https://github.com/starrybloom/mink/issues/242) Pin DataTips beside source across stops | backend · desktop |
| [#248](https://github.com/starrybloom/mink/issues/248) Browse debugger stops and events in the Diagnostic Tools Events timeline | backend · desktop |
| [#250](https://github.com/starrybloom/mink/issues/250) Monitor live CPU and memory in the Diagnostic Tools window | backend · desktop |
| [#251](https://github.com/starrybloom/mink/issues/251) Inspect sampled CPU hot paths in the CPU Usage tool | backend · desktop |
| [#252](https://github.com/starrybloom/mink/issues/252) Capture and compare managed memory snapshots in the Memory Usage tool | backend · desktop |
| [#253](https://github.com/starrybloom/mink/issues/253) Display PerfTips elapsed time between debugger stops | backend · desktop |
| [#259](https://github.com/starrybloom/mink/issues/259) Live code editing with Hot Reload (Apply Code Changes) | backend · desktop |
| [#490](https://github.com/starrybloom/mink/issues/490) Navigate historical stop snapshots with Step Backward and Step Forward | backend · desktop |
| [#542](https://github.com/starrybloom/mink/issues/542) Send standard input to a running debug target | backend · desktop |
| [#819](https://github.com/starrybloom/mink/issues/819) Inspect thrown exceptions with the inline Exception Helper | backend · desktop |
| [#821](https://github.com/starrybloom/mink/issues/821) Manage source and function breakpoints in the Breakpoints window | backend · desktop |
| [#822](https://github.com/starrybloom/mink/issues/822) Navigate directly to a line with Run to Click and Run to Cursor | backend · desktop |
| [#823](https://github.com/starrybloom/mink/issues/823) Inspect paused variables with editor DataTips | backend · desktop |
| [#824](https://github.com/starrybloom/mink/issues/824) View debug output and evaluate expressions in the Debug Console and Immediate window | backend · desktop |
| [#825](https://github.com/starrybloom/mink/issues/825) Launch browser and validate HTTPS dev-cert for ASP.NET Core F5 debugging | backend · desktop |
| [#826](https://github.com/starrybloom/mink/issues/826) Support Visual Studio format specifiers and Make Object ID in Watch, Locals, and Immediate | backend · desktop |

### [Debugger execution controls](https://github.com/starrybloom/mink/milestone/32)

| Issue | Area |
| --- | --- |
| [#229](https://github.com/starrybloom/mink/issues/229) Check launch prerequisites before debugging | backend · desktop |
| [#230](https://github.com/starrybloom/mink/issues/230) Offer a fresh launch when restart fails | backend · desktop |
| [#231](https://github.com/starrybloom/mink/issues/231) Find and reattach to recent debug targets | backend · desktop |
| [#233](https://github.com/starrybloom/mink/issues/233) Choose which call to step into | backend · desktop |
| [#234](https://github.com/starrybloom/mink/issues/234) Review a proposed next statement | backend · desktop |
| [#235](https://github.com/starrybloom/mink/issues/235) Organize breakpoints into named groups | desktop |
| [#236](https://github.com/starrybloom/mink/issues/236) Stop a function breakpoint on a chosen hit count | backend · desktop |
| [#237](https://github.com/starrybloom/mink/issues/237) Log a tracepoint without pausing | backend · desktop |
| [#238](https://github.com/starrybloom/mink/issues/238) Pause when a selected value changes | backend · desktop |
| [#239](https://github.com/starrybloom/mink/issues/239) Activate a breakpoint after another stop | backend · desktop |
| [#240](https://github.com/starrybloom/mink/issues/240) Preview breakpoint presets before import | backend · desktop |

### [Debugger values and evidence](https://github.com/starrybloom/mink/milestone/33)

| Issue | Area |
| --- | --- |
| [#241](https://github.com/starrybloom/mink/issues/241) Control implicit debugger evaluation | backend · desktop |
| [#244](https://github.com/starrybloom/mink/issues/244) Page through large collections and structured values | backend · desktop |
| [#245](https://github.com/starrybloom/mink/issues/245) Compare captured values across stops | backend · desktop |
| [#246](https://github.com/starrybloom/mink/issues/246) Confirm debugger value changes | backend · desktop |
| [#249](https://github.com/starrybloom/mink/issues/249) Export selected debugger evidence | backend · desktop |

### [Runtime profiling and crash investigation](https://github.com/starrybloom/mink/milestone/34)

| Issue | Area |
| --- | --- |
| [#254](https://github.com/starrybloom/mink/issues/254) Compare profiled build configurations | backend · desktop |
| [#255](https://github.com/starrybloom/mink/issues/255) Open a crash dump for read-only inspection | backend · desktop |
| [#256](https://github.com/starrybloom/mink/issues/256) Inspect logical async call chains | backend · desktop |
| [#257](https://github.com/starrybloom/mink/issues/257) Inspect reported lock contention | backend · desktop |
| [#258](https://github.com/starrybloom/mink/issues/258) Correlate debugger stops with service traces | backend · desktop |

### [Compiled instructions and stack traces](https://github.com/starrybloom/mink/milestone/53)

| Issue | Area |
| --- | --- |
| [#400](https://github.com/starrybloom/mink/issues/400) Inspect intermediate language instructions for a selected method | backend · desktop |
| [#401](https://github.com/starrybloom/mink/issues/401) Map compiled instructions to verified source locations | backend |
| [#402](https://github.com/starrybloom/mink/issues/402) Browse modules loaded by a selected process | backend · desktop |
| [#403](https://github.com/starrybloom/mink/issues/403) Import a stack trace while preserving unrecognized lines | backend |
| [#404](https://github.com/starrybloom/mink/issues/404) Resolve imported stack frames against a chosen build | backend |
| [#405](https://github.com/starrybloom/mink/issues/405) Navigate imported frames and return to the original trace | desktop |

### [Advanced debugger sessions and visualizers](https://github.com/starrybloom/mink/milestone/67)

| Issue | Area |
| --- | --- |
| [#485](https://github.com/starrybloom/mink/issues/485) Show each debug session's launch profile | backend · desktop |
| [#486](https://github.com/starrybloom/mink/issues/486) Skip external frames when supported | backend · desktop |
| [#487](https://github.com/starrybloom/mink/issues/487) Reorder watches and choose display formats | desktop |
| [#488](https://github.com/starrybloom/mink/issues/488) Review custom debugger visualizers before use | backend · desktop |
| [#489](https://github.com/starrybloom/mink/issues/489) Suspend and resume a selected thread when supported | backend · desktop |
| [#491](https://github.com/starrybloom/mink/issues/491) Inspect a bounded region of paused process memory | backend · desktop |

### [Breakpoint precision and fast iteration](https://github.com/starrybloom/mink/milestone/73)

| Issue | Area |
| --- | --- |
| [#523](https://github.com/starrybloom/mink/issues/523) Keep breakpoints attached to the intended statement during edits | backend · desktop |
| [#524](https://github.com/starrybloom/mink/issues/524) Explain why a breakpoint has not bound | backend · desktop |
| [#525](https://github.com/starrybloom/mink/issues/525) Remove a one-shot breakpoint after its first confirmed hit | backend |
| [#526](https://github.com/starrybloom/mink/issues/526) Temporarily mute breakpoints in one debug session | backend · desktop |
| [#527](https://github.com/starrybloom/mink/issues/527) Show a hit history for each breakpoint | backend · desktop |
| [#528](https://github.com/starrybloom/mink/issues/528) Show the return value of the call just stepped out of | backend · desktop |
| [#529](https://github.com/starrybloom/mink/issues/529) Restart a selected stack frame when supported | backend · desktop |

### [Failure investigation and repeatable debugging](https://github.com/starrybloom/mink/milestone/74)

| Issue | Area |
| --- | --- |
| [#530](https://github.com/starrybloom/mink/issues/530) Open a failing test at the first relevant project frame | desktop |
| [#531](https://github.com/starrybloom/mink/issues/531) Rerun a failing test to a reviewed temporary stop | backend · desktop |
| [#532](https://github.com/starrybloom/mink/issues/532) Bookmark the evidence from one debugger stop | backend · desktop |
| [#533](https://github.com/starrybloom/mink/issues/533) Compare the same stop across two debug runs | backend · desktop |
| [#534](https://github.com/starrybloom/mink/issues/534) Show the output leading up to a selected stop | backend · desktop |
| [#535](https://github.com/starrybloom/mink/issues/535) Navigate from a wrapped exception to its original throw site | backend · desktop |
| [#536](https://github.com/starrybloom/mink/issues/536) Group paused threads by shared call stacks | backend · desktop |

### [Interactive debugger inspection](https://github.com/starrybloom/mink/milestone/75)

| Issue | Area |
| --- | --- |
| [#537](https://github.com/starrybloom/mink/issues/537) Add a watch from a multi-line selection without duplicates | backend · desktop |
| [#538](https://github.com/starrybloom/mink/issues/538) Keep watch lists separate by launch target | desktop |
| [#539](https://github.com/starrybloom/mink/issues/539) Inspect a collection of records as a searchable table | backend · desktop |
| [#540](https://github.com/starrybloom/mink/issues/540) Explore a captured JSON value as a tree | desktop |
| [#541](https://github.com/starrybloom/mink/issues/541) Recall prior debugger expressions without executing them | desktop |

## Git and GitHub

### [Git changes and diff review](https://github.com/starrybloom/mink/milestone/20)

| Issue | Area |
| --- | --- |
| [#127](https://github.com/starrybloom/mink/issues/127) Show the active Git repository and branch | backend · desktop |
| [#128](https://github.com/starrybloom/mink/issues/128) List staged and unstaged Git changes | backend · desktop |
| [#129](https://github.com/starrybloom/mink/issues/129) Inspect a staged or working tree diff | backend · desktop |
| [#130](https://github.com/starrybloom/mink/issues/130) Jump from a diff to current source | desktop |

### [Git commits, history and collaboration](https://github.com/starrybloom/mink/milestone/30)

| Issue | Area |
| --- | --- |
| [#208](https://github.com/starrybloom/mink/issues/208) Stage or unstage a selected file | backend · desktop |
| [#209](https://github.com/starrybloom/mink/issues/209) Stage one selected diff hunk | backend · desktop |
| [#210](https://github.com/starrybloom/mink/issues/210) Commit the reviewed staged changes | backend · desktop |
| [#211](https://github.com/starrybloom/mink/issues/211) Amend the last local commit after confirmation | backend · desktop |
| [#212](https://github.com/starrybloom/mink/issues/212) Create and switch local branches | backend · desktop |
| [#213](https://github.com/starrybloom/mink/issues/213) Browse commit history by branch or file | backend · desktop |
| [#214](https://github.com/starrybloom/mink/issues/214) Inspect the last commit for a source line | backend · desktop |
| [#215](https://github.com/starrybloom/mink/issues/215) Resolve text conflicts in a three-way view | backend · desktop |
| [#216](https://github.com/starrybloom/mink/issues/216) Fetch changes from a chosen remote | backend · desktop |
| [#217](https://github.com/starrybloom/mink/issues/217) Review and pull incoming commits | backend · desktop |
| [#218](https://github.com/starrybloom/mink/issues/218) Confirm and push outgoing commits | backend · desktop |
| [#219](https://github.com/starrybloom/mink/issues/219) Save and reapply a named stash | backend · desktop |
| [#220](https://github.com/starrybloom/mink/issues/220) Switch between linked working trees | backend · desktop |

### [Git repository setup and recovery](https://github.com/starrybloom/mink/milestone/88)

| Issue | Area |
| --- | --- |
| [#627](https://github.com/starrybloom/mink/issues/627) Clone a repository into a reviewed local destination | backend · desktop |
| [#628](https://github.com/starrybloom/mink/issues/628) Inspect and edit Git remotes for the selected repository | backend · desktop |
| [#629](https://github.com/starrybloom/mink/issues/629) Choose the upstream for a local branch | backend · desktop |
| [#630](https://github.com/starrybloom/mink/issues/630) Inspect incoming and outgoing commits around a common ancestor | backend · desktop |
| [#631](https://github.com/starrybloom/mink/issues/631) Discard one reviewed working-tree hunk with recovery | backend · desktop |
| [#632](https://github.com/starrybloom/mink/issues/632) Restore one file from a historical revision into the editor | backend · desktop |
| [#633](https://github.com/starrybloom/mink/issues/633) Apply a selected commit to the current branch | backend · desktop |
| [#634](https://github.com/starrybloom/mink/issues/634) Recover a lost branch tip from recent local Git movements | backend · desktop |

### [Pull request review in the workbench](https://github.com/starrybloom/mink/milestone/89)

| Issue | Area |
| --- | --- |
| [#635](https://github.com/starrybloom/mink/issues/635) Connect a GitHub account to a selected repository | backend · desktop |
| [#636](https://github.com/starrybloom/mink/issues/636) Browse open pull requests for the active repository | backend · desktop |
| [#637](https://github.com/starrybloom/mink/issues/637) Review a pull request without checking out its branch | backend · desktop |
| [#638](https://github.com/starrybloom/mink/issues/638) Remember reviewed files across pull request updates | backend · desktop |
| [#639](https://github.com/starrybloom/mink/issues/639) Draft inline review comments against exact changed lines | backend · desktop |
| [#640](https://github.com/starrybloom/mink/issues/640) Review and submit a batch of pull request comments | backend · desktop |
| [#641](https://github.com/starrybloom/mink/issues/641) Navigate open and outdated review conversations | backend · desktop |

### [Continuous integration feedback](https://github.com/starrybloom/mink/milestone/90)

| Issue | Area |
| --- | --- |
| [#642](https://github.com/starrybloom/mink/issues/642) Show check results for an exact commit | backend · desktop |
| [#643](https://github.com/starrybloom/mink/issues/643) Read a failed automation job at the first failing step | backend · desktop |
| [#644](https://github.com/starrybloom/mink/issues/644) Navigate CI annotations against the matching source revision | backend · desktop |
| [#645](https://github.com/starrybloom/mink/issues/645) Inspect a CI test report beside a local run | backend · desktop |
| [#646](https://github.com/starrybloom/mink/issues/646) Request a rerun of selected failed checks | backend · desktop |

### [Git history editing and branch integration](https://github.com/starrybloom/mink/milestone/105)

| Issue | Area |
| --- | --- |
| [#723](https://github.com/starrybloom/mink/issues/723) Compare two local branches without switching checkouts | backend · desktop |
| [#724](https://github.com/starrybloom/mink/issues/724) Merge a reviewed local branch into the active branch | backend · desktop |
| [#725](https://github.com/starrybloom/mink/issues/725) Preview a local branch rebase before rewriting history | backend · desktop |
| [#726](https://github.com/starrybloom/mink/issues/726) Continue or abort a local rebase across conflicts | backend · desktop |
| [#727](https://github.com/starrybloom/mink/issues/727) Combine selected local commits with a reviewed message | backend · desktop |
| [#728](https://github.com/starrybloom/mink/issues/728) Revert a selected commit without rewriting branch history | backend · desktop |
| [#729](https://github.com/starrybloom/mink/issues/729) Find a regression with a guided manual Git bisect | backend · desktop |
| [#730](https://github.com/starrybloom/mink/issues/730) Use a selected test as a bisect check | backend · desktop |

### [GitHub issues and branch handoff](https://github.com/starrybloom/mink/milestone/106)

| Issue | Area |
| --- | --- |
| [#731](https://github.com/starrybloom/mink/issues/731) Browse repository issues from the workbench | backend · desktop |
| [#732](https://github.com/starrybloom/mink/issues/732) Follow issue blockers and identify ready work | backend · desktop |
| [#733](https://github.com/starrybloom/mink/issues/733) Start a local branch from a selected issue | backend · desktop |
| [#734](https://github.com/starrybloom/mink/issues/734) Prepare an agent brief from a live GitHub issue | backend · desktop |
| [#735](https://github.com/starrybloom/mink/issues/735) Prepare a draft pull request from local branch changes | backend · desktop |
| [#736](https://github.com/starrybloom/mink/issues/736) Publish a reviewed draft pull request | backend · desktop |
| [#737](https://github.com/starrybloom/mink/issues/737) Review only the changes since the last pull request visit | backend · desktop |

### [Continuous integration and release investigation](https://github.com/starrybloom/mink/milestone/107)

| Issue | Area |
| --- | --- |
| [#738](https://github.com/starrybloom/mink/issues/738) Browse workflow runs by branch and event | backend · desktop |
| [#739](https://github.com/starrybloom/mink/issues/739) Explain job dependencies and skipped checks in a workflow run | backend · desktop |
| [#740](https://github.com/starrybloom/mink/issues/740) Download one selected workflow artifact with provenance | backend · desktop |
| [#741](https://github.com/starrybloom/mink/issues/741) Compare a failing CI environment with a local build | backend · desktop |
| [#742](https://github.com/starrybloom/mink/issues/742) Prepare release notes from a selected revision range | backend · desktop |

## AI agents

### [Optional AI agents and chat](https://github.com/starrybloom/mink/milestone/21)

| Issue | Area |
| --- | --- |
| [#131](https://github.com/starrybloom/mink/issues/131) Show installed chat agents without starting them | backend · desktop |
| [#132](https://github.com/starrybloom/mink/issues/132) Check a selected agent and choose a model | backend · desktop |
| [#133](https://github.com/starrybloom/mink/issues/133) Send a question and stop a streaming reply | backend · desktop |
| [#134](https://github.com/starrybloom/mink/issues/134) Preview a question about selected text | desktop |
| [#135](https://github.com/starrybloom/mink/issues/135) Attach individual matches from open documents | desktop |
| [#136](https://github.com/starrybloom/mink/issues/136) Make saved conversations opt-in | backend · desktop |
| [#137](https://github.com/starrybloom/mink/issues/137) Review proposed assistant edits before applying | backend · desktop |
| [#138](https://github.com/starrybloom/mink/issues/138) Ask before an agent runs a workspace operation | backend · desktop |
| [#139](https://github.com/starrybloom/mink/issues/139) Disable AI for the entire application | backend · desktop |

### [AI assistance for development tasks](https://github.com/starrybloom/mink/milestone/22)

| Issue | Area |
| --- | --- |
| [#140](https://github.com/starrybloom/mink/issues/140) Prepare a question about a build error | desktop |
| [#141](https://github.com/starrybloom/mink/issues/141) Ask about a single Git change | desktop |
| [#143](https://github.com/starrybloom/mink/issues/143) Limit an assistant edit to one selection | backend · desktop |
| [#144](https://github.com/starrybloom/mink/issues/144) Propose a C# test in an existing test document | backend · desktop |
| [#145](https://github.com/starrybloom/mink/issues/145) Offer local line suggestions on demand | backend · desktop |
| [#146](https://github.com/starrybloom/mink/issues/146) Bound a suggested repair to one file and a test budget | backend · desktop |

### [Agent permissions and context control](https://github.com/starrybloom/mink/milestone/42)

| Issue | Area |
| --- | --- |
| [#324](https://github.com/starrybloom/mink/issues/324) Exclude private documents from agent context | backend · desktop |
| [#325](https://github.com/starrybloom/mink/issues/325) Index only selected workspace content for questions | backend |
| [#326](https://github.com/starrybloom/mink/issues/326) Limit agent usage and handle rate limits | backend · desktop |
| [#327](https://github.com/starrybloom/mink/issues/327) Keep a reviewable agent action journal | backend · desktop |
| [#328](https://github.com/starrybloom/mink/issues/328) Review an agent change set against a checkpoint | backend · desktop |
| [#329](https://github.com/starrybloom/mink/issues/329) Track and stop a bounded agent task | backend · desktop |
| [#330](https://github.com/starrybloom/mink/issues/330) Connect an approved local MCP server | backend · desktop |
| [#331](https://github.com/starrybloom/mink/issues/331) Offer opt-in inline model completions | backend · desktop |
| [#332](https://github.com/starrybloom/mink/issues/332) Compare local and hosted model availability | backend · desktop |

### [Agent planning and context review](https://github.com/starrybloom/mink/milestone/76)

| Issue | Area |
| --- | --- |
| [#543](https://github.com/starrybloom/mink/issues/543) Ask an agent for a plan without granting execution | backend · desktop |
| [#544](https://github.com/starrybloom/mink/issues/544) Edit and approve individual steps of an agent plan | backend · desktop |
| [#545](https://github.com/starrybloom/mink/issues/545) Start an agent task from a selected issue brief | backend · desktop |
| [#546](https://github.com/starrybloom/mink/issues/546) Preview applicable workspace guidance for an agent task | backend · desktop |
| [#547](https://github.com/starrybloom/mink/issues/547) Review exactly what an agent will receive | backend · desktop |
| [#548](https://github.com/starrybloom/mink/issues/548) Pin selected context across follow-up questions | backend · desktop |
| [#549](https://github.com/starrybloom/mink/issues/549) Open an agent answer’s source evidence at the referenced location | desktop |
| [#550](https://github.com/starrybloom/mink/issues/550) Choose what to keep when an agent request exceeds its context limit | backend · desktop |

### [Isolated agent workspaces](https://github.com/starrybloom/mink/milestone/77)

| Issue | Area |
| --- | --- |
| [#551](https://github.com/starrybloom/mink/issues/551) Start an agent task in a separate Git working tree | backend · desktop |
| [#552](https://github.com/starrybloom/mink/issues/552) Include selected local edits in an isolated task | backend · desktop |
| [#553](https://github.com/starrybloom/mink/issues/553) Compare active agent tasks in one workspace view | desktop |
| [#554](https://github.com/starrybloom/mink/issues/554) Flag overlapping edits from independent agent tasks | backend · desktop |
| [#555](https://github.com/starrybloom/mink/issues/555) Bring reviewed agent changes into the active workspace | backend · desktop |
| [#556](https://github.com/starrybloom/mink/issues/556) Retire an isolated task workspace after reviewing its contents | backend · desktop |
| [#557](https://github.com/starrybloom/mink/issues/557) Recover an interrupted task without repeating completed actions | backend · desktop |

### [Agent verification and handoff](https://github.com/starrybloom/mink/milestone/78)

| Issue | Area |
| --- | --- |
| [#558](https://github.com/starrybloom/mink/issues/558) Tie agent verification steps to acceptance criteria | backend · desktop |
| [#559](https://github.com/starrybloom/mink/issues/559) Walk an agent proposal one change at a time | desktop |
| [#560](https://github.com/starrybloom/mink/issues/560) Request a revision on selected lines of an agent proposal | backend · desktop |
| [#561](https://github.com/starrybloom/mink/issues/561) Prepare a focused agent request from a failed test | backend · desktop |
| [#562](https://github.com/starrybloom/mink/issues/562) Ask an agent about differences between two captured stops | backend · desktop |
| [#563](https://github.com/starrybloom/mink/issues/563) Request a read-only second opinion on a proposed change | backend · desktop |
| [#564](https://github.com/starrybloom/mink/issues/564) Export a task handoff with verified results and open decisions | backend · desktop |

## Extensions

### [Extension installation and recovery](https://github.com/starrybloom/mink/milestone/41)

| Issue | Area |
| --- | --- |
| [#316](https://github.com/starrybloom/mink/issues/316) Inspect extension identity and contributions before installation | backend · desktop |
| [#317](https://github.com/starrybloom/mink/issues/317) Isolate an executable extension from the desktop | backend |
| [#318](https://github.com/starrybloom/mink/issues/318) Install and disable a reviewed local extension | backend · desktop |
| [#319](https://github.com/starrybloom/mink/issues/319) Review extension updates and roll back failures | backend · desktop |
| [#320](https://github.com/starrybloom/mink/issues/320) Expose extension commands in native menus | backend · desktop |
| [#321](https://github.com/starrybloom/mink/issues/321) Import declarative customization packs | backend · desktop |
| [#322](https://github.com/starrybloom/mink/issues/322) Register a contributed language provider | backend |
| [#323](https://github.com/starrybloom/mink/issues/323) Start with third-party extensions disabled | backend · desktop |

### [Extension-facing tools and agent integrations](https://github.com/starrybloom/mink/milestone/68)

| Issue | Area |
| --- | --- |
| [#492](https://github.com/starrybloom/mink/issues/492) Host an extension tool panel | backend · desktop |
| [#493](https://github.com/starrybloom/mink/issues/493) Check extension examples against the released application | backend · desktop |
| [#494](https://github.com/starrybloom/mink/issues/494) Validate an external coding agent session | backend |
| [#495](https://github.com/starrybloom/mink/issues/495) Preview and install a selected chat agent | backend · desktop |
| [#496](https://github.com/starrybloom/mink/issues/496) Configure a personal chat agent profile | backend · desktop |

### [Extension discovery and compatibility](https://github.com/starrybloom/mink/milestone/110)

| Issue | Area |
| --- | --- |
| [#754](https://github.com/starrybloom/mink/issues/754) Browse an explicitly configured extension catalog | backend · desktop |
| [#755](https://github.com/starrybloom/mink/issues/755) Explain extension compatibility with the running build | backend · desktop |
| [#756](https://github.com/starrybloom/mink/issues/756) Verify a catalog package before local installation | backend |
| [#757](https://github.com/starrybloom/mink/issues/757) Pin an extension to a known working version | backend · desktop |
| [#758](https://github.com/starrybloom/mink/issues/758) Review and revoke permissions granted to installed extensions | backend · desktop |
| [#759](https://github.com/starrybloom/mink/issues/759) Narrow a startup failure to a conflicting extension | backend · desktop |

## Services and databases

### [HTTP requests and service endpoints](https://github.com/starrybloom/mink/milestone/36)

| Issue | Area |
| --- | --- |
| [#269](https://github.com/starrybloom/mink/issues/269) Send one request from an HTTP document | backend · desktop |
| [#270](https://github.com/starrybloom/mink/issues/270) Resolve request variables and private credentials | backend |
| [#271](https://github.com/starrybloom/mink/issues/271) Check response expectations in a request collection | backend · desktop |
| [#272](https://github.com/starrybloom/mink/issues/272) Browse web endpoints and open their declarations | backend · desktop |
| [#273](https://github.com/starrybloom/mink/issues/273) Inspect a streaming HTTP response | backend · desktop |
| [#274](https://github.com/starrybloom/mink/issues/274) Exchange messages with a chosen WebSocket endpoint | backend · desktop |
| [#275](https://github.com/starrybloom/mink/issues/275) Invoke a selected gRPC method from a service description | backend · desktop |

### [Database tools and Entity Framework](https://github.com/starrybloom/mink/milestone/37)

| Issue | Area |
| --- | --- |
| [#276](https://github.com/starrybloom/mink/issues/276) Connect to a chosen database and browse its schema | backend · desktop |
| [#277](https://github.com/starrybloom/mink/issues/277) Run selected SQL into a bounded results grid | backend · desktop |
| [#278](https://github.com/starrybloom/mink/issues/278) Preview and commit selected row edits | backend · desktop |
| [#279](https://github.com/starrybloom/mink/issues/279) Discover Entity Framework contexts and migrations | backend · desktop |
| [#280](https://github.com/starrybloom/mink/issues/280) Preview a migration script between chosen versions | backend · desktop |
| [#281](https://github.com/starrybloom/mink/issues/281) Apply an approved migration to the reviewed database | backend · desktop |

### [ASP.NET and Aspire service development](https://github.com/starrybloom/mink/milestone/91)

| Issue | Area |
| --- | --- |
| [#647](https://github.com/starrybloom/mink/issues/647) Recognize a .NET Aspire application host and its launch options | backend |
| [#648](https://github.com/starrybloom/mink/issues/648) Start and stop a selected local application host | backend · desktop |
| [#649](https://github.com/starrybloom/mink/issues/649) Show live resource state for an application host | backend · desktop |
| [#650](https://github.com/starrybloom/mink/issues/650) Follow logs from selected local services together | backend · desktop |
| [#651](https://github.com/starrybloom/mink/issues/651) Prepare a request against a live service endpoint | backend · desktop |
| [#652](https://github.com/starrybloom/mink/issues/652) Attach the debugger to one managed service instance | backend · desktop |

### [OpenAPI exploration and contract changes](https://github.com/starrybloom/mink/milestone/92)

| Issue | Area |
| --- | --- |
| [#653](https://github.com/starrybloom/mink/issues/653) Browse an OpenAPI description from an open document | backend · desktop |
| [#654](https://github.com/starrybloom/mink/issues/654) Inspect required fields and response alternatives for an operation | backend · desktop |
| [#655](https://github.com/starrybloom/mink/issues/655) Create an editable HTTP request from an API operation | backend · desktop |
| [#656](https://github.com/starrybloom/mink/issues/656) Compare two OpenAPI versions for client-facing changes | backend · desktop |
| [#657](https://github.com/starrybloom/mink/issues/657) Compare an HTTP response with its declared contract | backend · desktop |

### [Database schema and query investigation](https://github.com/starrybloom/mink/milestone/93)

| Issue | Area |
| --- | --- |
| [#658](https://github.com/starrybloom/mink/issues/658) Follow foreign keys between database tables | backend · desktop |
| [#659](https://github.com/starrybloom/mink/issues/659) Complete SQL identifiers from the chosen schema | backend · desktop |
| [#660](https://github.com/starrybloom/mink/issues/660) Inspect an estimated query plan without running the statement | backend · desktop |
| [#661](https://github.com/starrybloom/mink/issues/661) Compare two schema snapshots offline | backend · desktop |
| [#662](https://github.com/starrybloom/mink/issues/662) Review and reuse private query history per connection | backend · desktop |
| [#663](https://github.com/starrybloom/mink/issues/663) Compare two captured query results by a chosen key | backend · desktop |

### [Local traces and request investigation](https://github.com/starrybloom/mink/milestone/94)

| Issue | Area |
| --- | --- |
| [#664](https://github.com/starrybloom/mink/issues/664) Browse a captured request as a tree of trace spans | backend · desktop |
| [#665](https://github.com/starrybloom/mink/issues/665) Inspect overlapping spans on a request timeline | backend · desktop |
| [#666](https://github.com/starrybloom/mink/issues/666) Jump from a failing span to its correlated service logs | backend · desktop |
| [#667](https://github.com/starrybloom/mink/issues/667) Compare a slow request with a known fast example | backend · desktop |

## Localization

### [Localization and resources](https://github.com/starrybloom/mink/milestone/38)

| Issue | Area |
| --- | --- |
| [#282](https://github.com/starrybloom/mink/issues/282) Browse localized resources in a culture grid | backend · desktop |
| [#283](https://github.com/starrybloom/mink/issues/283) Detect missing translations and placeholder mismatches | backend |
| [#284](https://github.com/starrybloom/mink/issues/284) Navigate the resource fallback chain | backend · desktop |
| [#285](https://github.com/starrybloom/mink/issues/285) Extract a selected string into a resource | backend · desktop |
| [#286](https://github.com/starrybloom/mink/issues/286) Rename a resource across cultures and uses | backend · desktop |
| [#287](https://github.com/starrybloom/mink/issues/287) Round-trip translations through a reviewed exchange file | backend · desktop |

### [Resource maintenance](https://github.com/starrybloom/mink/milestone/55)

| Issue | Area |
| --- | --- |
| [#412](https://github.com/starrybloom/mink/issues/412) Identify strings eligible for localization | backend |
| [#413](https://github.com/starrybloom/mink/issues/413) Move a resource and its translations together | backend · desktop |
| [#414](https://github.com/starrybloom/mink/issues/414) Review usage before inlining or deleting a resource | backend · desktop |
| [#415](https://github.com/starrybloom/mink/issues/415) Show culture and placeholder details in the resource outline | backend · desktop |

## Scratch sessions and notebooks

### [Interactive C# scratch sessions](https://github.com/starrybloom/mink/milestone/103)

| Issue | Area |
| --- | --- |
| [#713](https://github.com/starrybloom/mink/issues/713) Create a named C# scratch document outside the project | backend · desktop |
| [#714](https://github.com/starrybloom/mink/issues/714) Start a dedicated C# interactive session | backend · desktop |
| [#715](https://github.com/starrybloom/mink/issues/715) Evaluate a selection or current statement in a scratch session | backend · desktop |
| [#716](https://github.com/starrybloom/mink/issues/716) Show interactive results beside the submitted text | desktop |
| [#717](https://github.com/starrybloom/mink/issues/717) Interrupt an evaluation or reset its runtime state | backend · desktop |
| [#718](https://github.com/starrybloom/mink/issues/718) Load a selected project build into a scratch session | backend · desktop |

### [Executable notebooks](https://github.com/starrybloom/mink/milestone/104)

| Issue | Area |
| --- | --- |
| [#719](https://github.com/starrybloom/mink/issues/719) Open and edit a notebook with Markdown and C# cells | backend · desktop |
| [#720](https://github.com/starrybloom/mink/issues/720) Run one notebook cell and show its output in place | backend · desktop |
| [#721](https://github.com/starrybloom/mink/issues/721) Run notebook cells in order with a clear stop condition | backend · desktop |
| [#722](https://github.com/starrybloom/mink/issues/722) Save a notebook copy without execution output | backend · desktop |

## Performance and release quality

### [macOS distribution and bundled developer tools](https://github.com/starrybloom/mink/milestone/23)

| Issue | Area |
| --- | --- |
| [#147](https://github.com/starrybloom/mink/issues/147) Launch the packaged macOS app outside a development checkout | desktop |
| [#148](https://github.com/starrybloom/mink/issues/148) Use packaged language tools when available | backend · desktop |
| [#149](https://github.com/starrybloom/mink/issues/149) Make the packaged .NET debugger discoverable | backend · desktop |
| [#150](https://github.com/starrybloom/mink/issues/150) Show bundled tool versions and license notices offline | desktop |

### [Responsive workspaces and efficient indexing](https://github.com/starrybloom/mink/milestone/63)

| Issue | Area |
| --- | --- |
| [#456](https://github.com/starrybloom/mink/issues/456) Measure native input and startup percentiles | desktop |
| [#457](https://github.com/starrybloom/mink/issues/457) Check startup time on empty and small workspaces | desktop |
| [#458](https://github.com/starrybloom/mink/issues/458) Measure typing and navigation under load | backend · desktop |
| [#459](https://github.com/starrybloom/mink/issues/459) Measure cancellation through actual process exit | backend |
| [#460](https://github.com/starrybloom/mink/issues/460) Verify memory recovery after repeated workspace switches | backend · desktop |
| [#461](https://github.com/starrybloom/mink/issues/461) Refresh only affected Explorer branches | backend · desktop |
| [#462](https://github.com/starrybloom/mink/issues/462) Update the workspace search index incrementally | backend |
| [#463](https://github.com/starrybloom/mink/issues/463) Reuse unchanged document analysis within a memory limit | backend |
| [#464](https://github.com/starrybloom/mink/issues/464) Restore a local symbol index on startup | backend |

### [macOS accessibility and release confidence](https://github.com/starrybloom/mink/milestone/64)

| Issue | Area |
| --- | --- |
| [#465](https://github.com/starrybloom/mink/issues/465) Complete a workspace editing journey using the keyboard | desktop |
| [#466](https://github.com/starrybloom/mink/issues/466) Verify VoiceOver announcements across workbench surfaces | desktop |
| [#467](https://github.com/starrybloom/mink/issues/467) Check readability at different display scales | desktop |
| [#468](https://github.com/starrybloom/mink/issues/468) Stress test file preservation across interrupted saves | backend |
| [#469](https://github.com/starrybloom/mink/issues/469) Measure time from a debugger stop to visible source and locals | backend · desktop |
| [#470](https://github.com/starrybloom/mink/issues/470) Verify packaged tools before release | backend · desktop |
| [#471](https://github.com/starrybloom/mink/issues/471) Validate the complete .NET development journey on macOS | backend · desktop |

### [Background work and responsiveness](https://github.com/starrybloom/mink/milestone/69)

| Issue | Area |
| --- | --- |
| [#497](https://github.com/starrybloom/mink/issues/497) Reduce idle wakeups from language and debugger activity | backend |
| [#498](https://github.com/starrybloom/mink/issues/498) Keep editing responsive while storage is slow | backend · desktop |
| [#499](https://github.com/starrybloom/mink/issues/499) Verify reuse of language analysis after reopening a solution | backend |
| [#500](https://github.com/starrybloom/mink/issues/500) Bound output during noisy tool runs | backend · desktop |

### [macOS release packaging and Homebrew](https://github.com/starrybloom/mink/milestone/79)

| Issue | Area |
| --- | --- |
| [#565](https://github.com/starrybloom/mink/issues/565) Show the installed version, build and architecture in About Mink | desktop |
| [#566](https://github.com/starrybloom/mink/issues/566) Sign and notarize the distributable macOS application | desktop |
| [#567](https://github.com/starrybloom/mink/issues/567) Offer a direct macOS download with clear installation steps | desktop |
| [#568](https://github.com/starrybloom/mink/issues/568) Publish consistent release metadata for every distribution route | desktop |
| [#569](https://github.com/starrybloom/mink/issues/569) Install Mink through a Homebrew cask | desktop |
| [#570](https://github.com/starrybloom/mink/issues/570) Upgrade a Homebrew installation without losing personal state | desktop |
| [#571](https://github.com/starrybloom/mink/issues/571) Distinguish Homebrew uninstall from deleting personal data | desktop |
| [#572](https://github.com/starrybloom/mink/issues/572) Validate the cask against a release before promoting it | desktop |
| [#573](https://github.com/starrybloom/mink/issues/573) Identify which installation owns updates | desktop |

### [Application updates and rollback](https://github.com/starrybloom/mink/milestone/80)

| Issue | Area |
| --- | --- |
| [#574](https://github.com/starrybloom/mink/issues/574) Check for compatible updates on demand | desktop |
| [#575](https://github.com/starrybloom/mink/issues/575) Choose stable or preview updates per installation | desktop |
| [#576](https://github.com/starrybloom/mink/issues/576) Control automatic checks and defer update reminders | desktop |
| [#577](https://github.com/starrybloom/mink/issues/577) Review changes and compatibility notes before updating | desktop |
| [#578](https://github.com/starrybloom/mink/issues/578) Download and verify a direct update before replacing Mink | desktop |
| [#579](https://github.com/starrybloom/mink/issues/579) Review unsaved work and running tasks before restarting for an update | desktop |
| [#580](https://github.com/starrybloom/mink/issues/580) Migrate personal state safely between application versions | desktop |
| [#581](https://github.com/starrybloom/mink/issues/581) Install a verified update and restore the editing session | desktop |
| [#582](https://github.com/starrybloom/mink/issues/582) Recover the previous application after a failed update | desktop |

### [Application health and maintenance](https://github.com/starrybloom/mink/milestone/81)

| Issue | Area |
| --- | --- |
| [#583](https://github.com/starrybloom/mink/issues/583) Launch a temporary clean profile to isolate startup problems | desktop |
| [#584](https://github.com/starrybloom/mink/issues/584) Show how much disk space Mink uses by category | backend · desktop |
| [#585](https://github.com/starrybloom/mink/issues/585) Clear selected rebuildable caches safely | backend · desktop |
| [#586](https://github.com/starrybloom/mink/issues/586) Preview a redacted diagnostic report for support | backend · desktop |
| [#587](https://github.com/starrybloom/mink/issues/587) Offer recovery after repeated crashes while reopening a workspace | desktop |
