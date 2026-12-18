// node --test test/   (Node 20+, no packages)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setLanguage } from "../core/language.js";
setLanguage("en");   // the expectations here are English; German in test/language.test.mjs

import { Connection, ProtocolError, ConnectionError, normalizeAddress, nowRFC3339 } from "../core/connection.js";
import { genreSelection, matchHint, posterDisplay, imageAttribution } from "../core/catalog.js";
import { titlesPage, getChapters, getProgress, setProgress, requestPairing, unpair, getReviewList, decideDuplicates, candidateLines, getOffset, offsetText, metadataLines, durationText, dateText, getGenres, title, getWatchlist, isOnWatchlist, addToWatchlist, removeFromWatchlist } from "../core/catalog.js";
import { determineCapabilities, getBrowserLanguages } from "../core/capabilities.js";
import { chooseOffer, explainRejection, bestTrack, primaryLanguage } from "../core/negotiate.js";
import { ProgressReporter } from "../core/progress.js";
import { loadProfiles, profileText, switchProfile } from "../core/profiles.js";

/** fetch replacement: list of [method, path regex, status, body, headers]; records the calls. */
function dummy(rules) {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push({ url, ...init });
    const r = rules.find(([m, re]) => m === (init.method || "GET") && re.test(url));
    if (!r) return new Response(JSON.stringify({ code: "not_found", detail: `Unknown path ${url}` }),
      { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, body, header = {}] = r;
    const isError = status >= 400;
    return new Response(body === null ? null : JSON.stringify(body), {
      status, headers: { "content-type": isError ? "application/problem+json" : "application/json", ...header },
    });
  };
  return { f, calls };
}

test("normalize the address", () => {
  assert.equal(normalizeAddress("192.168.178.148:48443"), "https://192.168.178.148:48443");
  assert.equal(normalizeAddress("https://x:1/api/v2/"), "https://x:1");
  assert.equal(normalizeAddress("https://x:1/api/v1"), "https://x:1");
  assert.equal(normalizeAddress("http://localhost:8000/"), "http://localhost:8000");
  assert.equal(normalizeAddress("  "), "");
  assert.equal(nowRFC3339(new Date("2026-11-08T21:02:11.456Z")), "2026-11-08T21:02:11Z");
});

test("URL, token and query", async () => {
  const { f, calls } = dummy([["GET", /\/api\/v2\/titles/, 200, { items: [{ id: "tit-1" }], next: "s2", total: 3 }]]);
  const v = new Connection({ base: "", token: "mh1_x", fetch: f });
  const s = await titlesPage(v, { search: "die hard", limit: 2 });
  assert.equal(calls[0].url, "/api/v2/titles?search=die%20hard&limit=2");
  assert.equal(calls[0].headers.Authorization, "Bearer mh1_x");
  assert.deepEqual(s, { items: [{ id: "tit-1" }], next: "s2", total: 3 });
  assert.equal(v.url("/api/v2/files/d/hls/master.m3u8?access=z"), "/api/v2/files/d/hls/master.m3u8?access=z");
});

test("G1: major version 2 required (1 accepted during the transition)", async () => {
  const good = dummy([["GET", /\/server$/, 200, { protocol_versions: ["1.0.0-rc.1", "2.0.0"] }]]);
  await new Connection({ fetch: good.f, token: "t" }).checkServer();
  assert.equal(good.calls[0].headers.Authorization, undefined, "GET /server without token");
  const transition = dummy([["GET", /\/server$/, 200, { protocol_versions: ["1.0.0-rc.1"] }]]);
  await new Connection({ fetch: transition.f }).checkServer();
  const fresh = dummy([["GET", /\/server$/, 200, { protocol_versions: ["3.0.0"] }]]);
  await assert.rejects(new Connection({ fetch: fresh.f }).checkServer(), /only 2\.x/);
});

