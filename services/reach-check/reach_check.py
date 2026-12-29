#!/usr/bin/env python3
"""Reachability check: is this port of *my own* line open from the internet?

POST /v1/check  {"port": 48443}  ->  {"address": "203.0.113.7", "port": 48443, "result": "answer", "key": "<Base64>"}

The service connects once, only to the address the request came from, never to an address somebody names: it cannot be
used to scan others. It completes a TLS handshake, sends nothing else, and returns the SHA-256 of the public key it saw
(SPKI, like `key_fingerprint` of a Cinevia server). Whether that is the right key, the asking server decides by itself.

result: answer | no_tls | refused | timeout | unreachable

Nothing is written to disk and nothing is logged. For the rate limit, the network of the asker stays in memory for at
most ten minutes. Standard library only.
"""
import asyncio
import base64
import collections
import errno
import hashlib
import ipaddress
import json
import os
import ssl
import time

PATH = "/v1/check"
MAX_HEAD, MAX_BODY = 8192, 256
CONNECT_TIME, TLS_TIME, READ_TIME = 5, 5, 5


class Limit:
    """Sliding windows: per network and for everybody. Entries disappear when their window is over."""

    def __init__(self, per_network=6, window=600, total=60, total_window=60, networks=10_000, clock=time.monotonic):
        self.per_network, self.window, self.total, self.total_window = per_network, window, total, total_window
        self.networks, self.clock = networks, clock
        self.seen = collections.OrderedDict()
        self.all = collections.deque()

    def forget(self):
        """Drops everything older than its window (also called by a timer, not only by the next request)."""
        now = self.clock()
        while self.all and self.all[0] <= now - self.total_window:
            self.all.popleft()
        for key in [k for k, v in self.seen.items() if v[-1] <= now - self.window]:
            del self.seen[key]

    def wait(self, key):
        """0: allowed and counted; otherwise the seconds until it is worth trying again."""
        self.forget()
        now = self.clock()
        times = self.seen.get(key)
        while times and times[0] <= now - self.window:
            times.popleft()
        if times and len(times) >= self.per_network:
            return max(1, int(times[0] + self.window - now) + 1)
        if len(self.all) >= self.total or (times is None and len(self.seen) >= self.networks):
            return self.total_window
        self.seen.setdefault(key, collections.deque()).append(now)
        self.all.append(now)
        return 0


def public_address(text):
    """The address as an object if it is a public one, otherwise None. IPv4 inside IPv6 counts as IPv4."""
    try:
        a = ipaddress.ip_address(text)
    except ValueError:
        return None
    if a.version == 6 and a.ipv4_mapped:
        a = a.ipv4_mapped
    if a.version == 6 and (a.sixtofour or a.teredo or a in ipaddress.ip_network("64:ff9b::/96")):
        return None
    return a if a.is_global and not a.is_multicast and not a.is_reserved else None


def network(a):
    return str(a) if a.version == 4 else str(ipaddress.ip_network((a, 64), strict=False))


def port_allowed(p):
    """443 and everything unprivileged; no mail, SSH or other system services."""
    return type(p) is int and (p == 443 or 1024 <= p <= 65535)


def _element(data, at):
    """(tag, start of the content, end) of the DER element at `at`."""
    tag, length, start = data[at], data[at + 1], at + 2
    if length & 0x80:
        n = length & 0x7F
        if not 1 <= n <= 3:
            raise ValueError("length")
        length, start = int.from_bytes(data[start:start + n], "big"), start + n
    if start + length > len(data):
        raise ValueError("truncated")
    return tag, start, start + length


def key_fingerprint(data):
    """Base64 of the SHA-256 of the SubjectPublicKeyInfo of an X.509 certificate."""
    _, certificate, _ = _element(data, 0)
    _, at, _ = _element(data, certificate)
    if data[at] == 0xA0:                       # version, optional
        at = _element(data, at)[2]
    for _ in range(5):                        # serial, signature, issuer, validity, subject
        at = _element(data, at)[2]
    tag, _, end = _element(data, at)
    if tag != 0x30:
        raise ValueError("no key")
    return base64.b64encode(hashlib.sha256(data[at:end]).digest()).decode()


def tls_context():
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    c.check_hostname = False                  # self-signed by design; the asking server compares the key
    c.verify_mode = ssl.CERT_NONE
    c.minimum_version = ssl.TLSVersion.TLSv1_2
    return c


