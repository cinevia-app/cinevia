#!/usr/bin/env python3
"""Loose files for the reader tests in the folder `loose` below the test media: Matroska, transport and program
streams without `<name>.expected.json` (the tests compare them with ffprobe or name the values themselves).

test_media.py generates and verifies them together with the other media (`--only loose` for these alone).
The tests find them through `TestMedia.loose`; CINEVIA_TEST_DATA names another folder with the same file names.
"""

import json
import os
import subprocess

import pulldown

NAME = "loose"

CHAPTERS = [(0, 10000, "Start"), (10000, 20000, "Middle"), (20000, 30000, "End")]
SUBTITLES = "1\n00:00:01,000 --> 00:00:04,000\nFirst subtitle\n\n2\n00:00:12,000 --> 00:00:15,000\nSecond subtitle\n"
HDR = ("hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc"
       ":master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400"
       ":keyint=48:min-keyint=48:scenecut=0:log-level=error")

# File: (codecs in stream order, width, height, duration in s)
FILES = {
    "h264_aac.mkv": (["h264", "aac"], 1280, 720, 30),
    "hevc10_hdr10_ac3_aac_eac3.mkv": (["hevc", "ac3", "aac", "eac3", "subrip"], 1920, 1080, 30),
    "mpeg2_ac3.mkv": (["mpeg2video", "ac3"], 720, 576, 10),
    "h264_ac3.m2ts": (["h264", "ac3"], 1280, 720, 30),
    "h264_ac3_dvb.ts": (["h264", "ac3"], 1280, 720, 30),
    "hevc10_hdr10_ac3_eac3.m2ts": (["hevc", "ac3", "eac3"], 1920, 1080, 30),
    "ntsc_pulldown.vob": (["mpeg2video", "ac3"], 720, 480, 20),
    "ntsc_2997.vob": (["mpeg2video", "ac3"], 720, 480, 20),
    "ntsc_hard_telecine.vob": (["mpeg2video", "ac3"], 720, 480, 20),
    "ntsc_fields.vob": (["mpeg2video", "ac3"], 720, 480, 20),
}


def picture(size, rate, seconds):
    return ["-f", "lavfi", "-t", str(seconds), "-i", "testsrc2=size=%s:rate=%s" % (size, rate)]


def tone(hertz, seconds):
    return ["-f", "lavfi", "-t", str(seconds), "-i", "sine=frequency=%d:sample_rate=48000" % hertz]


