"""Kaputte und boese HTTP-Anfragen gegen einen Wegwerf-Server (Server-Sitzung 51, Auftrag 45 Punkt 2).

python3 -I pruefen/werkzeuge/boese_anfragen.py HOST:PORT TOKENDATEI LOGDATEI PID [DATEI_ID]

Nie gegen den Pi oder einen Server mit echten Daten: der Durchgang legt Kopplungsanfragen an, raet Tokens und
sperrt damit die eigene Adresse fuer 15 Minuten. Nur ohne TLS (`--ohne-tls --adresse 127.0.0.1`).

Je Fall: was geschickt wird, Antwort (Status oder "zu" ohne Antwort), Dauer. Danach je Fall, ob der Server noch
antwortet (`GET /gesundheit`), RSS des Servers (ps), neue Logzeilen. Ausgabe JSON auf stdout; Befunde (Absturz,
Haenger ueber 10 s, 5xx, Gesundheit weg, Logzeilen ueber 3 je Anfrage, RSS ueber 64 MiB mehr als am Anfang) unter
`befunde`. Exit 1, wenn es Befunde gibt.
"""
import json
import os
import socket
import subprocess
import sys
import time

ziel, tokendatei, logdatei, pid = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
datei = sys.argv[5] if len(sys.argv) > 5 else None
host, port = ziel.rsplit(":", 1)
port = int(port)
token = open(tokendatei).read().strip().splitlines()[-1]
befunde = []
faelle = []


def rss_kib():
    try:
        return int(subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip())
    except ValueError:
        return -1


def logzeilen():
    try:
        with open(logdatei, "rb") as f:
            return f.read().count(b"\n")
    except OSError:
        return 0


def lebt():
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def roh(daten, warten=10.0, teilweise=None, langsam=None):
    """Schickt Bytes (oder ruft `teilweise(sock)`), liest bis zum Schliessen oder bis `warten`.
    Gibt (status, bytes, sekunden, zu) zurueck; status None = keine Statuszeile."""
    s = socket.create_connection((host, port), timeout=warten)
    beginn = time.time()
    zu = False
    antwort = b""
    try:
        if teilweise:
            teilweise(s)
        elif langsam:
            for stueck in langsam:
                s.sendall(stueck)
                time.sleep(0.05)
        else:
            s.sendall(daten)
        s.settimeout(0.5)
        while time.time() - beginn < warten:
            try:
                b = s.recv(65536)
            except socket.timeout:
                # Eine vollstaendige Antwort mit Content-Length genuegt
                if antwort_fertig(antwort):
                    break
                continue
            except (ConnectionResetError, BrokenPipeError):
                zu = True
                break
            if not b:
                zu = True
                break
            antwort += b
            if len(antwort) > 4 << 20 or antwort_fertig(antwort):
                break
    except (ConnectionResetError, BrokenPipeError, socket.timeout):
        zu = True
    finally:
        s.close()
    status = None
    if antwort[:9] in (b"HTTP/1.1 ", b"HTTP/1.0 "):
        try:
            status = int(antwort[9:12])
        except ValueError:
            pass
    return status, antwort, time.time() - beginn, zu


def antwort_fertig(a):
    kopf, _, rest = a.partition(b"\r\n\r\n")
    if not _:
        return False
    for z in kopf.split(b"\r\n")[1:]:
        k, _, v = z.partition(b":")
        if k.strip().lower() == b"content-length":
            return len(rest) >= int(v.strip() or 0)
    return False


def anfrage(methode, pfad, kopf=None, koerper=b"", anmelden=True):
    k = [f"{methode} {pfad} HTTP/1.1", f"Host: {ziel}"]
    if anmelden:
        k.append("Authorization: Bearer " + token)
    if koerper and not any(z.lower().startswith("content-length") or z.lower().startswith("transfer-encoding") for z in (kopf or [])):
        k.append(f"Content-Length: {len(koerper)}")
    k += kopf or []
    return ("\r\n".join(k) + "\r\n\r\n").encode("utf-8", "surrogateescape") + koerper


