// W1: Faehigkeiten des Browsers aus Laufzeitabfragen, nicht aus dem User-Agent.
// `ermittleFaehigkeiten` bekommt die Abfragen als Funktionen, damit Tests sie vorgeben koennen.

/** Codec-Zeichenketten fuer die Abfragen (RFC 6381). */
export const PROBEN = {
  video: {
    h264: ['video/mp4; codecs="avc1.640029"', 'video/mp4; codecs="avc1.4d401f"'],
    hevc: ['video/mp4; codecs="hvc1.1.6.L120.90"', 'video/mp4; codecs="hvc1.1.6.L93.B0"'],
    av1: ['video/mp4; codecs="av01.0.08M.08"'],
  },
  // HDR braucht Main10 bzw. 10-Bit-AV1 und einen Bildschirm mit hohem Dynamikumfang.
  video10: {
    hevc: 'video/mp4; codecs="hvc1.2.4.L153.B0"',
    av1: 'video/mp4; codecs="av01.0.12M.10"',
  },
  audio: {
    aac: ['audio/mp4; codecs="mp4a.40.2"'],
    ac3: ['audio/mp4; codecs="ac-3"'],
    eac3: ['audio/mp4; codecs="ec-3"'],
    flac: ['audio/mp4; codecs="flac"', 'audio/flac'],
    opus: ['audio/mp4; codecs="opus"', 'audio/webm; codecs="opus"'],
    alac: ['audio/mp4; codecs="alac"'],
  },
  hls: ["application/vnd.apple.mpegurl", "application/x-mpegURL"],
  mp4: ['video/mp4; codecs="avc1.640029, mp4a.40.2"', "video/mp4"],
  mkv: ["video/x-matroska", 'video/x-matroska; codecs="avc1.640029"'],
};

/**
 * @param {object} p
 * @param {(t: string) => string} p.canPlayType  `HTMLMediaElement.canPlayType` ("", "maybe", "probably")
 * @param {(t: string) => boolean} [p.isTypeSupported] `MediaSource.isTypeSupported`, fehlt ohne MSE
 * @param {boolean} [p.hdrBildschirm] `matchMedia("(dynamic-range: high)").matches`
 * @returns {{ faehigkeiten: object, befund: object }} Faehigkeiten nach Schema und die Rohantworten
 */
export function ermittleFaehigkeiten({ canPlayType, isTypeSupported, hdrBildschirm = false }) {
  const befund = {};
  const nativ = (t) => { const r = canPlayType(t) || ""; befund[t] = { nativ: r }; return r !== ""; };
  const mse = (t) => {
    if (!isTypeSupported) return false;
    let r = false;
    try { r = !!isTypeSupported(t); } catch { r = false; }
    befund[t] = { ...(befund[t] || {}), mse: r };
    return r;
  };
  // Nativ zaehlt fuer HLS und Range; MSE nur als Befund (ohne hls.js nutzt dieser Client kein MSE).
  const geht = (liste) => liste.some((t) => { const n = nativ(t); mse(t); return n; });

  const kannHls = geht(PROBEN.hls);
  const kannMp4 = geht(PROBEN.mp4);
  const kannMkv = geht(PROBEN.mkv);

  const video = Object.entries(PROBEN.video).filter(([, l]) => geht(l)).map(([c]) => c);
  const audio = Object.entries(PROBEN.audio).filter(([, l]) => geht(l)).map(([c]) => c);
  const hdr = ["sdr"];
  if (hdrBildschirm) {
    const zehn = Object.entries(PROBEN.video10).filter(([c, t]) => video.includes(c) && nativ(t));
    if (zehn.length) hdr.push("hdr10", "hlg");
  }
  const container = [];
  if (kannMp4) container.push("mp4");
  if (kannMkv) container.push("mkv");
  if (kannHls) container.push("hls");

  const faehigkeiten = {
    container,
    video,
    hdr,
    audio,
    // <track> zeigt WebVTT in jedem Browser; Bild-Untertitel (PGS, VobSub) bräuchten eine eigene Ebene.
    untertitel: ["webvtt"],
  };
  // Ohne MP4 und HLS kann <video> nichts davon spielen: ehrlich leer melden (W1).
  return { faehigkeiten, befund, kannHls, kannMp4, kannMkv };
}

/** Faehigkeiten im echten Browser. */
export function faehigkeitenDesBrowsers(dokument = globalThis.document, fenster = globalThis) {
  const v = dokument.createElement("video");
  const ms = fenster.ManagedMediaSource || fenster.MediaSource;
  return ermittleFaehigkeiten({
    canPlayType: (t) => v.canPlayType(t),
    isTypeSupported: ms && ms.isTypeSupported ? (t) => ms.isTypeSupported(t) : undefined,
    hdrBildschirm: !!(fenster.matchMedia && fenster.matchMedia("(dynamic-range: high)").matches),
  });
}

/** Bevorzugte Sprachen des Nutzers, wie der Browser sie kennt (BCP 47; der Server normalisiert). */
export function sprachenDesBrowsers(nav = globalThis.navigator) {
  const l = (nav && (nav.languages?.length ? nav.languages : [nav.language])) || [];
  const haupt = [];
  for (const s of l) {
    const h = String(s).split(/[-_]/)[0].toLowerCase();
    if (h && !haupt.includes(h)) haupt.push(h);
  }
  return haupt.length ? haupt : ["de"];
}
