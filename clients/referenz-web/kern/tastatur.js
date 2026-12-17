// Bedienung ohne Maus und mit Vorlesen (Server-Sitzung 43, Auftrag 37 Punkt 3; docs/betrieb.md "Bedienung ohne
// Maus"). Ohne DOM: was Escape schliesst, wohin der Fokus nach einem Wechsel der Ansicht geht, was vorgelesen wird
// und wie oft, und eindeutige Namen fuer Knoepfe, die sonst in jeder Zeile gleich hiessen. app.js wendet das an.

import { t as tx } from "./sprache.js";

/**
 * Was Escape schliesst, von innen nach aussen. `lage` beschreibt, was gerade offen ist und wo der Fokus steht:
 * - `details`: der Fokus steht in einem offenen `<details>` (etwa "Token von Hand eintragen")
 * - `vorschau`: eine Vorschau wartet auf ihre Bestaetigung ("einreihen" oder "aufraeumen"); Escape verwirft sie
 * - `quelle`: die Einzelansicht einer Quelle ist offen
 * Rueckgabe `{ schliesse, fokus }` (`fokus`: wohin der Fokus danach soll) oder null: dann tut Escape nichts, und der
 * Browser behaelt seine eigene Bedeutung (Vollbild verlassen, Suche leeren, Auswahlliste zu).
 * Native Abfragen (`confirm`, `prompt` fuer die PIN) schliesst der Browser selbst mit Escape.
 */
export function escapeZiel(lage = {}) {
  if (lage.feld) return null;   // im Suchfeld und in Auswahllisten gehoert Escape dem Feld (leeren, zuklappen)
  if (lage.details) return { schliesse: "details", fokus: "summary" };
  if (lage.vorschau === "einreihen") return { schliesse: "einreihung", fokus: "einreihen-vorschau" };
  if (lage.vorschau === "aufraeumen") return { schliesse: "aufraeumen-ergebnis", fokus: "aufraeumen-vorschau" };
  if (lage.quelle) return { schliesse: "quelle", fokus: lage.quelle };
  return null;
}

/** Ueberschrift, auf die der Fokus nach einem Wechsel der Ansicht springt (VoiceOver liest sie vor). */
export function fokusZiel(ansicht) {
  return ansicht ? `ansicht-${ansicht}` : null;
}

/** Soll der Fokus springen? Nur beim Wechsel der Ansicht, nicht bei jedem Neuzeichnen derselben. */
export function fokusWechsel(vorher, jetzt) {
  return !!jetzt && vorher !== jetzt;
}

/**
 * Vorlesen ueber eine Live-Region (`aria-live`), mit zwei Regeln:
 * - derselbe Text innerhalb von `gleichSekunden` nur einmal (Neuzeichnen, Doppelklick);
 * - fortlaufende Staende (Einlesen, Aktualisierung) je `schluessel` hoechstens alle `abstandSekunden`, ausser der
 *   Zustand wechselt (`zustand`, etwa "laeuft" zu "fertig"): sonst liest VoiceOver jede Sekunde dieselbe Zeile.
 * `sage` gibt den Text zurueck, der vorgelesen werden soll, oder null.
 */
export class Ansager {
  constructor({ gleichSekunden = 2, abstandSekunden = 15 } = {}) {
    this.gleichSekunden = gleichSekunden;
    this.abstandSekunden = abstandSekunden;
    this.letzte = null;
    this.staende = new Map();
  }

  sage(text, jetzt = Date.now() / 1000) {
    const t = String(text ?? "").trim();
    if (!t) return null;
    if (this.letzte && this.letzte.text === t && jetzt - this.letzte.zeit < this.gleichSekunden) return null;
    this.letzte = { text: t, zeit: jetzt };
    return t;
  }

  stand(schluessel, zustand, text, jetzt = Date.now() / 1000) {
    const alt = this.staende.get(schluessel);
    if (alt && alt.zustand === zustand && jetzt - alt.zeit < this.abstandSekunden) return null;
    if (alt && alt.zustand === zustand && alt.text === text) return null;
    this.staende.set(schluessel, { zustand, text, zeit: jetzt });
    return this.sage(text, jetzt);
  }

  vergiss(schluessel) { this.staende.delete(schluessel); }
}

/**
 * Vorlesen der Neustart-Ankuendigung: die sichtbare Zeile zaehlt jede Sekunde herunter, vorgelesen wird nur beim
 * Erscheinen, bei 10 s Rest und wenn sie verschwindet ("abgesagt" oder "wieder da"). `vorher`/`jetzt`: Rest in
 * Sekunden (null = kein Hinweis). Rueckgabe: Text oder null.
 */
export function neustartAnsage(vorher, jetzt, text) {
  if (jetzt == null) return vorher != null ? tx("ta.wieder_erreichbar") : null;
  if (vorher == null) return text;
  if (vorher > 10 && jetzt <= 10 && jetzt > 0) return text;
  return null;
}

/** Kopplungen, die seit der letzten Abfrage neu sind (je eine Ansage mit Geraet und Code). */
export function neueKopplungen(bekannt, liste) {
  const alt = new Set(bekannt || []);
  return (liste || []).filter((k) => k && k.id != null && !alt.has(k.id));
}

/** Code zum Vorlesen in Dreiergruppen: "123 456" statt "einhundertdreiundzwanzigtausend...". */
export function codeVorlesen(code) {
  const z = String(code ?? "").replace(/\D/g, "");
  return z.length === 6 ? `${z.slice(0, 3)} ${z.slice(3)}` : z;
}

/**
 * Name fuer Knoepfe, die in jeder Zeile gleich heissen ("Wiederholen", "Abbrechen", "Zusammenlegen"): VoiceOver
 * listet sie sonst zehnmal ohne Zusammenhang (Rotor "Tasten"). `art`: auftrag | gruppe.
 */
export function knopfName(art, aktion, x = {}) {
  if (art === "auftrag") {
    const was = [x.art, x.titel_name || x.titel_id || x.datei_id].filter(Boolean).join(", ");
    return tx("ta.knopf_auftrag", { aktion, id: x.id, was: was ? ` (${was})` : "" });
  }
  if (art === "gruppe") {
    const namen = (x.titel || []).map((t) => t.titel || t.id).filter(Boolean);
    return `${aktion}: ${namen.join(tx("ta.und"))}`;
  }
  return aktion;
}
