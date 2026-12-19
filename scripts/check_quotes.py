#!/usr/bin/env python3
"""Check Leaf's daily quotes. The format and the rules are in docs/daily-quotes.md.

With --sources, the full check: every quote against the saved text it was found in. Only a pass
writes the stamp. Without it, the public check: the same rules, but the files only against that
stamp. The saved texts and the readers' names stay outside this public repository, and no more
of a saved text is ever printed than the one character that differs.
"""

import argparse
from datetime import date
import hashlib
import json
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit

from check_feature_guide import array, keys, match, read_json, require, string

VERSION = 1
SLOTS = 183
LANGUAGES = ("en", "zh-Hans")
KINDS = ("book", "essay", "poem", "play", "speech", "interview", "letter", "article")
FIRST_IN_PUBLIC = ("firstPublished", "firstPerformed", "spoken", "broadcast")
MEANINGS = (*FIRST_IN_PUBLIC, "published", "written", "interviewed")
SPOKEN_KINDS = ("speech", "interview")
REASONS = ("outOfCopyright", "freeTerms", "permission", "quotation")
POINTS = ("short", "notTheHeart", "credited", "termsAllow", "noEndorsement")
STATES = ("reading", "held", "turnedDown", "approved")
LABELS = ("first", "second")
READERS = "readers.json"
DAYS_APART = 14
MODERN = 1950
LINES_BY_MODERN_PERSON = 2
LINES_FROM_MODERN_WORK = 1
LIVING_LINES = 12
LIVING_REQUIRED = ("en",)  # In the other languages a lower number is only reported.

REPOSITORY = Path(__file__).resolve().parent.parent
ID = re.compile(r"[a-z][a-z0-9]*(?:-[a-z0-9]+)*", re.ASCII)
SHA256 = re.compile(r"[0-9a-f]{64}", re.ASCII)
TIME = re.compile(r"(?:\d+:)?[0-5]?\d:[0-5]\d", re.ASCII)
DAY = re.compile(r"\d{4}-\d{2}-\d{2}", re.ASCII)
HAN = re.compile(r"[\u3400-\u9fff\uf900-\ufaff\U00020000-\U0003ffff]")
CUT = re.compile(r"…|⋯|\.\s*\.|。\s*。")
END = ".!?。！？"
OPENING = "“‘「『"
MARKS = "“”‘’\"'「」『』（）()[]【】_*"


def whole(value, field):
    require(type(value) is int, field, "expected a whole number")
    return value


def yes_or_no(value, field):
    require(type(value) is bool, field, "expected true or false")
    return value


def one_of(value, options, field):
    require(value in options, field, f"expected one of {', '.join(options)}")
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
    one_of(value["means"], MEANINGS, f"{field}.means")
    year = whole(value["year"], f"{field}.year")
    require(year != 0, f"{field}.year", "there is no year 0")
    month = whole(value.get("month", 1), f"{field}.month")
    day = whole(value.get("day", 1), f"{field}.day")
    require("day" not in value or "month" in value, f"{field}.day", "a day needs its month")
    yes_or_no(value.get("about", True), f"{field}.about")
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


def check_edition(value, field):
    keys(value, field, ("title",), ("link", "page", "time"))
    string(value["title"], f"{field}.title")
    require(len(value) > 1, field, "needs a link, a page or a time")
    if "link" in value:
        link = string(value["link"], f"{field}.link")
        address = urlsplit(link)
        require(address.scheme in ("http", "https") and address.netloc and not re.search(r"\s", link),
                f"{field}.link", "expected the address of a web page")
    if "page" in value:
        string(value["page"], f"{field}.page")
    if "time" in value:
        match(value["time"], TIME, f"{field}.time")


