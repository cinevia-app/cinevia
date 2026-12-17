// Sprache der Oberflaeche (Server-Sitzung 55, Liste 55 Punkt 4): kern/texte.js vollstaendig in beiden Sprachen,
// jeder benutzte Schluessel vorhanden, Wahl nach Browser und Umschalter, Kern-Texte auf Englisch.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { TEXTE } from "../kern/texte.js";
import { t, setzeSprache, sprache, browsersprache, dezimal, locale, codeText, SPRACHEN } from "../kern/sprache.js";
import { einlesenStand, kopplungEnde, umwandlerZeilen } from "../kern/einrichtung.js";
import { metadatenZeilen, datumText, versatzText, trefferHinweis } from "../kern/katalog.js";
import { ProtokollFehler } from "../kern/verbindung.js";
import { neustartAnsage, knopfName } from "../kern/tastatur.js";
import { textspurText } from "../kern/textspuren.js";

const lies = (pfad) => readFileSync(new URL(pfad, import.meta.url), "utf8");
const app = lies("../app.js");
const html = lies("../index.html");
const kern = readdirSync(new URL("../kern/", import.meta.url)).filter((f) => f.endsWith(".js") && f !== "texte.js")
  .map((f) => [f, lies(`../kern/${f}`)]);

test("de und en haben dieselben Schluessel, dieselben Platzhalter und Marker", () => {
  assert.deepEqual(SPRACHEN, ["de", "en"]);
  assert.deepEqual(Object.keys(TEXTE.en).sort(), Object.keys(TEXTE.de).sort());
  const platzhalter = (v) => (typeof v === "string" ? [...v.matchAll(/\{([a-z_0-9]+)\}/g)].map((m) => m[1]).sort() : "fn");
  const marker = (v) => (typeof v === "string" ? [...v.matchAll(/\{(a|code):([^|}]*)/g)].map((m) => `${m[1]}:${m[2]}`).sort() : "fn");
  for (const k of Object.keys(TEXTE.de)) {
    assert.deepEqual(platzhalter(TEXTE.en[k]), platzhalter(TEXTE.de[k]), k);
    assert.deepEqual(marker(TEXTE.en[k]), marker(TEXTE.de[k]), k);
    assert.ok(String(TEXTE.en[k]).trim() !== "", `${k} leer`);
  }
});

test("die englischen Texte enthalten keine deutschen Reste", () => {
  for (const [k, v] of Object.entries(TEXTE.en)) {
    if (typeof v !== "string") continue;
    assert.doesNotMatch(v, /[äöüÄÖÜß]|\b(der|die|und|nicht|bitte|noch)\b/, k);
  }
});

