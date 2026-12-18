// Setup (server session 31): node --test test/*.test.mjs (Node 20+, no packages)
// Since server session 53, at the end also the whole first path of a customer in a real browser (end to end, needs
// playwright-core like accessibility.test.mjs; without it only that part is skipped).
import { test } from "node:test";
import assert from "node:assert/strict";
import { setLanguage, t as text } from "../core/language.js";
setLanguage("en");   // the expectations here are English; German in test/language.test.mjs

import { Connection, ProtocolError } from "../core/connection.js";
import {
  setupOpen, setUp, getDrives, driveLine, suggestionList, cleanSelection, covered, createSources,
  pendingPairings, pairingLine, converterLines, ingestState, vanishedPairings, pairingEnd,
  backupSuggestions, backupChange,
} from "../core/setup.js";

function dummy(rules) {
  const calls = [];
  const f = async (url, init = {}) => {
    calls.push({ url, ...init });
    const r = rules.find(([m, re, , , bed]) => m === (init.method || "GET") && re.test(url) && (!bed || bed(init)));
    if (!r) return new Response(JSON.stringify({ code: "not_found", status: 404 }), { status: 404, headers: { "content-type": "application/problem+json" } });
    const [, , status, body] = r;
    return new Response(body === null ? null : JSON.stringify(body), {
      status, headers: { "content-type": status >= 400 ? "application/problem+json" : "application/json" },
    });
  };
  return { f, calls };
}

const DRIVES = { items: [
  { path: "/srv/cinevia/Movies", filesystem: "ext4", size: 2e12, free: 1.2e12, is_source: false, suggestions: [
    { path: "/srv/cinevia/Movies", videos: 40, is_source: false },
    { path: "/srv/cinevia/Movies/Series", videos: 30, is_source: false },
    { path: "/srv/cinevia/Movies/Cinema", videos: 10, is_source: false }] },
  { path: "/mnt/nas", filesystem: "nfs4", size: 8e12, free: 1e12, is_source: false, suggestions: [
    { path: "/mnt/nas/Video", videos: 5, is_source: true }] },
  { path: "/media/empty", filesystem: "exfat", size: 6.4e10, free: 6.4e10, is_source: false, suggestions: [] },
] };

test("State open or done from /server", () => {
  assert.equal(setupOpen({ setup: "open" }), true);
  assert.equal(setupOpen({ setup: "done" }), false);
  assert.equal(setupOpen({}), false, "older server without the field: pair as before");
  assert.equal(setupOpen(null), false);
});

test("setUp: without a token, name shortened; 403 only_local_network and 409 come as ProtocolError", async () => {
  const { f, calls } = dummy([
    ["POST", /\/setup$/, 201, { token: "mh1_new", token_id: "tok-2", name: "Browser", permissions: ["read", "manage"] },
      (i) => JSON.parse(i.body).name === "Browser"],
    ["POST", /\/setup$/, 409, { type: "about:blank", title: "Conflict", status: 409, code: "already_set_up", detail: "already set up" },
      (i) => JSON.parse(i.body).name === "Second"],
    ["POST", /\/setup$/, 403, { type: "about:blank", title: "Forbidden", status: 403, code: "only_local_network", detail_code: "only_local_network",
      detail_values: { address: "203.0.113.9" }, detail: "not from the local network" }],
  ]);
  const v = new Connection({ token: "old", fetch: f });
  const r = await setUp(v, "  Browser  ");
  assert.equal(r.token, "mh1_new");
  assert.equal(calls[0].url, "/api/v2/setup");
  assert.equal(calls[0].headers?.authorization ?? calls[0].headers?.Authorization, undefined, "without a token");
  await assert.rejects(setUp(v, "Second"), (e) => e instanceof ProtocolError && e.code === "already_set_up" && e.status === 409);
  await assert.rejects(setUp(v, "Stranger"), (e) => e instanceof ProtocolError && e.code === "only_local_network" && e.detailValues?.address === "203.0.113.9");
  await assert.rejects(setUp(v, "   "), /name/);
  const long = "x".repeat(80);
  await setUp(v, long).catch(() => {});
  assert.equal(JSON.parse(calls.at(-1).body).name.length, 64);
});

