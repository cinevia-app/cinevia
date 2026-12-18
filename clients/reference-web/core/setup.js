// Setup of a fresh server in the browser (server session 31, job 25 item 2): for customers without
// a command line. No DOM; runs in the browser and under Node (tests).
//
// Flow: `GET /server` reports `setup: open` -> `POST /setup` (without a token, only from the local
// network) creates the first access with `manage` -> `GET /setup/drives` shows disks with folders
// that contain videos -> `POST /sources` per selected folder -> pair devices, whose codes
// `GET /pairing` shows. The converter settings have defaults; the page only shows them.

import { bytesText } from "./admin.js";
import { t as tx } from "./language.js";

/** The server is waiting for its setup (`setup` in `/server` or `/health`). */
export function setupOpen(info) {
  return info?.setup === "open";
}

/**
 * `POST /setup` without a token: the first access. Returns the result (`token`, `token_id`, `permissions`,
 * `key_fingerprint`). Errors: `403 only_local_network`, `409 already_set_up`.
 */
export async function setUp(v, name) {
  const n = String(name ?? "").trim();
  if (!n) throw new Error(tx("setupstep.name_missing"));
  return (await v.request("POST", "/setup", { json: { name: n.slice(0, 64) }, withoutToken: true })).data;
}

/** `GET /setup/drives` (permission `manage`). */
export async function getDrives(v) {
  return (await v.get("/setup/drives"))?.items || [];
}

/** One line per drive: path, size, free space, file system. */
export function driveLine(l) {
  const parts = [l.path];
  if (Number.isFinite(l.size)) parts.push(`${bytesText(l.size)}${Number.isFinite(l.free) ? `, ${tx("setupstep.free", { size: bytesText(l.free) })}` : ""}`);
  if (l.filesystem && l.filesystem !== "folder") parts.push(l.filesystem);
  return parts.join(" · ");
}

/**
 * Suggestions of all drives as a list to tick: `path`, `videos`, `drive`, `is_source`, `selected`.
 * Preselected is the first suggestion per drive (the server puts the folder with all videos of the
 * drive first), unless it already is a source or lies in run.
 */
export function suggestionList(lw) {
  const list = [];
  for (const l of lw || []) {
    (l.suggestions || []).forEach((v, i) => {
      list.push({ path: v.path, videos: v.videos, drive: l.path, is_source: !!v.is_source,
        selected: i === 0 && !v.is_source && !l.is_source });
    });
  }
  return list;
}

function liesIn(path, folder) {
  return path === folder || folder === "/" || path.startsWith(folder.endsWith("/") ? folder : folder + "/");
}

/**
 * Selected paths without overlap: a folder inside another selected one is dropped (the server would
 * reject it with `409 source_overlap`). The order stays.
 */
export function cleanSelection(paths) {
  const unique = [...new Set(paths)];
  return unique.filter((p) => !unique.some((q) => q !== p && liesIn(p, q)));
}

/** Is this suggestion covered by another selected one (to gray it out)? */
export function covered(path, selected) {
  return selected.some((q) => q !== path && liesIn(path, q));
}

/**
 * `POST /sources` per path (permission `manage`), one after the other. Returns `{ created: [Source], error:
 * [{ path, error }] }`; one error does not stop the others.
 */
export async function createSources(v, paths) {
  const created = [], error = [];
  for (const path of cleanSelection(paths)) {
    try {
      created.push((await v.request("POST", "/sources", { json: { path } })).data);
    } catch (e) {
      error.push({ path, error: e });
    }
  }
  return { created, error };
}

/** `GET /pairing` (permission `manage`): pending pairings with their code, newest first. */
export async function pendingPairings(v) {
  return (await v.get("/pairing"))?.items || [];
}

const KINDS = ["tv", "phone", "tablet", "computer", "web", "script"];

