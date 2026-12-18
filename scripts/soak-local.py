"""Local soak (server session 49, task 43 item 3): groundwork for the owner decision "soak on the Pi".

Starts the server (release build) with its own data directory on the sources `--media` and an empty throwaway
source, without TLS on 127.0.0.1, and runs for `--minutes` what a household does:

  - two HLS clients taking turns, each with its own token (like two devices): start (master, playlists, video and audio segments at `--mbit`), watch `--hls-duration`
    seconds, stop, `--hls-pause` seconds pause (longer than the 20 s after which a stream counts as ended),
    then the next title; the two clients offset so that warmups also hit a running stream;
  - every `--ingest-interval` minutes an ingest by the observer: create a file in the throwaway source, wait
    until it is in the catalog, remove it again, wait until it is gone (the observer ingests after 60 s of quiet);
  - a backup with check (S75): from `--backup-minute` a shared playback pause (both clients finish their
    title; the backup waits while a stream is running), then `backup_daily` via `PATCH /settings` to the
    next full minute, wait for `last_backup` and `backup_checked` (result `ok`), pause over;
  - artificial foreign load in the windows `--load` ("from-to" in minutes, several separated by commas): `--load-cpu`
    computing processes and a writer that writes a file in the work folder again and again and forces it to disk
    with fsync (CPU and I/O as in BackgroundWorkTests, which only computes);
  - the last `--quiet` minutes nothing but the measurement.

Every `--tick` seconds `GET /metrics` and, from the operating system, RSS, threads and open files of the server into
`<report>.csv`; at the end `<report>.md` with the course (RSS at the start after settling, end, peak; threads; open
files; errors in the log; hangs). A hang is a request that took longer than `--hang` seconds, or a
tick in which `/metrics` did not answer.

Standard library only, nothing on the Pi (there only with the owner). Called via scripts/soak-local.sh, always with a time limit:

    scripts/time-limit 2100 scripts/soak-local.sh --media ~/Testdaten/filme --media check/test-media \\
        --report reports/local-soak-30min

Exit 0 if no requests failed, no hang occurred, the backup is checked `ok`, every ingest arrived
and RSS grew by at most `--growth-mb` after settling; 1 otherwise (reason in the report). On macOS RSS also shows
the allocator's cache; there `cinevia_memory_heap_bytes` is in the report too.
"""
import argparse
import csv
import datetime
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

p = argparse.ArgumentParser(description="Local soak")
p.add_argument("--server", required=True, help="program cinevia-server (release build)")
p.add_argument("--media", action="append", default=[], help="folder with real media (repeatable), only read")
p.add_argument("--minutes", type=float, default=30)
p.add_argument("--tick", type=float, default=30, help="seconds between two measurements")
p.add_argument("--mbit", type=float, default=20, help="data rate per HLS client")
p.add_argument("--hls-duration", type=float, default=120, help="seconds per title")
p.add_argument("--hls-pause", type=float, default=30, help="seconds of pause between two titles")
p.add_argument("--ingest-interval", type=float, default=5, help="minutes between two ingest rounds (0: none)")
p.add_argument("--backup-minute", type=float, default=12, help="from this minute playback pause and backup (negative: none)")
p.add_argument("--load", default="7-10,19-22", help="windows with foreign load in minutes, e.g. 7-10,19-22 (empty: none)")
p.add_argument("--load-cpu", type=int, default=2, help="computing processes per load window")
p.add_argument("--quiet", type=float, default=3, help="minutes at the end without requests")
p.add_argument("--settle", type=float, default=5, help="minute from which growth counts")
p.add_argument("--growth-mb", type=float, default=20)
p.add_argument("--hang", type=float, default=30, help="seconds from which a request counts as a hang")
p.add_argument("--report", required=True, help="path without extension")
p.add_argument("--keep", action="store_true", help="do not delete the work folder")
a = p.parse_args()

work = tempfile.mkdtemp(prefix="cinevia-soak-local-")
data, throwaway = os.path.join(work, "data"), os.path.join(work, "throwaway")
os.makedirs(data)
os.makedirs(throwaway)
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
base = "http://127.0.0.1:%d/api/v2" % port
token = None
stop = threading.Event()
lock = threading.Lock()
errors, hangs, events = [], [], []
counters = {"hls_segments": 0, "hls_bytes": 0, "hls_starts": 0, "ingest_rounds": 0}
longest = {"name": "", "seconds": 0.0}
start = 0.0


