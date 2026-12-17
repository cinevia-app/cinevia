// node --test test/   (Node 20+, keine Pakete): Bilduntertitel im Kern (kern/untertitel.js)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setzeSprache } from "../kern/sprache.js";
setzeSprache("de");   // die Erwartungen hier sind deutsch; Englisch in test/sprache.test.mjs

import { Verbindung } from "../kern/verbindung.js";
import { istBildSpur, untertitelSpuren, bildspurenFuerWiedergabe, zeitplanLesen, zeitplanAbwarten, erzwungeneSpur, spurText, inhaltsRechteck, lage, Bildplan, BildLader } from "../kern/untertitel.js";

function antwort(status, koerper, kopf = {}) {
  return new Response(JSON.stringify(koerper), {
    status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json", ...kopf },
  });
}

const PLAN = {
  spur: 5, aufloesung: { breite: 720, hoehe: 576 },
  eintraege: [
    { nummer: 3, start: 10, ende: 12, x: 100, y: 450, breite: 520, hoehe: 80, bild: "/api/v1/dateien/dat-1/untertitel/5/bilder/3" },
    { nummer: 0, start: 1, ende: 3, x: 152, y: 446, breite: 416, hoehe: 94, erzwungen: true, bild: "/api/v1/dateien/dat-1/untertitel/5/bilder/0" },
    { nummer: 1, start: 2.5, ende: 4, x: 10, y: 20, breite: 30, hoehe: 40, bild: "/api/v1/dateien/dat-1/untertitel/5/bilder/1" },
    { nummer: 4, start: 50, ende: 52, x: 0, y: 0, breite: 10, hoehe: 10, bild: "/api/v1/dateien/dat-1/untertitel/5/bilder/4" },
  ],
};

test("Bildspuren erkennen, Beschriftung", () => {
  assert.equal(istBildSpur({ format: "pgs", angeboten: ["bilder", "roh"] }), true);
  assert.equal(istBildSpur({ format: "vobsub", angeboten: ["roh"] }), false);
  assert.equal(istBildSpur({ format: "srt", angeboten: ["webvtt"] }), false);
  assert.match(spurText({ sprache: "ger", format: "pgs", erzwungen: true }), /ger · PGS · erzwungen/);
});

test("Spuren lesen; alter Server ohne Weg gibt []", async () => {
  const v = new Verbindung({ token: "t", fetch: async (u) => (u.endsWith("/dateien/dat-1/untertitel")
    ? antwort(200, { eintraege: [{ spur: 5, format: "vobsub", angeboten: ["bilder", "roh"] }] })
    : antwort(404, { code: "nicht_gefunden", detail_code: "pfad_unbekannt", detail: "Unbekannter Pfad" })) });
  assert.equal((await untertitelSpuren(v, "dat-1")).length, 1);
  assert.deepEqual(await untertitelSpuren(v, "dat-2"), []);
  const kaputt = new Verbindung({ token: "t", fetch: async () => antwort(500, { code: "intern" }) });
  await assert.rejects(untertitelSpuren(kaputt, "dat-1"));
});

test("503 untertitel_wird_gelesen: Fortschritt und Retry-After, dann der Plan", async () => {
  let n = 0;
  const aufrufe = [];
  const v = new Verbindung({ token: "t", fetch: async (u) => {
    aufrufe.push(u);
    return ++n < 3
      ? antwort(503, { code: "nicht_verfuegbar", detail_code: "untertitel_wird_gelesen", detail_werte: { datei_id: "dat-1", prozent: n * 40, vor: 0 } }, { "retry-after": "7" })
      : antwort(200, PLAN);
  } });
  const r = await zeitplanLesen(v, "dat-1", 5);
  assert.deepEqual(r, { wirdGelesen: { prozent: 40, vor: 0, sekunden: 7 } });
  assert.match(aufrufe[0], /\/dateien\/dat-1\/untertitel\/5\?format=bilder$/);
  const stand = [], gewartet = [];
  const plan = await zeitplanAbwarten(v, "dat-1", 5, { beiWarten: (s) => stand.push(s.prozent), warte: async (s) => { gewartet.push(s); } });
  assert.deepEqual(stand, [80]);
  assert.deepEqual(gewartet, [7]);
  assert.equal(plan.eintraege.length, 4);
  // ohne Retry-After 5 s
  const ohne = new Verbindung({ token: "t", fetch: async () => antwort(503, { code: "x", detail_code: "untertitel_wird_gelesen", detail_werte: {} }) });
  assert.equal((await zeitplanLesen(ohne, "dat-1", 5)).wirdGelesen.sekunden, 5);
  // anderer Fehler geht weiter, Abbruch bricht ab
  const nicht = new Verbindung({ token: "t", fetch: async () => antwort(406, { code: "format_nicht_verfuegbar" }) });
  await assert.rejects(zeitplanLesen(nicht, "dat-1", 5), (e) => e.status === 406);
  const ac = new AbortController();
  ac.abort();
  await assert.rejects(zeitplanAbwarten(v, "dat-1", 5, { signal: ac.signal }), (e) => e.name === "AbortError");
});