test("Drives: line, suggestions with preselection, an existing source is not preselected", async () => {
  const { f } = dummy([["GET", /\/setup\/drives$/, 200, DRIVES]]);
  const v = new Connection({ token: "t", fetch: f });
  const lw = await getDrives(v);
  assert.equal(lw.length, 3);
  assert.equal(driveLine(lw[0]), "/srv/cinevia/Movies · 2.00 TB, 1.20 TB free · ext4");
  assert.equal(driveLine({ path: "/home/pi/Movies", filesystem: "folder" }), "/home/pi/Movies");
  const vs = suggestionList(lw);
  assert.deepEqual(vs.map((x) => [x.path, x.selected]), [
    ["/srv/cinevia/Movies", true], ["/srv/cinevia/Movies/Series", false], ["/srv/cinevia/Movies/Cinema", false], ["/mnt/nas/Video", false]]);
  assert.equal(vs[3].is_source, true);
});

test("Selection: folders inside a selected one are dropped, covered ones are grayed out", () => {
  assert.deepEqual(cleanSelection(["/a/b", "/a", "/c", "/a", "/ab"]), ["/a", "/c", "/ab"]);
  assert.deepEqual(cleanSelection(["/", "/x"]), ["/"]);
  assert.equal(covered("/a/b", ["/a"]), true);
  assert.equal(covered("/ab", ["/a"]), false);
  assert.equal(covered("/a", ["/a"]), false);
});

test("Create sources: one POST per path, errors do not stop the others", async () => {
  const { f, calls } = dummy([
    ["POST", /\/sources$/, 201, { id: "qu-Movies", name: "Movies", root: "/srv/cinevia/Movies", removable: true },
      (i) => JSON.parse(i.body).path === "/srv/cinevia/Movies"],
    ["POST", /\/sources$/, 409, { type: "about:blank", title: "Conflict", status: 409, code: "source_overlap", detail_code: "source_overlap",
      detail_values: { path: "/mnt/nas", source_id: "qu-nas" }, detail: "overlaps" }],
  ]);
  const v = new Connection({ token: "t", fetch: f });
  const r = await createSources(v, ["/srv/cinevia/Movies/Cinema", "/srv/cinevia/Movies", "/mnt/nas"]);
  assert.deepEqual(calls.map((a) => JSON.parse(a.body).path), ["/srv/cinevia/Movies", "/mnt/nas"], "Cinema lies in Movies");
  assert.deepEqual(r.created.map((q) => q.id), ["qu-Movies"]);
  assert.equal(r.error.length, 1);
  assert.equal(r.error[0].path, "/mnt/nas");
  assert.equal(r.error[0].error.code, "source_overlap");
});

test("Pending pairings: code in groups of three, kind, time left", async () => {
  const { f, calls } = dummy([["GET", /\/pairing$/, 200, { items: [
    { id: "pair-1", status: "waiting", code: "025812", device_name: "Living room", device_kind: "tv", platform: "tvos", valid_until: "2026-11-10T12:05:00Z" }] }]]);
  const v = new Connection({ token: "t", fetch: f });
  const l = await pendingPairings(v);
  assert.equal(calls[0].url, "/api/v2/pairing");
  assert.deepEqual(pairingLine(l[0], { now: new Date("2026-11-10T12:00:00Z") }),
    { device: "Living room (TV)", code: "025 812", valid: "5 min left" });
  assert.equal(pairingLine({ code: "1234567", valid_until: "x" }).code, "1234567");
});

