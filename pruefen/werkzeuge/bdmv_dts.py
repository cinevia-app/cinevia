"""bdmv-dts: Blu-ray-Ordner mit DTS fuer den Begleitton (Auftrag Server 70). Zwei Clips (10 s und 8 s, 320x180 H.264,
PID 0x1011) in Playlist 00800.mpls; Ton: DTS 5.1 `eng` (PID 0x1100, Codierung 0x82) und AC-3 2.0 `ger` (PID 0x1101).
Im zweiten Clip fehlt der DTS-Ton von 3,0 bis 3,5 s (Luecke, die der Begleitton als Stille traegt). Englisch hat also
nur DTS und braucht einen Begleitton, Deutsch nicht.

Nicht im Repo; die Tests erzeugen den Ordner bei Bedarf:

    python3 pruefen/werkzeuge/bdmv_dts.py <ziel>     # legt <ziel>/bdmv-dts an, schreibt das Soll als JSON auf stdout
"""

import json
import os
import sys

import bdmv
import testmedien as tm

NAME = "bdmv-dts"
PLAYLIST = 800
TON = [  # wie bdmv.TON: (Codierung, Sprache in der Datei, B-Form, Grundton, Kanaele)
    (0x82, "eng", "eng", 0, 6),       # DTS
    (0x81, "deu", "ger", 0, 2),       # AC-3
]
CLIPS = [10.0, 8.0]
LUECKE = (1, 3.0, 3.5)                # Clip, von, bis (Sekunden ab Clipbeginn)


def ton(seed, dauer):
    """Nicht periodisch, unter 2 kHz: zwei frequenzmodulierte Toene mit Huellkurve."""
    return ("aevalsrc=exprs='0.25*sin(2*PI*(300+%d+180*sin(0.37*t+%g))*t)*(0.6+0.4*sin(1.3*t+%g))"
            "+0.15*sin(2*PI*(900+250*sin(0.23*t+%g))*t)':s=48000:d=%g" % (int(seed * 37) % 200, seed, seed, seed * 2, dauer))


def erzeuge_clip(pfad, k, dauer):
    a1 = "[1:a]pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0"
    if LUECKE[0] == k:
        a1 += ",aselect='not(between(t,%g,%g))'" % LUECKE[1:]
    tm.ffmpeg(["-f", "lavfi", "-i", "testsrc2=s=320x180:r=24000/1001:d=%g" % dauer,
               "-f", "lavfi", "-i", ton(k + 1, dauer), "-f", "lavfi", "-i", ton(k + 7, dauer),
               "-filter_complex", a1 + "[a1];[2:a]pan=stereo|FL=c0|FR=0.7*c0[a2]", "-t", "%g" % dauer,
               "-map", "0:v", "-map", "[a1]", "-map", "[a2]", "-c:v", "libx264", "-preset", "ultrafast", "-g", "24",
               "-pix_fmt", "yuv420p", "-c:a:0", "dca", "-strict", "-2", "-b:a:0", "1509k", "-c:a:1", "ac3", "-b:a:1", "192k",
               "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=deu",
               "-streamid", "0:%d" % bdmv.VIDEO_PID, "-streamid", "1:%d" % bdmv.TON_PID, "-streamid", "2:%d" % (bdmv.TON_PID + 1),
               "-f", "mpegts", "-mpegts_m2ts_mode", "1", pfad])


def erzeuge(ziel, tmp=None):
    b = os.path.join(ziel, NAME, "BDMV")
    for d in ("PLAYLIST", "CLIPINF", "STREAM", "BACKUP"):
        os.makedirs(os.path.join(b, d), exist_ok=True)
    clips, info = [], []
    alt = (bdmv.TON, bdmv.PG, bdmv.KAPITEL_IM_CLIP)
    bdmv.TON, bdmv.PG, bdmv.KAPITEL_IM_CLIP = TON, [], [[0.0] for _ in CLIPS]
    try:
        for k, dauer in enumerate(CLIPS):
            name = "%05d" % k
            m2ts = os.path.join(b, "STREAM", name + ".m2ts")
            erzeuge_clip(m2ts, k, dauer)
            eintraege, erste, pakete = bdmv.lies_m2ts(m2ts)
            ende = erste + round(dauer * 90000)
            bdmv.schreibe_clpi(os.path.join(b, "CLIPINF", name + ".clpi"), eintraege, erste, ende, pakete)
            clips.append((name, erste // 2, ende // 2))
            info.append({"clip": name, "in_45khz": erste // 2, "out_45khz": ende // 2, "einstiegspunkte": len(eintraege)})
        bdmv.schreibe_mpls(os.path.join(b, "PLAYLIST", "%05d.mpls" % PLAYLIST), clips)
    finally:
        bdmv.TON, bdmv.PG, bdmv.KAPITEL_IM_CLIP = alt
    bdmv.schreibe_index(os.path.join(b, "index.bdmv"))
    bdmv.schreibe_movieobject(os.path.join(b, "MovieObject.bdmv"))
    for n in ("index.bdmv", "MovieObject.bdmv"):
        with open(os.path.join(b, n), "rb") as q, open(os.path.join(b, "BACKUP", n), "wb") as z:
            z.write(q.read())
    return {"name": NAME, "playlist": "%05d.mpls" % PLAYLIST, "dauer": sum(CLIPS), "clips": info,
            "audio": [{"pid": bdmv.TON_PID, "codec": "dts", "sprache": "eng", "kanaele": 6},
                      {"pid": bdmv.TON_PID + 1, "codec": "ac3", "sprache": "ger", "kanaele": 2}],
            "luecke": {"clip": LUECKE[0], "von": LUECKE[1], "bis": LUECKE[2]}}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    print(json.dumps(erzeuge(sys.argv[1]), indent=1))
