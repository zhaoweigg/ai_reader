from pathlib import Path
import plistlib
import unittest

from check_testflight_archive import BUNDLE_ID, NAME, TEAM, USAGE_TEXTS, problems, signing_problems

INFO = {"CFBundleIdentifier": "com.weizhao.leafreader", "CFBundleDisplayName": "Leaf", "CFBundleIcons": {},
        "ITSAppUsesNonExemptEncryption": False, **{key: "why" for key in USAGE_TEXTS}}
MANIFEST = {"NSPrivacyAccessedAPITypes": [{"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
                                           "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]}]}


def found(info=INFO, manifest=MANIFEST, symbols=("_OBJC_CLASS_$_NSUserDefaults",), words="", files=("Assets.car",)):
    return problems(info, manifest, symbols, words, files, BUNDLE_ID, NAME)


class CheckTestFlightArchiveTests(unittest.TestCase):
    def test_a_good_app_passes(self):
        self.assertEqual(found(), [])

    def test_another_id_or_name_is_refused(self):
        self.assertEqual(found(info={**INFO, "CFBundleIdentifier": "com.example.other"}),
                         ["bundle ID is com.example.other, expected com.weizhao.leafreader"])
        self.assertEqual(found(info={**INFO, "CFBundleDisplayName": "Other"}), ["name is 'Other', expected 'Leaf'"])

    def test_another_team_is_refused_and_unsigned_is_only_a_trial(self):
        ours, other, unsigned = f"TeamIdentifier={TEAM}\n", "TeamIdentifier=OTHERTEAM1\n", "x.app: code object is not signed at all\n"
        refused = [f"the app is not signed by team {TEAM}"]
        self.assertEqual([signing_problems(ours, team) for team in (None, TEAM)], [[], []])
        self.assertEqual([signing_problems(other, team) for team in (None, TEAM)], [refused, refused])
        self.assertEqual([signing_problems(unsigned, team) for team in (None, TEAM)], [[], refused])
        self.assertEqual(signing_problems("TeamIdentifier=not set\n", None), refused)

    def test_the_export_options_keep_the_team_and_the_build_number(self):
        for name in ("export", "upload"):
            options = plistlib.loads((Path(__file__).parent / f"testflight-{name}-options.plist").read_bytes())
            self.assertEqual(options, {"method": "app-store-connect", "destination": name, "teamID": TEAM, "signingStyle": "automatic",
                                       "uploadSymbols": True, "testFlightInternalTestingOnly": True,
                                       "manageAppVersionAndBuildNumber": False})

    def test_an_api_without_a_reason_is_named(self):
        for symbol, category in (("systemUptime", "SystemBootTime"), ("_NSURLContentModificationDateKey", "FileTimestamp"),
                                 ("_stat", "FileTimestamp"), ("_statfs", "DiskSpace"), ("activeInputModes", "ActiveKeyboards")):
            self.assertEqual(found(symbols=(symbol,)), [f"{category} is used ({symbol}) without a reason in the manifest"])

    def test_missing_pieces_and_leftovers_are_refused(self):
        self.assertEqual(found(manifest=None), ["no PrivacyInfo.xcprivacy at the top of the app"])
        self.assertEqual(found(info={**INFO, "ITSAppUsesNonExemptEncryption": True}), ["ITSAppUsesNonExemptEncryption is not NO"])
        self.assertEqual(found(words="x LEAF_UI_TEST_ID"), ["test code is in the app: LEAF_UI_"])
        self.assertEqual(found(files=("Assets.car", "Frameworks/X.framework")), ["leftover: Frameworks/X.framework"])


if __name__ == "__main__":
    unittest.main()
