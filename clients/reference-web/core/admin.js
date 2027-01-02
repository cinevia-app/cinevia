// Administration (server session 25): jobs, settings, sources and server state. No DOM; runs in the
// browser and under Node (tests). Each function names the permission it needs; if it is missing, the server
// answers 403 and `ProtocolError.detailValues.permission` names it. Server texts go through `fieldText` (de/en).

import { fieldText, messageText } from "./messages.js";
import { t, decimal, codeText, locale } from "./language.js";

// MARK: Jobs

export const JOB_STATUSES = ["waiting", "running", "done", "error", "canceled"];

/** `GET /jobs` (permission `read`), newest first; continue with `after` = `next` of the previous page. */
export async function jobsPage(v, { status, kind, after, limit = 50 } = {}) {
  const d = await v.get("/jobs", { status, kind, after, limit });
  return { items: d?.items || [], next: d?.next || null };
}

/** `GET /jobs/overview` (permission `read`). */
export async function jobsOverview(v) {
  return v.get("/jobs/overview");
}

/**
 * `POST /jobs/enqueue` (permission `maintain`): `probe` only counts (preview); otherwise up to `cap`
 * `convert_video` jobs are created.
 */
export async function enqueue(v, { cap, probe = false, thumbnails } = {}) {
  const json = {};
  if (cap != null) json.cap = cap;
  if (thumbnails) json.thumbnails = true;
  const r = await v.request("POST", "/jobs/enqueue", { json, query: probe ? { probe: "1" } : undefined });
  return r.data;
}

/**
 * Result of `enqueue` as texts: header line (the server's message), one line per title, and for each
 * rejected or skipped title the reason (de/en via `reason_code`).
 */
export function enqueueingLines(r, { language } = {}) {
  if (!r) return { header: "", title: [], reasons: [] };
  const title = (r.title || []).map((x) => [x.title, x.year,
    x.season != null ? `S${String(x.season).padStart(2, "0")}E${String(x.episode ?? 0).padStart(2, "0")}` : null,
    Number.isFinite(x.duration) ? durationShort(x.duration) : null, x.job_id, x.space ? t("admin.space", { space: x.space }) : null].filter((x) => x != null && x !== "").join(" · "));
  const reasons = [...(r.rejected || []), ...(r.skipped || [])]
    .map((g) => `${g.title_id || g.path || ""}: ${fieldText(g, "reason", language)}`);
  return { header: fieldText(r, "message", language), title, reasons };
}

/** Only for `error` and `canceled` (otherwise the server answers 409). */
export function retryable(a) {
  return a?.status === "error" || a?.status === "canceled";
}

/** `POST /jobs/{id}/retry` (permission `maintain`): `new` is false if an identical one is already open (200). */
export async function retryJob(v, id) {
  const r = await v.request("POST", `/jobs/${encodeURIComponent(id)}/retry`);
  return { job: r.data, new: r.status === 201 };
}

/** `DELETE /jobs/{id}` (permission `maintain`), only `waiting` and `running`. */
export async function cancelJob(v, id) {
  return (await v.request("DELETE", `/jobs/${encodeURIComponent(id)}`)).data;
}


/**
 * Rows [label, value] for the overview: the server's message in the UI language, then running since,
 * next done, next start, estimated end, used and free space.
 */
export function overviewLines(u, { language, now = new Date() } = {}) {
  if (!u) return [];
  const z = [[t("admin.snapshot"), fieldText(u, "message", language)]];
  if (u.running_since) z.push([t("admin.running_since"), timestampText(u.running_since, now)]);
  if (u.next_done) z.push([t("admin.next_done"), timestampText(u.next_done, now)]);
  if (u.next_start) z.push([t("admin.next_start"), timestampText(u.next_start, now) + (u.waiting_on ? `, ${t("admin.waiting", { waitingFor: codeText("admin.waiting_on_", u.waiting_on) })}` : "")]);
  if (u.night_window) z.push([t("settings.night_window"), `${u.night_window} (${t(u.night_window_open ? "admin.open" : "admin.closed")})`]);
  if (u.per_day != null) z.push([t("admin.started_today"), t("admin.from", { part: u.started_today, whole: u.per_day })]);
  if (u.eta) z.push([t("admin.all_done"), timestampText(u.eta, now)]);
  // Companion audio (server job 70): "n of m variants have companion audio", queue on/off and why it is paused
  const b = u.companion_audio;
  if (b && b.affected > 0) {
    const parts = [t("admin.companion_audio_value", { with: b.with, affected: b.affected })];
    if (b.running) parts.push(t("admin.companion_audio_running"));
    if (b.invalid) parts.push(t("admin.companion_audio_invalid", { count: b.invalid }));
    if (b.error) parts.push(t("admin.companion_audio_error", { count: b.error }));
    if (b.paused) parts.push(codeText("admin.companion_audio_paused_", b.paused));
    z.push([t("admin.companion_audio"), parts.join(", ")]);
  }
  if (Number.isFinite(u.used)) z.push([t("admin.used"), t("admin.used_value", { used: bytesText(u.used), video: bytesText(u.used_video) })]);
  if (Number.isFinite(u.space_estimated)) z.push([t("admin.space_open"), t("admin.about", { value: bytesText(u.space_estimated) })]);
  for (const f of u.free || []) z.push([t("admin.free_on", { source: f.source_id }), bytesText(f.free)]);
  // Converters of the last 15 minutes (server session 33); if one lacks ffmpeg, that comes first
  // If only tesseract is missing (server session 46), it takes the other kinds, just not recognize_subtitles
  for (const w of u.converter || []) {
    const who = t("admin.converter", { name: w.name }) + (w.converter?.version ? ` (${w.converter.version})` : "");
    const last = t("admin.last", { when: timestampText(w.last, now) });
    const kinds = w.kinds || [];
    const missing = w.missing || [];
    if (missing.length && !kinds.length) {
      z.push([who, t("admin.converter_nothing", { missing: missing.join(", "), install: missing.map((x) => INSTALL[x] || x).join("; "), last })]);
    } else if (missing.length) {
      z.push([who, t("admin.converter_partly", { kinds: kinds.join(", "), missing: missing.join(", "), no: missing.includes("tesseract") ? "recognize_subtitles" : missing.join(", "),
        install: missing.map((x) => INSTALL[x] || x).join("; "), last })]);
    } else {
      z.push([who, t("admin.converter_ready", { kinds: kinds.join(", ") || t("admin.nothing"), last })]);
    }
  }
  return z;
}

