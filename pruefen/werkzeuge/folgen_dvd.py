"""Folgen-DVD fuer den Umwandler-Test (Server-Sitzung 16): ein Titelsatz, zwei Titel wie zwei Folgen einer
Serie (16 und 17 Minuten, je drei Kapitel = drei Zellen), ein VOB, PAL 16:9, eine AC-3-Spur. Die Laengen
liegen im Bereich, in dem der Server ein Serien-Abbild in Folgen teilt (15 bis 90 Minuten), und
unterscheiden sich, damit die Titel nicht als Doppel gelten. Niedrige Bitrate (300 kbit/s), damit das
Abbild klein bleibt (rund 90 MB). Nicht Teil der Standard-Testmedien (zu lang fuer CI).

    python3 -I werkzeuge/folgen_dvd.py ZIELORDNER        # ZIELORDNER/Testserie S01E01-E02/VIDEO_TS
    hdiutil makehybrid -udf -o "Testserie S01E01-E02.iso" "ZIELORDNER/Testserie S01E01-E02"

Die IFO schreibt werkzeuge/dvd.py (mehrere Titel ueber `titel` und `kapitel`).
"""

import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dvd  # noqa: E402

NAME = "Testserie S01E01-E02"
RATE = 25
# Kapitel (Zellen) je Folge in Minuten ab Beginn der Folge; Folge 1 16 min, Folge 2 17 min
FOLGEN = [([0, 6, 11], 16), ([0, 6, 12], 17)]


def erzeuge_vob(pfad, bilder):
    dauer = bilder / RATE
    args = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=%g" % dauer,
            "-map", "0:v", "-map", "1:a", "-frames:v", str(bilder), "-target", "pal-dvd", "-aspect", "16:9",
            "-flags", "+cgop", "-sc_threshold", "1000000000", "-b:v", "300k", "-maxrate", "600k",
            "-c:a", "ac3", "-b:a", "64k", "-ac", "2", pfad]
    subprocess.run(args, check=True)


def main(ziel):
    ordner = os.path.join(ziel, NAME, "VIDEO_TS")
    os.makedirs(ordner, exist_ok=True)
    dvd.TON = [("en", "eng", 440, 2)]
    grenzen_bild, beginn = [], 0
    for kap, minuten in FOLGEN:
        grenzen_bild += [beginn + m * 60 * RATE for m in kap]
        beginn += minuten * 60 * RATE
    bilder = beginn
    vob = os.path.join(ordner, "VTS_01_1.VOB")
    erzeuge_vob(vob, bilder)
    vobus, n = dvd.lies_vob(vob)
    start = vobus[0][1]
    index = []
    for b in grenzen_bild:
        pts = start + b * 90000 // RATE
        i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
        if i is None:
            raise SystemExit("keine VOBU bei Bild %d" % b)
        index.append(i)
    zellen = []
    for k, i in enumerate(index):
        j = index[k + 1] if k + 1 < len(index) else len(vobus)
        letzter = (vobus[j][0] if j < len(vobus) else n) - 1
        b = (grenzen_bild[k + 1] if k + 1 < len(grenzen_bild) else bilder) - grenzen_bild[k]
        zellen.append((b, vobus[i][0], vobus[j - 1][0], letzter))
    titel, z = [], 0
    for kap, _ in FOLGEN:
        titel.append(list(range(z, z + len(kap))))
        z += len(kap)
    dvd.schreibe_vts(ordner, n, vobus, zellen, titel=titel)
    dvd.schreibe_vmg(ordner, kapitel=[len(k) for k, _ in FOLGEN])
    print(json.dumps({"name": NAME, "titel": [{"nummer": t + 1, "dauer": m * 60, "kapitel": len(k)} for t, (k, m) in enumerate(FOLGEN)],
                      "vobus": len(vobus), "sektoren": n}))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    main(sys.argv[1])
