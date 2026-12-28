#!/usr/bin/env python3
"""The updater's build check: Sparkle is loaded by Distribution alone.

Sparkle.framework is embedded in every configuration (xcodegen links a package per
target), but only Distribution compiles code naming it (`#if SPARKLE_UPDATER`), and
`-dead_strip_dylibs` drops its load command everywhere else: an ad-hoc signed build
with the hardened runtime could not load the ad-hoc framework ("different Team
IDs") and would not launch. These rows hold the builds to that. Nothing here
launches the app.

    python3 scripts/updater_check.py --selftest
    python3 scripts/updater_check.py dist --release R --dist D [--license L]
    python3 scripts/updater_check.py published --app A --version V --build B [--license L]

The app is universal, and `otool -L` prints one list per architecture, so R2, D6 and
P2 read each architecture `lipo -archs` names on its own and must hold for every one.

Release rows (`dist`):

* R1 — `Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle` is a file (R2's
  positive control);
* R2 — `otool -L` lists at least one load command, none under `/Sparkle.framework/`;
* R3 — `SUFeedURL` and `SUPublicEDKey` are present and empty;
* R4 — the executable lacks NEEDLE;
* R5 — `codesign --verify --deep --strict` passes.

Distribution rows (`dist`, over Distribution unless named):

* D1 — the framework binary's TeamIdentifier (`codesign -dv --verbose=4`) is the
  app binary's (`not set` on both locally); a missing framework binary fails;
* D2 — the other Mach-Os under the framework (found by magic, symlinks not
  followed; 4 in 2.10.1) number at least one, and each has `runtime` in its flags,
  the app binary's TeamIdentifier (`not set` on both locally) and passes
  `codesign --verify --strict`;
* D3 — `SUFeedURL` is FEED_URL;  D4 — `SUPublicEDKey` is PUBLIC_KEY, the decided
  key (strict base64 of 32 bytes);
* D5 — the executable contains NEEDLE (R4's positive control);
* D6 — Distribution's load commands are Release's plus exactly one SPARKLE_LOAD;
* D7 — `codesign --verify --deep --strict` passes;
* D8 — both bundles' `Acknowledgements.txt` hold Sparkle's LICENSE (`--license`,
  by default SPARKLE_LICENSE) verbatim, under a `Sparkle <SPARKLE_VERSION>` heading.

The last line is `updater_check dist: <passed>/13`.

`published` (the publish workflow, after the export) runs D1 and D2 with the team
also required not to be `not set` (upstream signs the helpers ad hoc), D3, D4, D5,
D7 and D8 over the one app, and:

* P1 — `CFBundleShortVersionString` is V, `CFBundleVersion` is B and a positive
  integer, `LSMinimumSystemVersion` is MINIMUM_SYSTEM;
* P2 — `otool -L` holds exactly one Sparkle entry, and it is SPARKLE_LOAD;
* P3 — the executable's flags hold `runtime` and its entitlements are exactly
  ENTITLEMENTS.

The last line is `updater_check published: <passed>/10`.

`--selftest` (no build): T1 project.yml's settings lines (Distribution alone sets the
feed, PUBLIC_KEY and `SPARKLE_UPDATER`, in either `SPARKLE_UPDATER` or
`-DSPARKLE_UPDATER` form, and Sparkle is pinned to SPARKLE_REVISION), T2 the key
validator, T3 R3/D3/D4 over synthetic Info.plists, T4 D6/P2 over canned `otool -L`
text. The last line is `updater_check selftest: <passed>/4`.

Standard library only. It never uses `nm`: the archive strips symbols. Every command
exits 0 only when every row or case passes.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import collections
import mmap
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROJECT_YML = ROOT / "project.yml"
SPARKLE_LICENSE = ROOT / "build/SourcePackages/artifacts/sparkle/Sparkle/LICENSE"

FEED_URL = "https://github.com/kpgalligan/cutandrun/releases/latest/download/appcast.xml"
# The decided EdDSA public key, shared with Frame Job and Doctored. Pinned here
# as well as in project.yml, so a rotation changes both in one reviewed commit: a key changed
# with its secret alone would pass every other check and strand every installed copy.
PUBLIC_KEY = "v0qZeH0YUq+E1zznO2RjbaKZcIMuKSWM1hfEAuz7otI="
SPARKLE_VERSION = "2.10.1"
# The commit of that tag, which project.yml pins.
SPARKLE_REVISION = "ab7d71291238df6e0492143b120c9b696a35f603"
# The class the updater's code constructs. 28 bytes: Swift stores a literal of 15 UTF-8 bytes
# or fewer inline in `-O` code, where no byte search finds it.
NEEDLE = b"SPUStandardUpdaterController"
SPARKLE_LOAD = "@rpath/Sparkle.framework/Versions/B/Sparkle"
SPARKLE_IN_PATH = "/Sparkle.framework/"
FRAMEWORK = "Contents/Frameworks/Sparkle.framework"
FRAMEWORK_BINARY = FRAMEWORK + "/Versions/B/Sparkle"
INFO_PLIST = "Contents/Info.plist"
ACKNOWLEDGEMENTS = "Contents/Resources/Acknowledgements.txt"
ACK_HEADING = re.compile(r"^Sparkle " + re.escape(SPARKLE_VERSION) + r"\n-+\n", re.M)
MINIMUM_SYSTEM = "14.0"
ENTITLEMENTS = {"com.apple.security.automation.apple-events": True}
UPDATER_KEYS = ("SUFeedURL", "SUPublicEDKey")
POSITIVE_INTEGER = re.compile(r"[1-9][0-9]*")
# The first four bytes of a Mach-O, thin or universal, either byte order.
MACHO_MAGIC = {bytes.fromhex(magic) for magic in
               ("feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca")}
TEAM = re.compile(r"^TeamIdentifier=(.*)$", re.M)
# The CodeDirectory line's flags; `Executable Segment flags=0x1` has no parentheses.
FLAGS = re.compile(r"flags=0x[0-9a-fA-F]+\(([^)]*)\)")
TIMEOUT = 300

Result = tuple[bool, str]
# Each architecture's load commands.
Loads = dict[str, list[str]]


# MARK: - tools

def child_env() -> dict[str, str]:
    """This process's environment without an Anthropic API key or the update key's secret."""
    env = dict(os.environ)
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("SPARKLE_ED_PRIVATE_KEY", None)
    return env


def run_tool(argv: list[str]) -> tuple[subprocess.CompletedProcess | None, str]:
    """(the completed process, "") or (None, why it did not run); output as text."""
    try:
        return subprocess.run(argv, capture_output=True, text=True, errors="replace",
                              timeout=TIMEOUT, env=child_env()), ""
    except FileNotFoundError:
        return None, f"{argv[0]} is not on PATH"
    except subprocess.TimeoutExpired:
        return None, f"{' '.join(argv[:2])} timed out after {TIMEOUT} s"
    except OSError as error:
        return None, f"{argv[0]}: {error}"


def tool_failure(done: subprocess.CompletedProcess, argv: list[str]) -> str:
    return f"{' '.join(argv[:-1])} exit {done.returncode}: {done.stderr.strip()[:300]}"


def read_info(bundle: Path) -> tuple[dict | None, str]:
    """The bundle's Info.plist, or None with the reason."""
    path = bundle / INFO_PLIST
    try:
        with path.open("rb") as handle:
            info = plistlib.load(handle)
    except Exception as error:  # OSError or a plist that does not parse
        return None, f"{path}: {type(error).__name__}: {error}"
    if not isinstance(info, dict):
        return None, f"{path} is not a dictionary"
    return info, ""


