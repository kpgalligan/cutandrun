# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Cut and Run is a macOS 14+ menu bar launcher (Raycast-style): app/file/command search, calculator, clipboard history, snippets, window management and Ask AI. Swift 6 language mode, AppKit shell with SwiftUI content.

The app was called Macey. In anything a person reads, write "Cut and Run", never "Cut & Run". The `MaceyKit`/`MaceyCore` modules, `macey.*` command IDs (saved in usage history and hotkey settings) and the Keychain service `dev.macey.Macey` keep the old name on purpose: changing the last two orphans users' data. `AppSupport` migrates files and settings from Macey builds.

## Commands

```sh
swift build                                                    # libraries only, not the app
swift test                                                     # all tests (Swift Testing, not XCTest)
swift test --filter MaceyCoreTests                             # one target
swift test --filter MaceyKitTests.LauncherModelTests/escapeOrder   # one test

# The app itself: CutAndRun.xcodeproj is gitignored and generated from project.yml
xcodegen generate
xcodebuild -project CutAndRun.xcodeproj -scheme CutAndRun -configuration Debug -derivedDataPath build build
open "build/Build/Products/Debug/Cut and Run.app"

# Distribution, the configuration that ships: Release plus the updater. Build it, but don't launch an ad-hoc
# one: it cannot load Sparkle. The last three arguments are the Anthropic lever (Releases and updates).
xcodebuild -project CutAndRun.xcodeproj -scheme CutAndRun -configuration Distribution -derivedDataPath build \
  SWIFT_OPTIMIZATION_LEVEL=-O 'SWIFT_COMPILATION_MODE=$(CR_SWIFT_MODE_$(TARGET_NAME):default=wholemodule)' \
  CR_SWIFT_MODE_Anthropic=singlefile build
```

Change app target settings and Info.plist keys in `project.yml`, never in the generated project. Signing is in `Config/Signing.xcconfig`: ad-hoc unless the gitignored `Config/Signing.xcconfig.local` names a certificate. An ad-hoc rebuild loses its Accessibility grant. No linter or formatter is configured.

## Architecture

- `Sources/MaceyCore`: pure value types and logic (search ranking, calculator, layout geometry, clipboard/snippet models). Imports only Foundation/CoreGraphics; no AppKit, no I/O beyond the app directory scan.
- `Sources/MaceyKit`: `@MainActor @Observable` screen models, system services, persistence and SwiftUI views.
- `App/main.swift`: only starts `AppDelegate`, which is the composition root. All services are constructed and injected there.

### Screens and actions

`LauncherModel` owns a stack of `ScreenModel`s with `RootScreenModel` always at the bottom. Screens expose `SearchResult`s, whose `ResultAction`s carry an `ActionEffect` describing what to do. `LauncherModel.perform` dispatches on the effect:

- `.pushScreen` goes to the `makeScreen` closure supplied by `AppDelegate`.
- `.screenCommand` / `.dismissingCommand` go to the top screen's `perform(command:)` (the latter then hides the panel). Neither records usage.
- Everything else goes to `ActionPerforming` (`SystemActionPerformer`), records usage (which boosts ranking) and dismisses.

With the Cmd K list open, a key runs the row that shows it (`LauncherModel.keyLabel(for:)`), whatever row is selected. A key no listed row shows does nothing, except Shift Return, which is then Return. Repeats of Cmd Return and Cmd-letter shortcuts do nothing.

An open Cmd K list follows a selected result that changes but keeps its `id`: it stays open with the highlight on the same action `id`. When that action or the result is gone the list closes on its own, and Return then does nothing for `LauncherModel.returnHold`.

Cmd K on a running app adds its `AppControl`s, which `AppController` carries out. They record no usage, and one is refused when the app no longer offers it.