/** One line per job: status, kind, target, progress or queue position, message. */
export function jobLine(a, { language, now = new Date() } = {}) {
  const parts = [a.kind, a.title_id, a.file_id, trackText(a)].filter(Boolean);
  let snapshot = "";
  if (a.status === "running") {
    snapshot = [Number.isFinite(a.progress) ? `${Math.round(a.progress * 100)} %` : null,
      Number.isFinite(a.remaining_time) ? t("admin.still", { value: durationShort(a.remaining_time) }) : null,
      a.started_at ? t("admin.since", { when: timestampText(a.started_at, now) }) : null].filter(Boolean).join(", ");
  } else if (a.status === "waiting") {
    snapshot = a.space ? t("admin.space", { space: a.space }) : "";
  } else if (a.ended_at) {
    snapshot = timestampText(a.ended_at, now);
  }
  return { id: a.id, status: a.status, what: parts.join(" · "), snapshot, message: fieldText(a, "message", language),
    result: recognizedFile(a) };
}

// MARK: Recognize subtitles (server session 47, job 41 item 2; docs/converter.md, section 11)

/** Tool without which a converter does not get the kind (`missing` in the overview). */
export function toolFor(kind) {
  return kind === "recognize_subtitles" ? "tesseract" : "ffmpeg";
}

const INSTALL = {
  tesseract: "sudo apt update && sudo apt install -y tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng (macOS: brew install tesseract tesseract-lang)",
  ffmpeg: "sudo apt update && sudo apt install -y ffmpeg",
};

/** "Track 5 (pgs, ger)" for `recognize_subtitles`, otherwise null. */
export function trackText(a) {
  if (a?.kind !== "recognize_subtitles") return null;
  const p = a.parameter || {};
  const like = [p.format, p.language].filter(Boolean).join(", ");
  return `${t("admin.track", { track: p.track ?? "?" })}${like ? ` (${like})` : ""}`;
}

/**
 * Name of the recognized file on completion: `message_values.file` with `message_code: subtitles_recognized`
 * (servers since session 47), otherwise from the text ("Subtitles recognized: Film (2001).de.ocr.vtt"; older
 * servers wrote it in German). null while the job is not done.
 */
export function recognizedFile(a) {
  if (a?.kind !== "recognize_subtitles" || a.status !== "done") return null;
  if (a.message_code === "subtitles_recognized" && typeof a.message_values?.file === "string") return a.message_values.file;
  const m = /^Subtitles recognized: (.+)$/.exec(a.message || "")
    || /^Untertitel erkannt: (.+)$/.exec(a.message || "");   // language-check: german-data
  return m ? m[1] : null;
}

/**
 * The track from 10001 up that the result became, from `GET /files/{id}/subtitles` (field `file`); without a
 * matching name the first recognized one (`.ocr.vtt`, `.ocr-2.vtt` ...). null if there is none.
 */
export function recognizedTrack(a, tracks) {
  const ext = (tracks || []).filter((s) => s.track >= 10001 && s.file);
  const name = recognizedFile(a);
  const ends = (s, n) => s.file === n || s.file.endsWith("/" + n);
  return (name && ext.find((s) => ends(s, name))) || ext.find((s) => /\.ocr(-\d+)?\.vtt$/.test(s.file)) || null;
}

/**
 * Next step for a job nobody would take otherwise or that failed, using what the overview reports
 * (`missing: tesseract`); null if there is nothing to do. `u`: response of `GET /jobs/overview`.
 */
export function nextStep(a, u) {
  if (!a || !["waiting", "error"].includes(a.status)) return null;
  const tool = toolFor(a.kind);
  const converter = u?.converter || [];
  const can = converter.filter((w) => (w.kinds || []).includes(a.kind));
  const without = converter.filter((w) => (w.missing || []).includes(tool));
  // converter messages have no code; older converters write German
  const reportsMissing = a.status === "error" && new RegExp(`${tool}\\b`).test(a.message || "")
    && (/(needs|missing|not found)/i.test(a.message || "") || /(braucht|fehlt|nicht gefunden)/i.test(a.message || ""));   // language-check: german-data
  if (!can.length && (without.length || reportsMissing)) {
    const who = without.map((w) => w.name).join(", ");
    return t(a.status === "error" ? "admin.missing_tool_error" : "admin.missing_tool", { tool, who: who ? ` (${t("admin.converter", { name: who })})` : "",
      install: INSTALL[tool] });
  }
  if (a.status === "waiting" && u && !converter.length) {
    return t("admin.no_converter");
  }
  if (a.status === "error" && a.kind === "recognize_subtitles") {
    return /no text recognized/i.test(a.message || "") || /kein Text erkannt/.test(a.message || "")   // language-check: german-data
      ? t("admin.no_text")
      : t("admin.retry_new");
  }
  return null;
}