def executable(bundle: Path) -> Path:
    """The bundle's main executable (`CFBundleExecutable`, else `Cut and Run`)."""
    info, _ = read_info(bundle)
    name = info.get("CFBundleExecutable") if info else None
    return bundle / "Contents/MacOS" / (name if isinstance(name, str) and name else "Cut and Run")


def parse_otool(text: str) -> list[str]:
    """The dylib paths in `otool -L` output: its indented lines, each without its
    `(compatibility version …)` tail; the unindented header lines are skipped."""
    return [line.strip().rsplit(" (", 1)[0] for line in text.splitlines()
            if line[:1] in ("\t", " ") and line.strip()]


def load_commands(binary: Path) -> tuple[Loads | None, str]:
    """The dylib paths `otool -L` lists for each of the binary's architectures (at least one
    path for every one), or None with the reason."""
    argv = ["lipo", "-archs", str(binary)]
    done, reason = run_tool(argv)
    if done is None:
        return None, reason
    if done.returncode != 0:
        return None, tool_failure(done, argv)
    architectures = done.stdout.split()
    if not architectures:
        return None, f"lipo -archs named no architecture in {binary}"
    loads = {}
    for architecture in architectures:
        argv = ["otool", "-arch", architecture, "-L", str(binary)]
        done, reason = run_tool(argv)
        if done is None:
            return None, reason
        if done.returncode != 0:
            return None, tool_failure(done, argv)
        paths = parse_otool(done.stdout)
        if not paths:
            return None, f"otool -L listed no load command for {binary} ({architecture})"
        loads[architecture] = paths
    return loads, ""


def contains_needle(binary: Path) -> tuple[bool | None, str]:
    """Whether the file holds NEEDLE, or None with the reason."""
    try:
        with binary.open("rb") as handle:
            if os.fstat(handle.fileno()).st_size == 0:
                return False, ""
            with mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ) as mapped:
                return mapped.find(NEEDLE) >= 0, ""
    except OSError as error:
        return None, f"{binary}: {error}"


def team_identifier(path: Path) -> tuple[str | None, str]:
    """The TeamIdentifier `codesign -dv --verbose=4` shows (`not set` kept), or None with why."""
    argv = ["codesign", "-dv", "--verbose=4", str(path)]
    done, reason = run_tool(argv)
    if done is None:
        return None, reason
    if done.returncode != 0:
        return None, tool_failure(done, argv)
    match = TEAM.search(done.stderr)
    if match is None:
        return None, f"no TeamIdentifier= line in codesign -dv's display of {path}"
    return match.group(1).strip(), ""


def is_macho(path: Path) -> bool:
    try:
        with path.open("rb") as handle:
            return handle.read(4) in MACHO_MAGIC
    except OSError:
        return False


