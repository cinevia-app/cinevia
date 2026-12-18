#!/usr/bin/env python3
"""Check the seams of a converted file (convert_video, docs/converter.md 9).

    python3 -I check/tools/seams.py RESULT.mkv [--section 300]

Reads the timestamps of all packets of the first video and audio track with ffprobe and reports:
- video: count, intervals that do not match the frame duration (gaps, duplicates);
- audio: intervals that do not match the frame duration, duplicate timestamps;
- then an ffmpeg decode (video and first audio track) without output: every warning or error message.
With --section only packets within 3 s of each section boundary (faster for long films).
Exits with status 1 if anything stands out.
"""
import json
import subprocess
import sys


def packets(file, track):
    a = ["ffprobe", "-v", "error", "-select_streams", track, "-show_entries", "packet=pts_time,duration_time",
         "-of", "json", file]
    d = json.loads(subprocess.run(a, capture_output=True, check=True, text=True).stdout)
    r = []
    for p in d.get("packets", []):
        if "pts_time" in p:
            r.append((float(p["pts_time"]), float(p.get("duration_time") or 0)))
    return sorted(r)


def gaps(items, name, window):
    if not items:
        return [f"{name}: no packets"]
    step = sorted(d for _, d in items if d > 0)
    step = step[len(step) // 2] if step else 0
    findings = []
    for (t0, _), (t1, _) in zip(items, items[1:]):
        if window and not window(t0):
            continue
        d = t1 - t0
        if abs(d - step) > 0.002:
            kind = "duplicate" if d < 0.0005 else ("gap" if d > step else "too close")
            findings.append(f"{name}: {kind} at {t0:.3f} -> {t1:.3f} ({d * 1000:.1f} ms instead of {step * 1000:.1f})")
    return findings


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2
    file = args[0]
    section = float(args[args.index("--section") + 1]) if "--section" in args else None
    window = None
    if section:
        window = lambda t: min(t % section, section - t % section) < 3   # noqa: E731

    video, audio = packets(file, "v:0"), packets(file, "a:0")
    findings = gaps(video, "video", window) + gaps(audio, "audio", window)
    duration = (video[-1][0] + video[-1][1] - video[0][0]) if video else 0
    print(f"{file}: {len(video)} frames, {duration:.2f} s video, {len(audio)} audio frames")
    e = subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-v", "warning", "-i", file, "-map", "0:v:0", "-map", "0:a:0",
                        "-f", "null", "-"], capture_output=True, text=True)
    findings += [f"ffmpeg: {z}" for z in e.stderr.splitlines() if z.strip()]
    for m in findings[:50]:
        print(m)
    if len(findings) > 50:
        print(f"... and {len(findings) - 50} more")
    print("no anomalies" if not findings else f"{len(findings)} anomalies")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