def now():
    return time.strftime("%H:%M:%S")


def minute():
    return (time.time() - start) / 60 if start else 0.0


def log(*t):
    print(now(), "%5.1f" % minute(), *t, flush=True)


def note(text):
    with lock:
        events.append((now(), round(minute(), 1), text))
    log(text)


def failure(what, e):
    with lock:
        errors.append((now(), round(minute(), 1), what, str(e)[:300]))
    log("ERROR", what, e)


def request(path, method="GET", data=None, timeout=120, raw=False, as_token=None):
    r = urllib.request.Request(base + path, method=method, data=None if data is None else json.dumps(data).encode(),
                               headers={"Authorization": "Bearer " + (as_token or token), "Content-Type": "application/json"})
    t = time.time()
    x = urllib.request.urlopen(r, timeout=timeout)
    if raw:
        return x
    with x:
        b = x.read()
    d = time.time() - t
    if d > a.hangs:
        with lock:
            hangs.append((now(), round(minute(), 1), "%s %s" % (method, path), round(d, 1)))
    return x.status, b


def fetch_json(path):
    return json.loads(request(path)[1])


# MARK: HLS

def hls_titles():
    """Files the server can repackage as HLS (master 200), largest first."""
    candidates = []
    for q in fetch_json("/sources")["items"]:
        if os.path.realpath(q.get("root") or "") == os.path.realpath(throwaway):
            continue
        for kind in ("video", "disc_image"):
            cursor = ""
            while True:
                j = fetch_json("/sources/%s/content?media_kind=%s&limit=500%s" % (q["id"], kind, cursor))
                for e in j["items"]:
                    for d in e.get("file_ids") or []:
                        candidates.append((d, e.get("size", 0), e.get("path") or e.get("name") or d))
                if not j.get("next"):
                    break
                cursor = "&after=" + urllib.parse.quote(j["next"])
    candidates.sort(key=lambda x: -x[1])
    good = []
    for d, g, name in candidates:
        try:
            if request("/files/%s/hls/master.m3u8" % d, timeout=300)[0] == 200:
                good.append((d, name))
        except urllib.error.HTTPError:
            pass
        if len(good) >= 8:
            break
    return good


def playlist(file, name, as_token):
    return [z for z in request("/files/%s/hls/%s" % (file, name), timeout=300, as_token=as_token)[1].decode().splitlines() if z and not z.startswith("#")]


client_token = {}   # one token per client, like two devices
play_pause = threading.Event()   # set: no new titles (playback pause for the backup)
resting = set()


def hls_client(number, titles, end):
    rate = a.mbit * 1e6 / 8
    i = number
    if number:
        stop.wait(a.hls_duration / 2)   # offset: the second starts while the first is running
    while not stop.is_set() and time.time() < end:
        while play_pause.is_set() and not stop.is_set():
            with lock:
                resting.add(number)
            stop.wait(1)
        with lock:
            resting.discard(number)
        file, name = titles[i % len(titles)]
        i += 1
        stop_at = min(end, time.time() + a.hls_duration)
        try:
            as_token = client_token[number]
            master = request("/files/%s/hls/master.m3u8" % file, timeout=300, as_token=as_token)[1].decode()
            audio_uris = [z.split('URI="')[1].split('"')[0] for z in master.splitlines() if z.startswith("#EXT-X-MEDIA:TYPE=AUDIO")]
            video = playlist(file, "v.m3u8", as_token)
            audio = playlist(file, audio_uris[0], as_token) if audio_uris else []
            with lock:
                counters["hls_starts"] += 1
            for n, v in enumerate(video):
                if stop.is_set() or time.time() >= stop_at:
                    break
                for seg in [v] + ([audio[n]] if n < len(audio) else []):
                    t = time.time()
                    with request("/files/%s/hls/%s" % (file, seg), timeout=300, raw=True, as_token=as_token) as x:
                        read_bytes = 0
                        while True:
                            b = x.read(1 << 20)
                            if not b:
                                break
                            read_bytes += len(b)
                            due = t + read_bytes / rate
                            if due > time.time():
                                time.sleep(due - time.time())
                    d = time.time() - t - read_bytes / rate   # waiting time for the server, without the own throttle
                    with lock:
                        counters["hls_segments"] += 1
                        counters["hls_bytes"] += read_bytes
                        if d > longest["seconds"]:
                            longest.update(name="%s %s" % (file, seg), seconds=round(d, 2))
                        if d > a.hangs:
                            hangs.append((now(), round(minute(), 1), "HLS %s %s" % (file, seg), round(d, 1)))
        except Exception as e:
            failure("hls %d %s" % (number, file), e)
        stop.wait(a.hls_pause)