test("G3/G4: errors by code, Retry-After, connection errors", async () => {
  const { f } = dummy([
    ["GET", /\/titles/, 401, { code: "not_authenticated", status: 401, detail: "Token unknown" }],
    ["POST", /\/pairing$/, 429, { code: "too_many_requests", status: 429 }, { "retry-after": "30" }],
  ]);
  const v = new Connection({ fetch: f });
  await assert.rejects(titlesPage(v), (e) => e instanceof ProtocolError && e.code === "not_authenticated" && /pair again/.test(e.hint));
  await assert.rejects(requestPairing(v, {}), (e) => e.retryAfter === 30 && /30 s/.test(e.hint));
  const broken = new Connection({ fetch: async () => { throw new TypeError("Load failed"); } });
  await assert.rejects(titlesPage(broken), (e) => e instanceof ConnectionError && /CORS/.test(e.hint));
});

test("pairing: request per schema, unpairing tolerates 401", async () => {
  const { f, calls } = dummy([
    ["POST", /\/pairing$/, 201, { id: "p1", status: "waiting", valid_until: "2026-11-09T00:05:00Z" }],
    ["DELETE", /\/tokens\/tok-1$/, 401, { code: "not_authenticated" }],
  ]);
  const v = new Connection({ fetch: f });
  await requestPairing(v, { deviceName: "x".repeat(80), capabilities: { container: ["hls"], video: ["h264"], audio: ["aac"] } });
  const k = JSON.parse(calls[0].body);
  assert.equal(k.device_name.length, 64);
  assert.equal(k.device_kind, "web");
  assert.equal(k.platform, "web");
  assert.deepEqual(Object.keys(k).sort(), ["capabilities", "client", "device_kind", "device_name", "platform"]);
  assert.equal(await unpair(v, "tok-1"), true);
});

test("chapters: path missing -> null, object missing -> []", async () => {
  const { f } = dummy([["GET", /dat-2\/chapters/, 404, { code: "not_found", detail: "File dat-2 does not exist." }]]);
  const v = new Connection({ fetch: f });
  assert.equal(await getChapters(v, "dat-1"), null);
  assert.deepEqual(await getChapters(v, "dat-2"), []);
});

test("progress: 404 is null, 409 returns current", async () => {
  const { f, calls } = dummy([
    ["PUT", /progress\/tit-1$/, 409, { code: "progress_stale", current: { position: 99 } }],
  ]);
  const v = new Connection({ fetch: f });
  assert.equal(await getProgress(v, "tit-1"), null);
  const r = await setProgress(v, "tit-1", { position: 12.345, duration: 6721.04, fileId: "dat-1", time: new Date("2026-11-09T00:00:00.5Z") });
  assert.deepEqual(r, { stale: true, snapshot: { position: 99 } });
  assert.deepEqual(JSON.parse(calls.at(-1).body), { position: 12.3, duration: 6721, file_id: "dat-1", changed_at: "2026-11-09T00:00:00Z" });
});

test("watchlist: read, add, remove; 404 means not on it or an old server", async () => {
  const { f, calls } = dummy([
    ["GET", /lists\/watchlist\?/, 200, { items: [{ title_id: "tit-1", list: "watchlist", added_at: "2026-11-09T10:00:00Z", title: { id: "tit-1", title: "Alien", watchlisted: true } }], next: null }],
    ["GET", /lists\/watchlist\/tit-1$/, 200, { title_id: "tit-1", list: "watchlist" }],
    ["PUT", /lists\/watchlist\/tit%2F2$/, 201, { title_id: "tit/2", list: "watchlist" }],
    ["DELETE", /lists\/watchlist\/tit-1$/, 204, null],
  ]);
  const v = new Connection({ fetch: f });
  const l = await getWatchlist(v, { limit: 10 });
  assert.equal(l.items[0].title.title, "Alien");
  assert.match(calls[0].url, /\/api\/v2\/lists\/watchlist\?limit=10$/);
  assert.equal(await isOnWatchlist(v, "tit-1"), true);
  assert.equal(await isOnWatchlist(v, "tit-9"), false);
  assert.equal((await addToWatchlist(v, "tit/2")).title_id, "tit/2");
  await removeFromWatchlist(v, "tit-1");
  assert.equal(calls.at(-1).method, "DELETE");
  const old = new Connection({ fetch: dummy([]).f });
  assert.equal(await getWatchlist(old), null);
});