def helper_paths(framework: Path) -> list[Path]:
    """Every Mach-O under the framework but its own binary, symlinks not followed, in a stable
    order (folders sorted, a folder's files before its subfolders)."""
    own = os.path.realpath(framework / "Versions/B/Sparkle")
    helpers = []
    for folder, directories, files in os.walk(framework):
        directories.sort()
        for name in sorted(files):
            path = Path(folder) / name
            if path.is_symlink() or os.path.realpath(path) == own:
                continue
            if is_macho(path):
                helpers.append(path)
    return helpers


def is_public_key(value) -> bool:
    """Strict base64 of exactly 32 bytes (an Ed25519 public key), as `AppVersion.canUpdate`."""
    if not isinstance(value, str) or not value:
        return False
    try:
        raw = base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError):
        return False
    return len(raw) == 32 and base64.b64encode(raw).decode("ascii") == value


# MARK: - rows

def r1_framework(bundle: Path) -> Result:
    path = bundle / FRAMEWORK_BINARY
    if not path.is_file():
        return False, f"{path}: no such file"
    return True, "embedded"


def r2_no_sparkle_load(bundle: Path) -> Result:
    loads, reason = load_commands(executable(bundle))
    if loads is None:
        return False, reason
    for architecture, paths in loads.items():
        held = [path for path in paths if SPARKLE_IN_PATH in path]
        if held:
            return False, f"{architecture}: load commands {held}"
    return True, f"{counts(loads)} load commands, none Sparkle's"


def r3_keys(info: dict) -> Result:
    """Both updater keys present and empty (only Distribution sets them)."""
    for key in UPDATER_KEYS:
        if key not in info:
            return False, f"{key} is absent"
        if info[key] != "":
            return False, f"{key} is {info[key]!r}, not empty"
    return True, "SUFeedURL and SUPublicEDKey are empty"


def d3_feed(info: dict) -> Result:
    value = info.get("SUFeedURL")
    if value != FEED_URL:
        return False, f"SUFeedURL is {value!r}, not {FEED_URL}"
    return True, FEED_URL


def d4_key(info: dict) -> Result:
    value = info.get("SUPublicEDKey")
    if not is_public_key(value):
        return False, f"SUPublicEDKey {value!r} is not strict base64 of 32 bytes"
    if value != PUBLIC_KEY:
        return False, f"SUPublicEDKey is {value!r}, not the decided key {PUBLIC_KEY}"
    return True, PUBLIC_KEY


def with_info(bundle: Path, check) -> Result:
    info, reason = read_info(bundle)
    if info is None:
        return False, reason
    return check(info)


def r4_no_needle(bundle: Path) -> Result:
    binary = executable(bundle)
    found, reason = contains_needle(binary)
    if found is None:
        return False, reason
    if found:
        return False, f"{binary} holds {NEEDLE.decode()}"
    return True, f"no {NEEDLE.decode()}"


def d5_needle(bundle: Path) -> Result:
    binary = executable(bundle)
    found, reason = contains_needle(binary)
    if found is None:
        return False, reason
    if not found:
        return False, f"{binary} lacks {NEEDLE.decode()}"
    return True, f"holds {NEEDLE.decode()}"


def sealed(bundle: Path) -> Result:
    argv = ["codesign", "--verify", "--deep", "--strict", str(bundle)]
    done, reason = run_tool(argv)
    if done is None:
        return False, reason
    if done.returncode != 0:
        return False, tool_failure(done, argv)
    return True, "verifies"


def d1_team(bundle: Path, require_team: bool) -> Result:
    framework_binary = bundle / FRAMEWORK_BINARY
    if not framework_binary.is_file():
        return False, f"{framework_binary}: no such file"
    want, reason = team_identifier(Path(os.path.realpath(executable(bundle))))
    if want is None:
        return False, f"the app binary: {reason}"
    held, reason = team_identifier(Path(os.path.realpath(framework_binary)))
    if held is None:
        return False, f"the framework binary: {reason}"
    if held != want:
        return False, f"the framework's TeamIdentifier is {held!r}, the app's {want!r}"
    if require_team and held == "not set":
        return False, "the TeamIdentifier is not set: the published build is Developer ID signed"
    return True, f"TeamIdentifier {held}"


def helper_signature(path: Path, team: str) -> Result:
    """The helper has `runtime` in its flags, the app binary's TeamIdentifier `team`, and
    passes `codesign --verify --strict`."""
    argv = ["codesign", "-dv", "--verbose=4", str(path)]
    done, reason = run_tool(argv)
    if done is None:
        return False, reason
    if done.returncode != 0:
        return False, tool_failure(done, argv)
    match = FLAGS.search(done.stderr)
    if match is None:
        return False, f"no `flags=0x…(…)` in codesign -dv's display of {path}"
    if "runtime" not in [flag.strip() for flag in match.group(1).split(",")]:
        return False, f"{path}'s flags ({match.group(1)}) lack runtime"
    held = TEAM.search(done.stderr)
    if held is None:
        return False, f"no TeamIdentifier= line in codesign -dv's display of {path}"
    if held.group(1).strip() != team:
        return False, f"{path}'s TeamIdentifier is {held.group(1).strip()!r}, the app's {team!r}"
    argv = ["codesign", "--verify", "--strict", str(path)]
    done, reason = run_tool(argv)
    if done is None:
        return False, reason
    if done.returncode != 0:
        return False, tool_failure(done, argv)
    return True, match.group(1)


