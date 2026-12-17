// Bedienung ohne Maus und mit Vorlesen (Server-Sitzung 43): node --test test/*.test.mjs (Node 20+, keine Pakete)
//
// Teil 1: kern/tastatur.js (Escape, Fokus, Vorlesen mit Drossel, Knopfnamen).
// Teil 2: Waechter ueber index.html und app.js. Ein DOM gibt es hier nicht; was sich ohne Browser pruefen laesst, steht
// hier (jedes Feld hat einen Namen, jede Ansicht eine fokussierbare Ueberschrift, Klicks nur auf Knoepfe und Verweise,
// kein positiver tabindex, Live-Regionen da). Den echten Fokus prueft der Ablauftest im Browser (test/safari.js).
import { test } from "node:test";
import assert from "node:assert/strict";
import { setzeSprache } from "../kern/sprache.js";
setzeSprache("de");   // die Erwartungen hier sind deutsch; Englisch in test/sprache.test.mjs
import { readFileSync } from "node:fs";

import { escapeZiel, fokusZiel, fokusWechsel, Ansager, neustartAnsage, neueKopplungen, codeVorlesen, knopfName } from "../kern/tastatur.js";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");

// MARK: kern/tastatur.js

test("Escape schliesst von innen nach aussen", () => {
  assert.equal(escapeZiel({}), null);
  assert.equal(escapeZiel({ feld: true, details: true, quelle: "qu-1" }), null);   // Suchfeld, Auswahlliste: dem Feld
  assert.deepEqual(escapeZiel({ details: true, vorschau: "einreihen", quelle: "qu-1" }), { schliesse: "details", fokus: "summary" });
  assert.deepEqual(escapeZiel({ vorschau: "einreihen" }), { schliesse: "einreihung", fokus: "einreihen-vorschau" });
  assert.deepEqual(escapeZiel({ vorschau: "aufraeumen", quelle: "qu-1" }), { schliesse: "aufraeumen-ergebnis", fokus: "aufraeumen-vorschau" });
  assert.deepEqual(escapeZiel({ quelle: "qu-mediathek" }), { schliesse: "quelle", fokus: "qu-mediathek" });
  // jedes Fokusziel gibt es in index.html
  for (const id of ["einreihen-vorschau", "aufraeumen-vorschau"]) assert.match(html, new RegExp(`id="${id}"`), id);
});

test("Fokus springt nur beim Wechsel der Ansicht", () => {
  assert.equal(fokusZiel("auftraege"), "ansicht-auftraege");
  assert.equal(fokusZiel(null), null);
  assert.equal(fokusWechsel("liste", "titel"), true);
  assert.equal(fokusWechsel(undefined, "verbinden"), true);
  assert.equal(fokusWechsel("liste", "liste"), false);   // Neuzeichnen beim Tippen in der Suche
  assert.equal(fokusWechsel("liste", null), false);
});

test("Ansager: gleicher Text nicht doppelt, Staende gedrosselt, Zustandswechsel sofort", () => {
  const a = new Ansager({ gleichSekunden: 2, abstandSekunden: 15 });
  assert.equal(a.sage("Gespeichert.", 100), "Gespeichert.");
  assert.equal(a.sage("Gespeichert.", 101), null);
  assert.equal(a.sage("Gespeichert.", 102.5), "Gespeichert.");
  assert.equal(a.sage("  ", 103), null);
  assert.equal(a.sage(null, 103), null);
  // Einlesen: jede Sekunde ein neuer Stand, vorgelesen alle 15 s
  const gesagt = [];
  for (let t = 0; t <= 40; t++) {
    const x = a.stand("scan-auf-1", "laeuft", `Einlesen: ${t * 10} von 400 Dateien`, 1000 + t);
    if (x) gesagt.push(t);
  }
  assert.deepEqual(gesagt, [0, 15, 30]);
  // fertig: sofort, auch innerhalb der 15 s
  assert.equal(a.stand("scan-auf-1", "fertig", "Einlesen fertig", 1041), "Einlesen fertig");
  // gleicher Zustand und gleicher Text: nie wieder, auch nach langer Zeit
  assert.equal(a.stand("scan-auf-1", "fertig", "Einlesen fertig", 2000), null);
  // ein anderer Schluessel zaehlt fuer sich
  assert.equal(a.stand("aktualisierung", "laeuft/laden", "Aktualisierung: laedt", 1042), "Aktualisierung: laedt");
  a.vergiss("aktualisierung");
  assert.equal(a.stand("aktualisierung", "laeuft/laden", "Aktualisierung: laedt", 1050), "Aktualisierung: laedt");
});