- Never offer an app control for Cut and Run. `SystemRunningApps.runningApp(at:)` leaves it out.
- Force Quit happens only after the confirmation, whose default is Cancel, and only to the process that was running when it was asked: `AppController.perform` looks an app up once. Finder has no Force Quit.
- `NSRunningApplication.hide()` returns false even when the app hides, so Hide goes by `isHidden`, never by that result.
- Restart never forces. Its deadline is one `ContinuousClock` instant, checked again just before the app is opened, never a count of sleeps: an alert stops every main-actor task while it is up. Nothing is shown during the wait, and nothing at its end when the app is in front.

System Settings panes come from `SettingsPaneCatalog`, limited to the extensions `SystemSettingsScanner` finds once per launch. They reach `RootSearch` as their own list.

- Panes are not `CommandCatalog` commands or `HotKeyAction`s: no alias, favorite, Hide or hotkey, and nothing in `ConfigurationBackup`. Their `settings:<key>` ids are saved in `usage.json`: never rename a key.
- With no usage, a pane ranks below every app, command and Quicklink of its match tier. A pane found by a keyword or a substring of its title stays below every row whose title, or a word of whose title, starts with the query, whatever its usage (`SettingsPane.weakMatchCeiling`). Only the learned choice (`UsageStore.preferredID`) lifts it.
- No pane title or keyword may match "music" or "calendar".

On an image clip whose text was read, Cmd T copies the text, and the plain-text commands (`paste-plain`, `copy-plain`) act on the text instead of the image.

Adding a screen touches: `ScreenID` (`Models.swift`), a `CommandDescriptor` in `CommandCatalog.all`, the `makeScreen` switch in `AppDelegate`, and the `as?` chain in `LauncherRootView.screenBody`. A missing case in the last two fails silently (no push, or an empty body). Screens with their own text fields also need handling in `Views/SearchField.swift`.

`PanelController` hosts the SwiftUI root in a non-activating `NSPanel`, resizes it to the height the view reports, and hides it on losing key focus. Hiding or re-showing pops to the root and calls `teardown()` on removed screens.

### System integration

