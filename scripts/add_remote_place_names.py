#!/usr/bin/env python3
"""Add names for remote country to Leaf's place names (LeafReader/Resources/Places/places.bin).

`make_place_names.py` builds the towns and neighbourhoods. This script reads the finished file
and appends to it, so every name already there stays exactly as it is:
- settlements of fewer than 500 people, or of unknown size, away from every listed town: the
  ones with a known population, the ones Wikidata knows, and elsewhere one every 20 km;
- national parks, national monuments and well-known reserves, as circles. In the United States
  and Australia, which publish their outlines, a park is covered by up to 16 circles inside its
  outline; elsewhere it is one circle at Wikidata's point with 64 % of its area (a circle of the
  whole area reaches too far past the boundary);
- for each 0.05° cell within 150 km of a GeoNames feature, the country and first-level division
  most of the five nearest features are in.

Sources, fetched at development time; the app reads only the bundled result:
- GeoNames allCountries.zip and admin1CodesASCII.txt (CC BY 4.0), as for make_place_names.py.
- Wikidata (CC0): how many wikis know a settlement or park, park points and areas, Chinese names.
- National Park Service boundaries (United States, public domain).
- Collaborative Australian Protected Areas Database, CAPAD 2024 (Commonwealth of Australia,
  CC BY 4.0; credited in Settings › Acknowledgments).

Needs numpy, scipy and opencc-python-reimplemented.

  python3 scripts/add_remote_place_names.py select --geonames allCountries.zip --places places.bin --work work
  python3 scripts/add_remote_place_names.py fetch --work work
  python3 scripts/add_remote_place_names.py build --places places.bin --admin1 admin1CodesASCII.txt \\
      --work work --out LeafReader/Resources/Places/places.bin

`--places` is the file make_place_names.py wrote, without these additions. The tile format is
described there; this script adds kind 2 (settlement) and kind 3 (park circle, whose population
is its radius in metres), and after the places u8 region count, then each region as 2 bytes
country code ("--" for none) and u32 name, then, when there are several, 100 × 100 u8 indexes
of the region of each cell, south to north and west to east.
"""

import argparse
import collections
import concurrent.futures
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

import numpy as np
from opencc import OpenCC
from scipy.ndimage import distance_transform_edt
from scipy.spatial import cKDTree

from make_place_names import COLUMNS, TILE, USER_AGENT, chinese_names

EARTH = 6371.0
CELLS = 20  # per degree
SETTLEMENT_CODES = {"PPL", "PPLL", "PPLF", "PPLS", "PPLR", "STLMT"}
NOT_A_SETTLEMENT = re.compile(r"historical|abandon|mobile home|trailer|\bruins?\b|former|\bcamp \d|subdivision|\(old\)|^[A-Z]?-?\d+$", re.I)
NPS = "https://services1.arcgis.com/fBc8EJBxQRMcHlei/arcgis/rest/services/NPS_Land_Resources_Division_Boundary_and_Tract_Data_Service/FeatureServer/2/query"
CAPAD = "https://gis.environment.gov.au/gispubmap/rest/services/ogc_services/CAPAD/FeatureServer/0/query"
# Ghost town, abandoned village, former settlement, archaeological site, ancient city, park.
GONE = "wd:Q74047 wd:Q350895 wd:Q22674925 wd:Q839954 wd:Q15661340 wd:Q19953632 wd:Q22698"
# National park, national monument (United States), nature reserve, protected area.
PARK_CLASSES = {"national": "Q46169", "monument": "Q893775", "reserve": "Q179049", "protected": "Q473972"}
# Kinds of protected area nobody would call the place they are in: European directives, whole
# farmed landscapes, forests, seas, and items that are a lake, mountain, island or museum.
NOT_A_PARK = set(
    "Q1191622 Q15069452 Q2463705 Q796174 Q23397 Q158454 Q4421 Q6576413 Q20354035 Q8502 Q23442 Q141112511 Q60534895 Q35509 Q612741 "
    "Q19683138 Q1818761 Q24194884 Q17377474 Q3575773 Q46831 Q27670147 Q1324355 Q170321 Q1367500 Q107691554 Q2624046 Q3079027 "
    "Q10395987 Q1185274 Q107992622 Q1258086 Q33837 Q9096832 Q33506 Q20290500 Q759882 Q11643861 Q53444003 Q30674761 Q1139892 "
    "Q107557544 Q54050 Q131681 Q5422193 Q21503788 Q2324919 Q839954 Q167346 Q22746 Q3423162 Q24255438 Q27995042 Q28777651 "
    "Q56344503 Q7315273".split())
