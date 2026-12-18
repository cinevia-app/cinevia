// Use without a mouse and with a screen reader (server session 43): node --test test/*.test.mjs (Node 20+, no packages)
//
// Part 1: core/keyboard.js (Escape, focus, reading aloud with throttling, button names).
// Part 2: guards over index.html and app.js. There is no DOM here; what can be checked without a browser is here
// (every field has a name, every view a focusable heading, clicks only on buttons and links, no positive tabindex,
// live regions present). The real focus is checked by the flow test in the browser (test/safari.js).
import { test } from "node:test";
import assert from "node:assert/strict";
import { setLanguage } from "../core/language.js";
setLanguage("en");   // the expectations here are English; German in test/language.test.mjs
import { readFileSync } from "node:fs";

import { escapeTarget, focusTarget, focusChange, Announcer, restartAnnouncement, newPairings, codeSpoken, buttonName } from "../core/keyboard.js";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");

// MARK: core/keyboard.js

test("Escape closes from the inside out", () => {
  assert.equal(escapeTarget({}), null);
  assert.equal(escapeTarget({ field: true, details: true, source: "qu-1" }), null);   // search field, select: belongs to the field
  assert.deepEqual(escapeTarget({ details: true, preview: "enqueue", source: "qu-1" }), { close: "details", focus: "summary" });
  assert.deepEqual(escapeTarget({ preview: "enqueue" }), { close: "enqueue-result", focus: "enqueue-preview" });
  assert.deepEqual(escapeTarget({ preview: "cleanup", source: "qu-1" }), { close: "cleanup-result", focus: "cleanup-preview" });
  assert.deepEqual(escapeTarget({ source: "qu-mediathek" }), { close: "source", focus: "qu-mediathek" });
  // every focus target exists in index.html
  for (const id of ["enqueue-preview", "cleanup-preview"]) assert.match(html, new RegExp(`id="${id}"`), id);
});

test("focus jumps only when the view changes", () => {
  assert.equal(focusTarget("jobs"), "view-jobs");
  assert.equal(focusTarget(null), null);
  assert.equal(focusChange("list", "title"), true);
  assert.equal(focusChange(undefined, "connect"), true);
  assert.equal(focusChange("list", "list"), false);   // redraw while typing in the search
  assert.equal(focusChange("list", null), false);
});

test("announcer: same text not twice, states throttled, state change at once", () => {
  const a = new Announcer({ equalSeconds: 2, intervalSeconds: 15 });
  assert.equal(a.say("Saved.", 100), "Saved.");
  assert.equal(a.say("Saved.", 101), null);
  assert.equal(a.say("Saved.", 102.5), "Saved.");
  assert.equal(a.say("  ", 103), null);
  assert.equal(a.say(null, 103), null);
  // scan: a new state every second, read aloud every 15 s
  const said = [];
  for (let t = 0; t <= 40; t++) {
    const x = a.snapshot("scan-job-1", "running", `Scan: ${t * 10} of 400 files`, 1000 + t);
    if (x) said.push(t);
  }
  assert.deepEqual(said, [0, 15, 30]);
  // done: at once, even within the 15 s
  assert.equal(a.snapshot("scan-job-1", "done", "Scan done", 1041), "Scan done");
  // same state and same text: never again, even after a long time
  assert.equal(a.snapshot("scan-job-1", "done", "Scan done", 2000), null);
  // another key counts on its own
  assert.equal(a.snapshot("update", "running/load", "Update: downloading", 1042), "Update: downloading");
  a.forget("update");
  assert.equal(a.snapshot("update", "running/load", "Update: downloading", 1050), "Update: downloading");
});

