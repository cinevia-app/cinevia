"""dvd-pal-angles: like dvd-pal-subtitles (one title, 250 frames, two chapters, audio, VobSub `de`), but chapter 2
(frames 150 to 249) is an angle block with two angles (server session 28, job 22 item 3).

Angle 1 shows frames 150 to 249 like the other DVDs, angle 2 the same time with the frame counter from 1150
and a display at a different place. The angle part is interleaved in the VOB: one ILVU per two VOBUs, the ILVUs
of the two angles alternating (A1, A2, A1, A2, ...). Every NAV packet carries in the DSI what a player
needs (field offsets as in libdvdread nav_types.h): NV_PCK_LBN, VOBU_EA, SML_PBI with category (ILVU, start and
end of the unit), ILVU_EA, NXT_ILVU_SA and NXT_ILVU_SIZE, plus SML_AGLI per angle. Cells 2 and 3 are
the angle block (block type 1, first and last, seamless, interleaved, seamless angle change) with C_FILVU_EA.

Expected for the server: the title stream is cell 1 and the ILVUs of angle 1 one after the other (counter 0 to 249),
the subtitles from the stream are the displays of angle 1 with times from the start of the title, the chapters at 0 and 6 s.
"""

import hashlib
import json
import os
import struct
import subprocess
import tempfile

import dvd
import pgs
import test_media as tm

NAME = "dvd-pal-angles"
SECTOR = dvd.SECTOR
ILVU_VOBUS = 2
ANGLE2_COUNTER = 1000
# Subtitles `de`: one display in cell 1, one in the angle block; angle 2 shows it elsewhere
DISPLAYS = [(1.0, 2.5, (100, 460, 200, 40)), (7.0, 8.0, (300, 500, 120, 30))]
DISPLAYS_A2 = [(1.0, 2.5, (100, 460, 200, 40)), (7.0, 8.0, (60, 80, 120, 30))]


def dsi_offset(d, o):
    """Byte of the DSI data in the NAV sector at o (PES 0xBF with substream 1), otherwise None."""
    i = o + 14 + (d[o + 13] & 7)
    while i + 7 <= o + SECTOR and d[i:i + 3] == b"\x00\x00\x01":
        n = struct.unpack(">H", d[i + 4:i + 6])[0]
        if d[i + 3] == 0xBF and d[i + 6] == 1:
            return i + 7
        i += 6 + n
    return None


def vobu_blocks(d, vobus, n):
    """[(first sector, sectors)] per VOBU."""
    starts = [s for s, _ in vobus] + [n]
    return [(a, b - a) for a, b in zip(starts, starts[1:])]


