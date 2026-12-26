# Script Commands

In Cut and Run, open Settings → General → Script Commands and choose one folder. Trust every script in that folder and everyone who can write to it. Scripts run with your permissions and inherit the app’s GUI environment. Other processes may be able to see the arguments, including passwords.

Cut and Run looks at readable, visible, regular files directly inside the folder. It skips symlinks and subfolders. The list refreshes when you choose the folder and each time you open the launcher. Clear removes the folder preference and script results.

There are two kinds of script: scripts with Raycast metadata, and plain `.sh` files without it.

## Scripts with Raycast metadata

Save this example as `greet.sh` in the folder.

```sh
#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Greet Someone
# @raycast.mode compact

# @raycast.packageName Examples
# @raycast.icon 👋
# @raycast.argument1 { "type": "text", "placeholder": "name" }
# @raycast.argument2 { "type": "dropdown", "placeholder": "greeting", "data": [{"title": "Hello", "value": "Hello"}, {"title": "Good morning", "value": "Good morning"}] }

printf '%s, %s!\n' "$2" "$1"
```

Search for **Greet Someone** and press Return to open the script. Enter a name, press Tab, choose a greeting with Up and Down, then press Return to run it. Searching, opening, typing and Tab never run a script.

### Metadata keys

Each key goes on its own comment line, starting with `#` or `//`, within the first 16,384 bytes of the file. If a key appears twice, the first one counts.

| Key | Required | Meaning |
| --- | --- | --- |
| `schemaVersion` | Yes | Must be `1`. |
| `title` | Yes | The name shown in search. |
| `mode` | Yes | `fullOutput`, `compact`, `silent` or `inline`. See [Output](#output). |
| `packageName` | No | The subtitle. Without it, the subtitle is the folder name. |
| `icon`, `iconDark` | No | One or two emoji, or the path of a PNG or JPEG file up to 1 MB. `iconDark` wins when both are present. |
| `currentDirectoryPath` | No | The working directory. Without it, scripts run in the chosen folder. |
| `needsConfirmation` | No | `true` asks for a second Return before running. |
| `argument1`, `argument2`, `argument3` | No | The values to ask for. See [Arguments](#arguments). |
| `platform` | No | Scripts for any platform other than `macos` lose their metadata. |

Paths may start with `/` or `~`. Other paths are relative to the chosen folder.

The metadata is ignored as a whole when a required key is missing or an argument is invalid. A `.sh` file then runs as a plain script, and any other file is not listed. A file with valid metadata and `.template.` in its name is not listed.

### Arguments

An argument is a JSON object. Number arguments from 1 without gaps; the script receives them as `$1`, `$2` and `$3`.

| Field | Meaning |
| --- | --- |
| `type` | `text`, `password` or `dropdown`. Without it, the argument is `text`. |
| `placeholder` | Required. The label shown in the field. |
| `optional` | `true` allows a blank value, which is passed as an empty string. |
| `percentEncoded` | `true` percent-encodes the value for use in a URL. |
| `data` | Required for `dropdown`: a list of `{"title": "…", "value": "…"}` objects. The script receives the value. |
| `secure` | The older way to ask for a password. `true` turns a `text` argument into a `password`. |

Each value reaches the script as one argument, including spaces and shell characters. Cut and Run does not show the values again after a run.

### Interpreter

The first line chooses the program that runs the script, for example `#!/bin/bash` or `#!/usr/bin/env python3`. The program needs an absolute path. Without such a line, `.sh` files run with `/bin/sh` and `.applescript` files with `osascript`; other files are not listed. The file needs no executable bit.

`/usr/local/bin` and `/opt/homebrew/bin` are added to the end of `PATH` when they are missing, so tools installed with Homebrew are found.

### Output

| Mode | What is shown |
| --- | --- |
| `fullOutput` | All the output, in a scrolling view. |
| `compact` | The last line that is not blank, up to 300 characters. |
| `silent` | Nothing when the script succeeds: the panel closes. After a failure, the same as `compact`. |
| `inline` | The same as `compact`. |

Terminal colours and other escape codes are removed.

### Not supported

- Refreshing `inline` scripts automatically (`refreshTime`)
- Fallback commands
- More than one script folder, or scripts in subfolders
- Icons from the web
- Coloured output
- Compiled AppleScript (`.scpt`)
- Setting `LANG` for the script
- Creating a script from inside Cut and Run
- Showing `author`, `authorURL` or `description`
- Running a script straight from its search result

## Plain `.sh` files

A file ending in lowercase `.sh` needs no metadata. Save this example as `Greet.sh` in the folder.

```sh
printf 'Hello, %s!\n' "$1"
```

Search for **Greet** or open **Script Commands** to browse. Press Return to open the script. Enter `Ada Lovelace` and press Return again to run it, or choose **Run Script** from the action menu. The result is `Hello, Ada Lovelace!`.

`/bin/sh` reads the file directly, whatever its first line says. The working directory is the chosen folder and the environment is unchanged. The entire field becomes one argument, including spaces and shell characters. Leaving the field blank passes one empty string. Use `"$1"` to keep the argument together inside the script. All the output is shown.

## Keyboard shortcuts

Any script in the folder can have a global keyboard shortcut. Select the script in search, press Cmd K and choose **Set Hotkey…**, or open Settings → Shortcuts → Script Commands.

The shortcut opens the script. Press Return there to run it, whether or not it has arguments. Pressing the shortcut again while the script is showing hides the panel.

A shortcut belongs to the file’s path. While that file is not in the chosen folder, because you chose another folder, cleared it, or removed or renamed the file, the shortcut does nothing but stays reserved. Settings then lists it as not in the script folder, with **Remove**. The shortcut works again when the file is back.

Launcher backups include script shortcuts. Restoring a backup replaces all shortcuts.

## Background runs

The Cut and Run panel hides whenever another app comes forward. What happens to a running script then depends on its kind:

- A script with metadata keeps running, in every output mode.
- A plain `.sh` script is stopped.

Press Esc on the script’s screen to stop its run and go back. This works for both kinds, and also after reopening the script.

Several scripts can run at once, but each script has only one run at a time. Reopening a script that is still running shows it as running, and Return does nothing until the run ends. The screen then shows the outcome and stays open, also in `silent` mode. Reopening a script that ended while the panel was hidden shows how it ended and the output for its mode. The arguments are blank, and Return runs it again.

**Script Commands** lists the state in place of the subtitle: “Running…” during a run, then how it ended.

To stop every running script, choose **Stop Running Scripts** from the Cut and Run menu in the menu bar. Quitting Cut and Run also stops them. Choosing another script folder or clearing it does not.

Results are kept in memory only, and only for the last run of each script. A result is shown once: it is forgotten when you leave the script’s screen or run the script again. It is also forgotten when the script is no longer in the folder, when you choose another folder or clear it, when the folder cannot be read, and when you quit. A run that you stop leaves no result.

## Limits

Every run stops after 30 seconds, also in the background. A script with metadata can activate another app and keep working, for example AppleScript that uses `activate` and then sends keystrokes. A plain `.sh` script that does this is cut off part-way, because the panel hides. The same applies to a script opened by its shortcut.

Cut and Run captures combined standard output and standard error, up to the first 65,536 bytes, and shows how the script ended. Press Esc to cancel a running script. Escape and the 30-second timeout stop the script’s process group. Standard input is closed to interaction. Interactive jobs, background tasks and jobs that leave the group are unsupported.