NOT_A_PARK_NAME = re.compile(
    r"landscape|corridor|\btrail\b|routes|department|territory|indigenous|forest reserve|forest park|wetland|lagoon|\blakes? |lake$|delta|marine|"
    r"geopark|biosphere|integrated|river$|valley$|escarpment|naturpark|nature park|regional|conservation area|archipelago|seascape|\bcomplex\b|"
    r"garden|\bzoo|ecological station|municipality|national forest|heritage|\bbasin$|\bislands? and\b|grassland|sanctuaries|\bsea\b", re.I)
# Wikidata areas that are 10, 100 or 1,000 times too large: hectares entered as km².
WRONG_AREA = {
    10: ["Cordillera Azul", "Tatshenshini-Alsek", "Cuyabeno", "Shorian", "Glenveagh", "Neyyar", "Tarvagatai"],
    100: ["Serra da Estrela", "International Douro", "Montesinho", "Serras de Aire", "Alvão", "Médanos del Chaco", "Songnisan", "Byeonsan",
          "Las Hermosas", "Nino Konis", "Puracé", "Mae Yom", "Tatamá", "Küre Mountains", "Odaesan", "Farallones de Cali", "Okomu", "Mae Moei",
          "Gunung Maras", "Mount Gede", "Ben En", "Kay Rala", "Cerro Cora", "Djebel Aissa", "Laguna Blanca", "Endla", "Selva de Florencia",
          "Médanos de Coro", "Roztocze", "Mount Balatukan", "La Campana", "Mudeungsan", "Cueva de los Guácharos", "Telašćica", "Stołowe",
          "Than Sadet", "Mayon", "Bicol", "Niumi", "Doi Inthanon", "Mount Arayat", "Bulusan", "Aguas Turbias", "Connemara", "Ojców",
          "Minalungao", "Grande Colline", "Moyo Satonda"],
}
# Areas wrong in some other way, or mostly sea.
SKIPPED_PARKS = re.compile(
    r"^(Rinyirru|Tingo María|Castro Marim|Boquilobo|Karagöl|İğneada|Gyeryongsan|Komandorsky|Teluk Cend|Wakatobi|President Lincoln|Sohoton|"
    r"Balbalasang|Dongsha|Swain|Setonaikai|Cayos Miskitos|Galápagos Marine|Bothnian|Raet|Karimunjawa|Northern Velebit|Gayasan|Mirusha|"
    r"Mbéré|Fabricator|Tropical Rainforest|Three Parallel|Golden Mountains|Melville Bay|Sanjiangyuan|Alaska Maritime|Chott|Ilulissat|"
    r"Schleswig|Lower Saxon|Hamburg Wadden|Arrecife|Tubbataha|Kerama|Great Limpopo|Waterton-Glacier Int|Mana Pools National Park, Sapi)")
WORLD_PARK_REACH = 0.8  # of the radius of a circle with the park's area
LARGEST_CIRCLE = 60.0  # km; the app looks 60 km around for parks


def xyz(latitudes, longitudes):
    latitudes, longitudes = np.radians(latitudes), np.radians(longitudes)
    return np.c_[np.cos(latitudes) * np.cos(longitudes), np.cos(latitudes) * np.sin(longitudes), np.sin(latitudes)] * EARTH


