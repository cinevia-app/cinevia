"""Textprobe fuer `untertitel_erkennen` (Server-Sitzung 50, Auftrag 44 Punkt 3).

Die Bildprobe der Testmedien (`bdmv-untertitel`) traegt in ihren PGS-Spuren nur Rechtecke; fuer die Qualitaet der
Texterkennung braucht es Schrift. `erzeugen` schreibt eine MKV mit zwei PGS-Spuren (ger, eng), deren Bilder echten Text
tragen (weiss mit schwarzem Rand wie auf Blu-rays, Umlaute, ss, Anfuehrungszeichen, Euro, Dialogstriche, Kursiv, eine
Zeile oben, I und l), dazu das Soll als JSON. `erzeugen ZIEL dvd` schreibt dieselben Cues als DVD-Bilduntertitel
(VobSub, 720x576, ffmpeg `dvdsub` mit vier Farben) in "Textprobe DVD (2004).mkv". `bewerten` vergleicht ein erkanntes WebVTT mit dem Soll: Text, Zeilen,
Zeiten, Lage, Zeichenfehler.

    python3 -I pruefen/werkzeuge/textprobe.py erzeugen ZIELORDNER [dvd]
    python3 -I pruefen/werkzeuge/textprobe.py bewerten "ZIEL/Textprobe (2003).soll.json" ger "ZIEL/Textprobe (2003).de.ocr.vtt"

Braucht zum Erzeugen ffmpeg (Video, Muxen), ImageMagick (`magick`, Text als Bild) und die Schrift Arial des Systems
(macOS, sonst SCHRIFT=... und SCHRIFT_KURSIV=... setzen). Das sind Werkzeuge der Pruefung, keine Abhaengigkeit des
Servers oder des Umwandlers; die Probe selbst wird nicht eingecheckt.
"""
import json
import os
import subprocess
import sys
import tempfile

SCHRIFT = os.environ.get("SCHRIFT", "/System/Library/Fonts/Supplemental/Arial Bold.ttf")
SCHRIFT_KURSIV = os.environ.get("SCHRIFT_KURSIV", "/System/Library/Fonts/Supplemental/Arial Bold Italic.ttf")
BREITE, HOEHE, DAUER = 1920, 1080, 32
NAME = "Textprobe (2003)"
# Schriftgroesse, Randbreite, Abstand zum Bildrand (Blu-ray; fuer die DVD-Variante auf 576 Zeilen verkleinert)
PUNKT, RAND, ABSTAND = 52, 7, 60

# (start, ende, text, kursiv, oben); Zeilen mit \n
CUES = {
    "ger": [
        (1.0, 3.0, "Guten Abend, meine Damen und Herren.", False, False),
        (3.5, 6.0, "- Wie geht's dir?\n- Gut, danke!", False, False),
        (6.5, 9.0, "Größe, Übermaß und Ärger:\nfünf Äpfel für 3,50 €.", False, False),
        (9.5, 11.5, "„Wirklich?“, fragte sie leise …", False, False),
        (12.0, 14.0, "Das hier ist kursiv gesetzt.", True, False),
        (14.5, 16.5, "BERLIN, 9. NOVEMBER 1989", False, True),
        (17.0, 19.0, "Ich heiße Illa, nicht Ila.\nIch bin 11 Jahre alt.", False, False),
        (19.5, 21.0, "Ende.", False, False),
        # Grossbuchstaben mit Umlaut am Anfang der zweiten Zeile: im Blockmodus schnitt die Zeilentrennung ihre Punkte ab
        (21.5, 23.5, "Übrigens, das Öl ist alle.\nÄrzte sagen: Übung hilft.", False, False),
        (24.0, 26.0, "Öffne sofort die Tür!\nÜberall ist Wasser.", False, False),
        (26.5, 28.5, "- Kommst du mit?\n- Äh, nein. Übermorgen.", False, False),
        (29.0, 31.0, "Sie sagte nur:\n„Österreich? Überhaupt nicht.“", True, False),
    ],
    "eng": [
        (1.0, 3.0, "Good evening, ladies and gentlemen.", False, False),
        (4.0, 6.0, "- Who's there?\n- It's me, Bill.", False, False),
        (7.0, 9.0, "I'll be right back...", True, False),
        (10.0, 12.0, "\"Really?\" she asked. 100% sure.", False, False),
        (13.0, 15.0, "Over there, by the old mill.\nIt's 5 o'clock, isn't it?", False, False),
    ],
}


