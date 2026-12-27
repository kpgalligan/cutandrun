<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" height="128" alt="Cut and Run app icon: coral scissors in mid-stride with speed lines behind them">
</p>

<h1 align="center">Cut and Run</h1>

<p align="center">A keyboard launcher and clipboard history for the Mac menu bar.</p>

> [!NOTE]
> **This is an experiment.** I'm still working through which features make sense. Expect things to change, and some to be removed. There are no releases yet, so you need to build it yourself.

## Where this is going

[Raycast](https://www.raycast.com) is the yardstick, and the repo has a [feature-by-feature comparison](docs/raycast-comparison.md). The goal isn't to replicate all of it. Cut and Run will more likely end up as a smaller app with more specific customizations. It will be open source, with no mix of free and pro features.

Clipboard history is the current focus. Next up are searching for text inside copied images and pasting several clips in sequence.

## What works today

- **Launcher:** find apps, files and commands. Set aliases, favorites, Quicklinks and global hotkeys.
- **Clipboard history:** search, preview, pin and paste past copies, with their formatting or as plain text.
- **Snippets:** save text you reuse and insert it from the launcher or by typing a keyword.
- **Window management:** tile windows, switch between them by title, and save and restore layouts.
- **Folder browser:** move through folders without leaving the launcher.
- **Calculator:** arithmetic, percentages, and unit and time zone conversions as you type.
- **Script commands:** run your own shell scripts, including ones with Raycast metadata.
- **Ask AI:** ask Claude a question and follow up in the same panel, using your own Anthropic API key.

Clipboard history, snippet keyword expansion and the default window hotkeys are off until you turn them on in Settings.

## Build and run

You need macOS 14 or later, Xcode with Swift 6, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/kpgalligan/macutil.git
cd macutil
xcodegen generate
xcodebuild -project CutAndRun.xcodeproj -scheme CutAndRun -configuration Debug -derivedDataPath build build
open "build/Build/Products/Debug/Cut and Run.app"
```

Look for the scissors in the menu bar, or press **Option Space** to open the launcher. If another app already uses that shortcut, change it in Settings > Shortcuts.

### Accessibility permission

Pasting into other apps, expanding snippets and controlling windows need Accessibility access, under System Settings > Privacy & Security.

Builds are ad-hoc signed by default, and macOS drops the permission each time you rebuild. To keep it, sign with your own certificate by creating `Config/Signing.xcconfig.local`:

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

The code still uses the app's old name, Macey, in module names such as `MaceyKit`. [CLAUDE.md](CLAUDE.md) covers the architecture.

## License

I plan to release this as open source but haven't chosen a license yet.