test("restart: read aloud when it appears, at 10 s left and at the end, not every second", () => {
  const text = (r) => `Server restarts in ${r} s`;
  const said = [];
  let previous = null;
  for (const rest of [30, 29, 28, 15, 11, 10, 9, 5, 1, 0, null]) {
    const x = restartAnnouncement(previous, rest, rest == null ? null : text(rest));
    if (x) said.push(x);
    previous = rest;
  }
  assert.deepEqual(said, ["Server restarts in 30 s", "Server restarts in 10 s", "The server is reachable again."]);
  // short announcement (10 s without a stream): once when it appears
  assert.equal(restartAnnouncement(null, 10, text(10)), text(10));
  assert.equal(restartAnnouncement(10, 9, text(9)), null);
  assert.equal(restartAnnouncement(null, null, null), null);
});

test("pairings: read only new ones aloud, code in groups of three", () => {
  const list = [{ id: "pair-1", code: "381204" }, { id: "pair-2", code: "000111" }];
  assert.deepEqual(newPairings([], list).map((k) => k.id), ["pair-1", "pair-2"]);
  assert.deepEqual(newPairings(["pair-1"], list).map((k) => k.id), ["pair-2"]);
  assert.deepEqual(newPairings(["pair-1", "pair-2"], list), []);
  assert.deepEqual(newPairings(null, [null, { code: "1" }]), []);
  assert.equal(codeSpoken("381204"), "381 204");
  assert.equal(codeSpoken("381 204"), "381 204");
  assert.equal(codeSpoken("12"), "12");
});

test("button names with context", () => {
  assert.equal(buttonName("job", "Retry", { id: "job-12", kind: "convert_video", title_id: "tit-7" }),
    "Retry: job job-12 (convert_video, tit-7)");
  assert.equal(buttonName("job", "Cancel", { id: "job-3" }), "Cancel: job job-3");
  assert.equal(buttonName("group", "Merge", { title: [{ id: "tit-1", title: "Alien" }, { id: "tit-2" }] }),
    "Merge: Alien and tit-2");
  assert.equal(buttonName("other", "OK"), "OK");
});

// MARK: guards over index.html and app.js

