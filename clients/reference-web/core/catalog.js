// Pairing, catalog, chapters, progress. Without DOM.

import { CLIENT, ProtocolError, nowRFC3339 } from "./connection.js";
import { fieldText, decimal } from "./messages.js";
import { t as tx, language, locale } from "./language.js";

// MARK: Pairing (K2, K5)

/** `POST /pairing`. The code appears at the server (web UI, startup output, log). */
export async function requestPairing(v, { deviceName, capabilities } = {}) {
  const request = {
    device_name: (deviceName || "Browser").slice(0, 64),
    device_kind: "web",
    platform: "web",
    client: CLIENT,
  };
  if (capabilities) request.capabilities = capabilities;
  return (await v.request("POST", "/pairing", { json: request, withoutToken: true })).data;
}

/** `POST /pairing/{id}/confirm`. Returns a PairingResult with the token (only this one time). */
export async function confirmPairing(v, pairingId, code) {
  const c = String(code || "").replace(/\D/g, "");
  return (await v.request("POST", `/pairing/${encodeURIComponent(pairingId)}/confirm`,
    { json: { code: c }, withoutToken: true })).data;
}

/** K5: revoke the own token. A token that is already invalid counts as done. */
export async function unpair(v, tokenId) {
  if (!tokenId) return false;
  try {
    await v.request("DELETE", `/tokens/${encodeURIComponent(tokenId)}`);
    return true;
  } catch (e) {
    if (e instanceof ProtocolError && (e.status === 401 || e.status === 404)) return true;
    throw e;
  }
}

// MARK: Catalog (S1, G5)

/** One page of `GET /titles`. `next` is the cursor for the next one (G5: never assume that is all). */
export async function titlesPage(v, { search, after, limit = 50, status, kind, genre, sort, fsk, year_from, year_to } = {}) {
  const d = await v.get("/titles", { search, after, limit, status, kind, genre, sort, fsk, year_from, year_to });
  return { items: d?.items || [], next: d?.next || null, total: d?.total ?? null };
}

export async function title(v, id, { language } = {}) {
  return v.get(`/titles/${encodeURIComponent(id)}`, { language });
}

/**
 * Options for the filter from `GET /genres`: one option per genre family (value is the `id` of the
 * family), under `other` also the genres without a family one by one (value is the Q-ID).
 * Older servers return genres without `genres` in them; then one option per genre.
 */
export function genreSelection(items) {
  const r = [];
  for (const g of items || []) {
    r.push({ value: g.id, text: `${g.name} (${g.count})` });
    if (g.id === "other") for (const x of g.genres || []) r.push({ value: x.id, text: `\u00a0\u00a0${x.name} (${x.count})` });
  }
  return r;
}

/** `GET /genres`: families `[{id, name, count, genres}]`; `[]` if the server does not know the path (older server). */
export async function getGenres(v, { language } = {}) {
  try {
    return (await v.get("/genres", { language }))?.items || [];
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404 && e.pathMissing) return [];
    throw e;
  }
}

/**
 * Short hint why a title is in the search results (`match_reason`, server session 30). Hits in the
 * title need none; the others name the place, unknown values (newer servers) stay silent.
 */
export function matchHint(reason) {
  return ["original_title", "series", "cast", "director", "typo", "content"].includes(reason) ? tx(`catalog.hit_${reason}`) : null;
}

/** Seconds as "1 h 52 min" or "48 min". */
export function durationText(s) {
  if (!(s > 0)) return null;
  const m = Math.round(s / 60);
  return m >= 60 ? `${Math.floor(m / 60)} h ${m % 60} min` : `${m} min`;
}