test("Converter settings: missing fields mean off", () => {
  const night = text("setupstep.only_at_night"), perDay = text("setupstep.per_day"), backup = text("setupstep.backup");
  assert.deepEqual(converterLines({}), [[night, text("setupstep.anytime")], [perDay, "unlimited"], [backup, "no"]]);
  assert.deepEqual(converterLines({ conversion_night_window: "23:00-06:30", conversion_concurrent: 1, conversion_per_day: 3, backup_daily: "04:00" }), [
    [night, "23:00-06:30"], [text("setupstep.concurrent"), "1"], [perDay, "3"], [backup, "yes, at 04:00"]]);
  assert.deepEqual(converterLines(null), []);
});

test("Ingest during setup: running, done only after a new last, without films with the next step", () => {
  const before = "2026-11-12T05:00:00Z";
  const l = ingestState({ ingest: { running_since: "2026-11-12T05:01:00Z", step: "tech", tech_done: 2, tech_total: 3, last: before } }, { before, title: 0 });
  assert.equal(l.done, false);
  assert.equal(l.state, "running/tech");
  assert.match(l.text, /^Scanning: is reading the technical details of the films \(2 of 3\)\. /);
  assert.doesNotMatch(l.text, /0 so far/);
  assert.equal(ingestState({ ingest: { last: before } }, { before, title: 0 }).state, "waiting", "old last: not started yet");
  assert.equal(ingestState({ ingest: {} }, { before: null, title: 0 }).done, false);
  const f = ingestState({ ingest: { last: "2026-11-12T05:02:00Z" } }, { before, title: 3 });
  assert.deepEqual([f.done, f.state], [true, "done"]);
  assert.match(f.text, /^Scanning finished: 3 titles in the list\. Go on with step 4/);
  const empty = ingestState({ ingest: { last: "2026-11-12T05:02:00Z" } }, { before, title: 0 });
  assert.equal(empty.state, "done/empty");
  assert.match(empty.text, /no films were found.*tick another one/);
  assert.equal(ingestState(null, { title: 2 }).done, true, "older server without ingest: done as soon as there are titles");
});

test("Pairing during setup: detect vanished ones, the end in one sentence, no double (Browser)", () => {
  const a = { id: "pair-1", device_name: "Living room", device_kind: "tv" }, b = { id: "pair-2", device_name: "Browser (Chrome)", device_kind: "web" };
  assert.deepEqual(vanishedPairings([a, b], [b]), [a]);
  assert.deepEqual(vanishedPairings([], [a]), []);
  assert.equal(pairingEnd(a, "paired"), "Living room (TV) is paired.");
  assert.match(pairingEnd(a, "expired"), /expired\. Request pairing again on the device/);
  assert.match(pairingEnd(a, "discarded"), /rejected/);
  assert.equal(pairingEnd(a, "waiting"), null);
  assert.equal(pairingLine(b).device, "Browser (Chrome)");
});

// MARK: End to end: the first path of a customer (server session 53, job 47 item 2)
//
// Throwaway server with an empty data directory and TLS (self-signed as at the customer's), a "disk" with three small
// films as search location. Then like a customer, ONLY with the keyboard and with what is read aloud:
//   find the server (address from the log, as the install script prints it) -> open the web client -> create access ->
//   choose the folders of the disk, watch the ingest -> pair the first device (separate process test/setup-app.mjs
//   like the app, with the code from the page) -> title page -> title -> play; the app process fetches its first stream.
// Every step is measured; goal: under ten minutes without the ingest. Print the times with SETUP_SHOW=1.
// Required as in accessibility.test.mjs: playwright-core, Chromium, a built server; ACCESSIBILITY_REQUIRED=1 (CI)
// turns a missing one into an error. The disks of the machine stay untouched: the test unticks other drives with
// the space bar and checks before "Add" that only folders of its own disk are selected.

