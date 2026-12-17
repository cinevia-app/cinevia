"""Mini-BDMV-Ordner: index.bdmv, MovieObject.bdmv, eine Playlist 00000.mpls mit zwei Clips und
Kapiteln, je Clip eine CLPI mit EP_map. Gegenstueck zum Leser im Kern
(FilmhortKern/Sources/FilmhortKern/Bluray/BlurayStructures.swift); Feldlagen wie in libbluray
(mpls_parse.c, clpi_parse.c, index_parse.c, mobj_parse.c).

Die Clips sind M2TS aus ffmpeg (`-mpegts_m2ts_mode 1`, PIDs wie auf der Blu-ray: Video 0x1011,
Ton 0x1100 ...). Der Bildzaehler laeuft ueber beide Clips weiter, der Ton auch (Zeitachse der Playlist).
Die Clips sind nicht nahtlos verbunden (connection_condition 1).
"""

import os
import struct

import testmedien as tm

NAME = "bdmv-zwei-clips"
RATE = (24000, 1001)
CLIPS = [144, 96]                     # Bilder je Clip: 6,006 s und 4,004 s
KAPITEL_IM_CLIP = [[0.0, 3.0], [0.0, 2.0]]
TON = [  # (Codierung, Sprache in der Datei, Sprache B-Form, Grundton, Kanaele)
    (0x81, "deu", "ger", 440, 6),
    (0x81, "eng", "eng", 660, 2),
]
VIDEO_PID, TON_PID, PG_PID = 0x1011, 0x1100, 0x1200
# PGS-Untertitel, nur fuer bdmv-untertitel (bdmv_untertitel.py setzt sie): [(Sprache in der Datei, B-Form,
# [.sup je Clip, Zeiten ab Clipbeginn])]. ffmpeg kopiert sie nach PID 0x1200 + n.
PG = []
# Winkel, nur fuer bdmv-winkel (bdmv_winkel.py setzt sie): PlayItem -> [(Zaehlerversatz, [.sup je PG-Spur])] je
# weiterem Winkel. Jeder Winkel ist ein eigener Clip (00002, ...) mit denselben Zeiten wie Winkel 1.
WINKEL = {}


def erzeuge_clip(pfad, start, bilder, tmp, clip=0, sups=None):
    st = tm.Streifen(1920, 1080)
    dauer = bilder * RATE[1] / RATE[0]
    versatz = start * RATE[1] / RATE[0]
    args = ["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=%d/%d" % RATE,
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "1920x%d" % st.hoehe, "-framerate", "%d/%d" % RATE, "-i", "pipe:0"]
    for _, _, _, grundton, kanaele in TON:
        args += ["-f", "lavfi", "-i", tm.ton_ausdruck(grundton, kanaele, round(dauer, 6), versatz)]
    for i, (_, _, je_clip) in enumerate(PG):
        args += ["-i", sups[i] if sups else je_clip[clip]]
    args += ["-filter_complex", "[0:v][1:v]overlay=0:0:shortest=1[v]", "-map", "[v]"]
    for i in range(len(TON)):
        args += ["-map", "%d:a" % (2 + i)]
    for i in range(len(PG)):
        args += ["-map", "%d:s" % (2 + len(TON) + i)]
    # Mit Untertiteln ohne -frames:v (ffmpeg verwirft sonst den Untertitelstrom); -copyts haelt die Zeiten der .sup
    args += (["-c:s", "copy", "-copyts"] if PG else ["-frames:v", str(bilder)]) + ["-t", "%.6f" % dauer]
    args += tm.video_parameter({"codec": "h264", "abtastung": "progressiv", "rate": RATE})
    for i, (_, sprache, _, _, kanaele) in enumerate(TON):
        args += ["-c:a:%d" % i, "ac3", "-b:a:%d" % i, "448k" if kanaele == 6 else "192k", "-ar:a:%d" % i, "48000",
                 "-metadata:s:a:%d" % i, "language=%s" % sprache]
    for i, (sprache, _, _) in enumerate(PG):
        args += ["-metadata:s:s:%d" % i, "language=%s" % sprache]
    args += ["-f", "mpegts", "-mpegts_m2ts_mode", "1", pfad]
    tm.ffmpeg(args, eingabe=tm.streifen_strom(st, bilder, RATE, start=start))


# ---------------------------------------------------------------------------------------------
# M2TS lesen: PTS und Einstiegspunkte des Videos

def pts_aus(b, o):
    return (((b[o] >> 1) & 7) << 30) | (b[o + 1] << 22) | ((b[o + 2] >> 1) << 15) | (b[o + 3] << 7) | (b[o + 4] >> 1)


