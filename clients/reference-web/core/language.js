// Language of the UI (server session 55, list 55 item 4). All texts the client sets itself are in core/texts.js
// (English, the base) and core/locale-de.js (German, complete). The choice comes from the switch in the header
// (remembered in localStorage), otherwise from the first browser language that exists, otherwise English. Texts of
// the server are translated by core/messages.js by their code; the same choice applies there.

import { TEXTS_EN } from "./texts.js";
import { TEXTS_DE } from "./locale-de.js";

export const TEXTS = Object.freeze({ en: TEXTS_EN, de: TEXTS_DE });
export const LANGUAGES = Object.freeze(Object.keys(TEXTS));
let selected = null;

/** First browser language the client knows (`en-GB` -> `en`); otherwise `en`. */
export function browserLanguage(languages = globalThis.navigator?.languages) {
  for (const s of languages || []) {
    const short = String(s).split("-")[0].toLowerCase();
    if (LANGUAGES.includes(short)) return short;
  }
  return "en";
}

/** The UI language: the selected one, otherwise the browser's. */
export function language() {
  return selected ?? browserLanguage();
}

/** Choice of the switch; `null` (or an unknown language) means again: like the browser. */
export function setLanguage(s) {
  selected = LANGUAGES.includes(s) ? s : null;
  return language();
}

function fillIn(template, values) {
  if (!values) return template;
  return template.replace(/\{([A-Za-z_0-9]+)\}/g, (whole, name) => (name in values && values[name] != null ? String(values[name]) : whole));
}

/**
 * Text for the key in the UI language, `{name}` from `values`. If it is missing there, the English one applies;
 * if that is missing too, the key itself (shows up in the test, see test/language.test.mjs).
 */
export function t(key, values, s = language()) {
  const v = TEXTS[s]?.[key] ?? TEXTS.en[key];
  if (typeof v === "function") return v(values || {});
  return v === undefined ? key : fillIn(v, values);
}

/** Number with `digits` decimal places: German with a comma ("758,6"), English with a point. */
export function decimal(x, digits = 1, s = language()) {
  if (!Number.isFinite(x)) return "–";
  const text = x.toFixed(digits);
  return s === "de" ? text.replace(".", ",") : text;
}

/** Locale for `toLocaleString` and `Intl` (date, time). */
export function locale(s = language()) {
  return s === "de" ? "de-DE" : "en-GB";
}

/** Text for the code under `prefix` (`codeText("update.mode_", "self")`), otherwise the code itself (new server values). */
export function codeText(prefix, code, values, s = language()) {
  return code != null && TEXTS.en[prefix + code] !== undefined ? t(prefix + code, values, s) : (code ?? "");
}