import { createRequire } from "node:module";
import { spawn } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync, openSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("../../../", import.meta.url));
const required = process.env.ACCESSIBILITY_REQUIRED === "1";
let chromium = null, missing = null;
try { ({ chromium } = createRequire(import.meta.url)("playwright-core")); }
catch (e) { missing = `playwright-core missing (cd test && npm ci): ${e.message.split("\n")[0]}`; }
const program = process.env.CINEVIA_SERVER
  || [".build/debug/cinevia-server", ".build/release/cinevia-server"].map((p) => join(repo, p)).find((p) => existsSync(p));
if (!missing && !program) missing = "cinevia-server not built (swift build --product cinevia-server) and CINEVIA_SERVER empty";

function freePort() {
  return new Promise((ok, bad) => {
    const s = createServer().listen(0, "127.0.0.1", () => { const p = s.address().port; s.close(() => ok(p)); });
    s.on("error", bad);
  });
}

async function to(condition, ms, what) {
  const end = Date.now() + ms;
  let last = null;
  while (Date.now() < end) {
    try { const r = await condition(); if (r) return r; } catch (e) { last = e; }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`${what}: not reached after ${ms} ms${last ? ` (${last.message})` : ""}`);
}

// what the live regions say (installed before the first script of the page)
function listener() {
  window.__said = [];
  document.addEventListener("DOMContentLoaded", () => {
    for (const id of ["readAloud", "readAloud-urgent"]) {
      const r = document.getElementById(id);
      new MutationObserver(() => { const t = r.textContent.trim(); if (t) window.__said.push(t); })
        .observe(r, { childList: true, characterData: true, subtree: true });
    }
  });
}

/**
 * Regular expression for the text of `key` in `language`; `{name}` in `gaps` becomes a sub-pattern, any other
 * placeholder left in the text matches anything.
 */
function record(language, key, values = {}, gaps = {}) {
  const marker = (n) => `\u0000${n}\u0000`;
  const raw = text(key, { ...values, ...Object.fromEntries(Object.keys(gaps).map((n) => [n, marker(n)])) }, language);
  let pattern = raw.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  for (const [n, part] of Object.entries(gaps)) pattern = pattern.replace(marker(n), part);
  return pattern.replace(/\\\{[A-Za-z_0-9]+\\\}/g, ".+");
}

