// Verbindung zum Server: Adresse, Token, Anfragen, Fehler nach `code`.
// Ohne DOM; laeuft im Browser und unter Node (Tests). Nummern wie G3 verweisen auf
// protokoll/konformitaet.md.

import { meldungstext } from "./meldungen.js";
import { t as tx } from "./sprache.js";

export const CLIENT = { name: "referenz-web", version: "0.1.0" };

/** Fehlerantwort des Servers (application/problem+json, RFC 9457). G3: ausgewertet wird `code`. */
export class ProtokollFehler extends Error {
  constructor(status, problem = {}, kopf = {}) {
    super(meldungstext(problem.detail_code, problem.detail_werte, problem.detail) || problem.title || `HTTP ${status}`);
    this.name = "ProtokollFehler";
    this.status = status;
    this.code = problem.code || "unbekannt";
    this.detail = problem.detail || null;
    // Meldungen: feinerer Code mit Werten; gleich `code`, wenn der Server keinen feineren kennt
    this.detailCode = problem.detail_code || null;
    this.detailWerte = problem.detail_werte || null;
    this.aktuell = problem.aktuell ?? null;
    // 409 scan_laeuft: der Auftrag, der schon laeuft
    this.auftragId = problem.auftrag_id ?? null;
    const ra = kopf["retry-after"];
    this.retryAfter = ra != null && ra !== "" && !Number.isNaN(Number(ra)) ? Number(ra) : null;
  }

  /** G4: was der Nutzer tun kann. */
  get hinweis() {
    switch (this.status) {
      case 401: return tx("vb.401");
      case 403: return this.code === "origin_abgelehnt"
        ? tx("vb.origin")
        : tx("vb.403");
      case 404: return tx("vb.404");
      case 409: return tx("vb.409");
      case 429:
      case 503: return this.retryAfter ? tx("vb.spaeter_in", { s: this.retryAfter }) : tx("vb.spaeter");
      default: return null;
    }
  }

  /** Der Server kennt den Pfad gar nicht (Funktion fehlt), statt eines fehlenden Objekts. */
  get pfadFehlt() {
    if (this.detailCode && this.detailCode !== this.code) return this.detailCode === "pfad_unbekannt";
    return this.status === 404 && /Pfad/i.test(this.detail || "");
  }
}

/**
 * Die Anfrage kam nicht an oder die Antwort war nicht lesbar. Im Browser heisst das fast immer:
 * CORS fehlt, Zertifikat nicht angenommen, Server aus oder falsche Adresse. Der Browser verraet
 * den Grund nicht (fetch wirft nur TypeError).
 */
export class VerbindungsFehler extends Error {
  constructor(url, ursache) {
    super(tx("vb.keine_verbindung", { url }));
    this.name = "VerbindungsFehler";
    this.url = url;
    this.ursache = ursache;
  }

  get hinweis() {
    return tx("vb.keine_antwort");
  }
}

