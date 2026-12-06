#!/usr/bin/env python3
"""Writes LeafReaderTests/Fixtures/RecapChapters.mobi: a three-chapter Kindle (MOBI 6) file
long enough to turn pages in, for the Recap reader tests.

The record-0 header is taken from the one-page Afternoon.mobi fixture beside it and only
its counts are changed. Text records hold plain ASCII, which PalmDOC compression stores
as it is (bytes 0x09-0x7F are literals), so no compressor is needed.
"""
import pathlib
import struct

FIXTURES = pathlib.Path(__file__).resolve().parent.parent / "LeafReaderTests" / "Fixtures"
RECORD = 4096


def chapter(number: int, title: str, subject: str) -> str:
    paragraphs = [
        f"<p>Chapter {number}, paragraph {index}. {subject} went on with the work of the day, "
        f"and line {number}-{index} of the keeper's log was written before the tide turned again.</p>"
        for index in range(1, 41)
    ]
    return f"<h1>{title}</h1>" + "".join(paragraphs)


def main() -> None:
    source = (FIXTURES / "Afternoon.mobi").read_bytes()
    count = struct.unpack(">H", source[76:78])[0]
    first, second = (struct.unpack(">I", source[78 + 8 * index:82 + 8 * index])[0] for index in range(2))
    assert count == 2 and source[first + 16:first + 20] == b"MOBI"
    record0 = bytearray(source[first:second])

    body = "<mbp:pagebreak/>".join([
        chapter(1, "The Lamp Room", "Mara"),
        chapter(2, "The Supply Boat", "The boatman"),
        chapter(3, "The Storm Glass", "Her father"),
    ])
    text = f"<html><head><title>Recap Chapters</title></head><body>{body}</body></html>".encode("ascii")
    assert all(9 <= byte <= 0x7F for byte in text)
    records = [text[start:start + RECORD] for start in range(0, len(text), RECORD)]

    struct.pack_into(">I", record0, 4, len(text))            # PalmDOC: uncompressed text length
    struct.pack_into(">H", record0, 8, len(records))         # PalmDOC: text record count
    struct.pack_into(">I", record0, 16 + 0x5C, len(records) + 1)   # MOBI: first non-text record

    total = 1 + len(records)
    header = bytearray(source[:78])
    header[:32] = b"Recap Chapters".ljust(32, b"\0")
    struct.pack_into(">H", header, 76, total)
    offset = 78 + 8 * total + 2
    entries = bytearray()
    for index, record in enumerate([bytes(record0)] + records):
        entries += struct.pack(">II", offset, index)
        offset += len(record)
    output = FIXTURES / "RecapChapters.mobi"
    output.write_bytes(bytes(header) + bytes(entries) + b"\0\0" + bytes(record0) + b"".join(records))
    print(f"{output}: {len(records)} text records, {len(text)} characters")


if __name__ == "__main__":
    main()
