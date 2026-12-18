"""Soak against a running server, read-only (owner 13.11.2026: soak on the Pi at night, server session 59).

Unlike scripts/soak-test.py this tool starts no server of its own and creates nothing: it only reads, with
an existing token, until the time given by --until. At the same time:
  - a range stream (--range FILE, at --mbit, 16 MiB requests, starting over at the end),
  - an HLS client (--hls FILE, at --mbit): master, media playlists, segments in order, starting over at the end,
  - catalog queries every --interval seconds in turn: GET /server, /health, /titles?limit=100 (pages),
    /titles?search=..., /titles/{id}.
During --pause (for instance around the server's daily backup, which otherwise waits for the streams to end) no
streams run, only the catalog queries.

No subtitles (the server stores them on its disk on the first request), no progress, no jobs.
Output: one JSON line per 5 minutes in <report>.jsonl (kept even on abort), at the end <report>.json with the
totals. The caller measures RSS and metrics on the server (ssh), see protocol/reconciliation.md.

    scripts/time-limit 14400 python3 -I check/tools/soak_pi.py --url https://pi:48443/api/v2 \\
        --token-file TOKEN_FILE --until 05:50 --pause 04:20-04:50 --range dat-1025 --hls dat-277 --report B

Times in the local time of this machine. A self-signed certificate is accepted (own network).
"""
import argparse
import json
import random
import ssl
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

p = argparse.ArgumentParser(description="Soak against a running server, read-only")
p.add_argument("--url", required=True, help="with /api/v2")
p.add_argument("--token-file", required=True, help="last line: token with read and play")
p.add_argument("--until", required=True, help="HH:MM local time; if it has passed today, tomorrow")
p.add_argument("--pause", default="", help="HH:MM-HH:MM without streams")
p.add_argument("--range", default="", help="file for the range stream")
p.add_argument("--hls", default="", help="file for the HLS client")
p.add_argument("--mbit", type=float, default=20)
p.add_argument("--interval", type=float, default=5, help="seconds between two catalog queries")
p.add_argument("--report", required=True, help="path without extension")
a = p.parse_args()

URL = a.url.rstrip("/")
TOKEN = open(a.token_file).read().strip().splitlines()[-1]
CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE
BUCKET = 300


def time_today(hhmm, after=None):
    h, m = (int(x) for x in hhmm.split(":"))
    now = time.localtime(after or time.time())
    t = time.mktime((now.tm_year, now.tm_mon, now.tm_mday, h, m, 0, 0, 0, -1))
    return t if t > (after or time.time()) else t + 86400


END = time_today(a.until)


def in_pause(t=None):
    if not a.pause:
        return False
    start, stop = a.pause.split("-")
    lt = time.localtime(t or time.time())
    m = lt.tm_hour * 60 + lt.tm_min
    v = int(start[:2]) * 60 + int(start[3:]); b = int(stop[:2]) * 60 + int(stop[3:])
    return v <= m < b if v < b else (m >= v or m < b)


lock = threading.Lock()
buckets = {}    # start -> {kind: {"n", "errors", "ms": [], "bytes"}}
total = {}
error_list = []


