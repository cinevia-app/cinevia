// Bilduntertitel vom Server (Erweiterung `untertitel_bilder`, konformitaet W6): PGS- und VobSub-Spuren, die der
// Browser nicht selbst zeigt, kommen als Zeitplan (`format=bilder`) mit PNG-Bildern. Hier ohne DOM: Spuren,
// Zeitplan samt `503 untertitel_wird_gelesen`, Wahl der erzwungenen Spur, Lage ueber dem Video und ein Lader
// mit hoechstens zwei Anfragen im Flug. Die Ebene ueber dem Video baut app.js.

import { ProtokollFehler } from "./verbindung.js";
import { hauptsprache } from "./aushandeln.js";
import { t as tx } from "./sprache.js";

/** Spur, die der Server als Bilder liefert. */
export function istBildSpur(s) {
  return (s?.format === "pgs" || s?.format === "vobsub") && (s.angeboten || []).includes("bilder");
}

/**
 * `GET /dateien/{id}/untertitel`: alle Spuren; `[]` bei einem Server ohne den Weg (404 Pfad) oder ohne Recht.
 * Andere Fehler gehen weiter.
 */
export async function untertitelSpuren(v, dateiId) {
  try {
    const d = await v.lies(`/dateien/${encodeURIComponent(dateiId)}/untertitel`);
    return Array.isArray(d?.eintraege) ? d.eintraege : [];
  } catch (e) {
    if (e instanceof ProtokollFehler && (e.status === 403 || e.pfadFehlt)) return [];
    throw e;
  }
}

/**
 * Bildspuren fuer die Wiedergabe einer Fassung: die eigenen, sonst bei einer Umwandlung die des Originals
 * (`abgeleitet_von`, die umgewandelte DVD hat die Zeiten des Titels). `{ dateiId, spuren }`, wobei `dateiId`
 * die Datei ist, deren Spuren es sind.
 */
export async function bildspurenFuerWiedergabe(v, dateiId) {
  const eigene = (await untertitelSpuren(v, dateiId)).filter(istBildSpur);
  if (eigene.length) return { dateiId, spuren: eigene };
  let datei = null;
  try { datei = await v.lies(`/dateien/${encodeURIComponent(dateiId)}`); } catch { /* ohne Datei: keine */ }
  const original = datei?.abgeleitet_von;
  if (!original) return { dateiId, spuren: [] };
  return { dateiId: original, spuren: (await untertitelSpuren(v, original)).filter(istBildSpur) };
}

/**
 * Einmal den Zeitplan holen. `{ plan }` oder, solange der Server die Spur aus dem Strom liest,
 * `{ wirdGelesen: { prozent, vor, sekunden } }` (`sekunden` aus `Retry-After`, sonst 5).
 */
export async function zeitplanLesen(v, dateiId, spur, { signal } = {}) {
  try {
    const { daten } = await v.anfrage("GET", `/dateien/${encodeURIComponent(dateiId)}/untertitel/${spur}`, { abfrage: { format: "bilder" }, signal });
    return { plan: daten };
  } catch (e) {
    if (e instanceof ProtokollFehler && e.status === 503 && (e.detailCode === "untertitel_wird_gelesen" || e.code === "untertitel_wird_gelesen")) {
      const w = e.detailWerte || {};
      return { wirdGelesen: { prozent: Number(w.prozent ?? 0), vor: Number(w.vor ?? 0), sekunden: Math.max(1, e.retryAfter ?? 5) } };
    }
    throw e;
  }
}

/**
 * Zeitplan holen und bei `503` nach `Retry-After` erneut fragen, bis er da ist (oder `signal` abbricht).
 * `beiWarten({ prozent, vor, sekunden })` meldet den Stand fuer die Anzeige.
 */
export async function zeitplanAbwarten(v, dateiId, spur, { signal, beiWarten, warte = warteSekunden, hoechstensVersuche = 720 } = {}) {
  for (let i = 0; i < hoechstensVersuche; i++) {
    if (signal?.aborted) throw abgebrochen();
    const r = await zeitplanLesen(v, dateiId, spur, { signal });
    if (r.plan) return new Bildplan(r.plan);
    beiWarten?.(r.wirdGelesen);
    await warte(r.wirdGelesen.sekunden, signal);
  }
  throw new Error(tx("ut.zeitplan", { spur, versuche: hoechstensVersuche }));
}