def read_places(path):
    """The tiles of places.bin: key → (strings, raw place records)."""
    data = Path(path).read_bytes()
    assert data[:8] == b"LEAFPLC1"
    tiles = {}
    for index in range(struct.unpack_from("<I", data, 8)[0]):
        key, offset, length, _ = struct.unpack_from("<IIII", data, 12 + 16 * index)
        raw = zlib.decompress(data[offset:offset + length], -15)
        strings, at = [], 4
        for _ in range(struct.unpack_from("<I", raw, 0)[0]):
            size = struct.unpack_from("<H", raw, at)[0]
            strings.append(raw[at + 2:at + 2 + size].decode())
            at += 2 + size
        count = struct.unpack_from("<I", raw, at)[0]
        records = [struct.unpack_from("<iiIB2sBIIII", raw, at + 4 + 32 * i) for i in range(count)]
        tiles[key] = (strings, records)
        if any(record[3] > 1 for record in records):
            sys.exit(f"{path} already has the remote names; pass the file make_place_names.py wrote")
    return tiles


def towns_of(tiles):
    return [(r[0] / 1e5, r[1] / 1e5, r[2], strings[r[6]]) for strings, records in tiles.values() for r in records if r[3] == 0]


def town_margin(tree, reach, points):
    """How far each point is outside every town's reach (OfflinePlaceNamer.reach), in km."""
    distances, found = tree.query(points, k=8, workers=-1)
    return (distances - reach[found]).min(1)


# MARK: select

def select(args):
    work = Path(args.work)
    work.mkdir(parents=True, exist_ok=True)
    latitudes, longitudes, divisions, codes, rows = [], [], [], {}, []
    archive = zipfile.ZipFile(args.geonames)
    for line in archive.open("allCountries.txt"):
        r = line.rstrip(b"\n").split(b"\t")
        if r[8] and r[6] != b"U":
            latitudes.append(float(r[4]))
            longitudes.append(float(r[5]))
            divisions.append(codes.setdefault(f"{r[8].decode()}.{r[10].decode()}", len(codes)))
        if r[6] == b"P" and r[7].decode() in SETTLEMENT_CODES and int(r[14] or 0) < 500 and len(r[8]) == 2:
            name = r[1].decode()
            if not NOT_A_SETTLEMENT.search(name):
                rows.append((r[0].decode(), name, float(r[4]), float(r[5]), r[8].decode(), r[10].decode(), int(r[14] or 0)))
    np.savez(work / "features.npz", latitude=np.array(latitudes, "f4"), longitude=np.array(longitudes, "f4"), division=np.array(divisions, "i4"))
    (work / "divisions.json").write_text(json.dumps(list(codes)))
    towns = towns_of(read_places(args.places))
    tree = cKDTree(xyz([t[0] for t in towns], [t[1] for t in towns]))
    margin = town_margin(tree, town_reach(towns), xyz([r[2] for r in rows], [r[3] for r in rows]))
    with open(work / "candidates.tsv", "w", encoding="utf-8") as out:
        for row, outside in zip(rows, margin):
            if outside > (5 if row[6] else 15):
                out.write("\t".join(map(str, row)) + f"\t{outside:.1f}\n")


def town_reach(towns):
    return np.clip(1.5 * (np.maximum([t[2] for t in towns], 500) / 1000) ** 0.4, 1, 25)


# MARK: fetch

def download(url, parameters, accept="application/json"):
    for attempt in range(6):
        try:
            request = urllib.request.Request(url, data=urllib.parse.urlencode(parameters).encode(), headers={
                "User-Agent": USER_AGENT, "Accept": accept, "Content-Type": "application/x-www-form-urlencoded"})
            return urllib.request.urlopen(request, timeout=120).read().decode()
        except Exception as error:  # noqa: BLE001 - retry any network failure
            print("retry", error, file=sys.stderr, flush=True)
            time.sleep(8 * (attempt + 1))
    sys.exit(f"{url} failed")


def wikidata(query):
    """Rows of plain values from a SPARQL query."""
    def value(cell):
        if cell.startswith("<"):
            return cell.strip("<>").rsplit("/", 1)[1]
        quoted = re.match(r'"((?:[^"\\]|\\.)*)"', cell)
        return quoted[1].replace('\\"', '"') if quoted else cell
    lines = download("https://query.wikidata.org/sparql", {"query": query}, "text/tab-separated-values").split("\n")[1:]
    return [[value(cell) for cell in line.split("\t")] for line in lines if line]


