#!/usr/bin/env python3
"""Build Leaf's on-device place names (LeafReader/Resources/Places/places.bin): the towns and
neighbourhoods. `add_remote_place_names.py` then adds smaller settlements, parks, and the region
and country of each part of the map. To add places, run that script on the file this one wrote for
the current app; a rebuild from a newer GeoNames dump could change names that are right today.

Sources, downloaded by hand at development time; the app reads only the bundled result:
- GeoNames allCountries.zip and admin1CodesASCII.txt from https://download.geonames.org/export/dump/
  (CC BY 4.0, https://www.geonames.org/; credited in Settings › Acknowledgments).
- Chinese names from Wikidata labels (CC0), fetched once with `fetch-chinese` into a JSON cache.

Kept: towns, which are populated places with 500 people or more and seats of local government
down to the fourth level (the same rule as GeoNames cities500), and neighbourhoods, which are
GeoNames "sections of populated places" (PPLX) of any size.

The file is cut into 5° tiles. Each tile is raw DEFLATE (Apple's COMPRESSION_ZLIB) of:
  u32 string count, then each string as u16 length + UTF-8 (string 0 is empty);
  u32 place count, then each place as i32 latitude×1e5, i32 longitude×1e5, u32 population,
  u8 kind (0 town, 1 neighbourhood), 2 bytes country code, u8 padding,
  u32 English name, u32 Simplified Chinese, u32 Traditional Chinese, u32 first-level division
  (string indexes).
Header: b"LEAFPLC1", u32 tile count, then per tile u32 key (row×72 + column), u32 offset,
u32 compressed length, u32 raw length.

  python3 scripts/make_place_names.py select --geonames allCountries.zip --out selection.tsv
  python3 scripts/make_place_names.py fetch-chinese --selection selection.tsv --out chinese.json
  python3 scripts/make_place_names.py build --selection selection.tsv --admin1 admin1CodesASCII.txt \\
      --chinese chinese.json --out LeafReader/Resources/Places/places.bin

The Chinese names of the first-level divisions (states, provinces), which places.bin keeps in
English, are a separate small table: Wikidata labels (CC0) of the GeoNames admin1 ids, keyed
"country code|English name" as places.bin stores them, each [Simplified, Traditional]:

  python3 scripts/make_place_names.py regions --admin1 admin1CodesASCII.txt \\
      --out LeafReader/Resources/Places/regions.json
"""

import argparse
import io
import json
import math
import re
import struct
import sys
import time
import urllib.parse
import urllib.request
import zipfile
import zlib
from pathlib import Path

TOWN_CODES = {"PPL", "PPLA", "PPLA2", "PPLA3", "PPLA4", "PPLA5", "PPLC", "PPLG", "PPLS", "PPLF", "PPLL", "PPLR"}
SEAT_CODES = {"PPLC", "PPLA", "PPLA2", "PPLA3", "PPLA4"}
TILE = 5
COLUMNS = 360 // TILE
USER_AGENT = "LeafReader-build-script/1.0"


def geonames_rows(path):
    if str(path).endswith(".zip"):
        archive = zipfile.ZipFile(path)
        name = next(n for n in archive.namelist() if n.endswith(".txt"))
        stream = io.TextIOWrapper(archive.open(name), encoding="utf-8")
    else:
        stream = open(path, encoding="utf-8")
    for line in stream:
        yield line.rstrip("\n").split("\t")


def select(args):
    kept = 0
    with open(args.out, "w", encoding="utf-8") as out:
        for row in geonames_rows(args.geonames):
            if len(row) < 15 or row[6] != "P":
                continue
            code, population = row[7], int(row[14] or 0)
            if code == "PPLX":
                kind = 1
            elif code in TOWN_CODES and (population >= 500 or code in SEAT_CODES):
                kind = 0
            else:
                continue
            # id, name, latitude, longitude, kind, country, admin1, population
            out.write("\t".join([row[0], row[1], row[4], row[5], str(kind), row[8], row[10], str(population)]) + "\n")
            kept += 1
    print(f"kept {kept} places", file=sys.stderr)