// Server session 55: once in German, once in English (language from the browser, list 55 item 4)
for (const [language, locale] of [["de", "de-DE"], ["en", "en-GB"]]) {
test(`Setup end to end (${language}): from an empty server to the first stream, keyboard and screen reader only, under ten minutes`,
  { skip: missing && !required ? missing : false, timeout: 240000 }, async (t) => {
    const re = (key, values, gaps, { start = false, end = false } = {}) =>
      new RegExp(`${start ? "^" : ""}${record(language, key, values, gaps)}${end ? "$" : ""}`);
    if (missing) throw new Error(missing);
    const show = process.env.SETUP_SHOW === "1";
    const times = [];
    let t0 = performance.now();
    const step = (name) => { const now = performance.now(); times.push({ name, s: (now - t0) / 1000 }); t0 = now; };

    // Throwaway server: fresh, no outside network (no lookup, no channel), the disk as search location
    const work = mkdtempSync(join(tmpdir(), "cinevia-setup-"));
    let server = null, browser = null, app = null;
    t.after(async () => {
      await browser?.close().catch(() => {});
      if (app && app.exitCode === null) app.kill("SIGKILL");
      if (server && server.exitCode === null) {
        server.kill("SIGTERM");
        await Promise.race([new Promise((r) => server.once("exit", r)), new Promise((r) => setTimeout(r, 5000))]);
        if (server.exitCode === null) server.kill("SIGKILL");
      }
      rmSync(work, { recursive: true, force: true });
    });
    const disk = join(work, "disk");
    const fuzz = join(repo, "CineviaCore/Tests/CineviaCoreTests/FuzzData");
    mkdirSync(join(disk, "Movies/Cinema"), { recursive: true });
    mkdirSync(join(disk, "Movies/Series/Sample Series"), { recursive: true });
    cpSync(join(fuzz, "small.mp4"), join(disk, "Movies/Cinema/Sample (2001).mp4"));
    cpSync(join(fuzz, "small.mov"), join(disk, "Movies/Cinema/Second Sample (2002).mov"));
    cpSync(join(fuzz, "small.ts"), join(disk, "Movies/Series/Sample Series/Sample Series S01E01.ts"));
    const data = join(work, "data");
    mkdirSync(data);
    writeFileSync(join(data, "configuration.json"), JSON.stringify({ lookup: false, updateChannel: "", setupSearchPlaces: [disk] }));
    const port = await freePort();
    const logPath = join(work, "server.log");
    server = spawn(program, ["start", "--data", data, "--port", String(port), "--address", "127.0.0.1", "--without-bonjour"],
      { cwd: repo, stdio: ["ignore", openSync(logPath, "w"), openSync(logPath, "a")] });
    const log = () => readFileSync(logPath, "utf8");

    // 1. Find the server: the server prints the address itself (log; the install script shows the same line). The
    //    name (<host>.local) stays in the address bar; Chromium resolves it to 127.0.0.1 here, the network of the
    //    test machine does not matter.
    const address = await to(() => log().match(/(https:\/\/\S+\.local:\d+\/web\/)/)?.[1], 30000, "log line with the address");
    const key = log().match(/\(SPKI SHA-256\): (\S+)/)?.[1];
    assert.ok(key, "key in the log");
    const url = new URL(address);
    assert.match(url.hostname, /\.local$/, "Bonjour name in the address");
    assert.equal(url.port, String(port));
    step("Find server");

    // 2. Open the web client: the browser warns about the self-signed certificate, the customer goes on
    browser = await chromium.launch({ args: [`--host-resolver-rules=MAP ${url.hostname} 127.0.0.1`] });
    const context = await browser.newContext({ locale, ignoreHTTPSErrors: true, viewport: { width: 1280, height: 900 } });
    await context.addInitScript(listener);
    const page = await context.newPage();
    const error = [];
    page.on("pageerror", (e) => error.push(e.message));
    const said = () => page.evaluate(() => window.__said.slice());
    const listen = (pattern, ms = 10000) => to(async () => (await said()).find((x) => pattern.test(x)), ms, `read aloud ${pattern}`)
      .catch(async (e) => assert.fail(`${e.message}; read aloud: ${JSON.stringify(await said())}`));
    const focus = () => page.evaluate(() => { const e = document.activeElement; return { id: e?.id || "", tag: e?.tagName.toLowerCase(), type: e?.type || "",
      text: (e?.labels?.[0]?.textContent || e?.textContent || "").trim().replace(/\s+/g, " "), checked: e?.checked, disabled: e?.disabled }; });
    /** Tab until `target(focus)` holds; `inFlight(focus)` on every step. At most `max` tabs (no trap). */
    async function tabTo(target, { max = 80, inFlight = null } = {}) {
      for (let i = 0; i < max; i++) {
        await page.keyboard.press("Tab");
        const f = await focus();
        if (target(f)) return f;
        if (inFlight) await inFlight(f);
      }
      assert.fail(`not reached after ${max} tabs; focus ${JSON.stringify(await focus())}`);
    }
    await page.goto(address);
    await to(() => page.evaluate(() => window.referenceWeb?.state?.()?.view === "setup"), 15000, "setup appears by itself")
      .catch((e) => assert.fail(`${e.message}; page errors: ${JSON.stringify(error)}`));
    step("Open web client");

    // 3. Access: the focus is already in the name field (default "Browser"), Enter creates it
    assert.equal((await focus()).id, "setup-name", "focus in the name field");
    await page.keyboard.press("Enter");
    await listen(re("setup.access_created"));
    assert.equal(await page.evaluate(() => document.documentElement.lang), language);
    await to(async () => (await focus()).id === "setup-folder", 5000, "focus on step 2");
    step("Create access");

    // 4. Folders: drives appear; only folders of the own disk stay ticked (space bar), then Add
    await to(() => page.evaluate(() => document.querySelectorAll("#setup-drives input[type=checkbox]").length > 0), 30000, "drives found");
    const own = [disk, realpathSync(disk)];
    const isOwn = (text) => own.some((p) => text.startsWith(p));
    let ownTicked = false;
    await tabTo((f) => f.id === "setup-adopt", {
      inFlight: async (f) => {
        if (f.type !== "checkbox" || f.disabled) return;
        const wanted = isOwn(f.text) && !ownTicked;   // the first own one (the top folder of the disk)
        if (wanted) ownTicked = true;
        if (!!f.checked !== wanted && !(isOwn(f.text) && f.checked)) await page.keyboard.press("Space");
      },
    });
    const selected = await page.evaluate(() => [...document.querySelectorAll("#setup-drives input:checked:not(:disabled)")]
      .map((b) => b.closest("label").textContent.trim()));
    assert.ok(selected.length >= 1 && selected.every(isOwn), `only the own disk selected: ${JSON.stringify(selected)}`);
    await page.keyboard.press("Enter");
    await listen(new RegExp(`^${record(language, "setup.added")}`));
    step("Choose folders");

    // 5. Watch the ingest: the page says when it is done and how many titles there are
    const done = re("setupstep.ingest_done", { count: text("setupstep.count_title", { count: 3 }, language) }, {}, { start: true });
    await listen(done, 90000);
    assert.match(await page.locator("#setup-ingest").innerText(), done);
    step("Ingest");

    // 6. Pair the first device: the "app" (separate process) requests, the code appears on the page and is read
    //    aloud; the person types it in on the device (here: the test passes it from the page to the process)
    const appLines = [];
    app = spawn(process.execPath, [fileURLToPath(new URL("./setup-app.mjs", import.meta.url)), url.origin.replace(url.hostname, "127.0.0.1"), key],
      { stdio: ["pipe", "pipe", "inherit"] });
    let rest = "";
    app.stdout.on("data", (d) => { rest += d; let i; while ((i = rest.indexOf("\n")) >= 0) { appLines.push(JSON.parse(rest.slice(0, i))); rest = rest.slice(i + 1); } });
    const appStep = (name, ms = 20000) => to(() => appLines.find((z) => z.step === name || z.step === "error"), ms, `App: ${name}`)
      .then((z) => { assert.notEqual(z.step, "error", `App: ${z.message}`); return z; });
    await appStep("requested");
    const livingRoom = `Living room (${text("setupstep.kind_tv", null, language)})`;
    const announced = await listen(re("setup.pair_read_aloud", { device: livingRoom }, { code: "(\\d{3} \\d{3})" }, { start: true, end: true }));
    const code = await page.locator("#setup-pairings .code").first().innerText();
    assert.equal(announced.match(/Code (\d{3} \d{3})/)[1], code, "code read aloud and visible code are the same");
    app.stdin.write(`${code}\n`);
    await appStep("paired");
    await listen(re("setupstep.paired", { device: livingRoom }, {}, { start: true, end: true }));
    step("Pair device");

    // 7. Title page: Tab to "Done, show the films", Enter; focus on the heading, Tab to the first title, Enter
    await tabTo((f) => f.id === "setup-done");
    await page.keyboard.press("Enter");
    await to(() => page.evaluate(() => window.referenceWeb.state().view === "list" && document.querySelectorAll("#titleList li button").length === 3), 15000, "title list with three titles");
    const first = await tabTo((f) => f.tag === "button" && /^Sample \(2001\)/.test(f.text));
    assert.match(first.text, /^Sample \(2001\)/);
    const name = await page.evaluate(() => document.activeElement.textContent);
    assert.match(name, new RegExp(`\\(2001\\), ${record(language, "match.open")}$`), "button name with a separator for the screen reader");
    await page.keyboard.press("Enter");
    await to(async () => (await focus()).id === "title-name", 10000, "focus on the title");
    await listen(/^Sample$/);
    step("Title page");

    // 8. First stream: play in the browser (Enter); if it does not play, the page says why and where it works.
    //    The app fetches its first stream (Range or HLS master, key checked).
    await tabTo((f) => f.id === "play");
    await page.keyboard.press("Enter");
    const browserResult = await to(() => page.evaluate((not) => {
      const v = document.querySelector("#player-section video");
      if (!document.getElementById("player-section").hidden && v && v.readyState >= 2) return "playing";
      if (document.getElementById("offer").innerText.includes(not)) return "not playable";
      return null;
    }, text("play.not", null, language)), 20000, "play in the browser");
    if (browserResult === "not playable") await listen(new RegExp(`^${record(language, "play.not")}.*${record(language, "play.in_the_app_short")}$`));
    const stream = await appStep("stream");
    assert.ok(stream.status === 206 || (stream.status === 200 && stream.protocol === "hls" && stream.start === "#EXTM3U"),
      `first stream of the app: ${JSON.stringify(stream)}`);
    assert.ok(stream.bytes > 0);
    step("First stream");

    assert.deepEqual(error, [], "no script errors on the page");
    const withoutIngest = times.filter((z) => z.name !== "Ingest").reduce((s, z) => s + z.s, 0);
    const report = `${times.map((z) => `${z.name} ${z.s.toFixed(1)} s`).join(", ")}; total without ingest ${withoutIngest.toFixed(1)} s; `
      + `Browser: ${browserResult}; App: ${stream.protocol} ${stream.kind} ${stream.status}`;
    if (show) console.log(`Setup end to end (${language}): ${report}\nRead aloud: ${JSON.stringify(await said(), null, 1)}`);
    assert.ok(withoutIngest < 600, `under ten minutes without ingest: ${report}`);
  });
}