/** Line per pending pairing: device, kind, code in groups of three, valid until. */
export function pairingLine(k, { now = new Date() } = {}) {
  const code = String(k.code || "");
  const grouped = code.length === 6 ? `${code.slice(0, 3)} ${code.slice(3)}` : code;
  const rest = Math.max(0, Math.round((new Date(k.valid_until) - now) / 60000));
  const kind = KINDS.includes(k.device_kind) ? tx(`setupstep.kind_${k.device_kind}`) : (k.device_kind || "");
  const name = k.device_name || tx("setupstep.device");
  // "Browser (Chrome)" is already recognizable as a browser: no second "(Browser)"
  const withKind = kind && !name.toLowerCase().includes(kind.toLowerCase());
  return { device: [name, withKind && `(${kind})`].filter(Boolean).join(" "), code: grouped,
    valid: Number.isFinite(rest) ? tx("setupstep.still_min", { min: rest }) : "" };
}

/**
 * The converter settings that matter at the start, as lines [label, value]. The defaults suit a Pi;
 * they can be changed later under Settings.
 */
export function converterLines(e) {
  if (!e) return [];
  // missing fields mean "off" (openapi Settings)
  const z = [[tx("setupstep.only_at_night"), e.conversion_night_window || tx("setupstep.anytime")]];
  if (e.conversion_concurrent != null) z.push([tx("setupstep.concurrent"), String(e.conversion_concurrent)]);
  z.push([tx("setupstep.per_day"), e.conversion_per_day == null ? tx("setupstep.unlimited") : String(e.conversion_per_day)]);
  z.push([tx("setupstep.backup"), e.backup_daily ? tx("setupstep.backup_at", { time: e.backup_daily }) : tx("setupstep.no")]);
  if (e.backup_daily && e.backup_folder) {
    z.push([tx("setupstep.backup_folder"), tx("setupstep.backup_statuses", { path: e.backup_folder, count: e.backup_keep ?? 7 })]);
  }
  return z;
}

// MARK: Daily backup (server session 59)

/** Locations where the server accepts backups via the API (otherwise `backup_folder_location`). */
const BACKUP_LOCATIONS = ["/srv/", "/mnt/", "/media/", "/run/media/", "/Volumes/"];
export const BACKUP_NAME = ".cinevia-backup";

/**
 * Folders for the daily backup to choose from: the current one first, then `<path>/.cinevia-backup` per drive,
 * the one with the most free space first (the Pi's card is the most likely to fail, so a disk). Empty if the server
 * does not know `backup_folder` (older servers: folder only in the configuration file). Items `{ path, text, now }`.
 */
export function backupSuggestions(lw, e) {
  if (!e || !("backup_folder" in e)) return [];
  const list = [];
  if (e.backup_folder) list.push({ path: e.backup_folder, text: tx("setupstep.backup_now", { path: e.backup_folder }), now: true });
  const disks = [...(lw || [])]
    .filter((l) => BACKUP_LOCATIONS.some((o) => l.path.startsWith(o)))
    .sort((a, b) => (b.free ?? -1) - (a.free ?? -1));
  for (const l of disks) {
    const path = `${l.path.replace(/\/+$/, "")}/${BACKUP_NAME}`;
    if (list.some((x) => x.path === path)) continue;
    const free = Number.isFinite(l.free) ? `, ${tx("setupstep.free", { size: bytesText(l.free) })}` : "";
    list.push({ path, text: `${path}${free}`, now: false });
  }
  return list;
}

/** `PATCH /settings` for "Turn on backup": folder (only if different) and time of day. */
export function backupChange(e, folder, time) {
  const a = {};
  if (folder && folder !== e?.backup_folder) a.backup_folder = folder;
  const z = String(time || "").trim();
  if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(z)) return { error: "HH:MM" };
  if (z !== e?.backup_daily) a.backup_daily = z;
  return { change: a };
}

// MARK: Ingest and pairing during setup (server session 53, job 47 item 2)

/**
 * State of the first ingest after "Add", from `GET /settings` (`ingest`) and the number of titles (`total` of
 * `GET /titles`). `before` is `ingest.last` before adding: the ingest is only done when none is running and `last`
 * has changed since (otherwise a request before the start would already count as "done").
 * Returns `{ text, done, state }`; `state` changes only with the step and the end (to announce the change).
 * An older server without `ingest` counts as done after the first request with titles.
 */
