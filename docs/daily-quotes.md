# Quotes of the day: the record and the check

For the readers who find and check the quotes. Nothing here is visible in Leaf yet, and there is no collection yet.

Leaf has 183 numbered slots for English and 183 for Chinese. The date picks the slot ([DailyQuotePick.swift](../LeafReader/Models/DailyQuotePick.swift)), so the order you give the quotes is the order they are shown in.

## Rules still being written

> **Open.** Who may be quoted, what counts as proof, which sources may be used and what a rights note must say are being rewritten. They will go here. Do not fill this gap from older plans. Also open: what to do when a source has no reliable date.

## One quote

There are two JSON files, joined by the quote's permanent ID:

- **The collection**, `{"version": 1, "quotes": [ … ]}`: only what Leaf shows. It will be part of the app.
- **The reviews**, `{"version": 1, "reviews": { "<id>": { … } }}`: what the two readers sign. They stay out of the app.

The script fails when a quote has no review, or a review has no quote. This quote is invented:

```json
{
  "id": "invented-character",
  "language": "en",
  "slot": 1,
  "words": "This line is invented for a test. So is the person who says it.",
  "person": {"name": "Invented Writer", "years": "1901–1980"},
  "speaker": "The Tester",
  "work": "The Invented Novel",
  "kind": "book",
  "place": "Chapter One",
  "date": {"means": "firstPublished", "year": 1950},
  "edition": {"title": "An invented first edition", "link": "https://example.com/invented-character"},
  "meaning": "Said about the test itself.",
  "book": {"title": "The Invented Novel", "author": "Invented Writer"}
}
```

and this is its review:

```json
"invented-character": {
  "person": "invented-writer",
  "source": "f8ef1764f1d36a07b5dd831c7231a86d0ef3c3e7d29e5bb5e260d175c666b842",
  "changes": [["\n", " "]],
  "readers": [
    {"name": "First test reader", "date": "2026-12-18"},
    {"name": "Second test reader", "date": "2026-12-19"}
  ],
  "rights": "Invented for a test; nobody's words."
}
```

Names, titles and notes are in the quote's own language. Leave an optional field out when it does not apply.

| In the collection | What it holds |
| --- | --- |
| `id` | A permanent name in lowercase letters, digits and hyphens. Never change it, and never use it for another quote. |
| `language` | `en`, or `zh-Hans` for Chinese, shown in simplified characters. |
| `slot` | 1 to 183 in that language. A corrected or replaced quote keeps the slot. |
| `words` | The exact words. A poem may keep its line break as `\n`. |
| `person.name` | Who wrote or said it. |
| `person.years` | Optional. The years as shown. Leave them out when they are not reliable, or for a living person if there is nothing to say. |
| `speaker` | The character, when a character says it. Required then, though the script cannot know. |
| `work` | The book, poem, play, speech, interview, letter or article. |
| `kind` | `book`, `essay`, `poem`, `play`, `speech`, `interview`, `letter` or `article`. |
| `place` | Where to find the line: a chapter, act, page, or the minute of a recording. |
| `date.means` | `firstPublished`, `firstPerformed`, `written`, `spoken`, `interviewed` (the day of the interview) or `broadcast` (the day it first went out). |
| `date.year`, `.month`, `.day`, `.about` | A year, negative before Christ; optionally the month and day; `"about": true` when it is only roughly known. |
| `edition.title`, `.link` | The edition, text or recording you checked, and its web page. |
| `meaning` | Optional. One line, when the words around the quote narrow what it means. |
| `book.title`, `.author` | Optional. What to look the book up by, only when the quote comes from a real book. |

| In the review | What it holds |
| --- | --- |
| `person` | A short ID for the person. Use the same one for all of a person's quotes, in both languages: the 14-day rule goes by it. |
| `source` | The SHA-256 of the saved text. |
| `changes` | Optional. Every difference between the saved text and `words`. See below. |
| `readers` | Two different people, each with the day they read the source (`YYYY-MM-DD`). |
| `rights` | Why these words may be used. |

Leaf needs `id`, `language`, `slot`, `words`, `person.name` and `work`, and can show a quote without the other fields. It ignores fields it does not know and keeps a `kind` or `date.means` it does not know. A field that is there but broken empties that quote's slot, and the greeting shows on its days. A missing or unreadable file empties them all. The script is stricter: it wants every field that is not optional here, and refuses names it does not know. A new field or kind is added to the script first.

## The saved text

Save the passage with the paragraph around it, exactly as the source has it, as `<id>.txt` in UTF-8. Start at the beginning of a sentence. **Never put these files in this repository: it is public.** tony decides where they live.

`shasum -a 256 <id>.txt` gives the value for `source`. If the text changes later, the check fails until someone has read it again.

`changes` lists each difference in the order it occurs, once for every time it occurs. Each is one character and the character it becomes:

- traditional to simplified: `["見", "见"]`
- the end of a printed line: `["\n", " "]`, or `["\n", ""]` in Chinese
- a mark of the typesetting, taken out: `["_", ""]`. A letter or Chinese character cannot be taken out.

Nothing can be added. When the words do not match, the script names the first character that differs.

## Running the check

```sh
python3 scripts/check_quotes.py <collection.json> --reviews <reviews.json> --sources <folder of saved texts>
python3 scripts/check_quotes.py <dozen.json> --reviews <its-reviews.json> --sources <folder> --slots 6
```

`--slots` is the number of slots in each language: 6 checks a first dozen of six and six. The script lists every problem and ends with exit code 1, or says how many quotes match. It checks that:

- every quote has its review and every review its quote
- the required fields are there and make sense, with two different readers, their dates and a rights note
- the words are in the saved text, with only the listed changes, and the saved text has not changed
- the sentences are whole: no "…", nothing cut off at either end. A poem may begin and end with its lines
- every ID and every line is used once, and every slot from 1 to the last is filled once
- nobody appears twice within 14 days with Both, English or 中文, over the end of the cycle too. Fifteen days apart is enough: 15 slots in one language. With Both, the same slot in the two languages is one day apart.

Only a person can check who is speaking, what the line means, and whether the source is a good one.

The script's own tests are `python3 -m unittest test_check_quotes`, run in `scripts`.
