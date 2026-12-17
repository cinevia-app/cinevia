"""Soak-Test des Servers (Server-Sitzung 29, docs/server.md "Speicher", docs/betrieb.md "Ueberwachen").

Startet den Server mit einem eigenen Datenverzeichnis auf dem Lasttest-Katalog (10.000 Titel als duenne
Dateien wie `LasttestTests`) und den Medienordnern, dann fuer `--minuten` gleichzeitig:
  - zwei Range-Streams (je `--mbit`, wie ein Abspieler, 16-MiB-Anfragen, am Ende von vorn),
  - `--hls` HLS-Clients (Vorgabe zwei, je `--mbit`): Master- und Medien-Playlists, dann Video- und
    Tonsegmente der Reihe nach, am Ende von vorn (Blu-ray-Segmente 15 bis 25 MB, Auftrag 26 Punkt 2),
  - Untertitelabrufe (Zeitplan `format=bilder` bzw. WebVTT, je Zeitplan bis zu zwei PNGs, `503` abwarten),
  - Katalogabfragen (`GET /titel?limit=100`, Seiten und Suche) alle 2 s,
und alle `--takt` Sekunden `GET /metrics`. Nach `--neue-datei` Minuten kommt eine neue Datei in eine eigene,
anfangs leere Quelle (APFS-Klon der groessten Mediendatei plus 1 MiB, also neu und kein Doppel); der Beobachter
liest sie nach seiner Ruhezeit gedrosselt ein, dann einmal `GET /quellen/{id}/befunde` je Quelle und ein Scan der
neuen Quelle mit `pruefsummen` (SHA-256 durch die Lesebremse, am Ende der Last abgebrochen). Danach `--leerlauf` Minuten ohne Abrufe (der Server leert seine
Zwischenspeicher nach 5 min), dann der Bericht `<bericht>.md` und `<bericht>.json`.

Nur Standardbibliothek. Immer mit Zeitgrenze aufrufen, z. B. fuer 30 + 6 Minuten:

    scripts/zeitgrenze 2700 python3 -I scripts/soak-test.py --server .build/release/cinevia-server \\
        --medien ~/Testdaten/filme --medien pruefen/testmedien --bericht pruefen/berichte/soak-lokal

Exit 0, wenn alle Abrufe gingen und die Zwischenspeicher nach dem Leerlauf leer sind (ausser `hls_index`, der bleibt); 1 sonst (Grund im
Bericht). Die Grenze von 256 MB RSS gilt fuer Linux (musl); auf macOS zeigt RSS den Cache des Allokators,
dort zaehlt `filmhort_speicher_heap_bytes`.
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

p = argparse.ArgumentParser(description="Soak-Test des Servers")
p.add_argument("--server", required=True, help="Programm cinevia-server")
p.add_argument("--medien", action="append", default=[], help="Ordner mit echten Medien (mehrfach)")
p.add_argument("--minuten", type=float, default=30)
p.add_argument("--leerlauf", type=float, default=6, help="Minuten ohne Abrufe am Ende")
p.add_argument("--takt", type=float, default=30, help="Sekunden zwischen zwei Metrik-Abrufen")
p.add_argument("--mbit", type=float, default=40, help="Datenrate je Range-Stream")
p.add_argument("--hls", type=int, default=2, help="gleichzeitige HLS-Clients (0: keine)")
p.add_argument("--filme", type=int, default=9000, help="synthetische Filme (dazu 50 Serien mit je 20 Folgen)")
p.add_argument("--grenze-mb", type=float, default=256, help="Obergrenze RSS (Linux)")
p.add_argument("--port", type=int, default=0)
p.add_argument("--bericht", required=True, help="Pfad ohne Endung")
p.add_argument("--neue-datei", type=float, default=3, help="Minute der Last fuer die neue Datei (0: keine)")
p.add_argument("--behalten", action="store_true", help="Arbeitsordner nicht loeschen")
a = p.parse_args()

arbeit = tempfile.mkdtemp(prefix="filmhort-soak-")
daten, synth = os.path.join(arbeit, "daten"), os.path.join(arbeit, "katalog")
neu = os.path.join(arbeit, "neu")
os.makedirs(daten)
os.makedirs(neu)
port = a.port
if not port:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
basis = "https://127.0.0.1:%d/api/v1" % port
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
woerter = ["Schatten", "Nacht", "Stadt", "Reise", "Meer", "Licht", "Winter", "Feuer", "Spiegel", "Garten",
           "Zeit", "Traum", "Wolf", "Stern", "Bruecke", "Insel"]


def log(*t):
    print(time.strftime("%H:%M:%S"), *t, flush=True)


def katalog_anlegen():
    """Wie LasttestTests.quelle: Filme in Ordnern zu 500, Serien mit Folgen, je Datei eigene Groesse."""
    for i in range(a.filme):
        o = os.path.join(synth, "filme", str(i // 500))
        if i % 500 == 0:
            os.makedirs(o, exist_ok=True)
        n = "%s %s %d (%d).mkv" % (woerter[i % 16], woerter[(i // 7) % 16], i, 1950 + i % 75)
        with open(os.path.join(o, n), "wb") as f:
            f.truncate(1000 + i)
    for s in range(50):
        o = os.path.join(synth, "serien", "Serie %d" % s)
        os.makedirs(o, exist_ok=True)
        for f in range(20):
            n = "Serie %d - S%02dE%02d - Folge %d.mkv" % (s, f // 10 + 1, f % 10 + 1, f + 1)
            with open(os.path.join(o, n), "wb") as d:
                d.truncate(100000 + s * 100 + f)


token = None


def holen(pfad, kopf=None, roh=False, zeit=60):
    r = urllib.request.Request(basis + pfad, headers=dict({"Authorization": "Bearer " + token}, **(kopf or {})))
    x = urllib.request.urlopen(r, context=ctx, timeout=zeit)
    if roh:
        return x   # der Aufrufer liest und schliesst
    with x:
        return x.status, dict(x.headers), x.read()


def json_holen(pfad):
    return json.loads(holen(pfad)[2])


def senden(methode, pfad, daten=None):
    r = urllib.request.Request(basis + pfad, method=methode, data=None if daten is None else json.dumps(daten).encode(),
                               headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    with urllib.request.urlopen(r, context=ctx, timeout=60) as x:
        b = x.read()
        return x.status, json.loads(b) if b else None


ende_last = 0.0
stop = threading.Event()
sperre = threading.Lock()
zaehler = {"stream_bytes": 0, "stream_anfragen": 0, "hls_segmente": 0, "hls_bytes": 0, "untertitel": 0, "pngs": 0, "wird_gelesen": 0, "katalog": 0, "fehler": 0}
fehler = []


def zaehle(k, n=1):
    with sperre:
        zaehler[k] += n


def fehlschlag(was, e):
    with sperre:
        zaehler["fehler"] += 1
        if len(fehler) < 50:
            fehler.append("%s %s: %s" % (time.strftime("%H:%M:%S"), was, e))


def strom(datei, groesse, start):
    """Range-Anfragen zu 16 MiB, gelesen in 256-KiB-Stuecken mit der Datenrate eines Abspielers."""
    rate = a.mbit * 1e6 / 8
    von = start % max(1, groesse)
    while not stop.is_set() and time.time() < ende_last:
        bis = min(groesse, von + (16 << 20)) - 1
        try:
            t0, n = time.time(), 0
            x = holen("/dateien/%s/stream" % datei, {"Range": "bytes=%d-%d" % (von, bis)}, roh=True)
            with x:
                while not stop.is_set():
                    b = x.read(256 << 10)
                    if not b:
                        break
                    n += len(b)
                    warte = t0 + n / rate - time.time()
                    if warte > 0:
                        time.sleep(warte)
            zaehle("stream_bytes", n)
            zaehle("stream_anfragen")
            von = bis + 1 if bis + 1 < groesse else 0
        except Exception as e:
            fehlschlag("stream %s" % datei, e)
            time.sleep(2)


def lesen_mit_rate(x, rate):
    """Antwort in 256-KiB-Stuecken lesen, nicht schneller als `rate` Bytes/s (wie ein Abspieler)."""
    t0, n = time.time(), 0
    while not stop.is_set():
        b = x.read(256 << 10)
        if not b:
            break
        n += len(b)
        warte = t0 + n / rate - time.time()
        if warte > 0:
            time.sleep(warte)
    return n


def hls_playlist(datei, name):
    st, kopf, b = holen("/dateien/%s/hls/%s" % (datei, name), zeit=300)
    return [z for z in b.decode().splitlines() if z and not z.startswith("#")]


def hls(datei):
    """Ein HLS-Client: Video und die erste Tonspur Segment fuer Segment, am Ende von vorn."""
    rate = a.mbit * 1e6 / 8
    while not stop.is_set() and time.time() < ende_last:
        try:
            master = holen("/dateien/%s/hls/master.m3u8" % datei, zeit=300)[2].decode()
            ton = [z.split('URI="')[1].split('"')[0] for z in master.splitlines() if z.startswith("#EXT-X-MEDIA:TYPE=AUDIO")]
            video = hls_playlist(datei, "v.m3u8")
            audio = hls_playlist(datei, ton[0]) if ton else []
            for n, v in enumerate(video):
                if stop.is_set() or time.time() >= ende_last:
                    break
                for name in [v] + ([audio[n]] if n < len(audio) else []):
                    with holen("/dateien/%s/hls/%s" % (datei, name), roh=True, zeit=300) as x:
                        zaehle("hls_bytes", lesen_mit_rate(x, rate))
                    zaehle("hls_segmente")
        except Exception as e:
            fehlschlag("hls %s" % datei, e)
            time.sleep(2)


def untertitel(spuren):
    i = 0
    while not stop.is_set() and time.time() < ende_last and spuren:
        datei, spur, formate = spuren[i % len(spuren)]
        i += 1
        try:
            if "bilder" in formate:
                for _ in range(60):   # 503 untertitel_wird_gelesen: Retry-After abwarten
                    try:
                        st, kopf, b = holen("/dateien/%s/untertitel/%d?format=bilder" % (datei, spur), zeit=120)
                        break
                    except urllib.error.HTTPError as f:
                        if f.code != 503:
                            raise
                        zaehle("wird_gelesen")
                        time.sleep(min(30, int(f.headers.get("Retry-After", "5"))))
                else:
                    raise RuntimeError("Zeitplan nach 60 Versuchen nicht fertig")
                e = json.loads(b)["eintraege"]
                zaehle("untertitel")
                for x in random.sample(e, min(2, len(e))):
                    holen("/dateien/%s/untertitel/%d/bilder/%d" % (datei, spur, x["nummer"]))
                    zaehle("pngs")
            elif "webvtt" in formate:
                holen("/dateien/%s/untertitel/%d?format=webvtt" % (datei, spur), zeit=120)
                zaehle("untertitel")
        except Exception as e:
            fehlschlag("untertitel %s/%d" % (datei, spur), e)
        stop.wait(5)


def katalog():
    weiter = ""
    while not stop.is_set() and time.time() < ende_last:
        try:
            if random.random() < 0.2:
                holen("/titel?limit=50&suche=" + urllib.parse.quote(random.choice(woerter)))
            else:   # Seite fuer Seite durch den Katalog, am Ende von vorn
                j = json.loads(holen("/titel?limit=100" + weiter)[2])
                weiter = "&nach=" + urllib.parse.quote(j["weiter"]) if j.get("weiter") else ""
            zaehle("katalog")
        except urllib.error.HTTPError as f:
            if f.code != 429:
                fehlschlag("katalog", f)
        except Exception as e:
            fehlschlag("katalog", e)
        stop.wait(2)


def metriken():
    t = holen("/metrics")[2].decode()
    w = {}
    for z in t.splitlines():
        if z.startswith("#") or " " not in z:
            continue
        k, v = z.rsplit(" ", 1)
        if k.startswith(("filmhort_speicher_", "filmhort_einlesen_", "filmhort_hintergrund_")) or k in ("filmhort_streams_laufend", "filmhort_katalog_titel", "filmhort_gesendet_bytes_total"):
            try:
                w[k] = float(v)
            except ValueError:
                pass
    return w


reihe = []


def messen(phase, beginn):
    try:
        w = metriken()
    except Exception as e:
        fehlschlag("metrics", e)
        return
    with sperre:
        z = dict(zaehler)
    reihe.append({"sekunde": round(time.time() - beginn), "phase": phase, "werte": w, "zaehler": z})
    mb = lambda k: w.get(k, 0) / 1e6
    log("%-9s RSS %.0f MB, anonym %.0f, heap %.0f, Untertitelspuren %.1f MB (%d), HLS-Segmente %.1f MB (%d), Streams %d, Fehler %d" % (
        phase, mb("filmhort_speicher_rss_bytes"), mb("filmhort_speicher_anonym_bytes"), mb("filmhort_speicher_heap_bytes"),
        mb('filmhort_speicher_zwischenspeicher_bytes{speicher="untertitel_spuren"}'),
        w.get('filmhort_speicher_zwischenspeicher_eintraege{speicher="untertitel_spuren"}', 0),
        mb('filmhort_speicher_zwischenspeicher_bytes{speicher="hls_segmente"}'),
        w.get('filmhort_speicher_zwischenspeicher_eintraege{speicher="hls_segmente"}', 0),
        w.get("filmhort_streams_laufend", 0), z["fehler"]))


neu_info = {}


def groesste_mediendatei():
    """Groesste Videodatei der Medienordner (auf Linux hoechstens 2 GB, dort kopiert statt geklont)."""
    beste = None
    for m in a.medien:
        for wurzel, _, namen in os.walk(os.path.expanduser(m)):
            for n in namen:
                if os.path.splitext(n)[1].lower() not in (".mkv", ".mp4", ".m2ts", ".img", ".iso"):
                    continue
                g = os.path.getsize(os.path.join(wurzel, n))
                if platform.system() != "Darwin" and g > 2e9:
                    continue
                if not beste or g > beste[1]:
                    beste = (os.path.join(wurzel, n), g)
    return beste


def neue_datei_ablauf(quelle_neu, quellen_ids):
    """Neue Datei in die leere Quelle, warten bis der Beobachter sie eingelesen hat, Befunde, Pruefsummen-Scan."""
    if stop.wait(a.neue_datei * 60):
        return
    try:
        b = groesste_mediendatei()
        if not b:
            raise RuntimeError("keine Mediendatei zum Kopieren")
        ziel = os.path.join(neu, "Neu im Soak (2026)" + os.path.splitext(b[0])[1])
        if platform.system() == "Darwin":
            subprocess.run(["cp", "-c", b[0], ziel], check=True)   # APFS-Klon: kein Platz, keine Lesezeit
        else:
            shutil.copyfile(b[0], ziel)
        with open(ziel, "ab") as f:
            f.write(os.urandom(1 << 20))   # andere Groesse und anderes letztes MiB: neue Kopfsumme, kein Doppel
        t0 = time.time()
        neu_info.update(quelle=os.path.basename(b[0]), groesse=os.path.getsize(ziel), gelegt=time.strftime("%H:%M:%S"))
        log("neue Datei %s (%.1f GB, Klon von %s)" % (os.path.basename(ziel), neu_info["groesse"] / 1e9, neu_info["quelle"]))
        while not stop.is_set():
            j = json_holen("/quellen/%s/inhalt?limit=10" % quelle_neu)
            ids = [d for e in j["eintraege"] for d in (e.get("datei_ids") or [])]
            if ids:
                neu_info.update(datei=ids[0], eingelesen_s=round(time.time() - t0))
                log("neue Datei im Katalog nach %d s: %s" % (neu_info["eingelesen_s"], ids[0]))
                break
            if time.time() - t0 > 300:
                raise RuntimeError("neue Datei nach 5 min nicht im Katalog")
            stop.wait(5)
        befunde = []
        for q in quellen_ids:
            t1 = time.time()
            j = json_holen("/quellen/%s/befunde" % q)
            befunde.append("%s: %d Befunde (%d abbild_fehlt, %d sidecar_verwaist) in %d ms" % (
                q, len(j["befunde"]), j["abbild_fehlt"], j["sidecar_verwaist"], (time.time() - t1) * 1000))
        neu_info["befunde"] = befunde
        log("Befunde: " + "; ".join(befunde))
        st, auf = senden("POST", "/quellen/%s/scannen" % quelle_neu, {"pruefsummen": True})
        neu_info.update(scan=auf["id"], scan_beginn=time.time())
        log("Scan mit Pruefsummen: %s (%d)" % (auf["id"], st))
    except Exception as e:
        fehlschlag("neue Datei", e)


def scan_beenden():
    """Am Ende der Last: Stand des Pruefsummen-Scans festhalten, laufenden Scan abbrechen."""
    if "scan" not in neu_info:
        return
    try:
        j = json_holen("/auftraege/%s" % neu_info["scan"])
        neu_info.update(scan_status=j["status"], scan_fortschritt=j.get("fortschritt"), scan_meldung=j.get("meldung"),
                        scan_sekunden=round(time.time() - neu_info["scan_beginn"]))
        if j["status"] in ("wartet", "laeuft"):
            senden("DELETE", "/auftraege/%s" % neu_info["scan"])
            neu_info["scan_abgebrochen"] = True
        log("Scan %s: %s, %s" % (neu_info["scan"], j["status"], j.get("meldung")))
    except Exception as e:
        fehlschlag("scan beenden", e)


server = None
ergebnis = 1
try:
    log("Arbeitsordner", arbeit)
    katalog_anlegen()
    with open(os.path.join(daten, "konfiguration.json"), "w") as f:
        json.dump({"abgleich": False, "sidecars": False, "bonjour": False, "anfragenJeSekunde": 0}, f)
    aus = subprocess.run([a.server, "token", "anlegen", "--daten", daten, "--name", "soak", "--rechte", "lesen,abspielen,messen,verwalten,pflegen"],
                         capture_output=True, text=True, check=True).stdout.split()
    token = aus[-1]
    quellen = sum((["--quelle", os.path.abspath(os.path.expanduser(m))] for m in a.medien), ["--quelle", synth])
    if a.neue_datei > 0:
        quellen += ["--quelle", neu]
    serverlog = open(os.path.join(arbeit, "server.log"), "w")
    server = subprocess.Popen([a.server, "starten", "--daten", daten, "--port", str(port), "--ohne-bonjour"] + quellen,
                              stdout=serverlog, stderr=subprocess.STDOUT)
    beginn = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("Server beendet (Log %s)" % os.path.join(arbeit, "server.log"))
        try:
            g = json.loads(urllib.request.urlopen(basis + "/gesundheit", context=ctx, timeout=5).read())
            if g.get("katalog_bereit"):
                break
        except Exception:
            pass
        if time.time() - beginn > 900:
            raise RuntimeError("Katalog nach 15 min nicht bereit")
        time.sleep(2)
    einlesen = time.time() - beginn
    log("Katalog bereit nach %.0f s" % einlesen)

    # Medien: Dateien der echten Quellen, groesste zuerst; Untertitelspuren mit Format
    dateien = []
    alle_quellen = json_holen("/quellen")["eintraege"]
    quelle_neu = next((q["id"] for q in alle_quellen if os.path.realpath(q.get("wurzel") or "") == os.path.realpath(neu)), None)
    for q in alle_quellen:
        if os.path.realpath(q.get("wurzel") or "") in (os.path.realpath(synth), os.path.realpath(neu)):
            continue
        for art in ("video", "abbild"):
            weiter = ""
            while True:
                j = json_holen("/quellen/%s/inhalt?medienart=%s&limit=500%s" % (q["id"], art, weiter))
                for e in j["eintraege"]:
                    for d in e.get("datei_ids") or []:
                        dateien.append((d, e.get("groesse", 0)))
                if not j.get("weiter"):
                    break
                weiter = "&nach=" + urllib.parse.quote(j["weiter"])
    dateien.sort(key=lambda x: -x[1])
    spuren = []
    for d, _ in dateien:
        try:
            for s in json_holen("/dateien/%s/untertitel" % d).get("eintraege", []):
                spuren.append((d, s["spur"], s.get("angeboten", [])))
        except urllib.error.HTTPError:
            pass
    if len(dateien) < 2:
        raise RuntimeError("zu wenige Mediendateien fuer zwei Streams: %d" % len(dateien))
    log("%d Mediendateien, %d Untertitelspuren (%d mit Bildern)" % (len(dateien), len(spuren), sum("bilder" in s[2] for s in spuren)))
    # HLS: die groessten Dateien, die der Server umpacken kann (Master-Playlist 200)
    hls_dateien = []
    for d, _ in dateien:
        if len(hls_dateien) >= a.hls:
            break
        try:
            if holen("/dateien/%s/hls/master.m3u8" % d, zeit=300)[0] == 200:
                hls_dateien.append(d)
        except urllib.error.HTTPError:
            pass
    if len(hls_dateien) < a.hls:
        raise RuntimeError("nur %d von %d Dateien fuer HLS" % (len(hls_dateien), a.hls))
    log("HLS: %s" % ", ".join(hls_dateien))

    messen("start", beginn)
    ende_last = time.time() + a.minuten * 60
    faeden = [threading.Thread(target=strom, args=(dateien[0][0], dateien[0][1], 1 << 30), daemon=True),
              threading.Thread(target=strom, args=(dateien[1][0], dateien[1][1], 0), daemon=True),
              threading.Thread(target=untertitel, args=(spuren,), daemon=True),
              threading.Thread(target=katalog, daemon=True)] + [
              threading.Thread(target=hls, args=(d,), daemon=True) for d in hls_dateien]
    if a.neue_datei > 0 and quelle_neu:
        faeden.append(threading.Thread(target=neue_datei_ablauf, args=(quelle_neu, [q["id"] for q in alle_quellen]), daemon=True))
    for f in faeden:
        f.start()
    while time.time() < ende_last:
        time.sleep(min(a.takt, max(0.1, ende_last - time.time())))
        messen("last", beginn)
    scan_beenden()
    stop.set()
    for f in faeden:
        f.join(timeout=90)
    ende_leerlauf = time.time() + a.leerlauf * 60
    while time.time() < ende_leerlauf:
        time.sleep(min(a.takt, max(0.1, ende_leerlauf - time.time())))
        messen("leerlauf", beginn)

    # Auswertung
    def w(i, k):
        return reihe[i]["werte"].get(k, 0)
    namen = sorted({k.split('"')[1] for r in reihe for k in r["werte"] if k.startswith("filmhort_speicher_zwischenspeicher_bytes{")})
    letzte = reihe[-1]["werte"]
    # hls_index bleibt seit Server-Sitzung 45 ueber den Leerlauf (wenige KB je Datei, spart den Neubau beim Start)
    rest = {n: letzte.get('filmhort_speicher_zwischenspeicher_eintraege{speicher="%s"}' % n, 0) for n in namen if n != "hls_index"}
    linux = platform.system() == "Linux"
    rss_max = max(r["werte"].get("filmhort_speicher_rss_bytes", 0) for r in reihe)
    gruende = []
    if zaehler["fehler"]:
        gruende.append("%d Abrufe fehlgeschlagen" % zaehler["fehler"])
    if a.leerlauf >= 6 and any(rest.values()):
        gruende.append("nach dem Leerlauf nicht leer: " + ", ".join(n for n, v in rest.items() if v))
    if linux and rss_max > a.grenze_mb * 1e6:
        gruende.append("RSS %.0f MB ueber %.0f MB" % (rss_max / 1e6, a.grenze_mb))
    # Lesebremse: Hintergrund-Lesen waehrend der Last (Pruefsummen-Scan neben den Streams)
    hg = lambda r, art: r["werte"].get('filmhort_hintergrund_gelesen_bytes_total{art="%s"}' % art, 0)
    gew = lambda r: r["werte"].get("filmhort_hintergrund_gewartet_sekunden_total", 0)
    last = [r for r in reihe if r["phase"] == "last"]
    bremse = {}
    if "scan_beginn" in neu_info and last:
        ab = neu_info["scan_beginn"] - beginn
        im_scan = [r for r in last if r["sekunde"] >= ab]
        if len(im_scan) >= 2:
            s0, s1 = im_scan[0], im_scan[-1]
            dauer = max(1, s1["sekunde"] - s0["sekunde"])
            bremse = {"sekunden": dauer, "pruefsumme_mib_s": (hg(s1, "pruefsumme") - hg(s0, "pruefsumme")) / dauer / 2**20,
                      "gewartet_s": gew(s1) - gew(s0)}
    if a.neue_datei > 0:
        if "eingelesen_s" not in neu_info:
            gruende.append("neue Datei nicht eingelesen")
        if "scan" in neu_info and gew(reihe[-1]) == 0:
            gruende.append("Lesebremse nicht sichtbar (gewartet 0 s)")
        if bremse and bremse["pruefsumme_mib_s"] > 8 * 1.1:
            gruende.append("Pruefsummen neben dem Stream mit %.1f MiB/s (Grenze 8)" % bremse["pruefsumme_mib_s"])
    try:
        gedrosselt = [z.strip() for z in open(os.path.join(arbeit, "server.log"), errors="replace")
                      if "Einlesen gedrosselt" in z or "Pruefsumme" in z or "Sicherung wartet" in z]
    except OSError:
        gedrosselt = []
    ergebnis = 0 if not gruende else 1

    mb = lambda v: "%.1f" % (v / 1e6)
    z = [
        "# Soak-Test (%s)" % time.strftime("%Y-%m-%d %H:%M"),
        "",
        "| | |", "|---|---|",
        "| Server | `%s` (%s %s) |" % (a.server, platform.system(), platform.machine()),
        "| Katalog | %d Titel (%d synthetisch), Einlesen %.0f s |" % (letzte.get("filmhort_katalog_titel", 0), a.filme + 1000, einlesen),
        "| Last | %.0f min: zwei Range-Streams und %d HLS-Clients je %.0f Mbit/s, Untertitel alle 5 s, Katalog alle 2 s; dann %.0f min Leerlauf |" % (
            a.minuten, a.hls, a.mbit, a.leerlauf),
        "| HLS | %s: %d Segmente, %.0f MB |" % (", ".join("`%s`" % d for d in hls_dateien) or "-", zaehler["hls_segmente"], zaehler["hls_bytes"] / 1e6),
        "| Medien | %d Dateien, %d Untertitelspuren; Streams `%s`, `%s` |" % (len(dateien), len(spuren), dateien[0][0], dateien[1][0]),
        "| Abrufe | %d Range (%.0f MB), %d Zeitplaene, %d PNG, %dx 503 abgewartet, %d Katalog, **%d Fehler** |" % (
            zaehler["stream_anfragen"], zaehler["stream_bytes"] / 1e6, zaehler["untertitel"], zaehler["pngs"], zaehler["wird_gelesen"],
            zaehler["katalog"], zaehler["fehler"]),
        "| Neue Datei | %s |" % (("`%s` (%.1f GB, Klon) um %s, im Katalog nach %s s (`%s`)" % (
            neu_info.get("quelle"), neu_info.get("groesse", 0) / 1e9, neu_info.get("gelegt"), neu_info.get("eingelesen_s", "-"),
            neu_info.get("datei", "-"))) if neu_info else "-"),
        "| Befunde | %s |" % ("; ".join(neu_info.get("befunde", [])) or "-"),
        "| Pruefsummen-Scan | %s |" % (("`%s` %s s unter Last, %s (%s)%s" % (neu_info["scan"], neu_info.get("scan_sekunden"), neu_info.get("scan_status"),
            neu_info.get("scan_meldung"), ", abgebrochen" if neu_info.get("scan_abgebrochen") else "")) if "scan" in neu_info else "-"),
        "| Lesebremse | %s |" % (("Pruefsumme neben der Last %.2f MiB/s ueber %d s, gewartet %.0f s; gesamt: Technik %s MB, Kopfsumme %s MB, Pruefsumme %s MB, gewartet %.0f s" % (
            bremse["pruefsumme_mib_s"], bremse["sekunden"], bremse["gewartet_s"], mb(hg(reihe[-1], "technik")), mb(hg(reihe[-1], "kopfsumme")),
            mb(hg(reihe[-1], "pruefsumme")), gew(reihe[-1]))) if bremse else "-"),
        "| Ergebnis | **%s** |" % ("bestanden" if not gruende else "nicht bestanden: " + "; ".join(gruende)),
        "",
        "## Verlauf (MB)",
        "",
        "| s | Phase | RSS | anonym | LazyFree | Heap | SQLite | " + " | ".join(namen) + " | Streams | Hintergrund | gewartet s | Einlesen |",
        "|---|---|---|---|---|---|---|" + "---|" * len(namen) + "---|---|---|---|",
    ]
    for i, r in enumerate(reihe):
        z.append("| %d | %s | %s | %s | %s | %s | %s | %s | %d | %s | %.0f | %d |" % (
            r["sekunde"], r["phase"], mb(w(i, "filmhort_speicher_rss_bytes")), mb(w(i, "filmhort_speicher_anonym_bytes")),
            mb(w(i, "filmhort_speicher_lazyfree_bytes")), mb(w(i, "filmhort_speicher_heap_bytes")), mb(w(i, "filmhort_speicher_sqlite_bytes")),
            " | ".join(mb(w(i, 'filmhort_speicher_zwischenspeicher_bytes{speicher="%s"}' % n)) for n in namen),
            w(i, "filmhort_streams_laufend"), mb(sum(hg(r, x) for x in ("technik", "kopfsumme", "pruefsumme"))), gew(r),
            w(i, "filmhort_einlesen_laeufe_total")))
    z += ["", "## Zusammenfassung", "",
          "- RSS hoechstens %s MB, am Ende %s MB; Spitze laut Server %s MB (Linux VmHWM)." % (
              mb(rss_max), mb(letzte.get("filmhort_speicher_rss_bytes", 0)), mb(letzte.get("filmhort_speicher_rss_spitze_bytes", 0))),
          "- Heap (macOS, lebende Bytes) hoechstens %s MB (an den Messpunkten), am Ende %s MB." % (
              mb(max(r["werte"].get("filmhort_speicher_heap_bytes", 0) for r in reihe)), mb(letzte.get("filmhort_speicher_heap_bytes", 0))),
          "- Zwischenspeicher am Ende: " + ", ".join("%s %d" % (n, v) for n, v in rest.items()) + " Eintraege.",
          "- Ablage der Untertitel auf der Platte: %s MB." % mb(letzte.get('filmhort_speicher_ablage_bytes{ablage="untertitel"}', 0))]
    if gedrosselt:
        z += ["", "## Log (Lesebremse, Pruefsummen, Sicherung)", ""] + ["- `%s`" % g[:200] for g in gedrosselt[:20]]
    if fehler:
        z += ["", "## Fehler (erste %d)" % len(fehler), ""] + ["- " + f for f in fehler]
    os.makedirs(os.path.dirname(os.path.abspath(a.bericht)), exist_ok=True)
    with open(a.bericht + ".md", "w") as f:
        f.write("\n".join(z))
        f.write("\n")
    with open(a.bericht + ".json", "w") as f:
        json.dump({"zaehler": zaehler, "fehler": fehler, "reihe": reihe, "gruende": gruende, "einlesen_s": einlesen,
                   "neue_datei": {k: v for k, v in neu_info.items() if k != "scan_beginn"}, "lesebremse": bremse, "log": gedrosselt}, f, indent=1)
    log("Bericht %s.md: %s" % (a.bericht, "bestanden" if not gruende else "; ".join(gruende)))
except Exception as e:
    log("abgebrochen:", e)
    ergebnis = 1
finally:
    stop.set()
    if server and server.poll() is None:
        server.terminate()
        try:
            server.wait(20)
        except subprocess.TimeoutExpired:
            server.kill()
    if a.behalten:
        log("Arbeitsordner bleibt:", arbeit)
    else:
        shutil.rmtree(arbeit, ignore_errors=True)
sys.exit(ergebnis)
