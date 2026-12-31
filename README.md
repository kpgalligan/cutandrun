<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" height="128" alt="Cut and Run app icon: coral scissors in mid-stride with speed lines behind them">
</p>

<h1 align="center">Cut and Run</h1>

<p align="center">A keyboard launcher and clipboard history for the Mac menu bar.</p>

> [!NOTE]
> **This is an experiment.** I'm still working through which features make sense. Expect things to change, and some to be removed.

## Where this is going

[Raycast](https://www.raycast.com) is the yardstick, and the repo has a [feature-by-feature comparison](docs/raycast-comparison.md). The goal isn't to replicate all of it. Cut and Run will more likely end up as a smaller app with more specific customizations. It will be open source, with no mix of free and pro features.

Clipboard history has been the focus so far.

## What works today

- **Launcher:** find apps, files, commands and System Settings panes. Set aliases, favorites, Quicklinks and global hotkeys. Press Cmd K on a running app to hide, quit, restart or force quit it.
- **Clipboard history:** search, preview, pin and paste past copies, with their formatting or as plain text. Filter by type, including email addresses. Find the text and QR codes in copied images. Keep copies for a day, up to a year or with no age limit. Edit a text clip in place, or name any clip so search finds it. Paste several in a row with one hotkey, newest first. Or select clips with Cmd S or a Cmd-click and paste them together, one per line or separated by commas. Press Cmd J to paste a clip in upper or lower case, on one line, without extra spaces, as tidied JSON or as a link without its tracking codes. Delete what you copied in the last few minutes, or clear everything, after a confirmation.
- **Screenshots:** find a screenshot by a word or QR code in it, or by its name, then paste, copy, open or show it in Finder. Cut and Run reads the folder where macOS saves screenshots, on this Mac only. PDF screenshots and screen recordings are left out.
- **Snippets:** save text you reuse and insert it from the launcher or by typing a keyword.
- **Emoji and symbols:** find an emoji or a text symbol such as ⌘ or → by name and paste it. Pin the ones you use most and pick a skin tone.
- **Window management:** tile windows, switch between them by title, and save and restore layouts.
- **Folder browser:** move through folders without leaving the launcher.
- **Calculator:** arithmetic, percentages, and unit and time zone conversions as you type.
- **Script commands:** run your own shell scripts, including ones with Raycast metadata.
- **Ask AI:** ask Claude a question and follow up in the same panel, using your own Anthropic API key.
- **AI prompts:** select text in another app and run a saved prompt on it, such as Fix Spelling and Grammar. The first run shows the whole request and asks whether to trust the prompt: a trusted prompt sends the selected text at once, any other shows the request every time. You always see the answer before it replaces the selection or is copied. You can also right-click selected text in another app and choose AI Prompts in Cut and Run…, which may be under Services. If it is missing, turn it on in System Settings > Keyboard > Keyboard Shortcuts > Services, under Text. Some apps do not show it. Give a prompt its own hotkey, edit the built-in prompts or add your own.

Clipboard history, searching screenshots, snippet keyword expansion and the default window hotkeys are off until you turn them on in Settings.

## Install

You need macOS 14 or later. Download `CutAndRun.dmg` from the [latest release](https://github.com/kpgalligan/cutandrun/releases/latest), open it and drag Cut and Run to Applications.

Look for the scissors in the menu bar, or press **Option Space** to open the launcher. If another app already uses that shortcut, change it in Settings > Shortcuts.

### Updates

Cut and Run checks for a new version once a day. When there is one, the menu bar icon gets a dot and its menu shows "Update Available". Right after launch, or when the Mac has been idle, the update window may open by itself. Nothing is installed until you choose to.

To check yourself, choose **Check for Updates…** in the menu bar menu. To stop the daily check, turn off "Check for updates automatically" in Settings > General. Copies you build yourself do not update.

### Accessibility permission

Pasting into other apps, reading selected text, expanding snippets and controlling windows need Accessibility access, under System Settings > Privacy & Security.

### Access to your screenshots

When you turn on searching in Settings > Screenshots, macOS may ask whether Cut and Run may access the folder, which is usually the Desktop. It asks only once. If you refused, open System Settings > Privacy & Security > Files & Folders, turn on the folder under Cut and Run, and go back to Settings > Screenshots.

## Build and run

You need Xcode with Swift 6, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/kpgalligan/cutandrun.git
cd cutandrun
xcodegen generate
xcodebuild -project CutAndRun.xcodeproj -scheme CutAndRun -configuration Debug -derivedDataPath build build
open "build/Build/Products/Debug/Cut and Run.app"
```

### Signing

Builds are ad-hoc signed by default, and macOS drops the Accessibility permission each time you rebuild. To keep it, sign with your own certificate by creating `Config/Signing.xcconfig.local`:

```
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = <your team ID>
```

### Tests

```sh
swift test
```

## More documentation

- [Launcher settings](docs/launcher-settings.md)
- [File navigation](docs/file-navigation.md)
- [Window management](docs/window-management.md)
- [Script commands](docs/script-commands.md)
- [Raycast comparison](docs/raycast-comparison.md)
- [Releasing](docs/releasing.md)

The code still uses the app's old name, Macey, in module names such as `MaceyKit`. [CLAUDE.md](CLAUDE.md) covers the architecture.

## License

I plan to release this as open source but haven't chosen a license yet.

The app bundles [Sparkle](https://sparkle-project.org), which installs its updates, under Sparkle's MIT license. The full text is in [App/Acknowledgements.txt](App/Acknowledgements.txt).

The emoji names, keywords and order come from Unicode's emoji and CLDR data, under the Unicode License V3, which is in the same file.
