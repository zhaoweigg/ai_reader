#!/usr/bin/env python3
"""Check Leaf's daily quotes against the saved texts they were found in.

The format and the rules are in docs/daily-quotes.md. The collection holds what Leaf shows;
the reviews hold what the two readers sign, by the quote's permanent ID. The saved texts stay
outside this public repository. A quote passes only if it is in its text character for character, apart
from the changes its review lists. Who says it and what it means are for the two readers.
"""

import argparse
from datetime import date
import hashlib
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit

from check_feature_guide import array, keys, match, read_json, require, string

VERSION = 1
SLOTS = 183
LANGUAGES = ("en", "zh-Hans")
KINDS = ("book", "essay", "poem", "play", "speech", "interview", "letter", "article")
MEANINGS = ("firstPublished", "firstPerformed", "written", "spoken", "interviewed", "broadcast")
DAYS_APART = 14

ID = re.compile(r"[a-z][a-z0-9]*(?:-[a-z0-9]+)*", re.ASCII)
SHA256 = re.compile(r"[0-9a-f]{64}", re.ASCII)
DAY = re.compile(r"\d{4}-\d{2}-\d{2}", re.ASCII)
HAN = re.compile(r"[\u3400-\u9fff\uf900-\ufaff\U00020000-\U0003ffff]")
CUT = re.compile(r"…|⋯|\.\s*\.|。\s*。")
END = ".!?。！？"
OPENING = "“‘「『"
MARKS = "“”‘’\"'「」『』（）()[]【】_*"


def whole(value, field):
    require(type(value) is int, field, "expected a whole number")
    return value


def calendar_day(value, field):
    try:
        return date.fromisoformat(match(value, DAY, field))
    except ValueError as exc:
        raise ValueError(f"{field}: expected a real day such as 2027-01-31, found {value!r}") from exc


# One record

def check_words(words, language, kind, field):
    string(words, field)
    require(words == words.strip() and "  " not in words and all(c.isprintable() or c == "\n" for c in words),
            field, "has spaces or hidden characters that do not belong")
    require(not CUT.search(words), field, "is cut short with dots")
    require(bool(HAN.search(words)) == (language == "zh-Hans"), field, f"is not in {language}")
    if kind != "poem":
        require(words.rstrip(MARKS)[-1:] in tuple(END), field, "does not end like a whole sentence")
        first = words.lstrip(MARKS)[:1]
        require(not first.islower(), field, "does not begin like a whole sentence")


def check_date(value, field):
    keys(value, field, ("means", "year"), ("month", "day", "about"))
    require(value["means"] in MEANINGS, f"{field}.means", f"expected one of {', '.join(MEANINGS)}")
    year = whole(value["year"], f"{field}.year")
    require(year != 0, f"{field}.year", "there is no year 0")
    month = whole(value.get("month", 1), f"{field}.month")
    day = whole(value.get("day", 1), f"{field}.day")
    require("day" not in value or "month" in value, f"{field}.day", "a day needs its month")
    require(type(value.get("about", True)) is bool, f"{field}.about", "expected true or false")
    try:
        date(year if year > 0 else 2000, month, day)
    except ValueError as exc:
        raise ValueError(f"{field}: {exc}") from exc


def check_changes(value, field):
    for index, change in enumerate(array(value, field)):
        path = f"{field}[{index}]"
        require(isinstance(change, list) and len(change) == 2 and all(isinstance(side, str) for side in change)
                and len(change[0]) == 1 and len(change[1]) <= 1 and change[0] != change[1],
                path, "expected one character and the one it becomes")
        require(change[1] or not change[0].isalpha(), path, f"{change[0]!r} is a letter and cannot be taken out")


def check_review(value, field):
    keys(value, field, ("person", "source", "readers", "rights"), ("changes",))
    match(value["person"], ID, f"{field}.person")
    match(value["source"], SHA256, f"{field}.source")
    if "changes" in value:
        check_changes(value["changes"], f"{field}.changes")
    readers = array(value["readers"], f"{field}.readers")
    require(len(readers) == 2, f"{field}.readers", "expected two readers")
    for index, reader in enumerate(readers):
        path = f"{field}.readers[{index}]"
        keys(reader, path, ("name", "date"))
        string(reader["name"], f"{path}.name")
        calendar_day(reader["date"], f"{path}.date")
    first, second = (reader["name"].strip().casefold() for reader in readers)
    require(first != second, f"{field}.readers", "the second reader must be someone else")
    string(value["rights"], f"{field}.rights")


