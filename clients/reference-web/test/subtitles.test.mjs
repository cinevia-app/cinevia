// node --test test/   (Node 20+, no packages): image subtitles in the core (core/subtitles.js)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setLanguage } from "../core/language.js";
setLanguage("en");   // the expectations here are English; German in test/language.test.mjs

import { Connection } from "../core/connection.js";
import { isImageTrack, subtitleTracks, imageTracksForPlayback, getSchedule, awaitSchedule, forcedTrack, trackText, contentRect, placement, ImagePlan, ImageLoader } from "../core/subtitles.js";

function response(status, body, header = {}) {
  return new Response(JSON.stringify(body), {
    status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json", ...header },
  });
}

const PLAN = {
  track: 5, resolution: { width: 720, height: 576 },
  items: [
    { number: 3, start: 10, end: 12, x: 100, y: 450, width: 520, height: 80, image: "/api/v2/files/dat-1/subtitles/5/images/3" },
    { number: 0, start: 1, end: 3, x: 152, y: 446, width: 416, height: 94, forced: true, image: "/api/v2/files/dat-1/subtitles/5/images/0" },
    { number: 1, start: 2.5, end: 4, x: 10, y: 20, width: 30, height: 40, image: "/api/v2/files/dat-1/subtitles/5/images/1" },
    { number: 4, start: 50, end: 52, x: 0, y: 0, width: 10, height: 10, image: "/api/v2/files/dat-1/subtitles/5/images/4" },
  ],
};

test("recognize image tracks, label", () => {
  assert.equal(isImageTrack({ format: "pgs", offered: ["images", "raw"] }), true);
  assert.equal(isImageTrack({ format: "vobsub", offered: ["raw"] }), false);
  assert.equal(isImageTrack({ format: "srt", offered: ["webvtt"] }), false);
  assert.match(trackText({ language: "ger", format: "pgs", forced: true }), /ger · PGS · forced/);
});

test("read tracks; an old server without the route gives []", async () => {
  const v = new Connection({ token: "t", fetch: async (u) => (u.endsWith("/files/dat-1/subtitles")
    ? response(200, { items: [{ track: 5, format: "vobsub", offered: ["images", "raw"] }] })
    : response(404, { code: "not_found", detail_code: "path_unknown", detail: "Unknown path" })) });
  assert.equal((await subtitleTracks(v, "dat-1")).length, 1);
  assert.deepEqual(await subtitleTracks(v, "dat-2"), []);
  const broken = new Connection({ token: "t", fetch: async () => response(500, { code: "internal" }) });
  await assert.rejects(subtitleTracks(broken, "dat-1"));
});

test("503 subtitle_being_read: progress and Retry-After, then the plan", async () => {
  let n = 0;
  const calls = [];
  const v = new Connection({ token: "t", fetch: async (u) => {
    calls.push(u);
    return ++n < 3
      ? response(503, { code: "not_available", detail_code: "subtitle_being_read", detail_values: { file_id: "dat-1", percent: n * 40, before: 0 } }, { "retry-after": "7" })
      : response(200, PLAN);
  } });
  const r = await getSchedule(v, "dat-1", 5);
  assert.deepEqual(r, { beingRead: { percent: 40, before: 0, seconds: 7 } });
  assert.match(calls[0], /\/api\/v2\/files\/dat-1\/subtitles\/5\?format=images$/);
  const snapshot = [], waited = [];
  const plan = await awaitSchedule(v, "dat-1", 5, { onWait: (s) => snapshot.push(s.percent), waitFor: async (s) => { waited.push(s); } });
  assert.deepEqual(snapshot, [80]);
  assert.deepEqual(waited, [7]);
  assert.equal(plan.items.length, 4);
  // without Retry-After 5 s
  const without = new Connection({ token: "t", fetch: async () => response(503, { code: "x", detail_code: "subtitle_being_read", detail_values: {} }) });
  assert.equal((await getSchedule(without, "dat-1", 5)).beingRead.seconds, 5);
  // another error propagates, abort aborts
  const not = new Connection({ token: "t", fetch: async () => response(406, { code: "format_not_available" }) });
  await assert.rejects(getSchedule(not, "dat-1", 5), (e) => e.status === 406);
  const ac = new AbortController();
  ac.abort();
  await assert.rejects(awaitSchedule(v, "dat-1", 5, { signal: ac.signal }), (e) => e.name === "AbortError");
});

test("forced track: in the audio language, otherwise the only one", () => {
  const s = [
    { track: 3, format: "pgs", language: "ger", forced: false, offered: ["images"] },
    { track: 4, format: "pgs", language: "ger", forced: true, offered: ["images"] },
    { track: 6, format: "pgs", language: "eng", forced: true, offered: ["images"] },
    { track: 7, format: "srt", language: "fre", forced: true, offered: ["webvtt"] },
  ];
  assert.equal(forcedTrack(s, "de"), 4);
  assert.equal(forcedTrack(s, "en-US"), 6);
  assert.equal(forcedTrack(s, "fr"), null);     // two forced image tracks, none matches
  assert.equal(forcedTrack(s.slice(0, 2), "fr"), 4);
  assert.equal(forcedTrack([], "de"), null);
});