# MARK: Ingest by the observer

def in_catalog(source, name):
    """Is a title with `name` in the catalog? (`/sources/{id}/content` reads the folder itself, not the catalog.)"""
    j = fetch_json("/titles?limit=20&search=" + urllib.parse.quote(name))
    return any(name in (e.get("title") or e.get("name") or "") for e in j["items"])


def ingest_rounds(template, source, end):
    n = 0
    while not stop.is_set() and time.time() + 200 < end:
        n += 1
        name = "Soak Probe %d (2026).mkv" % n
        target = os.path.join(throwaway, name)
        round_start = time.time()
        try:
            t = time.time()
            shutil.copyfile(template, target + ".part")
            os.rename(target + ".part", target)
            while not in_catalog(source, "Soak Probe %d" % n):
                if time.time() - t > 240:
                    raise RuntimeError("%s not in the catalog after 240 s" % name)
                stop.wait(2)
            present = time.time() - t
            os.remove(target)
            t = time.time()
            while in_catalog(source, "Soak Probe %d" % n):
                if time.time() - t > 240:
                    raise RuntimeError("%s not removed after 240 s" % name)
                stop.wait(2)
            with lock:
                counters["ingest_rounds"] += 1
            note("Ingest %d: created and in the catalog after %.0f s, removed and gone after %.0f s" % (n, present, time.time() - t))
        except Exception as e:
            failure("ingest %d" % n, e)
            try:
                os.remove(target)
            except OSError:
                pass
        stop.wait(max(0, round_start + a.ingest_interval * 60 - time.time()))


# MARK: Backup with check

backup = {}


def backup_flow():
    stop.wait(a.backup_minute * 60)
    if stop.is_set():
        return
    try:
        # The backup waits while a stream is running (as it should); the offset clients leave it no gap.
        # Hence a shared playback pause as at night: both finish their title and wait.
        play_pause.set()
        note("playback pause for the backup: the clients finish their title")
        while len(resting) < 2 and not stop.is_set():
            stop.wait(1)
        note("both clients are resting")
        at = (datetime.datetime.now() + datetime.timedelta(seconds=90)).replace(second=0, microsecond=0)
        hhmm = at.strftime("%H:%M")
        request("/settings", "PATCH", {"backup_daily": hhmm})
        note("daily backup set to %s" % hhmm)
        t = time.time()
        while not stop.is_set():
            e = fetch_json("/settings")
            g = e.get("backup_checked")
            if e.get("last_backup") and g and g.get("at", "") >= at.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M"):
                backup.update(last=e["last_backup"], checked=g)
                note("backup %s, checked %s: %s %s" % (e["last_backup"], g.get("at"), g.get("result"), g.get("finding", "")))
                break
            if time.time() - t > 15 * 60:
                raise RuntimeError("backup or check not there after 15 min (%s)" % json.dumps({k: e.get(k) for k in ("last_backup", "next_backup", "backup_checked")}))
            stop.wait(5)
    except Exception as e:
        failure("backup", e)
    finally:
        play_pause.clear()
        note("playback pause over")


# MARK: foreign load

def load_windows():
    r = []
    for f in [x for x in a.load.split(",") if x.strip()]:
        since, until = f.split("-")
        r.append((float(since), float(until)))
    return r


def foreign_load(since, until):
    stop.wait(since * 60)
    if stop.is_set():
        return
    processes = [subprocess.Popen([sys.executable, "-I", "-c", "while True: pass"]) for _ in range(a.load_cpu)]
    file = os.path.join(work, "foreign-load.bin")
    writer = subprocess.Popen([sys.executable, "-I", "-c",
                                  "import os,sys\nb=os.urandom(1<<20)\nwhile True:\n f=open(sys.argv[1],'wb')\n"
                                  " for i in range(256):\n  f.write(b)\n  os.fsync(f.fileno()) if i%16==15 else None\n f.close()\n",
                                  file])
    note("foreign load on: %d computing processes, one writer with fsync" % a.load_cpu)
    stop.wait((until - since) * 60)
    for x in processes + [writer]:
        x.kill()
        x.wait()
    try:
        os.remove(file)
    except OSError:
        pass
    note("foreign load off")