test("profiles: load with the active profile, display, switch with PIN; old server without /profiles", async () => {
  const { f, calls } = dummy([
    ["GET", /\/profiles$/, 200, { items: [
      { id: "pro-1", name: "Family", standard: true, pin_set: false, created_at: "2026-11-09T10:00:00Z" },
      { id: "pro-2", name: "Kids", fsk: 12, standard: false, pin_set: true, created_at: "2026-11-09T10:00:00Z" }] }],
    ["GET", /\/me$/, 200, { token_id: "tok-1", name: "Web", permissions: ["read", "control"], profile_id: "pro-1" }],
    ["PATCH", /\/me$/, 200, { token_id: "tok-1", name: "Web", permissions: ["read", "control"], profile_id: "pro-2" }],
  ]);
  const v = new Connection({ fetch: f });
  const p = await loadProfiles(v);
  assert.equal(p.active, "pro-1");
  assert.deepEqual(p.profiles.map(profileText), ["Family", "Kids (12 and over, PIN)"]);
  assert.equal((await switchProfile(v, "pro-2", "1234")).profile_id, "pro-2");
  assert.deepEqual(JSON.parse(calls.at(-1).body), { profile_id: "pro-2", pin: "1234" });
  assert.equal(await loadProfiles(new Connection({ fetch: dummy([]).f })), null);
});

test("offset: read, 404 is null, display only the values other than 0", async () => {
  const { f } = dummy([["GET", /dat-1\/offset$/, 200, { file_id: "dat-1", audio_ms: -120, subtitle_ms: 500 }]]);
  const v = new Connection({ fetch: f });
  const x = await getOffset(v, "dat-1");
  assert.equal(offsetText(x), "Audio −120 ms · Subtitles +500 ms");
  assert.equal(await getOffset(v, "dat-2"), null);
  assert.equal(offsetText({ audio_ms: 0, subtitle_ms: 40 }), "Subtitles +40 ms");
  assert.equal(offsetText({ audio_ms: 0, subtitle_ms: 0 }), "");
  assert.equal(offsetText(null), "");
});

test("reporter: at most one report per second, a tick without movement stays silent", async () => {
  const { f, calls } = dummy([["PUT", /progress/, 200, { position: 1 }]]);
  let t = 10_000, pos = 5;
  const m = new ProgressReporter({ connection: new Connection({ fetch: f }), titleId: "tit-1", snapshot: () => ({ position: pos, duration: 100 }), clock: () => t });
  await m.report("pause");
  await m.report("seek");
  assert.equal(calls.length, 1);
  t += 2000;
  await m.report("tick");
  assert.equal(calls.length, 1, "tick without movement");
  pos = 20;
  await m.report("tick");
  assert.equal(calls.length, 2);
  await m.report("end", { force: true });
  assert.equal(calls.length, 3);
});

test("W1: capabilities from runtime queries (Safari-like)", () => {
  const yes = new Set(["application/vnd.apple.mpegurl", "video/mp4", 'video/mp4; codecs="avc1.640029, mp4a.40.2"',
    'video/mp4; codecs="avc1.640029"', 'video/mp4; codecs="hvc1.1.6.L120.90"', 'video/mp4; codecs="hvc1.2.4.L153.B0"',
    'audio/mp4; codecs="mp4a.40.2"', 'audio/mp4; codecs="ac-3"', 'audio/mp4; codecs="ec-3"', 'audio/mp4; codecs="flac"']);
  const r = determineCapabilities({ canPlayType: (t) => (yes.has(t) ? "maybe" : ""), hdrScreen: true });
  assert.deepEqual(r.capabilities.container, ["mp4", "hls"]);
  assert.deepEqual(r.capabilities.video, ["h264", "hevc"]);
  assert.deepEqual(r.capabilities.audio, ["aac", "ac3", "eac3", "flac"]);
  assert.deepEqual(r.capabilities.hdr, ["sdr", "hdr10", "hlg"]);
  assert.equal(r.canHls, true);
});

test("W1: Chrome-like without native HLS, MSE only as a finding", () => {
  const native = new Set(["video/mp4", 'video/mp4; codecs="avc1.640029, mp4a.40.2"', 'video/mp4; codecs="avc1.640029"', 'audio/mp4; codecs="mp4a.40.2"']);
  const r = determineCapabilities({ canPlayType: (t) => (native.has(t) ? "probably" : ""), isTypeSupported: () => true, hdrScreen: false });
  assert.deepEqual(r.capabilities.container, ["mp4"]);
  assert.deepEqual(r.capabilities.audio, ["aac"]);
  assert.deepEqual(r.capabilities.hdr, ["sdr"]);
  assert.equal(r.canHls, false);
  assert.equal(r.finding['audio/mp4; codecs="ac-3"'].mse, true);
});