def generate(target, tmp, ffmpeg):
    folder = os.path.join(target, NAME)
    os.makedirs(folder, exist_ok=True)
    out = lambda n: os.path.join(folder, n)
    work = lambda n: os.path.join(tmp, n)

    with open(work("loose.srt"), "w", encoding="utf-8") as f:
        f.write(SUBTITLES)
    with open(work("loose.chapters"), "w", encoding="utf-8") as f:
        f.write(";FFMETADATA1\ntitle=Test movie HDR10\n")
        for start, end, title in CHAPTERS:
            f.write("[CHAPTER]\nTIMEBASE=1/1000\nSTART=%d\nEND=%d\ntitle=%s\n" % (start, end, title))

    # HEVC Main10 HDR10 with three audio tracks, SRT and chapters. The languages are deu/fra on purpose:
    # the readers have to map them to ger/fre. The bit rate is fixed, a test checks its range.
    ffmpeg(picture("1920x1080", "24000/1001", 30) + tone(440, 30) + tone(660, 30) + tone(880, 30)
           + ["-i", work("loose.srt"), "-i", work("loose.chapters"),
              "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:a", "-map", "4:s", "-map_metadata", "5", "-map_chapters", "5",
              "-vf", "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv",
              "-c:v", "libx265", "-preset", "ultrafast", "-b:v", "6M", "-profile:v", "main10", "-x265-params", HDR,
              "-c:a:0", "ac3", "-b:a:0", "448k", "-ac:a:0", "6", "-c:a:1", "aac", "-b:a:1", "192k", "-ac:a:1", "2",
              "-c:a:2", "eac3", "-b:a:2", "256k", "-ac:a:2", "2", "-c:s", "srt",
              "-metadata:s:a:0", "language=deu", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=fra",
              "-metadata:s:s:0", "language=deu", out("hevc10_hdr10_ac3_aac_eac3.mkv")])
    ffmpeg(picture("1280x720", "25", 30) + tone(550, 30)
           + ["-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-g", "50", "-pix_fmt", "yuv420p",
              "-c:a", "aac", "-b:a", "160k", "-ac", "2", out("h264_aac.mkv")])
    ffmpeg(picture("720x576", "25", 10) + tone(440, 10)
           + ["-c:v", "mpeg2video", "-b:v", "5M", "-g", "12", "-bf", "2", "-pix_fmt", "yuv420p", "-aspect", "16:9",
              "-c:a", "ac3", "-b:a", "192k", out("mpeg2_ac3.mkv")])

    # Transport streams: 192-byte packets as on a Blu-ray, and 188 bytes in DVB style (AC-3 as stream type 0x06)
    m2ts = ["-f", "mpegts", "-mpegts_m2ts_mode", "1"]
    ffmpeg(["-i", out("hevc10_hdr10_ac3_aac_eac3.mkv"), "-map", "0:v", "-map", "0:a:0", "-map", "0:a:2", "-c", "copy"]
           + m2ts + [out("hevc10_hdr10_ac3_eac3.m2ts")])
    ffmpeg(["-i", out("h264_aac.mkv"), "-map", "0:v", "-map", "0:a", "-c:v", "copy", "-c:a", "ac3", "-b:a", "384k", "-ac", "6"]
           + m2ts + [out("h264_ac3.m2ts")])
    ffmpeg(["-i", out("h264_aac.mkv"), "-map", "0:v", "-map", "0:a", "-c:v", "copy", "-c:a", "ac3", "-b:a", "192k",
            "-f", "mpegts", "-mpegts_flags", "system_b", out("h264_ac3_dvb.ts")])

    # NTSC program streams as on a DVD: soft pulldown (flags only), plain 29.97, hard telecine, real fields. The core
    # needs 20 pictures for the pulldown; higher bitrates are covered by StreamTests/pulldownAtEveryBitrate.
    audio = ["-c:a", "ac3", "-b:a", "192k", "-ac", "2"]
    interlaced = ["-c:v", "mpeg2video", "-flags", "+ilme+ildct", "-alternate_scan", "1", "-b:v", "6M", "-g", "15", "-bf", "2"]
    ffmpeg(picture("720x480", "24000/1001", 20) + tone(440, 20)
           + ["-map", "0:v", "-c:v", "mpeg2video", "-b:v", "5M", "-g", "12", "-bf", "2", "-aspect", "16:9", "-f", "mpeg2video", work("film.m2v"),
              "-map", "1:a"] + audio + [work("film.ac3")])
    with open(work("film.m2v"), "rb") as f:
        flagged = pulldown.soft_pulldown(f.read())
    with open(work("pulldown.m2v"), "wb") as f:
        f.write(flagged)
    ffmpeg(["-fflags", "+genpts", "-f", "mpegvideo", "-i", work("pulldown.m2v"), "-i", work("film.ac3"), "-c", "copy",
            "-f", "vob", out("ntsc_pulldown.vob")])
    ffmpeg(picture("720x480", "30000/1001", 20) + tone(440, 20)
           + ["-c:v", "mpeg2video", "-b:v", "5M", "-g", "15", "-bf", "2", "-aspect", "4:3"] + audio + ["-f", "vob", out("ntsc_2997.vob")])
    ffmpeg(picture("720x480", "24000/1001", 20) + tone(440, 20)
           + ["-vf", "telecine=first_field=top:pattern=23,setfield=tff"] + interlaced + ["-aspect", "16:9"] + audio
           + ["-f", "vob", out("ntsc_hard_telecine.vob")])
    ffmpeg(picture("720x480", "60000/1001", 20) + tone(440, 20)
           + ["-vf", "tinterlace=mode=interleave_top,setfield=tff"] + interlaced + ["-b:v", "4M", "-aspect", "4:3"] + audio
           + ["-f", "vob", out("ntsc_fields.vob")])


def verify(target):
    """Every file is there with its streams, size and duration; a missing one is an error, not a skipped test."""
    errors = []
    for name, (codecs, width, height, duration) in FILES.items():
        path = os.path.join(target, NAME, name)
        if not os.path.exists(path):
            errors.append("file missing: %s/%s" % (NAME, name))
            continue
        r = subprocess.run(["ffprobe", "-v", "error", "-print_format", "json", "-show_format", "-show_streams", path],
                           check=True, capture_output=True, text=True)
        p = json.loads(r.stdout)
        streams = [s for s in p["streams"] if s.get("codec_name") != "dvd_nav_packet"]
        actual = [s["codec_name"] for s in streams]
        if sorted(actual) != sorted(codecs):
            errors.append("%s: %s instead of %s" % (name, actual, codecs))
        v = [s for s in streams if s["codec_type"] == "video"]
        if v and (v[0]["width"], v[0]["height"]) != (width, height):
            errors.append("%s: %sx%s instead of %sx%s" % (name, v[0]["width"], v[0]["height"], width, height))
        if abs(float(p["format"]["duration"]) - duration) > 0.3:
            errors.append("%s: duration %s instead of %s" % (name, p["format"]["duration"], duration))
    return errors
