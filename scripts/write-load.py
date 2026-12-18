#!/usr/bin/env python3
"""What the server writes persistently: bytes per hour while idle and during playback (server session 42,
docs/operations.md "What the Pi writes"). Standard library only.

    scripts/time-limit 2400 python3 -I scripts/write-load.py --program .build/release/cinevia-server \
        --minutes 10 --report reports/write-load-YYYY-MM-DD

Starts its own server on 127.0.0.1 for each run (without TLS, Bonjour, lookup or update channel) with a fresh
data directory under --folder and a source with one file, and reads `cinevia_write_*` from `GET /metrics` before
and after each phase:

  idle       nothing except a token that asks every 5 s (like an open app or a converter)
  playback   plus a viewer: a piece of the stream every 2 s, `PUT /progress` every 10 s

With --source FOLDER (repeatable) the server uses existing sources instead of a generated file, read only
(`sidecars: false`); this way scheduled ingest with a real catalog counts too.

The "playback" run runs twice: with `progressSaveSeconds` 60 (default) and 0 (every position at once, as
before server session 42). Output: table (Markdown) with bytes per hour per target; with --report also as a file.
The script does not measure against a running server (e.g. on the Pi): there, two `GET /metrics` some time apart are enough.
"""
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request

TARGETS = ["catalog", "access", "lookup", "audit", "snapshot", "store", "backup", "log", "source"]
# What ends up on the SD card (data directory and log); "source" and "backup" are on the disk.
CARD = ["catalog", "access", "lookup", "audit", "snapshot", "store", "log"]


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Server:
    def __init__(self, program, folder, name, save_seconds, sources):
        self.data = os.path.join(folder, name, "data")
        self.source = os.path.join(folder, name, "source")
        shutil.rmtree(os.path.join(folder, name), ignore_errors=True)
        os.makedirs(self.data)
        if not sources:
            os.makedirs(self.source)
            with open(os.path.join(self.source, "Write Load (2026).mkv"), "wb") as f:
                f.write(os.urandom(8 << 20))
            sources = [self.source]
        with open(os.path.join(self.data, "configuration.json"), "w") as f:
            # sidecars off: foreign sources (--source) stay untouched
            json.dump({"lookup": False, "updateChannel": "", "progressSaveSeconds": save_seconds, "sidecars": False}, f)
        out = subprocess.run([program, "token", "create", "--data", self.data, "--name", "Write load",
                              "--permissions", "read,play,manage,measure"], capture_output=True, text=True)
        self.token = next((w for w in (out.stdout + out.stderr).split() if w.startswith("mh1_")), None)
        if not self.token:
            sys.exit("no token: " + out.stdout + out.stderr)
        self.port = free_port()
        self.log = open(os.path.join(folder, name, "server.log"), "wb")
        self.p = subprocess.Popen([program, "start"] + [x for q in sources for x in ("--source", q)]
                                  + ["--data", self.data, "--port", str(self.port),
                                     "--address", "127.0.0.1", "--without-tls", "--without-bonjour", "--log-level", "info"],
                                  stdout=self.log, stderr=self.log)
        self.base = f"http://127.0.0.1:{self.port}/api/v2"
        for _ in range(120):
            try:
                if self.fetch("/health")[0] == 200:
                    break
            except OSError:
                pass
            time.sleep(0.5)
        else:
            sys.exit("server does not answer")
        # wait until the first ingest is done (the file is then in the catalog)
        for _ in range(120):
            t = json.loads(self.fetch("/titles?limit=1")[1])
            if t.get("items"):
                self.title = t["items"][0]["id"]
                full = json.loads(self.fetch("/titles/" + self.title)[1])
                self.file = full["variants"][0]["id"]
                break
            time.sleep(0.5)
        else:
            sys.exit("no title in the catalog")

    def fetch(self, path, method="GET", data=None, header=None):
        k = {"Authorization": "Bearer " + self.token}
        k.update(header or {})
        if data is not None:
            k["Content-Type"] = "application/json"
        r = urllib.request.Request(self.base + path, data=data, method=method, headers=k)
        try:
            with urllib.request.urlopen(r, timeout=20) as a:
                return a.status, a.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    def metrics(self):
        values = {}
        for z in self.fetch("/metrics")[1].decode().splitlines():
            if z.startswith("cinevia_write_") or z.startswith("cinevia_audit_"):
                name, value = z.rsplit(" ", 1)
                values[name] = float(value)
        return values

    def used(self):
        n = 0
        for w, _, files in os.walk(self.data):
            for d in files:
                try:
                    n += os.path.getsize(os.path.join(w, d))
                except OSError:
                    pass
        return n

    def stop(self):
        self.p.terminate()
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.log.close()


