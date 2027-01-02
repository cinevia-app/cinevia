// Accessibility in a real browser (server session 50, job 44 item 2): node --test test/*.test.mjs
//
// Starts a throwaway server (fresh data directory, without TLS on 127.0.0.1, a copy of two test media as source),
// sets it up via /web/ like a user and checks every view (setup, pair, server, sources with an opened source,
// title list, title, jobs, settings with backup, review) in two ways:
//
// 1. axe-core (WCAG 2.2 A and AA, plus best-practice): names, roles, contrast (light and dark), live regions,
//    headings, landmarks. Every violation is an error.
// 2. A keyboard-only pass: Tab from the start of the page until it leaves (no trap), every target visible, with a name
//    and a visible focus, in document order; Shift+Tab exactly backwards; Enter on a section leads to the heading of
//    the view; Escape closes details and the opened source.
//
// Test dependencies only here (test/package.json, `npm ci` in test/): playwright-core (Apache-2.0) drives Chromium,
// axe-core (MPL-2.0) checks; neither is ever part of the web client or the server (reasons in docs/offen.md). If they,
// the browser or the server build are missing, the test is skipped; with ACCESSIBILITY_REQUIRED=1 (CI) that is an error.
// Server: CINEVIA_SERVER or .build/debug or .build/release in the repo. Print the findings: ACCESSIBILITY_SHOW=1.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { execFileSync, spawn } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, rmSync, openSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { t as text } from "../core/language.js";

const repo = fileURLToPath(new URL("../../../", import.meta.url));
const required = process.env.ACCESSIBILITY_REQUIRED === "1";
const show = process.env.ACCESSIBILITY_SHOW === "1";

// MARK: Prerequisites

let chromium = null, axeSource = null, missing = null;
try {
  const require = createRequire(import.meta.url);
  ({ chromium } = require("playwright-core"));
  axeSource = readFileSync(require.resolve("axe-core/axe.min.js"), "utf8");
} catch (e) {
  missing = `playwright-core or axe-core missing (cd test && npm ci): ${e.message.split("\n")[0]}`;
}
// the browser: start it right away, then the test knows whether it can run
let browser = null;
if (!missing) {
  try { browser = await chromium.launch(); }
  catch (e) { missing = `Chromium does not start (npx playwright-core install chromium-headless-shell): ${e.message.split("\n")[0]}`; }
}
const program = process.env.CINEVIA_SERVER
  || [".build/debug/cinevia-server", ".build/release/cinevia-server"].map((p) => join(repo, p)).find((p) => existsSync(p));
if (!missing && !program) missing = "cinevia-server not built (swift build --product cinevia-server) and CINEVIA_SERVER empty";
const skip = missing && !required ? missing : false;
// Enqueue (DVD in a disc image) only with the generated test media and hdiutil; the CI has both, there a missing one is an error
const withDvd = process.env.ACCESSIBILITY_WITHOUT_DVD !== "1" && process.platform === "darwin" && existsSync(join(repo, "check/test-media/dvd-pal-subtitles/VIDEO_TS"));   // language-check: german-data (repo paths)
const withoutDvd = withDvd ? false : "without a DVD disc image (check/test-media.sh and hdiutil missing)";   // language-check: german-data (repo path)
if (!missing && required && withoutDvd) missing = withoutDvd;

// MARK: Throwaway server

let server = null, work = null, sourceDir = null, base = null;

function freePort() {
  return new Promise((ok, bad) => {
    const s = createServer().listen(0, "127.0.0.1", () => { const p = s.address().port; s.close(() => ok(p)); });
    s.on("error", bad);
  });
}

async function waitTo(condition, ms, what) {
  const end = Date.now() + ms;
  let last = null;
  while (Date.now() < end) {
    try { const r = await condition(); if (r) return r; } catch (e) { last = e; }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`${what}: not reached after ${ms} ms${last ? ` (${last.message})` : ""}`);
}

async function api(method, path, token, json) {
  const r = await fetch(`${base}/api/v2${path}`, {
    method: method,
    headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(json ? { "Content-Type": "application/json" } : {}) },
    body: json ? JSON.stringify(json) : undefined,
    signal: AbortSignal.timeout(10000),
  });
  const text = await r.text();
  return { status: r.status, data: text ? JSON.parse(text) : null };
}

