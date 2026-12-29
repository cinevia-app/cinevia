#!/usr/bin/env python3
"""python3 services/reach-check/test/reach_check_test.py  (needs openssl)"""
import asyncio
import base64
import hashlib
import ipaddress
import json
import pathlib
import ssl
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
import reach_check as r

LOCAL = lambda text: ipaddress.ip_address(text) if text == "127.0.0.1" else None


def certificate(folder, kind):
    key, pem = f"{folder}/{kind}.key", f"{folder}/{kind}.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", *{"ec": ["ec", "-pkeyopt", "ec_paramgen_curve:prime256v1"], "rsa": ["rsa:2048"]}[kind],
                    "-nodes", "-keyout", key, "-out", pem, "-days", "2", "-subj", "/CN=test"], check=True, capture_output=True)
    public = subprocess.run(["openssl", "x509", "-in", pem, "-pubkey", "-noout"], check=True, capture_output=True).stdout
    spki = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "DER"], input=public, check=True, capture_output=True).stdout
    return key, pem, base64.b64encode(hashlib.sha256(spki).digest()).decode()


class Rules(unittest.TestCase):
    def test_only_public_addresses(self):
        for t in ["127.0.0.1", "10.0.0.1", "192.168.1.1", "172.17.0.1", "100.64.0.1", "169.254.1.1", "0.0.0.0", "224.0.0.1", "255.255.255.255",
                  "203.0.113.7", "::1", "fe80::1", "fd00::1", "ff02::1", "::ffff:192.168.1.1", "64:ff9b::a00:1", "2002:a00:1::1", "", "x", "8.8.8.8, 1.1.1.1"]:
            self.assertIsNone(r.public_address(t), t)
        self.assertEqual(str(r.public_address("8.8.8.8")), "8.8.8.8")
        self.assertEqual(str(r.public_address("::ffff:8.8.8.8")), "8.8.8.8")
        self.assertEqual(r.network(r.public_address("2a01:4f8:1:2::5")), "2a01:4f8:1:2::/64")

    def test_ports(self):
        for p in [443, 1024, 48443, 65535]: self.assertTrue(r.port_allowed(p))
        for p in [0, 22, 25, 80, 1023, 65536, -1, "443", 443.0, True, None]: self.assertFalse(r.port_allowed(p), p)

    def test_limit_forgets(self):
        now = [0.0]
        l = r.Limit(per_network=2, window=600, total=3, total_window=60, networks=2, clock=lambda: now[0])
        self.assertEqual([l.wait("a"), l.wait("a")], [0, 0])
        self.assertEqual(l.wait("a"), 601)
        self.assertEqual(l.wait("b"), 0)
        self.assertEqual(l.wait("b"), 60)          # everybody together
        now[0] = 61
        self.assertEqual(l.wait("c"), 60)          # table full
        now[0] = 700
        l.forget()
        self.assertEqual((len(l.seen), len(l.all)), (0, 0))
        self.assertEqual(l.wait("a"), 0)