def d2_helpers(bundle: Path, require_team: bool) -> Result:
    """Every helper with the runtime and the app binary's team (also required to be set when
    `require_team`: upstream signs the helpers ad hoc, so a published build must re-sign them)."""
    framework = bundle / FRAMEWORK
    if not framework.is_dir():
        return False, f"{framework}: no such directory, so no helper"
    helpers = helper_paths(framework)
    if not helpers:
        return False, f"no Mach-O under {framework} but its own binary"
    team, reason = team_identifier(Path(os.path.realpath(executable(bundle))))
    if team is None:
        return False, f"the app binary: {reason}"
    if require_team and team == "not set":
        return False, "the app's TeamIdentifier is not set: the published build is Developer ID signed"
    for path in helpers:
        ok, reason = helper_signature(path, team)
        if not ok:
            return False, reason
    return True, f"{len(helpers)} helpers with the runtime and TeamIdentifier {team}, each verifying"


def counts(loads: Loads) -> str:
    """"42 (x86_64), 42 (arm64)"."""
    return ", ".join(f"{len(paths)} ({architecture})" for architecture, paths in loads.items())


def compare_loads(release: Loads, dist: Loads) -> Result:
    """D6: in every architecture, Distribution's load commands are Release's plus exactly one
    SPARKLE_LOAD."""
    if not release or set(release) != set(dist):
        return False, f"Release's architectures are {sorted(release)}, Distribution's {sorted(dist)}"
    for architecture, paths in release.items():
        extra = collections.Counter(dist[architecture]) - collections.Counter(paths)
        missing = collections.Counter(paths) - collections.Counter(dist[architecture])
        if extra != collections.Counter({SPARKLE_LOAD: 1}) or missing:
            return False, (f"{architecture}: Distribution adds {sorted(extra.elements())} and lacks "
                           f"{sorted(missing.elements())}; want only {SPARKLE_LOAD} added")
    return True, f"Release's {counts(release)} plus {SPARKLE_LOAD}"


def one_sparkle_load(loads: Loads) -> Result:
    """P2: in every architecture, exactly one Sparkle load command, and it is SPARKLE_LOAD."""
    if not loads:
        return False, "no architecture"
    for architecture, paths in loads.items():
        held = [path for path in paths if SPARKLE_IN_PATH in path]
        if held != [SPARKLE_LOAD]:
            return False, f"{architecture}: Sparkle load commands {held}, want [{SPARKLE_LOAD!r}]"
    return True, f"{SPARKLE_LOAD} ({', '.join(loads)})"


def d6_loads(release: Path, dist: Path) -> Result:
    release_loads, reason = load_commands(executable(release))
    if release_loads is None:
        return False, f"Release: {reason}"
    dist_loads, reason = load_commands(executable(dist))
    if dist_loads is None:
        return False, f"Distribution: {reason}"
    return compare_loads(release_loads, dist_loads)


def p2_load(bundle: Path) -> Result:
    loads, reason = load_commands(executable(bundle))
    if loads is None:
        return False, reason
    return one_sparkle_load(loads)


def p3_signature(bundle: Path) -> Result:
    """The hardened runtime, and no entitlement but ENTITLEMENTS."""
    binary = executable(bundle)
    argv = ["codesign", "-dv", "--verbose=4", str(binary)]
    done, reason = run_tool(argv)
    if done is None:
        return False, reason
    if done.returncode != 0:
        return False, tool_failure(done, argv)
    match = FLAGS.search(done.stderr)
    if match is None:
        return False, f"no `flags=0x…(…)` in codesign -dv's display of {binary}"
    if "runtime" not in [flag.strip() for flag in match.group(1).split(",")]:
        return False, f"{binary}'s flags ({match.group(1)}) lack runtime"
    argv = ["codesign", "-d", "--entitlements", "-", "--xml", str(binary)]
    done, reason = run_tool(argv)
    if done is None:
        return False, reason
    if done.returncode != 0:
        return False, tool_failure(done, argv)
    if not done.stdout.strip():
        return False, f"{binary} has no entitlements, want {ENTITLEMENTS}"
    try:
        held = plistlib.loads(done.stdout.encode("utf-8"))
    except Exception as error:  # a plist that does not parse
        return False, f"{binary}'s entitlements: {type(error).__name__}: {error}"
    if held != ENTITLEMENTS:
        return False, f"{binary}'s entitlements are {held}, want {ENTITLEMENTS}"
    return True, f"{match.group(1)}; {', '.join(ENTITLEMENTS)}"


def acknowledgement_holds(text: str, license_text: str) -> Result:
    """The licence verbatim, after a `Sparkle <SPARKLE_VERSION>` heading and its underline."""
    heading = ACK_HEADING.search(text)
    if heading is None:
        return False, f"no `Sparkle {SPARKLE_VERSION}` heading"
    if license_text not in text[heading.end():]:
        return False, f"Sparkle's LICENSE is not verbatim under the `Sparkle {SPARKLE_VERSION}` heading"
    return True, ""


