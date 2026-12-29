# Releasing

Published copies of Cut and Run update themselves through [Sparkle](https://sparkle-project.org). Each release is a signed and notarized `CutAndRun.dmg` on GitHub, with an `appcast.xml` that tells installed copies about it.

## Release a version

```sh
git push origin main:publish
```

The first push creates the `publish` branch. Every push to it runs `.github/workflows/publish.yml`, which runs the tests, builds the Distribution configuration, signs it with Developer ID, notarizes it, signs the update and creates the GitHub release. A run takes about 10 minutes with the build caches and 17 to 22 without. See [Build caches](#build-caches).

If a run fails, re-run it from GitHub. It keeps its version and replaces the files of a release it had already made.

## Versions

A version is the `VERSION` file plus the workflow's run number: `0.1` and run 7 make `0.1.7`, build 7. Installed copies compare the build number. Edit `VERSION` for a new major or minor version, and keep it to two numbers.

Local builds have version "0", show "Local build" in Settings and never update.

## Names that can never change

Every shipped copy depends on these. Changing one leaves installed copies without updates.

- The repository name, `kpgalligan/cutandrun`
- The feed, `https://github.com/kpgalligan/cutandrun/releases/latest/download/appcast.xml`
- The release files, `CutAndRun.dmg` and `appcast.xml`
- The workflow's file name, `publish.yml`: GitHub counts runs per file, so a new name restarts the build number at 1
- The bundle ID, `com.kgalligan.CutAndRun`
- The Sparkle public key, `v0qZeH0YUq+E1zznO2RjbaKZcIMuKSWM1hfEAuz7otI=`

## Secrets

All eight are already in the repository's `publish` environment, which only the `publish` branch can use.

| Secret | What it is |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | The Developer ID Application certificate, exported as .p12 and base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | That file's password |
| `KEYCHAIN_PASSWORD` | Any random text; it locks the run's temporary keychain |
| `APPLE_TEAM_ID` | The Apple Developer team |
| `ASC_KEY_ID` | The App Store Connect API key used to notarize |
| `ASC_ISSUER_ID` | That key's issuer |
| `ASC_KEY_P8_BASE64` | That key's .p8 file, base64-encoded |
| `SPARKLE_ED_PRIVATE_KEY` | The private half of the Sparkle key |

If the Sparkle secret is ever replaced, run `scripts/set_sparkle_secret.sh` to set it again from the login Keychain. The key itself must stay the same.

**The Developer ID certificate expires on 2027-02-01.** After that, signing fails until `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD` hold a new certificate. Copies already published keep running.

## After the first release

A copy you built and signed yourself with an Apple Development certificate is a different app to macOS than the published one. After replacing it with the published build, do this once:

1. Remove Cut and Run from System Settings > Privacy & Security > Accessibility and grant it again. `tccutil reset Accessibility com.kgalligan.CutAndRun` clears the old entry.
2. Choose Always Allow when the Keychain asks about the Anthropic API key.
3. If Launch at login has stopped working, turn it off and on in Settings.

These steps follow from how the two builds are signed. Nobody has performed them yet.

To give local builds the published identity, set `CODE_SIGN_IDENTITY = Developer ID Application` in `Config/Signing.xcconfig.local`, along with your team.

## After the second release

This is the first real test of an update. Install version N, publish N+1, choose Check for Updates… and confirm that:

- the update installs and the app relaunches as N+1;
- Accessibility still works, for example by pasting from clipboard history;
- Ask AI still has its API key.

Published versions share one signing identity, so both should carry over.

## Build memory

The workflow runs on GitHub's `macos-26` runner: 3 CPUs, 7 GB of memory and 14 GB of storage (GitHub's hosted runner reference, 2026-12-27).

Slaude's `Anthropic` module has 2,385 files. Compiled as one whole module, its compiler grows to 10.8 GB, and a universal build runs one for each architecture at once. That archive peaked at 20.2 GB, so four arguments on the archive command compile `Anthropic` file by file instead:

```
-jobs 3
SWIFT_OPTIMIZATION_LEVEL=-O
'SWIFT_COMPILATION_MODE=$(CR_SWIFT_MODE_$(TARGET_NAME):default=wholemodule)'
CR_SWIFT_MODE_Anthropic=singlefile
```

The app's own modules still compile whole. `SWIFT_COMPILATION_MODE` had no effect without `SWIFT_OPTIMIZATION_LEVEL`.

Measured from a clean build, ad-hoc signed and universal, on an M2 Max with 96 GB. Memory is the total for all of the build's processes.

| Step | Time | Peak memory | Largest process | Disk |
|---|---|---|---|---|
| Archive without the arguments | 355 s | 20.2 GB | 10.8 GB | not recorded |
| Archive with the arguments, 3 jobs | 350 s | 2.9 GB | 1.6 GB | 4.6 GB, plus 0.4 GB for the archive |
| Compiling the tests, 3 jobs | 131 s | 1.7 GB | 0.9 GB | 2.1 GB |

That is about 7.2 GB of the runner's 14 GB, before the compile cache ([Build caches](#build-caches)).

If a later Slaude outgrows the runner, try these in order:

1. `-jobs 1` in place of `-jobs 3`. Expect about a third of the speed. Not measured.
2. `runs-on: macos-26-intel`, which has 14 GB. Not tried.
3. `ARCHS=arm64`, which drops Intel Macs. That is the owner's decision.

## Build caches

Most of a run without caches goes to compiling Slaude, which rarely changes: about 13 of the 21 minutes of run 6. It is compiled three times, for the tests and for each architecture of the archive. The workflow keeps two caches between runs:

| Cache | Holds | A new one is made when |
|---|---|---|
| `test-build-…` | SwiftPM's `.build` | Xcode or `Package.swift` changes |
| `compile-cache-…` | Xcode's compile cache, `build/CompilationCache.noindex` | Xcode, `Package.swift`, `project.yml` or `publish.yml` changes |

The app's own code is compiled for the tests in every run. In the archive, Xcode reuses a result only when every input of that compile is the same.

- **A slow run now and then is normal.** GitHub deletes a cache nobody used for 7 days, so the first release after a quiet week takes the full time. So does the first one after a change in the table.
- **A cache is never updated.** Anything that changes how Slaude is compiled must change the key, or every run after it compiles Slaude again.
- **To start over**, delete the caches: `gh cache delete --all`. Nothing else depends on them.
- The test cache is saved before the signing certificate is imported. The compile cache holds compiler output only.

Measured on the same Mac with Xcode 26.6 (17F113), the runner's version, from a fresh checkout with only the cache restored:

| Build | Without the cache | With it | Size of the cache, on disk and compressed |
|---|---|---|---|
| Tests, 6 jobs | 90 s | 27 s, nothing in Slaude compiled | 2.1 GB, 0.4 GB |
| `MaceyKit` for both architectures, 3 jobs, no source changed | 332 s | 26 s, every compile reused | 2.6 GB, 0.4 GB |

Filling the compile cache raises the peak memory of that second build from 2.7 GB to 3.2 GB. With both caches a run should write about 10 GB of the runner's 14 GB; that is an estimate.

Measured on GitHub:

| Step | Run 6, no caches | Run 9, filling them | Run 10, using them |
|---|---|---|---|
| Test | 342 s | 373 s | 200 s |
| Archive | 818 s | 778 s | 263 s |
| Restoring and saving the caches | – | 55 s | 37 s |
| Whole run | 1,254 s | 1,315 s | 592 s |

Run 10 changed the app's own code. Its archive reused 524 of 530 cacheable compiles. In its Test step the tests themselves ran for 43 s.

## What is checked, and where

On your Mac, with no certificate:

```sh
swift test
python3 scripts/appcast.py --selftest
python3 scripts/updater_check.py --selftest
python3 scripts/updater_check.py dist --release "build/Build/Products/Release/Cut and Run.app" --dist "build/Build/Products/Distribution/Cut and Run.app"
```

The last one needs both configurations built into `build` ([CLAUDE.md](../CLAUDE.md) has the Distribution command). It checks that Distribution alone loads Sparkle, with the right feed, key and signatures. Do not launch a Distribution build that is ad-hoc signed: macOS will not let it load Sparkle.

Only the first release can prove:

- that the tests and the archive fit in the runner's 7 GB, and how long they take;
- the Developer ID signature on Sparkle's helper programs;
- notarization, and that macOS opens the downloaded DMG;
- the update signature made with the real key.

Only the second can prove that an installed copy updates, relaunches and keeps its permissions.