/** "1997-09-07" -> "7 September 1997" (German "7.9.1997"), "1997" stays. */
export function dateText(d) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(d || "");
  if (!m) return d || null;
  if (language() === "de") return `${Number(m[3])}.${Number(m[2])}.${m[1]}`;
  return new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]))).toLocaleDateString(locale(), { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
}

/** Metadata of a title as lines [label, text] for the detail page; empty fields are left out. */
export function metadataLines(m) {
  if (!m) return [];
  const list = (a) => (Array.isArray(a) && a.length ? a.join(", ") : null);
  return [
    [tx("catalog.episode"), m.episode_title],
    [tx("catalog.content"), m.episode_description],
    [tx("catalog.plot"), m.content],
    [tx("catalog.description"), m.description],
    [tx("catalog.genres"), m.families?.length ? list(m.families.filter((f) => f.id !== "other").map((f) => f.name)) ?? list(m.genres) : list(m.genres)],
    [tx("catalog.genres_wikidata"), m.families?.length ? list(m.genres) : null],
    [tx("catalog.director"), list(m.director)],
    [tx("catalog.cast"), list(m.cast)],
    [tx("catalog.runtime"), durationText(m.runtime)],
    [tx("catalog.released"), dateText(m.release_date)],
    [tx("catalog.original_title"), m.original_title],
    [tx("catalog.fsk"), m.fsk != null ? (m.fsk === 0 ? tx("catalog.fsk_0") : tx("catalog.fsk_from", { fsk: m.fsk })) : null],
    [tx("catalog.rating"), m.rating != null ? `${decimal(m.rating)} / 10 (TMDB)` : null],
    ["IMDb", m.imdb_id],
    [tx("catalog.sources"), list(m.sources)],
  ].filter(([, w]) => w != null && w !== "");
}

/** W7: chapters; `null` if the server does not know the path, `[]` without chapters. */
export async function getChapters(v, fileId, playlist) {
  try {
    const d = await v.get(`/files/${encodeURIComponent(fileId)}/chapters`, { playlist });
    return d?.items || [];
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404) return e.pathMissing ? null : [];
    throw e;
  }
}

// MARK: Progress

/** `GET /progress/{title_id}`; `null` if never played. */
export async function getProgress(v, titleId) {
  try {
    return await v.get(`/progress/${encodeURIComponent(titleId)}`);
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404) return null;
    throw e;
  }
}

/**
 * `PUT /progress/{title_id}`. If the state on the server is newer, it answers `409` with `current`;
 * then that one applies (return value `{ stale: true, snapshot }`).
 */
export async function setProgress(v, titleId, { position, duration, fileId, watched, time = new Date() }) {
  const message = { position: Math.max(0, Math.round(position * 10) / 10), changed_at: nowRFC3339(time) };
  if (Number.isFinite(duration) && duration > 0) message.duration = Math.round(duration * 10) / 10;
  if (fileId) message.file_id = fileId;
  if (watched !== undefined) message.watched = watched;
  try {
    const d = (await v.request("PUT", `/progress/${encodeURIComponent(titleId)}`, { json: message })).data;
    return { stale: false, snapshot: d };
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 409) return { stale: true, snapshot: e.current };
    throw e;
  }
}

// MARK: Watchlist

/**
 * `GET /lists/watchlist`: page of the account's watchlist (newest first, with `title` in short form).
 * `null` if the server knows no lists (older server, `404`).
 */
export async function getWatchlist(v, { after, limit = 50 } = {}) {
  try {
    return await v.get("/lists/watchlist", { after, limit });
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404) return null;
    throw e;
  }
}

/** `GET /lists/watchlist/{title_id}`: is the title on the watchlist? (`404 not_on_list` means no.) */
export async function isOnWatchlist(v, titleId) {
  try {
    await v.get(`/lists/watchlist/${encodeURIComponent(titleId)}`);
    return true;
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404) return false;
    throw e;
  }
}

/** `PUT /lists/watchlist/{title_id}` (permission `play`); adding twice changes nothing. */
export async function addToWatchlist(v, titleId) {
  return (await v.request("PUT", `/lists/watchlist/${encodeURIComponent(titleId)}`)).data;
}

/** `DELETE /lists/watchlist/{title_id}`; if the title was not on the list, that is fine too. */
export async function removeFromWatchlist(v, titleId) {
  await v.request("DELETE", `/lists/watchlist/${encodeURIComponent(titleId)}`);
}

// MARK: Offset

/**
 * `GET /files/{file_id}/offset`: audio and subtitle offset of the variant (shared by all devices).
 * `null` if the server does not know the path or the file is missing.
 */
export async function getOffset(v, fileId) {
  try {
    return await v.get(`/files/${encodeURIComponent(fileId)}/offset`);
  } catch (e) {
    if (e instanceof ProtocolError && e.status === 404) return null;
    throw e;
  }
}

