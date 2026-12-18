// Second client process for test/setup.test.mjs (server session 53): behaves like the app on the TV.
// Not a test of its own (no .test.mjs), only started from there:
//
//   node test/setup-app.mjs <base> <key>
//
// 1. checks the server's key (SPKI SHA-256, Base64) on every connection, like the app (K3)
// 2. requests pairing (`POST /pairing`, TV) and writes `{"step":"requested",...}` as a line
// 3. reads the code from stdin (the test reads it from the setup page, like a person) and confirms it
// 4. negotiates an offer for the first title and fetches the stream (Range or HLS master)
// Every line on stdout is a JSON object; errors as `{"step":"error",...}`, exit code 0 or 1.
import https from "node:https";
import { createHash, X509Certificate } from "node:crypto";
import { createInterface } from "node:readline";

const [base, key] = process.argv.slice(2);
const report = (o) => process.stdout.write(`${JSON.stringify(o)}\n`);

function request(method, path, { json, token, header = {}, raw = false } = {}) {
  const url = new URL(/^https?:|^\/api\//.test(path) ? path : `/api/v2${path}`, base);
  return new Promise((ok, bad) => {
    const r = https.request(url, {
      method: method, rejectUnauthorized: false, timeout: 15000, agent: false,
      headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(json ? { "Content-Type": "application/json" } : {}), ...header },
    }, (response) => {
      // Pin instead of a certificate chain: the certificate is self-signed, the key was in the log or in Bonjour.
      // `pubkey` is only the key itself; the identifier is the hash of the whole SubjectPublicKeyInfo (binary ASN.1)
      const certRaw = response.socket.getPeerCertificate()?.raw;
      const spki = certRaw ? new X509Certificate(certRaw).publicKey.export({ type: "spki", format: "der" }) : null;   // language-check: german-data (Node key format "der", not German)
      const actual = spki ? createHash("sha256").update(spki).digest("base64") : null;
      if (actual !== key) { response.destroy(); bad(new Error(`key ${actual} instead of ${key}`)); return; }
      const parts = [];
      response.on("data", (d) => parts.push(d));
      response.on("end", () => {
        const b = Buffer.concat(parts);
        ok({ status: response.statusCode, header: response.headers, bytes: b.length,
          data: raw ? b.subarray(0, 200).toString("latin1") : (b.length ? JSON.parse(b.toString("utf8")) : null) });
      });
    });
    r.on("timeout", () => r.destroy(new Error(`timeout ${method} ${path}`)));
    r.on("error", bad);
    r.end(json ? JSON.stringify(json) : undefined);
  });
}

// Capabilities like an Apple TV (excerpt): MP4, MKV, HLS; H.264, HEVC; AAC, AC-3, E-AC-3
const CAPABILITIES = { container: ["mp4", "mkv", "m2ts", "hls"], video: ["h264", "hevc"], hdr: ["sdr"], audio: ["aac", "ac3", "eac3"],
  subtitles: ["webvtt"], max_bitrate: 80000000, max_resolution: { width: 3840, height: 2160 } };

try {
  const lines = createInterface({ input: process.stdin });
  const next = () => new Promise((ok) => lines.once("line", ok));
  const p = await request("POST", "/pairing", { json: { device_name: "Living room", device_kind: "tv", platform: "tvos",
    client: { name: "setup-test", version: "1" }, capabilities: CAPABILITIES } });
  if (p.status !== 201 && p.status !== 200) throw new Error(`POST /pairing: ${p.status} ${JSON.stringify(p.data)}`);
  report({ step: "requested", id: p.data.id, valid_until: p.data.valid_until });
  const code = (await next()).replace(/\D/g, "");
  const b = await request("POST", `/pairing/${encodeURIComponent(p.data.id)}/confirm`, { json: { code } });
  if (b.status !== 200 && b.status !== 201) throw new Error(`confirm: ${b.status} ${JSON.stringify(b.data)}`);
  const token = b.data.token;
  report({ step: "paired", device_id: b.data.device_id, permissions: b.data.permissions });
  const list = await request("GET", "/titles?limit=50", { token });
  if (list.status !== 200 || !list.data.items.length) throw new Error(`GET /titles: ${list.status}`);
  const title = list.data.items.find((t) => t.title === "Sample") ?? list.data.items[0];
  const a = await request("POST", "/playback/negotiate", { token, json: { title_id: title.id, capabilities: CAPABILITIES } });
  if (a.status !== 200 || !a.data.offers?.length) throw new Error(`negotiate: ${a.status} ${JSON.stringify(a.data)}`);
  const offer = [...a.data.offers].sort((x, y) => x.rank - y.rank)[0];
  const s = await request("GET", offer.url, { header: offer.protocol === "range" ? { Range: "bytes=0-65535" } : {}, raw: true });
  report({ step: "stream", title: title.title, protocol: offer.protocol, kind: offer.kind, status: s.status, bytes: s.bytes,
    type: s.header["content-type"], start: offer.protocol === "hls" ? s.data.slice(0, 7) : null });
  process.exit(0);
} catch (e) {
  report({ step: "error", message: e.message });
  process.exit(1);
}
