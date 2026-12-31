# Cut and Run vs. Raycast for Mac

**Feature review · 26 December 2026** · Cut and Run `f215daa` · [Raycast for macOS v2.18](https://www.raycast.com/changelog/macos/2-18)

**124 workflows reviewed** · 30 present · 44 partial · 50 missing. At `df964ac` the same rows counted 15 present, 46 partial and 63 missing. At `0ca6593` they counted 12, 33 and 79. Since `df964ac`, thirteen workflows moved out of Missing and nine moved from Partial to Present. Others gained features without changing status, such as script commands and launcher backup. Each row counts equally regardless of effort.

All six priorities from the last review are now in the app. You can switch to a window by title, restore a saved layout, browse folders in the panel, run a Raycast script with arguments, back up the launcher and run a saved AI prompt on selected text. AI requests are still text only, with no files, images, tools or chat library.

**Clipboard history comes first.** The first five priorities cover it, and AI prompts follow. All six are done. App and Quicklink hotkeys, snippet values, recent searches and system commands are later candidates. A setup guide that explains permissions waits until the feature set settles. The [script runner](#extensions-and-automation) handles personal automation. Third-party extension hosting and distribution remain separate decisions.

## Where to start

The **★** marks 10 workflows behind these priorities. The examples are acceptance tests. All six priorities are done.

| Order | Decision | A concrete test of the result |
|---|---|---|
| 1 | [Keep copied formatting](#clipboard-history) (done) | Copy styled text, then paste it from history with its formatting. Paste it again as plain text with a shortcut. |
| 2 | [Reach and keep more clips](#clipboard-history) (done) | Copy, pin, delete or open a clip with one shortcut. Keep 1,000 clips or choose more, and see how much space history uses. |
| 3 | [Find text in images](#clipboard-history) (done) | Search for a word that appears only inside a copied screenshot, then copy the text out. Nothing leaves the Mac. |
| 4 | [Paste sequentially](#clipboard-history) (done) | Copy three items, then press one hotkey three times to paste them from newest to oldest. |
| 5 | [Edit and clean up clips](#clipboard-history) (done) | Fix a typo in a clip before pasting it. Rename a pinned clip. Delete everything copied in the last 15 minutes. |
| 6 | [Reuse AI prompts](#quick-ai-and-conversations) (done) | Choose selected text, inspect what will be sent and run a saved rewrite prompt. |

**Defaults worth preserving**

Launch at login, clipboard history, searching screenshots, keyword expansion, the default window shortcuts, tiling gaps and size cycling are all off until you turn them on. Individual custom window hotkeys work without the default set. Return pastes until you choose copying, and a blocked paste explains why. Ask AI uses a personal Anthropic key and needs no launcher subscription. The provider can charge for requests.

## How to read the comparison

- **Present** means the named task has a working path in code. It can still lack a smaller option from the Raycast column, and its text says which. **Partial** means part of that task exists with the listed limits. **Missing** means no equivalent built-in path was found. Merely launching another app or writing a general AI prompt does not count as an integration.
- **Core** covers ordinary Mac functionality, including public extensions. **Pro** denotes a documented paid Raycast feature. **Mixed** groups free and paid behavior. **Org** covers team and enterprise features. These labels describe the main Raycast workflow. Individual subcommands can have different requirements. See the [plan comparison](https://www.raycast.com/pricing) and [billing guide](https://manual.raycast.com/billing).
- The benchmark is the [Raycast Launcher Manual](https://manual.raycast.com/), [v2 changes](https://manual.raycast.com/new-in-v2) and [Mac release notes](https://www.raycast.com/changelog/macos). The manual covers multiple platforms. Windows [Run](https://manual.raycast.com/run), [Games](https://manual.raycast.com/games), mobile features and platform-specific system commands without clear Mac support are excluded. The [Agents app](https://manual.raycast.com/agents) is a [separate Mac download](https://www.raycast.com/changelog/macos/2-18). The review samples integrations to show what the extension platform enables. The Store maintains the full catalog.
- **Source conflict.** The billing guide still mentions five free notes. The [Mac v2.10 change](https://www.raycast.com/changelog/macos/2-10) and [Notes FAQ](https://www.raycast.com/core-features/notes) explicitly say unlimited. This review follows those feature-specific sources.
- **Verification.** Checked every row against the code at `f215daa`, including the [catalog](../Sources/MaceyCore/CommandCatalog.swift), [root ranking](../Sources/MaceyCore/RootSearch.swift), [wiring](../Sources/MaceyKit/AppDelegate.swift), [settings](../Sources/MaceyKit/Views/SettingsView.swift) and changes since `df964ac`. v2.18 was still the newest Raycast release for Mac on 26 December 2026. The 36 catalog entries include 17 layouts, twelve screens, three system commands, two paste sequence commands, Settings and one fallback-only web search. The clipboard rows were then updated for copied formatting, a larger history, clip shortcuts, the scrolling preview, text in images, pasting sequentially, editing and renaming clips, clearing a time range or everything, and filtering email addresses, and the AI rows for saved prompts that run on selected text, with a trust choice and a hotkey for each, and from other apps' menus. After those, the emoji and symbols row changed for the new picker, the update, menu bar and preferences rows for the updater in published builds, and the running apps and settings pane rows for the new app controls and searchable panes. The clipboard rows for retention and image contents then changed for the six-month and one-year limits and for QR codes in copied images, and the clipboard rows for pasting and copied formats for Paste As. The clipboard rows for recalling a copy, copied formats, pasting and pasting sequentially then changed for pasting several clips at once. The two screenshot rows and the off-by-default list changed for Search Screenshots, and the preferences row for its Settings tab. With those changes, 1,343 Swift tests passed in 75 suites. The app was not built again for the picker, the app controls, the panes, the longer limits, the QR codes, Paste As, pasting several clips or Search Screenshots. Isolated AppKit checks used temporary data, with permissions and hotkey presses simulated. Pasting into other apps, the macOS prompt for the screenshot folder, a real screenshot folder, reading the text selected in other apps, the Services item in their menus, controlling their windows, live login, system lock and sleep, personal indexes and multiple displays were outside those checks.

## Review by area

| Area | Present | Partial | Missing |
|---|---:|---:|---:|
| [Search and ranking](#search-and-ranking) | 3 | 4 | 1 |
| [Actions and shortcuts](#actions-and-shortcuts) | 2 | 5 | 2 |
| [Applications and navigation](#applications-and-navigation) | 3 | 2 | 3 |
| [Files and screenshots](#files-and-screenshots) | 3 | 4 | 1 |
| [URLs and Quicklinks](#urls-and-quicklinks) | 0 | 4 | 0 |
| [Calculator and instant answers](#calculator-and-instant-answers) | 1 | 4 | 4 |
| [Clipboard history](#clipboard-history) | 9 | 1 | 1 |
| [Snippets and placeholders](#snippets-and-placeholders) | 3 | 4 | 2 |
| [Window management](#window-management) | 2 | 3 | 3 |
| [System and personal tools](#system-and-personal-tools) | 1 | 1 | 4 |
| [Writing, notes and focus](#writing-notes-and-focus) | 1 | 0 | 6 |
| [Extensions and automation](#extensions-and-automation) | 0 | 1 | 5 |
| [Quick AI and conversations](#quick-ai-and-conversations) | 1 | 4 | 3 |
| [AI providers and cost controls](#ai-providers-and-cost-controls) | 0 | 2 | 2 |
| [AI tools and reusable workflows](#ai-tools-and-reusable-workflows) | 0 | 0 | 7 |
| [Preferences and maintenance](#preferences-and-maintenance) | 1 | 4 | 2 |
| [Backup, sync and organizations](#backup-sync-and-organizations) | 0 | 1 | 4 |
| **All workflows** | **30** | **44** | **50** |

## Search and ranking

**Raycast** · [Search bar](https://manual.raycast.com/search-bar) · [Settings](https://manual.raycast.com/settings) · [Keyboard shortcuts](https://manual.raycast.com/keyboard-shortcuts)

**Cut and Run** · [RootSearch](../Sources/MaceyCore/RootSearch.swift) · [FuzzyMatcher](../Sources/MaceyCore/FuzzyMatcher.swift) · [UsageHistory](../Sources/MaceyCore/UsageHistory.swift) · [RootScreenModel](../Sources/MaceyKit/RootScreenModel.swift) · [LauncherModel](../Sources/MaceyKit/LauncherModel.swift) · [RootSearchTests](../Tests/MaceyCoreTests/RootSearchTests.swift) · [RootScreenModelTests](../Tests/MaceyKitTests/RootScreenModelTests.swift) · [CommandCatalog](../Sources/MaceyCore/CommandCatalog.swift) · [LauncherPreferences](../Sources/MaceyCore/LauncherPreferences.swift) · [LauncherSettingsView](../Sources/MaceyKit/Views/LauncherSettingsView.swift) · [ScriptMetadata](../Sources/MaceyCore/ScriptMetadata.swift) · [UsageHistoryTests](../Tests/MaceyCoreTests/UsageHistoryTests.swift) · [Launcher guide](../docs/launcher-settings.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Open and search | Present | Core | Invoke the launcher anywhere and fuzzy-match installed apps and commands. | ⌥Space by default. Searches ignore case and accents, favor exact names and prefixes, and recognize initials and scattered letters. |
| Learn which result I mean | Partial | Core | Learn choices for each query, including matches on keywords and subtitles. Adjust sensitivity and reset a result’s ranking. | Choosing the same app, command or System Settings pane twice in a row for a 2 to 12 letter search puts it ahead of other matches. Reset Ranking clears all learned choices and counts. Only panes are matched and learned by keyword. No subtitle learning, sensitivity setting or reset for one result. |
| Start with an empty search | Partial | Core | Offer recent files, suggestions, pinned items and upcoming meetings when enabled. | Favorites lead, followed by up to four unpinned recent apps (alphabetical if none qualify) and unpinned default commands. No recent documents or meetings. |
| Pin and reorder favorites | Present | Core | Keep chosen apps and commands at the top and change their order. | Star apps and commands under Settings → Launcher and Quicklinks in their own tab. Reorder favorites in Launcher. Pinned results appear once above suggestions. |
| Recall searches | Missing | Core | Cycle through earlier queries with the arrow keys and clear that history. | Up and down stop at the list boundaries. Usage data stores result IDs, dates and counts, plus hashed digests of short searches for ranking. No readable query history is kept, so earlier searches cannot be recalled. |
| Choose fallback commands | Partial | Core | Pick and reorder destinations for unmatched text, including commands that take arguments. | Reorder Ask AI, Search Files and Search the Web in Launcher. Hide can drop Ask AI or Search Files, which also removes them from root search. Search the Web cannot be removed. File hits alone still allow fallbacks, and custom targets cannot be added. |
| Choose search sources | Partial | Core | Include or remove files and contacts, disable individual commands or hide apps. | Settings → Launcher can Hide any app or listed command from root results, suggestions and fallbacks, then Show it again. Hotkeys for hidden items still work. File results cannot be turned off, contacts are not searched, and scripts, Quicklinks and System Settings panes have no Hide control. |
| Enter command arguments | Present | Core | Collect up to three inline values, including text, passwords and menu choices. | Scripts with Raycast metadata collect up to three text, password or dropdown values on the script’s screen. Tab moves between fields and blank required fields are flagged. Quicklinks take one search term via an alias. Script values cannot be typed in the root search bar. |

[Back to areas](#review-by-area)

## Actions and shortcuts

**Raycast** · [Action panel](https://manual.raycast.com/action-panel) · [Aliases and hotkeys](https://manual.raycast.com/command-aliases-and-hotkeys) · [Keyboard shortcuts](https://manual.raycast.com/keyboard-shortcuts) · [Hyper key](https://manual.raycast.com/hyper-key)

**Cut and Run** · [CommandCatalog](../Sources/MaceyCore/CommandCatalog.swift) · [HotKey](../Sources/MaceyCore/HotKey.swift) · [HotKeySettings](../Sources/MaceyKit/HotKeySettings.swift) · [SettingsModel](../Sources/MaceyKit/SettingsModel.swift) · [SearchField](../Sources/MaceyKit/Views/SearchField.swift) · [ActionsOverlay](../Sources/MaceyKit/Views/ActionsOverlay.swift) · [LauncherModel](../Sources/MaceyKit/LauncherModel.swift) · [SettingsTests](../Tests/MaceyKitTests/SettingsTests.swift) · [WindowLayout](../Sources/MaceyCore/WindowLayout.swift) · [LauncherSettingsView](../Sources/MaceyKit/Views/LauncherSettingsView.swift) · [DirectoryBrowserScreenModel](../Sources/MaceyKit/DirectoryBrowserScreenModel.swift) · [ScriptStore](../Sources/MaceyKit/ScriptStore.swift) · [Script guide](../docs/script-commands.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Choose an action | Present | Core | Use Return for the first action, ⌘K for alternatives and Escape to go back. | The selected row supplies actions. Arrows or clicks select an action. The footer names available shortcuts. |
| Search the action list | Partial | Core | Type to filter actions, drill into groups and configure an item inline. | Open ⌘K and type to filter actions by title. Rows show their shortcuts, which also work while the list is open. Escape returns to the query. Actions remain flat and shortcut recording opens Settings. |
| ★ Run secondary actions | Partial | Core | Use dedicated keys for secondary and tertiary actions, plus common operations such as copying a path. | ⌘Return browses a selected folder, shows the item in Finder from Browse Folders, or continues a chat. ⌘T opens Terminal in Browse Folders and snippet screens use ⌘N, ⌘E and ⌘S. App results have no second key, and Copy Path always needs ⌘K. |
| Move through long lists | Partial | Core | Jump by page or section and choose Emacs or Vim navigation. | Single-step selection and standard text-field behavior. No custom section jumps, page controls or navigation profiles. |
| Assign aliases | Partial | Core | Set, change and remove app and command aliases. Prefixes help find commands and a space can start an argument. | Set, clear or restore exact aliases for apps and commands under Launcher. A Quicklink alias can take a search term. Aliases do not match by prefix or pass arguments to commands, and scripts and System Settings panes cannot have one. |
| Record command hotkeys | Present | Core | Bind a global shortcut to a command, detect conflicts and clear the binding. | The launcher, 34 listed commands, indexed apps and individual scripts can have global bindings. A script’s hotkey opens its screen, where Return runs it. Conflict handling protects the launcher. Quicklinks and System Settings panes lack bindings. |
| Discover useful bindings | Partial | Core | Suggest hotkeys based on use and let users adopt them together. | Defaults include ⌥Space and ⌃⌥V. There is an optional layout set and guidance for ⌘Space conflicts, without usage-based suggestions. |
| Use modifier gestures | Missing | Core | Bind a single left or right modifier, both sides together, a double tap or a modifier combination. | The recorder requires a named or printable key plus Command, Control or Option. Shift alone with a key does not qualify. |
| Remap a Hyper Key | Missing | Core | Turn Caps Lock, a modifier or function key into a modifier combination, with optional Shift and tap behavior. | No key remapping. A manually held multi-key chord still works. |

[Back to areas](#review-by-area)

## Applications and navigation

**Raycast** · [Applications](https://manual.raycast.com/applications) · [Search bar](https://manual.raycast.com/search-bar) · [Auto quit](https://manual.raycast.com/auto-quit) · [Navigation](https://manual.raycast.com/navigation)

**Cut and Run** · [AppIndexer](../Sources/MaceyCore/AppIndexer.swift) · [RootSearch](../Sources/MaceyCore/RootSearch.swift) · [SystemServices](../Sources/MaceyKit/SystemServices.swift) · [HotKey](../Sources/MaceyCore/HotKey.swift) · [AppDelegate](../Sources/MaceyKit/AppDelegate.swift) · [WindowManager](../Sources/MaceyKit/WindowManager.swift) · [AppIndexerTests](../Tests/MaceyCoreTests/AppIndexerTests.swift) · [PasteService](../Sources/MaceyKit/PasteService.swift) · [HotKeySettings](../Sources/MaceyKit/HotKeySettings.swift) · [LauncherModel](../Sources/MaceyKit/LauncherModel.swift) · [WindowSwitcherScreenModel](../Sources/MaceyKit/WindowSwitcherScreenModel.swift) · [WindowSwitcherTests](../Tests/MaceyKitTests/WindowSwitcherTests.swift) · [Window guide](../docs/window-management.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Launch and locate apps | Present | Core | Open an app, reveal its bundle and copy its path. | All three actions are available on app results through macOS workspace and clipboard services. |
| Find nonstandard apps | Partial | Core | Choose app folders, search deeper, use alternate names and Spotlight terms, and recognize aliases and mounted apps. | Rescans fixed Applications and CoreServices locations on show, following symlinks and one subfolder level. No user scopes, Finder alias resolution or metadata keyword search. |
| Launch or hide one app by key | Partial | Core | Give an app a hotkey and choose always-show or toggle visibility. | Assign an installed app a hotkey in Shortcuts to launch or activate it. No setting to hide an already active app. |
| Manage running apps | Present | Core | Hide, quit, force quit or restart a selected app. | ⌘K on a running app offers Hide, Quit, Restart and Force Quit. Force Quit asks first, and Finder does not have it. Restart waits up to 30 seconds for the app to quit, never forces it, and then opens it again. |
| Inspect or remove apps | Missing | Core | Show Finder info or bundle contents, copy name or bundle ID, and uninstall apps. | Reveal and Copy Path are the nearest actions. No inspection or removal command. |
| Auto Quit | Missing | Core | Set an inactivity timeout per app, deferring quits during use, recording or supported playback. | Front-app tracking serves paste, snippets, layouts, window switching and clipboard exclusions. No inactivity timeout or automatic quit. |
| Switch windows by title | Present | Core | Find an open window by title or app, activate it, minimize, close or enter full screen. | Switch Windows filters open windows by title or app. Return activates one, restoring it if minimized, and ⌘K can minimize or close it. It needs Accessibility and can miss windows on other Spaces. There is no full-screen action. |
| Search app menus | Missing | Core | Find and run enabled menu items in the foreground app, including nested actions. | Only Cut and Run’s own commands are searchable. No traversal of other apps’ menus. |

[Back to areas](#review-by-area)

## Files and screenshots

**Raycast** · [File search](https://manual.raycast.com/file-search) · [Search bar](https://manual.raycast.com/search-bar) · [Screenshots](https://manual.raycast.com/screenshots)

**Cut and Run** · [RootScreenModel](../Sources/MaceyKit/RootScreenModel.swift) · [FileSearchScreenModel](../Sources/MaceyKit/FileSearchScreenModel.swift) · [SystemServices](../Sources/MaceyKit/SystemServices.swift) · [RootSearch](../Sources/MaceyCore/RootSearch.swift) · [LauncherRootView](../Sources/MaceyKit/Views/LauncherRootView.swift) · [RootScreenModelTests](../Tests/MaceyKitTests/RootScreenModelTests.swift) · [FilePreviewView](../Sources/MaceyKit/Views/FilePreviewView.swift) · [DirectoryBrowser](../Sources/MaceyCore/DirectoryBrowser.swift) · [DirectoryBrowserScreenModel](../Sources/MaceyKit/DirectoryBrowserScreenModel.swift) · [DirectoryBrowserScreenTests](../Tests/MaceyKitTests/DirectoryBrowserScreenTests.swift) · [Screenshots](../Sources/MaceyCore/Screenshots.swift) · [ScreenshotStore](../Sources/MaceyKit/ScreenshotStore.swift) · [ScreenshotScanner](../Sources/MaceyKit/ScreenshotScanner.swift) · [ScreenshotReader](../Sources/MaceyKit/ScreenshotReader.swift) · [ScreenshotsScreenModel](../Sources/MaceyKit/ScreenshotsScreenModel.swift) · [ScreenshotsView](../Sources/MaceyKit/Views/ScreenshotsView.swift) · [ScreenshotSettingsModel](../Sources/MaceyKit/ScreenshotSettingsModel.swift) · [ScreenshotsScreenTests](../Tests/MaceyKitTests/ScreenshotsScreenTests.swift) · [File guide](../docs/file-navigation.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Find by filename | Present | Core | Surface file and folder hits in root search and offer a dedicated Search Files command. | Ordinary filename queries of two or more characters use Spotlight. Up to five file hits follow matching commands, apps, scripts and links within the 50-row cap. Search Files offers up to 50 results. Explicit paths bypass filename matching. |
| Find recent files and inspect results | Partial | Core | Show recent files on empty input, metadata in Search Files and Quick Look previews. | Results show names, icons and parent paths. Use Preview in ⌘K for inline Quick Look and Escape to return. No recent list on empty Search Files or dedicated metadata pane. |
| Navigate by path | Present | Core | Open a typed path in Finder, browse folders, move up to the parent and sort by name or dates. | Enter a path such as `~/Downloads`. Return opens a folder in Finder and ⌘Return browses it in the panel. In Browse Folders, Tab enters a folder, ⇧Tab goes up and typing filters. Lists show up to 100 items by name, with no date sorting or hidden items. |
| Control indexing | Partial | Core | Select folders and volumes, skip ignored files and hidden items, exclude individual paths and rebuild the index. | Home-scoped Spotlight lookup excludes app bundles. No scope picker, ignore rules, hidden-file toggle, volume controls or index management. |
| Search inside documents | Missing | Core | Optionally use Spotlight content matches in addition to names. | The predicate tests the filesystem name only. A phrase unique to the document body cannot match. |
| Act on a file | Partial | Mixed | Preview, duplicate, share, save a Quicklink or open a folder in Terminal. AI users can attach a file. | Open, Reveal in Finder, Copy Path and Preview work. Folder results offer Open in Terminal. In Browse Folders, ⌘T opens Terminal at a selected folder or the folder holding a selected file. No duplicate, share, create-link or AI attachment action. |
| Browse captures | Partial | Core | Find screenshots and recordings in a thumbnail grid. Filter by name, recognized text or date and paste the latest capture. | Search Screenshots lists the screenshots in the folder where macOS saves them, with thumbnails and a preview, once you turn it on in Settings. It finds them by name, text or QR code, and pastes, copies, opens or reveals them. No recordings, PDF screenshots, grid, date filter or one-step paste of the latest screenshot. |
| Recognize screenshot text | Present | Core | Index image text on device, choose speed or accuracy, and copy extracted text. | Search Screenshots keeps an index of the text and QR codes in your screenshots on this Mac, and ⌘T copies the text. Older screenshots are read only on power. Images in clipboard history are read too. No choice of speed or accuracy. |

[Back to areas](#review-by-area)

## URLs and Quicklinks

**Raycast** · [Search bar](https://manual.raycast.com/search-bar) · [Quicklinks](https://manual.raycast.com/quicklinks) · [Dynamic placeholders](https://manual.raycast.com/dynamic-placeholders)

**Cut and Run** · [CommandCatalog](../Sources/MaceyCore/CommandCatalog.swift) · [RootSearch](../Sources/MaceyCore/RootSearch.swift) · [SystemServices](../Sources/MaceyKit/SystemServices.swift) · [SnippetTemplate](../Sources/MaceyCore/SnippetTemplate.swift) · [LauncherPreferences](../Sources/MaceyCore/LauncherPreferences.swift) · [QuicklinksSettingsView](../Sources/MaceyKit/Views/QuicklinksSettingsView.swift) · [QuicklinkTests](../Tests/MaceyCoreTests/QuicklinkTests.swift) · [ConfigurationBackup](../Sources/MaceyKit/ConfigurationBackup.swift) · [Launcher guide](../docs/launcher-settings.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Open a pasted URL | Partial | Core | Recognize full URLs and bare domains, infer HTTPS and suggest URL handlers. | HTTP(S) URLs and bare domains get Open URL and Copy URL. Domains default to HTTPS. Dotted names can also show local file hits. No handler chooser. |
| Save destinations | Partial | Core | Name a URL, local path or app link, choose an opener, then launch it like a command. | Create a named web URL or absolute local file or folder path under Quicklinks. Search by name or alias. No custom app schemes or opener selection. |
| Search a chosen site | Partial | Core | Use a library or create a search URL with encoded input, clipboard text or selection. Run it by alias or hotkey. | Define a URL with `{query}` in a query parameter and an alias. Typing `docs A&B` passes one encoded term. No preset library, selection, clipboard substitution or dedicated hotkey. |
| Manage a link library | Partial | Core | Autofill from a tab or clipboard, organize with tags and icons, pin, hide, duplicate and import or export links. | Add, edit, delete and pin links in Settings → Quicklinks. Launcher backup in Settings → General exports and restores all links, but only with your other launcher settings. No autofill, tags, custom icons, hide or duplicate action, or link-only import. |

[Back to areas](#review-by-area)

## Calculator and instant answers

**Raycast** · [Calculator](https://manual.raycast.com/calculator) · [Search bar](https://manual.raycast.com/search-bar) · [Settings](https://manual.raycast.com/settings)

**Cut and Run** · [Calculator](../Sources/MaceyCore/Calculator.swift) · [RootSearch](../Sources/MaceyCore/RootSearch.swift) · [CalculatorCard](../Sources/MaceyKit/Views/CalculatorCard.swift) · [CalculatorTests](../Tests/MaceyCoreTests/CalculatorTests.swift) · [LauncherModelTests](../Tests/MaceyKitTests/LauncherModelTests.swift) · [ClipboardHistory](../Sources/MaceyCore/ClipboardHistory.swift) · [UnitConversion](../Sources/MaceyCore/UnitConversion.swift) · [TimeZoneConversion](../Sources/MaceyCore/TimeZoneConversion.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Calculate and copy | Present | Core | Show a result while typing and copy it with Return. | Decimal arithmetic supports parentheses, unary minus and the four basic operators with precedence. For example, `(9 - 2) * 3` yields `21`. |
| Format calculations | Partial | Core | Use regional separators and highlighted expressions, with multiple copy formats. | Uses decimal points and displays up to six fractional places for arithmetic. Only the formatted answer can be copied. No locale selector, expression highlighting or alternate formats. |
| Use percentages and functions | Partial | Core | Understand discounts, tips, powers, roots, trigonometry, rounding, fractions and number bases. | `15% of 240` returns 36 and `200 - 10%` returns 180. Supports powers, roots, absolute values, rounding, logarithms and trigonometry in radians. No base conversions or fraction formatting. |
| Convert measures | Partial | Core | Convert and combine physical, digital, design and rate units, including CSS sizing. | `8 km in miles` returns 4.97097 mi. Converts supported length, mass, duration and temperature units. No design units, digital storage or compound rates. |
| Convert money | Missing | Core | Use exchange rates for currencies and crypto, with a refresh action and regional defaults. | No currency parser, rate source or refresh control. |
| Work with dates and times | Partial | Core | Calculate relative dates, workdays and durations, compare cities and convert time zones or timestamps. | Try `9am New York in Tokyo` or `now in UTC`. Supports named zones and selected aliases with day rollover and daylight saving rules. No general date arithmetic, workdays or Unix timestamps. |
| Convert colors | Missing | Core | Preview color formats, change opacity, mix colors, read channels and check contrast. | The clipboard preview recognizes short and long RGB hex strings. Root search has no color result or converter. |
| Reuse answers | Missing | Core | Paste directly, continue from the answer, swap conversion units or browse three months of calculations. | Copy dismisses the launcher. Calculations are excluded from usage records and there is no separate history. |
| Look up live data | Missing | Core | Display weather, flight status, travel times and stock quotes, with controls for enabling each source. | No live cards or data providers. A Google search opens an external browser. |

[Back to areas](#review-by-area)

## Clipboard history

**Raycast** · [Clipboard history](https://manual.raycast.com/clipboard-history) · [Plans](https://www.raycast.com/pricing)

**Cut and Run** · [ClipboardHistory](../Sources/MaceyCore/ClipboardHistory.swift) · [ClipboardStore](../Sources/MaceyKit/ClipboardStore.swift) · [PasteboardWatcher](../Sources/MaceyKit/PasteboardWatcher.swift) · [ClipboardScreenModel](../Sources/MaceyKit/ClipboardScreenModel.swift) · [ClipboardView](../Sources/MaceyKit/Views/ClipboardView.swift) · [PasteService](../Sources/MaceyKit/PasteService.swift) · [PasteSequencer](../Sources/MaceyKit/PasteSequencer.swift) · [ClipboardStoreTests](../Tests/MaceyKitTests/ClipboardStoreTests.swift) · [SnippetsScreenModel](../Sources/MaceyKit/SnippetsScreenModel.swift) · [SettingsView](../Sources/MaceyKit/Views/SettingsView.swift) · [PasteSettings](../Sources/MaceyKit/PasteSettings.swift) · [PasteAccessScreenModel](../Sources/MaceyKit/PasteAccessScreenModel.swift) · [PasteAccessTests](../Tests/MaceyKitTests/PasteAccessTests.swift) · [ImageTextReader](../Sources/MaceyKit/ImageTextReader.swift) · [TextRecognition](../Sources/MaceyKit/TextRecognition.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Recall a copy | Present | Core | Search, preview, pin, copy, paste into the active app and delete individual entries. | Opt in first. The list groups pins and recent days, merges duplicates and shows source and time. The preview scrolls through the whole clip with Page Up and Page Down. Paste needs Accessibility, and without it a prompt explains how to allow it or switch to copying. ⌘Return copies, ⌘P pins, ⌘D deletes and ⌘O opens a web link, files or a temporary copy of an image. ⌘S or a ⌘-click selects several text clips, numbered in that order. Return pastes them as one text, one per line, and ⌘K pastes them separated by commas or opens Paste As. Images and files cannot be selected, except an image whose text was read, which adds that text. |
| ★ Filter by kind | Present | Core | Distinguish text, emails, links, colors, images and files. | Tab or a click picks All, Text, Emails, Links, Images, Colors or Files. Emails lists a clip whose whole text is one address, alone, as `mailto:` or as `Name <address>`, including clips copied earlier. It stays under Text too. Search checks contents, source app and type. Code is classified but grouped with text. Links require HTTP(S) and colors require RGB hex. An address inside longer text or in an image is not an email clip. |
| ★ Preserve copied formats | Present | Core | Keep source representations together and pick a format when pasting, including rich text, HTML or plain text. | Keeps the plain text with its rich text (RTF) and HTML. Return pastes with formatting, and ⇧Return or ⌘K pastes plain text. Paste As gives plain text. Clips pasted together give plain text. You cannot choose RTF or HTML alone, other formats are dropped and several items copied together keep plain text only. File paths come first, then text, then a PNG. RTF or HTML over 2 MB is dropped but the text stays. Text over 100,000 characters and PNGs over 10 MB are skipped. |
| Exclude sensitive apps | Partial | Core | Choose apps whose copies never enter history, including password utilities. | Exclude apps by bundle ID. Attribution uses the observed foreground app, so the true writer can differ. Unknown sources are skipped when exclusions exist. Concealed, transient, generated and self-marked copies stay excluded. |
| ★ Limit retention | Present | Mixed | Free offers periods from one day through three months. Pro adds six months, a year and unlimited retention. | Choose 1, 7, 30 or 90 days, 6 months, 1 year or no age limit. Keeps 1,000 unpinned entries, or 2,500 or 5,000 by choice, with up to 25 MB of unpinned text and 1, 5 or 10 GB of unpinned images. Settings shows the space used and asks before a smaller size removes anything. Pins survive expiry. Recording stays opt-in. |
| ★ Clear a time range | Present | Core | Delete entries from a recent interval or clear the entire history. | ⌘K → Clear History… deletes what was copied in the last 5 minutes, 15 minutes, hour or day, every unpinned clip, or everything with its pins. Each choice shows its count and asks first, with Cancel selected. A time range keeps pinned clips and goes by when a clip was copied, not when it was last pasted. It leaves clips saved by 0.1.3 or earlier, which have no copy time, and says so. No custom interval and no undo. |
| Control pasting and recency | Present | Core | Choose paste or copy as primary, prefer plain text and optionally promote reused entries. | Settings → General → Paste can make Return copy instead of paste, and use plain text instead of keeping formatting. A pasted item moves to the top of its pinned or unpinned group, with no off switch. Clips pasted together move to the top in the order they were pasted in. Copying from history does not move it. Paste Sequentially does not move it either. ⌘J opens Paste As, which pastes a clip in upper or lower case, on one line, without extra spaces, as tidied JSON or as a link without its tracking codes. The stored clip stays as it was. |
| ★ Reuse a clip as a snippet | Present | Core | Edit or rename entries, share them or turn frequently used text into a snippet. | Create Snippet opens the editor from a text clip with its contents preserved. Existing drafts are protected. ⌘E edits a text clip in place and saves it as plain text, and ⌘Return saves and pastes it. ⌘R names any clip, and search finds the name. No sharing. |
| ★ Search and extract image contents | Present | Core | Search by recognized words, copy text from an image or decode a QR code. | Search finds the words and QR codes inside copied images, and the preview shows both. ⌘T copies the text, and ⌘K copies a QR code or opens its link. The password in a Wi-Fi code and the secret in a login code are not kept. Reading happens on this Mac and can be turned off. New copies are read at once, older images on power or when selected. Text under about 11 pixels high can lose words. Other barcodes and image files copied from Finder are not read. |
| ★ Paste sequentially | Present | Core | Walk backward through copies with repeated invocations, optional line breaks and a timeout or manual reset. | Paste Sequentially pastes the newest copy, then the one before it on each press of its hotkey, when the keys are let go. A new copy, a timeout of 10 seconds, 1 minute or 5 minutes, or Restart Paste Sequence starts again. An optional line break follows each text, which is then pasted as plain text. It takes the latest copies one at a time, with no choosing. No default hotkey. |
| Manage remote copies and previews | Missing | Core | Choose whether to capture Universal Clipboard items immediately and fetch visual previews for links. | Only local pasteboard changes are observed. No cross-device capture policy or link cards. |

[Back to areas](#review-by-area)

## Snippets and placeholders

**Raycast** · [Snippets](https://manual.raycast.com/snippets) · [Dynamic placeholders](https://manual.raycast.com/dynamic-placeholders) · [Import and export](https://manual.raycast.com/import-export)

**Cut and Run** · [Snippets](../Sources/MaceyCore/Snippets.swift) · [SnippetTemplate](../Sources/MaceyCore/SnippetTemplate.swift) · [SnippetStore](../Sources/MaceyKit/SnippetStore.swift) · [SnippetEditorModel](../Sources/MaceyKit/SnippetEditorModel.swift) · [SnippetsScreenModel](../Sources/MaceyKit/SnippetsScreenModel.swift) · [SnippetExpander](../Sources/MaceyKit/SnippetExpander.swift) · [SnippetInserter](../Sources/MaceyKit/SnippetInserter.swift) · [SnippetServicesTests](../Tests/MaceyKitTests/SnippetServicesTests.swift) · [SnippetTransfer](../Sources/MaceyCore/SnippetTransfer.swift) · [SnippetSettingsView](../Sources/MaceyKit/Views/SnippetSettingsView.swift) · [PasteSettings](../Sources/MaceyKit/PasteSettings.swift) · [PasteAccessScreenModel](../Sources/MaceyKit/PasteAccessScreenModel.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Save and insert text | Present | Core | Create, edit, delete, search, copy and paste reusable text with an optional expansion keyword. | Search Snippets supports these operations, groups by folder and keeps an unfinished draft when the panel closes. ⌘N creates and ⌘E edits. Paste needs Accessibility. Without it, a prompt explains how to allow it or switch to copying. |
| Find a template | Partial | Core | Match name, keyword or body. Assign multiple tags, filter by tag and pin common items. | Matches name, keyword or one folder. Text that occurs only inside the snippet body is invisible to search. No tags or pins. |
| Manage templates | Partial | Core | Start creation directly from root, duplicate a snippet, warn before deletion and select the primary action. | Start in Search Snippets or create from a text clip. Settings → General → Paste sets whether Return pastes or copies, shared with clipboard history. No direct root creation command or duplication, and Delete Snippet acts without a warning. |
| Expand immediately | Present | Core | Replace a typed trigger in the foreground app, with a global off switch. | Opt-in Accessibility monitoring expands the longest matching suffix. Triggers are case-sensitive, 2–32 characters without spaces, with conflict checks. |
| Control expansion boundaries | Partial | Core | Wait for a delimiter, keep or discard it, allow expansion inside words and exclude applications. | A matching suffix expands immediately, including within longer words. No word-only option, delimiter mode or per-app exclusion. |
| Tune expansion reliability | Missing | Core | Set insertion timing and clipboard response time, choose a completion cue and resolve macOS text replacement conflicts. | No user controls for timing or coordination with system replacements. |
| Insert dynamic values | Partial | Core | Use clipboard text, cursor, date, time, weekday, UUID, calculations, snippet references and historical clipboard entries where supported. | Only exact lowercase `{date}`, `{clipboard}` and `{cursor}` expand. The first cursor sets caret placement. Import and editing warn about unsupported placeholders and preserve them literally. The clipboard token can read current text independently of recording. |
| Prompt for values | Missing | Core | Reuse named arguments, defaults and dropdown choices. Format dates, apply offsets, or chain case and whitespace transformations. | No argument form or transformations. For example, `{argument name="client"}` would be pasted literally. |
| Bring an existing library | Present | Core | Import JSON or migrate from other expanders and macOS text replacements. Review conflicts and export snippets separately. | Settings → Snippets imports and exports JSON arrays with name, text and optional keyword and folder. Preview and correct conflicts before saving. No direct macOS replacement migration or general placeholder translation. |

[Back to areas](#review-by-area)

## Window management

**Raycast** · [Window management](https://manual.raycast.com/window-management) · [Mac window commands](https://www.raycast.com/core-features/window-management) · [Navigation](https://manual.raycast.com/navigation) · [Plans](https://www.raycast.com/pricing)

**Cut and Run** · [WindowLayout](../Sources/MaceyCore/WindowLayout.swift) · [WindowManager](../Sources/MaceyKit/WindowManager.swift) · [WindowsScreenModel](../Sources/MaceyKit/WindowsScreenModel.swift) · [WindowsView](../Sources/MaceyKit/Views/WindowsView.swift) · [HotKeySettings](../Sources/MaceyKit/HotKeySettings.swift) · [WindowLayoutTests](../Tests/MaceyCoreTests/WindowLayoutTests.swift) · [WindowManagerTests](../Tests/MaceyKitTests/WindowManagerTests.swift) · [WindowSettings](../Sources/MaceyKit/WindowSettings.swift) · [SavedLayout](../Sources/MaceyCore/SavedLayout.swift) · [WindowArranger](../Sources/MaceyKit/WindowArranger.swift) · [SavedLayoutsScreenModel](../Sources/MaceyKit/SavedLayoutsScreenModel.swift) · [SavedLayoutsTests](../Tests/MaceyKitTests/SavedLayoutsTests.swift) · [Window guide](../docs/window-management.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Tile the focused window | Present | Core | Snap to halves, corner quarters, thirds or two-thirds. Maximize, center and restore. | 17 commands in all. Four halves, four quarters, five third-based regions, Maximize, Center, Next Display and Restore. Search, previews and individual hotkeys are wired. The default key set is opt-in. |
| Undo the last placement | Present | Core | Restore prior size and position. | Keeps one previous frame per window for up to 50 windows in memory. Restore consumes the saved frame. After size cycling it returns to the frame before the first step. Restoring a saved layout is not recorded, so it has no undo. |
| Move across displays | Partial | Core | Move in either direction between monitors and between adjoining macOS Spaces. | Next Display wraps in screen order and scales the window proportionally. No reverse or Space command. |
| Use more placements | Missing | Core | Maximize one axis, move to an edge, toggle native full screen, use fourths or sixths, or type a size or position. | Maximize fills the usable display area, less any gap you set. No native full-screen toggle, one-axis maximize, move to an edge without resizing, column fourths, sixths, or typed size and position. |
| Adjust tiling behavior | Partial | Core | Set screen and window gaps, cycle sizes on repeat, leave room for Stage Manager and choose shortcut presets. | Settings → General sets one gap of 0 to 64 points around and between windows, and can cycle repeated halves through one half, two thirds and one third. Both are off by default. No separate screen gap, Stage Manager allowance or choice of shortcut presets. |
| Choose a grid region | Missing | Core | Draw a region on an overlay and restore the window later. | Previews illustrate predefined rectangles without interactive region selection. |
| Define a placement | Missing | Pro | Create, duplicate and invoke named commands with absolute or relative dimensions and offsets, including via deeplink. | Layout positions are fixed in code. You can change a layout’s hotkey and alias, the gap and size cycling. Saved layouts move only windows of the apps they recorded, not whichever window is in front. No custom placements, dimensions, offsets or deeplinks. |
| Restore a workspace | Partial | Pro | Capture a current layout or arrange several apps per display, with launch arguments and rules for other windows. | Saved Window Layouts records open, unminimized windows under a name, then moves and resizes them back across displays. Apps that are not open are listed, not launched. No hotkey per layout, launch arguments, editing of positions or rules for other windows. |

[Back to areas](#review-by-area)

## System and personal tools

**Raycast** · [System commands](https://manual.raycast.com/system-commands) · [Mac system actions](https://www.raycast.com/core-features/system) · [Search bar](https://manual.raycast.com/search-bar) · [Calendar](https://manual.raycast.com/calendar) · [Navigation](https://manual.raycast.com/navigation)

**Cut and Run** · [CommandCatalog](../Sources/MaceyCore/CommandCatalog.swift) · [AppDelegate](../Sources/MaceyKit/AppDelegate.swift) · [SystemServices](../Sources/MaceyKit/SystemServices.swift) · [Models](../Sources/MaceyCore/Models.swift) · [SettingsView](../Sources/MaceyKit/Views/SettingsView.swift) · [SystemCommandRunner](../Sources/MaceyKit/SystemCommandRunner.swift) · [SystemCommandTests](../Tests/MaceyKitTests/SystemCommandTests.swift) · [SettingsModel](../Sources/MaceyKit/SettingsModel.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Run Mac system commands | Partial | Core | Lock, sleep, restart, log out, shut down or sleep displays. Adjust volume, mute, change appearance or show the desktop. | Bind or search Lock Screen, Sleep Mac and Sleep Displays. Lock needs Accessibility and posts the system shortcut. Sleep uses fixed system commands. No restart, logout, shutdown, volume, appearance or desktop controls. |
| Manage Finder and apps in bulk | Missing | Core | Toggle hidden files, open or empty Trash, eject disks, hide others, unhide or quit several apps with exceptions. | Reveal in Finder selects a path. No disk, Trash, Finder preference or bulk app controls. |
| Open a settings pane | Present | Core | Search for a specific System Settings destination or Raycast preference by name. | Root search finds the System Settings panes this Mac has, by English name or keyword, including General and nine Privacy & Security sections, and Return opens one. Cut and Run’s own preferences are not listed, and there are no links to a setting deeper inside a pane. |
| Search and create contacts | Missing | Core | Find Apple Contacts, copy fields, open a record or create one with labeled phone numbers, addresses and emails. | No contact source, editor or contact actions. |
| Check and manage a calendar | Missing | Core | Search events, choose calendars, create events, respond to invites, block time, contact attendees and copy availability. | No Calendar integration, event search, event creation or availability copying. Cut and Run can open the Calendar app like any other app. |
| Join meetings | Missing | Core | Surface the next call in root search or the menu bar. Join manually or automatically, with optional confirmation, camera preview and Granola transcription. | No agenda, conference-link detection, timed join or meeting integration. |

[Back to areas](#review-by-area)

## Writing, notes and focus

**Raycast** · [Mac releases](https://www.raycast.com/changelog/macos) · [Emoji and symbols](https://manual.raycast.com/emoji-symbols) · [Translate](https://manual.raycast.com/translate) · [Mac v2.17](https://www.raycast.com/changelog/macos/2-17) · [Notes](https://manual.raycast.com/notes) · [Mac v2.10](https://www.raycast.com/changelog/macos/2-10) · [Notes FAQ](https://www.raycast.com/core-features/notes) · [Focus](https://manual.raycast.com/focus)

**Cut and Run** · [CommandCatalog](../Sources/MaceyCore/CommandCatalog.swift) · [RootSearch](../Sources/MaceyCore/RootSearch.swift) · [SnippetsScreenModel](../Sources/MaceyKit/SnippetsScreenModel.swift) · [AskAIScreenModel](../Sources/MaceyKit/AskAIScreenModel.swift) · [AppDelegate](../Sources/MaceyKit/AppDelegate.swift) · [Emoji](../Sources/MaceyCore/Emoji.swift) · [EmojiData](../Sources/MaceyCore/EmojiData.swift) · [EmojiSupport](../Sources/MaceyKit/EmojiSupport.swift) · [EmojiStore](../Sources/MaceyKit/EmojiStore.swift) · [EmojiScreenModel](../Sources/MaceyKit/EmojiScreenModel.swift) · [EmojiView](../Sources/MaceyKit/Views/EmojiView.swift) · [EmojiTests](../Tests/MaceyCoreTests/EmojiTests.swift) · [EmojiStoreTests](../Tests/MaceyKitTests/EmojiStoreTests.swift) · [EmojiScreenTests](../Tests/MaceyKitTests/EmojiScreenTests.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Pick emoji and symbols | Present | Core | Search Unicode names, categories and custom keywords. Pin, choose skin tones, copy or paste. Use colon completion in Raycast fields. | Search Emoji and Symbols opens a grid of 1,923 emoji and 415 text symbols, by Unicode category until you type. Search finds CLDR names and English keywords. Return pastes and ⌘Return copies. ⌘P pins, recent picks are listed, and one skin tone applies to all. Emoji newer than the running macOS are left out. No custom keywords, colon completion, mixed skin tones or search from the root. |
| Define a word | Missing | Core | Look up typed or selected text with Define Word, documented in the Mac release notes. | No dictionary command or selection lookup. |
| Translate | Missing | Pro | Detect languages, translate inline or in a dedicated split view, swap languages and paste back. Create custom pairs and start from selected text. | A user can ask Claude manually. There is no automatic translation result, language picker or selection workflow. |
| Capture and edit notes | Missing | Core | Create a daily or standalone note, format headings and tasks, insert images, collapse sections and navigate between notes. | Snippet editing serves reusable text. No floating document editor, task mode or daily note command. |
| Organize and recover notes | Missing | Mixed | Search, pin and revisit notes. Restore deleted notes within 60 days. Pro adds sync and deleted-note previews. | No notes library, trash, restore action or attached-note context for AI. |
| Block distractions | Missing | Core | Start a timed or open-ended session with a goal, block or allow apps and sites, reuse categories, pause for breaks and restore apps. | No session timer, website rules or app blocking. |
| Integrate focus sessions | Missing | Core | Track progress in the menu bar, reuse a session, invoke Apple Shortcuts actions or control it with deeplinks. | No focus state, Shortcuts actions or incoming session links. |

[Back to areas](#review-by-area)

## Extensions and automation

**Raycast** · [Extensions](https://manual.raycast.com/extensions) · [Store](https://www.raycast.com/store) · [Extension API](https://developers.raycast.com/) · [Script commands](https://manual.raycast.com/script-commands) · [Deeplinks](https://developers.raycast.com/information/lifecycle/deeplinks) · [Widgets](https://manual.raycast.com/widgets) · [Plans](https://www.raycast.com/pricing)

**Cut and Run** · [CommandCatalog](../Sources/MaceyCore/CommandCatalog.swift) · [Models](../Sources/MaceyCore/Models.swift) · [AppDelegate](../Sources/MaceyKit/AppDelegate.swift) · [LauncherRootView](../Sources/MaceyKit/Views/LauncherRootView.swift) · [SystemServices](../Sources/MaceyKit/SystemServices.swift) · [project.yml](../project.yml) · [ScriptStore](../Sources/MaceyKit/ScriptStore.swift) · [ScriptRunner](../Sources/MaceyKit/ScriptRunner.swift) · [ScriptCommandsTests](../Tests/MaceyKitTests/ScriptCommandsTests.swift) · [ScriptRunnerTests](../Tests/MaceyKitTests/ScriptRunnerTests.swift) · [Script guide](../docs/script-commands.md) · [ScriptMetadata](../Sources/MaceyCore/ScriptMetadata.swift) · [ScriptRunCenter](../Sources/MaceyKit/ScriptRunCenter.swift) · [ScriptScreenModels](../Sources/MaceyKit/ScriptScreenModels.swift) · [LauncherSettingsView](../Sources/MaceyKit/Views/LauncherSettingsView.swift) · [ScriptMetadataTests](../Tests/MaceyCoreTests/ScriptMetadataTests.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Install extensions | Missing | Core | Browse compatible public or private extensions, install and configure them, disable commands, update or uninstall. | One chosen folder can supply local scripts, and Hide in Settings → Launcher removes built-in commands and apps from search. No extension store, package installation, per-extension configuration or update management. |
| Use third-party services | Missing | Core | Store examples include Chrome tabs and bookmarks, Linear issues, Slack messages, VS Code projects, 1Password and a screen color picker. | Apps, Quicklinks and personal scripts can reach services. There are no bundled equivalents to these Store integrations or a runtime for Raycast extensions. |
| Build and distribute extensions | Missing | Core | Develop with React, TypeScript and Node, use host UI and APIs, test locally and publish to the Store. | Scripts with Raycast metadata can use the interpreter named in their first line, including Node. Plain `.sh` files run with `/bin/sh`. Native screens still require Swift changes and a rebuild. No public extension API, SDK or publishing channel. |
| Run script commands | Partial | Core | Create or index scripts from selected directories, expose metadata, arguments and output modes, bind shortcuts and route fallback text to scripts. | One chosen folder supports Raycast metadata: icons, up to three arguments, output modes and confirmation. A shortcut opens a script and Return runs it. Scripts with metadata keep running when the panel hides, up to 30 seconds. No script creation, `inline` refresh or fallback routing. |
| Invoke commands from other apps | Missing | Core | Copy command deeplinks and open them from scripts or other apps, passing supported arguments. | Can open external URLs. No registered incoming URL scheme or command router in the app target. |
| Build a widget row | Missing | Core | Add, resize, reorder and interact with weather, agenda, media, notes, AI usage or extension widgets above empty search. | Favorites, Suggestions and Commands appear on empty search. No widget host, background refresh or widget actions. |

[Back to areas](#review-by-area)

## Quick AI and conversations

**Raycast** · [Quick AI](https://manual.raycast.com/ai/quick-ai) · [AI chat](https://manual.raycast.com/ai/ai-chat) · [Screen awareness](https://manual.raycast.com/ai/screen-awareness) · [AI commands](https://manual.raycast.com/ai/ai-commands) · [Dictation](https://manual.raycast.com/ai/dictation) · [AI privacy](https://manual.raycast.com/ai/raycast-ai-privacy-security)

**Cut and Run** · [AskAI](../Sources/MaceyCore/AskAI.swift) · [AskAIScreenModel](../Sources/MaceyKit/AskAIScreenModel.swift) · [AnswerView](../Sources/MaceyKit/Views/AnswerView.swift) · [SlaudeAIService](../Sources/MaceyKit/SlaudeAIService.swift) · [LauncherModel](../Sources/MaceyKit/LauncherModel.swift) · [AskAIScreenModelTests](../Tests/MaceyKitTests/AskAIScreenModelTests.swift) · [APIKeyStore](../Sources/MaceyKit/APIKeyStore.swift) · [AIPrompts](../Sources/MaceyCore/AIPrompts.swift) · [AIPromptRunModel](../Sources/MaceyKit/AIPromptRunModel.swift) · [SelectionReader](../Sources/MaceyKit/SelectionReader.swift) · [AIPromptRunTests](../Tests/MaceyKitTests/AIPromptRunTests.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Ask from the launcher | Present | Pro | Start Quick AI from a command, fallback or Tab. Stream the answer and ask follow-ups in the same panel. | Tab submits nonempty root text when a key is present. Ask AI streams Claude responses, sends completed turns as context, supports stop and retry after interruption, and can start a new chat. |
| Use the response | Partial | Pro | Paste back or copy, copy code, change wrapping and regenerate a successful turn with the same or a different model. | Answers and individual code blocks can be copied. The answer of a saved prompt can also replace the selection or be pasted at the cursor, as plain text. No paste-back from Ask AI, wrap control or explicit regeneration of a completed answer. |
| Continue a conversation | Partial | Pro | Transfer history, attachments and model into AI Chat, or step through recent Quick AI conversations. | ⌘Return opens a new claude.ai page with up to 4,000 characters of transcript or the initial question in the URL query. It does not resume a native thread. Dismissal drops the screen and cancels streaming. |
| Keep a chat library | Missing | Pro | Search titles and messages, pin, archive, branch, recover deleted chats and work in a floating window with background notifications. | One unsaved session. New Chat clears it. No searchable transcript store or independent chat window. |
| Edit and steer a chat | Missing | Pro | Edit a message, queue or steer later instructions, search within the thread and compact long context. | Follow-ups cannot be submitted during a stream. Earlier completed turns are sent as text, without compaction or branching. |
| ★ Attach context | Partial | Pro | Add files, images, clipboard items, notes or browser tabs. Inspect captured selection, controls and window contents before sending. | A saved prompt takes the text selected in the front app, the text you hand over with AI Prompts in Cut and Run… in another app's right-click or Services menu, or the text you copied last. It shows the whole request before it is sent, unless you trusted the prompt: then the selected or handed-over text is sent at once, and the panel says how much was sent and how it starts. Reading the selection needs Accessibility and skips password fields. The menu item needs no permission to send its text. A request stops at 12,000 characters. Some apps do not share their selection or show the menu item. No files, images, notes, browser tabs or window contents, and Ask AI takes only what you type. |
| ★ Run AI commands | Partial | Pro | Invoke built-in rewriting, explanation and code prompts or save a custom prompt with model, variables, tags and output behavior. | AI Prompts comes with Improve Writing, Fix Spelling and Grammar and Make Shorter, and you can edit them or add your own. Run one from the list, root search, its own hotkey, or AI Prompts in Cut and Run… in another app's right-click menu. The first run asks whether to trust the prompt, which sends later requests without a review, and Settings can change that. Then replace the selection or copy the answer. No variables, tags, model for one prompt, or highlighted changes. |
| Dictate anywhere | Missing | Mixed | Insert speech into a field, note or AI chat. Set vocabulary, per-app styles and rewrite strength. Review history. The free allowance is 2,000 words once. | No recording, transcription, dictation history, voice hotkey or custom vocabulary. |

[Back to areas](#review-by-area)

## AI providers and cost controls

**Raycast** · [Bring your own key](https://manual.raycast.com/ai/bring-your-own-key) · [Bring your own subscription](https://manual.raycast.com/ai/bring-your-own-subscription) · [Local models](https://manual.raycast.com/ai/local-models) · [Custom providers](https://manual.raycast.com/ai/custom-providers) · [Extension models](https://manual.raycast.com/ai/extension-models) · [AI credits](https://manual.raycast.com/ai/ai-credits) · [AI chat](https://manual.raycast.com/ai/ai-chat)

**Cut and Run** · [AskAI](../Sources/MaceyCore/AskAI.swift) · [APIKeyStore](../Sources/MaceyKit/APIKeyStore.swift) · [SettingsModel](../Sources/MaceyKit/SettingsModel.swift) · [AskAIScreenModel](../Sources/MaceyKit/AskAIScreenModel.swift) · [SlaudeAIService](../Sources/MaceyKit/SlaudeAIService.swift) · [SlaudeAIServiceTests](../Tests/MaceyKitTests/SlaudeAIServiceTests.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Bring an API key | Partial | Pro | Raycast requires a paid plan for personal keys. It verifies keys for Anthropic, Google, OpenAI and OpenRouter and documents provider-specific routing. | A single Anthropic key in Keychain goes to the Anthropic client. No launcher account is required. A rejected key is handled at request time. Provider usage can cost money. |
| Choose a model | Partial | Pro | Compare model capabilities, hide models, set defaults for different tasks and choose automatic routing or reasoning effort. | Six fixed Claude entries. A single choice persists and can change in the panel. Effort is fixed to low. Model availability was not tested against a live account. |
| Use other providers | Missing | Pro | Connect Claude or ChatGPT subscriptions, local or remote Ollama, custom compatible endpoints or extension-provided models. | There is one concrete streaming backend. A Claude website handoff does not authenticate the native client with a subscription. |
| Track hosted AI usage | Missing | Pro | View plan credits, usage and model-specific availability, with optional top-ups. | No bundled AI service, balance, subscription tiers or cost meter. This matters only if Cut and Run offers hosted inference. |

[Back to areas](#review-by-area)

## AI tools and reusable workflows

**Raycast** · [AI extensions](https://manual.raycast.com/ai/ai-extensions) · [MCP](https://manual.raycast.com/ai/model-context-protocol) · [Browser extension](https://manual.raycast.com/browser-extension) · [Automations](https://manual.raycast.com/ai/automations) · [Presets](https://manual.raycast.com/ai/presets) · [Skills](https://manual.raycast.com/ai/skills) · [Projects](https://manual.raycast.com/ai/projects) · [Personalization](https://manual.raycast.com/ai/personalization)

**Cut and Run** · [AskAI](../Sources/MaceyCore/AskAI.swift) · [AskAIScreenModel](../Sources/MaceyKit/AskAIScreenModel.swift) · [SlaudeAIService](../Sources/MaceyKit/SlaudeAIService.swift) · [AppDelegate](../Sources/MaceyKit/AppDelegate.swift)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Act through tools | Missing | Pro | Call built-in or installed tools for Finder, Calendar, Reminders, Clipboard, Terminal and other services, with permission choices. | The stream carries answer text and finish events. It cannot invoke launcher actions or request approval for a tool call. |
| Connect MCP clients and servers | Missing | Pro | Install and authenticate Model Context Protocol servers, control tool access and selectively share Raycast capabilities with other clients. | No MCP client, server, server import, connection approval or shared tools. |
| Use browser context | Missing | Pro | Read open tabs with the companion extension. Pair a browser for history and bookmarks, and grant further permissions to interact with pages. | Only outgoing web links. No browser extension, pairing or tab access. |
| Schedule AI work | Missing | Pro | Run prompts once or on a recurring schedule, choose a destination chat, review results and manage runs on an awake device. | Requests start from the foreground screen and stop when the screen is torn down. There is no scheduler or background queue. |
| Reuse presets and skills | Missing | Pro | Save instructions, models and tools as presets. Discover and invoke reusable sets of instructions for particular tasks. | Saved prompts hold an instruction only, with no model or tools, and Ask AI does not use them. Snippets can supply text only through manual insertion. |
| Organize work in projects | Missing | Pro | Group chats with instructions, project memory and a working directory. | There is no project state, workspace or conversation grouping. |
| Personalize across chats | Missing | Pro | Maintain a profile and inspect or manage remembered preferences across sessions. | The model choice persists. Conversation content has no cross-session memory or profile controls. |

[Back to areas](#review-by-area)

## Preferences and maintenance

**Raycast** · [Settings](https://manual.raycast.com/settings) · [Quickstart](https://manual.raycast.com/quickstart) · [Themes](https://manual.raycast.com/themes) · [Wrapped](https://manual.raycast.com/wrapped)

**Cut and Run** · [AppDelegate](../Sources/MaceyKit/AppDelegate.swift) · [SettingsModel](../Sources/MaceyKit/SettingsModel.swift) · [SettingsView](../Sources/MaceyKit/Views/SettingsView.swift) · [LauncherPanel](../Sources/MaceyKit/LauncherPanel.swift) · [LauncherModel](../Sources/MaceyKit/LauncherModel.swift) · [Theme](../Sources/MaceyKit/Theme.swift) · [SettingsTests](../Tests/MaceyKitTests/SettingsTests.swift) · [PanelFrameTests](../Tests/MaceyKitTests/PanelFrameTests.swift) · [LoginItem](../Sources/MaceyKit/LoginItem.swift) · [Launcher guide](../docs/launcher-settings.md) · [AppUpdating](../Sources/MaceyKit/AppUpdating.swift) · [SparkleUpdater](../App/SparkleUpdater.swift) · [Releasing guide](../docs/releasing.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Start at login and use the menu bar | Partial | Core | Launch at login and choose whether the menu bar icon is visible. | Settings → General has Launch at login and links to Login Items when macOS needs approval. The menu bar icon offers Show, Settings, Check for Updates…, Stop Running Scripts and Quit, and shows a dot while an update waits. No option to hide the icon. |
| Control the launcher window | Partial | Core | Choose mouse, active-window or primary display, adjust reset delay and configure Escape and Space behavior. | A non-activating panel follows the mouse display, hides on lost focus and resets on reopening. Escape closes actions, goes back, clears a root query or dismisses, in that order. |
| Adjust appearance | Partial | Core | Choose system, light or dark appearance, interface size and compact mode with optional favorites. | A 760-point dark panel adapts its height to content. No light mode, density control or collapsed empty state. |
| Create themes | Missing | Pro | Edit colors and gradients, switch themes and share or import them. | Colors and sizes are Swift constants. No theme library or editor. |
| Configure preferences | Partial | Core | Search settings, choose region and input source, customize individual extensions, configure connection settings and view release information. | General covers login, launcher backup, paste, window tiling, clipboard, scripts, Ask AI and updates, and shows the installed version. Launcher, Quicklinks, Snippets, Screenshots and Shortcuts cover launcher preferences, links, snippet transfers, the screenshot search and bindings. No preference search, regional override or connection settings. |
| Check for updates | Present | Core | Use About for version information, update checks, release notes and support. | Published builds check for updates daily and verify the signature of each one. A waiting update puts a dot on the menu bar icon and “Update Available” in its menu. Check for Updates… is in the menus. Settings → General shows the version and has a switch for the daily check. The update window links to the release page. No inline release notes or support flow, and local builds do not update. |
| Review usage | Missing | Core | Wrapped summarizes eligible users’ yearly app and command activity as a seasonal feature. | Usage records support ranking only. There is no user-facing usage report. |

[Back to areas](#review-by-area)

## Backup, sync and organizations

**Raycast** · [Import and export](https://manual.raycast.com/import-export) · [Cloud sync](https://manual.raycast.com/cloud-sync) · [Shared features](https://manual.raycast.com/teams/shared-features) · [Enterprise](https://manual.raycast.com/enterprise) · [Plans](https://www.raycast.com/pricing)

**Cut and Run** · [AppSupport](../Sources/MaceyKit/AppSupport.swift) · [ClipboardStore](../Sources/MaceyKit/ClipboardStore.swift) · [SnippetStore](../Sources/MaceyKit/SnippetStore.swift) · [SystemServices](../Sources/MaceyKit/SystemServices.swift) · [HotKeySettings](../Sources/MaceyKit/HotKeySettings.swift) · [APIKeyStore](../Sources/MaceyKit/APIKeyStore.swift) · [AppSupportTests](../Tests/MaceyKitTests/AppSupportTests.swift) · [SnippetTransfer](../Sources/MaceyCore/SnippetTransfer.swift) · [LauncherPreferencesStore](../Sources/MaceyKit/LauncherPreferencesStore.swift) · [ConfigurationBackup](../Sources/MaceyKit/ConfigurationBackup.swift) · [BackupSettingsView](../Sources/MaceyKit/Views/BackupSettingsView.swift) · [ConfigurationBackupTests](../Tests/MaceyKitTests/ConfigurationBackupTests.swift) · [Launcher guide](../docs/launcher-settings.md)

| Workflow | Status | Access | Raycast for Mac | Cut and Run today |
|---|---|---|---|---|
| Back up and restore | Partial | Core | Export an encrypted configuration, restore selected categories, recover from automatic backups or export just snippets and links as JSON. | Settings → General → Launcher backup exports aliases, favorites, fallbacks, hidden results, Quicklinks and shortcuts as plain JSON. Restore shows a review, then replaces them all. Snippets transfer separately and saved window layouts are excluded. No encryption, category selection, automatic backups or Raycast import. |
| Schedule exports | Missing | Pro | Set frequency, destination, retained copies and behavior on battery. | No scheduled backup jobs or retention settings for exports. |
| Sync between Macs | Missing | Pro | Choose categories such as snippets, themes, chats and layouts. Manage devices or delete cloud data. Clipboard history stays local. | Files and preferences stay on one Mac unless you move a launcher or snippet JSON export by hand. No account, sync transport, conflict resolution or device settings. |
| Share team resources | Missing | Org | Publish shared snippets, Quicklinks, AI commands, presets, dictation styles and private extensions. Free teams have sharing limits. | One local user library. No team membership, ownership, permissions or private catalog. |
| Administer a deployment | Missing | Org | Manage identity and provisioning with SAML, SCIM and MDM. Control clipboard history, sync, AI providers, extensions and MCP availability. | No organization identity layer, centralized policy management or enterprise deployment controls in the app. |

[Back to areas](#review-by-area)
