// Image subtitles from the server (extension `subtitle_images`, conformance W6): PGS and VobSub tracks the
// browser does not show itself come as a timeline (`format=images`) with PNG images. Here without DOM: tracks,
// timeline including `503 subtitle_being_read`, choice of the forced track, placement over the video and a loader
// with at most two requests in flight. The layer over the video is built by app.js.

import { ProtocolError } from "./connection.js";
import { primaryLanguage } from "./negotiate.js";
import { t as tx } from "./language.js";

/** Track the server delivers as images. */
export function isImageTrack(s) {
  return (s?.format === "pgs" || s?.format === "vobsub") && (s.offered || []).includes("images");
}

/**
 * `GET /files/{id}/subtitles`: all tracks; `[]` for a server without the route (404 path) or without the permission.
 * Other errors propagate.
 */
export async function subtitleTracks(v, fileId) {
  try {
    const d = await v.get(`/files/${encodeURIComponent(fileId)}/subtitles`);
    return Array.isArray(d?.items) ? d.items : [];
  } catch (e) {
    if (e instanceof ProtocolError && (e.status === 403 || e.pathMissing)) return [];
    throw e;
  }
}

/**
 * Image tracks for playing a variant: its own, otherwise for a conversion those of the original
 * (`derived_from`, the converted DVD has the timing of the title). `{ fileId, tracks }`, where `fileId`
 * is the file the tracks belong to.
 */
export async function imageTracksForPlayback(v, fileId) {
  const own = (await subtitleTracks(v, fileId)).filter(isImageTrack);
  if (own.length) return { fileId, tracks: own };
  let file = null;
  try { file = await v.get(`/files/${encodeURIComponent(fileId)}`); } catch { /* without the file: none */ }
  const original = file?.derived_from;
  if (!original) return { fileId, tracks: [] };
  return { fileId: original, tracks: (await subtitleTracks(v, original)).filter(isImageTrack) };
}

/**
 * Fetch the timeline once. `{ plan }` or, while the server reads the track from the stream,
 * `{ beingRead: { percent, before, seconds } }` (`seconds` from `Retry-After`, otherwise 5).
 */
export async function getSchedule(v, fileId, track, { signal } = {}) {
  try {
    const { data } = await v.request("GET", `/files/${encodeURIComponent(fileId)}/subtitles/${track}`, { query: { format: "images" }, signal });
    return { plan: data };
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 503 && (e.detailCode === "subtitle_being_read" || e.code === "subtitle_being_read")) {
      const w = e.detailValues || {};
      return { beingRead: { percent: Number(w.percent ?? 0), before: Number(w.before ?? 0), seconds: Math.max(1, e.retryAfter ?? 5) } };
    }
    throw e;
  }
}

/**
 * Fetch the timeline and on `503` ask again after `Retry-After` until it is there (or `signal` aborts).
 * `onWait({ percent, before, seconds })` reports the state for the display.
 */
export async function awaitSchedule(v, fileId, track, { signal, onWait, waitFor = waitSeconds, atMostAttempts = 720 } = {}) {
  for (let i = 0; i < atMostAttempts; i++) {
    if (signal?.aborted) throw canceled();
    const r = await getSchedule(v, fileId, track, { signal });
    if (r.plan) return new ImagePlan(r.plan);
    onWait?.(r.beingRead);
    await waitFor(r.beingRead.seconds, signal);
  }
  throw new Error(tx("subs.schedule", { track, attempts: atMostAttempts }));
}

function canceled() {
  const e = new Error("canceled");
  e.name = "AbortError";
  return e;
}

function waitSeconds(s, signal) {
  return new Promise((ok, no) => {
    const t = setTimeout(ok, s * 1000);
    signal?.addEventListener?.("abort", () => { clearTimeout(t); no(canceled()); }, { once: true });
  });
}

/**
 * Track for the automatic choice when the user has chosen no subtitles (like the app): an image track marked
 * as forced in the audio language, otherwise the only forced one; otherwise null.
 */
export function forcedTrack(tracks, audioLanguage) {
  const f = (tracks || []).filter((s) => isImageTrack(s) && s.forced === true);
  if (audioLanguage) {
    const matching = f.find((s) => primaryLanguage(s.language) === primaryLanguage(audioLanguage));
    if (matching) return matching.track;
  }
  return f.length === 1 ? f[0].track : null;
}

/** Label for the selection: language, format, forced. */
export function trackText(s) {
  return tx("subs.image_track", { language: s.language || "?", format: s.format === "pgs" ? "PGS" : "VobSub", forced: s.forced ? tx("subs.forced") : "" });
}

/**
 * Where the picture lies in the element: `object-fit: contain` (default for <video>), so centered with bars.
 * `video*` is the picture size of the stream (`videoWidth`/`videoHeight`, already with aspect ratio).
 */
export function contentRect(elementWidth, elementHeight, videoWidth, videoHeight) {
  if (!(elementWidth > 0 && elementHeight > 0)) return { x: 0, y: 0, width: 0, height: 0 };
  if (!(videoWidth > 0 && videoHeight > 0)) return { x: 0, y: 0, width: elementWidth, height: elementHeight };
  const s = Math.min(elementWidth / videoWidth, elementHeight / videoHeight);
  const width = videoWidth * s, height = videoHeight * s;
  return { x: (elementWidth - width) / 2, y: (elementHeight - height) / 2, width, height };
}

