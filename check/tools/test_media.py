#!/usr/bin/env python3
"""Synthetic test media with known expected values (test bench level c).

    python3 check/tools/test_media.py generate [--target check/test-media] [--only NAME ...]
    python3 check/tools/test_media.py verify   [--target check/test-media] [--only NAME ...]

Standard library only; ffmpeg and ffprobe are tools (Homebrew or Debian), not dependencies.
Each medium gets `<name>.expected.json`: duration, frame rate, frame count, tracks with frequencies per channel,
subtitle times, chapters and the position of the counter strip. `verify` reads the files back
(ffprobe, tones via zero crossings, frame counter from the bit field) and compares them with the expected values.

Picture: testsrc2, with a black strip at the top containing
  - bit field: marker (white, black), then 24 bits of the frame number, most significant first, white = 1;
  - flash cell: white in the first frame of every full second (at the same time as the click in the audio);
  - digits (seven-segment) for humans: frame number and timecode HH:MM:SS:FF (no drop-frame).
The strip is rendered here and passed to ffmpeg as raw video, because drawtext is missing in Homebrew's
ffmpeg (built without freetype).

Audio: channel k of a track has the frequency base_tone + 10 Hz * k; a click every full second
(10 ms, 3 kHz). The frequency is measured between the clicks.
"""

# Test bench notes: docs/test-bench.md, level c

import argparse
import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

CLICK_HZ, CLICK_S = 3000, 0.010
BLACK, WHITE = 16, 235

# ---------------------------------------------------------------------------------------------
# Media

SUBTITLE_TIMES = [  # (start, end) in s; the text names its own start time
    (1.0, 2.5), (4.0, 5.5), (7.0, 8.5),
]
FORCED_TIMES = [(5.0, 6.0)]
CHAPTER_STARTS = [0.0, 2.5, 5.0, 7.5]

SDR = {"hdr": "sdr", "color_space": "bt709", "transfer": "bt709"}
HDR10 = {"hdr": "hdr10", "color_space": "bt2020", "transfer": "smpte2084",
         "mastering": "G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1)",
         "max_cll": 1000, "max_fall": 400}


def audio_track(codec, file_language, language, base_tone, channels, bitrate):
    return {"codec": codec, "file_language": file_language, "language": language, "base_tone": base_tone,
            "channels": channels, "bitrate": bitrate}


MEDIA = [
    {
        "name": "h264-1080p23976-sdr", "container": "mkv",
        "video": {"codec": "h264", "width": 1920, "height": 1080, "rate": (24000, 1001), "frames": 240,
                  "scan": "progressive", **SDR},
        "audio": [audio_track("ac3", "ger", "ger", 440, 6, "448k"), audio_track("eac3", "eng", "eng", 660, 2, "224k"),
                  audio_track("aac", "fre", "fre", 880, 2, "160k")],
        "subtitles": True, "chapters": True,
    },
    {
        "name": "hevc10-2160p23976-hdr10", "container": "mkv",
        "video": {"codec": "hevc", "width": 3840, "height": 2160, "rate": (24000, 1001), "frames": 240,
                  "scan": "progressive", "bit_depth": 10, **HDR10},
        "audio": [audio_track("eac3", "ger", "ger", 440, 6, "640k"), audio_track("ac3", "eng", "eng", 660, 2, "192k")],
        "subtitles": True, "chapters": True,
    },
    {
        "name": "h264-576p25-pal", "container": "mkv",
        "video": {"codec": "h264", "width": 720, "height": 576, "rate": (25, 1), "frames": 250,
                  "scan": "progressive", "aspect_ratio": "16:9", "sar": "64:45", **SDR},
        "audio": [audio_track("ac3", "ger", "ger", 440, 2, "192k"), audio_track("ac3", "eng", "eng", 660, 2, "192k")],
        "subtitles": True, "chapters": True,
    },
    {
        # 23.976 film frames, hard-telecined to 29.97 frames (59.94 fields): 3:2 pulldown (pattern 23).
        # The counter counts film frames; frames 2 and 3 of every block of five mix two of them.
        "name": "h264-1080i2997-pulldown", "container": "mkv",
        "video": {"codec": "h264", "width": 1920, "height": 1080, "rate": (30000, 1001), "frames": 300,
                  "scan": "interlaced", "field_first": "top", "pulldown": "3:2",
                  "film_rate": (24000, 1001), "film_frames": 240, **SDR},
        "audio": [audio_track("ac3", "ger", "ger", 440, 2, "192k"), audio_track("ac3", "eng", "eng", 660, 2, "192k")],
        "subtitles": False, "chapters": True,
    },
    {
        "name": "h264-1080p23976-sdr-m2ts", "container": "m2ts", "file_extension": "m2ts",
        "video": {"codec": "h264", "width": 1920, "height": 1080, "rate": (24000, 1001), "frames": 240,
                  "scan": "progressive", **SDR},
        "audio": [audio_track("ac3", "deu", "ger", 440, 6, "448k"), audio_track("ac3", "eng", "eng", 660, 2, "192k"),
                  audio_track("eac3", "fra", "fre", 880, 2, "224k")],
        "subtitles": False, "chapters": False,
    },
    {
        "name": "h264-1080i2997-pulldown-m2ts", "container": "m2ts", "file_extension": "m2ts", "source": "h264-1080i2997-pulldown",
        "video": None, "audio": None, "subtitles": False, "chapters": False,
    },
]


