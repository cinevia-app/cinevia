"""bdmv-uhd: the UHD test medium `hevc10-2160p23976-hdr10.mkv` as a Blu-ray folder like on a UHD BD (server job 69,
HLS from UHD disc images). One clip 00000.m2ts with the video unchanged (HEVC Main10, HDR10, PID 0x1011), the E-AC-3 5.1
`ger` unchanged (PID 0x1100) and an LPCM track `eng` (PID 0x1101, as Blu-rays carry them; HLS does not know LPCM, so the
language is missing there). Playlist 00800.mpls with one PlayItem, chapters at 0 and 5 s; STN and CLPI state HEVC 2160p
23.976 with dynamic_range_type 1 (HDR10) and BT.2020.

Not in the repo (16 MB of video); the tests generate the folder when needed:

    python3 check/tools/bdmv_uhd.py <target>     # creates <target>/bdmv-uhd, writes the expected values as JSON to stdout
"""

import json
import os
import struct
import sys

import bdmv
import test_media as tm

NAME = "bdmv-uhd"
HERE = os.path.dirname(os.path.abspath(__file__))
SOURCE = os.path.join(HERE, "..", "test-media", "hevc10-2160p23976-hdr10.mkv")
VIDEO_PID = bdmv.VIDEO_PID
AUDIO = [  # (coding type on the Blu-ray, language, B form, -, channels) like bdmv.AUDIO
    (0x84, "deu", "ger", 0, 6),       # E-AC-3 (Dolby Digital Plus)
    (0x80, "eng", "eng", 0, 2),       # LPCM
]
PLAYLIST = 800


def coding_info(coding_type, channels, language):
    """Like bdmv.coding_info, video as HEVC 2160p 23.976 with HDR10 and BT.2020."""
    if coding_type == 0x1B:
        body = be("BBBBB", 0x24, 0x81, (1 << 4) | 2, 0, 0)
        return be("B", 0x15) + body + bytes(0x15 - len(body))
    return ORIGINAL_CODING_INFO(coding_type, channels, language)


def stn():
    entry = lambda pid: be("BBH", 9, 1, pid) + bytes(6)
    body = entry(VIDEO_PID) + be("BBBBB", 5, 0x24, 0x81, (1 << 4) | 2, 0) + bytes(1)
    for i, (coding_type, language, _, _, channels) in enumerate(AUDIO):
        body += entry(bdmv.AUDIO_PID + i) + be("BBB", 5, coding_type, (6 if channels == 6 else 3) << 4 | 1) + language.encode()
    content = be("H", 0) + be("BBBBBBB", 1, len(AUDIO), 0, 0, 0, 0, 0) + bytes(5) + body
    return be("H", len(content)) + content


be = bdmv.be
ORIGINAL_CODING_INFO = bdmv.coding_info


def generate(target, tmp=None):
    root = os.path.join(target, NAME)
    b = os.path.join(root, "BDMV")
    for d in ("PLAYLIST", "CLIPINF", "STREAM", "BACKUP"):
        os.makedirs(os.path.join(b, d), exist_ok=True)
    m2ts = os.path.join(b, "STREAM", "00000.m2ts")
    duration = 240 * 1001 / 24000
    tm.ffmpeg(["-i", SOURCE, "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000:duration=%.6f" % duration,
               "-map", "0:v:0", "-map", "0:a:0", "-map", "1:a:0", "-c:v", "copy", "-c:a:0", "copy",
               "-c:a:1", "pcm_bluray", "-ac:a:1", "2", "-metadata:s:a:1", "language=eng", "-metadata:s:a:0", "language=deu",
               "-streamid", "0:%d" % VIDEO_PID, "-streamid", "1:%d" % bdmv.AUDIO_PID, "-streamid", "2:%d" % (bdmv.AUDIO_PID + 1),
               "-f", "mpegts", "-mpegts_m2ts_mode", "1", m2ts])
    entries, first, packets = bdmv.read_m2ts(m2ts)
    end = first + round(240 * 90000 * 1001 / 24000)
    saved = (bdmv.AUDIO, bdmv.PG, bdmv.CHAPTERS_IN_CLIP, bdmv.coding_info, bdmv.stn)
    bdmv.AUDIO, bdmv.PG, bdmv.CHAPTERS_IN_CLIP, bdmv.coding_info, bdmv.stn = AUDIO, [], [[0.0, 5.0]], coding_info, stn
    try:
        bdmv.write_clpi(os.path.join(b, "CLIPINF", "00000.clpi"), entries, first, end, packets)
        bdmv.write_mpls(os.path.join(b, "PLAYLIST", "%05d.mpls" % PLAYLIST), [("00000", first // 2, end // 2)])
    finally:
        bdmv.AUDIO, bdmv.PG, bdmv.CHAPTERS_IN_CLIP, bdmv.coding_info, bdmv.stn = saved
    bdmv.write_index(os.path.join(b, "index.bdmv"))
    bdmv.write_movieobject(os.path.join(b, "MovieObject.bdmv"))
    for n in ("index.bdmv", "MovieObject.bdmv"):
        with open(os.path.join(b, n), "rb") as q, open(os.path.join(b, "BACKUP", n), "wb") as z:
            z.write(q.read())
    return {
        "name": NAME, "file": NAME, "container": "bdmv", "duration": round(duration, 6),
        "playlists": [{"name": "%05d.mpls" % PLAYLIST, "main_feature": True, "duration": round(duration, 6),
                       "clips": [{"clip": "00000", "frames": 240, "in_45khz": first // 2, "out_45khz": end // 2,
                                  "entry_points": len(entries), "packets": packets}]}],
        "video": {"codec": "hevc", "profile": "Main 10", "pid": VIDEO_PID, "width": 3840, "height": 2160, "frame_rate": "24000/1001",
                  "frames": 240, "hdr": "hdr10", "transfer": "smpte2084", "color_space": "bt2020"},
        "audio": [{"pid": bdmv.AUDIO_PID, "codec": "eac3", "language": "ger", "channels": 6},
                  {"pid": bdmv.AUDIO_PID + 1, "codec": "pcm_bluray", "language": "eng", "channels": 2}],
        "chapters": [0.0, 5.0],
    }


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    print(json.dumps(generate(sys.argv[1]), indent=1))
