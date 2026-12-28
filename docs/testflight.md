# TestFlight

Leaf has one identity: the bundle ID `com.weizhao.leafreader`, the name **Leaf** and the team `TXCLU6TPCW`. TestFlight gets the **Release** build under that identity, so it updates the Leaf already on the phone instead of adding a second app. There is no separate build configuration. The archive is signed for development, like any Release build; the export signs it again with the team's Apple Distribution certificate.

## Before each upload

- **Build number.** It must be higher than the one installed on the phone and than any uploaded before. Set it in `project.yml`, run `xcodegen generate`, and commit both `project.yml` and `LeafReader/Info.plist`. The export options stop Xcode from choosing a number of its own.
- **Leaf's data.** Installing from TestFlight replaces the Leaf that Xcode installed. The bundle ID and team are the same, so iOS should treat it as an update, but copy Leaf's data off the phone first. Some of it, such as reading statistics, exists only inside the installed app. Never delete Leaf to try an installation again: that deletes its data.

## Archive and check

```bash
xcodebuild archive -project LeafReader.xcodeproj -scheme LeafReader -configuration Release \
  -destination 'generic/platform=iOS' -archivePath <folder>/Leaf.xcarchive
python3 scripts/check_testflight_archive.py <folder>/Leaf.xcarchive --team TXCLU6TPCW
```

The check refuses another bundle ID, name or team, a missing privacy manifest, icon or usage text, an API that needs a reason and has none, test code, and leftover frameworks. To try an archive without any account, add `CODE_SIGNING_ALLOWED=NO` and run the check without `--team`; it then says that the archive is not signed.

## Export and upload

Both steps use the Apple account signed in to Xcode on the Mac (Settings → Accounts). They need no API key, and no key belongs in this repository. `-allowProvisioningUpdates` lets Xcode contact Apple and create the distribution certificate and profile if they are missing.

```bash
# Makes the signed .ipa in <folder>/export. Nothing is uploaded.
xcodebuild -exportArchive -archivePath <folder>/Leaf.xcarchive -exportPath <folder>/export \
  -exportOptionsPlist scripts/testflight-export-options.plist -allowProvisioningUpdates

# Signs the same archive again and sends it to App Store Connect.
xcodebuild -exportArchive -archivePath <folder>/Leaf.xcarchive -exportPath <folder>/upload \
  -exportOptionsPlist scripts/testflight-upload-options.plist -allowProvisioningUpdates
```

The two option files differ only in `destination`. Both set `testFlightInternalTestingOnly`: such a build can never go to outside testers or the App Store. Look at the exported app before the upload: its identifier, team and build number must be the ones above.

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