- Because the panel is non-activating, paste, snippet and layout actions target `FrontAppTracker.current`, the last active app other than Cut and Run.
- Cut and Run must ignore its own side effects: pasteboard writes carry `SystemClipboard.ownWriteType` so clipboard history skips them, and posted key events carry `SystemPaster.syntheticEventTag` so `SnippetExpander` treats them as word boundaries. Any new pasteboard write or synthetic event needs the same marker.
- Copies marked concealed, transient or auto-generated are never recorded.
- RTF and HTML copied beside text are opaque bytes: store and write them back unchanged, and never pass them to `NSAttributedString`, WebKit or any other parser. Previews show the plain text.
- Open on an image clip hands other apps a copy in `ClipboardStore.defaultOpenedImagesDirectory`, never the stored file. Delete and every Clear History choice remove a clip's unchanged copies. A copy another app changed is never overwritten and goes only in the sweep, a day after its last open or change.
- The clip preview (`ClipPreviewScrollView`) is a TextKit 2 `NSTextView`. Never read its `layoutManager`: that switches it to TextKit 1.
- Clipboard history, snippet expansion and layout hotkeys are all off by default. While clipboard history is off, pasteboard contents are not read.
- Clipboard history limits: the history size (1,000 unpinned clips by default), 25 MB of unpinned text (text and QR codes read from images included) and the image limit (1 GB of unpinned images by default). Limits remove clips only on a new copy or a confirmed smaller limit, never at launch or when Settings opens.
- Text in copied images is read on this Mac by `VisionTextRecognizer`, the only file that imports Vision; everything else uses the `TextRecognizing` protocol. `ImageTextReader` reads one image at a time: new copies and the selected image at once, older images only on power. Nothing is read while clipboard history or "Read text and QR codes in images" is off, and turning that setting off deletes the text and the codes.
- `VisionTextRecognizer` reads an image in overlapping tiles of at most 1,024 px, because Vision misses small text in a larger image; `ImageTextLayout` (MaceyCore) joins and orders the lines. Give Vision each tile as a bitmap of its own, never a `CGImage.cropping(to:)` result: that crashed Core Image.
- The text read in an image is `ClipItem.imageText`, kept only in the clipboard history's `history.json`. Never log it, and change it only through `ClipboardStore.setImageText`.
- QR codes in copied images are read by `VisionTextRecognizer.codes`, symbology `.qr` only: the tiles at every halved size, plus one whole read drawn at no more than `wholeReadSide` px a side. Never give Vision a larger image: that costs hundreds of MB.
- The codes of an image are `ClipItem.imageCodes`. They change only through `ClipboardStore.setImageCodes`, are never logged and go wherever the image text goes: search, the text budget, a recopy, Delete, Clear and the setting.
- `ImageCode(payload:)` is the only maker of stored codes. It never keeps a Wi-Fi password or an `otpauth` secret, and tests the scheme whatever its case, white space and control characters. `ImageCode` may only gain optional fields, never an enum: one value an older build cannot decode empties its history.
- A code is opened only from its Cmd K row and only as `ImageCode.webURL`. Every other address is shown and copied, never opened. Show a code only as `displayText`.
- No case of `ImageCodesState` or `ImageTextState` may be called `none`: on the optional state `.none` means "not an image".
- The unread notice (`ClipboardScreenModel.unreadNotice`) counts one class of unread images, says only what is true of all of them and fits one line of the panel.
- The raw values of `ClipboardRetention` are the days saved in the settings: never renumber one. A longer age limit removes nothing.
- `history.json` may only gain optional `ClipItem` fields, never a new `ClipKind` raw value. Shipped builds ignore a field they do not know, but an unknown `kind` makes `ClipboardStore.init` load an empty history, which the next copy writes over the file.
- The Emails filter is derived. `ClipItem.isEmailAddress` works it out from the text on each use, so it covers old clips and follows edits: never store it and never add a `ClipKind` for it. `ClipClassifier.isEmailAddress` reads at most 1,025 bytes of a clip and looks for `@` before it parses anything. Keep that order, never take the length of the whole text first (it is not stored for text bridged from the pasteboard), and never run a regex or `NSDataDetector` over clip text.
- A clip's text changes only through `ClipboardStore.update`, which drops its RTF and HTML. An edit trims nothing: the limits apply at the next copy.
- Unsaved clip edits stay in memory (`ClipboardStore.editDrafts`, added only by `setEditDraft`) until they are saved or discarded, the app quits or the clip leaves the history. Never write them to disk, and never keep one for a clip that is gone: Delete and Clear must remove every copy of a clip's text.
- `ClipItem.copiedAt` is the last copy or paste (`moveToTop` changes it) and decides order, day sections, the row's time and retention. `recordedAt` is the last real copy: only `ClipboardStore.record` sets it, pasting and editing leave it alone, and the time ranges of Clear History go by it.
- A clip without `recordedAt` was saved by 0.1.3 or earlier, and its `copiedAt` may be a paste time. A time range never deletes it: the confirmation counts it and says it stays.
- What was confirmed is what is deleted. The Clear History confirmation fixes a `ClipDeletionPlan` of clip ids and copy times, and bulk deletion goes only through `ClipboardStore.delete(_:)` with that plan. Never delete a copy that arrived later, not even one that merged into a counted clip and so has its id, and never run a bulk deletion on a single command.
- Clipboard search must list exactly what `range(of:options: .caseInsensitive)` finds in a clip's name, text, image text, QR codes, source app and type. The byte scan in `ClipNeedle` decides only ASCII text between ASCII neighbours. `ClipboardHistory.sections` may spread the clips over cores, but never replace `String.range(of:)`: `NSString.range(of:)`, folding and "a non-ASCII query needs non-ASCII text" all give other results. An email clip's type is both "Email" and its kind's label, so "text" still finds it.
- Paste Sequentially (`PasteSequencer`) fixes its walk through the history at the first press. Only a recorded copy (`ClipboardStore.copiesRecorded`), the timeout or Restart Paste Sequence starts it again.
- A sequential paste never calls `moveToTop` and ignores `copyInstead`. It calls the watcher's `poll()` before reading history, and waits `settle` after every paste so the next pasteboard write cannot overtake a Cmd V.
- Every `PasteSequencer` failure goes through `report`. Presses made while its alert is up arrive only after it closes, so they are dropped after the `afterAlert` wait, not before.
- Paste As (`PasteAsScreenModel`, `macey.paste-as`) is reached only from a clip, by Cmd J or Cmd K, like `.pasteAccess` and `.clipDeletion`: no `CommandCatalog` entry, hotkey, alias or usage record. The changes are pure functions in `PasteTransforms` (MaceyCore).
- Paste As never changes the stored clip. The text, results and previews are never logged, saved or recorded, never reach `ClipboardStore.update` or `record`, and `teardown()` drops them. What is written is the stored result the preview was cut from, never one computed again.
- When the clip is gone or its text changed, Paste As pastes and copies nothing and says so. A change that cannot be done keeps its row, says why and has no `selectedResult`. An invalid JSON row stays first and selected, so that Return after Cmd J never pastes another change.
- Paste and copy in Paste As are `.screenCommand`s that call `dismiss` themselves, never `.dismissingCommand`, which would close the panel when a guard let nothing be pasted or copied.
- No hold on Return or Cmd Return in Paste As: they act as soon as the changes are listed, and one pressed while a long text is worked out is dropped, never run later. `clickHold` guards only a double-click that began on the Cmd K row.
- `PasteAsScreenModel.init` calls `PasteTransforms.isShort` before any other work on the text. Only a short text is worked out on the main actor. `isShort` never takes the length of the whole text.
- A clip of kind `code` gets no Remove Extra Spaces, which would remove its indentation. A link gets no change of case. `cleanLink` works on the raw bytes, never on a rebuilt `URLComponents` string, and keeps a name when in doubt.
- `PasteTransforms.tidyJSON` is a strict scanner of its own, because `JSONSerialization` loses key order, repeated keys, digits and escapes. It reads UTF-8 bytes or Unicode scalars, never Characters: a quote followed by a combining mark is still a quote.
- In code the clips chosen with Cmd S to be pasted together are the `picks`; `selectedItem` and `select(id:)` are the highlighted row. In text a person reads, "select", "deselect" and "selected" mean the picks only and come with "clip", a count or a number, and the highlighted row is "this clip".
- The picks live only in `ClipboardScreenModel` and go with `teardown()`, when the panel hides. The joined text is never recorded, logged or saved: it is written only through `ClipboardAccess.write`, whose marker keeps it out of the history.
- `ClipJoin.text(of:)` (MaceyCore) is the one definition of the text a clip adds. `PasteAsScreenModel.offers` uses it too.
- Paste and copy of the picks are `.screenCommand`s that call `dismiss` themselves, never `.dismissingCommand` or `.pushScreen(.pasteAccess…)`: the prompt opens through `askForAccess`, so that its Use Copy joins the clips as the refused paste would have.
- While clips are picked no command acts on the highlighted row alone, and Delete is not reachable. A new key of the clipboard screen must say what it does then.
- A paste of the picks moves them with one `moveToTop(ids:at:)`, because every commit writes the whole history. It does not start the `PasteSequencer` walk again.
- macOS can add the modifiers held on the keyboard to posted key events, whatever `event.flags` says. Before pasting a clip, wait for `HeldModifiers`. `SystemPaster.insert` does not wait: a typed keyword must be replaced before the user types on.
- `SystemPaster` sends Cmd V, so it must not be a registered hotkey. `PasteSequencer` checks this and reports it.
- `AccessibilityPermission.isGranted` never prompts; `request()` does, so call it only in response to a user action.
- Window rects use Accessibility coordinates (top-left origin); convert `NSScreen` frames with `WindowGeometry.flipped`.
- Switch Windows lists and controls other apps' windows through `WindowListing`, implemented by `SystemWindowAccess`. `AXUIElementSetMessagingTimeout` applies only to the exact element object it is called on, so set it on every element before messaging it, and never change the process-wide timeout.
- The gap and size cycling for tiled windows (`WindowSettings`, passed to `WindowManager` as `WindowTiling`) are both off by default. With the defaults, layouts keep their original frames.
- Saved window layouts are captured and restored by `WindowArranger`. A restore only moves and resizes windows that are already open; it launches, closes, raises and focuses nothing, and bypasses `WindowManager`. Window handles leave `openWindows()` with the 1 s action timeout already set.
- Global hotkeys are Carbon registrations that live as long as the returned object. `HotKeySettings` rejects conflicts with other actions and with the fixed layout bindings in `WindowHotKeys`.

