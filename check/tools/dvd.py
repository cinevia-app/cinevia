"""Mini VIDEO_TS: one title with two chapters (two programs, two cells) and two audio tracks.
Counterpart of the reader in the core (CineviaCore/Sources/CineviaCore/DVD/DVDDisc.swift); field offsets as in
libdvdread (ifo_types.h).

VTS_01_1.VOB comes from ffmpeg (`-target pal-dvd`, MPEG-2 720x576 25 frames/s, 16:9, AC-3). The muxer
puts a NAV packet (PCI/DSI) at every I-frame, but leaves its content empty; readers that only evaluate
the IFO (the core, lsdvd) do not mind, players with menu navigation (libdvdnav) see no jump addresses
in the VOBUs. Subtitles are missing: ffmpeg cannot turn text into DVD image subtitles.
Chapters lie on GOP boundaries: a forced I-frame shortly after a boundary does not get its own VOBU
from the muxer, so a cell cannot start there.

File layout, 2048 bytes per sector:
  VIDEO_TS.IFO  sector 0: VMGI_MAT with first-play PGC (JumpTT 1) at 0x400, sector 1: TT_SRPT
  VTS_01_0.IFO  sector 0: VTSI_MAT, 1: VTS_PTT_SRPT, 2: VTS_PGCIT, 3: VTS_C_ADT, 4: VTS_VOBU_ADMAP
  .BUP          copies of the IFO
"""

import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_media as tm  # noqa: E402

NAME = "dvd-pal-two-chapters"
SECTOR = 2048
FRAMES, RATE = 250, (25, 1)
CHAPTER_FRAMES = [0, 150]             # chapter 2 starts at 6.0 s, on a GOP boundary (GOP 15)
AUDIO = [  # (language in the IFO, B form, base tone, channels)
    ("de", "ger", 440, 2),
    ("en", "eng", 660, 2),
]
# Image subtitles, only for dvd-pal-subtitles (dvd_subtitles.py sets them): [(language in the IFO, B form,
# .sup file)]. ffmpeg encodes them as dvdsub (substream 0x20 + n) with PALETTE; the same palette is in the
# color table of the PGC as YCrCb.
SUBTITLES = []
PALETTE = [0x000000, 0xFFFFFF, 0x808080, 0xFF0000] + [0x000000] * 12


def ycrcb(rgb):
    """RGB -> 0x00YYCrCb (BT.601, limited range)."""
    r, g, b = rgb >> 16 & 255, rgb >> 8 & 255, rgb & 255
    y = 16 + (65.481 * r + 128.553 * g + 24.966 * b) / 255
    cb = 128 + (-37.797 * r - 74.203 * g + 112.0 * b) / 255
    cr = 128 + (112.0 * r - 93.786 * g - 18.214 * b) / 255
    return round(y) << 16 | round(cr) << 8 | round(cb)


def be(fmt, *w):
    return struct.pack(">" + fmt, *w)


def pad_sectors(*parts):
    """Pad each part to a sector boundary."""
    out = b""
    for t in parts:
        out += t + bytes(-len(t) % SECTOR)
    return out


def put(buffer, o, data):
    buffer[o:o + len(data)] = data


