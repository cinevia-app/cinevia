#!/usr/bin/env python3
"""Development server for the reference client: serves the folder and forwards /api/ to a Cinevia
server, so that page and API share one origin (as later under /web).

    python3 tools/dev-server.py --server https://192.168.178.148:48443 --pin <SPKI-Base64>
    python3 tools/dev-server.py                # files only, API direct (needs CORS on the server)

Standard library only. The server certificate is self-signed; instead of the chain the key is checked
(SHA-256 of the SubjectPublicKeyInfo, Base64), as clients do per K3. Without --pin nothing is checked
and a warning is printed. Binds to 127.0.0.1 only by default.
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

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailer",
       "transfer-encoding", "upgrade", "host"}


def _tlv(b, i):
    """One DER element at i: (tag, content_start, end)."""
    tag = b[i]
    length = b[i + 1]
    j = i + 2
    if length & 0x80:
        n = length & 0x7F
        length = int.from_bytes(b[j:j + n], "big")
        j += n
    return tag, j, j + length


def spki_from_certificate(cert):
    """SubjectPublicKeyInfo (DER) from an X.509 certificate (DER)."""
    _, content, _ = _tlv(cert, 0)          # Certificate
    _, i, _tbs_end = _tlv(cert, content)   # tbsCertificate
    if cert[i] == 0xA0:                    # [0] version
        i = _tlv(cert, i)[2]
    for _ in range(5):                    # serial, signature, issuer, validity, subject
        i = _tlv(cert, i)[2]
    _, _, end = _tlv(cert, i)
    return cert[i:end]


def spki_hash(cert):
    return base64.b64encode(hashlib.sha256(spki_from_certificate(cert)).digest()).decode()


class Forwarder(http.server.SimpleHTTPRequestHandler):
    target = None      # urllib.parse.SplitResult
    pin = None
    pairing_log = None   # --pairing-log: server log (mirrored), source for /_test/code
    test_report = None   # --test-report: file for POST /_test/report
    protocol_version = "HTTP/1.1"

    def __init__(self, *a, **k):
        super().__init__(*a, directory=ROOT, **k)

    def log_message(self, fmt, *args):
        # K6: access= and tokens not in the log.
        text = urllib.parse.unquote(fmt % args)
        text = re.sub(r"((?:access|zugang)=)[^&\s\"']+", r"\1***", text)   # language-check: german-data (v1 parameter name)
        text = re.sub(r"mh1_[A-Za-z0-9_-]+", "mh1_***", text)
        sys.stderr.write("%s %s\n" % (self.log_date_time_string(), text))

    def end_headers(self):
        if not self.path.startswith("/api/"):
            self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def _forward(self):
        if not self.target:
            self.send_error(502, "No --server given; the client has to talk to the server directly")
            return
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP and k.lower() != "origin"}
        headers["Host"] = self.target.netloc
        try:
            if self.target.scheme == "https":
                ctx = ssl.create_default_context()
                ctx.check_hostname = False
                ctx.verify_mode = ssl.CERT_NONE
                c = http.client.HTTPSConnection(self.target.hostname, self.target.port or 443, context=ctx, timeout=120)
                c.connect()
                if self.pin:
                    actual = spki_hash(c.sock.getpeercert(binary_form=True))
                    if actual != self.pin:
                        c.close()
                        self.send_error(502, "Key does not match the pin: %s" % actual)
                        return
            else:
                c = http.client.HTTPConnection(self.target.hostname, self.target.port or 80, timeout=120)
            c.request(self.command, self.path, body=body, headers=headers)
            r = c.getresponse()
        except (OSError, http.client.HTTPException) as e:
            self.send_error(502, "Server not reachable: %s" % e)
            return
        self.send_response(r.status, r.reason)
        has_length = False
        for k, v in r.getheaders():
            if k.lower() in HOP:
                continue
            if k.lower() == "content-length":
                has_length = True
            self.send_header(k, v)
        if not has_length and self.command != "HEAD" and r.status not in (204, 304):
            # Stream without a length (e.g. /events): pass it through to the end, then close.
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        if self.command == "HEAD":
            c.close()
            return
        try:
            while True:
                chunk = r.read1(64 * 1024) if hasattr(r, "read1") else r.read(64 * 1024)
                if not chunk:
                    break
                self.wfile.write(chunk)
                if not has_length:
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, socket.timeout):
            self.close_connection = True
        finally:
            c.close()

    def _json(self, status, data):
        b = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def _test(self):
        """Only for test/safari.html: pairing code from the server log, report of the test page."""
        parts = urllib.parse.urlsplit(self.path)
        if parts.path == "/_test/code" and self.command == "GET" and self.pairing_log:
            pid = urllib.parse.parse_qs(parts.query).get("id", [""])[0]
            pattern = re.compile(r"(?:Pairing|Kopplung) %s: .*Code (\d{6})" % re.escape(pid))   # language-check: german-data (older server logs)
            try:
                with open(self.pairing_log, encoding="utf-8", errors="replace") as f:
                    hits = [m.group(1) for m in map(pattern.search, f) if m]
            except OSError:
                hits = []
            return self._json(200, {"code": hits[-1]}) if hits and pid else self._json(404, {"code": None})
        if parts.path == "/_test/report" and self.command == "POST" and self.test_report:
            length = int(self.headers.get("Content-Length") or 0)
            data = self.rfile.read(length).decode("utf-8", "replace")
            data = re.sub(r"mh1_[A-Za-z0-9_-]+", "mh1_***", re.sub(r"((?:access|zugang)=)[^&\s\"']+", r"\1***", data))   # language-check: german-data (v1 parameter name)
            with open(self.test_report, "a", encoding="utf-8") as f:
                f.write(data.replace("\n", " ") + "\n")
            return self._json(200, {"ok": True})
        self.send_error(404)

    def _dispatch(self):
        if self.path.startswith("/_test/"):
            self._test()
        elif self.path.startswith("/api/"):
            self._forward()
        elif self.command in ("GET", "HEAD"):
            super().do_GET() if self.command == "GET" else super().do_HEAD()
        else:
            self.send_error(405)

    do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = _dispatch


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--server", help="e.g. https://192.168.178.148:48443")
    p.add_argument("--pin", help="key_fingerprint of the server (SHA-256 of the SPKI, Base64)")
    p.add_argument("--port", type=int, default=8000)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--pairing-log", help="test only: server log from which /_test/code reads the pairing code")
    p.add_argument("--test-report", help="test only: file that POST /_test/report appends to")
    a = p.parse_args()
    Forwarder.pairing_log = a.pairing_log
    Forwarder.test_report = a.test_report
    if a.server:
        Forwarder.target = urllib.parse.urlsplit(a.server.rstrip("/"))
        Forwarder.pin = a.pin
        if a.server.startswith("https") and not a.pin:
            print("WARNING: without --pin the key of the server is not checked.", file=sys.stderr)
    s = http.server.ThreadingHTTPServer((a.bind, a.port), Forwarder)
    print("Reference client at http://%s:%d/  (API -> %s)" % (a.bind, a.port, a.server or "direct"), file=sys.stderr)
    try:
        s.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