/** Image tracks of a variant that can be recognized: PGS and VobSub of a file (not inside a disc image). */
export function recognizableTracks(variant) {
  const tk = variant?.tech || {};
  if (["iso", "img"].includes(tk.container)) return [];
  return (tk.subtitles || []).filter((u) => u.format === "pgs" || u.format === "vobsub");
}

/** Permission for creating from the detail page: the button appears only with `manage` (the server requires `maintain`). */
export function mayRecognize(permissions) {
  return Array.isArray(permissions) && permissions.includes("manage");
}

/** `GET /me` (any token): the permissions of the own token; null if the server does not report them. */
export async function ownPermissions(v) {
  const me = await v.get("/me");
  return Array.isArray(me?.permissions) ? me.permissions : null;
}

/**
 * `POST /jobs` with `kind: recognize_subtitles` (permission `maintain`): `new` is false if one is already open for the
 * same track (200). Without `language` the server uses the track's.
 */
export async function recognizeSubtitles(v, fileId, track, { language } = {}) {
  const parameter = { track };
  if (language) parameter.language = language;
  const r = await v.request("POST", "/jobs", { json: { kind: "recognize_subtitles", file_id: fileId, parameter } });
  return { job: r.data, new: r.status === 201 };
}

// MARK: Settings

export const SETTINGS_FIELDS = ["conversion_night_window", "conversion_order", "conversion_concurrent", "conversion_per_day", "backup_daily",
  "subtitle_automatic", "subtitle_per_day", "backup_folder", "backup_keep", "companion_audio_automatic"];
/** Fields only servers since session 59 know: send them only if the GET response contains them. */
const SUBTITLE_FIELDS = ["subtitle_automatic", "subtitle_per_day"];
const BACKUP_FIELDS = ["backup_folder", "backup_keep"];
/** Companion audio queue (server job 70): send only to servers that report the field. */
const COMPANION_AUDIO_FIELDS = ["companion_audio_automatic"];

/** `GET /settings` (permission `manage`). */
export async function getSettings(v) {
  return v.get("/settings");
}

/** `PATCH /settings` (permission `manage`); `change` from `settingsChange`. */
export async function changeSettings(v, change) {
  return (await v.request("PATCH", "/settings", { json: change })).data;
}

const NIGHT_WINDOW = /^([01]\d|2[0-3]):[0-5]\d-([01]\d|2[0-3]):[0-5]\d$/;
const TIME = /^([01]\d|2[0-3]):[0-5]\d$/;

/** Form values (texts as from `<input>`) as API values; empty means `null` (off). */
export function settingsValues(form) {
  const error = {};
  const text = (k) => String(form[k] ?? "").trim();
  const whole = (k, from, to) => {
    const raw = text(k);
    if (!raw) return null;
    const n = Number(raw);
    if (!Number.isInteger(n) || n < from || n > to) { error[k] = t("admin.whole_number", { from, to }); return undefined; }
    return n;
  };
  const w = {};
  const nf = text("conversion_night_window");
  if (nf && !NIGHT_WINDOW.test(nf)) error.conversion_night_window = t("admin.night_window_form");
  else w.conversion_night_window = nf || null;
  const r = text("conversion_order");
  if (!["continue_watching", "created"].includes(r)) error.conversion_order = t("admin.order_form");
  else w.conversion_order = r;
  const g = whole("conversion_concurrent", 1, 16);
  if (g !== undefined) w.conversion_concurrent = g;
  const j = whole("conversion_per_day", 1, 1000);
  if (j !== undefined) w.conversion_per_day = j;
  const s = text("backup_daily");
  if (s && !TIME.test(s)) error.backup_daily = "HH:MM, empty = off";
  else w.backup_daily = s || null;
  // Recognize subtitles automatically at night (server session 59): on/off and limit per night (empty = no limit)
  const ua = text("subtitle_automatic");
  if (ua) {
    if (!["on", "off"].includes(ua)) error.subtitle_automatic = "on, off";
    else w.subtitle_automatic = ua === "on";
  }
  if ("subtitle_per_day" in form) {
    const uj = whole("subtitle_per_day", 1, 1000);
    if (uj !== undefined) w.subtitle_per_day = uj;
  }
  // Backup folder and number of snapshots (server session 59): empty = back to the value from configuration.json
  if ("backup_folder" in form) {
    const o = text("backup_folder");
    if (o && (!o.startsWith("/") || o.split("/").some((t) => t === "." || t === ".."))) error.backup_folder = t("admin.folder_absolute");
    else w.backup_folder = o || null;
  }
  if ("backup_keep" in form) {
    const b = whole("backup_keep", 3, 90);
    if (b !== undefined) w.backup_keep = b;
  }
  const ba = text("companion_audio_automatic");
  if (ba) {
    if (!["on", "off"].includes(ba)) error.companion_audio_automatic = "on, off";
    else w.companion_audio_automatic = ba === "on";
  }
  return { values: w, error };
}

