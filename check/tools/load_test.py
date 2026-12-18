"""Streaming load test (server session 23, docs/server.md, section on operation under load): three simultaneous downloads
plus catalog queries against a running server (a self-signed certificate is accepted).

python3 -I check/tools/load_test.py https://127.0.0.1:8443/api/v2 TOKEN_FILE PID SECONDS STREAM1 STREAM2 HLS_FILE

PID: process of the server (RSS via `ps`, so only on the same machine). "-" leaves out a download.

STREAMn: dat id for /files/{id}/stream (range from 1 GiB, 64 MiB per request, as fast as possible).
HLS_FILE: dat id; master.m3u8, first media playlist, then the segments in order.
Measured: bytes per stream and second, response time of GET /titles (every 0.5 s), GET /server load, RSS (ps).
Output JSON on stdout.
"""
import json
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

url, token_file, pid, duration = sys.argv[1], sys.argv[2], int(sys.argv[3]), float(sys.argv[4])
s1, s2, hls = sys.argv[5], sys.argv[6], sys.argv[7]
token = open(token_file).read().strip()
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
end = time.time() + duration
stop = threading.Event()
result = {"streams": {}, "titles_ms": [], "server": [], "rss_kb": [], "errors": []}
lock = threading.Lock()


def fetch(path, headers=None, read=True):
    r = urllib.request.Request(url + path, headers=dict({"Authorization": "Bearer " + token}, **(headers or {})))
    with urllib.request.urlopen(r, context=ctx, timeout=60) as a:
        if not read:
            n = 0
            while True:
                b = a.read(1 << 20)
                if not b:
                    return a.status, n
                n += len(b)
        return a.status, a.read()


def stream(name, file_id):
    n, start, offset = 0, time.time(), 1 << 30
    samples = []
    while not stop.is_set() and time.time() < end:
        try:
            t0 = time.time()
            try:
                st, m = fetch("/files/%s/stream" % file_id, {"Range": "bytes=%d-%d" % (offset, offset + (64 << 20) - 1)}, read=False)
            except urllib.error.HTTPError as f:
                if f.code == 416:   # at the end of the file: start over
                    offset = 0
                    continue
                raise
            n += m
            offset += m
            samples.append((round(time.time() - start, 2), round(m / max(1e-6, time.time() - t0) / 1e6, 1)))
        except Exception as e:  # noqa: BLE001
            with lock:
                result["errors"].append("%s: %s" % (name, e))
            time.sleep(0.5)
    d = time.time() - start
    with lock:
        result["streams"][name] = {"bytes": n, "seconds": round(d, 1), "mb_s": round(n / d / 1e6, 1), "samples": samples[:: max(1, len(samples) // 20)]}


def hls_download(name, file_id):
    n, start, segments = 0, time.time(), 0
    try:
        _, master = fetch("/files/%s/hls/master.m3u8" % file_id)
        lines = [z for z in master.decode().splitlines() if z and not z.startswith("#")]
        media = lines[0]
        base = "/files/%s/hls/" % file_id
        _, pl = fetch(base + media)
        parts = [z for z in pl.decode().splitlines() if z and not z.startswith("#")]
        init = [z.split('URI="')[1].split('"')[0] for z in pl.decode().splitlines() if z.startswith("#EXT-X-MAP")]
        for t in init + parts:
            if stop.is_set() or time.time() > end:
                break
            _, m = fetch(base + t.split("?")[0] + ("?" + t.split("?")[1] if "?" in t else ""), read=False)
            n += m
            segments += 1
    except Exception as e:  # noqa: BLE001
        with lock:
            result["errors"].append("%s: %s" % (name, e))
    d = time.time() - start
    with lock:
        result["streams"][name] = {"bytes": n, "seconds": round(d, 1), "mb_s": round(n / d / 1e6, 1), "segments": segments}


def catalog():
    while not stop.is_set() and time.time() < end:
        t0 = time.time()
        try:
            st, b = fetch("/titles?limit=100")
            result["titles_ms"].append(round((time.time() - t0) * 1000, 1))
            _, s = fetch("/server")
            result["server"].append(json.loads(s).get("load"))
        except Exception as e:  # noqa: BLE001
            result["errors"].append("catalog: %s" % e)
        time.sleep(max(0, 0.5 - (time.time() - t0)))


def memory():
    while not stop.is_set() and time.time() < end:
        r = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        if r:
            result["rss_kb"].append(int(r))
        time.sleep(1)


threads = [threading.Thread(target=memory), threading.Thread(target=catalog)]
if s1 != "-":
    threads.append(threading.Thread(target=stream, args=("blu-ray-mkv", s1)))
if s2 != "-":
    threads.append(threading.Thread(target=stream, args=("dvd-converted", s2)))
if hls != "-":
    threads.append(threading.Thread(target=hls_download, args=("hls", hls)))
for f in threads:
    f.start()
for f in threads:
    f.join()
t = sorted(result["titles_ms"])
result["titles_ms_summary"] = {"n": len(t), "median": t[len(t) // 2] if t else None, "p95": t[int(len(t) * 0.95)] if t else None, "max": t[-1] if t else None}
result["rss_mb"] = {"min": min(result["rss_kb"]) // 1024, "max": max(result["rss_kb"]) // 1024, "end": result["rss_kb"][-1] // 1024} if result["rss_kb"] else None
result["stream_running_share"] = round(sum(1 for x in result["server"] if x and x.get("stream_running")) / max(1, len(result["server"])), 2)
result["server_last"] = result["server"][-1] if result["server"] else None
del result["titles_ms"], result["server"], result["rss_kb"]
print(json.dumps(result, indent=1))
