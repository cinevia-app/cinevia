"""Episodes DVD for the converter test (server session 16): one title set, two titles like two episodes of a
series (16 and 17 minutes, three chapters = three cells each), one VOB, PAL 16:9, one AC-3 track. The lengths
lie in the range in which the server splits a series disc image into episodes (15 to 90 minutes), and
differ, so that the titles do not count as duplicates. Low bitrate (300 kbit/s), so that the
disc image stays small (about 90 MB). Not part of the standard test media (too long for CI).

    python3 -I check/tools/episodes_dvd.py TARGET_FOLDER        # TARGET_FOLDER/Test Series S01E01-E02/VIDEO_TS
    hdiutil makehybrid -udf -o "Test Series S01E01-E02.iso" "TARGET_FOLDER/Test Series S01E01-E02"

check/tools/dvd.py writes the IFO (several titles via `titles` and `chapters`).
"""

import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dvd  # noqa: E402

NAME = "Test Series S01E01-E02"
RATE = 25
# Chapters (cells) per episode in minutes from the start of the episode; episode 1 16 min, episode 2 17 min
EPISODES = [([0, 6, 11], 16), ([0, 6, 12], 17)]


def generate_vob(path, frames):
    duration = frames / RATE
    args = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=%g" % duration,
            "-map", "0:v", "-map", "1:a", "-frames:v", str(frames), "-target", "pal-dvd", "-aspect", "16:9",
            "-flags", "+cgop", "-sc_threshold", "1000000000", "-b:v", "300k", "-maxrate", "600k",
            "-c:a", "ac3", "-b:a", "64k", "-ac", "2", path]
    subprocess.run(args, check=True)


def main(target):
    folder = os.path.join(target, NAME, "VIDEO_TS")
    os.makedirs(folder, exist_ok=True)
    dvd.AUDIO = [("en", "eng", 440, 2)]
    boundary_frames, begin = [], 0
    for chap, minutes in EPISODES:
        boundary_frames += [begin + m * 60 * RATE for m in chap]
        begin += minutes * 60 * RATE
    frames = begin
    vob = os.path.join(folder, "VTS_01_1.VOB")
    generate_vob(vob, frames)
    vobus, n = dvd.read_vob(vob)
    start = vobus[0][1]
    index = []
    for b in boundary_frames:
        pts = start + b * 90000 // RATE
        i = next((j for j, (_, p) in enumerate(vobus) if p == pts), None)
        if i is None:
            raise SystemExit("no VOBU at frame %d" % b)
        index.append(i)
    cells = []
    for k, i in enumerate(index):
        j = index[k + 1] if k + 1 < len(index) else len(vobus)
        last = (vobus[j][0] if j < len(vobus) else n) - 1
        b = (boundary_frames[k + 1] if k + 1 < len(boundary_frames) else frames) - boundary_frames[k]
        cells.append((b, vobus[i][0], vobus[j - 1][0], last))
    titles, z = [], 0
    for chap, _ in EPISODES:
        titles.append(list(range(z, z + len(chap))))
        z += len(chap)
    dvd.write_vts(folder, n, vobus, cells, titles=titles)
    dvd.write_vmg(folder, chapters=[len(k) for k, _ in EPISODES])
    print(json.dumps({"name": NAME, "titles": [{"number": t + 1, "duration": m * 60, "chapters": len(k)} for t, (k, m) in enumerate(EPISODES)],
                      "vobus": len(vobus), "sectors": n}))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    main(sys.argv[1])
