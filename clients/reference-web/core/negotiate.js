// W1 to W3, W5: negotiation and choice of the offer for <video>.

import { fieldText } from "./messages.js";
import { t as tx } from "./language.js";

/** `POST /playback/negotiate`. */
export async function negotiate(v, { titleId, capabilities, languages, deviceId, fileId }) {
  const request = { title_id: titleId, capabilities };
  if (languages?.length) request.languages = languages;
  if (deviceId) request.device_id = deviceId;
  if (fileId) request.file_id = fileId;
  return (await v.request("POST", "/playback/negotiate", { json: request })).data;
}

/**
 * W2/W5: the first offer a native <video> can play. HLS only with native HLS (Safari);
 * range only MP4 (hardly any browser plays MKV progressively).
 * @returns {{ offer: object|null, skipped: object[] }}
 */
export function chooseOffer(response, { canHls, canMp4, canMkv = false }) {
  const skipped = [];
  const offers = [...(response?.offers || [])].sort((a, b) => a.rank - b.rank);
  for (const a of offers) {
    const ok = a.protocol === "hls" ? canHls
      : a.protocol === "range" ? (a.container === "mp4" ? canMp4 : a.container === "mkv" ? canMkv : false)
      : false;
    if (ok) return { offer: a, skipped };
    skipped.push(a);
  }
  return { offer: null, skipped };
}

/** W3: readable reasons why nothing fits. */
export function explainRejection(response, language) {
  const lines = [];
  for (const x of response?.rejected || []) {
    for (const g of x.reasons || []) lines.push(`${x.file_id}: ${fieldText(g, "text", language) || g.code}`);
  }
  if (response?.suggestion?.text) lines.push(tx("play.suggestion", { text: fieldText(response.suggestion, "text", language) }, language));
  return lines;
}

/**
 * Compare HLS `LANGUAGE` (BCP 47) with the user's preferred languages: only the primary language
 * counts. For values from the catalog (ISO 639-2/B, e.g. `ger`) the small table of common
 * languages is enough; the server compares completely (CineviaProtocol LanguageCode).
 */
const THREE_TO_TWO = {
  ger: "de", deu: "de", eng: "en", fre: "fr", fra: "fr", spa: "es", ita: "it", dut: "nl", nld: "nl",
  por: "pt", jpn: "ja", chi: "zh", zho: "zh", kor: "ko", rus: "ru", pol: "pl", cze: "cs", ces: "cs", // language-check: german-data (ISO codes)
  dan: "da", swe: "sv", nor: "no", fin: "fi", tur: "tr", gre: "el", ell: "el", hun: "hu", heb: "he",
  ara: "ar", hin: "hi", tha: "th", ukr: "uk",
};

export function primaryLanguage(code) {
  const h = String(code || "").split(/[-_]/)[0].toLowerCase();
  return THREE_TO_TWO[h] || h;
}

/** Index of the best track by preferred languages, otherwise -1. `tracks`: objects with `language`. */
export function bestTrack(tracks, languages) {
  for (const s of languages || []) {
    const i = tracks.findIndex((t) => primaryLanguage(t.language) === primaryLanguage(s));
    if (i >= 0) return i;
  }
  return -1;
}