function abgebrochen() {
  const e = new Error("abgebrochen");
  e.name = "AbortError";
  return e;
}

function warteSekunden(s, signal) {
  return new Promise((ok, nein) => {
    const t = setTimeout(ok, s * 1000);
    signal?.addEventListener?.("abort", () => { clearTimeout(t); nein(abgebrochen()); }, { once: true });
  });
}

/**
 * Spur fuer die automatische Wahl, wenn der Nutzer keine Untertitel gewaehlt hat (wie die App): eine als
 * erzwungen gekennzeichnete Bildspur in der Sprache des Tons, sonst die einzige erzwungene; sonst null.
 */
export function erzwungeneSpur(spuren, tonSprache) {
  const f = (spuren || []).filter((s) => istBildSpur(s) && s.erzwungen === true);
  if (tonSprache) {
    const passend = f.find((s) => hauptsprache(s.sprache) === hauptsprache(tonSprache));
    if (passend) return passend.spur;
  }
  return f.length === 1 ? f[0].spur : null;
}

/** Beschriftung fuer die Auswahl: Sprache, Format, erzwungen. */
export function spurText(s) {
  return tx("ut.bildspur", { sprache: s.sprache || "?", format: s.format === "pgs" ? "PGS" : "VobSub", erzwungen: s.erzwungen ? tx("ut.erzwungen") : "" });
}

/**
 * Wo das Bild im Element liegt: `object-fit: contain` (Standard bei <video>), also mittig mit Balken.
 * `video*` ist die Bildgroesse des Stroms (`videoWidth`/`videoHeight`, schon mit Seitenverhaeltnis).
 */
export function inhaltsRechteck(elementBreite, elementHoehe, videoBreite, videoHoehe) {
  if (!(elementBreite > 0 && elementHoehe > 0)) return { x: 0, y: 0, breite: 0, hoehe: 0 };
  if (!(videoBreite > 0 && videoHoehe > 0)) return { x: 0, y: 0, breite: elementBreite, hoehe: elementHoehe };
  const s = Math.min(elementBreite / videoBreite, elementHoehe / videoHoehe);
  const breite = videoBreite * s, hoehe = videoHoehe * s;
  return { x: (elementBreite - breite) / 2, y: (elementHoehe - hoehe) / 2, breite, hoehe };
}

/**
 * Lage eines Bildes im Element: `x`/`y`/`breite`/`hoehe` des Eintrags gelten in `aufloesung` (Blu-ray 1920x1080,
 * DVD 720x576 auch bei 16:9); beide Achsen getrennt auf das Inhaltsrechteck skaliert, damit anamorphe DVDs stimmen.
 */
export function lage(eintrag, aufloesung, rechteck) {
  const sx = rechteck.breite / (aufloesung?.breite || 1), sy = rechteck.hoehe / (aufloesung?.hoehe || 1);
  return {
    x: rechteck.x + eintrag.x * sx, y: rechteck.y + eintrag.y * sy,
    breite: eintrag.breite * sx, hoehe: eintrag.hoehe * sy,
  };
}

/** Zeitplan `UntertitelBilder`: Eintraege nach Beginn, Suche nach Zeit. */
export class Bildplan {
  constructor(plan) {
    this.spur = plan?.spur;
    this.aufloesung = plan?.aufloesung || { breite: 0, hoehe: 0 };
    this.eintraege = [...(plan?.eintraege || [])].sort((a, b) => a.start - b.start || a.nummer - b.nummer);
    this.erzwungene = this.eintraege.filter((e) => e.erzwungen).length;
    // laengste Dauer: so weit muss die Suche nach einem noch laufenden Bild zurueck
    this.laengste = this.eintraege.reduce((m, e) => Math.max(m, e.ende - e.start), 0);
  }

