"""Mini-VIDEO_TS: ein Titel mit zwei Kapiteln (zwei Programme, zwei Zellen) und zwei Tonspuren.
Gegenstueck zum Leser im Kern (FilmhortKern/Sources/FilmhortKern/DVD/DVDDisc.swift); Feldlagen wie in libdvdread
(ifo_types.h).

VTS_01_1.VOB kommt aus ffmpeg (`-target pal-dvd`, MPEG-2 720x576 25 Bilder/s, 16:9, AC-3). Der Muxer
setzt an jedem I-Bild ein NAV-Paket (PCI/DSI), deren Inhalt aber leer bleibt; Leser, die nur die IFO
auswerten (der Kern, lsdvd), stoert das nicht, Abspieler mit Menue-Navigation (libdvdnav) sehen keine
Sprungadressen in den VOBUs. Untertitel fehlen: ffmpeg kann aus Text keine DVD-Bilduntertitel machen.
Kapitel liegen auf GOP-Grenzen: ein erzwungenes I-Bild kurz nach einer Grenze bekommt vom Muxer
keine eigene VOBU, eine Zelle kann dort also nicht beginnen.

Aufbau der Dateien, je Sektor 2048 Byte:
  VIDEO_TS.IFO  Sektor 0: VMGI_MAT mit First-Play-PGC (JumpTT 1) ab 0x400, Sektor 1: TT_SRPT
  VTS_01_0.IFO  Sektor 0: VTSI_MAT, 1: VTS_PTT_SRPT, 2: VTS_PGCIT, 3: VTS_C_ADT, 4: VTS_VOBU_ADMAP
  .BUP          Kopien der IFO
"""

import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testmedien as tm  # noqa: E402

NAME = "dvd-pal-zwei-kapitel"
SEKTOR = 2048
BILDER, RATE = 250, (25, 1)
KAPITEL_BILD = [0, 150]               # Kapitel 2 beginnt bei 6,0 s, an einer GOP-Grenze (GOP 15)
TON = [  # (Sprache in der IFO, B-Form, Grundton, Kanaele)
    ("de", "ger", 440, 2),
    ("en", "eng", 660, 2),
]
# Bilduntertitel, nur fuer dvd-pal-untertitel (dvd_untertitel.py setzt sie): [(Sprache in der IFO, B-Form,
# .sup-Datei)]. ffmpeg kodiert sie als dvdsub (Unterstrom 0x20 + n) mit PALETTE; dieselbe Palette steht
# als YCrCb in der Farbtabelle der PGC.
UNTERTITEL = []
PALETTE = [0x000000, 0xFFFFFF, 0x808080, 0xFF0000] + [0x000000] * 12


def ycrcb(rgb):
    """RGB -> 0x00YYCrCb (BT.601, begrenzter Bereich)."""
    r, g, b = rgb >> 16 & 255, rgb >> 8 & 255, rgb & 255
    y = 16 + (65.481 * r + 128.553 * g + 24.966 * b) / 255
    cb = 128 + (-37.797 * r - 74.203 * g + 112.0 * b) / 255
    cr = 128 + (112.0 * r - 93.786 * g - 18.214 * b) / 255
    return round(y) << 16 | round(cr) << 8 | round(cb)


def be(fmt, *w):
    return struct.pack(">" + fmt, *w)


def sektoren(*teile):
    """Teile je auf Sektorgrenze auffuellen."""
    aus = b""
    for t in teile:
        aus += t + bytes(-len(t) % SEKTOR)
    return aus


def setze(puffer, o, daten):
    puffer[o:o + len(daten)] = daten