def rate_value(r):
    return round(r[0] / r[1], 3)


def rate_text(r):
    return "%d/%d" % r


# ---------------------------------------------------------------------------------------------
# Counter strip

SEGMENTS = {  # a b c d e f g
    "0": "abcdef", "1": "bc", "2": "abdeg", "3": "abcdg", "4": "bcfg", "5": "acdfg", "6": "acdefg",
    "7": "abc", "8": "abcdefg", "9": "abcdfg", ":": "", "-": "g",
}


class Strip:
    """Position of the cells; sizes in pixels, depending on the picture height."""

    BITS = 24

    def __init__(self, width, height):
        u = height / 1080
        self.width = width
        self.cell = max(8, round(24 * u) // 2 * 2)        # edge length of a bit cell
        self.margin = max(4, round(8 * u) // 2 * 2)
        self.digit_w = max(8, round(18 * u) // 2 * 2)
        self.digit_h = max(12, round(32 * u) // 2 * 2)
        self.stroke = max(2, round(4 * u))
        self.height = (self.margin * 3 + self.cell + self.digit_h + 1) // 2 * 2
        self.bit_x = self.margin
        self.bit_y = self.margin
        self.flash_x = self.bit_x + (self.BITS + 3) * self.cell
        self.digit_y = self.margin * 2 + self.cell

    def layout(self):
        return {"height": self.height, "cell": self.cell, "bit_x": self.bit_x, "bit_y": self.bit_y,
                "marker": ["white", "black"], "bits": self.BITS, "order": "msb_first",
                "flash": [self.flash_x, self.bit_y, self.cell, self.cell],
                "white": WHITE, "black": BLACK}

    def bit_center(self, i):
        """Center of the i-th cell (0, 1: marker; 2 ...: bits)."""
        return self.bit_x + i * self.cell + self.cell // 2, self.bit_y + self.cell // 2

    def frame(self, n, second_starts, text):
        b, h = self.width, self.height
        z = bytearray([BLACK]) * (b * h)

        def rectangle(x, y, w, hh):
            x2, y2 = min(b, x + w), min(h, y + hh)
            if x2 <= x:
                return
            row = bytes([WHITE]) * (x2 - x)
            for yy in range(max(0, y), y2):
                z[yy * b + x:yy * b + x2] = row

        f = self.cell
        rectangle(self.bit_x, self.bit_y, f, f)            # marker white, next to it black
        for i in range(self.BITS):
            if (n >> (self.BITS - 1 - i)) & 1:
                rectangle(self.bit_x + (i + 2) * f, self.bit_y, f, f)
        if second_starts:
            rectangle(self.flash_x, self.bit_y, f, f)
        x = self.margin
        zb, zh, s = self.digit_w, self.digit_h, self.stroke
        m = zh // 2
        for c in text:
            if c == " ":
                x += zb // 2
                continue
            if c == ":":
                rectangle(x + zb // 4, self.digit_y + zh // 4, s, s)
                rectangle(x + zb // 4, self.digit_y + 3 * zh // 4 - s, s, s)
                x += zb // 2 + s
                continue
            y = self.digit_y
            for seg in SEGMENTS[c]:
                if seg == "a": rectangle(x, y, zb, s)
                if seg == "b": rectangle(x + zb - s, y, s, m)
                if seg == "c": rectangle(x + zb - s, y + m, s, zh - m)
                if seg == "d": rectangle(x, y + zh - s, zb, s)
                if seg == "e": rectangle(x, y + m, s, zh - m)
                if seg == "f": rectangle(x, y, s, m)
                if seg == "g": rectangle(x, y + m - s // 2, zb, s)
            x += zb + zb // 3
        return bytes(z)


def timecode(n, nominal):
    ff = n % nominal
    s = n // nominal
    return "%02d:%02d:%02d:%02d" % (s // 3600, s // 60 % 60, s % 60, ff)


def strip_stream(st, frames, rate, start=0):
    """Raw frames (gray) of the strip for frame start ... start+frames-1."""
    nominal = round(rate[0] / rate[1])
    for n in range(start, start + frames):
        t0 = n * rate[1] / rate[0]
        t_before = (n - 1) * rate[1] / rate[0]
        starts = n == 0 or math.floor(t0) != math.floor(t_before)
        yield st.frame(n, starts, "%06d  %s" % (n, timecode(n, nominal)))


# ---------------------------------------------------------------------------------------------
# Audio, subtitles, chapters

LAYOUT = {1: "mono", 2: "stereo", 6: "5.1"}


def tone_expression(base_tone, channels, duration, offset=0.0):
    """aevalsrc; `offset` shifts the time axis (clips that start in the middle of the film)."""
    t = "(t+%r)" % offset if offset else "t"
    click = "if(lt(mod(%s\\,1)\\,%g)\\,0.4*sin(2*PI*%d*%s)\\,0)" % (t, CLICK_S, CLICK_HZ, t)
    parts = ["0.4*sin(2*PI*%d*%s)+%s" % (base_tone + 10 * k, t, click) for k in range(channels)]
    return "aevalsrc=exprs=%s:s=48000:d=%s:c=%s" % ("|".join(parts), duration, LAYOUT[channels])


def srt_time(t):
    ms = round(t * 1000)
    return "%02d:%02d:%02d,%03d" % (ms // 3600000, ms // 60000 % 60, ms // 1000 % 60, ms % 1000)


def text_time(t):
    ms = round(t * 1000)
    return "%02d:%02d:%02d.%03d" % (ms // 3600000, ms // 60000 % 60, ms // 1000 % 60, ms % 1000)


def subtitle_entries(times, prefix):
    return [{"start": a, "end": e, "text": "%s%02d %s" % (prefix, i + 1, text_time(a))} for i, (a, e) in enumerate(times)]


def write_srt(path, entries):
    with open(path, "w", encoding="utf-8") as f:
        for i, u in enumerate(entries):
            f.write("%d\n%s --> %s\n%s\n\n" % (i + 1, srt_time(u["start"]), srt_time(u["end"]), u["text"]))


def chapter_list(duration):
    return [{"number": i + 1, "start": t, "title": "Chapter %d" % (i + 1)} for i, t in enumerate(CHAPTER_STARTS) if t < duration]


def write_chapters(path, chapters, duration):
    with open(path, "w", encoding="utf-8") as f:
        f.write(";FFMETADATA1\n")
        for i, k in enumerate(chapters):
            end = chapters[i + 1]["start"] if i + 1 < len(chapters) else duration
            f.write("[CHAPTER]\nTIMEBASE=1/1000\nSTART=%d\nEND=%d\ntitle=%s\n" % (round(k["start"] * 1000), round(end * 1000), k["title"]))


# ---------------------------------------------------------------------------------------------
# Generate

def ffmpeg(args, stdin_chunks=None):
    command = ["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + args
    if stdin_chunks is None:
        subprocess.run(command, check=True)
        return
    p = subprocess.Popen(command, stdin=subprocess.PIPE)
    try:
        for chunk in stdin_chunks:
            p.stdin.write(chunk)
        p.stdin.close()
    except BrokenPipeError:
        pass
    if p.wait() != 0:
        raise SystemExit("ffmpeg failed: %s" % " ".join(command[:12]))


def video_args(v):
    """Encoder arguments for the video stream."""
    if v["codec"] == "hevc":
        x265 = ("hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc"
                ":master-display=%s:max-cll=%d,%d:keyint=24:min-keyint=24:scenecut=0:log-level=error"
                % (v["mastering"], v["max_cll"], v["max_fall"]))
        return ["-c:v", "libx265", "-preset", "ultrafast", "-crf", "28", "-profile:v", "main10", "-x265-params", x265,
                "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc", "-color_range", "tv"]
    args = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]
    if v["scan"] == "interlaced":
        args += ["-flags", "+ilme+ildct", "-x264-params", "tff=1:keyint=30:min-keyint=30:scenecut=0", "-field_order", "tt"]
    else:
        gop = round(v["rate"][0] / v["rate"][1])
        args += ["-x264-params", "keyint=%d:min-keyint=%d:scenecut=0" % (gop, gop)]
    return args


def video_filter(v, st):
    """Filter chain: testsrc2 [0], strip [1] -> [v]."""
    film = v.get("film_rate") or v["rate"]
    w, h = v["width"], v["height"]
    chain = "[0:v][1:v]overlay=0:0:shortest=1"
    if v.get("bit_depth") == 10:
        # Strip in PQ: 235 (8 bit) would be 10,000 cd/m2; 200 is enough to read and glares less.
        chain = ("[1:v]lut=y='if(gt(val,128),200,val)'[s];[0:v][s]overlay=0:0:shortest=1,format=yuv420p10le,"
                 "setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv")
    if v.get("pulldown"):
        chain += ",telecine=first_field=top:pattern=23"
    if v.get("sar"):
        chain += ",setsar=%s" % v["sar"].replace(":", "/")
    return chain + "[v]", film, w, h


def generate_medium(m, target, tmp, media):
    if m.get("source"):
        return generate_remuxed(m, target, media)
    v, name = m["video"], m["name"]
    extension = m.get("file_extension", m["container"])
    file = os.path.join(target, "%s.%s" % (name, extension))
    rate = v["rate"]
    film = v.get("film_rate") or rate
    film_frames = v.get("film_frames") or v["frames"]
    duration = round(v["frames"] * rate[1] / rate[0], 6)
    st = Strip(v["width"], v["height"])

    chain, film, w, h = video_filter(v, st)
    args = ["-f", "lavfi", "-i", "testsrc2=size=%dx%d:rate=%s" % (w, h, rate_text(film)),
            "-f", "rawvideo", "-pix_fmt", "gray", "-video_size", "%dx%d" % (w, st.height), "-framerate", rate_text(film), "-i", "pipe:0"]
    n_inputs = 2
    for a in m["audio"]:
        args += ["-f", "lavfi", "-i", tone_expression(a["base_tone"], a["channels"], duration)]
    mapping = ["-filter_complex", chain, "-map", "[v]"]
    for i in range(len(m["audio"])):
        mapping += ["-map", "%d:a" % (n_inputs + i)]
    n_inputs += len(m["audio"])

    subtitles = []
    if m["subtitles"]:
        for language, times, prefix, forced in (("ger", SUBTITLE_TIMES, "U", False), ("ger", FORCED_TIMES, "F", True)):
            e = subtitle_entries(times, prefix)
            path = os.path.join(tmp, "%s-%d.srt" % (name, len(subtitles)))
            write_srt(path, e)
            args += ["-i", path]
            mapping += ["-map", "%d:s" % n_inputs]
            n_inputs += 1
            subtitles.append({"codec": "srt", "file_language": language, "language": language, "forced": forced, "entries": e})
    chapters = chapter_list(duration) if m["chapters"] else []
    if chapters:
        path = os.path.join(tmp, name + ".chapters")
        write_chapters(path, chapters, duration)
        args += ["-i", path]
        mapping += ["-map_chapters", str(n_inputs), "-map_metadata", "-1"]
        n_inputs += 1

    out = mapping + ["-frames:v", str(v["frames"]), "-t", "%.6f" % duration] + video_args(v)
    for i, a in enumerate(m["audio"]):
        out += ["-c:a:%d" % i, a["codec"], "-b:a:%d" % i, a["bitrate"], "-ar:a:%d" % i, "48000",
                "-metadata:s:a:%d" % i, "language=%s" % a["file_language"],
                "-metadata:s:a:%d" % i, "title=%s %d Hz" % (a["codec"].upper(), a["base_tone"])]
    for i, u in enumerate(subtitles):
        out += ["-c:s:%d" % i, "srt", "-metadata:s:s:%d" % i, "language=%s" % u["file_language"],
                "-disposition:s:%d" % i, "forced" if u["forced"] else "0"]
    out += ["-disposition:a:0", "default"]
    if m["container"] == "m2ts":
        out += ["-f", "mpegts", "-mpegts_m2ts_mode", "1"]
    else:
        out += ["-metadata", "title=Cinevia test medium %s" % name]
    ffmpeg(args + out + [file], stdin_chunks=strip_stream(st, film_frames, film))

    expected = {
        "name": name, "file": os.path.basename(file), "container": m["container"],
        "duration": duration,
        "video": {
            "codec": v["codec"], "width": w, "height": h, "frame_rate": rate_text(rate), "frame_rate_value": rate_value(rate),
            "frames": v["frames"], "scan": v["scan"], "hdr": v["hdr"], "color_space": v["color_space"],
            "transfer": v["transfer"], "bit_depth": v.get("bit_depth", 8),
            "counter": dict(st.layout(), counts="film frames" if v.get("pulldown") else "frames",
                            timecode_rate=round(film[0] / film[1])),
        },
        "audio": [{"track": i + 1, "codec": a["codec"], "file_language": a["file_language"], "language": a["language"],
                   "channels": a["channels"], "sample_rate": 48000,
                   "frequencies": [a["base_tone"] + 10 * k for k in range(a["channels"])]} for i, a in enumerate(m["audio"])],
        "subtitles": subtitles,
        "chapters": chapters,
        "click": {"frequency": CLICK_HZ, "duration": CLICK_S, "times": "every full second"},
    }
    for k in ("mastering", "max_cll", "max_fall", "aspect_ratio", "sar", "field_first", "pulldown"):
        if k in v:
            expected["video"][k] = v[k]
    if v.get("pulldown"):
        expected["video"].update(film_frame_rate=rate_text(film), film_frames=film_frames, pulldown_pattern="23")
    return expected


def generate_remuxed(m, target, media):
    """Same content in a different container (stream copied, without subtitles and chapters)."""
    q = media[m["source"]]
    source = os.path.join(target, q["file"])
    file = os.path.join(target, "%s.%s" % (m["name"], m["file_extension"]))
    ffmpeg(["-i", source, "-map", "0:v", "-map", "0:a", "-c", "copy", "-f", "mpegts", "-mpegts_m2ts_mode", "1", file])
    expected = json.loads(json.dumps(q))
    expected.update(name=m["name"], file=os.path.basename(file), container="m2ts", subtitles=[], chapters=[])
    return expected


def write_expected(target, expected):
    path = os.path.join(target, expected["name"] + ".expected.json")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(expected, f, ensure_ascii=False, indent=1)
        f.write("\n")


# ---------------------------------------------------------------------------------------------
# Verify

def ffprobe(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", path],
                       check=True, capture_output=True, text=True)
    return json.loads(r.stdout)


def frequencies(path, track, channels, start=2.1, duration=0.8):
    """Frequency per channel from the zero crossings between two clicks."""
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-ss", str(start), "-t", str(duration), "-i", path,
                        "-map", "0:a:%d" % track, "-f", "s16le", "-ac", str(channels), "-ar", "48000", "-"],
                       check=True, capture_output=True)
    values = struct.unpack("<%dh" % (len(r.stdout) // 2), r.stdout)
    out = []
    for k in range(channels):
        x = values[k::channels]
        crossings = sum(1 for a, b in zip(x, x[1:]) if (a < 0) != (b < 0))
        out.append(round(crossings / 2 / (len(x) / 48000)))
    return out


def all_counters(path, layout, bit_depth):
    """Per frame (display order): frame number from the rows of the top and of the bottom field,
    and whether the flash cell is white. None if the marker is missing."""
    f, bx, by = layout["cell"], layout["bit_x"], layout["bit_y"]
    w, h = layout["flash"][0] + f, by + f
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", path, "-map", "0:v:0",
                        "-vf", "crop=%d:%d:0:0,format=gray" % (w, h), "-f", "rawvideo", "-"],
                       check=True, capture_output=True)
    z = r.stdout
    threshold = ((layout["white"] if bit_depth == 8 else 200) + layout["black"]) / 2
    y_top = (by + f // 2) // 2 * 2
    out = []
    for k in range(len(z) // (w * h)):
        o = k * w * h

        def bright(x, y):
            return z[o + y * w + x] > threshold

        rows = []
        for y in (y_top, y_top + 1):
            if not (bright(bx + f // 2, y) and not bright(bx + f + f // 2, y)):
                rows.append(None)
                continue
            n = 0
            for i in range(layout["bits"]):
                n = n * 2 + bright(bx + (i + 2) * f + f // 2, y)
            rows.append(n)
        out.append((rows[0], rows[1], bright(layout["flash"][0] + f // 2, y_top)))
    return out


def expected_fields(film_frames, pattern):
    """Film frame per field with pulldown, e.g. pattern "23": 2, 3, 2, 3 ... fields per film frame."""
    out = []
    for n in range(film_frames):
        out += [n] * int(pattern[n % len(pattern)])
    return out


def verify(expected, target):
    path = os.path.join(target, expected["file"])
    errors = []
    if not os.path.exists(path):
        return ["file missing: " + expected["file"]]
    p = ffprobe(path)
    duration = float(p["format"]["duration"])
    if abs(duration - expected["duration"]) > 0.1:
        errors.append("duration %.3f instead of %.3f" % (duration, expected["duration"]))
    sv = expected["video"]
    v = [s for s in p["streams"] if s["codec_type"] == "video"]
    a = [s for s in p["streams"] if s["codec_type"] == "audio"]
    u = [s for s in p["streams"] if s["codec_type"] == "subtitle"]
    if len(v) != 1:
        return errors + ["%d video streams" % len(v)]
    v = v[0]
    for k, actual in (("codec", v["codec_name"]), ("width", v["width"]), ("height", v["height"])):
        if actual != sv[k]:
            errors.append("video %s %s instead of %s" % (k, actual, sv[k]))
    if v["r_frame_rate"] != sv["frame_rate"] and v.get("avg_frame_rate") != sv["frame_rate"]:
        errors.append("frame rate %s instead of %s" % (v["r_frame_rate"], sv["frame_rate"]))
    if sv["hdr"] == "hdr10" and v.get("color_transfer") != "smpte2084":
        errors.append("HDR10: color_transfer %s" % v.get("color_transfer"))
    if sv["scan"] == "interlaced":
        # The field order of the stream info is unreliable for MKV (ffprobe reports "bt"); the frames themselves count.
        r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-read_intervals", "%+#1",
                            "-show_entries", "frame=interlaced_frame,top_field_first", "-of", "json", path],
                           check=True, capture_output=True, text=True)
        b = json.loads(r.stdout)["frames"][0]
        if not (b.get("interlaced_frame") == 1 and b.get("top_field_first") == 1):
            errors.append("interlacing: frame %s" % b)
    if len(a) != len(expected["audio"]):
        errors.append("%d audio tracks instead of %d" % (len(a), len(expected["audio"])))
    for i, (s, actual) in enumerate(zip(expected["audio"], a)):
        if actual["codec_name"] != s["codec"] or actual["channels"] != s["channels"]:
            errors.append("audio %d: %s/%d instead of %s/%d" % (i + 1, actual["codec_name"], actual["channels"], s["codec"], s["channels"]))
        language = actual.get("tags", {}).get("language")
        if expected["container"] == "mkv" and language != s["file_language"]:
            errors.append("audio %d: language %s instead of %s" % (i + 1, language, s["file_language"]))
        f = frequencies(path, i, s["channels"])
        if any(abs(x - y) > 3 for x, y in zip(f, s["frequencies"])):
            errors.append("audio %d: %s Hz instead of %s Hz" % (i + 1, f, s["frequencies"]))
    if len(u) != len(expected["subtitles"]):
        errors.append("%d subtitle tracks instead of %d" % (len(u), len(expected["subtitles"])))
    for i, (s, actual) in enumerate(zip(expected["subtitles"], u)):
        if bool(actual.get("disposition", {}).get("forced")) != s["forced"]:
            errors.append("subtitle %d: forced %s" % (i + 1, actual.get("disposition", {}).get("forced")))
    chap = [round(float(k["start_time"]), 3) for k in p.get("chapters", [])]
    if expected["chapters"] and chap != [k["start"] for k in expected["chapters"]]:
        errors.append("chapters %s instead of %s" % (chap, [k["start"] for k in expected["chapters"]]))
    # Frame counter in every frame, flash in the first frame of every full second
    z = all_counters(path, sv["counter"], sv["bit_depth"])
    if len(z) != sv["frames"]:
        errors.append("%d frames instead of %d" % (len(z), sv["frames"]))
    if sv.get("pulldown"):
        actual = [x for top, bottom, _ in z for x in (top, bottom)]
        expected_f = expected_fields(sv["film_frames"], sv["pulldown_pattern"])
        if actual != expected_f:
            k = next((i for i, (x, y) in enumerate(zip(actual, expected_f)) if x != y), min(len(actual), len(expected_f)))
            errors.append("pulldown: field %d shows film frame %s instead of %s" % (k, actual[k] if k < len(actual) else "-", expected_f[k] if k < len(expected_f) else "-"))
        film = [int(x) for x in sv["film_frame_rate"].split("/")]
    else:
        wrong = [(i, top, bottom) for i, (top, bottom, _) in enumerate(z) if top != i or bottom != i]
        if wrong:
            errors.append("counter: %d frames wrong, first %s" % (len(wrong), wrong[0]))
        film = [int(x) for x in sv["frame_rate"].split("/")]
    # Flash: in the frame that shows the first film frame of every second (top field)
    flash_actual = [i for i, (top, _, b) in enumerate(z) if b]
    flash_expected = [i for i, (top, _, _) in enumerate(z) if top is not None and
                      (top == 0 or math.floor(top * film[1] / film[0]) != math.floor((top - 1) * film[1] / film[0]))]
    if flash_actual != flash_expected:
        errors.append("flash in frames %s instead of %s" % (flash_actual[:12], flash_expected[:12]))
    return errors


# ---------------------------------------------------------------------------------------------

def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("action", choices=["generate", "verify"])
    p.add_argument("--target", default=os.path.join(os.path.dirname(HERE), "test-media"))
    p.add_argument("--only", nargs="*", default=None)
    a = p.parse_args()
    for w in ("ffmpeg", "ffprobe"):
        if not shutil.which(w):
            raise SystemExit("%s missing (brew install ffmpeg)" % w)
    os.makedirs(a.target, exist_ok=True)
    import bdmv
    import bdmv_subtitles
    import dvd
    import dvd_subtitles
    import dvd_angles
    import bdmv_angles
    import loose
    extras = {m.NAME: m for m in (bdmv, dvd, dvd_subtitles, bdmv_subtitles, dvd_angles, bdmv_angles)}
    selected = lambda n: a.only is None or n in a.only
    if a.action == "generate":
        media = {}
        with tempfile.TemporaryDirectory() as tmp:
            for m in MEDIA:
                if not selected(m["name"]):
                    continue
                if m.get("source") and m["source"] not in media:
                    media[m["source"]] = json.load(open(os.path.join(a.target, m["source"] + ".expected.json"), encoding="utf-8"))
                print("generating", m["name"], file=sys.stderr)
                expected = generate_medium(m, a.target, tmp, media)
                media[m["name"]] = expected
                write_expected(a.target, expected)
            for module in extras.values():
                if selected(module.NAME):
                    print("generating", module.NAME, file=sys.stderr)
                    write_expected(a.target, module.generate(a.target, tmp))
            if selected(loose.NAME):
                print("generating", loose.NAME, file=sys.stderr)
                loose.generate(a.target, tmp, ffmpeg)
        return
    bad = 0
    names = [m["name"] for m in MEDIA] + list(extras) + [loose.NAME]
    for n in names:
        if not selected(n):
            continue
        if n == loose.NAME:
            errors = loose.verify(a.target)
        else:
            expected = json.load(open(os.path.join(a.target, n + ".expected.json"), encoding="utf-8"))
            module = extras.get(n)
            errors = module.verify(expected, a.target) if module else verify(expected, a.target)
        print(("ok    " if not errors else "ERROR ") + " " + n)
        for f in errors:
            print("       " + f)
        bad += bool(errors)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