### Ask AI

`SlaudeAIService` streams through the `Anthropic` product of the `Slaude` package, pinned by revision because it has no tags. It is the only source file that imports `Anthropic`; everything else uses the `AIStreaming` protocol and `AIRequest`/`AIError` types. The API key comes only from the Keychain (`KeychainAPIKeyStore`), never the environment. Selectable models are in `AIModelCatalog` (`MaceyCore/AskAI.swift`).

### AI prompts

Three screens: `AIPromptsScreenModel` (`macey.ai-prompts`, the list), `AIPromptEditorModel` and `AIPromptRunModel`, which reads the selection or takes given text, shows the request, sends it and pastes or copies the answer. `AIPromptRequest` (MaceyCore) builds the request, `AIPromptStore` keeps the prompts, and `SystemSelectionReader` is the only code that reads a selection.

- Nothing is sent before `.review` was shown for `returnHold` and Return was pressed, except on a trusted prompt while Cut and Run is not the active app (`appIsActive`, read once in `make` from `NSRunningApplication.current.isActive`; `NSApp.isActive` is true whenever the panel shows) or on given text, for which `appIsActive` is not consulted. That sends the given text, the selection read in `make`, or the copied text that a "Sends now" row showed, which only `.noFocus` and `.unsupported` offer.
- `service.stream` is called only in `AIPromptRunModel.send`, with `preview.request` itself. A changed model, prompt or text builds a new `preview` in `.review` and starts the hold again.
- `AIPrompt.trusted` is nil until the first run asks. The choice made there is saved only when a request is sent, never on Cancel, without a key or while Return is held.
- On a trusted prompt the clipboard is read when `.blocked` appears, to show what Use Copied Text would take. On `.secureField`, and on a prompt that is not trusted, it is never read before that row is chosen.
- For `returnHold` every command but Cancel and Stop does nothing. The hold starts when `.blocked`, `.review`, `.failed` or `.stopped` appears, when a request is sent, when a paste is refused, and when Return or Cmd Return is pressed while a request runs (`returnPressedWhileBusy`). The end of the stream does not start it. So a command of the run screen must be a `.screenCommand`, never a `.dismissingCommand`, which would close the panel while it is held.
- While a request runs `selectedResult` is nil, so Return, Cmd Return and Cmd K start nothing. Stop is a button.
- A prompt's hotkey (`HotKeyAction.prompt`) only opens the run screen, and does nothing while the panel shows that prompt's run. It never pastes. Deleting a prompt frees its hotkey; a prompt that is merely missing keeps it reserved.
- The message puts the user's text before the instruction and the fixed instructions, and the review shows it in that order: the text must be in view without scrolling.
- The selection is read only in `AIPromptRunModel.make` and again in `paste`, never when the launcher opens, never from a secure field, and never cut. One read takes at most `SystemSelectionReader.budget` in total, with a timeout set on every element before each call.
- Never read a selection with a synthetic Cmd C, and never set `AXEnhancedUserInterface` or `AXManualAccessibility` for it.
- Selected text and answers are never logged, cached or written to disk, and an answer never enters `history.json`: it reaches the pasteboard only through `ClipboardAccess.write`, which marks it as Cut and Run's own write. Hiding the panel pops to the root, and `teardown()` drops both.
- The right-click item "AI Prompts in Cut and Run…" is one `NSServices` entry in `App/Info.plist` with no return type. Its `NSMessage` is `AIPromptServiceProvider.message`. The handler reads only the string of the pasteboard it is given, writes to no pasteboard and returns; the panel opens on a later turn, because the other app waits for the call.
- Given text lives only in `AIPromptsScreenModel.given` and the run's `preview`, and `teardown()` drops it. A call is ignored while a request runs (`isBusy`).
- Given text and a selection are compared only through `AIPromptRequest.isSameText`, whose `comparisonForm` is never sent, shown or pasted. A failed comparison is worded as "could not confirm", never as a changed selection. The check of a plain selection stays exact.
- Given text is pasted only from Return on the shown answer, with its target in front, and only when the selection read at that moment is the same text, or when the app shared no selection (`.noFocus`, `.unsupported`) both in `make` and at the paste. Everything else is refused, with "Paste to <App> Anyway" one step away.
- The target of given text is `FrontAppTracker.current`, because macOS does not name the sender. It is another app when the call comes from Cut and Run's own text, from a background window of an app that macOS does not activate, or from another app's non-activating panel. The banner and the caption name the app the answer goes to.
- `xcodebuild` registers what it builds, so a copy made only to check the item can put it in the user's menus, where it does nothing. Build such a copy into a new scratch folder, never into `build/`. Renaming the app does not take the item away: macOS follows it. Rename its `Contents` folder, run `/System/Library/CoreServices/pbs -update` and check with `pbs -dump` that only the installed copy lists `runAIPrompts`.
- Return copies only for a reason the caption states (`copyInstead`, a read-only selection, given text that could not be confirmed, a refused paste, no target), and the paste stays one step away. `copyInstead` itself changes only in `PasteAccessScreenModel` and Settings.
- `prompts.json` is never written while `AIPromptStore.isReadOnly` (unreadable, or from a newer version). It may gain optional fields; a change of its shape raises `AIPromptLibrary.currentVersion`.