class Live(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.asked = []

        async def probe(address, port, context):
            self.asked.append((address, port))
            return await r.probe(address, port, context)
        self.service = r.Service(allowed=LOCAL, prober=probe, limit=r.Limit(per_network=50))
        self.server = await asyncio.start_server(self.service.serve, "127.0.0.1", 0, limit=r.MAX_HEAD)
        self.port = self.server.sockets[0].getsockname()[1]

    async def asyncTearDown(self): self.server.close()

    async def raw(self, data):
        reader, writer = await asyncio.open_connection("127.0.0.1", self.port)
        writer.write(data)
        answer = await asyncio.wait_for(reader.read(), 20)
        writer.close()
        if not answer: return 0, None
        head, body = answer.split(b"\r\n\r\n", 1)
        return int(head.split()[1]), json.loads(body)

    async def ask(self, body, source="127.0.0.1", method="POST", path=r.PATH, more="Content-Type: application/json\r\n"):
        b = body if isinstance(body, bytes) else json.dumps(body).encode()
        return await self.raw(f"{method} {path} HTTP/1.1\r\nHost: x\r\nX-Real-IP: {source}\r\n{more}Content-Length: {len(b)}\r\n\r\n".encode() + b)

    async def test_key_is_the_one_of_the_server(self):
        with tempfile.TemporaryDirectory() as folder:
            for kind in ["ec", "rsa"]:
                key, pem, expected = certificate(folder, kind)
                c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(pem, key)
                s = await asyncio.start_server(lambda a, b: b.close(), "127.0.0.1", 0, ssl=c)
                p = s.sockets[0].getsockname()[1]
                self.assertEqual(await self.ask({"port": p}), (200, {"address": "127.0.0.1", "port": p, "result": "answer", "key": expected}))
                s.close()

    async def test_other_results(self):
        async def talk(reader, writer):
            writer.write(b"220 hello\r\n"); await writer.drain(); writer.close()
        s = await asyncio.start_server(talk, "127.0.0.1", 0)
        p = s.sockets[0].getsockname()[1]
        self.assertEqual((await self.ask({"port": p}))[1]["result"], "no_tls")
        s.close(); await s.wait_closed()
        self.assertEqual((await self.ask({"port": p}))[1]["result"], "refused")

    async def test_silent_port_ends(self):
        async def silent(reader, writer): await reader.read()
        s = await asyncio.start_server(silent, "127.0.0.1", 0)
        before, r.TLS_TIME = r.TLS_TIME, 0.3
        try: self.assertEqual((await self.ask({"port": s.sockets[0].getsockname()[1]}))[1]["result"], "no_tls")
        finally: r.TLS_TIME = before; s.close()

    async def test_nobody_else_can_be_named(self):
        """An address in the body is ignored, a forwarded one too; without a usable source nothing is contacted."""
        await self.ask({"port": 1025, "address": "8.8.8.8", "host": "8.8.8.8"}, more="Content-Type: application/json\r\nX-Forwarded-For: 8.8.8.8\r\n")
        self.assertEqual(self.asked, [("127.0.0.1", 1025)])
        self.assertEqual((await self.ask({"port": 1025}, source="192.168.1.1"))[0], 400)
        self.assertEqual((await self.ask({"port": 1025}, more="Content-Type: application/json\r\nX-Real-IP: 8.8.8.8\r\n"))[0], 0)
        self.assertEqual(len(self.asked), 1)

    async def test_refused_before_any_connection(self):
        for want, a in [(400, dict(body={"port": 22})), (400, dict(body={"port": "48443"})), (400, dict(body=[])), (400, dict(body=b"{")), (400, dict(body=b"[" * 200)),
                        (404, dict(body={}, path="/")), (404, dict(body={}, path=r.PATH + "?x")), (405, dict(body={}, method="GET")),
                        (415, dict(body={"port": 1025}, more="Content-Type: text/plain\r\n")),
                        (415, dict(body={"port": 1025}, more="Content-Type: application/json\r\nOrigin: https://x\r\n"))]:
            self.assertEqual((await self.ask(**a))[0], want, a)
        for data in [b"\r\n\r\n", b"GET\r\n\r\n", b"POST /v1/check HTTP/1.1\r\nContent-Length: 9999\r\n\r\n", b"POST /v1/check HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
                     b"POST /v1/check HTTP/1.1\r\nContent-Length: -1\r\n\r\n", b"A" * 20000]:
            try: self.assertEqual((await self.raw(data))[0], 0, data[:40])
            except ConnectionResetError: pass
        self.assertEqual(self.asked, [])
        self.assertEqual((await self.ask({}, method="GET", path="/health"))[0], 200)

    async def test_too_many(self):
        self.service.limit = r.Limit(per_network=1)
        self.assertEqual([(await self.ask({"port": 1025}))[0] for _ in range(3)], [200, 429, 429])
        self.assertEqual(len(self.asked), 1)


if __name__ == "__main__":
    unittest.main()
