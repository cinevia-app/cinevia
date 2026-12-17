"""dvd-pal-untertitel: wie dvd-pal-zwei-kapitel (ein Titel, zwei Kapitel, zwei Tonspuren), dazu zwei
DVD-Bilduntertitel (dvdsub, Unterstrom 0x20 `de` und 0x21 `en`) mit Palette in der PGC und Attributen in der
VTSI. Eine Anzeige liegt in der zweiten Zelle, damit die Zeitbasis ueber die Zellgrenze geprueft wird.

Die Anzeigen kommen aus einer `.sup` (pgs.py), ffmpeg kodiert sie als dvdsub: weisses Rechteck mit
schwarzem Rand, Hintergrund durchsichtig. Zeiten im Soll sind Sekunden ab Titelbeginn (wie die Kapitel).
"""

import json
import os
import subprocess

import dvd
import pgs

NAME = "dvd-pal-untertitel"
SPUREN = [  # (Sprache in der IFO, B-Form, Anzeigen [(start, ende, (x, y, b, h))])
    ("de", "ger", [(1.0, 2.5, (100, 460, 200, 40)), (6.5, 8.0, (300, 500, 120, 30))]),
    ("en", "eng", [(3.0, 4.0, (200, 480, 160, 36))]),
]


def erzeuge(ziel, tmp):
    dvd.UNTERTITEL = []
    for i, (sprache, b, anzeigen) in enumerate(SPUREN):
        sup = os.path.join(tmp, "dvd-untertitel-%d.sup" % i)
        pgs.schreibe_sup(sup, anzeigen, 720, 576)
        dvd.UNTERTITEL.append((sprache, b, sup))
    try:
        soll = dvd.erzeuge(ziel, tmp, name=NAME)
    finally:
        dvd.UNTERTITEL = []
    soll["untertitel"] = [{"kennung": 0x20 + i, "format": "vobsub", "sprache_datei": s, "sprache": b, "erzwungen": False,
                           "aufloesung": [720, 576],
                           "anzeigen": [{"start": a, "ende": e, "x": r[0], "y": r[1], "breite": r[2], "hoehe": r[3]}
                                        for a, e, r in anzeigen]}
                          for i, (s, b, anzeigen) in enumerate(SPUREN)]
    return soll


def pruefe(soll, ziel):
    fehler = dvd.pruefe(soll, ziel)
    vob = os.path.join(ziel, soll["datei"], "VIDEO_TS", "VTS_01_1.VOB")
    aus = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", vob],
                         capture_output=True, text=True, check=False).stdout
    ids = sorted(int(s["id"], 16) for s in json.loads(aus or "{}").get("streams", []) if s.get("codec_name") == "dvd_subtitle")
    if ids != [u["kennung"] for u in soll["untertitel"]]:
        fehler.append("dvdsub-Stroeme %s statt %s" % ([hex(i) for i in ids], [hex(u["kennung"]) for u in soll["untertitel"]]))
    return fehler
