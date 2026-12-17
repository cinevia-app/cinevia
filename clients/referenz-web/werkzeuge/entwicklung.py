#!/usr/bin/env python3
"""Entwicklungsserver fuer den Referenz-Client: liefert den Ordner aus und reicht /api/ an einen
Mediathek-Server weiter, damit Seite und API denselben Ursprung haben (wie spaeter unter /web).

    python3 werkzeuge/entwicklung.py --server https://192.168.178.148:48443 --pin <SPKI-Base64>
    python3 werkzeuge/entwicklung.py                # nur Dateien, API direkt (braucht CORS am Server)

Nur Standardbibliothek. Das Zertifikat des Servers ist selbst signiert; geprueft wird statt der Kette
der Schluessel (SHA-256 des SubjectPublicKeyInfo, Base64), wie Clients es nach K3 tun. Ohne --pin wird
nicht geprueft und eine Warnung ausgegeben. Bindet standardmaessig nur an 127.0.0.1.
"""

import argparse
import base64
import hashlib
import http.client
import http.server
import json
import os
import re
import socket
import ssl
import sys
import urllib.parse

WURZEL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailer",
       "transfer-encoding", "upgrade", "host"}


def _tlv(b, i):
    """Ein DER-Element ab i: (tag, beginn_inhalt, ende)."""
    tag = b[i]
    laenge = b[i + 1]
    j = i + 2
    if laenge & 0x80:
        n = laenge & 0x7F
        laenge = int.from_bytes(b[j:j + n], "big")
        j += n
    return tag, j, j + laenge


def spki_aus_zertifikat(der):
    """SubjectPublicKeyInfo (DER) aus einem X.509-Zertifikat (DER)."""
    _, inhalt, _ = _tlv(der, 0)          # Certificate
    _, i, tbs_ende = _tlv(der, inhalt)   # tbsCertificate
    if der[i] == 0xA0:                    # [0] version
        i = _tlv(der, i)[2]
    for _ in range(5):                    # serial, signature, issuer, validity, subject
        i = _tlv(der, i)[2]
    _, _, ende = _tlv(der, i)
    return der[i:ende]


def spki_hash(der):
    return base64.b64encode(hashlib.sha256(spki_aus_zertifikat(der)).digest()).decode()


