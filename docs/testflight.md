# The TestFlight flavour

Leaf has three build configurations. **Debug** and **Release** belong to the Leaf that is signed by the Personal Team in `project.yml`, with the bundle ID `com.weizhao.leafreader`. **TestFlight** is Release with another identity: the same compiler settings and no test code, the bundle ID `com.weizhao.leaf`, the name **New Leaf** under the icon, and manual signing without a team. iOS treats the two as different apps, so both can be on one phone, each with its own library.

The old bundle ID stays with the old team. iOS does not update an app signed by one team with a build from another, and an ID that a second team takes over can be lost to the first.

## Values from outside

The repository has no team, certificate or profile for TestFlight, so a signed build without them stops with an error instead of using the Personal Team. Give them on the command line, or in an `.xcconfig` file outside the repository with `-xcconfig <file>`:

| Setting | Default | What it is |
| --- | --- | --- |
| `LEAF_TESTFLIGHT_TEAM` | none | The team ID |
| `LEAF_TESTFLIGHT_PROFILE` | none | The name of the App Store provisioning profile |
| `LEAF_TESTFLIGHT_BUNDLE_ID` | `com.weizhao.leaf` | The bundle ID |
| `LEAF_TESTFLIGHT_NAME` | `New Leaf` | The name under the icon |

Use only these names. Debug and Release never read them, so they cannot give the old bundle ID to another team. The certificate is the team's **Apple Distribution** one in the login keychain.

## Archive and check

```bash
xcodebuild archive -project LeafReader.xcodeproj -scheme LeafReader -configuration TestFlight \
  -destination 'generic/platform=iOS' -archivePath <folder>/Leaf.xcarchive \
  LEAF_TESTFLIGHT_TEAM=<team ID> LEAF_TESTFLIGHT_PROFILE='<profile name>'
python3 scripts/check_testflight_archive.py <folder>/Leaf.xcarchive --team <team ID>
```

To try an archive without any account, leave out the two values, add `CODE_SIGNING_ALLOWED=NO`, and run the check without `--team`. The check refuses the old bundle ID, a missing privacy manifest, icon or usage text, an API that needs a reason and has none, test code, and leftover frameworks. To use another ID or name on purpose, name it there too with `--bundle-id` or `--name`.

## Privacy manifest

`LeafReader/PrivacyInfo.xcprivacy` is in every configuration. Its reasons follow [Apple's texts](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons) and what the Release binary really refers to.

| API | Reason | Where |
| --- | --- | --- |
| `UserDefaults` | CA92.1, information only this app can read | Settings |
| `ProcessInfo.systemUptime` | 35F9.1, time between events in the app | Reading time, Listen, text selection. This value is never saved or sent |
| File modification date | C617.1, files in the app's own container | Which Discover cover pictures to drop from the cache |

Leaf asks for no disk space, no list of keyboards, and no dates of files the reader picked. It does read the size of such files; sizes alone are not on Apple's list.

**Tracking:** none. **Collected data:** none. Apple means data sent off the device so that the developer, or a partner whose code is in the app, can keep it. Leaf has no server, no analytics and no code of such a partner. What it sends goes to services the reader uses on their own account or asks for a list, a book or a cover, and the developer can see none of it; the README lists it under [What leaves the device](../README.md#what-leaves-the-device). Review this when Leaf gets a server, crash reports or an SDK.

## Encryption

`ITSAppUsesNonExemptEncryption` is NO. Leaf relies on the encryption in iOS: HTTPS, the Keychain, CryptoKit checksums, and a signature check when signing in to ChatGPT. The bundled zip.js and pdf.js also contain standard password code (AES, RC4 and the old ZIP cipher). Leaf never gives them a password, opens PDFs with Apple's PDFKit, and has no encryption of its own making. For standard algorithms that are not from the system, [Apple asks for a document](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/) only when an app is distributed on the App Store in France. Leaf is on no App Store; look at this again before that changes.