/**
 * Own TMDB key (server session 65): `{ change }` for `PATCH /settings` or `{ error }`. Same rule as the
 * server: 16 to 1024 visible ASCII characters without spaces (v3 key or v4 read access token).
 */
export function tmdbChange(text) {
  const s = String(text ?? "").trim();
  if (!s) return { error: t("tmdb.empty") };
  if (s.length < 16 || s.length > 1024 || !/^[!-~]+$/.test(s)) return { error: t("tmdb.format") };
  return { change: { tmdb_key: s } };
}

/** State of the TMDB key from `GET /settings`; `null` for servers without the field (hide the section). */
export function tmdbState(e) {
  if (!e || typeof e.tmdb_key_set !== "boolean") return null;
  if (!e.tmdb_key_set) return t("tmdb.off");
  const h = e.origin?.tmdb_key;
  return t(h === "configuration" ? "tmdb.on_configuration" : "tmdb.on");
}

/**
 * Only the changed fields for `PATCH /settings` (missing ones stay as they are on the server).
 * `soFar` is the GET response; a field missing there counts as `null`. Only current field names.
 */
export function settingsChange(soFar, values) {
  const a = {};
  for (const k of SETTINGS_FIELDS) {
    if (!(k in values)) continue;
    if (SUBTITLE_FIELDS.includes(k) && !(soFar && "subtitle_automatic" in soFar)) continue;
    if (BACKUP_FIELDS.includes(k) && !(soFar && "backup_folder" in soFar)) continue;
    if (COMPANION_AUDIO_FIELDS.includes(k) && !(soFar && "companion_audio_automatic" in soFar)) continue;
    const old = soFar?.[k] ?? (k === "conversion_per_day" ? soFar?.conversions_per_day ?? null : null);
    if (values[k] !== old) a[k] = values[k];
  }
  return a;
}

/** Form values from the GET response (empty texts for missing fields). */
export function settingsForm(e) {
  const f = {};
  for (const k of SETTINGS_FIELDS) {
    const w = e?.[k] ?? (k === "conversion_per_day" ? e?.conversions_per_day : undefined);
    f[k] = w == null ? "" : typeof w === "boolean" ? (w ? "on" : "off") : String(w);
  }
  if (!f.subtitle_automatic) f.subtitle_automatic = "on";
  if (!f.companion_audio_automatic) f.companion_audio_automatic = "off";
  if (!f.conversion_order) f.conversion_order = "continue_watching";
  return f;
}

// MARK: Sources

/** `GET /sources` (permission `read`). */
export async function getSources(v) {
  return (await v.get("/sources"))?.items || [];
}

/** `GET /sources/{id}` (permission `read`), with `orphaned_sidecars`. */
export async function getSource(v, id) {
  return v.get(`/sources/${encodeURIComponent(id)}`);
}

/** `POST /sources/{id}/cleanup` (permission `maintain`); `probe` only shows what would happen, `kept` also gives up
 * the files of empty or not mounted folders (`Source.kept_folders`). */
export async function cleanUp(v, id, { probe = false, kept = false } = {}) {
  const query = { ...(probe ? { probe: "1" } : {}), ...(kept ? { kept: "1" } : {}) };
  return (await v.request("POST", `/sources/${encodeURIComponent(id)}/cleanup`, { query: probe || kept ? query : undefined })).data;
}

/** `POST /sources/{id}/scan` (permission `maintain`): creates a scan (`202`, job `kind: scan`); `path` only
 * this folder, `checksums` afterwards SHA-256 for files without ingest. `409 scan_running` throws `ProtocolError` with
 * the `job_id` of the running ingest. */
export async function scanSource(v, id, { path, checksums } = {}) {
  const json = path || checksums ? { ...(path ? { path } : {}), ...(checksums ? { checksums: true } : {}) } : undefined;
  return (await v.request("POST", `/sources/${encodeURIComponent(id)}/scan`, { json })).data;
}

/** `GET /jobs/{id}` (permission `read`), e.g. to follow a scan until `done`. */
export async function getJob(v, id) {
  return v.get(`/jobs/${encodeURIComponent(id)}`);
}

/** Whether a job is still open (`waiting`, `running`). */
export function isOpen(a) { return a?.status === "waiting" || a?.status === "running"; }

/** `GET /sources/{id}/content` (permission `manage`): one page of files, filters `path`, `media_kind`, `sidecar`. */
export async function getSourceContent(v, id, { path, media_kind, sidecar, after, limit = 100 } = {}) {
  const query = {};
  if (path) query.path = path;
  if (media_kind) query.media_kind = media_kind;
  if (sidecar) query.sidecar = sidecar;
  if (after) query.after = after;
  query.limit = String(limit);
  const d = await v.get(`/sources/${encodeURIComponent(id)}/content`, query);
  return { items: d?.items || [], next: d?.next || null };
}


/** One line per file from `getSourceContent`: path, kind and size, variants, sidecar, reason. `warning` if
 * something might need doing (orphaned, video without title, being copied). */
export function contentLine(e) {
  const matched = e.file_ids?.length ? e.file_ids.join(", ") : null;
  const media = e.media_kind === "video" || e.media_kind === "disc_image";
  const parts = [e.media_kind, bytesText(e.size), matched || (media ? t("admin.no_title") : null),
    e.sidecar ? codeText("admin.sidecar_", e.sidecar) : null, e.available_reason ? codeText("admin.reason_", e.available_reason) : null,
    e.sha256 ? `SHA-256 ${e.sha256.slice(0, 12)}…` : null];
  return { path: e.path, text: parts.filter(Boolean).join(" · "),
    warning: e.sidecar === "orphaned" || !!e.available_reason || (media && !matched) };
}

