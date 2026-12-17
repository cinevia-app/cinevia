"""Lasttest Streaming (Server-Sitzung 23, docs/server.md "Betrieb unter Last"): drei gleichzeitige Abrufe
plus Katalogabfragen gegen einen laufenden Server (selbst signiertes Zertifikat wird angenommen).

python3 -I werkzeuge/lasttest.py https://127.0.0.1:8443/api/v1 TOKENDATEI PID SEKUNDEN STREAM1 STREAM2 HLSDATEI

PID: Prozess des Servers (RSS ueber `ps`, also nur auf demselben Rechner). "-" laesst einen Abruf weg.

STREAMn: dat-id fuer /dateien/{id}/stream (Range ab 1 GiB, je Anfrage 64 MiB, so schnell es geht).
HLSDATEI: dat-id; master.m3u8, erste Medienplaylist, dann die Segmente der Reihe nach.
Gemessen: Bytes je Stream und Sekunde, Antwortzeit GET /titel (alle 0,5 s), GET /server last, RSS (ps).
Ausgabe JSON auf stdout.
"""
import json
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

url, tokendatei, pid, dauer = sys.argv[1], sys.argv[2], int(sys.argv[3]), float(sys.argv[4])
s1, s2, hls = sys.argv[5], sys.argv[6], sys.argv[7]
token = open(tokendatei).read().strip()
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
ende = time.time() + dauer
stop = threading.Event()
erg = {"streams": {}, "titel_ms": [], "server": [], "rss_kb": [], "fehler": []}
sperre = threading.Lock()


def holen(pfad, kopf=None, lesen=True):
    r = urllib.request.Request(url + pfad, headers=dict({"Authorization": "Bearer " + token}, **(kopf or {})))
    with urllib.request.urlopen(r, context=ctx, timeout=60) as a:
        if not lesen:
            n = 0
            while True:
                b = a.read(1 << 20)
                if not b:
                    return a.status, n
                n += len(b)
        return a.status, a.read()


def strom(name, dat):
    n, start, von = 0, time.time(), 1 << 30
    proben = []
    while not stop.is_set() and time.time() < ende:
        try:
            t0 = time.time()
            try:
                st, m = holen("/dateien/%s/stream" % dat, {"Range": "bytes=%d-%d" % (von, von + (64 << 20) - 1)}, lesen=False)
            except urllib.error.HTTPError as f:
                if f.code == 416:   # am Ende der Datei: von vorn
                    von = 0
                    continue
                raise
            n += m
            von += m
            proben.append((round(time.time() - start, 2), round(m / max(1e-6, time.time() - t0) / 1e6, 1)))
        except Exception as e:  # noqa: BLE001
            with sperre:
                erg["fehler"].append("%s: %s" % (name, e))
            time.sleep(0.5)
    d = time.time() - start
    with sperre:
        erg["streams"][name] = {"bytes": n, "sekunden": round(d, 1), "mb_s": round(n / d / 1e6, 1), "proben": proben[:: max(1, len(proben) // 20)]}


def hls_abruf(name, dat):
    n, start, segmente = 0, time.time(), 0
    try:
        _, master = holen("/dateien/%s/hls/master.m3u8" % dat)
        zeilen = [z for z in master.decode().splitlines() if z and not z.startswith("#")]
        medien = zeilen[0]
        basis = "/dateien/%s/hls/" % dat
        _, pl = holen(basis + medien)
        teile = [z for z in pl.decode().splitlines() if z and not z.startswith("#")]
        init = [z.split('URI="')[1].split('"')[0] for z in pl.decode().splitlines() if z.startswith("#EXT-X-MAP")]
        for t in init + teile:
            if stop.is_set() or time.time() > ende:
                break
            _, m = holen(basis + t.split("?")[0] + ("?" + t.split("?")[1] if "?" in t else ""), lesen=False)
            n += m
            segmente += 1
    except Exception as e:  # noqa: BLE001
        with sperre:
            erg["fehler"].append("%s: %s" % (name, e))
    d = time.time() - start
    with sperre:
        erg["streams"][name] = {"bytes": n, "sekunden": round(d, 1), "mb_s": round(n / d / 1e6, 1), "segmente": segmente}


def katalog():
    while not stop.is_set() and time.time() < ende:
        t0 = time.time()
        try:
            st, b = holen("/titel?limit=100")
            erg["titel_ms"].append(round((time.time() - t0) * 1000, 1))
            _, s = holen("/server")
            erg["server"].append(json.loads(s).get("last"))
        except Exception as e:  # noqa: BLE001
            erg["fehler"].append("katalog: %s" % e)
        time.sleep(max(0, 0.5 - (time.time() - t0)))


def speicher():
    while not stop.is_set() and time.time() < ende:
        r = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        if r:
            erg["rss_kb"].append(int(r))
        time.sleep(1)


faeden = [threading.Thread(target=speicher), threading.Thread(target=katalog)]
if s1 != "-":
    faeden.append(threading.Thread(target=strom, args=("blu-ray-mkv", s1)))
if s2 != "-":
    faeden.append(threading.Thread(target=strom, args=("dvd-umgewandelt", s2)))
if hls != "-":
    faeden.append(threading.Thread(target=hls_abruf, args=("hls", hls)))
for f in faeden:
    f.start()
for f in faeden:
    f.join()
t = sorted(erg["titel_ms"])
erg["titel_ms_zusammen"] = {"n": len(t), "median": t[len(t) // 2] if t else None, "p95": t[int(len(t) * 0.95)] if t else None, "max": t[-1] if t else None}
erg["rss_mb"] = {"min": min(erg["rss_kb"]) // 1024, "max": max(erg["rss_kb"]) // 1024, "ende": erg["rss_kb"][-1] // 1024} if erg["rss_kb"] else None
erg["stream_laeuft_anteil"] = round(sum(1 for x in erg["server"] if x and x.get("stream_laeuft")) / max(1, len(erg["server"])), 2)
erg["server_letzte"] = erg["server"][-1] if erg["server"] else None
del erg["titel_ms"], erg["server"], erg["rss_kb"]
print(json.dumps(erg, indent=1))