CHINESE = "".join('OPTIONAL{?i rdfs:label ?%s FILTER(lang(?%s)="%s")} ' % (n, n, l) for n, l in (("hans", "zh-hans"), ("hant", "zh-hant"), ("zh", "zh")))


def fetch(args):
    work = Path(args.work)
    ids = [line.split("\t", 1)[0] for line in open(work / "candidates.tsv", encoding="utf-8")]

    def settlements(batch):
        return wikidata('SELECT ?g ?n ?en ?hans ?hant ?zh WHERE { VALUES ?g { %s } ?i wdt:P1566 ?g ; wikibase:sitelinks ?n . %s'
                        'OPTIONAL{?e schema:about ?i ; schema:isPartOf <https://en.wikipedia.org/> . BIND(1 AS ?en)} }'
                        % (" ".join(f'"{i}"' for i in batch), CHINESE))

    def parks(batch):
        return wikidata('SELECT ?i ?c ?a ?n ?t ?cc ?en ?hans ?hant ?zh WHERE { VALUES ?i { %s } ?i wdt:P625 ?c ; wikibase:sitelinks ?n ; '
                        'p:P2046/psn:P2046/wikibase:quantityAmount ?a ; wdt:P17/wdt:P297 ?cc ; wdt:P31 ?t . ?i rdfs:label ?en FILTER(lang(?en)="en") %s}'
                        % (" ".join("wd:" + i for i in batch), CHINESE))

    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        found = [row for rows in pool.map(settlements, [ids[i:i + 2000] for i in range(0, len(ids), 2000)]) for row in rows]
        (work / "settlements.json").write_text(json.dumps(found, ensure_ascii=False))
        gone = wikidata("SELECT DISTINCT ?g WHERE { VALUES ?t {%s} ?i wdt:P31 ?t ; wdt:P1566 ?g }" % GONE)
        (work / "gone.json").write_text(json.dumps([row[0] for row in gone]))
        classes = {}
        for name, root in PARK_CLASSES.items():
            for row in wikidata("SELECT DISTINCT ?i WHERE { ?i wdt:P31/wdt:P279* wd:%s ; wdt:P2046 [] ; wikibase:sitelinks ?n . FILTER(?n >= 3) }" % root):
                classes.setdefault(row[0], []).append(name)
        items = sorted(classes)
        found = [row for rows in pool.map(parks, [items[i:i + 400] for i in range(0, len(items), 400)]) for row in rows]
        (work / "parks.json").write_text(json.dumps([row + [classes[row[0]]] for row in found], ensure_ascii=False))

        geometry = {"outSR": 4326, "maxAllowableOffset": 0.005, "geometryPrecision": 4, "f": "json"}
        nps = json.loads(download(NPS, {"where": "1=1", "outFields": "UNIT_NAME,UNIT_TYPE", **geometry}))["features"]
        where = "GIS_AREA>=1500 AND TYPE LIKE '%National Park%'"
        objects = sorted(json.loads(download(CAPAD, {"where": where, "returnIdsOnly": "true", "f": "json"}))["objectIds"])
        capad = [feature for page in pool.map(
            lambda batch: json.loads(download(CAPAD, {"objectIds": ",".join(map(str, batch)), "outFields": "NAME,TYPE,STATE", **geometry}))["features"],
            [objects[i:i + 100] for i in range(0, len(objects), 100)]) for feature in page]
        outlines = outlined_parks(nps, capad)
        names = sorted({outline["name"] for outline in outlines})
        labels = [row for rows in pool.map(
            lambda batch: wikidata('SELECT ?name ?hans ?hant ?zh WHERE { VALUES ?name { %s } ?i rdfs:label ?name ; wdt:P31 ?t . %s}'
                                   % (" ".join(json.dumps(n) + "@en" for n in batch), CHINESE)),
            [names[i:i + 150] for i in range(0, len(names), 150)]) for row in rows]
        for outline in outlines:
            outline["chinese"] = next((row[1:4] for row in labels if row[0] == outline["name"] and any(row[1:4])), ["", "", ""])
        (work / "outlines.json").write_text(json.dumps(outlines, ensure_ascii=False))


