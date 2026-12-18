// Flow test in a real browser, without WebDriver: operates index.html in an iframe (same origin) and
// reports numbers to the development server. Call:
//   python3 tools/dev-server.py --server ... --pin ... --pairing-log LOG --test-report REPORT
//   open -a Safari "http://127.0.0.1:8000/test/safari.html?title=tit-235&direct=https://192.168.178.148:48443"
// The pairing code comes via GET /_test/code from the mirrored server log.

import { t } from "../core/language.js";

const q = new URLSearchParams(location.search);
const TITLE = q.get("title") || "tit-235";
const DIRECT = q.get("direct");          // server address for the direct attempt (CORS, certificate)
const SEARCH = q.get("search") || "matrix";
const JUMP = Number(q.get("jump") || 600);

const frame = document.getElementById("app");
const protocol = document.getElementById("protocol");
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
const w = () => frame.contentWindow;
const d = () => frame.contentDocument;
const $ = (id) => d().getElementById(id);
const state = () => w().referenceWeb?.state?.() ?? null;

async function reports(step, data = {}) {
  const line = { time: new Date().toISOString(), step, ua: navigator.userAgent, ...data };
  protocol.textContent += `${step}: ${JSON.stringify(data).slice(0, 300)}\n`;
  try {
    await fetch("/_test/report", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(line) });
  } catch { /* display only */ }
}

async function waitFor(condition, ms = 15000, tick = 250) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    try { const r = condition(); if (r) return r; } catch { /* frame is loading */ }
    await pause(tick);
  }
  return null;
}

async function loadApp() {
  frame.src = "../index.html";
  await new Promise((r) => frame.addEventListener("load", r, { once: true }));
  return waitFor(() => state());
}

function errorImage(e) { return { name: e?.name, text: String(e?.message || e) }; }

async function directAttempt() {
  if (!DIRECT) return;
  const r = {};
  try {
    const a = await fetch(`${DIRECT}/api/v2/server`, { mode: "cors" });
    r.server = { status: a.status, acao: a.headers.get("access-control-allow-origin") };
  } catch (e) { r.server = { error: errorImage(e) }; }
  try {
    const a = await fetch(`${DIRECT}/api/v2/titles?limit=1`, { headers: { Authorization: "Bearer invalid" } });
    r.titleWithHeaders = { status: a.status };
  } catch (e) { r.titleWithHeaders = { error: errorImage(e) }; }
  // An image loads without CORS; if it fails, the certificate or the address is the cause.
  r.image = await new Promise((done) => {
    const i = new Image();
    const t = setTimeout(() => done("timeout"), 8000);
    i.onload = () => { clearTimeout(t); done("loaded"); };
    i.onerror = () => { clearTimeout(t); done("error"); };
    i.src = `${DIRECT}/api/v2/server?image=${Date.now()}`;
  });
  await reports("direct", r);
}

async function directVideo(url) {
  // The same HLS address (with access) directly from the server instead of via the proxy.
  if (!DIRECT || !url) return;
  const v = document.createElement("video");
  v.muted = true;
  v.src = DIRECT + url;
  document.body.append(v);
  v.play().catch(() => {});
  await waitFor(() => v.readyState >= 2 || v.error, 15000);
  await reports("direct-video", { readyState: v.readyState, error: v.error ? { code: v.error.code, text: v.error.message } : null, currentTime: v.currentTime });
  v.removeAttribute("src");
  v.load();
  v.remove();
}

/** Press Escape in the frame (on the focused element, like the key). */
function escape() {
  const target = d().activeElement || d().body;
  target.dispatchEvent(new (w().KeyboardEvent)("keydown", { key: "Escape", bubbles: true, cancelable: true }));
}

