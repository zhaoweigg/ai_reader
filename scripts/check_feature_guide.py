#!/usr/bin/env python3
"""Validate a Leaf guide candidate against fetched main using Git objects."""

import argparse
import json
from pathlib import Path, PurePosixPath
import plistlib
import re
import subprocess
import sys
from xml.parsers.expat import ExpatError

GUIDE = "LeafReader/Resources/FeatureGuide"
AUTHORING = "docs/feature-guide"
INFO = "LeafReader/Info.plist"
ENGLISH = "LeafReader/Resources/SeriesLocalization/en.lproj/Localizable.strings"
APP_VERSION = "CFBundleShortVersionString"
ID = re.compile(r"[a-z][a-z0-9]*(?:[.-][a-z0-9]+)*", re.ASCII)
AREA_FILE = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*\.json", re.ASCII)
VERSION = re.compile(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", re.ASCII)
HELP = {"sync.icloud": "iCloud", "places.setup": "places", "history.recording": "history", "ai.settings": "ai"}
DESTINATIONS = {*HELP.values(), "floatingButton", "nyt", "websiteLog", "visitsKeptApart", "goals"}
PRIMARY = ("where", "default", "limits", "kept", "since")


class GuideError(ValueError):
    pass


def require(condition, field, reason):
    if not condition:
        raise GuideError(f"{field}: {reason}")


def keys(value, field, required, optional=()):
    require(isinstance(value, dict), field, "expected an object")
    missing = set(required) - value.keys()
    unknown = value.keys() - set(required) - set(optional)
    require(not missing, field, f"missing fields: {', '.join(sorted(missing))}")
    require(not unknown, field, f"unknown fields: {', '.join(sorted(unknown))}")


def string(value, field):
    require(isinstance(value, str) and value.strip(), field, "expected nonempty text")
    return value


def match(value, pattern, field):
    require(pattern.fullmatch(string(value, field)), field, f"invalid value {value!r}")
    return value


def array(value, field, *, nonempty=True):
    require(isinstance(value, list) and (value or not nonempty), field,
            "expected a nonempty array" if nonempty else "expected an array")
    return value


def strings(value, field, *, nonempty=True):
    return [string(item, field) for item in array(value, field, nonempty=nonempty)]


def ids(value, field, *, nonempty=True):
    result = [match(item, ID, field) for item in array(value, field, nonempty=nonempty)]
    require(len(set(result)) == len(result), field, "contains repeated IDs")
    return result


def version(value, field):
    numbers = match(value, VERSION, field).split(".")
    require(all(len(part) <= 19 for part in numbers), field, "version component exceeds the app’s integer range")
    parts = tuple(int(part) for part in numbers)
    require(max(parts) <= 2**63 - 1, field, "version component exceeds the app’s integer range")
    return parts


def read_json(raw, field):
    def object_pairs(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"{field}.{key}", "duplicate JSON object key")
            result[key] = value
        return result

    def reject_constant(value):
        raise GuideError(f"{field}: invalid JSON value {value}")

    try:
        return json.loads(raw.decode("utf-8"), object_pairs_hook=object_pairs, parse_constant=reject_constant)
    except (UnicodeError, json.JSONDecodeError) as exc:
        raise GuideError(f"{field}: invalid UTF-8 JSON ({exc})") from exc


def lines(value, field):
    for index, line in enumerate(array(value, field)):
        path = f"{field}[{index}]"
        keys(line, path, ("label", "value"))
        for key, text in line.items():
            string(text, f"{path}.{key}")


def check_copy(copy, entry_id):
    keys(copy, f"{entry_id}.copy", ("en",))
    field = f"{entry_id}.copy.en"
    english = copy["en"]
    keys(english, field, ("title", "summary", *PRIMARY), ("sent", "moreDetail"))
    string(english["title"], f"{field}.title")
    summary = strings(english["summary"], f"{field}.summary")
    require(len(summary) <= 2, f"{field}.summary", "expected one or two separate sentences")
    for name in PRIMARY:
        lines(english[name], f"{field}.{name}")
    if "sent" in english:
        lines(english["sent"], f"{field}.sent")
    for index, block in enumerate(array(english.get("moreDetail", []), f"{field}.moreDetail", nonempty=False)):
        path = f"{field}.moreDetail[{index}]"
        require(isinstance(block, dict), path, "expected a paragraph or stack object")
        kind = block.get("kind")
        if kind == "paragraph":
            keys(block, path, ("kind", "text"))
            string(block["text"], f"{path}.text")
        elif kind == "stack":
            keys(block, path, ("kind", "heading", "values"))
            string(block["heading"], f"{path}.heading")
            lines(block["values"], f"{path}.values")
        else:
            raise GuideError(f"{path}.kind: expected paragraph or stack")


def check_entry(entry, area, file):
    require(isinstance(entry, dict), file, "expected an entry object")
    field = match(entry.get("id"), ID, f"{file}.id")
    keys(entry, field, ("id", "area", "copy", "controls", "searchWords", "firstVersion", "related"),
         ("canonicalFeatureID", "destination"))
    require(entry["area"] == area, f"{field}.area", f"expected enclosing area {area}")
    check_copy(entry["copy"], field)
    strings(entry["controls"], f"{field}.controls", nonempty=False)
    words = entry["searchWords"]
    keys(words, f"{field}.searchWords", ("en", "zh-Hans"))
    for locale, terms in words.items():
        strings(terms, f"{field}.searchWords.{locale}")
    if entry["firstVersion"] is not None:
        version(entry["firstVersion"], f"{field}.firstVersion")
    if "destination" in entry:
        route = string(entry["destination"], f"{field}.destination")
        require(route in DESTINATIONS, f"{field}.destination", f"unknown route {route!r}")
    if "canonicalFeatureID" in entry:
        match(entry["canonicalFeatureID"], ID, f"{field}.canonicalFeatureID")
    ids(entry["related"], f"{field}.related", nonempty=False)


def manifest_areas(manifest):
    keys(manifest, "manifest", ("schemaVersion", "overviewArea", "groups", "areas"))
    require(type(manifest["schemaVersion"]) is int and manifest["schemaVersion"] == 1,
            "manifest.schemaVersion", "expected integer 1")
    ordered = [match(manifest["overviewArea"], ID, "manifest.overviewArea")]
    group_ids = set()
    for group in array(manifest["groups"], "manifest.groups", nonempty=False):
        keys(group, "manifest.groups", ("id", "name", "areas"))
        group_id = match(group["id"], ID, "manifest.groups.id")
        require(group_id not in group_ids, f"{group_id}.id", "repeated group ID")
        group_ids.add(group_id)
        string(group["name"], f"{group_id}.name")
        ordered.extend(ids(group["areas"], f"{group_id}.areas"))

    areas = {}
    filenames = {"manifest.json"}
    for record in array(manifest["areas"], "manifest.areas"):
        keys(record, "manifest.areas", ("id", "name", "file"))
        area = match(record["id"], ID, "manifest.areas.id")
        string(record["name"], f"{area}.name")
        filename = match(record["file"], AREA_FILE, f"{area}.file")
        require(area not in areas, f"{area}.id", "repeated area ID")
        require(filename not in filenames, f"{area}.file", f"repeated or reserved filename {filename}")
        filenames.add(filename)
        areas[area] = filename

    require(len(ordered) == len(areas) and set(ordered) == areas.keys(),
            "manifest.areas", "Overview and groups must assign each known area exactly once")
    return {area: areas[area] for area in ordered}


def catalog(snapshot):
    files = snapshot.guide_files()
    if not files:
        return {}, {}
    require("manifest.json" in files, "manifest.json", "missing from the guide resource directory")
    areas = manifest_areas(read_json(files["manifest.json"], "manifest.json"))
    exact_files(files, {"manifest.json", *areas.values()}, "guide resources")
    entries = {}
    for area, filename in areas.items():
        body = read_json(files[filename], filename)
        keys(body, filename, ("area", "entries"))
        require(body["area"] == area, f"{filename}.area", f"expected {area}")
        for entry in array(body["entries"], f"{filename}.entries"):
            check_entry(entry, area, filename)
            entry_id = entry["id"]
            require(entry_id not in entries, f"{entry_id}.id", "duplicate entry ID")
            entries[entry_id] = entry
    for entry_id, entry in entries.items():
        for related in entry["related"]:
            require(related != entry_id and related in entries, f"{entry_id}.related", f"invalid related ID {related}")
        if "canonicalFeatureID" in entry:
            target_id = entry["canonicalFeatureID"]
            target = entries.get(target_id)
            require(target_id != entry_id and target and "canonicalFeatureID" not in target,
                    f"{entry_id}.canonicalFeatureID", f"expected a direct reference to another entry, got {target_id}")
            require(target["firstVersion"] is not None and entry["firstVersion"] in (None, target["firstVersion"]),
                    f"{entry_id}.canonicalFeatureID", f"expected the versioned canonical entry for the same feature, got {target_id}")

    for entry_id, route in HELP.items():
        if entry_id in entries:
            require(entries[entry_id].get("destination") == route, f"{entry_id}.destination", f"expected help route {route}")
        else:
            raise GuideError(f"{entry_id}.id: missing canonical help entry")
    return areas, entries


def exact_files(actual, expected, field):
    for unexpected in sorted(actual.keys() - expected):
        raise GuideError(f"{field}/{unexpected}: unexpected file")
    for missing in sorted(expected - actual.keys()):
        raise GuideError(f"{field}/{missing}: missing file")


def inventory(snapshot, areas, entries):
    field = "inventory.json"
    record = snapshot.json(f"{AUTHORING}/{field}")
    keys(record, field, ("areas", "entries", "retiredIDs"))
    require(ids(record["areas"], f"{field}.areas") == list(areas), f"{field}.areas", "expected the catalog area order")
    require(isinstance(record["entries"], dict), f"{field}.entries", "expected an ID-to-heading object")
    crosswalk = record["entries"]
    for entry_id in sorted(entries.keys() ^ crosswalk.keys()):
        raise GuideError(f"{entry_id}.id: inventory and catalog disagree")
    headings = set()
    for entry_id, heading in crosswalk.items():
        heading = string(heading, f"{entry_id}.inventory")
        require(heading not in headings, f"{entry_id}.inventory", f"duplicate source heading {heading!r}")
        headings.add(heading)
    retired = set(ids(record["retiredIDs"], f"{field}.retiredIDs", nonempty=False))
    for entry_id in sorted(retired & entries.keys()):
        raise GuideError(f"{entry_id}.id: retired ID is reused")
    return retired


def check_inventory(base, head, old_areas, old, areas, entries):
    retired = inventory(head, areas, entries)
    if not old:
        require(len(areas) == 15 and len(entries) == 140, "inventory.json",
                f"initial import requires 15 areas and 140 entries, found {len(areas)} and {len(entries)}")
        require(not retired, "inventory.json.retiredIDs", "initial import has no previous guide IDs to retire")
        return
    reserved = inventory(base, old_areas, old) | (old.keys() - entries.keys())
    for entry_id in sorted(reserved - retired):
        raise GuideError(f"{entry_id}.id: retirement must remain reserved in inventory.json")
    for entry_id in sorted(retired - reserved):
        raise GuideError(f"{entry_id}.id: cannot retire an ID absent from the base catalog and its retirement list")


class Snapshot:
    def __init__(self, ref):
        self.sha = git("rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}").decode().strip()

    def read(self, path):
        return git("show", f"{self.sha}:{path}")

    def json(self, path):
        return read_json(self.read(path), path)

    def guide_files(self):
        files = {}
        for line in git("ls-tree", "-rz", self.sha, "--", GUIDE).decode().split("\0"):
            if not line:
                continue
            meta, path = line.split("\t", 1)
            require(meta.split()[0] in {"100644", "100755"}, path, "expected a regular resource file")
            files[path.removeprefix(GUIDE + "/")] = self.read(path)
        return files


def git(*args, input=None):
    result = subprocess.run(["git", *args], input=input, capture_output=True, check=False)
    require(result.returncode == 0, "Git", result.stderr.decode(errors="replace").strip() or "command failed")
    return result.stdout


def check_declarations(base, head, old, entries):
    changed = {entry_id for entry_id in old.keys() | entries.keys() if old.get(entry_id) != entries.get(entry_id)}
    if base.sha == head.sha:
        return
    declared = set()
    reasons = []
    # The range excludes all ancestors of current main, including main merged into the branch.
    commits = git("log", "--format=%B%x00", f"{base.sha}..{head.sha}").split(b"\0")
    for commit in commits:
        if not commit.strip():
            continue
        trailers = git("interpret-trailers", "--parse", input=commit).decode()
        for line in trailers.splitlines():
            key, _, value = line.partition(":")
            if key.casefold() == "guide-entries":
                declared.update(match(item.strip(), ID, "Guide-Entries") for item in value.split(","))
            elif key.casefold() == "guide-no-change":
                reasons.append(string(value, "Guide-No-Change").strip())
    require(not (declared and reasons), "Guide-Entries", "conflicts with Guide-No-Change")
    require(len(reasons) <= 1, "Guide-No-Change", "expected one specific reason for the pull request")
    for entry_id in sorted(changed - declared):
        raise GuideError(f"{entry_id}.Guide-Entries: changed entry is undeclared")
    for entry_id in sorted(declared - changed):
        raise GuideError(f"{entry_id}.Guide-Entries: declared entry has no semantic change")
    require(declared or reasons, "Guide-Entries", "missing Guide-Entries or Guide-No-Change trailer")
    print("Declared:", ", ".join(sorted(declared)) if declared else f"no change ({reasons[0]})")


# Swift source is used to check source ownership, including extensions. The real
# control, its identifier and accessibility label still need UI test evidence.
SWIFT_TOKEN = re.compile(
    r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"|[A-Za-z_]\w*|[{}.]', re.DOTALL
)
TYPE_WORDS = {"struct", "class", "enum", "actor", "extension"}
SUBSTITUTION = re.compile(r"\{([a-z][a-zA-Z0-9]*)\}")
FORMAT = re.compile(r"%@|%d|%ld")
STRINGS_PAIR = re.compile(r'"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;')


def page_literals(source, page):
    tokens = [token for token in SWIFT_TOKEN.findall(source) if not token.startswith(("//", "/*"))]
    owners = []
    pending = None
    literals = set()
    for index, token in enumerate(tokens):
        if token in TYPE_WORDS and index + 1 < len(tokens) and tokens[index + 1][0].isupper():
            pending = tokens[index + 1]
        elif token == "{":
            owners.append(pending)
            pending = None
        elif token == "}" and owners:
            owners.pop()
        elif token.startswith('"') and next((owner for owner in reversed(owners) if owner), None) == page:
            literals.add(token[1:-1])
    return literals


def check_mapping(mapping, entries, head):
    keys(mapping, "controls.json", ("entryID", "source", "page", "label", "accessibilityID", "destination"),
         ("localizationKey", "substitutions"))
    entry_id = match(mapping["entryID"], ID, "controls.json.entryID")
    field = f"{entry_id}.controls"
    require(entry_id in entries, field, "mapped entry does not exist")
    source = string(mapping["source"], f"{field}.source")
    path = PurePosixPath(source)
    require(path.parts[:1] == ("LeafReader",) and ".." not in path.parts and path.suffix == ".swift",
            f"{field}.source", "expected a LeafReader Swift source path")
    page = string(mapping["page"], f"{field}.page")
    label = string(mapping["label"], f"{field}.label")
    accessibility = string(mapping["accessibilityID"], f"{field}.accessibilityID")
    route = mapping["destination"]
    if route is not None:
        require(string(route, f"{field}.destination") in DESTINATIONS and entries[entry_id].get("destination") == route,
                f"{field}.destination", "mapped route does not match the entry")

    values = mapping.get("substitutions", {})
    require(isinstance(values, dict), f"{field}.substitutions", "expected a placeholder-to-value object")
    require(set(SUBSTITUTION.findall(label)) == values.keys(), f"{field}.substitutions",
            "values must cover the named placeholders in the displayed label")
    for name, value in values.items():
        string(value, f"{field}.substitutions.{name}")
    rendered = SUBSTITUTION.sub(lambda match: values[match[1]], label)
    copy = entries[entry_id]["copy"]["en"]
    where = [text for line in copy["where"] for text in line.values()]
    require(rendered in entries[entry_id]["controls"] and any(rendered in line for line in where),
            field, f"{rendered!r} must appear in controls and the structured Where path")

    key = mapping.get("localizationKey")
    if "localizationKey" in mapping:
        string(key, f"{field}.localizationKey")
        table = dict(STRINGS_PAIR.findall(head.read(ENGLISH).decode("utf-8")))
        lookup = SUBSTITUTION.sub(lambda _: "%@", key)
        require(lookup in table, f"{field}.localizationKey", f"{lookup!r} missing from English strings")
        translation = table[lookup]
        # Named placeholders survive when the table includes a template; standard
        # Swift localization format placeholders use the map’s supplied order.
        if FORMAT.search(translation):
            require(len(FORMAT.findall(translation)) == len(values), field, "English format and substitutions disagree")
            replacements = iter(values.values())
            translation = FORMAT.sub(lambda _: next(replacements), translation)
        translation = SUBSTITUTION.sub(lambda match: values.get(match[1], match[0]), translation)
        require(translation == rendered, field, f"English localization resolves to {translation!r}, expected {rendered!r}")

    literal = SUBSTITUTION.sub(lambda match: "\\(" + match[1] + ")", key or label)
    try:
        source_text = head.read(source).decode("utf-8")
    except (GuideError, UnicodeError) as exc:
        raise GuideError(f"{field}.source: cannot read {source} on head ({exc})") from exc
    literals = page_literals(source_text, page)
    accepted = {literal}
    if key is not None:
        accepted.add(lookup)
    require(literals & accepted, field, f"{rendered!r} was not found on {page} in {source}")
    return entry_id, source, page, rendered, accessibility


def check_controls(base, head, old, entries):
    field = f"{AUTHORING}/controls.json"
    record = head.json(field)
    keys(record, field, ("controls",))
    old_mappings = base.json(field)["controls"] if old else []
    seen = set()
    for mapping in array(record["controls"], field, nonempty=False):
        entry_id, source, page, label, accessibility = check_mapping(mapping, entries, head)
        identity = (entry_id, source, page, label)
        require(identity not in seen, f"{entry_id}.controls", f"duplicate mapping for {page} / {label}")
        seen.add(identity)
        if mapping not in old_mappings or old.get(entry_id) != entries[entry_id] or base.read(source) != head.read(source):
            print(f"Control evidence required for {entry_id}: {page} / {label} ({accessibility})")


def plist_version(data, field):
    try:
        record = plistlib.loads(data)
    except (plistlib.InvalidFileException, ExpatError, ValueError) as exc:
        raise GuideError(f"{field}: invalid property list ({exc})") from exc
    require(isinstance(record, dict), field, "expected a bundle information dictionary")
    return version(record.get(APP_VERSION), f"{field}.{APP_VERSION}")


def releases(base):
    history = git("log", "--first-parent", "--format=%H", base.sha, "--", INFO).decode().splitlines()
    versions = set()
    for commit in history:
        data = subprocess.run(["git", "show", f"{commit}:{INFO}"], capture_output=True, check=False)
        if data.returncode == 0:
            try:
                versions.add(plist_version(data.stdout, f"{commit}:{INFO}"))
            except GuideError:
                # Revisions before concrete version strings or while the plist was renamed.
                continue
    return versions


def check_versions(base, head, entries, built):
    candidate = plist_version(head.read(INFO), INFO)
    if built:
        installed = plist_version((built / "Info.plist").read_bytes(), str(built / "Info.plist"))
        require(installed == candidate, APP_VERSION, "built app and head Info.plist disagree")
    if not entries:
        return
    known = releases(base)
    for entry_id, entry in entries.items():
        if entry["firstVersion"] is None:
            continue
        current = version(entry["firstVersion"], f"{entry_id}.firstVersion")
        require(current <= candidate, f"{entry_id}.firstVersion", "newer than the candidate app")
        require(current in known or (built and current == candidate), f"{entry_id}.firstVersion",
                f"{entry['firstVersion']} is absent from main’s releases and is not a verified built candidate version")


def check_built_files(app, expected):
    directory = app / "FeatureGuide"
    if not directory.exists() and not directory.is_symlink():
        require(not expected, "built app/FeatureGuide", "missing resource folder")
        return
    require(expected and directory.is_dir() and not directory.is_symlink(), "built app/FeatureGuide",
            "unexpected or invalid resource folder")
    actual = {}
    for path in directory.rglob("*"):
        relative = path.relative_to(directory).as_posix()
        require(path.is_file() and not path.is_symlink(), f"built app/FeatureGuide/{relative}",
                "unexpected directory or non-regular resource")
        require(relative in expected, f"built app/FeatureGuide/{relative}", "unexpected file")
        actual[relative] = path.read_bytes()
    exact_files(actual, expected.keys(), "built app/FeatureGuide")
    for filename, data in expected.items():
        require(actual[filename] == data, f"built app/FeatureGuide/{filename}", "resource differs from head")


def run(base, head, app):
    old_areas, old = catalog(base)
    areas, entries = catalog(head)
    if app:
        check_built_files(app, head.guide_files())
    if not entries:
        require(not old, GUIDE, "cannot remove the entire guide catalog")
        if app:
            check_versions(base, head, entries, app)
        print("Feature guide: no guide content; nothing to check.")
        return
    require(git("rev-parse", "--is-shallow-repository").strip() == b"false", "Git", "full history is needed to verify releases")
    # Require the candidate to include current main so base-to-head changes
    # describe what will ship rather than also listing changes it has omitted.
    merge_base = git("merge-base", base.sha, head.sha).decode().strip()
    require(merge_base == base.sha, "Git", "head must include base; rebase or merge current main")
    check_inventory(base, head, old_areas, old, areas, entries)
    check_declarations(base, head, old, entries)
    check_controls(base, head, old, entries)
    check_versions(base, head, entries, app)
    print(f"Feature guide: checked {len(entries)} entries in {len(areas)} areas" + (" and the built app." if app else "."))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="current fetched main commit")
    parser.add_argument("--head", required=True, help="candidate commit")
    parser.add_argument("--app", type=Path, help="app built from the candidate")
    options = parser.parse_args()
    try:
        run(Snapshot(options.base), Snapshot(options.head), options.app)
    except (OSError, ValueError) as exc:
        print(f"Feature guide: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
