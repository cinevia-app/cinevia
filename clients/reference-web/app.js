// UI of the reference client. The protocol logic is in core/; only the DOM here.
// Server data reaches the document only via textContent (no innerHTML).

import { Connection, ProtocolError, ConnectionError, normalizeAddress } from "./core/connection.js";
import { loadProfiles, profileText, switchProfile } from "./core/profiles.js";
import { requestPairing, confirmPairing, unpair, titlesPage, title as fetchTitle, getGenres as fetchGenres, genreSelection, metadataLines, posterDisplay, getChapters as fetchChapters,
  getProgress, isOnWatchlist, addToWatchlist, removeFromWatchlist, getReviewList, decideDuplicates, candidateLines, getOffset, offsetText, matchHint } from "./core/catalog.js";
import { getBrowserCapabilities, getBrowserLanguages } from "./core/capabilities.js";
import { negotiate, chooseOffer, explainRejection, bestTrack } from "./core/negotiate.js";
import { ProgressReporter } from "./core/progress.js";
import { imageTracksForPlayback, awaitSchedule, forcedTrack, trackText, contentRect, placement, ImageLoader, subtitleTracks } from "./core/subtitles.js";
import { fieldText } from "./core/messages.js";
import { t as tx, decimal, language, setLanguage, LANGUAGES, locale } from "./core/language.js";
import { loadConnection, saveConnection, forgetConnection, loadSubtitleChoice, saveSubtitleChoice, loadLanguage, saveLanguage } from "./core/storage.js";
import { textTracks, textTrackText, defaultTextTrack, forcedTextTrack, choiceFrom } from "./core/text-tracks.js";
import { jobsPage, jobsOverview, enqueue, enqueueingLines, retryable, retryJob, cancelJob, overviewLines, jobLine,
  getSettings, changeSettings, settingsValues, settingsChange, settingsForm,
  getSources, getSource, cleanUp, orphanedLine, linkLine, cleanUpLines, scanSource, getJob, isOpen, getSourceContent, contentLine, getSourceFindings, findingLine, findingsHeader, serverState, serverLines, busy, timestampText, backupLine, progressLine,
  getUpdate, checkUpdate, installUpdate, updateLines, updateStateText, installable, despiteStreamOffer,
  getChannelCertificate, setChannelTrust, removeChannelTrust, channelTrustOffer, channelCertificateLines, fingerprintGroups,
  nextStep, recognizedTrack, recognizedFile, recognizableTracks, mayRecognize, ownPermissions, recognizeSubtitles, tmdbChange, tmdbState } from "./core/admin.js";
import { followEvents, RestartState } from "./core/events.js";
import { escapeTarget, focusTarget, focusChange, Announcer, restartAnnouncement, newPairings, codeSpoken, buttonName } from "./core/keyboard.js";
import { setupOpen, setUp, getDrives as fetchDrives, driveLine, suggestionList, covered, createSources,
  pendingPairings, pairingLine, converterLines, ingestState, vanishedPairings, pairingEnd,
  isPairingAddress, oneTimeLinkToken, exchangeOneTimeLink, approvePairing, canApprove,
  backupSuggestions, backupChange } from "./core/setup.js";
import { awayAddresses, awayAddressText, awayInfo, awayResult, awayRouter, changeAway, checkAway } from "./core/away.js";
import { isPreparedAddress, preparedAction, preparedDevice, preparedText, runPrepared } from "./core/prepared.js";
import { approveInvitation, canInvite, getInvitations, invite, endInvitation, invitationLine, ownDevices, releaseDevice } from "./core/invitations.js";
import { kidsArea, needsParentPin, setParentPin, switchKidsOff } from "./core/kids.js";

const $ = (id) => document.getElementById(id);
// ISO 639-2 code for an undetermined language
const UNDETERMINED = "und";   // language-check: german-data

const state = {
  view: null,
  connection: null,
  info: null,
  saved: loadConnection(),
  pairing: null,
  list: { search: "", genre: "", sort: "", onlyWatchlisted: false, items: [], next: null, total: null, loading: false, cancel: null },
  duplicates: null,
  title: null,
  response: null,
  offer: null,
  reporter: null,
  chapters: null,
  browser: null,
  lastMessage: null,
  restartIn: null,
  profiles: null,
  jobs: null,
  // Permissions of the own token (GET /me), for "Recognize subtitles" on the title page; null = not read yet
  permissions: null,
  detect: null,
  settings: null,
  source: null,
  // Setup: drives, suggestions to tick, pending pairings, timer for polling them
  setup: null,
  // Image subtitles from the server: tracks of the variant, selected track, plan, loader, visible images
  imageSubs: { fileId: null, tracks: [], track: null, auto: false, plan: null, loader: null, cancel: null, visible: [], snapshot: null },
  // Subtitle group in HLS (core/text-tracks.js): whether the user chose in this film, whether the track is automatic
  textChoice: { manual: false, auto: false },
};

// MARK: Helpers

function el(tag, attrs = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, w] of Object.entries(attrs)) {
    if (w === undefined || w === null || w === false) continue;
    if (k === "class") e.className = w;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), w);
    else e.setAttribute(k, w === true ? "" : w);
  }
  for (const k of children.flat()) {
    if (k === null || k === undefined || k === false) continue;
    e.append(k instanceof Node ? k : document.createTextNode(String(k)));
  }
  return e;
}

function show(view) {
  for (const s of document.querySelectorAll(".view")) s.hidden = s.id !== `view-${view}`;
  const before = state.view;
  state.view = view;
  // Operation without a mouse: when the view changes, move to its heading (VoiceOver reads it; Tab continues from
  // there). Otherwise the focus would stay on the button that is now hidden and fall to the top of the page.
  if (focusChange(before, view)) focusView(view);
}

function focusView(view) {
  const h = document.querySelector(`#${focusTarget(view)} h2`);
  if (!h) return;
  // do not take it away if the user is already in the new view (e.g. in the search field of the list)
  if (h.closest(".view")?.contains(document.activeElement) && document.activeElement !== document.body) return;
  h.focus();
}

// MARK: Reading aloud (server session 43): via two invisible live regions, throttled in core/keyboard.js
const announcer = new Announcer();

function say(text, { urgent = false } = {}) {
  const t = announcer.say(text);
  if (t) readAloud(t, { urgent });
}

/** Write text to the live region; only after `announcer.say` or `announcer.snapshot`, which have already filtered. */
function readAloud(t, { urgent = false } = {}) {
  const r = $(urgent ? "readAloud-urgent" : "readAloud");
  // clear first, then set: otherwise VoiceOver does not read the same text again after a pause
  r.textContent = "";
  setTimeout(() => { r.textContent = t; }, 50);
}

/** Ongoing status (ingest, update): read aloud only when the state changes, otherwise at most every 15 s. */
function announceStatus(key, stateText, text) {
  // not say(t): announcer.snapshot has already passed t to announcer.say; a second time it would take it for a duplicate
  // and drop it (that is why no ongoing status was read aloud from server session 43 to 45)
  const t = announcer.snapshot(key, stateText, text);
  if (t) readAloud(t);
}

function report(text, kind = "info") {
  const m = $("message");
  state.lastMessage = text ? { text, kind } : null;
  m.hidden = !text;
  m.textContent = text || "";
  m.className = `message ${kind}`;
  if (text) say(text, { urgent: kind === "error" });
}

/**
 * Lock a button for the duration of a request (server session 50, test/accessibility.test.mjs). `disabled` takes the
 * focus from a focused button: it fell to the top of the page, VoiceOver jumped along, and after long runs (ingest,
 * longer than the 10 s of `focusHold`) it did not come back. If the button has the focus, it stays focusable and is
 * only marked as locked (`aria-disabled`, VoiceOver says "dimmed"; `lockedClick` catches clicks), otherwise
 * `disabled` as before.
 */
function lock(button, locked = true) {
  if (locked && document.activeElement === button) {
    button.disabled = false;
    button.setAttribute("aria-disabled", "true");
    return;
  }
  button.removeAttribute("aria-disabled");
  button.disabled = locked;
}

const isLocked = (button) => button.disabled || button.getAttribute("aria-disabled") === "true";

/** Click (also Enter, space, implicit submit) on a button locked only via `aria-disabled`: do nothing. */
function lockedClick(e) {
  if (e.target instanceof Element && e.target.closest('[aria-disabled="true"]')) { e.preventDefault(); e.stopImmediatePropagation(); }
}

function errorText(e) {
  if (e instanceof ProtocolError) {
    return [e.hint, e.message, `(${e.status} ${e.detailCode && e.detailCode !== e.code ? `${e.code}/${e.detailCode}` : e.code})`].filter(Boolean).join(" ");
  }
  if (e instanceof ConnectionError) return e.hint;
  return e?.message || String(e);
}

function showError(e) {
  report(errorText(e), "error");
  if (e instanceof ProtocolError && e.status === 401) {
    forgetConnection();
    state.saved = null; state.permissions = null;
    if (state.connection) state.connection.token = null;
    renderConnectionState();
    showPair();
  }
}

const time = (s) => {
  if (!Number.isFinite(s)) return "–";
  const t = Math.round(s), h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), x = t % 60;
  return (h ? `${h}:${String(m).padStart(2, "0")}` : `${m}`) + `:${String(x).padStart(2, "0")}`;
};
const gb = (b) => (Number.isFinite(b) ? `${decimal(b / 1e9)} GB` : "–");

function renderConnectionState() {
  const s = $("connection-status");
  const a = state.info;
  if (!a) { s.textContent = tx("state.not_connected"); $("unpair").hidden = true; $("navigation").hidden = true; return; }
  const where = state.connection.base || location.origin;
  s.textContent = `${a.name || "Server"} · ${where} · ${tx(state.connection.token ? "state.paired" : "state.not_paired")}`;
  $("unpair").hidden = !state.connection.token;
  $("navigation").hidden = !state.connection.token;
  if (!state.connection.token) { state.profiles = null; $("profileChoice").hidden = true; }
  followRestart();
}

// MARK: Restart announcement (server session 42): the server tells all clients when it is about to restart
// (`server.restart_announced`). The notice is shown above every view, also above the video, and counts down.
const restart = { snapshot: new RestartState(), cancel: null, key: null, clock: null };

function followRestart() {
  const v = state.connection;
  const key = v?.token ? `${v.base}|${v.token}` : null;
  if (key === restart.key) return;
  restart.cancel?.abort();
  restart.key = key;
  restart.snapshot.againPresent();
  renderRestart();
  if (!key || !(state.info?.extensions || []).includes("restart_announcement")) return;
  restart.cancel = new AbortController();
  followEvents(v, {
    types: ["server."], signal: restart.cancel.signal,
    onEvent: (e) => { if (restart.snapshot.event(e)) renderRestart(); },
    // reconnected after the restart: the notice is done (a new announcement would arrive right away as an event)
    onConnected: (n) => { if (n > 1 && restart.snapshot.rest() === 0 && restart.snapshot.againPresent()) renderRestart(); },
  });
}

function renderRestart() {
  const text = restart.snapshot.text();
  const m = $("restart-hint");
  m.hidden = !text;
  m.textContent = text || "";
  const before = state.restartIn ?? null;
  state.restartIn = restart.snapshot.rest();
  const announcement = restartAnnouncement(before === 0 && !text ? null : before, text ? state.restartIn : null, text);
  if (announcement) say(announcement, { urgent: before == null });
  clearTimeout(restart.clock);
  if (text) restart.clock = setTimeout(renderRestart, 1000);
}

// MARK: Profile (top; watchlist, progress and age rating follow it)

async function loadProfile() {
  try { state.profiles = await loadProfiles(state.connection); } catch { state.profiles = null; }
  renderProfile();
}

function renderProfile() {
  const p = state.profiles;
  $("profileChoice").hidden = !p || p.profiles.length === 0;
  if (!p) return;
  $("profile").replaceChildren(...p.profiles.map((x) => el("option", { value: x.id, selected: x.id === p.active }, profileText(x))));
}

async function profileSelected() {
  const p = state.profiles;
  const target = p?.profiles.find((x) => x.id === $("profile").value);
  if (!target || target.id === p.active) return;
  let pin;
  const parent = needsParentPin(p.profiles, p.active, target);
  if (parent || target.pin_set) {
    pin = window.prompt(parent ? tx("profile.parent_pin") : tx("profile.pin_for", { name: target.name })) ?? "";
    if (!pin) { renderProfile(); return; }
  }
  try {
    const me = await switchProfile(state.connection, target.id, pin);
    p.active = me?.profile_id ?? target.id;
    report(tx("profile.switched", { name: target.name }));
    state.list.items = [];
    if (location.hash === "#/" || location.hash === "") showList(true); else location.hash = "#/";
  } catch (e) {
    showError(e);
  }
  renderProfile();
}

// MARK: 1. Connect

async function connectTo(address) {
  report("");
  const base = normalizeAddress(address);
  const v = new Connection({ base });
  try {
    state.info = await v.checkServer();
  } catch (e) {
    state.info = null;
    renderConnectionState();
    report(errorText(e), "error");
    return;
  }
  state.connection = v; state.permissions = null;
  showInfo(state.info);
  // One-time link from `cinevia-server web-link` (server session 86): exchange it for an own access
  const link = oneTimeLinkToken(location.hash);
  let linkInvalid = false;
  if (link) {
    history.replaceState(null, "", "#/pairing");
    v.token = link;
    try {
      const r = await exchangeOneTimeLink(v, tx("login.name", { browser: browserName() }));
      adoptToken({ ...r, key: state.info?.key_fingerprint }, "#/pairing");
      report(tx("login.registered"));
      return;
    } catch (e) {
      v.token = null;
      if (!(e instanceof ProtocolError && (e.status === 401 || e.status === 403))) { renderConnectionState(); showError(e); return; }
      linkInvalid = true;
    }
  }
  const g = state.saved;
  if (g && g.base === base) {
    v.token = g.token;
    try {
      await titlesPage(v, { limit: 1 });
      renderConnectionState();
      loadProfile();
      openFromAddress();
      if (linkInvalid) report(withoutMarkers(tx("login.invalid")), "warning");
      return;
    } catch (e) {
      if (!(e instanceof ProtocolError && e.status === 401)) { renderConnectionState(); showError(e); return; }
      forgetConnection();
      state.saved = null; state.permissions = null;
      v.token = null;
      report(tx("connect.token_invalid"), "warning");
    }
  }
  renderConnectionState();
  // New server: setup instead of pairing (there is nobody yet who could confirm a code)
  if (setupOpen(state.info)) {
    await showSetup();
    if (isPairingAddress(location.hash)) report(tx("pairing.first_set_up"));
    return;
  }
  // "Open server page" button of the app without access: show the ways to the code
  if (isPairingAddress(location.hash)) showPairing(); else showPair();
  if (linkInvalid) report(withoutMarkers(tx("login.invalid")), "warning");
}

function showInfo(a) {
  const dl = $("server-info");
  dl.replaceChildren(
    el("dt", {}, tx("info.name")), el("dd", {}, a.name || "–"),
    el("dt", {}, tx("info.software")), el("dd", {}, a.software ? `${a.software.name} ${a.software.version}` : "–"),
    el("dt", {}, tx("info.protocol")), el("dd", {}, (a.protocol_versions || [a.protocol_version]).join(", ")),
    el("dt", {}, tx("info.extensions")), el("dd", {}, (a.extensions || []).join(", ") || tx("common.none")),
    el("dt", {}, tx("info.key")), el("dd", {}, a.key_fingerprint || "–"),
    el("dt", {}, tx("info.pairing")), el("dd", {}, tx(a.pairing_open ? "info.pairing_open" : "info.pairing_closed")),
  );
  dl.hidden = false;
}

