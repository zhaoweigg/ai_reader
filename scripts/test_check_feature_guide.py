"""Host tests exercise the gate against committed snapshots in tiny Git repos."""

import copy
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

import check_feature_guide as guide

SCRIPT = Path(guide.__file__).resolve()
FIXTURE = SCRIPT.parent.parent / "LeafReaderTests/Fixtures/FeatureGuide"


class FeatureGuideGateTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "guide-tests@example.com")
        self.git("config", "user.name", "Guide gate tests")
        self.git("config", "commit.gpgsign", "false")
        self.app_version("1.8.0")
        self.commit("Release 1.8.0")
        self.app_version("1.9.0")
        self.commit("Release 1.9.0")
        self.app_version("1.10.0")
        self.base = self.commit("Release 1.10.0")
        self.path = self.root / guide.GUIDE
        self.inventory = self.root / guide.AUTHORING / "inventory.json"
        self.controls = self.root / guide.AUTHORING / "controls.json"

    def command(self, *args):
        return subprocess.run(args, cwd=self.root, text=True, capture_output=True,
                              env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})

    def git(self, *args):
        result = self.command("git", *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def commit(self, subject, trailer=None):
        self.git("add", "-A")
        args = ["commit", "-qm", subject]
        if trailer is not None:
            args.extend(["-m", trailer])
        self.git(*args, "--allow-empty")
        return self.git("rev-parse", "HEAD")

    def app_version(self, version, path=guide.INFO):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(plistlib.dumps({guide.APP_VERSION: version}))

    def write_json(self, path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    def read_json(self, path):
        return json.loads(path.read_text(encoding="utf-8"))

    def run_gate(self, head="HEAD", *, base=None, app=None, failure=None):
        args = [sys.executable, str(SCRIPT), "--base", base or self.base, "--head", head]
        if app:
            args.extend(["--app", str(app)])
        result = self.command(*args)
        if failure:
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn(failure, result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def import_guide(self):
        shutil.copytree(FIXTURE, self.path)
        manifest = self.read_json(self.path / "manifest.json")
        extra_areas = [f"extra-{number}" for number in range(9)]
        manifest["groups"][-1]["areas"].extend(extra_areas)
        manifest["areas"].extend({"id": area, "name": area, "file": area + ".json"} for area in extra_areas)
        self.write_json(self.path / "manifest.json", manifest)
        sample = self.read_json(self.path / "listen.json")["entries"][0]
        for index, area in enumerate(extra_areas):
            extras = []
            for number in range(13 if index == 8 else 15):
                entry = copy.deepcopy(sample)
                entry.update(id=f"{area}.example-{number}", area=area, firstVersion=None, related=[])
                extras.append(entry)
            self.write_json(self.path / (area + ".json"), {"area": area, "entries": extras})
        headings = {
            entry["id"]: f"Heading for {entry['id']}"
            for area in manifest["areas"]
            for entry in self.read_json(self.path / area["file"])["entries"]
        }
        self.assertEqual(len(headings), 140)
        self.write_json(self.inventory, {
            "areas": [manifest["overviewArea"]] + [area for group in manifest["groups"] for area in group["areas"]],
            "entries": headings,
            "retiredIDs": [],
        })
        self.write_json(self.controls, {"controls": []})
        return self.commit("Import catalog", "Guide-Entries: " + ", ".join(headings))

    def change_entry(self, filename, transform, index=0):
        path = self.path / filename
        body = self.read_json(path)
        transform(body["entries"][index])
        self.write_json(path, body)

    def fake_app(self):
        path = self.root / "build" / "LeafReader.app"
        self.git("config", "core.excludesFile", str(self.root / ".git/info/exclude"))
        (self.root / ".git/info/exclude").write_text("/build/\n")
        self.app_version("1.10.0", "build/LeafReader.app/Info.plist")
        if self.path.is_dir():
            shutil.copytree(self.path, path / "FeatureGuide")
        return path

    def test_no_content_and_app_info(self):
        head = self.commit("Fixture changes only")
        self.assertIn("nothing to check", self.run_gate(head))
        app = self.fake_app()
        self.assertIn("nothing to check", self.run_gate(head, app=app))
        self.app_version("1.10.1", "build/LeafReader.app/Info.plist")
        self.run_gate(head, app=app, failure="CFBundleShortVersionString: built app and head")

    def test_full_import_and_built_bundle(self):
        head = self.import_guide()
        self.assertIn("140 entries in 15 areas", self.run_gate(head))
        app = self.fake_app()
        self.assertIn("and the built app", self.run_gate(head, app=app))
        expected = app / "FeatureGuide/listen.json"
        expected.write_bytes(expected.read_bytes() + b" ")
        self.run_gate(head, app=app, failure="listen.json: resource differs from head")
        (app / "FeatureGuide/drafts").mkdir()
        (app / "FeatureGuide/drafts/notes.txt").write_text("unbundled notes")
        self.run_gate(head, app=app, failure="FeatureGuide/drafts: unexpected")

    def test_bad_entry_data_names_the_entry_and_field(self):
        base = self.import_guide()
        scenarios = [
            ("listen.json", lambda e: e.update(destination="https://example.com"), "listen.start.destination"),
            ("listen.json", lambda e: e.update(related=["missing.id"]), "listen.start.related"),
            ("listen.json", lambda e: e["searchWords"].pop("zh-Hans"), "listen.start.searchWords"),
            ("listen.json", lambda e: e.update(area="history"), "listen.start.area"),
            ("listen.json", lambda e: e["copy"].update(zh={"title": "Other"}), "listen.start.copy"),
            ("listen.json", lambda e: e["copy"]["en"].update(kept=[]), "listen.start.copy.en.kept"),
            ("listen.json", lambda e: e["copy"]["en"].update(sent=[]), "listen.start.copy.en.sent"),
            ("sync.json", lambda e: e["copy"]["en"]["sent"][0].pop("value"), "sync.icloud.copy.en.sent[0]"),
            ("listen.json", lambda e: e["copy"]["en"].update(moreDetail=[{"kind": "stack", "heading": "Stack",
                                                                         "values": [{"label": "Row"}]}]),
             "listen.start.copy.en.moreDetail[0].values[0]"),
            ("listen.json", lambda e: e.update(id="history.recording"), "history.recording.id"),
            ("listen.json", lambda e: e.update(canonicalFeatureID="history.explanation"), "listen.start.canonicalFeatureID"),
            ("settings.json", lambda e: e.update(id="settings.unknown"), "ai.settings.id"),
            ("sync.json", lambda e: e.update(editorialNote="Private"), "sync.icloud: unknown fields"),
        ]
        for filename, change, failure in scenarios:
            with self.subTest(failure=failure):
                self.git("reset", "--hard", base)
                self.change_entry(filename, change)
                self.run_gate(self.commit("Break fixture"), base=base, failure=failure)

    def test_disallows_invalid_json_and_unlisted_files(self):
        base = self.import_guide()
        link = self.path / "draft.json"
        link.write_text("{}")
        self.run_gate(self.commit("Add an extra resource"), base=base, failure="draft.json: unexpected")
        self.git("reset", "--hard", base)
        file = self.path / "listen.json"
        file.write_bytes(b'{"area":"listen","area":"listen","entries":[]}')
        self.run_gate(self.commit("Duplicate a JSON key"), base=base, failure="listen.json.area: duplicate")
        self.git("reset", "--hard", base)
        file.write_bytes(b'{"entries":[')
        self.run_gate(self.commit("Truncate JSON"), base=base, failure="listen.json: invalid UTF-8 JSON")

    def test_semantic_declarations_and_empty_reasons(self):
        base = self.import_guide()
        cases = [
            (None, True, "listen.start.Guide-Entries: changed entry is undeclared"),
            ("Guide-No-Change: fixture only", True, "listen.start.Guide-Entries: changed entry is undeclared"),
            ("Guide-Entries: listen.start, history.recording", True, "history.recording.Guide-Entries: declared"),
            ("Guide-Entries: listen.start\nGuide-No-Change: fixture only", True, "conflicts"),
            ("Guide-No-Change:", False, "Guide-No-Change: expected nonempty"),
        ]
        for trailer, change, failure in cases:
            with self.subTest(trailer=trailer):
                self.git("reset", "--hard", base)
                if change:
                    self.change_entry("listen.json", lambda e: e["controls"].append("Play"))
                self.run_gate(self.commit("Change", trailer), base=base, failure=failure)
        self.git("reset", "--hard", base)
        file = self.path / "listen.json"
        file.write_text(json.dumps(self.read_json(file)))
        self.assertIn("fixture formatting", self.run_gate(self.commit("Reformat", "Guide-No-Change: fixture formatting"), base=base))

    def test_rebase_excludes_inherited_trailers_and_aggregates_branch_declarations(self):
        initial = self.import_guide()
        self.git("switch", "-qc", "feature")
        self.change_entry("listen.json", lambda e: e["controls"].append("Play"))
        self.commit("Edit Listen", "Guide-Entries: listen.start")
        self.change_entry("goals.json", lambda e: e["controls"].append("Cancel"))
        self.commit("Edit Goals", "Guide-Entries: goals.setup")
        self.git("switch", "-q", "main")
        self.change_entry("settings.json", lambda e: e["controls"].append("Save"))
        current = self.commit("Edit Settings on main", "Guide-Entries: ai.settings")
        self.git("switch", "-q", "feature")
        self.run_gate(base=current, failure="head must include base")
        self.git("rebase", "main")
        self.assertIn("Declared: goals.setup, listen.start", self.run_gate(base=current))
        self.assertNotEqual(initial, current)

    def test_deletes_reserve_ids_and_reuse_fails(self):
        base = self.import_guide()
        area = self.path / "history.json"
        old = self.read_json(area)
        old_inventory = self.read_json(self.inventory)
        self.write_json(area, {**old, "entries": old["entries"][:1]})
        inventory = copy.deepcopy(old_inventory)
        del inventory["entries"]["history.explanation"]
        self.write_json(self.inventory, inventory)
        head = self.commit("Delete without retirement", "Guide-Entries: history.explanation")
        self.run_gate(head, base=base, failure="history.explanation.id: retirement")
        inventory["retiredIDs"].append("history.explanation")
        self.write_json(self.inventory, inventory)
        retired = self.commit("Reserve the retired ID")
        self.run_gate(retired, base=base)
        self.write_json(area, old)
        self.write_json(self.inventory, old_inventory)
        self.run_gate(self.commit("Reuse ID", "Guide-Entries: history.explanation"), base=retired,
                      failure="history.explanation.id: retirement")

    def test_entry_can_move_areas_with_its_id(self):
        base = self.import_guide()
        history = self.path / "history.json"
        overview = self.path / "overview.json"
        history_data = self.read_json(history)
        overview_data = self.read_json(overview)
        moved = history_data["entries"].pop()
        moved["area"] = "overview"
        overview_data["entries"].append(moved)
        self.write_json(history, history_data)
        self.write_json(overview, overview_data)
        self.run_gate(self.commit("Move an entry", "Guide-Entries: history.explanation"), base=base)

    def test_versions_check_main_history_and_built_candidate(self):
        base = self.import_guide()
        for value, failure in [("1.09.0", "invalid value"), ("1.11.0", "newer than"), ("1.9.1", "absent from main")]:
            with self.subTest(value=value):
                self.git("reset", "--hard", base)
                self.change_entry("listen.json", lambda e: e.update(firstVersion=value))
                head = self.commit("Set milestone", "Guide-Entries: listen.start")
                self.run_gate(head, base=base, failure=f"listen.start.firstVersion: {failure}" if value != "1.9.1"
                              else "1.9.1 is absent from main")
        self.git("reset", "--hard", base)
        self.app_version("1.11.0")
        self.change_entry("listen.json", lambda e: e.update(firstVersion="1.11.0"))
        head = self.commit("Introduce a feature in candidate", "Guide-Entries: listen.start")
        self.run_gate(head, base=base, failure="is not a verified built candidate version")
        app = self.fake_app()
        self.app_version("1.11.0", "build/LeafReader.app/Info.plist")
        self.run_gate(head, base=base, app=app)

    def test_control_rename_and_wrong_page_fail(self):
        base = self.import_guide()
        source = self.root / "LeafReader/Settings.swift"
        self.write_json(self.controls, {"controls": [{
            "entryID": "history.recording", "source": "LeafReader/Settings.swift",
            "page": "SettingsView", "label": "Reading history",
            "accessibilityID": "settings.history", "destination": "history",
        }]})
        source.write_text('struct SettingsView { var body: some View { Text("Reading history") } }')
        mapped = self.commit("Map a control", "Guide-No-Change: record the test path")
        self.assertIn("Control evidence required", self.run_gate(mapped, base=base))
        source.write_text('struct SettingsView { var body: some View { Text("History") } }\n'
                          'struct OtherView { var body: some View { Text("Reading history") } }')
        self.run_gate(self.commit("Rename on the correct page", "Guide-No-Change: test fixture only"),
                      base=mapped, failure="'Reading history' was not found on SettingsView")
        source.write_text('struct SettingsView {}\nextension SettingsView { var body: some View { Text("Reading history") } }')
        self.run_gate(self.commit("Restore on the correct page"), base=mapped)

    def test_control_template_and_english_localization(self):
        base = self.import_guide()
        source = self.root / "LeafReader/Goals.swift"
        source.write_text('struct GoalsView { var body: some View { Text("Goal for \\(year)") } }')
        path = self.root / guide.ENGLISH
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('"Goal for %@" = "Target for %d";\n')
        self.change_entry("goals.json", lambda e: (
            e["controls"].append("Target for 2026"),
            e["copy"]["en"]["where"].append({"label": "Path", "value": "Settings → Target for 2026"}),
        ))
        self.write_json(self.controls, {"controls": [{
            "entryID": "goals.setup", "source": "LeafReader/Goals.swift", "page": "GoalsView",
            "label": "Target for {year}", "accessibilityID": "goals.year", "destination": "goals",
            "localizationKey": "Goal for {year}", "substitutions": {"year": "2026"},
        }]})
        mapped = self.commit("Map a localized template", "Guide-Entries: goals.setup")
        self.assertIn("GoalsView / Target for 2026", self.run_gate(mapped, base=base))
        path.write_text('"Goal for %@" = "Plan for %d";\n')
        self.run_gate(self.commit("Change English text", "Guide-No-Change: test fixture only"), base=mapped,
                      failure="English localization resolves to 'Plan for 2026'")


if __name__ == "__main__":
    unittest.main()