def fetch_chinese(args):
    ids = [line.split("\t", 1)[0] for line in open(args.selection, encoding="utf-8")]
    names = json.load(open(args.out, encoding="utf-8")) if Path(args.out).exists() else {}
    done = set(json.load(open(args.out + ".done", encoding="utf-8"))) if Path(args.out + ".done").exists() else set()
    pending = [i for i in ids if i not in done]
    for start in range(0, len(pending), 1000):
        batch = pending[start:start + 1000]
        query = ('SELECT ?g ?hans ?hant ?zh WHERE { VALUES ?g { %s } ?i wdt:P1566 ?g . '
                 'OPTIONAL{?i rdfs:label ?hans FILTER(lang(?hans)="zh-hans")} '
                 'OPTIONAL{?i rdfs:label ?hant FILTER(lang(?hant)="zh-hant")} '
                 'OPTIONAL{?i rdfs:label ?zh FILTER(lang(?zh)="zh")} }') % " ".join('"%s"' % i for i in batch)
        for attempt in range(5):
            try:
                request = urllib.request.Request(
                    "https://query.wikidata.org/sparql",
                    data=urllib.parse.urlencode({"query": query, "format": "json"}).encode(),
                    headers={"User-Agent": USER_AGENT, "Content-Type": "application/x-www-form-urlencoded"})
                result = json.load(urllib.request.urlopen(request, timeout=180))
                break
            except Exception as error:  # noqa: BLE001 - retry any network failure
                print("retry", start, error, file=sys.stderr, flush=True)
                time.sleep(15 * (attempt + 1))
        else:
            sys.exit(f"Wikidata failed at {start}")
        for binding in result["results"]["bindings"]:
            values = {key: binding[key]["value"] for key in ("hans", "hant", "zh") if key in binding}
            if values:
                names.setdefault(binding["g"]["value"], {}).update(values)
        done.update(batch)
        if start % 20_000 == 0 or start + 1000 >= len(pending):
            json.dump(names, open(args.out, "w", encoding="utf-8"), ensure_ascii=False)
            json.dump(sorted(done), open(args.out + ".done", "w", encoding="utf-8"))
            print(start + len(batch), "of", len(pending), "named", len(names), file=sys.stderr, flush=True)
        time.sleep(1)


def sparql(query):
    for attempt in range(5):
        try:
            request = urllib.request.Request(
                "https://query.wikidata.org/sparql",
                data=urllib.parse.urlencode({"query": query, "format": "json"}).encode(),
                headers={"User-Agent": USER_AGENT, "Content-Type": "application/x-www-form-urlencoded"})
            return json.load(urllib.request.urlopen(request, timeout=180))
        except Exception as error:  # noqa: BLE001 - retry any network failure
            print("retry", error, file=sys.stderr, flush=True)
            time.sleep(15 * (attempt + 1))
    sys.exit("Wikidata failed")