def d8_acknowledgements(bundles: tuple[Path, ...], license_path: Path) -> Result:
    try:
        license_text = license_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        return False, f"{license_path}: {error} (the package is fetched by the first build)"
    if not license_text.strip():
        return False, f"{license_path} is empty"
    for bundle in bundles:
        path = bundle / ACKNOWLEDGEMENTS
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as error:
            return False, f"{path}: {error}"
        ok, reason = acknowledgement_holds(text, license_text)
        if not ok:
            return False, f"{path}: {reason}"
    return True, f"{len(bundles)} bundle(s) hold the {len(license_text)}-character LICENSE"


def p1_versions(info: dict, version: str, build: str) -> Result:
    short = info.get("CFBundleShortVersionString")
    number = info.get("CFBundleVersion")
    minimum = info.get("LSMinimumSystemVersion")
    if short != version:
        return False, f"CFBundleShortVersionString is {short!r}, not {version!r}"
    if number != build:
        return False, f"CFBundleVersion is {number!r}, not {build!r}"
    if not isinstance(number, str) or not POSITIVE_INTEGER.fullmatch(number):
        return False, f"CFBundleVersion {number!r} is not a positive integer"
    if minimum != MINIMUM_SYSTEM:
        return False, f"LSMinimumSystemVersion is {minimum!r}, not {MINIMUM_SYSTEM!r}"
    return True, f"{short} ({number}), macOS {minimum}"


# MARK: - row tables

Row = tuple[str, str, object]


def release_rows(bundle: Path) -> list[Row]:
    return [
        ("R1", "Release embeds Sparkle.framework", lambda: r1_framework(bundle)),
        ("R2", "Release has no Sparkle load command", lambda: r2_no_sparkle_load(bundle)),
        ("R3", "Release's SUFeedURL and SUPublicEDKey are empty", lambda: with_info(bundle, r3_keys)),
        ("R4", "Release's executable lacks the updater class", lambda: r4_no_needle(bundle)),
        ("R5", "Release passes codesign --verify --deep --strict", lambda: sealed(bundle)),
    ]


def dist_rows(release: Path, dist: Path, license_path: Path) -> list[Row]:
    return [
        ("D1", "the framework binary is signed by the app binary's team", lambda: d1_team(dist, False)),
        ("D2", "every Sparkle helper has the runtime and the app's team, and verifies",
         lambda: d2_helpers(dist, False)),
        ("D3", "Distribution's SUFeedURL is the feed", lambda: with_info(dist, d3_feed)),
        ("D4", "Distribution's SUPublicEDKey is the decided key", lambda: with_info(dist, d4_key)),
        ("D5", "Distribution's executable holds the updater class", lambda: d5_needle(dist)),
        ("D6", "Distribution loads Release's libraries plus Sparkle", lambda: d6_loads(release, dist)),
        ("D7", "Distribution passes codesign --verify --deep --strict", lambda: sealed(dist)),
        ("D8", "both acknowledgements carry Sparkle's LICENSE", lambda: d8_acknowledgements((release, dist), license_path)),
        *release_rows(release),
    ]


def published_rows(app: Path, version: str, build: str, license_path: Path) -> list[Row]:
    return [
        ("D1", "the framework binary is signed by the app's team, which is set", lambda: d1_team(app, True)),
        ("D2", "every Sparkle helper has the runtime and the app's team, which is set, and verifies",
         lambda: d2_helpers(app, True)),
        ("D3", "SUFeedURL is the feed", lambda: with_info(app, d3_feed)),
        ("D4", "SUPublicEDKey is the decided key", lambda: with_info(app, d4_key)),
        ("D5", "the executable holds the updater class", lambda: d5_needle(app)),
        ("D7", "the app passes codesign --verify --deep --strict", lambda: sealed(app)),
        ("D8", "the acknowledgements carry Sparkle's LICENSE", lambda: d8_acknowledgements((app,), license_path)),
        ("P1", "the version, build and minimum system", lambda: with_info(
            app, lambda info: p1_versions(info, version, build))),
        ("P2", "exactly one Sparkle load command, the expected one", lambda: p2_load(app)),
        ("P3", "the runtime, and only the Apple events entitlement", lambda: p3_signature(app)),
    ]


def evaluate(rows: list[Row]) -> list[tuple[str, str, bool, str]]:
    """Each row's (id, name, ok, detail); a row that raises is a failure, not a crash."""
    results = []
    for row_id, name, check in rows:
        try:
            ok, detail = check()
        except Exception as error:
            ok, detail = False, f"{type(error).__name__}: {error}"
        results.append((row_id, name, ok, detail))
    return results


def report(results: list[tuple[str, str, bool, str]], label: str) -> int:
    for row_id, name, ok, detail in results:
        print(f"  {'ok  ' if ok else 'FAIL'} {row_id} {name} — {detail}")
    passed = sum(ok for _, _, ok, _ in results)
    print(f"\nupdater_check {label}: {passed}/{len(results)}")
    return 0 if passed == len(results) else 1


# MARK: - selftest

