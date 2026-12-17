"""bdmv-untertitel: wie bdmv-zwei-clips (Playlist 00000.mpls mit zwei Clips), dazu zwei PGS-Spuren
(PID 0x1200 `deu`, 0x1201 `eng`) in beiden Clips, eingetragen in der STN der Playlist und in den CLPI. Eine
Anzeige liegt im zweiten Clip, damit die Zeitbasis der Playlist (IN/OUT der PlayItems) geprueft wird.

Die `.sup` je Clip schreibt pgs.py (weisses Rechteck mit schwarzem Rand); ffmpeg kopiert sie mit `-copyts`
in die M2TS. Zeiten im Soll sind Sekunden ab Beginn der Playlist (wie die Kapitel).
"""

import json
import os
import subprocess

import bdmv
import pgs

NAME = "bdmv-untertitel"
SPUREN = [  # (Sprache in der Datei, B-Form, Anzeigen in Playlist-Zeit [(start, ende, (x, y, b, h))])
    ("deu", "ger", [(1.0, 2.0, (100, 900, 400, 60)), (7.0, 8.5, (700, 960, 300, 50))]),
    ("eng", "eng", [(4.0, 5.0, (200, 940, 320, 56))]),
]


def clipgrenzen():
    grenzen, t = [], 0.0
    for bilder in bdmv.CLIPS:
        d = bilder * bdmv.RATE[1] / bdmv.RATE[0]
        grenzen.append((t, t + d))
        t += d
    return grenzen


def erzeuge(ziel, tmp):
    bdmv.PG = []
    for i, (sprache, b, anzeigen) in enumerate(SPUREN):
        sups = []
        for k, (von, bis) in enumerate(clipgrenzen()):
            sup = os.path.join(tmp, "bdmv-untertitel-%d-%d.sup" % (i, k))
            pgs.schreibe_sup(sup, [(a - von, e - von, r) for a, e, r in anzeigen if von <= a < bis], 1920, 1080)
            sups.append(sup)
        bdmv.PG.append((sprache, b, sups))
    try:
        soll = bdmv.erzeuge(ziel, tmp, ordnername=NAME)
    finally:
        bdmv.PG = []
    soll["untertitel"] = [{"pid": bdmv.PG_PID + i, "format": "pgs", "sprache_datei": s, "sprache": b, "erzwungen": False,
                           "aufloesung": [1920, 1080],
                           "anzeigen": [{"start": a, "ende": e, "x": r[0], "y": r[1], "breite": r[2], "hoehe": r[3]}
                                        for a, e, r in anzeigen]}
                          for i, (s, b, anzeigen) in enumerate(SPUREN)]
    return soll


def pruefe(soll, ziel):
    fehler = bdmv.pruefe(soll, ziel)
    for clip in soll["playlists"][0]["clips"]:
        m2ts = os.path.join(ziel, soll["datei"], "BDMV", "STREAM", clip["clip"] + ".m2ts")
        aus = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", m2ts],
                             capture_output=True, text=True, check=False).stdout
        pids = sorted(int(s["id"], 16) for s in json.loads(aus or "{}").get("streams", [])
                      if s.get("codec_name") == "hdmv_pgs_subtitle")
        if pids != [u["pid"] for u in soll["untertitel"]]:
            fehler.append("%s: PGS-PIDs %s" % (clip["clip"], [hex(p) for p in pids]))
    return fehler