def fall(name, daten=None, erwartet=None, warten=10.0, **kw):
    log0, rss0 = logzeilen(), rss_kib()
    status, antwort, dauer, zu = roh(daten, warten=warten, **kw)
    gesund = gesundheit()
    log1, rss1 = logzeilen(), rss_kib()
    eintrag = {"fall": name, "status": status, "zu": zu, "sekunden": round(dauer, 2), "gesund": gesund,
               "logzeilen": log1 - log0, "rss_kib": rss1}
    if not lebt():
        befunde.append(f"{name}: Server abgestuerzt")
    elif not gesund:
        befunde.append(f"{name}: /gesundheit antwortet nicht mehr")
    if status is not None and status >= 500 and status != 503:
        befunde.append(f"{name}: {status}")
    if log1 - log0 > 3:
        befunde.append(f"{name}: {log1 - log0} Logzeilen")
    if erwartet is not None and status not in erwartet:
        befunde.append(f"{name}: Status {status}, erwartet {sorted(erwartet)}")
    if status is None and not zu and dauer >= warten:
        eintrag["haenger"] = True
    faelle.append(eintrag)
    return status, antwort


def gesundheit():
    try:
        st, _, _, _ = roh(anfrage("GET", "/api/v1/gesundheit", anmelden=False), warten=10)
        return st == 200
    except OSError:
        return False