# project.yml: a `NAME: value` line, the key a build-setting name (with any `[cond=…]` suffix).
SETTING_LINE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])*):(?:\s+(.*))?$")
REFERENCE = re.compile(r"\$\([^)]*\)|\$\{[^}]*\}")
# SPARKLE_UPDATER as its own word, or straight after `-D` (`OTHER_SWIFT_FLAGS: -DSPARKLE_UPDATER`).
UPDATER_TOKEN = re.compile(r"(?:(?<![A-Za-z0-9_])|(?<=-D))SPARKLE_UPDATER(?![A-Za-z0-9_])")


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _meaningful(lines: list[str]) -> list[str]:
    """The lines that are neither blank nor comments."""
    return [line.rstrip() for line in lines if line.strip() and not line.lstrip().startswith("#")]


def _scalar(value: str) -> str:
    """A YAML scalar's text: quotes removed, or a trailing ` # comment` dropped."""
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return re.split(r"\s+#", value, maxsplit=1)[0].strip()


def _children(lines: list[str]) -> list[tuple[str, list[str]]]:
    """The block's top-level lines (at its first line's indent), each with the lines under it."""
    if not lines:
        return []
    level = _indent(lines[0])
    children: list[tuple[str, list[str]]] = []
    for line in lines:
        if _indent(line) <= level and not line.lstrip().startswith("- "):
            children.append((line.strip(), []))
        elif children:
            children[-1][1].append(line)
    return children


def _settings(lines: list[str]) -> list[tuple[str, str]]:
    """The (NAME, value) setting lines of a block; a list value's items joined by spaces."""
    found = []
    for head, under in _children(lines):
        match = SETTING_LINE.match(head)
        if match is None:
            continue
        value = _scalar(match.group(2) or "")
        if not value:
            value = " ".join(_scalar(line.strip()[2:]) for line in under if line.strip().startswith("- "))
        found.append((match.group(1), value))
    return found


def settings_entries(text: str) -> list[tuple[str, list[tuple[str, str]]]]:
    """Every `settings:` block's entries: ("base", settings) and ("configs:<Name>", settings).
    Only these count as setting a build setting; comments and other blocks (`info:`) do not.
    Settings written straight under `settings:` count as `base`."""
    lines = text.splitlines()
    entries = []
    for index, line in enumerate(lines):
        if line.strip() != "settings:" or line.lstrip().startswith("#"):
            continue
        level = _indent(line)
        block = []
        for following in lines[index + 1:]:
            if following.strip() and not following.lstrip().startswith("#") and _indent(following) <= level:
                break
            block.append(following)
        block = _meaningful(block)
        direct = []
        for head, under in _children(block):
            if head == "base:":
                entries.append(("base", _settings(under)))
            elif head == "configs:":
                for name, config in _children(under):
                    entries.append((f"configs:{name.rstrip(':').strip()}", _settings(config)))
            elif head == "groups:":
                continue
            else:
                direct.append(head)
                direct.extend(under)
        if direct:
            entries.append(("base", _settings(direct)))
    return entries


def sparkle_revisions(text: str) -> list[str]:
    """The `revision` values under the top-level `packages:` block's `Sparkle:` entry."""
    lines = text.splitlines()
    revisions = []
    for index, line in enumerate(lines):
        if line.rstrip() != "packages:":
            continue
        block = []
        for following in lines[index + 1:]:
            if following.strip() and not following.lstrip().startswith("#") and _indent(following) == 0:
                break
            block.append(following)
        for name, under in _children(_meaningful(block)):
            if name.rstrip(":").strip() != "Sparkle":
                continue
            revisions.extend(value for key, value in _settings(under) if key == "revision")
    return revisions


def project_problems(text: str) -> list[str]:
    """Why project.yml's settings would put the updater anywhere but Distribution (empty: none)."""
    problems = []
    dist = [settings for name, settings in settings_entries(text) if name == "configs:Distribution"]
    others = [(name, settings) for name, settings in settings_entries(text) if name != "configs:Distribution"]
    dist_settings = [pair for settings in dist for pair in settings]
    feeds = [value for key, value in dist_settings if key == "SPARKLE_FEED_URL"]
    keys = [value for key, value in dist_settings if key == "SPARKLE_PUBLIC_KEY"]
    conditions = [REFERENCE.sub(" ", value) for key, value in dist_settings
                  if key == "SWIFT_ACTIVE_COMPILATION_CONDITIONS"]
    if not dist:
        problems.append("no configs: Distribution: entry in a settings: block")
    if feeds != [FEED_URL]:
        problems.append(f"Distribution sets SPARKLE_FEED_URL to {feeds}, want [{FEED_URL!r}]")
    if keys != [PUBLIC_KEY]:
        problems.append(f"Distribution sets SPARKLE_PUBLIC_KEY to {keys}, want [{PUBLIC_KEY!r}]")
    if not any(UPDATER_TOKEN.search(value) for value in conditions):
        problems.append("Distribution's SWIFT_ACTIVE_COMPILATION_CONDITIONS lacks SPARKLE_UPDATER")
    for name, settings in others:
        for key, value in settings:
            if key in ("SPARKLE_FEED_URL", "SPARKLE_PUBLIC_KEY"):
                problems.append(f"{name} sets {key}")
            if UPDATER_TOKEN.search(REFERENCE.sub(" ", value)):
                problems.append(f"{name}'s {key} names SPARKLE_UPDATER")
    revisions = sparkle_revisions(text)
    if revisions != [SPARKLE_REVISION]:
        problems.append(f"packages: Sparkle: revision is {revisions}, want [{SPARKLE_REVISION!r}]")
    return problems


