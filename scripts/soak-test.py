"""Soak test of the server (server session 29, docs/server.md "Memory", docs/operations.md "Monitoring").

Starts the server with its own data directory on the load test catalog (10,000 titles as thin files like
`LoadTestTests`) and the media folders, then for `--minutes` at the same time:
  - two range streams (each `--mbit`, like a player, 16 MiB requests, from the start again at the end),
  - `--hls` HLS clients (default two, each `--mbit`): master and media playlists, then video and audio
    segments in order, from the start again at the end (Blu-ray segments 15 to 25 MB, task 26 item 2),
  - subtitle requests (timeline `format=images` or WebVTT, up to two PNGs per timeline, waiting out `503`),
  - catalog queries (`GET /titles?limit=100`, pages and search) every 2 s,
and `GET /metrics` every `--tick` seconds. After `--new-file` minutes a new file goes into a separate source that
is empty at first (APFS clone of the largest media file plus 1 MiB, so new and not a duplicate); the observer
ingests it throttled after its idle time, then one `GET /sources/{id}/findings` per source and a scan of the
new source with `checksums` (SHA-256 through the read throttle, canceled at the end of the load). Then `--idle`
minutes without requests (the server empties its caches after 5 min), then the report `<report>.md` and `<report>.json`.

Standard library only. Always call it with a time limit, e.g. for 30 + 6 minutes:

    scripts/time-limit 2700 python3 -I scripts/soak-test.py --server .build/release/cinevia-server \\
        --media ~/Testdaten/filme --media check/test-media --report reports/soak-local

Exit 0 if all requests succeeded and the caches are empty after the idle time (except `hls_index`, which stays); 1 otherwise
(reason in the report). The limit of 256 MB RSS applies to Linux (musl); on macOS RSS shows the allocator's cache,
there `cinevia_memory_heap_bytes` counts.
"""
import argparse
import json
import os
import platform
import random
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

p = argparse.ArgumentParser(description="Soak test of the server")
p.add_argument("--server", required=True, help="program cinevia-server")
p.add_argument("--media", action="append", default=[], help="folder with real media (repeatable)")
p.add_argument("--minutes", type=float, default=30)
p.add_argument("--idle", type=float, default=6, help="minutes without requests at the end")
p.add_argument("--tick", type=float, default=30, help="seconds between two metrics requests")
p.add_argument("--mbit", type=float, default=40, help="data rate per range stream")
p.add_argument("--hls", type=int, default=2, help="concurrent HLS clients (0: none)")
p.add_argument("--films", type=int, default=9000, help="synthetic films (plus 50 series with 20 episodes each)")
p.add_argument("--limit-mb", type=float, default=256, help="upper limit of RSS (Linux)")
p.add_argument("--port", type=int, default=0)
p.add_argument("--report", required=True, help="path without extension")
p.add_argument("--new-file", type=float, default=3, help="minute of the load for the new file (0: none)")
p.add_argument("--keep", action="store_true", help="do not delete the work folder")
a = p.parse_args()

work = tempfile.mkdtemp(prefix="cinevia-soak-")
data, synth = os.path.join(work, "data"), os.path.join(work, "catalog")
new = os.path.join(work, "new")
os.makedirs(data)
os.makedirs(new)
port = a.port
if not port:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
base = "https://127.0.0.1:%d/api/v2" % port
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
words = ["Shadow", "Night", "City", "Journey", "Sea", "Light", "Winter", "Fire", "Mirror", "Garden",
         "Time", "Dream", "Wolf", "Star", "Bridge", "Island"]


def log(*t):
    print(time.strftime("%H:%M:%S"), *t, flush=True)