def main():
    start_rss, start_log = rss_kib(), logzeilen()
    pfad_datei = f"/api/v1/dateien/{datei}/stream" if datei else "/api/v1/server"
    beginn = time.time()

    # Kopfzeilen
    fall("kopf_8k", anfrage("GET", "/api/v1/server", ["X-A: " + "a" * 8000]), {200})
    fall("kopf_100k", anfrage("GET", "/api/v1/server", ["X-A: " + "a" * 100_000]))
    fall("kopf_1m", anfrage("GET", "/api/v1/server", ["X-A: " + "a" * 1_000_000]))
    fall("kopf_4000_zeilen", anfrage("GET", "/api/v1/server", [f"X-{i}: {i}" for i in range(4000)]))
    fall("uri_100k", anfrage("GET", "/api/v1/titel?suche=" + "a" * 100_000))
    fall("uri_prozent_100k", anfrage("GET", "/api/v1/titel/" + "%41" * 30_000))
    # Kopf ohne Ende: 8 MiB in Stuecken, nie \r\n\r\n
    def endlos(s):
        s.sendall(b"GET /api/v1/server HTTP/1.1\r\nX-A: ")
        for _ in range(128):
            try:
                s.sendall(b"a" * 65536)
            except OSError:
                return
    fall("kopf_ohne_ende_8m", teilweise=endlos, warten=20)
    fall("auth_riesig", anfrage("GET", "/api/v1/titel", ["Authorization: Bearer mh1_" + "x" * 200_000], anmelden=False))
    fall("auth_doppelt", anfrage("GET", "/api/v1/titel", ["Authorization: Bearer mh1_falsch"]))
    fall("auth_kaputt", anfrage("GET", "/api/v1/titel", ["Authorization: Basic \xff\xfe"], anmelden=False), {401})

    # Laengen
    # Server wartet auf den Rest des Koerpers (richtig); die Verbindung schliesst der Leerlauf nach 300 s
    fall("cl_zu_gross", anfrage("POST", "/api/v1/auftraege", ["Content-Length: 1000"], b"{}"), warten=3)
    fall("cl_zu_klein", anfrage("POST", "/api/v1/auftraege", ["Content-Length: 1"], b'{"art":"einlesen"}'))
    fall("cl_negativ", anfrage("POST", "/api/v1/auftraege", ["Content-Length: -5"], b"{}"), {400})
    fall("cl_riesig", anfrage("POST", "/api/v1/auftraege", ["Content-Length: 99999999999999999999999"], b"{}"), {400, 413})
    fall("cl_doppelt", anfrage("POST", "/api/v1/auftraege", ["Content-Length: 2", "Content-Length: 3"], b"{}"), {400})
    fall("cl_und_chunked", anfrage("POST", "/api/v1/auftraege", ["Content-Length: 2", "Transfer-Encoding: chunked"], b"{}"), {400})
    fall("chunked_kaputt", anfrage("POST", "/api/v1/auftraege", ["Transfer-Encoding: chunked"], b"zz\r\n{}\r\n0\r\n\r\n"), {400})
    fall("chunked_riesig", anfrage("POST", "/api/v1/auftraege", ["Transfer-Encoding: chunked"], b"fffffffffffffff\r\n{}"), warten=3)
    def koerper_8m(s):
        s.sendall(anfrage("POST", "/api/v1/auftraege", [f"Content-Length: {8 << 20}"]))
        for _ in range(128):
            try:
                s.sendall(b"{" * 65536)
            except OSError:
                return
    fall("koerper_8m", teilweise=koerper_8m, erwartet={413}, warten=20)
    fall("json_tief", anfrage("POST", "/api/v1/auftraege", ["Content-Type: application/json"], b"[" * 60000 + b"]" * 60000))
    fall("json_kaputt", anfrage("POST", "/api/v1/auftraege", ["Content-Type: application/json"], b'{"art": "untertitel_erkennen", "datei_id": 5, "parameter": {"spur": "\xff"}}'), {400, 422})
    fall("json_spur_riesig", anfrage("POST", "/api/v1/auftraege", ["Content-Type: application/json"],
         f'{{"art": "untertitel_erkennen", "datei_id": "{datei}", "parameter": {{"spur": 99999999999999999999}}}}'.encode()), {400, 404, 422})
    fall("einlesen_fremd", anfrage("POST", "/api/v1/auftraege", ["Content-Type: application/json"],
         b'{"art": "einlesen", "quelle_id": "../../etc", "pfad": "../../etc/passwd"}'), {400, 404, 422})
    fall("methode_unbekannt", anfrage("BREW", "/api/v1/server"), {400, 404, 405, 501})
    fall("http_10", b"GET /api/v1/server HTTP/1.0\r\n\r\n", {200})
    fall("http_09", b"GET /api/v1/server\r\n\r\n")
    fall("http_2_vorspann", b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
    fall("nullbytes", b"GET /api/v1/ser\x00ver HTTP/1.1\r\nHost: x\r\n\r\n")
    fall("tls_an_http", bytes([0x16, 0x03, 0x01, 0x02, 0x00, 0x01]) + os.urandom(500))
    fall("muell_64k", os.urandom(65536))
    fall("langsam_kopf", None, langsam=[c.encode() for c in "GET /api/v1/gesundheit HTTP/1.1\r\nHost: x\r\n\r\n"], erwartet={200}, warten=20)
    fall("pipelining_200", anfrage("GET", "/api/v1/gesundheit", anmelden=False) * 200, {200}, warten=20)

    # Range
    if datei:
        for name, r, erw in [
            ("range_umgekehrt", "bytes=500-100", {200}), ("range_suffix_null", "bytes=-0", {416}),
            ("range_riesig", "bytes=99999999999999999999999-", {200, 416}), ("range_negativ", "bytes=-5-3", {200}),
            ("range_leer", "bytes=", {200}), ("range_einheit", "items=0-1", {200}),
            # 10000 Teile sind rund 98 KB Kopf: ueber der Kopfgrenze von NIO (80 KB), also 400
            ("range_10000_teile", "bytes=" + ",".join(f"{i * 2}-{i * 2}" for i in range(10000)), {400}),
            ("range_5000_teile", "bytes=" + ",".join(f"{i * 2}-{i * 2}" for i in range(5000)), {206}),
            ("range_unicode", "bytes=٠-١", {200}), ("range_leerzeichen", "bytes = 0 - 1", {206, 200}),
        ]:
            fall(name, anfrage("GET", pfad_datei, ["Range: " + r]), erw)

    # Pfade
    for name, p in [
        ("pfad_punkte", "/api/v1/dateien/../../../etc/passwd"), ("pfad_punkte_kodiert", "/api/v1/dateien/%2e%2e%2f%2e%2e%2fetc%2fpasswd"),
        ("pfad_inhalt_punkte", f"/api/v1/dateien/{datei}/inhalt/../../../../etc/passwd"),
        ("pfad_inhalt_kodiert", f"/api/v1/dateien/{datei}/inhalt/..%2f..%2f..%2fetc%2fpasswd"),
        ("pfad_web_punkte", "/web/../../../../etc/passwd"), ("pfad_web_kodiert", "/web/%2e%2e/%2e%2e/etc/passwd"),
        ("pfad_hls_punkte", f"/api/v1/dateien/{datei}/hls/..%2f..%2fzugang.sqlite"),
        ("pfad_unicode", "/api/v1/titel/ä 🎬"), ("pfad_ueberlang_utf8", "/api/v1/titel/" + "ä" * 20000),
        ("pfad_kaputt_utf8", "/api/v1/titel/%ff%fe%c0%af"), ("pfad_nul", "/api/v1/titel/%00"),
        ("pfad_doppelt", "//api//v1//server"), ("pfad_absolut", "http://evil.example/api/v1/server"),
        ("pfad_stern", "*"), ("pfad_backslash", "/web/..\\..\\etc\\passwd"),
    ]:
        st, a = fall(name, anfrage("GET", p.encode("utf-8", "surrogatepass").decode("utf-8", "surrogateescape")))
        if b"root:" in a or b"SQLite format" in a or b"PRIVATE KEY" in a:
            befunde.append(f"{name}: Datei ausserhalb geliefert")

    # Tokens raten: 300 falsche, danach muss das echte weiter gehen
    t0 = time.time()
    falsch = 0
    for i in range(300):
        st, _, _, _ = roh(anfrage("GET", "/api/v1/titel", [f"Authorization: Bearer mh1_{os.urandom(16).hex()}"], anmelden=False))
        falsch += st == 401
    faelle.append({"fall": "token_raten_300", "401": falsch, "sekunden": round(time.time() - t0, 1), "rss_kib": rss_kib()})
    fall("token_echt_danach", anfrage("GET", "/api/v1/server"), {200})

    # Tausend Kopplungsanfragen
    log0 = logzeilen()
    t0 = time.time()
    zaehl = {}
    for i in range(1000):
        st, _, _, _ = roh(anfrage("POST", "/api/v1/pairing", ["Content-Type: application/json"],
                                  json.dumps({"geraet_name": f"Boese {i}", "geraet_art": "web", "plattform": "web"}).encode(), anmelden=False))
        zaehl[str(st)] = zaehl.get(str(st), 0) + 1
    faelle.append({"fall": "kopplung_1000", "status": zaehl, "sekunden": round(time.time() - t0, 1),
                   "logzeilen": logzeilen() - log0, "rss_kib": rss_kib()})
    if logzeilen() - log0 > 100:
        befunde.append(f"kopplung_1000: {logzeilen() - log0} Logzeilen")
    # Codes raten fuer einen unbekannten Vorgang
    for i in range(50):
        roh(anfrage("POST", "/api/v1/pairing/pair-unbekannt/bestaetigen", ["Content-Type: application/json"],
                    json.dumps({"code": f"{i:06d}"}).encode(), anmelden=False))
    fall("gesperrt_aber_token_geht", anfrage("GET", "/api/v1/server"), {200})

    # Viele Verbindungen offen halten (ueber die Grenze je Client), danach muss eine neue wieder gehen
    offen = []
    for _ in range(64):
        try:
            offen.append(socket.create_connection((host, port), timeout=5))
        except OSError:
            break
    time.sleep(1)
    for s in offen:
        s.close()
    time.sleep(1)
    fall("nach_64_verbindungen", anfrage("GET", "/api/v1/gesundheit", anmelden=False), {200})

    ende_rss, ende_log = rss_kib(), logzeilen()
    if start_rss > 0 and ende_rss - start_rss > 64 * 1024:
        befunde.append(f"RSS {start_rss // 1024} -> {ende_rss // 1024} MiB")
    haenger = [f["fall"] for f in faelle if f.get("haenger")]
    print(json.dumps({"sekunden": round(time.time() - beginn, 1), "rss_kib": {"anfang": start_rss, "ende": ende_rss},
                      "logzeilen": ende_log - start_log, "offen_ohne_antwort": haenger,
                      "befunde": befunde, "faelle": faelle}, indent=1, ensure_ascii=False))
    sys.exit(1 if befunde else 0)


main()