export function ingestState(settings, { before = null, title = null } = {}) {
  const run = settings?.ingest;
  const count = Number.isFinite(title) ? tx("setupstep.count_title", { count: title }) : null;
  if (run?.running_since) {
    const step = ["files", "tech", "completion"].includes(run.step) ? tx(`setupstep.step_${run.step}`) : tx("setupstep.step_else");
    const tech = run.step === "tech" && Number.isFinite(run.tech_total) ? tx("setupstep.tech_from", { done: run.tech_done ?? 0, total: run.tech_total }) : "";
    return { text: tx("setupstep.ingest_running", { step, tech, soFar: title > 0 ? tx("setupstep.so_far", { count }) : "" }),
      done: false, state: `running/${run.step || ""}` };
  }
  const fresh = run ? (run.last && run.last !== before) : Number.isFinite(title) && title > 0;
  if (!fresh) return { text: tx("setupstep.ingest_soon"), done: false, state: "waiting" };
  if (title === 0) {
    return { text: tx("setupstep.ingest_empty"),
      done: true, state: "done/empty" };
  }
  return { text: tx("setupstep.ingest_done", { count: count ?? tx("setupstep.the_movies") }),
    done: true, state: "done" };
}

/**
 * Pairings that have disappeared from `GET /pairing` since the last request: `before` the previous list, `list` the new
 * run. Their state then comes from `GET /pairing/{id}` (`paired`, `expired`, `discarded`).
 */
export function vanishedPairings(before, list) {
  const now = new Set((list || []).map((k) => k.id));
  return (before || []).filter((k) => !now.has(k.id));
}

/** Sentence on the end of a pairing during setup (announced and shown in the list). */
export function pairingEnd(k, status) {
  const g = pairingLine(k).device;
  if (status === "paired") return tx("setupstep.paired", { device: g });
  if (status === "expired") return tx("setupstep.expired", { device: g });
  if (status === "discarded") return tx("setupstep.discarded", { device: g });
  return null;
}

// MARK: Pairing other devices and one-time link (server session 86)

/**
 * Addresses of the page "Pair a device": `#/pairing` (button of the app), also `#pairing`, `#/pair` and `#pair`.
 * Older servers and docs print the German `#/kopplung`; it still opens the page.   // language-check: german-data
 */
export function isPairingAddress(hash) {
  return ["#/pairing", "#pairing", "#/pair", "#pair",
    "#/kopplung", "#kopplung", "#/koppeln", "#koppeln"].includes(hash || "");   // language-check: german-data
}

/** Token from `#/login/<token>` (link of `cinevia-server web-link`; older servers print `#/anmelden/<token>`), else null. */
export function oneTimeLinkToken(hash) {
  const m = (hash || "").match(/^#\/(?:login|anmelden)\/(mh1_[A-Za-z0-9_-]{16,})$/);   // language-check: german-data
  return m ? m[1] : null;
}

/**
 * Exchange a one-time link for an access of its own: with the link token (valid for 15 minutes) create a new token
 * without expiry and with the same permissions, and revoke the link token so the link cannot be used twice. `v.token`
 * is the link token; the result is the same as for pairing.
 */
export async function exchangeOneTimeLink(v, name) {
  const me = (await v.request("GET", "/me")).data;
  const fresh = (await v.request("POST", "/tokens", { json: { name, permissions: me.permissions } })).data;
  const old = me.token_id;
  v.token = fresh.token;
  // revoke with the new token (manage): if that fails, the old one expires after 15 minutes
  await v.request("DELETE", `/tokens/${encodeURIComponent(old)}`).catch(() => {});
  return { token: fresh.token, tokenId: fresh.id, permissions: fresh.permissions || me.permissions };
}

/** `POST /pairing/{id}/approve` (permission `manage`, extension `pairing_approval`). */
export async function approvePairing(v, id) {
  return (await v.request("POST", `/pairing/${encodeURIComponent(id)}/approve`)).data;
}

/** Can the server approve? Otherwise the code has to be typed in on the device. */
export function canApprove(info) {
  return (info?.extensions || []).includes("pairing_approval");
}