test("placement: content rectangle with bars, axes separately (anamorphic DVD)", () => {
  // 16:9 picture (1024x576 display) in an 800x600 element: bars at top and bottom
  const r = contentRect(800, 600, 1024, 576);
  assert.deepEqual(r, { x: 0, y: 75, width: 800, height: 450 });
  // 4:3 picture in a 16:9 element: bars left and right
  assert.deepEqual(contentRect(1600, 900, 640, 480), { x: 200, y: 0, width: 1200, height: 900 });
  assert.deepEqual(contentRect(0, 0, 640, 480), { x: 0, y: 0, width: 0, height: 0 });
  assert.deepEqual(contentRect(100, 50, 0, 0), { x: 0, y: 0, width: 100, height: 50 });
  // DVD 720x576 stretched to 16:9: x with 800/720, y with 450/576
  const l = placement(PLAN.items[1], PLAN.resolution, r);
  assert.ok(Math.abs(l.x - 152 * 800 / 720) < 1e-9 && Math.abs(l.y - (75 + 446 * 450 / 576)) < 1e-9);
  assert.ok(Math.abs(l.width - 416 * 800 / 720) < 1e-9 && Math.abs(l.height - 94 * 450 / 576) < 1e-9);
});

test("image plan: active items, only forced, stock", () => {
  const p = new ImagePlan(PLAN);
  assert.deepEqual(p.items.map((e) => e.number), [0, 1, 3, 4]);
  assert.equal(p.forced, 1);
  assert.deepEqual(p.active(0.5), []);
  assert.deepEqual(p.active(1).map((e) => e.number), [0]);
  assert.deepEqual(p.active(2.7).map((e) => e.number), [0, 1]);
  assert.deepEqual(p.active(3).map((e) => e.number), [1]);            // the end does not belong to it
  assert.deepEqual(p.active(2.7, { onlyForced: true }).map((e) => e.number), [0]);
  assert.deepEqual(p.active(100), []);
  assert.deepEqual(p.stock(2.7, { n: 4, seconds: 30 }).map((e) => e.number), [0, 1, 3]);
  assert.deepEqual(p.stock(5, { n: 4, seconds: 60 }).map((e) => e.number), [3, 4]);
  assert.deepEqual(p.stock(5, { onlyForced: true }).map((e) => e.number), []);
  assert.deepEqual(new ImagePlan(null).active(1), []);
});

test("ImageLoader: at most two in flight, wishes replace the queue, keep and release", async () => {
  const pending = new Map();
  const released = [];
  const done = [];
  const l = new ImageLoader({
    fetch: (e) => new Promise((ok) => pending.set(e.number, ok)),
    release: (w) => released.push(w),
    keep: 2,
    onDone: (e) => done.push(e.number),
  });
  const e = (n) => ({ number: n });
  l.wishes([e(1), e(2), e(3), e(4)]);
  await Promise.resolve(); await Promise.resolve();
  assert.equal(l.inFlight, 2);
  assert.deepEqual([...pending.keys()], [1, 2]);
  // new wishes: 3 and 4 drop out of the queue, 9 follows
  l.wishes([e(9)]);
  pending.get(1)("w1");
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual([...pending.keys()], [1, 2, 9]);
  assert.equal(l.value(1), "w1");
  assert.equal(l.value(3), undefined);
  pending.get(2)("w2");
  pending.get(9)("w9");
  await new Promise((r) => setTimeout(r, 0));
  // keep 2: 1 has not been used the longest and goes
  assert.deepEqual(done, [1, 2, 9]);
  assert.deepEqual(released, ["w1"]);
  assert.equal(l.value(2), "w2");
  // already loaded or running: not again
  const before = l.requested;
  l.wishes([e(2), e(9)]);
  await Promise.resolve();
  assert.equal(l.requested, before);
  l.stop();
  assert.deepEqual(released.sort(), ["w1", "w2", "w9"]);
  assert.equal(l.inFlight, 0);
});

test("ImageLoader: report errors, do not keep null, keep nothing after stop()", async () => {
  const errors = [];
  const released = [];
  let ok;
  const l = new ImageLoader({
    fetch: (e) => (e.number === 1 ? Promise.reject(new Error("gone")) : e.number === 2 ? Promise.resolve(null) : new Promise((r) => { ok = r; })),
    release: (w) => released.push(w),
    onError: (e, f) => errors.push(`${e.number}:${f.message}`),
  });
  l.wishes([{ number: 1 }, { number: 2 }, { number: 3 }]);
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual(errors, ["1:gone"]);
  assert.equal(l.value(2), undefined);
  l.stop();
  ok("late");
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(l.value(3), undefined);
  assert.deepEqual(released, ["late"]);
});

test("image tracks for playback: its own, otherwise those of the original of a conversion", async () => {
  const v = new Connection({ token: "t", fetch: async (u) => {
    if (u.endsWith("/files/dat-1/subtitles")) return response(200, { items: [{ track: 2, format: "srt", offered: ["webvtt"] }] });
    if (u.endsWith("/files/dat-1")) return response(200, { id: "dat-1", derived_from: "dat-9" });
    if (u.endsWith("/files/dat-9/subtitles")) return response(200, { items: [{ track: 32, format: "vobsub", offered: ["images", "raw"] }] });
    if (u.endsWith("/files/dat-5/subtitles")) return response(200, { items: [{ track: 4, format: "pgs", offered: ["images"] }] });
    if (u.endsWith("/files/dat-6/subtitles")) return response(200, { items: [] });
    if (u.endsWith("/files/dat-6")) return response(200, { id: "dat-6", derived_from: null });
    return response(404, { code: "not_found" });
  } });
  assert.deepEqual(await imageTracksForPlayback(v, "dat-5"), { fileId: "dat-5", tracks: [{ track: 4, format: "pgs", offered: ["images"] }] });
  const u = await imageTracksForPlayback(v, "dat-1");
  assert.equal(u.fileId, "dat-9");
  assert.deepEqual(u.tracks.map((s) => s.track), [32]);
  assert.deepEqual(await imageTracksForPlayback(v, "dat-6"), { fileId: "dat-6", tracks: [] });
});