def bcd(x):
    return (x // 10) << 4 | x % 10


# Norm der Test-DVD: Bilder je Sekunde (gerundet) und Kennung der Bildrate in der BCD-Spielzeit
# (01 = 25, 11 = 29,97); NTSC nur fuer erzeuge_hart_telecine
NORM = {"rate": 25, "kennung": 0x40}


def spielzeit(bilder):
    """BCD hh mm ss, dann Bildrate (01 = 25, 11 = 29,97) und Bilder. `NORM["ifo_faktor"]` verfaelscht die
    Spielzeit absichtlich (nur erzeuge_falsche_ifo_dauer)."""
    bilder = round(bilder * NORM.get("ifo_faktor", 1))
    s, f = divmod(bilder, NORM["rate"])
    return bytes([bcd(s // 3600), bcd(s // 60 % 60), bcd(s % 60), NORM["kennung"] | bcd(f)])


# ---------------------------------------------------------------------------------------------
# VOB

def erzeuge_vob(pfad, start=0):
    """start: erster Wert des Bildzaehlers (dvd_winkel.py: Winkel 2 zaehlt ab 1000)."""
    st = tm.Streifen(720, 576)
    dauer = BILDER * RATE[1] / RATE[0]
    args = ["-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25",
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "720x%d" % st.hoehe, "-framerate", "25", "-i", "pipe:0"]
    for _, _, grundton, kanaele in TON:
        args += ["-f", "lavfi", "-i", tm.ton_ausdruck(grundton, kanaele, dauer)]
    for _, _, sup in UNTERTITEL:
        # -fix_sub_duration: das Ende aus dem naechsten (leerenden) Satz, sonst schreibt dvdsub keinen Stopp
        args += ["-fix_sub_duration", "-i", sup]
    args += ["-filter_complex", "[0:v][1:v]overlay=0:0:shortest=1[v]", "-map", "[v]"]
    for i in range(len(TON)):
        args += ["-map", "%d:a" % (2 + i)]
    for i in range(len(UNTERTITEL)):
        args += ["-map", "%d:s" % (2 + len(TON) + i)]
    # Mit Untertiteln ohne -frames:v (ffmpeg verwirft sonst den dvdsub-Strom); das Overlay endet mit dem
    # Zaehlerstrom ohnehin nach BILDER Bildern
    args += ([] if UNTERTITEL else ["-frames:v", str(BILDER)])
    args += ["-target", "pal-dvd", "-aspect", "16:9", "-flags", "+cgop", "-sc_threshold", "1000000000",
             "-c:a", "ac3", "-b:a", "192k"]
    if UNTERTITEL:
        # nach -target (das setzt die Codecs neu); -copyts: die Zeiten der .sup bleiben (sonst beginnt der
        # Untertitelstrom bei seiner ersten Anzeige)
        args += ["-c:s", "dvdsub", "-palette", ",".join("%06x" % c for c in PALETTE), "-copyts"]
    args += [pfad]
    tm.ffmpeg(args, eingabe=tm.streifen_strom(st, BILDER, RATE, start=start))


def erzeuge_vob_bereich(pfad, start, bilder):
    """Wie erzeuge_vob, aber nur die Bilder start ... start+bilder-1 als eigener Programmstrom: sein PTS
    beginnt wieder beim Nullpunkt des Muxers (eine Zelle mit eigenem Zeitnullpunkt)."""
    st = tm.Streifen(720, 576)
    dauer = bilder * RATE[1] / RATE[0]
    args = ["-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25",
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "720x%d" % st.hoehe, "-framerate", "25", "-i", "pipe:0"]
    for _, _, grundton, kanaele in TON:
        args += ["-f", "lavfi", "-i", tm.ton_ausdruck(grundton, kanaele, dauer)]
    args += ["-filter_complex", "[0:v][1:v]overlay=0:0:shortest=1[v]", "-map", "[v]"]
    for i in range(len(TON)):
        args += ["-map", "%d:a" % (2 + i)]
    args += ["-frames:v", str(bilder), "-target", "pal-dvd", "-aspect", "16:9", "-flags", "+cgop", "-sc_threshold", "1000000000",
             "-c:a", "ac3", "-b:a", "192k", pfad]
    tm.ffmpeg(args, eingabe=tm.streifen_strom(st, bilder, RATE, start=start))


def erzeuge_eigener_nullpunkt(ziel):
    """DVD wie die Standard-DVD (250 Bilder, zwei Kapitel = zwei Zellen), aber Zelle 2 ist ein eigener
    Programmstrom mit eigenem Zeitnullpunkt: der PTS springt an der Zellgrenze um 6 s zurueck (Server-
    Sitzung 17, Umwandler zaehlt solche Spruenge weiter). Nicht Teil der Standard-Testmedien.

        python3 -I werkzeuge/dvd.py --eigener-nullpunkt ZIELORDNER
    """
    name = "dvd-pal-eigener-nullpunkt"
    ordner = os.path.join(ziel, name, "VIDEO_TS")
    os.makedirs(ordner, exist_ok=True)
    vob = os.path.join(ordner, "VTS_01_1.VOB")
    teile = []
    for k, (start, ende) in enumerate(zip(KAPITEL_BILD, KAPITEL_BILD[1:] + [BILDER])):
        t = os.path.join(ordner, "teil-%d.vob" % k)
        erzeuge_vob_bereich(t, start, ende - start)
        teile.append(t)
    with open(vob, "wb") as aus:
        for t in teile:
            with open(t, "rb") as f:
                aus.write(f.read())
    grenze = os.path.getsize(teile[0]) // SEKTOR
    for t in teile:
        os.remove(t)
    vobus, n = lies_vob(vob)
    erste = [i for i, (sek, _) in enumerate(vobus) if sek < grenze]
    zweite = [i for i, (sek, _) in enumerate(vobus) if sek >= grenze]
    if not erste or not zweite or vobus[zweite[0]][0] != grenze:
        raise SystemExit("Zelle 2 beginnt nicht mit einer VOBU bei Sektor %d" % grenze)
    zellen = [(KAPITEL_BILD[1], 0, vobus[erste[-1]][0], grenze - 1),
              (BILDER - KAPITEL_BILD[1], grenze, vobus[zweite[-1]][0], n - 1)]
    schreibe_vts(ordner, n, vobus, zellen)
    schreibe_vmg(ordner)
    return {"name": name, "sektoren": n, "zellen": [{"erster_sektor": z[1], "letzter_sektor": z[3], "bilder": z[0]} for z in zellen],
            "pts_zelle": [vobus[erste[0]][1], vobus[zweite[0]][1]]}


def erzeuge_hart_telecine(ziel):
    """NTSC-DVD mit harter Telecine (Server-Sitzung 19): 10 s Film mit 23,976 Bildern/s (240 Bilder),
    3:2-Pulldown als eingebrannte Halbbilder (ffmpeg `telecine`), also 300 Bilder 29,97i, MPEG-2 mit
    Zeilensprung-Kennzeichen und ohne `repeat_first_field` (sonst waere es weiches Pulldown), zwei
    Kapitel (Bild 0 und 150 = 5,005 s, GOP 15). Der Umwandler erkennt das Muster mit `idet` (2 von 5
    Bildern mit wiederholtem Halbbild) und rechnet mit `fieldmatch,decimate` 240 Bilder zurueck.

        python3 -I werkzeuge/dvd.py --hart-telecine ZIELORDNER
    """
    name = "dvd-ntsc-hart-telecine"
    ordner = os.path.join(ziel, name, "VIDEO_TS")
    os.makedirs(ordner, exist_ok=True)
    vob = os.path.join(ordner, "VTS_01_1.VOB")
    bilder, film = 300, 240
    args = ["-f", "lavfi", "-i", "testsrc2=size=720x480:rate=24000/1001"]
    for _, _, grundton, kanaele in TON:
        args += ["-f", "lavfi", "-i", tm.ton_ausdruck(grundton, kanaele, film * 1001 / 24000)]
    args += ["-map", "0:v"] + sum((["-map", "%d:a" % (1 + i)] for i in range(len(TON))), [])
    args += ["-vf", "telecine=first_field=top:pattern=23,setfield=tff", "-frames:v", str(bilder), "-target", "ntsc-dvd",
             "-flags", "+ilme+ildct+cgop", "-alternate_scan", "1", "-g", "15", "-sc_threshold", "1000000000",
             "-aspect", "16:9", "-c:a", "ac3", "-b:a", "192k", vob]
    tm.ffmpeg(args)
    vobus, n = lies_vob(vob)
    start = vobus[0][1]
    alt = dict(NORM)
    NORM.update(rate=30, kennung=0xC0, video=0x4C)
    try:
        kapitel = [0, 150]
        grenzen = []
        for bild in kapitel:
            pts = start + bild * 90090 // 30      # 29,97: 3003 Takte je Bild
            i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
            if i is None:
                raise SystemExit("keine VOBU beginnt bei Bild %d (PTS %d): %s" % (bild, pts, vobus[:12]))
            grenzen.append(i)
        zellen = []
        for k, i in enumerate(grenzen):
            j = grenzen[k + 1] if k + 1 < len(grenzen) else len(vobus)
            zellen.append(((kapitel[k + 1] if k + 1 < len(kapitel) else bilder) - kapitel[k], vobus[i][0], vobus[j - 1][0],
                           (vobus[j][0] if j < len(vobus) else n) - 1))
        schreibe_vts(ordner, n, vobus, zellen)
        schreibe_vmg(ordner, [len(kapitel)])
    finally:
        NORM.clear()
        NORM.update(alt)
    return {"name": name, "bilder": bilder, "filmbilder": film, "dauer": bilder * 1001 / 30000,
            "zellen": [{"erster_sektor": z[1], "letzter_sektor": z[3], "bilder": z[0]} for z in zellen]}


def erzeuge_falsche_ifo_dauer(ziel):
    """Die Standard-DVD (250 Bilder, 10,0 s, zwei Kapitel), deren IFO aber 12,0 s angibt (PGC und Zellen
    um 20 % zu lang, Server-Sitzung 19). Der Server schickt `dauer: 12`; der Umwandler prueft sein Ergebnis
    dann gegen den Strom (10 s) statt gegen die IFO und schreibt das ins Log.

        python3 -I werkzeuge/dvd.py --falsche-ifo-dauer ZIELORDNER
    """
    name = "dvd-pal-falsche-ifo-dauer"
    NORM["ifo_faktor"] = 1.2
    try:
        soll = erzeuge(ziel, None, name)
    finally:
        NORM.pop("ifo_faktor", None)
    return {"name": name, "dauer_ifo": soll["dauer"] * 1.2, "dauer_strom": soll["dauer"], "bilder": BILDER}


def erzeuge_balken_schwarzvorspann(ziel):
    """PAL-DVD fuer das Vorschaubild (Server-Sitzung 23): 40 s (1000 Bilder), davon 8,4 s Schwarzvorspann
    (210 Bilder, Kapitel 1, eigene Zelle), dann ein Breitbildfilm 2,39:1 mit Letterbox-Balken (720x432
    Bild, oben und unten je 72 Zeilen schwarz in 720x576 16:9, Kapitel 2). Bei 10 % (4 s) und 15 % (6 s)
    der Laufzeit ist das Bild schwarz, ab 20 % (8 s; die naechste GOP beginnt bei 8,4 s) der Film. Der
    Umwandler soll die Balken wegschneiden (720x432, 600x253) und bei 20 % landen.

        python3 -I werkzeuge/dvd.py --balken-schwarzvorspann ZIELORDNER
    """
    name = "dvd-pal-balken-schwarzvorspann"
    ordner = os.path.join(ziel, name, "VIDEO_TS")
    os.makedirs(ordner, exist_ok=True)
    vob = os.path.join(ordner, "VTS_01_1.VOB")
    bilder, vorspann = 1000, 210
    dauer = bilder / 25
    args = ["-f", "lavfi", "-i", "color=black:size=720x576:rate=25:duration=%g" % (vorspann / 25),
            "-f", "lavfi", "-i", "testsrc2=size=720x432:rate=25"]
    for _, _, grundton, kanaele in TON:
        args += ["-f", "lavfi", "-i", tm.ton_ausdruck(grundton, kanaele, dauer)]
    args += ["-filter_complex", "[1:v]pad=720:576:0:72:black[b];[0:v][b]concat=n=2:v=1:a=0[v]", "-map", "[v]"]
    for i in range(len(TON)):
        args += ["-map", "%d:a" % (2 + i)]
    args += ["-frames:v", str(bilder), "-target", "pal-dvd", "-aspect", "16:9", "-flags", "+cgop", "-sc_threshold", "1000000000",
             "-c:a", "ac3", "-b:a", "192k", vob]
    tm.ffmpeg(args)
    vobus, n = lies_vob(vob)
    start = vobus[0][1]
    kapitel = [0, vorspann]
    grenzen = []
    for bild in kapitel:
        pts = start + bild * 90000 // 25
        i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
        if i is None:
            raise SystemExit("keine VOBU beginnt bei Bild %d (PTS %d)" % (bild, pts))
        grenzen.append(i)
    zellen = []
    for k, i in enumerate(grenzen):
        j = grenzen[k + 1] if k + 1 < len(grenzen) else len(vobus)
        zellen.append(((kapitel[k + 1] if k + 1 < len(kapitel) else bilder) - kapitel[k], vobus[i][0], vobus[j - 1][0],
                       (vobus[j][0] if j < len(vobus) else n) - 1))
    schreibe_vts(ordner, n, vobus, zellen)
    schreibe_vmg(ordner, [len(kapitel)])
    return {"name": name, "bilder": bilder, "dauer": dauer, "vorspann": vorspann / 25, "bild": {"breite": 720, "hoehe": 432, "y": 72},
            "zellen": [{"erster_sektor": z[1], "letzter_sektor": z[3], "bilder": z[0]} for z in zellen]}


def lies_vob(pfad):
    """VOBUs: [(sektor, erste Video-PTS)] in Sektoren ab VOB-Beginn."""
    with open(pfad, "rb") as f:
        d = f.read()
    if len(d) % SEKTOR:
        raise SystemExit("VOB-Laenge %d ist kein Vielfaches von 2048" % len(d))
    vobus = []
    for s in range(len(d) // SEKTOR):
        o = s * SEKTOR
        if d[o:o + 4] != b"\x00\x00\x01\xba":
            continue
        if d[o + 14:o + 18] == b"\x00\x00\x01\xbb" and b"\x00\x00\x01\xbf" in d[o + 18:o + 64]:
            vobus.append([s, None])
            continue
        p = o + 14 + (d[o + 13] & 7)
        if vobus and vobus[-1][1] is None and d[p:p + 4] == b"\x00\x00\x01\xe0" and d[p + 7] & 0x80:
            q = p + 9
            vobus[-1][1] = (((d[q] >> 1) & 7) << 30) | (d[q + 1] << 22) | ((d[q + 2] >> 1) << 15) | (d[q + 3] << 7) | (d[q + 4] >> 1)
    return [(s, pts) for s, pts in vobus], len(d) // SEKTOR


# ---------------------------------------------------------------------------------------------
# IFO

def audio_attr(sprache, kanaele):
    # AC-3, Sprache vorhanden; 48 kHz, Kanaele-1; Sprachcode; Erweiterung 1 = normal
    return be("BB", 0x04, kanaele - 1) + sprache.encode() + be("BBBB", 0, 1, 0, 0)


def winkelzelle_ausser_erster(z):
    """Zelle eines Winkelblocks (Blocktyp 1), aber nicht die erste: zaehlt nicht zur Spielzeit der PGC."""
    return len(z) > 4 and (z[4] >> 4) & 3 == 1 and z[4] >> 6 >= 2


def pgc(zellen, programme, zell_ids=None):
    """zellen: [(bilder, erster_sektor, letzter_vobu_sektor, letzter_sektor[, kategorie, erste_ilvu_ende])]; kategorie
    ist Byte 0 des C_PBI (Blockmodus, Blocktyp, nahtlos, verschachtelt, ...), Standard 0; programme: Eintrittszelle
    je Programm; zell_ids: Kennung der Zelle im VOB (C_ADT), Standard 1, 2, ..."""
    kopf = bytearray(0xEC)
    setze(kopf, 2, be("BB", len(programme), len(zellen)))
    setze(kopf, 4, spielzeit(sum(z[0] for z in zellen if not winkelzelle_ausser_erster(z))))
    for i in range(len(TON)):
        setze(kopf, 0x0C + 2 * i, be("H", 0x8000 | i << 8))
    if UNTERTITEL:
        for i in range(len(UNTERTITEL)):      # SPST_CTL: 4:3, breit, Letterbox, Pan&Scan je auf Strom i
            setze(kopf, 0x1C + 4 * i, be("I", 0x80000000 | i << 24 | i << 16 | i << 8 | i))
        for i, c in enumerate(PALETTE):
            setze(kopf, 0xA4 + 4 * i, be("I", ycrcb(c)))
    karte = bytes(programme) + bytes(len(programme) % 2)
    zellen_tab = b"".join(bytes([z[4] if len(z) > 4 else 0, 0, 0, 0]) + spielzeit(z[0])
                          + be("IIII", z[1], z[5] if len(z) > 5 else 0, z[2], z[3]) for z in zellen)
    lage = b"".join(be("HBB", 1, 0, c) for c in (zell_ids or range(1, len(zellen) + 1)))
    o_karte = 0xEC
    o_zellen = o_karte + len(karte)
    o_lage = o_zellen + len(zellen_tab)
    setze(kopf, 0xE4, be("HHHH", 0, o_karte, o_zellen, o_lage))
    return bytes(kopf) + karte + zellen_tab + lage


def first_play_pgc():
    kopf = bytearray(0xEC)
    setze(kopf, 0xE4, be("H", 0xEC))
    befehle = be("HHHH", 1, 0, 0, 8 + 8 - 1) + bytes.fromhex("3002000000010000")   # JumpTT 1
    return bytes(kopf) + befehle


def schreibe_vts(ordner, vob_sektoren, vobus, zellen, titel=None, programme=None):
    """titel: je Titel die Zellen (Indizes in zellen), je Zelle ein Kapitel; Standard ein Titel mit allen.
    programme: fuer einen einzigen Titel die Eintrittszelle je Kapitel (Winkel: die Zellen eines Blocks sind
    ein Kapitel)."""
    titel = titel or [list(range(len(zellen)))]
    n = len(titel)
    kapitel = [programme or list(range(1, len(z) + 1)) for z in titel]
    eintraege = [b"".join(be("HH", t + 1, k + 1) for k in range(len(kapitel[t]))) for t in range(n)]
    lagen, o = [], 8 + 4 * n
    for e in eintraege:
        lagen.append(o)
        o += len(e)
    ptt = bytearray(be("HHI", n, 0, o - 1) + b"".join(be("I", x) for x in lagen) + b"".join(eintraege))
    ketten = [pgc([zellen[i] for i in z], kapitel[t], [i + 1 for i in z]) for t, z in enumerate(titel)]
    kopf = 8 + 8 * n
    srp, o = b"", kopf
    for t, k in enumerate(ketten):
        srp += bytes([0x80 | (t + 1), 0, 0, 0]) + be("I", o)
        o += len(k)
    pgcit = be("HHI", n, 0, o - 1) + srp + b"".join(ketten)
    c_adt = be("HHI", 1, 0, 8 + 12 * len(zellen) - 1) + b"".join(
        be("HBBII", 1, i + 1, 0, z[1], z[3]) for i, z in enumerate(zellen))
    admap = be("I", 4 + 4 * len(vobus) - 1) + b"".join(be("I", s) for s, _ in vobus)

    tabellen = [bytes(ptt), pgcit, c_adt, admap]
    lage, o = [], 1
    for t in tabellen:
        lage.append(o)
        o += -(-len(t) // SEKTOR)
    ifo_sektoren = o
    mat = bytearray(SEKTOR)
    setze(mat, 0, b"DVDVIDEO-VTS")
    setze(mat, 0x0C, be("I", ifo_sektoren * 2 + vob_sektoren - 1))    # letzter Sektor des Titelsatzes
    setze(mat, 0x1C, be("I", ifo_sektoren - 1))
    setze(mat, 0x20, be("H", 0x0011))
    setze(mat, 0x80, be("I", 0x3FF))
    setze(mat, 0xC4, be("I", ifo_sektoren))                        # Titel-VOB nach der IFO
    setze(mat, 0xC8, be("II", lage[0], lage[1]))                    # PTT_SRPT, PGCIT
    setze(mat, 0xE0, be("II", lage[2], lage[3]))                    # C_ADT, VOBU_ADMAP
    setze(mat, 0x200, be("BB", NORM.get("video", 0x5C), 0x00))      # MPEG-2, PAL (NTSC 0x4C), 16:9, 720x576/480
    setze(mat, 0x202, be("H", len(TON)))
    for i, (sprache, _, _, kanaele) in enumerate(TON):
        setze(mat, 0x204 + 8 * i, audio_attr(sprache, kanaele))
    setze(mat, 0x254, be("H", len(UNTERTITEL)))
    for i, (sprache, _, _) in enumerate(UNTERTITEL):              # Sprache vorhanden, Code, Erweiterung 1 = normal
        setze(mat, 0x256 + 6 * i, be("BB", 0x01, 0) + sprache.encode() + be("BB", 0, 1))
    ifo = sektoren(bytes(mat), *tabellen)
    assert len(ifo) == ifo_sektoren * SEKTOR
    for endung in ("IFO", "BUP"):
        with open(os.path.join(ordner, "VTS_01_0." + endung), "wb") as f:
            f.write(ifo)
    return ifo_sektoren


def schreibe_vmg(ordner, kapitel=None, winkel=1):
    """kapitel: Zahl der Kapitel je Titel (Standard ein Titel mit KAPITEL_BILD); winkel: Zahl der Winkel."""
    kapitel = kapitel or [len(KAPITEL_BILD)]
    fp = first_play_pgc()
    mat = bytearray(SEKTOR)
    setze(mat, 0, b"DVDVIDEO-VMG")
    vmg_sektoren = 2
    setze(mat, 0x0C, be("I", vmg_sektoren * 2 - 1))
    setze(mat, 0x1C, be("I", vmg_sektoren - 1))
    setze(mat, 0x20, be("H", 0x0011))
    setze(mat, 0x26, be("HHB", 1, 1, 0))                            # Volumes, dieses, Seite
    setze(mat, 0x3E, be("H", 1))                                    # Titelsaetze
    setze(mat, 0x40, b"FILMHORT-TESTMEDIEN")
    setze(mat, 0x80, be("I", 0x400 + len(fp) - 1))
    setze(mat, 0x84, be("I", 0x400))                                # First-Play-PGC
    setze(mat, 0xC4, be("I", 1))                                    # TT_SRPT
    setze(mat, 0x400, fp)
    vts_beginn = vmg_sektoren * 2                                   # nach VIDEO_TS.IFO und .BUP
    tt = be("HHI", len(kapitel), 0, 8 + 12 * len(kapitel) - 1) + b"".join(
        be("BBHHBBI", 0x3C, winkel, k, 0, 1, t + 1, vts_beginn) for t, k in enumerate(kapitel))
    ifo = sektoren(bytes(mat), tt)
    for endung in ("IFO", "BUP"):
        with open(os.path.join(ordner, "VIDEO_TS." + endung), "wb") as f:
            f.write(ifo)


def erzeuge(ziel, tmp, name=NAME):
    ordner = os.path.join(ziel, name, "VIDEO_TS")
    os.makedirs(ordner, exist_ok=True)
    vob = os.path.join(ordner, "VTS_01_1.VOB")
    erzeuge_vob(vob)
    vobus, n = lies_vob(vob)
    start = vobus[0][1]
    zellen, grenzen = [], []
    for k, bild in enumerate(KAPITEL_BILD):
        pts = start + bild * 90000 // 25
        i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
        if i is None:
            raise SystemExit("keine VOBU beginnt bei Bild %d (PTS %d): %s" % (bild, pts, vobus))
        grenzen.append(i)
    for k, i in enumerate(grenzen):
        j = grenzen[k + 1] if k + 1 < len(grenzen) else len(vobus)
        erster = vobus[i][0]
        letzter = (vobus[j][0] if j < len(vobus) else n) - 1
        bilder = (KAPITEL_BILD[k + 1] if k + 1 < len(KAPITEL_BILD) else BILDER) - KAPITEL_BILD[k]
        zellen.append((bilder, erster, vobus[j - 1][0], letzter))
    schreibe_vts(ordner, n, vobus, zellen)
    schreibe_vmg(ordner)
    dauer = BILDER / 25
    st = tm.Streifen(720, 576)
    return {
        "name": name, "datei": name, "container": "video_ts",
        "dauer": dauer,
        "titel": [{"nummer": 1, "titelsatz": 1, "kapitel": len(KAPITEL_BILD), "winkel": 1, "dauer": dauer,
                   "zellen": [{"zelle": i + 1, "bilder": z[0], "erster_sektor": z[1], "letzter_sektor": z[3]} for i, z in enumerate(zellen)],
                   "vobus": len(vobus), "bytes": sum((z[3] - z[1] + 1) * SEKTOR for z in zellen)}],
        "video": {"codec": "mpeg2video", "breite": 720, "hoehe": 576, "bildrate": "25/1", "bildrate_wert": 25.0, "bilder": BILDER,
                  "abtastung": "progressiv", "norm": "pal", "seitenverhaeltnis": "16:9", "hdr": "sdr", "farbraum": "bt601",
                  "uebertragung": "bt601", "bittiefe": 8, "zaehler": dict(st.lage(), zaehlt="bilder", zeitcode_rate=25)},
        "audio": [{"spur": i + 1, "kennung": 0x80 + i, "codec": "ac3", "sprache_datei": s, "sprache": b, "kanaele": k,
                   "abtastrate": 48000, "frequenzen": [g + 10 * j for j in range(k)]} for i, (s, b, g, k) in enumerate(TON)],
        "untertitel": [],
        "kapitel": [{"nummer": i + 1, "start": b / 25, "titel": "Kapitel %d" % (i + 1)} for i, b in enumerate(KAPITEL_BILD)],
        "klick": {"frequenz": tm.KLICK_HZ, "dauer": tm.KLICK_S, "zeiten": "jede volle Sekunde"},
    }


# ---------------------------------------------------------------------------------------------
# Pruefen: IFO zuruecklesen (Feldlagen wie der Kern), VOB mit ffprobe, Toene und Zaehler

def u16(b, o): return struct.unpack(">H", b[o:o + 2])[0]
def u32(b, o): return struct.unpack(">I", b[o:o + 4])[0]


def pruefe(soll, ziel):
    fehler = []
    ordner = os.path.join(ziel, soll["datei"], "VIDEO_TS")
    try:
        vmg = open(os.path.join(ordner, "VIDEO_TS.IFO"), "rb").read()
        vts = open(os.path.join(ordner, "VTS_01_0.IFO"), "rb").read()
    except OSError as e:
        return [str(e)]
    if vmg[:12] != b"DVDVIDEO-VMG" or vts[:12] != b"DVDVIDEO-VTS":
        return ["Kennung der IFO falsch"]
    tt = u32(vmg, 0xC4) * SEKTOR
    t = soll["titel"][0]
    if (u16(vmg, tt), vmg[tt + 8 + 1], u16(vmg, tt + 8 + 2), vmg[tt + 8 + 6]) != (1, t["winkel"], t["kapitel"], t["titelsatz"]):
        fehler.append("TT_SRPT %s" % vmg[tt:tt + 20].hex())
    pgci = u32(vts, 0xCC) * SEKTOR
    k = pgci + u32(vts, pgci + 8 + 4)
    zt = vts[k + 4:k + 8]
    dauer = sum(((x >> 4) * 10 + (x & 15)) * f for x, f in zip(zt[:3], (3600, 60, 1))) + (((zt[3] & 0x3F) >> 4) * 10 + (zt[3] & 15)) / 25
    if abs(dauer - t["dauer"]) > 0.001:
        fehler.append("Spielzeit der PGC %.3f statt %.3f" % (dauer, t["dauer"]))
    zo = u16(vts, k + 0xE8)
    zellen = [(u32(vts, k + zo + 24 * i + 8), u32(vts, k + zo + 24 * i + 20)) for i in range(vts[k + 3])]
    if zellen != [(z["erster_sektor"], z["letzter_sektor"]) for z in t["zellen"]]:
        fehler.append("Zellen %s" % zellen)
    sprachen = [vts[0x204 + 8 * i + 2:0x204 + 8 * i + 4].decode() for i in range(u16(vts, 0x202))]
    if sprachen != [a["sprache_datei"] for a in soll["audio"]]:
        fehler.append("Sprachen %s" % sprachen)
    vob = os.path.join(ordner, "VTS_01_1.VOB")
    vobus, n = lies_vob(vob)
    if zellen and zellen[-1][1] != n - 1:
        fehler.append("letzte Zelle endet bei %d, VOB hat %d Sektoren" % (zellen[-1][1], n))
    p = tm.ffprobe(vob)
    a = [s for s in p["streams"] if s["codec_type"] == "audio"]
    for i, (s, ist) in enumerate(zip(soll["audio"], a)):
        if int(ist["id"], 16) != s["kennung"] or ist["codec_name"] != s["codec"]:
            fehler.append("Ton %d: %s %s" % (i + 1, ist["id"], ist["codec_name"]))
        f = tm.frequenzen(vob, i, s["kanaele"])
        if any(abs(x - y) > 3 for x, y in zip(f, s["frequenzen"])):
            fehler.append("Ton %d: %s Hz statt %s" % (i + 1, f, s["frequenzen"]))
    z = tm.alle_zaehler(vob, soll["video"]["zaehler"], 8)
    if [o for o, _, _ in z] != list(range(soll["video"]["bilder"])):
        fehler.append("Zaehler: %d Bilder, Folge weicht ab" % len(z))
    # Zelle 2 beginnt mit dem Bild des zweiten Kapitels
    with open(vob, "rb") as f:
        f.seek(zellen[1][0] * SEKTOR)
        rest = f.read()
    import tempfile
    with tempfile.NamedTemporaryFile(suffix=".vob") as tmp:
        tmp.write(rest)
        tmp.flush()
        z2 = tm.alle_zaehler(tmp.name, soll["video"]["zaehler"], 8)
    erstes = round(soll["kapitel"][1]["start"] * 25)
    if not z2 or z2[0][0] != erstes:
        fehler.append("Zelle 2 beginnt mit Bild %s statt %d" % (z2[0][0] if z2 else "-", erstes))
    return fehler


if __name__ == "__main__":
    import json
    if len(sys.argv) == 3 and sys.argv[1] == "--eigener-nullpunkt":
        print(json.dumps(erzeuge_eigener_nullpunkt(sys.argv[2])))
    elif len(sys.argv) == 3 and sys.argv[1] == "--hart-telecine":
        print(json.dumps(erzeuge_hart_telecine(sys.argv[2])))
    elif len(sys.argv) == 3 and sys.argv[1] == "--falsche-ifo-dauer":
        print(json.dumps(erzeuge_falsche_ifo_dauer(sys.argv[2])))
    elif len(sys.argv) == 3 and sys.argv[1] == "--balken-schwarzvorspann":
        print(json.dumps(erzeuge_balken_schwarzvorspann(sys.argv[2])))
    else:
        raise SystemExit("python3 -I werkzeuge/dvd.py --eigener-nullpunkt | --hart-telecine | --falsche-ifo-dauer | --balken-schwarzvorspann ZIELORDNER")
