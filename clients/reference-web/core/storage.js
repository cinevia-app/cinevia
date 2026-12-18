// Saved connection in localStorage.
//
// K4 asks for the platform's secure storage. A browser has none that a page can access; localStorage
// is readable by every script of this page. Therefore: only here, never in logs or URLs; "Unpair"
// revokes the token on the server and deletes it here.
//
// Until the English rename the keys were `referenz-web.*` with German field names. If a new key is
// still empty, the old entry is read once, converted and saved under the new key, so browsers that
// are already paired keep their token.

const KEY = "reference-web.connection";
const OLD_KEY = "referenz-web.verbindung"; // language-check: german-data
// Old field names of the saved objects -> current names.
const OLD_FIELDS = {
  basis: "base", geraetId: "deviceId", rechte: "permissions", schluessel: "key", // language-check: german-data
  geraet_id: "device_id", schluessel_fingerabdruck: "key_fingerprint", aus: "off", sprache: "language", // language-check: german-data
};

function store() {
  try { return globalThis.localStorage || null; } catch { return null; }
}

/** Value of `key`; if it is empty, the converted value of `oldKey` (then saved under `key` and removed). */
function read(l, key, oldKey, convert = (x) => x) {
  const v = l.getItem(key);
  if (v !== null || !oldKey) return v;
  const old = l.getItem(oldKey);
  if (old === null) return null;
  let n = old;
  try { n = convert(old); } catch { n = old; }
  try { l.setItem(key, n); l.removeItem(oldKey); } catch { /* keep the old entry */ }
  return n;
}

function renameFields(json) {
  const o = JSON.parse(json);
  if (!o || typeof o !== "object") return json;
  return JSON.stringify(Object.fromEntries(Object.entries(o).map(([k, v]) => [OLD_FIELDS[k] || k, v])));
}

/** @returns {{base: string, token: string, tokenId?: string, deviceId?: string, permissions?: string[], key?: string}|null} */
export function loadConnection() {
  const l = store();
  if (!l) return null;
  try {
    const d = JSON.parse(read(l, KEY, OLD_KEY, renameFields) || "null");
    return d && typeof d.token === "string" ? d : null;
  } catch { return null; }
}

export function saveConnection(v) {
  const l = store();
  if (!l) return false;
  try { l.setItem(KEY, JSON.stringify(v)); return true; } catch { return false; }
}

export function forgetConnection() {
  const l = store();
  try { l?.removeItem(KEY); l?.removeItem(OLD_KEY); } catch { /* does not matter */ }
}

// Subtitle choice (server session 40): language and SDH or "off", for the next film (core/text-tracks.js).
const SUBTITLES = "reference-web.subtitles";
const OLD_SUBTITLES = "referenz-web.untertitel"; // language-check: german-data

/** @returns {{off: true}|{language: string, sdh: boolean}|null} */
export function loadSubtitleChoice() {
  const l = store();
  try {
    const d = JSON.parse((l && read(l, SUBTITLES, OLD_SUBTITLES, renameFields)) || "null");
    return d && (d.off === true || typeof d.language === "string") ? d : null;
  } catch { return null; }
}

export function saveSubtitleChoice(w) {
  const l = store();
  try { if (w) l?.setItem(SUBTITLES, JSON.stringify(w)); else l?.removeItem(SUBTITLES); } catch { /* does not matter */ }
}

// UI language (server session 55): "de", "en" or nothing (like the browser), core/language.js.
const LANGUAGE = "reference-web.language";
const OLD_LANGUAGE = "referenz-web.sprache"; // language-check: german-data

export function loadLanguage() {
  try { const l = store(); return (l && read(l, LANGUAGE, OLD_LANGUAGE)) || null; } catch { return null; }
}

export function saveLanguage(s) {
  const l = store();
  try { if (s) l?.setItem(LANGUAGE, s); else l?.removeItem(LANGUAGE); } catch { /* does not matter */ }
}
