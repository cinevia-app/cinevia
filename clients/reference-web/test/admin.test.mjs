// Administration (server session 25): node --test test/*.test.mjs (Node 20+, no packages)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setLanguage, t } from "../core/language.js";
setLanguage("en");   // the expectations here are English; the German locale is checked where a test says so
import { readFileSync } from "node:fs";

import { Connection, ProtocolError } from "../core/connection.js";
import {
  jobsPage, jobsOverview, enqueue, enqueueingLines, retryable, retryJob, cancelJob,
  overviewLines, jobLine, getSettings, changeSettings, settingsValues, settingsChange,
  settingsForm, getSources, getSource, cleanUp, orphanedLine, linkLine, cleanUpLines, serverState, serverLines,
  busy, bytesText, durationShort, timestampText, scanSource, getJob, isOpen, getSourceContent, contentLine, getSourceFindings, findingLine, findingsHeader,
  getUpdate, checkUpdate, installUpdate, updateLines, installable, backupLine,
  getChannelCertificate, setChannelTrust, removeChannelTrust, channelTrustOffer, channelCertificateLines, channelTrustText, fingerprintGroups,
  nextStep, recognizedTrack, recognizedFile, recognizableTracks, mayRecognize, ownPermissions, recognizeSubtitles, trackText, toolFor,
} from "../core/admin.js";

function dummy(rules) {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push({ url, ...init });
    const r = rules.find(([m, re]) => m === (init.method || "GET") && re.test(url));
    if (!r) return new Response(JSON.stringify({ code: "not_found" }), { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, body, header = {}] = r;
    return new Response(body === null ? null : JSON.stringify(body), {
      status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json", ...header },
    });
  };
  return { f, calls };
}
const now = new Date("2026-11-10T12:00:00Z");
const INSTALL_TESSERACT = "sudo apt update && sudo apt install -y tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng (macOS: brew install tesseract tesseract-lang)";

