// Zweiter Client-Prozess fuer test/einrichtung.test.mjs (Server-Sitzung 53): verhaelt sich wie die App auf dem
// Fernseher. Kein Test fuer sich (kein .test.mjs), nur von dort gestartet:
//
//   node test/einrichtung-app.mjs <basis> <schluessel>
//
// 1. prueft den Schluessel des Servers (SPKI SHA-256, Base64) bei jeder Verbindung, wie die App (K3)
// 2. fragt die Kopplung an (`POST /pairing`, Fernseher) und schreibt `{"schritt":"angefragt",...}` als Zeile
// 3. liest den Code von stdin (der Test liest ihn von der Seite der Einrichtung, wie ein Mensch) und bestaetigt
// 4. handelt fuer den ersten Titel ein Angebot aus und ruft den Stream ab (Range oder HLS-Master)
// Jede Zeile auf stdout ist ein JSON-Objekt; Fehler als `{"schritt":"fehler",...}`, Ende mit Code 0 bzw. 1.
import https from "node:https";
import { createHash, X509Certificate } from "node:crypto";
import { createInterface } from "node:readline";

const [basis, schluessel] = process.argv.slice(2);
const melde = (o) => process.stdout.write(`${JSON.stringify(o)}\n`);

function anfrage(methode, pfad, { json, token, kopf = {}, roh = false } = {}) {
  const url = new URL(/^https?:|^\/api\//.test(pfad) ? pfad : `/api/v1${pfad}`, basis);
  return new Promise((ok, schlecht) => {
    const r = https.request(url, {
      method: methode, rejectUnauthorized: false, timeout: 15000, agent: false,
      headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(json ? { "Content-Type": "application/json" } : {}), ...kopf },
    }, (antwort) => {
      // Pin statt Zertifikatskette: das Zertifikat ist selbst signiert, der Schluessel stand im Log bzw. in Bonjour
      // `pubkey` ist nur der Schluessel selbst; die Kennung ist der Hash der ganzen SubjectPublicKeyInfo (DER)
      const der = antwort.socket.getPeerCertificate()?.raw;
      const spki = der ? new X509Certificate(der).publicKey.export({ type: "spki", format: "der" }) : null;
      const ist = spki ? createHash("sha256").update(spki).digest("base64") : null;
      if (ist !== schluessel) { antwort.destroy(); schlecht(new Error(`Schluessel ${ist} statt ${schluessel}`)); return; }
      const teile = [];
      antwort.on("data", (d) => teile.push(d));
      antwort.on("end", () => {
        const b = Buffer.concat(teile);
        ok({ status: antwort.statusCode, kopf: antwort.headers, bytes: b.length,
          daten: roh ? b.subarray(0, 200).toString("latin1") : (b.length ? JSON.parse(b.toString("utf8")) : null) });
      });
    });
    r.on("timeout", () => r.destroy(new Error(`Zeitgrenze ${methode} ${pfad}`)));
    r.on("error", schlecht);
    r.end(json ? JSON.stringify(json) : undefined);
  });
}

// Faehigkeiten wie ein Apple TV (Auszug): MP4, MKV, HLS; H.264, HEVC; AAC, AC-3, E-AC-3
const FAEHIGKEITEN = { container: ["mp4", "mkv", "m2ts", "hls"], video: ["h264", "hevc"], hdr: ["sdr"], audio: ["aac", "ac3", "eac3"],
  untertitel: ["webvtt"], max_bitrate: 80000000, max_aufloesung: { breite: 3840, hoehe: 2160 } };

try {
  const zeilen = createInterface({ input: process.stdin });
  const naechste = () => new Promise((ok) => zeilen.once("line", ok));
  const p = await anfrage("POST", "/pairing", { json: { geraet_name: "Wohnzimmer", geraet_art: "tv", plattform: "tvos",
    client: { name: "einrichtung-test", version: "1" }, faehigkeiten: FAEHIGKEITEN } });
  if (p.status !== 201 && p.status !== 200) throw new Error(`POST /pairing: ${p.status} ${JSON.stringify(p.daten)}`);
  melde({ schritt: "angefragt", id: p.daten.id, gueltig_bis: p.daten.gueltig_bis });
  const code = (await naechste()).replace(/\D/g, "");
  const b = await anfrage("POST", `/pairing/${encodeURIComponent(p.daten.id)}/bestaetigen`, { json: { code } });
  if (b.status !== 200 && b.status !== 201) throw new Error(`bestaetigen: ${b.status} ${JSON.stringify(b.daten)}`);
  const token = b.daten.token;
  melde({ schritt: "gekoppelt", geraet_id: b.daten.geraet_id, rechte: b.daten.rechte });
  const liste = await anfrage("GET", "/titel?limit=50", { token });
  if (liste.status !== 200 || !liste.daten.eintraege.length) throw new Error(`GET /titel: ${liste.status}`);
  const titel = liste.daten.eintraege.find((t) => t.titel === "Probe") ?? liste.daten.eintraege[0];
  const a = await anfrage("POST", "/wiedergabe/aushandeln", { token, json: { titel_id: titel.id, faehigkeiten: FAEHIGKEITEN } });
  if (a.status !== 200 || !a.daten.angebote?.length) throw new Error(`aushandeln: ${a.status} ${JSON.stringify(a.daten)}`);
  const angebot = [...a.daten.angebote].sort((x, y) => x.rang - y.rang)[0];
  const s = await anfrage("GET", angebot.url, { kopf: angebot.protokoll === "range" ? { Range: "bytes=0-65535" } : {}, roh: true });
  melde({ schritt: "stream", titel: titel.titel, protokoll: angebot.protokoll, art: angebot.art, status: s.status, bytes: s.bytes,
    typ: s.kopf["content-type"], anfang: angebot.protokoll === "hls" ? s.daten.slice(0, 7) : null });
  process.exit(0);
} catch (e) {
  melde({ schritt: "fehler", meldung: e.message });
  process.exit(1);
}