/** Nutzereingabe zu einer Basis-URL ohne Schraegstrich am Ende. Leer heisst: diese Seite selbst. */
export function normalisiereAdresse(eingabe) {
  let s = (eingabe || "").trim();
  if (!s) return "";
  if (!/^https?:\/\//i.test(s)) s = "https://" + s;
  s = s.replace(/\/+$/, "");
  s = s.replace(/\/api\/v1$/, "");
  return s;
}

/** Zeitpunkt nach RFC 3339 in UTC ohne Bruchteile (G6). */
export function jetztRFC3339(datum = new Date()) {
  return datum.toISOString().replace(/\.\d{3}Z$/, "Z");
}

export class Verbindung {
  /**
   * @param {object} o
   * @param {string} [o.basis] z. B. "https://192.168.178.148:48443"; "" = gleicher Ursprung
   * @param {string|null} [o.token]
   * @param {Function} [o.fetch]
   */
  constructor({ basis = "", token = null, fetch: f } = {}) {
    this.basis = normalisiereAdresse(basis);
    this.token = token;
    this.fetch = f || globalThis.fetch.bind(globalThis);
  }

  /** Absolute oder seitenrelative URL zu einem Pfad unter /api/v1 (oder zu einem vollen /api/v1/...-Pfad). */
  url(pfad, abfrage) {
    const p = pfad.startsWith("/api/") ? pfad : "/api/v1" + pfad;
    let u = this.basis + p;
    if (abfrage) {
      const q = Object.entries(abfrage)
        .filter(([, w]) => w !== undefined && w !== null && w !== "")
        .flatMap(([k, w]) => (Array.isArray(w) ? w : [w]).map((x) => `${encodeURIComponent(k)}=${encodeURIComponent(x)}`))
        .join("&");
      if (q) u += (u.includes("?") ? "&" : "?") + q;
    }
    return u;
  }

  /**
   * Eine Anfrage. JSON hin und zurueck; Fehler als ProtokollFehler (G3) oder VerbindungsFehler.
   * G7 (User-Agent) geht im Browser nicht: der Kopf ist dort gesperrt.
   */
  async anfrage(methode, pfad, { json, abfrage, kopf = {}, ohneToken = false, signal } = {}) {
    const url = this.url(pfad, abfrage);
    const h = { Accept: "application/json, application/problem+json", ...kopf };
    if (this.token && !ohneToken) h.Authorization = `Bearer ${this.token}`;
    let body;
    if (json !== undefined) {
      h["Content-Type"] = "application/json";
      body = JSON.stringify(json);
    }
    let antwort;
    try {
      antwort = await this.fetch(url, { method: methode, headers: h, body, signal, cache: "no-store" });
    } catch (e) {
      if (e && e.name === "AbortError") throw e;
      throw new VerbindungsFehler(url, e);
    }
    const kopfzeilen = {};
    antwort.headers.forEach((w, k) => { kopfzeilen[k.toLowerCase()] = w; });
    const typ = kopfzeilen["content-type"] || "";
    let daten = null;
    if (antwort.status !== 204 && methode !== "HEAD") {
      const text = await antwort.text();
      if (text && typ.includes("json")) {
        try { daten = JSON.parse(text); } catch { daten = null; }
      } else {
        daten = text || null;
      }
    }
    if (!antwort.ok) throw new ProtokollFehler(antwort.status, daten && typeof daten === "object" ? daten : {}, kopfzeilen);
    return { status: antwort.status, daten, kopf: kopfzeilen };
  }

  async lies(pfad, abfrage) { return (await this.anfrage("GET", pfad, { abfrage })).daten; }

  /**
   * Ein Bild (`/titel/{id}/bilder/...`) als Blob. `<img src>` kann kein Token senden, deshalb fetch mit
   * Authorization; `null`, wenn es das Bild nicht gibt (404) oder die Antwort kein Bild ist.
   */
  async bild(pfad, { signal } = {}) {
    const h = { Accept: "image/*" };
    if (this.token) h.Authorization = `Bearer ${this.token}`;
    let antwort;
    try {
      antwort = await this.fetch(this.url(pfad), { headers: h, signal });
    } catch (e) {
      if (e && e.name === "AbortError") throw e;
      throw new VerbindungsFehler(this.url(pfad), e);
    }
    if (antwort.status === 404) return null;
    if (!antwort.ok) {
      const text = await antwort.text();
      let d = {};
      try { d = JSON.parse(text); } catch { /* kein JSON */ }
      throw new ProtokollFehler(antwort.status, d, {});
    }
    const typ = antwort.headers.get("content-type") || "";
    return typ.startsWith("image/") ? await antwort.blob() : null;
  }

  /**
   * G1: `GET /server`, die Protokoll-Hauptversion 1 muss dabei sein.
   * @returns {Promise<object>} ServerAuskunft
   */
  async pruefeServer() {
    const s = (await this.anfrage("GET", "/server", { ohneToken: true })).daten;
    const versionen = s?.protokoll_versionen || (s?.protokoll_version ? [s.protokoll_version] : []);
    if (!versionen.some((v) => String(v).split(".")[0] === "1")) {
      const e = new Error(tx("vb.version", { versionen: versionen.join(", ") || tx("vb.unbekannt") }));
      e.name = "VersionsFehler";
      throw e;
    }
    return s;
  }
}
