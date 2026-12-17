#!/usr/bin/env python3
"""Synthetische Testmedien mit bekannten Sollwerten (docs/pruefstand.md, Ebene c).

    python3 pruefen/werkzeuge/testmedien.py erzeugen [--ziel pruefen/testmedien] [--nur NAME ...]
    python3 pruefen/werkzeuge/testmedien.py pruefen  [--ziel pruefen/testmedien] [--nur NAME ...]

Nur Standardbibliothek; ffmpeg und ffprobe sind Werkzeug (Homebrew oder Debian), keine Abhaengigkeit.
Jedes Medium bekommt `<name>.soll.json`: Dauer, Bildrate, Bildzahl, Spuren mit Frequenzen je Kanal,
Untertitelzeiten, Kapitel und die Lage des Zaehlerstreifens. `pruefen` liest die Dateien zurueck
(ffprobe, Toene ueber Nulldurchgaenge, Bildzaehler aus dem Bitfeld) und vergleicht mit dem Soll.

Bild: testsrc2, darueber oben ein schwarzer Streifen mit
  - Bitfeld: Marke (weiss, schwarz), dann 24 Bit der Bildnummer, hoechstes zuerst, weiss = 1;
  - Blitzfeld: weiss im ersten Bild jeder vollen Sekunde (zeitgleich mit dem Klick im Ton);
  - Ziffern (Sieben-Segment) fuer Menschen: Bildnummer und Zeitcode HH:MM:SS:FF (ohne Drop-Frame).
Der Streifen wird hier gerendert und als Rohvideo an ffmpeg gereicht, weil drawtext in Homebrews
ffmpeg fehlt (ohne freetype gebaut).

Ton: Kanal k einer Spur hat die Frequenz grundton + 10 Hz * k; jede volle Sekunde ein Klick
(10 ms, 3 kHz). Die Frequenz wird zwischen den Klicks gemessen.
"""

import argparse
import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile

HIER = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HIER)

KLICK_HZ, KLICK_S = 3000, 0.010
SCHWARZ, WEISS = 16, 235

# ---------------------------------------------------------------------------------------------
# Medien

UNTERTITEL = [  # (start, ende) in s; Text nennt die eigene Startzeit
    (1.0, 2.5), (4.0, 5.5), (7.0, 8.5),
]
ERZWUNGEN = [(5.0, 6.0)]
KAPITEL = [0.0, 2.5, 5.0, 7.5]

SDR = {"hdr": "sdr", "farbraum": "bt709", "uebertragung": "bt709"}
HDR10 = {"hdr": "hdr10", "farbraum": "bt2020", "uebertragung": "smpte2084",
         "mastering": "G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1)",
         "max_cll": 1000, "max_fall": 400}


def ton(codec, sprache_datei, sprache, grundton, kanaele, bitrate):
    return {"codec": codec, "sprache_datei": sprache_datei, "sprache": sprache, "grundton": grundton,
            "kanaele": kanaele, "bitrate": bitrate}


