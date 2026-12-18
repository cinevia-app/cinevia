"""HLS with several clients at the same time (runs on the Pi, protocol/reconciliation.md from run 32): per client
master.m3u8, all media playlists, then video and audio segments alternately in order, GET only,
at most MBIT Mbit/s per client (pause after each segment until the rate fits).

python3 -I check/tools/hls_two.py URL TOKEN_FILE SECONDS MBIT FILE1 [FILE2 ...]

URL with /api/v2; a self-signed certificate is accepted (run in the own network). TOKEN_FILE: token
with `play` (a file, so that the token does not show up in the process list). Output JSON on stdout: per
client segments, bytes, errors, longest segment, plus the WebVTT segments of the subtitles (`subtitles`,
server session 39): each must start with WEBVTT and carry X-TIMESTAMP-MAP, otherwise it counts as an error.
`slow` (server session 63): every segment over 1 s with start (UTC), duration, time to first byte and
bytes (at most 50), `largest` the largest segment: this way an outlier can be attributed to the server (first byte
late) or to the size of the segment (transfer).
The caller measures RSS on the server itself.
"""
import json
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

url, token_file, duration, mbit = sys.argv[1].rstrip("/"), sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
files = sys.argv[5:]
token = open(token_file).read().strip().splitlines()[-1]
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
end = time.time() + duration
local = threading.local()


def fetch(path):
    req = urllib.request.Request(url + path, headers={"Authorization": "Bearer " + token})
    t0 = time.time()
    with urllib.request.urlopen(req, context=ctx, timeout=60) as a:
        first = a.read(1)
        local.first = time.time() - t0
        return first + a.read()


def lines(text):
    return [z.strip() for z in text.decode().splitlines() if z.strip() and not z.startswith("#")]


def uris(text):
    """Playlists from the master: variant lines and URI= in EXT-X-MEDIA."""
    out = []
    for z in text.decode().splitlines():
        z = z.strip()
        if z.startswith("#EXT-X-MEDIA") and 'URI="' in z:
            out.append(z.split('URI="', 1)[1].split('"', 1)[0])
        elif z and not z.startswith("#"):
            out.append(z)
    return out


def client(file_id, results):
    base = "/files/%s/hls/" % file_id
    e = {"file": file_id, "segments": 0, "bytes": 0, "errors": [], "longest": ["", 0.0], "playlists": 0,
         "subtitles": 0, "cues": 0, "largest": ["", 0.0, 0], "slow": []}
    results[file_id] = e
    try:
        master = fetch(base + "master.m3u8")
        playlists = []
        for u in uris(master):
            p = urllib.parse.urljoin(base, u)
            playlists.append((p, lines(fetch(p))))
            e["playlists"] += 1
        # Video first, then audio/subtitles alternately: one segment from each list per round
        sequences = [[urllib.parse.urljoin(p, s) for s in segs] for p, segs in playlists]
        # A player also loads the init segments (EXT-X-MAP); the segments of the list are enough here
        i = 0
        while time.time() < end and any(i < len(f) for f in sequences):
            for f in sequences:
                if i >= len(f) or time.time() >= end:
                    continue
                t0 = time.time()
                try:
                    data = fetch(f[i])
                except (urllib.error.URLError, OSError) as x:
                    e["errors"].append("%s: %s" % (f[i], x))
                    continue
                n = len(data)
                if f[i].split("?")[0].endswith(".vtt"):
                    e["subtitles"] += 1
                    text = data.decode("utf-8", "replace")
                    if not text.startswith("WEBVTT") or "X-TIMESTAMP-MAP=MPEGTS:" not in text:
                        e["errors"].append("%s: no WebVTT with X-TIMESTAMP-MAP" % f[i])
                    e["cues"] += text.count("-->")
                dt = time.time() - t0
                e["segments"] += 1
                e["bytes"] += n
                if dt > e["longest"][1]:
                    e["longest"] = [f[i].rsplit("/", 1)[-1], round(dt, 2), n]
                if n > e["largest"][2]:
                    e["largest"] = [f[i].rsplit("/", 1)[-1], round(dt, 2), n]
                if dt > 1.0 and len(e["slow"]) < 50:
                    e["slow"].append([f[i].rsplit("/", 1)[-1], time.strftime("%H:%M:%S", time.gmtime(t0)), round(dt, 2),
                                      round(getattr(local, "first", 0.0), 2), n])
                target = n * 8 / (mbit * 1e6)
                if target > dt:
                    time.sleep(min(target - dt, max(0.0, end - time.time())))
            i += 1
    except Exception as x:  # setup (master, playlist) failed
        e["errors"].append("setup: %s" % x)


results = {}
begin = time.strftime("%H:%M:%S", time.gmtime())
threads = [threading.Thread(target=client, args=(d, results)) for d in files]
for f in threads:
    f.start()
for f in threads:
    f.join()
print(json.dumps({"begin_utc": begin, "end_utc": time.strftime("%H:%M:%S", time.gmtime()),
                  "mbit": mbit, "clients": results,
                  "total": {"segments": sum(c["segments"] for c in results.values()),
                            "bytes": sum(c["bytes"] for c in results.values()),
                            "subtitles": sum(c["subtitles"] for c in results.values()),
                            "errors": sum(len(c["errors"]) for c in results.values())}}, indent=1))