def phase(s, seconds, playback):
    """Runs the phase and returns (metrics before, after, seconds)."""
    before, start = s.metrics(), time.time()
    position, n = 0.0, 0
    while time.time() - start < seconds:
        if n % 5 == 0:
            s.fetch("/me")
        if playback:
            if n % 2 == 0:
                s.fetch(f"/files/{s.file}/stream", header={"Range": "bytes=0-65535"})
            if n % 10 == 0:
                position += 10
                body = json.dumps({"position": position, "duration": 7200, "file_id": s.file,
                                   "changed_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}).encode()
                st, _ = s.fetch("/progress/" + s.title, "PUT", body)
                if st != 200:
                    sys.exit(f"PUT /progress: {st}")
        n += 1
        time.sleep(max(0, n - (time.time() - start)))
    return before, s.metrics(), time.time() - start


def per_hour(before, after, seconds):
    out = {}
    for z in TARGETS:
        for kind in ("bytes", "flows"):
            name = f'cinevia_write_{kind}_total{{target="{z}"}}'
            out[(z, kind)] = (after.get(name, 0) - before.get(name, 0)) * 3600 / seconds
    for name in ("cinevia_write_progress_reported_total", "cinevia_write_progress_runs_total"):
        out[name] = (after.get(name, 0) - before.get(name, 0)) * 3600 / seconds
    return out


def kb(n):
    return f"{n / 1024:.0f}" if n >= 10 * 1024 else f"{n / 1024:.1f}"


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--program", default=".build/release/cinevia-server")
    a.add_argument("--minutes", type=float, default=10, help="per phase; scheduled ingest runs every 10 minutes")
    a.add_argument("--folder", default="/tmp/cinevia-write-load")
    a.add_argument("--source", action="append", default=[],
                   help="existing source instead of a generated file (repeatable); the server only reads (sidecars off)")
    a.add_argument("--report")
    o = a.parse_args()
    if not o.folder.startswith(("/tmp/", "/private/tmp/")):
        sys.exit("--folder must be under /tmp")
    seconds = o.minutes * 60
    version = subprocess.run([o.program, "--version"], capture_output=True, text=True).stdout.strip()
    runs = []

    s = Server(o.program, o.folder, "batched", 60, o.source)
    try:
        time.sleep(20)   # start, first ingest and observers are through
        runs.append(("Idle", per_hour(*phase(s, seconds, False))))
        runs.append(("Playback, position batched every 60 s", per_hour(*phase(s, seconds, True))))
        used = s.used()
    finally:
        s.stop()
    s = Server(o.program, o.folder, "immediate", 0, o.source)
    try:
        time.sleep(20)
        runs.append(("Playback, every position at once (as before)", per_hour(*phase(s, seconds, True))))
    finally:
        s.stop()

    z = [f"# What the server writes ({version}, {time.strftime('%Y-%m-%d %H:%M', time.gmtime())} UTC)", "",
         f"{o.minutes:g} minutes per phase, projected to one hour. Machine: {os.uname().sysname} {os.uname().machine}. "
         "KiB per hour, write operations per hour in parentheses. catalog, access: pages into the WAL (the checkpoint later "
         "writes changed pages into the database once more).", "",
         "| Target | " + " | ".join(n for n, _ in runs) + " |", "|---|" + "---|" * len(runs)]
    for target in TARGETS:
        if all(w[(target, "bytes")] == 0 for _, w in runs):
            continue
        z.append(f"| {target} | " + " | ".join(f"{kb(w[(target, 'bytes')])} ({w[(target, 'flows')]:.0f})" for _, w in runs) + " |")
    z.append("| **SD card total** | " + " | ".join("**" + kb(sum(w[(k, "bytes")] for k in CARD)) + "**" for _, w in runs) + " |")
    z.append("| Playback positions reported / write runs | " + " | ".join(
        f"{w['cinevia_write_progress_reported_total']:.0f} / {w['cinevia_write_progress_runs_total']:.0f}" for _, w in runs) + " |")
    z += ["", f"Data directory at the end of the first run: {used // 1024} KiB.", "",
          "Generated by `scripts/write-load.py`."]
    text = "\n".join(z) + "\n"
    print(text)
    if o.report:
        os.makedirs(os.path.dirname(o.report) or ".", exist_ok=True)
        with open(o.report + ".md", "w") as f:
            f.write(text)
        with open(o.report + ".json", "w") as f:
            json.dump({"version": version, "minutes": o.minutes,
                       "runs": [{"name": n, "per_hour": {(k if isinstance(k, str) else f"{k[0]}.{k[1]}"): v for k, v in w.items()}} for n, w in runs]},
                      f, indent=1)


if __name__ == "__main__":
    main()