test("W2/W5: choose the offer for <video>", () => {
  const response = { offers: [
    { rank: 1, protocol: "range", container: "mkv", kind: "original" },
    { rank: 2, protocol: "hls", container: "hls", kind: "remux" },
    { rank: 3, protocol: "range", container: "mp4", kind: "conversion" },
  ] };
  assert.equal(chooseOffer(response, { canHls: true, canMp4: true }).offer.rank, 2);
  const withoutHls = chooseOffer(response, { canHls: false, canMp4: true });
  assert.equal(withoutHls.offer.rank, 3);
  assert.deepEqual(withoutHls.skipped.map((a) => a.rank), [1, 2]);
  assert.equal(chooseOffer({ offers: [] }, { canHls: true, canMp4: true }).offer, null);
  assert.deepEqual(explainRejection({ rejected: [{ file_id: "d", reasons: [{ code: "video_codec", text: "MPEG-2" }] }], suggestion: { text: "Convert?" } }),
    ["d: MPEG-2", "Suggestion: Convert?"]);
});

test("W8: audio track by language, BCP 47 against ISO 639-2", () => {
  assert.equal(primaryLanguage("de-DE"), "de");
  assert.equal(primaryLanguage("ger"), "de");
  assert.equal(primaryLanguage("deu"), "de");
  const tracks = [{ language: "en" }, { language: "fr" }, { language: "de" }];
  assert.equal(bestTrack(tracks, ["de", "en"]), 2);
  assert.equal(primaryLanguage("spa"), "es");
  assert.equal(primaryLanguage("kor"), "ko");
  assert.equal(bestTrack(tracks, ["ko"]), -1);
  assert.deepEqual(getBrowserLanguages({ languages: ["de-DE", "de", "en-US"] }), ["de", "en"]);
});

test("review list candidates with image, year and reasons (server session 54)", () => {
  const item = { candidates: [
    { tmdb_id: 865, title: "Running Man", original_title: "The Running Man", year: 1987, points: 1, source: "tmdb",
      image: "/api/v2/titles/tit-12/candidates/tmdb-865/image",
      reasons: [{ text: "Title matches", text_code: "candidate_title_equal" },
        { text: "Year 1987 as expected", text_code: "candidate_year_equal", text_values: { year: 1987 } }] },
    { wikidata_id: "Q9", title: "Running Man", points: 0.304 },
  ] };
  const [a, b] = candidateLines(item, "en");
  assert.deepEqual(a, { title: "Running Man", year: 1987, original_title: "The Running Man", percent: 100, source: "tmdb",
    identifier: "tmdb 865", image: "/api/v2/titles/tit-12/candidates/tmdb-865/image", reasons: ["Title matches", "Year 1987 as expected"] });
  // older server: without source, image, reasons
  assert.deepEqual(b, { title: "Running Man", year: null, original_title: null, percent: 30, source: "wikidata", identifier: "Q9", image: null, reasons: [] });
  assert.deepEqual(candidateLines({}), []);
});

test("review list with duplicates and decision", async () => {
  const group = { title: [{ id: "tit-30", title: "Blade Runner" }, { id: "tit-31", title: "Blade Runner Final Cut" }], tmdb_id: 78, reason: "Same TMDB ID 78" };
  const { f, calls } = dummy([
    ["GET", /\/api\/v2\/review/, 200, { items: [], total: 0, duplicates: [group] }],
    ["POST", /\/api\/v2\/review\/duplicates$/, 200, { decision: "consolidate", remains: "tit-30", removed: ["tit-31"] }],
  ]);
  const v = new Connection({ base: "", token: "mh1_x", fetch: f });
  const p = await getReviewList(v, { limit: 1 });
  assert.deepEqual(p.duplicates, [group]);
  const r = await decideDuplicates(v, ["tit-30", "tit-31"], "consolidate");
  assert.equal(r.remains, "tit-30");
  assert.equal(calls[1].method, "POST");
  assert.deepEqual(JSON.parse(calls[1].body), { title: ["tit-30", "tit-31"], decision: "consolidate" });
});