test("Neustart: vorgelesen beim Erscheinen, bei 10 s Rest und beim Ende, nicht jede Sekunde", () => {
  const text = (r) => `Server startet in ${r} s neu`;
  const gesagt = [];
  let vorher = null;
  for (const rest of [30, 29, 28, 15, 11, 10, 9, 5, 1, 0, null]) {
    const x = neustartAnsage(vorher, rest, rest == null ? null : text(rest));
    if (x) gesagt.push(x);
    vorher = rest;
  }
  assert.deepEqual(gesagt, ["Server startet in 30 s neu", "Server startet in 10 s neu", "Der Server ist wieder erreichbar."]);
  // kurze Ankuendigung (10 s ohne Stream): einmal beim Erscheinen
  assert.equal(neustartAnsage(null, 10, text(10)), text(10));
  assert.equal(neustartAnsage(10, 9, text(9)), null);
  assert.equal(neustartAnsage(null, null, null), null);
});

test("Kopplungen: nur neue vorlesen, Code in Dreiergruppen", () => {
  const liste = [{ id: "pair-1", code: "381204" }, { id: "pair-2", code: "000111" }];
  assert.deepEqual(neueKopplungen([], liste).map((k) => k.id), ["pair-1", "pair-2"]);
  assert.deepEqual(neueKopplungen(["pair-1"], liste).map((k) => k.id), ["pair-2"]);
  assert.deepEqual(neueKopplungen(["pair-1", "pair-2"], liste), []);
  assert.deepEqual(neueKopplungen(null, [null, { code: "1" }]), []);
  assert.equal(codeVorlesen("381204"), "381 204");
  assert.equal(codeVorlesen("381 204"), "381 204");
  assert.equal(codeVorlesen("12"), "12");
});

test("Knopfnamen mit Zusammenhang", () => {
  assert.equal(knopfName("auftrag", "Wiederholen", { id: "auf-12", art: "video_umwandeln", titel_id: "tit-7" }),
    "Wiederholen: Auftrag auf-12 (video_umwandeln, tit-7)");
  assert.equal(knopfName("auftrag", "Abbrechen", { id: "auf-3" }), "Abbrechen: Auftrag auf-3");
  assert.equal(knopfName("gruppe", "Zusammenlegen", { titel: [{ id: "tit-1", titel: "Alien" }, { id: "tit-2" }] }),
    "Zusammenlegen: Alien und tit-2");
  assert.equal(knopfName("anderes", "OK"), "OK");
});

// MARK: Waechter ueber index.html und app.js

