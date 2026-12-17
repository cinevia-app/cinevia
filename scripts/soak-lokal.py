"""Soak lokal (Server-Sitzung 49, Auftrag 43 Punkt 3): Vorarbeit fuer die Owner-Entscheidung "Soak am Pi".

Startet den Server (Release-Bau) mit eigenem Datenverzeichnis auf den Quellen `--medien` und einer leeren
Wegwerf-Quelle, ohne TLS auf 127.0.0.1, und laesst fuer `--minuten` laufen, was ein Haushalt tut:

  - zwei HLS-Clients im Wechsel, je mit eigenem Token (wie zwei Geraete): Start (Master, Playlists, Video- und Tonsegmente mit `--mbit`), `--hls-dauer`
    Sekunden schauen, Stopp, `--hls-pause` Sekunden Pause (laenger als die 20 s, nach denen ein Stream als beendet
    gilt), dann der naechste Titel; die beiden Clients versetzt, damit Anlaeufe auch gegen einen laufenden Stream fallen;
  - alle `--einlesen-takt` Minuten ein Einlesen durch den Beobachter: eine Datei in der Wegwerf-Quelle anlegen, warten,
    bis sie im Katalog steht, wieder entfernen, warten, bis sie weg ist (der Beobachter liest nach 60 s Ruhe ein);
  - eine Sicherung mit Pruefung (S75): ab `--sicherung-minute` eine gemeinsame Spielpause (beide Clients beenden ihren
    Titel; die Sicherung wartet, solange ein Stream laeuft), dann `sicherung_taeglich` per `PATCH /einstellungen` auf
    die naechste volle Minute, warten auf `sicherung_letzte` und `sicherung_geprueft` (Ergebnis `ok`), Pause vorbei;
  - kuenstliche fremde Last in den Fenstern `--last` ("von-bis" in Minuten, mehrere mit Komma): `--last-cpu`
    Rechenprozesse und ein Schreiber, der eine Datei im Arbeitsordner immer wieder schreibt und mit fsync auf die Platte
    zwingt (CPU und E/A wie in HintergrundarbeitTests, dort nur gerechnet);
  - die letzten `--ruhe` Minuten nichts als die Messung.

Alle `--takt` Sekunden `GET /metrics` und vom Betriebssystem RSS, Threads und offene Dateien des Servers in
`<bericht>.csv`; am Ende `<bericht>.md` mit Verlauf (RSS Anfang nach dem Einschwingen, Ende, Spitze; Threads; offene
Dateien; Fehler im Log; Haenger). Ein Haenger ist eine Anfrage, die laenger als `--haenger` Sekunden brauchte, oder ein
Takt, in dem `/metrics` nicht antwortete.

Nur Standardbibliothek, nichts am Pi (dort nur mit dem Owner). Aufruf ueber scripts/soak-lokal.sh, immer mit Zeitgrenze:

    scripts/zeitgrenze 2100 scripts/soak-lokal.sh --medien ~/Testdaten/filme --medien pruefen/testmedien \\
        --bericht pruefen/berichte/lokal-soak-30min

Exit 0, wenn keine Abrufe fehlschlugen, kein Haenger auftrat, die Sicherung geprueft `ok` ist, jedes Einlesen kam
und RSS nach dem Einschwingen um hoechstens `--wachstum-mb` wuchs; 1 sonst (Grund im Bericht). Auf macOS zeigt RSS
auch den Zwischenspeicher des Allokators; dort steht `filmhort_speicher_heap_bytes` mit im Bericht.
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

p = argparse.ArgumentParser(description="Soak lokal")
p.add_argument("--server", required=True, help="Programm cinevia-server (Release-Bau)")
p.add_argument("--medien", action="append", default=[], help="Ordner mit echten Medien (mehrfach), nur gelesen")
p.add_argument("--minuten", type=float, default=30)
p.add_argument("--takt", type=float, default=30, help="Sekunden zwischen zwei Messungen")
p.add_argument("--mbit", type=float, default=20, help="Datenrate je HLS-Client")
p.add_argument("--hls-dauer", type=float, default=120, help="Sekunden je Titel")
p.add_argument("--hls-pause", type=float, default=30, help="Sekunden Pause zwischen zwei Titeln")
p.add_argument("--einlesen-takt", type=float, default=5, help="Minuten zwischen zwei Einlese-Runden (0: keine)")
p.add_argument("--sicherung-minute", type=float, default=12, help="ab dieser Minute Spielpause und Sicherung (negativ: keine)")
p.add_argument("--last", default="7-10,19-22", help="Fenster mit fremder Last in Minuten, z. B. 7-10,19-22 (leer: keine)")
p.add_argument("--last-cpu", type=int, default=2, help="Rechenprozesse je Lastfenster")
p.add_argument("--ruhe", type=float, default=3, help="Minuten am Ende ohne Abrufe")
p.add_argument("--einschwingen", type=float, default=5, help="Minute, ab der Wachstum zaehlt")
p.add_argument("--wachstum-mb", type=float, default=20)
p.add_argument("--haenger", type=float, default=30, help="Sekunden, ab denen eine Anfrage als Haenger zaehlt")
p.add_argument("--bericht", required=True, help="Pfad ohne Endung")
p.add_argument("--behalten", action="store_true", help="Arbeitsordner nicht loeschen")
a = p.parse_args()

arbeit = tempfile.mkdtemp(prefix="filmhort-soak-lokal-")
daten, wegwerf = os.path.join(arbeit, "daten"), os.path.join(arbeit, "wegwerf")
os.makedirs(daten)
os.makedirs(wegwerf)
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
basis = "http://127.0.0.1:%d/api/v1" % port
token = None
stop = threading.Event()
sperre = threading.Lock()
fehler, haenger, ereignisse = [], [], []
zaehler = {"hls_segmente": 0, "hls_bytes": 0, "hls_starts": 0, "einlesen_runden": 0}
laengste = {"name": "", "sekunden": 0.0}
beginn = 0.0


def jetzt():
    return time.strftime("%H:%M:%S")


def minute():
    return (time.time() - beginn) / 60 if beginn else 0.0


def log(*t):
    print(jetzt(), "%5.1f" % minute(), *t, flush=True)


def vermerk(text):
    with sperre:
        ereignisse.append((jetzt(), round(minute(), 1), text))
    log(text)


def fehlschlag(was, e):
    with sperre:
        fehler.append((jetzt(), round(minute(), 1), was, str(e)[:300]))
    log("FEHLER", was, e)


def anfrage(pfad, methode="GET", daten=None, zeit=120, roh=False, mit=None):
    r = urllib.request.Request(basis + pfad, method=methode, data=None if daten is None else json.dumps(daten).encode(),
                               headers={"Authorization": "Bearer " + (mit or token), "Content-Type": "application/json"})
    t = time.time()
    x = urllib.request.urlopen(r, timeout=zeit)
    if roh:
        return x
    with x:
        b = x.read()
    d = time.time() - t
    if d > a.haenger:
        with sperre:
            haenger.append((jetzt(), round(minute(), 1), "%s %s" % (methode, pfad), round(d, 1)))
    return x.status, b


def json_holen(pfad):
    return json.loads(anfrage(pfad)[1])


# MARK: HLS

def hls_titel():
    """Dateien, die der Server als HLS umpacken kann (Master 200), groesste zuerst."""
    kandidaten = []
    for q in json_holen("/quellen")["eintraege"]:
        if os.path.realpath(q.get("wurzel") or "") == os.path.realpath(wegwerf):
            continue
        for art in ("video", "abbild"):
            weiter = ""
            while True:
                j = json_holen("/quellen/%s/inhalt?medienart=%s&limit=500%s" % (q["id"], art, weiter))
                for e in j["eintraege"]:
                    for d in e.get("datei_ids") or []:
                        kandidaten.append((d, e.get("groesse", 0), e.get("pfad") or e.get("name") or d))
                if not j.get("weiter"):
                    break
                weiter = "&nach=" + urllib.parse.quote(j["weiter"])
    kandidaten.sort(key=lambda x: -x[1])
    gut = []
    for d, g, name in kandidaten:
        try:
            if anfrage("/dateien/%s/hls/master.m3u8" % d, zeit=300)[0] == 200:
                gut.append((d, name))
        except urllib.error.HTTPError:
            pass
        if len(gut) >= 8:
            break
    return gut


def playlist(datei, name, mit):
    return [z for z in anfrage("/dateien/%s/hls/%s" % (datei, name), zeit=300, mit=mit)[1].decode().splitlines() if z and not z.startswith("#")]


client_token = {}   # je Client ein eigenes Token, wie zwei Geraete
spielpause = threading.Event()   # gesetzt: keine neuen Titel (Spielpause fuer die Sicherung)
ruhend = set()


def hls_client(nummer, titel, ende):
    rate = a.mbit * 1e6 / 8
    i = nummer
    if nummer:
        stop.wait(a.hls_dauer / 2)   # versetzt: der zweite beginnt, waehrend der erste laeuft
    while not stop.is_set() and time.time() < ende:
        while spielpause.is_set() and not stop.is_set():
            with sperre:
                ruhend.add(nummer)
            stop.wait(1)
        with sperre:
            ruhend.discard(nummer)
        datei, name = titel[i % len(titel)]
        i += 1
        schluss = min(ende, time.time() + a.hls_dauer)
        try:
            mit = client_token[nummer]
            master = anfrage("/dateien/%s/hls/master.m3u8" % datei, zeit=300, mit=mit)[1].decode()
            ton = [z.split('URI="')[1].split('"')[0] for z in master.splitlines() if z.startswith("#EXT-X-MEDIA:TYPE=AUDIO")]
            video = playlist(datei, "v.m3u8", mit)
            audio = playlist(datei, ton[0], mit) if ton else []
            with sperre:
                zaehler["hls_starts"] += 1
            for n, v in enumerate(video):
                if stop.is_set() or time.time() >= schluss:
                    break
                for seg in [v] + ([audio[n]] if n < len(audio) else []):
                    t = time.time()
                    with anfrage("/dateien/%s/hls/%s" % (datei, seg), zeit=300, roh=True, mit=mit) as x:
                        gelesen = 0
                        while True:
                            b = x.read(1 << 20)
                            if not b:
                                break
                            gelesen += len(b)
                            soll = t + gelesen / rate
                            if soll > time.time():
                                time.sleep(soll - time.time())
                    d = time.time() - t - gelesen / rate   # Wartezeit auf den Server, ohne die eigene Drossel
                    with sperre:
                        zaehler["hls_segmente"] += 1
                        zaehler["hls_bytes"] += gelesen
                        if d > laengste["sekunden"]:
                            laengste.update(name="%s %s" % (datei, seg), sekunden=round(d, 2))
                        if d > a.haenger:
                            haenger.append((jetzt(), round(minute(), 1), "HLS %s %s" % (datei, seg), round(d, 1)))
        except Exception as e:
            fehlschlag("hls %d %s" % (nummer, datei), e)
        stop.wait(a.hls_pause)


# MARK: Einlesen durch den Beobachter

def im_katalog(quelle, name):
    """Steht ein Titel mit `name` im Katalog? (`/quellen/{id}/inhalt` liest den Ordner selbst, nicht den Katalog.)"""
    j = json_holen("/titel?limit=20&suche=" + urllib.parse.quote(name))
    return any(name in (e.get("titel") or e.get("name") or "") for e in j["eintraege"])


def einlesen_runden(vorlage, quelle, ende):
    n = 0
    while not stop.is_set() and time.time() + 200 < ende:
        n += 1
        name = "Soak Probe %d (2026).mkv" % n
        ziel = os.path.join(wegwerf, name)
        runde = time.time()
        try:
            t = time.time()
            shutil.copyfile(vorlage, ziel + ".teil")
            os.rename(ziel + ".teil", ziel)
            while not im_katalog(quelle, "Soak Probe %d" % n):
                if time.time() - t > 240:
                    raise RuntimeError("%s nach 240 s nicht im Katalog" % name)
                stop.wait(2)
            da = time.time() - t
            os.remove(ziel)
            t = time.time()
            while im_katalog(quelle, "Soak Probe %d" % n):
                if time.time() - t > 240:
                    raise RuntimeError("%s nach 240 s nicht entfernt" % name)
                stop.wait(2)
            with sperre:
                zaehler["einlesen_runden"] += 1
            vermerk("Einlesen %d: angelegt und nach %.0f s im Katalog, entfernt und nach %.0f s weg" % (n, da, time.time() - t))
        except Exception as e:
            fehlschlag("einlesen %d" % n, e)
            try:
                os.remove(ziel)
            except OSError:
                pass
        stop.wait(max(0, runde + a.einlesen_takt * 60 - time.time()))


# MARK: Sicherung mit Pruefung

sicherung = {}


def sicherung_ablauf():
    stop.wait(a.sicherung_minute * 60)
    if stop.is_set():
        return
    try:
        # Die Sicherung wartet, solange ein Stream laeuft (richtig so); die versetzten Clients lassen ihr keine Luecke.
        # Darum eine gemeinsame Spielpause wie in der Nacht: beide beenden ihren Titel und warten.
        spielpause.set()
        vermerk("Spielpause fuer die Sicherung: die Clients beenden ihren Titel")
        while len(ruhend) < 2 and not stop.is_set():
            stop.wait(1)
        vermerk("beide Clients ruhen")
        um = (datetime.datetime.now() + datetime.timedelta(seconds=90)).replace(second=0, microsecond=0)
        hhmm = um.strftime("%H:%M")
        anfrage("/einstellungen", "PATCH", {"sicherung_taeglich": hhmm})
        vermerk("Sicherung taeglich auf %s gesetzt" % hhmm)
        t = time.time()
        while not stop.is_set():
            e = json_holen("/einstellungen")
            g = e.get("sicherung_geprueft")
            if e.get("sicherung_letzte") and g and g.get("am", "") >= um.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M"):
                sicherung.update(letzte=e["sicherung_letzte"], geprueft=g)
                vermerk("Sicherung %s, geprueft %s: %s %s" % (e["sicherung_letzte"], g.get("am"), g.get("ergebnis"), g.get("befund", "")))
                break
            if time.time() - t > 15 * 60:
                raise RuntimeError("Sicherung oder Pruefung nach 15 min nicht da (%s)" % json.dumps({k: e.get(k) for k in ("sicherung_letzte", "naechste_sicherung", "sicherung_geprueft")}))
            stop.wait(5)
    except Exception as e:
        fehlschlag("sicherung", e)
    finally:
        spielpause.clear()
        vermerk("Spielpause vorbei")


# MARK: fremde Last

def last_fenster():
    r = []
    for f in [x for x in a.last.split(",") if x.strip()]:
        von, bis = f.split("-")
        r.append((float(von), float(bis)))
    return r


def fremde_last(von, bis):
    stop.wait(von * 60)
    if stop.is_set():
        return
    prozesse = [subprocess.Popen([sys.executable, "-I", "-c", "while True: pass"]) for _ in range(a.last_cpu)]
    datei = os.path.join(arbeit, "fremdlast.bin")
    schreiber = subprocess.Popen([sys.executable, "-I", "-c",
                                  "import os,sys\nb=os.urandom(1<<20)\nwhile True:\n f=open(sys.argv[1],'wb')\n"
                                  " for i in range(256):\n  f.write(b)\n  os.fsync(f.fileno()) if i%16==15 else None\n f.close()\n",
                                  datei])
    vermerk("fremde Last an: %d Rechenprozesse, ein Schreiber mit fsync" % a.last_cpu)
    stop.wait((bis - von) * 60)
    for x in prozesse + [schreiber]:
        x.kill()
        x.wait()
    try:
        os.remove(datei)
    except OSError:
        pass
    vermerk("fremde Last aus")


# MARK: Messung

def os_werte(pid):
    """RSS (Bytes), Threads und offene Dateien vom Betriebssystem."""
    if os.path.exists("/proc/%d/status" % pid):
        st = open("/proc/%d/status" % pid).read()
        feld = lambda k: int(next(z.split()[1] for z in st.splitlines() if z.startswith(k + ":")))
        return feld("VmRSS") * 1024, feld("Threads"), len(os.listdir("/proc/%d/fd" % pid))
    rss = int(subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip() or 0) * 1024
    threads = max(0, len(subprocess.run(["ps", "-M", "-p", str(pid)], capture_output=True, text=True).stdout.splitlines()) - 1)
    dateien = max(0, len(subprocess.run(["lsof", "-n", "-P", "-p", str(pid)], capture_output=True, text=True).stdout.splitlines()) - 1)
    return rss, threads, dateien


SPALTEN = ["zeit", "minute", "phase", "rss_os_mb", "threads_os", "offene_dateien", "rss_mb", "anonym_mb", "heap_mb", "spitze_mb",
           "zwischenspeicher_mb", "zwischenspeicher_eintraege", "hls_segmente_cache_mb", "hintergrund_threads", "streams_laufend",
           "last_hoch", "last_fremd_cpu", "last_fremd_iowait", "last_iowait", "loadavg", "hls_anlauf_total", "hls_anlauf_gemessen",
           "hls_anlauf_ms_hoechstens", "hls_anlauf_langsam", "hls_vorrang_gewartet_s", "einlesen_laeufe", "metrics_ms",
           "hls_segmente", "fehler"]


def metriken():
    t = time.time()
    text = anfrage("/metrics", zeit=a.haenger)[1].decode()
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


def summe(w, praefix):
    return sum(v for k, v in w.items() if k.startswith(praefix))


def phase(m, fenster):
    teile = []
    if m >= a.minuten - a.ruhe:
        return "ruhe"
    if any(von <= m < bis for von, bis in fenster):
        teile.append("fremdlast")
    return "+".join(teile) or "last"


def zeile(pid, fenster):
    rss, threads, dateien = os_werte(pid)
    try:
        w, ms = metriken()
    except Exception as e:
        with sperre:
            haenger.append((jetzt(), round(minute(), 1), "GET /metrics: %s" % e, a.haenger))
        w, ms = {}, None
    mb = lambda v: round(v / 1048576, 1)
    with sperre:
        z = dict(zaehler)
        nf = len(fehler)
    m = minute()
    return {
        "zeit": jetzt(), "minute": round(m, 2), "phase": phase(m, fenster), "rss_os_mb": mb(rss), "threads_os": threads,
        "offene_dateien": dateien, "rss_mb": mb(w.get("filmhort_speicher_rss_bytes", 0)),
        "anonym_mb": mb(w.get("filmhort_speicher_anonym_bytes", 0)), "heap_mb": mb(w.get("filmhort_speicher_heap_bytes", 0)),
        "spitze_mb": mb(w.get("filmhort_speicher_rss_spitze_bytes", 0)),
        "zwischenspeicher_mb": mb(summe(w, "filmhort_speicher_zwischenspeicher_bytes{")),
        "zwischenspeicher_eintraege": int(summe(w, "filmhort_speicher_zwischenspeicher_eintraege{")),
        "hls_segmente_cache_mb": mb(w.get('filmhort_speicher_zwischenspeicher_bytes{speicher="hls_segmente"}', 0)),
        "hintergrund_threads": int(w.get("filmhort_hintergrund_threads", 0)), "streams_laufend": int(w.get("filmhort_streams_laufend", 0)),
        "last_hoch": int(w.get("filmhort_last_hoch", 0)), "last_fremd_cpu": w.get("filmhort_last_fremd_cpu_prozent", ""),
        "last_fremd_iowait": w.get("filmhort_last_fremd_iowait_prozent", ""), "last_iowait": w.get("filmhort_last_iowait_prozent", ""),
        "loadavg": round(os.getloadavg()[0], 2), "hls_anlauf_total": int(w.get("filmhort_hls_anlauf_total", 0)),
        "hls_anlauf_gemessen": int(w.get("filmhort_hls_anlauf_gemessen_total", 0)),
        "hls_anlauf_ms_hoechstens": int(w.get("filmhort_hls_anlauf_ms_hoechstens", 0)),
        "hls_anlauf_langsam": int(w.get("filmhort_hls_anlauf_langsam_total", 0)),
        "hls_vorrang_gewartet_s": round(w.get("filmhort_hls_vorrang_gewartet_sekunden_total", 0), 2),
        "einlesen_laeufe": int(w.get("filmhort_einlesen_laeufe_total", 0)), "metrics_ms": "" if ms is None else round(ms),
        "hls_segmente": z["hls_segmente"], "fehler": nf,
    }


# MARK: Bericht

def logbefund(pfad):
    stufen = {"error": [], "critical": [], "warning": []}
    for z in open(pfad, errors="replace"):
        teile = z.split(" ", 2)
        if len(teile) > 2 and teile[1] in stufen:
            stufen[teile[1]].append(z.strip())
    return stufen


def bericht(reihe, fenster, log_befund, gruende, einlesen_soll):
    def wert(z, k):
        return z[k] if isinstance(z[k], (int, float)) else 0
    nach = [z for z in reihe if z["minute"] >= a.einschwingen]
    erste = nach[0] if nach else reihe[0]
    last = [z for z in reihe if z["phase"] != "ruhe"]
    ende_last = last[-1] if last else reihe[-1]
    ende = reihe[-1]
    r = lambda k: (wert(erste, k), wert(ende_last, k), wert(ende, k), max(wert(z, k) for z in reihe))
    zeilen = ["# Soak lokal, %d Minuten (%s)" % (a.minuten, datetime.date.today().isoformat()), "",
              "Erzeugt von `scripts/soak-lokal.sh` (Server-Sitzung 49, Auftrag 43 Punkt 3). Rechner: %s %s, %d Kerne;"
              " Server Release-Bau `%s`, ohne TLS auf 127.0.0.1, Datenverzeichnis frisch." % (
                  platform.system(), platform.machine(), os.cpu_count(), os.path.basename(a.server)), "",
              "| Ergebnis | %s |" % ("**bestanden**" if not gruende else "**nicht bestanden**: " + "; ".join(gruende)),
              "|---|---|",
              "| Quellen | %s, dazu eine Wegwerf-Quelle |" % ", ".join("`%s`" % m for m in a.medien),
              "| Ablauf | zwei HLS-Clients im Wechsel (%d s je Titel, %d s Pause, je %.0f Mbit/s), Einlesen alle %.0f min, Sicherung ab"
              " Minute %.0f, fremde Last %s (%d Rechenprozesse und ein Schreiber mit fsync), %.0f min Ruhe am Ende, Messung alle %.0f s |" % (
                  a.hls_dauer, a.hls_pause, a.mbit, a.einlesen_takt, a.sicherung_minute, ", ".join("Minute %g bis %g" % f for f in fenster) or "keine",
                  a.last_cpu, a.ruhe, a.takt),
              "| HLS | %d Starts, %d Segmente, %.0f MB, laengste Wartezeit auf ein Segment %.2f s (%s) |" % (
                  zaehler["hls_starts"], zaehler["hls_segmente"], zaehler["hls_bytes"] / 1048576, laengste["sekunden"], laengste["name"]),
              "| Anlauf | %d Anlaeufe, %d gemessen, hoechstens %d ms, langsam %d, Vorrang gewartet %.2f s |" % (
                  ende["hls_anlauf_total"], ende["hls_anlauf_gemessen"], ende["hls_anlauf_ms_hoechstens"], ende["hls_anlauf_langsam"],
                  ende["hls_vorrang_gewartet_s"]),
              "| Einlesen | %d von %d Runden (Datei angelegt, im Katalog, entfernt, weg); %d Laeufe laut /metrics |" % (
                  zaehler["einlesen_runden"], einlesen_soll, ende["einlesen_laeufe"]),
              "| Sicherung | %s |" % ("%s; geprueft %s: **%s** %s" % (sicherung["letzte"], sicherung["geprueft"].get("am"),
                                                                       sicherung["geprueft"].get("ergebnis"), sicherung["geprueft"].get("befund", ""))
                                     if sicherung else "keine" if a.sicherung_minute < 0 else "**nicht gekommen**"),
              "| Fehler der Clients | %d |" % len(fehler),
              "| Haenger (ueber %.0f s) | %d |" % (a.haenger, len(haenger)),
              "| Log des Servers | %d error, %d critical, %d warning |" % (
                  len(log_befund["error"]), len(log_befund["critical"]), len(log_befund["warning"])),
              ""]
    zeilen += ["## Verlauf", "",
               "Anfang = erste Messung ab Minute %g (nach dem Einschwingen), Ende Last = letzte Messung vor der Ruhe." % a.einschwingen, "",
               "| Groesse | Anfang | Ende Last | Ende | Spitze |", "|---|---|---|---|---|"]
    for k, name in [("rss_os_mb", "RSS laut Betriebssystem (MB)"), ("rss_mb", "RSS laut /metrics (MB)"), ("anonym_mb", "anonym (MB)"),
                    ("heap_mb", "Heap (MB, macOS)"), ("zwischenspeicher_mb", "Zwischenspeicher (MB)"),
                    ("zwischenspeicher_eintraege", "Zwischenspeicher (Eintraege)"), ("threads_os", "Threads"),
                    ("offene_dateien", "offene Dateien"), ("hintergrund_threads", "Hintergrund-Threads"), ("metrics_ms", "Antwort /metrics (ms)")]:
        zeilen.append("| %s | %s | %s | %s | %s |" % ((name,) + r(k)))
    zeilen += ["", "Wachstum RSS nach dem Einschwingen bis zum Ende der Last: **%+.1f MB** (Grenze %g MB), bis zum Ende: %+.1f MB." % (
        wert(ende_last, "rss_os_mb") - wert(erste, "rss_os_mb"), a.wachstum_mb, wert(ende, "rss_os_mb") - wert(erste, "rss_os_mb")), ""]
    zeilen += ["## Ablauf", ""] + ["- %s (Minute %.1f) %s" % e for e in ereignisse] + [""]
    if fehler:
        zeilen += ["## Fehler der Clients", ""] + ["- %s (Minute %.1f) %s: %s" % f for f in fehler] + [""]
    if haenger:
        zeilen += ["## Haenger", ""] + ["- %s (Minute %.1f) %s: %s s" % h for h in haenger] + [""]
    zeilen += ["## Log des Servers", ""]
    for stufe in ("critical", "error", "warning"):
        arten = {}
        for z in log_befund[stufe]:
            kern = z.split("] ", 1)[-1][:120]
            arten[kern] = arten.get(kern, 0) + 1
        zeilen += ["- %s: %s" % (stufe, "keine" if not arten else "; ".join("%dx %s" % (n, k) for k, n in sorted(arten.items(), key=lambda x: -x[1])[:10]))]
    zeilen += ["", "## Messreihe (jede fuenfte Messung, alle in `%s.csv`)" % os.path.basename(a.bericht), "",
               "| Minute | Phase | RSS | Heap | Zwischensp. | Threads | Dateien | Streams | Last hoch | Anlaeufe | Segmente | Fehler |",
               "|---|---|---|---|---|---|---|---|---|---|---|---|"]
    for i, z in enumerate(reihe):
        if i % 5 == 0 or z is reihe[-1]:
            zeilen.append("| %.1f | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                z["minute"], z["phase"], z["rss_os_mb"], z["heap_mb"], z["zwischenspeicher_mb"], z["threads_os"], z["offene_dateien"],
                z["streams_laufend"], z["last_hoch"], z["hls_anlauf_total"], z["hls_segmente"], z["fehler"]))
    with open(a.bericht + ".md", "w") as f:
        f.write("\n".join(zeilen) + "\n")


# MARK: Ablauf

server = None
ergebnis = 1
try:
    log("Arbeitsordner", arbeit)
    with open(os.path.join(daten, "konfiguration.json"), "w") as f:
        # sidecars aus: die Quellen bleiben unberuehrt; kein Abgleich, kein Aktualisierungskanal
        json.dump({"abgleich": False, "aktualisierungKanal": "", "sidecars": False, "anfragenJeSekunde": 0}, f)
    aus = subprocess.run([a.server, "token", "anlegen", "--daten", daten, "--name", "soak-lokal",
                          "--rechte", "lesen,abspielen,messen,verwalten,pflegen"], capture_output=True, text=True)
    token = next((w for w in (aus.stdout + aus.stderr).split() if w.startswith("mh1_")), None)
    if not token:
        raise RuntimeError("kein Token: " + aus.stdout + aus.stderr)
    for i in range(2):
        aus = subprocess.run([a.server, "token", "anlegen", "--daten", daten, "--name", "soak-client-%d" % i,
                              "--rechte", "lesen,abspielen"], capture_output=True, text=True)
        client_token[i] = next((w for w in (aus.stdout + aus.stderr).split() if w.startswith("mh1_")), None)
        if not client_token[i]:
            raise RuntimeError("kein Token fuer Client %d: %s" % (i, aus.stdout + aus.stderr))
    quellen = [os.path.abspath(os.path.expanduser(m)) for m in a.medien] + [wegwerf]
    serverlog_pfad = os.path.join(arbeit, "server.log")
    serverlog = open(serverlog_pfad, "w")
    server = subprocess.Popen([a.server, "starten"] + [x for q in quellen for x in ("--quelle", q)]
                              + ["--daten", daten, "--port", str(port), "--adresse", "127.0.0.1", "--ohne-tls", "--ohne-bonjour",
                                 "--log-stufe", "info"], stdout=serverlog, stderr=subprocess.STDOUT)
    t0 = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("Server beendet (Log %s)" % serverlog_pfad)
        try:
            if json.loads(urllib.request.urlopen(basis + "/gesundheit", timeout=5).read()).get("katalog_bereit"):
                break
        except Exception:
            pass
        if time.time() - t0 > 600:
            raise RuntimeError("Katalog nach 10 min nicht bereit")
        time.sleep(1)
    log("Katalog bereit nach %.0f s" % (time.time() - t0))
    titel = hls_titel()
    if len(titel) < 2:
        raise RuntimeError("zu wenige HLS-Titel: %d" % len(titel))
    log("HLS-Titel:", ", ".join(n for _, n in titel))
    quelle_weg = next(q["id"] for q in json_holen("/quellen")["eintraege"]
                      if os.path.realpath(q.get("wurzel") or "") == os.path.realpath(wegwerf))
    vorlage = next((os.path.join(m, n) for m in quellen[:-1] for n in sorted(os.listdir(m)) if n.endswith(".mkv")
                    and os.path.getsize(os.path.join(m, n)) < 64 << 20), None)
    if a.einlesen_takt > 0 and not vorlage:
        raise RuntimeError("keine kleine MKV (unter 64 MB) als Vorlage fuer das Einlesen in den Quellen")

    fenster = last_fenster()
    beginn = time.time()
    ende = beginn + a.minuten * 60
    ende_abrufe = ende - a.ruhe * 60
    faeden = [threading.Thread(target=hls_client, args=(i, titel, ende_abrufe), daemon=True) for i in range(2)]
    einlesen_soll = 0
    if a.einlesen_takt > 0:
        faeden.append(threading.Thread(target=einlesen_runden, args=(vorlage, quelle_weg, ende_abrufe), daemon=True))
        einlesen_soll = max(1, int((ende_abrufe - beginn - 200) // (a.einlesen_takt * 60)) + 1)
    if a.sicherung_minute >= 0:
        faeden.append(threading.Thread(target=sicherung_ablauf, daemon=True))
    for von, bis in fenster:
        faeden.append(threading.Thread(target=fremde_last, args=(von, bis), daemon=True))
    for f in faeden:
        f.start()
    reihe = []
    with open(a.bericht + ".csv", "w", newline="") as f:
        schreiber = csv.DictWriter(f, fieldnames=SPALTEN)
        schreiber.writeheader()
        while True:
            z = zeile(server.pid, fenster)
            reihe.append(z)
            schreiber.writerow(z)
            f.flush()
            log("%-9s RSS %s MB (Heap %s), Threads %s, Dateien %s, Zwischensp. %s MB, Streams %s, Anlaeufe %s, Segmente %s, Fehler %s" % (
                z["phase"], z["rss_os_mb"], z["heap_mb"], z["threads_os"], z["offene_dateien"], z["zwischenspeicher_mb"],
                z["streams_laufend"], z["hls_anlauf_total"], z["hls_segmente"], z["fehler"]))
            if server.poll() is not None:
                raise RuntimeError("Server waehrend des Laufs beendet (Status %s)" % server.returncode)
            if time.time() + a.takt > ende + 1:
                break
            time.sleep(max(0, beginn + len(reihe) * a.takt - time.time()))
    stop.set()
    for f in faeden:
        f.join(timeout=30)
    log_befund = logbefund(serverlog_pfad)
    gruende = []
    nach = [z for z in reihe if z["minute"] >= a.einschwingen and z["phase"] != "ruhe"]
    if nach and nach[-1]["rss_os_mb"] - nach[0]["rss_os_mb"] > a.wachstum_mb:
        gruende.append("RSS wuchs um %.1f MB" % (nach[-1]["rss_os_mb"] - nach[0]["rss_os_mb"]))
    if fehler:
        gruende.append("%d Fehler der Clients" % len(fehler))
    if haenger:
        gruende.append("%d Haenger" % len(haenger))
    if log_befund["error"] or log_befund["critical"]:
        gruende.append("%d Fehler im Log" % (len(log_befund["error"]) + len(log_befund["critical"])))
    if a.sicherung_minute >= 0 and (not sicherung or sicherung["geprueft"].get("ergebnis") != "ok"):
        gruende.append("Sicherung nicht geprueft ok")
    if zaehler["einlesen_runden"] < einlesen_soll:
        gruende.append("Einlesen %d von %d" % (zaehler["einlesen_runden"], einlesen_soll))
    bericht(reihe, fenster, log_befund, gruende, einlesen_soll)
    log("Bericht %s.md: %s" % (a.bericht, "bestanden" if not gruende else "; ".join(gruende)))
    ergebnis = 0 if not gruende else 1
except Exception as e:
    log("Abbruch:", e)
    ergebnis = 2
finally:
    stop.set()
    if server and server.poll() is None:
        server.terminate()
        try:
            server.wait(timeout=20)
        except subprocess.TimeoutExpired:
            server.kill()
    if a.behalten or ergebnis:
        log("Arbeitsordner bleibt:", arbeit)
    else:
        shutil.rmtree(arbeit, ignore_errors=True)
sys.exit(ergebnis)
