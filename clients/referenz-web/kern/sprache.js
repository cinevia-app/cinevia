// Sprache der Oberflaeche (Server-Sitzung 55, Liste 55 Punkt 4). Alle Texte, die der Client selbst setzt, stehen
// in kern/texte.js: Deutsch ist die Basis, Englisch vollstaendig. Gewaehlt wird ueber den Umschalter im Kopf
// (gemerkt in localStorage), sonst nach der ersten Sprache des Browsers, die es gibt, sonst Deutsch. Texte des
// Servers uebersetzt kern/meldungen.js nach ihrem Code; dieselbe Wahl gilt dort.

import { TEXTE } from "./texte.js";

export const SPRACHEN = Object.freeze(Object.keys(TEXTE));
let gewaehlt = null;

/** Erste Sprache des Browsers, die der Client kann (`en-GB` -> `en`); sonst `de`. */
export function browsersprache(sprachen = globalThis.navigator?.languages) {
  for (const s of sprachen || []) {
    const kurz = String(s).split("-")[0].toLowerCase();
    if (SPRACHEN.includes(kurz)) return kurz;
  }
  return "de";
}

/** Die Sprache der Oberflaeche: die gewaehlte, sonst die des Browsers. */
export function sprache() {
  return gewaehlt ?? browsersprache();
}

/** Wahl des Umschalters; `null` (oder eine unbekannte Sprache) heisst wieder: wie der Browser. */
export function setzeSprache(s) {
  gewaehlt = SPRACHEN.includes(s) ? s : null;
  return sprache();
}

function einsetzen(vorlage, werte) {
  if (!werte) return vorlage;
  return vorlage.replace(/\{([a-z_0-9]+)\}/g, (ganz, name) => (name in werte && werte[name] != null ? String(werte[name]) : ganz));
}

/**
 * Text zum Schluessel in der Sprache der Oberflaeche, `{name}` aus `werte`. Fehlt er dort, gilt der deutsche;
 * fehlt auch der, der Schluessel selbst (faellt im Test auf, siehe test/sprache.test.mjs).
 */
export function t(schluessel, werte, s = sprache()) {
  const v = TEXTE[s]?.[schluessel] ?? TEXTE.de[schluessel];
  if (typeof v === "function") return v(werte || {});
  return v === undefined ? schluessel : einsetzen(v, werte);
}

/** Zahl mit `stellen` Nachkommastellen: Deutsch mit Komma ("758,6"), Englisch mit Punkt. */
export function dezimal(x, stellen = 1, s = sprache()) {
  if (!Number.isFinite(x)) return "–";
  const text = x.toFixed(stellen);
  return s === "de" ? text.replace(".", ",") : text;
}

/** Locale fuer `toLocaleString` und `Intl` (Datum, Uhrzeit). */
export function locale(s = sprache()) {
  return s === "en" ? "en-GB" : "de-DE";
}

/** Text zum Code unter `praefix` (`codeText("vw.weg_", "selbst")`), sonst der Code selbst (neue Werte des Servers). */
export function codeText(praefix, code, werte, s = sprache()) {
  return code != null && TEXTE.de[praefix + code] !== undefined ? t(praefix + code, werte, s) : (code ?? "");
}