import { messageText, fieldText, CATALOGS, uiLanguage } from "../core/messages.js";
import { readFileSync } from "node:fs";

test("messages: code with values, the server's text as fallback", () => {
  assert.equal(messageText("title_unknown", { title_id: "tit-9" }, "Title tit-9 does not exist.", "en"), "Title tit-9 does not exist.");
  assert.equal(messageText("title_unknown", { title_id: "tit-9" }, "Title tit-9 does not exist.", "de"), "Titel tit-9 gibt es nicht."); // language-check: german-data
  assert.equal(messageText("new_on_server", {}, "Server text", "en"), "Server text");
  assert.equal(messageText("new_on_server", {}, "Server text", "de"), "Server text");
  // Part message: reason of a field error with its own code
  const field = { field: "year", message: "1870 to 2100", message_code: "range_between", message_values: { from: 1870, to: 2100 } };
  assert.equal(messageText("field_invalid", field, "Field year: 1870 to 2100", "en"), "Field year: 1870 to 2100");
  assert.equal(messageText("field_invalid", { ...field, message_code: "new" }, "x", "en"), "Field year: 1870 to 2100");
  assert.equal(messageText("field_invalid", field, "x", "de"), "Feld year: 1870 bis 2100"); // language-check: german-data
  assert.equal(messageText("no_audio_playable", { codecs: ["dts", "truehd"] }, "x", "en"), "no audio track playable (dts, truehd)");
  assert.equal(messageText("suggestion_unconfirmed", { origin: "tmdb", trust: 72 }, "x", "en"), "Suggestion (origin tmdb), confirmation missing, confidence 72 %");
  assert.equal(messageText("suggestion_unconfirmed", { origin: "tmdb", trust: 72 }, "x", "de"), "Vorschlag (Herkunft tmdb), Bestaetigung fehlt, Vertrauen 72 %"); // language-check: german-data
  assert.equal(fieldText({ reason: "Only the file name is known", reason_code: "only_filename" }, "reason", "en"), "Only the file name is known");
  assert.equal(uiLanguage(["en-GB", "de"]), "en");
  assert.equal(uiLanguage(["de-AT"]), "de");
  assert.equal(uiLanguage([]), "en");
});

