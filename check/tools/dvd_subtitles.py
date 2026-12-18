"""dvd-pal-subtitles: like dvd-pal-two-chapters (one title, two chapters, two audio tracks), plus two
DVD image subtitles (dvdsub, substream 0x20 `de` and 0x21 `en`) with the palette in the PGC and attributes in the
VTSI. One display lies in the second cell, so that the time base is checked across the cell boundary.

The displays come from a `.sup` (pgs.py), ffmpeg encodes them as dvdsub: white rectangle with a
black border, transparent background. Times in the expected values are seconds from the start of the title (like the chapters).
"""

import json
import os
import subprocess

import dvd
import pgs

NAME = "dvd-pal-subtitles"
TRACKS = [  # (language in the IFO, B form, displays [(start, end, (x, y, w, h))])
    ("de", "ger", [(1.0, 2.5, (100, 460, 200, 40)), (6.5, 8.0, (300, 500, 120, 30))]),
    ("en", "eng", [(3.0, 4.0, (200, 480, 160, 36))]),
]


def generate(target, tmp):
    dvd.SUBTITLES = []
    for i, (language, b, displays) in enumerate(TRACKS):
        sup = os.path.join(tmp, "dvd-subtitles-%d.sup" % i)
        pgs.write_sup(sup, displays, 720, 576)
        dvd.SUBTITLES.append((language, b, sup))
    try:
        expected = dvd.generate(target, tmp, name=NAME)
    finally:
        dvd.SUBTITLES = []
    expected["subtitles"] = [{"stream_id": 0x20 + i, "format": "vobsub", "file_language": s, "language": b, "forced": False,
                              "resolution": [720, 576],
                              "displays": [{"start": a, "end": e, "x": r[0], "y": r[1], "width": r[2], "height": r[3]}
                                           for a, e, r in displays]}
                             for i, (s, b, displays) in enumerate(TRACKS)]
    return expected


def verify(expected, target):
    errors = dvd.verify(expected, target)
    vob = os.path.join(target, expected["file"], "VIDEO_TS", "VTS_01_1.VOB")
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", vob],
                         capture_output=True, text=True, check=False).stdout
    ids = sorted(int(s["id"], 16) for s in json.loads(out or "{}").get("streams", []) if s.get("codec_name") == "dvd_subtitle")
    if ids != [u["stream_id"] for u in expected["subtitles"]]:
        errors.append("dvdsub streams %s instead of %s" % ([hex(i) for i in ids], [hex(u["stream_id"]) for u in expected["subtitles"]]))
    return errors
