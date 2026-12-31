#!/usr/bin/env python3
"""Makes the sample library for GR_LABTEST=promo: tools/promo_gallery.py FOLDER_OF_PHOTOS OUT
   OUT gets gr-shelf-roll (the photos, given only a date) and gr-shelf-state/lab.json (projects, albums, ratings and films)."""
import json, os, shutil, struct, sys
src, out = sys.argv[1:3]
R = "/tmp/gr-shelf-roll"
SETS = [ # project, first day, photos
 ("New York", "2026:03:14", ["Broadway", "Brooklyn", "Taxis", "Empire State", "Flatiron", "Midtown", "Central Park"]),
 ("Italian coast", "2026:05:22", ["Back street", "Shutters", "Manarola", "Sea steps", "Coast road", "Windmill"]),
 ("Mountains", "2026:08:09", ["Fjord", "Falls", "Castle", "Castle 2", "Valley", "Jetty", "Hoodoos"]),
 ("Still life", "2026:10:03", ["Desk", "Two cameras", "Kitchen table", "Flat white", "Strawberries", "Blue wall", "Lemons", "Letters"]),
 ("Animals", "2026:11:15", ["Bulldog", "Walrus", "Lioness"]),
 ("Iceland", "2026:12:26", ["Canyon", "Blue lagoon", "Defender", "Plane wreck", "Gullfoss", "Black sand", "Red church", "Waterfall"]),
]
LOOSE = [("Autumn pass", "2026:10:18"), ("Highland road", "2026:09:12"), ("Balloons", "2026:07:02"), ("Lighthouse", "2026:06:12")]
FILM = {"Broadway": "kodak_portra_400", "Brooklyn": "kodak_portra_400", "Midtown": "kodak_gold_200", "Flatiron": "kodak_kodachrome_64", "Central Park": "trix_400",
 "Back street": "kodak_gold_200", "Shutters": "kodak_portra_160", "Coast road": "kodak_portra_400", "Windmill": "kodak_ektachrome_100", "Fjord": "fujifilm_provia_100f", "Castle": "kodak_kodachrome_64",
 "Castle 2": "trix_400", "Valley": "kodak_ektar_100", "Jetty": "kodak_portra_400", "Hoodoos": "fujifilm_velvia_100", "Two cameras": "kodak_portra_800", "Lemons": "kodak_portra_160", "Lioness": "kodak_portra_400",
 "Bulldog": "hp5_plus", "Black sand": "tmax_100", "Defender": "fujifilm_pro_400h", "Plane wreck": "kodak_vision3_250d", "Waterfall": "fujifilm_provia_100f", "Canyon": "kodak_portra_400", "Red church": "fujifilm_pro_400h", "Highland road": "kodak_gold_200"}
STARS = {"Waterfall": 5, "Red church": 4, "Black sand": 5, "Plane wreck": 4, "Defender": 4, "Lioness": 5, "Two cameras": 4, "Strawberries": 3, "Jetty": 5, "Castle": 4, "Hoodoos": 4, "Shutters": 4, "Back street": 5, "Brooklyn": 5, "Flatiron": 4, "Balloons": 5, "Lighthouse": 3, "Windmill": 4, "Canyon": 3, "Flat white": 3}
FAVS = ["Waterfall", "Lioness", "Jetty", "Back street", "Brooklyn", "Balloons", "Black sand"]
WORDS = {"Iceland": ["Travel", "Landscape"], "New York": ["Travel", "City"], "Italian coast": ["Travel", "Street"], "Mountains": ["Landscape"], "Still life": ["Still life"], "Animals": ["Animals"]}
P = lambda n: f"{R}/{n}.jpg"