# MARK: Measurement

def os_values(pid):
    """RSS (bytes), threads and open files from the operating system."""
    if os.path.exists("/proc/%d/status" % pid):
        st = open("/proc/%d/status" % pid).read()
        field = lambda k: int(next(z.split()[1] for z in st.splitlines() if z.startswith(k + ":")))
        return field("VmRSS") * 1024, field("Threads"), len(os.listdir("/proc/%d/fd" % pid))
    rss = int(subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip() or 0) * 1024
    threads = max(0, len(subprocess.run(["ps", "-M", "-p", str(pid)], capture_output=True, text=True).stdout.splitlines()) - 1)
    files = max(0, len(subprocess.run(["lsof", "-n", "-P", "-p", str(pid)], capture_output=True, text=True).stdout.splitlines()) - 1)
    return rss, threads, files


COLUMNS = ["time", "minute", "phase", "rss_os_mb", "threads_os", "open_files", "rss_mb", "anonymous_mb", "heap_mb", "peak_mb",
           "cache_mb", "cache_items", "hls_segments_cache_mb", "background_threads", "streams_running",
           "load_high", "load_foreign_cpu", "load_foreign_iowait", "load_iowait", "loadavg", "hls_warmup_total", "hls_warmup_measured",
           "hls_warmup_ms_at_most", "hls_warmup_slow", "hls_precedence_waited_s", "ingest_runs", "metrics_ms",
           "hls_segments", "errors"]


def metrics():
    t = time.time()
    text = request("/metrics", timeout=a.hang)[1].decode()
    w = {}
    for z in text.splitlines():
        if z.startswith("#") or " " not in z:
            continue
        k, v = z.rsplit(" ", 1)
        try:
            w[k] = float(v)
        except ValueError:
            pass
    return w, (time.time() - t) * 1000


def total(w, prefix):
    return sum(v for k, v in w.items() if k.startswith(prefix))


def phase(m, window):
    parts = []
    if m >= a.minutes - a.quiet:
        return "quiet"
    if any(since <= m < until for since, until in window):
        parts.append("foreign-load")
    return "+".join(parts) or "load"


def row(pid, window):
    rss, threads, files = os_values(pid)
    try:
        w, ms = metrics()
    except Exception as e:
        with lock:
            hangs.append((now(), round(minute(), 1), "GET /metrics: %s" % e, a.hang))
        w, ms = {}, None
    mb = lambda v: round(v / 1048576, 1)
    with lock:
        z = dict(counters)
        nf = len(errors)
    m = minute()
    return {
        "time": now(), "minute": round(m, 2), "phase": phase(m, window), "rss_os_mb": mb(rss), "threads_os": threads,
        "open_files": files, "rss_mb": mb(w.get("cinevia_memory_rss_bytes", 0)),
        "anonymous_mb": mb(w.get("cinevia_memory_anonymous_bytes", 0)), "heap_mb": mb(w.get("cinevia_memory_heap_bytes", 0)),
        "peak_mb": mb(w.get("cinevia_memory_rss_peak_bytes", 0)),
        "cache_mb": mb(total(w, "cinevia_memory_cache_bytes{")),
        "cache_items": int(total(w, "cinevia_memory_cache_items{")),
        "hls_segments_cache_mb": mb(w.get('cinevia_memory_cache_bytes{memory="hls_segments"}', 0)),
        "background_threads": int(w.get("cinevia_background_threads", 0)), "streams_running": int(w.get("cinevia_streams_running", 0)),
        "load_high": int(w.get("cinevia_load_high", 0)), "load_foreign_cpu": w.get("cinevia_load_foreign_cpu_percent", ""),
        "load_foreign_iowait": w.get("cinevia_load_foreign_iowait_percent", ""), "load_iowait": w.get("cinevia_load_iowait_percent", ""),
        "loadavg": round(os.getloadavg()[0], 2), "hls_warmup_total": int(w.get("cinevia_hls_warmup_total", 0)),
        "hls_warmup_measured": int(w.get("cinevia_hls_warmup_measured_total", 0)),
        "hls_warmup_ms_at_most": int(w.get("cinevia_hls_warmup_ms_at_most", 0)),
        "hls_warmup_slow": int(w.get("cinevia_hls_warmup_slow_total", 0)),
        "hls_precedence_waited_s": round(w.get("cinevia_hls_precedence_waited_seconds_total", 0), 2),
        "ingest_runs": int(w.get("cinevia_ingest_runs_total", 0)), "metrics_ms": "" if ms is None else round(ms),
        "hls_segments": z["hls_segments"], "errors": nf,
    }