test("Erzwungene Spur: in der Tonsprache, sonst die einzige", () => {
  const s = [
    { spur: 3, format: "pgs", sprache: "ger", erzwungen: false, angeboten: ["bilder"] },
    { spur: 4, format: "pgs", sprache: "ger", erzwungen: true, angeboten: ["bilder"] },
    { spur: 6, format: "pgs", sprache: "eng", erzwungen: true, angeboten: ["bilder"] },
    { spur: 7, format: "srt", sprache: "fre", erzwungen: true, angeboten: ["webvtt"] },
  ];
  assert.equal(erzwungeneSpur(s, "de"), 4);
  assert.equal(erzwungeneSpur(s, "en-US"), 6);
  assert.equal(erzwungeneSpur(s, "fr"), null);     // zwei erzwungene Bildspuren, keine passt
  assert.equal(erzwungeneSpur(s.slice(0, 2), "fr"), 4);
  assert.equal(erzwungeneSpur([], "de"), null);
});

test("Lage: Inhaltsrechteck mit Balken, Achsen getrennt (anamorphe DVD)", () => {
  // 16:9-Bild (1024x576 Anzeige) in einem 800x600-Element: Balken oben und unten
  const r = inhaltsRechteck(800, 600, 1024, 576);
  assert.deepEqual(r, { x: 0, y: 75, breite: 800, hoehe: 450 });
  // 4:3-Bild in 16:9-Element: Balken links und rechts
  assert.deepEqual(inhaltsRechteck(1600, 900, 640, 480), { x: 200, y: 0, breite: 1200, hoehe: 900 });
  assert.deepEqual(inhaltsRechteck(0, 0, 640, 480), { x: 0, y: 0, breite: 0, hoehe: 0 });
  assert.deepEqual(inhaltsRechteck(100, 50, 0, 0), { x: 0, y: 0, breite: 100, hoehe: 50 });
  // DVD 720x576 auf 16:9 gestreckt: x mit 800/720, y mit 450/576
  const l = lage(PLAN.eintraege[1], PLAN.aufloesung, r);
  assert.ok(Math.abs(l.x - 152 * 800 / 720) < 1e-9 && Math.abs(l.y - (75 + 446 * 450 / 576)) < 1e-9);
  assert.ok(Math.abs(l.breite - 416 * 800 / 720) < 1e-9 && Math.abs(l.hoehe - 94 * 450 / 576) < 1e-9);
});

test("Bildplan: aktive Eintraege, nur erzwungene, Vorrat", () => {
  const p = new Bildplan(PLAN);
  assert.deepEqual(p.eintraege.map((e) => e.nummer), [0, 1, 3, 4]);
  assert.equal(p.erzwungene, 1);
  assert.deepEqual(p.aktive(0.5), []);
  assert.deepEqual(p.aktive(1).map((e) => e.nummer), [0]);
  assert.deepEqual(p.aktive(2.7).map((e) => e.nummer), [0, 1]);
  assert.deepEqual(p.aktive(3).map((e) => e.nummer), [1]);            // Ende gehoert nicht dazu
  assert.deepEqual(p.aktive(2.7, { nurErzwungen: true }).map((e) => e.nummer), [0]);
  assert.deepEqual(p.aktive(100), []);
  assert.deepEqual(p.vorrat(2.7, { n: 4, sekunden: 30 }).map((e) => e.nummer), [0, 1, 3]);
  assert.deepEqual(p.vorrat(5, { n: 4, sekunden: 60 }).map((e) => e.nummer), [3, 4]);
  assert.deepEqual(p.vorrat(5, { nurErzwungen: true }).map((e) => e.nummer), []);
  assert.deepEqual(new Bildplan(null).aktive(1), []);
});