// MARK: 2. Pair

function browserName() {
  const ua = navigator.userAgent;
  return /Edg\//.test(ua) ? "Edge" : /Chrome\//.test(ua) ? "Chrome" : /Firefox\//.test(ua) ? "Firefox" : /Safari\//.test(ua) ? "Safari" : "Browser";
}

/** Text without `{code:…}` markers, for messages (they only set text). */
function withoutMarkers(t) {
  return String(t).replace(/\{(?:code|a):([^}|]*)(?:\|([^}]*))?\}/g, (_, a, b) => b || a);
}

function showPair() {
  show("pair");
  $("pairing-code").hidden = !state.pairing;
  if (!$("deviceName").value) $("deviceName").value = `Browser (${browserName()})`;
  if (state.info && !state.info.pairing_open) {
    report(tx("pair.closed"), "warning");
  }
}

async function askForPairing() {
  report("");
  try {
    const f = browserCapabilities().capabilities;
    state.pairing = await requestPairing(state.connection, { deviceName: $("deviceName").value, capabilities: f });
    $("pairing-code").hidden = false;
    // K3 cannot be met in the browser: the page does not see the certificate. The value is
    // for a human to compare with the server's startup output.
    const s = state.pairing.key_fingerprint;
    $("pairing-fingerprint").textContent = s
      ? tx("pair.key_per_server", { key: s })
      : "";
    $("pairing-key").hidden = !s;
    $("code").value = "";
    $("code").focus();
    report(tx("pair.requested", { to: new Date(state.pairing.valid_until).toLocaleTimeString(locale()) }));
  } catch (e) { showError(e); }
}

async function submitPairingCode() {
  report("");
  if (!state.pairing) return;
  try {
    const r = await confirmPairing(state.connection, state.pairing.id, $("code").value);
    state.pairing = null;
    adoptToken({ token: r.token, tokenId: r.token_id, deviceId: r.device_id, permissions: r.permissions,
      key: r.key_fingerprint });
    report(tx("pair.paired", { permissions: (r.permissions || []).join(", ") }));
  } catch (e) {
    if (e instanceof ProtocolError && (e.status === 410 || e.status === 404)) {
      state.pairing = null;
      $("pairing-code").hidden = true;
    }
    showError(e);
  }
}

function adoptToken(data, target = "#/") {
  const g = { base: state.connection.base, ...data };
  state.saved = g; state.permissions = null;
  state.connection.token = g.token;
  Object.assign(pairingWatch, { off: false, noPermission: false });
  saveConnection(g);
  renderConnectionState();
  loadProfile();
  if (target === "#/") {
    location.hash = "#/";
    showList(true);
  } else {
    history.replaceState(null, "", target);
    openFromAddress();
  }
}

async function unpairThisDevice() {
  try { await unpair(state.connection, state.saved?.tokenId); } catch (e) { report(errorText(e), "warning"); }
  stopPlayback();
  forgetConnection();
  state.saved = null; state.permissions = null;
  state.connection.token = null;
  Object.assign(pairingWatch, { list: [], off: false, noPermission: false });
  renderPairings();
  renderConnectionState();
  showPair();
}

// MARK: 3. List (S1, G5, G8)

let searchTimer = null;

async function loadList({ fresh = false } = {}) {
  const l = state.list;
  if (fresh) { l.items = []; l.next = null; l.total = null; }
  l.cancel?.abort();
  const cancel = new AbortController();
  l.cancel = cancel;
  l.loading = true;
  $("list-snapshot").textContent = tx("common.loading");
  try {
    // Watchlist: the account's own list (S49); search, genre and order do not apply there.
    const d = l.onlyWatchlisted
      ? await state.connection.request("GET", "/lists/watchlist",
        { query: { after: fresh ? undefined : l.next, limit: 50 }, signal: cancel.signal })
      : await state.connection.request("GET", "/titles",
        { query: { search: l.search || undefined, genre: l.genre || undefined, sort: l.sort || undefined,
          after: fresh ? undefined : l.next, limit: 50 }, signal: cancel.signal });
    if (cancel.signal.aborted) return;
    const items = d.data?.items || [];
    l.items.push(...(l.onlyWatchlisted
      ? items.map((e) => ({ ...(e.title || { id: e.title_id, title: e.title_id }), watchlisted: true }))
      : items));
    l.next = d.data?.next || null;
    l.total = d.data?.total ?? null;
    renderList();
  } catch (e) {
    if (e?.name === "AbortError") return;
    showError(e);
  } finally {
    if (l.cancel === cancel) l.loading = false;
  }
}

// Match status for humans: "open" alone read like "not watched yet" (server session 53)
const statusText = (s) => (["open", "suggestion", "confirmed"].includes(s) ? tx(`match.${s}`) : s);
// Status of a job (the marker keeps the code as its class)
const jobStatus = (s) => (["waiting", "running", "done", "error", "canceled"].includes(s) ? tx(`jobstatus.${s}`) : s);
// Separator only for reading aloud: a button's name is its whole text; without a separator it was "Probe (2001)open"
const separator = () => el("span", { class: "only-readAloud" }, ", ");

function renderList() {
  const l = state.list;
  $("titleList").replaceChildren(...l.items.map((t) => el("li", {},
    el("button", { type: "button", "data-title": t.id, onclick: () => { location.hash = `#/title/${encodeURIComponent(t.id)}`; } },
      el("span", { class: "name" }, t.watchlisted ? el("span", { class: "watchlisted", title: tx("list.on_watchlist") },
        el("span", { "aria-hidden": "true" }, "★ "), el("span", { class: "only-readAloud" }, tx("list.on_watchlist_read_aloud"))) : null,
        t.title, t.year ? el("span", { class: "muted" }, ` (${t.year})`) : null),
      t.genres?.length ? [separator(), el("span", { class: "muted" }, t.genres.slice(0, 2).join(", "))] : null,
      t.series ? [separator(), el("span", { class: "muted" }, tx("list.season_episode", { season: t.series.season, episode: t.series.episode }))] : null,
      matchHint(t.match_reason) ? [separator(), el("span", { class: "muted hit" }, tx("list.found_in", { location: matchHint(t.match_reason) }))] : null,
      separator(), el("span", { class: `marker ${t.status}` }, statusText(t.status)),
      t.available === false ? [separator(), el("span", { class: "marker" }, tx("list.offline"))] : null,
    ))));
  const total = l.total != null ? tx("list.of_total", { total: l.total }) : "";
  $("list-snapshot").textContent = l.onlyWatchlisted ? tx("list.status_watchlist", { count: l.items.length, total })
    : l.search ? tx("list.status_search", { count: l.items.length, total, search: l.search })
      : tx("list.snapshot", { count: l.items.length, total });
  $("more").hidden = !l.next;
}

function showList(reload = false) {
  const fromTitle = state.view === "title" ? state.title?.id : null;
  stopPlayback();
  show("list");
  if (reload || !state.list.items.length) { loadList({ fresh: true }); loadGenres(); return; }
  // back from the title: to its item in the list, not to the top (keyboard, VoiceOver)
  if (fromTitle) document.querySelector(`#titleList button[data-title="${CSS.escape(fromTitle)}"]`)?.focus();
}

/** Genre selection with counts (`GET /genres`); without genres only "all" remains. */
async function loadGenres() {
  try {
    const g = genreSelection(await fetchGenres(state.connection));
    const selection = $("genre"), now = state.list.genre;
    selection.replaceChildren(el("option", { value: "" }, tx("list.all")),
      ...g.map((x) => el("option", { value: x.value }, x.text)));
    selection.value = g.some((x) => x.value === now) ? now : "";
  } catch (e) { /* the list works without genres too */ }
}

// MARK: 3b. Review (duplicates)

async function showCheck() {
  stopPlayback();
  show("check");
  $("check-snapshot").textContent = tx("common.loading");
  $("duplicates").replaceChildren();
  $("matches-snapshot").textContent = "";
  renderMatches([]);
  try {
    const p = await getReviewList(state.connection, { limit: 20 });
    state.duplicates = p.duplicates;
    renderDuplicates();
    renderMatches(p.items, p.total);
  } catch (e) { $("check-snapshot").textContent = ""; showError(e); }
}

/** Open matches with candidates (image, year, points, reasons); images via the server, frees the blob URLs of the previous list. */
function renderMatches(items, total) {
  for (const u of state.candidateImages || []) URL.revokeObjectURL(u);
  state.candidateImages = [];
  const list = items.filter((e) => e.candidates?.length);
  if (total != null) {
    $("matches-snapshot").textContent = list.length
      ? tx("review.with_candidates", { count: list.length, total }) : tx("review.no_candidates");
  }
  const run = (state.matchesRun = (state.matchesRun || 0) + 1);
  $("matches").replaceChildren(...list.map((e) => el("li", { class: "group" },
    el("p", {}, el("a", { href: `#/title/${encodeURIComponent(e.title.id)}` }, e.title.title),
      el("span", { class: "muted" }, [e.title.year, e.title.id].filter(Boolean).map((x) => ` · ${x}`).join("")),
      " ", el("span", { class: `marker ${e.title.status}` }, statusText(e.title.status))),
    el("p", { class: "muted" }, fieldText(e, "reason")),
    el("ul", { class: "candidates" }, candidateLines(e).map((k) => {
      const image = el("img", { class: "candidate-image", alt: "", hidden: true });
      if (k.image) {
        state.connection.image(k.image).then((blob) => {
          if (!blob || run !== state.matchesRun) return;
          const u = URL.createObjectURL(blob);
          state.candidateImages.push(u);
          image.src = u;
          image.hidden = false;
        }).catch(() => {});
      }
      return el("li", { class: "candidate" }, image,
        el("div", {},
          el("p", {}, el("strong", {}, k.title), k.year ? ` (${k.year})` : ` (${tx("review.year_unknown")})`,
            k.percent != null ? ` · ${tx("review.points", { percent: k.percent })}` : "",
            el("span", { class: "muted" }, [k.original_title, k.source, k.identifier].filter(Boolean).map((x) => ` · ${x}`).join(""))),
          k.reasons.length ? el("p", { class: "muted small" }, k.reasons.join(" · ")) : ""));
    })))));
}

function renderDuplicates() {
  const g = state.duplicates;
  if (g === null) { $("check-snapshot").textContent = tx("review.same_missing"); return; }
  $("check-snapshot").textContent = g.length ? tx("review.groups", { count: g.length }) : tx("review.nothing");
  $("duplicates").replaceChildren(...g.map((group) => {
    const ids = group.title.map((t) => t.id);
    const button = (text, decision) => el("button", { type: "button", "aria-label": buttonName("group", text, group),
      onclick: (e) => decide(ids, decision, e.target) }, text);
    return el("li", { class: "group" },
      el("p", { class: "muted" }, fieldText(group, "reason")),
      el("ul", {}, group.title.map((t, i) => el("li", {},
        el("a", { href: `#/title/${encodeURIComponent(t.id)}` }, t.title),
        el("span", { class: "muted" }, [t.year, t.id, i === 0 ? tx("review.remains") : null].filter(Boolean).map((x) => ` · ${x}`).join("")),
        el("span", { class: `marker ${t.status}` }, statusText(t.status))))),
      el("p", { class: "line" }, button(tx("review.consolidate"), "consolidate"), button(tx("review.different"), "separated")));
  }));
}

async function decide(ids, decision, button) {
  report("");
  lock(button);
  try {
    const r = await decideDuplicates(state.connection, ids, decision);
    report(decision === "consolidate" ? tx("review.consolidated", { remains: r.remains, removed: (r.removed || []).join(", ") })
      : tx("review.separated", { title: ids.join(", ") }));
    state.list.items = [];
    await showCheck();
  } catch (e) {
    lock(button, false);
    if (e instanceof ProtocolError && e.status === 403) report(tx("common.permission_needed", { permission: "maintain" }), "warning");
    else showError(e);
  }
}

// MARK: 5. Administration (jobs, settings, sources, server)

/** 403: which permission is missing, otherwise the usual error. */
function showAdminError(e, permission) {
  if (e instanceof ProtocolError && e.status === 403) {
    report(tx("common.permission_needed", { permission: e.detailValues?.permission || permission }), "warning");
  } else showError(e);
}

function linesAsList(dl, lines) {
  dl.replaceChildren(...lines.flatMap(([k, w]) => [el("dt", {}, k), el("dd", {}, w ?? "–")]));
}

async function showJobs() {
  report("");
  stopPlayback();
  show("jobs");
  state.jobs = { status: $("jobs-status").value, kind: $("jobs-kind").value, items: [], next: null, overview: null,
    preview: null, tracks: {} };
  lock($("enqueue-go"));
  $("enqueue-result").hidden = true;
  await Promise.all([loadOverview(), loadJobs()]);
}

async function loadOverview() {
  try {
    state.jobs.overview = await jobsOverview(state.connection);
    linesAsList($("overview"), overviewLines(state.jobs.overview));
    // the next step depends on the converters of the overview (missing: tesseract)
    if (state.jobs.items.length) renderJobs();
  } catch (e) { showAdminError(e, "read"); }
}

async function loadJobs({ next = false } = {}) {
  const a = state.jobs;
  try {
    const s = await jobsPage(state.connection, { status: a.status || undefined, kind: a.kind || undefined, after: next ? a.next : undefined });
    a.items = next ? a.items.concat(s.items) : s.items;
    a.next = s.next;
    renderJobs();
    loadRecognizedTracks();
  } catch (e) { showAdminError(e, "read"); }
}

function renderJobs() {
  const a = state.jobs;
  $("jobs").replaceChildren(...(a.items.length ? a.items.map((x) => {
    const z = jobLine(x);
    const buttons = [];
    if (retryable(x)) buttons.push(el("button", { type: "button", class: "quiet", "aria-label": buttonName("job", tx("jobs.retry"), x),
      onclick: (e) => retry(x.id, e.target) }, tx("jobs.retry")));
    if (x.status === "waiting" || x.status === "running") buttons.push(el("button", { type: "button", class: "quiet",
      "aria-label": buttonName("job", tx("jobs.cancel"), x), onclick: (e) => abort(x.id, e.target) }, tx("jobs.cancel")));
    const step = nextStep(x, a.overview);
    const track = z.result ? recognizedTrack(x, a.tracks[x.file_id]) : null;
    return el("li", { "data-job": x.id, "data-kind": x.kind },
      el("span", { class: `marker ${x.status}` }, jobStatus(x.status)),
      el("span", { class: "what" }, `${x.id} · ${z.what}`),
      z.snapshot ? el("span", { class: "muted" }, z.snapshot) : null,
      ...buttons,
      z.message ? el("span", { class: "messageText" }, z.message) : null,
      z.result ? el("span", { class: "messageText", "data-result": "" }, track
        ? tx("jobs.result_track", { track: track.track, language: track.language || UNDETERMINED, file: x.file_id })
        : tx("jobs.result_file", { result: z.result })) : null,
      step ? el("span", { class: "messageText next", "data-step": "" }, tx("jobs.next_step", { step })) : null);
  }) : [el("li", { class: "muted" }, tx("jobs.none"))]));
  $("jobs-more").hidden = !a.next;
}