def lies_m2ts(pfad):
    """(Einstiegspunkte [(pts, spn)], erste Video-PTS, Paketzahl). Einstieg = PES-Beginn mit random_access_indicator."""
    with open(pfad, "rb") as f:
        d = f.read()
    if len(d) % 192:
        raise SystemExit("%s: Laenge %d ist kein Vielfaches von 192" % (pfad, len(d)))
    eintraege, erste = [], None
    for spn in range(len(d) // 192):
        o = spn * 192 + 4
        if d[o] != 0x47:
            raise SystemExit("%s: Paket %d ohne Sync" % (pfad, spn))
        pid = ((d[o + 1] & 0x1F) << 8) | d[o + 2]
        if pid != VIDEO_PID or not d[o + 1] & 0x40:
            continue
        afc = (d[o + 3] >> 4) & 3
        p, rai = o + 4, False
        if afc & 2:
            laenge = d[o + 4]
            rai = laenge > 0 and bool(d[o + 5] & 0x40)
            p = o + 5 + laenge
        if d[p:p + 3] != b"\x00\x00\x01" or not d[p + 7] & 0x80:
            continue
        pts = pts_aus(d, p + 9)
        erste = pts if erste is None else min(erste, pts)
        if rai:
            eintraege.append((pts, spn))
    return eintraege, erste, len(d) // 192


# ---------------------------------------------------------------------------------------------
# Schreiber

def be(fmt, *w):
    return struct.pack(">" + fmt, *w)


def mit_laenge32(inhalt):
    return be("I", len(inhalt)) + inhalt


def coding_info(codierung, kanaele, sprache):
    """StreamCodingInfo der CLPI (Laenge 0x15)."""
    if codierung == 0x1B:
        rumpf = be("BB", 0x61, 0x30)          # 1080p, 23,976; 16:9
    else:
        rumpf = be("B", (6 if kanaele == 6 else 3) << 4 | 1) + sprache.encode()
    rumpf = be("B", codierung) + rumpf
    return be("B", 0x15) + rumpf + bytes(0x15 - len(rumpf))


def schreibe_clpi(pfad, eintraege, start, ende, pakete):
    clip_info = be("HBBIII", 0, 1, 1, 0, 6_000_000, pakete) + bytes(128)
    clip_info += be("H", 30) + be("B", 0x80) + b"HDMV" + bytes(9) + bytes(16)
    sequenz = be("BB", 0, 1) + be("IBB", 0, 1, 0) + be("HIII", VIDEO_PID, 0, start // 2, ende // 2)
    stroeme = be("H", VIDEO_PID) + coding_info(0x1B, 0, "")
    for i, (codierung, sprache, _, _, kanaele) in enumerate(TON):
        stroeme += be("H", TON_PID + i) + coding_info(codierung, kanaele, sprache)
    for i, (sprache, _, _) in enumerate(PG):
        rumpf = be("B", 0x90) + sprache.encode()
        stroeme += be("H", PG_PID + i) + be("B", 0x15) + rumpf + bytes(0x15 - len(rumpf))
    programm = be("BB", 0, 1) + be("IHBB", 0, 0x0100, 1 + len(TON) + len(PG), 0) + stroeme

    # EP_map: eine grobe Stufe je Eintrag (erlaubt, einfach); fein: PTS-Bits 9-19, SPN-Bits 0-16
    grob = b"".join(be("II", (i << 14) | ((pts >> 19) & 0x3FFF), spn) for i, (pts, spn) in enumerate(eintraege))
    fein = b"".join(be("I", (1 << 28) | (((pts >> 9) & 0x7FF) << 17) | (spn & 0x1FFFF)) for pts, spn in eintraege)
    ein_strom = be("I", 4 + len(grob)) + grob + fein
    kopf = be("H", VIDEO_PID) + struct.pack(">Q", (1 << 34) | (len(eintraege) << 18) | len(eintraege))[2:] + be("I", 2 + 12)
    ep_map = be("BB", 0, 1) + kopf + ein_strom
    cpi = be("H", 1) + ep_map
    clip_mark = bytes(4)

    teile = [mit_laenge32(clip_info), mit_laenge32(sequenz), mit_laenge32(programm), mit_laenge32(cpi), mit_laenge32(clip_mark)]
    lage, o = [], 40
    for t in teile:
        lage.append(o)
        o += len(t)
    kopf = b"HDMV0200" + be("IIIII", lage[1], lage[2], lage[3], lage[4], 0) + bytes(12)
    with open(pfad, "wb") as f:
        f.write(kopf + b"".join(teile))


def stn():
    eintrag = lambda pid: be("BBH", 9, 1, pid) + bytes(6)
    rumpf = eintrag(VIDEO_PID) + be("BBB", 5, 0x1B, 0x61) + bytes(3)
    for i, (codierung, sprache, _, _, kanaele) in enumerate(TON):
        rumpf += eintrag(TON_PID + i) + be("BBB", 5, codierung, (6 if kanaele == 6 else 3) << 4 | 1) + sprache.encode()
    for i, (sprache, _, _) in enumerate(PG):
        rumpf += eintrag(PG_PID + i) + be("BB", 4, 0x90) + sprache.encode()
    inhalt = be("H", 0) + be("BBBBBBB", 1, len(TON), len(PG), 0, 0, 0, 0) + bytes(5) + rumpf
    return be("H", len(inhalt)) + inhalt


def schreibe_mpls(pfad, clips, winkel=None):
    """clips: [(name, in45, out45)]; winkel: PlayItem -> Clipnamen der Winkel 2 ff. (is_multi_angle, Winkelblock
    vor der STN wie in libbluray mpls_parse.c)"""
    items = b""
    for k, (name, ein, aus) in enumerate(clips):
        weitere = (winkel or {}).get(k, [])
        block = (be("BB", 1 + len(weitere), 0) + b"".join(w.encode() + b"M2TS" + be("B", 0) for w in weitere)) if weitere else b""
        inhalt = (name.encode() + b"M2TS" + be("H", (0x10 if weitere else 0) | 1) + be("B", 0) + be("II", ein, aus) + bytes(8)
                  + be("BBH", 0, 0, 0) + block + stn())
        items += be("H", len(inhalt)) + inhalt
    playlist = mit_laenge32(be("HHH", 0, len(clips), 0) + items)
    marken = []
    for k, (name, ein, aus) in enumerate(clips):
        for t in KAPITEL_IM_CLIP[k]:
            marken.append(be("BBHIHI", 0, 1, k, ein + round(t * 45000), 0xFFFF, 0))
    marks = mit_laenge32(be("H", len(marken)) + b"".join(marken))
    app = mit_laenge32(be("BBH", 0, 1, 0) + bytes(8) + be("H", 0))
    pl_start = 40 + len(app)
    kopf = b"MPLS0200" + be("III", pl_start, pl_start + len(playlist), 0) + bytes(20)
    with open(pfad, "wb") as f:
        f.write(kopf + app + playlist + marks)


def schreibe_index(pfad):
    objekt = be("I", 0x40000000) + be("HH", 0, 0) + bytes(4)     # HDMV, Movie Object 0
    titel = be("I", 0x40000000) + be("HH", 0, 0) + bytes(4)
    indexes = mit_laenge32(objekt + objekt + be("H", 1) + titel)
    app = mit_laenge32(bytes(34))
    kopf = b"INDX0200" + be("II", 40 + len(app), 0) + bytes(24)
    with open(pfad, "wb") as f:
        f.write(kopf + app + indexes)


def schreibe_movieobject(pfad):
    play_pl_0 = bytes.fromhex("228000000000000000000000")   # PlayPL 0
    objekte = mit_laenge32(bytes(4) + be("H", 1) + be("HH", 0, 1) + play_pl_0)
    kopf = b"MOBJ0200" + be("I", 0) + bytes(28)
    with open(pfad, "wb") as f:
        f.write(kopf + objekte)


# ---------------------------------------------------------------------------------------------

def erzeuge(ziel, tmp, ordnername=NAME):
    wurzel = os.path.join(ziel, ordnername)
    bdmv = os.path.join(wurzel, "BDMV")
    for d in ("PLAYLIST", "CLIPINF", "STREAM", "BACKUP"):
        os.makedirs(os.path.join(bdmv, d), exist_ok=True)
    clips, start, info, winkelclips = [], 0, [], {}
    naechster = len(CLIPS)
    for k, bilder in enumerate(CLIPS):
        name = "%05d" % k
        m2ts = os.path.join(bdmv, "STREAM", name + ".m2ts")
        erzeuge_clip(m2ts, start, bilder, tmp, clip=k)
        eintraege, erste, pakete = lies_m2ts(m2ts)
        ende = erste + round(bilder * 90000 * RATE[1] / RATE[0])
        schreibe_clpi(os.path.join(bdmv, "CLIPINF", name + ".clpi"), eintraege, erste, ende, pakete)
        clips.append((name, erste // 2, ende // 2))
        info.append({"clip": name, "bilder": bilder, "erstes_bild": start, "in_45khz": erste // 2, "out_45khz": ende // 2,
                     "einstiegspunkte": len(eintraege), "pakete": pakete, "connection_condition": 1})
        for versatz, sups in WINKEL.get(k, []):
            wname = "%05d" % naechster
            naechster += 1
            wpfad = os.path.join(bdmv, "STREAM", wname + ".m2ts")
            erzeuge_clip(wpfad, start + versatz, bilder, tmp, clip=k, sups=sups)
            we, wers, wp = lies_m2ts(wpfad)
            if wers != erste:
                raise SystemExit("Winkel-Clip %s beginnt bei PTS %d statt %d" % (wname, wers, erste))
            schreibe_clpi(os.path.join(bdmv, "CLIPINF", wname + ".clpi"), we, wers, ende, wp)
            winkelclips.setdefault(k, []).append(wname)
            info[-1].setdefault("winkel", []).append({"clip": wname, "erstes_bild": start + versatz})
        start += bilder
    schreibe_mpls(os.path.join(bdmv, "PLAYLIST", "00000.mpls"), clips, winkelclips)
    schreibe_index(os.path.join(bdmv, "index.bdmv"))
    schreibe_movieobject(os.path.join(bdmv, "MovieObject.bdmv"))
    for n in ("index.bdmv", "MovieObject.bdmv"):
        with open(os.path.join(bdmv, n), "rb") as q, open(os.path.join(bdmv, "BACKUP", n), "wb") as z:
            z.write(q.read())

    kapitel, versatz = [], 0.0
    for k, bilder in enumerate(CLIPS):
        kapitel += [round(versatz + t, 3) for t in KAPITEL_IM_CLIP[k]]
        versatz += bilder * RATE[1] / RATE[0]
    st = tm.Streifen(1920, 1080)
    return {
        "name": ordnername, "datei": ordnername, "container": "bdmv",
        "dauer": round(sum(CLIPS) * RATE[1] / RATE[0], 6),
        "playlists": [{"name": "00000.mpls", "hauptfilm": True, "clips": info,
                       "dauer": round(sum(CLIPS) * RATE[1] / RATE[0], 6)}],
        "video": {"codec": "h264", "pid": VIDEO_PID, "breite": 1920, "hoehe": 1080, "bildrate": "%d/%d" % RATE,
                  "bildrate_wert": tm.rate_wert(RATE), "bilder": sum(CLIPS), "abtastung": "progressiv", "hdr": "sdr",
                  "farbraum": "bt709", "uebertragung": "bt709", "bittiefe": 8,
                  "zaehler": dict(st.lage(), zaehlt="bilder der playlist", zeitcode_rate=24)},
        "audio": [{"spur": i + 1, "pid": TON_PID + i, "codec": "ac3", "sprache_datei": s, "sprache": b, "kanaele": k,
                   "abtastrate": 48000, "frequenzen": [g + 10 * j for j in range(k)]}
                  for i, (_, s, b, g, k) in enumerate(TON)],
        "untertitel": [],
        "kapitel": [{"nummer": i + 1, "start": t, "titel": "Kapitel %d" % (i + 1)} for i, t in enumerate(kapitel)],
        "klick": {"frequenz": tm.KLICK_HZ, "dauer": tm.KLICK_S, "zeiten": "jede volle Sekunde der Playlist"},
    }


# ---------------------------------------------------------------------------------------------
# Pruefen: Strukturen zuruecklesen (Feldlagen wie der Kern), Clips mit ffprobe und Zaehler

def lies_mpls(d):
    pl, mk = struct.unpack(">II", d[8:16])
    n = struct.unpack(">H", d[pl + 6:pl + 8])[0]
    p, items = pl + 10, []
    for _ in range(n):
        laenge = struct.unpack(">H", d[p:p + 2])[0]
        b = p + 2
        items.append((d[b:b + 5].decode(), struct.unpack(">H", d[b + 9:b + 11])[0] & 0x0F, *struct.unpack(">II", d[b + 12:b + 20])))
        p = b + laenge
    nm = struct.unpack(">H", d[mk + 4:mk + 6])[0]
    marken = [struct.unpack(">BBHI", d[mk + 6 + 14 * k:mk + 6 + 14 * k + 8])[1:] for k in range(nm)]
    return items, marken


def lies_ep_map(d):
    cpi = struct.unpack(">I", d[16:20])[0]
    m = cpi + 6
    e = m + 2
    bits = int.from_bytes(d[e + 2:e + 8], "big")
    grob_n, fein_n = (bits >> 18) & 0xFFFF, bits & 0x3FFFF
    eins = m + struct.unpack(">I", d[e + 8:e + 12])[0]
    fein_start = eins + struct.unpack(">I", d[eins:eins + 4])[0]
    grob = [struct.unpack(">II", d[eins + 4 + 8 * c:eins + 12 + 8 * c]) for c in range(grob_n)]
    aus, ci = [], 0
    for f in range(fein_n):
        while ci + 1 < len(grob) and (grob[ci + 1][0] >> 14) <= f:
            ci += 1
        w = struct.unpack(">I", d[fein_start + 4 * f:fein_start + 4 * f + 4])[0]
        pts = (((grob[ci][0] & 0x3FFF) & ~1) << 19) + (((w >> 17) & 0x7FF) << 9)
        spn = (grob[ci][1] & ~0x1FFFF) + (w & 0x1FFFF)
        aus.append((pts, spn))
    return aus


def pruefe(soll, ziel):
    fehler = []
    bdmv = os.path.join(ziel, soll["datei"], "BDMV")
    for n in ("index.bdmv", "MovieObject.bdmv", "PLAYLIST/00000.mpls"):
        if not os.path.exists(os.path.join(bdmv, n)):
            return ["fehlt: BDMV/" + n]
    with open(os.path.join(bdmv, "PLAYLIST", "00000.mpls"), "rb") as f:
        items, marken = lies_mpls(f.read())
    pl = soll["playlists"][0]
    if [(c["clip"], c["connection_condition"], c["in_45khz"], c["out_45khz"]) for c in pl["clips"]] != items:
        fehler.append("PlayItems %s" % items)
    dauer = sum(aus - ein for _, _, ein, aus in items) / 45000
    if abs(dauer - soll["dauer"]) > 0.001:
        fehler.append("Playlist-Dauer %.3f statt %.3f" % (dauer, soll["dauer"]))
    versatz = [0.0]
    for _, _, ein, aus in items:
        versatz.append(versatz[-1] + (aus - ein) / 45000)
    kap = [round(versatz[i] + (t - items[i][2]) / 45000, 3) for typ, i, t in marken if typ == 1]
    if kap != [k["start"] for k in soll["kapitel"]]:
        fehler.append("Kapitel %s statt %s" % (kap, [k["start"] for k in soll["kapitel"]]))
    gesamt = []
    for c in pl["clips"]:
        m2ts = os.path.join(bdmv, "STREAM", c["clip"] + ".m2ts")
        with open(os.path.join(bdmv, "CLIPINF", c["clip"] + ".clpi"), "rb") as f:
            ep = lies_ep_map(f.read())
        echt, erste, pakete = lies_m2ts(m2ts)
        echt = [(pts & ~0x1FF, spn) for pts, spn in echt]     # die EP_map kennt PTS nur auf 512 Takte genau
        if ep != echt:
            fehler.append("Clip %s: EP_map weicht vom Strom ab (%d/%d Eintraege)" % (c["clip"], len(ep), len(echt)))
        if not ep or ep[0][1] != echt[0][1] or ep[0][0] // 2 != c["in_45khz"] & ~0xFF:
            fehler.append("Clip %s: erster Einstieg %s, IN_time %d" % (c["clip"], ep[:1], c["in_45khz"]))
        p = tm.ffprobe(m2ts)
        a = [s for s in p["streams"] if s["codec_type"] == "audio"]
        for i, (s, ist) in enumerate(zip(soll["audio"], a)):
            if int(ist["id"], 16) != s["pid"] or ist["codec_name"] != s["codec"] or ist["channels"] != s["kanaele"]:
                fehler.append("Clip %s Ton %d: %s %s/%d" % (c["clip"], i + 1, ist["id"], ist["codec_name"], ist["channels"]))
            f = tm.frequenzen(m2ts, i, s["kanaele"], ab=1.1)
            if any(abs(x - y) > 3 for x, y in zip(f, s["frequenzen"])):
                fehler.append("Clip %s Ton %d: %s Hz" % (c["clip"], i + 1, f))
        z = tm.alle_zaehler(m2ts, soll["video"]["zaehler"], 8)
        gesamt += [oben for oben, _, _ in z]
    if gesamt != list(range(soll["video"]["bilder"])):
        k = next((i for i, (x, y) in enumerate(zip(gesamt, range(10 ** 6))) if x != y), len(gesamt))
        fehler.append("Zaehler ueber die Playlist: Bild %d zeigt %s" % (k, gesamt[k] if k < len(gesamt) else "-"))
    return fehler