/** One line per orphaned sidecar: path, size, since when, titles, what is attached to them. */
export function orphanedLine(s, { now = new Date() } = {}) {
  const title = (s.title || []).map((x) => [x.title, x.year, x.in_catalog ? x.id : t("admin.not_in_catalog"),
    x.attached?.length ? t("admin.hangs_on", { title: x.attached.join(t("admin.and")) }) : null].filter(Boolean).join(" · "));
  return { path: s.path, size: Number.isFinite(s.size) ? bytesText(s.size) : "", since: s.missing_since ? timestampText(s.missing_since, now) : "", title };
}

/** One line per link of the source (`Source.links`): path, target (only with `maintain`), kind, followed or why not. */
export function linkLine(l) {
  const snapshot = l.tracked ? t("admin.link_tracked") : [t("admin.link_not_followed"), l.reason ? codeText("admin.link_reason_", l.reason) : null].filter(Boolean).join(": ");
  return { path: l.target ? `${l.path} → ${l.target}` : l.path, text: [codeText("admin.link_", l.kind), snapshot].join(" · "), warning: !l.tracked };
}

/** `GET /sources/{id}/findings` (permission `manage`, read-only): orphaned sidecars with reason, candidate and suggestion. */
export async function getSourceFindings(v, id) {
  return v.get(`/sources/${encodeURIComponent(id)}/findings`);
}


/** One line per finding: path, reason and size, titles, candidate (where, what matches), suggestion as text.
 * `warning` if there is a candidate (then it is worth a look before cleaning up). */
export function findingLine(b, { language, now = new Date() } = {}) {
  const title = (b.title || []).map((x) => [x.title, x.year, x.in_catalog ? x.id : t("admin.not_in_catalog"),
    x.attached?.length ? t("admin.hangs_on", { title: x.attached.join(t("admin.and")) }) : null].filter(Boolean).join(" · "));
  const k = b.candidate;
  const candidate = k ? t("admin.candidate", { place: `${k.source_id}:${k.path}`, size: bytesText(k.size), matches: codeText("admin.matches_", k.matches) })
    + (b.candidates > 1 ? t("admin.further", { count: b.candidates - 1 }) : "") : t("admin.no_candidate");
  return {
    path: b.path,
    header: [codeText("admin.finding_", b.reason), Number.isFinite(b.size) ? bytesText(b.size) : null,
      b.missing_since ? t("sources.missing_since", { since: timestampText(b.missing_since, now) }) : null].filter(Boolean).join(" · "),
    title, candidate, suggestion: b.suggestion,
    suggestionText: messageText(b.suggestion_code, b.suggestion_values, b.suggestion_text, language),
    warning: !!k,
  };
}

/** Header line of the findings: counts and suggestions. */
export function findingsHeader(r) {
  if (!r) return "";
  const v = Object.entries(r.suggestions || {}).sort(([a], [b]) => a.localeCompare(b)).map(([n, z]) => `${z} ${n}`).join(", ");
  return t("admin.findings_header", { count: r.findings?.length ?? 0, disc_image: r.disc_image_missing, sidecar: r.sidecar_orphaned, catalog: r.titles_in_catalog,
    candidate: r.with_candidate }) + (v ? t("admin.suggestions", { list: v }) : "");
}

/** Result of `cleanUp` as lines: message, then the reason for each remaining sidecar, then errors. */
export function cleanUpLines(r, { language } = {}) {
  if (!r) return [];
  return [fieldText(r, "message", language),
    ...(r.remains || []).map((b) => `${b.path}: ${fieldText(b, "reason", language)}`),
    ...(r.error || []).map((f) => t("admin.not_moved", { error: f }))];
}

// MARK: Server

/** `GET /server` and `GET /health` (both without permission) together. */
export async function serverState(v) {
  const [info, health] = await Promise.all([
    v.request("GET", "/server", { withoutToken: true }).then((r) => r.data),
    v.request("GET", "/health", { withoutToken: true }).then((r) => r.data),
  ]);
  return { info, health };
}

// MARK: Update (server session 32)

/** `GET /update` (permission `manage`): state of the self-update. */
export async function getUpdate(v) {
  return (await v.request("GET", "/update")).data;
}

/** `POST /update/check` (`manage`): read the release list now; the response is the new state. */
export async function checkUpdate(v) {
  return (await v.request("POST", "/update/check")).data;
}

/** `POST /update/install` (`manage`) with the expected version; `202` with `state: running`,
 * `409 no_update`, `409 update_running` or `409 stream_running` as `ProtocolError`.
 * If a stream is running, the server waits up to ten minutes (`step: wait`); `despiteStream` installs at once,
 * and the restart is announced to the viewers (server session 42). */
export async function installUpdate(v, version, { despiteStream = false } = {}) {
  const json = version ? { version } : {};
  if (despiteStream) json.despite_stream = true;
  return (await v.request("POST", "/update/install", { json })).data;
}

/** State of an update for humans ("up to date", "new version available", ...). */
export const updateStateText = (z) => codeText("update.state_", z);