/** For done `recognize_subtitles` jobs: the tracks of the file, to name the result as a track from 10001. */
async function loadRecognizedTracks() {
  const a = state.jobs;
  const files = [...new Set(a.items.filter((x) => recognizedFile(x) && x.file_id && !(x.file_id in a.tracks)).map((x) => x.file_id))];
  if (!files.length) return;
  await Promise.all(files.slice(0, 10).map(async (d) => { a.tracks[d] = await subtitleTracks(state.connection, d).catch(() => []); }));
  if (state.jobs === a) renderJobs();
}

async function retry(id, button) {
  report("");
  lock(button);
  try {
    const r = await retryJob(state.connection, id);
    report(r.new ? tx("jobs.new_created", { id, new: r.job.id }) : tx("jobs.already_open", { id: r.job.id, status: jobStatus(r.job.status) }));
    await Promise.all([loadOverview(), loadJobs()]);
  } catch (e) { lock(button, false); showAdminError(e, "maintain"); }
}

async function abort(id, button) {
  if (!window.confirm(tx("jobs.cancel_question", { id }))) return;
  report("");
  lock(button);
  try {
    await cancelJob(state.connection, id);
    report(tx("jobs.canceled", { id }));
    await Promise.all([loadOverview(), loadJobs()]);
  } catch (e) { lock(button, false); showAdminError(e, "maintain"); }
}

function enqueueValues() {
  const g = Number($("enqueue-cap").value);
  return { cap: Number.isInteger(g) && g >= 1 && g <= 500 ? g : undefined, thumbnails: $("enqueue-thumbnails").checked };
}

async function enqueuePreview() {
  report("");
  lock($("enqueue-go"));
  try {
    const r = await enqueue(state.connection, { ...enqueueValues(), probe: true });
    state.jobs.preview = r;
    showEnqueueing(r);
    lock($("enqueue-go"), !(r.new > 0));
    // Keyboard: read the result aloud, then the focus is on "Enqueue" (Enter asks, Escape discards)
    say(enqueueingLines(r).header);
    if (r.new > 0) $("enqueue-go").focus();
  } catch (e) { showAdminError(e, "maintain"); }
}

async function enqueueGo() {
  const p = state.jobs.preview;
  if (!p || !window.confirm(tx("jobs.enqueue_question", { count: p.new }))) return;
  report("");
  lock($("enqueue-go"));
  try {
    const r = await enqueue(state.connection, enqueueValues());
    state.jobs.preview = null;
    showEnqueueing(r);
    report(fieldText(r, "message"));
    await Promise.all([loadOverview(), loadJobs()]);
  } catch (e) { showAdminError(e, "maintain"); }
}

function showEnqueueing(r) {
  const z = enqueueingLines(r);
  $("enqueue-result").hidden = false;
  $("enqueue-result").replaceChildren(...[el("p", {}, z.header),
    z.title.length ? el("ol", {}, z.title.map((t) => el("li", {}, t))) : null,
    z.reasons.length ? el("details", {}, el("summary", {}, tx("jobs.not_included", { count: z.reasons.length })), el("ul", {}, z.reasons.map((g) => el("li", {}, g)))) : null].filter(Boolean));
}

// MARK: Stills (server session 73, job 68): view open stills, approve or discard them (permission manage)

async function showStills() {
  report("");
  stopPlayback();
  show("stills");
  for (const u of state.stillUrls || []) URL.revokeObjectURL(u);
  state.stillUrls = [];
  let l;
  try {
    l = await state.connection.get("/stills");
  } catch (e) { $("stills").replaceChildren(); $("stills-snapshot").textContent = ""; showAdminError(e, "manage"); return; }
  $("stills-snapshot").textContent = [l.items.length ? tx("stills.count", { count: l.items.length }) : tx("stills.none"),
    l.approval_needed ? "" : tx("stills.without_approval")].filter(Boolean).join(" ");
  $("stills").replaceChildren(...l.items.map(stillTile));
}

function stillTile(s) {
  const name = s.year ? `${s.title} (${s.year})` : s.title;
  const image = el("img", { alt: tx("stills.image_from", { title: name }), loading: "lazy" });
  state.connection.image(s.image).then((blob) => {
    if (!blob) return;
    const u = URL.createObjectURL(blob);
    state.stillUrls.push(u);
    image.src = u;
  }).catch(() => {});
  const specs = [s.second != null && s.width ? tx("stills.spot", { minute: Math.round(s.second / 60), width: s.width, height: s.height }) : null,
    s.discarded ? tx("stills.already_discarded", { count: s.discarded }) : null].filter(Boolean).join(" · ");
  const approveButton = el("button", { type: "button" }, tx("stills.approve"));
  const discardButton = el("button", { type: "button", class: "quiet" }, tx("stills.discard"));
  approveButton.setAttribute("aria-label", `${tx("stills.approve")}: ${name}`);
  discardButton.setAttribute("aria-label", `${tx("stills.discard")}: ${name}`);
  const li = el("li", {}, image, el("div", { class: "caption" }, el("a", { href: `#/title/${encodeURIComponent(s.title_id)}` }, name),
    specs ? el("div", { class: "muted" }, specs) : null), el("div", { class: "buttons" }, approveButton, discardButton));
  approveButton.addEventListener("click", () => decideStill(s, name, "approve", li));
  discardButton.addEventListener("click", () => decideStill(s, name, "discard", li));
  return li;
}

async function decideStill(s, name, action, li) {
  if (action === "discard" && !window.confirm(tx("stills.discard_question", { title: name }))) return;
  try {
    const r = (await state.connection.request("POST", `/stills/${encodeURIComponent(s.title_id)}/${action}`)).data;
    const text = action === "approve" ? tx("stills.approved", { title: name })
      : r.job ? tx("stills.discarded_new_job", { title: name, job: r.job.id }) : tx("stills.discarded_no_job", { title: name, reason: r.reason || "?" });
    // Focus on the next tile (or the heading) before this one disappears
    const upcoming = li.nextElementSibling || li.previousElementSibling;
    li.remove();
    (upcoming?.querySelector("button") || document.querySelector("#view-stills h2")).focus();
    const rest = $("stills").children.length;
    $("stills-snapshot").textContent = rest ? tx("stills.count", { count: rest }) : tx("stills.none");
    report(text);
    say(text);
  } catch (e) { showAdminError(e, "manage"); }
}

async function showSettings() {
  report("");
  stopPlayback();
  show("settings");
  try {
    renderSettings(await getSettings(state.connection));
  } catch (e) { state.settings = null; showAdminError(e, "manage"); }
}

function renderSettings(e) {
  state.settings = e;
  const f = settingsForm(e);
  for (const [k, w] of Object.entries(f)) $(`e-${k}`).value = w;
  for (const s of document.querySelectorAll("#form-settings .origin")) {
    s.classList.remove("fieldError");
    const h = e?.origin?.[s.dataset.field];
    s.textContent = ["standard", "configuration", "api"].includes(h) ? tx(`settings.origin_${h}`) : "";
  }
  $("backup-last").textContent = backupLine(e);
  // TMDB only for servers that know the field (server session 65); the field stays empty, the key never comes back
  const tmdb = tmdbState(e);
  $("tmdb").hidden = tmdb === null;
  $("tmdb-snapshot").textContent = tmdb || "";
  $("tmdb-snapshot").classList.remove("fieldError");
  $("e-tmdb_key").value = "";
  $("tmdb-turn-off").disabled = !e?.tmdb_key_set;
  // Do not show fields the server does not know (older servers: folder only in configuration.json)
  for (const k of ["backup_folder", "backup_keep"]) {
    const present = !!e && k in e;
    for (const x of [$(`e-${k}`), $(`e-${k}`).labels?.[0], document.querySelector(`#form-settings .origin[data-field="${k}"]`)]) if (x) x.hidden = !present;
    $(`e-${k}`).disabled = !present;
  }
  if (e && "backup_folder" in e) {
    fetchDrives(state.connection).then((lw) => {
      $("e-backup_places").replaceChildren(...backupSuggestions(lw, e).map((x) => el("option", { value: x.path }, x.text)));
    }).catch(() => {});
  }
}

async function saveSettings() {
  report("");
  const form = Object.fromEntries(new FormData($("form-settings")).entries());
  const { values, error } = settingsValues(form);
  for (const s of document.querySelectorAll("#form-settings .origin")) {
    if (error[s.dataset.field]) { s.textContent = error[s.dataset.field]; s.classList.add("fieldError"); }
  }
  if (Object.keys(error).length) { report(tx("settings.fields_check"), "warning"); return; }
  const change = settingsChange(state.settings, values);
  if (!Object.keys(change).length) { report(tx("settings.nothing_changed")); return; }
  try {
    renderSettings(await changeSettings(state.connection, change));
    report(tx("settings.saved", { fields: Object.keys(change).join(", ") }));
  } catch (e) { showAdminError(e, "manage"); }
}

async function saveTmdb() {
  report("");
  const { change, error } = tmdbChange($("e-tmdb_key").value);
  if (error) { $("tmdb-snapshot").textContent = error; $("tmdb-snapshot").classList.add("fieldError"); return; }
  try {
    renderSettings(await changeSettings(state.connection, change));
    report(tx("tmdb.saved"));
  } catch (e) { showAdminError(e, "manage"); }
}

async function tmdbTurnOff() {
  if (!window.confirm(tx("tmdb.turn_off_question"))) return;
  report("");
  try {
    renderSettings(await changeSettings(state.connection, { tmdb_key: null }));
    report(tx("tmdb.turned_off"));
  } catch (e) { showAdminError(e, "manage"); }
}

async function resetSettings() {
  if (!window.confirm(tx("settings.discard_question"))) return;
  report("");
  try {
    renderSettings(await changeSettings(state.connection, { reset: true }));
    report(tx("settings.discarded"));
  } catch (e) { showAdminError(e, "manage"); }
}

async function showSources(id) {
  report("");
  stopPlayback();
  show("sources");
  $("source").hidden = true;
  state.source = null;
  try {
    const q = await getSources(state.connection);
    $("sources").replaceChildren(...(q.length ? q.map((x) => el("li", {},
      el("a", { href: `#/sources/${encodeURIComponent(x.id)}` }, x.name || x.id),
      el("span", { class: "muted" }, [x.id, x.kind, tx("sources.files", { count: x.files ?? "?" }), x.last_scanned ? tx("sources.read", { when: timestampText(x.last_scanned) }) : null].filter(Boolean).join(" · ")),
      el("span", { class: `marker ${x.reachable ? "done" : "error"}` }, tx(x.reachable ? "sources.reachable" : "sources.unreachable")),
      x.unreadable ? el("span", { class: "marker error", title: tx("sources.unreadable_help") }, tx("sources.unreadable", { count: x.unreadable })) : null))
      : [el("li", { class: "muted" }, tx("sources.none"))]));
    if (id) {
      await showSource(id);
      // Keyboard: to the opened source (otherwise the focus would still be on its link in the list)
      $("source-name").focus();
    } else if (state.sourceBack) {
      // closed with Escape: back to its link
      document.querySelector(`#sources a[href="#/sources/${encodeURIComponent(state.sourceBack)}"]`)?.focus();
    }
    state.sourceBack = null;
  } catch (e) { showAdminError(e, "read"); }
}

async function showSource(id) {
  const q = await getSource(state.connection, id);
  state.source = { data: q, probe: null };
  $("source").hidden = false;
  $("source-name").textContent = q.name || q.id;
  $("source-snapshot").textContent = [q.id, q.root, tx("sources.files", { count: q.files ?? "?" }), tx(q.reachable ? "sources.reachable" : "sources.unreachable")].filter(Boolean).join(" · ");
  const links = q.links || [];
  $("source-links-part").hidden = !links.length;
  $("source-links").replaceChildren(...links.map((l) => {
    const z = linkLine(l);
    return el("li", {}, el("span", { class: "path" }, z.path), el("span", { class: z.warning ? "marker error" : "muted" }, z.text));
  }));
  const kept = q.kept_folders || [];
  $("kept-part").hidden = !kept.length;
  $("kept").replaceChildren(...kept.map((k) => el("li", {}, el("span", { class: "path" }, k.path || q.name || q.id),
    el("span", { class: "marker error" }, tx(["not_mounted", "empty", "unreadable"].includes(k.reason) ? `sources.kept_${k.reason}` : "sources.unreachable")),
    el("span", { class: "muted" }, tx("sources.files", { count: k.files })))));
  $("kept-go").hidden = !kept.some((k) => k.reason !== "unreadable");
  const v = q.orphaned_sidecars || [];
  $("orphaned").replaceChildren(...(v.length ? v.map((s) => {
    const z = orphanedLine(s);
    return el("li", {}, el("span", { class: "path" }, z.path), el("span", { class: "muted" }, [z.size, z.since ? tx("sources.missing_since", { since: z.since }) : null].filter(Boolean).join(" · ")),
      ...z.title.map((t) => el("span", { class: "title" }, t)));
  }) : [el("li", { class: "muted" }, tx("common.no_point"))]));
  lock($("cleanup-preview"), !v.length);
  lock($("cleanup-go"));
  $("cleanup-result").hidden = true;
  $("content").replaceChildren();
  $("content-more").hidden = true;
  $("findings").replaceChildren();
  $("findings-snapshot").textContent = "";
  lock($("findings-load"), !v.length);
}

/** "Show findings": `GET /sources/{id}/findings`, candidate and suggestion per finding (read only). */
async function findingsShow() {
  const q = state.source?.data;
  if (!q) return;
  report("");
  lock($("findings-load"));
  $("findings-snapshot").textContent = tx("common.reads");
  try {
    const r = await getSourceFindings(state.connection, q.id);
    $("findings-snapshot").textContent = findingsHeader(r);
    $("findings").replaceChildren(...((r.findings || []).length ? r.findings.map((b) => {
      const z = findingLine(b);
      return el("li", z.warning ? { class: "warning" } : {}, el("span", { class: "path" }, z.path), el("span", { class: "muted" }, z.header),
        ...z.title.map((t) => el("span", { class: "title" }, t)), el("span", {}, z.candidate), el("strong", {}, z.suggestionText));
    }) : [el("li", { class: "muted" }, tx("common.no_point"))]));
  } catch (e) {
    $("findings-snapshot").textContent = "";
    showAdminError(e, "manage");
  } finally { lock($("findings-load"), false); }
}

/** "Ingest now": create a scan and follow its job until it is done. */
async function scanGo() {
  const q = state.source?.data;
  if (!q) return;
  report("");
  const snapshot = $("scan-snapshot");
  lock($("scan-go"));
  try {
    let a;
    try {
      a = await scanSource(state.connection, q.id, { path: $("scan-path").value.trim() || undefined, checksums: $("scan-checksums").checked });
    } catch (e) {
      // One is already open: follow that one
      if (e instanceof ProtocolError && e.status === 409 && e.jobId) a = await getJob(state.connection, e.jobId);
      else throw e;
    }
    snapshot.hidden = false;
    // With checksums the server reads every file in full (hours), so follow it for up to a day
    const cap = a.parameter?.checksums ? 86400 : 1800;
    for (let i = 0; i < cap && isOpen(a) && state.source?.data.id === q.id; i++) {
      snapshot.textContent = `${a.id}: ${fieldText(a, "message") || jobStatus(a.status)}`;
      announceStatus(`scan-${a.id}`, a.status, tx("ingest.snapshot", { text: fieldText(a, "message") || jobStatus(a.status) }));
      await new Promise((r) => setTimeout(r, 1000));
      a = await getJob(state.connection, a.id);
    }
    snapshot.textContent = `${a.id}: ${a.status === "done" ? "" : jobStatus(a.status) + ", "}${fieldText(a, "message") || ""}`;
    announceStatus(`scan-${a.id}`, a.status, tx(`ingest.end_${a.status === "done" ? "done" : "different"}`, { status: jobStatus(a.status) }) + (fieldText(a, "message") ? `: ${fieldText(a, "message")}` : ""));
    if (state.source?.data.id === q.id && !isOpen(a)) {
      state.list.items = [];
      await showSource(q.id);
    }
  } catch (e) { showAdminError(e, "maintain"); }
  finally { lock($("scan-go"), false); }
}

