# Quotes of the day: the rules, the record and the check

For the readers who find and check the quotes. Leaf shows one a day at the top of the Library. A quote has to fit there uncut: with who it is from, at most five lines in the smallest style on a 375-point screen. `DailyQuoteFitTests` measures every quote.

Leaf has 183 numbered slots for English and 183 for Chinese. The date picks the slot ([DailyQuotePick.swift](../LeafReader/Models/DailyQuotePick.swift)), so the order you give the quotes is the order they are shown in.

## What may go in

**People.** Anyone widely known, from any time, living or dead. The line was first said or written in English or Chinese by that person, and is never a translation. Nobody now in office, and no campaign lines.

**Modern lines.** Modern means first published or said in public in 1950 or later. At most two modern lines from one person, and one from any one modern work. A full English collection has at least 12 lines from people living when they were checked, and the script fails below that. For Chinese, 12 is the aim: the script prints the real number, says when it is lower, and does not fail. The aim is about 61 modern lines in each language; the script prints the number and does not fail on it.

**Proof.** Both readers open the same source and find the exact words there.

| Source | Counts | Does not count |
| --- | --- | --- |
| A text | The page in a named edition, a readable scan, or the publisher's own excerpt | Quote sites, posters, social posts, AI answers, search results |
| A speech | The original recording with the time, or the text published by the host, the speaker's office, a parliament or an established archive | Automatic captions, edited clips |
| An interview | The outlet's own recording, page or scan, where it is clear who is speaking | Another work quoting it, a headline |

A recording alone is enough when both readers write the words down separately and agree. When sources differ, the recording decides what was said. If it stays unclear, or only one reader can open the source, leave the line out for now.

**Rights.** This repository is public, so a quote in it is published. Each review gives one reason why these words may be published, shown and shared with Leaf's credit:

| `reason` | When |
| --- | --- |
| `outOfCopyright` | This text and edition are out of copyright. The note says why. |
| `freeTerms` | A licence or an official text whose conditions Leaf can meet. |
| `permission` | Given in writing, for all of these uses. The letter stays outside. |
| `quotation` | A short quotation that passes the test below, for both readers. |

For `quotation`, each reader names the exception, writes how using the line could affect the market for the work, and marks all five points. If you doubt one, hold the line.

| Point | It is true when |
| --- | --- |
| `short` | It is one passage of at most two sentences from a much longer public work. |
| `notTheHeart` | It is not what the work is known or sold for: no punchline, refrain or turn of the plot. |
| `credited` | The person and the source are named wherever the line appears, also when shared. |
| `termsAllow` | Someone has read the source's own terms, and they do not rule this out. |
| `noEndorsement` | Nothing suggests that the person supports Leaf. |

Never include a whole work, however short, song lyrics, more than one sentence of a short poem still under copyright, advertising slogans, private letters, leaks or unpublished remarks. These are working rules, not legal advice. Go through them again before Leaf is offered to anyone else.

## What goes where

| Place | What it holds |
| --- | --- |
| The collection, in the app: [quotes.json](../LeafReader/Resources/DailyQuotes/quotes.json) | `{"version": 1, "quotes": [ … ]}`: only what Leaf shows |
| The reviews, in the repository but not in the app: [reviews.json](daily-quotes/reviews.json) | `{"version": 1, "reviews": { "<id>": { … } }}`: what the readers sign, by the quote's permanent ID |
| The stamp, beside the reviews: [stamp.json](daily-quotes/stamp.json) | The day of the last full check, and one SHA-256 over the two files above. Only the script writes it |
| The outside folder | `<id>.txt` for each quote, `readers.json`, permission letters, scans and recordings, and every line that is held or turned down |

**Never put anything from the outside folder in this repository or its history.** Keep the folder away from any checkout, with a backup that has been tried. The two readers' names are only there:

```json
{"version": 1, "readers": {"invented-character": {"first": "Ann Invented", "second": "Bo Invented"}}}
```

## The record

This quote and its review are invented:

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

```json
"invented-character": {
  "state": "approved",
  "person": "invented-writer",
  "living": false,
  "modern": true,
  "firstSaidIn": "en",
  "source": "f8ef1764f1d36a07b5dd831c7231a86d0ef3c3e7d29e5bb5e260d175c666b842",
  "changes": [["\n", " "]],
  "rights": {"reason": "permission", "note": "Invented for a test; nobody's words.", "conditions": [{"text": "Name the writer.", "met": true}]},
  "approvals": [
    {"reader": "first", "date": "2026-12-18"},
    {"reader": "second", "date": "2026-12-19"}
  ]
}
```

More of both are in [the test fixtures](../LeafReaderTests/Fixtures/DailyQuotes), with a speech, an interview and a line that rests on `quotation`. Names, titles and notes are in the quote's own language.

