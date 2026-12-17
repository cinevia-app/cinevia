// Gespeicherte Verbindung im localStorage.
//
// K4 verlangt den sicheren Speicher der Plattform. Ein Browser hat keinen, auf den eine Seite
// zugreifen kann; localStorage ist fuer jedes Skript dieser Seite lesbar. Deshalb: nur hier, nie
// in Logs oder URLs, "Entkoppeln" widerruft das Token am Server und loescht es hier.

const SCHLUESSEL = "referenz-web.verbindung";

function lager() {
  try { return globalThis.localStorage || null; } catch { return null; }
}

/** @returns {{basis: string, token: string, tokenId?: string, geraetId?: string, rechte?: string[], schluessel?: string}|null} */
export function ladeVerbindung() {
  const l = lager();
  if (!l) return null;
  try {
    const d = JSON.parse(l.getItem(SCHLUESSEL) || "null");
    return d && typeof d.token === "string" ? d : null;
  } catch { return null; }
}

export function speichereVerbindung(v) {
  const l = lager();
  if (!l) return false;
  try { l.setItem(SCHLUESSEL, JSON.stringify(v)); return true; } catch { return false; }
}

export function vergissVerbindung() {
  const l = lager();
  try { l?.removeItem(SCHLUESSEL); } catch { /* egal */ }
}

// Untertitel-Wahl (Server-Sitzung 40): Sprache und SDH oder "aus", fuer den naechsten Film (kern/textspuren.js).
const UT = "referenz-web.untertitel";

/** @returns {{aus: true}|{sprache: string, sdh: boolean}|null} */
export function ladeUntertitelWahl() {
  const l = lager();
  try {
    const d = JSON.parse(l?.getItem(UT) || "null");
    return d && (d.aus === true || typeof d.sprache === "string") ? d : null;
  } catch { return null; }
}

export function speichereUntertitelWahl(w) {
  const l = lager();
  try { if (w) l?.setItem(UT, JSON.stringify(w)); else l?.removeItem(UT); } catch { /* egal */ }
}

// Sprache der Oberflaeche (Server-Sitzung 55): "de", "en" oder nichts (wie der Browser), kern/sprache.js.
const SPRACHE = "referenz-web.sprache";

export function ladeSprache() {
  try { return lager()?.getItem(SPRACHE) || null; } catch { return null; }
}

export function speichereSprache(s) {
  const l = lager();
  try { if (s) l?.setItem(SPRACHE, s); else l?.removeItem(SPRACHE); } catch { /* egal */ }
}