/** Rows [label, value] for the Update section. */
export function updateLines(a, { now = new Date(), language } = {}) {
  if (!a) return [];
  const z = [[t("update.running_variant"), a.version]];
  if (!a.channel) { z.push([t("update.channel"), t("update.channel_from")]); return z; }
  z.push([t("update.channel"), a.channel]);
  z.push([t("update.last_looked_up"), a.last_checked ? timestampText(a.last_checked, now) : t("update.still_not")]);
  if (a.available) z.push([t("update.available"), [a.available.version, a.available.date, a.available.hint].filter(Boolean).join(" · ")]);
  let snapshot = updateStateText(a.state);
  if (a.state === "running") snapshot += `: ${codeText("update.step_", a.step) || "…"}${Number.isFinite(a.percent) ? ` ${a.percent} %` : ""}`;
  if (a.state === "running" && a.step === "wait" && a.waiting_until) snapshot += ` (${t("update.at_most_to", { time: time(a.waiting_until) })})`;
  if (a.state === "running" && a.restart_at && (a.step === "announcement" || a.step === "install")) snapshot += ` (${t("update.from", { time: time(a.restart_at) })})`;
  if (a.state === "done" && a.restart_needed) snapshot += `, ${t("update.restart_needed")}`;
  z.push([t("admin.snapshot"), snapshot]);
  // detail_code (server session 53): text in the browser's language, with the next step (e.g. the channel certificate)
  const detail = fieldText(a, "detail", language);
  if (a.reason) z.push([t("update.reason"), codeText("update.reason_", a.reason) + (detail ? ` (${detail})` : "")]);
  if (a.channel_trust) z.push([t("update.trust"), channelTrustText(a.channel_trust, { now })]);
  z.push([t("update.mode"), codeText("update.mode_", a.mode)]);
  if (a.hint) z.push([t("update.hint"), a.hint]);
  return z;
}

// MARK: Trust in the channel (server session 53)

/** `GET /update/channel/certificate` (`manage`): the certificate the channel presents now. `409 channel_without_tls`,
 * `409 no_update`, `502 channel_unreachable` as `ProtocolError`. */
export async function getChannelCertificate(v) {
  return (await v.request("GET", "/update/channel/certificate")).data;
}

/** `PUT /update/channel/trust` with exactly the fingerprint shown; the server reads the certificate again
 * and saves only if it is the same (`409 channel_fingerprint_mismatch`). Response: the new update state. */
export async function setChannelTrust(v, fingerprint) {
  return (await v.request("PUT", "/update/channel/trust", { json: { fingerprint } })).data;
}

/** `DELETE /update/channel/trust`: forget the fingerprint confirmed in the web client. */
export async function removeChannelTrust(v) {
  return (await v.request("DELETE", "/update/channel/trust")).data;
}

/** Fingerprint in groups of four, to compare with the one the operator gives (Base64, 44 characters). */
export function fingerprintGroups(f) {
  return String(f || "").match(/.{1,4}/g)?.join(" ") || "";
}

/** How the server trusts the channel. */
export function channelTrustText(k, { now = new Date() } = {}) {
  if (!k) return "";
  // default (server session 59): pinned in the server for its default channel
  const origin = t(k.source === "configuration" ? "channel.in_configuration" : k.source === "default" ? "channel.default" : "channel.in_web_confirmed");
  if (k.kind === "fingerprint") {
    return `${t("channel.fingerprint", { fingerprint: fingerprintGroups(k.fingerprint) })}, ${origin}${k.set_at ? ` ${timestampText(k.set_at, now)}` : ""}`;
  }
  if (k.kind === "ca_file") return `${t("channel.ca_file", { file: k.ca_file })}, ${origin}`;
  return t("channel.system_certificates");
}

/** What the channel certificate section offers: view (https only), remove (only if set in the web client);
 * if the trust is set in the configuration, only the configuration changes it. */
export function channelTrustOffer(a) {
  const https = !!a?.channel && /^https:/i.test(a.channel);
  // without trust of its own the server reports `kind: system` (source configuration): confirming works then
  const configuration = a?.channel_trust?.source === "configuration" && a.channel_trust.kind !== "system";
  return { view: https, confirm: https && !configuration, remove: https && a?.channel_trust?.source === "web" };
}

/** Rows [label, value] for the channel certificate. */
export function channelCertificateLines(z, { now = new Date() } = {}) {
  if (!z) return [];
  const r = [[t("channel.computer"), `${z.computer}:${z.port}`], [t("channel.fingerprint_header"), fingerprintGroups(z.fingerprint)]];
  if (z.subject) r.push([t("channel.issued_for"), z.subject]);
  if (z.issuer) r.push([t("channel.issued_from"), z.self_signed ? `${z.issuer} (${t("channel.self_signed")})` : z.issuer]);
  if (z.valid_until) {   // with the year: certificates are often valid for years
    const d = new Date(z.valid_until);
    r.push([t("channel.valid_until"), Number.isNaN(d.getTime()) ? z.valid_until
      : d.toLocaleDateString(locale(), { day: "2-digit", month: "2-digit", year: "numeric" }) + (d < now ? `, ${t("channel.expired")}` : "")]);
  }
  r.push([t("admin.snapshot"), t(z.system_trusted ? "channel.status_system" : z.trusted ? "channel.status_trusted" : "channel.status_not")]);
  r.push([t("channel.sha256"), z.certificate_sha256]);
  return r;
}

function time(iso) {
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? iso : d.toLocaleTimeString(locale(), { hour: "2-digit", minute: "2-digit" });
}

/** The last run waited in vain for the streams to end: offer "install anyway". */
export function despiteStreamOffer(a) {
  return !!a && a.state === "failed" && a.reason === "stream_running" && !!a.available;
}

