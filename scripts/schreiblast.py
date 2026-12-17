#!/usr/bin/env python3
"""Was der Server dauerhaft schreibt: Bytes je Stunde im Leerlauf und bei Wiedergabe (Server-Sitzung 42,
docs/betrieb.md "Was der Pi schreibt"). Nur Standardbibliothek.

    scripts/zeitgrenze 2400 python3 -I scripts/schreiblast.py --programm .build/release/cinevia-server \
        --minuten 10 --bericht pruefen/berichte/schreiblast-JJJJ-MM-TT

Startet je Lauf einen eigenen Server auf 127.0.0.1 (ohne TLS, ohne Bonjour, ohne Abgleich, ohne
Aktualisierungskanal) mit einem frischen Datenverzeichnis unter --ordner und einer Quelle mit einer Datei, und liest
`filmhort_schreib_*` aus `GET /metrics` vor und nach jeder Phase:

  leerlauf     nichts ausser einem Token, das alle 5 s fragt (wie eine offene App oder ein Umwandler)
  wiedergabe   dazu ein Zuschauer: alle 2 s ein Stueck des Streams, alle 10 s `PUT /fortschritt`

Mit --quelle ORDNER (mehrfach) nimmt der Server vorhandene Quellen statt einer erzeugten Datei, nur lesend
(`sidecars: false`); so zaehlt auch das Einlesen nach Zeitplan mit einem echten Katalog mit.

Der Lauf "wiedergabe" laeuft zweimal: mit `fortschrittSichernSekunden` 60 (Vorgabe) und 0 (jeden Stand sofort, wie
vor Server-Sitzung 42). Ausgabe: Tabelle (Markdown) mit Bytes je Stunde je Ziel; mit --bericht auch als Datei.
Gegen einen laufenden Server (etwa am Pi) misst das Skript nicht: dort reicht zweimal `GET /metrics` im Abstand.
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

ZIELE = ["katalog", "zugang", "abgleich", "audit", "stand", "ablage", "sicherung", "log", "quelle"]
# Was auf der Karte landet (Datenverzeichnis und Log); "quelle" und "sicherung" liegen auf der Platte.
KARTE = ["katalog", "zugang", "abgleich", "audit", "stand", "ablage", "log"]


def frei():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Server:
    def __init__(self, programm, ordner, name, sichern, quellen):
        self.daten = os.path.join(ordner, name, "daten")
        self.quelle = os.path.join(ordner, name, "quelle")
        shutil.rmtree(os.path.join(ordner, name), ignore_errors=True)
        os.makedirs(self.daten)
        if not quellen:
            os.makedirs(self.quelle)
            with open(os.path.join(self.quelle, "Schreiblast (2026).mkv"), "wb") as f:
                f.write(os.urandom(8 << 20))
            quellen = [self.quelle]
        with open(os.path.join(self.daten, "konfiguration.json"), "w") as f:
            # sidecars aus: fremde Quellen (--quelle) bleiben unberuehrt
            json.dump({"abgleich": False, "aktualisierungKanal": "", "fortschrittSichernSekunden": sichern, "sidecars": False}, f)
        aus = subprocess.run([programm, "token", "anlegen", "--daten", self.daten, "--name", "Schreiblast",
                              "--rechte", "lesen,abspielen,verwalten,messen"], capture_output=True, text=True)
        self.token = next((w for w in (aus.stdout + aus.stderr).split() if w.startswith("mh1_")), None)
        if not self.token:
            sys.exit("kein Token: " + aus.stdout + aus.stderr)
        self.port = frei()
        self.log = open(os.path.join(ordner, name, "server.log"), "wb")
        self.p = subprocess.Popen([programm, "starten"] + [x for q in quellen for x in ("--quelle", q)]
                                  + ["--daten", self.daten, "--port", str(self.port),
                                     "--adresse", "127.0.0.1", "--ohne-tls", "--ohne-bonjour", "--log-stufe", "info"],
                                  stdout=self.log, stderr=self.log)
        self.basis = f"http://127.0.0.1:{self.port}/api/v1"
        for _ in range(120):
            try:
                if self.hole("/gesundheit")[0] == 200:
                    break
            except OSError:
                pass
            time.sleep(0.5)
        else:
            sys.exit("Server antwortet nicht")
        # warten, bis das erste Einlesen fertig ist (die Datei steht dann im Katalog)
        for _ in range(120):
            t = json.loads(self.hole("/titel?limit=1")[1])
            if t.get("eintraege"):
                self.titel = t["eintraege"][0]["id"]
                voll = json.loads(self.hole("/titel/" + self.titel)[1])
                self.datei = voll["fassungen"][0]["id"]
                break
            time.sleep(0.5)
        else:
            sys.exit("kein Titel im Katalog")

    def hole(self, pfad, methode="GET", daten=None, kopf=None):
        k = {"Authorization": "Bearer " + self.token}
        k.update(kopf or {})
        if daten is not None:
            k["Content-Type"] = "application/json"
        r = urllib.request.Request(self.basis + pfad, data=daten, method=methode, headers=k)
        try:
            with urllib.request.urlopen(r, timeout=20) as a:
                return a.status, a.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    def metriken(self):
        werte = {}
        for z in self.hole("/metrics")[1].decode().splitlines():
            if z.startswith("filmhort_schreib_") or z.startswith("filmhort_audit_"):
                name, wert = z.rsplit(" ", 1)
                werte[name] = float(wert)
        return werte

    def belegt(self):
        n = 0
        for w, _, dateien in os.walk(self.daten):
            for d in dateien:
                try:
                    n += os.path.getsize(os.path.join(w, d))
                except OSError:
                    pass
        return n

    def ende(self):
        self.p.terminate()
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.log.close()


def phase(s, sekunden, wiedergabe):
    """Laesst die Phase laufen und liefert (Metriken vorher, nachher, Sekunden)."""
    vorher, beginn = s.metriken(), time.time()
    position, n = 0.0, 0
    while time.time() - beginn < sekunden:
        if n % 5 == 0:
            s.hole("/ich")
        if wiedergabe:
            if n % 2 == 0:
                s.hole(f"/dateien/{s.datei}/stream", kopf={"Range": "bytes=0-65535"})
            if n % 10 == 0:
                position += 10
                koerper = json.dumps({"position": position, "dauer": 7200, "datei_id": s.datei,
                                      "geaendert_am": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}).encode()
                st, _ = s.hole("/fortschritt/" + s.titel, "PUT", koerper)
                if st != 200:
                    sys.exit(f"PUT /fortschritt: {st}")
        n += 1
        time.sleep(max(0, n - (time.time() - beginn)))
    return vorher, s.metriken(), time.time() - beginn


def je_stunde(vorher, nachher, sekunden):
    aus = {}
    for z in ZIELE:
        for art in ("bytes", "vorgaenge"):
            name = f'filmhort_schreib_{art}_total{{ziel="{z}"}}'
            aus[(z, art)] = (nachher.get(name, 0) - vorher.get(name, 0)) * 3600 / sekunden
    for name in ("filmhort_schreib_fortschritt_gemeldet_total", "filmhort_schreib_fortschritt_laeufe_total"):
        aus[name] = (nachher.get(name, 0) - vorher.get(name, 0)) * 3600 / sekunden
    return aus


def kb(n):
    return f"{n / 1024:.0f}".replace(".", ",") if n >= 10 * 1024 else f"{n / 1024:.1f}".replace(".", ",")


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--programm", default=".build/release/cinevia-server")
    a.add_argument("--minuten", type=float, default=10, help="je Phase; das Einlesen nach Zeitplan laeuft alle 10 Minuten")
    a.add_argument("--ordner", default="/tmp/filmhort-schreiblast")
    a.add_argument("--quelle", action="append", default=[],
                   help="vorhandene Quelle statt einer erzeugten Datei (mehrfach); der Server liest nur (sidecars aus)")
    a.add_argument("--bericht")
    o = a.parse_args()
    if not o.ordner.startswith(("/tmp/", "/private/tmp/")):
        sys.exit("--ordner muss unter /tmp liegen")
    sekunden = o.minuten * 60
    version = subprocess.run([o.programm, "--version"], capture_output=True, text=True).stdout.strip()
    laeufe = []

    s = Server(o.programm, o.ordner, "gebuendelt", 60, o.quelle)
    try:
        time.sleep(20)   # Start, erstes Einlesen und Beobachter sind durch
        laeufe.append(("Leerlauf", je_stunde(*phase(s, sekunden, False))))
        laeufe.append(("Wiedergabe, Stand alle 60 s gebuendelt", je_stunde(*phase(s, sekunden, True))))
        belegt = s.belegt()
    finally:
        s.ende()
    s = Server(o.programm, o.ordner, "sofort", 0, o.quelle)
    try:
        time.sleep(20)
        laeufe.append(("Wiedergabe, jeder Stand sofort (wie bisher)", je_stunde(*phase(s, sekunden, True))))
    finally:
        s.ende()

    z = [f"# Was der Server schreibt ({version}, {time.strftime('%Y-%m-%d %H:%M', time.gmtime())} UTC)", "",
         f"Je Phase {o.minuten:g} Minuten, hochgerechnet auf eine Stunde. Rechner: {os.uname().sysname} {os.uname().machine}. "
         "KiB je Stunde, in Klammern Schreibvorgaenge je Stunde. katalog, zugang: Seiten ins WAL (der Checkpoint schreibt "
         "geaenderte Seiten spaeter noch einmal in die Datenbank).", "",
         "| Ziel | " + " | ".join(n for n, _ in laeufe) + " |", "|---|" + "---|" * len(laeufe)]
    for ziel in ZIELE:
        if all(w[(ziel, "bytes")] == 0 for _, w in laeufe):
            continue
        z.append(f"| {ziel} | " + " | ".join(f"{kb(w[(ziel, 'bytes')])} ({w[(ziel, 'vorgaenge')]:.0f})" for _, w in laeufe) + " |")
    z.append("| **Karte zusammen** | " + " | ".join("**" + kb(sum(w[(k, "bytes")] for k in KARTE)) + "**" for _, w in laeufe) + " |")
    z.append("| Wiedergabestaende gemeldet / Schreiblaeufe | " + " | ".join(
        f"{w['filmhort_schreib_fortschritt_gemeldet_total']:.0f} / {w['filmhort_schreib_fortschritt_laeufe_total']:.0f}" for _, w in laeufe) + " |")
    z += ["", f"Datenverzeichnis am Ende des ersten Laufs: {belegt // 1024} KiB.", "",
          "Erzeugt von `scripts/schreiblast.py`."]
    text = "\n".join(z) + "\n"
    print(text)
    if o.bericht:
        os.makedirs(os.path.dirname(o.bericht) or ".", exist_ok=True)
        with open(o.bericht + ".md", "w") as f:
            f.write(text)
        with open(o.bericht + ".json", "w") as f:
            json.dump({"version": version, "minuten": o.minuten,
                       "laeufe": [{"name": n, "je_stunde": {(k if isinstance(k, str) else f"{k[0]}.{k[1]}"): v for k, v in w.items()}} for n, w in laeufe]},
                      f, indent=1)


if __name__ == "__main__":
    main()
