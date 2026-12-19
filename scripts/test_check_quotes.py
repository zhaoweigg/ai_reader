"""Host tests run the quote check on invented people, invented lines and invented texts."""

import copy
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import check_quotes

SCRIPT = Path(check_quotes.__file__).resolve()
# The app's tests read the same collection.
FIXTURE = SCRIPT.parent.parent / "LeafReaderTests/Fixtures/DailyQuotes/invented.json"
REVIEWS = FIXTURE.with_name("invented-reviews.json")

TEXTS = {
    "invented-character": "Chapter One\n\nThe hall was quiet. Then the tester stood up.\n\n"
                          "“This line is invented for a test. So is the\nperson who says it.” Nobody answered.\n",
    "invented-speech": "Good evening. Nobody ever gave the speech this invented line comes from. Thank you.\n",
    "invented-letter": "Dear reader,\n\nI never wrote this invented letter. You never read it.\n",
    "invented-essay": "本文沒有作者。這句話是爲測試編的，沒有人說過。下一句也是。\n",
    "invented-interview": "问：这是真的吗？\n答：这次采访是编的，这句话也是。\n",
    "invented-poem": "編出一行詩，\n測試它的字。\n",
}


class QuoteCheckTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.sources = self.root / "texts"
        self.sources.mkdir()
        for name, text in TEXTS.items():
            (self.sources / f"{name}.txt").write_text(text, encoding="utf-8")
        self.load(json.loads(FIXTURE.read_text(encoding="utf-8")), json.loads(REVIEWS.read_text(encoding="utf-8")))

    def load(self, collection, reviews):
        self.collection, self.reviews = collection, reviews
        self.quotes = {quote["id"]: quote for quote in collection["quotes"]}
        self.review = reviews["reviews"]

    def run_check(self, *failures, slots=3, sources=None):
        files = []
        for name, value in (("quotes.json", self.collection), ("reviews.json", self.reviews)):
            files.append(self.root / name)
            files[-1].write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
        result = subprocess.run([sys.executable, "-B", str(SCRIPT), str(files[0]), "--reviews", str(files[1]), "--sources",
                                 str(sources or self.sources), "--slots", str(slots)], text=True, capture_output=True)
        self.assertEqual(result.returncode, 1 if failures else 0, result.stdout + result.stderr)
        for failure in failures:
            self.assertIn(failure, result.stderr)
        return result.stdout + result.stderr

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
        self.assertIn("6 match their saved texts and fill 3 slots", self.run_check())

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
        self.broken(".words: begins inside a sentence: the saved text has '，'", lambda quote, review: (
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
        file.unlink()
        self.run_check("invented-letter.review.source: cannot read invented-letter.txt")
        self.run_check("no such folder of saved texts", sources=self.root / "nowhere")

    # The record

    def test_every_required_field_is_required(self):
        required = ("id", "language", "slot", "words", "person", "work", "kind", "place", "date", "edition")
        for name in required[1:]:
            self.broken(f": missing fields: {name}", lambda quote, review: quote.pop(name))
        for part, names in {"person": ("name",), "date": ("means", "year"), "edition": ("title", "link")}.items():
            for name in names:
                self.broken(f".{part}: missing fields: {name}", lambda quote, review: quote[part].pop(name))
        for name in ("person", "source", "readers", "rights"):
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
        for name in ("source", "changes", "readers", "rights"):
            self.broken(f": unknown fields: {name}", lambda quote, review: quote.update({name: "Not for the app"}))
        self.broken(".person: unknown fields: id", lambda quote, review: quote["person"].update(id="invented-speaker"))

    def test_blank_unknown_and_wrong_values_fail(self):
        for name in ("work", "place", "speaker", "meaning"):
            self.broken(f".{name}: expected nonempty text", lambda quote, review: quote.update({name: " "}))
        self.broken(": unknown fields: speeker", lambda quote, review: quote.update(speeker="A typing mistake"))
        self.broken(".kind: expected one of", lambda quote, review: quote.update(kind="slogan"))
        self.broken(".language: expected en or zh-Hans", lambda quote, review: quote.update(language="fr"))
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
        self.quotes["invented-speech"]["date"] = {"means": "written", "year": -400, "about": True}
        self.run_check()

    def test_two_different_readers_with_dates_and_a_rights_note(self):
        self.broken(".review.readers: expected two readers", lambda quote, review: review["readers"].pop())
        self.broken(".review.readers: the second reader must be someone else",
                    lambda quote, review: review["readers"][1].update(name=" FIRST test reader "))
        self.broken(".review.readers[1].date: expected a real day", lambda quote, review: review["readers"][1].update(date="2026-02-30"))
        self.broken(".review.readers[0]: missing fields: date", lambda quote, review: review["readers"][0].pop("date"))
        self.broken(".review.rights: expected nonempty text", lambda quote, review: review.update(rights="  "))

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
        self.review["invented-essay"]["rights"] = ""
        self.assertIn("2 problems", self.run_check("invented-speech.words", "invented-essay.review.rights"))

    def distance(self, *places, slots=183):
        quotes = [{"id": f"line-{index}", "language": language, "slot": slot, "person": {"name": name}}
                  for index, (language, slot, name) in enumerate(places)]
        return list(check_quotes.check_distance(quotes, {quote["id"]: "one-person" for quote in quotes}, slots))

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


if __name__ == "__main__":
    unittest.main()