# MARK: Report

def log_findings(path):
    levels = {"error": [], "critical": [], "warning": []}
    for z in open(path, errors="replace"):
        parts = z.split(" ", 2)
        if len(parts) > 2 and parts[1] in levels:
            levels[parts[1]].append(z.strip())
    return levels


def report(series, window, log_found, reasons, ingest_expected):
    def value(z, k):
        return z[k] if isinstance(z[k], (int, float)) else 0
    settled = [z for z in series if z["minute"] >= a.settle]
    first = settled[0] if settled else series[0]
    load = [z for z in series if z["phase"] != "quiet"]
    load_end = load[-1] if load else series[-1]
    end = series[-1]
    r = lambda k: (value(first, k), value(load_end, k), value(end, k), max(value(z, k) for z in series))
    rows = ["# Local soak, %d minutes (%s)" % (a.minutes, datetime.date.today().isoformat()), "",
            "Generated by `scripts/soak-local.sh` (server session 49, task 43 item 3). Machine: %s %s, %d cores;"
            " server release build `%s`, without TLS on 127.0.0.1, fresh data directory." % (
                platform.system(), platform.machine(), os.cpu_count(), os.path.basename(a.server)), "",
            "| Result | %s |" % ("**passed**" if not reasons else "**failed**: " + "; ".join(reasons)),
            "|---|---|",
            "| Sources | %s, plus a throwaway source |" % ", ".join("`%s`" % m for m in a.media),
            "| Procedure | two HLS clients taking turns (%d s per title, %d s pause, %.0f Mbit/s each), ingest every %.0f min, backup from"
            " minute %.0f, foreign load %s (%d computing processes and one writer with fsync), %.0f min quiet at the end, measurement every %.0f s |" % (
                a.hls_duration, a.hls_pause, a.mbit, a.ingest_interval, a.backup_minute, ", ".join("minute %g to %g" % f for f in window) or "none",
                a.load_cpu, a.quiet, a.tick),
            "| HLS | %d starts, %d segments, %.0f MB, longest wait for a segment %.2f s (%s) |" % (
                counters["hls_starts"], counters["hls_segments"], counters["hls_bytes"] / 1048576, longest["seconds"], longest["name"]),
            "| Warmup | %d warmups, %d measured, at most %d ms, slow %d, precedence waited %.2f s |" % (
                end["hls_warmup_total"], end["hls_warmup_measured"], end["hls_warmup_ms_at_most"], end["hls_warmup_slow"],
                end["hls_precedence_waited_s"]),
            "| Ingest | %d of %d rounds (file created, in the catalog, removed, gone); %d runs according to /metrics |" % (
                counters["ingest_rounds"], ingest_expected, end["ingest_runs"]),
            "| Backup | %s |" % ("%s; checked %s: **%s** %s" % (backup["last"], backup["checked"].get("at"),
                                                               backup["checked"].get("result"), backup["checked"].get("finding", ""))
                                 if backup else "none" if a.backup_minute < 0 else "**did not happen**"),
            "| Client errors | %d |" % len(errors),
            "| Hangs (over %.0f s) | %d |" % (a.hang, len(hangs)),
            "| Server log | %d error, %d critical, %d warning |" % (
                len(log_found["error"]), len(log_found["critical"]), len(log_found["warning"])),
            ""]
    rows += ["## Course", "",
             "Start = first measurement from minute %g (after settling), end of load = last measurement before the quiet time." % a.settle, "",
             "| Quantity | Start | End of load | End | Peak |", "|---|---|---|---|---|"]
    for k, name in [("rss_os_mb", "RSS according to the OS (MB)"), ("rss_mb", "RSS according to /metrics (MB)"), ("anonymous_mb", "anonymous (MB)"),
                    ("heap_mb", "Heap (MB, macOS)"), ("cache_mb", "Caches (MB)"),
                    ("cache_items", "Caches (items)"), ("threads_os", "Threads"),
                    ("open_files", "open files"), ("background_threads", "Background threads"), ("metrics_ms", "Response /metrics (ms)")]:
        rows.append("| %s | %s | %s | %s | %s |" % ((name,) + r(k)))
    rows += ["", "RSS growth after settling until the end of the load: **%+.1f MB** (limit %g MB), until the end: %+.1f MB." % (
        value(load_end, "rss_os_mb") - value(first, "rss_os_mb"), a.growth_mb, value(end, "rss_os_mb") - value(first, "rss_os_mb")), ""]
    rows += ["## Procedure", ""] + ["- %s (minute %.1f) %s" % e for e in events] + [""]
    if errors:
        rows += ["## Client errors", ""] + ["- %s (minute %.1f) %s: %s" % f for f in errors] + [""]
    if hangs:
        rows += ["## Hangs", ""] + ["- %s (minute %.1f) %s: %s s" % h for h in hangs] + [""]
    rows += ["## Server log", ""]
    for level in ("critical", "error", "warning"):
        kinds = {}
        for z in log_found[level]:
            core = z.split("] ", 1)[-1][:120]
            kinds[core] = kinds.get(core, 0) + 1
        rows += ["- %s: %s" % (level, "none" if not kinds else "; ".join("%dx %s" % (n, k) for k, n in sorted(kinds.items(), key=lambda x: -x[1])[:10]))]
    rows += ["", "## Measurements (every fifth, all in `%s.csv`)" % os.path.basename(a.report), "",
             "| Minute | Phase | RSS | Heap | Caches | Threads | Files | Streams | Load high | Warmups | Segments | Errors |",
             "|---|---|---|---|---|---|---|---|---|---|---|---|"]
    for i, z in enumerate(series):
        if i % 5 == 0 or z is series[-1]:
            rows.append("| %.1f | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                z["minute"], z["phase"], z["rss_os_mb"], z["heap_mb"], z["cache_mb"], z["threads_os"], z["open_files"],
                z["streams_running"], z["load_high"], z["hls_warmup_total"], z["hls_segments"], z["errors"]))
    with open(a.report + ".md", "w") as f:
        f.write("\n".join(rows) + "\n")