MEDIEN = [
    {
        "name": "h264-1080p23976-sdr", "container": "mkv",
        "video": {"codec": "h264", "breite": 1920, "hoehe": 1080, "rate": (24000, 1001), "bilder": 240,
                  "abtastung": "progressiv", **SDR},
        "audio": [ton("ac3", "ger", "ger", 440, 6, "448k"), ton("eac3", "eng", "eng", 660, 2, "224k"),
                  ton("aac", "fre", "fre", 880, 2, "160k")],
        "untertitel": True, "kapitel": True,
    },
    {
        "name": "hevc10-2160p23976-hdr10", "container": "mkv",
        "video": {"codec": "hevc", "breite": 3840, "hoehe": 2160, "rate": (24000, 1001), "bilder": 240,
                  "abtastung": "progressiv", "bittiefe": 10, **HDR10},
        "audio": [ton("eac3", "ger", "ger", 440, 6, "640k"), ton("ac3", "eng", "eng", 660, 2, "192k")],
        "untertitel": True, "kapitel": True,
    },
    {
        "name": "h264-576p25-pal", "container": "mkv",
        "video": {"codec": "h264", "breite": 720, "hoehe": 576, "rate": (25, 1), "bilder": 250,
                  "abtastung": "progressiv", "seitenverhaeltnis": "16:9", "sar": "64:45", **SDR},
        "audio": [ton("ac3", "ger", "ger", 440, 2, "192k"), ton("ac3", "eng", "eng", 660, 2, "192k")],
        "untertitel": True, "kapitel": True,
    },
    {
        # 23,976 Filmbilder, hart auf 29,97 Bilder (59,94 Halbbilder) gezogen: 3:2-Pulldown (Muster 23).
        # Der Zaehler zaehlt Filmbilder; in den Vollbildern 2 und 3 jedes Fuenferblocks mischen sich zwei.
        "name": "h264-1080i2997-pulldown", "container": "mkv",
        "video": {"codec": "h264", "breite": 1920, "hoehe": 1080, "rate": (30000, 1001), "bilder": 300,
                  "abtastung": "zeilensprung", "halbbild_zuerst": "oben", "pulldown": "3:2",
                  "film_rate": (24000, 1001), "film_bilder": 240, **SDR},
        "audio": [ton("ac3", "ger", "ger", 440, 2, "192k"), ton("ac3", "eng", "eng", 660, 2, "192k")],
        "untertitel": False, "kapitel": True,
    },
    {
        "name": "h264-1080p23976-sdr-m2ts", "container": "m2ts", "datei_endung": "m2ts",
        "video": {"codec": "h264", "breite": 1920, "hoehe": 1080, "rate": (24000, 1001), "bilder": 240,
                  "abtastung": "progressiv", **SDR},
        "audio": [ton("ac3", "deu", "ger", 440, 6, "448k"), ton("ac3", "eng", "eng", 660, 2, "192k"),
                  ton("eac3", "fra", "fre", 880, 2, "224k")],
        "untertitel": False, "kapitel": False,
    },
    {
        "name": "h264-1080i2997-pulldown-m2ts", "container": "m2ts", "datei_endung": "m2ts", "quelle": "h264-1080i2997-pulldown",
        "video": None, "audio": None, "untertitel": False, "kapitel": False,
    },
]


def rate_wert(r):
    return round(r[0] / r[1], 3)


def rate_text(r):
    return "%d/%d" % r


# ---------------------------------------------------------------------------------------------
# Zaehlerstreifen

SEGMENTE = {  # a b c d e f g
    "0": "abcdef", "1": "bc", "2": "abdeg", "3": "abcdg", "4": "bcfg", "5": "acdfg", "6": "acdefg",
    "7": "abc", "8": "abcdefg", "9": "abcdfg", ":": "", "-": "g",
}


