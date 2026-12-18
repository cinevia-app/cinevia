"""Mini BDMV folder: index.bdmv, MovieObject.bdmv, one playlist 00000.mpls with two clips and
chapters, one CLPI with EP_map per clip. Counterpart of the reader in the core
(CineviaCore/Sources/CineviaCore/Bluray/BlurayStructures.swift); field offsets as in libbluray
(mpls_parse.c, clpi_parse.c, index_parse.c, mobj_parse.c).

The clips are M2TS from ffmpeg (`-mpegts_m2ts_mode 1`, PIDs as on a Blu-ray: video 0x1011,
audio 0x1100 ...). The frame counter continues across both clips, and so does the audio (time axis of the playlist).
The clips are not connected seamlessly (connection_condition 1).
"""

import os
import struct

import test_media as tm

NAME = "bdmv-two-clips"
RATE = (24000, 1001)
CLIPS = [144, 96]                     # frames per clip: 6.006 s and 4.004 s
CHAPTERS_IN_CLIP = [[0.0, 3.0], [0.0, 2.0]]
AUDIO = [  # (coding type, language in the file, language B form, base tone, channels)
    (0x81, "deu", "ger", 440, 6),
    (0x81, "eng", "eng", 660, 2),
]
VIDEO_PID, AUDIO_PID, PG_PID = 0x1011, 0x1100, 0x1200
# PGS subtitles, only for bdmv-subtitles (bdmv_subtitles.py sets them): [(language in the file, B form,
# [.sup per clip, times from the start of the clip])]. ffmpeg copies them to PID 0x1200 + n.
PG = []
# Angles, only for bdmv-angles (bdmv_angles.py sets them): PlayItem -> [(counter offset, [.sup per PG track])] per
# additional angle. Every angle is a clip of its own (00002, ...) with the same times as angle 1.
ANGLES = {}


def generate_clip(path, start, frames, tmp, clip=0, sups=None):
    st = tm.Strip(1920, 1080)
    duration = frames * RATE[1] / RATE[0]
    offset = start * RATE[1] / RATE[0]
    args = ["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=%d/%d" % RATE,
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "1920x%d" % st.height, "-framerate", "%d/%d" % RATE, "-i", "pipe:0"]
    for _, _, _, base_tone, channels in AUDIO:
        args += ["-f", "lavfi", "-i", tm.tone_expression(base_tone, channels, round(duration, 6), offset)]
    for i, (_, _, per_clip) in enumerate(PG):
        args += ["-i", sups[i] if sups else per_clip[clip]]
    args += ["-filter_complex", "[0:v][1:v]overlay=0:0:shortest=1[v]", "-map", "[v]"]
    for i in range(len(AUDIO)):
        args += ["-map", "%d:a" % (2 + i)]
    for i in range(len(PG)):
        args += ["-map", "%d:s" % (2 + len(AUDIO) + i)]
    # With subtitles without -frames:v (ffmpeg drops the subtitle stream otherwise); -copyts keeps the times of the .sup
    args += (["-c:s", "copy", "-copyts"] if PG else ["-frames:v", str(frames)]) + ["-t", "%.6f" % duration]
    args += tm.video_args({"codec": "h264", "scan": "progressive", "rate": RATE})
    for i, (_, language, _, _, channels) in enumerate(AUDIO):
        args += ["-c:a:%d" % i, "ac3", "-b:a:%d" % i, "448k" if channels == 6 else "192k", "-ar:a:%d" % i, "48000",
                 "-metadata:s:a:%d" % i, "language=%s" % language]
    for i, (language, _, _) in enumerate(PG):
        args += ["-metadata:s:s:%d" % i, "language=%s" % language]
    args += ["-f", "mpegts", "-mpegts_m2ts_mode", "1", path]
    tm.ffmpeg(args, stdin_chunks=tm.strip_stream(st, frames, RATE, start=start))


# ---------------------------------------------------------------------------------------------
# Read M2TS: PTS and entry points of the video

def pts_at(b, o):
    return (((b[o] >> 1) & 7) << 30) | (b[o + 1] << 22) | ((b[o + 2] >> 1) << 15) | (b[o + 3] << 7) | (b[o + 4] >> 1)


