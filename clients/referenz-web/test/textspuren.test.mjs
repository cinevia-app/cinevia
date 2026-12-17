// node --test test/   (Node 20+, keine Pakete): Untertitel-Gruppe im HLS (kern/textspuren.js, Server-Sitzung 40)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setzeSprache } from "../kern/sprache.js";
setzeSprache("de");   // die Erwartungen hier sind deutsch; Englisch in test/sprache.test.mjs

import { textspuren, textspurText, erzwungeneTextspur, vorgabeTextspur, wahlAus } from "../kern/textspuren.js";
import { ladeUntertitelWahl, speichereUntertitelWahl } from "../kern/speicher.js";

// Wie WebKit die Gruppe `ut` des Servers zeigt: MKV-Spuren und Untertiteldateien (NAME aus HLS.swift)
const GRUPPE = [
  { kind: "metadata", language: "", label: "id3" },
  { kind: "subtitles", language: "de", label: "de" },
  { kind: "forced", language: "en", label: "en erzwungen" },
  { kind: "captions", language: "de", label: "de SDH (Datei)" },
  { kind: "subtitles", language: "en", label: "en (Datei)" },
  { kind: "forced", language: "de", label: "de erzwungen (Datei)" },
];

test("Spuren der Gruppe erkennen: erzwungen, SDH, Datei, Index in textTracks", () => {
  const s = textspuren(GRUPPE);
  assert.deepEqual(s.map((x) => x.index), [1, 2, 3, 4, 5]);
  assert.deepEqual(s.map((x) => x.erzwungen), [false, true, false, false, true]);
  assert.deepEqual(s.map((x) => x.sdh), [false, false, true, false, false]);
  assert.deepEqual(s.map((x) => x.datei), [false, false, true, true, true]);
  // Safari ohne eigene Art "forced": der Name sagt es
  assert.equal(textspuren([{ kind: "subtitles", language: "en", label: "en erzwungen (Datei)" }])[0].erzwungen, true);
  assert.equal(textspuren([{ kind: "subtitles", language: "en", label: "English Forced" }])[0].erzwungen, true);
  assert.equal(textspuren([{ kind: "subtitles", language: "de", label: "de SDH" }])[0].sdh, true);
  assert.deepEqual(textspuren(null), []);
});

test("Beschriftung ohne Doppelungen", () => {
  const [de, en, sdh] = textspuren(GRUPPE);
  assert.equal(textspurText(de), "de");
  assert.equal(textspurText(en), "en erzwungen");
  assert.equal(textspurText(sdh), "de SDH (Datei)");
  assert.equal(textspurText({ label: "Deutsch", sprache: "de", erzwungen: true, sdh: false }), "Deutsch (de, erzwungen)");
  assert.equal(textspurText({ label: "", sprache: null }), "Spur");
});

test("Erzwungene Spur nach der Tonsprache", () => {
  const s = textspuren(GRUPPE);
  assert.equal(erzwungeneTextspur(s, "en"), 2);
  assert.equal(erzwungeneTextspur(s, "ger"), 5);
  assert.equal(erzwungeneTextspur(s, "de-DE"), 5);
  assert.equal(erzwungeneTextspur(s, "fr"), null);
  // ohne Tonsprache nur, wenn es genau eine gibt
  assert.equal(erzwungeneTextspur(s, null), null);
  assert.equal(erzwungeneTextspur(s.filter((x) => x.index !== 5), null), 2);
});

test("Vorgabe: gemerkte Sprache, sonst erzwungen automatisch; aus heisst nur erzwungen", () => {
  const s = textspuren(GRUPPE);
  // nichts gemerkt: erzwungene in der Tonsprache, automatisch
  assert.deepEqual(vorgabeTextspur(s, { tonSprache: "en" }), { index: 2, auto: true });
  assert.deepEqual(vorgabeTextspur(s, { tonSprache: "fr" }), { index: null, auto: false });
  // gemerkt Deutsch: die volle deutsche Spur, nicht SDH und nicht erzwungen
  assert.deepEqual(vorgabeTextspur(s, { wahl: { sprache: "de", sdh: false }, tonSprache: "en" }), { index: 1, auto: false });
  // gemerkt Deutsch SDH: die SDH-Spur; Englisch: die Datei (die einzige nicht erzwungene)
  assert.deepEqual(vorgabeTextspur(s, { wahl: { sprache: "de", sdh: true } }), { index: 3, auto: false });
  assert.deepEqual(vorgabeTextspur(s, { wahl: { sprache: "eng", sdh: true } }), { index: 4, auto: false });
  // gemerkt eine Sprache, die der Film nicht hat: wie ohne Wahl
  assert.deepEqual(vorgabeTextspur(s, { wahl: { sprache: "fr", sdh: false }, tonSprache: "de" }), { index: 5, auto: true });
  // aus: trotzdem erzwungene Einblendungen in der Tonsprache
  assert.deepEqual(vorgabeTextspur(s, { wahl: { aus: true }, tonSprache: "de" }), { index: 5, auto: true });
  assert.deepEqual(vorgabeTextspur([], { wahl: { sprache: "de" } }), { index: null, auto: false });
});

test("Wahl merken: Sprache und SDH oder aus, erzwungene nicht", () => {
  const s = textspuren(GRUPPE);
  assert.deepEqual(wahlAus(null), { aus: true });
  assert.deepEqual(wahlAus(s[0]), { sprache: "de", sdh: false });
  assert.deepEqual(wahlAus(s[2]), { sprache: "de", sdh: true });
  assert.equal(wahlAus(s[1]), null);
  assert.equal(wahlAus({ sprache: null, erzwungen: false }), null);
});

test("Wahl im localStorage", () => {
  const daten = new Map();
  globalThis.localStorage = { getItem: (k) => daten.get(k) ?? null, setItem: (k, v) => daten.set(k, String(v)), removeItem: (k) => daten.delete(k) };
  try {
    assert.equal(ladeUntertitelWahl(), null);
    speichereUntertitelWahl({ sprache: "de", sdh: true });
    assert.deepEqual(ladeUntertitelWahl(), { sprache: "de", sdh: true });
    speichereUntertitelWahl({ aus: true });
    assert.deepEqual(ladeUntertitelWahl(), { aus: true });
    daten.set("referenz-web.untertitel", "{kaputt");
    assert.equal(ladeUntertitelWahl(), null);
    speichereUntertitelWahl(null);
    assert.equal(daten.has("referenz-web.untertitel"), false);
  } finally { delete globalThis.localStorage; }
});