class Streifen:
    """Lage der Felder; Masse in Pixeln, abhaengig von der Bildhoehe."""

    BITS = 24

    def __init__(self, breite, hoehe):
        u = hoehe / 1080
        self.breite = breite
        self.feld = max(8, round(24 * u) // 2 * 2)        # Kantenlaenge eines Bitfelds
        self.rand = max(4, round(8 * u) // 2 * 2)
        self.ziffer_b = max(8, round(18 * u) // 2 * 2)
        self.ziffer_h = max(12, round(32 * u) // 2 * 2)
        self.strich = max(2, round(4 * u))
        self.hoehe = (self.rand * 3 + self.feld + self.ziffer_h + 1) // 2 * 2
        self.bit_x = self.rand
        self.bit_y = self.rand
        self.blitz_x = self.bit_x + (self.BITS + 3) * self.feld
        self.ziffer_y = self.rand * 2 + self.feld

    def lage(self):
        return {"hoehe": self.hoehe, "feld": self.feld, "bit_x": self.bit_x, "bit_y": self.bit_y,
                "marke": ["weiss", "schwarz"], "bits": self.BITS, "reihenfolge": "hoechstes_zuerst",
                "blitz": [self.blitz_x, self.bit_y, self.feld, self.feld],
                "weiss": WEISS, "schwarz": SCHWARZ}

    def bit_mitte(self, i):
        """Mitte des i-ten Felds (0, 1: Marke; 2 ...: Bits)."""
        return self.bit_x + i * self.feld + self.feld // 2, self.bit_y + self.feld // 2

    def bild(self, n, sekunde_beginnt, text):
        b, h = self.breite, self.hoehe
        z = bytearray([SCHWARZ]) * (b * h)

        def rechteck(x, y, w, hh):
            x2, y2 = min(b, x + w), min(h, y + hh)
            if x2 <= x:
                return
            reihe = bytes([WEISS]) * (x2 - x)
            for yy in range(max(0, y), y2):
                z[yy * b + x:yy * b + x2] = reihe

        f = self.feld
        rechteck(self.bit_x, self.bit_y, f, f)            # Marke weiss, daneben schwarz
        for i in range(self.BITS):
            if (n >> (self.BITS - 1 - i)) & 1:
                rechteck(self.bit_x + (i + 2) * f, self.bit_y, f, f)
        if sekunde_beginnt:
            rechteck(self.blitz_x, self.bit_y, f, f)
        x = self.rand
        zb, zh, s = self.ziffer_b, self.ziffer_h, self.strich
        m = zh // 2
        for c in text:
            if c == " ":
                x += zb // 2
                continue
            if c == ":":
                rechteck(x + zb // 4, self.ziffer_y + zh // 4, s, s)
                rechteck(x + zb // 4, self.ziffer_y + 3 * zh // 4 - s, s, s)
                x += zb // 2 + s
                continue
            y = self.ziffer_y
            for seg in SEGMENTE[c]:
                if seg == "a": rechteck(x, y, zb, s)
                if seg == "b": rechteck(x + zb - s, y, s, m)
                if seg == "c": rechteck(x + zb - s, y + m, s, zh - m)
                if seg == "d": rechteck(x, y + zh - s, zb, s)
                if seg == "e": rechteck(x, y + m, s, zh - m)
                if seg == "f": rechteck(x, y, s, m)
                if seg == "g": rechteck(x, y + m - s // 2, zb, s)
            x += zb + zb // 3
        return bytes(z)


def zeitcode(n, nominal):
    ff = n % nominal
    s = n // nominal
    return "%02d:%02d:%02d:%02d" % (s // 3600, s // 60 % 60, s % 60, ff)


def streifen_strom(st, bilder, rate, start=0):
    """Rohbilder (gray) des Streifens fuer Bild start ... start+bilder-1."""
    nominal = round(rate[0] / rate[1])
    for n in range(start, start + bilder):
        t0 = n * rate[1] / rate[0]
        t_vorher = (n - 1) * rate[1] / rate[0]
        beginnt = n == 0 or math.floor(t0) != math.floor(t_vorher)
        yield st.bild(n, beginnt, "%06d  %s" % (n, zeitcode(n, nominal)))


# ---------------------------------------------------------------------------------------------
# Ton, Untertitel, Kapitel

LAYOUT = {1: "mono", 2: "stereo", 6: "5.1"}


def ton_ausdruck(grundton, kanaele, dauer, versatz=0.0):
    """aevalsrc; `versatz` verschiebt die Zeitachse (Clips, die mitten im Film beginnen)."""
    t = "(t+%r)" % versatz if versatz else "t"
    klick = "if(lt(mod(%s\\,1)\\,%g)\\,0.4*sin(2*PI*%d*%s)\\,0)" % (t, KLICK_S, KLICK_HZ, t)
    teile = ["0.4*sin(2*PI*%d*%s)+%s" % (grundton + 10 * k, t, klick) for k in range(kanaele)]
    return "aevalsrc=exprs=%s:s=48000:d=%s:c=%s" % ("|".join(teile), dauer, LAYOUT[kanaele])


def srt_zeit(t):
    ms = round(t * 1000)
    return "%02d:%02d:%02d,%03d" % (ms // 3600000, ms // 60000 % 60, ms // 1000 % 60, ms % 1000)


def text_zeit(t):
    ms = round(t * 1000)
    return "%02d:%02d:%02d.%03d" % (ms // 3600000, ms // 60000 % 60, ms // 1000 % 60, ms % 1000)


def untertitel_eintraege(zeiten, praefix):
    return [{"start": a, "ende": e, "text": "%s%02d %s" % (praefix, i + 1, text_zeit(a))} for i, (a, e) in enumerate(zeiten)]


def schreibe_srt(pfad, eintraege):
    with open(pfad, "w", encoding="utf-8") as f:
        for i, u in enumerate(eintraege):
            f.write("%d\n%s --> %s\n%s\n\n" % (i + 1, srt_zeit(u["start"]), srt_zeit(u["ende"]), u["text"]))


def kapitel_liste(dauer):
    return [{"nummer": i + 1, "start": t, "titel": "Kapitel %d" % (i + 1)} for i, t in enumerate(KAPITEL) if t < dauer]


def schreibe_kapitel(pfad, kapitel, dauer):
    with open(pfad, "w", encoding="utf-8") as f:
        f.write(";FFMETADATA1\n")
        for i, k in enumerate(kapitel):
            ende = kapitel[i + 1]["start"] if i + 1 < len(kapitel) else dauer
            f.write("[CHAPTER]\nTIMEBASE=1/1000\nSTART=%d\nEND=%d\ntitle=%s\n" % (round(k["start"] * 1000), round(ende * 1000), k["titel"]))


# ---------------------------------------------------------------------------------------------
# Erzeugen

def ffmpeg(args, eingabe=None):
    befehl = ["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + args
    if eingabe is None:
        subprocess.run(befehl, check=True)
        return
    p = subprocess.Popen(befehl, stdin=subprocess.PIPE)
    try:
        for stueck in eingabe:
            p.stdin.write(stueck)
        p.stdin.close()
    except BrokenPipeError:
        pass
    if p.wait() != 0:
        raise SystemExit("ffmpeg ist gescheitert: %s" % " ".join(befehl[:12]))


def video_parameter(v):
    """Encoder-Argumente fuer den Videostrom."""
    if v["codec"] == "hevc":
        x265 = ("hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc"
                ":master-display=%s:max-cll=%d,%d:keyint=24:min-keyint=24:scenecut=0:log-level=error"
                % (v["mastering"], v["max_cll"], v["max_fall"]))
        return ["-c:v", "libx265", "-preset", "ultrafast", "-crf", "28", "-profile:v", "main10", "-x265-params", x265,
                "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc", "-color_range", "tv"]
    args = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]
    if v["abtastung"] == "zeilensprung":
        args += ["-flags", "+ilme+ildct", "-x264-params", "tff=1:keyint=30:min-keyint=30:scenecut=0", "-field_order", "tt"]
    else:
        gop = round(v["rate"][0] / v["rate"][1])
        args += ["-x264-params", "keyint=%d:min-keyint=%d:scenecut=0" % (gop, gop)]
    return args


def bildfilter(v, st):
    """Filterkette: testsrc2 [0], Streifen [1] -> [v]."""
    film = v.get("film_rate") or v["rate"]
    w, h = v["breite"], v["hoehe"]
    kette = "[0:v][1:v]overlay=0:0:shortest=1"
    if v.get("bittiefe") == 10:
        # Streifen in PQ: 235 (8 Bit) waere 10 000 cd/m2; 200 reicht zum Lesen und blendet weniger.
        kette = ("[1:v]lut=y='if(gt(val,128),200,val)'[s];[0:v][s]overlay=0:0:shortest=1,format=yuv420p10le,"
                 "setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv")
    if v.get("pulldown"):
        kette += ",telecine=first_field=top:pattern=23"
    if v.get("sar"):
        kette += ",setsar=%s" % v["sar"].replace(":", "/")
    return kette + "[v]", film, w, h


def erzeuge_medium(m, ziel, tmp, medien):
    if m.get("quelle"):
        return erzeuge_umverpackt(m, ziel, medien)
    v, name = m["video"], m["name"]
    endung = m.get("datei_endung", m["container"])
    datei = os.path.join(ziel, "%s.%s" % (name, endung))
    rate = v["rate"]
    film = v.get("film_rate") or rate
    film_bilder = v.get("film_bilder") or v["bilder"]
    dauer = round(v["bilder"] * rate[1] / rate[0], 6)
    st = Streifen(v["breite"], v["hoehe"])

    kette, film, w, h = bildfilter(v, st)
    args = ["-f", "lavfi", "-i", "testsrc2=size=%dx%d:rate=%s" % (w, h, rate_text(film)),
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "%dx%d" % (w, st.hoehe), "-framerate", rate_text(film), "-i", "pipe:0"]
    n_eingang = 2
    for a in m["audio"]:
        args += ["-f", "lavfi", "-i", ton_ausdruck(a["grundton"], a["kanaele"], dauer)]
    abb = ["-filter_complex", kette, "-map", "[v]"]
    for i in range(len(m["audio"])):
        abb += ["-map", "%d:a" % (n_eingang + i)]
    n_eingang += len(m["audio"])

    untertitel = []
    if m["untertitel"]:
        for sprache, zeiten, praefix, erzwungen in (("ger", UNTERTITEL, "U", False), ("ger", ERZWUNGEN, "F", True)):
            e = untertitel_eintraege(zeiten, praefix)
            pfad = os.path.join(tmp, "%s-%d.srt" % (name, len(untertitel)))
            schreibe_srt(pfad, e)
            args += ["-i", pfad]
            abb += ["-map", "%d:s" % n_eingang]
            n_eingang += 1
            untertitel.append({"codec": "srt", "sprache_datei": sprache, "sprache": sprache, "erzwungen": erzwungen, "eintraege": e})
    kapitel = kapitel_liste(dauer) if m["kapitel"] else []
    if kapitel:
        pfad = os.path.join(tmp, name + ".kapitel")
        schreibe_kapitel(pfad, kapitel, dauer)
        args += ["-i", pfad]
        abb += ["-map_chapters", str(n_eingang), "-map_metadata", "-1"]
        n_eingang += 1

    aus = abb + ["-frames:v", str(v["bilder"]), "-t", "%.6f" % dauer] + video_parameter(v)
    for i, a in enumerate(m["audio"]):
        aus += ["-c:a:%d" % i, a["codec"], "-b:a:%d" % i, a["bitrate"], "-ar:a:%d" % i, "48000",
                "-metadata:s:a:%d" % i, "language=%s" % a["sprache_datei"],
                "-metadata:s:a:%d" % i, "title=%s %d Hz" % (a["codec"].upper(), a["grundton"])]
    for i, u in enumerate(untertitel):
        aus += ["-c:s:%d" % i, "srt", "-metadata:s:s:%d" % i, "language=%s" % u["sprache_datei"],
                "-disposition:s:%d" % i, "forced" if u["erzwungen"] else "0"]
    aus += ["-disposition:a:0", "default"]
    if m["container"] == "m2ts":
        aus += ["-f", "mpegts", "-mpegts_m2ts_mode", "1"]
    else:
        aus += ["-metadata", "title=Filmhort Testmedium %s" % name]
    ffmpeg(args + aus + [datei], eingabe=streifen_strom(st, film_bilder, film))

    soll = {
        "name": name, "datei": os.path.basename(datei), "container": m["container"],
        "dauer": dauer,
        "video": {
            "codec": v["codec"], "breite": w, "hoehe": h, "bildrate": rate_text(rate), "bildrate_wert": rate_wert(rate),
            "bilder": v["bilder"], "abtastung": v["abtastung"], "hdr": v["hdr"], "farbraum": v["farbraum"],
            "uebertragung": v["uebertragung"], "bittiefe": v.get("bittiefe", 8),
            "zaehler": dict(st.lage(), zaehlt="filmbilder" if v.get("pulldown") else "bilder",
                            zeitcode_rate=round(film[0] / film[1])),
        },
        "audio": [{"spur": i + 1, "codec": a["codec"], "sprache_datei": a["sprache_datei"], "sprache": a["sprache"],
                   "kanaele": a["kanaele"], "abtastrate": 48000,
                   "frequenzen": [a["grundton"] + 10 * k for k in range(a["kanaele"])]} for i, a in enumerate(m["audio"])],
        "untertitel": untertitel,
        "kapitel": kapitel,
        "klick": {"frequenz": KLICK_HZ, "dauer": KLICK_S, "zeiten": "jede volle Sekunde"},
    }
    for k in ("mastering", "max_cll", "max_fall", "seitenverhaeltnis", "sar", "halbbild_zuerst", "pulldown"):
        if k in v:
            soll["video"][k] = v[k]
    if v.get("pulldown"):
        soll["video"].update(film_bildrate=rate_text(film), film_bilder=film_bilder, pulldown_muster="23")
    return soll


def erzeuge_umverpackt(m, ziel, medien):
    """Gleicher Inhalt in anderem Container (Strom kopiert, ohne Untertitel und Kapitel)."""
    q = medien[m["quelle"]]
    quelle = os.path.join(ziel, q["datei"])
    datei = os.path.join(ziel, "%s.%s" % (m["name"], m["datei_endung"]))
    ffmpeg(["-i", quelle, "-map", "0:v", "-map", "0:a", "-c", "copy", "-f", "mpegts", "-mpegts_m2ts_mode", "1", datei])
    soll = json.loads(json.dumps(q))
    soll.update(name=m["name"], datei=os.path.basename(datei), container="m2ts", untertitel=[], kapitel=[])
    return soll


def schreibe_soll(ziel, soll):
    pfad = os.path.join(ziel, soll["name"] + ".soll.json")
    with open(pfad, "w", encoding="utf-8") as f:
        json.dump(soll, f, ensure_ascii=False, indent=1)
        f.write("\n")


# ---------------------------------------------------------------------------------------------
# Pruefen

def ffprobe(pfad):
    r = subprocess.run(["ffprobe", "-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", pfad],
                       check=True, capture_output=True, text=True)
    return json.loads(r.stdout)


def frequenzen(pfad, spur, kanaele, ab=2.1, dauer=0.8):
    """Frequenz je Kanal aus den Nulldurchgaengen zwischen zwei Klicks."""
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-ss", str(ab), "-t", str(dauer), "-i", pfad,
                        "-map", "0:a:%d" % spur, "-f", "s16le", "-ac", str(kanaele), "-ar", "48000", "-"],
                       check=True, capture_output=True)
    werte = struct.unpack("<%dh" % (len(r.stdout) // 2), r.stdout)
    aus = []
    for k in range(kanaele):
        x = werte[k::kanaele]
        wechsel = sum(1 for a, b in zip(x, x[1:]) if (a < 0) != (b < 0))
        aus.append(round(wechsel / 2 / (len(x) / 48000)))
    return aus


def alle_zaehler(pfad, lage, bittiefe):
    """Je Bild (Anzeigereihenfolge): Bildnummer aus den Zeilen des oberen und des unteren Halbbilds
    und ob das Blitzfeld weiss ist. None, wenn die Marke fehlt."""
    f, bx, by = lage["feld"], lage["bit_x"], lage["bit_y"]
    w, h = lage["blitz"][0] + f, by + f
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", pfad, "-map", "0:v:0",
                        "-vf", "crop=%d:%d:0:0,format=gray" % (w, h), "-f", "rawvideo", "-"],
                       check=True, capture_output=True)
    z = r.stdout
    schwelle = ((lage["weiss"] if bittiefe == 8 else 200) + lage["schwarz"]) / 2
    y_oben = (by + f // 2) // 2 * 2
    aus = []
    for k in range(len(z) // (w * h)):
        o = k * w * h

        def hell(x, y):
            return z[o + y * w + x] > schwelle

        zeile = []
        for y in (y_oben, y_oben + 1):
            if not (hell(bx + f // 2, y) and not hell(bx + f + f // 2, y)):
                zeile.append(None)
                continue
            n = 0
            for i in range(lage["bits"]):
                n = n * 2 + hell(bx + (i + 2) * f + f // 2, y)
            zeile.append(n)
        aus.append((zeile[0], zeile[1], hell(lage["blitz"][0] + f // 2, y_oben)))
    return aus


def erwartete_halbbilder(film_bilder, muster):
    """Filmbild je Halbbild beim Pulldown, z. B. Muster "23": 2, 3, 2, 3 ... Halbbilder je Filmbild."""
    aus = []
    for n in range(film_bilder):
        aus += [n] * int(muster[n % len(muster)])
    return aus


def pruefe(soll, ziel):
    pfad = os.path.join(ziel, soll["datei"])
    fehler = []
    if not os.path.exists(pfad):
        return ["Datei fehlt: " + soll["datei"]]
    p = ffprobe(pfad)
    dauer = float(p["format"]["duration"])
    if abs(dauer - soll["dauer"]) > 0.1:
        fehler.append("Dauer %.3f statt %.3f" % (dauer, soll["dauer"]))
    sv = soll["video"]
    v = [s for s in p["streams"] if s["codec_type"] == "video"]
    a = [s for s in p["streams"] if s["codec_type"] == "audio"]
    u = [s for s in p["streams"] if s["codec_type"] == "subtitle"]
    if len(v) != 1:
        return fehler + ["%d Videostroeme" % len(v)]
    v = v[0]
    for k, ist in (("codec", v["codec_name"]), ("breite", v["width"]), ("hoehe", v["height"])):
        if ist != sv[k]:
            fehler.append("Video %s %s statt %s" % (k, ist, sv[k]))
    if v["r_frame_rate"] != sv["bildrate"] and v.get("avg_frame_rate") != sv["bildrate"]:
        fehler.append("Bildrate %s statt %s" % (v["r_frame_rate"], sv["bildrate"]))
    if sv["hdr"] == "hdr10" and v.get("color_transfer") != "smpte2084":
        fehler.append("HDR10: color_transfer %s" % v.get("color_transfer"))
    if sv["abtastung"] == "zeilensprung":
        # Das Feld der Stromangabe ist bei MKV unzuverlaessig (ffprobe meldet "bt"); die Bilder selbst zaehlen.
        r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-read_intervals", "%+#1",
                            "-show_entries", "frame=interlaced_frame,top_field_first", "-of", "json", pfad],
                           check=True, capture_output=True, text=True)
        b = json.loads(r.stdout)["frames"][0]
        if not (b.get("interlaced_frame") == 1 and b.get("top_field_first") == 1):
            fehler.append("Zeilensprung: Bild %s" % b)
    if len(a) != len(soll["audio"]):
        fehler.append("%d Tonspuren statt %d" % (len(a), len(soll["audio"])))
    for i, (s, ist) in enumerate(zip(soll["audio"], a)):
        if ist["codec_name"] != s["codec"] or ist["channels"] != s["kanaele"]:
            fehler.append("Ton %d: %s/%d statt %s/%d" % (i + 1, ist["codec_name"], ist["channels"], s["codec"], s["kanaele"]))
        sprache = ist.get("tags", {}).get("language")
        if soll["container"] == "mkv" and sprache != s["sprache_datei"]:
            fehler.append("Ton %d: Sprache %s statt %s" % (i + 1, sprache, s["sprache_datei"]))
        f = frequenzen(pfad, i, s["kanaele"])
        if any(abs(x - y) > 3 for x, y in zip(f, s["frequenzen"])):
            fehler.append("Ton %d: %s Hz statt %s Hz" % (i + 1, f, s["frequenzen"]))
    if len(u) != len(soll["untertitel"]):
        fehler.append("%d Untertitelspuren statt %d" % (len(u), len(soll["untertitel"])))
    for i, (s, ist) in enumerate(zip(soll["untertitel"], u)):
        if bool(ist.get("disposition", {}).get("forced")) != s["erzwungen"]:
            fehler.append("Untertitel %d: forced %s" % (i + 1, ist.get("disposition", {}).get("forced")))
    kap = [round(float(k["start_time"]), 3) for k in p.get("chapters", [])]
    if soll["kapitel"] and kap != [k["start"] for k in soll["kapitel"]]:
        fehler.append("Kapitel %s statt %s" % (kap, [k["start"] for k in soll["kapitel"]]))
    # Bildzaehler in jedem Bild, Blitz im ersten Bild jeder vollen Sekunde
    z = alle_zaehler(pfad, sv["zaehler"], sv["bittiefe"])
    if len(z) != sv["bilder"]:
        fehler.append("%d Bilder statt %d" % (len(z), sv["bilder"]))
    if sv.get("pulldown"):
        ist = [x for oben, unten, _ in z for x in (oben, unten)]
        soll_hb = erwartete_halbbilder(sv["film_bilder"], sv["pulldown_muster"])
        if ist != soll_hb:
            k = next((i for i, (x, y) in enumerate(zip(ist, soll_hb)) if x != y), min(len(ist), len(soll_hb)))
            fehler.append("Pulldown: Halbbild %d zeigt Filmbild %s statt %s" % (k, ist[k] if k < len(ist) else "-", soll_hb[k] if k < len(soll_hb) else "-"))
        film = [int(x) for x in sv["film_bildrate"].split("/")]
    else:
        falsch = [(i, oben, unten) for i, (oben, unten, _) in enumerate(z) if oben != i or unten != i]
        if falsch:
            fehler.append("Zaehler: %d Bilder falsch, erstes %s" % (len(falsch), falsch[0]))
        film = [int(x) for x in sv["bildrate"].split("/")]
    # Blitz: im Bild, das das erste Filmbild jeder Sekunde zeigt (oberes Halbbild)
    blitz_ist = [i for i, (oben, _, b) in enumerate(z) if b]
    blitz_soll = [i for i, (oben, _, _) in enumerate(z) if oben is not None and
                  (oben == 0 or math.floor(oben * film[1] / film[0]) != math.floor((oben - 1) * film[1] / film[0]))]
    if blitz_ist != blitz_soll:
        fehler.append("Blitz in Bildern %s statt %s" % (blitz_ist[:12], blitz_soll[:12]))
    return fehler


# ---------------------------------------------------------------------------------------------

def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("aktion", choices=["erzeugen", "pruefen"])
    p.add_argument("--ziel", default=os.path.join(os.path.dirname(HIER), "testmedien"))
    p.add_argument("--nur", nargs="*", default=None)
    a = p.parse_args()
    for w in ("ffmpeg", "ffprobe"):
        if not shutil.which(w):
            raise SystemExit("%s fehlt (brew install ffmpeg)" % w)
    os.makedirs(a.ziel, exist_ok=True)
    import bdmv
    import bdmv_untertitel
    import dvd
    import dvd_untertitel
    import dvd_winkel
    import bdmv_winkel
    zusaetze = {m.NAME: m for m in (bdmv, dvd, dvd_untertitel, bdmv_untertitel, dvd_winkel, bdmv_winkel)}
    gewaehlt = lambda n: a.nur is None or n in a.nur
    if a.aktion == "erzeugen":
        medien = {}
        with tempfile.TemporaryDirectory() as tmp:
            for m in MEDIEN:
                if not gewaehlt(m["name"]):
                    continue
                if m.get("quelle") and m["quelle"] not in medien:
                    medien[m["quelle"]] = json.load(open(os.path.join(a.ziel, m["quelle"] + ".soll.json"), encoding="utf-8"))
                print("erzeuge", m["name"], file=sys.stderr)
                soll = erzeuge_medium(m, a.ziel, tmp, medien)
                medien[m["name"]] = soll
                schreibe_soll(a.ziel, soll)
            for modul in zusaetze.values():
                if gewaehlt(modul.NAME):
                    print("erzeuge", modul.NAME, file=sys.stderr)
                    schreibe_soll(a.ziel, modul.erzeuge(a.ziel, tmp))
        return
    schlecht = 0
    namen = [m["name"] for m in MEDIEN] + list(zusaetze)
    for n in namen:
        if not gewaehlt(n):
            continue
        soll = json.load(open(os.path.join(a.ziel, n + ".soll.json"), encoding="utf-8"))
        modul = zusaetze.get(n)
        fehler = modul.pruefe(soll, a.ziel) if modul else pruefe(soll, a.ziel)
        print(("ok    " if not fehler else "FEHLER") + " " + n)
        for f in fehler:
            print("       " + f)
        schlecht += bool(fehler)
    sys.exit(1 if schlecht else 0)


if __name__ == "__main__":
    main()
