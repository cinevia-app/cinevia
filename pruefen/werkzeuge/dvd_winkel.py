"""dvd-pal-winkel: wie dvd-pal-untertitel (ein Titel, 250 Bilder, zwei Kapitel, Ton, VobSub `de`), aber Kapitel 2
(Bild 150 bis 249) ist ein Winkelblock mit zwei Winkeln (Server-Sitzung 28, Auftrag 22 Punkt 3).

Winkel 1 zeigt die Bilder 150 bis 249 wie die anderen DVDs, Winkel 2 dieselbe Zeit mit dem Bildzaehler ab 1150
und einer Anzeige an anderer Stelle. Der Winkelteil liegt verschachtelt im VOB: je zwei VOBUs eine ILVU, die ILVUs
der beiden Winkel abwechselnd (W1, W2, W1, W2, ...). Jedes NAV-Paket traegt in der DSI, was ein Abspieler
braucht (Feldlagen wie libdvdread nav_types.h): NV_PCK_LBN, VOBU_EA, SML_PBI mit Kategorie (ILVU, Anfang und
Ende der Einheit), ILVU_EA, NXT_ILVU_SA und NXT_ILVU_SIZE, dazu SML_AGLI je Winkel. Die Zellen 2 und 3 sind
der Winkelblock (Blocktyp 1, erste und letzte, nahtlos, verschachtelt, nahtloser Winkelwechsel) mit C_FILVU_EA.

Soll fuer den Server: der Titelstrom ist Zelle 1 und die ILVUs von Winkel 1 hintereinander (Zaehler 0 bis 249),
die Untertitel aus dem Strom die Anzeigen von Winkel 1 mit Zeiten ab Titelbeginn, die Kapitel bei 0 und 6 s.
"""

import hashlib
import json
import os
import struct
import subprocess
import tempfile

import dvd
import pgs
import testmedien as tm

NAME = "dvd-pal-winkel"
SEKTOR = dvd.SEKTOR
ILVU_VOBUS = 2
WINKEL2_ZAEHLER = 1000
# Untertitel `de`: eine Anzeige in Zelle 1, eine im Winkelblock; Winkel 2 zeigt sie woanders
ANZEIGEN = [(1.0, 2.5, (100, 460, 200, 40)), (7.0, 8.0, (300, 500, 120, 30))]
ANZEIGEN_W2 = [(1.0, 2.5, (100, 460, 200, 40)), (7.0, 8.0, (60, 80, 120, 30))]


def dsi_lage(d, o):
    """Byte der DSI-Daten im NAV-Sektor ab o (PES 0xBF mit Unterstrom 1), sonst None."""
    i = o + 14 + (d[o + 13] & 7)
    while i + 7 <= o + SEKTOR and d[i:i + 3] == b"\x00\x00\x01":
        n = struct.unpack(">H", d[i + 4:i + 6])[0]
        if d[i + 3] == 0xBF and d[i + 6] == 1:
            return i + 7
        i += 6 + n
    return None


def vobu_bloecke(d, vobus, n):
    """[(erster Sektor, Sektoren)] je VOBU."""
    starts = [s for s, _ in vobus] + [n]
    return [(a, b - a) for a, b in zip(starts, starts[1:])]