/**
 * Placement of an image in the element: `x`/`y`/`width`/`height` of the item apply in `resolution` (Blu-ray 1920x1080,
 * DVD 720x576 also for 16:9); both axes scaled separately to the content rectangle, so anamorphic DVDs are right.
 */
export function placement(item, resolution, rect) {
  const sx = rect.width / (resolution?.width || 1), sy = rect.height / (resolution?.height || 1);
  return {
    x: rect.x + item.x * sx, y: rect.y + item.y * sy,
    width: item.width * sx, height: item.height * sy,
  };
}

/** Timeline `SubtitleImages`: items by start, lookup by time. */
export class ImagePlan {
  constructor(plan) {
    this.track = plan?.track;
    this.resolution = plan?.resolution || { width: 0, height: 0 };
    this.items = [...(plan?.items || [])].sort((a, b) => a.start - b.start || a.number - b.number);
    this.forced = this.items.filter((e) => e.forced).length;
    // longest duration: this far back the search for a still running image must go
    this.longest = this.items.reduce((m, e) => Math.max(m, e.end - e.start), 0);
  }

  /** Index of the first item with `start > time`. */
  #after(time) {
    let lo = 0, hi = this.items.length;
    while (lo < hi) {
      const m = (lo + hi) >> 1;
      if (this.items[m].start <= time) lo = m + 1; else hi = m;
    }
    return lo;
  }

  /** Items visible at `time` (seconds); with `onlyForced` only the forced ones. */
  active(time, { onlyForced = false } = {}) {
    const r = [];
    for (let i = this.#after(time) - 1; i >= 0; i--) {
      const e = this.items[i];
      if (e.start < time - this.longest) break;
      if (e.end > time && (!onlyForced || e.forced)) r.push(e);
    }
    return r.reverse();
  }

  /** What is to be seen next: the active ones, then up to `n` upcoming within `seconds`. */
  stock(time, { n = 4, seconds = 30, onlyForced = false } = {}) {
    const r = this.active(time, { onlyForced });
    for (let i = this.#after(time); i < this.items.length && r.length < n + 2; i++) {
      const e = this.items[i];
      if (e.start > time + seconds) break;
      if (!onlyForced || e.forced) r.push(e);
    }
    return r;
  }
}

/**
 * Loads images by a wish list: at most `maxInFlight` requests at once (the Pi reads the track for them),
 * the first wishes first; whatever is no longer wished for and still waiting drops out of the queue. Loaded
 * images stay up to `keep` pieces (the most recently used); `release` frees one (blob URL).
 */
export class ImageLoader {
  /**
   * @param {object} o
   * @param {(item: object, signal: AbortSignal|undefined) => Promise<any>} o.fetch  returns the value (e.g. a blob URL) or null
   * @param {(value: any) => void} [o.release] releases a value no longer needed (e.g. revokes the blob URL)
   */
  constructor({ fetch, release = () => {}, maxInFlight = 2, keep = 24, onDone = () => {}, onError = () => {} }) {
    this.fetch = fetch;
    this.release = release;
    this.maxInFlight = maxInFlight;
    this.keep = keep;
    this.onDone = onDone;
    this.onError = onError;
    this.done = new Map();   // number -> value (order = most recently used)
    this.running = new Map();  // number -> AbortController
    this.queue = [];
    this.requested = 0;
  }

  get inFlight() { return this.running.size; }

  /** Value of a loaded image (and remember it as used), otherwise undefined. */
  value(number) {
    if (!this.done.has(number)) return undefined;
    const w = this.done.get(number);
    this.done.delete(number);
    this.done.set(number, w);
    return w;
  }

  /** Wish list in order (active ones first, then the next ones). */
  wishes(items) {
    const fresh = items.filter((e) => !this.done.has(e.number) && !this.running.has(e.number));
    this.queue = fresh;
    this.#start();
  }

  #start() {
    while (this.running.size < this.maxInFlight && this.queue.length) {
      const e = this.queue.shift();
      if (this.done.has(e.number) || this.running.has(e.number)) continue;
      const ac = typeof AbortController === "function" ? new AbortController() : null;
      this.running.set(e.number, ac);
      this.requested++;
      Promise.resolve()
        .then(() => this.fetch(e, ac?.signal))
        .then((w) => {
          if (!this.running.has(e.number)) { if (w != null) this.release(w); return; }
          this.running.delete(e.number);
          if (w != null) {
            this.done.set(e.number, w);
            this.#shorten();
            this.onDone(e);
          }
        })
        .catch((f) => {
          this.running.delete(e.number);
          if (f?.name !== "AbortError") this.onError(e, f);
        })
        .finally(() => this.#start());
    }
  }

  #shorten() {
    while (this.done.size > this.keep) {
      const [n, w] = this.done.entries().next().value;
      this.done.delete(n);
      this.release(w);
    }
  }

  /** Abort and release everything (track change, end of playback). */
  stop() {
    for (const ac of this.running.values()) ac?.abort();
    this.running.clear();
    this.queue = [];
    for (const w of this.done.values()) this.release(w);
    this.done.clear();
  }
}