before(async () => {
  if (missing) { await browser?.close(); if (required) throw new Error(missing); return; }
  work = mkdtempSync(join(tmpdir(), "cinevia-accessibility-"));
  sourceDir = join(work, "movies");
  mkdirSync(join(sourceDir, "DVD"), { recursive: true });
  // two small files from the repo (fuzz data of the core, checked in): title list, title, play (MP4 with AAC also
  // plays in Chromium). The DVD parts need the generated test media (the test media script, not in the repo).
  const fuzz = join(repo, "CineviaCore/Tests/CineviaCoreTests/FuzzData");
  cpSync(join(fuzz, "small.mp4"), join(sourceDir, "Sample (2001).mp4"));
  cpSync(join(fuzz, "small.ts"), join(sourceDir, "Second Sample (2002).ts"));
  if (withDvd) {
    cpSync(join(repo, "check/test-media/dvd-pal-two-chapters"), join(sourceDir, "DVD/Chapter Sample (2003)"), { recursive: true });   // language-check: german-data (repo path)
    // DVD as a disc image (only then there is convert_video and "Enqueue" has a hit); hdiutil exists only on macOS
    execFileSync("hdiutil", ["makehybrid", "-quiet", "-iso", "-udf", "-default-volume-name", "IMAGESAMPLE", "-o",
      join(sourceDir, "DVD/Image Sample (2004).iso"), join(repo, "check/test-media/dvd-pal-subtitles")], { timeout: 60000 });   // language-check: german-data (repo path)
  }
  const port = await freePort();
  base = `http://127.0.0.1:${port}`;
  const log = openSync(join(work, "server.log"), "w");
  // started from the repo: /web/ comes from clients/reference-web (Web.folder)
  server = spawn(program, ["start", "--data", join(work, "data"), "--port", String(port), "--address", "127.0.0.1",
    "--without-tls", "--without-bonjour"], { cwd: repo, stdio: ["ignore", log, log] });
  await waitTo(async () => (await api("GET", "/server")).status === 200, 30000, "server responds");
});

after(async () => {
  await browser?.close().catch(() => {});
  if (server && server.exitCode === null) {
    server.kill("SIGTERM");
    await Promise.race([new Promise((r) => server.once("exit", r)), new Promise((r) => setTimeout(r, 5000))]);
    if (server.exitCode === null) server.kill("SIGKILL");
  }
  if (work) rmSync(work, { recursive: true, force: true });
});

// MARK: Checks in the browser

const AXE_RULES = ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa", "best-practice"];

/** axe-core on the current page; violations as lines "rule: target (text)". */
async function axe(page, what) {
  if (!(await page.evaluate(() => !!window.axe))) await page.addScriptTag({ content: axeSource });
  const v = await page.evaluate(async (tags) => {
    const r = await window.axe.run(document, { runOnly: { type: "tag", values: tags }, resultTypes: ["violations", "incomplete"] });
    return {
      violations: r.violations.flatMap((x) => x.nodes.map((n) => `${x.id} [${x.impact}]: ${n.target.join(" ")} - ${n.failureSummary.split("\n").slice(1, 2).join("").trim()}`)),
      incomplete: r.incomplete.map((x) => `${x.id} (${x.nodes.map((n) => `${n.target.join(" ")}: ${(n.any[0]?.message || "").slice(0, 90)}`).join("; ")})`),
      checked: r.passes.length,
    };
  }, AXE_RULES);
  if (show) console.log(`${Math.round(performance.now() / 1000)} s axe ${what}: ${v.checked} rules passed, ${v.violations.length} violations, unclear: ${v.incomplete.join(" ") || "-"}${v.violations.length ? `\n  ${v.violations.join("\n  ")}` : ""}`);
  return v.violations;
}

/** Light and dark (prefers-color-scheme): contrast depends on the color scheme. */
async function axeBothSchemes(page, what) {
  const v = await axe(page, `${what} light`);
  await page.emulateMedia({ colorScheme: "dark" });
  const d = (await axe(page, `${what} dark`)).filter((z) => z.startsWith("color-contrast")).map((z) => `dark: ${z}`);
  await page.emulateMedia({ colorScheme: "light" });
  return [...v, ...d];
}

