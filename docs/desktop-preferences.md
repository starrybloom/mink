# Personal desktop preferences

Open Settings with Command-comma. Changes apply immediately across workspaces and survive relaunch. Zoom commands and committed navigator resizes also update the corresponding setting. A cancelled drag or a temporary reduction in window width leaves the saved width alone.

| Preference | UserDefaults key | Default | Accepted values |
| --- | --- | --- | --- |
| App zoom | `mink.preferences.appZoomPercent` | 100% | Whole percentages from 50 to 200 |
| Editor zoom | `mink.preferences.editorZoomPercent` | 100% | Whole percentages from 50 to 200 |
| Sidebar width | `mink.preferences.sidebarWidth` | 264 pt | 200 to 420 pt |

An absent key uses the default. Choosing the same value explicitly counts as a saved preference. Reset removes the key for that row.

If a value is invalid, Mink uses the default for that setting and shows a warning in Settings. **Use Defaults** removes only invalid entries. Valid preferences stay in effect.
