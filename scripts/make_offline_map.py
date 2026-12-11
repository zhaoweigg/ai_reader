#!/usr/bin/env python3
"""Build Leaf's small offline atlas from Natural Earth v5.1.2 GeoJSON.

Use ne_50m_admin_0_countries_lakes.geojson and ne_50m_populated_places.geojson
from https://github.com/nvkelso/natural-earth-vector/tree/v5.1.2/geojson.
Natural Earth data is public domain: https://www.naturalearthdata.com/about/terms-of-use/.
Generate explicitly at development time. The app reads only the bundled result.
"""

import argparse
import json
from pathlib import Path


def distance_squared(point, start, end):
    dx, dy = end[0] - start[0], end[1] - start[1]
    length = dx * dx + dy * dy
    fraction = ((point[0] - start[0]) * dx + (point[1] - start[1]) * dy) / length if length else 0
    fraction = max(0, min(1, fraction))
    return (point[0] - start[0] - fraction * dx) ** 2 + (point[1] - start[1] - fraction * dy) ** 2


def simplify(points, tolerance=0.012):
    """Preserve short rings and simplify longer ones at world/country scale."""
    if len(points) <= 4:
        return points
    farthest = max(range(1, len(points) - 1), key=lambda index: distance_squared(points[index], points[0], points[-1]))
    if distance_squared(points[farthest], points[0], points[-1]) <= tolerance ** 2:
        return [points[0], points[-1]]
    return simplify(points[:farthest + 1], tolerance)[:-1] + simplify(points[farthest:], tolerance)


def pack_polygon(polygon):
    rings = []
    for ring in polygon:
        reduced = simplify(ring)
        distinct = {quantize(point) for point in reduced[:-1]}
        if len(distinct) < 3:
            reduced = ring
        ring = [component for point in reduced[:-1] for component in quantize(point)]
        if len(ring) >= 6:
            rings.append(ring)
    return rings


def quantize(point):
    return tuple(round(value * 1000) for value in point[:2])


def properties(feature):
    return {key.upper(): value for key, value in feature["properties"].items()}


def names(attributes):
    return [attributes["NAME"], attributes.get("NAME_ZH") or "", attributes.get("NAME_ZHT") or ""]


def countries(features):
    for feature in features:
        attributes = properties(feature)
        geometry = feature["geometry"]
        polygons = geometry["coordinates"]
        if geometry["type"] == "Polygon":
            polygons = [polygons]
        yield {"code": attributes["ADM0_A3"], "names": names(attributes),
               "polygons": [pack_polygon(polygon) for polygon in polygons]}


def cities(features):
    for feature in features:
        attributes = properties(feature)
        longitude, latitude = quantize(feature["geometry"]["coordinates"])
        yield {"code": attributes["ADM0_A3"], "names": names(attributes), "longitude": longitude,
               "latitude": latitude, "rank": attributes["SCALERANK"], "population": attributes["POP_MAX"]}


def features(path):
    return json.loads(path.read_text(encoding="utf-8"))["features"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("countries", type=Path)
    parser.add_argument("cities", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    data = {
        "countries": sorted(countries(features(args.countries)), key=lambda item: item["code"]),
        "cities": sorted(cities(features(args.cities)), key=lambda item: (item["rank"], -item["population"])),
    }
    args.output.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