def _insert_after(text: str, pattern: str, line_text: str) -> str:
    """The text with `line_text` (indented two past the matched line) after the one line that
    matches `pattern`; ValueError unless exactly one does."""
    lines = text.splitlines(keepends=True)
    found = [index for index, line in enumerate(lines) if re.fullmatch(pattern, line.rstrip("\n"))]
    if len(found) != 1:
        raise ValueError(f"{len(found)} lines match {pattern!r}")
    index = found[0]
    lines.insert(index + 1, " " * (_indent(lines[index]) + 2) + line_text + "\n")
    return "".join(lines)


def t1(_folder: Path) -> Result:
    text = PROJECT_YML.read_text(encoding="utf-8")
    problems = project_problems(text)
    if problems:
        return False, f"project.yml: {'; '.join(problems)}"
    leaks = {
        "SPARKLE_UPDATER in Release's conditions": _insert_after(
            text, r"\s+Release:\s*", 'SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) SPARKLE_UPDATER"'),
        "-DSPARKLE_UPDATER in Release's Swift flags": _insert_after(
            text, r"\s+Release:\s*", 'OTHER_SWIFT_FLAGS: "$(inherited) -DSPARKLE_UPDATER"'),
        "SPARKLE_FEED_URL in base:": _insert_after(
            text, r"\s+base:\s*", f"SPARKLE_FEED_URL: {FEED_URL}"),
        "another key in Distribution": text.replace(PUBLIC_KEY, base64.b64encode(bytes(32)).decode("ascii")),
    }
    passed = [name for name, leaked in leaks.items() if leaked == text or not project_problems(leaked)]
    if passed:
        return False, f"synthetic leaks passed: {passed}"
    return True, "project.yml passes; " + ", ".join(leaks) + " each fail"


def t2(_folder: Path) -> Result:
    good = base64.b64encode(bytes(range(32))).decode("ascii")
    cases = {
        "good": (good, True),
        "empty": ("", False),
        "31 bytes": (base64.b64encode(bytes(31)).decode("ascii"), False),
        "33 bytes": (base64.b64encode(bytes(33)).decode("ascii"), False),
        "not base64": ("not base64 at all, not even close!!!!!!!!!!=", False),
        "unpadded": (good.rstrip("="), False),
    }
    wrong = [name for name, (value, want) in cases.items() if is_public_key(value) != want]
    if wrong:
        return False, f"misjudged {wrong}"
    return True, f"{len(cases)} keys judged"


def _bundle_with_info(folder: Path, name: str, info: dict) -> Path:
    bundle = folder / f"{name}.app"
    (bundle / "Contents").mkdir(parents=True)
    with (bundle / INFO_PLIST).open("wb") as handle:
        plistlib.dump(info, handle)
    return bundle


def t3(folder: Path) -> Result:
    key = PUBLIC_KEY
    other = base64.b64encode(bytes(range(32))).decode("ascii")
    short = base64.b64encode(bytes(31)).decode("ascii")
    # (Info.plist, want R3, want D3, want D4)
    cases = {
        "release": ({"SUFeedURL": "", "SUPublicEDKey": ""}, True, False, False),
        "distribution": ({"SUFeedURL": FEED_URL, "SUPublicEDKey": key}, False, True, True),
        "neither key": ({}, False, False, False),
        "release with a feed": ({"SUFeedURL": FEED_URL, "SUPublicEDKey": ""}, False, True, False),
        "release with a key": ({"SUFeedURL": "", "SUPublicEDKey": key}, False, False, True),
        "an http feed": ({"SUFeedURL": FEED_URL.replace("https://", "http://"), "SUPublicEDKey": key},
                         False, False, True),
        "a short key": ({"SUFeedURL": FEED_URL, "SUPublicEDKey": short}, False, True, False),
        "another 32-byte key": ({"SUFeedURL": FEED_URL, "SUPublicEDKey": other}, False, True, False),
    }
    wrong = []
    for index, (name, (info, want_r3, want_d3, want_d4)) in enumerate(cases.items()):
        bundle = _bundle_with_info(folder, f"case{index}", info)
        got = (with_info(bundle, r3_keys)[0], with_info(bundle, d3_feed)[0], with_info(bundle, d4_key)[0])
        if got != (want_r3, want_d3, want_d4):
            wrong.append(f"{name}: R3/D3/D4 {got}, want {(want_r3, want_d3, want_d4)}")
    if wrong:
        return False, "; ".join(wrong)
    return True, f"{len(cases)} synthetic Info.plists judged"


CANNED_RELEASE = (
    "/x/Cut and Run.app/Contents/MacOS/Cut and Run:\n"
    "\t/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation "
    "(compatibility version 300.0.0, current version 4201.0.0)\n"
    "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1356.0.0)\n"
    "\t/usr/lib/swift/libswiftCoreImage.dylib (compatibility version 1.0.0, current version 2.2.0, weak)\n")
