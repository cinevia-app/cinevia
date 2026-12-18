// W1: capabilities of the browser from runtime queries, not from the user agent.
// `determineCapabilities` gets the queries as functions so tests can supply them.

/** Codec strings for the queries (RFC 6381). */
export const SAMPLES = {
  video: {
    h264: ['video/mp4; codecs="avc1.640029"', 'video/mp4; codecs="avc1.4d401f"'],
    hevc: ['video/mp4; codecs="hvc1.1.6.L120.90"', 'video/mp4; codecs="hvc1.1.6.L93.B0"'],
    av1: ['video/mp4; codecs="av01.0.08M.08"'],
  },
  // HDR needs Main10 or 10-bit AV1 and a screen with high dynamic range.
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
 * @param {(t: string) => boolean} [p.isTypeSupported] `MediaSource.isTypeSupported`, absent without MSE
 * @param {boolean} [p.hdrScreen] `matchMedia("(dynamic-range: high)").matches`
 * @returns {{ capabilities: object, finding: object, canHls: boolean, canMp4: boolean, canMkv: boolean }} capabilities per schema and the raw answers
 */
export function determineCapabilities({ canPlayType, isTypeSupported, hdrScreen = false }) {
  const finding = {};
  const native = (t) => { const r = canPlayType(t) || ""; finding[t] = { native: r }; return r !== ""; };
  const mse = (t) => {
    if (!isTypeSupported) return false;
    let r = false;
    try { r = !!isTypeSupported(t); } catch { r = false; }
    finding[t] = { ...(finding[t] || {}), mse: r };
    return r;
  };
  // Native counts for HLS and range; MSE only as a finding (without hls.js this client uses no MSE).
  const playable = (list) => list.some((t) => { const n = native(t); mse(t); return n; });

  const canHls = playable(SAMPLES.hls);
  const canMp4 = playable(SAMPLES.mp4);
  const canMkv = playable(SAMPLES.mkv);

  const video = Object.entries(SAMPLES.video).filter(([, l]) => playable(l)).map(([c]) => c);
  const audio = Object.entries(SAMPLES.audio).filter(([, l]) => playable(l)).map(([c]) => c);
  const hdr = ["sdr"];
  if (hdrScreen) {
    const tenBit = Object.entries(SAMPLES.video10).filter(([c, t]) => video.includes(c) && native(t));
    if (tenBit.length) hdr.push("hdr10", "hlg");
  }
  const container = [];
  if (canMp4) container.push("mp4");
  if (canMkv) container.push("mkv");
  if (canHls) container.push("hls");

  const capabilities = {
    container,
    video,
    hdr,
    audio,
    // <track> shows WebVTT in every browser; image subtitles (PGS, VobSub) would need a layer of their own.
    subtitles: ["webvtt"],
  };
  // Without MP4 and HLS, <video> can play none of it: report honestly empty (W1).
  return { capabilities, finding, canHls, canMp4, canMkv };
}

/** Capabilities in the real browser. */
export function getBrowserCapabilities(doc = globalThis.document, window = globalThis) {
  const v = doc.createElement("video");
  const ms = window.ManagedMediaSource || window.MediaSource;
  return determineCapabilities({
    canPlayType: (t) => v.canPlayType(t),
    isTypeSupported: ms && ms.isTypeSupported ? (t) => ms.isTypeSupported(t) : undefined,
    hdrScreen: !!(window.matchMedia && window.matchMedia("(dynamic-range: high)").matches),
  });
}

/** Preferred languages of the user as the browser knows them (BCP 47; the server normalizes). */
export function getBrowserLanguages(nav = globalThis.navigator) {
  const l = (nav && (nav.languages?.length ? nav.languages : [nav.language])) || [];
  const main = [];
  for (const s of l) {
    const h = String(s).split(/[-_]/)[0].toLowerCase();
    if (h && !main.includes(h)) main.push(h);
  }
  return main.length ? main : ["en"];
}