  /** Index des ersten Eintrags mit `start > zeit`. */
  #nach(zeit) {
    let lo = 0, hi = this.eintraege.length;
    while (lo < hi) {
      const m = (lo + hi) >> 1;
      if (this.eintraege[m].start <= zeit) lo = m + 1; else hi = m;
    }
    return lo;
  }

  /** Eintraege, die zur Zeit `zeit` (Sekunden) zu sehen sind; mit `nurErzwungen` nur die erzwungenen. */
  aktive(zeit, { nurErzwungen = false } = {}) {
    const r = [];
    for (let i = this.#nach(zeit) - 1; i >= 0; i--) {
      const e = this.eintraege[i];
      if (e.start < zeit - this.laengste) break;
      if (e.ende > zeit && (!nurErzwungen || e.erzwungen)) r.push(e);
    }
    return r.reverse();
  }

  /** Was als Naechstes zu sehen ist: die aktiven, dann bis zu `n` kommende innerhalb von `sekunden`. */
  vorrat(zeit, { n = 4, sekunden = 30, nurErzwungen = false } = {}) {
    const r = this.aktive(zeit, { nurErzwungen });
    for (let i = this.#nach(zeit); i < this.eintraege.length && r.length < n + 2; i++) {
      const e = this.eintraege[i];
      if (e.start > zeit + sekunden) break;
      if (!nurErzwungen || e.erzwungen) r.push(e);
    }
    return r;
  }
}

/**
 * Laedt Bilder nach Wunschliste: hoechstens `hoechstensImFlug` Anfragen zugleich (der Pi liest dafuer die Spur),
 * die vorderen Wuensche zuerst; wer nicht mehr gewuenscht ist und noch wartet, faellt aus der Schlange. Fertige
 * Bilder bleiben bis `behalten` Stueck (die zuletzt gebrauchten), `freigeben` raeumt eines weg (Blob-URL).
 */
export class BildLader {
  /**
   * @param {object} o
   * @param {(eintrag: object, signal: AbortSignal|undefined) => Promise<any>} o.holen  liefert den Wert (z. B. Blob-URL) oder null
   * @param {(wert: any) => void} [o.freigeben]
   */
  constructor({ holen, freigeben = () => {}, hoechstensImFlug = 2, behalten = 24, beiFertig = () => {}, beiFehler = () => {} }) {
    this.holen = holen;
    this.freigeben = freigeben;
    this.hoechstensImFlug = hoechstensImFlug;
    this.behalten = behalten;
    this.beiFertig = beiFertig;
    this.beiFehler = beiFehler;
    this.fertig = new Map();   // nummer -> wert (Reihenfolge = zuletzt gebraucht)
    this.laufend = new Map();  // nummer -> AbortController
    this.schlange = [];
    this.angefragt = 0;
  }

  get imFlug() { return this.laufend.size; }

  /** Wert eines fertigen Bildes (und als gebraucht merken), sonst undefined. */
  wert(nummer) {
    if (!this.fertig.has(nummer)) return undefined;
    const w = this.fertig.get(nummer);
    this.fertig.delete(nummer);
    this.fertig.set(nummer, w);
    return w;
  }

  /** Wunschliste in Reihenfolge (aktive zuerst, dann die naechsten). */
  wuensche(eintraege) {
    const neu = eintraege.filter((e) => !this.fertig.has(e.nummer) && !this.laufend.has(e.nummer));
    this.schlange = neu;
    this.#starten();
  }

  #starten() {
    while (this.laufend.size < this.hoechstensImFlug && this.schlange.length) {
      const e = this.schlange.shift();
      if (this.fertig.has(e.nummer) || this.laufend.has(e.nummer)) continue;
      const ac = typeof AbortController === "function" ? new AbortController() : null;
      this.laufend.set(e.nummer, ac);
      this.angefragt++;
      Promise.resolve()
        .then(() => this.holen(e, ac?.signal))
        .then((w) => {
          if (!this.laufend.has(e.nummer)) { if (w != null) this.freigeben(w); return; }
          this.laufend.delete(e.nummer);
          if (w != null) {
            this.fertig.set(e.nummer, w);
            this.#kuerzen();
            this.beiFertig(e);
          }
        })
        .catch((f) => {
          this.laufend.delete(e.nummer);
          if (f?.name !== "AbortError") this.beiFehler(e, f);
        })
        .finally(() => this.#starten());
    }
  }

  #kuerzen() {
    while (this.fertig.size > this.behalten) {
      const [n, w] = this.fertig.entries().next().value;
      this.fertig.delete(n);
      this.freigeben(w);
    }
  }

  /** Alles abbrechen und freigeben (Spurwechsel, Ende der Wiedergabe). */
  stop() {
    for (const ac of this.laufend.values()) ac?.abort();
    this.laufend.clear();
    this.schlange = [];
    for (const w of this.fertig.values()) this.freigeben(w);
    this.fertig.clear();
  }
}
