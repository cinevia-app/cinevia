"""bdmv-angles: like bdmv-subtitles (playlist 00000.mpls with two clips, PGS `deu`), but the second PlayItem has
two angles (server session 28, job 22 item 3): angle 1 is clip 00001 as before, angle 2 the separate clip
00002 with the same times, the frame counter from 1144 instead of 144 and the display at a different place. The PlayItem
carries is_multi_angle and the angle block before the STN (libbluray mpls_parse.c).

Expected for the server: title stream, HLS, chapters and subtitles from the stream take angle 1, so the same
values as bdmv-subtitles with one track.
"""

import json
import os
import subprocess

import bdmv
import bdmv_subtitles
import pgs

NAME = "bdmv-angles"
ANGLE2_OFFSET = 1000
TRACKS = [("deu", "ger", [(1.0, 2.0, (100, 900, 400, 60)), (7.0, 8.5, (700, 960, 300, 50))])]
DISPLAYS_A2 = [(7.0, 8.5, (60, 80, 300, 50))]


def generate(target, tmp):
    bounds = bdmv_subtitles.clip_bounds()
    bdmv.PG = []
    for i, (language, b, displays) in enumerate(TRACKS):
        sups = []
        for k, (start, end) in enumerate(bounds):
            sup = os.path.join(tmp, "bdmv-angles-%d-%d.sup" % (i, k))
            pgs.write_sup(sup, [(a - start, e - start, r) for a, e, r in displays if start <= a < end], 1920, 1080)
            sups.append(sup)
        bdmv.PG.append((language, b, sups))
    start, end = bounds[1]
    a2 = os.path.join(tmp, "bdmv-angles-a2.sup")
    pgs.write_sup(a2, [(a - start, e - start, r) for a, e, r in DISPLAYS_A2], 1920, 1080)
    bdmv.ANGLES = {1: [(ANGLE2_OFFSET, [a2])]}
    try:
        expected = bdmv.generate(target, tmp, folder_name=NAME)
    finally:
        bdmv.PG = []
        bdmv.ANGLES = {}
    expected["subtitles"] = [{"pid": bdmv.PG_PID + i, "format": "pgs", "file_language": s, "language": b, "forced": False,
                              "resolution": [1920, 1080],
                              "displays": [{"start": a, "end": e, "x": r[0], "y": r[1], "width": r[2], "height": r[3]}
                                           for a, e, r in displays]}
                             for i, (s, b, displays) in enumerate(TRACKS)]
    return expected


def angles_of_items(d):
    """Per PlayItem the clips of angles 2 and up (like the core: is_multi_angle, count, 10 bytes per angle)."""
    import struct
    pl = struct.unpack(">I", d[8:12])[0]
    n = struct.unpack(">H", d[pl + 6:pl + 8])[0]
    p, out = pl + 10, []
    for _ in range(n):
        length = struct.unpack(">H", d[p:p + 2])[0]
        b = p + 2
        clips = []
        if struct.unpack(">H", d[b + 9:b + 11])[0] & 0x10:
            for w in range(d[b + 32] - 1):
                clips.append(d[b + 34 + 10 * w:b + 39 + 10 * w].decode())
        out.append(clips)
        p = b + length
    return out


def verify(expected, target):
    import test_media as tm
    errors = bdmv.verify(expected, target)
    stream = os.path.join(target, expected["file"], "BDMV", "STREAM")
    with open(os.path.join(target, expected["file"], "BDMV", "PLAYLIST", "00000.mpls"), "rb") as f:
        angles = angles_of_items(f.read())
    expected_angles = [[w["clip"] for w in c.get("angles", [])] for c in expected["playlists"][0]["clips"]]
    if angles != expected_angles:
        errors.append("angles of the PlayItems %s instead of %s" % (angles, expected_angles))
    for c in expected["playlists"][0]["clips"]:
        for w in c.get("angles", []):
            m2ts = os.path.join(stream, w["clip"] + ".m2ts")
            z = [o for o, _, _ in tm.all_counters(m2ts, expected["video"]["counter"], 8)]
            if z != list(range(w["first_frame"], w["first_frame"] + c["frames"])):
                errors.append("angle clip %s: counter %s..." % (w["clip"], z[:3]))
            out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", m2ts],
                                 capture_output=True, text=True, check=False).stdout
            if not any(s.get("codec_name") == "hdmv_pgs_subtitle" for s in json.loads(out or "{}").get("streams", [])):
                errors.append("angle clip %s: no PGS" % w["clip"])
    return errors