def create_catalog():
    """Like LoadTestTests.source: films in folders of 500, series with episodes, each file with its own size."""
    for i in range(a.films):
        o = os.path.join(synth, "films", str(i // 500))
        if i % 500 == 0:
            os.makedirs(o, exist_ok=True)
        n = "%s %s %d (%d).mkv" % (words[i % 16], words[(i // 7) % 16], i, 1950 + i % 75)
        with open(os.path.join(o, n), "wb") as f:
            f.truncate(1000 + i)
    for s in range(50):
        o = os.path.join(synth, "series", "Series %d" % s)
        os.makedirs(o, exist_ok=True)
        for f in range(20):
            n = "Series %d - S%02dE%02d - Episode %d.mkv" % (s, f // 10 + 1, f % 10 + 1, f + 1)
            with open(os.path.join(o, n), "wb") as d:
                d.truncate(100000 + s * 100 + f)


token = None


def fetch(path, header=None, raw=False, timeout=60):
    r = urllib.request.Request(base + path, headers=dict({"Authorization": "Bearer " + token}, **(header or {})))
    x = urllib.request.urlopen(r, context=ctx, timeout=timeout)
    if raw:
        return x   # the caller reads and closes
    with x:
        return x.status, dict(x.headers), x.read()


def fetch_json(path):
    return json.loads(fetch(path)[2])


def send(method, path, data=None):
    r = urllib.request.Request(base + path, method=method, data=None if data is None else json.dumps(data).encode(),
                               headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    with urllib.request.urlopen(r, context=ctx, timeout=60) as x:
        b = x.read()
        return x.status, json.loads(b) if b else None


load_end = 0.0
stop = threading.Event()
lock = threading.Lock()
counters = {"stream_bytes": 0, "stream_requests": 0, "hls_segments": 0, "hls_bytes": 0, "subtitles": 0, "pngs": 0, "being_read": 0, "catalog": 0, "errors": 0}
errors = []


def count(k, n=1):
    with lock:
        counters[k] += n


def failure(what, e):
    with lock:
        counters["errors"] += 1
        if len(errors) < 50:
            errors.append("%s %s: %s" % (time.strftime("%H:%M:%S"), what, e))


def stream(file, size, start):
    """Range requests of 16 MiB, read in 256 KiB pieces at the data rate of a player."""
    rate = a.mbit * 1e6 / 8
    offset = start % max(1, size)
    while not stop.is_set() and time.time() < load_end:
        until = min(size, offset + (16 << 20)) - 1
        try:
            t0, n = time.time(), 0
            x = fetch("/files/%s/stream" % file, {"Range": "bytes=%d-%d" % (offset, until)}, raw=True)
            with x:
                while not stop.is_set():
                    b = x.read(256 << 10)
                    if not b:
                        break
                    n += len(b)
                    wait_s = t0 + n / rate - time.time()
                    if wait_s > 0:
                        time.sleep(wait_s)
            count("stream_bytes", n)
            count("stream_requests")
            offset = until + 1 if until + 1 < size else 0
        except Exception as e:
            failure("stream %s" % file, e)
            time.sleep(2)


def read_at_rate(x, rate):
    """Read the response in 256 KiB pieces, not faster than `rate` bytes/s (like a player)."""
    t0, n = time.time(), 0
    while not stop.is_set():
        b = x.read(256 << 10)
        if not b:
            break
        n += len(b)
        wait_s = t0 + n / rate - time.time()
        if wait_s > 0:
            time.sleep(wait_s)
    return n


def hls_playlist(file, name):
    st, header, b = fetch("/files/%s/hls/%s" % (file, name), timeout=300)
    return [z for z in b.decode().splitlines() if z and not z.startswith("#")]


def hls(file):
    """One HLS client: video and the first audio track segment by segment, from the start again at the end."""
    rate = a.mbit * 1e6 / 8
    while not stop.is_set() and time.time() < load_end:
        try:
            master = fetch("/files/%s/hls/master.m3u8" % file, timeout=300)[2].decode()
            audio_uris = [z.split('URI="')[1].split('"')[0] for z in master.splitlines() if z.startswith("#EXT-X-MEDIA:TYPE=AUDIO")]
            video = hls_playlist(file, "v.m3u8")
            audio = hls_playlist(file, audio_uris[0]) if audio_uris else []
            for n, v in enumerate(video):
                if stop.is_set() or time.time() >= load_end:
                    break
                for name in [v] + ([audio[n]] if n < len(audio) else []):
                    with fetch("/files/%s/hls/%s" % (file, name), raw=True, timeout=300) as x:
                        count("hls_bytes", read_at_rate(x, rate))
                    count("hls_segments")
        except Exception as e:
            failure("hls %s" % file, e)
            time.sleep(2)


def subtitles(tracks):
    i = 0
    while not stop.is_set() and time.time() < load_end and tracks:
        file, track, formats = tracks[i % len(tracks)]
        i += 1
        try:
            if "images" in formats:
                for _ in range(60):   # 503 while the track is being read: wait out Retry-After
                    try:
                        st, header, b = fetch("/files/%s/subtitles/%d?format=images" % (file, track), timeout=120)
                        break
                    except urllib.error.HTTPError as f:
                        if f.code != 503:
                            raise
                        count("being_read")
                        time.sleep(min(30, int(f.headers.get("Retry-After", "5"))))
                else:
                    raise RuntimeError("timeline not ready after 60 attempts")
                e = json.loads(b)["items"]
                count("subtitles")
                for x in random.sample(e, min(2, len(e))):
                    fetch("/files/%s/subtitles/%d/images/%d" % (file, track, x["number"]))
                    count("pngs")
            elif "webvtt" in formats:
                fetch("/files/%s/subtitles/%d?format=webvtt" % (file, track), timeout=120)
                count("subtitles")
        except Exception as e:
            failure("subtitles %s/%d" % (file, track), e)
        stop.wait(5)


def catalog():
    cursor = ""
    while not stop.is_set() and time.time() < load_end:
        try:
            if random.random() < 0.2:
                fetch("/titles?limit=50&search=" + urllib.parse.quote(random.choice(words)))
            else:   # page by page through the catalog, from the start again at the end
                j = json.loads(fetch("/titles?limit=100" + cursor)[2])
                cursor = "&after=" + urllib.parse.quote(j["next"]) if j.get("next") else ""
            count("catalog")
        except urllib.error.HTTPError as f:
            if f.code != 429:
                failure("catalog", f)
        except Exception as e:
            failure("catalog", e)
        stop.wait(2)


def metrics():
    t = fetch("/metrics")[2].decode()
    w = {}
    for z in t.splitlines():
        if z.startswith("#") or " " not in z:
            continue
        k, v = z.rsplit(" ", 1)
        if k.startswith(("cinevia_memory_", "cinevia_ingest_", "cinevia_background_")) or k in ("cinevia_streams_running", "cinevia_catalog_title", "cinevia_sent_bytes_total"):
            try:
                w[k] = float(v)
            except ValueError:
                pass
    return w


series = []


def measure(phase, start):
    try:
        w = metrics()
    except Exception as e:
        failure("metrics", e)
        return
    with lock:
        z = dict(counters)
    series.append({"second": round(time.time() - start), "phase": phase, "values": w, "counters": z})
    mb = lambda k: w.get(k, 0) / 1e6
    log("%-9s RSS %.0f MB, anonymous %.0f, heap %.0f, subtitle tracks %.1f MB (%d), HLS segments %.1f MB (%d), streams %d, errors %d" % (
        phase, mb("cinevia_memory_rss_bytes"), mb("cinevia_memory_anonymous_bytes"), mb("cinevia_memory_heap_bytes"),
        mb('cinevia_memory_cache_bytes{memory="subtitle_tracks"}'),
        w.get('cinevia_memory_cache_items{memory="subtitle_tracks"}', 0),
        mb('cinevia_memory_cache_bytes{memory="hls_segments"}'),
        w.get('cinevia_memory_cache_items{memory="hls_segments"}', 0),
        w.get("cinevia_streams_running", 0), z["errors"]))


new_info = {}


def largest_media_file():
    """Largest video file in the media folders (on Linux at most 2 GB, copied there instead of cloned)."""
    best = None
    for m in a.media:
        for root, _, names in os.walk(os.path.expanduser(m)):
            for n in names:
                if os.path.splitext(n)[1].lower() not in (".mkv", ".mp4", ".m2ts", ".img", ".iso"):
                    continue
                g = os.path.getsize(os.path.join(root, n))
                if platform.system() != "Darwin" and g > 2e9:
                    continue
                if not best or g > best[1]:
                    best = (os.path.join(root, n), g)
    return best


def new_file_flow(source_new, source_ids):
    """New file into the empty source, wait until the observer has ingested it, findings, checksum scan."""
    if stop.wait(a.new_file * 60):
        return
    try:
        b = largest_media_file()
        if not b:
            raise RuntimeError("no media file to copy")
        target = os.path.join(new, "New in the Soak (2026)" + os.path.splitext(b[0])[1])
        if platform.system() == "Darwin":
            subprocess.run(["cp", "-c", b[0], target], check=True)   # APFS clone: no space, no read time
        else:
            shutil.copyfile(b[0], target)
        with open(target, "ab") as f:
            f.write(os.urandom(1 << 20))   # different size and different last MiB: new header checksum, no duplicate
        t0 = time.time()
        new_info.update(source=os.path.basename(b[0]), size=os.path.getsize(target), placed=time.strftime("%H:%M:%S"))
        log("new file %s (%.1f GB, clone of %s)" % (os.path.basename(target), new_info["size"] / 1e9, new_info["source"]))
        while not stop.is_set():
            j = fetch_json("/sources/%s/content?limit=10" % source_new)
            ids = [d for e in j["items"] for d in (e.get("file_ids") or [])]
            if ids:
                new_info.update(file=ids[0], ingested_s=round(time.time() - t0))
                log("new file in the catalog after %d s: %s" % (new_info["ingested_s"], ids[0]))
                break
            if time.time() - t0 > 300:
                raise RuntimeError("new file not in the catalog after 5 min")
            stop.wait(5)
        findings = []
        for q in source_ids:
            t1 = time.time()
            j = fetch_json("/sources/%s/findings" % q)
            findings.append("%s: %d findings (%d disc_image_missing, %d sidecar_orphaned) in %d ms" % (
                q, len(j["findings"]), j["disc_image_missing"], j["sidecar_orphaned"], (time.time() - t1) * 1000))
        new_info["findings"] = findings
        log("Findings: " + "; ".join(findings))
        st, job = send("POST", "/sources/%s/scan" % source_new, {"checksums": True})
        new_info.update(scan=job["id"], scan_start=time.time())
        log("Scan with checksums: %s (%d)" % (job["id"], st))
    except Exception as e:
        failure("new file", e)


def scan_end():
    """At the end of the load: record the state of the checksum scan, cancel a running scan."""
    if "scan" not in new_info:
        return
    try:
        j = fetch_json("/jobs/%s" % new_info["scan"])
        new_info.update(scan_status=j["status"], scan_progress=j.get("progress"), scan_message=j.get("message"),
                        scan_seconds=round(time.time() - new_info["scan_start"]))
        if j["status"] in ("waiting", "running"):
            send("DELETE", "/jobs/%s" % new_info["scan"])
            new_info["scan_canceled"] = True
        log("Scan %s: %s, %s" % (new_info["scan"], j["status"], j.get("message")))
    except Exception as e:
        failure("scan end", e)


server = None
result = 1
try:
    log("work folder", work)
    create_catalog()
    with open(os.path.join(data, "configuration.json"), "w") as f:
        json.dump({"lookup": False, "sidecars": False, "bonjour": False, "requestsPerSecond": 0}, f)
    out = subprocess.run([a.server, "token", "create", "--data", data, "--name", "soak", "--permissions", "read,play,measure,manage,maintain"],
                         capture_output=True, text=True, check=True).stdout.split()
    token = out[-1]
    sources = sum((["--source", os.path.abspath(os.path.expanduser(m))] for m in a.media), ["--source", synth])
    if a.new_file > 0:
        sources += ["--source", new]
    server_log = open(os.path.join(work, "server.log"), "w")
    server = subprocess.Popen([a.server, "start", "--data", data, "--port", str(port), "--without-bonjour"] + sources,
                              stdout=server_log, stderr=subprocess.STDOUT)
    start = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("server ended (log %s)" % os.path.join(work, "server.log"))
        try:
            g = json.loads(urllib.request.urlopen(base + "/health", context=ctx, timeout=5).read())
            if g.get("catalog_ready"):
                break
        except Exception:
            pass
        if time.time() - start > 900:
            raise RuntimeError("catalog not ready after 15 min")
        time.sleep(2)
    ingest = time.time() - start
    log("catalog ready after %.0f s" % ingest)

    # Media: files of the real sources, largest first; subtitle tracks with format
    files = []
    all_sources = fetch_json("/sources")["items"]
    source_new = next((q["id"] for q in all_sources if os.path.realpath(q.get("root") or "") == os.path.realpath(new)), None)
    for q in all_sources:
        if os.path.realpath(q.get("root") or "") in (os.path.realpath(synth), os.path.realpath(new)):
            continue
        for kind in ("video", "disc_image"):
            cursor = ""
            while True:
                j = fetch_json("/sources/%s/content?media_kind=%s&limit=500%s" % (q["id"], kind, cursor))
                for e in j["items"]:
                    for d in e.get("file_ids") or []:
                        files.append((d, e.get("size", 0)))
                if not j.get("next"):
                    break
                cursor = "&after=" + urllib.parse.quote(j["next"])
    files.sort(key=lambda x: -x[1])
    tracks = []
    for d, _ in files:
        try:
            for s in fetch_json("/files/%s/subtitles" % d).get("items", []):
                tracks.append((d, s["track"], s.get("offered", [])))
        except urllib.error.HTTPError:
            pass
    if len(files) < 2:
        raise RuntimeError("too few media files for two streams: %d" % len(files))
    log("%d media files, %d subtitle tracks (%d with images)" % (len(files), len(tracks), sum("images" in s[2] for s in tracks)))
    # HLS: the largest files the server can repackage (master playlist 200)
    hls_files = []
    for d, _ in files:
        if len(hls_files) >= a.hls:
            break
        try:
            if fetch("/files/%s/hls/master.m3u8" % d, timeout=300)[0] == 200:
                hls_files.append(d)
        except urllib.error.HTTPError:
            pass
    if len(hls_files) < a.hls:
        raise RuntimeError("only %d of %d files for HLS" % (len(hls_files), a.hls))
    log("HLS: %s" % ", ".join(hls_files))

    measure("start", start)
    load_end = time.time() + a.minutes * 60
    threads = [threading.Thread(target=stream, args=(files[0][0], files[0][1], 1 << 30), daemon=True),
              threading.Thread(target=stream, args=(files[1][0], files[1][1], 0), daemon=True),
              threading.Thread(target=subtitles, args=(tracks,), daemon=True),
              threading.Thread(target=catalog, daemon=True)] + [
              threading.Thread(target=hls, args=(d,), daemon=True) for d in hls_files]
    if a.new_file > 0 and source_new:
        threads.append(threading.Thread(target=new_file_flow, args=(source_new, [q["id"] for q in all_sources]), daemon=True))
    for f in threads:
        f.start()
    while time.time() < load_end:
        time.sleep(min(a.tick, max(0.1, load_end - time.time())))
        measure("load", start)
    scan_end()
    stop.set()
    for f in threads:
        f.join(timeout=90)
    idle_end = time.time() + a.idle * 60
    while time.time() < idle_end:
        time.sleep(min(a.tick, max(0.1, idle_end - time.time())))
        measure("idle", start)

    # Evaluation
    def w(i, k):
        return series[i]["values"].get(k, 0)
    names = sorted({k.split('"')[1] for r in series for k in r["values"] if k.startswith("cinevia_memory_cache_bytes{")})
    last_values = series[-1]["values"]
    # hls_index stays over the idle time since server session 45 (a few KB per file, saves the rebuild at startup)
    rest = {n: last_values.get('cinevia_memory_cache_items{memory="%s"}' % n, 0) for n in names if n != "hls_index"}
    linux = platform.system() == "Linux"
    rss_max = max(r["values"].get("cinevia_memory_rss_bytes", 0) for r in series)
    reasons = []
    if counters["errors"]:
        reasons.append("%d requests failed" % counters["errors"])
    if a.idle >= 6 and any(rest.values()):
        reasons.append("not empty after the idle time: " + ", ".join(n for n, v in rest.items() if v))
    if linux and rss_max > a.limit_mb * 1e6:
        reasons.append("RSS %.0f MB above %.0f MB" % (rss_max / 1e6, a.limit_mb))
    # Read throttle: background reading during the load (checksum scan next to the streams)
    bg = lambda r, kind: r["values"].get('cinevia_background_read_bytes_total{kind="%s"}' % kind, 0)
    waited = lambda r: r["values"].get("cinevia_background_waited_seconds_total", 0)
    load = [r for r in series if r["phase"] == "load"]
    throttle = {}
    if "scan_start" in new_info and load:
        since = new_info["scan_start"] - start
        in_scan = [r for r in load if r["second"] >= since]
        if len(in_scan) >= 2:
            s0, s1 = in_scan[0], in_scan[-1]
            duration = max(1, s1["second"] - s0["second"])
            throttle = {"seconds": duration, "checksum_mib_s": (bg(s1, "checksum") - bg(s0, "checksum")) / duration / 2**20,
                        "waited_s": waited(s1) - waited(s0)}
    if a.new_file > 0:
        if "ingested_s" not in new_info:
            reasons.append("new file not ingested")
        if "scan" in new_info and waited(series[-1]) == 0:
            reasons.append("read throttle not visible (waited 0 s)")
        if throttle and throttle["checksum_mib_s"] > 8 * 1.1:
            reasons.append("checksums next to the stream at %.1f MiB/s (limit 8)" % throttle["checksum_mib_s"])
    try:
        throttled = [z.strip() for z in open(os.path.join(work, "server.log"), errors="replace")
                     if "Ingest throttled" in z or "hecksum" in z or "backup waits" in z]
    except OSError:
        throttled = []
    result = 0 if not reasons else 1

    mb = lambda v: "%.1f" % (v / 1e6)
    z = [
        "# Soak test (%s)" % time.strftime("%Y-%m-%d %H:%M"),
        "",
        "| | |", "|---|---|",
        "| Server | `%s` (%s %s) |" % (a.server, platform.system(), platform.machine()),
        "| Catalog | %d titles (%d synthetic), ingest %.0f s |" % (last_values.get("cinevia_catalog_title", 0), a.films + 1000, ingest),
        "| Load | %.0f min: two range streams and %d HLS clients at %.0f Mbit/s each, subtitles every 5 s, catalog every 2 s; then %.0f min idle |" % (
            a.minutes, a.hls, a.mbit, a.idle),
        "| HLS | %s: %d segments, %.0f MB |" % (", ".join("`%s`" % d for d in hls_files) or "-", counters["hls_segments"], counters["hls_bytes"] / 1e6),
        "| Media | %d files, %d subtitle tracks; streams `%s`, `%s` |" % (len(files), len(tracks), files[0][0], files[1][0]),
        "| Requests | %d range (%.0f MB), %d timelines, %d PNG, %dx 503 waited out, %d catalog, **%d errors** |" % (
            counters["stream_requests"], counters["stream_bytes"] / 1e6, counters["subtitles"], counters["pngs"], counters["being_read"],
            counters["catalog"], counters["errors"]),
        "| New file | %s |" % (("`%s` (%.1f GB, clone) at %s, in the catalog after %s s (`%s`)" % (
            new_info.get("source"), new_info.get("size", 0) / 1e9, new_info.get("placed"), new_info.get("ingested_s", "-"),
            new_info.get("file", "-"))) if new_info else "-"),
        "| Findings | %s |" % ("; ".join(new_info.get("findings", [])) or "-"),
        "| Checksum scan | %s |" % (("`%s` %s s under load, %s (%s)%s" % (new_info["scan"], new_info.get("scan_seconds"), new_info.get("scan_status"),
            new_info.get("scan_message"), ", canceled" if new_info.get("scan_canceled") else "")) if "scan" in new_info else "-"),
        "| Read throttle | %s |" % (("checksum next to the load %.2f MiB/s over %d s, waited %.0f s; total: tech %s MB, header checksum %s MB, checksum %s MB, waited %.0f s" % (
            throttle["checksum_mib_s"], throttle["seconds"], throttle["waited_s"], mb(bg(series[-1], "tech")), mb(bg(series[-1], "header_checksum")),
            mb(bg(series[-1], "checksum")), waited(series[-1]))) if throttle else "-"),
        "| Result | **%s** |" % ("passed" if not reasons else "failed: " + "; ".join(reasons)),
        "",
        "## Course (MB)",
        "",
        "| s | Phase | RSS | anonymous | LazyFree | Heap | SQLite | " + " | ".join(names) + " | Streams | Background | waited s | Ingest |",
        "|---|---|---|---|---|---|---|" + "---|" * len(names) + "---|---|---|---|",
    ]
    for i, r in enumerate(series):
        z.append("| %d | %s | %s | %s | %s | %s | %s | %s | %d | %s | %.0f | %d |" % (
            r["second"], r["phase"], mb(w(i, "cinevia_memory_rss_bytes")), mb(w(i, "cinevia_memory_anonymous_bytes")),
            mb(w(i, "cinevia_memory_lazyfree_bytes")), mb(w(i, "cinevia_memory_heap_bytes")), mb(w(i, "cinevia_memory_sqlite_bytes")),
            " | ".join(mb(w(i, 'cinevia_memory_cache_bytes{memory="%s"}' % n)) for n in names),
            w(i, "cinevia_streams_running"), mb(sum(bg(r, x) for x in ("tech", "header_checksum", "checksum"))), waited(r),
            w(i, "cinevia_ingest_runs_total")))
    z += ["", "## Summary", "",
          "- RSS at most %s MB, at the end %s MB; peak according to the server %s MB (Linux VmHWM)." % (
              mb(rss_max), mb(last_values.get("cinevia_memory_rss_bytes", 0)), mb(last_values.get("cinevia_memory_rss_peak_bytes", 0))),
          "- Heap (macOS, live bytes) at most %s MB (at the measuring points), at the end %s MB." % (
              mb(max(r["values"].get("cinevia_memory_heap_bytes", 0) for r in series)), mb(last_values.get("cinevia_memory_heap_bytes", 0))),
          "- Caches at the end: " + ", ".join("%s %d" % (n, v) for n, v in rest.items()) + " items.",
          "- Subtitle store on disk: %s MB." % mb(last_values.get('cinevia_memory_store_bytes{store="subtitles"}', 0))]
    if throttled:
        z += ["", "## Log (read throttle, checksums, backup)", ""] + ["- `%s`" % g[:200] for g in throttled[:20]]
    if errors:
        z += ["", "## Errors (first %d)" % len(errors), ""] + ["- " + f for f in errors]
    os.makedirs(os.path.dirname(os.path.abspath(a.report)), exist_ok=True)
    with open(a.report + ".md", "w") as f:
        f.write("\n".join(z))
        f.write("\n")
    with open(a.report + ".json", "w") as f:
        json.dump({"counters": counters, "errors": errors, "series": series, "reasons": reasons, "ingest_s": ingest,
                   "new_file": {k: v for k, v in new_info.items() if k != "scan_start"}, "read_throttle": throttle, "log": throttled}, f, indent=1)
    log("report %s.md: %s" % (a.report, "passed" if not reasons else "; ".join(reasons)))
except Exception as e:
    log("aborted:", e)
    result = 1
finally:
    stop.set()
    if server and server.poll() is None:
        server.terminate()
        try:
            server.wait(20)
        except subprocess.TimeoutExpired:
            server.kill()
    if a.keep:
        log("work folder stays:", work)
    else:
        shutil.rmtree(work, ignore_errors=True)
sys.exit(result)
