import unittest

from check_testflight_archive import USAGE_TEXTS, problems

INFO = {"CFBundleIdentifier": "com.weizhao.leaf", "CFBundleDisplayName": "New Leaf", "CFBundleIcons": {},
        "ITSAppUsesNonExemptEncryption": False, **{key: "why" for key in USAGE_TEXTS}}
MANIFEST = {"NSPrivacyAccessedAPITypes": [{"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
                                           "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]}]}


def found(info=INFO, manifest=MANIFEST, symbols=("_OBJC_CLASS_$_NSUserDefaults",), words="", files=("Assets.car",)):
    return problems(info, manifest, symbols, words, files, "com.weizhao.leaf", "New Leaf")


class CheckTestFlightArchiveTests(unittest.TestCase):
    def test_a_good_app_passes(self):
        self.assertEqual(found(), [])

    def test_the_other_teams_bundle_id_is_refused(self):
        self.assertEqual(found(info={**INFO, "CFBundleIdentifier": "com.weizhao.leafreader"}),
                         ["bundle ID is com.weizhao.leafreader, expected com.weizhao.leaf"])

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
