"""bdmv-subtitles: like bdmv-two-clips (playlist 00000.mpls with two clips), plus two PGS tracks
(PID 0x1200 `deu`, 0x1201 `eng`) in both clips, listed in the STN of the playlist and in the CLPI. One
display lies in the second clip, so that the time base of the playlist (IN/OUT of the PlayItems) is checked.

pgs.py writes the `.sup` per clip (white rectangle with black border); ffmpeg copies it with `-copyts`
into the M2TS. Times in the expected values are seconds from the start of the playlist (like the chapters).
"""

import json
import os
import subprocess

import bdmv
import pgs

NAME = "bdmv-subtitles"
TRACKS = [  # (language in the file, B form, displays in playlist time [(start, end, (x, y, w, h))])
    ("deu", "ger", [(1.0, 2.0, (100, 900, 400, 60)), (7.0, 8.5, (700, 960, 300, 50))]),
    ("eng", "eng", [(4.0, 5.0, (200, 940, 320, 56))]),
]


def clip_bounds():
    bounds, t = [], 0.0
    for frames in bdmv.CLIPS:
        d = frames * bdmv.RATE[1] / bdmv.RATE[0]
        bounds.append((t, t + d))
        t += d
    return bounds


def generate(target, tmp):
    bdmv.PG = []
    for i, (language, b, displays) in enumerate(TRACKS):
        sups = []
        for k, (start, end) in enumerate(clip_bounds()):
            sup = os.path.join(tmp, "bdmv-subtitles-%d-%d.sup" % (i, k))
            pgs.write_sup(sup, [(a - start, e - start, r) for a, e, r in displays if start <= a < end], 1920, 1080)
            sups.append(sup)
        bdmv.PG.append((language, b, sups))
    try:
        expected = bdmv.generate(target, tmp, folder_name=NAME)
    finally:
        bdmv.PG = []
    expected["subtitles"] = [{"pid": bdmv.PG_PID + i, "format": "pgs", "file_language": s, "language": b, "forced": False,
                              "resolution": [1920, 1080],
                              "displays": [{"start": a, "end": e, "x": r[0], "y": r[1], "width": r[2], "height": r[3]}
                                           for a, e, r in displays]}
                             for i, (s, b, displays) in enumerate(TRACKS)]
    return expected


def verify(expected, target):
    errors = bdmv.verify(expected, target)
    for clip in expected["playlists"][0]["clips"]:
        m2ts = os.path.join(target, expected["file"], "BDMV", "STREAM", clip["clip"] + ".m2ts")
        out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", m2ts],
                             capture_output=True, text=True, check=False).stdout
        pids = sorted(int(s["id"], 16) for s in json.loads(out or "{}").get("streams", [])
                      if s.get("codec_name") == "hdmv_pgs_subtitle")
        if pids != [u["pid"] for u in expected["subtitles"]]:
            errors.append("%s: PGS PIDs %s" % (clip["clip"], [hex(p) for p in pids]))
    return errors