async def probe(address, port, context):
    """One connection, one handshake. Returns (result, key or None)."""
    writer = None
    try:
        try:
            _, writer = await asyncio.wait_for(asyncio.open_connection(address, port, limit=4096), CONNECT_TIME)
        except (TimeoutError, asyncio.TimeoutError):
            return "timeout", None
        except ConnectionRefusedError:
            return "refused", None
        except OSError as e:
            return ("timeout" if e.errno == errno.ETIMEDOUT else "unreachable"), None
        try:
            await asyncio.wait_for(writer.start_tls(context), TLS_TIME)
            data = writer.get_extra_info("ssl_object").getpeercert(binary_form=True)
            return "answer", key_fingerprint(data)
        except (OSError, EOFError, ValueError, IndexError, TypeError, asyncio.TimeoutError):
            return "no_tls", None
    finally:
        if writer:
            writer.transport.abort()


class Service:
    def __init__(self, limit=None, at_once=20, allowed=public_address, prober=probe):
        self.limit = limit or Limit()
        self.slots = asyncio.Semaphore(at_once)
        self.allowed, self.prober, self.context = allowed, prober, tls_context()

    async def answer(self, method, path, headers, body):
        """(status, JSON, additional headers)"""
        if path == "/health" and method == "GET":
            return 200, {"status": "ok"}, {}
        if path != PATH:
            return 404, {"error": "not_found"}, {}
        if method != "POST":
            return 405, {"error": "method"}, {"Allow": "POST"}
        # A web page in somebody's browser cannot send this type to another origin without asking first
        if headers.get("content-type", "").split(";")[0].strip().lower() != "application/json" or "origin" in headers:
            return 415, {"error": "content_type"}, {}
        try:
            port = json.loads(body)["port"]
        except (ValueError, KeyError, TypeError, RecursionError):
            return 400, {"error": "body"}, {}
        if not port_allowed(port):
            return 400, {"error": "port"}, {}
        address = self.allowed(headers.get("x-real-ip", ""))
        if address is None:
            return 400, {"error": "address"}, {}
        wait = self.limit.wait(network(address))
        if wait:
            return 429, {"error": "too_many"}, {"Retry-After": str(wait)}
        if self.slots.locked():
            return 503, {"error": "busy"}, {"Retry-After": "10"}
        async with self.slots:
            result, key = await self.prober(str(address), port, self.context)
        return 200, {"address": str(address), "port": port, "result": result, **({"key": key} if key else {})}, {}

    async def serve(self, reader, writer):
        try:
            method, path, headers, body = await asyncio.wait_for(read_request(reader), READ_TIME)
            status, value, more = await self.answer(method, path, headers, body)
            data = json.dumps(value).encode()
            head = {"Content-Type": "application/json", "Content-Length": str(len(data)), "Cache-Control": "no-store",
                    "X-Content-Type-Options": "nosniff", "Connection": "close", **more}
            writer.write(f"HTTP/1.1 {status} \r\n".encode() + "".join(f"{k}: {v}\r\n" for k, v in head.items()).encode()
                         + b"\r\n" + data)
            await asyncio.wait_for(writer.drain(), READ_TIME)
        except (OSError, EOFError, ValueError, asyncio.TimeoutError, asyncio.LimitOverrunError):
            pass                              # broken request: close without an answer and without a log line
        finally:
            writer.close()


async def read_request(reader):
    head = (await reader.readuntil(b"\r\n\r\n")).decode("latin-1")
    first, *lines = head.split("\r\n")
    method, path, _ = first.split(" ")
    headers = {}
    for line in lines:
        if not line:
            continue
        name, colon, value = line.partition(":")
        name = name.lower()
        if not colon or name in headers:      # twice the same header: never guess which one counts
            raise ValueError("header")
        headers[name] = value.strip()
    if "transfer-encoding" in headers:
        raise ValueError("transfer-encoding")
    length = headers.get("content-length", "0")
    if not (length.isascii() and length.isdigit()) or int(length) > MAX_BODY:
        raise ValueError("length")
    return method, path, headers, await reader.readexactly(int(length))


async def main():
    service = Service()
    server = await asyncio.start_server(service.serve, os.environ.get("REACH_HOST", "127.0.0.1"),
                                        int(os.environ.get("REACH_PORT", "8080")), limit=MAX_HEAD)
    async with server:
        while True:
            await asyncio.sleep(30)
            service.limit.forget()


if __name__ == "__main__":
    asyncio.run(main())
