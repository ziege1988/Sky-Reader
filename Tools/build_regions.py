#!/usr/bin/env python3
"""Umrisse für den Größenvergleich bei Mondaufnahmen (Städte, Inseln, Länder).

Quelle: Natural Earth 1:10m (gemeinfrei), admin_0_countries und admin_1_states_provinces.
Aufruf: build_regions.py <admin1.geojson> <admin0.geojson> <ausgabe.json>
Jede Fläche wird um ihren Schwerpunkt in Kilometer umgerechnet (Ost = +x, Nord = +y),
vereinfacht (Douglas-Peucker) und mit Ost-West-Ausdehnung und Fläche gespeichert.
"""
import json, math, sys

# (Anzeigename, Art, Quelle, Land/Admin, Name in Natural Earth)
REGIONS = [
    ("Basel", "Stadt", "a1", "Switzerland", "Basel-Stadt"),
    ("Paris", "Stadt", "a1", "France", "Paris"),
    ("Liechtenstein", "Land", "a0", None, "Liechtenstein"),
    ("Malta", "Insel", "a0", None, "Malta"),
    ("Wien", "Stadt", "a1", "Austria", "Wien"),
    ("Bremen", "Stadt", "a1", "Germany", "Bremen"),
    ("Hamburg", "Stadt", "a1", "Germany", "Hamburg"),
    ("Berlin", "Stadt", "a1", "Germany", "Berlin"),
    ("Luxemburg", "Land", "a0", None, "Luxembourg"),
    ("Saarland", "Bundesland", "a1", "Germany", "Saarland"),
    ("Mallorca", "Insel", "a1", "Spain", "Baleares"),
    ("Hessen", "Bundesland", "a1", "Germany", "Hessen"),
    ("Schweiz", "Land", "a0", None, "Switzerland"),
    ("Bayern", "Bundesland", "a1", "Germany", "Bayern"),
    ("Österreich", "Land", "a0", None, "Austria"),
    ("Deutschland", "Land", "a0", None, "Germany"),
    ("Frankreich", "Land", "a0", None, "France"),
]


def largest_ring(geom):
    polys = geom["coordinates"] if geom["type"] == "MultiPolygon" else [geom["coordinates"]]
    def area(r):
        return abs(sum(r[i][0] * r[(i + 1) % len(r)][1] - r[(i + 1) % len(r)][0] * r[i][1] for i in range(len(r)))) / 2
    return max((p[0] for p in polys), key=area)


def simplify(ring, tol):
    """Geschlossenen Ring vereinfachen: am entferntesten Punkt teilen, beide Hälften einzeln vereinfachen."""
    pts = ring[:-1] if ring[0] == ring[-1] else ring[:]
    if len(pts) < 4:
        return pts
    far = max(range(len(pts)), key=lambda i: math.hypot(pts[i][0] - pts[0][0], pts[i][1] - pts[0][1]))
    a = simplify_open(pts[:far + 1], tol)
    b = simplify_open(pts[far:] + [pts[0]], tol)
    return a[:-1] + b[:-1]


def simplify_open(pts, tol):
    import sys
    sys.setrecursionlimit(10000)
    if len(pts) < 3:
        return pts
    def dp(a, b):
        (x1, y1), (x2, y2) = pts[a], pts[b]
        dx, dy = x2 - x1, y2 - y1
        L = math.hypot(dx, dy) or 1e-12
        best, idx = 0, None
        for i in range(a + 1, b):
            d = abs(dy * pts[i][0] - dx * pts[i][1] + x2 * y1 - y2 * x1) / L
            if d > best:
                best, idx = d, i
        if best > tol and idx is not None:
            return dp(a, idx)[:-1] + dp(idx, b)
        return [pts[a], pts[b]]
    return dp(0, len(pts) - 1)


def main():
    a1 = json.load(open(sys.argv[1]))["features"]
    a0 = json.load(open(sys.argv[2]))["features"]
    out = []
    for name, kind, src, admin, ne in REGIONS:
        if src == "a1":
            f = next(f for f in a1 if f["properties"].get("admin") == admin and f["properties"].get("name") == ne)
        else:
            f = next(f for f in a0 if f["properties"].get("ADMIN") == ne)
        ring = largest_ring(f["geometry"])
        lat0 = sum(p[1] for p in ring) / len(ring)
        lon0 = sum(p[0] for p in ring) / len(ring)
        kx = 111.32 * math.cos(math.radians(lat0))
        km = [((p[0] - lon0) * kx, (p[1] - lat0) * 110.57) for p in ring]
        xs = [p[0] for p in km]; ys = [p[1] for p in km]
        width, height = max(xs) - min(xs), max(ys) - min(ys)
        area = abs(sum(km[i][0] * km[(i + 1) % len(km)][1] - km[(i + 1) % len(km)][0] * km[i][1] for i in range(len(km)))) / 2
        cx, cy = (max(xs) + min(xs)) / 2, (max(ys) + min(ys)) / 2
        simple = simplify([(x - cx, y - cy) for x, y in km], max(width, height) / 220)
        out.append({"name": name, "kind": kind, "widthKm": round(width, 1), "heightKm": round(height, 1),
                    "areaKm2": round(area, 1), "points": [[round(x, 2), round(y, 2)] for x, y in simple]})
        print(f"{name:14s} {kind:11s} Ost-West {width:7.1f} km  Nord-Süd {height:7.1f} km  Fläche {area:9.0f} km²  {len(simple)} Punkte")
    out.sort(key=lambda r: r["widthKm"])
    json.dump({"source": "Natural Earth 1:10m (gemeinfrei)", "regions": out}, open(sys.argv[3], "w"), ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    main()
