"""Soak gegen einen laufenden Server, nur lesend (Owner 13.11.2026: Soak am Pi nachts, Server-Sitzung 59).

Anders als scripts/soak-test.py startet dieses Werkzeug keinen eigenen Server und legt nichts an: es liest nur, mit
einem vorhandenen Token, bis zur Uhrzeit --bis. Gleichzeitig:
  - ein Range-Stream (--range DATEI, je --mbit, 16-MiB-Anfragen, am Ende von vorn),
  - ein HLS-Client (--hls DATEI, je --mbit): Master, Medienplaylists, Segmente der Reihe nach, am Ende von vorn,
  - Katalogabfragen alle --takt Sekunden im Wechsel: GET /server, /gesundheit, /titel?limit=100 (Seiten),
    /titel?suche=..., /titel/{id}.
Waehrend --pause (etwa um die taegliche Sicherung des Servers, die sonst auf das Ende der Streams wartet) laufen keine
Streams, nur die Katalogabfragen.

Keine Untertitel (die legt der Server beim ersten Abruf auf seiner Platte ab), kein Fortschritt, keine Auftraege.
Ausgabe: je 5 Minuten eine JSON-Zeile in <bericht>.jsonl (bleibt auch bei Abbruch), am Ende <bericht>.json mit der
Summe. RSS und Metriken misst der Aufrufer am Server (ssh), siehe protokoll/abgleich.md.

    scripts/zeitgrenze 14400 python3 -I pruefen/werkzeuge/soak_pi.py --url https://pi:48443/api/v1 \\
        --token-datei TOKENDATEI --bis 05:50 --pause 04:20-04:50 --range dat-1025 --hls dat-277 --bericht B

Uhrzeiten in der Ortszeit dieses Rechners. Selbst signiertes Zertifikat wird angenommen (eigenes Netz).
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

p = argparse.ArgumentParser(description="Soak gegen einen laufenden Server, nur lesend")
p.add_argument("--url", required=True, help="mit /api/v1")
p.add_argument("--token-datei", required=True, help="letzte Zeile: Token mit lesen und abspielen")
p.add_argument("--bis", required=True, help="HH:MM Ortszeit; ist sie heute vorbei, morgen")
p.add_argument("--pause", default="", help="HH:MM-HH:MM ohne Streams")
p.add_argument("--range", default="", help="Datei fuer den Range-Stream")
p.add_argument("--hls", default="", help="Datei fuer den HLS-Client")
p.add_argument("--mbit", type=float, default=20)
p.add_argument("--takt", type=float, default=5, help="Sekunden zwischen zwei Katalogabfragen")
p.add_argument("--bericht", required=True, help="Pfad ohne Endung")
a = p.parse_args()

URL = a.url.rstrip("/")
TOKEN = open(a.token_datei).read().strip().splitlines()[-1]
CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE
EIMER = 300


def uhrzeit_heute(hhmm, nach=None):
    h, m = (int(x) for x in hhmm.split(":"))
    jetzt = time.localtime(nach or time.time())
    t = time.mktime((jetzt.tm_year, jetzt.tm_mon, jetzt.tm_mday, h, m, 0, 0, 0, -1))
    return t if t > (nach or time.time()) else t + 86400


ENDE = uhrzeit_heute(a.bis)


def in_pause(t=None):
    if not a.pause:
        return False
    von, bis = a.pause.split("-")
    lt = time.localtime(t or time.time())
    m = lt.tm_hour * 60 + lt.tm_min
    v = int(von[:2]) * 60 + int(von[3:]); b = int(bis[:2]) * 60 + int(bis[3:])
    return v <= m < b if v < b else (m >= v or m < b)


sperre = threading.Lock()
eimer = {}      # Beginn -> {art: {"n", "fehler", "ms": [], "bytes"}}
gesamt = {}
fehlerliste = []


def merke(art, ms, n_bytes=0, fehler=None):
    b = int(time.time() // EIMER * EIMER)
    with sperre:
        for ziel in (eimer.setdefault(b, {}), gesamt):
            e = ziel.setdefault(art, {"n": 0, "fehler": 0, "ms": [], "bytes": 0})
            e["n"] += 1
            e["bytes"] += n_bytes
            e["ms"].append(ms)
            if fehler:
                e["fehler"] += 1
        if fehler and len(fehlerliste) < 200:
            fehlerliste.append({"zeit": time.strftime("%H:%M:%S"), "art": art, "fehler": fehler})


def hole(pfad, kopf=None, art=None, lesen=True):
    h = {"Authorization": "Bearer " + TOKEN}
    h.update(kopf or {})
    t0 = time.time()
    try:
        with urllib.request.urlopen(urllib.request.Request(URL + pfad, headers=h), context=CTX, timeout=60) as r:
            d = r.read() if lesen else b""
            if art:
                merke(art, (time.time() - t0) * 1000, len(d))
            return d, r.headers
    except (urllib.error.URLError, OSError, ValueError) as x:
        if art:
            merke(art, (time.time() - t0) * 1000, 0, "%s: %s" % (pfad.split("?")[0], x))
        return None, None


def warte_rate(t0, n_bytes):
    soll = n_bytes * 8 / (a.mbit * 1e6)
    rest = soll - (time.time() - t0)
    if rest > 0:
        time.sleep(min(rest, max(0.0, ENDE - time.time())))


def range_stream():
    pfad = "/dateien/%s/stream" % a.range
    pos, groesse = 0, None
    while time.time() < ENDE:
        if in_pause():
            time.sleep(10)
            continue
        t0 = time.time()
        d, h = hole(pfad, {"Range": "bytes=%d-%d" % (pos, pos + (16 << 20) - 1)}, "range")
        if d is None:
            time.sleep(5)
            continue
        cr = (h.get("Content-Range") or "") if h else ""
        if "/" in cr and cr.rsplit("/", 1)[1].isdigit():
            groesse = int(cr.rsplit("/", 1)[1])
        pos += len(d)
        if not d or (groesse and pos >= groesse):
            pos = 0
        warte_rate(t0, len(d))


def zeilen(text):
    return [z.strip() for z in text.decode().splitlines() if z.strip() and not z.startswith("#")]


def hls_client():
    basis = "/dateien/%s/hls/" % a.hls
    while time.time() < ENDE:
        if in_pause():
            time.sleep(10)
            continue
        master, _ = hole(basis + "master.m3u8", art="hls_playlist")
        if master is None:
            time.sleep(10)
            continue
        listen = []
        for z in master.decode().splitlines():
            z = z.strip()
            u = z.split('URI="', 1)[1].split('"', 1)[0] if z.startswith("#EXT-X-MEDIA") and 'URI="' in z else (z if z and not z.startswith("#") else None)
            if u and "TYPE=SUBTITLES" not in z:   # Untertitel nicht (siehe oben)
                pl = urllib.parse.urljoin(basis, u)
                text, _ = hole(pl, art="hls_playlist")
                if text is not None:
                    listen.append([urllib.parse.urljoin(pl, s) for s in zeilen(text)])
        i = 0
        while time.time() < ENDE and not in_pause() and any(i < len(f) for f in listen):
            for f in listen:
                if i >= len(f) or time.time() >= ENDE:
                    continue
                t0 = time.time()
                d, _ = hole(f[i], art="hls_segment")
                if d is not None:
                    warte_rate(t0, len(d))
            i += 1


def katalog():
    titel_ids, k = [], 0
    worte = ["der", "die", "star", "james", "house", "the", "an", "blade", "herr", "ring"]
    while time.time() < ENDE:
        t0 = time.time()
        art = k % 5
        if art == 0:
            hole("/server", art="server")
        elif art == 1:
            hole("/gesundheit", art="gesundheit")
        elif art == 2:
            d, _ = hole("/titel?limit=100&nach=s%d" % random.choice([0, 100, 200, 300, 400]), art="titel_seite")
            if d:
                try:
                    titel_ids = [t["id"] for t in json.loads(d).get("eintraege", [])] or titel_ids
                except ValueError:
                    pass
        elif art == 3:
            hole("/titel?limit=50&suche=" + random.choice(worte), art="titel_suche")
        elif titel_ids:
            hole("/titel/" + urllib.parse.quote(random.choice(titel_ids)), art="titel_einzeln")
        k += 1
        time.sleep(max(0.0, min(a.takt - (time.time() - t0), ENDE - time.time())))


def zusammenfassen(werte):
    aus = {}
    for art, e in werte.items():
        ms = sorted(e["ms"])
        aus[art] = {"n": e["n"], "fehler": e["fehler"], "mb": round(e["bytes"] / 1e6, 1),
                    "p50_ms": round(ms[len(ms) // 2], 1) if ms else None,
                    "p95_ms": round(ms[int(len(ms) * 0.95)], 1) if ms else None,
                    "max_ms": round(ms[-1], 1) if ms else None}
    return aus


def schreiber():
    gemeldet = set()
    with open(a.bericht + ".jsonl", "a") as f:
        while True:
            fertig = time.time() >= ENDE
            jetzt_eimer = int(time.time() // EIMER * EIMER)
            with sperre:
                bereit = [b for b in sorted(eimer) if (b < jetzt_eimer or fertig) and b not in gemeldet]
                zeilen_ = [(b, zusammenfassen(eimer[b])) for b in bereit]
            for b, z in zeilen_:
                f.write(json.dumps({"ab": time.strftime("%H:%M", time.localtime(b)), "pause": in_pause(b), "arten": z}) + "\n")
                f.flush()
                gemeldet.add(b)
            if fertig:
                return
            time.sleep(10)


beginn = time.time()
faeden = [threading.Thread(target=katalog, daemon=True)]
if a.range:
    faeden.append(threading.Thread(target=range_stream, daemon=True))
if a.hls:
    faeden.append(threading.Thread(target=hls_client, daemon=True))
for t in faeden:
    t.start()
s = threading.Thread(target=schreiber)
s.start()
for t in faeden:
    t.join(timeout=max(0.0, ENDE - time.time()) + 90)
s.join(timeout=120)
with sperre:
    summe = {"beginn": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(beginn)),
             "ende": time.strftime("%Y-%m-%d %H:%M:%S"), "url": URL, "range": a.range, "hls": a.hls, "mbit": a.mbit,
             "pause": a.pause, "arten": zusammenfassen(gesamt), "fehler": fehlerliste}
with open(a.bericht + ".json", "w") as f:
    json.dump(summe, f, indent=1)
print(json.dumps({k: v for k, v in summe.items() if k != "fehler"}, indent=1))
raise SystemExit(1 if any(e["fehler"] for e in gesamt.values()) else 0)