/** Version that can be installed now (button), otherwise `null`. */
export function installable(a) {
  if (!a?.channel || !a.available || a.state === "running") return null;
  return a.state === "available" || a.state === "failed" ? a.available.version : null;
}

/**
 * `backup_checked` (server session 44) as text: result, snapshot, when checked, finding. If the field is missing
 * (older servers, no backup yet), `null`.
 */
export function backupCheckedText(g, { now = new Date() } = {}) {
  if (!g?.result) return null;
  const what = g.result === "ok" ? t("admin.restorable") : g.result === "error" ? t("admin.not_restorable") : g.result;
  const when = [g.snapshot ? t("admin.status_from", { when: timestampText(g.snapshot, now) }) : null, g.at ? t("admin.checked", { when: timestampText(g.at, now) }) : null].filter(Boolean).join(", ");
  return `${what}${when ? ` (${when})` : ""}${g.finding ? `: ${g.finding}` : ""}`;
}

/** Rows [label, value] for the server page. */
export function serverLines({ info: a, health: g } = {}) {
  const z = [];
  if (a) {
    z.push([t("info.name"), a.name]);
    z.push([t("info.software"), [a.software?.name, a.software?.version].filter(Boolean).join(" ")]);
    z.push([t("info.protocol"), a.protocol_version + (a.protocol_versions?.length > 1 ? ` (${t("admin.also", { list: a.protocol_versions.filter((x) => x !== a.protocol_version).join(", ") })})` : "")]);
    if (a.extensions?.length) z.push([t("info.extensions"), a.extensions.join(", ")]);
    if (a.update_available) z.push([t("server.update_header"), t("admin.available", { version: a.update_available })]);
  }
  if (g) {
    z.push([t("admin.health"), `${g.status}, ${t(g.catalog_ready ? "admin.catalog_ready" : "admin.catalog_reads")}`]);
    // Self-protection (server session 31): why limited
    if (g.reasons?.length) z.push([t("admin.limited"), g.reasons.map((x) => codeText("admin.health_", x)).join("; ")]);
    z.push([t("admin.running_since"), durationShort(g.runtime_seconds)]);
  }
  // Restore dry run (server session 44); /health and /server report the same
  const sg = backupCheckedText(g?.backup_checked ?? a?.backup_checked);
  if (sg) z.push([t("admin.backup_checked"), sg]);
  const l = a?.load;
  if (l) {
    if (l.loadavg) z.push([t("admin.load"), l.loadavg.map((x) => decimal(x, 2)).join(" / ") + (l.cores ? ` ${t("admin.on_cores", { cores: l.cores })}` : "")]);
    if (Number.isFinite(l.iowait_percent)) z.push([t("admin.iowait"), `${decimal(l.iowait_percent)} %`]);
    if (Number.isFinite(l.catalog_ms)) z.push([t("admin.catalog_query"), `${l.catalog_ms} ms`]);
    if (l.stream_running != null) z.push([t("admin.stream"), t(l.stream_running ? "admin.stream_running" : "admin.stream_none")]);
  }
  return z;
}

/** Busy if the 1-minute load is above the number of cores. */
export function busy(load) {
  return !!(load?.loadavg && load.cores && load.loadavg[0] > load.cores);
}

// MARK: Texts

export function bytesText(b) {
  if (!Number.isFinite(b)) return "–";
  if (b >= 1e12) return `${decimal(b / 1e12, 2)} TB`;
  if (b >= 1e9) return `${decimal(b / 1e9)} GB`;
  if (b >= 1e6) return `${decimal(b / 1e6)} MB`;
  return `${Math.round(b / 1e3)} kB`;
}

/** Duration in seconds, short: `45 s`, `12 min`, `3 h 05 min`, `2 d 4 h`. */
export function durationShort(s) {
  if (!Number.isFinite(s)) return "–";
  const t = Math.max(0, Math.round(s));
  if (t < 60) return `${t} s`;
  if (t < 3600) return `${Math.round(t / 60)} min`;
  if (t < 86400) return `${Math.floor(t / 3600)} h ${String(Math.floor((t % 3600) / 60)).padStart(2, "0")} min`;
  return `${Math.floor(t / 86400)} d ${Math.floor((t % 86400) / 3600)} h`;
}

/**
 * Line under "Daily backup": last and next backup, night window and, after a reinstall (`backup_restored`,
 * server session 38), from which snapshot the server was restored. Older servers do not know the field; then
 * that part is missing.
 */
export function backupLine(e, { now = new Date() } = {}) {
  const w = e?.backup_restored;
  const parts = [
    w?.snapshot ? t("admin.restored", { snapshot: timestampText(w.snapshot, now) }) + (w.at ? `, ${t("admin.installed", { when: timestampText(w.at, now) })}` : "") : null,
    e?.backup_checked?.result === "error" ? t("admin.newest_not", { finding: e.backup_checked.finding ?? t("admin.see_server") }) : null,
    e?.last_backup ? t("admin.last_backup", { when: e.last_backup }) : null,
    e?.next_backup ? t("admin.next", { when: timestampText(e.next_backup, now) }) : null,
    e?.night_window_open != null && e?.conversion_night_window ? t(e.night_window_open ? "admin.night_window_open" : "admin.night_window_closed") : null,
  ];
  return parts.filter(Boolean).join(" · ");
}

// MARK: Progress in one line (server session 45)

