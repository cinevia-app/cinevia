"""HLS mit mehreren Clients gleichzeitig (Laeufe am Pi, protokoll/abgleich.md ab Lauf 32): je Client
master.m3u8, alle Medienplaylists, dann Video- und Tonsegmente im Wechsel der Reihe nach, nur GET,
je Client hoechstens MBIT Mbit/s (Pause nach jedem Segment, bis die Rate passt).

python3 -I pruefen/werkzeuge/hls_zwei.py URL TOKENDATEI SEKUNDEN MBIT DAT1 [DAT2 ...]

URL mit /api/v1; selbst signiertes Zertifikat wird angenommen (Lauf im eigenen Netz). TOKENDATEI: Token
mit `abspielen` (Datei, damit das Token nicht in der Prozessliste steht). Ausgabe JSON auf stdout: je
Client Segmente, Bytes, Fehler, laengstes Segment, dazu die WebVTT-Segmente der Untertitel (`untertitel`,
Server-Sitzung 39): jedes muss mit WEBVTT beginnen und X-TIMESTAMP-MAP tragen, sonst zaehlt es als Fehler.
`langsam` (Server-Sitzung 63): jedes Segment ueber 1 s mit Beginn (UTC), Dauer, Zeit bis zum ersten Byte und
Bytes (hoechstens 50), `groesstes` das groesste Segment: so laesst sich ein Ausreisser dem Server (erstes Byte
spaet) oder der Groesse des Segments (Uebertragung) zuordnen.
RSS misst der Aufrufer am Server selbst.
"""
import json
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

url, tokendatei, dauer, mbit = sys.argv[1].rstrip("/"), sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
dateien = sys.argv[5:]
token = open(tokendatei).read().strip().splitlines()[-1]
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
ende = time.time() + dauer
lokal = threading.local()


def hole(pfad):
    anf = urllib.request.Request(url + pfad, headers={"Authorization": "Bearer " + token})
    t0 = time.time()
    with urllib.request.urlopen(anf, context=ctx, timeout=60) as a:
        erstes = a.read(1)
        lokal.erstes = time.time() - t0
        return erstes + a.read()


def zeilen(text):
    return [z.strip() for z in text.decode().splitlines() if z.strip() and not z.startswith("#")]


def uris(text):
    """Playlists aus dem Master: Variantenzeilen und URI= in EXT-X-MEDIA."""
    aus = []
    for z in text.decode().splitlines():
        z = z.strip()
        if z.startswith("#EXT-X-MEDIA") and 'URI="' in z:
            aus.append(z.split('URI="', 1)[1].split('"', 1)[0])
        elif z and not z.startswith("#"):
            aus.append(z)
    return aus


def client(dat, erg):
    basis = "/dateien/%s/hls/" % dat
    e = {"datei": dat, "segmente": 0, "bytes": 0, "fehler": [], "laengstes": ["", 0.0], "playlists": 0,
         "untertitel": 0, "cues": 0, "groesstes": ["", 0.0, 0], "langsam": []}
    erg[dat] = e
    try:
        master = hole(basis + "master.m3u8")
        listen = []
        for u in uris(master):
            p = urllib.parse.urljoin(basis, u)
            listen.append((p, zeilen(hole(p))))
            e["playlists"] += 1
        # Video zuerst, dann Ton/Untertitel im Wechsel: je Runde ein Segment aus jeder Liste
        folgen = [[urllib.parse.urljoin(p, s) for s in segs] for p, segs in listen]
        # Init-Segmente (EXT-X-MAP) laedt ein Player auch; hier reichen die Segmente der Liste
        i = 0
        while time.time() < ende and any(i < len(f) for f in folgen):
            for f in folgen:
                if i >= len(f) or time.time() >= ende:
                    continue
                t0 = time.time()
                try:
                    daten = hole(f[i])
                except (urllib.error.URLError, OSError) as x:
                    e["fehler"].append("%s: %s" % (f[i], x))
                    continue
                n = len(daten)
                if f[i].split("?")[0].endswith(".vtt"):
                    e["untertitel"] += 1
                    text = daten.decode("utf-8", "replace")
                    if not text.startswith("WEBVTT") or "X-TIMESTAMP-MAP=MPEGTS:" not in text:
                        e["fehler"].append("%s: kein WebVTT mit X-TIMESTAMP-MAP" % f[i])
                    e["cues"] += text.count("-->")
                dt = time.time() - t0
                e["segmente"] += 1
                e["bytes"] += n
                if dt > e["laengstes"][1]:
                    e["laengstes"] = [f[i].rsplit("/", 1)[-1], round(dt, 2), n]
                if n > e["groesstes"][2]:
                    e["groesstes"] = [f[i].rsplit("/", 1)[-1], round(dt, 2), n]
                if dt > 1.0 and len(e["langsam"]) < 50:
                    e["langsam"].append([f[i].rsplit("/", 1)[-1], time.strftime("%H:%M:%S", time.gmtime(t0)), round(dt, 2),
                                         round(getattr(lokal, "erstes", 0.0), 2), n])
                soll = n * 8 / (mbit * 1e6)
                if soll > dt:
                    time.sleep(min(soll - dt, max(0.0, ende - time.time())))
            i += 1
    except Exception as x:  # Aufbau (Master, Playlist) gescheitert
        e["fehler"].append("aufbau: %s" % x)


erg = {}
beginn = time.strftime("%H:%M:%S", time.gmtime())
faeden = [threading.Thread(target=client, args=(d, erg)) for d in dateien]
for f in faeden:
    f.start()
for f in faeden:
    f.join()
print(json.dumps({"beginn_utc": beginn, "ende_utc": time.strftime("%H:%M:%S", time.gmtime()),
                  "mbit": mbit, "clients": erg,
                  "summe": {"segmente": sum(c["segmente"] for c in erg.values()),
                            "bytes": sum(c["bytes"] for c in erg.values()),
                            "untertitel": sum(c["untertitel"] for c in erg.values()),
                            "fehler": sum(len(c["fehler"]) for c in erg.values())}}, indent=1))
