// Vollstaendigkeit gegen protokoll/openapi.yaml (Server-Sitzung 47, Auftrag 41 Punkt 2): jeder Pfad, den kern/
// aufruft, steht dort, und jede Art eines Auftrags laesst sich in der Liste filtern. Ohne YAML-Leser: die Pfade
// stehen in openapi.yaml als Schluessel mit zwei Leerzeichen Einzug.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";

const wurzel = new URL("../", import.meta.url);
const openapi = readFileSync(new URL("../../protokoll/openapi.yaml", wurzel), "utf8");
const muster = (p) => p.replace(/\{[^}]+\}/g, "{}");
const pfade = new Set([...openapi.matchAll(/^ {2}(\/[^:\s]*):\s*$/gm)].map((m) => muster(m[1])));

/** Pfade aus `v.lies("/...")`, `v.anfrage("GET", "/...")` und `` `/...${x}` `` in kern/. */
function aufgerufen() {
  const aus = new Map();
  for (const datei of readdirSync(new URL("kern/", wurzel)).filter((d) => d.endsWith(".js"))) {
    const text = readFileSync(new URL(`kern/${datei}`, wurzel), "utf8");
    for (const m of text.matchAll(/(?:\.lies|\.anfrage|\.bild|\.strom)\(\s*(?:"[A-Z]+",\s*)?([`"])(\/[^`"]*)\1/g)) {
      const p = muster(m[2].replace(/\$\{[^}]*\}/g, "{x}").split("?")[0]);
      if (!aus.has(p)) aus.set(p, datei);
    }
  }
  return aus;
}

test("openapi: jeder Pfad aus kern/ steht in openapi.yaml", () => {
  assert.ok(pfade.size > 50, `nur ${pfade.size} Pfade gelesen`);
  const a = aufgerufen();
  assert.ok(a.has("/auftraege") && a.has("/ich") && a.has("/auftraege/uebersicht"), [...a.keys()].join(" "));
  // ein Parameter in openapi passt auf jedes Segment (`/listen/{liste}` auf `/listen/merkliste`)
  const passt = (p) => [...pfade].some((o) => {
    const x = p.split("/"), y = o.split("/");
    return x.length === y.length && y.every((t, i) => t === "{}" || t === x[i]);
  });
  const fehlen = [...a].filter(([p]) => !passt(p)).map(([p, d]) => `${p} (${d})`);
  assert.deepEqual(fehlen, []);
});

test("openapi: jede Auftragsart ist im Filter der Liste, untertitel_erkennen neben video_umwandeln", () => {
  const block = /^ {4}AuftragArt:[\s\S]*?enum: \[([^\]]+)\]/m.exec(openapi);
  assert.ok(block, "AuftragArt nicht gefunden");
  const arten = block[1].split(",").map((x) => x.trim());
  assert.ok(arten.includes("untertitel_erkennen") && arten.includes("video_umwandeln"));
  const html = readFileSync(new URL("index.html", wurzel), "utf8");
  const auswahl = /<select id="auftraege-art">([\s\S]*?)<\/select>/.exec(html)?.[1] || "";
  const imFilter = [...auswahl.matchAll(/value="([a-z_]*)"/g)].map((m) => m[1]).filter(Boolean);
  // umwandlung und import legt der Server nur fuer sich an (alte Arten, anreicherung, pruefsumme): im Filter nicht noetig
  const ohne = arten.filter((a) => !imFilter.includes(a) && !["umwandlung", "import", "anreicherung", "pruefsumme"].includes(a));
  assert.deepEqual(ohne, []);
  for (const a of imFilter) assert.ok(arten.includes(a), `${a} gibt es in openapi nicht`);
});

test("openapi: Felder, die die Auftragsliste liest, stehen im Schema", () => {
  const schema = (name) => new RegExp(`^ {4}${name}:[\\s\\S]*?(?=^ {4}[A-Z])`, "m").exec(openapi)?.[0] || "";
  const auftrag = schema("AuftragAnlage") + schema("Auftrag");
  for (const f of ["art", "titel_id", "datei_id", "parameter", "status", "fortschritt", "meldung", "meldung_code", "restzeit", "platz",
    "begonnen_am", "beendet_am"]) assert.match(auftrag, new RegExp(`\\b${f}:`), f);
  assert.match(auftrag, /untertitel_erkennen|AuftragArt/);
  const umwandler = schema("Umwandlerstand");
  for (const f of ["name", "arten", "fehlt", "zuletzt"]) assert.match(umwandler, new RegExp(`\\b${f}:`), f);
  assert.match(schema("Ich"), /\brechte:/);
});
