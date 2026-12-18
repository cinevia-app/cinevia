// Subtitle group in HLS (server session 40, job 34 item 3): the WebVTT renditions of the group `ut`
// (text tracks of the MKV and subtitle files next to the film) appear in the native <video> as TextTracks.
// Without DOM: `tracks` are objects with `kind`, `language`, `label` (like TextTrack), so tests can mimic them.
//
// The server sets `DEFAULT=NO` for all (docs/server.md, HLS); which track runs at the start is chosen by the client:
// - a remembered choice (language and SDH, or "off") from the last film, if the film has the language;
// - otherwise, and with "off", forced subtitles (FORCED=YES) in the audio language, automatically and
//   without changing the choice; if the audio changes, the forced track changes with it.
import { primaryLanguage } from "./negotiate.js";
import { t as tx } from "./language.js";

const KINDS = ["subtitles", "captions", "forced"];

/**
 * Subtitles among the TextTracks, with their index in `list` (for `mode`). Forced: `kind` "forced" (WebKit for
 * FORCED=YES) or "forced" in the name (older servers: the German word); SDH: `kind` "captions" (CHARACTERISTICS)
 * or "SDH" in the name; file: "(file)" in the name, as the server names subtitle files next to the film.
 */
export function textTracks(list) {
  return Array.from(list || []).map((t, index) => ({ t, index })).filter(({ t }) => KINDS.includes(t.kind)).map(({ t, index }) => {
    const label = String(t.label || "");
    return {
      index,
      language: t.language || null,
      label,
      forced: t.kind === "forced" || /\b(forced|erzwungen)\b/i.test(label), // language-check: german-data
      sdh: t.kind === "captions" || /\bSDH\b/.test(label),
      file: /\((file|Datei)\)/i.test(label), // language-check: german-data
    };
  });
}

/** Label for the selection. */
export function textTrackText(s) {
  const name = s.label || s.language || tx("tracks.track");
  const features = [s.language && !name.includes(s.language) ? s.language : null,
    s.forced && !/forced|erzwungen/i.test(name) ? tx("track.forced") : null, // language-check: german-data
    s.sdh && !/SDH/.test(name) ? "SDH" : null].filter(Boolean);
  return features.length ? `${name} (${features.join(", ")})` : name;
}

/** Forced track in the audio language; without an audio language the only forced one; otherwise null. */
export function forcedTextTrack(tracks, audioLanguage) {
  const f = (tracks || []).filter((s) => s.forced);
  if (audioLanguage) {
    const matching = f.find((s) => s.language && primaryLanguage(s.language) === primaryLanguage(audioLanguage));
    return matching ? matching.index : null;
  }
  return f.length === 1 ? f[0].index : null;
}

/**
 * Track at the start (or when new tracks appear): `choice` is the remembered choice (`{off: true}` or
 * `{language, sdh}`) or null. Result `{index, auto}`: `index` null means none; `auto` means forced
 * automatically (not chosen by the user).
 */
export function defaultTextTrack(tracks, { choice = null, audioLanguage = null } = {}) {
  if (choice && !choice.off && choice.language) {
    const same = (tracks || []).filter((s) => !s.forced && s.language && primaryLanguage(s.language) === primaryLanguage(choice.language));
    const best = same.find((s) => s.sdh === !!choice.sdh) || same[0];
    if (best) return { index: best.index, auto: false };
  }
  const f = forcedTextTrack(tracks, audioLanguage);
  return { index: f, auto: f !== null };
}

/** What the client remembers when the user picks `track` (null: off). Only language and SDH, no numbers. */
export function choiceFrom(track) {
  if (!track) return { off: true };
  if (track.forced || !track.language) return null;   // nothing new to remember
  return { language: primaryLanguage(track.language), sdh: !!track.sdh };
}