/** Files of the source (`GET /sources/{id}/content`), page by page with "More". */
async function showContent({ next = false } = {}) {
  const q = state.source?.data;
  if (!q) return;
  report("");
  const filter = Object.fromEntries(new URLSearchParams($("content-filter").value));
  try {
    const l = await getSourceContent(state.connection, q.id, { ...filter, after: next ? state.source.contentNext : undefined });
    state.source.contentNext = l.next;
    const lines = l.items.map((e) => {
      const z = contentLine(e);
      return el("li", z.warning ? { class: "warning" } : {}, el("span", { class: "path" }, z.path), el("span", { class: "muted" }, z.text));
    });
    if (next) $("content").append(...lines);
    else $("content").replaceChildren(...(lines.length ? lines : [el("li", { class: "muted" }, tx("common.no_point"))]));
    $("content-more").hidden = !l.next;
  } catch (e) { showAdminError(e, "manage"); }
}

async function cleanUpPreview() {
  const q = state.source?.data;
  if (!q) return;
  report("");
  try {
    const r = await cleanUp(state.connection, q.id, { probe: true });
    state.source.probe = r;
    showCleanUp(r);
    lock($("cleanup-go"), !(r.moved?.length > 0));
    say(cleanUpLines(r)[0]);
    if (r.moved?.length > 0) $("cleanup-go").focus();
  } catch (e) { showAdminError(e, "maintain"); }
}

/** Gives up the files of empty or not mounted folders: counts first, then asks. */
async function keptGo() {
  const q = state.source?.data;
  if (!q) return;
  report("");
  try {
    const p = await cleanUp(state.connection, q.id, { probe: true, kept: true });
    if (!window.confirm(tx("cleanup.kept_question", { title: p.title_removed.length }))) return;
    const r = await cleanUp(state.connection, q.id, { kept: true });
    report(fieldText(r, "message"));
    state.list.items = [];
    await showSource(q.id);
    showCleanUp(r);
  } catch (e) { showAdminError(e, "maintain"); }
}

async function cleanUpGo() {
  const q = state.source?.data, p = state.source?.probe;
  if (!q || !p) return;
  if (!window.confirm(tx("cleanup.question", { count: p.moved.length, target: p.target, title: p.title_removed.length }))) return;
  report("");
  lock($("cleanup-go"));
  try {
    const r = await cleanUp(state.connection, q.id);
    report(fieldText(r, "message"));
    state.list.items = [];
    await showSource(q.id);
    showCleanUp(r);
  } catch (e) { showAdminError(e, "maintain"); }
}

function showCleanUp(r) {
  const [header, ...rest] = cleanUpLines(r);
  $("cleanup-result").hidden = false;
  $("cleanup-result").replaceChildren(...[el("p", {}, header),
    r.moved?.length ? el("details", {}, el("summary", {}, tx(r.probe ? "cleanup.would_move" : "cleanup.moved", { target: r.target, count: r.moved.length })), el("ul", {}, r.moved.map((p) => el("li", {}, p)))) : null,
    rest.length ? el("ul", {}, rest.map((t) => el("li", {}, t))) : null].filter(Boolean));
}

async function showServer() {
  report("");
  stopPlayback();
  show("server");
  try {
    const s = await serverState(state.connection);
    state.info = s.info;
    linesAsList($("server-snapshot"), serverLines(s));
    showProgress(s.health);
    showUpdate();
    const full = busy(s.info?.load);
    $("server-load").hidden = !full;
    $("server-load").textContent = full ? tx("server.busy") : "";
  } catch (e) { showError(e); }
}

// Progress in one line (server session 45, job 39 item 2): ingest, technical data, backup, check, each with its
// status and next step; each part links to its page (links, so reachable with Tab and Enter). While an ingest
// runs, poll every 3 s as long as the server page is open; read aloud only on a change (announcer).
let progressTimer = null;

async function showProgress(health) {
  clearTimeout(progressTimer);
  progressTimer = null;
  let g = health;
  // `/settings` needs `manage`; without the permission (or on an older server) only the parts from /health remain
  const e = await getSettings(state.connection).catch(() => null);
  if (!g) g = (await serverState(state.connection).catch(() => null))?.health;
  const f = progressLine({ settings: e, health: g });
  const list = $("progress-line");
  list.hidden = !f.parts.length;
  list.replaceChildren(...f.parts.map((t) => el("li", { class: t.warning ? "warning" : null },
    el("a", { href: t.target }, t.name), `: ${t.snapshot}`, t.next && t.next !== "–" ? el("span", { class: "muted" }, ` – ${t.next}`) : null)));
  if (f.parts.length) announceStatus("progress", f.state, tx("server.progress_read_aloud", { text: f.text }));
  state.progressLine = { parts: f.parts.length, running: f.running, state: f.state };
  if (f.running) {
    progressTimer = setTimeout(() => {
      progressTimer = null;
      if (!$("view-server").hidden) showProgress();
    }, 3000);
  }
}

// Update (server session 32): only with `manage`; without the permission (or on an older server)
// the section stays hidden. While a run is in progress poll every 2 s, also across the restart.
let updateFollower = false, updateTimer = null;

async function showUpdate(snapshot) {
  let a = snapshot;
  if (!a) {
    try { a = await getUpdate(state.connection); } catch (e) {
      if (updateFollower) return followUpdate();   // server is restarting
      $("update").hidden = true;
      return;
    }
  }
  $("update").hidden = false;
  linesAsList($("update-snapshot"), updateLines(a));
  if (updateFollower || a.state === "running") {
    announceStatus("update", `${a.state}/${a.step || ""}`,
      `${tx("server.update_header")}: ${updateLines(a).filter(([k]) => k === tx("admin.snapshot") || k === tx("update.reason")).map(([, w]) => w).join(", ")}`);
  }
  const version = installable(a);
  const button = $("update-install");
  button.hidden = !version;
  button.dataset.version = version || "";
  button.textContent = version ? tx("update.version_install", { version }) : tx("server.install");
  // waited in vain for the end of a stream: offer "anyway" explicitly
  const despite = $("update-despite-stream");
  despite.hidden = !(version && despiteStreamOffer(a));
  despite.dataset.version = version || "";
  lock($("update-check"), !a.channel || a.state === "running");
  const offer = channelTrustOffer(a);
  $("channel-certificate-view").hidden = !offer.view;
  $("channel-trust-remove").hidden = !offer.remove;
  if (!offer.view) $("channel-certificate").hidden = true;
  if (a.state === "running") return followUpdate();
  if (updateFollower) {
    updateFollower = false;
    report(a.state === "done" ? tx(a.restart_needed ? "update.done_restart" : "update.done", { version: a.version })
      : tx("update.state", { state: updateStateText(a.state) }), a.state === "done" ? "" : "warning");
  }
}

function followUpdate() {
  if (updateTimer) return;
  updateTimer = setTimeout(() => {
    updateTimer = null;
    if (!$("view-server").hidden) showUpdate();
  }, 2000);
}

async function updateNow() {
  const button = $("update-check");
  lock(button);
  try { await showUpdate(await checkUpdate(state.connection)); }
  catch (e) { lock(button, false); showAdminError(e, "manage"); }
}

async function startUpdate(_, despiteStream = false) {
  const version = $("update-install").dataset.version;
  const question = despiteStream
    ? tx("update.despite_question", { version })
    : tx("update.install_question", { version });
  if (!version || !window.confirm(question)) return;
  try {
    const a = await installUpdate(state.connection, version, { despiteStream });
    updateFollower = true;
    await showUpdate(a);
  } catch (e) {
    // already waited in vain once, and a stream is still running: the "anyway" button is there now
    if (e instanceof ProtocolError && e.code === "stream_running") { report(e.message, "warning"); return showUpdate(); }
    showAdminError(e, "manage");
  }
}

// Certificate of the channel (server session 53): view, compare the fingerprint, confirm. Exactly the fingerprint shown
// is confirmed; the server reads the certificate again and saves only if it is the same.
async function showChannelCertificate() {
  const button = $("channel-certificate-view");
  lock(button);
  try {
    const z = await getChannelCertificate(state.connection);
    const a = await getUpdate(state.connection).catch(() => null);
    linesAsList($("channel-certificate-snapshot"), channelCertificateLines(z));
    const confirm = $("channel-trust-confirm");
    const isOpen = !z.system_trusted && !z.trusted && channelTrustOffer(a).confirm;
    confirm.hidden = !isOpen;
    confirm.dataset.fingerprint = isOpen ? z.fingerprint : "";
    confirm.dataset.computer = `${z.computer}:${z.port}`;
    $("channel-certificate-hint").hidden = !isOpen;
    $("channel-certificate").hidden = false;
    $("channel-certificate").querySelector("h4").focus();
    announceStatus("channel-certificate", z.fingerprint, z.system_trusted ? tx("channel.system")
      : z.trusted ? tx("channel.trusted") : tx("channel.not_trusted", { fingerprint: fingerprintGroups(z.fingerprint) }));
  } catch (e) {
    showAdminError(e, "manage");
  } finally {
    lock(button, false);
  }
}

async function confirmChannelTrust() {
  const button = $("channel-trust-confirm");
  const f = button.dataset.fingerprint;
  if (!f || !window.confirm(tx("channel.confirm_question", { fingerprint: fingerprintGroups(f), computer: button.dataset.computer }))) return;
  lock(button);
  try {
    const a = await setChannelTrust(state.connection, f);
    $("channel-certificate").hidden = true;
    await showUpdate(a);
    report(a.reason ? tx("channel.saved_unreadable", { reason: fieldText(a, "detail") || a.reason }) : tx("channel.confirmed"),
      a.reason ? "warning" : "");
  } catch (e) {
    showAdminError(e, "manage");
  } finally {
    lock(button, false);
  }
}

async function removeTrust() {
  if (!window.confirm(tx("channel.remove_question"))) return;
  try {
    await removeChannelTrust(state.connection);
    $("channel-certificate").hidden = true;
    // check again right away so the reason matches the current trust
    await showUpdate(await checkUpdate(state.connection));
    report(tx("channel.removed"));
  } catch (e) { showAdminError(e, "manage"); }
}