def outlined_parks(nps, capad):
    kinds = {"National Parks", "National Monuments", "National Preserves", "National Recreation Areas", "National Seashores", "National Lakeshores",
             "National Reserves"}
    parks = {}
    for feature in nps:
        if feature["attributes"]["UNIT_TYPE"] in kinds and "Heritage" not in feature["attributes"]["UNIT_NAME"]:
            parks.setdefault(("US", feature["attributes"]["UNIT_NAME"].strip()), []).extend(feature["geometry"]["rings"])
    for feature in capad:
        name, kind = feature["attributes"]["NAME"].strip(), feature["attributes"]["TYPE"]
        if kind.startswith("National Park") and not re.search(r"\((?:No|Part|Addition)", name):
            if not re.search(r"park|reserve|area$", name, re.I):
                name += " National Park"
            parks.setdefault((feature["attributes"]["STATE"], name), []).extend(feature["geometry"]["rings"])
    return [{"country": "US" if state == "US" else "AU", "name": name, "rings": rings} for (state, name), rings in sorted(parks.items())]


# MARK: build

def circles(rings):
    """Up to 16 circles (latitude, longitude, km) that together fill an outline, and its area."""
    points = np.vstack([np.array(ring) for ring in rings])
    middle, scale = points[:, 1].mean(), 111.195
    shrink = math.cos(math.radians(middle))
    low, high = points.min(0), points.max(0)
    if high[0] - low[0] > 180:
        return [], 0
    size = max((high[0] - low[0]) * shrink, high[1] - low[1]) * scale
    step = max(0.12, size / 220)
    xs = np.arange(-2, (high[0] - low[0]) * shrink * scale / step + 3)
    ys = np.arange(-2, (high[1] - low[1]) * scale / step + 3)
    inside = np.zeros((len(ys), len(xs)), bool)
    for ring in rings:
        px = (np.array(ring)[:, 0] - low[0]) * shrink * scale / step + 2
        py = (np.array(ring)[:, 1] - low[1]) * scale / step + 2
        for x1, y1, x2, y2 in zip(px[:-1], py[:-1], px[1:], py[1:]):
            for row in range(max(0, math.ceil(min(y1, y2))), min(len(ys), math.ceil(max(y1, y2)))):
                inside[row, max(0, math.ceil(x1 + (row - y1) * (x2 - x1) / (y2 - y1))):] ^= True
    area = inside.sum() * step * step
    room = distance_transform_edt(inside)
    cells = np.argwhere(inside)
    if not len(cells):
        return [], area
    order = np.argsort(-room[inside])
    chosen = cells[np.unique(np.r_[order[:60], np.linspace(0, len(cells) - 1, 400).astype(int)])] if len(cells) > 460 else cells
    radii = np.minimum(room[chosen[:, 0], chosen[:, 1]] * 1.05 + 0.5, LARGEST_CIRCLE / step)
    sample = cells[:: max(1, len(cells) // 6000)]
    covers = ((sample[None, :, 0] - chosen[:, None, 0]) ** 2 + (sample[None, :, 1] - chosen[:, None, 1]) ** 2) <= radii[:, None] ** 2
    left, result = np.ones(len(sample), bool), []
    while len(result) < 16 and left.mean() > 0.06:
        gain = (covers & left).sum(1)
        best = gain.argmax()
        if gain[best] < 0.012 * len(sample) and result:
            break
        y, x = chosen[best]
        result.append((low[1] + (y - 2) * step / scale, low[0] + (x - 2) * step / scale / shrink, radii[best] * step))
        left &= ~covers[best]
    return result, area


simplify, traditionalize = OpenCC("t2s"), OpenCC("s2t")


def chinese(values):
    """The Simplified and Traditional names, one converted from the other when Wikidata has only one."""
    if not any(values):
        return "", ""
    # Some labels carry the title of a wiki page: "Silver Lake (Oregon)".
    values = [re.sub(r"\s*[(（][^()（）]*[)）]$", "", value) for value in values]
    simplified, traditional = chinese_names({key: value for key, value in zip(("hans", "hant", "zh"), values) if value})
    # A "zh" label, and now and then a "zh-hans" one, is written in Traditional characters.
    if not traditional and simplify.convert(simplified) != simplified:
        traditional = simplified
    simplified = simplify.convert(simplified or traditional)
    return simplified, traditional or traditionalize.convert(simplified)


def parks_of(work, country_at):
    """Every park circle: latitude, longitude, km, name, Simplified, Traditional."""
    result, covered = [], []
    outlines = json.loads((work / "outlines.json").read_text())
    with concurrent.futures.ProcessPoolExecutor() as pool:
        shapes = list(pool.map(circles, [outline["rings"] for outline in outlines], chunksize=8))
    for outline, (found, area) in zip(outlines, shapes):
        if area < 3:
            continue
        names = chinese(outline["chinese"])
        result += [(latitude, longitude, radius, outline["name"], *names) for latitude, longitude, radius in found]
        covered.append(outline["name"])
    items = {}
    for identifier, point, area, wikis, kind, country, english, hans, hant, zh, classes in json.loads((work / "parks.json").read_text()):
        at = re.search(r"Point\(([-\d.eE]+) ([-\d.eE]+)\)", point)
        if at:
            item = items.setdefault(identifier, dict(at=(float(at[2]), float(at[1])), wikis=int(wikis), kinds=set(), areas=set(), countries=set(),
                                                     name=english, chinese=(hans, hant, zh), classes=classes))
            item["kinds"].add(kind)
            item["countries"].add(country)
            item["areas"].add(float(area) / 1e6)
    names = set()
    for item in sorted(items.values(), key=lambda item: -item["wikis"]):
        name, areas = item["name"], sorted(area for area in item["areas"] if area > 1)
        if not areas or item["countries"] & {"US", "AU"} and set(item["classes"]) & {"national", "monument"} or item["countries"] == {"AU"}:
            continue
        area = areas[0] if areas[-1] <= 3 * areas[0] else areas[len(areas) // 2]
        national = "national" in item["classes"]
        if not re.match(r"^[ -ɏḀ-ỿ’‘ʻʼ–—“”]+$", name) or NOT_A_PARK_NAME.search(name) or SKIPPED_PARKS.search(name):
            continue
        if national and (item["wikis"] < 6 or area < 20 or item["kinds"] & {"Q27670147", "Q1367500", "Q1185274"}):
            continue
        if not national and (item["wikis"] < 7 or area < 100 or item["kinds"] & NOT_A_PARK):
            continue
        for factor, wrong in WRONG_AREA.items():
            if any(name.startswith(start) for start in wrong):
                area /= factor
        latitude, longitude = item["at"]
        if (name, country_at(latitude, longitude)) in names:
            continue
        names.add((name, country_at(latitude, longitude)))
        reach = WORLD_PARK_REACH * math.sqrt(area / math.pi)
        spots = [(latitude, longitude, reach)]
        if reach > LARGEST_CIRCLE:  # cover it with circles the app can find
            spots, gap = [], LARGEST_CIRCLE * 1.6
            for row in range(-9, 10):
                for column in range(-9, 10):
                    y, x = row * gap * math.sqrt(3) / 2, (column + (row % 2) / 2) * gap
                    if math.hypot(x, y) + LARGEST_CIRCLE * 0.6 <= reach:
                        north = latitude + y / 111.195
                        spots.append((north, longitude + x / 111.195 / math.cos(math.radians(north)), LARGEST_CIRCLE))
        result += [(*spot, name, *chinese(item["chinese"])) for spot in spots]
    print(f"{len(covered)} parks with outlines, {len(names)} by their area, {len(result)} circles", file=sys.stderr)
    return result


def region_grid(work):
    """The division most of the five nearest features are in, for each cell; -1 far out at sea."""
    data = np.load(work / "features.npz")
    latitude, longitude, division = data["latitude"], data["longitude"], data["division"]
    fine = ((np.floor((latitude + 90) * 100)).astype("i8") * 36000 + np.floor((longitude + 180) * 100).astype("i8") % 36000) * 6000 + division
    _, first = np.unique(fine, return_index=True)
    division = division[first]
    tree = cKDTree(xyz(latitude[first], longitude[first]))
    grid = np.full((180 * CELLS, 360 * CELLS), -1, "i2")
    centres = (np.arange(CELLS) + 0.5) / CELLS

    def band(row):
        ys, xs = np.meshgrid(row - 90 + centres, (np.arange(360 * CELLS) + 0.5) / CELLS - 180, indexing="ij")
        for part in range(0, 360 * CELLS, 60 * CELLS):
            y, x = ys[:, part:part + 60 * CELLS], xs[:, part:part + 60 * CELLS]
            distance, found = tree.query(xyz(y.ravel(), x.ravel()), k=5, distance_upper_bound=150)
            near = np.where(np.isinf(distance), -1, division[np.minimum(found, len(division) - 1)])
            votes = ((near[:, :, None] == near[:, None, :]) & (near[:, :, None] >= 0)).sum(2) - np.arange(5) * 0.1
            best = near[np.arange(len(near)), votes.argmax(1)]
            best[np.isinf(distance[:, 0])] = -1
            grid[row * CELLS:(row + 1) * CELLS, part:part + 60 * CELLS] = best.reshape(y.shape)

    with concurrent.futures.ThreadPoolExecutor() as pool:
        list(pool.map(band, range(180)))
    return grid


def thin(points, order, spacing, taken):
    """The points of `order`, first come first kept, that are `spacing` km from every one kept."""
    kept = []
    for index in order:
        cell = tuple((points[index] // spacing).astype(int))
        around = (taken.get((cell[0] + a, cell[1] + b, cell[2] + c), ()) for a in (-1, 0, 1) for b in (-1, 0, 1) for c in (-1, 0, 1))
        if all(((other - points[index]) ** 2).sum() >= spacing ** 2 for group in around for other in group):
            taken.setdefault(cell, []).append(points[index])
            kept.append(index)
    return kept


def settlements_of(work, towns):
    rows = [line.rstrip("\n").split("\t") for line in open(work / "candidates.tsv", encoding="utf-8")]
    gone = set(json.loads((work / "gone.json").read_text()))
    known = {}
    for identifier, wikis, english, *names in json.loads((work / "settlements.json").read_text()):
        if identifier not in known or int(wikis) > known[identifier][0]:
            known[identifier] = (int(wikis), bool(english), names)
    points = xyz([float(r[2]) for r in rows], [float(r[3]) for r in rows])
    town_tree = cKDTree(xyz([t[0] for t in towns], [t[1] for t in towns]))
    _, nearest = town_tree.query(points, k=3, workers=-1)
    usable = [i for i, row in enumerate(rows) if row[0] not in gone and all(towns[j][3].lower() != row[1].lower() for j in nearest[i])]
    unknown = (0, False, ["", "", ""])
    rank = lambda i: (-int(rows[i][6]), -known.get(rows[i][0], unknown)[0], -float(rows[i][7]), rows[i][0])  # noqa: E731
    sure = [i for i in usable if int(rows[i][6]) or known.get(rows[i][0], unknown)[1] or known.get(rows[i][0], unknown)[0] >= 3]
    taken = {}
    kept = thin(points, sorted(sure, key=rank), 2.5, taken)
    spread = {}
    for index in kept:
        spread.setdefault(tuple((points[index] // 20).astype(int)), []).append(points[index])
    rest = set(usable) - set(sure)
    others = thin(points, sorted((i for i in rest if float(rows[i][7]) > 25), key=rank), 20, spread)
    print(f"{len(kept)} settlements with a population or a Wikidata entry, {len(others)} others", file=sys.stderr)
    return [(float(r[2]), float(r[3]), int(r[6]), r[4], r[5], r[1], *chinese(known.get(r[0], unknown)[2]))
            for r in (rows[i] for i in kept + others)]


def build(args):
    work = Path(args.work)
    tiles = read_places(args.places)
    division_names = {}
    for line in open(args.admin1, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        division_names[parts[0]] = parts[1]
    divisions = json.loads((work / "divisions.json").read_text())
    grid = region_grid(work)

    def division_at(latitude, longitude):
        found = grid[min(int((latitude + 90) * CELLS), 180 * CELLS - 1), int((longitude + 180) % 360 * CELLS) % (360 * CELLS)]
        return divisions[found] if found >= 0 else None

    towns = towns_of(tiles)
    added = collections.defaultdict(list)

    def add(latitude, longitude, *record):
        longitude = (longitude + 180) % 360 - 180
        if -90 < latitude < 90:
            added[int((latitude + 90) // TILE) * COLUMNS + int((longitude + 180) // TILE)].append((round(latitude * 1e5), round(longitude * 1e5), *record))

    for latitude, longitude, population, country, admin, name, simplified, traditional in settlements_of(work, towns):
        add(latitude, longitude, population, 2, country, name, simplified, traditional, division_names.get(f"{country}.{admin}", ""))
    country_at = lambda latitude, longitude: (division_at(latitude, longitude) or "").split(".")[0]  # noqa: E731
    for latitude, longitude, radius, name, simplified, traditional in parks_of(work, country_at):
        division = division_at(latitude, (longitude + 180) % 360 - 180)
        if division:
            add(latitude, longitude, round(radius * 1000), 3, division.split(".")[0], name, simplified, traditional, division_names.get(division, ""))

    sizes = collections.Counter()
    blobs = []
    for key in range(180 // TILE * COLUMNS):
        strings, records = tiles.get(key, ([""], []))
        strings, index = list(strings), {text: i for i, text in enumerate(strings)}

        def ref(text):
            if text not in index:
                index[text] = len(strings)
                strings.append(text)
            return index[text]

        body = b"".join(struct.pack("<iiIB2sBIIII", *record) for record in records)
        new = sorted(added.get(key, []), key=lambda r: (r[3], -r[2], r[5], r[0], r[1]))
        for latitude, longitude, population, kind, country, name, simplified, traditional, region in new:
            body += struct.pack("<iiIB2sBIIII", latitude, longitude, population, kind, country.encode("ascii"), 0,
                                ref(name), ref(simplified), ref(traditional), ref(region))
            sizes[kind] += 1
        row, column, side = key // COLUMNS, key % COLUMNS, TILE * CELLS
        cells = grid[row * side:(row + 1) * side, column * side:(column + 1) * side]
        found, indexes = np.unique(cells, return_inverse=True)
        if not records and not new and (found == -1).all():
            continue
        assert len(found) < 256
        regions = struct.pack("<B", len(found))
        for division in found:
            code = divisions[division] if division >= 0 else "--."
            regions += code.split(".")[0].encode("ascii") + struct.pack("<I", ref(division_names.get(code, "")))
        if len(found) > 1:
            regions += indexes.astype("u1").tobytes()
        raw = bytearray(struct.pack("<I", len(strings)))
        for text in strings:
            encoded = text.encode("utf-8")[:65535]
            raw += struct.pack("<H", len(encoded)) + encoded
        raw += struct.pack("<I", len(records) + len(new)) + body + regions
        compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
        blobs.append((key, compressor.compress(bytes(raw)) + compressor.flush(), len(raw)))
    header, body = bytearray(b"LEAFPLC1" + struct.pack("<I", len(blobs))), bytearray()
    for key, blob, length in blobs:
        header += struct.pack("<IIII", key, 12 + 16 * len(blobs) + len(body), len(blob), length)
        body += blob
    Path(args.out).write_bytes(bytes(header + body))
    print(f"added {sizes[2]} settlements and {sizes[3]} park circles; {len(blobs)} tiles, {len(header) + len(body):,} bytes", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name, needs in (("select", ["geonames", "places"]), ("fetch", []), ("build", ["places", "admin1", "out"])):
        command = commands.add_parser(name)
        for option in ["work", *needs]:
            command.add_argument("--" + option, required=True)
    args = parser.parse_args()
    {"select": select, "fetch": fetch, "build": build}[args.command](args)


if __name__ == "__main__":
    main()