test("every input field in index.html has a name (label for, enclosing label or aria-label)", () => {
  const forWhat = new Set([...html.matchAll(/<label[^>]*\sfor="([^"]+)"/g)].map((m) => m[1]));
  const without = [];
  for (const m of html.matchAll(/<(input|select|textarea)\b([^>]*)>/g)) {
    const attrs = m[2];
    const id = attrs.match(/\sid="([^"]+)"/)?.[1];
    if (/type="(hidden|submit|button)"/.test(attrs)) continue;
    if (/aria-label(ledby)?="/.test(attrs)) continue;
    if (id && forWhat.has(id)) continue;
    // enclosed by <label>: the last <label> before the field is not closed yet
    const earlier = html.slice(0, m.index);
    if (earlier.lastIndexOf("<label") > earlier.lastIndexOf("</label>")) continue;
    without.push(id || attrs.trim());
  }
  assert.deepEqual(without, []);
});

test("every view has a heading the focus can jump to", () => {
  const views = [...html.matchAll(/<section id="(view-[a-z]+)"/g)].map((m) => m[1]);
  assert.ok(views.length >= 10, `only ${views.length} views`);
  for (const id of views) {
    const section = html.slice(html.indexOf(`<section id="${id}"`), html.indexOf("</section>", html.indexOf(`<section id="${id}"`)));
    assert.match(section, /<h2 tabindex="-1"/, `${id}: h2 without tabindex="-1"`);
  }
});

test("clicks only on buttons and links (Enter and Space then work by themselves)", () => {
  // el("div"|"span"|"li"|..., { onclick }) would not be reachable with the keyboard
  const wrong = [...app.matchAll(/el\("(div|span|li|p|dd|dt|td|tr|img|h[1-6]|ul|ol)",\s*\{[^}]*\bonclick:/g)].map((m) => m[1]);
  assert.deepEqual(wrong, []);
  // in index.html no onclick and no role "button" on a non-button
  assert.doesNotMatch(html, /\sonclick=/);
  assert.doesNotMatch(html, /<(div|span|li|p)\b[^>]*role="button"/);
  // addEventListener("click") only on elements that are buttons in index.html
  const buttons = new Set([...html.matchAll(/<button\b[^>]*\sid="([^"]+)"/g)].map((m) => m[1]));
  const clicked = [...app.matchAll(/\$\("([^"]+)"\)\.addEventListener\("click"/g)].map((m) => m[1]);
  assert.ok(clicked.length > 10);
  assert.deepEqual(clicked.filter((id) => !buttons.has(id)), []);
});

test("no positive tabindex (the order follows the document)", () => {
  assert.doesNotMatch(html, /tabindex="[1-9]/);
  assert.doesNotMatch(app, /tabIndex\s*=\s*[1-9]|tabindex["']?\s*[:,]\s*["']?[1-9]/);
});

test("live regions: two for reading aloud, the visible notices do not read aloud themselves", () => {
  assert.match(html, /<div id="readAloud" class="only-readAloud" role="status" aria-live="polite"/);
  assert.match(html, /<div id="readAloud-urgent" class="only-readAloud" role="alert" aria-live="assertive"/);
  // the restart notice counts every second: as a live region VoiceOver would read it every second
  assert.doesNotMatch(html, /id="restart-hint"[^>]*role=/);
  assert.match(html, /id="scan-snapshot"[^>]*aria-live="off"/);
  // report() reads aloud, errors urgently
  assert.match(app, /if \(text\) say\(text, \{ urgent: kind === "error" \}\);/);
  // the regions are never hidden (otherwise VoiceOver reads nothing)
  assert.doesNotMatch(app, /\$\("readAloud(-urgent)?"\)\.hidden/);
});

test("skip to content and Escape are wired", () => {
  assert.match(html, /<a class="jump" href="#main-content" data-t="page.skip">Skip to content<\/a>/);
  assert.match(html, /<main id="main-content" tabindex="-1">/);
  assert.match(app, /document\.addEventListener\("keydown", onEscape\)/);
  assert.match(app, /window\.referenceWeb = \{ state: stateForTests, accessibility \}/);
});

test("buttons repeated in every row carry their own name", () => {
  // since server session 55 the text comes from core/texts.js (tx("jobs.retry"))
  for (const word of ["jobs.retry", "jobs.cancel"]) {
    const lines = app.split("\n").filter((z) => z.includes(`}, tx("${word}")))`));
    assert.ok(lines.length > 0, word);
    // the line before or the line itself sets aria-label through buttonName
    for (const z of lines) {
      const i = app.split("\n").indexOf(z);
      assert.match(app.split("\n").slice(i - 1, i + 1).join("\n"), /"aria-label": buttonName\("job"/, word);
    }
  }
  assert.match(app, /"aria-label": buttonName\("group", text, group\)/);
});

test("every id in index.html only once (otherwise $(id) hits the wrong element)", () => {
  // found in server session 43: <main id="content"> next to <ul id="content"> (files of the source); "Show" emptied main
  const ids = [...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]);
  const duplicate = ids.filter((id, i) => ids.indexOf(id) !== i);
  assert.deepEqual(duplicate, []);
});

// Server session 45: announceStatus passed the text from announcer.snapshot to say(), which passed it to the announcer a
// second time; it took it for a duplicate (same text within 2 s) and dropped it. So no running state was read aloud.
test("guard: a state passed by the announcer goes straight to the live region, not through say() again", () => {
  const app = readFileSync(new URL("../app.js", import.meta.url), "utf8");
  const announceStatus = app.slice(app.indexOf("function announceStatus("), app.indexOf("\n}\n", app.indexOf("function announceStatus(")));
  assert.match(announceStatus, /announcer\.snapshot\(/);
  assert.doesNotMatch(announceStatus.replace(/\/\/.*$/gm, ""), /\bsay\(/);
  // and the behavior that caused the bug: the same text again right away is dropped
  const a = new Announcer();
  const t = a.snapshot("x", "running", "Scan running", 100);
  assert.equal(t, "Scan running");
  assert.equal(a.say(t, 100.1), null);
});
