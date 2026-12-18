"""bdmv-dts: Blu-ray folder with DTS for the companion audio (server job 70). Two clips (10 s and 8 s, 320x180 H.264,
PID 0x1011) in playlist 00800.mpls; audio: DTS 5.1 `eng` (PID 0x1100, coding type 0x82) and AC-3 2.0 `ger` (PID 0x1101).
In the second clip the DTS audio is missing from 3.0 to 3.5 s (a gap that the companion audio carries as silence). So English
has only DTS and needs a companion audio track, German does not.

Not in the repo; the tests generate the folder when needed:

    python3 check/tools/bdmv_dts.py <target>     # creates <target>/bdmv-dts, writes the expected values as JSON to stdout
"""

import json
import os
import sys

import bdmv
import test_media as tm

NAME = "bdmv-dts"
PLAYLIST = 800
AUDIO = [  # like bdmv.AUDIO: (coding type, language in the file, B form, base tone, channels)
    (0x82, "eng", "eng", 0, 6),       # DTS
    (0x81, "deu", "ger", 0, 2),       # AC-3
]
CLIPS = [10.0, 8.0]
GAP = (1, 3.0, 3.5)                   # clip, from, to (seconds from the start of the clip)


def tone(seed, duration):
    """Not periodic, below 2 kHz: two frequency-modulated tones with an envelope."""
    return ("aevalsrc=exprs='0.25*sin(2*PI*(300+%d+180*sin(0.37*t+%g))*t)*(0.6+0.4*sin(1.3*t+%g))"
            "+0.15*sin(2*PI*(900+250*sin(0.23*t+%g))*t)':s=48000:d=%g" % (int(seed * 37) % 200, seed, seed, seed * 2, duration))


def generate_clip(path, k, duration):
    a1 = "[1:a]pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0"
    if GAP[0] == k:
        a1 += ",aselect='not(between(t,%g,%g))'" % GAP[1:]
    tm.ffmpeg(["-f", "lavfi", "-i", "testsrc2=s=320x180:r=24000/1001:d=%g" % duration,
               "-f", "lavfi", "-i", tone(k + 1, duration), "-f", "lavfi", "-i", tone(k + 7, duration),
               "-filter_complex", a1 + "[a1];[2:a]pan=stereo|FL=c0|FR=0.7*c0[a2]", "-t", "%g" % duration,
               "-map", "0:v", "-map", "[a1]", "-map", "[a2]", "-c:v", "libx264", "-preset", "ultrafast", "-g", "24",
               "-pix_fmt", "yuv420p", "-c:a:0", "dca", "-strict", "-2", "-b:a:0", "1509k", "-c:a:1", "ac3", "-b:a:1", "192k",
               "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=deu",
               "-streamid", "0:%d" % bdmv.VIDEO_PID, "-streamid", "1:%d" % bdmv.AUDIO_PID, "-streamid", "2:%d" % (bdmv.AUDIO_PID + 1),
               "-f", "mpegts", "-mpegts_m2ts_mode", "1", path])


def generate(target, tmp=None):
    b = os.path.join(target, NAME, "BDMV")
    for d in ("PLAYLIST", "CLIPINF", "STREAM", "BACKUP"):
        os.makedirs(os.path.join(b, d), exist_ok=True)
    clips, info = [], []
    saved = (bdmv.AUDIO, bdmv.PG, bdmv.CHAPTERS_IN_CLIP)
    bdmv.AUDIO, bdmv.PG, bdmv.CHAPTERS_IN_CLIP = AUDIO, [], [[0.0] for _ in CLIPS]
    try:
        for k, duration in enumerate(CLIPS):
            name = "%05d" % k
            m2ts = os.path.join(b, "STREAM", name + ".m2ts")
            generate_clip(m2ts, k, duration)
            entries, first, packets = bdmv.read_m2ts(m2ts)
            end = first + round(duration * 90000)
            bdmv.write_clpi(os.path.join(b, "CLIPINF", name + ".clpi"), entries, first, end, packets)
            clips.append((name, first // 2, end // 2))
            info.append({"clip": name, "in_45khz": first // 2, "out_45khz": end // 2, "entry_points": len(entries)})
        bdmv.write_mpls(os.path.join(b, "PLAYLIST", "%05d.mpls" % PLAYLIST), clips)
    finally:
        bdmv.AUDIO, bdmv.PG, bdmv.CHAPTERS_IN_CLIP = saved
    bdmv.write_index(os.path.join(b, "index.bdmv"))
    bdmv.write_movieobject(os.path.join(b, "MovieObject.bdmv"))
    for n in ("index.bdmv", "MovieObject.bdmv"):
        with open(os.path.join(b, n), "rb") as q, open(os.path.join(b, "BACKUP", n), "wb") as z:
            z.write(q.read())
    return {"name": NAME, "playlist": "%05d.mpls" % PLAYLIST, "duration": sum(CLIPS), "clips": info,
            "audio": [{"pid": bdmv.AUDIO_PID, "codec": "dts", "language": "eng", "channels": 6},
                      {"pid": bdmv.AUDIO_PID + 1, "codec": "ac3", "language": "ger", "channels": 2}],
            "gap": {"clip": GAP[0], "from": GAP[1], "to": GAP[2]}}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    print(json.dumps(generate(sys.argv[1]), indent=1))