# MARK: Procedure

server = None
result = 1
try:
    log("work folder", work)
    with open(os.path.join(data, "configuration.json"), "w") as f:
        # sidecars off: the sources stay untouched; no lookup, no update channel
        json.dump({"lookup": False, "updateChannel": "", "sidecars": False, "requestsPerSecond": 0}, f)
    out = subprocess.run([a.server, "token", "create", "--data", data, "--name", "soak-local",
                          "--permissions", "read,play,measure,manage,maintain"], capture_output=True, text=True)
    token = next((w for w in (out.stdout + out.stderr).split() if w.startswith("mh1_")), None)
    if not token:
        raise RuntimeError("no token: " + out.stdout + out.stderr)
    for i in range(2):
        out = subprocess.run([a.server, "token", "create", "--data", data, "--name", "soak-client-%d" % i,
                              "--permissions", "read,play"], capture_output=True, text=True)
        client_token[i] = next((w for w in (out.stdout + out.stderr).split() if w.startswith("mh1_")), None)
        if not client_token[i]:
            raise RuntimeError("no token for client %d: %s" % (i, out.stdout + out.stderr))
    sources = [os.path.abspath(os.path.expanduser(m)) for m in a.media] + [throwaway]
    server_log_path = os.path.join(work, "server.log")
    server_log = open(server_log_path, "w")
    server = subprocess.Popen([a.server, "start"] + [x for q in sources for x in ("--source", q)]
                              + ["--data", data, "--port", str(port), "--address", "127.0.0.1", "--without-tls", "--without-bonjour",
                                 "--log-level", "info"], stdout=server_log, stderr=subprocess.STDOUT)
    t0 = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("server ended (log %s)" % server_log_path)
        try:
            if json.loads(urllib.request.urlopen(base + "/health", timeout=5).read()).get("catalog_ready"):
                break
        except Exception:
            pass
        if time.time() - t0 > 600:
            raise RuntimeError("catalog not ready after 10 min")
        time.sleep(1)
    log("catalog ready after %.0f s" % (time.time() - t0))
    titles = hls_titles()
    if len(titles) < 2:
        raise RuntimeError("too few HLS titles: %d" % len(titles))
    log("HLS titles:", ", ".join(n for _, n in titles))
    source_throwaway = next(q["id"] for q in fetch_json("/sources")["items"]
                            if os.path.realpath(q.get("root") or "") == os.path.realpath(throwaway))
    template = next((os.path.join(m, n) for m in sources[:-1] for n in sorted(os.listdir(m)) if n.endswith(".mkv")
                     and os.path.getsize(os.path.join(m, n)) < 64 << 20), None)
    if a.ingest_interval > 0 and not template:
        raise RuntimeError("no small MKV (under 64 MB) in the sources as a template for the ingest")

    window = load_windows()
    start = time.time()
    end = start + a.minutes * 60
    requests_end = end - a.quiet * 60
    threads = [threading.Thread(target=hls_client, args=(i, titles, requests_end), daemon=True) for i in range(2)]
    ingest_expected = 0
    if a.ingest_interval > 0:
        threads.append(threading.Thread(target=ingest_rounds, args=(template, source_throwaway, requests_end), daemon=True))
        ingest_expected = max(1, int((requests_end - start - 200) // (a.ingest_interval * 60)) + 1)
    if a.backup_minute >= 0:
        threads.append(threading.Thread(target=backup_flow, daemon=True))
    for since, until in window:
        threads.append(threading.Thread(target=foreign_load, args=(since, until), daemon=True))
    for f in threads:
        f.start()
    series = []
    with open(a.report + ".csv", "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=COLUMNS)
        writer.writeheader()
        while True:
            z = row(server.pid, window)
            series.append(z)
            writer.writerow(z)
            f.flush()
            log("%-9s RSS %s MB (heap %s), threads %s, files %s, caches %s MB, streams %s, warmups %s, segments %s, errors %s" % (
                z["phase"], z["rss_os_mb"], z["heap_mb"], z["threads_os"], z["open_files"], z["cache_mb"],
                z["streams_running"], z["hls_warmup_total"], z["hls_segments"], z["errors"]))
            if server.poll() is not None:
                raise RuntimeError("server ended during the run (status %s)" % server.returncode)
            if time.time() + a.tick > end + 1:
                break
            time.sleep(max(0, start + len(series) * a.tick - time.time()))
    stop.set()
    for f in threads:
        f.join(timeout=30)
    log_found = log_findings(server_log_path)
    reasons = []
    settled = [z for z in series if z["minute"] >= a.settle and z["phase"] != "quiet"]
    if settled and settled[-1]["rss_os_mb"] - settled[0]["rss_os_mb"] > a.growth_mb:
        reasons.append("RSS grew by %.1f MB" % (settled[-1]["rss_os_mb"] - settled[0]["rss_os_mb"]))
    if errors:
        reasons.append("%d client errors" % len(errors))
    if hangs:
        reasons.append("%d hangs" % len(hangs))
    if log_found["error"] or log_found["critical"]:
        reasons.append("%d errors in the log" % (len(log_found["error"]) + len(log_found["critical"])))
    if a.backup_minute >= 0 and (not backup or backup["checked"].get("result") != "ok"):
        reasons.append("backup not checked ok")
    if counters["ingest_rounds"] < ingest_expected:
        reasons.append("ingest %d of %d" % (counters["ingest_rounds"], ingest_expected))
    report(series, window, log_found, reasons, ingest_expected)
    log("report %s.md: %s" % (a.report, "passed" if not reasons else "; ".join(reasons)))
    result = 0 if not reasons else 1
except Exception as e:
    log("aborted:", e)
    result = 2
finally:
    stop.set()
    if server and server.poll() is None:
        server.terminate()
        try:
            server.wait(timeout=20)
        except subprocess.TimeoutExpired:
            server.kill()
    if a.keep or result:
        log("work folder stays:", work)
    else:
        shutil.rmtree(work, ignore_errors=True)
sys.exit(result)