def record(kind, ms, n_bytes=0, error=None):
    b = int(time.time() // BUCKET * BUCKET)
    with lock:
        for target in (buckets.setdefault(b, {}), total):
            e = target.setdefault(kind, {"n": 0, "errors": 0, "ms": [], "bytes": 0})
            e["n"] += 1
            e["bytes"] += n_bytes
            e["ms"].append(ms)
            if error:
                e["errors"] += 1
        if error and len(error_list) < 200:
            error_list.append({"time": time.strftime("%H:%M:%S"), "kind": kind, "error": error})


def fetch(path, headers=None, kind=None, read=True):
    h = {"Authorization": "Bearer " + TOKEN}
    h.update(headers or {})
    t0 = time.time()
    try:
        with urllib.request.urlopen(urllib.request.Request(URL + path, headers=h), context=CTX, timeout=60) as r:
            d = r.read() if read else b""
            if kind:
                record(kind, (time.time() - t0) * 1000, len(d))
            return d, r.headers
    except (urllib.error.URLError, OSError, ValueError) as x:
        if kind:
            record(kind, (time.time() - t0) * 1000, 0, "%s: %s" % (path.split("?")[0], x))
        return None, None


def wait_for_rate(t0, n_bytes):
    target = n_bytes * 8 / (a.mbit * 1e6)
    rest = target - (time.time() - t0)
    if rest > 0:
        time.sleep(min(rest, max(0.0, END - time.time())))


def range_stream():
    path = "/files/%s/stream" % a.range
    pos, size = 0, None
    while time.time() < END:
        if in_pause():
            time.sleep(10)
            continue
        t0 = time.time()
        d, h = fetch(path, {"Range": "bytes=%d-%d" % (pos, pos + (16 << 20) - 1)}, "range")
        if d is None:
            time.sleep(5)
            continue
        cr = (h.get("Content-Range") or "") if h else ""
        if "/" in cr and cr.rsplit("/", 1)[1].isdigit():
            size = int(cr.rsplit("/", 1)[1])
        pos += len(d)
        if not d or (size and pos >= size):
            pos = 0
        wait_for_rate(t0, len(d))


def lines(text):
    return [z.strip() for z in text.decode().splitlines() if z.strip() and not z.startswith("#")]


def hls_client():
    base = "/files/%s/hls/" % a.hls
    while time.time() < END:
        if in_pause():
            time.sleep(10)
            continue
        master, _ = fetch(base + "master.m3u8", kind="hls_playlist")
        if master is None:
            time.sleep(10)
            continue
        playlists = []
        for z in master.decode().splitlines():
            z = z.strip()
            u = z.split('URI="', 1)[1].split('"', 1)[0] if z.startswith("#EXT-X-MEDIA") and 'URI="' in z else (z if z and not z.startswith("#") else None)
            if u and "TYPE=SUBTITLES" not in z:   # no subtitles (see above)
                pl = urllib.parse.urljoin(base, u)
                text, _ = fetch(pl, kind="hls_playlist")
                if text is not None:
                    playlists.append([urllib.parse.urljoin(pl, s) for s in lines(text)])
        i = 0
        while time.time() < END and not in_pause() and any(i < len(f) for f in playlists):
            for f in playlists:
                if i >= len(f) or time.time() >= END:
                    continue
                t0 = time.time()
                d, _ = fetch(f[i], kind="hls_segment")
                if d is not None:
                    wait_for_rate(t0, len(d))
            i += 1


def catalog():
    title_ids, k = [], 0
    words = ["der", "die", "star", "james", "house", "the", "an", "blade", "herr", "ring"]  # language-check: german-data
    while time.time() < END:
        t0 = time.time()
        kind = k % 5
        if kind == 0:
            fetch("/server", kind="server")
        elif kind == 1:
            fetch("/health", kind="health")
        elif kind == 2:
            d, _ = fetch("/titles?limit=100&after=s%d" % random.choice([0, 100, 200, 300, 400]), kind="titles_page")
            if d:
                try:
                    title_ids = [t["id"] for t in json.loads(d).get("items", [])] or title_ids
                except ValueError:
                    pass
        elif kind == 3:
            fetch("/titles?limit=50&search=" + random.choice(words), kind="titles_search")
        elif title_ids:
            fetch("/titles/" + urllib.parse.quote(random.choice(title_ids)), kind="title_single")
        k += 1
        time.sleep(max(0.0, min(a.interval - (time.time() - t0), END - time.time())))


def summarize(values):
    out = {}
    for kind, e in values.items():
        ms = sorted(e["ms"])
        out[kind] = {"n": e["n"], "errors": e["errors"], "mb": round(e["bytes"] / 1e6, 1),
                     "p50_ms": round(ms[len(ms) // 2], 1) if ms else None,
                     "p95_ms": round(ms[int(len(ms) * 0.95)], 1) if ms else None,
                     "max_ms": round(ms[-1], 1) if ms else None}
    return out


def writer():
    reported = set()
    with open(a.report + ".jsonl", "a") as f:
        while True:
            done = time.time() >= END
            current_bucket = int(time.time() // BUCKET * BUCKET)
            with lock:
                ready = [b for b in sorted(buckets) if (b < current_bucket or done) and b not in reported]
                rows = [(b, summarize(buckets[b])) for b in ready]
            for b, z in rows:
                f.write(json.dumps({"from": time.strftime("%H:%M", time.localtime(b)), "pause": in_pause(b), "kinds": z}) + "\n")
                f.flush()
                reported.add(b)
            if done:
                return
            time.sleep(10)


begin = time.time()
threads = [threading.Thread(target=catalog, daemon=True)]
if a.range:
    threads.append(threading.Thread(target=range_stream, daemon=True))
if a.hls:
    threads.append(threading.Thread(target=hls_client, daemon=True))
for t in threads:
    t.start()
s = threading.Thread(target=writer)
s.start()
for t in threads:
    t.join(timeout=max(0.0, END - time.time()) + 90)
s.join(timeout=120)
with lock:
    summary = {"begin": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(begin)),
               "end": time.strftime("%Y-%m-%d %H:%M:%S"), "url": URL, "range": a.range, "hls": a.hls, "mbit": a.mbit,
               "pause": a.pause, "kinds": summarize(total), "errors": error_list}
with open(a.report + ".json", "w") as f:
    json.dump(summary, f, indent=1)
print(json.dumps({k: v for k, v in summary.items() if k != "errors"}, indent=1))
raise SystemExit(1 if any(e["errors"] for e in total.values()) else 0)