CANNED_SPARKLE = f"\t{SPARKLE_LOAD} (compatibility version 1.6.0, current version 2.10.1)\n"
CANNED_SPARKLE_A = ("\t@rpath/Sparkle.framework/Versions/A/Sparkle "
                    "(compatibility version 1.6.0, current version 2.10.1)\n")


def one_arch(text: str) -> Loads:
    return {"arm64": parse_otool(text)}


def t4(_folder: Path) -> Result:
    release = one_arch(CANNED_RELEASE)
    if len(release["arm64"]) != 3 or release["arm64"][2] != "/usr/lib/swift/libswiftCoreImage.dylib":
        return False, f"parse_otool read {release}"
    dist_text = CANNED_RELEASE + CANNED_SPARKLE
    d6_cases = {
        "Release plus Sparkle": (dist_text, True),
        "no Sparkle": (CANNED_RELEASE, False),
        "Sparkle twice": (dist_text + CANNED_SPARKLE, False),
        "another library added": (dist_text + "\t/usr/lib/libz.1.dylib (compatibility version 1.0.0)\n", False),
        "a Release library dropped": (dist_text.replace(
            "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1356.0.0)\n", ""), False),
        "another Sparkle path": (CANNED_RELEASE + CANNED_SPARKLE_A, False),
    }
    p2_cases = {
        "one, the expected path": (dist_text, True),
        "none": (CANNED_RELEASE, False),
        "another version folder": (CANNED_RELEASE + CANNED_SPARKLE_A, False),
        "two": (dist_text + CANNED_SPARKLE, False),
    }
    wrong = [f"D6 {name}" for name, (text, want) in d6_cases.items()
             if compare_loads(release, one_arch(text))[0] != want]
    wrong += [f"P2 {name}" for name, (text, want) in p2_cases.items()
              if one_sparkle_load(one_arch(text))[0] != want]
    # Two architectures, each with its own list: (x86_64, arm64, want D6 and P2).
    both = {"x86_64": parse_otool(CANNED_RELEASE), "arm64": parse_otool(CANNED_RELEASE)}
    two_cases = {
        "Sparkle in both": (dist_text, dist_text, True),
        "Sparkle in x86_64 alone": (dist_text, CANNED_RELEASE, False),
        "Sparkle in arm64 alone": (CANNED_RELEASE, dist_text, False),
    }
    for name, (intel, arm, want) in two_cases.items():
        loads = {"x86_64": parse_otool(intel), "arm64": parse_otool(arm)}
        if compare_loads(both, loads)[0] != want:
            wrong.append(f"D6 {name}")
        if one_sparkle_load(loads)[0] != want:
            wrong.append(f"P2 {name}")
    if compare_loads(both, one_arch(dist_text))[0]:
        wrong.append("D6 an architecture dropped")
    if wrong:
        return False, f"misjudged {wrong}"
    return True, (f"{len(d6_cases)} D6, {len(p2_cases)} P2 and {len(two_cases)} two-architecture "
                  "listings judged")


def selftest() -> int:
    print("updater_check's selftest: the rows' own logic, no build\n")
    cases = (("T1 project.yml sets the updater in Distribution alone", t1),
             ("T2 the public-key validator", t2),
             ("T3 R3, D3 and D4 over synthetic Info.plists", t3),
             ("T4 D6 and P2 over canned otool -L text", t4))
    passed = 0
    for name, case in cases:
        folder = Path(tempfile.mkdtemp(prefix="updater-check-selftest-"))
        try:
            ok, detail = case(folder)
        except Exception as error:  # a broken case is a scored failure, not a crash
            ok, detail = False, f"{type(error).__name__}: {error}"
        finally:
            shutil.rmtree(folder, ignore_errors=True)
        passed += ok
        print(f"  {'ok  ' if ok else 'FAIL'} {name} — {detail}")
    print(f"\nupdater_check selftest: {passed}/{len(cases)}")
    return 0 if passed == len(cases) else 1


# MARK: - main

def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    parser = argparse.ArgumentParser(prog="updater_check.py",
                                     description="Sparkle is loaded by Distribution alone; "
                                                 "--selftest checks the rows' own logic with no build.")
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("dist", help="D1–D8 over Distribution and R1–R5 over Release")
    command.add_argument("--release", type=Path, required=True, help="the Release Cut and Run.app")
    command.add_argument("--dist", type=Path, required=True, help="the Distribution Cut and Run.app")
    published = commands.add_parser("published", help="the exported, Developer ID signed app (publish.yml)")
    published.add_argument("--app", type=Path, required=True, help="the exported Cut and Run.app")
    published.add_argument("--version", required=True, help="the release's CFBundleShortVersionString")
    published.add_argument("--build", required=True, help="the release's CFBundleVersion, the run number")
    for each in (command, published):
        each.add_argument("--license", type=Path, default=SPARKLE_LICENSE,
                          help="Sparkle's LICENSE (default: the package's, under build/)")
    arguments = parser.parse_args(argv)
    if arguments.command == "dist":
        print("updater_check dist: Distribution loads Sparkle, Release does not\n")
        return report(evaluate(dist_rows(arguments.release, arguments.dist, arguments.license)), "dist")
    print("updater_check published: the exported app's updater\n")
    return report(evaluate(published_rows(arguments.app, arguments.version, arguments.build,
                                          arguments.license)), "published")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
