#!/usr/bin/env python3
"""Check a Release archive of Leaf before it goes to TestFlight.

It looks at the app inside the archive, never at the project: identity, privacy manifest,
encryption key, icon, usage texts, test code and leftovers. TestFlight updates the installed
Leaf only under the same bundle ID and team, so any other is refused. An unsigned archive
passes as a trial; with --team it is refused too.
"""

import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

BUNDLE_ID = "com.weizhao.leafreader"
NAME = "Leaf"
TEAM = "TXCLU6TPCW"
TEST_CODE = ("SilentTestAudio", "--ui-testing", "LEAF_UI_", "_webProcessIdentifier")
USAGE_TEXTS = ("NSLocationWhenInUseUsageDescription", "NSMicrophoneUsageDescription",
               "NSPhotoLibraryAddUsageDescription", "NSSpeechRecognitionUsageDescription")
# Apple's lists of APIs that need a reason, as they show in a binary.
REASON_APIS = {
    "UserDefaults": r"NSUserDefaults$",
    "SystemBootTime": r"systemUptime|_mach_absolute_time",
    "FileTimestamp": r"NSURL(ContentModification|Creation)DateKey|NSFile(Creation|Modification)Date|fileModificationDate"
                     r"|_(f|l)?stat(at)?(64)?|_f?getattrlist(at|bulk)?",
    "DiskSpace": r"NSURLVolume(Total|Available)Capacity\w*|NSFileSystem(Free)?Size|_f?stat(v)?fs(64)?",
    "ActiveKeyboards": r"activeInputModes",
}


def problems(info, manifest, symbols, words, files, bundle_id, name):
    """Everything that is wrong, in plain words. An empty list is a pass."""
    found = []
    if info.get("CFBundleIdentifier") != bundle_id:
        found.append(f"bundle ID is {info.get('CFBundleIdentifier')}, expected {bundle_id}")
    if info.get("CFBundleDisplayName") != name:
        found.append(f"name is {info.get('CFBundleDisplayName')!r}, expected {name!r}")
    if info.get("ITSAppUsesNonExemptEncryption") is not False:
        found.append("ITSAppUsesNonExemptEncryption is not NO")
    found += [f"no {key}" for key in USAGE_TEXTS if not info.get(key)]
    if "CFBundleIcons" not in info or "Assets.car" not in files:
        found.append("no app icon")
    if manifest is None:
        found.append("no PrivacyInfo.xcprivacy at the top of the app")
    else:
        declared = {item["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory")
                    for item in manifest.get("NSPrivacyAccessedAPITypes", []) if item.get("NSPrivacyAccessedAPITypeReasons")}
        for category, pattern in REASON_APIS.items():
            used = sorted({symbol for symbol in symbols if re.search(rf"^(?:_OBJC_CLASS_\$_|_)?(?:{pattern})$", symbol)})
            if used and category not in declared:
                found.append(f"{category} is used ({', '.join(used)}) without a reason in the manifest")
    found += [f"test code is in the app: {word}" for word in TEST_CODE if word in words]
    found += [f"leftover: {file}" for file in files
              if file.startswith(("Frameworks/", "PlugIns/")) or file.endswith((".dylib", ".a", ".framework", ".xctest"))]
    return found


def signing_problems(signed, team):
    """`signed` is what codesign says about the app. Without a team, only a missing signature is let through."""
    if f"TeamIdentifier={team or TEAM}\n" in signed or (not team and "is not signed at all" in signed):
        return []
    return [f"the app is not signed by team {team or TEAM}"]


def run(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True, errors="replace").stdout


def check(archive, bundle_id, name, team):
    apps = list((archive / "Products/Applications").glob("*.app"))
    if len(apps) != 1:
        return None, "", [f"expected one app in {archive}, found {len(apps)}"]
    app = apps[0]
    info = plistlib.loads((app / "Info.plist").read_bytes())
    binary = str(app / info["CFBundleExecutable"])
    manifest = app / "PrivacyInfo.xcprivacy"
    symbols = {line.split()[-1] for line in run("nm", "-u", binary).splitlines() if line.strip()}
    symbols |= {line.split()[-1] for line in run("otool", "-v", "-s", "__TEXT", "__objc_methname", binary).splitlines() if line.strip()}
    files = [str(path.relative_to(app)) for path in app.rglob("*")]
    found = problems(info, plistlib.loads(manifest.read_bytes()) if manifest.exists() else None, symbols,
                     run("strings", "-", binary), files, bundle_id, name)
    if run("lipo", "-archs", binary).split() != ["arm64"]:
        found.append("the app is not built for arm64 alone")
    icons = json.loads(run("xcrun", "assetutil", "--info", str(app / "Assets.car"))) if "Assets.car" in files else []
    if not any(icon.get("PixelWidth") == 1024 and icon.get("Opaque") for icon in icons):
        found.append("no opaque 1024 icon")
    signed = subprocess.run(["codesign", "-dv", str(app)], capture_output=True, text=True).stderr
    return info, signed, found + signing_problems(signed, team)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--bundle-id", default=BUNDLE_ID)
    parser.add_argument("--name", default=NAME)
    parser.add_argument("--team", help="refuse an unsigned app too, and any team but this one")
    options = parser.parse_args()
    info, signed, found = check(options.archive, options.bundle_id, options.name, options.team)
    for problem in found:
        print(f"REFUSED: {problem}")
    if found:
        return 1
    print(f"OK: {info['CFBundleDisplayName']} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}), {info['CFBundleIdentifier']}")
    if "is not signed at all" in signed:
        print("NOT SIGNED: a trial archive, not one to upload")
    return 0


if __name__ == "__main__":
    sys.exit(main())
