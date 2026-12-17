// W1 bis W3, W5: Aushandeln und Wahl des Angebots fuer <video>.

import { feldtext } from "./meldungen.js";

/** `POST /wiedergabe/aushandeln`. */
export async function aushandeln(v, { titelId, faehigkeiten, sprachen, geraetId, dateiId }) {
  const anfrage = { titel_id: titelId, faehigkeiten };
  if (sprachen?.length) anfrage.sprachen = sprachen;
  if (geraetId) anfrage.geraet_id = geraetId;
  if (dateiId) anfrage.datei_id = dateiId;
  return (await v.anfrage("POST", "/wiedergabe/aushandeln", { json: anfrage })).daten;
}

/**
 * W2/W5: das erste Angebot, das ein natives <video> spielen kann. HLS nur mit nativem HLS
 * (Safari); Range nur MP4 (MKV spielt kaum ein Browser progressiv).
 * @returns {{ angebot: object|null, uebersprungen: object[] }}
 */
export function waehleAngebot(antwort, { kannHls, kannMp4, kannMkv = false }) {
  const uebersprungen = [];
  const angebote = [...(antwort?.angebote || [])].sort((a, b) => a.rang - b.rang);
  for (const a of angebote) {
    const ok = a.protokoll === "hls" ? kannHls
      : a.protokoll === "range" ? (a.container === "mp4" ? kannMp4 : a.container === "mkv" ? kannMkv : false)
      : false;
    if (ok) return { angebot: a, uebersprungen };
    uebersprungen.push(a);
  }
  return { angebot: null, uebersprungen };
}

/** W3: lesbare Gruende, warum nichts passt. */
export function erklaereAblehnung(antwort, sprache) {
  const zeilen = [];
  for (const x of antwort?.abgelehnt || []) {
    for (const g of x.gruende || []) zeilen.push(`${x.datei_id}: ${feldtext(g, "text", sprache) || g.code}`);
  }
  if (antwort?.vorschlag?.text) zeilen.push(`Vorschlag: ${feldtext(antwort.vorschlag, "text", sprache)}`);
  return zeilen;
}

/**
 * HLS-`LANGUAGE` (BCP 47) und die Wunschsprachen des Nutzers vergleichen: nur die Hauptsprache
 * zaehlt. Fuer Werte aus dem Katalog (ISO 639-2/B, etwa `ger`) reicht die kleine Tabelle der
 * haeufigen Sprachen; der Server vergleicht vollstaendig (FilmhortProtokoll.Sprachcode).
 */
const DREI_ZU_ZWEI = {
  ger: "de", deu: "de", eng: "en", fre: "fr", fra: "fr", spa: "es", ita: "it", dut: "nl", nld: "nl",
  por: "pt", jpn: "ja", chi: "zh", zho: "zh", kor: "ko", rus: "ru", pol: "pl", cze: "cs", ces: "cs",
  dan: "da", swe: "sv", nor: "no", fin: "fi", tur: "tr", gre: "el", ell: "el", hun: "hu", heb: "he",
  ara: "ar", hin: "hi", tha: "th", ukr: "uk",
};

export function hauptsprache(code) {
  const h = String(code || "").split(/[-_]/)[0].toLowerCase();
  return DREI_ZU_ZWEI[h] || h;
}

/** Index der besten Spur nach Wunschsprachen, sonst -1. `spuren`: Objekte mit `language`. */
export function besteSpur(spuren, sprachen) {
  for (const s of sprachen || []) {
    const i = spuren.findIndex((t) => hauptsprache(t.language) === hauptsprache(s));
    if (i >= 0) return i;
  }
  return -1;
}