test("BildLader: hoechstens zwei im Flug, Wuensche ersetzen die Schlange, behalten und freigeben", async () => {
  const offen = new Map();
  const freigegeben = [];
  const fertig = [];
  const l = new BildLader({
    holen: (e) => new Promise((ok) => offen.set(e.nummer, ok)),
    freigeben: (w) => freigegeben.push(w),
    behalten: 2,
    beiFertig: (e) => fertig.push(e.nummer),
  });
  const e = (n) => ({ nummer: n });
  l.wuensche([e(1), e(2), e(3), e(4)]);
  await Promise.resolve(); await Promise.resolve();
  assert.equal(l.imFlug, 2);
  assert.deepEqual([...offen.keys()], [1, 2]);
  // neue Wuensche: 3 und 4 fallen aus der Schlange, 9 kommt nach
  l.wuensche([e(9)]);
  offen.get(1)("w1");
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual([...offen.keys()], [1, 2, 9]);
  assert.equal(l.wert(1), "w1");
  assert.equal(l.wert(3), undefined);
  offen.get(2)("w2");
  offen.get(9)("w9");
  await new Promise((r) => setTimeout(r, 0));
  // behalten 2: 1 ist am laengsten nicht gebraucht und fliegt
  assert.deepEqual(fertig, [1, 2, 9]);
  assert.deepEqual(freigegeben, ["w1"]);
  assert.equal(l.wert(2), "w2");
  // schon fertig oder laufend: nicht noch einmal
  const vorher = l.angefragt;
  l.wuensche([e(2), e(9)]);
  await Promise.resolve();
  assert.equal(l.angefragt, vorher);
  l.stop();
  assert.deepEqual(freigegeben.sort(), ["w1", "w2", "w9"]);
  assert.equal(l.imFlug, 0);
});

test("BildLader: Fehler melden, null nicht behalten, nach stop() nichts mehr behalten", async () => {
  const fehler = [];
  const freigegeben = [];
  let ok;
  const l = new BildLader({
    holen: (e) => (e.nummer === 1 ? Promise.reject(new Error("weg")) : e.nummer === 2 ? Promise.resolve(null) : new Promise((r) => { ok = r; })),
    freigeben: (w) => freigegeben.push(w),
    beiFehler: (e, f) => fehler.push(`${e.nummer}:${f.message}`),
  });
  l.wuensche([{ nummer: 1 }, { nummer: 2 }, { nummer: 3 }]);
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual(fehler, ["1:weg"]);
  assert.equal(l.wert(2), undefined);
  l.stop();
  ok("spaet");
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(l.wert(3), undefined);
  assert.deepEqual(freigegeben, ["spaet"]);
});

test("Bildspuren fuer die Wiedergabe: eigene, sonst die des Originals einer Umwandlung", async () => {
  const v = new Verbindung({ token: "t", fetch: async (u) => {
    if (u.endsWith("/dateien/dat-1/untertitel")) return antwort(200, { eintraege: [{ spur: 2, format: "srt", angeboten: ["webvtt"] }] });
    if (u.endsWith("/dateien/dat-1")) return antwort(200, { id: "dat-1", abgeleitet_von: "dat-9" });
    if (u.endsWith("/dateien/dat-9/untertitel")) return antwort(200, { eintraege: [{ spur: 32, format: "vobsub", angeboten: ["bilder", "roh"] }] });
    if (u.endsWith("/dateien/dat-5/untertitel")) return antwort(200, { eintraege: [{ spur: 4, format: "pgs", angeboten: ["bilder"] }] });
    if (u.endsWith("/dateien/dat-6/untertitel")) return antwort(200, { eintraege: [] });
    if (u.endsWith("/dateien/dat-6")) return antwort(200, { id: "dat-6", abgeleitet_von: null });
    return antwort(404, { code: "nicht_gefunden" });
  } });
  assert.deepEqual(await bildspurenFuerWiedergabe(v, "dat-5"), { dateiId: "dat-5", spuren: [{ spur: 4, format: "pgs", angeboten: ["bilder"] }] });
  const u = await bildspurenFuerWiedergabe(v, "dat-1");
  assert.equal(u.dateiId, "dat-9");
  assert.deepEqual(u.spuren.map((s) => s.spur), [32]);
  assert.deepEqual(await bildspurenFuerWiedergabe(v, "dat-6"), { dateiId: "dat-6", spuren: [] });
});
