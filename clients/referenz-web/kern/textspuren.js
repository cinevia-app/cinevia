// Untertitel-Gruppe im HLS (Server-Sitzung 40, Auftrag 34 Punkt 3): die WebVTT-Wiedergaben der Gruppe `ut`
// (Textspuren der MKV und Untertiteldateien neben dem Film) erscheinen im nativen <video> als TextTracks.
// Ohne DOM: `spuren` sind Objekte mit `kind`, `language`, `label` (wie TextTrack), damit Tests sie nachbilden.
//
// Der Server setzt `DEFAULT=NO` fuer alle (docs/server.md, HLS); welche Spur beim Start laeuft, waehlt der Client:
// - eine gemerkte Wahl (Sprache und SDH oder "aus") aus dem letzten Film, wenn der Film die Sprache hat;
// - sonst und bei "aus" erzwungene Untertitel (FORCED=YES) in der Sprache des Tons, automatisch und
//   ohne die Wahl zu aendern; wechselt der Ton, wechselt die erzwungene Spur mit.
import { hauptsprache } from "./aushandeln.js";
import { t as tx } from "./sprache.js";

const ARTEN = ["subtitles", "captions", "forced"];

/**
 * Untertitel unter den TextTracks, mit Index in `liste` (fuer `mode`). Erzwungen: `kind` "forced" (WebKit fuer
 * FORCED=YES) oder "erzwungen"/"forced" im Namen; SDH: `kind` "captions" (CHARACTERISTICS) oder "SDH" im Namen;
 * Datei: "(Datei)" im Namen, so nennt der Server Untertiteldateien neben dem Film.
 */
export function textspuren(liste) {
  return Array.from(liste || []).map((t, index) => ({ t, index })).filter(({ t }) => ARTEN.includes(t.kind)).map(({ t, index }) => {
    const label = String(t.label || "");
    return {
      index,
      sprache: t.language || null,
      label,
      erzwungen: t.kind === "forced" || /\b(erzwungen|forced)\b/i.test(label),
      sdh: t.kind === "captions" || /\bSDH\b/.test(label),
      datei: /\(Datei\)/.test(label),
    };
  });
}

/** Beschriftung fuer die Auswahl. */
export function textspurText(s) {
  const name = s.label || s.sprache || tx("ts.spur");
  const merkmale = [s.sprache && !name.includes(s.sprache) ? s.sprache : null,
    s.erzwungen && !/erzwungen|forced/i.test(name) ? tx("spur.erzwungen") : null,
    s.sdh && !/SDH/.test(name) ? "SDH" : null].filter(Boolean);
  return merkmale.length ? `${name} (${merkmale.join(", ")})` : name;
}

/** Erzwungene Spur in der Tonsprache, ohne Tonsprache die einzige erzwungene; sonst null. */
export function erzwungeneTextspur(spuren, tonSprache) {
  const f = (spuren || []).filter((s) => s.erzwungen);
  if (tonSprache) {
    const passend = f.find((s) => s.sprache && hauptsprache(s.sprache) === hauptsprache(tonSprache));
    return passend ? passend.index : null;
  }
  return f.length === 1 ? f[0].index : null;
}

/**
 * Spur beim Start (oder wenn neue Spuren dazukommen): `wahl` ist die gemerkte Wahl (`{aus: true}` oder
 * `{sprache, sdh}`) oder null. Ergebnis `{index, auto}`: `index` null heisst keine; `auto` heisst erzwungen
 * automatisch (nicht vom Nutzer gewaehlt).
 */
export function vorgabeTextspur(spuren, { wahl = null, tonSprache = null } = {}) {
  if (wahl && !wahl.aus && wahl.sprache) {
    const gleich = (spuren || []).filter((s) => !s.erzwungen && s.sprache && hauptsprache(s.sprache) === hauptsprache(wahl.sprache));
    const beste = gleich.find((s) => s.sdh === !!wahl.sdh) || gleich[0];
    if (beste) return { index: beste.index, auto: false };
  }
  const f = erzwungeneTextspur(spuren, tonSprache);
  return { index: f, auto: f !== null };
}

/** Was sich der Client merkt, wenn der Nutzer `spur` waehlt (null: aus). Nur Sprache und SDH, keine Nummern. */
export function wahlAus(spur) {
  if (!spur) return { aus: true };
  if (spur.erzwungen || !spur.sprache) return null;   // nichts Neues zu merken
  return { sprache: hauptsprache(spur.sprache), sdh: !!spur.sdh };
}