def bcd(x):
    return (x // 10) << 4 | x % 10


# Standard of the test DVD: frames per second (rounded) and code of the frame rate in the BCD playback time
# (01 = 25, 11 = 29.97); NTSC only for generate_hard_telecine
NORM = {"rate": 25, "code": 0x40}


def playback_time(frames):
    """BCD hh mm ss, then frame rate (01 = 25, 11 = 29.97) and frames. `NORM["ifo_factor"]` falsifies the
    playback time on purpose (only generate_wrong_ifo_duration)."""
    frames = round(frames * NORM.get("ifo_factor", 1))
    s, f = divmod(frames, NORM["rate"])
    return bytes([bcd(s // 3600), bcd(s // 60 % 60), bcd(s % 60), NORM["code"] | bcd(f)])


# ---------------------------------------------------------------------------------------------
# VOB

def generate_vob(path, start=0):
    """start: first value of the frame counter (dvd_angles.py: angle 2 counts from 1000)."""
    st = tm.Strip(720, 576)
    duration = FRAMES * RATE[1] / RATE[0]
    args = ["-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25",
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "720x%d" % st.height, "-framerate", "25", "-i", "pipe:0"]
    for _, _, base_tone, channels in AUDIO:
        args += ["-f", "lavfi", "-i", tm.tone_expression(base_tone, channels, duration)]
    for _, _, sup in SUBTITLES:
        # -fix_sub_duration: the end comes from the next (clearing) set, otherwise dvdsub writes no stop
        args += ["-fix_sub_duration", "-i", sup]
    args += ["-filter_complex", "[0:v][1:v]overlay=0:0:shortest=1[v]", "-map", "[v]"]
    for i in range(len(AUDIO)):
        args += ["-map", "%d:a" % (2 + i)]
    for i in range(len(SUBTITLES)):
        args += ["-map", "%d:s" % (2 + len(AUDIO) + i)]
    # With subtitles without -frames:v (ffmpeg drops the dvdsub stream otherwise); the overlay ends with the
    # counter stream after FRAMES frames anyway
    args += ([] if SUBTITLES else ["-frames:v", str(FRAMES)])
    args += ["-target", "pal-dvd", "-aspect", "16:9", "-flags", "+cgop", "-sc_threshold", "1000000000",
             "-c:a", "ac3", "-b:a", "192k"]
    if SUBTITLES:
        # after -target (which resets the codecs); -copyts: the times of the .sup stay (otherwise the
        # subtitle stream starts at its first display)
        args += ["-c:s", "dvdsub", "-palette", ",".join("%06x" % c for c in PALETTE), "-copyts"]
    args += [path]
    tm.ffmpeg(args, stdin_chunks=tm.strip_stream(st, FRAMES, RATE, start=start))


def generate_vob_range(path, start, frames):
    """Like generate_vob, but only frames start ... start+frames-1 as a program stream of its own: its PTS
    starts again at the muxer's zero point (a cell with its own time zero point)."""
    st = tm.Strip(720, 576)
    duration = frames * RATE[1] / RATE[0]
    args = ["-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25",
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "720x%d" % st.height, "-framerate", "25", "-i", "pipe:0"]
    for _, _, base_tone, channels in AUDIO:
        args += ["-f", "lavfi", "-i", tm.tone_expression(base_tone, channels, duration)]
    args += ["-filter_complex", "[0:v][1:v]overlay=0:0:shortest=1[v]", "-map", "[v]"]
    for i in range(len(AUDIO)):
        args += ["-map", "%d:a" % (2 + i)]
    args += ["-frames:v", str(frames), "-target", "pal-dvd", "-aspect", "16:9", "-flags", "+cgop", "-sc_threshold", "1000000000",
             "-c:a", "ac3", "-b:a", "192k", path]
    tm.ffmpeg(args, stdin_chunks=tm.strip_stream(st, frames, RATE, start=start))


def generate_own_zero_point(target):
    """DVD like the standard DVD (250 frames, two chapters = two cells), but cell 2 is a program stream of
    its own with its own time zero point: the PTS jumps back by 6 s at the cell boundary (server
    session 17, the converter keeps counting across such jumps). Not part of the standard test media.

        python3 -I check/tools/dvd.py --own-zero-point TARGET_FOLDER
    """
    name = "dvd-pal-own-zero-point"
    folder = os.path.join(target, name, "VIDEO_TS")
    os.makedirs(folder, exist_ok=True)
    vob = os.path.join(folder, "VTS_01_1.VOB")
    parts = []
    for k, (start, end) in enumerate(zip(CHAPTER_FRAMES, CHAPTER_FRAMES[1:] + [FRAMES])):
        t = os.path.join(folder, "part-%d.vob" % k)
        generate_vob_range(t, start, end - start)
        parts.append(t)
    with open(vob, "wb") as out:
        for t in parts:
            with open(t, "rb") as f:
                out.write(f.read())
    boundary = os.path.getsize(parts[0]) // SECTOR
    for t in parts:
        os.remove(t)
    vobus, n = read_vob(vob)
    first = [i for i, (sec, _) in enumerate(vobus) if sec < boundary]
    second = [i for i, (sec, _) in enumerate(vobus) if sec >= boundary]
    if not first or not second or vobus[second[0]][0] != boundary:
        raise SystemExit("cell 2 does not start with a VOBU at sector %d" % boundary)
    cells = [(CHAPTER_FRAMES[1], 0, vobus[first[-1]][0], boundary - 1),
             (FRAMES - CHAPTER_FRAMES[1], boundary, vobus[second[-1]][0], n - 1)]
    write_vts(folder, n, vobus, cells)
    write_vmg(folder)
    return {"name": name, "sectors": n, "cells": [{"first_sector": z[1], "last_sector": z[3], "frames": z[0]} for z in cells],
            "pts_cell": [vobus[first[0]][1], vobus[second[0]][1]]}


def generate_hard_telecine(target):
    """NTSC DVD with hard telecine (server session 19): 10 s of film at 23.976 frames/s (240 frames),
    3:2 pulldown as burned-in fields (ffmpeg `telecine`), so 300 frames 29.97i, MPEG-2 with
    interlace flags and without `repeat_first_field` (otherwise it would be soft pulldown), two
    chapters (frame 0 and 150 = 5.005 s, GOP 15). The converter detects the pattern with `idet` (2 of 5
    frames with a repeated field) and computes 240 frames back with `fieldmatch,decimate`.

        python3 -I check/tools/dvd.py --hard-telecine TARGET_FOLDER
    """
    name = "dvd-ntsc-hard-telecine"
    folder = os.path.join(target, name, "VIDEO_TS")
    os.makedirs(folder, exist_ok=True)
    vob = os.path.join(folder, "VTS_01_1.VOB")
    frames, film = 300, 240
    args = ["-f", "lavfi", "-i", "testsrc2=size=720x480:rate=24000/1001"]
    for _, _, base_tone, channels in AUDIO:
        args += ["-f", "lavfi", "-i", tm.tone_expression(base_tone, channels, film * 1001 / 24000)]
    args += ["-map", "0:v"] + sum((["-map", "%d:a" % (1 + i)] for i in range(len(AUDIO))), [])
    args += ["-vf", "telecine=first_field=top:pattern=23,setfield=tff", "-frames:v", str(frames), "-target", "ntsc-dvd",
             "-flags", "+ilme+ildct+cgop", "-alternate_scan", "1", "-g", "15", "-sc_threshold", "1000000000",
             "-aspect", "16:9", "-c:a", "ac3", "-b:a", "192k", vob]
    tm.ffmpeg(args)
    vobus, n = read_vob(vob)
    start = vobus[0][1]
    saved = dict(NORM)
    NORM.update(rate=30, code=0xC0, video=0x4C)
    try:
        chapters = [0, 150]
        boundaries = []
        for frame in chapters:
            pts = start + frame * 90090 // 30      # 29.97: 3003 ticks per frame
            i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
            if i is None:
                raise SystemExit("no VOBU starts at frame %d (PTS %d): %s" % (frame, pts, vobus[:12]))
            boundaries.append(i)
        cells = []
        for k, i in enumerate(boundaries):
            j = boundaries[k + 1] if k + 1 < len(boundaries) else len(vobus)
            cells.append(((chapters[k + 1] if k + 1 < len(chapters) else frames) - chapters[k], vobus[i][0], vobus[j - 1][0],
                          (vobus[j][0] if j < len(vobus) else n) - 1))
        write_vts(folder, n, vobus, cells)
        write_vmg(folder, [len(chapters)])
    finally:
        NORM.clear()
        NORM.update(saved)
    return {"name": name, "frames": frames, "film_frames": film, "duration": frames * 1001 / 30000,
            "cells": [{"first_sector": z[1], "last_sector": z[3], "frames": z[0]} for z in cells]}


def generate_wrong_ifo_duration(target):
    """The standard DVD (250 frames, 10.0 s, two chapters), but its IFO states 12.0 s (PGC and cells
    20 % too long, server session 19). The server sends `duration: 12`; the converter then checks its result
    against the stream (10 s) instead of the IFO and writes that to the log.

        python3 -I check/tools/dvd.py --wrong-ifo-duration TARGET_FOLDER
    """
    name = "dvd-pal-wrong-ifo-duration"
    NORM["ifo_factor"] = 1.2
    try:
        expected = generate(target, None, name)
    finally:
        NORM.pop("ifo_factor", None)
    return {"name": name, "ifo_duration": expected["duration"] * 1.2, "stream_duration": expected["duration"], "frames": FRAMES}


def generate_bars_black_lead_in(target):
    """PAL DVD for the thumbnail (server session 23): 40 s (1000 frames), of which 8.4 s are a black lead-in
    (210 frames, chapter 1, a cell of its own), then a widescreen film 2.39:1 with letterbox bars (720x432
    picture, 72 black lines each at the top and bottom in 720x576 16:9, chapter 2). At 10 % (4 s) and 15 % (6 s)
    of the running time the picture is black, from 20 % (8 s; the next GOP starts at 8.4 s) the film. The
    converter should crop the bars (720x432, 600x253) and land at 20 %.

        python3 -I check/tools/dvd.py --bars-black-lead-in TARGET_FOLDER
    """
    name = "dvd-pal-bars-black-lead-in"
    folder = os.path.join(target, name, "VIDEO_TS")
    os.makedirs(folder, exist_ok=True)
    vob = os.path.join(folder, "VTS_01_1.VOB")
    frames, lead_in = 1000, 210
    duration = frames / 25
    args = ["-f", "lavfi", "-i", "color=black:size=720x576:rate=25:duration=%g" % (lead_in / 25),
            "-f", "lavfi", "-i", "testsrc2=size=720x432:rate=25"]
    for _, _, base_tone, channels in AUDIO:
        args += ["-f", "lavfi", "-i", tm.tone_expression(base_tone, channels, duration)]
    args += ["-filter_complex", "[1:v]pad=720:576:0:72:black[b];[0:v][b]concat=n=2:v=1:a=0[v]", "-map", "[v]"]
    for i in range(len(AUDIO)):
        args += ["-map", "%d:a" % (2 + i)]
    args += ["-frames:v", str(frames), "-target", "pal-dvd", "-aspect", "16:9", "-flags", "+cgop", "-sc_threshold", "1000000000",
             "-c:a", "ac3", "-b:a", "192k", vob]
    tm.ffmpeg(args)
    vobus, n = read_vob(vob)
    start = vobus[0][1]
    chapters = [0, lead_in]
    boundaries = []
    for frame in chapters:
        pts = start + frame * 90000 // 25
        i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
        if i is None:
            raise SystemExit("no VOBU starts at frame %d (PTS %d)" % (frame, pts))
        boundaries.append(i)
    cells = []
    for k, i in enumerate(boundaries):
        j = boundaries[k + 1] if k + 1 < len(boundaries) else len(vobus)
        cells.append(((chapters[k + 1] if k + 1 < len(chapters) else frames) - chapters[k], vobus[i][0], vobus[j - 1][0],
                      (vobus[j][0] if j < len(vobus) else n) - 1))
    write_vts(folder, n, vobus, cells)
    write_vmg(folder, [len(chapters)])
    return {"name": name, "frames": frames, "duration": duration, "lead_in": lead_in / 25, "picture": {"width": 720, "height": 432, "y": 72},
            "cells": [{"first_sector": z[1], "last_sector": z[3], "frames": z[0]} for z in cells]}


def read_vob(path):
    """VOBUs: [(sector, first video PTS)] in sectors from the start of the VOB."""
    with open(path, "rb") as f:
        d = f.read()
    if len(d) % SECTOR:
        raise SystemExit("VOB length %d is not a multiple of 2048" % len(d))
    vobus = []
    for s in range(len(d) // SECTOR):
        o = s * SECTOR
        if d[o:o + 4] != b"\x00\x00\x01\xba":
            continue
        if d[o + 14:o + 18] == b"\x00\x00\x01\xbb" and b"\x00\x00\x01\xbf" in d[o + 18:o + 64]:
            vobus.append([s, None])
            continue
        p = o + 14 + (d[o + 13] & 7)
        if vobus and vobus[-1][1] is None and d[p:p + 4] == b"\x00\x00\x01\xe0" and d[p + 7] & 0x80:
            q = p + 9
            vobus[-1][1] = (((d[q] >> 1) & 7) << 30) | (d[q + 1] << 22) | ((d[q + 2] >> 1) << 15) | (d[q + 3] << 7) | (d[q + 4] >> 1)
    return [(s, pts) for s, pts in vobus], len(d) // SECTOR


# ---------------------------------------------------------------------------------------------
# IFO

def audio_attr(language, channels):
    # AC-3, language present; 48 kHz, channels-1; language code; extension 1 = normal
    return be("BB", 0x04, channels - 1) + language.encode() + be("BBBB", 0, 1, 0, 0)


def angle_cell_not_first(z):
    """Cell of an angle block (block type 1), but not the first: does not count towards the PGC playback time."""
    return len(z) > 4 and (z[4] >> 4) & 3 == 1 and z[4] >> 6 >= 2


def pgc(cells, programs, cell_ids=None):
    """cells: [(frames, first_sector, last_vobu_sector, last_sector[, category, first_ilvu_end])]; category
    is byte 0 of the C_PBI (block mode, block type, seamless, interleaved, ...), default 0; programs: entry cell
    per program; cell_ids: id of the cell in the VOB (C_ADT), default 1, 2, ..."""
    head = bytearray(0xEC)
    put(head, 2, be("BB", len(programs), len(cells)))
    put(head, 4, playback_time(sum(z[0] for z in cells if not angle_cell_not_first(z))))
    for i in range(len(AUDIO)):
        put(head, 0x0C + 2 * i, be("H", 0x8000 | i << 8))
    if SUBTITLES:
        for i in range(len(SUBTITLES)):      # SPST_CTL: 4:3, wide, letterbox, pan&scan each on stream i
            put(head, 0x1C + 4 * i, be("I", 0x80000000 | i << 24 | i << 16 | i << 8 | i))
        for i, c in enumerate(PALETTE):
            put(head, 0xA4 + 4 * i, be("I", ycrcb(c)))
    program_map = bytes(programs) + bytes(len(programs) % 2)
    cell_table = b"".join(bytes([z[4] if len(z) > 4 else 0, 0, 0, 0]) + playback_time(z[0])
                          + be("IIII", z[1], z[5] if len(z) > 5 else 0, z[2], z[3]) for z in cells)
    positions = b"".join(be("HBB", 1, 0, c) for c in (cell_ids or range(1, len(cells) + 1)))
    o_map = 0xEC
    o_cells = o_map + len(program_map)
    o_positions = o_cells + len(cell_table)
    put(head, 0xE4, be("HHHH", 0, o_map, o_cells, o_positions))
    return bytes(head) + program_map + cell_table + positions


def first_play_pgc():
    head = bytearray(0xEC)
    put(head, 0xE4, be("H", 0xEC))
    commands = be("HHHH", 1, 0, 0, 8 + 8 - 1) + bytes.fromhex("3002000000010000")   # JumpTT 1
    return bytes(head) + commands


def write_vts(folder, vob_sectors, vobus, cells, titles=None, programs=None):
    """titles: per title its cells (indices into cells), one chapter per cell; default one title with all of them.
    programs: for a single title the entry cell per chapter (angles: the cells of a block are
    one chapter)."""
    titles = titles or [list(range(len(cells)))]
    n = len(titles)
    chapters = [programs or list(range(1, len(z) + 1)) for z in titles]
    entries = [b"".join(be("HH", t + 1, k + 1) for k in range(len(chapters[t]))) for t in range(n)]
    offsets, o = [], 8 + 4 * n
    for e in entries:
        offsets.append(o)
        o += len(e)
    ptt = bytearray(be("HHI", n, 0, o - 1) + b"".join(be("I", x) for x in offsets) + b"".join(entries))
    chains = [pgc([cells[i] for i in z], chapters[t], [i + 1 for i in z]) for t, z in enumerate(titles)]
    head = 8 + 8 * n
    srp, o = b"", head
    for t, k in enumerate(chains):
        srp += bytes([0x80 | (t + 1), 0, 0, 0]) + be("I", o)
        o += len(k)
    pgcit = be("HHI", n, 0, o - 1) + srp + b"".join(chains)
    c_adt = be("HHI", 1, 0, 8 + 12 * len(cells) - 1) + b"".join(
        be("HBBII", 1, i + 1, 0, z[1], z[3]) for i, z in enumerate(cells))
    admap = be("I", 4 + 4 * len(vobus) - 1) + b"".join(be("I", s) for s, _ in vobus)

    tables = [bytes(ptt), pgcit, c_adt, admap]
    position, o = [], 1
    for t in tables:
        position.append(o)
        o += -(-len(t) // SECTOR)
    ifo_sectors = o
    mat = bytearray(SECTOR)
    put(mat, 0, b"DVDVIDEO-VTS")
    put(mat, 0x0C, be("I", ifo_sectors * 2 + vob_sectors - 1))    # last sector of the title set
    put(mat, 0x1C, be("I", ifo_sectors - 1))
    put(mat, 0x20, be("H", 0x0011))
    put(mat, 0x80, be("I", 0x3FF))
    put(mat, 0xC4, be("I", ifo_sectors))                         # title VOB after the IFO
    put(mat, 0xC8, be("II", position[0], position[1]))           # PTT_SRPT, PGCIT
    put(mat, 0xE0, be("II", position[2], position[3]))           # C_ADT, VOBU_ADMAP
    put(mat, 0x200, be("BB", NORM.get("video", 0x5C), 0x00))     # MPEG-2, PAL (NTSC 0x4C), 16:9, 720x576/480
    put(mat, 0x202, be("H", len(AUDIO)))
    for i, (language, _, _, channels) in enumerate(AUDIO):
        put(mat, 0x204 + 8 * i, audio_attr(language, channels))
    put(mat, 0x254, be("H", len(SUBTITLES)))
    for i, (language, _, _) in enumerate(SUBTITLES):             # language present, code, extension 1 = normal
        put(mat, 0x256 + 6 * i, be("BB", 0x01, 0) + language.encode() + be("BB", 0, 1))
    ifo = pad_sectors(bytes(mat), *tables)
    assert len(ifo) == ifo_sectors * SECTOR
    for extension in ("IFO", "BUP"):
        with open(os.path.join(folder, "VTS_01_0." + extension), "wb") as f:
            f.write(ifo)
    return ifo_sectors


def write_vmg(folder, chapters=None, angles=1):
    """chapters: number of chapters per title (default one title with CHAPTER_FRAMES); angles: number of angles."""
    chapters = chapters or [len(CHAPTER_FRAMES)]
    fp = first_play_pgc()
    mat = bytearray(SECTOR)
    put(mat, 0, b"DVDVIDEO-VMG")
    vmg_sectors = 2
    put(mat, 0x0C, be("I", vmg_sectors * 2 - 1))
    put(mat, 0x1C, be("I", vmg_sectors - 1))
    put(mat, 0x20, be("H", 0x0011))
    put(mat, 0x26, be("HHB", 1, 1, 0))                            # volumes, this one, side
    put(mat, 0x3E, be("H", 1))                                    # title sets
    put(mat, 0x40, b"CINEVIA-TEST-MEDIA")
    put(mat, 0x80, be("I", 0x400 + len(fp) - 1))
    put(mat, 0x84, be("I", 0x400))                                # first-play PGC
    put(mat, 0xC4, be("I", 1))                                    # TT_SRPT
    put(mat, 0x400, fp)
    vts_start = vmg_sectors * 2                                   # after VIDEO_TS.IFO and .BUP
    tt = be("HHI", len(chapters), 0, 8 + 12 * len(chapters) - 1) + b"".join(
        be("BBHHBBI", 0x3C, angles, k, 0, 1, t + 1, vts_start) for t, k in enumerate(chapters))
    ifo = pad_sectors(bytes(mat), tt)
    for extension in ("IFO", "BUP"):
        with open(os.path.join(folder, "VIDEO_TS." + extension), "wb") as f:
            f.write(ifo)


def generate(target, tmp, name=NAME):
    folder = os.path.join(target, name, "VIDEO_TS")
    os.makedirs(folder, exist_ok=True)
    vob = os.path.join(folder, "VTS_01_1.VOB")
    generate_vob(vob)
    vobus, n = read_vob(vob)
    start = vobus[0][1]
    cells, boundaries = [], []
    for k, frame in enumerate(CHAPTER_FRAMES):
        pts = start + frame * 90000 // 25
        i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
        if i is None:
            raise SystemExit("no VOBU starts at frame %d (PTS %d): %s" % (frame, pts, vobus))
        boundaries.append(i)
    for k, i in enumerate(boundaries):
        j = boundaries[k + 1] if k + 1 < len(boundaries) else len(vobus)
        first = vobus[i][0]
        last = (vobus[j][0] if j < len(vobus) else n) - 1
        frames = (CHAPTER_FRAMES[k + 1] if k + 1 < len(CHAPTER_FRAMES) else FRAMES) - CHAPTER_FRAMES[k]
        cells.append((frames, first, vobus[j - 1][0], last))
    write_vts(folder, n, vobus, cells)
    write_vmg(folder)
    duration = FRAMES / 25
    st = tm.Strip(720, 576)
    return {
        "name": name, "file": name, "container": "video_ts",
        "duration": duration,
        "title": [{"number": 1, "title_set": 1, "chapters": len(CHAPTER_FRAMES), "angles": 1, "duration": duration,
                   "cells": [{"cell_number": i + 1, "frames": z[0], "first_sector": z[1], "last_sector": z[3]} for i, z in enumerate(cells)],
                   "vobus": len(vobus), "bytes": sum((z[3] - z[1] + 1) * SECTOR for z in cells)}],
        "video": {"codec": "mpeg2video", "width": 720, "height": 576, "frame_rate": "25/1", "frame_rate_value": 25.0, "frames": FRAMES,
                  "scan": "progressive", "norm": "pal", "aspect_ratio": "16:9", "hdr": "sdr", "color_space": "bt601",
                  "transfer": "bt601", "bit_depth": 8, "counter": dict(st.layout(), counts="frames", timecode_rate=25)},
        "audio": [{"track": i + 1, "stream_id": 0x80 + i, "codec": "ac3", "file_language": s, "language": b, "channels": k,
                   "sample_rate": 48000, "frequencies": [g + 10 * j for j in range(k)]} for i, (s, b, g, k) in enumerate(AUDIO)],
        "subtitles": [],
        "chapters": [{"number": i + 1, "start": b / 25, "title": "Chapter %d" % (i + 1)} for i, b in enumerate(CHAPTER_FRAMES)],
        "click": {"frequency": tm.CLICK_HZ, "duration": tm.CLICK_S, "times": "every full second"},
    }


# ---------------------------------------------------------------------------------------------
# Verify: read the IFO back (field offsets as in the core), VOB with ffprobe, tones and counter

def u16(b, o): return struct.unpack(">H", b[o:o + 2])[0]
def u32(b, o): return struct.unpack(">I", b[o:o + 4])[0]


def verify(expected, target):
    errors = []
    folder = os.path.join(target, expected["file"], "VIDEO_TS")
    try:
        vmg = open(os.path.join(folder, "VIDEO_TS.IFO"), "rb").read()
        vts = open(os.path.join(folder, "VTS_01_0.IFO"), "rb").read()
    except OSError as e:
        return [str(e)]
    if vmg[:12] != b"DVDVIDEO-VMG" or vts[:12] != b"DVDVIDEO-VTS":
        return ["IFO identifier wrong"]
    tt = u32(vmg, 0xC4) * SECTOR
    t = expected["title"][0]
    if (u16(vmg, tt), vmg[tt + 8 + 1], u16(vmg, tt + 8 + 2), vmg[tt + 8 + 6]) != (1, t["angles"], t["chapters"], t["title_set"]):
        errors.append("TT_SRPT %s" % vmg[tt:tt + 20].hex())
    pgci = u32(vts, 0xCC) * SECTOR
    k = pgci + u32(vts, pgci + 8 + 4)
    zt = vts[k + 4:k + 8]
    duration = sum(((x >> 4) * 10 + (x & 15)) * f for x, f in zip(zt[:3], (3600, 60, 1))) + (((zt[3] & 0x3F) >> 4) * 10 + (zt[3] & 15)) / 25
    if abs(duration - t["duration"]) > 0.001:
        errors.append("PGC playback time %.3f instead of %.3f" % (duration, t["duration"]))
    zo = u16(vts, k + 0xE8)
    cells = [(u32(vts, k + zo + 24 * i + 8), u32(vts, k + zo + 24 * i + 20)) for i in range(vts[k + 3])]
    if cells != [(z["first_sector"], z["last_sector"]) for z in t["cells"]]:
        errors.append("cells %s" % cells)
    languages = [vts[0x204 + 8 * i + 2:0x204 + 8 * i + 4].decode() for i in range(u16(vts, 0x202))]
    if languages != [a["file_language"] for a in expected["audio"]]:
        errors.append("languages %s" % languages)
    vob = os.path.join(folder, "VTS_01_1.VOB")
    vobus, n = read_vob(vob)
    if cells and cells[-1][1] != n - 1:
        errors.append("last cell ends at %d, VOB has %d sectors" % (cells[-1][1], n))
    p = tm.ffprobe(vob)
    a = [s for s in p["streams"] if s["codec_type"] == "audio"]
    for i, (s, actual) in enumerate(zip(expected["audio"], a)):
        if int(actual["id"], 16) != s["stream_id"] or actual["codec_name"] != s["codec"]:
            errors.append("audio %d: %s %s" % (i + 1, actual["id"], actual["codec_name"]))
        f = tm.frequencies(vob, i, s["channels"])
        if any(abs(x - y) > 3 for x, y in zip(f, s["frequencies"])):
            errors.append("audio %d: %s Hz instead of %s" % (i + 1, f, s["frequencies"]))
    z = tm.all_counters(vob, expected["video"]["counter"], 8)
    if [o for o, _, _ in z] != list(range(expected["video"]["frames"])):
        errors.append("counter: %d frames, sequence differs" % len(z))
    # Cell 2 starts with the frame of the second chapter
    with open(vob, "rb") as f:
        f.seek(cells[1][0] * SECTOR)
        rest = f.read()
    import tempfile
    with tempfile.NamedTemporaryFile(suffix=".vob") as tmp:
        tmp.write(rest)
        tmp.flush()
        z2 = tm.all_counters(tmp.name, expected["video"]["counter"], 8)
    first = round(expected["chapters"][1]["start"] * 25)
    if not z2 or z2[0][0] != first:
        errors.append("cell 2 starts with frame %s instead of %d" % (z2[0][0] if z2 else "-", first))
    return errors


if __name__ == "__main__":
    import json
    if len(sys.argv) == 3 and sys.argv[1] == "--own-zero-point":
        print(json.dumps(generate_own_zero_point(sys.argv[2])))
    elif len(sys.argv) == 3 and sys.argv[1] == "--hard-telecine":
        print(json.dumps(generate_hard_telecine(sys.argv[2])))
    elif len(sys.argv) == 3 and sys.argv[1] == "--wrong-ifo-duration":
        print(json.dumps(generate_wrong_ifo_duration(sys.argv[2])))
    elif len(sys.argv) == 3 and sys.argv[1] == "--bars-black-lead-in":
        print(json.dumps(generate_bars_black_lead_in(sys.argv[2])))
    else:
        raise SystemExit("python3 -I check/tools/dvd.py --own-zero-point | --hard-telecine | --wrong-ifo-duration | --bars-black-lead-in TARGET_FOLDER")