def erzeuge(ziel, tmp):
    ordner = os.path.join(ziel, NAME, "VIDEO_TS")
    os.makedirs(ordner, exist_ok=True)
    stroeme = []
    for k, (anzeigen, start) in enumerate([(ANZEIGEN, 0), (ANZEIGEN_W2, WINKEL2_ZAEHLER)]):
        sup = os.path.join(tmp, "dvd-winkel-%d.sup" % k)
        pgs.schreibe_sup(sup, anzeigen, 720, 576)
        dvd.UNTERTITEL = [("de", "ger", sup)]
        try:
            pfad = os.path.join(tmp, "winkel-%d.vob" % k)
            dvd.erzeuge_vob(pfad, start=start)
        finally:
            dvd.UNTERTITEL = []
        with open(pfad, "rb") as f:
            d = f.read()
        vobus, n = dvd.lies_vob(pfad)
        stroeme.append((d, vobus, n))
    (d1, v1, n1), (d2, v2, n2) = stroeme
    null = v1[0][1]
    grenze = null + dvd.KAPITEL_BILD[1] * 90000 // 25
    i1 = next(i for i, (_, p) in enumerate(v1) if p == grenze)
    i2 = next((i for i, (_, p) in enumerate(v2) if p == grenze), None)
    if i2 is None or [p for _, p in v1[i1:]] != [p for _, p in v2[i2:]]:
        raise SystemExit("Winkel 2 hat andere VOBU-Grenzen als Winkel 1")
    b1, b2 = vobu_bloecke(d1, v1, n1), vobu_bloecke(d2, v2, n2)
    # Zelle 1 aus Winkel 1, dann ILVUs abwechselnd
    aus = bytearray()
    neue_vobus = []          # [(neuer Sektor, pts, winkel oder 0, ilvu-Nummer, Sektoren)]
    for (s, laenge), (_, pts) in zip(b1[:i1], v1[:i1]):
        neue_vobus.append((len(aus) // SEKTOR, pts, 0, -1, laenge))
        aus += d1[s * SEKTOR:(s + laenge) * SEKTOR]
    winkel_vobus = len(v1) - i1
    ilvus = [list(range(i, min(i + ILVU_VOBUS, winkel_vobus))) for i in range(0, winkel_vobus, ILVU_VOBUS)]
    lage = {}                # (winkel, ilvu) -> (erster Sektor, Sektoren)
    for u, gruppe in enumerate(ilvus):
        for w, (d, b, v, i0) in enumerate([(d1, b1, v1, i1), (d2, b2, v2, i2)], start=1):
            anfang = len(aus) // SEKTOR
            for j in gruppe:
                s, laenge = b[i0 + j]
                neue_vobus.append((len(aus) // SEKTOR, v[i0 + j][1], w, u, laenge))
                aus += d[s * SEKTOR:(s + laenge) * SEKTOR]
            lage[(w, u)] = (anfang, len(aus) // SEKTOR - anfang)
    n = len(aus) // SEKTOR
    # DSI je NAV-Paket
    for sektor, _, w, u, laenge in neue_vobus:
        o = sektor * SEKTOR
        q = dsi_lage(aus, o)
        if q is None:
            raise SystemExit("keine DSI im NAV-Paket bei Sektor %d" % sektor)
        dvd.setze(aus, q + 4, struct.pack(">II", sektor, laenge - 1))          # NV_PCK_LBN, VOBU_EA
        if w == 0:
            continue
        anfang, groesse = lage[(w, u)]
        erste = sektor == anfang
        letzte = sektor + laenge == anfang + groesse
        kategorie = 0x4000 | (0x2000 if erste else 0) | (0x1000 if letzte else 0)
        naechste = lage.get((w, u + 1))
        nxt = (naechste[0] - sektor, naechste[1]) if naechste else (0x7FFFFFFF, 0)
        dvd.setze(aus, q + 32, struct.pack(">HIIH", kategorie, anfang + groesse - 1 - sektor, nxt[0], nxt[1]))
        for k in (1, 2):    # SML_AGLI: naechste ILVU je Winkel
            z = lage.get((k, u + 1))
            dvd.setze(aus, q + 180 + 6 * (k - 1), struct.pack(">IH", (z[0] - sektor) if z else 0x7FFFFFFF, z[1] if z else 0))
    with open(os.path.join(ordner, "VTS_01_1.VOB"), "wb") as f:
        f.write(aus)
    # Zellen: 1 normal, 2 und 3 der Winkelblock
    erste1, letzte1 = lage[(1, 0)], lage[(1, len(ilvus) - 1)]
    erste2, letzte2 = lage[(2, 0)], lage[(2, len(ilvus) - 1)]
    vobu_w = lambda w: [s for s, _, x, _, _ in neue_vobus if x == w]
    bilder2 = dvd.BILDER - dvd.KAPITEL_BILD[1]
    zellen = [
        (dvd.KAPITEL_BILD[1], 0, vobu_w(0)[-1], vobu_w(0)[-1] + neue_vobus[i1 - 1][4] - 1),
        (bilder2, erste1[0], vobu_w(1)[-1], letzte1[0] + letzte1[1] - 1, 0x5D, erste1[0] + erste1[1] - 1),
        (bilder2, erste2[0], vobu_w(2)[-1], letzte2[0] + letzte2[1] - 1, 0xDD, erste2[0] + erste2[1] - 1),
    ]
    dvd.UNTERTITEL = [("de", "ger", None)]
    try:
        dvd.schreibe_vts(ordner, n, [(s, p) for s, p, _, _, _ in sorted(neue_vobus)], zellen, programme=[1, 2])
    finally:
        dvd.UNTERTITEL = []
    dvd.schreibe_vmg(ordner, winkel=2)
    dauer = dvd.BILDER / 25
    st = tm.Streifen(720, 576)
    return {
        "name": NAME, "datei": NAME, "container": "video_ts", "dauer": dauer,
        "titel": [{"nummer": 1, "titelsatz": 1, "kapitel": 2, "winkel": 2, "dauer": dauer,
                   "zellen": [{"zelle": i + 1, "bilder": z[0], "erster_sektor": z[1], "letzter_sektor": z[3],
                               "winkel": [0, 1, 2][i]} for i, z in enumerate(zellen)],
                   "ilvus_je_winkel": len(ilvus), "ilvu_vobus": ILVU_VOBUS,
                   "titelstrom_bytes": sum(laenge for _, _, w, _, laenge in neue_vobus if w in (0, 1)) * SEKTOR,
                   "titelstrom_sha256": hashlib.sha256(winkelweg(aus, [(z[1], z[3]) for z in zellen], 1)).hexdigest(),
                   "titelstrom_winkel2_bytes": sum(laenge for _, _, w, _, laenge in neue_vobus if w in (0, 2)) * SEKTOR,
                   "titelstrom_winkel2_sha256": hashlib.sha256(winkelweg(aus, [(z[1], z[3]) for z in zellen], 2)).hexdigest()}],
        "video": {"codec": "mpeg2video", "breite": 720, "hoehe": 576, "bildrate": "25/1", "bildrate_wert": 25.0,
                  "bilder": dvd.BILDER, "abtastung": "progressiv", "norm": "pal", "seitenverhaeltnis": "16:9", "hdr": "sdr",
                  "farbraum": "bt601", "uebertragung": "bt601", "bittiefe": 8,
                  "zaehler": dict(st.lage(), zaehlt="bilder", zeitcode_rate=25),
                  "winkel2_zaehler_ab": WINKEL2_ZAEHLER},
        "audio": [{"spur": i + 1, "kennung": 0x80 + i, "codec": "ac3", "sprache_datei": s, "sprache": b, "kanaele": k,
                   "abtastrate": 48000, "frequenzen": [g + 10 * j for j in range(k)]} for i, (s, b, g, k) in enumerate(dvd.TON)],
        "untertitel": [{"kennung": 0x20, "format": "vobsub", "sprache_datei": "de", "sprache": "ger", "erzwungen": False,
                        "aufloesung": [720, 576],
                        "anzeigen": [{"start": a, "ende": e, "x": r[0], "y": r[1], "breite": r[2], "hoehe": r[3]} for a, e, r in ANZEIGEN]}],
        "kapitel": [{"nummer": i + 1, "start": b / 25, "titel": "Kapitel %d" % (i + 1)} for i, b in enumerate(dvd.KAPITEL_BILD)],
        "klick": {"frequenz": tm.KLICK_HZ, "dauer": tm.KLICK_S, "zeiten": "jede volle Sekunde"},
    }


def winkelweg(d, zellen, winkel):
    """Bytes eines Winkels: Zelle 1, dann von der Winkelzelle aus die ILVU-Kette ueber die DSI (unabhaengig vom Kern)."""
    (a, e), z = zellen[0], zellen[winkel]
    aus = d[a * SEKTOR:(e + 1) * SEKTOR]
    s = z[0]
    while s <= z[1]:
        q = dsi_lage(d, s * SEKTOR)
        kategorie, ende, nxt = struct.unpack(">HII", d[q + 32:q + 42])
        if not kategorie & 0x4000:
            raise ValueError("Sektor %d: keine ILVU" % s)
        aus += d[s * SEKTOR:(s + ende + 1) * SEKTOR]
        if nxt in (0, 0x7FFFFFFF):
            break
        s += nxt
    return aus


def pruefe(soll, ziel):
    fehler = []
    ordner = os.path.join(ziel, soll["datei"], "VIDEO_TS")
    try:
        vmg = open(os.path.join(ordner, "VIDEO_TS.IFO"), "rb").read()
        vts = open(os.path.join(ordner, "VTS_01_0.IFO"), "rb").read()
        d = open(os.path.join(ordner, "VTS_01_1.VOB"), "rb").read()
    except OSError as e:
        return [str(e)]
    t = soll["titel"][0]
    tt = dvd.u32(vmg, 0xC4) * SEKTOR
    if (vmg[tt + 8 + 1], dvd.u16(vmg, tt + 8 + 2)) != (t["winkel"], t["kapitel"]):
        fehler.append("TT_SRPT: %d Winkel, %d Kapitel" % (vmg[tt + 8 + 1], dvd.u16(vmg, tt + 8 + 2)))
    pgci = dvd.u32(vts, 0xCC) * SEKTOR
    k = pgci + dvd.u32(vts, pgci + 8 + 4)
    zo = dvd.u16(vts, k + 0xE8)
    zellen = [(dvd.u32(vts, k + zo + 24 * i + 8), dvd.u32(vts, k + zo + 24 * i + 20)) for i in range(vts[k + 3])]
    kategorien = [vts[k + zo + 24 * i] for i in range(vts[k + 3])]
    if zellen != [(z["erster_sektor"], z["letzter_sektor"]) for z in t["zellen"]] or kategorien != [0, 0x5D, 0xDD]:
        fehler.append("Zellen %s, Kategorien %s" % (zellen, [hex(x) for x in kategorien]))
    zt = vts[k + 4:k + 8]
    dauer = sum(((x >> 4) * 10 + (x & 15)) * f for x, f in zip(zt[:3], (3600, 60, 1))) + (((zt[3] & 0x3F) >> 4) * 10 + (zt[3] & 15)) / 25
    if abs(dauer - t["dauer"]) > 0.001:
        fehler.append("Spielzeit der PGC %.3f statt %.3f" % (dauer, t["dauer"]))
    for w, soll_zaehler in ((1, list(range(250))), (2, list(range(150)) + list(range(1150, 1250)))):
        try:
            b = winkelweg(d, zellen, w)
        except (ValueError, struct.error, TypeError) as e:
            fehler.append("Winkel %d: %s" % (w, e))
            continue
        schluessel = "titelstrom" if w == 1 else "titelstrom_winkel%d" % w
        if (len(b), hashlib.sha256(b).hexdigest()) != (t.get(schluessel + "_bytes"), t.get(schluessel + "_sha256")):
            fehler.append("Winkel %d: %d Bytes statt %s oder Pruefsumme anders" % (w, len(b), t.get(schluessel + "_bytes")))
        with tempfile.NamedTemporaryFile(suffix=".vob") as tmp:
            tmp.write(b)
            tmp.flush()
            z = [o for o, _, _ in tm.alle_zaehler(tmp.name, soll["video"]["zaehler"], 8)]
            if z != soll_zaehler:
                k0 = next((i for i, (x, y) in enumerate(zip(z, soll_zaehler)) if x != y), min(len(z), len(soll_zaehler)))
                fehler.append("Winkel %d: Zaehler weicht ab Bild %d ab (%d Bilder)" % (w, k0, len(z)))
            aus = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", tmp.name],
                                 capture_output=True, text=True, check=False).stdout
            if not any(s.get("codec_name") == "dvd_subtitle" for s in json.loads(aus or "{}").get("streams", [])):
                fehler.append("Winkel %d: kein dvdsub-Strom" % w)
    return fehler