def check_fields(quote, field):
    keys(quote, field, ("id", "language", "slot", "words", "person", "work", "kind", "date", "edition"),
         ("speaker", "venue", "place", "meaning", "book"))
    match(quote["id"], ID, f"{field}.id")
    one_of(quote["language"], LANGUAGES, f"{field}.language")
    whole(quote["slot"], f"{field}.slot")
    kind = one_of(quote["kind"], KINDS, f"{field}.kind")
    check_words(quote["words"], quote["language"], kind, f"{field}.words")
    keys(quote["person"], f"{field}.person", ("name",), ("years",))
    for name, text in quote["person"].items():
        string(text, f"{field}.person.{name}")
    for name in ("work", "venue", "place", "speaker", "meaning"):
        if name in quote:
            string(quote[name], f"{field}.{name}")
    if kind in SPOKEN_KINDS:
        require("venue" in quote, f"{field}.venue", "a speech needs its event, an interview its outlet")
        require("book" not in quote, f"{field}.book", f"not for a {kind}")
    else:
        require("place" in quote, f"{field}.place", "say where in the work it is")
    check_date(quote["date"], f"{field}.date")
    check_edition(quote["edition"], f"{field}.edition")
    if "book" in quote:
        book = quote["book"]
        keys(book, f"{field}.book", ("title", "author"), ("findInDiscover",))
        string(book["title"], f"{field}.book.title")
        string(book["author"], f"{field}.book.author")
        yes_or_no(book.get("findInDiscover", False), f"{field}.book.findInDiscover")


# One review

def check_rights(value, field):
    keys(value, field, ("reason", "note", "conditions"))
    reason = one_of(value["reason"], REASONS, f"{field}.reason")
    string(value["note"], f"{field}.note")
    for index, condition in enumerate(array(value["conditions"], f"{field}.conditions", nonempty=False)):
        path = f"{field}.conditions[{index}]"
        keys(condition, path, ("text", "met"))
        string(condition["text"], f"{path}.text")
        require(yes_or_no(condition["met"], f"{path}.met"), path, "Leaf's credit and Share do not meet it")
    return reason


def check_quotation(value, field):
    """What each reader finds for a line that rests on a quotation exception."""
    keys(value, field, ("exception", "market", *POINTS))
    string(value["exception"], f"{field}.exception")
    string(value["market"], f"{field}.market")
    for point in POINTS:
        require(yes_or_no(value[point], f"{field}.{point}"), f"{field}.{point}", "this point is not passed")


def check_approvals(value, reason, field):
    require(len(array(value, field)) == 2, field, "expected two approvals")
    for index, (label, approval) in enumerate(zip(LABELS, value)):
        path = f"{field}[{index}]"
        keys(approval, path, ("reader", "date"), ("quotation",))
        require(approval["reader"] == label, f"{path}.reader", f"expected {label!r}; names stay outside the repository")
        calendar_day(approval["date"], f"{path}.date")
        require(("quotation" in approval) == (reason == "quotation"), f"{path}.quotation",
                "goes with the quotation reason, for both readers")
        if reason == "quotation":
            check_quotation(approval["quotation"], f"{path}.quotation")


def check_modern(modern, when, field):
    """The date shown is not always the first time in public, so the review says it and the date must agree."""
    late = when["year"] >= MODERN
    known = when["means"] in FIRST_IN_PUBLIC or (late and when["means"] != "published") or (not late and when["means"] == "published")
    require(not known or modern == late, field, f"the date says {str(late).lower()}: modern is {MODERN} or later")


def check_review(review, quote, field):
    keys(review, field, ("state", "person", "living", "modern", "firstSaidIn", "source", "rights", "approvals"), ("changes",))
    require(one_of(review["state"], STATES, f"{field}.state") == "approved", f"{field}.state", "only approved quotes go in")
    match(review["person"], ID, f"{field}.person")
    living = yes_or_no(review["living"], f"{field}.living")
    require(not (living and "years" in quote["person"]), f"{quote['id']}.person.years", "a living person has none")
    check_modern(yes_or_no(review["modern"], f"{field}.modern"), quote["date"], f"{field}.modern")
    require(review["firstSaidIn"] == quote["language"].split("-")[0], f"{field}.firstSaidIn",
            f"expected {quote['language'].split('-')[0]!r}: a quote is never a translation")
    match(review["source"], SHA256, f"{field}.source")
    if "changes" in review:
        check_changes(review["changes"], f"{field}.changes")
    reason = check_rights(review["rights"], f"{field}.rights")
    require(not quote.get("book", {}).get("findInDiscover") or reason in ("outOfCopyright", "freeTerms"),
            f"{quote['id']}.book.findInDiscover", "only for a book that is free to pass on")
    check_approvals(review["approvals"], reason, f"{field}.approvals")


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
    require(begins, field, "begins inside a sentence")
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
    except (OSError, UnicodeError):
        raise ValueError(f"{field}.review.source: {path.name} is not in the folder of saved texts, or not UTF-8") from None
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


