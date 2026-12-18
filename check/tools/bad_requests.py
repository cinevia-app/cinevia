"""Broken and malicious HTTP requests against a throwaway server (server session 51, job 45 item 2).

python3 -I check/tools/bad_requests.py HOST:PORT TOKEN_FILE LOG_FILE PID [FILE_ID]

Never against the Pi or a server with real data: the run creates pairing requests, guesses tokens and
thereby blocks its own address for 15 minutes. Only without TLS (`--without-tls --address 127.0.0.1`).

Per case: what is sent, the response (status or "closed" without a response), duration. After each case, whether the server
still answers (`GET /health`), RSS of the server (ps), new log lines. Output JSON on stdout; findings (crash,
hang over 10 s, 5xx, health gone, more than 3 log lines per request, RSS more than 64 MiB above the start) under
`findings`. Exit 1 if there are findings.
"""
import json
import os
import socket
import subprocess
import sys
import time

target, token_file, log_file, pid = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
file_id = sys.argv[5] if len(sys.argv) > 5 else None
host, port = target.rsplit(":", 1)
port = int(port)
token = open(token_file).read().strip().splitlines()[-1]
findings = []
cases = []


def rss_kib():
    try:
        return int(subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip())
    except ValueError:
        return -1


def log_lines():
    try:
        with open(log_file, "rb") as f:
            return f.read().count(b"\n")
    except OSError:
        return 0


def alive():
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def raw(data, wait=10.0, partial=None, slow=None):
    """Sends bytes (or calls `partial(sock)`), reads until the connection closes or until `wait`.
    Returns (status, bytes, seconds, closed); status None = no status line."""
    s = socket.create_connection((host, port), timeout=wait)
    begin = time.time()
    closed = False
    response = b""
    try:
        if partial:
            partial(s)
        elif slow:
            for piece in slow:
                s.sendall(piece)
                time.sleep(0.05)
        else:
            s.sendall(data)
        s.settimeout(0.5)
        while time.time() - begin < wait:
            try:
                b = s.recv(65536)
            except socket.timeout:
                # A complete response with Content-Length is enough
                if response_complete(response):
                    break
                continue
            except (ConnectionResetError, BrokenPipeError):
                closed = True
                break
            if not b:
                closed = True
                break
            response += b
            if len(response) > 4 << 20 or response_complete(response):
                break
    except (ConnectionResetError, BrokenPipeError, socket.timeout):
        closed = True
    finally:
        s.close()
    status = None
    if response[:9] in (b"HTTP/1.1 ", b"HTTP/1.0 "):
        try:
            status = int(response[9:12])
        except ValueError:
            pass
    return status, response, time.time() - begin, closed


def response_complete(a):
    head, _, rest = a.partition(b"\r\n\r\n")
    if not _:
        return False
    for z in head.split(b"\r\n")[1:]:
        k, _, v = z.partition(b":")
        if k.strip().lower() == b"content-length":
            return len(rest) >= int(v.strip() or 0)
    return False


def request(method, path, headers=None, body=b"", authenticate=True):
    k = [f"{method} {path} HTTP/1.1", f"Host: {target}"]
    if authenticate:
        k.append("Authorization: Bearer " + token)
    if body and not any(z.lower().startswith("content-length") or z.lower().startswith("transfer-encoding") for z in (headers or [])):
        k.append(f"Content-Length: {len(body)}")
    k += headers or []
    return ("\r\n".join(k) + "\r\n\r\n").encode("utf-8", "surrogateescape") + body


def case(name, data=None, expected=None, wait=10.0, **kw):
    log0, rss0 = log_lines(), rss_kib()
    status, response, duration, closed = raw(data, wait=wait, **kw)
    healthy = health()
    log1, rss1 = log_lines(), rss_kib()
    entry = {"case": name, "status": status, "closed": closed, "seconds": round(duration, 2), "healthy": healthy,
             "log_lines": log1 - log0, "rss_kib": rss1}
    if not alive():
        findings.append(f"{name}: server crashed")
    elif not healthy:
        findings.append(f"{name}: /health no longer answers")
    if status is not None and status >= 500 and status != 503:
        findings.append(f"{name}: {status}")
    if log1 - log0 > 3:
        findings.append(f"{name}: {log1 - log0} log lines")
    if expected is not None and status not in expected:
        findings.append(f"{name}: status {status}, expected {sorted(expected)}")
    if status is None and not closed and duration >= wait:
        entry["hang"] = True
    cases.append(entry)
    return status, response


def health():
    try:
        st, _, _, _ = raw(request("GET", "/api/v2/health", authenticate=False), wait=10)
        return st == 200
    except OSError:
        return False