def read_m2ts(path):
    """(entry points [(pts, spn)], first video PTS, packet count). Entry = PES start with random_access_indicator."""
    with open(path, "rb") as f:
        d = f.read()
    if len(d) % 192:
        raise SystemExit("%s: length %d is not a multiple of 192" % (path, len(d)))
    entries, first = [], None
    for spn in range(len(d) // 192):
        o = spn * 192 + 4
        if d[o] != 0x47:
            raise SystemExit("%s: packet %d without sync" % (path, spn))
        pid = ((d[o + 1] & 0x1F) << 8) | d[o + 2]
        if pid != VIDEO_PID or not d[o + 1] & 0x40:
            continue
        afc = (d[o + 3] >> 4) & 3
        p, rai = o + 4, False
        if afc & 2:
            length = d[o + 4]
            rai = length > 0 and bool(d[o + 5] & 0x40)
            p = o + 5 + length
        if d[p:p + 3] != b"\x00\x00\x01" or not d[p + 7] & 0x80:
            continue
        pts = pts_at(d, p + 9)
        first = pts if first is None else min(first, pts)
        if rai:
            entries.append((pts, spn))
    return entries, first, len(d) // 192


# ---------------------------------------------------------------------------------------------
# Writers

def be(fmt, *w):
    return struct.pack(">" + fmt, *w)


def with_length32(content):
    return be("I", len(content)) + content


def coding_info(coding_type, channels, language):
    """StreamCodingInfo of the CLPI (length 0x15)."""
    if coding_type == 0x1B:
        body = be("BB", 0x61, 0x30)          # 1080p, 23.976; 16:9
    else:
        body = be("B", (6 if channels == 6 else 3) << 4 | 1) + language.encode()
    body = be("B", coding_type) + body
    return be("B", 0x15) + body + bytes(0x15 - len(body))


def write_clpi(path, entries, start, end, packets):
    clip_info = be("HBBIII", 0, 1, 1, 0, 6_000_000, packets) + bytes(128)
    clip_info += be("H", 30) + be("B", 0x80) + b"HDMV" + bytes(9) + bytes(16)
    sequence = be("BB", 0, 1) + be("IBB", 0, 1, 0) + be("HIII", VIDEO_PID, 0, start // 2, end // 2)
    streams = be("H", VIDEO_PID) + coding_info(0x1B, 0, "")
    for i, (coding_type, language, _, _, channels) in enumerate(AUDIO):
        streams += be("H", AUDIO_PID + i) + coding_info(coding_type, channels, language)
    for i, (language, _, _) in enumerate(PG):
        body = be("B", 0x90) + language.encode()
        streams += be("H", PG_PID + i) + be("B", 0x15) + body + bytes(0x15 - len(body))
    program = be("BB", 0, 1) + be("IHBB", 0, 0x0100, 1 + len(AUDIO) + len(PG), 0) + streams

    # EP_map: one coarse entry per entry (allowed, simple); fine: PTS bits 9-19, SPN bits 0-16
    coarse = b"".join(be("II", (i << 14) | ((pts >> 19) & 0x3FFF), spn) for i, (pts, spn) in enumerate(entries))
    fine = b"".join(be("I", (1 << 28) | (((pts >> 9) & 0x7FF) << 17) | (spn & 0x1FFFF)) for pts, spn in entries)
    one_stream = be("I", 4 + len(coarse)) + coarse + fine
    head = be("H", VIDEO_PID) + struct.pack(">Q", (1 << 34) | (len(entries) << 18) | len(entries))[2:] + be("I", 2 + 12)
    ep_map = be("BB", 0, 1) + head + one_stream
    cpi = be("H", 1) + ep_map
    clip_mark = bytes(4)

    parts = [with_length32(clip_info), with_length32(sequence), with_length32(program), with_length32(cpi), with_length32(clip_mark)]
    offsets, o = [], 40
    for t in parts:
        offsets.append(o)
        o += len(t)
    head = b"HDMV0200" + be("IIIII", offsets[1], offsets[2], offsets[3], offsets[4], 0) + bytes(12)
    with open(path, "wb") as f:
        f.write(head + b"".join(parts))


def stn():
    entry = lambda pid: be("BBH", 9, 1, pid) + bytes(6)
    body = entry(VIDEO_PID) + be("BBB", 5, 0x1B, 0x61) + bytes(3)
    for i, (coding_type, language, _, _, channels) in enumerate(AUDIO):
        body += entry(AUDIO_PID + i) + be("BBB", 5, coding_type, (6 if channels == 6 else 3) << 4 | 1) + language.encode()
    for i, (language, _, _) in enumerate(PG):
        body += entry(PG_PID + i) + be("BB", 4, 0x90) + language.encode()
    content = be("H", 0) + be("BBBBBBB", 1, len(AUDIO), len(PG), 0, 0, 0, 0) + bytes(5) + body
    return be("H", len(content)) + content


def write_mpls(path, clips, angles=None):
    """clips: [(name, in45, out45)]; angles: PlayItem -> clip names of angles 2 and up (is_multi_angle, angle block
    before the STN as in libbluray mpls_parse.c)"""
    items = b""
    for k, (name, in_time, out_time) in enumerate(clips):
        more = (angles or {}).get(k, [])
        block = (be("BB", 1 + len(more), 0) + b"".join(w.encode() + b"M2TS" + be("B", 0) for w in more)) if more else b""
        content = (name.encode() + b"M2TS" + be("H", (0x10 if more else 0) | 1) + be("B", 0) + be("II", in_time, out_time) + bytes(8)
                   + be("BBH", 0, 0, 0) + block + stn())
        items += be("H", len(content)) + content
    playlist = with_length32(be("HHH", 0, len(clips), 0) + items)
    marks_list = []
    for k, (name, in_time, out_time) in enumerate(clips):
        for t in CHAPTERS_IN_CLIP[k]:
            marks_list.append(be("BBHIHI", 0, 1, k, in_time + round(t * 45000), 0xFFFF, 0))
    marks = with_length32(be("H", len(marks_list)) + b"".join(marks_list))
    app = with_length32(be("BBH", 0, 1, 0) + bytes(8) + be("H", 0))
    pl_start = 40 + len(app)
    head = b"MPLS0200" + be("III", pl_start, pl_start + len(playlist), 0) + bytes(20)
    with open(path, "wb") as f:
        f.write(head + app + playlist + marks)


def write_index(path):
    obj = be("I", 0x40000000) + be("HH", 0, 0) + bytes(4)     # HDMV, movie object 0
    title = be("I", 0x40000000) + be("HH", 0, 0) + bytes(4)
    indexes = with_length32(obj + obj + be("H", 1) + title)
    app = with_length32(bytes(34))
    head = b"INDX0200" + be("II", 40 + len(app), 0) + bytes(24)
    with open(path, "wb") as f:
        f.write(head + app + indexes)


def write_movieobject(path):
    play_pl_0 = bytes.fromhex("228000000000000000000000")   # PlayPL 0
    objects = with_length32(bytes(4) + be("H", 1) + be("HH", 0, 1) + play_pl_0)
    head = b"MOBJ0200" + be("I", 0) + bytes(28)
    with open(path, "wb") as f:
        f.write(head + objects)


# ---------------------------------------------------------------------------------------------

def generate(target, tmp, folder_name=NAME):
    root = os.path.join(target, folder_name)
    bdmv = os.path.join(root, "BDMV")
    for d in ("PLAYLIST", "CLIPINF", "STREAM", "BACKUP"):
        os.makedirs(os.path.join(bdmv, d), exist_ok=True)
    clips, start, info, angle_clips = [], 0, [], {}
    next_clip = len(CLIPS)
    for k, frames in enumerate(CLIPS):
        name = "%05d" % k
        m2ts = os.path.join(bdmv, "STREAM", name + ".m2ts")
        generate_clip(m2ts, start, frames, tmp, clip=k)
        entries, first, packets = read_m2ts(m2ts)
        end = first + round(frames * 90000 * RATE[1] / RATE[0])
        write_clpi(os.path.join(bdmv, "CLIPINF", name + ".clpi"), entries, first, end, packets)
        clips.append((name, first // 2, end // 2))
        info.append({"clip": name, "frames": frames, "first_frame": start, "in_45khz": first // 2, "out_45khz": end // 2,
                     "entry_points": len(entries), "packets": packets, "connection_condition": 1})
        for offset, sups in ANGLES.get(k, []):
            aname = "%05d" % next_clip
            next_clip += 1
            apath = os.path.join(bdmv, "STREAM", aname + ".m2ts")
            generate_clip(apath, start + offset, frames, tmp, clip=k, sups=sups)
            ae, afirst, ap = read_m2ts(apath)
            if afirst != first:
                raise SystemExit("angle clip %s starts at PTS %d instead of %d" % (aname, afirst, first))
            write_clpi(os.path.join(bdmv, "CLIPINF", aname + ".clpi"), ae, afirst, end, ap)
            angle_clips.setdefault(k, []).append(aname)
            info[-1].setdefault("angles", []).append({"clip": aname, "first_frame": start + offset})
        start += frames
    write_mpls(os.path.join(bdmv, "PLAYLIST", "00000.mpls"), clips, angle_clips)
    write_index(os.path.join(bdmv, "index.bdmv"))
    write_movieobject(os.path.join(bdmv, "MovieObject.bdmv"))
    for n in ("index.bdmv", "MovieObject.bdmv"):
        with open(os.path.join(bdmv, n), "rb") as q, open(os.path.join(bdmv, "BACKUP", n), "wb") as z:
            z.write(q.read())

    chapters, offset = [], 0.0
    for k, frames in enumerate(CLIPS):
        chapters += [round(offset + t, 3) for t in CHAPTERS_IN_CLIP[k]]
        offset += frames * RATE[1] / RATE[0]
    st = tm.Strip(1920, 1080)
    return {
        "name": folder_name, "file": folder_name, "container": "bdmv",
        "duration": round(sum(CLIPS) * RATE[1] / RATE[0], 6),
        "playlists": [{"name": "00000.mpls", "main_feature": True, "clips": info,
                       "duration": round(sum(CLIPS) * RATE[1] / RATE[0], 6)}],
        "video": {"codec": "h264", "pid": VIDEO_PID, "width": 1920, "height": 1080, "frame_rate": "%d/%d" % RATE,
                  "frame_rate_value": tm.rate_value(RATE), "frames": sum(CLIPS), "scan": "progressive", "hdr": "sdr",
                  "color_space": "bt709", "transfer": "bt709", "bit_depth": 8,
                  "counter": dict(st.layout(), counts="frames of the playlist", timecode_rate=24)},
        "audio": [{"track": i + 1, "pid": AUDIO_PID + i, "codec": "ac3", "file_language": s, "language": b, "channels": k,
                   "sample_rate": 48000, "frequencies": [g + 10 * j for j in range(k)]}
                  for i, (_, s, b, g, k) in enumerate(AUDIO)],
        "subtitles": [],
        "chapters": [{"number": i + 1, "start": t, "title": "Chapter %d" % (i + 1)} for i, t in enumerate(chapters)],
        "click": {"frequency": tm.CLICK_HZ, "duration": tm.CLICK_S, "times": "every full second of the playlist"},
    }


# ---------------------------------------------------------------------------------------------
# Verify: read the structures back (field offsets as in the core), clips with ffprobe and counter

def read_mpls(d):
    pl, mk = struct.unpack(">II", d[8:16])
    n = struct.unpack(">H", d[pl + 6:pl + 8])[0]
    p, items = pl + 10, []
    for _ in range(n):
        length = struct.unpack(">H", d[p:p + 2])[0]
        b = p + 2
        items.append((d[b:b + 5].decode(), struct.unpack(">H", d[b + 9:b + 11])[0] & 0x0F, *struct.unpack(">II", d[b + 12:b + 20])))
        p = b + length
    nm = struct.unpack(">H", d[mk + 4:mk + 6])[0]
    marks = [struct.unpack(">BBHI", d[mk + 6 + 14 * k:mk + 6 + 14 * k + 8])[1:] for k in range(nm)]
    return items, marks


def read_ep_map(d):
    cpi = struct.unpack(">I", d[16:20])[0]
    m = cpi + 6
    e = m + 2
    bits = int.from_bytes(d[e + 2:e + 8], "big")
    coarse_n, fine_n = (bits >> 18) & 0xFFFF, bits & 0x3FFFF
    one = m + struct.unpack(">I", d[e + 8:e + 12])[0]
    fine_start = one + struct.unpack(">I", d[one:one + 4])[0]
    coarse = [struct.unpack(">II", d[one + 4 + 8 * c:one + 12 + 8 * c]) for c in range(coarse_n)]
    out, ci = [], 0
    for f in range(fine_n):
        while ci + 1 < len(coarse) and (coarse[ci + 1][0] >> 14) <= f:
            ci += 1
        w = struct.unpack(">I", d[fine_start + 4 * f:fine_start + 4 * f + 4])[0]
        pts = (((coarse[ci][0] & 0x3FFF) & ~1) << 19) + (((w >> 17) & 0x7FF) << 9)
        spn = (coarse[ci][1] & ~0x1FFFF) + (w & 0x1FFFF)
        out.append((pts, spn))
    return out


def verify(expected, target):
    errors = []
    bdmv = os.path.join(target, expected["file"], "BDMV")
    for n in ("index.bdmv", "MovieObject.bdmv", "PLAYLIST/00000.mpls"):
        if not os.path.exists(os.path.join(bdmv, n)):
            return ["missing: BDMV/" + n]
    with open(os.path.join(bdmv, "PLAYLIST", "00000.mpls"), "rb") as f:
        items, marks = read_mpls(f.read())
    pl = expected["playlists"][0]
    if [(c["clip"], c["connection_condition"], c["in_45khz"], c["out_45khz"]) for c in pl["clips"]] != items:
        errors.append("PlayItems %s" % items)
    duration = sum(out_time - in_time for _, _, in_time, out_time in items) / 45000
    if abs(duration - expected["duration"]) > 0.001:
        errors.append("playlist duration %.3f instead of %.3f" % (duration, expected["duration"]))
    offset = [0.0]
    for _, _, in_time, out_time in items:
        offset.append(offset[-1] + (out_time - in_time) / 45000)
    chap = [round(offset[i] + (t - items[i][2]) / 45000, 3) for kind, i, t in marks if kind == 1]
    if chap != [k["start"] for k in expected["chapters"]]:
        errors.append("chapters %s instead of %s" % (chap, [k["start"] for k in expected["chapters"]]))
    total = []
    for c in pl["clips"]:
        m2ts = os.path.join(bdmv, "STREAM", c["clip"] + ".m2ts")
        with open(os.path.join(bdmv, "CLIPINF", c["clip"] + ".clpi"), "rb") as f:
            ep = read_ep_map(f.read())
        real, first, packets = read_m2ts(m2ts)
        real = [(pts & ~0x1FF, spn) for pts, spn in real]     # the EP_map knows PTS only to 512 ticks
        if ep != real:
            errors.append("clip %s: EP_map differs from the stream (%d/%d entries)" % (c["clip"], len(ep), len(real)))
        if not ep or ep[0][1] != real[0][1] or ep[0][0] // 2 != c["in_45khz"] & ~0xFF:
            errors.append("clip %s: first entry %s, IN_time %d" % (c["clip"], ep[:1], c["in_45khz"]))
        p = tm.ffprobe(m2ts)
        a = [s for s in p["streams"] if s["codec_type"] == "audio"]
        for i, (s, actual) in enumerate(zip(expected["audio"], a)):
            if int(actual["id"], 16) != s["pid"] or actual["codec_name"] != s["codec"] or actual["channels"] != s["channels"]:
                errors.append("clip %s audio %d: %s %s/%d" % (c["clip"], i + 1, actual["id"], actual["codec_name"], actual["channels"]))
            f = tm.frequencies(m2ts, i, s["channels"], start=1.1)
            if any(abs(x - y) > 3 for x, y in zip(f, s["frequencies"])):
                errors.append("clip %s audio %d: %s Hz" % (c["clip"], i + 1, f))
        z = tm.all_counters(m2ts, expected["video"]["counter"], 8)
        total += [top for top, _, _ in z]
    if total != list(range(expected["video"]["frames"])):
        k = next((i for i, (x, y) in enumerate(zip(total, range(10 ** 6))) if x != y), len(total))
        errors.append("counter across the playlist: frame %d shows %s" % (k, total[k] if k < len(total) else "-"))
    return errors