| In the collection | What it holds |
| --- | --- |
| `id` | A permanent name in lowercase letters, digits and hyphens. Never change it, and never use it for another quote. |
| `language` | `en`, or `zh-Hans` for Chinese, shown in simplified characters. |
| `slot` | 1 to 183 in that language. A corrected or replaced quote keeps the slot. |
| `words` | The exact words, in whole sentences. A poem may keep its line break as `\n`. |
| `person.name` | Who wrote or said it. |
| `person.years` | Optional. The years as shown, when they are reliable. Never for a living person. |
| `speaker` | The character, when a character says it. Needed then, though the script cannot know. |
| `work` | The book, poem or play, or the title or occasion of a speech or interview. |
| `kind` | `book`, `essay`, `poem`, `play`, `speech`, `interview`, `letter` or `article`. |
| `venue` | The event of a speech or the outlet of an interview. Needed for those two, optional for the rest. |
| `place` | Where in the work: a chapter, act or poem. Optional for a speech or interview; for an interview, name the interviewer. |
| `date.means` | `firstPublished`; `published`, when it is not a first edition or a prepared text may not have been spoken; `firstPerformed`; `written`; `spoken`; `interviewed`, the day of the interview; or `broadcast`. |
| `date.year`, `.month`, `.day`, `.about` | A year, negative before Christ; optionally the month and day; `"about": true` when it is only roughly known. |
| `edition.title` | The edition, text or recording you checked. |
| `edition.link`, `.page`, `.time` | At least one: its web page, the page number, or the time in the recording, such as `1:05`. |
| `meaning` | Optional. One line, when the words around the quote narrow what it means. |
| `book.title`, `.author` | Optional. What to look the book up by, only when the quote comes from a real book. Never for a speech or interview. |
| `book.findInDiscover` | Off when missing. `true` only for a book that is out of copyright or free to pass on. |

| In the review | What it holds |
| --- | --- |
| `state` | `reading`, `held`, `turnedDown` or `approved`. Only approved quotes pass, and only they belong in this repository. |
| `person` | A short ID for the person. Use the same one for all of a person's quotes, in both languages: the rules about one person go by it. |
| `living` | Whether the person was living when the line was checked. |
| `modern` | Whether it was first public in 1950 or later. The date shown cannot always tell, but the two must agree. |
| `firstSaidIn` | `en` or `zh`: the language of the original words. |
| `source` | The SHA-256 of the saved text. |
| `changes` | Optional. Every difference between the saved text and `words`. See below. |
| `rights.reason`, `.note`, `.conditions` | See above. Each condition says whether Leaf's credit and Share meet it; if one does not, the quote fails. `[]` when there are none. |
| `approvals` | `first` and `second`, each with the day (`YYYY-MM-DD`) and, for `quotation`, that reader's answers. |

Leaf needs `id`, `language`, `slot`, `words`, `person.name` and `work`, and can show a quote without the other fields. It ignores fields it does not know and keeps a `kind` or `date.means` it does not know. A field that is there but broken empties that quote's slot, and the greeting shows on its days. A missing or unreadable file empties them all. The script is stricter: it wants every field that is not optional here, and refuses names it does not know. A new field or kind is added to the script first.

## The saved text

Save the quote with at most one sentence on each side, exactly as the source has it, as `<id>.txt` in UTF-8. `shasum -a 256 <id>.txt` gives the value for `source`. If the text changes later, the check fails until someone has read it again.

`changes` lists each difference in the order it occurs, once for every time it occurs. Each is one character and the character it becomes:

- traditional to simplified: `["見", "见"]`
- the end of a printed line: `["\n", " "]`, or `["\n", ""]` in Chinese
- a mark of the typesetting, taken out: `["_", ""]`. A letter or Chinese character cannot be taken out.

Nothing can be added. When the words do not match, the script names the first character that differs, and prints nothing else of the saved text.

## Running the check

**The full check** compares every quote with its saved text. Run it whenever the collection or the reviews change, before they go public. Only a pass writes the stamp.

```sh
python3 scripts/check_quotes.py LeafReader/Resources/DailyQuotes/quotes.json --reviews docs/daily-quotes/reviews.json --stamp docs/daily-quotes/stamp.json --sources <outside folder>
```

**The public check** is for a copy without the outside folder. It keeps all the other rules and compares the files with the stamp, so one changed letter in a quote, a credit or a review fails. It always prints "Source text not checked": it cannot approve anything new.

```sh
python3 scripts/check_quotes.py LeafReader/Resources/DailyQuotes/quotes.json --reviews docs/daily-quotes/reviews.json --stamp docs/daily-quotes/stamp.json
```

`--slots 6` checks a first dozen of six and six; the numbers for living people count only for a full collection. The script lists every problem and ends with exit code 1. Besides the rules above, it checks that:

- every quote has its review, and every review its quote
- the sentences are whole: no "…", nothing cut off at either end. A poem may begin and end with its lines
- every ID and every line is used once, and every slot from 1 to the last is filled once
- nobody appears twice within 14 days with Both, English or 中文, over the end of the cycle too. Fifteen days apart is enough: 15 slots in one language. With Both, the same slot in the two languages is one day apart
- in the full check, the two readers are different people, and the outside folder is not in this repository.

The stamp catches mistakes. It cannot stop someone who edits it on purpose. And only a person can check who is speaking, what the line means, and whether the source and the rights reason are good ones.

The script's own tests are `python3 -m unittest test_check_quotes`, run in `scripts`. They also run the public check on the collection.