def check_readers(readers, name, field):
    """The two readers are named only in the outside folder. Their names are not printed."""
    require(name in readers, f"{field}.readers", f"{READERS} does not say who read it")
    path = f"{field}.readers"
    require(isinstance(readers[name], dict) and readers[name].keys() == set(LABELS), path, "expected first and second")
    first, second = (string(readers[name][label], f"{path}.{label}").strip().casefold() for label in LABELS)
    require(first != second, path, "the second reader must be someone else")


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


def check_names(quotes, reviews):
    """The distance rule goes by person ID, so one person must not have two."""
    owners = {}
    for quote in quotes:
        name, person = quote["person"]["name"], reviews.get(quote["id"], {}).get("person")
        owner = owners.setdefault(name.strip().casefold(), person) if person else None
        if owner != person:
            yield f"{quote['id']}.review.person: {name} is already {owner!r}"


def check_distance(quotes, reviews, slots):
    """No person twice within 14 days, round the end of the cycle too, for each choice a reader has."""
    choices = {
        "English": (slots, lambda quote: quote["slot"] - 1 if quote["language"] == "en" else None),
        "中文": (slots, lambda quote: quote["slot"] - 1 if quote["language"] == "zh-Hans" else None),
        "Both": (2 * slots, lambda quote: 2 * (quote["slot"] - 1) + LANGUAGES.index(quote["language"])),
    }
    for choice, (cycle, position) in choices.items():
        days = {}
        for quote in quotes:
            if quote["id"] in reviews and position(quote) is not None:
                days.setdefault(reviews[quote["id"]]["person"], []).append((position(quote), quote["id"]))
        for person, shown in days.items():
            shown.sort()
            for (day, name), (later, other) in zip(shown, shown[1:] + [(shown[0][0] + cycle, shown[0][1])]):
                if name != other and later - day <= DAYS_APART:
                    yield f"{person}: {name} and {other} are {later - day} apart in days with {choice}; more than {DAYS_APART} are needed"


def check_limits(quotes, reviews, slots):
    """Modern people and works only now and then, and enough living people in a full collection, where that is required."""
    modern = [quote for quote in quotes if reviews.get(quote["id"], {}).get("modern")]
    people, works = {}, {}
    for quote in modern:
        person = reviews[quote["id"]]["person"]
        people.setdefault(person, []).append(quote["id"])
        works.setdefault((person, quote["work"].strip("《》 ").casefold()), []).append(quote["id"])
    for person, lines in people.items():
        if len(lines) > LINES_BY_MODERN_PERSON:
            yield f"{person}: {len(lines)} modern lines by one person, at most {LINES_BY_MODERN_PERSON} ({', '.join(lines)})"
    for lines in works.values():
        if len(lines) > LINES_FROM_MODERN_WORK:
            yield f"{lines[0]}.work: {len(lines)} lines from one modern work, at most {LINES_FROM_MODERN_WORK} ({', '.join(lines)})"
    if slots == SLOTS:
        for language in LIVING_REQUIRED:
            living = count(quotes, reviews, language, "living")
            if living < LIVING_LINES:
                yield f"{language}: {living} lines by living people, at least {LIVING_LINES} are needed"


def count(quotes, reviews, language, mark):
    return sum(quote["language"] == language and bool(reviews.get(quote["id"], {}).get(mark)) for quote in quotes)


def describe(quotes, reviews, language, slots):
    """What the collection has of modern and living people, and where it has fewer than wanted but may."""
    living = count(quotes, reviews, language, "living")
    note = f"{language}: {count(quotes, reviews, language, 'modern')} of {slots} modern, {living} by living people"
    if slots == SLOTS and living < LIVING_LINES and language not in LIVING_REQUIRED:
        note += f", fewer than the {LIVING_LINES} aimed for"
    return note


# The files