/** Display of the offset, only the values other than 0 ("Audio −120 ms · Subtitles +500 ms"); otherwise "". */
export function offsetText(x) {
  if (!x) return "";
  const ms = (n) => `${n > 0 ? "+" : "−"}${Math.abs(n)} ms`;
  return [x.audio_ms ? tx("catalog.offset_audio", { ms: ms(x.audio_ms) }) : null, x.subtitle_ms ? tx("catalog.offset_subtitle", { ms: ms(x.subtitle_ms) }) : null]
    .filter(Boolean).join(" · ");
}

// MARK: Review (maintenance)

/** `GET /review`: review list; `duplicates` are groups that may be one film. */
export async function getReviewList(v, { title, after, limit = 50 } = {}) {
  const d = await v.get("/review", { title, after, limit });
  return { items: d?.items || [], next: d?.next || null, total: d?.total ?? null,
    duplicates: d?.duplicates ?? null };
}

/**
 * Candidates of a review list item for display: title, year, points in percent, source, image
 * (address at the server, `candidates[].image`, never TMDB or Wikidata directly) and reasons as texts. On a TV,
 * candidates can only be told apart by image and year; older servers without `image`/`reasons` give `null` or [].
 */
export function candidateLines(item, language) {
  return (item?.candidates || []).map((k) => ({
    title: k.title,
    year: k.year ?? null,
    original_title: k.original_title && k.original_title !== k.title ? k.original_title : null,
    percent: typeof k.points === "number" ? Math.round(k.points * 100) : null,
    source: k.source || (k.wikidata_id ? "wikidata" : k.tmdb_id ? "tmdb" : null),
    identifier: k.wikidata_id || (k.tmdb_id ? `tmdb ${k.tmdb_id}` : null),
    image: k.image || null,
    reasons: (k.reasons || []).map((g) => fieldText(g, "text", language)),
  }));
}

/** Only `https:` addresses become links; everything else (including `javascript:`) stays text. */
function secureAddress(u) {
  return typeof u === "string" && /^https:\/\/[^\s"'<>]+$/.test(u) ? u : null;
}

/**
 * Image attribution (`ImageAttribution`, since server session 60) as parts of one line: author, license (with a link
 * to the license text), source (with a link to the image's page). Free licenses require this notice when shown.
 * If author and license are missing, the source remains with the page that has everything. `null` without attribution.
 */
export function imageAttribution(n) {
  if (!n || typeof n !== "object") return null;
  const parts = [];
  if (typeof n.author === "string" && n.author.trim()) parts.push({ kind: "author", text: n.author.trim(), address: null });
  if (typeof n.license === "string" && n.license.trim()) parts.push({ kind: "license", text: n.license.trim(), address: secureAddress(n.license_url) });
  const names = { commons: "Wikimedia Commons", tmdb: "TMDB", converter: tx("image.source_converter") };
  const source = typeof n.source === "string" && n.source ? (names[n.source] || n.source) : null;
  const page = secureAddress(n.page);
  if (source || page) parts.push({ kind: "source", text: source || tx("image.source_page"), address: page });
  // Sentence the source requires (TMDB, since server session 65): as it is, never as a link
  if (typeof n.credit === "string" && n.credit.trim()) parts.push({ kind: "credit", text: n.credit.trim(), address: null });
  return parts.length ? parts : null;
}

/**
 * Poster of the detail page from `Title.images`: path, origin and whether the image is shown whole. `thumbnail` (image
 * from the film) and `candidate` (mostly a logo or still) are landscape or cut out: fitted instead of cropped to
 * portrait. Unknown origin (open list of values) and older servers without the field: like a poster. `null` without a poster.
 */
export function posterDisplay(images) {
  if (!images || typeof images.poster !== "string" || !images.poster) return null;
  const origin = typeof images.poster_origin === "string" ? images.poster_origin : null;
  return { path: images.poster, origin, fitted: origin === "candidate" || origin === "thumbnail",
    attribution: imageAttribution(images.poster_attribution) };
}

/**
 * `POST /review/duplicates` (permission `maintain`). `decision`: `consolidate` (one title with
 * all variants, the first remains) or `separated` (different films, do not suggest again).
 */
export async function decideDuplicates(v, titleIds, decision) {
  return (await v.request("POST", "/review/duplicates", { json: { title: titleIds, decision } })).data;
}