def check_fields(quote, field):
    keys(quote, field, ("id", "language", "slot", "words", "person", "work", "kind", "place", "date", "edition"),
         ("speaker", "meaning", "book"))
    match(quote["id"], ID, f"{field}.id")
    require(quote["language"] in LANGUAGES, f"{field}.language", f"expected {' or '.join(LANGUAGES)}")
    whole(quote["slot"], f"{field}.slot")
    require(quote["kind"] in KINDS, f"{field}.kind", f"expected one of {', '.join(KINDS)}")
    check_words(quote["words"], quote["language"], quote["kind"], f"{field}.words")
    person = quote["person"]
    keys(person, f"{field}.person", ("name",), ("years",))
    for name in person:
        string(person[name], f"{field}.person.{name}")
    for name in ("work", "place", "speaker", "meaning"):
        if name in quote:
            string(quote[name], f"{field}.{name}")
    check_date(quote["date"], f"{field}.date")
    edition = quote["edition"]
    keys(edition, f"{field}.edition", ("title", "link"))
    string(edition["title"], f"{field}.edition.title")
    link = string(edition["link"], f"{field}.edition.link")
    address = urlsplit(link)
    require(address.scheme in ("http", "https") and address.netloc and not re.search(r"\s", link),
            f"{field}.edition.link", "expected the address of a web page")
    if "book" in quote:
        keys(quote["book"], f"{field}.book", ("title", "author"))
        for name, text in quote["book"].items():
            string(text, f"{field}.book.{name}")


# The words against the saved text

def follow(source, start, words, changes):
    """Read the words along the text. Returns where they end and, if they do not agree, why."""
    at = start
    left = list(changes)
    for index, letter in enumerate(words):
        while index and left and at < len(source) and source[at] != letter and left[0] == [source[at], ""]:
            at += 1
            left.pop(0)
        if at == len(source):
            return at, "the saved text ends before the quote does"
        if source[at] != letter:
            if not left or left[0] != [source[at], letter]:
                return at, (f"character {index + 1} is {letter!r} but the saved text has {source[at]!r}, "
                            "and that change is not the next one listed")
            left.pop(0)
        at += 1
    if left:
        return at, f"the listed change {left[0][0]!r} to {left[0][1]!r} is not needed"
    return at, None


def check_whole(source, start, end, kind, field):
    """The text around the quote must not show that a sentence was cut."""
    before = source[:start]
    stripped = before.rstrip().rstrip(MARKS + "—-– \t\r\n")
    between = before[len(stripped):]
    opened = between.rstrip()[-1:]
    begins = (not stripped or stripped[-1] in END + "…:：" or re.search(r"\n\s*\n", between)
              or (opened and opened in OPENING) or re.search(r"(?:^|\s)[\"']$", between)
              or (kind in ("poem", "play") and "\n" in between))
    require(begins, field, f"begins inside a sentence: the saved text has {stripped[-1:]!r} before it")
    after = source[end:]
    if kind == "poem" and source[end - 1] not in END + MARKS:
        require(not after.strip() or re.match(r"[ \t\r]*\n", after), field, "ends inside a line")
    rest = after.lstrip(MARKS)
    require(rest[:1] not in tuple(END + "…") and not re.match("[A-Za-z]", after), field, "ends before its sentence does")


def compare(quote, review, folder, field):
    path = folder / f"{quote['id']}.txt"
    try:
        raw = path.read_bytes()
        source = raw.decode("utf-8")
    except (OSError, UnicodeError) as exc:
        raise ValueError(f"{field}.review.source: cannot read {path.name} in the folder of saved texts ({exc})") from exc
    digest = hashlib.sha256(raw).hexdigest()
    require(digest == review["source"], f"{field}.review.source", f"{path.name} has changed; its SHA-256 is {digest}")
    words, changes = quote["words"], review.get("changes", [])
    cut = None
    for start in range(len(source)):
        end, reason = follow(source, start, words, changes)
        if reason is None:
            try:
                return check_whole(source, start, end, quote["kind"], f"{field}.words")
            except ValueError as exc:
                cut = cut or exc
    if cut:
        raise cut
    # Say what is wrong at the place most like the quote.
    nearest = max(range(len(source)), default=0, key=lambda start: sum(a == b for a, b in zip(words, source[start:start + len(words)])))
    raise ValueError(f"{field}.words: not in the saved text: {follow(source, nearest, words, changes)[1]}")


# The quotes together