async function keyboardRound() {
  for (const [hash, view] of [["#/jobs", "jobs"], ["#/settings", "settings"], ["#/sources", "sources"],
    ["#/server", "server"], ["#/setup", "setup"], ["#/", "list"]]) {
    w().location.hash = hash;
    await waitFor(() => state()?.view === view);
    await pause(800);
    const z = w().referenceWeb.accessibility();
    await reports("keyboard", { view, focus: z.focus, focusText: z.focusText, operable: z.operable, withoutName: z.withoutName,
      positiveTabindex: z.positiveTabindex, ok: z.focusInView && /^h2/.test(z.focus || "") && !z.withoutName.length && !z.positiveTabindex });
  }
  // Open a source: focus on its name; Escape: closed, focus back on its link
  w().location.hash = "#/sources";
  const reference = await waitFor(() => d().querySelector("#sources a[href^='#/sources/']"));
  if (!reference) return reports("keyboard-escape", { ok: false, reason: "no source" });
  w().location.hash = reference.getAttribute("href");
  await waitFor(() => !$("source").hidden && state()?.source);
  await pause(500);
  const opened = w().referenceWeb.accessibility();
  escape();
  const closed = await waitFor(() => $("source").hidden && d().activeElement?.tagName === "A" && d().activeElement);
  await reports("keyboard-escape", { openFocus: opened.focus, withoutName: opened.withoutName, focusTarget: closed?.getAttribute("href") ?? null,
    ok: opened.focus === "h3#source-name" && !opened.withoutName.length && closed?.getAttribute("href") === reference.getAttribute("href") });
  // Escape with nothing open: nothing happens (the view stays)
  escape();
  await pause(300);
  await reports("keyboard-escape-empty", { view: state()?.view, ok: state()?.view === "sources" });
  w().location.hash = "#/";
  await waitFor(() => state()?.view === "list");
}