/** Templates of a Swift message catalog: `"code": "template",` (trailing comment allowed). */
function swiftCatalog(path) {
  const swift = readFileSync(new URL(path, import.meta.url), "utf8");
  return new Map([...swift.matchAll(/^\s*"([a-z_0-9]+)": "(.*)",(?:\s*\/\/.*)?$/gm)].map((m) => [m[1], m[2].replace(/\\"/g, '"')]));
}
const placeholders = (t) => [...t.matchAll(/\{([a-z_]+)\}/g)].map((m) => m[1]).sort().join(",");

test("messages: the English catalog has exactly the server's codes and templates", () => {
  const swift = swiftCatalog("../../../CineviaProtocol/Sources/CineviaProtocol/MessageCatalog+English.swift");
  assert.ok(swift.size > 50);
  for (const [code, template] of swift) assert.equal(CATALOGS.en[code], template, code);
  assert.deepEqual(Object.keys(CATALOGS.en).filter((c) => !swift.has(c)), []);
});

test("messages: the German catalog has the server's codes with the same placeholders", () => {
  const swift = swiftCatalog("../../../Sources/cinevia-server/LegacyV1/LegacyV1+Messages.swift");
  assert.ok(swift.size > 50);
  for (const [code, template] of swift) {
    const de = CATALOGS.de[code];
    assert.ok(de, `${code} missing`);
    assert.equal(placeholders(de), placeholders(template), code);
  }
  for (const [code, template] of Object.entries(CATALOGS.en)) assert.equal(placeholders(CATALOGS.de[code] ?? ""), placeholders(template), code);
});

test("errors with detail_code", () => {
  const e = new ProtocolError(404, { code: "not_found", detail: "Unknown path /x", detail_code: "path_unknown", detail_values: { path: "/x" } });
  assert.equal(e.detailCode, "path_unknown");
  assert.ok(e.pathMissing);
  const f = new ProtocolError(404, { code: "not_found", detail: "Title tit-1 does not exist.", detail_code: "title_unknown", detail_values: { title_id: "tit-1" } });
  assert.ok(!f.pathMissing);
});

test("metadata as lines of the detail page", () => {
  const z = metadataLines({
    text_language: "ger", description: "film by Andrew Niccol (1997)", genres: ["drama film", "science fiction film"],
    runtime: 6060, release_date: "1997-09-07", director: ["Andrew Niccol"], cast: ["Ethan Hawke", "Uma Thurman"],
    fsk: 12, imdb_id: "tt0119177", sources: ["wikidata"],
  });
  const m = Object.fromEntries(z);
  assert.equal(m.Genres, "drama film, science fiction film");
  assert.equal(m["Running time"], "1 h 41 min");
  assert.equal(m.Released, "7 September 1997");
  assert.equal(m["FSK (German age rating)"], "12 and over");
  assert.equal(m.Sources, "wikidata");
  assert.equal(m.Plot, undefined);
  assert.deepEqual(metadataLines(null), []);
  assert.equal(Object.fromEntries(metadataLines({ fsk: 0 }))["FSK (German age rating)"], "no age restriction");
  assert.equal(durationText(2880), "48 min");
  assert.equal(dateText("1999"), "1999");
});

test("genres and filters in the query, older server without /genres", async () => {
  const { f, calls } = dummy([
    ["GET", /\/api\/v2\/genres/, 200, { items: [{ id: "Q130232", name: "drama film", count: 2 }], language: "eng" }],
    ["GET", /\/api\/v2\/titles\?/, 200, { items: [], total: 0 }],
  ]);
  const v = new Connection({ base: "", token: "mh1_x", fetch: f });
  assert.deepEqual(await getGenres(v), [{ id: "Q130232", name: "drama film", count: 2 }]);
  await titlesPage(v, { genre: "Q130232", sort: "-year" });
  assert.match(calls.at(-1).url, /genre=Q130232/);
  assert.match(calls.at(-1).url, /sort=-year/);
  const old = dummy([]);
  assert.deepEqual(await getGenres(new Connection({ base: "", token: "t", fetch: old.f })), []);
});

test("genre families: selection with other, detail with families", () => {
  const g = [
    { id: "drama", name: "Drama", count: 3, genres: [{ id: "Q130232", name: "drama film", count: 2 }, { id: "Q1366112", name: "drama television series", count: 1 }] },
    { id: "other", name: "Other", count: 1, genres: [{ id: "Q23653", name: "anthology series", count: 1 }] },
  ];
  assert.deepEqual(genreSelection(g).map((x) => x.value), ["drama", "other", "Q23653"]);
  assert.equal(genreSelection(g)[2].text, "\u00a0\u00a0anthology series (1)");
  assert.deepEqual(genreSelection([{ id: "Q130232", name: "drama film", count: 2 }]), [{ value: "Q130232", text: "drama film (2)" }]);
  const m = Object.fromEntries(metadataLines({ genres: ["drama film", "anthology series"], families: [{ id: "drama", name: "Drama" }, { id: "other", name: "Other" }] }));
  assert.equal(m.Genres, "Drama");
  assert.equal(m["Genres (Wikidata)"], "drama film, anthology series");
});

test("image with token as a blob, 404 is null, JSON instead of an image is null", async () => {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push({ url, ...init });
    if (url.endsWith("/tit-1/images/backdrop")) return new Response(new Uint8Array([0x89, 0x50]), { status: 200, headers: { "content-type": "image/png" } });
    if (url.endsWith("/tit-3/images/backdrop")) return new Response("{}", { status: 200, headers: { "content-type": "application/json" } });
    return new Response(JSON.stringify({ code: "not_found" }), { status: 404, headers: { "content-type": "application/problem+json" } });
  };
  const v = new Connection({ base: "", token: "mh1_x", fetch: f });
  const b = await v.image("/api/v2/titles/tit-1/images/backdrop");
  assert.equal(b.type, "image/png");
  assert.equal(b.size, 2);
  assert.equal(calls[0].headers.Authorization, "Bearer mh1_x");
  assert.equal(calls[0].url, "/api/v2/titles/tit-1/images/backdrop");
  assert.equal(await v.image("/api/v2/titles/tit-2/images/backdrop"), null);
  assert.equal(await v.image("/api/v2/titles/tit-3/images/backdrop"), null);
});

test("poster: the origin decides about fitting, attribution with author, license and source", () => {
  const attribution = { source: "commons", page: "https://commons.wikimedia.org/wiki/File:Sol%20Levante%20title%20card.png",
    license: "CC BY 4.0", license_url: "https://creativecommons.org/licenses/by/4.0", author: "Akira Saitoh, Production I.G, Netflix" };
  const k = posterDisplay({ poster: "/api/v2/titles/tit-1171/images/poster", poster_origin: "candidate", poster_attribution: attribution });
  assert.equal(k.path, "/api/v2/titles/tit-1171/images/poster");
  assert.equal(k.fitted, true);
  assert.deepEqual(k.attribution, [
    { kind: "author", text: "Akira Saitoh, Production I.G, Netflix", address: null },
    { kind: "license", text: "CC BY 4.0", address: "https://creativecommons.org/licenses/by/4.0" },
    { kind: "source", text: "Wikimedia Commons", address: attribution.page },
  ]);
  // Frame from the film: landscape, so fitted; poster, series poster, unknown origin and older servers: like a poster
  assert.equal(posterDisplay({ poster: "/p", poster_origin: "thumbnail" }).fitted, true);
  for (const h of ["lookup", "series", "own_image", undefined, 7]) {
    const a = posterDisplay({ poster: "/p", poster_origin: h });
    assert.equal(a.fitted, false, String(h));
    assert.equal(a.attribution, null);
  }
  assert.equal(posterDisplay({ poster: "/p", poster_origin: 7 }).origin, null);
  // without a poster no image, even if origin and attribution are present
  assert.equal(posterDisplay({ poster: null, poster_origin: "candidate", poster_attribution: attribution }), null);
  assert.equal(posterDisplay(null), null);
  assert.equal(posterDisplay({}), null);
});

test("image attribution: only https becomes a link, missing details drop out, the page stays", () => {
  // lookup before version 12 or Commons unreachable: only source and page
  assert.deepEqual(imageAttribution({ source: "commons", page: "https://commons.wikimedia.org/wiki/File:X.png" }),
    [{ kind: "source", text: "Wikimedia Commons", address: "https://commons.wikimedia.org/wiki/File:X.png" }]);
  // other schemes and addresses with whitespace never as a link
  const b = imageAttribution({ source: "commons", page: "javascript:alert(1)", license: "CC BY-SA 4.0", license_url: "http://example.org/l", author: "  Kky " });
  assert.deepEqual(b, [
    { kind: "author", text: "Kky", address: null },
    { kind: "license", text: "CC BY-SA 4.0", address: null },
    { kind: "source", text: "Wikimedia Commons", address: null },
  ]);
  assert.equal(imageAttribution({ source: "commons", page: "https://a.example/x y" })[0].address, null);
  // open list of source values: unknown values literally, converter as text
  assert.equal(imageAttribution({ source: "own" })[0].text, "own");
  assert.equal(imageAttribution({ source: "converter" })[0].text, "Frame from the film");
  assert.equal(imageAttribution({ source: "tmdb", author: 5, license: "" }).length, 1);
  // TMDB with credit (server session 65): the sentence as a part of its own, never as a link
  const n = "This product uses the TMDB API but is not endorsed or certified by TMDB.";
  assert.deepEqual(imageAttribution({ source: "tmdb", page: "https://www.themoviedb.org/", credit: ` ${n} ` }), [
    { kind: "source", text: "TMDB", address: "https://www.themoviedb.org/" },
    { kind: "credit", text: n, address: null },
  ]);
  assert.equal(imageAttribution({ source: "tmdb", credit: 3 }).length, 1);
  assert.equal(imageAttribution({ page: "https://a.example/b" })[0].text, "Image page");
  assert.equal(imageAttribution(null), null);
  assert.equal(imageAttribution("commons"), null);
  assert.equal(imageAttribution({}), null);
});

test("matchHint: place of the hit, title hits and unknown values without a hint", () => {
  assert.equal(matchHint("cast"), "cast");
  assert.equal(matchHint("typo"), "similar spelling");
  for (const g of ["title", "title_start", "title_words", "title_partial", "new_in_v2", undefined]) assert.equal(matchHint(g), null);
});