class Weiterleitung(http.server.SimpleHTTPRequestHandler):
    ziel = None      # urllib.parse.SplitResult
    pin = None
    pairing_log = None   # --pairing-log: Log des Servers (gespiegelt), Quelle fuer /_test/code
    testbericht = None   # --testbericht: Datei fuer POST /_test/bericht
    protocol_version = "HTTP/1.1"

    def __init__(self, *a, **k):
        super().__init__(*a, directory=WURZEL, **k)

    def log_message(self, fmt, *args):
        # K6: zugang= und Tokens nicht ins Log.
        text = urllib.parse.unquote(fmt % args)
        text = re.sub(r"(zugang=)[^&\s\"']+", r"\1***", text)
        text = re.sub(r"mh1_[A-Za-z0-9_-]+", "mh1_***", text)
        sys.stderr.write("%s %s\n" % (self.log_date_time_string(), text))

    def end_headers(self):
        if not self.path.startswith("/api/"):
            self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def _weiter(self):
        if not self.ziel:
            self.send_error(502, "Kein --server angegeben; der Client muss den Server direkt ansprechen")
            return
        laenge = int(self.headers.get("Content-Length") or 0)
        koerper = self.rfile.read(laenge) if laenge else None
        kopf = {k: v for k, v in self.headers.items() if k.lower() not in HOP and k.lower() != "origin"}
        kopf["Host"] = self.ziel.netloc
        try:
            if self.ziel.scheme == "https":
                ctx = ssl.create_default_context()
                ctx.check_hostname = False
                ctx.verify_mode = ssl.CERT_NONE
                c = http.client.HTTPSConnection(self.ziel.hostname, self.ziel.port or 443, context=ctx, timeout=120)
                c.connect()
                if self.pin:
                    ist = spki_hash(c.sock.getpeercert(binary_form=True))
                    if ist != self.pin:
                        c.close()
                        self.send_error(502, "Schluessel passt nicht zum Pin: %s" % ist)
                        return
            else:
                c = http.client.HTTPConnection(self.ziel.hostname, self.ziel.port or 80, timeout=120)
            c.request(self.command, self.path, body=koerper, headers=kopf)
            r = c.getresponse()
        except (OSError, http.client.HTTPException) as e:
            self.send_error(502, "Server nicht erreichbar: %s" % e)
            return
        self.send_response(r.status, r.reason)
        hat_laenge = False
        for k, v in r.getheaders():
            if k.lower() in HOP:
                continue
            if k.lower() == "content-length":
                hat_laenge = True
            self.send_header(k, v)
        if not hat_laenge and self.command != "HEAD" and r.status not in (204, 304):
            # Strom ohne Laenge (z. B. /ereignisse): bis zum Ende durchreichen, dann schliessen.
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        if self.command == "HEAD":
            c.close()
            return
        try:
            while True:
                stueck = r.read1(64 * 1024) if hasattr(r, "read1") else r.read(64 * 1024)
                if not stueck:
                    break
                self.wfile.write(stueck)
                if not hat_laenge:
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, socket.timeout):
            self.close_connection = True
        finally:
            c.close()

    def _json(self, status, daten):
        b = json.dumps(daten).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def _test(self):
        """Nur fuer test/safari.html: Kopplungscode aus dem Server-Log, Bericht der Testseite."""
        teile = urllib.parse.urlsplit(self.path)
        if teile.path == "/_test/code" and self.command == "GET" and self.pairing_log:
            pid = urllib.parse.parse_qs(teile.query).get("id", [""])[0]
            muster = re.compile(r"Kopplung %s: .*Code (\d{6})" % re.escape(pid))
            try:
                with open(self.pairing_log, encoding="utf-8", errors="replace") as f:
                    treffer = [m.group(1) for m in map(muster.search, f) if m]
            except OSError:
                treffer = []
            return self._json(200, {"code": treffer[-1]}) if treffer and pid else self._json(404, {"code": None})
        if teile.path == "/_test/bericht" and self.command == "POST" and self.testbericht:
            laenge = int(self.headers.get("Content-Length") or 0)
            daten = self.rfile.read(laenge).decode("utf-8", "replace")
            daten = re.sub(r"mh1_[A-Za-z0-9_-]+", "mh1_***", re.sub(r"(zugang=)[^&\s\"']+", r"\1***", daten))
            with open(self.testbericht, "a", encoding="utf-8") as f:
                f.write(daten.replace("\n", " ") + "\n")
            return self._json(200, {"ok": True})
        self.send_error(404)

    def _verteile(self):
        if self.path.startswith("/_test/"):
            self._test()
        elif self.path.startswith("/api/"):
            self._weiter()
        elif self.command in ("GET", "HEAD"):
            super().do_GET() if self.command == "GET" else super().do_HEAD()
        else:
            self.send_error(405)

    do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = _verteile


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--server", help="z. B. https://192.168.178.148:48443")
    p.add_argument("--pin", help="schluessel_fingerabdruck des Servers (SHA-256 des SPKI, Base64)")
    p.add_argument("--port", type=int, default=8000)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--pairing-log", help="nur Test: Server-Log, aus dem /_test/code den Kopplungscode liest")
    p.add_argument("--testbericht", help="nur Test: Datei, an die POST /_test/bericht anhaengt")
    a = p.parse_args()
    Weiterleitung.pairing_log = a.pairing_log
    Weiterleitung.testbericht = a.testbericht
    if a.server:
        Weiterleitung.ziel = urllib.parse.urlsplit(a.server.rstrip("/"))
        Weiterleitung.pin = a.pin
        if a.server.startswith("https") and not a.pin:
            print("WARNUNG: ohne --pin wird der Schluessel des Servers nicht geprueft.", file=sys.stderr)
    s = http.server.ThreadingHTTPServer((a.bind, a.port), Weiterleitung)
    print("Referenz-Client auf http://%s:%d/  (API -> %s)" % (a.bind, a.port, a.server or "direkt"), file=sys.stderr)
    try:
        s.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
