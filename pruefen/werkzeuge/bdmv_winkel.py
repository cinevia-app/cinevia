"""bdmv-winkel: wie bdmv-untertitel (Playlist 00000.mpls mit zwei Clips, PGS `deu`), aber das zweite PlayItem hat
zwei Winkel (Server-Sitzung 28, Auftrag 22 Punkt 3): Winkel 1 ist Clip 00001 wie gehabt, Winkel 2 der eigene Clip
00002 mit denselben Zeiten, dem Bildzaehler ab 1144 statt 144 und der Anzeige an anderer Stelle. Das PlayItem
traegt is_multi_angle und den Winkelblock vor der STN (libbluray mpls_parse.c).

Soll fuer den Server: Titelstrom, HLS, Kapitel und Untertitel aus dem Strom nehmen Winkel 1, also dieselben
Werte wie bdmv-untertitel mit einer Spur.
"""

import json
import os
import subprocess

import bdmv
import bdmv_untertitel
import pgs

NAME = "bdmv-winkel"
WINKEL2_VERSATZ = 1000
SPUREN = [("deu", "ger", [(1.0, 2.0, (100, 900, 400, 60)), (7.0, 8.5, (700, 960, 300, 50))])]
ANZEIGEN_W2 = [(7.0, 8.5, (60, 80, 300, 50))]


def erzeuge(ziel, tmp):
    grenzen = bdmv_untertitel.clipgrenzen()
    bdmv.PG = []
    for i, (sprache, b, anzeigen) in enumerate(SPUREN):
        sups = []
        for k, (von, bis) in enumerate(grenzen):
            sup = os.path.join(tmp, "bdmv-winkel-%d-%d.sup" % (i, k))
            pgs.schreibe_sup(sup, [(a - von, e - von, r) for a, e, r in anzeigen if von <= a < bis], 1920, 1080)
            sups.append(sup)
        bdmv.PG.append((sprache, b, sups))
    von, bis = grenzen[1]
    w2 = os.path.join(tmp, "bdmv-winkel-w2.sup")
    pgs.schreibe_sup(w2, [(a - von, e - von, r) for a, e, r in ANZEIGEN_W2], 1920, 1080)
    bdmv.WINKEL = {1: [(WINKEL2_VERSATZ, [w2])]}
    try:
        soll = bdmv.erzeuge(ziel, tmp, ordnername=NAME)
    finally:
        bdmv.PG = []
        bdmv.WINKEL = {}
    soll["untertitel"] = [{"pid": bdmv.PG_PID + i, "format": "pgs", "sprache_datei": s, "sprache": b, "erzwungen": False,
                           "aufloesung": [1920, 1080],
                           "anzeigen": [{"start": a, "ende": e, "x": r[0], "y": r[1], "breite": r[2], "hoehe": r[3]}
                                        for a, e, r in anzeigen]}
                          for i, (s, b, anzeigen) in enumerate(SPUREN)]
    return soll


def winkel_der_items(d):
    """Je PlayItem die Clips der Winkel 2 ff. (wie der Kern: is_multi_angle, Zahl, je Winkel 10 Bytes)."""
    import struct
    pl = struct.unpack(">I", d[8:12])[0]
    n = struct.unpack(">H", d[pl + 6:pl + 8])[0]
    p, aus = pl + 10, []
    for _ in range(n):
        laenge = struct.unpack(">H", d[p:p + 2])[0]
        b = p + 2
        clips = []
        if struct.unpack(">H", d[b + 9:b + 11])[0] & 0x10:
            for w in range(d[b + 32] - 1):
                clips.append(d[b + 34 + 10 * w:b + 39 + 10 * w].decode())
        aus.append(clips)
        p = b + laenge
    return aus


def pruefe(soll, ziel):
    import testmedien as tm
    fehler = bdmv.pruefe(soll, ziel)
    stream = os.path.join(ziel, soll["datei"], "BDMV", "STREAM")
    with open(os.path.join(ziel, soll["datei"], "BDMV", "PLAYLIST", "00000.mpls"), "rb") as f:
        winkel = winkel_der_items(f.read())
    soll_winkel = [[w["clip"] for w in c.get("winkel", [])] for c in soll["playlists"][0]["clips"]]
    if winkel != soll_winkel:
        fehler.append("Winkel der PlayItems %s statt %s" % (winkel, soll_winkel))
    for c in soll["playlists"][0]["clips"]:
        for w in c.get("winkel", []):
            m2ts = os.path.join(stream, w["clip"] + ".m2ts")
            z = [o for o, _, _ in tm.alle_zaehler(m2ts, soll["video"]["zaehler"], 8)]
            if z != list(range(w["erstes_bild"], w["erstes_bild"] + c["bilder"])):
                fehler.append("Winkel-Clip %s: Zaehler %s..." % (w["clip"], z[:3]))
            aus = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", m2ts],
                                 capture_output=True, text=True, check=False).stdout
            if not any(s.get("codec_name") == "hdmv_pgs_subtitle" for s in json.loads(aus or "{}").get("streams", [])):
                fehler.append("Winkel-Clip %s: kein PGS" % w["clip"])
    return fehler