async function flow() {
  await reports("start", { title: TITLE, direct: DIRECT, hls: document.createElement("video").canPlayType("application/vnd.apple.mpegurl") });
  await directAttempt();

  // 1. Connect (same origin: empty address)
  // First revoke the token of an aborted earlier run (K5), then forget it.
  const old = JSON.parse(localStorage.getItem("reference-web.connection") || "null");
  if (old?.tokenId) {
    const r = await fetch(`/api/v2/tokens/${encodeURIComponent(old.tokenId)}`, { method: "DELETE", headers: { Authorization: `Bearer ${old.token}` } }).catch(() => null);
    await reports("leadIn-unpaired", { tokenId: old.tokenId, status: r?.status ?? null });
  }
  localStorage.removeItem("reference-web.connection");
  await loadApp();
  $("address").value = "";
  $("form-connect").requestSubmit();
  const k = await waitFor(() => state()?.view === "pair" && state());
  await reports("connected", { view: k?.view, server: k?.server, message: k?.message });
  if (!k) return reports("cancel", { reason: "no pairing view", state: state() });

  // 2. Pair with a code
  $("deviceName").value = "Reference web (flow test)";
  $("form-request").requestSubmit();
  const p = await waitFor(() => state()?.pairing?.id && state().pairing);
  if (!p) return reports("cancel", { reason: "no pairing", state: state() });
  let code = null;
  for (const end = Date.now() + 30000; !code && Date.now() < end; await pause(500)) {
    const r = await fetch(`/_test/code?id=${encodeURIComponent(p.id)}`);
    if (r.ok) code = (await r.json()).code;
  }
  await reports("pairing", { pairing: p.id, codeFound: !!code });
  if (!code) return reports("cancel", { reason: "code not in the log" });
  $("code").value = code;
  $("form-confirm").requestSubmit();
  const l = await waitFor(() => state()?.view === "list" && state().list.count > 0 && state());
  await reports("paired", { paired: l?.paired, list: l?.list, browser: l?.browser, message: l?.message });
  if (!l) return reports("cancel", { state: state() });

  // 2b. Without a mouse (server session 43): every admin view; the focus must be on its heading, every operable
  // element must have a name, no positive tabindex; Escape closes the source
  await keyboardRound();

  // 3. List: cursor and search
  if (l.list.next) {
    const before = l.list.count;
    $("more").click();
    const n = await waitFor(() => state().list.count > before && state().list);
    await reports("further", { before, after: n?.count, total: n?.total, next: n?.next });
  }
  $("search").value = SEARCH;
  $("search").dispatchEvent(new Event("input", { bubbles: true }));
  const s = await waitFor(() => state().list.search === SEARCH && state().list);
  await pause(800);
  const first = Array.from(d().querySelectorAll("#titleList .name")).slice(0, 3).map((x) => x.textContent);
  await reports("search", { search: SEARCH, count: state().list.count, total: state().list.total, first, ok: !!s });

  // 4. Title
  w().location.hash = `#/title/${encodeURIComponent(TITLE)}`;
  const t = await waitFor(() => state()?.view === "title" && d().querySelectorAll("#variants tbody tr").length > 0 && state());
  await reports("title", { title: t?.title, variants: d().querySelectorAll("#variants tbody tr").length,
    header: d().getElementById("title-name").textContent, line: d().getElementById("title-line").textContent, message: t?.message });

  // 5. Negotiation and playback
  $("video").muted = true;
  $("play").click();
  const a = await waitFor(() => state().offers !== null && state(), 20000);
  await reports("negotiate", { offer: a?.offer, offers: a?.offers, text: d().getElementById("offer").textContent.slice(0, 600) });
  if (!a?.offer) return reports("cancel", { reason: "no playable offer", state: state() });
  const playing = await waitFor(() => { const v = state().video; return v.readyState >= 3 && v.currentTime > 2 && state(); }, 60000, 500);
  await reports("playback", { video: (playing || state()).video, chapters: state().chapters,
    chapterHint: d().getElementById("chapters-hint").textContent, audioSelection: d().getElementById("audioTrack").options.length });

  // 6. Switch the audio track (W8) if there are several
  const audio = state().video.audio || [];
  if (audio.length > 1) {
    const target = audio.findIndex((x) => !x.enabled);
    $("audioTrack").value = String(target);
    $("audioTrack").dispatchEvent(new Event("change", { bubbles: true }));
    const t0 = state().video.currentTime;
    await pause(4000);
    const after = state().video;
    await reports("audioTrack", { target, audio: after.audio, before: t0, after: after.currentTime, error: after.error });
  }

  // 6b. Image subtitles from the server (W6): automatic choice, every image track once, placement as numbers
  const bt = await waitFor(() => state().imageSubs.file_id && state().imageSubs, 15000);
  await reports("imageSubs-auto", { tracks: bt?.tracks, track: bt?.track, auto: bt?.auto, snapshot: bt?.snapshot,
    options: Array.from(d().getElementById("subtitles").options).map((o) => o.value) });
  for (const track of bt?.tracks || []) {
    $("subtitles").value = `b:${track}`;
    $("subtitles").dispatchEvent(new Event("change", { bubbles: true }));
    const ready = await waitFor(() => state().imageSubs.track === track && ["ready", "error"].includes(state().imageSubs.snapshot) && state().imageSubs, 120000, 500);
    if (!ready || ready.snapshot !== "ready") {
      await reports("imageSubs", { track, ok: false, snapshot: ready?.snapshot, text: d().getElementById("imageSubs-snapshot").textContent });
      continue;
    }
    $("video").pause();
    $("video").currentTime = ready.earliest + 0.3;
    const seen = await waitFor(() => state().imageSubs.visible.length > 0 && state(), 15000, 250);
    const b = (seen || state()).imageSubs;
    const inner = b.visible.every((r) => r.x >= 0 && r.y >= 0 && r.x + r.width <= b.layer.width + 1 && r.y + r.height <= b.layer.height + 1);
    await reports("imageSubs", { track, ok: !!seen && inner, items: b.items, resolution: b.resolution, earliest: b.earliest,
      time: state().video.currentTime, visible: b.visible, layer: b.layer, video: [state().video.videoWidth, state().video.videoHeight],
      requested: b.requested, in_flight: b.in_flight });
  }
  if (bt?.tracks?.length) {
    $("subtitles").value = "";
    $("subtitles").dispatchEvent(new Event("change", { bubbles: true }));
    await pause(500);
    await reports("imageSubs-off", { track: state().imageSubs.track, visible: state().imageSubs.visible.length,
      children: d().getElementById("imageSubs").children.length });
    $("video").play().catch(() => {});
  }

  // 6c. Subtitle group in HLS (server session 40): default, show every text track once, then off and remembered
  const group = await waitFor(() => (state().video.text || []).some((t) => ["subtitles", "captions", "forced"].includes(t.kind)) && state(), 10000);
  const sel = d().getElementById("subtitles");
  await reports("textTracks-default", { text: (group || state()).video.text, textChoice: state().textChoice,
    options: Array.from(sel.options).map((o) => [o.value, o.textContent]), watchlisted: localStorage.getItem("reference-web.subtitles") });
  for (const o of Array.from(sel.options).filter((x) => /^\d+$/.test(x.value))) {
    sel.value = o.value;
    sel.dispatchEvent(new Event("change", { bubbles: true }));
    await pause(300);
    const text = state().video.text;
    await reports("textTrack", { value: o.value, name: o.textContent, shows: text.filter((t) => t.mode === "showing").map((t) => t.label),
      ok: text[Number(o.value)]?.mode === "showing" && text.filter((t) => t.mode === "showing").length === 1, watchlisted: localStorage.getItem("reference-web.subtitles") });
  }
  if (Array.from(sel.options).some((x) => /^\d+$/.test(x.value))) {
    sel.value = "";
    sel.dispatchEvent(new Event("change", { bubbles: true }));
    await pause(300);
    await reports("textTrack-off", { shows: state().video.text.filter((t) => t.mode === "showing").length, textChoice: state().textChoice,
      watchlisted: localStorage.getItem("reference-web.subtitles") });
  }

  // 7. Jump and pause, progress
  $("video").currentTime = JUMP;
  const g = await waitFor(() => { const v = state().video; return Math.abs(v.currentTime - JUMP) < 30 && v.readyState >= 3 && state(); }, 30000, 500);
  await pause(2500);
  $("video").pause();
  await pause(2000);
  await reports("jump", { nominal: JUMP, actual: state().video.currentTime, ok: !!g, progress: state().progress,
    display: d().getElementById("progress-snapshot").textContent });

  // Directly from the server instead of via the proxy (certificate), with the access URL of this offer
  await directVideo(w().document.getElementById("video").getAttribute("src"));

  // 8. Reload: token from localStorage, resume hint
  // A new query forces a real reload (only the # part would be a navigation without load).
  frame.src = `../index.html?fresh=${Date.now()}#/title/${encodeURIComponent(TITLE)}`;
  await new Promise((r) => frame.addEventListener("load", r, { once: true }));
  const n = await waitFor(() => state()?.view === "title" && d().getElementById("resume-hint").textContent.startsWith(t("title.resume_on").split("{")[0]) && state(), 15000);
  await reports("new-loaded", { view: state()?.view, paired: state()?.paired, hint: d().getElementById("resume-hint").textContent, ok: !!n });

  // 9. Clean up: delete the progress of this test, then unpair (K5)
  try {
    const saved = JSON.parse(localStorage.getItem("reference-web.connection") || "null");
    const r = await fetch(`/api/v2/progress/${encodeURIComponent(TITLE)}`, { method: "DELETE", headers: { Authorization: `Bearer ${saved?.token}` } });
    await reports("progress-deleted", { status: r.status });
  } catch (e) { await reports("progress-deleted", { error: errorImage(e) }); }
  $("unpair").click();
  const e = await waitFor(() => state()?.view === "pair" && !state().paired && state());
  await reports("unpaired", { ok: !!e, saved: localStorage.getItem("reference-web.connection") !== null });
  await reports("end", {});
}

flow()
  .catch((e) => reports("exception", { error: errorImage(e), stack: String(e?.stack || "").slice(0, 500) }))
  .finally(async () => {
    // Do not stay paired after an abort (K5).
    if (state()?.paired) {
      $("unpair").click();
      const e = await waitFor(() => !state().paired);
      await reports("cleanedUp", { unpaired: !!e });
    }
  });
