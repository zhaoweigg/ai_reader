# Feature guide catalog format

Production resources live in `LeafReader/Resources/FeatureGuide/`. Only `manifest.json` and its listed area files belong in that folder. The examples under `LeafReaderTests/Fixtures/FeatureGuide/` are test resources. A2 registers the production folder as a folder resource in XcodeGen.

## Manifest and area files

`manifest.json` has `schemaVersion` (integer 1), `overviewArea` (an area ID), `groups` (ordered objects with `id`, `name` and an ordered array of area IDs called `areas`), and `areas` (objects with `id`, `name` and `file`). Each area appears exactly once, either as Overview or in a group. Order the catalog by Overview, then group and area order, then the order of entries within each area file. Names are English display strings. The manifest authorizes only plain lowercase ASCII area filenames ending in `.json`.

Each area file has `area` (the manifest area ID) and `entries` (an ordered array). Each entry uses these fields.

| Field | Value |
|---|---|
| `id`, `area` | Permanent entry ID and current area ID. Use lowercase ASCII IDs starting with a letter, with alphanumeric segments separated by dots or hyphens. The area matches the enclosing file. |
| `copy` | A locale-keyed object. Supply exactly `en` in this release. Its `title` is a string and `summary` is an array of one or two sentences. Its `where`, `default`, `limits`, `kept` and `since` are ordered, nonempty arrays of objects with `label` and `value` strings. |
| `copy.en.sent` | Optional, nonempty when present. Labeled lines, shown between Limits and Kept, for everything the feature sends off the device: what goes, who receives it and when. This includes AI providers, book sites, Apple, files the reader shares, and copies in the reader’s own iCloud Drive. Leave it out when nothing is sent. Use `kept` only for what stays, where, and how to delete it. |
| `copy.en.moreDetail` | Optional array of blocks. A paragraph is `{"kind":"paragraph","text":"…"}`. A stack is `{"kind":"stack","heading":"…","values":[{"label":"…","value":"…"}]}`. Review all collection, transfer, storage, retention and deletion wording for visibility in the primary text. |
| `controls` | Array of exact English screen and control labels relevant to this entry. It may be empty for an explanatory topic. |
| `searchWords` | Two nonempty string arrays under `en` and `zh-Hans`. Chinese keywords supplement the English body. |
| `firstVersion` | Required. Use a verified three-component numeric release string or `null`. Describe unknown or later verified milestones in `copy.en.since`. |
| `canonicalFeatureID` | Optional ID of the entry representing the same feature in New in Leaf. It must refer directly to a different entry that has a known version and has no canonical reference. A secondary entry may use `null` or repeat that version. |
| `destination` | Optional route token listed below. |
| `related` | Ordered array of distinct entry IDs. An empty array is valid. |

Text fields contain plain text. Optional fields can be omitted. New in Leaf selects up to three canonical entries with known versions, descending by numeric version and then by catalog order.

## Destinations and help

| Token | Presentation | Canonical help ID |
|---|---|---|
| `iCloud` | Push | `sync.icloud` |
| `places` | Push | `places.setup` |
| `history` | Push | `history.recording` |
| `floatingButton` | Push | |
| `ai` | Push | `ai.settings` |
| `nyt` | Push | |
| `websiteLog` | Push | |
| `visitsKeptApart` | Push | |
| `goals` | Sheet | |

## Authoring records

Keep `inventory.json` and `controls.json` in this directory. Both are required once the production catalog exists.

- Inventory has `areas` (the catalog’s ordered area IDs), `entries` (an object keyed by active permanent ID, with a unique nonempty source crosswalk label as each value), and `retiredIDs` (an array of reserved IDs). Use a qualified source heading for the import and an explicit description for later additions. The first import requires 140 IDs and 15 areas. Move a removed ID from `entries` to `retiredIDs`.
- Controls has `controls` (an array). Each mapping has `entryID`, `source` (a repo-relative Swift file), `page` (the Swift type that owns the control), `label` (the exact English label or an interpolation template), `accessibilityID` (the identifier used for the real-page assertion), and `destination` (a route token or null). Optional `localizationKey` supplies the key from the app’s English `Localizable.strings`. Optional `substitutions` maps template names such as `year` to their controlled test values. Use `{year}` in a label/key for a Swift interpolation and, for a localized format such as `%@` or `%d`, map its placeholders in insertion order. Record the resolved label in that entry’s `controls` and structured Where path. Real-page accessibility assertions are owned by the integration tests.