def generate(target, tmp):
    folder = os.path.join(target, NAME, "VIDEO_TS")
    os.makedirs(folder, exist_ok=True)
    streams = []
    for k, (displays, start) in enumerate([(DISPLAYS, 0), (DISPLAYS_A2, ANGLE2_COUNTER)]):
        sup = os.path.join(tmp, "dvd-angle-%d.sup" % k)
        pgs.write_sup(sup, displays, 720, 576)
        dvd.SUBTITLES = [("de", "ger", sup)]
        try:
            path = os.path.join(tmp, "angle-%d.vob" % k)
            dvd.generate_vob(path, start=start)
        finally:
            dvd.SUBTITLES = []
        with open(path, "rb") as f:
            d = f.read()
        vobus, n = dvd.read_vob(path)
        streams.append((d, vobus, n))
    (d1, v1, n1), (d2, v2, n2) = streams
    zero = v1[0][1]
    boundary = zero + dvd.CHAPTER_FRAMES[1] * 90000 // 25
    i1 = next(i for i, (_, p) in enumerate(v1) if p == boundary)
    i2 = next((i for i, (_, p) in enumerate(v2) if p == boundary), None)
    if i2 is None or [p for _, p in v1[i1:]] != [p for _, p in v2[i2:]]:
        raise SystemExit("angle 2 has different VOBU boundaries than angle 1")
    b1, b2 = vobu_blocks(d1, v1, n1), vobu_blocks(d2, v2, n2)
    # Cell 1 from angle 1, then the ILVUs alternating
    out = bytearray()
    new_vobus = []           # [(new sector, pts, angle or 0, ilvu number, sectors)]
    for (s, length), (_, pts) in zip(b1[:i1], v1[:i1]):
        new_vobus.append((len(out) // SECTOR, pts, 0, -1, length))
        out += d1[s * SECTOR:(s + length) * SECTOR]
    angle_vobus = len(v1) - i1
    ilvus = [list(range(i, min(i + ILVU_VOBUS, angle_vobus))) for i in range(0, angle_vobus, ILVU_VOBUS)]
    position = {}            # (angle, ilvu) -> (first sector, sectors)
    for u, group in enumerate(ilvus):
        for w, (d, b, v, i0) in enumerate([(d1, b1, v1, i1), (d2, b2, v2, i2)], start=1):
            begin = len(out) // SECTOR
            for j in group:
                s, length = b[i0 + j]
                new_vobus.append((len(out) // SECTOR, v[i0 + j][1], w, u, length))
                out += d[s * SECTOR:(s + length) * SECTOR]
            position[(w, u)] = (begin, len(out) // SECTOR - begin)
    n = len(out) // SECTOR
    # DSI per NAV packet
    for sector, _, w, u, length in new_vobus:
        o = sector * SECTOR
        q = dsi_offset(out, o)
        if q is None:
            raise SystemExit("no DSI in the NAV packet at sector %d" % sector)
        dvd.put(out, q + 4, struct.pack(">II", sector, length - 1))           # NV_PCK_LBN, VOBU_EA
        if w == 0:
            continue
        begin, size = position[(w, u)]
        first = sector == begin
        last = sector + length == begin + size
        category = 0x4000 | (0x2000 if first else 0) | (0x1000 if last else 0)
        following = position.get((w, u + 1))
        nxt = (following[0] - sector, following[1]) if following else (0x7FFFFFFF, 0)
        dvd.put(out, q + 32, struct.pack(">HIIH", category, begin + size - 1 - sector, nxt[0], nxt[1]))
        for k in (1, 2):    # SML_AGLI: next ILVU per angle
            z = position.get((k, u + 1))
            dvd.put(out, q + 180 + 6 * (k - 1), struct.pack(">IH", (z[0] - sector) if z else 0x7FFFFFFF, z[1] if z else 0))
    with open(os.path.join(folder, "VTS_01_1.VOB"), "wb") as f:
        f.write(out)
    # Cells: 1 normal, 2 and 3 the angle block
    first1, last1 = position[(1, 0)], position[(1, len(ilvus) - 1)]
    first2, last2 = position[(2, 0)], position[(2, len(ilvus) - 1)]
    vobu_a = lambda w: [s for s, _, x, _, _ in new_vobus if x == w]
    frames2 = dvd.FRAMES - dvd.CHAPTER_FRAMES[1]
    cells = [
        (dvd.CHAPTER_FRAMES[1], 0, vobu_a(0)[-1], vobu_a(0)[-1] + new_vobus[i1 - 1][4] - 1),
        (frames2, first1[0], vobu_a(1)[-1], last1[0] + last1[1] - 1, 0x5D, first1[0] + first1[1] - 1),
        (frames2, first2[0], vobu_a(2)[-1], last2[0] + last2[1] - 1, 0xDD, first2[0] + first2[1] - 1),
    ]
    dvd.SUBTITLES = [("de", "ger", None)]
    try:
        dvd.write_vts(folder, n, [(s, p) for s, p, _, _, _ in sorted(new_vobus)], cells, programs=[1, 2])
    finally:
        dvd.SUBTITLES = []
    dvd.write_vmg(folder, angles=2)
    duration = dvd.FRAMES / 25
    st = tm.Strip(720, 576)
    return {
        "name": NAME, "file": NAME, "container": "video_ts", "duration": duration,
        "title": [{"number": 1, "title_set": 1, "chapters": 2, "angles": 2, "duration": duration,
                   "cells": [{"cell_number": i + 1, "frames": z[0], "first_sector": z[1], "last_sector": z[3],
                              "angles": [0, 1, 2][i]} for i, z in enumerate(cells)],
                   "ilvus_per_angle": len(ilvus), "ilvu_vobus": ILVU_VOBUS,
                   "title_stream_bytes": sum(length for _, _, w, _, length in new_vobus if w in (0, 1)) * SECTOR,
                   "title_stream_sha256": hashlib.sha256(angle_path(out, [(z[1], z[3]) for z in cells], 1)).hexdigest(),
                   "title_stream_angle2_bytes": sum(length for _, _, w, _, length in new_vobus if w in (0, 2)) * SECTOR,
                   "title_stream_angle2_sha256": hashlib.sha256(angle_path(out, [(z[1], z[3]) for z in cells], 2)).hexdigest()}],
        "video": {"codec": "mpeg2video", "width": 720, "height": 576, "frame_rate": "25/1", "frame_rate_value": 25.0,
                  "frames": dvd.FRAMES, "scan": "progressive", "norm": "pal", "aspect_ratio": "16:9", "hdr": "sdr",
                  "color_space": "bt601", "transfer": "bt601", "bit_depth": 8,
                  "counter": dict(st.layout(), counts="frames", timecode_rate=25),
                  "angle2_counter_from": ANGLE2_COUNTER},
        "audio": [{"track": i + 1, "stream_id": 0x80 + i, "codec": "ac3", "file_language": s, "language": b, "channels": k,
                   "sample_rate": 48000, "frequencies": [g + 10 * j for j in range(k)]} for i, (s, b, g, k) in enumerate(dvd.AUDIO)],
        "subtitles": [{"stream_id": 0x20, "format": "vobsub", "file_language": "de", "language": "ger", "forced": False,
                       "resolution": [720, 576],
                       "displays": [{"start": a, "end": e, "x": r[0], "y": r[1], "width": r[2], "height": r[3]} for a, e, r in DISPLAYS]}],
        "chapters": [{"number": i + 1, "start": b / 25, "title": "Chapter %d" % (i + 1)} for i, b in enumerate(dvd.CHAPTER_FRAMES)],
        "click": {"frequency": tm.CLICK_HZ, "duration": tm.CLICK_S, "times": "every full second"},
    }


def angle_path(d, cells, angle):
    """Bytes of one angle: cell 1, then from the angle cell the ILVU chain via the DSI (independent of the core)."""
    (a, e), z = cells[0], cells[angle]
    out = d[a * SECTOR:(e + 1) * SECTOR]
    s = z[0]
    while s <= z[1]:
        q = dsi_offset(d, s * SECTOR)
        category, end, nxt = struct.unpack(">HII", d[q + 32:q + 42])
        if not category & 0x4000:
            raise ValueError("sector %d: no ILVU" % s)
        out += d[s * SECTOR:(s + end + 1) * SECTOR]
        if nxt in (0, 0x7FFFFFFF):
            break
        s += nxt
    return out


def verify(expected, target):
    errors = []
    folder = os.path.join(target, expected["file"], "VIDEO_TS")
    try:
        vmg = open(os.path.join(folder, "VIDEO_TS.IFO"), "rb").read()
        vts = open(os.path.join(folder, "VTS_01_0.IFO"), "rb").read()
        d = open(os.path.join(folder, "VTS_01_1.VOB"), "rb").read()
    except OSError as e:
        return [str(e)]
    t = expected["title"][0]
    tt = dvd.u32(vmg, 0xC4) * SECTOR
    if (vmg[tt + 8 + 1], dvd.u16(vmg, tt + 8 + 2)) != (t["angles"], t["chapters"]):
        errors.append("TT_SRPT: %d angles, %d chapters" % (vmg[tt + 8 + 1], dvd.u16(vmg, tt + 8 + 2)))
    pgci = dvd.u32(vts, 0xCC) * SECTOR
    k = pgci + dvd.u32(vts, pgci + 8 + 4)
    zo = dvd.u16(vts, k + 0xE8)
    cells = [(dvd.u32(vts, k + zo + 24 * i + 8), dvd.u32(vts, k + zo + 24 * i + 20)) for i in range(vts[k + 3])]
    categories = [vts[k + zo + 24 * i] for i in range(vts[k + 3])]
    if cells != [(z["first_sector"], z["last_sector"]) for z in t["cells"]] or categories != [0, 0x5D, 0xDD]:
        errors.append("cells %s, categories %s" % (cells, [hex(x) for x in categories]))
    zt = vts[k + 4:k + 8]
    duration = sum(((x >> 4) * 10 + (x & 15)) * f for x, f in zip(zt[:3], (3600, 60, 1))) + (((zt[3] & 0x3F) >> 4) * 10 + (zt[3] & 15)) / 25
    if abs(duration - t["duration"]) > 0.001:
        errors.append("PGC playback time %.3f instead of %.3f" % (duration, t["duration"]))
    for w, expected_counter in ((1, list(range(250))), (2, list(range(150)) + list(range(1150, 1250)))):
        try:
            b = angle_path(d, cells, w)
        except (ValueError, struct.error, TypeError) as e:
            errors.append("angle %d: %s" % (w, e))
            continue
        key = "title_stream" if w == 1 else "title_stream_angle%d" % w
        if (len(b), hashlib.sha256(b).hexdigest()) != (t.get(key + "_bytes"), t.get(key + "_sha256")):
            errors.append("angle %d: %d bytes instead of %s or checksum differs" % (w, len(b), t.get(key + "_bytes")))
        with tempfile.NamedTemporaryFile(suffix=".vob") as tmp:
            tmp.write(b)
            tmp.flush()
            z = [o for o, _, _ in tm.all_counters(tmp.name, expected["video"]["counter"], 8)]
            if z != expected_counter:
                k0 = next((i for i, (x, y) in enumerate(zip(z, expected_counter)) if x != y), min(len(z), len(expected_counter)))
                errors.append("angle %d: counter differs from frame %d (%d frames)" % (w, k0, len(z)))
            out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=id,codec_name", "-of", "json", tmp.name],
                                 capture_output=True, text=True, check=False).stdout
            if not any(s.get("codec_name") == "dvd_subtitle" for s in json.loads(out or "{}").get("streams", [])):
                errors.append("angle %d: no dvdsub stream" % w)
    return errors