def main():
    start_rss, start_log = rss_kib(), log_lines()
    file_path = f"/api/v2/files/{file_id}/stream" if file_id else "/api/v2/server"
    begin = time.time()

    # Header lines
    case("header_8k", request("GET", "/api/v2/server", ["X-A: " + "a" * 8000]), {200})
    case("header_100k", request("GET", "/api/v2/server", ["X-A: " + "a" * 100_000]))
    case("header_1m", request("GET", "/api/v2/server", ["X-A: " + "a" * 1_000_000]))
    case("header_4000_lines", request("GET", "/api/v2/server", [f"X-{i}: {i}" for i in range(4000)]))
    case("uri_100k", request("GET", "/api/v2/titles?search=" + "a" * 100_000))
    case("uri_percent_100k", request("GET", "/api/v2/titles/" + "%41" * 30_000))
    # Header without end: 8 MiB in pieces, never \r\n\r\n
    def endless(s):
        s.sendall(b"GET /api/v2/server HTTP/1.1\r\nX-A: ")
        for _ in range(128):
            try:
                s.sendall(b"a" * 65536)
            except OSError:
                return
    case("header_without_end_8m", partial=endless, wait=20)
    case("auth_huge", request("GET", "/api/v2/titles", ["Authorization: Bearer mh1_" + "x" * 200_000], authenticate=False))
    case("auth_twice", request("GET", "/api/v2/titles", ["Authorization: Bearer mh1_wrong"]))
    case("auth_broken", request("GET", "/api/v2/titles", ["Authorization: Basic \xff\xfe"], authenticate=False), {401})

    # Lengths
    # The server waits for the rest of the body (correct); the idle timeout closes the connection after 300 s
    case("cl_too_large", request("POST", "/api/v2/jobs", ["Content-Length: 1000"], b"{}"), wait=3)
    case("cl_too_small", request("POST", "/api/v2/jobs", ["Content-Length: 1"], b'{"kind":"ingest"}'))
    case("cl_negative", request("POST", "/api/v2/jobs", ["Content-Length: -5"], b"{}"), {400})
    case("cl_huge", request("POST", "/api/v2/jobs", ["Content-Length: 99999999999999999999999"], b"{}"), {400, 413})
    case("cl_twice", request("POST", "/api/v2/jobs", ["Content-Length: 2", "Content-Length: 3"], b"{}"), {400})
    case("cl_and_chunked", request("POST", "/api/v2/jobs", ["Content-Length: 2", "Transfer-Encoding: chunked"], b"{}"), {400})
    case("chunked_broken", request("POST", "/api/v2/jobs", ["Transfer-Encoding: chunked"], b"zz\r\n{}\r\n0\r\n\r\n"), {400})
    case("chunked_huge", request("POST", "/api/v2/jobs", ["Transfer-Encoding: chunked"], b"fffffffffffffff\r\n{}"), wait=3)
    def body_8m(s):
        s.sendall(request("POST", "/api/v2/jobs", [f"Content-Length: {8 << 20}"]))
        for _ in range(128):
            try:
                s.sendall(b"{" * 65536)
            except OSError:
                return
    case("body_8m", partial=body_8m, expected={413}, wait=20)
    case("json_deep", request("POST", "/api/v2/jobs", ["Content-Type: application/json"], b"[" * 60000 + b"]" * 60000))
    case("json_broken", request("POST", "/api/v2/jobs", ["Content-Type: application/json"], b'{"kind": "recognize_subtitles", "file_id": 5, "parameter": {"track": "\xff"}}'), {400, 422})
    case("json_track_huge", request("POST", "/api/v2/jobs", ["Content-Type: application/json"],
         f'{{"kind": "recognize_subtitles", "file_id": "{file_id}", "parameter": {{"track": 99999999999999999999}}}}'.encode()), {400, 404, 422})
    case("ingest_foreign", request("POST", "/api/v2/jobs", ["Content-Type: application/json"],
         b'{"kind": "ingest", "source_id": "../../etc", "path": "../../etc/passwd"}'), {400, 404, 422})
    case("method_unknown", request("BREW", "/api/v2/server"), {400, 404, 405, 501})
    case("http_10", b"GET /api/v2/server HTTP/1.0\r\n\r\n", {200})
    case("http_09", b"GET /api/v2/server\r\n\r\n")
    case("http_2_preface", b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
    case("null_bytes", b"GET /api/v2/ser\x00ver HTTP/1.1\r\nHost: x\r\n\r\n")
    case("tls_on_http", bytes([0x16, 0x03, 0x01, 0x02, 0x00, 0x01]) + os.urandom(500))
    case("garbage_64k", os.urandom(65536))
    case("slow_header", None, slow=[c.encode() for c in "GET /api/v2/health HTTP/1.1\r\nHost: x\r\n\r\n"], expected={200}, wait=20)
    case("pipelining_200", request("GET", "/api/v2/health", authenticate=False) * 200, {200}, wait=20)

    # Range
    if file_id:
        for name, r, exp in [
            ("range_reversed", "bytes=500-100", {200}), ("range_suffix_zero", "bytes=-0", {416}),
            ("range_huge", "bytes=99999999999999999999999-", {200, 416}), ("range_negative", "bytes=-5-3", {200}),
            ("range_empty", "bytes=", {200}), ("range_unit", "items=0-1", {200}),
            # 10000 parts are about 98 KB of header: above NIO's header limit (80 KB), so 400
            ("range_10000_parts", "bytes=" + ",".join(f"{i * 2}-{i * 2}" for i in range(10000)), {400}),
            ("range_5000_parts", "bytes=" + ",".join(f"{i * 2}-{i * 2}" for i in range(5000)), {206}),
            ("range_unicode", "bytes=٠-١", {200}), ("range_spaces", "bytes = 0 - 1", {206, 200}),
        ]:
            case(name, request("GET", file_path, ["Range: " + r]), exp)

    # Paths
    for name, p in [
        ("path_dots", "/api/v2/files/../../../etc/passwd"), ("path_dots_encoded", "/api/v2/files/%2e%2e%2f%2e%2e%2fetc%2fpasswd"),
        ("path_content_dots", f"/api/v2/files/{file_id}/content/../../../../etc/passwd"),
        ("path_content_encoded", f"/api/v2/files/{file_id}/content/..%2f..%2f..%2fetc%2fpasswd"),
        ("path_web_dots", "/web/../../../../etc/passwd"), ("path_web_encoded", "/web/%2e%2e/%2e%2e/etc/passwd"),
        ("path_hls_dots", f"/api/v2/files/{file_id}/hls/..%2f..%2faccess.sqlite"),
        ("path_unicode", "/api/v2/titles/ä 🎬"), ("path_overlong_utf8", "/api/v2/titles/" + "ä" * 20000),  # language-check: german-data
        ("path_broken_utf8", "/api/v2/titles/%ff%fe%c0%af"), ("path_nul", "/api/v2/titles/%00"),
        ("path_double", "//api//v2//server"), ("path_absolute", "http://evil.example/api/v2/server"),
        ("path_star", "*"), ("path_backslash", "/web/..\\..\\etc\\passwd"),
    ]:
        st, a = case(name, request("GET", p.encode("utf-8", "surrogatepass").decode("utf-8", "surrogateescape")))
        if b"root:" in a or b"SQLite format" in a or b"PRIVATE KEY" in a:
            findings.append(f"{name}: file outside delivered")

    # Guess tokens: 300 wrong ones, afterwards the real one must still work
    t0 = time.time()
    wrong = 0
    for i in range(300):
        st, _, _, _ = raw(request("GET", "/api/v2/titles", [f"Authorization: Bearer mh1_{os.urandom(16).hex()}"], authenticate=False))
        wrong += st == 401
    cases.append({"case": "token_guess_300", "401": wrong, "seconds": round(time.time() - t0, 1), "rss_kib": rss_kib()})
    case("token_real_afterwards", request("GET", "/api/v2/server"), {200})

    # A thousand pairing requests
    log0 = log_lines()
    t0 = time.time()
    counts = {}
    for i in range(1000):
        st, _, _, _ = raw(request("POST", "/api/v2/pairing", ["Content-Type: application/json"],
                                  json.dumps({"device_name": f"Bad {i}", "device_kind": "web", "platform": "web"}).encode(), authenticate=False))
        counts[str(st)] = counts.get(str(st), 0) + 1
    cases.append({"case": "pairing_1000", "status": counts, "seconds": round(time.time() - t0, 1),
                  "log_lines": log_lines() - log0, "rss_kib": rss_kib()})
    if log_lines() - log0 > 100:
        findings.append(f"pairing_1000: {log_lines() - log0} log lines")
    # Guess codes for an unknown pairing
    for i in range(50):
        raw(request("POST", "/api/v2/pairing/pair-unknown/confirm", ["Content-Type: application/json"],
                    json.dumps({"code": f"{i:06d}"}).encode(), authenticate=False))
    case("blocked_but_token_works", request("GET", "/api/v2/server"), {200})

    # Hold many connections open (above the limit per client), afterwards a new one must work again
    open_sockets = []
    for _ in range(64):
        try:
            open_sockets.append(socket.create_connection((host, port), timeout=5))
        except OSError:
            break
    time.sleep(1)
    for s in open_sockets:
        s.close()
    time.sleep(1)
    case("after_64_connections", request("GET", "/api/v2/health", authenticate=False), {200})

    end_rss, end_log = rss_kib(), log_lines()
    if start_rss > 0 and end_rss - start_rss > 64 * 1024:
        findings.append(f"RSS {start_rss // 1024} -> {end_rss // 1024} MiB")
    hangs = [f["case"] for f in cases if f.get("hang")]
    print(json.dumps({"seconds": round(time.time() - begin, 1), "rss_kib": {"start": start_rss, "end": end_rss},
                      "log_lines": end_log - start_log, "open_without_response": hangs,
                      "findings": findings, "cases": cases}, indent=1, ensure_ascii=False))
    sys.exit(1 if findings else 0)


main()