/** Description of the focused element: place in the document, visible focus, hidden; marks it for `roleAndName`. */
function focusDescription() {
  document.querySelector("[data-pw-focus]")?.removeAttribute("data-pw-focus");
  const e = document.activeElement;
  if (!e || e === document.body || e === document.documentElement) return null;
  e.setAttribute("data-pw-focus", "");
  const all = Array.from(document.querySelectorAll("*"));
  const r = e.getBoundingClientRect();
  const s = getComputedStyle(e);
  const ring = (s.outlineStyle !== "none" && parseFloat(s.outlineWidth) >= 1) || (s.boxShadow && s.boxShadow !== "none");
  const hidden = e.closest("[hidden]");
  return {
    target: `${e.tagName.toLowerCase()}${e.id ? `#${e.id}` : ""}${e.getAttribute("href") ? `[href="${e.getAttribute("href")}"]` : ""}`,
    place: all.indexOf(e), visible: r.width > 0 && r.height > 0 && s.visibility !== "hidden",
    ring, focusVisible: e.matches(":focus-visible"),
    hidden: hidden ? `${hidden.tagName.toLowerCase()}${hidden.id ? `#${hidden.id}` : ""}` : null,
  };
}

/** Role and name as the browser gives them to assistive technology (accessibility tree, not textContent). */
async function roleAndName(page) {
  // <summary>: Chromium lists it as DisclosureTriangle, which ariaSnapshot does not name; the name is the text
  const summary = await page.evaluate(() => document.activeElement?.matches("summary") ? document.activeElement.textContent.trim() : null);
  if (summary !== null) return { role: "disclosure", name: summary };
  // 15 s instead of 2 s (server session 66): under CI load (31738) the read timed out, and the empty text became "without
  // name/role" for the static link #/server. An element without a name returns `- link` at once, the limit does not
  // change that; if reading still fails, the finding says so instead of reporting a missing name.
  let error = null;
  const s = await page.locator("[data-pw-focus]").ariaSnapshot({ timeout: 15000 }).catch((e) => { error = e; return ""; });
  if (error) return { role: null, name: "", notRead: String(error.message ?? error).split("\n")[0] };
  // first line: `- button "Name"`, YAML-quoted with ": " in the name: `- 'button "Cancel: job job-1"'`
  // (possibly followed by `: Text`)
  let z = s.split("\n")[0].replace(/^- /, "");
  const q = z.match(/^'((?:[^']|'')*)'/);
  z = q ? q[1].replace(/''/g, "'") : z.replace(/:( .*)?$/, "");
  const m = z.match(/^([a-z]+)(?: "(.*)")?/);
  if (!m && show) console.log(`ariaSnapshot not read: ${JSON.stringify(s.slice(0, 200))}`);
  return { role: m?.[1] ?? null, name: (m?.[2] ?? "").replace(/\\"/g, '"').trim() };
}

/**
 * Tab from the top until the focus leaves the page. Returns the targets in order and the findings: trap (not out after
 * at most 150 steps), invisible target, target without role or name, target inside an area with `hidden` (CSS with
 * `display` overrides `hidden`), no visible focus, a jump against document order; Shift+Tab must hit the same targets
 * backwards.
 */
async function keyboardRound(page, what) {
  // start point at the very top: an anchor with tabindex -1 before everything else, removed after the first Tab
  await page.evaluate(() => {
    window.getSelection()?.removeAllRanges();
    const a = document.createElement("span"); a.id = "pw-start"; a.tabIndex = -1; document.body.prepend(a); a.focus();
  });
  const visited = [], findings = [];
  let beyond = false;
  for (let i = 0; i < 150; i++) {
    await page.keyboard.press("Tab");
    if (i === 0) await page.evaluate(() => document.getElementById("pw-start")?.remove());
    const f = await page.evaluate(focusDescription);
    if (!f) { beyond = true; break; }
    if (visited.length && f.target === visited[0].target && f.place === visited[0].place) break;   // wrapped around (Chromium may start at the top again at the end)
    const previous = visited[visited.length - 1];
    if (previous && f.place === previous.place) continue;   // controls in the shadow DOM (video controls): one target
    Object.assign(f, await roleAndName(page));
    visited.push(f);
    if (i === 149) findings.push(`trap: still in the page after 150 tabs (${f.target})`);
  }
  if (!beyond && visited.length < 150) findings.push("Tab does not leave the page but starts at the top again");
  for (const [i, f] of visited.entries()) {
    if (!f.visible) findings.push(`invisible target: ${f.target}`);
    if (f.notRead) findings.push(`role and name not read: ${f.target} (${f.notRead})`);
    else {
      if (!f.name) findings.push(`without a name: ${f.target} (${f.role})`);
      if (!f.role || f.role === "generic") findings.push(`without a role: ${f.target}`);
    }
    if (f.hidden) findings.push(`reachable although inside ${f.hidden} with hidden: ${f.target}`);
    if (!f.ring || !f.focusVisible) findings.push(`focus not visible: ${f.target}`);
    if (i > 0 && f.place <= visited[i - 1].place) findings.push(`order: ${f.target} after ${visited[i - 1].target}`);
  }
  // backwards from the last target
  const back = [];
  if (visited.length > 1 && beyond) {
    // from outside the page: the first Shift+Tab lands on the last target
    for (let i = 0, steps = 0; i < visited.length && steps < 150; i++, steps++) {
      await page.keyboard.press("Shift+Tab");
      const f = await page.evaluate(focusDescription);
      if (!f) break;
      if (back[back.length - 1]?.place === f.place) { i--; continue; }   // still in the shadow DOM of the same target
      back.push(f);
    }
    const expected = visited.slice().reverse();
    if (back.map((f) => f.place).join() !== expected.map((f) => f.place).join()) {
      findings.push(`Shift+Tab differs: ${back.map((f) => f.target).join(" ")} instead of ${expected.map((f) => f.target).join(" ")}`);
    }
  }
  if (show) console.log(`Tab ${what}: ${visited.map((f) => `${f.target} ${f.role} "${f.name.slice(0, 40)}"`).join(" | ")}${findings.length ? `\n  ${findings.join("\n  ")}` : ""}`);
  return { targets: visited, findings };
}

async function showView(page, hash, view, ready, ms = 15000) {
  await page.evaluate((h) => { location.hash = h; }, hash);
  try {
    await page.waitForFunction((a) => window.referenceWeb?.state?.()?.view === a, view, { timeout: 10000 });
    if (ready) await page.waitForFunction(ready, null, { timeout: ms });
  } catch (e) { throw new Error(`${hash}: ${e.message.split("\n")[0]}`); }
  await page.waitForTimeout(300);
}

async function waitAccessible(page, view) {
  return page.evaluate(() => window.referenceWeb.accessibility()).then((z) => {
    assert.equal(z.view, view);
    return z;
  });
}

// MARK: Flow

/** Escaped text of `key` in `language` for a RegExp, without its trailing period. */
const said = (key, language = "en") => text(key, {}, language).replace(/\.$/, "").replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

test("Web client: every view without axe violations and operable with the keyboard", { skip: skip, timeout: 240000 }, async (t) => {
  const context = await browser.newContext({ locale: "en-GB", viewport: { width: 1280, height: 900 } });
  const page = await context.newPage();
  const consoleLog = [];
  page.on("pageerror", (e) => consoleLog.push(e.message));
  const all = {};

  // Setup: fresh server, the page leads there by itself
  await page.goto(`${base}/web/`);
  await page.waitForFunction(() => window.referenceWeb?.state?.()?.view === "setup", null, { timeout: 15000 });
  all["Setup (access)"] = { axe: await axeBothSchemes(page, "Setup"), tab: (await keyboardRound(page, "Setup")).findings };

  // Create the access with the keyboard only: focus into the name field, Enter submits, then the focus is on step 2
  await page.focus("#setup-name");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => !document.getElementById("setup-next").hidden, null, { timeout: 10000 });
  await t.test("Enter creates the access, focus on step 2, message read aloud", async () => {
    await page.waitForFunction(() => document.activeElement?.id === "setup-folder", null, { timeout: 5000 });
    await waitAccessible(page, "setup");
    // readAloud() empties the region and sets the text 50 ms later
    await page.waitForFunction((m) => new RegExp(m).test(document.getElementById("readAloud").textContent), said("setup.access_created"), { timeout: 3000 });
  });
  const token = await page.evaluate(() => JSON.parse(localStorage.getItem("reference-web.connection")).token);
  assert.ok(token?.startsWith("mh1_"));

  // Source via the API (the drives of this machine stay untouched), then wait until there are two titles
  const q = await api("POST", "/sources", token, { path: sourceDir });
  assert.ok(q.status === 201 || q.status === 200, `POST /sources: ${q.status} ${JSON.stringify(q.data)}`);
  let catalog = [];
  await waitTo(async () => {
    catalog = ((await api("GET", "/titles?limit=50", token)).data?.items ?? []).map((x) => x.title);
    return ["Sample", "Second Sample"].every((n) => catalog.includes(n));
  }, 60000, "Sample and Second Sample in the catalog").catch((e) => assert.fail(`${e.message}; catalog: ${catalog.join(", ")}`));
  await page.reload();
  await page.waitForFunction(() => window.referenceWeb?.state?.()?.view, null, { timeout: 15000 });
  await showView(page, "#/setup", "setup", () => document.querySelectorAll("#setup-drives li").length > 0, 90000);
  all["Setup (steps 2 to 4)"] = { axe: await axeBothSchemes(page, "Setup 2"), tab: (await keyboardRound(page, "Setup 2")).findings };

  // Title list
  await showView(page, "#/", "list", () => document.querySelectorAll("#titleList li button").length >= 2);
  all["Title list"] = { axe: await axeBothSchemes(page, "Title list"), tab: (await keyboardRound(page, "Title list")).findings };

  // Title: open it from the list with Enter
  await page.locator("#titleList li button", { hasText: "Sample (2001)" }).first().focus();   // MP4 with AAC: Chromium plays it
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => window.referenceWeb.state().view === "title" && document.getElementById("title-name").textContent.trim(), null, { timeout: 10000 });
  await page.waitForTimeout(300);
  await t.test("Enter on a title: focus on its heading", async () => {
    await page.waitForFunction(() => document.activeElement?.id === "title-name", null, { timeout: 5000 });
  });
  all.Title = { axe: await axeBothSchemes(page, "Title"), tab: (await keyboardRound(page, "Title")).findings };
  // Play with Enter: offer or player (Chromium has no HLS; whatever it shows must still be accessible)
  await page.focus("#play");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => !document.getElementById("player-section").hidden || !document.getElementById("offer").hidden
    || !document.getElementById("message").hidden, null, { timeout: 15000 });
  await page.waitForTimeout(1000);
  await t.test("Play without an offer for this browser: read aloud, focus stays on Play", async () => {
    if (!new RegExp(said("play.not")).test(await page.locator("#offer").innerText())) return;   // a browser that plays it
    await page.waitForFunction((m) => new RegExp(m).test(document.getElementById("readAloud").textContent), said("play.not"), { timeout: 3000 });
    assert.equal(await page.evaluate(() => document.activeElement?.id), "play");
  });
  if (show) console.log(`Play: ${JSON.stringify(await page.evaluate(() => { const z = window.referenceWeb.state(); return { offer: z.offer, message: z.message, video: z.video && { readyState: z.video.readyState, error: z.video.error }, player: !document.getElementById("player-section").hidden, offerText: document.getElementById("offer").innerText.slice(0, 300), title: z.title, browser: z.browser }; }))}`);
  all["Title (play)"] = { axe: await axeBothSchemes(page, "Title play"), tab: (await keyboardRound(page, "Title play")).findings };

  // Review (possible duplicates)
  await showView(page, "#/review", "check", () => document.getElementById("check-snapshot").textContent.trim());
  all.Review = { axe: await axeBothSchemes(page, "Review"), tab: (await keyboardRound(page, "Review")).findings };

  // Jobs
  await showView(page, "#/jobs", "jobs", () => document.querySelectorAll("#overview dt").length > 0);
  all.Jobs = { axe: await axeBothSchemes(page, "Jobs"), tab: (await keyboardRound(page, "Jobs")).findings };

  // Enqueue with the keyboard only (the DVD in the disc image can be converted): preview, Escape discards, Enqueue creates
  page.on("dialog", (d) => d.accept());   // "Create 1 convert_video job?": Enter confirms
  await t.test("Enqueue: preview with Enter, focus on Enqueue, Escape discards, Enqueue creates",
    { skip: withoutDvd }, async () => {
      const readAloud = (pattern) => page.waitForFunction((m) => new RegExp(m).test(document.getElementById("readAloud").textContent), pattern, { timeout: 5000 });
      await page.focus("#enqueue-preview");
      await page.keyboard.press("Enter");
      await page.waitForFunction(() => !document.getElementById("enqueue-result").hidden, null, { timeout: 10000 });
      const result = await page.evaluate(() => document.getElementById("enqueue-result").innerText);
      await page.waitForFunction(() => document.activeElement?.id === "enqueue-go", null, { timeout: 3000 })
        .catch(() => assert.fail(`focus not on "Enqueue"; preview: ${result}`));
      await readAloud("would be created");
      await page.keyboard.press("Escape");
      await page.waitForFunction(() => document.getElementById("enqueue-result").hidden && document.activeElement?.id === "enqueue-preview", null, { timeout: 5000 });
      await readAloud(said("common.preview_discarded"));
      await page.keyboard.press("Enter");
      await page.waitForFunction(() => document.activeElement?.id === "enqueue-go", null, { timeout: 10000 });
      await page.keyboard.press("Enter");
      await page.waitForFunction(() => document.querySelectorAll("#jobs li button").length > 0, null, { timeout: 10000 });
    });
  if (withDvd) all["Jobs (with a job)"] = { axe: await axeBothSchemes(page, "Jobs 2"), tab: (await keyboardRound(page, "Jobs 2")).findings };

  // Settings with backup
  await showView(page, "#/settings", "settings", () => document.querySelector("#form-settings .origin").textContent.trim());
  all.Settings = { axe: await axeBothSchemes(page, "Settings"), tab: (await keyboardRound(page, "Settings")).findings };
  await t.test("Save with Enter: message read aloud", async () => {
    await page.fill("#e-backup_daily", "04:15");
    await page.focus("#e-backup_daily");
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => /Saved|saved/.test(document.getElementById("readAloud").textContent + document.getElementById("readAloud-urgent").textContent), null, { timeout: 10000 });
  });

  // Server (status, progress with backup)
  await showView(page, "#/server", "server", () => document.querySelectorAll("#server-snapshot dt").length > 0);
  all.Server = { axe: await axeBothSchemes(page, "Server"), tab: (await keyboardRound(page, "Server")).findings };

  // Pairing (server session 86): a device requests, the page shows code, identifier and "Approve"; after that the hint
  // stands at the top of the other pages (the following checks see it too)
  await page.evaluate(() => fetch("/api/v2/pairing", { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ device_name: "Sample TV", device_kind: "tv", platform: "tvos" }) }));
  await showView(page, "#/pairing", "pairing", () => document.querySelectorAll("#pairing-list li button").length > 0);
  all.Pairing = { axe: await axeBothSchemes(page, "Pairing"), tab: (await keyboardRound(page, "Pairing")).findings };

  // Sources, then open a source with Enter, Escape closes it again
  await showView(page, "#/sources", "sources", () => document.querySelectorAll("#sources a").length > 0);
  all.Sources = { axe: await axeBothSchemes(page, "Sources"), tab: (await keyboardRound(page, "Sources")).findings };
  await page.focus("#sources a");
  const sourceRef = await page.evaluate(() => document.activeElement.id || document.activeElement.getAttribute("href"));
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => !document.getElementById("source").hidden && document.activeElement?.id === "source-name", null, { timeout: 10000 });
  await page.waitForTimeout(300);
  await page.click("#content-load");
  await page.waitForFunction(() => document.querySelectorAll("#content li").length > 0, null, { timeout: 10000 });
  all["Source (opened)"] = { axe: await axeBothSchemes(page, "Source"), tab: (await keyboardRound(page, "Source")).findings };
  // Scan with the keyboard after a file went missing and a sidecar without its file appeared; then the cleanup
  // preview (Enter, focus on "Clean up", Escape discards). Nothing is cleaned up.
  await t.test("Scan now with Enter: focus stays usable, result read aloud; cleanup preview discarded with Escape", async () => {
    rmSync(join(sourceDir, "Second Sample (2002).ts"));
    // the server writes no sidecars here (no metadata): a sidecar without its file (sidecar suffix .cinevia.json)
    writeFileSync(join(sourceDir, "Gone (2005).mkv.cinevia.json"), JSON.stringify({ file: { kind: "mkv", size: 2066053, paths: ["Gone (2005).mkv"] } }));
    await page.focus("#scan-go");
    await page.keyboard.press("Enter");
    const focusOnIngest = await page.evaluate(() => document.activeElement?.id || document.activeElement?.tagName);
    await page.waitForFunction(() => /Gone \(2005\)/.test(document.getElementById("orphaned").textContent), null, { timeout: 30000 })
      .catch(async () => assert.fail(`no orphaned sidecar: ${JSON.stringify(await page.evaluate(() => ({
        snapshot: document.getElementById("scan-snapshot").textContent, orphaned: document.getElementById("orphaned").innerText,
        source: document.getElementById("source-snapshot").textContent, message: document.getElementById("message").textContent })))}; folder: ${readdirSync(sourceDir).join(", ")}`));
    await page.waitForFunction((m) => new RegExp(m).test(document.getElementById("readAloud").textContent), said("ingest.end_done"), { timeout: 5000 });
    const focusAfterwards = await page.evaluate(() => document.activeElement?.id || document.activeElement?.tagName);
    assert.notEqual(focusOnIngest, "BODY", "focus falls to the start of the page during the scan");
    assert.notEqual(focusAfterwards, "BODY", "focus at the start of the page after the scan");
    await page.focus("#cleanup-preview");
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => document.activeElement?.id === "cleanup-go", null, { timeout: 10000 });
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => document.getElementById("cleanup-result").hidden && document.activeElement?.id === "cleanup-preview", null, { timeout: 5000 });
  });
  all["Source (orphaned sidecar)"] = { axe: await axeBothSchemes(page, "Source orphaned"), tab: (await keyboardRound(page, "Source orphaned")).findings };
  await t.test("Escape closes the source, focus back on its link", async () => {
    await page.focus("#content-filter");
    await page.focus("#scan-path");
    await page.keyboard.press("Escape");
    await page.waitForFunction(() => document.getElementById("source").hidden, null, { timeout: 5000 });
    // the list of sources reloads, then the focus is on the link of the closed source
    await page.waitForFunction((v) => (document.activeElement.id || document.activeElement.getAttribute("href")) === v, sourceRef, { timeout: 5000 })
      .catch(async () => assert.equal(await page.evaluate(() => document.activeElement.id || document.activeElement.getAttribute("href")), sourceRef));
  });

  // Navigation: Enter on "Jobs" among the sections leads to the heading of the view
  await t.test("Enter on a section: focus on its heading", async () => {
    await page.focus('#navigation a[href="#/jobs"]');
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => document.activeElement?.matches("#view-jobs h2"), null, { timeout: 5000 });
  });

  // Close details with Escape: pair in a fresh context (without a token)
  const foreign = await browser.newContext({ locale: "en-GB", viewport: { width: 1280, height: 900 } });
  const pair = await foreign.newPage();
  pair.on("pageerror", (e) => consoleLog.push(e.message));
  await pair.goto(`${base}/web/`);
  await pair.waitForFunction(() => window.referenceWeb?.state?.()?.view === "pair", null, { timeout: 15000 });
  all.Pair = { axe: await axeBothSchemes(pair, "Pair"), tab: (await keyboardRound(pair, "Pair")).findings };
  await t.test("Escape closes open details, focus on their summary", async () => {
    await pair.focus(".manualToken summary");
    await pair.keyboard.press("Enter");
    await pair.waitForFunction(() => document.querySelector(".manualToken").open, null, { timeout: 3000 });
    await pair.keyboard.press("Tab");
    await pair.keyboard.press("Escape");
    await pair.waitForFunction(() => !document.querySelector(".manualToken").open && document.activeElement?.matches(".manualToken summary"), null, { timeout: 3000 });
  });
  await foreign.close();

  // German (server session 55, list 55 item 4): the same views with language de from the browser, signed in as above
  // (localStorage taken over); then the switch to English, the choice survives a reload.
  const german = await browser.newContext({ locale: "de-DE", viewport: { width: 1280, height: 900 }, storageState: await context.storageState() });
  const dePage = await german.newPage();
  dePage.on("pageerror", (e) => consoleLog.push(e.message));
  await dePage.goto(`${base}/web/`);
  await dePage.waitForFunction(() => window.referenceWeb?.state?.()?.view, null, { timeout: 15000 });
  await t.test("German: language from the browser, page and sections in German", async () => {
    assert.equal(await dePage.evaluate(() => document.documentElement.lang), "de");
    assert.equal(await dePage.locator('#navigation a[href="#/jobs"]').innerText(), text("nav.jobs", {}, "de"));
    assert.equal(await dePage.evaluate(() => window.referenceWeb.state().language.active), "de");
  });
  for (const [hash, view, name, ready] of [
    ["#/", "list", "Title list", () => document.querySelectorAll("#titleList li button").length >= 1],
    ["#/review", "check", "Review", () => document.getElementById("check-snapshot").textContent.trim()],
    ["#/jobs", "jobs", "Jobs", () => document.querySelectorAll("#overview dt").length > 0],
    ["#/settings", "settings", "Settings", () => document.querySelector("#form-settings .origin").textContent.trim()],
    ["#/server", "server", "Server", () => document.querySelectorAll("#server-snapshot dt").length > 0],
    ["#/sources", "sources", "Sources", () => document.querySelectorAll("#sources a").length > 0],
    ["#/setup", "setup", "Setup", () => document.querySelectorAll("#setup-drives li").length > 0],
    ["#/pairing", "pairing", "Pairing", () => document.querySelectorAll("#pairing-list li").length > 0],
  ]) {
    await showView(dePage, hash, view, ready, view === "setup" ? 90000 : 15000);
    all[`${name} (de)`] = { axe: await axeBothSchemes(dePage, `${name} de`), tab: (await keyboardRound(dePage, `${name} de`)).findings };
  }
  await showView(dePage, "#/", "list", () => document.querySelectorAll("#titleList li button").length >= 1);
  await dePage.locator("#titleList li button", { hasText: "Sample (2001)" }).first().focus();
  await dePage.keyboard.press("Enter");
  await dePage.waitForFunction(() => window.referenceWeb.state().view === "title" && document.getElementById("title-name").textContent.trim(), null, { timeout: 10000 });
  await dePage.waitForTimeout(300);
  all["Title (de)"] = { axe: await axeBothSchemes(dePage, "Title de"), tab: (await keyboardRound(dePage, "Title de")).findings };
  await t.test("Switch: English selected, read aloud, focus stays; still English after a reload", async () => {
    await dePage.focus("#language");
    await dePage.selectOption("#language", "en");
    await dePage.waitForFunction(() => document.documentElement.lang === "en", null, { timeout: 5000 });
    await dePage.waitForFunction((m) => new RegExp(m).test(document.getElementById("readAloud").textContent), said("header.language_switched"), { timeout: 3000 });
    assert.equal(await dePage.evaluate(() => document.activeElement?.id), "language");
    assert.equal(await dePage.locator('#navigation a[href="#/jobs"]').innerText(), text("nav.jobs", {}, "en"));
    await dePage.reload();
    await dePage.waitForFunction(() => window.referenceWeb?.state?.()?.view, null, { timeout: 15000 });
    assert.equal(await dePage.evaluate(() => document.documentElement.lang), "en");
    assert.equal(await dePage.evaluate(() => window.referenceWeb.state().language.selected), "en");
  });
  await german.close();

  // Pair in German (fresh context without a token)
  const foreignDe = await browser.newContext({ locale: "de-AT", viewport: { width: 1280, height: 900 } });
  const pairDe = await foreignDe.newPage();
  pairDe.on("pageerror", (e) => consoleLog.push(e.message));
  await pairDe.goto(`${base}/web/`);
  await pairDe.waitForFunction(() => window.referenceWeb?.state?.()?.view === "pair", null, { timeout: 15000 });
  assert.equal(await pairDe.evaluate(() => document.documentElement.lang), "de");
  all["Pair (de)"] = { axe: await axeBothSchemes(pairDe, "Pair de"), tab: (await keyboardRound(pairDe, "Pair de")).findings };
  await foreignDe.close();
  await context.close();

  const findings = Object.entries(all).flatMap(([what, b]) => [...b.axe.map((z) => `${what}: ${z}`), ...b.tab.map((z) => `${what}: ${z}`)]);
  assert.deepEqual(findings, [], `findings:\n${findings.join("\n")}`);
  assert.deepEqual(consoleLog, [], "errors in the page script");
});