def regions(args):
    rows = [line.rstrip("\n").split("\t") for line in open(args.admin1, encoding="utf-8")]
    rows = [row for row in rows if len(row) >= 4 and row[3].isdigit()]
    found = {}
    for start in range(0, len(rows), 500):
        batch = rows[start:start + 500]
        query = ('SELECT ?g ?hans ?hant ?zh WHERE { VALUES ?g { %s } ?i wdt:P1566 ?g . '
                 'OPTIONAL{?i rdfs:label ?hans FILTER(lang(?hans)="zh-hans")} '
                 'OPTIONAL{?i rdfs:label ?hant FILTER(lang(?hant)="zh-hant")} '
                 'OPTIONAL{?i rdfs:label ?zh FILTER(lang(?zh)="zh")} }') % " ".join('"%s"' % row[3] for row in batch)
        for binding in sparql(query)["results"]["bindings"]:
            values = {key: binding[key]["value"] for key in ("hans", "hant", "zh") if key in binding}
            if values:
                found.setdefault(binding["g"]["value"], {}).update(values)
        print(start + len(batch), "of", len(rows), file=sys.stderr, flush=True)
        time.sleep(1)
    table = {}
    for code, name, _, identifier in (row[:4] for row in rows):
        simplified, traditional = chinese_names(found.get(identifier))
        if simplified or traditional:
            table[f"{code.split('.')[0]}|{name}"] = [simplified or traditional, traditional or simplified]
    Path(args.out).write_text(json.dumps(table, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
    print(f"{len(table)} of {len(rows)} regions have Chinese names", file=sys.stderr)


def chinese_names(entry):
    if not entry:
        return "", ""
    simplified = entry.get("hans") or entry.get("zh") or ""
    traditional = entry.get("hant") or ""
    if not any("一" <= c <= "鿿" for c in simplified):
        simplified = ""
    if not any("一" <= c <= "鿿" for c in traditional):
        traditional = ""
    return simplified, traditional


def build(args):
    regions = {}
    for line in open(args.admin1, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 2:
            regions[parts[0]] = parts[1]
    chinese = json.load(open(args.chinese, encoding="utf-8")) if args.chinese else {}
    tiles = {}
    for line in open(args.selection, encoding="utf-8"):
        identifier, name, latitude, longitude, kind, country, admin1, population = line.rstrip("\n").split("\t")
        latitude, longitude = float(latitude), float(longitude)
        if len(country) != 2:
            continue
        row = min(int((latitude + 90) // TILE), 180 // TILE - 1)
        column = int((longitude + 180) // TILE) % COLUMNS
        simplified, traditional = chinese_names(chinese.get(identifier))
        if name.startswith("City of ") and len(name) > 8:
            name = name[8:]
        numbered = re.match(r"^\D+ \d{1,2} (.+)$", name)
        if kind == "1" and numbered:
            name = numbered.group(1)  # "Paris 05 Panthéon" is the Panthéon quarter
        tiles.setdefault(row * COLUMNS + column, []).append(
            (round(latitude * 100_000), round(longitude * 100_000), int(population), int(kind), country,
             name, simplified, traditional, regions.get(f"{country}.{admin1}", "")))

    blobs = []
    for key in sorted(tiles):
        strings, index = [""], {"": 0}

        def ref(text):
            if text not in index:
                index[text] = len(strings)
                strings.append(text)
            return index[text]

        places = sorted(tiles[key], key=lambda place: (place[3], -place[2], place[5]))
        records = bytearray()
        for lat, lon, population, kind, country, name, simplified, traditional, region in places:
            records += struct.pack("<iiIB2sBIIII", lat, lon, min(population, 2**32 - 1), kind, country.encode("ascii"), 0,
                                   ref(name), ref(simplified), ref(traditional), ref(region))
        raw = bytearray(struct.pack("<I", len(strings)))
        for text in strings:
            encoded = text.encode("utf-8")[:65535]
            raw += struct.pack("<H", len(encoded)) + encoded
        raw += struct.pack("<I", len(places)) + records
        compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
        blobs.append((key, compressor.compress(bytes(raw)) + compressor.flush(), len(raw)))

    header = bytearray(b"LEAFPLC1" + struct.pack("<I", len(blobs)))
    offset = len(header) + 16 * len(blobs)
    body = bytearray()
    for key, blob, raw_length in blobs:
        header += struct.pack("<IIII", key, offset + len(body), len(blob), raw_length)
        body += blob
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_bytes(bytes(header + body))
    total = sum(len(places) for places in tiles.values())
    print(f"{total} places in {len(blobs)} tiles, {len(header) + len(body):,} bytes", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("select")
    one.add_argument("--geonames", required=True)
    one.add_argument("--out", required=True)
    two = commands.add_parser("fetch-chinese")
    two.add_argument("--selection", required=True)
    two.add_argument("--out", required=True)
    three = commands.add_parser("build")
    three.add_argument("--selection", required=True)
    three.add_argument("--admin1", required=True)
    three.add_argument("--chinese")
    three.add_argument("--out", required=True)
    four = commands.add_parser("regions")
    four.add_argument("--admin1", required=True)
    four.add_argument("--out", required=True)
    args = parser.parse_args()
    {"select": select, "fetch-chinese": fetch_chinese, "build": build, "regions": regions}[args.command](args)


if __name__ == "__main__":
    main()
