"""Host tests run the quote check on invented people, invented lines and invented texts."""

import copy
from datetime import date
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import check_quotes

SCRIPT = Path(check_quotes.__file__).resolve()
# The app's tests read the same collection.
FIXTURE = SCRIPT.parent.parent / "LeafReaderTests/Fixtures/DailyQuotes/invented.json"
REVIEWS = FIXTURE.with_name("invented-reviews.json")
COLLECTION = SCRIPT.parent.parent / "LeafReader/Resources/DailyQuotes/quotes.json"
RECORDS = SCRIPT.parent.parent / "docs/daily-quotes"

TEXTS = {
    "invented-character": "Chapter One\n\nThe hall was quiet. Then the tester stood up.\n\n"
                          "“This line is invented for a test. So is the\nperson who says it.” Nobody answered.\n",
    "invented-speech": "Good evening. Nobody ever gave the speech this invented line comes from. Thank you.\n",
    "invented-letter": "Dear reader,\n\nI never wrote this invented letter. You never read it.\n",
    "invented-essay": "本文沒有作者。這句話是爲測試編的，沒有人說過。下一句也是。\n",
    "invented-interview": "问：这是真的吗？\n答：这次采访是编的，这句话也是。\n",
    "invented-poem": "編出一行詩，\n測試它的字。\n",
}
# Parts of the saved texts that are in no quote, and the readers. Nothing may print them.
READERS = {"first": "Ann Invented", "second": "Bo Invented"}
PRIVATE = ["Chapter One\n", "hall was quiet", "Nobody answered", "Good evening", "Thank you", "Dear reader", "本文", "下一句",
           "真的吗", "Ann", "Bo Inv"]


class QuoteCheckTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.sources = self.root / "texts"
        self.sources.mkdir()
        for name, text in TEXTS.items():
            (self.sources / f"{name}.txt").write_text(text, encoding="utf-8")
        self.stamp = self.root / "stamp.json"
        self.name_readers({name: dict(READERS) for name in TEXTS})
        self.load(json.loads(FIXTURE.read_text(encoding="utf-8")), json.loads(REVIEWS.read_text(encoding="utf-8")))

    def load(self, collection, reviews):
        self.collection, self.reviews = collection, reviews
        self.quotes = {quote["id"]: quote for quote in collection["quotes"]}
        self.review = reviews["reviews"]

    def name_readers(self, readers):
        (self.sources / "readers.json").write_text(json.dumps({"version": 1, "readers": readers}), encoding="utf-8")

    def run_check(self, *failures, slots=3, sources=None, public=False):
        files = []
        for name, value in (("quotes.json", self.collection), ("reviews.json", self.reviews)):
            files.append(self.root / name)
            files[-1].write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
        before = self.stamp.read_bytes() if self.stamp.exists() else None
        result = subprocess.run([sys.executable, "-B", str(SCRIPT), str(files[0]), "--reviews", str(files[1]), "--stamp", str(self.stamp),
                                 "--slots", str(slots), *([] if public else ["--sources", str(sources or self.sources)])],
                                text=True, capture_output=True)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 1 if failures else 0, output)
        for failure in failures:
            self.assertIn(failure, result.stderr)
        for text in PRIVATE:
            self.assertNotIn(text, output)
        self.assertNotIn("Traceback", output)
        self.assertEqual("Source text not checked" in output, public)
        if failures or public:
            self.assertEqual(self.stamp.read_bytes() if self.stamp.exists() else None, before, "only a full pass writes the stamp")
        return output

    def save(self, name, text):
        """Change a saved text and its SHA-256 together, as a reader would."""
        (self.sources / f"{name}.txt").write_text(text, encoding="utf-8")
        self.review[name]["source"] = hashlib.sha256(text.encode()).hexdigest()

    def broken(self, failure, change, name="invented-speech"):
        """One change to a quote and its review, the failure it must cause, and both put back."""
        before = copy.deepcopy((self.collection, self.reviews))
        change(self.quotes[name], self.review[name])
        with self.subTest(failure):
            self.run_check(f"{name}{failure}")
        self.load(*before)

    def test_accepts_the_shared_fixture(self):
        output = self.run_check()
        self.assertIn("6 match their saved texts", output)
        self.assertIn("en: 2 of 3 modern, 1 by living people", output)
        self.assertIn("zh-Hans: 1 of 3 modern, 1 by living people", output)

    # The words

    def test_one_changed_letter_fails_in_every_quote(self):
        for name, quote in self.quotes.items():
            words = quote["words"]
            for index, letter in enumerate(words):
                if letter.isalpha():
                    other = "字" if letter != "字" and ord(letter) > 0x3000 else "x" if letter != "x" else "y"
                    quote["words"] = words[:index] + other + words[index + 1:]
                    with self.subTest(name=name, index=index):
                        with self.assertRaises(ValueError):
                            check_quotes.compare(quote, self.review[name], self.sources, name)
            quote["words"] = words
        self.broken(".words: not in the saved text: character 4 is 'x' but the saved text has 'o'",
                    lambda quote, review: quote.update(words=quote["words"].replace("Nobody", "Nobxdy")))

    def test_differences_of_case_space_and_punctuation_fail(self):
        for old, new in (("invented", "Invented"), (" line", "line"), ("from.", "from!"), ("speech this", "speech, this")):
            self.broken(".words: not in the saved text", lambda quote, review: quote.update(words=quote["words"].replace(old, new)))

    def test_only_the_listed_changes_are_allowed_one_by_one(self):
        essay = "invented-essay"
        changes = self.review[essay]["changes"]
        self.broken(".words: not in the saved text: character 1 is '这' but the saved text has '這'",
                    lambda quote, review: review.pop("changes"), essay)
        self.broken(".words: not in the saved text", lambda quote, review: review.update(changes=changes[:-1]), essay)
        self.broken(".words: not in the saved text", lambda quote, review: review.update(changes=changes[::-1]), essay)
        self.broken(".words: not in the saved text: the listed change '人' to '入' is not needed", lambda quote, review: review.update(changes=[*changes, ["人", "入"]]), essay)

    def test_a_change_is_one_character_and_never_drops_a_letter(self):
        for change in (["as", "is"], ["a", "bc"], ["a", "a"], ["", "a"], ["a"], "ab", ["a", 1]):
            self.broken(".review.changes[0]: expected one character and the one it becomes",
                        lambda quote, review: review.update(changes=[change]))
        self.broken(".review.changes[0]: 'a' is a letter", lambda quote, review: review.update(changes=[["a", ""]]))

    def test_typesetting_marks_can_be_listed(self):
        self.save("invented-speech", "Nobody _ever_ gave the speech--this invented line comes from.[1]\n")
        self.quotes["invented-speech"]["words"] = "Nobody ever gave the speech—this invented line comes from."
        self.review["invented-speech"]["changes"] = [["_", ""], ["_", ""], ["-", "—"], ["-", ""]]
        self.run_check()

    def test_a_cut_sentence_fails(self):
        self.broken(".words: is cut short with dots", lambda quote, review: quote.update(words="Nobody ever gave the speech…"))
        self.broken(".words: is cut short with dots", lambda quote, review: quote.update(words="Nobody ever . . . gave it."))
        self.broken(".words: does not end like a whole sentence", lambda quote, review: quote.update(words="Nobody ever gave the speech"))
        self.broken(".words: does not begin like a whole sentence", lambda quote, review: quote.update(words=quote["words"][7:]))
        self.broken(".words: begins inside a sentence", lambda quote, review: (
            quote.update(words="没有人说过。"), review.update(changes=[["沒", "没"], ["說", "说"], ["過", "过"]])), "invented-essay")

    def test_a_sentence_that_goes_on_in_the_saved_text_fails(self):
        words = self.quotes["invented-speech"]["words"]
        for text in (words + "..", words[:-1] + ".com is not a place.", words + "…"):
            self.save("invented-speech", text)
            self.run_check("invented-speech.words: ends before its sentence does")
        self.save("invented-speech", "As they say, " + words)
        self.run_check("invented-speech.words: begins inside a sentence")

    def test_a_poem_may_take_whole_lines(self):
        poem = self.quotes["invented-poem"]
        poem.update(words="编出一行诗，")
        self.review["invented-poem"]["changes"] = [["編", "编"], ["詩", "诗"]]
        self.run_check()
        poem.update(words="一行诗，")
        self.review["invented-poem"]["changes"] = [["詩", "诗"]]
        self.run_check("invented-poem.words: begins inside a sentence")

    def test_words_have_their_language_and_no_hidden_characters(self):
        self.broken(".words: is not in zh-Hans", lambda quote, review: quote.update(language="zh-Hans"))
        self.broken(".words: is not in en", lambda quote, review: quote.update(language="en"), "invented-essay")
        for words in (" Nobody spoke.", "Nobody  spoke.", "Nobody\u00a0spoke.", "Nobody\u200b spoke."):
            self.broken(".words: has spaces or hidden characters", lambda quote, review: quote.update(words=words))

    # The saved texts

    def test_a_changed_or_missing_saved_text_fails(self):
        file = self.sources / "invented-letter.txt"
        file.write_text(TEXTS["invented-letter"] + "One more line.\n", encoding="utf-8")
        self.run_check("invented-letter.review.source: invented-letter.txt has changed")
        file.write_bytes(b"\xff\xfe")
        self.run_check("invented-letter.review.source: invented-letter.txt is not in the folder of saved texts, or not UTF-8")
        file.unlink()
        self.run_check("invented-letter.review.source: invented-letter.txt is not in the folder")

    def test_a_missing_folder_fails_and_is_not_the_public_check(self):
        self.run_check()
        self.run_check("no such folder of saved texts", sources=self.root / "nowhere")

    def test_the_folder_must_be_outside_the_repository(self):
        self.run_check("must be outside this public repository", sources=SCRIPT.parent)

    def test_the_outside_folder_names_two_different_readers(self):
        good = {name: dict(READERS) for name in TEXTS}
        for names, failure in (({"first": "Ann Invented", "second": " ann INVENTED "}, "the second reader must be someone else"),
                               ({"first": "Ann Invented"}, "expected first and second"), ("Ann Invented", "expected first and second"),
                               ({"first": "Ann Invented", "second": " "}, "expected nonempty text")):
            self.name_readers({**good, "invented-speech": names})
            self.run_check("invented-speech.readers", failure)
        del good["invented-speech"]
        self.name_readers(good)
        self.run_check("invented-speech.readers: readers.json does not say who read it")
        (self.sources / "readers.json").unlink()
        self.run_check("readers.json")

    # The stamp and the public check

    def test_a_full_pass_writes_the_stamp_the_public_check_needs(self):
        self.run_check("stamp.json: there is no stamp", public=True)
        self.run_check()
        stamp = json.loads(self.stamp.read_text(encoding="utf-8"))
        self.assertEqual(stamp["checked"], date.today().isoformat())
        self.assertEqual(set(stamp), {"version", "checked", "sha256"})
        self.assertIn(f"6 are unchanged since the full check of {stamp['checked']}", self.run_check(public=True))

    def test_without_the_folder_one_changed_letter_fails(self):
        self.run_check()
        stamped = copy.deepcopy((self.collection, self.reviews))
        changes = (
            lambda: self.quotes["invented-speech"].update(words="Nobody ever gave the speech this invented lime comes from."),
            lambda: self.quotes["invented-speech"].update(work="Speech to an empty roof"),
            lambda: self.quotes["invented-speech"].update(venue="The opening of an invented librarx"),
            lambda: self.quotes["invented-poem"]["person"].update(name="虚构诗入"),
            lambda: self.review["invented-speech"]["rights"].update(note="Invented for a test; nobody's wordz."),
            lambda: self.review["invented-speech"]["approvals"][1].update(date="2026-12-18"),
        )
        for index, change in enumerate(changes):
            change()
            with self.subTest(index):
                self.run_check("stamp.json: the quotes or their reviews have changed since the full check", public=True)
            self.load(*copy.deepcopy(stamped))
        self.run_check(public=True)

    def test_the_public_check_keeps_the_other_rules(self):
        self.run_check()
        self.run_check("en: 1 of 4 slots have no usable quote", slots=4, public=True)
        self.review["invented-speech"]["state"] = "held"
        self.run_check("invented-speech.review.state: only approved quotes go in", "stamp.json", public=True)

    def test_a_broken_stamp_fails(self):
        for text, failure in (("{}", "missing fields"), ('{"version": 1, "checked": "today", "sha256": ""}', "stamp.json.checked"),
                              (json.dumps({"version": 1, "checked": "2026-12-18", "sha256": "0" * 64}), "have changed since")):
            self.stamp.write_text(text, encoding="utf-8")
            self.run_check(failure, public=True)

    # The record

    def test_every_required_field_is_required(self):
        required = ("id", "language", "slot", "words", "person", "work", "kind", "date", "edition")
        for name in required[1:]:
            self.broken(f": missing fields: {name}", lambda quote, review: quote.pop(name))
        for part, names in {"person": ("name",), "date": ("means", "year"), "edition": ("title",)}.items():
            for name in names:
                self.broken(f".{part}: missing fields: {name}", lambda quote, review: quote[part].pop(name))
        for name in ("state", "person", "living", "modern", "firstSaidIn", "source", "rights", "approvals"):
            self.broken(f".review: missing fields: {name}", lambda quote, review: review.pop(name))
        for name in ("title", "author"):
            self.broken(f".book: missing fields: {name}", lambda quote, review: quote["book"].pop(name), "invented-character")
        del self.quotes["invented-speech"]["id"]
        self.run_check("quotes[1]: missing fields: id")

    def test_the_collection_and_the_reviews_hold_the_same_ids(self):
        review = self.review.pop("invented-speech")
        self.run_check("invented-speech: has no review")
        self.review["invented-speach"] = review
        self.run_check("invented-speech: has no review", "invented-speach: has a review but is not in the collection")
        del self.review["invented-speach"]
        self.collection["quotes"].remove(self.quotes["invented-speech"])
        self.review["invented-speech"] = review
        self.run_check("invented-speech: has a review but is not in the collection")

    def test_what_the_readers_sign_stays_out_of_the_collection(self):
        for name in ("source", "changes", "approvals", "rights"):
            self.broken(f": unknown fields: {name}", lambda quote, review: quote.update({name: "Not for the app"}))
        self.broken(".person: unknown fields: id", lambda quote, review: quote["person"].update(id="invented-speaker"))

    def test_blank_unknown_and_wrong_values_fail(self):
        for name in ("work", "venue", "place", "speaker", "meaning"):
            self.broken(f".{name}: expected nonempty text", lambda quote, review: quote.update({name: " "}))
        self.broken(": unknown fields: speeker", lambda quote, review: quote.update(speeker="A typing mistake"))
        self.broken(".kind: expected one of", lambda quote, review: quote.update(kind="slogan"))
        self.broken(".language: expected one of en, zh-Hans", lambda quote, review: quote.update(language="fr"))
        self.broken(".slot: expected a whole number", lambda quote, review: quote.update(slot="2"))
        self.broken(".person.years: expected nonempty text", lambda quote, review: quote["person"].update(years=""))
        for link in ("nowhere", "file:///tmp/text", "https://", "https://example.com/a b"):
            self.broken(".edition.link: expected the address of a web page", lambda quote, review: quote["edition"].update(link=link))

    def test_dates_must_exist_and_say_what_they_mean(self):
        self.broken(".date.means: expected one of", lambda quote, review: quote["date"].update(means="sometime"))
        self.broken(".date.year: there is no year 0", lambda quote, review: quote["date"].update(year=0))
        self.broken(".date: day is out of range", lambda quote, review: quote["date"].update(month=2, day=30))
        self.broken(".date.about: expected true or false", lambda quote, review: quote["date"].update(about="yes"))
        self.broken(".date.day: a day needs its month", lambda quote, review: quote["date"].pop("month"))
        self.quotes["invented-essay"]["date"] = {"means": "written", "year": -400, "about": True}
        self.run_check()

    def test_a_source_can_be_found_again(self):
        self.broken(".edition: needs a link, a page or a time", lambda quote, review: quote["edition"].pop("page"), "invented-letter")
        self.broken(".edition.page: expected nonempty text", lambda quote, review: quote["edition"].update(page=""), "invented-letter")
        for time in ("65", "1:5", "1:75", "one minute"):
            self.broken(".edition.time: invalid value", lambda quote, review: quote["edition"].update(time=time))
        self.broken(".venue: a speech needs its event, an interview its outlet", lambda quote, review: quote.pop("venue"))
        self.broken(".venue: a speech needs its event, an interview its outlet", lambda quote, review: quote.pop("venue"), "invented-interview")
        self.broken(".place: say where in the work it is", lambda quote, review: quote.pop("place"), "invented-poem")

    def test_find_in_discover_is_only_for_a_book_that_is_free_to_pass_on(self):
        allow = lambda quote, review: quote["book"].update(findInDiscover=True)
        self.broken(".book.findInDiscover: only for a book that is free to pass on", allow, "invented-character")
        self.review["invented-essay"]["rights"]["reason"] = "permission"
        self.run_check("invented-essay.book.findInDiscover: only for a book")
        self.review["invented-essay"]["rights"]["reason"] = "freeTerms"
        self.run_check()
        self.broken(".book.findInDiscover: expected true or false", lambda quote, review: quote["book"].update(findInDiscover="yes"), "invented-essay")
        for name in ("invented-speech", "invented-interview"):
            self.broken(".book: not for a", lambda quote, review: quote.update(book={"title": "A book", "author": "Someone"}), name)

    # The review

    def test_a_living_person_has_no_years(self):
        self.broken(".person.years: a living person has none", lambda quote, review: quote["person"].update(years="born 1990"))
        self.broken(".review.living: expected true or false", lambda quote, review: review.update(living="yes"))

    def test_only_the_language_it_was_first_said_in(self):
        self.broken(".review.firstSaidIn: expected 'en'", lambda quote, review: review.update(firstSaidIn="fr"))
        self.broken(".review.firstSaidIn: expected 'zh'", lambda quote, review: review.update(firstSaidIn="en"), "invented-essay")

    def test_only_approved_quotes(self):
        for state in ("reading", "held", "turnedDown"):
            self.broken(".review.state: only approved quotes go in", lambda quote, review: review.update(state=state))
        self.broken(".review.state: expected one of", lambda quote, review: review.update(state="fine"))

    def test_modern_agrees_with_the_date(self):
        def said(means, year, modern):
            return lambda quote, review: (quote.update(date={"means": means, "year": year}), review.update(modern=modern))
        for means, year, modern in (("firstPublished", 1949, True), ("firstPublished", 1950, False), ("spoken", 1950, False),
                                    ("written", 1950, False), ("interviewed", 1950, False), ("published", 1949, True)):
            self.broken(".review.modern: the date says", said(means, year, modern))
        # These dates do not say when the line was first public, so the readers do.
        for means, year in (("written", 1949), ("published", 1950)):
            for modern in (True, False):
                said(means, year, modern)(self.quotes["invented-speech"], self.review["invented-speech"])
                self.run_check()

    def test_two_approvals_with_dates_and_no_names(self):
        self.broken(".review.approvals: expected two approvals", lambda quote, review: review["approvals"].pop())
        self.broken(".review.approvals[1].reader: expected 'second'", lambda quote, review: review["approvals"][1].update(reader="first"))
        self.broken(".review.approvals[0].reader: expected 'first'; names stay outside",
                    lambda quote, review: review["approvals"][0].update(reader="Someone"))
        self.broken(".review.approvals[1].date: expected a real day", lambda quote, review: review["approvals"][1].update(date="2026-02-30"))
        self.broken(".review.approvals[0]: missing fields: date", lambda quote, review: review["approvals"][0].pop("date"))

    def test_rights_need_a_reason_a_note_and_conditions_that_are_met(self):
        for name in ("reason", "note", "conditions"):
            self.broken(f".review.rights: missing fields: {name}", lambda quote, review: review["rights"].pop(name))
        self.broken(".review.rights.reason: expected one of", lambda quote, review: review["rights"].update(reason="nobodyMinds"))
        self.broken(".review.rights.note: expected nonempty text", lambda quote, review: review["rights"].update(note="  "))
        self.broken(".review.rights.conditions[0]: Leaf's credit and Share do not meet it",
                    lambda quote, review: review["rights"]["conditions"][0].update(met=False))
        self.broken(".review.rights.conditions[0].text: expected", lambda quote, review: review["rights"]["conditions"][0].update(text=""))

    def test_a_quotation_needs_every_point_from_both_readers(self):
        name = "invented-character"
        for index in (0, 1):
            path = f".review.approvals[{index}].quotation"
            self.broken(f"{path}: goes with the quotation reason, for both readers",
                        lambda quote, review: review["approvals"][index].pop("quotation"), name)
            for point in check_quotes.POINTS:
                self.broken(f"{path}.{point}: this point is not passed",
                            lambda quote, review: review["approvals"][index]["quotation"].update({point: False}), name)
                self.broken(f"{path}: missing fields: {point}", lambda quote, review: review["approvals"][index]["quotation"].pop(point), name)
            for text in ("exception", "market"):
                self.broken(f"{path}.{text}: expected nonempty text",
                            lambda quote, review: review["approvals"][index]["quotation"].update({text: " "}), name)
        # The same points under another reason would look like a test that decided something.
        self.broken(".review.approvals[0].quotation: goes with", lambda quote, review: review["rights"].update(reason="permission"), name)

    def test_a_broken_file_fails(self):
        good = self.collection, self.reviews
        quotes, reviews = good[0]["quotes"], good[1]["reviews"]
        for files, failure in ((({"version": 2, "quotes": quotes}, good[1]), "quotes.json.version: expected 1"),
                               (({"version": 1, "quotes": []}, good[1]), "quotes: expected a nonempty array"),
                               (([], good[1]), "quotes.json: expected an object"),
                               ((good[0], {"version": 2, "reviews": reviews}), "reviews.json.version: expected 1"),
                               ((good[0], {"version": 1, "reviews": []}), "reviews: expected an object")):
            self.collection, self.reviews = files
            self.run_check(failure)

    # The quotes together

    def test_ids_words_and_slots_are_used_once(self):
        twin = copy.deepcopy(self.quotes["invented-speech"])
        self.collection["quotes"].append(twin)
        self.run_check("invented-speech.id: the same as in en slot 2", "invented-speech.words: the same as in en slot 2",
                       "en slot 2: used more than once (invented-speech, invented-speech)")

    def test_every_slot_is_filled_and_none_is_outside(self):
        self.run_check("en: 1 of 4 slots have no usable quote, the first is 4", "zh-Hans: 1 of 4 slots", slots=4)
        self.run_check("en: 180 of 183 slots have no usable quote", slots=check_quotes.SLOTS)
        self.quotes["invented-letter"]["slot"] = 4
        self.run_check("en slot 4: expected 1 to 3 (invented-letter)", "en: 1 of 3 slots have no usable quote, the first is 3")

    def test_every_problem_is_listed_in_one_run(self):
        self.quotes["invented-speech"]["words"] = "Nobody ever gave this."
        self.review["invented-essay"]["rights"]["note"] = ""
        self.assertIn("2 problems", self.run_check("invented-speech.words", "invented-essay.review.rights"))

    def distance(self, *places, slots=183):
        quotes = [{"id": f"line-{index}", "language": language, "slot": slot, "person": {"name": name}}
                  for index, (language, slot, name) in enumerate(places)]
        return list(check_quotes.check_distance(quotes, {quote["id"]: {"person": "one-person"} for quote in quotes}, slots))

    def test_one_person_never_returns_within_14_days(self):
        en, zh = check_quotes.LANGUAGES
        # One language: 14 days apart fails, 15 passes.
        self.assertIn("14 apart in days with English", self.distance((en, 10, "A"), (en, 24, "A"))[0])
        self.assertEqual(self.distance((en, 10, "A"), (en, 25, "A")), [])
        self.assertIn("14 apart in days with 中文", self.distance((zh, 24, "甲"), (zh, 10, "甲"))[0])
        # Over the seam: slot 183 is followed by slot 1.
        self.assertIn("14 apart in days with English", self.distance((en, 175, "A"), (en, 6, "A"))[0])
        self.assertEqual(self.distance((en, 175, "A"), (en, 7, "A")), [])
        # Both languages in turn: slots 10 and 17 are days 18 and 33, slots 10 and 16 days 18 and 31.
        self.assertIn("13 apart in days with Both", self.distance((en, 10, "A"), (zh, 16, "甲"))[0])
        self.assertEqual(self.distance((en, 10, "A"), (zh, 17, "甲")), [])
        # Both, over the seam: Chinese slot 183 is the day before English slot 1.
        self.assertIn("1 apart in days with Both", self.distance((en, 1, "A"), (zh, 183, "甲"))[0])
        # A person with a single line comes back only with the cycle, however short.
        self.assertEqual(self.distance((en, 1, "A"), slots=3), [])

    def test_the_distance_rule_is_part_of_the_check(self):
        self.review["invented-letter"]["person"] = "invented-speaker"
        self.run_check("invented-speech and invented-letter are 1 apart in days with English")

    def test_one_name_has_one_person_id(self):
        self.quotes["invented-letter"]["person"]["name"] = self.quotes["invented-speech"]["person"]["name"]
        self.run_check("invented-letter.review.person: Invented Speaker is already 'invented-speaker'")

    def limits(self, *lines, slots=3):
        """Lines as (language, person, work, modern, living)."""
        quotes, reviews = [], {}
        for index, (language, person, work, modern, living) in enumerate(lines):
            quotes.append({"id": f"line-{index}", "language": language, "work": work})
            reviews[f"line-{index}"] = {"person": person, "modern": modern, "living": living}
        return list(check_quotes.check_limits(quotes, reviews, slots))

    def test_at_most_two_lines_from_a_modern_person_and_one_from_a_modern_work(self):
        three = [("en", "a", "One", True, False), ("zh-Hans", "a", "Two", True, False), ("en", "a", "Three", True, False)]
        self.assertEqual(self.limits(*three[:2]), [])
        self.assertIn("a: 3 modern lines by one person, at most 2", self.limits(*three)[0])
        self.assertIn("2 lines from one modern work, at most 1", self.limits(three[0], ("en", "a", " one", True, False))[0])
        self.assertEqual(self.limits(three[0], ("en", "b", "One", True, False)), [])
        earlier = [(language, person, "One", False, False) for language, person, _, _, _ in three]
        self.assertEqual(self.limits(*earlier), [])
        for name in ("invented-letter", "invented-character"):
            self.review[name].update(person="invented-speaker", modern=True)
        self.run_check("invented-speaker: 3 modern lines by one person")

    def test_a_full_english_collection_needs_twelve_lines_from_living_people(self):
        def living(english, chinese):
            return [("en", f"e{n}", "Work", False, True) for n in range(english)] + [("zh-Hans", f"z{n}", "Work", False, True) for n in range(chinese)]
        full = check_quotes.SLOTS
        self.assertEqual(self.limits(*living(12, 12), slots=full), [])
        self.assertEqual(self.limits(*living(11, 12), slots=full), ["en: 11 lines by living people, at least 12 are needed"])
        self.assertEqual(self.limits(*living(12, 0), slots=full), [])
        self.assertEqual(self.limits(*living(0, 0), slots=6), [])
        self.run_check("en: 1 lines by living people, at least 12", slots=full)

    def test_fewer_living_people_in_chinese_are_reported_and_pass(self):
        for name, quote in self.quotes.items():
            if quote["language"] == "zh-Hans":
                self.review[name]["living"] = False
        self.assertIn("zh-Hans: 1 of 3 modern, 0 by living people\n", self.run_check())
        files = self.root / "quotes.json", self.root / "reviews.json", self.stamp
        # With the fixture as the full collection, English has the one line it needs and Chinese has none.
        with mock.patch.multiple(check_quotes, SLOTS=3, LIVING_LINES=1):
            for sources in (self.sources, None):
                problems, notes = check_quotes.check(*files, sources, 3)
                self.assertEqual(problems, [])
                self.assertEqual(notes[:2], ["en: 2 of 3 modern, 1 by living people",
                                             "zh-Hans: 1 of 3 modern, 0 by living people, fewer than the 1 aimed for"])
        with mock.patch.multiple(check_quotes, SLOTS=3, LIVING_LINES=2):
            problems, notes = check_quotes.check(*files, self.sources, 3)
            self.assertEqual(problems, ["en: 1 lines by living people, at least 2 are needed"])
            self.assertEqual(notes[0], "en: 2 of 3 modern, 1 by living people")


class CollectionTests(unittest.TestCase):
    def test_the_collection_in_the_app_is_unchanged_since_its_full_check(self):
        problems, _ = check_quotes.check(COLLECTION, RECORDS / "reviews.json", RECORDS / "stamp.json", None, check_quotes.SLOTS)
        self.assertEqual(problems, [])


if __name__ == "__main__":
    unittest.main()