function markNavigation() {
  const target = location.hash.replace(/^#\/?/, "").split("/")[0];
  for (const a of document.querySelectorAll("#navigation a")) {
    const route = a.getAttribute("href").replace(/^#\/?/, "");
    if (route === target || (!route && (target === "" || target === "title" || target === "review"))) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  }
}

// MARK: 4. Title

function browserCapabilities() {
  if (!state.browser) state.browser = getBrowserCapabilities();
  return state.browser;
}

async function showTitle(id) {
  stopPlayback();
  // clear before switching: the focus jumps to this heading, and it should not name the previous title
  $("title-name").textContent = tx("title.loading");
  show("title");
  report("");
  $("title-line").textContent = "";
  $("metadata").hidden = true;
  $("metadata").replaceChildren();
  $("variants").replaceChildren();
  $("detect-section").hidden = true;
  $("detect-snapshot").textContent = "";
  $("offer").hidden = true;
  $("player-section").hidden = true;
  $("resume-hint").textContent = "";
  $("watchlist-toggle").hidden = true;
  showBackground(null);
  showPoster(null, null);
  try {
    const t = await fetchTitle(state.connection, id);
    state.title = t;
    const i = t.identity || {};
    $("title-name").textContent = i.title || t.id;
    // if the focus is still on the heading, read the loaded name aloud (the heading itself is no live region)
    if (document.activeElement === $("title-name")) say(i.title || t.id);
    $("title-line").textContent = [i.year, i.original_title && i.original_title !== i.title ? i.original_title : null,
      i.runtime_expected ? time(i.runtime_expected) : null, statusText(i.status), t.id].filter(Boolean).join(" · ");
    const lines = metadataLines(t.metadata);
    $("metadata").replaceChildren(...lines.flatMap(([k, w]) => [el("dt", {}, k), el("dd", {}, w)]));
    $("metadata").hidden = !lines.length;
    $("variants").replaceChildren(variantTable(t.variants || []));
    showDetect(t);
    const f = await getProgress(state.connection, t.id).catch(() => null);
    if (f && !f.watched && f.position > 5) $("resume-hint").textContent = tx("title.resume_on", { time: time(f.position) });
    if (t.images?.backdrop) loadBackground(t);
    loadPoster(t);
    // Newer servers include `watchlisted` in the detail view, older ones only via GET /lists/watchlist/{id}
    const g = typeof t.watchlisted === "boolean" ? t.watchlisted : await isOnWatchlist(state.connection, t.id).catch(() => null);
    if (g !== null && state.title?.id === t.id) showWatchlistAdd(g);
  } catch (e) { showError(e); }
}

/** Landscape image above the title (`images.backdrop`); frees the blob URL of the previous page. */
function showBackground(blob) {
  const image = $("backdrop-image");
  if (state.backgroundUrl) URL.revokeObjectURL(state.backgroundUrl);
  state.backgroundUrl = blob ? URL.createObjectURL(blob) : null;
  if (state.backgroundUrl) image.src = state.backgroundUrl; else image.removeAttribute("src");
  $("backdrop").hidden = !blob;
}

/**
 * Poster with image attribution below the title. `display` from `posterDisplay`; when fitted (thumbnail, candidate
 * image) the whole image is shown; the attribution names author, license and source with links (https only).
 */
function showPoster(blob, display, name) {
  const image = $("poster-image");
  if (state.posterUrl) URL.revokeObjectURL(state.posterUrl);
  state.posterUrl = blob ? URL.createObjectURL(blob) : null;
  state.poster = blob && display ? { origin: display.origin, fitted: display.fitted, attribution: (display.attribution || []).map((n) => n.kind) } : null;
  if (state.posterUrl) image.src = state.posterUrl; else image.removeAttribute("src");
  image.alt = blob && name ? tx("image.poster", { title: name }) : "";
  $("poster").classList.toggle("fitted", !!(blob && display?.fitted));
  const line = $("poster-attribution");
  line.replaceChildren();
  if (blob && display) {
    const fallback = display.origin === "candidate" ? tx("image.fallback_candidate") : display.origin === "thumbnail" ? tx("image.fallback_thumbnail") : null;
    const parts = (display.attribution || []).map((n) => n.address
      ? el("a", { href: n.address, target: "_blank", rel: "noopener noreferrer" }, n.text) : n.text);
    if (parts.length) line.append(`${tx("image.attribution")} `, ...parts.flatMap((x, i) => (i ? [" · ", x] : [x])));
    if (fallback) line.append(parts.length ? ` (${fallback})` : fallback);
  }
  $("poster").hidden = !blob;
}

async function loadPoster(t) {
  const display = posterDisplay(t.images);
  if (!display) return;
  const blob = await state.connection.image(display.path).catch(() => null);
  if (state.title?.id === t.id) showPoster(blob, display, t.identity?.title || t.id);
}

async function loadBackground(t) {
  const blob = await state.connection.image(t.images.backdrop).catch(() => null);
  if (state.title?.id === t.id) showBackground(blob);
}

/** "Add to watchlist"/"On watchlist" button; hidden if the server does not know a watchlist. */
function showWatchlistAdd(watchlisted) {
  const k = $("watchlist-toggle");
  k.hidden = false;
  k.replaceChildren(el("span", { "aria-hidden": "true" }, watchlisted ? "★ " : "☆ "), tx(watchlisted ? "title.watchlisted" : "title.watchlist_add"));
  // same name, state via aria-pressed (VoiceOver: "Watchlist, toggle button, on")
  k.setAttribute("aria-label", tx("title.watchlist_add"));
  k.setAttribute("aria-pressed", String(watchlisted));
}

async function toggleWatchlist() {
  const t = state.title;
  if (!t) return;
  const was = $("watchlist-toggle").getAttribute("aria-pressed") === "true";
  try {
    if (was) await removeFromWatchlist(state.connection, t.id); else await addToWatchlist(state.connection, t.id);
    showWatchlistAdd(!was);
    const e = state.list.items.find((x) => x.id === t.id);
    if (e) e.watchlisted = !was;
    if (state.list.onlyWatchlisted) state.list.items = [];
  } catch (e) { showError(e); }
}

function variantTable(variants) {
  const lines = variants.map((d) => {
    const tk = d.tech || {};
    const v = tk.video;
    const video = v ? [v.codec, v.width && v.height ? `${v.width}×${v.height}` : null, v.frame_rate ? `${v.frame_rate} fps` : null,
      (v.hdr || []).join("/") || null, v.interlaced ? "interlaced" : null].filter(Boolean).join(", ") : "–";
    const audio = (tk.audio || []).map((a) => `${a.track}: ${a.codec}${a.core ? `(${a.core})` : ""} ${a.channels ?? "?"}ch ${a.language ?? "?"}${a.standard ? " *" : ""}`);
    const subs = (tk.subtitles || []).map((u) => `${u.track}: ${u.format} ${u.language ?? "?"}${u.forced ? ` (${tx("track.forced")})` : ""}`);
    const places = d.locations || [];
    return el("tr", {},
      el("td", {}, d.label || d.id, el("br"), el("span", { class: "muted" }, [d.id, d.role, d.origin].filter(Boolean).join(" · "))),
      el("td", {}, d.kind, el("br"), el("span", { class: "muted" }, tk.container || "")),
      el("td", {}, gb(d.size), el("br"), el("span", { class: "muted" }, time(tk.duration))),
      el("td", {}, video, tk.chapter_count ? el("div", { class: "muted" }, tx("title.chapter_count", { count: tk.chapter_count })) : null),
      el("td", {}, audio.length ? audio.map((x) => el("div", {}, x)) : "–"),
      el("td", {}, subs.length ? subs.map((x) => el("div", {}, x)) : "–"),
      el("td", {}, tx("title.places_reachable", { reachable: places.filter((o) => o.reachable).length, all: places.length })),
    );
  });
  return el("div", { class: "table-frame" }, el("table", { class: "table" },
    el("thead", {}, el("tr", {}, ["variant", "file", "size", "video", "audio", "subtitles", "places"].map((h) => el("th", {}, tx(`table.${h}`))))),
    el("tbody", {}, lines)));
}

// MARK: Recognize subtitles (server session 47, job 41 item 2)

/** Permissions of the token: from `GET /me`, otherwise from the pairing. */
async function permissions() {
  if (!state.permissions) state.permissions = await ownPermissions(state.connection).catch(() => null) || state.saved?.permissions || [];
  return state.permissions;
}

/** Form below the variants: every image track of a file (not in a disc image), only with `manage`. */
async function showDetect(t) {
  const tracks = (t.variants || []).flatMap((f) => recognizableTracks(f).map((u) => ({ fileId: f.id, label: f.label, u })));
  state.detect = { titleId: t.id, tracks, created: null };
  if (!tracks.length || !mayRecognize(await permissions()) || state.title?.id !== t.id) return;
  $("detect-track").replaceChildren(...tracks.map((x, i) => el("option", { value: String(i) },
    `${x.label && x.label !== x.fileId ? `${x.label} (${x.fileId})` : x.fileId} · ${tx("detect.track")} ${x.u.track}: ${x.u.format} ${x.u.language || UNDETERMINED}${x.u.forced ? ` (${tx("track.forced")})` : ""}`)));
  $("detect-language").value = "";
  lock($("detect-go"), false);
  $("detect-section").hidden = false;
}

async function detectGo() {
  const e = state.detect;
  const x = e?.tracks[Number($("detect-track").value)];
  if (!x) return;
  const language = $("detect-language").value.trim();
  if (!window.confirm(tx("detect.question", { track: x.u.track, file: x.fileId }))) return;
  report("");
  lock($("detect-go"));
  try {
    const r = await recognizeSubtitles(state.connection, x.fileId, x.u.track, { language: language || undefined });
    e.created = r.job;
    const u = await jobsOverview(state.connection).catch(() => null);
    const step = nextStep(r.job, u);
    const text = (r.new ? tx("detect.created", { id: r.job.id, status: jobStatus(r.job.status), language: r.job.parameter?.language || tx("detect.the_track") })
      : tx("detect.already_open", { id: r.job.id, status: jobStatus(r.job.status) })) + " " + tx("detect.progress")
      + (step ? " " + tx("jobs.next_step", { step }) : "");
    // role=status reads it aloud; not additionally via say(), otherwise twice
    $("detect-snapshot").textContent = text;
  } catch (err) {
    showAdminError(err, "maintain");
  } finally {
    lock($("detect-go"), false);
  }
}

// MARK: Playback (W1 to W8)

async function startPlayback() {
  const t = state.title;
  if (!t) return;
  report("");
  const b = browserCapabilities();
  const languages = getBrowserLanguages();
  let response;
  try {
    response = await negotiate(state.connection, {
      titleId: t.id, capabilities: b.capabilities, languages, deviceId: state.saved?.deviceId,
    });
  } catch (e) { showError(e); return; }
  state.response = response;
  const { offer } = chooseOffer(response, b);
  showOffer(response, offer, b);
  if (!offer) return;
  state.offer = offer;
  await begin(t, offer, languages);
}

function showOffer(response, offer, b) {
  const box = $("offer");
  box.hidden = false;
  if (!offer) {
    const reasons = explainRejection(response);
    const onlyHls = (response.offers || []).some((a) => a.protocol === "hls") && !b.canHls;
    box.replaceChildren(...[
      el("strong", {}, tx("play.not")),
      el("p", {}, tx("play.in_the_app")),
      onlyHls ? el("p", {}, tx("play.only_hls")) : null,
      reasons.length ? el("ul", {}, reasons.map((g) => el("li", {}, g))) : el("p", {}, tx("play.no_reasons")),
      el("p", { class: "muted" }, tx("play.reported", { container: b.capabilities.container.join(", ") || "–",
        video: b.capabilities.video.join(", ") || "–", audio: b.capabilities.audio.join(", ") || "–" })),
    ].filter(Boolean));
    // the focus stays on "Play": without an announcement VoiceOver said nothing after the press (server session 50)
    say([tx("play.not"), reasons[0] && `${reasons[0].replace(/[.!]$/, "")}.`, tx("play.in_the_app_short")].filter(Boolean).join(" "));
    return;
  }
  const e = offer.limitations || [];
  box.replaceChildren(...[
    el("div", {}, el("strong", {}, tx("play.offer", { rank: offer.rank, kind: offer.kind })),
      ` · ${offer.protocol} · ${offer.container || "?"} · ${offer.video_codec || "?"} · ${offer.hdr_effective || "sdr"} · `,
      el("span", { class: `marker ${offer.suitability === "full" ? "confirmed" : "suggestion"}` }, offer.suitability)),
    e.length ? el("ul", {}, e.map((x) => el("li", {}, fieldText(x, "text") || x.code))) : null,
    el("div", { class: "muted" }, tx("play.audio_in_offer", { audio: (offer.audio || []).map((a) => `${a.track} ${a.codec} ${a.language ?? "?"}`).join(", ") || "–" })),
  ].filter(Boolean));
}

/**
 * Show the offset of the variant (`/files/{id}/offset`). The browser cannot shift audio against the
 * picture; the app applies it, the reference web client only shows what is stored.
 */
async function showOffset(fileId) {
  $("offset-snapshot").textContent = "";
  if (!fileId) return;
  const x = await getOffset(state.connection, fileId).catch(() => null);
  const text = offsetText(x);
  if (text) $("offset-snapshot").textContent = tx("title.offset", { text });
}

async function begin(t, offer, languages) {
  const video = $("video");
  $("player-section").hidden = false;
  const snapshot = await getProgress(state.connection, t.id).catch(() => null);
  const startAt = snapshot && !snapshot.watched && snapshot.position > 5 ? snapshot.position : 0;

  // K6: give the access URL only to the video, do not display or log it.
  state.textChoice = { manual: false, auto: false };
  video.src = state.connection.url(offer.url);
  video.addEventListener("loadedmetadata", () => {
    if (startAt > 0 && startAt < (video.duration || Infinity) - 5) {
      video.currentTime = startAt;
      $("resume-hint").textContent = tx("title.resumed_on", { time: time(startAt) });
    }
    fillAudioTracks(languages);
    fillSubtitles();
    loadImageTracks(offer);
  }, { once: true });

  const m = new ProgressReporter({
    connection: state.connection, titleId: t.id, fileId: offer.file_id,
    snapshot: () => ({ position: video.currentTime, duration: video.duration }),
    onMessage: (r) => {
      $("progress-snapshot").textContent = r.error
        ? tx("progress.not_saved", { error: errorText(r.error) })
        : r.stale ? tx("progress.stale") : tx("progress.saved", { time: time(r.position) });
    },
  });
  state.reporter = m;
  m.start();

  loadChapter(offer);
  showOffset(offer.file_id);
  try { await video.play(); } catch { /* autoplay blocked: the user starts via the controls */ }
}

function stopPlayback() {
  stopImageSubs();
  state.imageSubs = { ...state.imageSubs, fileId: null, tracks: [], track: null, auto: false };
  const m = state.reporter;
  if (m) { m.report("leave", { force: true }); m.stop(); }
  state.reporter = null;
  state.offer = null;
  const video = $("video");
  if (video && video.getAttribute("src")) {
    video.pause();
    video.removeAttribute("src");
    video.load();
  }
}

function fillAudioTracks(languages) {
  const video = $("video");
  const sel = $("audioTrack");
  const tracks = video.audioTracks ? Array.from(video.audioTracks) : [];
  if (!tracks.length) {
    sel.replaceChildren(el("option", {}, tx("track.only_one")));
    sel.disabled = true;
    return;
  }
  sel.disabled = false;
  // W8: preselect by preferred language, otherwise the default track of the playlist.
  const best = bestTrack(tracks, languages);
  if (best >= 0 && !tracks[best].enabled) tracks.forEach((s, i) => { s.enabled = i === best; });
  sel.replaceChildren(...tracks.map((s, i) => el("option", { value: String(i), selected: s.enabled },
    `${s.label || tx("detect.track")}${s.language ? ` (${s.language})` : ""}`)));
}

/** Show text track `index` (in video.textTracks), all others off; null: none. */
function showTextTrack(index) {
  Array.from($("video").textTracks || []).forEach((t, i) => {
    if (["subtitles", "captions", "forced"].includes(t.kind)) t.mode = i === index ? "showing" : "disabled";
  });
}

/**
 * Default of the subtitle group (W8 for subtitles): as long as the user has chosen nothing in this film, the
 * remembered language, otherwise forced subtitles in the audio language. If an image track is running, it stays.
 */
function applyTextDefault() {
  if (state.textChoice.manual || state.imageSubs.track !== null) return;
  const tracks = textTracks($("video").textTracks);
  if (!tracks.length) return;
  const v = defaultTextTrack(tracks, { choice: loadSubtitleChoice(), audioLanguage: audioLanguage() });
  showTextTrack(v.index);
  state.textChoice = { manual: false, auto: v.auto };
}

function fillSubtitles() {
  applyTextDefault();
  const video = $("video");
  const sel = $("subtitles");
  const tracks = textTracks(video.textTracks);
  const images = state.imageSubs.tracks;
  const selected = state.imageSubs.track;
  const list = Array.from(video.textTracks || []);
  sel.replaceChildren(el("option", { value: "" }, tx(tracks.length || images.length ? "track.off" : "track.no_in_stream")),
    ...tracks.map((s) => el("option", { value: String(s.index), selected: list[s.index]?.mode === "showing" && selected === null },
      textTrackText(s) + (state.textChoice.auto && list[s.index]?.mode === "showing" ? ` · ${tx("track.automatic")}` : ""))),
    ...images.map((b) => el("option", { value: `b:${b.track}`, selected: selected === b.track }, trackText(b))));
  sel.disabled = !tracks.length && !images.length;
}

// MARK: Image subtitles (W6)

/** Audio language for choosing the forced track: the browser's active track, otherwise the first in the offer. */
function audioLanguage() {
  const t = Array.from($("video").audioTracks || []).find((x) => x.enabled);
  return t?.language || state.offer?.audio?.[0]?.language || getBrowserLanguages()[0] || null;
}

/**
 * Fetch the image tracks of the variant (one request, for a conversion without its own at most two more) and add
 * them to the selection. If the browser shows no subtitles of its own, the client picks the forced track of the audio language.
 */
async function loadImageTracks(offer) {
  if (!(state.info?.extensions || []).includes("subtitle_images")) return;
  let r;
  try { r = await imageTracksForPlayback(state.connection, offer.file_id); } catch { return; }
  if (state.offer !== offer) return;
  state.imageSubs = { ...state.imageSubs, fileId: r.fileId, tracks: r.tracks };
  const textOn = Array.from($("video").textTracks || []).some((t) => t.mode === "showing");
  const auto = textOn ? null : forcedTrack(r.tracks, audioLanguage());
  if (auto !== null) chooseImageTrack(auto, { auto: true });
  fillSubtitles();
}

function stopImageSubs() {
  const b = state.imageSubs;
  b.cancel?.abort();
  b.loader?.stop();
  $("imageSubs").replaceChildren();
  $("imageSubs-snapshot").textContent = "";
  state.imageSubs = { ...b, track: null, auto: false, plan: null, loader: null, cancel: null, visible: [], snapshot: null };
}

/** Choose a track: fetch the schedule (on 503 wait with progress), then draw above the video. */
async function chooseImageTrack(track, { auto = false } = {}) {
  stopImageSubs();
  const b = state.imageSubs;
  const cancel = new AbortController();
  const loader = new ImageLoader({
    fetch: async (e, signal) => {
      const blob = await state.connection.image(e.image, { signal });
      return blob ? URL.createObjectURL(blob) : null;
    },
    release: (url) => URL.revokeObjectURL(url),
    onDone: () => renderImageSubs(),
    onError: (e, f) => { $("imageSubs-snapshot").textContent = tx("imagesubs.image_missing", { number: e.number, error: errorText(f) }); },
  });
  state.imageSubs = { ...b, track, auto, cancel, loader, snapshot: "loading" };
  $("imageSubs-snapshot").textContent = tx("imagesubs.loading");
  try {
    const plan = await awaitSchedule(state.connection, b.fileId, track, {
      signal: cancel.signal,
      onWait: (w) => {
        state.imageSubs.snapshot = `being_read ${w.percent}`;
        $("imageSubs-snapshot").textContent = tx(w.before ? "imagesubs.reads_aloud" : "imagesubs.reads", { percent: Math.round(w.percent), before: w.before, seconds: w.seconds });
      },
    });
    if (state.imageSubs.cancel !== cancel) return;
    state.imageSubs.plan = plan;
    state.imageSubs.snapshot = "ready";
    $("imageSubs-snapshot").textContent = auto ? tx("imagesubs.forced") : "";
    renderImageSubs();
  } catch (e) {
    if (e?.name === "AbortError") return;
    state.imageSubs.snapshot = "error";
    $("imageSubs-snapshot").textContent = tx("imagesubs.error", { error: errorText(e) });
  }
}

/** Set the visible images and preload the next ones; on every time change and resize. */
function renderImageSubs() {
  const b = state.imageSubs;
  const layer = $("imageSubs");
  if (!b.plan || !b.loader) return;
  const video = $("video");
  const t = video.currentTime;
  b.loader.wishes(b.plan.stock(t));
  const r = contentRect(video.clientWidth, video.clientHeight, video.videoWidth, video.videoHeight);
  const visible = [];
  const children = [];
  for (const e of b.plan.active(t)) {
    const url = b.loader.value(e.number);
    if (!url) continue;   // not loaded yet: better nothing for a moment than a wrong image
    const l = placement(e, b.plan.resolution, r);
    let img = layer.querySelector(`img[data-number="${e.number}"]`);
    if (!img) img = el("img", { alt: "", "data-number": String(e.number), src: url });
    Object.assign(img.style, { left: `${l.x}px`, top: `${l.y}px`, width: `${l.width}px`, height: `${l.height}px` });
    children.push(img);
    visible.push({ number: e.number, x: Math.round(l.x), y: Math.round(l.y), width: Math.round(l.width), height: Math.round(l.height) });
  }
  layer.replaceChildren(...children);
  b.visible = visible;
}

async function loadChapter(offer) {
  const list = $("chapters");
  const hint = $("chapters-hint");
  list.replaceChildren();
  hint.hidden = true;
  try {
    const k = await fetchChapters(state.connection, offer.file_id);
    state.chapters = k;
    if (k === null) {
      hint.textContent = tx("chapters.unknown");
      hint.hidden = false;
      return;
    }
    if (!k.length) { hint.textContent = tx("chapters.none"); hint.hidden = false; return; }
    list.replaceChildren(...k.map((x) => el("li", {}, el("button", { type: "button", onclick: () => {
      $("video").currentTime = x.start;
      $("video").play().catch(() => {});
    } }, `${x.title || tx("chapters.number", { number: x.number })} · ${time(x.start)}`))));
  } catch (e) {
    hint.textContent = tx("chapters.error", { error: errorText(e) });
    hint.hidden = false;
  }
}

// MARK: Setup (server session 31)

async function showSetup() {
  report("");
  stopPlayback();
  show("setup");
  clearTimeout(state.setup?.timer);
  clearTimeout(state.setup?.ingestTimer);
  state.setup = { drives: [], suggestions: [], pairings: [], handled: [], timer: null, ingestTimer: null, ingest: null };
  $("setup-address").textContent = `${location.origin}${location.pathname}`;
  const withToken = !!state.connection?.token;
  $("setup-access").hidden = withToken;
  $("setup-next").hidden = !withToken;
  $("setup-sources").hidden = true;
  $("setup-ingest").hidden = true;
  if (!withToken) { $("setup-name").focus(); return; }
  await loadDrives();
  try {
    const e = await getSettings(state.connection);
    state.setup.settings = e;
    linesAsList($("setup-converter"), converterLines(e));
    renderBackupChoice();
  } catch (e) { linesAsList($("setup-converter"), [[tx("nav.settings"), errorText(e)]]); }
  loadPairings();
}

async function runSetup() {
  report("");
  try {
    const r = await setUp(state.connection, $("setup-name").value);
    const g = { base: state.connection.base, token: r.token, tokenId: r.token_id, permissions: r.permissions, key: r.key_fingerprint };
    state.saved = g; state.permissions = null;
    state.connection.token = g.token;
    saveConnection(g);
    state.info = { ...state.info, setup: "done" };
    renderConnectionState();
    loadProfile();
    // without hashchange (it would clear the message afterwards): set the address, show the page directly
    history.replaceState(null, "", "#/setup");
    markNavigation();
    await showSetup();
    report(tx("setup.access_created"));
    // the form is hidden now: continue with step 2 (otherwise the focus would fall to the top of the page)
    $("setup-folder").focus();
  } catch (e) {
    if (e instanceof ProtocolError && e.code === "already_set_up") {
      state.info = { ...state.info, setup: "done" };
      showPair();
      report(tx("setup.already_set_up"), "warning");
      return;
    }
    showError(e);
  }
}

/** Setup: choose the folder of the daily backup (server session 59; only servers that know `backup_folder`). */
function renderBackupChoice() {
  const e = state.setup?.settings;
  const suggestions = backupSuggestions(state.setup?.drives, e);
  $("setup-backup").hidden = !suggestions.length;
  if (!suggestions.length) return;
  // preselected: the first disk as long as no time is set, otherwise the current folder
  const disk = suggestions.find((x) => !x.now);
  const choice = e.backup_daily || !disk ? suggestions[0].path : disk.path;
  $("setup-backup-folder").replaceChildren(...suggestions.map((x) => el("option", { value: x.path, selected: x.path === choice }, x.text)));
  if (e.backup_daily) $("setup-backup-time").value = e.backup_daily;
  const hint = $("setup-backup-hint");
  hint.hidden = !!disk;
  hint.textContent = disk ? "" : tx("setup.backup_no_disk");
}

async function backupTurnOn() {
  report("");
  const e = state.setup?.settings;
  const folder = $("setup-backup-folder").value, time = $("setup-backup-time").value;
  const { change, error } = backupChange(e, folder, time);
  if (error) { report(`${tx("setup.backup_time")}: ${error}`, "warning"); $("setup-backup-time").focus(); return; }
  try {
    const fresh = Object.keys(change).length ? await changeSettings(state.connection, change) : e;
    state.setup.settings = fresh;
    linesAsList($("setup-converter"), converterLines(fresh));
    renderBackupChoice();
    report(tx("setup.backup_turned_on", { time: fresh.backup_daily, path: fresh.backup_folder }));
  } catch (f) { showAdminError(f, "manage"); }
}

async function loadDrives() {
  try {
    const lw = await fetchDrives(state.connection);
    state.setup.drives = lw;
    state.setup.suggestions = suggestionList(lw);
    renderDrives();
    if (state.setup.settings) renderBackupChoice();
  } catch (e) { showError(e); }
}

function renderDrives() {
  const ul = $("setup-drives");
  const { drives: lw, suggestions } = state.setup;
  const selected = suggestions.filter((x) => x.selected).map((x) => x.path);
  if (!lw.length) {
    ul.replaceChildren(el("li", { class: "muted" }, tx("setup.no_disk")));
    return;
  }
  ul.replaceChildren(...lw.map((l) => {
    const folders = suggestions.filter((x) => x.drive === l.path);
    const under = folders.length
      ? el("ul", {}, ...folders.map((x) => {
        const isCovered = covered(x.path, selected);
        const box = el("input", { type: "checkbox", checked: x.selected || x.is_source || isCovered, disabled: x.is_source || isCovered,
          onchange: (e) => { x.selected = e.target.checked; renderDrives(); } });
        return el("li", { class: isCovered ? "covered" : null },
          el("label", {}, box, x.path, el("span", { class: "muted" }, ` ${tx(x.videos === 1 ? "setup.one_video" : "setup.videos", { count: x.videos })}${x.is_source ? `, ${tx("setup.already_source")}` : ""}`)));
      }))
      : el("p", { class: "muted" }, tx(l.is_source ? "setup.already_source" : "setup.no_videos"));
    return el("li", {}, el("strong", {}, driveLine(l)), under);
  }));
}

async function adoptSources() {
  report("");
  const paths = state.setup.suggestions.filter((x) => x.selected && !x.is_source).map((x) => x.path);
  if (!paths.length) { report(tx("setup.folder_check"), "warning"); return; }
  const button = $("setup-adopt");
  lock(button);
  try {
    // Ingest state before: it is done only when `last` changes afterwards (core/setup.js)
    const before = (await getSettings(state.connection).catch(() => null))?.ingest?.last ?? null;
    const r = await createSources(state.connection, paths);
    const box = $("setup-sources");
    box.replaceChildren(...[
      r.created.length ? el("p", {}, tx("setup.added", { sources: r.created.map((q) => q.root || q.name || q.id).join(", ") })) : null,
      r.error.length ? el("ul", {}, ...r.error.map((f) => el("li", {}, `${f.path}: ${errorText(f.error)}`))) : null].filter(Boolean));
    box.hidden = false;
    say(box.textContent);
    await loadDrives();
    if (r.created.length) followIngest(before);
  } finally { lock(button, false); }
}

// Follow the ingest after "Adopt" (server session 53): every 2 s until it is done, visible below the result
// and read aloud on every change (step, end); at the end with the number of titles and the next step.
async function followIngest(before) {
  const e = state.setup;
  if (state.view !== "setup" || !e) return;
  clearTimeout(e.ingestTimer);
  const [settings, page] = await Promise.all([getSettings(state.connection).catch(() => null),
    titlesPage(state.connection, { limit: 1 }).catch(() => null)]);
  if (state.setup !== e) return;
  const s = ingestState(settings, { before, title: page?.total ?? page?.items?.length ?? null });
  const line = $("setup-ingest");
  line.hidden = false;
  line.textContent = s.text;
  e.ingest = s.state;
  announceStatus("setup-ingest", s.state, s.text);
  if (!s.done) e.ingestTimer = setTimeout(() => followIngest(before), 2000);
}

async function loadPairings() {
  if (state.view !== "setup" || !state.setup) return;
  try {
    const list = await pendingPairings(state.connection);
    for (const k of newPairings(state.setup.pairings.map((x) => x.id), list)) {
      say(tx("setup.pair_read_aloud", { device: pairingLine(k).device, code: codeSpoken(k.code) }));
    }
    // vanished ones: paired, expired or discarded? (otherwise the person setting up would only see that the code is gone)
    for (const k of vanishedPairings(state.setup.pairings, list)) {
      const st = await state.connection.get(`/pairing/${encodeURIComponent(k.id)}`).catch(() => null);
      const record = pairingEnd(k, st?.status);
      if (!record) continue;
      state.setup.handled.push({ record, ok: st.status === "paired" });
      say(record);
    }
    state.setup.pairings = list;
    const ul = $("setup-pairings");
    const handled = state.setup.handled.map((x) => el("li", { class: x.ok ? null : "warning" }, x.record));
    ul.replaceChildren(...(list.length ? list.map((k) => {
      const z = pairingLine(k);
      return el("li", {}, el("span", {}, z.device), el("span", { class: "code" }, z.code), el("span", { class: "muted" }, z.valid));
    }) : handled.length ? [] : [el("li", { class: "muted" }, tx("setup.no_device"))]), ...handled);
  } catch (e) {
    if (e instanceof ProtocolError && (e.status === 401 || e.status === 403)) return showError(e);
  }
  state.setup.timer = setTimeout(loadPairings, 3000);
}

// MARK: Pairing other devices (server session 86): #/pairing and a notice at the top of every page

const pairingWatch = { clock: null, list: [], watched: new Set(), off: false };

/** Pending pairings every 4 s while this browser has a token; without `manage` (403) once and then no more. */
async function observePairings() {
  clearTimeout(pairingWatch.clock);
  if (!state.connection?.token || pairingWatch.off) { renderPairings(); return; }
  try {
    const list = await pendingPairings(state.connection);
    for (const k of list) {
      if (pairingWatch.watched.has(k.id)) continue;
      pairingWatch.watched.add(k.id);
      // setup reads aloud itself (loadPairings)
      if (state.view !== "setup") {
        say(tx("pairing.read_aloud", { device: pairingLine(k).device, code: codeSpoken(k.code), identifier: k.identifier || "-" }));
      }
    }
    pairingWatch.list = list;
  } catch (e) {
    if (e instanceof ProtocolError && (e.status === 401 || e.status === 403)) {
      pairingWatch.off = true;
      pairingWatch.list = [];
      pairingWatch.noPermission = e.status === 403;
      renderPairings();
      return;
    }
  }
  renderPairings();
  pairingWatch.clock = setTimeout(observePairings, 4000);
}

/** One large item: device, code, identifier and remaining time, "Approve" button (if the server supports it). */
function pairingItem(k) {
  const z = pairingLine(k);
  const approveButton = canApprove(state.info) && !k.approved
    ? el("button", { type: "button", "aria-label": `${tx("pairing.approve")}: ${z.device}`, onclick: (e) => approve(k, e.currentTarget) }, tx("pairing.approve"))
    : null;
  return el("li", {},
    el("span", { class: "device" }, z.device),
    el("span", { class: "code", "aria-label": `${tx("pair.code")} ${codeSpoken(k.code)}` }, z.code),
    el("span", {}, el("span", { class: "identifier", title: tx("pairing.id_help") }, k.identifier ? tx("pairing.identifier", { identifier: k.identifier }) : ""),
      ` · ${z.valid}`, k.approved ? ` · ${tx("pairing.is_approved")}` : ""),
    el("span", { class: "buttons" }, approveButton));
}

function renderPairings() {
  const list = state.connection?.token ? pairingWatch.list : [];
  const ownPage = state.view === "pairing" || state.view === "setup";
  const hint = $("pairing-hint");
  hint.hidden = ownPage || list.length === 0;
  if (!hint.hidden) {
    $("pairing-hint-list").replaceChildren(...list.map(pairingItem),
      el("li", {}, el("a", { href: "#/pairing" }, tx("pairing.all"))));
  }
  if (state.view !== "pairing") return;
  const withToken = !!state.connection?.token;
  $("pairing-without-access").hidden = withToken && !pairingWatch.noPermission;
  const ul = $("pairing-list");
  ul.hidden = !withToken || pairingWatch.noPermission;
  // redraw only if something changed (otherwise a focused button loses the focus every 4 s)
  const key = JSON.stringify(list.map((k) => [k.id, k.approved, pairingLine(k).valid]));
  if (ul.dataset.snapshot === key) return;
  const focus = document.activeElement && ul.contains(document.activeElement) ? document.activeElement.getAttribute("aria-label") : null;
  ul.dataset.snapshot = key;
  ul.replaceChildren(...(list.length ? list.map(pairingItem) : [el("li", { class: "muted" }, tx("pairing.none"))]));
  if (focus) ul.querySelector(`[aria-label="${CSS.escape(focus)}"]`)?.focus();
}

function showPairing() {
  report("");
  stopPlayback();
  show("pairing");
  markNavigation();
  $("pairing-list").dataset.snapshot = "";
  if (pairingWatch.noPermission) report(withoutMarkers(tx("pairing.no_permission")), "warning");
  renderPairings();
  showAway();
  showInvitations();
  showKids();
}

// MARK: A change prepared by an assistant: #/confirm?action=...

async function showConfirm() {
  report("");
  stopPlayback();
  show("confirm");
  markNavigation();
  const go = $("confirm-go"), result = $("confirm-result"), a = preparedAction(location.hash);
  result.hidden = true;
  $("confirm-text").textContent = "";
  $("confirm-help").hidden = go.hidden = $("confirm-cancel").hidden = true;
  if (!a) { $("confirm-text").textContent = tx("confirm.invalid"); return; }
  let device;
  try { device = await preparedDevice(state.connection, a); } catch (e) { return showError(e); }
  if (device === null) { $("confirm-text").textContent = tx("confirm.no_device"); return; }
  $("confirm-text").textContent = preparedText(a, device);
  $("confirm-help").hidden = go.hidden = $("confirm-cancel").hidden = false;
  $("confirm-cancel").onclick = () => { location.hash = "#/"; };
  go.onclick = async () => {
    lock(go);
    try {
      const r = await runPrepared(state.connection, a);
      $("confirm-help").hidden = go.hidden = $("confirm-cancel").hidden = true;
      // The change is done: a reload must not offer it again
      history.replaceState(null, "", "#/");
      result.replaceChildren(...[tx("confirm.done"), r?.link && tx("confirm.link", { link: r.link }), r?.code && tx("confirm.code", { code: r.code })]
        .filter(Boolean).map((s) => el("p", {}, s)));
      result.hidden = false;
      result.focus();
    } catch (e) { showError(e); } finally { lock(go, false); }
  };
}

// MARK: Access from the internet (part of #/pairing)

async function showAway() {
  $("away").hidden = true;
  if (!state.connection?.token || pairingWatch.noPermission) return;
  let info;
  try { info = await awayInfo(state.connection); } catch (e) { return showError(e); }
  if (info) renderAway(info);
}

function renderAway(info) {
  const on = !!info.port;
  $("away-off").hidden = on;
  $("away-on").hidden = !on;
  $("away").hidden = false;
  $("away-result").textContent = "";
  $("away-use").hidden = true;
  $("away-enable").onclick = (e) => switchAway({ enabled: true }, e.currentTarget, "away.switched_on");
  if (!on) return;
  const base = new URL(state.connection.base || location.origin, location.href);
  $("away-router").replaceChildren(...textNode(awayRouter(info, base.port || "443")));
  $("away-container").hidden = !info.container;
  $("away-address").value = awayAddressText(info);
  $("away-port").value = info.port;
  $("away-privacy").hidden = $("away-check").hidden = !info.check_service;
  $("away-by-hand").hidden = !!info.check_service;
  $("away-privacy").textContent = info.check_service ? tx("away.privacy", { service: info.check_service }) : "";
  $("away-by-hand").replaceChildren(...textNode(tx("away.by_hand", { address: info.addresses[0] || `<${tx("away.your_address")}>:${info.port}` })));
  $("away-check").onclick = () => testAway(info);
  $("away-approval").checked = !!info.approval;
  $("away-approval").onchange = (e) => switchAway({ approval: e.currentTarget.checked }, e.currentTarget, e.currentTarget.checked ? "away.approval_on" : "away.approval_off");
  $("away-disable").onclick = (e) => {
    if (window.confirm(tx("away.disable_question"))) switchAway({ enabled: false }, e.currentTarget, "away.switched_off");
  };
  $("form-away-address").onsubmit = (e) => {
    e.preventDefault();
    switchAway({ addresses: awayAddresses($("away-address").value) }, e.submitter, "away.address_saved");
  };
  $("form-away-port").onsubmit = (e) => {
    e.preventDefault();
    if (Number($("away-port").value) === info.port || window.confirm(tx("away.port_question"))) switchAway({ port: Number($("away-port").value) }, e.submitter, "away.port_saved");
  };
}

async function switchAway(change, button, done) {
  report("");
  if (button) lock(button);
  try {
    const info = await changeAway(state.connection, change);
    renderAway(info);
    report(tx(done, { port: info.port ?? "" }));
    // The button may be gone now
    if ("enabled" in change) $("away-header").focus();
    // Whether invitations are possible is part of the self-description
    state.info = await state.connection.checkServer();
    await showInvitations();
  } catch (e) {
    showError(e);
    // The box shows what applies, not what was tried
    if ("approval" in change) $("away-approval").checked = !change.approval;
  } finally { if (button) lock(button, false); }
}

async function testAway(info) {
  const button = $("away-check"), result = $("away-result"), use = $("away-use");
  lock(button);
  use.hidden = true;
  result.className = "";
  result.textContent = tx("away.checking");
  try {
    const r = awayResult(await checkAway(state.connection), info);
    result.className = r.good ? "good" : "warning";
    result.replaceChildren(...textNode(r.text));
    if (r.use) {
      use.textContent = tx("away.use", { address: r.use });
      use.onclick = () => switchAway({ addresses: [r.use] }, use, "away.address_saved");
      use.hidden = false;
    }
  } catch (e) { result.textContent = ""; showError(e); } finally { lock(button, false); }
}

// MARK: Kids area: forgotten parent PIN, switching off (part of #/pairing, permission manage)

async function showKids() {
  $("kids").hidden = true;
  if (!state.connection?.token || pairingWatch.noPermission) return;
  try { $("kids").hidden = !(await kidsArea(state.connection))?.enabled; } catch { /* older server: no kids area */ }
}

async function saveParentPin(e) {
  e.preventDefault();
  try {
    await setParentPin(state.connection, $("kids-pin").value);
    report(tx("kids.pin_saved"));
  } catch (f) { showAdminError(f, "manage"); }
  $("kids-pin").value = "";
}

async function kidsOff() {
  if (!window.confirm(tx("kids.off_question"))) return;
  try {
    await switchKidsOff(state.connection);
    report(tx("kids.is_off"));
    await showKids();
    await loadProfile();
  } catch (f) { showAdminError(f, "manage"); }
}

// MARK: Inviting devices away from home (part of #/pairing)

async function showInvitations() {
  const on = canInvite(state.info);
  $("invite").hidden = !state.connection?.token || pairingWatch.noPermission;
  $("invite-off").hidden = on;
  $("invite-on").hidden = !on;
  $("invite-result").hidden = true;
  $("invite-link").value = "";
  $("invite-code").textContent = "";
  $("own").hidden = true;
  if ($("invite").hidden || !on) return;
  await showOwnDevices();
  // Opened directly, the page is faster than the header; without the choice nobody could give a child the right age rating
  const button = $("form-invite").querySelector("button");
  lock(button);
  try { state.profiles ??= await loadProfiles(state.connection); } catch (e) { return showError(e); }
  lock(button, false);
  const profiles = state.profiles?.profiles || [];
  $("invite-profile").replaceChildren(el("option", { value: "", selected: true }, tx("invite.new_profile")), ...profiles.map((p) => el("option", { value: p.id }, profileText(p))));
  $("invite-days").replaceChildren(...[1, 7, 30].map((n) => el("option", { value: n, selected: n === 7 }, n === 1 ? tx("invite.one_day") : tx("invite.n_days", { count: n }))));
  await loadInvitations();
}

async function showOwnDevices() {
  let list;
  try { list = await ownDevices(state.connection); } catch (e) { return showError(e); }
  state.ownDevices = list;
  const box = (g, field, text) => el("label", {}, el("input", { type: "checkbox", checked: !!g[field], "aria-label": `${tx(text)}: ${g.name}`, onchange: (e) => release(g, field, e.currentTarget) }), tx(text));
  $("own-list").replaceChildren(...(list.length ? list.map((g) => el("li", {}, el("strong", {}, g.name), box(g, "away_allowed", "own.away"), box(g, "may_invite", "own.invite")))
    : [el("li", { class: "muted" }, tx("own.none"))]));
  $("own").hidden = false;
}

async function release(g, field, box) {
  const on = box.checked;
  report("");
  lock(box);
  try {
    await releaseDevice(state.connection, g, { [field]: on });
    report(tx(`own.${field === "may_invite" ? "invite" : "away"}_${on ? "on" : "off"}`, { name: g.name }));
    if (field === "may_invite") await loadInvitations();
  } catch (e) { box.checked = !on; showError(e); } finally { lock(box, false); }
}

async function loadInvitations() {
  let list;
  try { list = await getInvitations(state.connection); } catch (e) {
    if (e instanceof ProtocolError && e.status === 403) { $("invite").hidden = true; return; }
    return showError(e);
  }
  $("invite-list").replaceChildren(...(list.length ? list.map((i) => {
    const z = invitationLine(i, state.profiles?.profiles, state.ownDevices);
    return el("li", {}, el("strong", {}, z.name), el("span", {}, z.state),
      z.waiting && el("button", { type: "button", "aria-label": `${tx("invite.approve")}: ${z.name}`, onclick: (e) => approveInvite(i, e.currentTarget) }, tx("invite.approve")),
      el("button", { type: "button", class: "quiet", "aria-label": `${z.action}: ${z.name}`, onclick: (e) => endInvite(i, z, e.currentTarget) }, z.action));
  }) : [el("li", { class: "muted" }, tx("invite.none"))]));
}

async function createInvite(e) {
  e.preventDefault();
  report("");
  const button = e.submitter || $("form-invite").querySelector("button");
  lock(button);
  try {
    const r = await invite(state.connection, { name: $("invite-name").value, profileId: $("invite-profile").value, validDays: Number($("invite-days").value) });
    $("invite-result-header").textContent = tx("invite.for", { name: r.invitation.name });
    $("invite-link").value = r.link;
    $("invite-code").textContent = r.code || "";
    $("invite-code-until").textContent = r.code ? tx("invite.code_until", { to: new Date(r.code_valid_until).toLocaleTimeString(locale(), { hour: "2-digit", minute: "2-digit" }) }) : "";
    $("invite-code-part").hidden = !r.code;
    $("invite-no-code").hidden = !!(r.code || r.long_code);
    $("invite-long").hidden = !r.long_code;
    $("invite-share").hidden = !navigator.share;
    $("invite-result").hidden = false;
    $("invite-name").value = "";
    $("invite-result").focus();
    await loadInvitations();
  } catch (x) { showError(x); } finally { lock(button, false); }
}

async function copyInvite() {
  const field = $("invite-link");
  try { await navigator.clipboard.writeText(field.value); report(tx("invite.copied")); } catch {
    field.focus();
    field.select();
    report(tx("invite.copy_by_hand"), "warning");
  }
}

async function shareInvite() {
  // Closing the system's sheet without choosing is not an error
  try { await navigator.share({ url: $("invite-link").value }); } catch (e) { if (e.name !== "AbortError") showError(e); }
}

async function approveInvite(i, button) {
  report("");
  lock(button);
  try {
    await approveInvitation(state.connection, i);
    report(tx("invite.approved", { name: i.name }));
    $("invite-name").focus();
    await loadInvitations();
  } catch (e) { showError(e); lock(button, false); }
}

async function endInvite(i, line, button) {
  if (line.question && !window.confirm(line.question)) return;
  report("");
  lock(button);
  try {
    await endInvitation(state.connection, i);
    report(tx("invite.ended", { name: i.name }));
    $("invite-name").focus();
    await loadInvitations();
  } catch (e) { showError(e); lock(button, false); }
}

async function approve(k, button) {
  report("");
  lock(button);
  try {
    await approvePairing(state.connection, k.id);
    report(tx("pairing.approved", { device: pairingLine(k).device, code: codeSpoken(k.code) }));
  } catch (e) { showError(e); } finally { lock(button, false); }
  observePairings();
}

// MARK: Flow

function openFromAddress() {
  markNavigation();
  const m = location.hash.match(/^#\/title\/(.+)$/);
  const q = location.hash.match(/^#\/sources(?:\/(.+))?$/);
  if (m) showTitle(decodeURIComponent(m[1]));
  else if (location.hash === "#/review") showCheck();
  else if (location.hash === "#/jobs") showJobs();
  else if (location.hash === "#/stills") showStills();
  else if (location.hash === "#/settings") showSettings();
  else if (q) showSources(q[1] ? decodeURIComponent(q[1]) : null);
  else if (location.hash === "#/server") showServer();
  else if (location.hash === "#/setup") showSetup();
  else if (isPairingAddress(location.hash)) showPairing();
  else if (isPreparedAddress(location.hash)) showConfirm();
  else showList();
  observePairings();
}

/** Escape (core/keyboard.js `escapeTarget`): closes what is open, from inside out; otherwise nothing. */
function onEscape(e) {
  if (e.key !== "Escape" || e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
  const a = document.activeElement;
  const openDetails = a?.closest?.("details[open]");
  const placement = {
    field: !!a?.matches?.('input[type="search"], select'),
    details: !!openDetails,
    preview: state.view === "jobs" && !$("enqueue-result").hidden && !isLocked($("enqueue-go")) ? "enqueue"
      : state.view === "sources" && state.source?.probe && !isLocked($("cleanup-go")) ? "cleanup" : null,
    source: state.view === "sources" && !$("source").hidden ? state.source?.data.id : null,
  };
  const z = escapeTarget(placement);
  if (!z) return;
  e.preventDefault();
  if (z.close === "details") {
    openDetails.open = false;
    openDetails.querySelector("summary")?.focus();
  } else if (z.close === "enqueue-result") {
    state.jobs.preview = null;
    $(z.focus).focus();   // move the focus first, then lock (otherwise "Enqueue" would stay reachable via aria-disabled)
    $("enqueue-result").hidden = true;
    lock($("enqueue-go"));
    say(tx("common.preview_discarded"));
  } else if (z.close === "cleanup-result") {
    state.source.probe = null;
    $(z.focus).focus();
    $("cleanup-result").hidden = true;
    lock($("cleanup-go"));
    say(tx("common.preview_discarded"));
  } else if (z.close === "source") {
    state.sourceBack = z.focus;
    location.hash = "#/sources";
  }
}

/** For the flow test and for inspection (console): what can be operated without a mouse, as numbers and names. */
function accessibility() {
  const visible = (e) => !!(e.offsetWidth || e.offsetHeight || e.getClientRects().length);
  const describe = (e) => (e ? `${e.tagName.toLowerCase()}${e.id ? `#${e.id}` : ""}` : null);
  const name = (e) => {
    const l = e.getAttribute("aria-label");
    if (l) return l.trim();
    const lb = e.getAttribute("aria-labelledby");
    if (lb) return lb.split(/\s+/).map((i) => document.getElementById(i)?.textContent || "").join(" ").trim();
    if (e.labels?.length) return Array.from(e.labels).map((x) => x.textContent).join(" ").trim();
    return (e.matches("input, select, textarea") ? "" : e.textContent || e.getAttribute("title") || "").trim();
  };
  const all = Array.from(document.querySelectorAll("a[href], button, input, select, textarea, summary, video[controls]"))
    .filter((e) => visible(e) && !e.disabled && e.tabIndex >= 0);
  const f = document.activeElement;
  return {
    view: state.view,
    focus: describe(f),
    focusText: (f?.textContent || "").trim().slice(0, 60),
    focusInView: !!f?.closest?.(`#view-${state.view}`),
    operable: all.length,
    withoutName: all.filter((e) => !name(e)).map(describe),
    positiveTabindex: document.querySelectorAll("[tabindex]:not([tabindex='-1']):not([tabindex='0'])").length,
    readAloud: $("readAloud").textContent,
    readAloudUrgent: $("readAloud-urgent").textContent,
  };
}

/**
 * Do not lose the focus: if the element with the focus disappears (view or form hidden, list redrawn), the focus
 * falls to the top of the page and Tab starts at the top again. Then move to the heading of the view. If it is only
 * locked (button during a request), back to the button as soon as it works again.
 */
function focusHold(e) {
  const old = e.target;
  if (e.relatedTarget || !(old instanceof HTMLElement) || old === document.body) return;
  setTimeout(() => {
    const now = document.activeElement;
    if (now && now !== document.body && now !== document.documentElement) return;
    const visible = old.isConnected && !!(old.offsetWidth || old.offsetHeight || old.getClientRects().length);
    if (!visible) { focusView(state.view); return; }
    if (!old.disabled) return;   // mouse click elsewhere: do nothing
    const to = Date.now() + 10000;
    const waitFor = () => {
      if (document.activeElement !== document.body) return;
      if (!old.isConnected) return focusView(state.view);
      if (!old.disabled) return old.focus();
      if (Date.now() < to) setTimeout(waitFor, 200);
    };
    waitFor();
  }, 0);
}

function wire() {
  document.addEventListener("keydown", onEscape);
  document.addEventListener("focusout", focusHold);
  document.addEventListener("click", lockedClick, true);
  $("form-connect").addEventListener("submit", (e) => { e.preventDefault(); connectTo($("address").value); });
  $("form-request").addEventListener("submit", (e) => { e.preventDefault(); askForPairing(); });
  $("form-confirm").addEventListener("submit", (e) => { e.preventDefault(); submitPairingCode(); });
  $("form-invite").addEventListener("submit", createInvite);
  $("form-kids-pin").addEventListener("submit", saveParentPin);
  $("kids-off").addEventListener("click", kidsOff);
  $("invite-copy").addEventListener("click", copyInvite);
  $("invite-share").addEventListener("click", shareInvite);
  $("form-token").addEventListener("submit", (e) => {
    e.preventDefault();
    const t = $("token").value.trim();
    if (!t) return;
    $("token").value = "";
    adoptToken({ token: t });
  });
  $("unpair").addEventListener("click", unpairThisDevice);
  $("profile").addEventListener("change", profileSelected);
  $("genre").addEventListener("change", () => { state.list.genre = $("genre").value; loadList({ fresh: true }); });
  $("sort").addEventListener("change", () => { state.list.sort = $("sort").value; loadList({ fresh: true }); });
  $("only-watchlisted").addEventListener("change", () => { state.list.onlyWatchlisted = $("only-watchlisted").checked; loadList({ fresh: true }); });
  $("watchlist-toggle").addEventListener("click", toggleWatchlist);
  $("search").addEventListener("input", () => {
    clearTimeout(searchTimer);
    // G8: at most every 150 ms while typing; 300 ms is calmer.
    searchTimer = setTimeout(() => { state.list.search = $("search").value.trim(); loadList({ fresh: true }); }, 300);
  });
  $("more").addEventListener("click", () => loadList());
  $("back").addEventListener("click", () => { location.hash = "#/"; });
  $("play").addEventListener("click", startPlayback);
  $("jobs-new-load").addEventListener("click", showJobs);
  $("stills-new-load").addEventListener("click", showStills);
  $("jobs-status").addEventListener("change", () => { state.jobs.status = $("jobs-status").value; loadJobs(); });
  $("jobs-more").addEventListener("click", () => loadJobs({ next: true }));
  $("jobs-kind").addEventListener("change", () => { state.jobs.kind = $("jobs-kind").value; loadJobs(); });
  $("form-detect").addEventListener("submit", (e) => { e.preventDefault(); detectGo(); });
  $("form-enqueue").addEventListener("submit", (e) => { e.preventDefault(); enqueuePreview(); });
  $("enqueue-cap").addEventListener("input", () => { lock($("enqueue-go")); });
  $("enqueue-thumbnails").addEventListener("change", () => { lock($("enqueue-go")); });
  $("enqueue-go").addEventListener("click", enqueueGo);
  $("form-settings").addEventListener("submit", (e) => { e.preventDefault(); saveSettings(); });
  $("settings-reset").addEventListener("click", resetSettings);
  $("form-tmdb").addEventListener("submit", (e) => { e.preventDefault(); saveTmdb(); });
  $("tmdb-turn-off").addEventListener("click", tmdbTurnOff);
  $("cleanup-preview").addEventListener("click", cleanUpPreview);
  $("cleanup-go").addEventListener("click", cleanUpGo);
  $("kept-go").addEventListener("click", keptGo);
  $("findings-load").addEventListener("click", findingsShow);
  $("scan-go").addEventListener("click", scanGo);
  $("content-load").addEventListener("click", () => showContent());
  $("content-more").addEventListener("click", () => showContent({ next: true }));
  $("server-new-load").addEventListener("click", showServer);
  $("update-check").addEventListener("click", updateNow);
  $("update-install").addEventListener("click", startUpdate);
  $("update-despite-stream").addEventListener("click", (e) => startUpdate(e, true));
  $("channel-certificate-view").addEventListener("click", showChannelCertificate);
  $("channel-trust-confirm").addEventListener("click", confirmChannelTrust);
  $("channel-trust-remove").addEventListener("click", removeTrust);
  $("form-setup").addEventListener("submit", (e) => { e.preventDefault(); runSetup(); });
  $("setup-search").addEventListener("click", loadDrives);
  $("setup-backup-on").addEventListener("click", backupTurnOn);
  $("setup-adopt").addEventListener("click", adoptSources);
  $("setup-done").addEventListener("click", () => { location.hash = "#/"; });
  $("audioTrack").addEventListener("change", (e) => {
    const tracks = Array.from($("video").audioTracks || []);
    const i = Number(e.target.value);
    tracks.forEach((s, j) => { s.enabled = j === i; });
    // forced subtitles follow the audio as long as they run automatically
    if (state.textChoice.auto || (!state.textChoice.manual && loadSubtitleChoice()?.off)) {
      const f = forcedTextTrack(textTracks($("video").textTracks), audioLanguage());
      showTextTrack(f);
      state.textChoice = { manual: false, auto: f !== null };
      fillSubtitles();
    }
  });
  $("subtitles").addEventListener("change", (e) => {
    const value = e.target.value;
    const text = value === "" || value.startsWith("b:") ? null : Number(value);
    showTextTrack(text);
    state.textChoice = { manual: true, auto: false };
    // remember for the next film: language and SDH or "off" (not image tracks and forced ones)
    if (!value.startsWith("b:")) {
      const w = choiceFrom(text === null ? null : textTracks($("video").textTracks).find((s) => s.index === text));
      if (w) saveSubtitleChoice(w);
    }
    if (value.startsWith("b:")) chooseImageTrack(Number(value.slice(2)));
    else stopImageSubs();
  });
  const video = $("video");
  video.addEventListener("timeupdate", renderImageSubs);
  video.addEventListener("seeked", renderImageSubs);
  if (typeof ResizeObserver === "function") new ResizeObserver(renderImageSubs).observe(video);
  // more precise than timeupdate (4 per second): per frame, where the browser supports it
  const perImage = () => { renderImageSubs(); video.requestVideoFrameCallback(perImage); };
  if (typeof video.requestVideoFrameCallback === "function") video.requestVideoFrameCallback(perImage);
  video.addEventListener("play", () => { if (state.reporter) state.reporter.running = true; });
  video.addEventListener("pause", () => { if (state.reporter) { state.reporter.running = false; state.reporter.report("pause"); } });
  video.addEventListener("seeked", () => state.reporter?.report("seek"));
  video.addEventListener("ended", () => state.reporter?.report("end", { force: true }));
  video.audioTracks?.addEventListener?.("addtrack", () => fillAudioTracks(getBrowserLanguages()));
  video.textTracks?.addEventListener?.("addtrack", fillSubtitles);
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") state.reporter?.report("leave", { force: true }); });
  window.addEventListener("hashchange", () => {
    if (state.connection?.token) openFromAddress();
    else if (state.connection && isPairingAddress(location.hash)) showPairing();
    else if (state.connection && oneTimeLinkToken(location.hash)) connectTo(state.connection.base);
  });
}

/** State as numbers and texts, for tests and debugging (no tokens, no access URLs). */
function stateForTests() {
  const v = $("video");
  return {
    view: state.view,
    message: state.lastMessage,
    restartIn: state.restartIn ?? null,
    server: state.info ? { name: state.info.name, extensions: state.info.extensions } : null,
    paired: !!state.connection?.token,
    base: state.connection?.base ?? null,
    pairing: state.pairing ? { id: state.pairing.id, status: state.pairing.status } : null,
    list: { count: state.list.items.length, total: state.list.total, next: !!state.list.next, search: state.list.search, only_watchlisted: state.list.onlyWatchlisted },
    title: state.title?.id ?? null,
    // Numbers instead of a picture: origin, fit, parts of the attribution, size of the image and of the area
    poster: state.poster ? { ...state.poster, image: [$("poster-image").naturalWidth, $("poster-image").naturalHeight],
      area: [Math.round($("poster-image").getBoundingClientRect().width), Math.round($("poster-image").getBoundingClientRect().height)],
      fit: getComputedStyle($("poster-image")).objectFit } : null,
    duplicates: state.duplicates === null ? null : state.duplicates.map((g) => g.title.length),
    browser: state.browser ? { ...state.browser.capabilities, canHls: state.browser.canHls, canMp4: state.browser.canMp4 } : null,
    offer: state.offer ? { kind: state.offer.kind, protocol: state.offer.protocol, file_id: state.offer.file_id, suitability: state.offer.suitability } : null,
    offers: state.response ? (state.response.offers || []).length : null,
    textChoice: { ...state.textChoice },
    video: v ? {
      readyState: v.readyState, networkState: v.networkState, currentTime: v.currentTime, duration: v.duration,
      paused: v.paused, videoWidth: v.videoWidth, videoHeight: v.videoHeight, error: v.error ? { code: v.error.code, text: v.error.message } : null,
      buffered: v.buffered.length ? v.buffered.end(v.buffered.length - 1) : 0,
      audio: v.audioTracks ? Array.from(v.audioTracks).map((t) => ({ language: t.language, label: t.label, enabled: t.enabled })) : null,
      text: Array.from(v.textTracks || []).map((t) => ({ kind: t.kind, language: t.language, label: t.label, mode: t.mode })),
    } : null,
    progressLine: state.progressLine ?? null,
    progress: state.reporter ? { messages: state.reporter.messages, error: state.reporter.error ? errorText(state.reporter.error) : null } : null,
    chapters: state.chapters === null ? null : state.chapters?.length ?? 0,
    imageSubs: {
      file_id: state.imageSubs.fileId, tracks: state.imageSubs.tracks.map((x) => x.track), track: state.imageSubs.track,
      auto: state.imageSubs.auto, snapshot: state.imageSubs.snapshot, items: state.imageSubs.plan?.items.length ?? null,
      earliest: state.imageSubs.plan?.items[0]?.start ?? null,
      resolution: state.imageSubs.plan?.resolution ?? null, visible: state.imageSubs.visible,
      in_flight: state.imageSubs.loader?.inFlight ?? 0, requested: state.imageSubs.loader?.requested ?? 0,
      layer: (() => { const e = $("imageSubs").getBoundingClientRect(); return { width: Math.round(e.width), height: Math.round(e.height) }; })(),
    },
    detect: state.detect ? { tracks: state.detect.tracks.length, visible: !$("detect-section").hidden,
      created: state.detect.created?.id ?? null } : null,
    profile: state.profiles ? { active: state.profiles.active, count: state.profiles.profiles.length } : null,
    jobs: state.jobs ? { count: state.jobs.items.length, next: !!state.jobs.next,
      status: state.jobs.items.map((a) => a.status), overview: !!state.jobs.overview,
      kinds: state.jobs.items.map((a) => a.kind), kind: state.jobs.kind || null,
      steps: state.jobs.items.filter((a) => nextStep(a, state.jobs.overview)).length,
      preview: state.jobs.preview ? state.jobs.preview.new : null } : null,
    settings: state.settings ? Object.fromEntries(Object.entries(settingsForm(state.settings))) : null,
    setup: state.setup ? { open: setupOpen(state.info), drives: state.setup.drives.length,
      suggestions: state.setup.suggestions.length, selected: state.setup.suggestions.filter((x) => x.selected).length,
      pairings: state.setup.pairings.length } : null,
    language: { active: language(), lang: document.documentElement.lang, selected: $("language").value || null },
    source: state.source ? { id: state.source.data.id, orphaned: (state.source.data.orphaned_sidecars || []).length,
      preview: state.source.probe ? state.source.probe.moved.length : null } : null,
  };
}

// MARK: Language (server session 55): texts from core/texts.js; switch in the header, choice in localStorage

/** `{code:x}` and `{a:#/target|Text}` in the text of a `data-t` as nodes, the rest as text (never innerHTML). */
function textNode(text) {
  const parts = [];
  let rest = text;
  for (let m = rest.match(/\{(code|a):([^}]*)\}/); m; m = rest.match(/\{(code|a):([^}]*)\}/)) {
    if (m.index) parts.push(rest.slice(0, m.index));
    if (m[1] === "code") parts.push(el("code", {}, m[2]));
    else { const [target, name] = m[2].split("|"); parts.push(el("a", { href: target }, name)); }
    rest = rest.slice(m.index + m[0].length);
  }
  if (rest) parts.push(rest);
  return parts;
}

/** All fixed texts of the page in the UI language; `lang` on the document so VoiceOver reads correctly. */
function translatePage() {
  document.documentElement.lang = language();
  document.title = tx("page.title");
  for (const e of document.querySelectorAll("[data-t]")) e.replaceChildren(...textNode(tx(e.dataset.t)));
  for (const [attr, name] of [["data-t-placeholder", "placeholder"], ["data-t-aria-label", "aria-label"], ["data-t-title", "title"]]) {
    for (const e of document.querySelectorAll(`[${attr}]`)) e.setAttribute(name, tx(e.getAttribute(attr)));
  }
  const choice = $("language");
  const stored = loadLanguage();
  choice.replaceChildren(el("option", { value: "" }, tx("header.language_browser")),
    ...LANGUAGES.map((s) => el("option", { value: s, lang: s }, LANGUAGE_NAMES[s] || s)));
  choice.value = stored && LANGUAGES.includes(stored) ? stored : "";
}

// Names of the languages in their own language (so whoever does not read the other one still finds it)
const LANGUAGE_NAMES = { de: "Deutsch", en: "English" };

function languageSelected() {
  const s = $("language").value || null;
  saveLanguage(s);
  setLanguage(s);
  announcer.forget?.();
  translatePage();
  renderConnectionState();
  // redraw the open view (app.js sets its texts while drawing)
  if (state.connection?.token) openFromAddress();
  else if (state.view === "pair") showPair();
  say(tx("header.language_switched"));
  $("language").focus();
}

function start() {
  setLanguage(loadLanguage());
  translatePage();
  wire();
  $("language").addEventListener("change", languageSelected);
  window.referenceWeb = { state: stateForTests, accessibility };
  renderConnectionState();
  show("connect");
  const g = state.saved;
  $("address").value = g?.base || "";
  // If the server itself delivers the page (later /web), "" is the server.
  if (g || location.pathname.startsWith("/web")) connectTo($("address").value);
}

start();