### Emoji and symbols

`EmojiScreenModel` (`macey.emoji`) is a grid over `EmojiCatalog` (MaceyCore), which parses `EmojiData.text` on the first open. `EmojiStore` keeps pins, recents and the one skin tone.

- `EmojiData.swift` is generated by `scripts/generate_emoji_data.py`, which also holds the hand-written symbols and first answers: never edit it by hand. It stays one string literal, never an array or dictionary literal and never a bundled resource.
- Only entries `EmojiSupport.draws` accepts are listed, checked untoned. The emoji check is never "one glyph": the kiss and couple-with-heart emoji are two overlapping glyphs.
- Search has no fuzzy tier and does not use `FuzzyMatcher`. A keyword counts as much as a word of the name, and ties go by data order alone. When a common word starts with the wrong emoji, add a first answer to the generator's list, with a row in `EmojiTests`.
- Pins and recents hold untoned strings. The tone is applied when an entry is shown, pasted or copied.
- A paste goes through `ClipboardAccess.write`, then `Pasting.paste(into:)`, and never turns into a copy. `recordUse` comes after it, and its failure is ignored.
- `emoji.json` is never written while `EmojiStore.isReadOnly` (unreadable, or from a newer version). It may gain optional fields; a change of its shape raises `EmojiPreferences.currentVersion`.
- Only plain Left and Right go to the grid (`LauncherModel.moveSelectionSideways`), and only while something is listed. With a modifier, or with Cmd K open, they edit the text.
- The grid scrolls on `scrollRequest`, never on a row id or index: those often stay the same when the selected cell must come back into view.
- The Unicode licence stays in `App/Acknowledgements.txt`, below Sparkle's.