test("Backup during setup: folders on the disks, most free space first, only for servers with backup_folder", () => {
  setLanguage("en");
  const lw = [
    { path: "/srv/cinevia/small", free: 10e9, suggestions: [] },
    { path: "/mnt/raid", free: 3e12, suggestions: [] },
    { path: "/home/user/movies", filesystem: "folder", suggestions: [] },
  ];
  const e = { conversion_order: "continue_watching", origin: {}, backup_folder: "/var/lib/cinevia/backups", backup_keep: 7 };
  const v = backupSuggestions(lw, e);
  assert.deepEqual(v.map((x) => x.path), ["/var/lib/cinevia/backups", "/mnt/raid/.cinevia-backup", "/srv/cinevia/small/.cinevia-backup"]);
  assert.ok(v[0].now && !v[1].now && v[1].text.includes("free"));
  // older server: offer nothing
  assert.deepEqual(backupSuggestions(lw, { conversion_order: "continue_watching", origin: {} }), []);
  // change: folder only if different, time checked
  assert.deepEqual(backupChange(e, "/mnt/raid/.cinevia-backup", "03:30"),
    { change: { backup_folder: "/mnt/raid/.cinevia-backup", backup_daily: "03:30" } });
  assert.deepEqual(backupChange({ ...e, backup_daily: "03:30" }, e.backup_folder, "03:30"), { change: {} });
  assert.deepEqual(backupChange(e, e.backup_folder, "25:00"), { error: "HH:MM" });
  // line in the overview
  const z = converterLines({ ...e, backup_daily: "03:30", backup_keep: 14 });
  assert.ok(z.some(([k, w]) => k === text("setupstep.backup_folder") && w === "/var/lib/cinevia/backups (14 versions)"));
});