test("Jobs: page with status and after, overview", async () => {
  const { f, calls } = dummy([
    ["GET", /\/jobs\/overview$/, 200, { count: { waiting: 2 }, message: "2 waiting (3 h of film), 1 running, 0 done", message_code: "jobs_overview",
      message_values: { waiting: 2, hours: 3, running: 1, done: 0 }, running_since: "2026-11-10T11:00:00Z", next_done: "2026-11-10T12:30:00Z",
      next_start: "2026-11-10T22:00:00Z", waiting_on: "night_window", night_window: "23:00-06:30", night_window_open: false,
      started_today: 1, per_day: 3, used: 26785162342, used_video: 2e10, free: [{ source_id: "qu-a", free: 1.5e12 }] }],
    ["GET", /\/jobs/, 200, { items: [{ id: "job-9", status: "error" }], next: "s50" }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const s = await jobsPage(v, { status: "error", after: "s0", limit: 20 });
  assert.equal(calls[0].url, "/api/v2/jobs?status=error&after=s0&limit=20");
  assert.deepEqual(s, { items: [{ id: "job-9", status: "error" }], next: "s50" });
  const u = await jobsOverview(v);
  const z = Object.fromEntries(overviewLines(u, { language: "en", now }));
  assert.equal(z[t("admin.snapshot")], "2 waiting (3 h of film), 1 running, 0 done");
  assert.match(z[t("admin.running_since")], /\(1 h 00 min ago\)$/);
  assert.match(z[t("admin.next_done")], /\(in 30 min\)$/);
  assert.ok(z[t("admin.next_start")].endsWith(`(in 10 h 00 min), ${t("admin.waiting", { waitingFor: t("admin.waiting_on_night_window") })}`));
  assert.equal(z[t("settings.night_window")], `23:00-06:30 (${t("admin.closed")})`);
  assert.equal(z[t("admin.started_today")], t("admin.from", { part: 1, whole: 3 }));
  assert.equal(z[t("admin.used")], t("admin.used_value", { used: "26.8 GB", video: "20.0 GB" }));
  assert.equal(z[t("admin.free_on", { source: "qu-a" })], "1.50 TB");
  // German via message_code
  const de = Object.fromEntries(overviewLines(u, { language: "de", now }));
  assert.notEqual(de[t("admin.snapshot")], z[t("admin.snapshot")]);
  assert.match(de[t("admin.snapshot")], /2/);
  assert.deepEqual(overviewLines(null), []);
  // Companion audio (server job 70)
  const bz = Object.fromEntries(overviewLines({ ...u, companion_audio: { with: 3, affected: 40, invalid: 1, waiting: 0, running: 1, error: 0, automatic: true, paused: "playback" } }, { language: "en", now }));
  assert.equal(bz[t("admin.companion_audio")], [t("admin.companion_audio_value", { with: 3, affected: 40 }), t("admin.companion_audio_running"),
    t("admin.companion_audio_invalid", { count: 1 }), t("admin.companion_audio_paused_playback")].join(", "));
  assert.equal(Object.fromEntries(overviewLines({ ...u, companion_audio: { with: 0, affected: 0, automatic: false, paused: "off" } }))[t("admin.companion_audio")], undefined);
  // Converter without ffmpeg (server session 33)
  const withConverters = Object.fromEntries(overviewLines({ ...u, converter: [
    { name: "Pi", converter: { name: "converter", version: "0.3.0" }, last: "2026-11-10T20:00:00Z", kinds: [], missing: ["ffmpeg"] },
    { name: "Mac", last: "2026-11-10T20:00:00Z", kinds: ["smooth", "convert_audio"] }] }, { language: "en", now }));
  const last = t("admin.last", { when: timestampText("2026-11-10T20:00:00Z", now) });
  assert.equal(withConverters[`${t("admin.converter", { name: "Pi" })} (0.3.0)`],
    t("admin.converter_nothing", { missing: "ffmpeg", install: "sudo apt update && sudo apt install -y ffmpeg", last }));
  assert.equal(withConverters[t("admin.converter", { name: "Mac" })], t("admin.converter_ready", { kinds: "smooth, convert_audio", last }));
});

test("Jobs: line, retry and cancel", async () => {
  assert.equal(retryable({ status: "error" }), true);
  assert.equal(retryable({ status: "canceled" }), true);
  assert.equal(retryable({ status: "running" }), false);
  const l = jobLine({ id: "job-1", kind: "convert_video", title_id: "tit-2", status: "running", progress: 0.42, remaining_time: 600, started_at: "2026-11-10T11:50:00Z" }, { now });
  assert.equal(l.what, "convert_video · tit-2");
  assert.equal(l.snapshot, `42 %, ${t("admin.still", { value: "10 min" })}, ${t("admin.since", { when: timestampText("2026-11-10T11:50:00Z", now) })}`);
  assert.match(l.snapshot, /\(10 min ago\)$/);
  assert.equal(jobLine({ id: "a", kind: "scan", status: "waiting", space: 3 }).snapshot, t("admin.space", { space: 3 }));
  const f1 = jobLine({ id: "a", kind: "scan", status: "error", message: "File dat-1 is missing (moved or deleted); its sidecar is still there.",
    message_code: "file_missing", message_values: { file_id: "dat-1" } }, { language: "en" });
  assert.match(f1.message, /dat-1 is missing/);

  const { f, calls } = dummy([
    ["POST", /\/jobs\/job-1\/retry$/, 201, { id: "job-7", status: "waiting" }],
    ["POST", /\/jobs\/job-2\/retry$/, 200, { id: "job-5", status: "running" }],
    ["POST", /\/jobs\/job-3\/retry$/, 409, { code: "job_not_retryable", detail_code: "job_not_retryable", detail_values: { job_id: "job-3", status: "done" } }],
    ["DELETE", /\/jobs\/job-4$/, 200, { id: "job-4", status: "canceled" }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  assert.deepEqual(await retryJob(v, "job-1"), { job: { id: "job-7", status: "waiting" }, new: true });
  assert.deepEqual(await retryJob(v, "job-2"), { job: { id: "job-5", status: "running" }, new: false });
  await assert.rejects(retryJob(v, "job-3"), (e) => e instanceof ProtocolError && e.status === 409 && e.detailCode === "job_not_retryable");
  assert.equal((await cancelJob(v, "job-4")).status, "canceled");
  assert.equal(calls[3].method, "DELETE");
});

test("Enqueue: preview with probe=1, then create; reasons en/de", async () => {
  const probe = { probe: true, possible: 3, new: 2, remaining: 1, movies: 1, episodes: 1, duration: 9000,
    title: [{ title_id: "tit-1", title: "Alpha", year: 2001, duration: 6000 }, { title_id: "tit-2", title: "Series", season: 1, episode: 2, duration: 3000 }],
    rejected: [], skipped: [{ title_id: "tit-9", reason: "Title tit-9 already has a converted variant.", reason_code: "already_converted", reason_values: { title_id: "tit-9" } },
      { path: "X.iso", reason: "Disc image missing, only the sidecar is there (moved or deleted)", reason_code: "skipped_disc_image_missing" }],
    message: "2 convert_video jobs would be created (1 movies, 1 episodes, 2.5 h of film), 1 DVD titles would remain", message_code: "enqueue_dry_run",
    message_values: { new: 2, movies: 1, episodes: 1, hours: 2.5, remaining: 1 } };
  const { f, calls } = dummy([
    ["POST", /\/jobs\/enqueue\?probe=1$/, 200, probe],
    ["POST", /\/jobs\/enqueue$/, 201, { ...probe, probe: false, title: probe.title.map((x, i) => ({ ...x, job_id: `job-${i + 10}`, space: i + 1 })) }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const p = await enqueue(v, { cap: 2, probe: true, thumbnails: true });
  assert.equal(calls[0].url, "/api/v2/jobs/enqueue?probe=1");
  assert.deepEqual(JSON.parse(calls[0].body), { cap: 2, thumbnails: true });
  const z = enqueueingLines(p, { language: "en" });
  assert.equal(z.header, probe.message);
  assert.deepEqual(z.title, ["Alpha · 2001 · 1 h 40 min", "Series · S01E02 · 50 min"]);
  assert.equal(z.reasons[0], "tit-9: Title tit-9 already has a converted variant.");
  assert.match(enqueueingLines(p, { language: "de" }).reasons[1], /^X\.iso: /);
  assert.notEqual(enqueueingLines(p, { language: "de" }).reasons[1], z.reasons[1]);
  const r = await enqueue(v, { cap: 2 });
  assert.equal(calls[1].url, "/api/v2/jobs/enqueue");
  assert.deepEqual(JSON.parse(calls[1].body), { cap: 2 });
  assert.equal(enqueueingLines(r).title[1], `Series · S01E02 · 50 min · job-11 · ${t("admin.space", { space: 2 })}`);
});

test("Settings: form, validation, only changed fields, old name", async () => {
  const soFar = { conversion_night_window: "23:00-06:30", conversion_order: "continue_watching", conversion_concurrent: 1,
    conversion_per_day: 3, conversions_per_day: 3, origin: { conversion_night_window: "api" }, night_window_open: false };
  assert.deepEqual(settingsForm(soFar), { conversion_night_window: "23:00-06:30", conversion_order: "continue_watching",
    conversion_concurrent: "1", conversion_per_day: "3", backup_daily: "", subtitle_automatic: "on", subtitle_per_day: "",
    backup_folder: "", backup_keep: "", companion_audio_automatic: "off" });
  // Companion audio queue (server job 70): only to servers that report the field
  assert.deepEqual(settingsChange(soFar, { companion_audio_automatic: true }), {});
  assert.deepEqual(settingsChange({ ...soFar, companion_audio_automatic: false }, { companion_audio_automatic: true }), { companion_audio_automatic: true });
  // Server before rc.1 (only the old name)
  assert.equal(settingsForm({ conversions_per_day: 4 }).conversion_per_day, "4");
  assert.equal(settingsForm({}).conversion_order, "continue_watching");

  const good = settingsValues({ ...settingsForm(soFar), conversion_concurrent: "", backup_daily: "03:30" });
  assert.deepEqual(good.error, {});
  assert.deepEqual(settingsChange(soFar, good.values), { conversion_concurrent: null, backup_daily: "03:30" });
  assert.deepEqual(settingsChange(soFar, settingsValues(settingsForm(soFar)).values), {});
  assert.deepEqual(settingsChange({ conversions_per_day: 3, conversion_order: "created" }, { conversion_per_day: 3 }), {});

  const bad = settingsValues({ conversion_night_window: "23-6", conversion_order: "random", conversion_concurrent: "17",
    conversion_per_day: "2.5", backup_daily: "24:00" });
  assert.deepEqual(Object.keys(bad.error).sort(), ["backup_daily", "conversion_concurrent", "conversion_night_window", "conversion_order", "conversion_per_day"]);
  assert.deepEqual(bad.values, {});

  const { f, calls } = dummy([
    ["GET", /\/settings$/, 200, soFar],
    ["PATCH", /\/settings$/, 200, { ...soFar, conversion_concurrent: undefined }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  assert.equal((await getSettings(v)).conversion_per_day, 3);
  await changeSettings(v, { conversion_concurrent: null });
  assert.equal(calls[1].method, "PATCH");
  assert.deepEqual(JSON.parse(calls[1].body), { conversion_concurrent: null });
  // 403 names the missing permission
  const without = dummy([["GET", /\/settings$/, 403, { code: "permission_missing", detail_code: "permission_needed", detail_values: { permission: "manage" } }]]);
  await assert.rejects(getSettings(new Connection({ token: "t", fetch: without.f })), (e) => e.status === 403 && e.detailValues.permission === "manage");
});

test("Sources: list, orphaned sidecars, cleanup with preview", async () => {
  const sidecar = { path: "Epsilon (2005).iso", kind: "iso", size: 7834583040, missing_since: "2026-11-10T10:00:00Z",
    title: [{ id: "tit-4", title: "Epsilon", year: 2005, in_catalog: true, attached: ["progress", "watchlist"] }, { id: "tit-x", title: "Gone", in_catalog: false }] };
  const probe = { probe: true, source_id: "qu-a", target: ".orphaned", moved: ["B.iso"], title_removed: ["tit-5"],
    remains: [{ path: "Epsilon (2005).iso", title_ids: ["tit-4"], reason: "Stays: progress attached to tit-4", reason_code: "cleanup_attached", reason_values: { title_ids: ["tit-4"], attached: ["progress"] } }],
    message: "1 orphaned sidecars would go to .orphaned, 1 titles would be removed, 1 would remain", message_code: "cleanup_dry_run",
    message_values: { moved: 1, target: ".orphaned", title: 1, remains: 1 } };
  const { f, calls } = dummy([
    ["GET", /\/sources$/, 200, { items: [{ id: "qu-a", name: "A", kind: "local", reachable: true, files: 3 }] }],
    ["GET", /\/sources\/qu-a$/, 200, { id: "qu-a", name: "A", kind: "local", reachable: true, orphaned_sidecars: [sidecar] }],
    ["POST", /\/sources\/qu-a\/cleanup\?probe=1$/, 200, probe],
    ["POST", /\/sources\/qu-a\/cleanup$/, 200, { ...probe, probe: false, error: ["C.iso"] }],
    ["POST", /\/sources\/qu-a\/cleanup\?probe=1&kept=1$/, 200, probe],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  assert.equal((await getSources(v))[0].files, 3);
  const q = await getSource(v, "qu-a");
  const z = orphanedLine(q.orphaned_sidecars[0], { now });
  assert.equal(z.size, "7.8 GB");
  assert.match(z.since, /\(2 h 00 min ago\)$/);
  assert.deepEqual(z.title, [`Epsilon · 2005 · tit-4 · ${t("admin.hangs_on", { title: `progress${t("admin.and")}watchlist` })}`, `Gone · ${t("admin.not_in_catalog")}`]);
  const p = await cleanUp(v, "qu-a", { probe: true });
  assert.equal(calls[2].url, "/api/v2/sources/qu-a/cleanup?probe=1");
  assert.equal(calls[2].method, "POST");
  assert.deepEqual(cleanUpLines(p, { language: "en" }), [probe.message, "Epsilon (2005).iso: Stays: progress attached to tit-4"]);
  const de = cleanUpLines(p, { language: "de" });
  assert.notEqual(de[0], probe.message);
  const r = await cleanUp(v, "qu-a");
  assert.equal(calls[3].url, "/api/v2/sources/qu-a/cleanup");
  await cleanUp(v, "qu-a", { probe: true, kept: true });
  assert.equal(calls[4].url, "/api/v2/sources/qu-a/cleanup?probe=1&kept=1");
  assert.equal(cleanUpLines(r).at(-1), t("admin.not_moved", { error: "C.iso" }));
});

test("Server: info, health, load", async () => {
  const { f, calls } = dummy([
    ["GET", /\/server$/, 200, { name: "Pi", protocol_version: "1.0.0-rc.1", protocol_versions: ["1.0.0-rc.1"], software: { name: "cinevia-server", version: "0.2.0" },
      extensions: ["hls_remux", "mcp"], load: { loadavg: [4.5, 2, 1], cores: 4, iowait_percent: 3.25, catalog_ms: 3, stream_running: true } }],
    ["GET", /\/health$/, 200, { status: "ok", version: "0.2.0", runtime_seconds: 93784, catalog_ready: true }],
  ]);
  const s = await serverState(new Connection({ token: "t", fetch: f }));
  assert.ok(calls.every((a) => a.headers.Authorization === undefined), "without token");
  assert.deepEqual(calls.map((a) => a.url), ["/api/v2/server", "/api/v2/health"]);
  const z = Object.fromEntries(serverLines(s));
  assert.equal(z[t("info.software")], "cinevia-server 0.2.0");
  assert.equal(z[t("info.protocol")], "1.0.0-rc.1");
  assert.equal(z[t("admin.health")], `ok, ${t("admin.catalog_ready")}`);
  assert.equal(z[t("admin.running_since")], "1 d 2 h");
  assert.equal(z[t("admin.load")], `4.50 / 2.00 / 1.00 ${t("admin.on_cores", { cores: 4 })}`);
  assert.equal(z[t("admin.iowait")], "3.3 %");
  assert.equal(z[t("admin.stream")], t("admin.stream_running"));
  assert.equal(busy(s.info.load), true);
  assert.equal(busy({ loadavg: [1, 1, 1], cores: 4 }), false);
  assert.equal(busy(undefined), false);
  assert.deepEqual(serverLines({ health: { status: "ok", runtime_seconds: 5, catalog_ready: false } }),
    [[t("admin.health"), `ok, ${t("admin.catalog_reads")}`], [t("admin.running_since"), "5 s"]]);
  // Self-protection: reasons readable, unknown ones as the code
  const e = Object.fromEntries(serverLines({ health: { status: "limited", runtime_seconds: 5, catalog_ready: true,
    reasons: ["space_low", "new_from_tomorrow"] } }));
  assert.equal(e[t("admin.health")], `limited, ${t("admin.catalog_ready")}`);
  assert.equal(e[t("admin.limited")], `${t("admin.health_space_low")}; new_from_tomorrow`);
});

test("Texts: bytes, duration, point in time", () => {
  assert.equal(bytesText(512000), "512 kB");
  assert.equal(bytesText(2.5e6), "2.5 MB");
  assert.equal(bytesText(undefined), "–");
  assert.equal(durationShort(59), "59 s");
  assert.equal(durationShort(3725), "1 h 02 min");
  assert.equal(durationShort(NaN), "–");
  assert.match(timestampText("2026-11-10T12:00:10Z", now), /\(now\)$/);
  assert.equal(timestampText("broken", now), "broken");
});

test("German locale: decimal comma and German message templates", () => {
  setLanguage("de");
  try {
    assert.equal(bytesText(2.5e6), "2,5 MB");
    const u = { message: "x", message_code: "jobs_overview", message_values: { waiting: 2, hours: 3, running: 1, done: 0 } };
    assert.notEqual(overviewLines(u, { language: "de", now })[0][1], overviewLines(u, { language: "en", now })[0][1]);
  } finally {
    setLanguage("en");
  }
});

test("UI: every ID from app.js is in index.html, textContent only", () => {
  const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");
  const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
  const ids = new Set([...app.matchAll(/\$\("([a-z0-9-]+)"\)/g)].map((m) => m[1]));
  for (const k of SETTINGS_FIELDS) ids.add(`e-${k}`);
  const missing = [...ids].filter((id) => !html.includes(`id="${id}"`));
  assert.deepEqual(missing, []);
  assert.ok(!/\.innerHTML\s*=|insertAdjacentHTML|outerHTML\s*=/.test(app), "no innerHTML");
  for (const route of ["#/jobs", "#/settings", "#/sources", "#/server"]) assert.ok(html.includes(`href="${route}"`), route);
});

test("Sources: scan, follow the job, 409, content with filters and lines", async () => {
  const { f, calls } = dummy([
    ["POST", /\/sources\/qu-a\/scan$/, 202, { id: "job-7", kind: "scan", status: "waiting", source_id: "qu-a" }, { location: "/api/v2/jobs/job-7" }],
    ["POST", /\/sources\/qu-b\/scan$/, 409, { code: "scan_running", status: 409, job_id: "job-3", detail_code: "scan_running" }],
    ["GET", /\/jobs\/job-7$/, 200, { id: "job-7", kind: "scan", status: "done", message: "3 files read" }],
    ["GET", /\/sources\/qu-a\/content/, 200, { items: [
      { path: "a.mkv", size: 2e9, changed_at: "2026-11-10T10:00:00Z", media_kind: "video", file_ids: ["dat-1"], sidecar: "present", sha256: "ab".repeat(32) },
      { path: "b.iso.mediathek.json", size: 3000, changed_at: "2026-11-10T10:00:00Z", media_kind: "other", file_ids: ["dat-2"], sidecar: "orphaned", available_reason: "disc_image_missing" },
      { path: "c.mkv", size: 5e6, changed_at: "2026-11-10T10:00:00Z", media_kind: "video", sidecar: "missing" },
    ], next: "s100" }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const a = await scanSource(v, "qu-a", { path: "Series" });
  assert.equal(a.id, "job-7");
  assert.equal(calls[0].method, "POST");
  assert.deepEqual(JSON.parse(calls[0].body), { path: "Series" });
  assert.ok(isOpen(a));
  await scanSource(v, "qu-a", { checksums: true });
  assert.deepEqual(JSON.parse(calls[1].body), { checksums: true });
  const done = await getJob(v, "job-7");
  assert.ok(!isOpen(done));
  await assert.rejects(scanSource(v, "qu-b"), (e) => e instanceof ProtocolError && e.status === 409 && e.jobId === "job-3");
  const l = await getSourceContent(v, "qu-a", { sidecar: "orphaned", after: "s0", limit: 50 });
  assert.equal(calls.at(-1).url, "/api/v2/sources/qu-a/content?sidecar=orphaned&after=s0&limit=50");
  assert.equal(l.next, "s100");
  const z = l.items.map(contentLine);
  assert.deepEqual(z.map((x) => x.warning), [false, true, true]);
  assert.equal(z[0].text, `video · 2.0 GB · dat-1 · ${t("admin.sidecar_present")} · SHA-256 abababababab…`);
  assert.ok(z[1].text.endsWith(`${t("admin.sidecar_orphaned")} · ${t("admin.reason_disc_image_missing")}`));
  assert.ok(z[2].text.endsWith(`${t("admin.no_title")} · ${t("admin.sidecar_missing")}`));
});

test("Findings of a source: read, header, lines with candidate and suggestion", async () => {
  const findings = { source_id: "qu-a", read_at: "2026-11-10T12:00:00Z", disc_image_missing: 1, sidecar_orphaned: 1, titles_in_catalog: 1,
    with_candidate: 1, suggestions: { move: 1, sidecar_orphan: 1 }, findings: [
      { path: "Alpha (2001).iso", reason: "disc_image_missing", size: 2e9, missing_since: "2026-11-10T10:00:00Z",
        title: [{ id: "tit-1", title: "Alpha", year: 2001, in_catalog: true }],
        candidate: { source_id: "qu-b", path: "alpha/Alpha (2001).iso", size: 2e9, matches: "name_and_size", file_ids: ["dat-9"] }, candidates: 2,
        suggestion: "move", suggestion_text: "qu-b:alpha/Alpha (2001).iso has the name and size of the missing file: move it back to Alpha (2001).iso",
        suggestion_code: "finding_move", suggestion_values: { candidate: "qu-b:alpha/Alpha (2001).iso", path: "Alpha (2001).iso" } },
      { path: "Zeta.iso", reason: "sidecar_orphaned", title: [{ id: "tit-7", title: "Zeta", in_catalog: false }], candidates: 0,
        suggestion: "sidecar_orphan", suggestion_text: "No file with the same name or size in the sources: sidecar to .orphaned (clean up)",
        suggestion_code: "finding_sidecar_orphan", suggestion_values: { target: ".orphaned" } },
    ] };
  const { f, calls } = dummy([["GET", /\/sources\/qu-a\/findings$/, 200, findings]]);
  const v = new Connection({ token: "t", fetch: f });
  const r = await getSourceFindings(v, "qu-a");
  assert.equal(calls[0].url, "/api/v2/sources/qu-a/findings");
  assert.equal(findingsHeader(r), t("admin.findings_header", { count: 2, disc_image: 1, sidecar: 1, catalog: 1, candidate: 1 })
    + t("admin.suggestions", { list: "1 move, 1 sidecar_orphan" }));
  const [a, z] = r.findings.map((b) => findingLine(b, { now, language: "en" }));
  assert.ok(a.warning && !z.warning);
  assert.equal(a.candidate, t("admin.candidate", { place: "qu-b:alpha/Alpha (2001).iso", size: "2.0 GB", matches: t("admin.matches_name_and_size") })
    + t("admin.further", { count: 1 }));
  assert.ok(a.header.startsWith(`${t("admin.finding_disc_image_missing")} · 2.0 GB · `));
  assert.equal(a.suggestionText, "qu-b:alpha/Alpha (2001).iso has the name and size of the missing file: move it back to Alpha (2001).iso");
  const de = findingLine(r.findings[0], { language: "de" }).suggestionText;
  assert.notEqual(de, a.suggestionText);
  assert.ok(de.includes("qu-b:alpha/Alpha (2001).iso"));
  assert.equal(z.candidate, t("admin.no_candidate"));
  assert.deepEqual(z.title, [`Zeta · ${t("admin.not_in_catalog")}`]);
});

test("Update: read, check, install, lines and button", async () => {
  const available = { version: "0.3.0", channel: "https://k/releases.json", last_checked: "2026-11-10T03:12:00Z",
    available: { version: "0.3.1", date: "2026-11-10", hint: "HLS in pieces" }, state: "available", mode: "automatic" };
  const { f, calls } = dummy([
    ["GET", /\/update$/, 200, available],
    ["POST", /\/update\/check$/, 200, available],
    ["POST", /\/update\/install$/, 202, { ...available, state: "running", step: "load", percent: 40 }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const a = await getUpdate(v);
  assert.equal(installable(a), "0.3.1");
  assert.equal((await checkUpdate(v)).state, "available");
  assert.equal(calls[1].url, "/api/v2/update/check");
  const l = await installUpdate(v, "0.3.1");
  assert.equal(calls.at(-1).url, "/api/v2/update/install");
  assert.equal(JSON.parse(calls.at(-1).body).version, "0.3.1");
  assert.equal(installable(l), null);
  const z = Object.fromEntries(updateLines(l, { now }));
  assert.equal(z[t("admin.snapshot")], `${t("update.state_running")}: ${t("update.step_load")} 40 %`);
  assert.equal(z[t("update.available")], "0.3.1 · 2026-11-10 · HLS in pieces");
  assert.match(z[t("update.last_looked_up")], /8 h 48 min ago\)$/);
  const f2 = Object.fromEntries(updateLines({ ...available, state: "failed", reason: "signature_wrong", detail: "no key" }));
  assert.equal(f2[t("update.reason")], `${t("update.reason_signature_wrong")} (no key)`);
  assert.equal(installable({ ...available, state: "failed" }), "0.3.1");
  const off = updateLines({ version: "0.3.0", state: "none", mode: "manual" });
  assert.deepEqual(off, [[t("update.running_variant"), "0.3.0"], [t("update.channel"), t("update.channel_from")]]);
  assert.equal(installable({ version: "0.3.0", state: "none", mode: "manual" }), null);
  const n = Object.fromEntries(updateLines({ ...available, available: null, state: "done", restart_needed: true, mode: "self", hint: "restart" }));
  assert.equal(n[t("admin.snapshot")], `${t("update.state_done")}, ${t("update.restart_needed")}`);
  assert.equal(n[t("update.hint")], "restart");
  // in /server
  const s = Object.fromEntries(serverLines({ info: { name: "x", protocol_version: "1.0.0-rc.1", update_available: "0.3.1" } }));
  assert.equal(s[t("server.update_header")], t("admin.available", { version: "0.3.1" }));
  // 409 as ProtocolError
  const { f: f3 } = dummy([["POST", /install$/, 409, { status: 409, code: "no_update", detail: "not offered" }]]);
  await assert.rejects(installUpdate(new Connection({ token: "t", fetch: f3 }), "9.9.9"), (e) => e instanceof ProtocolError && e.code === "no_update");
});

test("backupLine: restored snapshot, last and next backup, older servers without the field", () => {
  const now = new Date("2026-11-11T12:00:00Z");
  const e = { last_backup: "2026-11-11T02:30:04Z backup-2026-11-11T023004Z", next_backup: "2026-11-12T02:30:00Z",
    backup_restored: { snapshot: "2026-11-10T02:30:04Z", at: "2026-11-11T11:00:00Z", version: "0.3.0" },
    conversion_night_window: "23:00-06:30", night_window_open: false };
  const z = backupLine(e, { now });
  assert.equal(z, [
    `${t("admin.restored", { snapshot: timestampText("2026-11-10T02:30:04Z", now) })}, ${t("admin.installed", { when: timestampText("2026-11-11T11:00:00Z", now) })}`,
    t("admin.last_backup", { when: e.last_backup }), t("admin.next", { when: timestampText(e.next_backup, now) }), t("admin.night_window_closed"),
  ].join(" · "));
  assert.match(z, /\(1 d 9 h ago\), .*\(1 h 00 min ago\)/);
  // older server: no field, no part
  const old = backupLine({ last_backup: "x" }, { now });
  assert.equal(old, t("admin.last_backup", { when: "x" }));
  assert.equal(backupLine(undefined), "");
});

// Update with regard for viewers (server session 42)
import { despiteStreamOffer } from "../core/admin.js";
import { SseReader, RestartState, followEvents } from "../core/events.js";

test("Update: waiting for streams, despite_stream, stream_running", async () => {
  const { f, calls } = dummy([
    ["POST", /\/update\/install$/, 202, { version: "0.3.0", channel: "https://k/l.json", available: { version: "0.3.1" }, state: "running", step: "wait",
      waiting_until: "2026-11-11T20:25:00Z", mode: "automatic" }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const a = await installUpdate(v, "0.3.1");
  assert.deepEqual(JSON.parse(calls[0].body), { version: "0.3.1" }, "no field without despite_stream");
  await installUpdate(v, "0.3.1", { despiteStream: true });
  assert.deepEqual(JSON.parse(calls[1].body), { version: "0.3.1", despite_stream: true });
  const status = (x) => Object.fromEntries(updateLines(x, { now }))[t("admin.snapshot")];
  assert.ok(status(a).startsWith(`${t("update.state_running")}: ${t("update.step_wait")} (`));
  assert.match(status(a), /\d\d:\d\d\)$/);
  assert.equal(installable(a), null);
  assert.equal(despiteStreamOffer(a), false);
  const on = { ...a, step: "announcement", waiting_until: undefined, restart_at: "2026-11-11T20:15:30Z" };
  assert.ok(status(on).startsWith(`${t("update.state_running")}: ${t("update.step_announcement")} (`));
  assert.match(status(on), /\d\d:\d\d\)$/);
  const off = { ...a, state: "failed", step: undefined, waiting_until: undefined, reason: "stream_running", detail: "Not installed" };
  assert.equal(Object.fromEntries(updateLines(off, { now }))[t("update.reason")], `${t("update.reason_stream_running")} (Not installed)`);
  assert.equal(installable(off), "0.3.1");
  assert.equal(despiteStreamOffer(off), true);
  assert.equal(despiteStreamOffer({ ...off, reason: "checksum_wrong" }), false);
  const { f: g } = dummy([["POST", /install$/, 409, { code: "stream_running", detail: "A stream is still running", detail_code: "stream_running", detail_values: { minutes: 10 } }]]);
  await assert.rejects(installUpdate(new Connection({ token: "t", fetch: g }), "0.3.1"),
    (e) => e instanceof ProtocolError && e.status === 409 && e.code === "stream_running" && e.detailCode === "stream_running" && e.detailValues.minutes === 10);
});

test("Event stream: blocks in pieces, comments, restart announcement", () => {
  const l = new SseReader();
  assert.deepEqual(l.feed(": Cinevia events\n\nid: 7\nevent: server.restart_ann"), []);
  const e = l.feed('ounced\ndata: {"id":"7","type":"server.restart_announced","time":"2026-11-11T20:15:00Z","data":{"seconds":30,"scheduled_at":"2026-11-11T20:15:30Z","reason":"update","version":"0.3.1"}}\n\n: alive\n\n');
  assert.equal(e.length, 1);
  assert.equal(e[0].id, "7");
  assert.equal(e[0].type, "server.restart_announced");
  assert.equal(e[0].data.data.seconds, 30);
  assert.equal(l.feed("id: 8\r\nevent: x\r\ndata: no json\r\n\r\n")[0].data, "no json");

  const s = new RestartState();
  assert.equal(s.text(), null);
  assert.equal(s.event({ type: "title.new", data: {} }), false);
  assert.equal(s.event(e[0]), true);
  // `scheduled_at` counts, not `seconds`: read twelve seconds later, eighteen remain
  assert.equal(s.rest(new Date("2026-11-11T20:15:12Z")), 18);
  const purpose = t("events.update_on", { version: "0.3.1" });
  assert.equal(s.text(new Date("2026-11-11T20:15:12Z")), t("events.restart_in", { s: 18, purpose }));
  assert.equal(s.rest(new Date("2026-11-11T20:16:00Z")), 0);
  assert.equal(s.text(new Date("2026-11-11T20:16:00Z")), t("events.restart", { purpose }));
  assert.equal(s.event({ type: "server.restart_canceled", data: { data: { reason: "update" } } }), true);
  assert.equal(s.text(), null);
  // without `scheduled_at`: time of the event plus seconds
  s.event({ type: "server.restart_announced", data: { time: "2026-11-11T20:00:00Z", data: { seconds: 10, reason: "maintenance" } } });
  assert.equal(s.rest(new Date("2026-11-11T20:00:04Z")), 6);
  assert.equal(s.text(new Date("2026-11-11T20:00:04Z")), t("events.restart_in", { s: 6, purpose: "" }));
  assert.equal(s.againPresent(), true);
  assert.equal(s.rest(), null);
});

test("Event stream: token, filter, Last-Event-ID after a break, end on 401", async () => {
  const calls = [];
  const stream = (text) => new Response(new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(text)); c.close(); } }), { status: 200, headers: { "content-type": "text/event-stream" } });
  const responses = [
    () => stream('id: 41\nevent: server.restart_announced\ndata: {"data":{"seconds":10,"scheduled_at":"2026-11-11T20:00:10Z","reason":"update"}}\n\n'),
    () => { throw new TypeError("Server is restarting"); },
    () => stream(": back again\n\n"),
    () => new Response("{}", { status: 401 }),
  ];
  const f = async (url, init = {}) => { calls.push({ url, ...init }); return responses[calls.length - 1](); };
  const watched = [], connected = [], pauses = [];
  await followEvents(new Connection({ token: "hidden", fetch: f }), {
    types: ["server."], onEvent: (e) => watched.push(e.type), onConnected: (n) => connected.push(n), waitFor: async (ms) => { pauses.push(ms); },
  });
  assert.equal(calls.length, 4);
  assert.match(calls[0].url, /\/api\/v2\/events\?types=server\.$/);
  assert.equal(calls[0].headers.Authorization, "Bearer hidden");
  assert.equal(calls[0].headers["Last-Event-ID"], undefined);
  assert.equal(calls[1].headers["Last-Event-ID"], "41");
  assert.deepEqual(watched, ["server.restart_announced"]);
  assert.deepEqual(connected, [1, 2]);
  assert.deepEqual(pauses, [1000, 2000, 1000], "wait longer after an error, short again after a success");
});

// Checking the backup without manual work (server session 44)
import { backupCheckedText } from "../core/admin.js";

test("backup_checked: line on the server page, reason, hint under the backup", () => {
  const now = new Date("2026-11-11T12:00:00Z");
  const ok = { snapshot: "2026-11-11T02:30:04Z", at: "2026-11-11T02:30:09Z", result: "ok",
    finding: "Restored and checked: 9 files, checksums equal, databases readable, content complete" };
  assert.equal(backupCheckedText(ok, { now }), `${t("admin.restorable")} (${t("admin.status_from", { when: timestampText(ok.snapshot, now) })}, `
    + `${t("admin.checked", { when: timestampText(ok.at, now) })}): ${ok.finding}`);
  assert.match(backupCheckedText(ok, { now }), /\(9 h 29 min ago\)/);
  assert.equal(backupCheckedText(undefined), null);
  const error = { ...ok, result: "error", finding: "Checksum of access.sqlite does not match", finding_code: "checksum" };
  const z = Object.fromEntries(serverLines({ health: { status: "limited", runtime_seconds: 5, catalog_ready: true,
    reasons: ["backup_not_restorable"], backup_checked: error } }));
  assert.equal(z[t("admin.limited")], t("admin.health_backup_not_restorable"));
  assert.ok(z[t("admin.backup_checked")].startsWith(`${t("admin.not_restorable")} (`));
  assert.ok(z[t("admin.backup_checked")].endsWith(`: ${error.finding}`));
  // /server alone (without /health) is enough too
  assert.ok(Object.fromEntries(serverLines({ info: { name: "x", protocol_version: "1.0.0-rc.1", backup_checked: ok } }))[t("admin.backup_checked")]
    .startsWith(t("admin.restorable")));
  // under "Daily backup" only the error; ok stays quiet
  assert.equal(backupLine({ backup_checked: error }, { now }), t("admin.newest_not", { finding: error.finding }));
  assert.equal(backupLine({ backup_checked: ok }, { now }), "");
  // older server without the field: no row
  assert.equal(Object.fromEntries(serverLines({ health: { status: "ok", runtime_seconds: 5, catalog_ready: true } }))[t("admin.backup_checked")], undefined);
});

// Progress in one line (server session 45, job 39 item 2)
import { progressLine } from "../core/admin.js";

test("Progress: running scan with technical data n of m and throttle, backup and check with next step", () => {
  const now = new Date("2026-11-11T19:00:00Z");
  const f = progressLine({
    settings: {
      ingest: { running_since: "2026-11-11T18:58:00Z", step: "tech", tech_done: 12, tech_total: 40, throttle: "stream" },
      backup_daily: "03:30", next_backup: "2026-11-12T02:30:00Z", last_backup: "2026-11-11T02:30:04Z backup-20261111",
    },
    health: { catalog_ready: true, backup_checked: { snapshot: "2026-11-11T02:30:04Z", at: "2026-11-11T02:30:09Z", result: "ok" } },
  }, { now });
  assert.deepEqual(f.parts.map((x) => x.kind), ["ingest", "tech", "backup", "check"]);
  assert.equal(f.running, true);
  assert.equal(f.parts[0].snapshot, `${t("activity.running_since", { duration: "2 min" })}, ${t("activity.step_tech")}`);
  assert.equal(f.parts[0].next, t("activity.afterwards_tech"));
  assert.equal(f.parts[1].snapshot, `${t("activity.from_files", { done: 12, total: 40 })} (${t("activity.throttle_stream")})`);
  assert.equal(f.parts[1].next, t("activity.still_files", { count: 28 }));
  assert.equal(f.parts[2].snapshot, t("admin.last", { when: timestampText("2026-11-11T02:30:04Z", now) }));
  assert.match(f.parts[2].snapshot, /\(16 h 29 min ago\)/);
  assert.equal(f.parts[2].next, t("activity.next", { when: timestampText("2026-11-12T02:30:00Z", now) }));
  assert.ok(f.parts[3].snapshot.startsWith(`${t("admin.restorable")}, `));
  assert.equal(f.parts[3].next, t("activity.after_next"));
  assert.deepEqual(f.parts.map((x) => x.target), ["#/sources", "#/sources", "#/settings", "#/server"]);
  // one line, parts separated by " · ", each with state and next step
  assert.equal(f.text.split(" · ").length, 4);
  assert.ok(f.text.startsWith(`${t("activity.ingest")}: ${f.parts[0].snapshot}; ${f.parts[0].next} · ${t("activity.tech")}: `));
});

test("Progress: the state for reading aloud does not change with the counts, only with step, throttle and check", () => {
  const now = new Date("2026-11-11T19:00:00Z");
  const at = (done, step = "tech", throttle) => progressLine({
    settings: { ingest: { running_since: "2026-11-11T18:58:00Z", step, tech_done: done, tech_total: 40, throttle } },
  }, { now });
  assert.equal(at(1).state, at(30).state);
  assert.notEqual(at(1).text, at(30).text);
  assert.notEqual(at(1).state, at(1, "completion").state);
  assert.notEqual(at(1).state, at(1, "tech", "load").state);
  assert.ok(at(1, "tech", "stream_and_load").parts[1].snapshot.includes(t("activity.throttle_stream_and_load")));
});

test("Progress: idle, backup off, check failed, older server and without manage", () => {
  const now = new Date("2026-11-11T19:00:00Z");
  const idle = progressLine({ settings: { ingest: { last: "2026-11-11T18:48:00Z", last_seconds: 0.4, last_tech: 0 } } }, { now });
  assert.equal(idle.running, false);
  assert.equal(idle.parts[0].snapshot, t("activity.done", { when: timestampText("2026-11-11T18:48:00Z", now) }));
  assert.match(idle.parts[0].snapshot, /\(12 min ago\)$/);
  assert.equal(idle.parts[0].next, t("activity.again"));
  assert.equal(idle.parts[1].snapshot, t("activity.nothing_new"));
  assert.deepEqual([idle.parts[2].snapshot, idle.parts[2].next], [t("activity.off"), t("activity.turn_on")]);
  assert.deepEqual([idle.parts[3].snapshot, idle.parts[3].next], [t("activity.still_no"), t("activity.first_with")]);
  const broken = progressLine({ settings: { backup_daily: "03:30", backup_checked: { snapshot: "x", at: "2026-11-11T02:30:09Z", result: "error", finding: "Checksum of catalog.sqlite wrong" } } }, { now });
  const p = broken.parts.find((x) => x.kind === "check");
  assert.equal(p.warning, true);
  assert.ok(p.snapshot.startsWith(`${t("admin.not_restorable")}, `));
  assert.ok(p.snapshot.endsWith(": Checksum of catalog.sqlite wrong"));
  assert.equal(p.next, t("activity.after_next_again"));
  // older server: /settings without ingest; no scan part, backup and check stay
  const old = progressLine({ settings: { backup_daily: null }, health: { catalog_ready: true } }, { now });
  assert.deepEqual(old.parts.map((x) => x.kind), ["backup", "check"]);
  // without manage: only /health; before the first scan and with a checked snapshot
  const without = progressLine({ health: { catalog_ready: false, backup_checked: { snapshot: "x", at: "2026-11-11T02:30:09Z", result: "ok" } } }, { now });
  assert.deepEqual(without.parts.map((x) => x.kind), ["ingest", "check"]);
  assert.equal(without.parts[0].snapshot, t("activity.reads_catalog"));
  assert.deepEqual(progressLine({}).parts, []);
});

// Server session 47 (job 41 item 2): recognize_subtitles in the job list and on the title page
const detect = { id: "job-3", kind: "recognize_subtitles", status: "waiting", title_id: "tit-9", file_id: "dat-17",
  parameter: { track: 4, language: "ger", format: "pgs", tesseract_language: "deu" }, created_at: "2026-11-11T21:00:00Z",
  message: "Waiting for a converter", message_code: "waiting_on_converter", space: 1 };
const piWithoutTesseract = { name: "Converter-Pi", last: "2026-11-11T20:56:03Z", kinds: ["convert_audio", "convert_video", "thumbnail"], missing: ["tesseract"] };

test("recognize_subtitles: line with kind, source, track and language, progress, result", () => {
  const z = jobLine(detect, { language: "en", now });
  assert.equal(z.what, `recognize_subtitles · tit-9 · dat-17 · ${t("admin.track", { track: 4 })} (pgs, ger)`);
  assert.equal(z.snapshot, t("admin.space", { space: 1 }));
  assert.equal(z.result, null);
  const l = jobLine({ ...detect, status: "running", progress: 0.42, message: "Image 12 of 910", message_code: undefined,
    started_at: "2026-11-10T11:50:00Z" }, { language: "en", now });
  assert.ok(l.snapshot.startsWith(`42 %, ${t("admin.since", { when: "" })}`));
  assert.equal(l.message, "Image 12 of 910");
  const f = { ...detect, status: "done", progress: 1, message: "Subtitles recognized: Sample (2002).de.ocr.vtt", message_code: undefined,
    ended_at: "2026-11-10T11:59:00Z" };
  assert.equal(jobLine(f).result, "Sample (2002).de.ocr.vtt");
  assert.equal(recognizedFile(f), "Sample (2002).de.ocr.vtt");
  // older servers wrote the text in German
  assert.equal(recognizedFile({ ...f, message: "Untertitel erkannt: Sample (2002).de.ocr.vtt" }), "Sample (2002).de.ocr.vtt");   // language-check: german-data
  // since server session 47 with a code: the value counts, even if the text is translated
  assert.equal(recognizedFile({ ...f, message: "Subtitles recognised: x", message_code: "subtitles_recognized",
    message_values: { file: "Sample (2002).de.ocr.vtt" } }), "Sample (2002).de.ocr.vtt");
  assert.equal(recognizedFile({ ...f, kind: "convert_video" }), null);
  assert.equal(recognizedFile({ ...f, status: "running" }), null);
  // result as a track from 10001 up (GET /files/{id}/subtitles, field file)
  const tracks = [{ track: 4, format: "pgs" }, { track: 10001, format: "srt", file: "Sample (2002).en.srt" },
    { track: 10002, format: "webvtt", language: "ger", file: "Sample (2002).de.ocr.vtt" }];
  assert.equal(recognizedTrack(f, tracks).track, 10002);
  assert.equal(recognizedTrack({ ...f, message: "Subtitles recognized: other.vtt" }, tracks).track, 10002, "otherwise the first .ocr.vtt");
  assert.equal(recognizedTrack(f, tracks.slice(0, 2)), null);
  assert.equal(recognizedTrack(f, undefined), null);
  // convert_video stays as before
  assert.equal(jobLine({ id: "job-1", kind: "convert_video", status: "waiting", title_id: "tit-1", file_id: "dat-1" }).what,
    "convert_video · tit-1 · dat-1");
  assert.equal(trackText({ kind: "recognize_subtitles", parameter: { track: 2 } }), t("admin.track", { track: 2 }));
  assert.equal(trackText({ kind: "convert_video" }), null);
});

test("recognize_subtitles: next step with missing: tesseract from the overview", () => {
  assert.equal(toolFor("recognize_subtitles"), "tesseract");
  assert.equal(toolFor("convert_video"), "ffmpeg");
  const u = { converter: [piWithoutTesseract] };
  const w = nextStep(detect, u);
  assert.equal(w, t("admin.missing_tool", { tool: "tesseract", who: ` (${t("admin.converter", { name: "Converter-Pi" })})`, install: INSTALL_TESSERACT }));
  assert.match(w, /sudo apt update && sudo apt install -y tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng/);
  // another converter can do it: nothing to do
  assert.equal(nextStep(detect, { converter: [piWithoutTesseract, { name: "Mac", kinds: ["recognize_subtitles"] }] }), null);
  // convert_video on the same Pi: nothing to do
  assert.equal(nextStep({ ...detect, kind: "convert_video" }, u), null);
  // without a converter
  assert.equal(nextStep(detect, { converter: [] }), t("admin.no_converter"));
  assert.equal(nextStep(detect, null), null, "no guessing without the overview (no permission)");
  // converter error (message without a code): tool missing -> install, then retry
  const error = { ...detect, status: "error", message: "recognize_subtitles needs tesseract", message_code: undefined };
  const missingError = t("admin.missing_tool_error", { tool: "tesseract", who: "", install: INSTALL_TESSERACT });
  assert.equal(nextStep(error, { converter: [] }), missingError);
  assert.equal(nextStep({ ...error, message: "untertitel_erkennen braucht tesseract" }, { converter: [] }), missingError);   // language-check: german-data
  assert.equal(nextStep({ ...error, message: "no text recognized in 910 images (tesseract, language deu)" }, { converter: [] }), t("admin.no_text"));
  assert.equal(nextStep({ ...error, message: "in 910 Bildern kein Text erkannt (tesseract, Sprache deu)" }, { converter: [] }), t("admin.no_text"));   // language-check: german-data
  assert.equal(nextStep({ ...error, message: "schedule unreadable" }, { converter: [] }), t("admin.retry_new"));
  assert.match(nextStep({ ...error, message: "schedule unreadable" }, u), /Retry/, "a converter lacks tesseract: install it first");
  for (const st of ["running", "done", "canceled"]) assert.equal(nextStep({ ...detect, status: st }, u), null);
});

test("Overview: a converter without tesseract takes the other kinds", () => {
  const z = Object.fromEntries(overviewLines({ message: "x", converter: [{ ...piWithoutTesseract, converter: { name: "converter", version: "0.3.0" } }] },
    { language: "en", now }));
  const w = z[`${t("admin.converter", { name: "Converter-Pi" })} (0.3.0)`];
  assert.equal(w, t("admin.converter_partly", { kinds: "convert_audio, convert_video, thumbnail", missing: "tesseract", no: "recognize_subtitles",
    install: INSTALL_TESSERACT, last: t("admin.last", { when: timestampText(piWithoutTesseract.last, now) }) }));
});

test("recognize_subtitles create: tracks of the variant, permission, POST /jobs", async () => {
  const variant = { id: "dat-17", tech: { container: "mkv", subtitles: [
    { track: 3, format: "srt", language: "eng" }, { track: 4, format: "pgs", language: "ger" }, { track: 5, format: "vobsub" }] } };
  assert.deepEqual(recognizableTracks(variant).map((x) => x.track), [4, 5]);
  assert.deepEqual(recognizableTracks({ tech: { container: "iso", subtitles: [{ track: 4, format: "pgs" }] } }), [], "not for disc images");
  assert.deepEqual(recognizableTracks({}), []);
  assert.equal(mayRecognize(["read", "maintain", "manage"]), true);
  assert.equal(mayRecognize(["read", "maintain"]), false);
  assert.equal(mayRecognize(undefined), false);

  const { f, calls } = dummy([
    ["GET", /\/me$/, 200, { token_id: "tok-1", name: "Web", permissions: ["read", "maintain", "manage"] }],
    ["POST", /\/jobs$/, 201, { ...detect }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  assert.deepEqual(await ownPermissions(v), ["read", "maintain", "manage"]);
  assert.equal(calls[0].url, "/api/v2/me");
  const r = await recognizeSubtitles(v, "dat-17", 4, { language: "de" });
  assert.equal(r.new, true);
  assert.equal(r.job.id, "job-3");
  const post = calls.find((a) => a.method === "POST");
  assert.equal(post.url, "/api/v2/jobs");
  assert.deepEqual(JSON.parse(post.body), { kind: "recognize_subtitles", file_id: "dat-17", parameter: { track: 4, language: "de" } });
  // without a language the server uses the track's; an identical open job comes back with 200
  const g = dummy([["POST", /\/jobs$/, 200, { ...detect }]]);
  const r2 = await recognizeSubtitles(new Connection({ token: "t", fetch: g.f }), "dat-17", 4);
  assert.equal(r2.new, false);
  assert.deepEqual(JSON.parse(g.calls[0].body).parameter, { track: 4 });
  // server error with a code (400 track_no_image, 403 without maintain)
  const h = dummy([["POST", /\/jobs$/, 400, { code: "invalid_request", detail: "Track 3 is srt, not an image track (pgs, vobsub)",
    detail_code: "track_no_image", detail_values: { track: 3, format: "srt" } }]]);
  await assert.rejects(recognizeSubtitles(new Connection({ token: "t", fetch: h.f }), "dat-17", 3), (e) => e instanceof ProtocolError && e.status === 400);
});

test("Channel trust: view, confirm and remove the certificate; detail_code with the next step", async () => {
  const fp = "rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ=";
  const cert = { computer: "gitlab.local", port: 8443, fingerprint: fp, certificate_sha256: "3B:AE", subject: "gitlab.local",
    issuer: "gitlab.local", valid_until: "2027-08-01T00:00:00Z", self_signed: true, system_trusted: false, trusted: false };
  const failed = { version: "0.3.0", channel: "https://gitlab.local:8443/releases.json", state: "failed", mode: "manual",
    reason: "channel_unreachable", detail: "The channel gitlab.local:8443 presents a certificate this server does not trust",
    detail_code: "channel_certificate_unknown", detail_values: { computer: "gitlab.local:8443", fingerprint: fp },
    channel_trust: { kind: "system", source: "configuration" } };
  const confirmed = { ...failed, state: "none", reason: null, detail: null, detail_code: null, detail_values: null,
    channel_trust: { kind: "fingerprint", fingerprint: fp, source: "web", set_at: "2026-11-10T03:00:00Z" } };
  const { f, calls } = dummy([
    ["GET", /\/update\/channel\/certificate$/, 200, cert],
    ["PUT", /\/update\/channel\/trust$/, 200, confirmed],
    ["DELETE", /\/update\/channel\/trust$/, 200, { ...failed, state: "none" }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const z = await getChannelCertificate(v);
  assert.equal(calls[0].url, "/api/v2/update/channel/certificate");
  const lines = Object.fromEntries(channelCertificateLines(z, { now }));
  assert.equal(lines[t("channel.computer")], "gitlab.local:8443");
  assert.equal(lines[t("channel.fingerprint_header")], "rWUR Xs4U PBVH OpmD bgeq 2Xjh J5cV ZSga hO/5 OhTS BfQ=");
  assert.equal(lines[t("channel.issued_from")], `gitlab.local (${t("channel.self_signed")})`);
  const date = (iso) => new Date(iso).toLocaleDateString("en-GB", { day: "2-digit", month: "2-digit", year: "numeric" });
  assert.equal(lines[t("channel.valid_until")], date("2027-08-01T00:00:00Z"));
  assert.equal(Object.fromEntries(channelCertificateLines({ ...cert, valid_until: "2026-01-01T00:00:00Z" }, { now }))[t("channel.valid_until")],
    `${date("2026-01-01T00:00:00Z")}, ${t("channel.expired")}`);
  assert.equal(lines[t("admin.snapshot")], t("channel.status_not"));
  assert.equal(Object.fromEntries(channelCertificateLines({ ...cert, system_trusted: true, self_signed: false }))[t("admin.snapshot")], t("channel.status_system"));
  // exactly the fingerprint shown goes to the server
  const a = await setChannelTrust(v, z.fingerprint);
  assert.deepEqual(JSON.parse(calls.at(-1).body), { fingerprint: fp });
  assert.ok(Object.fromEntries(updateLines(a, { now }))[t("update.trust")]
    .startsWith(`${t("channel.fingerprint", { fingerprint: "rWUR Xs4U PBVH OpmD bgeq 2Xjh J5cV ZSga hO/5 OhTS BfQ=" })}, ${t("channel.in_web_confirmed")} 10.11. `));
  assert.equal((await removeChannelTrust(v)).channel_trust.kind, "system");
  assert.equal(calls.at(-1).method, "DELETE");
  // reason with the text for the code: English and German from the catalogs, each with the next step
  const en = Object.fromEntries(updateLines(failed, { language: "en" }));
  assert.ok(en[t("update.reason")].startsWith(`${t("update.reason_channel_unreachable")} (`));
  assert.match(en[t("update.reason")], /fingerprint rWURXs4U.*confirm it in the web client under Server, Update, Channel certificate/);
  assert.equal(en[t("update.trust")], t("channel.system_certificates"));
  const de = Object.fromEntries(updateLines(failed, { language: "de" }));
  assert.notEqual(de[t("update.reason")], en[t("update.reason")]);
  assert.ok(de[t("update.reason")].includes("rWURXs4U"));
  // offer: view only with https; confirm not if the configuration sets the trust; remove only for web
  assert.deepEqual(channelTrustOffer(failed), { view: true, confirm: true, remove: false });
  assert.deepEqual(channelTrustOffer({ ...failed, channel_trust: { kind: "fingerprint", fingerprint: fp, source: "configuration" } }),
    { view: true, confirm: false, remove: false });
  assert.deepEqual(channelTrustOffer(confirmed), { view: true, confirm: true, remove: true });
  assert.deepEqual(channelTrustOffer({ ...confirmed, channel: "http://k/list.json" }), { view: false, confirm: false, remove: false });
  assert.deepEqual(channelTrustOffer(null), { view: false, confirm: false, remove: false });
  assert.equal(channelTrustText({ kind: "ca_file", ca_file: "/etc/cinevia/channel-ca.pem", source: "configuration" }),
    `${t("channel.ca_file", { file: "/etc/cinevia/channel-ca.pem" })}, ${t("channel.in_configuration")}`);
  // default channel (server session 59): pinned; confirming in the browser stays possible, removing does not
  assert.ok(channelTrustText({ kind: "fingerprint", fingerprint: "lhk3m0wb8ESJmP/nxHZj8QR315ePosEf3XV/fdLqR1g=", source: "default" }).includes(t("channel.default")));
  assert.deepEqual(channelTrustOffer({ channel: "https://gitlab.example:43001/x.json", channel_trust: { kind: "fingerprint", source: "default" } }),
    { view: true, confirm: true, remove: false });
  assert.equal(fingerprintGroups(""), "");
  // 409 if the channel presents a different key by now
  const { f: f2 } = dummy([["PUT", /trust$/, 409, { status: 409, code: "channel_fingerprint_mismatch", detail: "not saved" }]]);
  await assert.rejects(setChannelTrust(new Connection({ token: "t", fetch: f2 }), fp), (e) => e instanceof ProtocolError && e.code === "channel_fingerprint_mismatch");
});

import { SETTINGS_FIELDS } from "../core/admin.js";

test("Settings: subtitles at night (on/off, per night), only to servers that know them", () => {
  const fresh = { conversion_order: "continue_watching", subtitle_automatic: true, subtitle_per_day: 10, origin: {} };
  const f = settingsForm(fresh);
  assert.equal(f.subtitle_automatic, "on");
  assert.equal(f.subtitle_per_day, "10");
  const off = settingsValues({ ...f, subtitle_automatic: "off", subtitle_per_day: "" });
  assert.deepEqual(off.error, {});
  assert.deepEqual(settingsChange(fresh, off.values), { subtitle_automatic: false, subtitle_per_day: null });
  assert.deepEqual(Object.keys(settingsValues({ ...f, subtitle_per_day: "0" }).error), ["subtitle_per_day"]);
  // older server without the fields: send none of them
  const old = { conversion_order: "continue_watching", origin: {} };
  assert.deepEqual(settingsChange(old, settingsValues(settingsForm(old)).values), {});
  assert.ok(SETTINGS_FIELDS.includes("subtitle_per_day"));
});

test("Settings: backup folder and snapshots, only to servers that know them", () => {
  const fresh = { conversion_order: "continue_watching", origin: {}, backup_folder: "/var/lib/cinevia/backups", backup_keep: 7 };
  const f = settingsForm(fresh);
  assert.equal(f.backup_folder, "/var/lib/cinevia/backups");
  assert.equal(f.backup_keep, "7");
  const w = settingsValues({ ...f, backup_folder: "/mnt/raid/film-backup/cinevia-backup", backup_keep: "14" });
  assert.deepEqual(w.error, {});
  assert.deepEqual(settingsChange(fresh, w.values), { backup_folder: "/mnt/raid/film-backup/cinevia-backup", backup_keep: 14 });
  // empty: back to the value from configuration.json
  assert.equal(settingsValues({ ...f, backup_folder: "" }).values.backup_folder, null);
  assert.deepEqual(Object.keys(settingsValues({ ...f, backup_folder: "raid" }).error), ["backup_folder"]);
  assert.deepEqual(Object.keys(settingsValues({ ...f, backup_folder: "/mnt/../etc" }).error), ["backup_folder"]);
  assert.deepEqual(Object.keys(settingsValues({ ...f, backup_keep: "2" }).error), ["backup_keep"]);
  // older server (field missing in the response; the form field is then disabled and missing from FormData)
  const old = { conversion_order: "continue_watching", origin: {} };
  assert.deepEqual(settingsChange(old, { backup_folder: "/mnt/x", backup_keep: 14 }), {});
});

test("Links of a source: followed with target, not followed with reason, unknown reason as the code", () => {
  assert.deepEqual(linkLine({ path: "series-s01", target: "/mnt/raid2/movies/series-s01", kind: "folder", tracked: true }),
    { path: "series-s01 → /mnt/raid2/movies/series-s01", text: `${t("admin.link_folder")} · ${t("admin.link_tracked")}`, warning: false });
  assert.deepEqual(linkLine({ path: "a/b.mkv", kind: "file", tracked: false, reason: "target_missing" }),
    { path: "a/b.mkv", text: `${t("admin.link_file")} · ${t("admin.link_not_followed")}: ${t("admin.link_reason_target_missing")}`, warning: true });
  assert.equal(linkLine({ path: "x", kind: "folder", tracked: false, reason: "new_reason" }).text,
    `${t("admin.link_folder")} · ${t("admin.link_not_followed")}: new_reason`);
});

import { tmdbChange, tmdbState } from "../core/admin.js";

test("TMDB key (server session 65): validated like the server, state without the key", () => {
  assert.deepEqual(tmdbChange("  0123456789abcdef0123456789abcdef \n"), { change: { tmdb_key: "0123456789abcdef0123456789abcdef" } });
  assert.deepEqual(tmdbChange("eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.abc_DEF-123"), { change: { tmdb_key: "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.abc_DEF-123" } });
  assert.ok(tmdbChange("").error);
  assert.ok(tmdbChange("short").error);
  assert.ok(tmdbChange("0123456789abcdef 0123456789abcdef").error);
  assert.ok(tmdbChange("x".repeat(1025)).error);
  assert.ok(tmdbChange("0123456789abcdef\u00e4").error);
  // older servers without the field: section off
  assert.equal(tmdbState({ origin: {} }), null);
  assert.equal(tmdbState(null), null);
  assert.equal(tmdbState({ tmdb_key_set: false, origin: { tmdb_key: "default" } }), t("tmdb.off"));
  assert.equal(tmdbState({ tmdb_key_set: true, origin: { tmdb_key: "api" } }), t("tmdb.on"));
  assert.equal(tmdbState({ tmdb_key_set: true, origin: { tmdb_key: "configuration" } }), t("tmdb.on_configuration"));
});