### Search screenshots

`ScreenshotsScreenModel` (`macey.screenshots`) is the list with its preview, or a card while there is nothing to search. `ScreenshotSettingsModel` is the Screenshots tab of Settings, where the search is turned on and off. `ScreenshotStore` keeps the setting (off by default), the folder the user allowed and the index. `ScreenshotScanner` lists and watches the one folder macOS saves screenshots to, through `ScreenshotFolderAccess`. `ScreenshotReader` reads their text and QR codes. `ScreenshotIndex` (MaceyCore) holds the entries, pairs them with files and searches them.

- While the setting is off nothing is listed, watched or read, and there is no `Screenshots/index.json`: `turnOff`, the end of a write from an earlier turn-on (`epoch`) and `ScreenshotStore.init` while off each remove it.
- The macOS question comes only from the Settings window: `setEnabled(true)`, `follow`, Look Again there, and `reload()` while the Screenshots tab shows. Every other look (launch, the screen, the watch, a stale file) lists only a folder with `ScreenshotStore.folderWasListed`, or one for which `ScreenshotFolder.needsConsent` is false. Until then the status is `.waitsForSettings`, or stays `.denied` once macOS refused.
- `folderWasListed` is set by `apply` and cleared with the folder. Only `ScreenshotSettingsModel` calls `turnOn`, `follow` or `lookFromSettings`. The screen never does: a system prompt takes key focus, and `PanelController` hides the panel.
- A changed folder is followed on its own only when `needsConsent` is false; otherwise the status is `.moved(to:)` and nothing is listed. The look that `turnOn` asks for takes whatever folder it resolves.
- Ask `store.status` before `store.readWait`, which can be up to a minute old. The words for a status come only from `ScreenshotStatus.words(folder:)`. `placeholders` are "images", never "screenshots".
- Every action on an entry checks the file first and, when the check fails, says why and does nothing. Such a command is a `.screenCommand` that dismisses the panel itself once it worked, never a `.dismissingCommand`. One runs at a time, and its result is dropped when the user moved on.
- Paste never becomes a copy. Without Accessibility the image is loaded first and only then `PasteAccessScreenModel` is pushed, so its Use Copy has the image to write.
- A paste or copy goes through `ClipboardAccess.write`, so it stays out of clipboard history. The screen has no `ClipboardStore`. Open and Reveal get the user's own file, not a copy.
- Pictures come only from `ScreenshotThumbnails`, never on the main actor, and `teardown()` drops them. Nothing opens a file that `check` does not call `.file`.
- The default `sleep` of `ScreenshotStore` and `ScreenshotScanner` is the function `ScreenshotStore.wait`, never a closure: with one, debug builds aborted when the wait ended.
- A refused folder is known only from `EPERM`: there is no API to ask first, and macOS does not ask twice. The setting then stays on.
- A screenshot is a file with the extended attribute `ScreenshotFolder.markAttribute`; its value is never parsed. PDF screenshots, screen recordings and files that are only in the cloud (`SF_DATALESS`) are left out, and a cloud file is never opened.
- Nothing writes, renames, moves or deletes a file in the screenshot folder. The index holds no image data. Text, codes and file names are never logged and never enter `history.json`.
- `merge` pairs files and entries one to one, by inode first and then by name, and a paired entry takes all five fields of its file. Text stays only while size and modification date are unchanged.
- A read is stored only when `file(at:)` satisfies `isFile` before and after it and no look changed the entry meanwhile. An entry that fails is parked and costs one look (`lookForStale`); it is tried again only after a look with another cause, or when a look finds its file changed.
- An entry whose read failed, or whose text the budget removed (`overLimit`), counts as read until its file changes. `textState` and `codesState` of an over-limit entry are `.notRead`: ask `overLimit` first.
- The watch does not report a file whose contents change in place. The next look of any cause and the reader's checks do, so compare `ScreenshotFolderAccess.file(at:)` with `isFile` before acting on an entry. There is no timer.
- Both image readers take their Vision turns from the one `ImageReadGate` that `AppDelegate` makes: selected images first, then new ones, then older ones. Check again inside the turn that the image is still to be read.
- Only `ScreenshotReader` sets `ScreenshotStore.readWait`. Take the reason for a wait from there and never work out power or the launch delay elsewhere.
- Search goes through `ClipNeedle`, by the rule of the clipboard search.
- `ScreenshotEntry` may only gain optional fields; a change of its shape raises `ScreenshotIndex.currentVersion`. The file is never written while `ScreenshotStore.isReadOnly`. No case of `ScreenshotStatus` or `ScreenshotReadWait.Reason` may be called `none`.