test("jedes Eingabefeld in index.html hat einen Namen (label for, umschliessendes label oder aria-label)", () => {
  const fuer = new Set([...html.matchAll(/<label[^>]*\sfor="([^"]+)"/g)].map((m) => m[1]));
  const ohne = [];
  for (const m of html.matchAll(/<(input|select|textarea)\b([^>]*)>/g)) {
    const attrs = m[2];
    const id = attrs.match(/\sid="([^"]+)"/)?.[1];
    if (/type="(hidden|submit|button)"/.test(attrs)) continue;
    if (/aria-label(ledby)?="/.test(attrs)) continue;
    if (id && fuer.has(id)) continue;
    // von <label> umschlossen: das letzte <label> vor dem Feld ist noch nicht geschlossen
    const vor = html.slice(0, m.index);
    if (vor.lastIndexOf("<label") > vor.lastIndexOf("</label>")) continue;
    ohne.push(id || attrs.trim());
  }
  assert.deepEqual(ohne, []);
});

test("jede Ansicht hat eine Ueberschrift, auf die der Fokus springen kann", () => {
  const ansichten = [...html.matchAll(/<section id="(ansicht-[a-z]+)"/g)].map((m) => m[1]);
  assert.ok(ansichten.length >= 10, `nur ${ansichten.length} Ansichten`);
  for (const id of ansichten) {
    const abschnitt = html.slice(html.indexOf(`<section id="${id}"`), html.indexOf("</section>", html.indexOf(`<section id="${id}"`)));
    assert.match(abschnitt, /<h2 tabindex="-1"/, `${id}: h2 ohne tabindex="-1"`);
  }
});

test("Klicks nur auf Knoepfe und Verweise (Enter und Leertaste gehen dann von selbst)", () => {
  // el("div"|"span"|"li"|..., { onclick }) waere mit der Tastatur nicht erreichbar
  const falsch = [...app.matchAll(/el\("(div|span|li|p|dd|dt|td|tr|img|h[1-6]|ul|ol)",\s*\{[^}]*\bonclick:/g)].map((m) => m[1]);
  assert.deepEqual(falsch, []);
  // in index.html kein onclick und keine Rolle "button" auf einem Nicht-Knopf
  assert.doesNotMatch(html, /\sonclick=/);
  assert.doesNotMatch(html, /<(div|span|li|p)\b[^>]*role="button"/);
  // addEventListener("click") nur an Elementen, die in index.html Knoepfe sind
  const knoepfe = new Set([...html.matchAll(/<button\b[^>]*\sid="([^"]+)"/g)].map((m) => m[1]));
  const angeklickt = [...app.matchAll(/\$\("([^"]+)"\)\.addEventListener\("click"/g)].map((m) => m[1]);
  assert.ok(angeklickt.length > 10);
  assert.deepEqual(angeklickt.filter((id) => !knoepfe.has(id)), []);
});

test("kein positiver tabindex (die Reihenfolge folgt dem Dokument)", () => {
  assert.doesNotMatch(html, /tabindex="[1-9]/);
  assert.doesNotMatch(app, /tabIndex\s*=\s*[1-9]|tabindex["']?\s*[:,]\s*["']?[1-9]/);
});

test("Live-Regionen: zwei zum Vorlesen, die sichtbaren Hinweise lesen nicht selbst vor", () => {
  assert.match(html, /<div id="vorlesen" class="nur-vorlesen" role="status" aria-live="polite"/);
  assert.match(html, /<div id="vorlesen-dringend" class="nur-vorlesen" role="alert" aria-live="assertive"/);
  // der Neustart-Hinweis zaehlt jede Sekunde: als Live-Region laese VoiceOver ihn jede Sekunde
  assert.doesNotMatch(html, /id="neustart-hinweis"[^>]*role=/);
  assert.match(html, /id="scannen-stand"[^>]*aria-live="off"/);
  // melde() liest vor, Fehler dringend
  assert.match(app, /if \(text\) sage\(text, \{ dringend: art === "fehler" \}\);/);
  // die Regionen werden nie verborgen (sonst liest VoiceOver nichts)
  assert.doesNotMatch(app, /\$\("vorlesen(-dringend)?"\)\.hidden/);
});

test("Sprung zum Inhalt und Escape sind verdrahtet", () => {
  assert.match(html, /<a class="sprung" href="#hauptinhalt" data-t="seite.sprung">Zum Inhalt<\/a>/);
  assert.match(html, /<main id="hauptinhalt" tabindex="-1">/);
  assert.match(app, /document\.addEventListener\("keydown", beiEscape\)/);
  assert.match(app, /window\.referenzWeb = \{ zustand: zustandFuerTests, zugaenglichkeit \}/);
});

test("Knoepfe, die sich in jeder Zeile wiederholen, tragen einen eigenen Namen", () => {
  // seit Server-Sitzung 55 kommt der Text aus kern/texte.js (tx("auftraege.wiederholen"))
  for (const wort of ["auftraege.wiederholen", "auftraege.abbrechen"]) {
    const zeilen = app.split("\n").filter((z) => z.includes(`}, tx("${wort}")))`));
    assert.ok(zeilen.length > 0, wort);
    // die Zeile davor oder sie selbst setzt aria-label ueber knopfName
    for (const z of zeilen) {
      const i = app.split("\n").indexOf(z);
      assert.match(app.split("\n").slice(i - 1, i + 1).join("\n"), /"aria-label": knopfName\("auftrag"/, wort);
    }
  }
  assert.match(app, /"aria-label": knopfName\("gruppe", text, gruppe\)/);
});

test("jede id in index.html nur einmal (sonst trifft $(id) das falsche Element)", () => {
  // gefunden in Server-Sitzung 43: <main id="inhalt"> neben <ul id="inhalt"> (Dateien der Quelle); "Anzeigen" leerte main
  const ids = [...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]);
  const doppelt = ids.filter((id, i) => ids.indexOf(id) !== i);
  assert.deepEqual(doppelt, []);
});

// Server-Sitzung 45: sageStand gab den Text von ansager.stand an sage() weiter, das ihn ein zweites Mal an den Ansager
// gab; der hielt ihn fuer ein Doppel (gleicher Text in 2 s) und verwarf ihn. So wurde kein fortlaufender Stand vorgelesen.
test("Waechter: ein vom Ansager durchgelassener Stand geht direkt in die Live-Region, nicht noch einmal durch sage()", () => {
  const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");
  const sageStand = app.slice(app.indexOf("function sageStand("), app.indexOf("\n}\n", app.indexOf("function sageStand(")));
  assert.match(sageStand, /ansager\.stand\(/);
  assert.doesNotMatch(sageStand.replace(/\/\/.*$/gm, ""), /\bsage\(/);
  // und das Verhalten, das den Fehler ausloeste: derselbe Text gleich noch einmal faellt durch
  const a = new Ansager();
  const t = a.stand("x", "laeuft", "Einlesen läuft", 100);
  assert.equal(t, "Einlesen läuft");
  assert.equal(a.sage(t, 100.1), null);
});