/**
 * Scan, technical data, backup and its check in one line, each with state and next step (job 39 item 2).
 * From `settings` (`GET /settings`, permission `manage`: `ingest`, `backup_*`, `next_backup`) and `health`
 * (`catalog_ready`, `backup_checked`, also without a token). If something is missing (older server, no permission),
 * only that part is missing. Returns:
 * - `parts`: `[{ kind, name, snapshot, next, target, warning }]` with `target` as a page (`#/sources`, `#/settings`)
 * - `text`: everything in one line, for reading aloud
 * - `state`: only the changes (running/step/result of the check/last backup), without running counts, so that
 *   `Announcer.status` does not read out "technical data 12 of 40" every second
 * - `running`: a scan is running (then check again, about every 3 s)
 */
export function progressLine({ settings: e, health: g } = {}, { now = new Date() } = {}) {
  const parts = [];
  const ingest = e?.ingest;
  const since = (iso) => durationShort((now.getTime() - new Date(iso).getTime()) / 1000);
  if (ingest?.running_since) {
    parts.push({ kind: "ingest", name: t("activity.ingest"), snapshot: `${t("activity.running_since", { duration: since(ingest.running_since) })}, ${codeText("activity.step_", ingest.step) || t("activity.reads")}`,
      next: codeText("activity.afterwards_", ingest.step) || t("activity.afterwards_done"), target: "#/sources" });
    if (ingest.step === "tech" && Number.isFinite(ingest.tech_total)) {
      parts.push({ kind: "tech", name: t("activity.tech"), snapshot: t("activity.from_files", { done: ingest.tech_done ?? 0, total: ingest.tech_total })
        + (ingest.throttle ? ` (${codeText("activity.throttle_", ingest.throttle)})` : ""),
        next: t("activity.still_files", { count: Math.max(0, ingest.tech_total - (ingest.tech_done ?? 0)) }), target: "#/sources" });
    } else {
      parts.push({ kind: "tech", name: t("activity.tech"), snapshot: t(ingest.step === "files" ? "activity.waiting_list" : "activity.read"),
        next: ingest.step === "files" ? t("activity.reads_soon") : "–", target: "#/sources" });
    }
  } else if (ingest?.last) {
    parts.push({ kind: "ingest", name: t("activity.ingest"), snapshot: t("activity.done", { when: timestampText(ingest.last, now) }), next: t("activity.again"), target: "#/sources" });
    parts.push({ kind: "tech", name: t("activity.tech"), snapshot: ingest.last_tech ? t("activity.files_read", { count: ingest.last_tech }) : t("activity.nothing_new"),
      next: t("activity.on_new"), target: "#/sources" });
  } else if (g && g.catalog_ready === false) {
    parts.push({ kind: "ingest", name: t("activity.ingest"), snapshot: t("activity.reads_catalog"), next: t("activity.afterwards_files"), target: "#/sources" });
  } else if (ingest) {
    parts.push({ kind: "ingest", name: t("activity.ingest"), snapshot: t("activity.still_none"), next: t("activity.again"), target: "#/sources" });
  }
  if (e) {
    const on = !!e.backup_daily;
    const latest = e.last_backup ? String(e.last_backup).split(" ")[0] : null;
    parts.push({ kind: "backup", name: t("activity.backup"), target: "#/settings",
      snapshot: !on ? t("activity.off") : latest ? t("admin.last", { when: timestampText(latest, now) }) : t("activity.still_no_since_start"),
      next: !on ? t("activity.turn_on") : e.next_backup ? t("activity.next", { when: timestampText(e.next_backup, now) }) : t("activity.daily_at", { time: e.backup_daily }) });
  }
  const gp = g?.backup_checked ?? e?.backup_checked;
  if (gp?.result) {
    const ok = gp.result === "ok";
    parts.push({ kind: "check", name: t("activity.check"), target: "#/server", warning: !ok,
      snapshot: `${t(ok ? "admin.restorable" : "admin.not_restorable")}${gp.at ? `, ${t("admin.checked", { when: timestampText(gp.at, now) })}` : ""}${!ok && gp.finding ? `: ${gp.finding}` : ""}`,
      next: t(ok ? "activity.after_next" : "activity.after_next_again") });
  } else if (e) {
    parts.push({ kind: "check", name: t("activity.check"), target: "#/server",
      snapshot: t("activity.still_no"), next: t(e.backup_daily ? "activity.after_first" : "activity.first_with") });
  }
  const text = parts.map((x) => `${x.name}: ${x.snapshot}${x.next && x.next !== "–" ? `; ${x.next}` : ""}`).join(" · ");
  const state = [ingest?.running_since ? `running/${ingest.step || ""}/${ingest.throttle || ""}` : "idle", e?.last_backup || "", gp?.result || "", gp?.at || ""].join("|");
  return { parts, text, state, running: !!ingest?.running_since };
}

/** Point in time in local time with the distance to `now`: `10.11. 22:00 (in 3 h 05 min)` or `(12 min ago)`. */
export function timestampText(iso, now = new Date()) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return String(iso ?? "");
  const two = (n) => String(n).padStart(2, "0");
  const when = `${two(d.getDate())}.${two(d.getMonth() + 1)}. ${two(d.getHours())}:${two(d.getMinutes())}`;
  const ds = (d.getTime() - now.getTime()) / 1000;
  if (Math.abs(ds) < 30) return `${when} (${t("time.now")})`;
  return `${when} (${t(ds > 0 ? "time.in" : "time.before", { duration: durationShort(Math.abs(ds)) })})`;
}