### Releases and updates

A push to the `publish` branch runs `.github/workflows/publish.yml`, which tests, signs, notarizes and releases a DMG with its Sparkle appcast. `docs/releasing.md` has the steps, the fixed names and the memory measurements.

- Sparkle is imported only by `App/SparkleUpdater.swift`, behind `AppUpdating`, and only Distribution compiles it (`SPARKLE_UPDATER`). It is a package of the app target in `project.yml`, never of `Package.swift`. Nothing under `Sources/` or `Tests/` names it.
- Debug and Release have no updater: the version is "0", the feed and key are empty, and `scripts/updater_check.py dist` checks that they do not load Sparkle.
- `Package.resolved` is not tracked. The project shares it with `Package.swift`, so every `xcodebuild` adds Sparkle's pin and every `swift build` removes it. Both dependencies are pinned by `revision:`, so the file fixes nothing.
- The Anthropic lever (`-jobs 3`, `SWIFT_OPTIMIZATION_LEVEL`, `SWIFT_COMPILATION_MODE` and `CR_SWIFT_MODE_Anthropic`) stays on the workflow's archive command. Compiled as a whole module, Slaude's `Anthropic` peaks at 20.2 GB for a universal build, and the runner has 7 GB. With the lever it is 2.9 GB.
- The workflow caches SwiftPM's `.build` and Xcode's compile cache, because Slaude is most of the compile time. A saved cache is never updated, so whatever changes how Slaude is compiled must be part of its key. `docs/releasing.md` has the details.
- Fixed in every shipped copy, so never change them: the repository name, the feed URL, the asset names `CutAndRun.dmg` and `appcast.xml`, the workflow file name `publish.yml` (its run number is the build number), the bundle ID and the Sparkle public key.
- Never read or print a signing secret, including the Sparkle private key in the login Keychain. The team ID never goes in the repo; the workflow takes it from `secrets.APPLE_TEAM_ID`.

### Persistence

JSON files under `~/Library/Application Support/Cut and Run/` (usage, clipboard history plus `Images/` and the copied RTF and HTML in `Formats/`, snippets, AI prompts, saved window layouts, emoji pins, recents and skin tone in `Emoji/emoji.json`, and, only while searching screenshots is on, `Screenshots/index.json`); toggles, hotkeys and the chosen model in `UserDefaults`.

## Tests

System access sits behind protocols or injected closures (`FileSearching`, `ClipboardAccess`, `WindowAccessing`, `KeystrokeMonitoring`, the hotkey `register` closure, ...) with stubs in `Tests/MaceyKitTests`. Stores and models default to the real Application Support paths and `UserDefaults.standard`, so tests must pass a temp URL and a unique `UserDefaults(suiteName:)`.

The release runs all tests on a runner with three cores, where a test can wait seconds for its turn. A test never measures how fast something is: it waits for a condition, with a limit of 30 seconds or so. The condition must be a state that stays once reached, never one that another task can pass before the next check, such as "exactly one wait has begun" when a second one follows. Suites that run Vision go into `VisionTests`, which runs one test at a time.