def read_file(raw, name, *fields):
    record = read_json(raw, name)
    keys(record, name, ("version", *fields))
    require(type(record["version"]) is int and record["version"] == VERSION, f"{name}.version", f"expected {VERSION}")
    return [record[field] for field in fields]


def read_readers(folder):
    """The outside folder, with who the readers were."""
    require(folder.is_dir(), str(folder), "no such folder of saved texts")
    require(REPOSITORY not in (folder.resolve(), *folder.resolve().parents), str(folder), "must be outside this public repository")
    readers, = read_file((folder / READERS).read_bytes(), READERS, "readers")
    require(isinstance(readers, dict), READERS, "expected an object with the two readers for each quote ID")
    return readers


def checksum(*files):
    """One value for the files together, whatever is moved between them."""
    return hashlib.sha256(b"".join(hashlib.sha256(raw).digest() for raw in files)).hexdigest()


def check_stamp(path, expected):
    require(path.is_file(), path.name, "there is no stamp, so these quotes have not passed the full check")
    checked, stamped = read_file(path.read_bytes(), path.name, "checked", "sha256")
    calendar_day(checked, f"{path.name}.checked")
    require(match(stamped, SHA256, f"{path.name}.sha256") == expected, path.name,
            f"the quotes or their reviews have changed since the full check of {checked}")
    return checked


def check(collection, review_file, stamp, sources, slots):
    """Returns every problem found, so that one run is enough, and what to say about the rest."""
    try:
        files = collection.read_bytes(), review_file.read_bytes()
        records, = read_file(files[0], collection.name, "quotes")
        array(records, "quotes")
        reviewed, = read_file(files[1], review_file.name, "reviews")
        require(isinstance(reviewed, dict), "reviews", "expected an object with a review for each quote ID")
        readers = read_readers(sources) if sources else None
    except (OSError, ValueError) as exc:
        return [str(exc)], []
    problems, quotes, reviews, names = [], [], {}, set()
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
            check_review(reviewed[name], quote, f"{field}.review")
            reviews[name] = reviewed[name]
            if sources:
                compare(quote, reviewed[name], sources, field)
                check_readers(readers, name, field)
        except ValueError as exc:
            problems.append(str(exc))
    problems.extend(f"{name}: has a review but is not in the collection" for name in reviewed if name not in names)
    for rule in (check_slots(quotes, slots), check_repeats(quotes), check_names(quotes, reviews),
                 check_distance(quotes, reviews, slots), check_limits(quotes, reviews, slots)):
        problems.extend(rule)
    notes = [describe(quotes, reviews, language, slots) for language in LANGUAGES]
    expected = checksum(*files)
    try:
        if not sources:
            checked = check_stamp(stamp, expected)
            if not problems:
                notes.append(f"{len(records)} are unchanged since the full check of {checked}.")
        elif not problems:
            today = date.today().isoformat()
            stamp.write_text(json.dumps({"version": VERSION, "checked": today, "sha256": expected}, indent=2) + "\n", encoding="utf-8")
            notes.append(f"{len(records)} match their saved texts. Stamped {today}.")
    except (OSError, ValueError) as exc:
        problems.append(str(exc))
    return problems, notes


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("collection", type=Path, help="the JSON file of quotes that Leaf shows")
    parser.add_argument("--reviews", type=Path, required=True, help="the JSON file of what the readers sign")
    parser.add_argument("--stamp", type=Path, required=True, help="the JSON file that says when the full check last passed")
    parser.add_argument("--sources", type=Path, help=f"for the full check: the outside folder with <id>.txt for each quote and {READERS}")
    parser.add_argument("--slots", type=int, default=SLOTS, help=f"slots in each language (default {SLOTS})")
    options = parser.parse_args(arguments)
    if options.slots < 1:
        parser.error("--slots must be 1 or more")
    problems, notes = check(options.collection, options.reviews, options.stamp, options.sources, options.slots)
    for note in notes:
        print(f"Quotes: {note}")
    if not options.sources:
        print("Source text not checked")
    for problem in problems:
        print(f"Quotes: {problem}", file=sys.stderr)
    if problems:
        print(f"Quotes: {len(problems)} problem{'' if len(problems) == 1 else 's'}.", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