def dated(data, when):
    """A JPEG with whatever it said about itself replaced by a date."""
    ifd = lambda rows: struct.pack("<H", len(rows)) + b"".join(rows) + b"\0\0\0\0"
    exif = b"II*\0\x08\0\0\0" + ifd([struct.pack("<HHLL", 0x8769, 4, 1, 26)]) + ifd([struct.pack("<HHLL", 0x9003, 2, 20, 44)]) + when.encode() + b"\0"
    keep, i = [], 2
    while data[i] == 0xFF and data[i + 1] != 0xDA:
        n = struct.unpack(">H", data[i + 2:i + 4])[0]
        if data[i + 1] != 0xE1: keep.append(data[i:i + 2 + n])
        i += 2 + n
    app = b"Exif\0\0" + exif
    return b"\xff\xd8\xff\xe1" + struct.pack(">H", len(app) + 2) + app + b"".join(keep) + data[i:]

roll, state = f"{out}/gr-shelf-roll", f"{out}/gr-shelf-state"
for d in (roll, state): shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
def put(name, day, k):
    y, m, d = day.split(":")
    when = f"{y}:{m}:{int(d) + k // 3:02d} {9 + k * 4 % 11:02d}:{k * 17 % 60:02d}:00"
    source = f"{src}/{name}.jpg" if os.path.exists(f"{src}/{name}.jpg") else f"{src}/{name[:-2]}.jpg"
    open(f"{roll}/{name}.jpg", "wb").write(dated(open(source, "rb").read(), when))
groups, tags = [], []
for gi, (title, day, names) in enumerate(SETS):
    for k, n in enumerate(names):
        put(n, day, k)
        tags.append(dict(path=P(n), stars=STARS.get(n, 0), words=WORDS[title], caption=""))
    groups.append(dict(id=gi + 10, kind=1, name=title, photos=[P(n) for n in names], key=P({"Italian coast": "Back street", "Iceland": "Waterfall", "Mountains": "Jetty", "Still life": "Two cameras", "Animals": "Lioness", "New York": "Brooklyn"}[title])))
for n, day in LOOSE: put(n, day, 0); tags.append(dict(path=P(n), stars=STARS.get(n, 0), words=["Travel"], caption=""))
# Two rows of the same width: name, width over height.
wall, y = [], 0.0
for row in ([("Waterfall", 4 / 3), ("Black sand", 1.5), ("Defender", 0.75)], [("Blue lagoon", 0.791), ("Red church", 4 / 3), ("Plane wreck", 4 / 3), ("Canyon", 4 / 3)]):
    h, x = (1300 - 16 * (len(row) - 1)) / sum(a for _, a in row), 0.0
    for n, a in row: wall.append((n, x, y, h * a)); x += h * a + 16
    y += h + 16
groups.append(dict(id=33, kind=4, name="Iceland spread", photos=[P(n) for n, *_ in wall], lays=[dict(path=P(n), x=float(x), y=float(y), w=float(w)) for n, x, y, w in wall]))
some = lambda id, kind, name, names, within, **more: dict(id=id, kind=kind, name=name, photos=[P(n) for n in names], within=within, **more)
G = {g["id"]: g for g in groups}
for id, folder in {10: 20, 11: 20, 12: 20, 13: 21, 14: 21, 33: 15}.items(): G[id]["within"] = folder
G[10]["open"] = G[12]["open"] = False
# The panel lists each level in this order: a tree with some branches open and some closed.
groups = [G[15], some(34, 2, "Best of the trip", ["Waterfall", "Black sand", "Plane wreck", "Red church"], 15), G[33],
 some(20, 0, "Travel", [], 0), G[11], some(35, 2, "Back streets", ["Back street", "Shutters", "Sea steps"], 11), G[10], some(36, 2, "Towers", ["Empire State", "Flatiron", "Midtown"], 10), G[12], some(37, 2, "Castle, two ways", ["Castle", "Castle 2"], 12),
 some(21, 0, "Close to home", [], 0), G[14], G[13],
 some(30, 2, "Portfolio", [n for n in STARS if STARS[n] == 5], 0), some(32, 3, "On Portra", [], 0, query=dict(film="kodak_portra_400"))]
json.dump(dict(looks=[dict(path=P(n), look=dict(film=f)) for n, f in FILM.items()], favourites=[P(n) for n in FAVS], tags=tags, shelf=dict(groups=groups), view=1), open(f"{state}/lab.json", "w"))