def check_slots(quotes, slots):
    for language in LANGUAGES:
        holders = {}
        for quote in quotes:
            if quote["language"] == language:
                holders.setdefault(quote["slot"], []).append(quote["id"])
        for slot, names in sorted(holders.items()):
            if not 1 <= slot <= slots:
                yield f"{language} slot {slot}: expected 1 to {slots} ({', '.join(names)})"
            elif len(names) > 1:
                yield f"{language} slot {slot}: used more than once ({', '.join(names)})"
        empty = [slot for slot in range(1, slots + 1) if slot not in holders]
        if empty:
            yield f"{language}: {len(empty)} of {slots} slots have no usable quote, the first is {empty[0]}"


def check_repeats(quotes):
    for label, value in (("id", lambda quote: quote["id"]), ("words", lambda quote: quote["words"])):
        seen = {}
        for quote in quotes:
            first = seen.setdefault(value(quote), quote)
            if first is not quote:
                yield f"{quote['id']}.{label}: the same as in {first['language']} slot {first['slot']}"


def check_names(quotes, people):
    """The distance rule goes by person ID, so one person must not have two."""
    owners = {}
    for quote in quotes:
        name, person = quote["person"]["name"], people.get(quote["id"])
        owner = owners.setdefault(name.strip().casefold(), person) if person else None
        if owner != person:
            yield f"{quote['id']}.review.person: {name} is already {owner!r}"


def check_distance(quotes, people, slots):
    """No person twice within 14 days, round the end of the cycle too, for each choice a reader has."""
    choices = {
        "English": (slots, lambda quote: quote["slot"] - 1 if quote["language"] == "en" else None),
        "中文": (slots, lambda quote: quote["slot"] - 1 if quote["language"] == "zh-Hans" else None),
        "Both": (2 * slots, lambda quote: 2 * (quote["slot"] - 1) + LANGUAGES.index(quote["language"])),
    }
    for choice, (cycle, position) in choices.items():
        days = {}
        for quote in quotes:
            if quote["id"] in people and position(quote) is not None:
                days.setdefault(people[quote["id"]], []).append((position(quote), quote["id"]))
        for person, shown in days.items():
            shown.sort()
            for (day, name), (later, other) in zip(shown, shown[1:] + [(shown[0][0] + cycle, shown[0][1])]):
                if name != other and later - day <= DAYS_APART:
                    yield f"{person}: {name} and {other} are {later - day} apart in days with {choice}; more than {DAYS_APART} are needed"


def read_file(path, name):
    record = read_json(path.read_bytes(), path.name)
    keys(record, path.name, ("version", name))
    require(type(record["version"]) is int and record["version"] == VERSION, f"{path.name}.version", f"expected {VERSION}")
    return record[name]


def check(collection, reviews, sources, slots):
    """Every problem found, so that one run is enough."""
    try:
        require(sources.is_dir(), str(sources), "no such folder of saved texts")
        records = array(read_file(collection, "quotes"), "quotes")
        reviewed = read_file(reviews, "reviews")
        require(isinstance(reviewed, dict), "reviews", "expected an object with a review for each quote ID")
    except (OSError, ValueError) as exc:
        return [str(exc)], 0
    problems, quotes, people, names = [], [], {}, set()
    for index, quote in enumerate(records):
        name = quote.get("id") if isinstance(quote, dict) else None
        named = isinstance(name, str) and ID.fullmatch(name)
        field = name if named else f"quotes[{index}]"
        if named:
            names.add(name)
        try:
            check_fields(quote, field)
            quotes.append(quote)
            require(name in reviewed, field, "has no review")
            review = reviewed[name]
            check_review(review, f"{field}.review")
            people[name] = review["person"]
            compare(quote, review, sources, field)
        except ValueError as exc:
            problems.append(str(exc))
    problems.extend(f"{name}: has a review but is not in the collection" for name in reviewed if name not in names)
    for rule in (check_slots(quotes, slots), check_repeats(quotes), check_names(quotes, people),
                 check_distance(quotes, people, slots)):
        problems.extend(rule)
    return problems, len(records)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("collection", type=Path, help="the JSON file of quotes that Leaf shows")
    parser.add_argument("--reviews", type=Path, required=True, help="the JSON file of what the readers sign")
    parser.add_argument("--sources", type=Path, required=True, help="folder of saved texts, one <id>.txt for each quote")
    parser.add_argument("--slots", type=int, default=SLOTS, help=f"slots in each language (default {SLOTS})")
    options = parser.parse_args()
    if options.slots < 1:
        parser.error("--slots must be 1 or more")
    problems, count = check(options.collection, options.reviews, options.sources, options.slots)
    for problem in problems:
        print(f"Quotes: {problem}", file=sys.stderr)
    if problems:
        print(f"Quotes: {len(problems)} problem{'' if len(problems) == 1 else 's'}.", file=sys.stderr)
        return 1
    print(f"Quotes: {count} match their saved texts and fill {options.slots} slots in each language.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