def rendern(text, kursiv):
    """Text als Bild: Rand (schwarz, breit) unter der Fuellung (weiss), zentriert. Liefert (breite, hoehe, rgba)."""
    with tempfile.TemporaryDirectory() as tmp:
        png = os.path.join(tmp, "t.png")
        schrift = SCHRIFT_KURSIV if kursiv else SCHRIFT
        subprocess.run(["magick", "-background", "none", "-font", schrift, "-pointsize", str(PUNKT), "-gravity", "center",
                        "(", "-fill", "black", "-stroke", "black", "-strokewidth", str(RAND), "label:" + text, ")",
                        "(", "-fill", "white", "-stroke", "none", "label:" + text, ")",
                        "-compose", "over", "-composite", "-bordercolor", "none", "-border", "6", png], check=True)
        w, h = map(int, subprocess.run(["magick", "identify", "-format", "%w %h", png], check=True,
                                       capture_output=True, text=True).stdout.split())
        rgba = subprocess.run(["magick", png, "-depth", "8", "rgba:-"], check=True, capture_output=True).stdout
        assert len(rgba) == w * h * 4, (len(rgba), w, h)
        return w, h, rgba


# Palette: Index 0 durchsichtig, sonst 8 Helligkeiten x 7 Deckungen (Y im Videobereich, Cr = Cb = 128)
def palette():
    eintraege = [(0, 16, 128, 128, 0)]
    for l in range(8):
        for a in range(1, 8):
            eintraege.append((1 + l * 7 + (a - 1), 16 + round(l / 7 * 219), 128, 128, round(a / 7 * 255)))
    return eintraege


def index(r, a):
    stufe_a = round(a / 255 * 7)
    if stufe_a == 0:
        return 0
    return 1 + round(r / 255 * 7) * 7 + (stufe_a - 1)


def rle(w, h, rgba):
    """PGS-RLE je Zeile: einzelne Farbpixel als Byte, sonst 00-Folgen; Zeilenende 00 00."""
    aus = bytearray()
    for y in range(h):
        zeile = [index(rgba[(y * w + x) * 4], rgba[(y * w + x) * 4 + 3]) for x in range(w)]
        x = 0
        while x < w:
            c, n = zeile[x], 1
            while x + n < w and zeile[x + n] == c and n < 16383:
                n += 1
            if c == 0:
                aus += bytes([0, n]) if n < 64 else bytes([0, 0x40 | n >> 8, n & 0xFF])
            elif n < 3:
                aus += bytes([c] * n)
            elif n < 64:
                aus += bytes([0, 0x80 | n, c])
            else:
                aus += bytes([0, 0xC0 | n >> 8, n & 0xFF, c])
            x += n
        aus += b"\x00\x00"
    return bytes(aus)


def b16(v):
    return bytes([v >> 8 & 0xFF, v & 0xFF])


def segment(pts, typ, daten):
    p = round(pts * 90000)
    return b"PG" + p.to_bytes(4, "big") + bytes(4) + bytes([typ]) + b16(len(daten)) + daten


def sup(cues):
    """Je Cue ein Anzeigesatz (PCS mit Epochenbeginn, WDS, PDS, ODS, END) und ein leerer zum Ende."""
    aus, nummer = bytearray(), 0
    pal = palette()
    # ein leerer Satz bei 0 s: ffmpegs sup-Leser legt den ersten Satz sonst auf 0 und verschiebt alle Zeiten
    aus += segment(0, 0x16, b16(BREITE) + b16(HOEHE) + b"\x10" + b16(nummer) + b"\x80\x00\x00\x00") + segment(0, 0x80, b"")
    nummer += 1
    for start, ende, text, kursiv, oben in cues:
        w, h, rgba = rendern(text, kursiv)
        x, y = (BREITE - w) // 2, (ABSTAND if oben else HOEHE - h - ABSTAND)
        pcs = b16(BREITE) + b16(HOEHE) + b"\x10" + b16(nummer) + b"\x80\x00\x00\x01" + b16(0) + b"\x00\x00" + b16(x) + b16(y)
        wds = b"\x01\x00" + b16(x) + b16(y) + b16(w) + b16(h)
        pds = b"\x00\x00" + b"".join(bytes(e) for e in pal)
        daten = b16(w) + b16(h) + rle(w, h, rgba)
        aus += segment(start, 0x16, pcs) + segment(start, 0x17, wds) + segment(start, 0x14, pds)
        # ODS in Stuecken (ein Segment hoechstens 65535 Bytes): erstes 0x80, letztes 0x40
        stuecke = [daten[i:i + 65000] for i in range(0, len(daten), 65000)]
        for i, s in enumerate(stuecke):
            flag = (0x80 if i == 0 else 0) | (0x40 if i == len(stuecke) - 1 else 0)
            kopf = b16(0) + b"\x00" + bytes([flag]) + (len(daten).to_bytes(3, "big") if i == 0 else b"")
            aus += segment(start, 0x15, kopf + s)
        aus += segment(start, 0x80, b"")
        nummer += 1
        leer = b16(BREITE) + b16(HOEHE) + b"\x10" + b16(nummer) + b"\x00\x00\x00\x00"
        aus += segment(ende, 0x16, leer) + segment(ende, 0x17, wds) + segment(ende, 0x80, b"")
        nummer += 1
    return bytes(aus)