test("jeder benutzte Schluessel steht in kern/texte.js", () => {
  const benutzt = new Set();
  for (const [, src] of [["app.js", app], ...kern]) {
    for (const m of src.matchAll(/\btx?\("([a-z_0-9]+\.[a-z_0-9.]+)"/g)) benutzt.add(m[1]);
  }
  for (const m of html.matchAll(/\sdata-t(?:-[a-z-]+)?="([^"]+)"/g)) benutzt.add(m[1]);
  assert.ok(benutzt.size > 300, `nur ${benutzt.size} gefunden`);
  const fehlt = [...benutzt].filter((k) => !(k in TEXTE.de));
  assert.deepEqual(fehlt, []);
});

test("Waechter: app.js ruft die Texte nur als tx() (t ist dort oft eine lokale Variable)", () => {
  // gefunden in Server-Sitzung 55: zwei uebrig gebliebene t("stand…") warfen "t is not defined" beim Start
  const ohneKommentare = app.replace(/\/\/.*$/gm, "");
  assert.doesNotMatch(ohneKommentare, /(^|[^\w.$])t\("/m);
  assert.match(app, /import \{[^}]*\bt as tx\b[^}]*\} from "\.\/kern\/sprache\.js"/);
});

test("Wahl: Browser, Umschalter, unbekannte Sprache", () => {
  assert.equal(browsersprache(["en-GB", "de-DE"]), "en");
  assert.equal(browsersprache(["de-AT", "en"]), "de");
  assert.equal(browsersprache(["fr-FR", "en-US"]), "en");
  assert.equal(browsersprache(["fr-FR"]), "de");
  assert.equal(browsersprache([]), "de");
  assert.equal(setzeSprache("en"), "en");
  assert.equal(setzeSprache("xx"), browsersprache());
  assert.equal(setzeSprache(null), browsersprache());
  setzeSprache("de");
  assert.equal(sprache(), "de");
});

test("t(): Platzhalter, fehlender Text faellt auf Deutsch und dann auf den Schluessel zurueck", () => {
  assert.equal(t("ein.gekoppelt", { geraet: "Fernseher" }, "de"), "Fernseher ist gekoppelt.");
  assert.equal(t("ein.gekoppelt", { geraet: "TV" }, "en"), "TV is paired.");
  assert.equal(t("gibt.es.nicht", null, "en"), "gibt.es.nicht");
  assert.equal(codeText("ein.art_", "tv", null, "en"), "TV");
  assert.equal(codeText("ein.art_", "neu_in_v2", null, "en"), "neu_in_v2");
  assert.equal(dezimal(758.64, 1, "de"), "758,6");
  assert.equal(dezimal(758.64, 1, "en"), "758.6");
  assert.equal(locale("en"), "en-GB");
  assert.equal(locale("de"), "de-DE");
});

test("Kern-Texte auf Englisch", () => {
  setzeSprache("en");
  try {
    assert.match(einlesenStand({ einlesen: { laeuft_seit: "x", schritt: "technik", technik_fertig: 3, technik_gesamt: 9 } }, { titel: 4 }).text,
      /^Scanning: is reading the technical details of the films \(3 of 9\), 4 titles so far\./);
    assert.equal(einlesenStand({ einlesen: { zuletzt: "b" } }, { vorher: "a", titel: 0 }).text.startsWith("Scanning finished, but no films"), true);
    assert.equal(kopplungEnde({ geraet_name: "Wohnzimmer", geraet_art: "tv" }, "gekoppelt"), "Wohnzimmer (TV) is paired.");
    assert.deepEqual(umwandlerZeilen({ umwandlung_je_tag: null })[0], ["Convert only at night", "no, any time"]);
    const zeilen = Object.fromEntries(metadatenZeilen({ regie: ["A"], laufzeit: 6720, fsk: 0, erscheinungsdatum: "1982-06-25" }));
    assert.deepEqual(Object.keys(zeilen), ["Director", "Running time", "Released", "FSK (German age rating)"]);
    assert.equal(zeilen.Released, "25 June 1982");
    assert.equal(zeilen["FSK (German age rating)"], "no age restriction");
    assert.equal(datumText("1999"), "1999");
    assert.equal(versatzText({ ton_ms: -120, untertitel_ms: 500 }), "Audio −120 ms · Subtitles +500 ms");
    assert.equal(trefferHinweis("tippfehler"), "similar spelling");
    assert.equal(new ProtokollFehler(401, {}).hinweis, "Token invalid or revoked – please pair again.");
    assert.equal(neustartAnsage(5, null, "x"), "The server is reachable again.");
    assert.equal(knopfName("auftrag", "Retry", { id: 7, art: "video_umwandeln" }), "Retry: job 7 (video_umwandeln)");
    assert.equal(textspurText({ label: "", sprache: "en", erzwungen: true }), "en (forced)");
  } finally {
    setzeSprache("de");
  }
});

test("index.html: Umschalter im Kopf, Texte mit Schluessel, deutscher Text als Vorgabe ohne Skript", () => {
  assert.match(html, /<select id="sprache"><\/select>/);
  assert.match(html, /data-t="kopf\.sprache"/);
  // der Text im HTML ist der deutsche (so steht die Seite auch, bevor app.js laeuft)
  for (const m of html.matchAll(/<(\w+)[^>]*\sdata-t="([^"]+)"[^>]*>([^<]*)</g)) {
    const [, , k, text] = m;
    if (!text.trim() || typeof TEXTE.de[k] !== "string" || /\{(a|code):/.test(TEXTE.de[k])) continue;
    const eng = (x) => x.replace(/\s+/g, " ").trim();
    assert.equal(eng(text), eng(TEXTE.de[k]), k);
  }
});