def erzeugen(ziel, art=""):
    global BREITE, HOEHE, NAME, PUNKT, RAND, ABSTAND
    if art == "dvd":
        BREITE, HOEHE, NAME, PUNKT, RAND, ABSTAND = 720, 576, "Textprobe DVD (2004)", 28, 4, 30
    os.makedirs(ziel, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        eingaben = []
        for sprache, cues in CUES.items():
            pfad = os.path.join(tmp, sprache + ".sup")
            with open(pfad, "wb") as f:
                f.write(sup(cues))
            eingaben.append(pfad)
        args = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x203040:s=%dx%d:r=24000/1001:d=%d" % (BREITE, HOEHE, DAUER)]
        for e in eingaben:
            args += (["-fix_sub_duration"] if art == "dvd" else []) + ["-f", "sup", "-i", e]
        args += ["-map", "0:v"] + [x for i in range(len(eingaben)) for x in ("-map", "%d:s" % (i + 1))]
        args += ["-c:v", "libx264", "-preset", "ultrafast", "-crf", "35", "-pix_fmt", "yuv420p", "-c:s", "dvdsub" if art == "dvd" else "copy"]
        for i, sprache in enumerate(CUES):
            args += ["-metadata:s:s:%d" % i, "language=" + sprache]
        args.append(os.path.join(ziel, NAME + ".mkv"))
        subprocess.run(args, check=True)
    soll = {"datei": NAME + ".mkv", "spuren": [
        {"spur_in_datei": i + 1, "sprache": s, "cues": [{"start": a, "ende": e, "text": t, "kursiv": k, "oben": o} for a, e, t, k, o in c]}
        for i, (s, c) in enumerate(CUES.items())]}
    with open(os.path.join(ziel, NAME + ".soll.json"), "w") as f:
        json.dump(soll, f, ensure_ascii=False, indent=1)
    print(os.path.join(ziel, NAME + ".mkv"))


# MARK: bewerten

def vtt_lesen(pfad):
    cues, block = [], []
    for zeile in open(pfad, encoding="utf-8").read().split("\n") + [""]:
        if zeile.strip():
            block.append(zeile)
            continue
        if block and "-->" in block[0]:
            von, rest = block[0].split("-->")
            bis, *einstellungen = rest.split()
            cues.append({"start": sek(von), "ende": sek(bis), "oben": "line:10%" in einstellungen,
                         "text": "\n".join(block[1:]).replace("&lt;", "<").replace("&amp;", "&")})
        block = []
    return cues


def sek(t):
    h, m, s = t.strip().split(":")
    return int(h) * 3600 + int(m) * 60 + float(s)


def abstand(a, b):
    """Levenshtein (Zeichen)."""
    vorher = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        jetzt = [i]
        for j, cb in enumerate(b, 1):
            jetzt.append(min(vorher[j] + 1, jetzt[j - 1] + 1, vorher[j - 1] + (ca != cb)))
        vorher = jetzt
    return vorher[-1]


def bewerten(soll_pfad, sprache, vtt):
    soll = next(s for s in json.load(open(soll_pfad, encoding="utf-8"))["spuren"] if s["sprache"] == sprache)["cues"]
    ist = vtt_lesen(vtt)
    fehler_summe = zeichen_summe = gleich = zeilen_gleich = zeit_gleich = lage_gleich = 0
    for s in soll:
        i = next((x for x in ist if abs(x["start"] - s["start"]) < 0.05), None)
        t = i["text"] if i else ""
        f = abstand(s["text"], t)
        fehler_summe += f
        zeichen_summe += len(s["text"])
        gleich += f == 0
        zeilen_gleich += bool(i) and t.count("\n") == s["text"].count("\n")
        zeit_gleich += bool(i) and abs(i["ende"] - s["ende"]) < 0.05
        lage_gleich += bool(i) and i["oben"] == s["oben"]
        print("%5.1f %s %-45s | %s" % (s["start"], "=" if f == 0 else "%d" % f, s["text"].replace("\n", " / "), t.replace("\n", " / ") if i else "(fehlt)"))
    print("Cues %d von %d gleich, Zeilen %d, Zeiten %d, Lage %d; Zeichenfehler %d von %d (%.1f %%); erkannt %d Cues" % (
        gleich, len(soll), zeilen_gleich, zeit_gleich, lage_gleich, fehler_summe, zeichen_summe, 100 * fehler_summe / zeichen_summe, len(ist)))
    return fehler_summe


if __name__ == "__main__":
    if len(sys.argv) in (3, 4) and sys.argv[1] == "erzeugen":
        erzeugen(sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else "")
    elif len(sys.argv) == 5 and sys.argv[1] == "bewerten":
        bewerten(sys.argv[2], sys.argv[3], sys.argv[4])
    else:
        sys.exit(__doc__)
